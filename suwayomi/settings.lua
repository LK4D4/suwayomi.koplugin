-- Boundary: persisted plugin settings.
--
-- Responsibility: load, normalize, save, and flush Suwayomi plugin settings from
-- KOReader's settings directory.
-- Owned state: cached LuaSettings handle, settings store, and settings file path.
-- Dependencies: datastorage, luasettings, and suwayomi/settings/store.
-- External data: stored settings tables are treated as optional and normalized
-- before callers consume them.

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local SettingsStore = require("suwayomi/settings/store")
local SourceFilters = require("suwayomi/source_filters")

local SuwayomiSettings = {
    settings_file = DataStorage:getSettingsDir() .. "/suwayomi.lua",
    settings = nil,
    store = nil,
}

local DEFAULT_CREDENTIALS = {
    server_url = "",
    username = "",
    password = "",
    auth_method = "basic_auth",
}
local SUPPORTED_AUTH_METHODS = {
    basic_auth = true,
    simple_login = true,
    ui_login = true,
}

local DEFAULT_SOURCE_LANGUAGES = { "en" }
local DEFAULT_BROWSE_SETTINGS = {
    show_nsfw_sources = false,
    hide_in_library_results = false,
}
local DEFAULT_LIBRARY_CATEGORY_PICKER_BEHAVIOR = "automatic"
local LIBRARY_CATEGORY_PICKER_BEHAVIORS = {
    automatic = true,
    always = true,
    never = true,
}
local DEFAULT_DOWNLOAD_DIRECTORY = ""
local DEFAULT_MAX_PARALLEL_CHAPTER_DOWNLOADS = 2
local MIN_PARALLEL_CHAPTER_DOWNLOADS = 1
local MAX_PARALLEL_CHAPTER_DOWNLOADS = 4
local DEFAULT_DELETE_CHAPTERS_SETTINGS = {
    delete_after_mark_read = false,
    delete_finished_while_reading = 0,
}
local DELETE_FINISHED_WHILE_READING_LIMITS = {
    [0] = true,
    [1] = true,
    [2] = true,
    [3] = true,
    [4] = true,
    [5] = true,
}
local DEFAULT_MANGA_KEEP_NEXT_UNREAD_DOWNLOADS = 0
local MANGA_KEEP_NEXT_UNREAD_DOWNLOAD_LIMITS = {
    [0] = true,
    [5] = true,
    [10] = true,
    [50] = true,
}
local FINISHED_CLEANUP_VERSION = 1

local function copyTable(source)
    local target = {}
    for key, value in pairs(source) do
        target[key] = value
    end
    return target
end

local function emptyFinishedCleanupJournal()
    return { version = FINISHED_CLEANUP_VERSION, next_sequence = 1, mangas = {} }
end

local function finiteNonNegative(value)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge or value < 0 then
        return nil
    end
    return value
end

local function tablesEqual(left, right)
    if type(left) ~= type(right) then return false end
    if type(left) ~= "table" then return left == right end
    for key, value in pairs(left) do
        if not tablesEqual(value, right[key]) then return false end
    end
    for key in pairs(right) do
        if left[key] == nil then return false end
    end
    return true
end

local function normalizeFinishedCleanupJournal(value)
    if type(value) ~= "table" then
        return emptyFinishedCleanupJournal(), true
    end
    if value.version ~= nil and value.version ~= FINISHED_CLEANUP_VERSION then
        return value, false, "unsupported_version"
    end

    local normalized = emptyFinishedCleanupJournal()
    local max_sequence = 0
    if type(value.mangas) == "table" then
        local manga_records = {}
        for manga_key, manga in pairs(value.mangas) do
            local key = type(manga_key) == "string" and manga_key or tostring(manga_key)
            if key ~= "" and type(manga) == "table" and type(manga.records) == "table" then
                manga_records[key] = manga_records[key] or {}
                for _, record in pairs(manga.records) do
                    if type(record) == "table" and type(record.chapter_id) == "string"
                        and record.chapter_id ~= ""
                        and (record.path == nil or (type(record.path) == "string" and record.path ~= "")) then
                        local sequence = finiteNonNegative(record.sequence)
                        local retry_count = finiteNonNegative(record.retry_count)
                        local retry_after = finiteNonNegative(record.retry_after)
                        if sequence and retry_count and retry_after then
                            local normalized_record = copyTable(record)
                            normalized_record.sequence = sequence
                            normalized_record.retry_count = retry_count
                            normalized_record.retry_after = retry_after
                            table.insert(manga_records[key], normalized_record)
                            if sequence > max_sequence then max_sequence = sequence end
                        end
                    end
                end
            end
        end
        for key, candidates in pairs(manga_records) do
            local by_chapter = {}
            for _, candidate in ipairs(candidates) do
                local previous = by_chapter[candidate.chapter_id]
                if not previous or candidate.sequence > previous.sequence
                    or (candidate.sequence == previous.sequence and ((candidate.path or "") < (previous.path or "")
                        or (candidate.path == previous.path and (candidate.retry_count < previous.retry_count
                            or (candidate.retry_count == previous.retry_count and candidate.retry_after < previous.retry_after))))) then
                    by_chapter[candidate.chapter_id] = candidate
                end
            end
            local records = {}
            for _, record in pairs(by_chapter) do table.insert(records, record) end
            table.sort(records, function(left, right)
                if left.sequence == right.sequence then return left.chapter_id < right.chapter_id end
                return left.sequence < right.sequence
            end)
            if #records > 0 then normalized.mangas[key] = { records = records } end
        end
    end
    local next_sequence = finiteNonNegative(value.next_sequence) or 1
    normalized.next_sequence = math.max(1, next_sequence, max_sequence + 1)
    return normalized, not tablesEqual(value, normalized)
end

local function toStringOrDefault(value, default)
    if value == nil then
        return default or ""
    end
    return tostring(value)
end

local function normalizeDownloadDirectory(value)
    if type(value) ~= "string" then
        return DEFAULT_DOWNLOAD_DIRECTORY
    end
    return value
end

local function rollingHash(text, seed, multiplier)
    local hash = seed
    multiplier = multiplier or 131
    for index = 1, #text do
        hash = (hash * multiplier + text:byte(index)) % 4294967296
    end
    return hash
end

local function hashText(text)
    return string.format(
        "%08x%08x",
        rollingHash(text, 2166136261, 131),
        rollingHash(text, 16777619, 65599)
    )
end

function SuwayomiSettings:normalizeCredentials(credentials)
    if type(credentials) ~= "table" then
        credentials = {}
    end
    local auth_method = toStringOrDefault(credentials.auth_method, DEFAULT_CREDENTIALS.auth_method)
    if not SUPPORTED_AUTH_METHODS[auth_method] then
        auth_method = DEFAULT_CREDENTIALS.auth_method
    end
    return {
        server_url = self:normalizeServerURL(toStringOrDefault(credentials.server_url, DEFAULT_CREDENTIALS.server_url)),
        username = toStringOrDefault(credentials.username, DEFAULT_CREDENTIALS.username),
        password = toStringOrDefault(credentials.password, DEFAULT_CREDENTIALS.password),
        auth_method = auth_method,
    }
end

function SuwayomiSettings:getAuthIdentity(credentials)
    if type(credentials) ~= "table" then
        return ""
    end
    local normalized = self:normalizeCredentials(credentials)
    return hashText(table.concat({
        normalized.auth_method,
        normalized.username,
        normalized.password,
    }, "\n"))
end

function SuwayomiSettings:getSourceCacheScope(credentials_or_url)
    if type(credentials_or_url) == "table" then
        local credentials = self:normalizeCredentials(credentials_or_url)
        return credentials.server_url, self:getAuthIdentity(credentials)
    end
    return tostring(credentials_or_url or ""), ""
end

function SuwayomiSettings:normalizeChapterLedgerEntry(entry)
    if type(entry) ~= "table" then
        return nil
    end
    -- Read synchronization owns only these fields; retain data owned elsewhere.
    local normalized = copyTable(entry)
    normalized.manga_id = entry.manga_id ~= nil and tostring(entry.manga_id) or nil
    normalized.manga_title = entry.manga_title ~= nil and tostring(entry.manga_title) or nil
    normalized.chapter_id = entry.chapter_id ~= nil and tostring(entry.chapter_id) or nil
    normalized.chapter_name = entry.chapter_name ~= nil and tostring(entry.chapter_name) or nil
    normalized.path = entry.path ~= nil and tostring(entry.path) or nil
    normalized.read = entry.read == true
    normalized.pending_read_sync = entry.pending_read_sync == true or nil
    if entry.pending_read_state ~= nil then
        normalized.pending_read_state = entry.pending_read_state == true or entry.pending_read_state == 1
    end
    return normalized
end

function SuwayomiSettings:normalizeChapterLedger(ledger)
    if type(ledger) ~= "table" then
        return {}
    end
    local normalized = {}
    for key, entry in pairs(ledger) do
        local normalized_entry = self:normalizeChapterLedgerEntry(entry)
        if normalized_entry then
            normalized[tostring(key)] = normalized_entry
        end
    end
    return normalized
end

function SuwayomiSettings:normalizeMaxParallelChapterDownloads(value)
    local normalized = tonumber(value) or DEFAULT_MAX_PARALLEL_CHAPTER_DOWNLOADS
    normalized = math.floor(normalized)
    if normalized < MIN_PARALLEL_CHAPTER_DOWNLOADS then
        return MIN_PARALLEL_CHAPTER_DOWNLOADS
    end
    if normalized > MAX_PARALLEL_CHAPTER_DOWNLOADS then
        return MAX_PARALLEL_CHAPTER_DOWNLOADS
    end
    return normalized
end

function SuwayomiSettings:normalizeDeleteChaptersSettings(value)
    if type(value) ~= "table" then
        return copyTable(DEFAULT_DELETE_CHAPTERS_SETTINGS)
    end

    local delete_finished_while_reading = tonumber(value.delete_finished_while_reading)
        or DEFAULT_DELETE_CHAPTERS_SETTINGS.delete_finished_while_reading
    delete_finished_while_reading = math.floor(delete_finished_while_reading)
    if not DELETE_FINISHED_WHILE_READING_LIMITS[delete_finished_while_reading] then
        delete_finished_while_reading = DEFAULT_DELETE_CHAPTERS_SETTINGS.delete_finished_while_reading
    end

    return {
        delete_after_mark_read = value.delete_after_mark_read == true,
        delete_finished_while_reading = delete_finished_while_reading,
    }
end

function SuwayomiSettings:normalizeMangaKeepNextUnreadDownloads(value)
    local normalized = tonumber(value) or DEFAULT_MANGA_KEEP_NEXT_UNREAD_DOWNLOADS
    normalized = math.floor(normalized)
    if MANGA_KEEP_NEXT_UNREAD_DOWNLOAD_LIMITS[normalized] then
        return normalized
    end
    return DEFAULT_MANGA_KEEP_NEXT_UNREAD_DOWNLOADS
end

function SuwayomiSettings:getMangaSettingsKey(manga)
    if type(manga) ~= "table" then
        return nil
    end
    local key = manga.id or manga.title
    if key == nil or tostring(key) == "" then
        return nil
    end
    return tostring(key)
end

function SuwayomiSettings:getMangaKeepNextUnreadDownloadsKey(manga)
    return self:getMangaSettingsKey(manga)
end

function SuwayomiSettings:normalizeMangaScanlatorFilter(scanlator)
    if type(scanlator) ~= "string" and type(scanlator) ~= "number" then
        return nil
    end
    local normalized = tostring(scanlator)
    if normalized == "" then
        return nil
    end
    return normalized
end

function SuwayomiSettings:open()
    if not self.settings then
        self.settings = LuaSettings:open(self.settings_file)
    end
    return self.settings
end

function SuwayomiSettings:getStore()
    if not self.store then
        self.store = SettingsStore:new({
            path = self.settings_file,
            luasettings = self:open(),
            io = self.io_adapter,
        })
    end
    return self.store
end

function SuwayomiSettings:setStore(store)
    self.store = store
end

function SuwayomiSettings:setIoAdapter(io_adapter)
    self.io_adapter = io_adapter
    if self.store then
        self.store:setIoAdapter(io_adapter)
    end
end

function SuwayomiSettings:isBlocked()
    return self:getStore():isBlocked()
end

function SuwayomiSettings:reconcile()
    return self:getStore():reconcile()
end

function SuwayomiSettings:getSettingsDir()
    return DataStorage:getSettingsDir()
end

function SuwayomiSettings:normalizeServerURL(server_url)
    if not server_url or server_url == "" then
        return ""
    end

    if server_url:match("^%a+://") then
        return server_url
    end

    return "http://" .. server_url
end

function SuwayomiSettings:normalizeEndpointScope(server_url)
    if type(server_url) ~= "string" or server_url == "" then return nil end
    local normalized = self:normalizeServerURL(server_url)
    local authority = normalized:match("^https?://([^/]+)")
    -- Authentication belongs in credentials, never in persisted origin associations.
    if not authority or authority:find("@", 1, true) or normalized:find("[?#]") then return nil end
    return normalized:gsub("/+$", "")
end

function SuwayomiSettings:load()
    return self:normalizeCredentials(self:getStore():readKey("credentials", copyTable(DEFAULT_CREDENTIALS)))
end

function SuwayomiSettings:save(credentials)
    credentials = self:normalizeCredentials(credentials)
    local ok, err = self:getStore():saveKey("credentials", credentials)
    if not ok then
        return nil, err
    end
    return credentials
end

function SuwayomiSettings:loadSourceLanguages()
    return self:getStore():readKey("source_languages", copyTable(DEFAULT_SOURCE_LANGUAGES))
end

function SuwayomiSettings:saveSourceLanguages(source_languages)
    local normalized = {}
    for _, lang in ipairs(source_languages or {}) do
        table.insert(normalized, lang)
    end

    local ok, err = self:getStore():saveKey("source_languages", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:normalizeBrowseSettings(browse_settings)
    browse_settings = type(browse_settings) == "table" and browse_settings or {}
    return {
        show_nsfw_sources = browse_settings.show_nsfw_sources == true,
        hide_in_library_results = browse_settings.hide_in_library_results == true,
    }
end

function SuwayomiSettings:loadBrowseSettings()
    return self:normalizeBrowseSettings(
        self:getStore():readKey("browse_settings", copyTable(DEFAULT_BROWSE_SETTINGS))
    )
end

function SuwayomiSettings:saveBrowseSettings(browse_settings)
    local normalized = self:normalizeBrowseSettings(browse_settings)
    local ok, err = self:getStore():saveKey("browse_settings", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:normalizeLibraryCategoryPickerBehavior(behavior)
    if LIBRARY_CATEGORY_PICKER_BEHAVIORS[behavior] then
        return behavior
    end
    return DEFAULT_LIBRARY_CATEGORY_PICKER_BEHAVIOR
end

function SuwayomiSettings:loadLibraryCategoryPickerBehavior()
    return self:normalizeLibraryCategoryPickerBehavior(
        self:getStore():readKey("library_category_picker_behavior", DEFAULT_LIBRARY_CATEGORY_PICKER_BEHAVIOR)
    )
end

function SuwayomiSettings:saveLibraryCategoryPickerBehavior(behavior)
    local normalized = self:normalizeLibraryCategoryPickerBehavior(behavior)
    local ok, err = self:getStore():saveKey("library_category_picker_behavior", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:normalizeLibraryCategoryFilter(categories)
    if type(categories) ~= "table" then return nil end
    local seen, ids = {}, {}
    for _, item in ipairs(categories) do
        local id
        if type(item) == "table" and item.id ~= nil then
            id = tostring(item.id)
        elseif item ~= nil then
            id = tostring(item)
        end
        if id then
            local num = tonumber(id)
            if id == "0" or (num and num > 0 and num <= 9007199254740991 and num == math.floor(num)) then
                if not seen[id] then
                    seen[id] = true
                    ids[#ids + 1] = id
                end
            end
        end
    end
    if #ids == 0 then return nil end
    table.sort(ids, function(a, b)
        return (tonumber(a) or 0) < (tonumber(b) or 0)
    end)
    return ids
end

function SuwayomiSettings:loadLibraryCategoryFilter(credentials_or_url)
    local scope = self:normalizeEndpointScope(
        type(credentials_or_url) == "table" and credentials_or_url.server_url or credentials_or_url
    )
    if not scope then return nil end
    local saved = self:getStore():readKey("library_category_filters", {})
    if type(saved) ~= "table" then return nil end
    return self:normalizeLibraryCategoryFilter(saved[scope])
end

function SuwayomiSettings:saveLibraryCategoryFilter(credentials_or_url, categories)
    local scope = self:normalizeEndpointScope(
        type(credentials_or_url) == "table" and credentials_or_url.server_url or credentials_or_url
    )
    if not scope then return nil, "invalid_endpoint_scope" end
    local normalized = self:normalizeLibraryCategoryFilter(categories)
    local saved = self:getStore():readKey("library_category_filters", {})
    local filters = type(saved) == "table" and copyTable(saved) or {}
    filters[scope] = normalized
    local ok, err = self:getStore():saveKey("library_category_filters", filters)
    if not ok then return nil, err end
    return normalized
end

function SuwayomiSettings:normalizeLibrarySortMode(mode)
    if mode == "title" or mode == "latest_arrivals" then return mode end
    return "latest_arrivals"
end

function SuwayomiSettings:loadLibrarySortMode()
    return self:normalizeLibrarySortMode(self:getStore():readKey("library_sort_mode"))
end

function SuwayomiSettings:saveLibrarySortMode(mode)
    local normalized = self:normalizeLibrarySortMode(mode)
    local ok, err = self:getStore():saveKey("library_sort_mode", normalized)
    if not ok then return nil, err end
    return normalized
end

function SuwayomiSettings:normalizeBrowseViewMode(mode)
    if mode == "list" or mode == "cover_only" or mode == "cover_text" then
        return mode
    end
    return "list"
end

function SuwayomiSettings:loadBrowseViewMode()
    return self:normalizeBrowseViewMode(self:getStore():readKey("browse_view_mode", "list"))
end

function SuwayomiSettings:saveBrowseViewMode(mode)
    local normalized = self:normalizeBrowseViewMode(mode)
    local ok, err = self:getStore():saveKey("browse_view_mode", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

local function usableLibraryRows(rows)
    if type(rows) ~= "table" then return false end
    local count, seen = 0, {}
    for index, row in pairs(rows) do
        if type(index) ~= "number" or index < 1 or index % 1 ~= 0
            or type(row) ~= "table" or (type(row.id) ~= "string" and type(row.id) ~= "number")
            or tostring(row.id) == "" or seen[tostring(row.id)] then return false end
        if row.title ~= nil and type(row.title) ~= "string" then return false end
        if row.name ~= nil and type(row.name) ~= "string" then return false end
        if row.thumbnail_url ~= nil and type(row.thumbnail_url) ~= "string" then return false end
        if row.categories ~= nil and not usableLibraryRows(row.categories) then return false end
        if row.source ~= nil and type(row.source) ~= "table" then return false end
        seen[tostring(row.id)] = true
        count = count + 1
    end
    return count == #rows
end

local function categoryFiltersEqual(left, right)
    if left == nil and right == nil then return true end
    if type(left) ~= "table" or type(right) ~= "table" then return false end
    if #left ~= #right then return false end
    for index = 1, #left do
        if tostring(left[index]) ~= tostring(right[index]) then return false end
    end
    return true
end

local function usableCategoryFilter(filter)
    if filter == nil then return true end
    if type(filter) ~= "table" then return false end
    for _, id in ipairs(filter) do
        if type(id) ~= "string" or id == "" then return false end
    end
    return true
end

local function usableLibraryCache(cache)
    return type(cache) == "table" and cache.version == 1
        and usableLibraryRows(cache.manga) and usableLibraryRows(cache.categories)
        and usableCategoryFilter(cache.category_filter)
end

local function copyLibraryValue(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copyLibraryValue(item) end
    return result
end

function SuwayomiSettings:loadLibraryCache(credentials)
    local scope = self:normalizeEndpointScope(credentials and credentials.server_url)
    local cache = self:getStore():readKey("library_cache")
    if not scope or not usableLibraryCache(cache) or cache.endpoint_scope ~= scope then return nil end
    local current_filter = self:loadLibraryCategoryFilter(credentials)
    if not categoryFiltersEqual(cache.category_filter, current_filter) then return nil end
    return copyLibraryValue(cache)
end

function SuwayomiSettings:saveLibraryCache(credentials, listing)
    local scope = self:normalizeEndpointScope(credentials and credentials.server_url)
    local cache = {
        version = 1,
        endpoint_scope = scope,
        category_filter = self:normalizeLibraryCategoryFilter(listing and listing.category_filter),
        manga = listing and listing.manga,
        categories = listing and listing.categories,
        arrivals_supported = listing and listing.arrivals_supported,
    }
    if not scope or not usableLibraryCache(cache) then return nil, "invalid_library_cache" end
    local ok, err = self:getStore():saveKey("library_cache", copyLibraryValue(cache))
    if not ok then return nil, err end
    return cache
end

function SuwayomiSettings:loadLibraryCategories(credentials)
    local scope = self:normalizeEndpointScope(credentials and credentials.server_url)
    local cache = self:getStore():readKey("library_cache")
    if not scope or type(cache) ~= "table" or cache.version ~= 1
        or cache.endpoint_scope ~= scope or not usableLibraryRows(cache.categories) then
        return nil
    end
    return copyLibraryValue(cache.categories)
end

local function usableChapterCacheValue(value, visiting)
    local kind = type(value)
    if kind == "number" then return value == value and value ~= math.huge and value ~= -math.huge end
    if kind ~= "table" then return kind == "string" or kind == "boolean" end
    if visiting[value] then return false end
    visiting[value] = true
    for key, item in pairs(value) do
        if (type(key) ~= "string" and type(key) ~= "number")
            or not usableChapterCacheValue(key, visiting) or not usableChapterCacheValue(item, visiting) then
            visiting[value] = nil
            return false
        end
    end
    visiting[value] = nil
    return true
end

local function chapterCacheIdentity(settings, row, scope)
    if type(row) ~= "table" or (row.local_only ~= nil and row.local_only ~= false) then return false end
    local id = row.id
    if (type(id) ~= "string" and type(id) ~= "number") or tostring(id) == ""
        or not usableChapterCacheValue(id) then return false end
    return row.endpoint_scope == nil or settings:normalizeEndpointScope(row.endpoint_scope) == scope
end

local CHAPTER_CACHE_NUMBER_FIELDS = { "chapter_number", "source_order" }
local CHAPTER_CACHE_BOOLEAN_FIELDS = { "is_read", "_suwayomi_is_read", "pending_read_sync" }
local CHAPTER_CACHE_SOURCE_LABELS = { "name", "displayName", "display_name", "raw_name", "lang" }

local function usableChapterListing(settings, listing, scope)
    if type(listing) ~= "table" or not usableChapterCacheValue(listing, {})
        or not chapterCacheIdentity(settings, listing.manga, scope)
        or not usableLibraryRows({ listing.manga }) or not usableLibraryRows(listing.chapters) then return false end
    if listing.endpoint_scope ~= nil and settings:normalizeEndpointScope(listing.endpoint_scope) ~= scope then
        return false
    end
    local source = listing.manga.source
    if source then
        if source.id ~= nil and type(source.id) ~= "string" and type(source.id) ~= "number" then return false end
        for _, field in ipairs(CHAPTER_CACHE_SOURCE_LABELS) do
            if source[field] ~= nil and type(source[field]) ~= "string" then return false end
        end
    end
    for _, chapter in ipairs(listing.chapters) do
        if not chapterCacheIdentity(settings, chapter, scope)
            or (chapter.scanlator ~= nil and type(chapter.scanlator) ~= "string") then return false end
        for _, field in ipairs(CHAPTER_CACHE_NUMBER_FIELDS) do
            if chapter[field] ~= nil and type(chapter[field]) ~= "number" then return false end
        end
        for _, field in ipairs(CHAPTER_CACHE_BOOLEAN_FIELDS) do
            if chapter[field] ~= nil and type(chapter[field]) ~= "boolean" then return false end
        end
    end
    return true
end

local function chapterCacheCollection(cache, scope)
    return type(cache) == "table" and cache.version == 1 and cache.endpoint_scope == scope
        and type(cache.mangas) == "table"
end

function SuwayomiSettings:loadChapterCache(credentials, manga)
    local scope = self:normalizeEndpointScope(type(credentials) == "table" and credentials.server_url)
    if not scope or not chapterCacheIdentity(self, manga, scope) then return nil end
    local cache = self:getStore():readKey("chapter_cache")
    if not chapterCacheCollection(cache, scope) then return nil end
    local listing = cache.mangas[tostring(manga.id)]
    if not usableChapterListing(self, listing, scope) or tostring(listing.manga.id) ~= tostring(manga.id) then return nil end
    local result = copyLibraryValue(listing)
    result.endpoint_scope = scope
    return result
end

function SuwayomiSettings:saveChapterCache(credentials, manga, chapters)
    local scope = self:normalizeEndpointScope(type(credentials) == "table" and credentials.server_url)
    local listing = { manga = manga, chapters = chapters }
    if not scope or not usableChapterListing(self, listing, scope) then return nil, "invalid_chapter_cache" end
    local cache = { version = 1, endpoint_scope = scope, mangas = {} }
    local previous = self:getStore():readKey("chapter_cache")
    if chapterCacheCollection(previous, scope) then
        for key, saved in pairs(previous.mangas) do
            if usableChapterListing(self, saved, scope) and key == tostring(saved.manga.id) then
                cache.mangas[key] = saved
            end
        end
    end
    cache.mangas[tostring(manga.id)] = copyLibraryValue(listing)
    local ok, err = self:getStore():saveKey("chapter_cache", cache)
    if not ok then return nil, err end
    local result = copyLibraryValue(listing)
    result.endpoint_scope = scope
    return result
end

function SuwayomiSettings:loadSourceCache(credentials_or_url)
    local server_url, auth_identity = self:getSourceCacheScope(credentials_or_url)
    local cache = self:getStore():readKey("source_cache", nil)
    if type(cache) ~= "table"
        or cache.server_url ~= server_url
        or tostring(cache.auth_identity or "") ~= auth_identity
    then
        return nil
    end
    cache.sources = type(cache.sources) == "table" and cache.sources or {}
    cache.updated_at = tonumber(cache.updated_at) or 0
    return cache
end

function SuwayomiSettings:saveSourceCache(credentials_or_url, sources, updated_at)
    local server_url, auth_identity = self:getSourceCacheScope(credentials_or_url)
    local normalized = {
        server_url = server_url,
        auth_identity = auth_identity,
        sources = {},
        updated_at = tonumber(updated_at) or os.time(),
    }
    for _, source in ipairs(sources or {}) do
        table.insert(normalized.sources, source)
    end

    local ok, err = self:getStore():saveKey("source_cache", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

local function emptySourceFilterDraft()
    return {
        query = "",
        filters = {},
    }
end

function SuwayomiSettings:loadSourceFilterDraft(credentials_or_url, source_id)
    local server_url, auth_identity = self:getSourceCacheScope(credentials_or_url)
    local drafts = self:getStore():readKey("source_filter_drafts", nil)
    if type(drafts) ~= "table"
        or drafts.server_url ~= server_url
        or tostring(drafts.auth_identity or "") ~= auth_identity
        or type(drafts.sources) ~= "table"
    then
        return emptySourceFilterDraft()
    end

    local draft = drafts.sources[tostring(source_id or "")]
    if draft == nil then
        return emptySourceFilterDraft()
    end
    return SourceFilters.normalizeDraft(draft)
end

local function loadDraftStore(settings, credentials_or_url)
    local server_url, auth_identity = settings:getSourceCacheScope(credentials_or_url)
    local drafts = settings:getStore():readKey("source_filter_drafts", nil)
    if type(drafts) ~= "table"
        or drafts.server_url ~= server_url
        or tostring(drafts.auth_identity or "") ~= auth_identity
        or type(drafts.sources) ~= "table"
    then
        drafts = {
            server_url = server_url,
            auth_identity = auth_identity,
            sources = {},
        }
    else
        local cloned_sources = {}
        for k, v in pairs(drafts.sources) do
            cloned_sources[k] = v
        end
        drafts = {
            server_url = drafts.server_url,
            auth_identity = drafts.auth_identity,
            sources = cloned_sources,
        }
    end
    return drafts
end

function SuwayomiSettings:saveSourceFilterDraft(credentials_or_url, source_id, draft)
    local source_key = tostring(source_id or "")
    local normalized = SourceFilters.normalizeDraft(draft)
    local drafts = loadDraftStore(self, credentials_or_url)
    drafts.sources[source_key] = normalized
    local ok, err = self:getStore():saveKey("source_filter_drafts", drafts)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:clearSourceFilterDraft(credentials_or_url, source_id)
    local source_key = tostring(source_id or "")
    local drafts = loadDraftStore(self, credentials_or_url)
    drafts.sources[source_key] = nil
    local ok, err = self:getStore():saveKey("source_filter_drafts", drafts)
    if not ok then
        return nil, err
    end
    return emptySourceFilterDraft()
end

function SuwayomiSettings:loadDownloadDirectory()
    return normalizeDownloadDirectory(self:getStore():readKey("download_directory", DEFAULT_DOWNLOAD_DIRECTORY))
end

function SuwayomiSettings:saveDownloadDirectory(path)
    local normalized = normalizeDownloadDirectory(path)
    local ok, err = self:getStore():saveKey("download_directory", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:loadDownloadQueue()
    local normalized, changed = self:normalizeDownloadQueue(self:getStore():readKey("download_queue", {}))
    if changed then
        self:saveDownloadQueue(normalized)
    end
    return normalized
end

function SuwayomiSettings:normalizeDownloadQueue(jobs)
    local normalized = {}
    if type(jobs) ~= "table" then
        return normalized, jobs ~= nil
    end

    local changed = false
    local numeric_keys = {}
    for key in pairs(jobs) do
        if type(key) == "number" and key > 0 and math.floor(key) == key then
            table.insert(numeric_keys, key)
        else
            changed = true
        end
    end
    table.sort(numeric_keys)

    for index, key in ipairs(numeric_keys) do
        if key ~= index then
            changed = true
        end
        local job = jobs[key]
        if type(job) == "table" then
            table.insert(normalized, job)
        else
            changed = true
        end
    end

    return normalized, changed
end

function SuwayomiSettings:saveDownloadQueue(jobs)
    local normalized = self:normalizeDownloadQueue(jobs)
    local ok, err = self:getStore():saveKey("download_queue", normalized)
    if not ok then
        return false, err
    end
    return normalized
end

function SuwayomiSettings:loadMaxParallelChapterDownloads()
    return self:normalizeMaxParallelChapterDownloads(
        self:getStore():readKey("max_parallel_chapter_downloads", DEFAULT_MAX_PARALLEL_CHAPTER_DOWNLOADS)
    )
end

function SuwayomiSettings:saveMaxParallelChapterDownloads(value)
    local normalized = self:normalizeMaxParallelChapterDownloads(value)
    local ok, err = self:getStore():saveKey("max_parallel_chapter_downloads", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:loadDeleteChaptersSettings()
    return self:normalizeDeleteChaptersSettings(
        self:getStore():readKey("delete_chapters_settings", DEFAULT_DELETE_CHAPTERS_SETTINGS)
    )
end

function SuwayomiSettings:saveDeleteChaptersSettings(value)
    local normalized = self:normalizeDeleteChaptersSettings(value)
    local ok, err = self:getStore():saveKey("delete_chapters_settings", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:loadAutoMarkPromptDismissed()
    return self:getStore():readKey("auto_mark_prompt_dismissed") == true
end

function SuwayomiSettings:dismissAutoMarkPrompt()
    return self:getStore():saveKey("auto_mark_prompt_dismissed", true)
end

function SuwayomiSettings:loadMangaKeepNextUnreadDownloads(manga)
    local key = self:getMangaKeepNextUnreadDownloadsKey(manga)
    if not key then
        return DEFAULT_MANGA_KEEP_NEXT_UNREAD_DOWNLOADS
    end
    local limits = self:getStore():readKey("manga_keep_next_unread_downloads", {})
    if type(limits) ~= "table" then
        return DEFAULT_MANGA_KEEP_NEXT_UNREAD_DOWNLOADS
    end
    return self:normalizeMangaKeepNextUnreadDownloads(limits[key])
end

function SuwayomiSettings:saveMangaKeepNextUnreadDownloads(manga, limit)
    local key = self:getMangaKeepNextUnreadDownloadsKey(manga)
    local normalized = self:normalizeMangaKeepNextUnreadDownloads(limit)
    if not key then
        return normalized
    end

    local limits = self:getStore():readKey("manga_keep_next_unread_downloads", {})
    if type(limits) ~= "table" then
        limits = {}
    else
        limits = copyTable(limits)
    end
    if normalized > 0 then
        limits[key] = normalized
    else
        limits[key] = nil
    end
    local ok, err = self:getStore():saveKey("manga_keep_next_unread_downloads", limits)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:loadMangaScanlatorFilters()
    local saved = self:getStore():readKey("manga_scanlator_filters", {})
    local filters = {}
    for key, value in pairs(type(saved) == "table" and saved or {}) do
        filters[tostring(key)] = self:normalizeMangaScanlatorFilter(value)
    end
    return filters
end

function SuwayomiSettings:loadMangaScanlatorFilter(manga)
    local key = self:getMangaSettingsKey(manga)
    if not key then
        return nil
    end
    local filters = self:getStore():readKey("manga_scanlator_filters", {})
    if type(filters) ~= "table" then
        return nil
    end
    return self:normalizeMangaScanlatorFilter(filters[key])
end

function SuwayomiSettings:saveMangaScanlatorFilter(manga, scanlator)
    local key = self:getMangaSettingsKey(manga)
    local normalized = self:normalizeMangaScanlatorFilter(scanlator)
    if not key then
        return normalized
    end

    local filters = self:getStore():readKey("manga_scanlator_filters", {})
    if type(filters) ~= "table" then
        filters = {}
    else
        filters = copyTable(filters)
    end
    if normalized then
        filters[key] = normalized
    else
        filters[key] = nil
    end
    local ok, err = self:getStore():saveKey("manga_scanlator_filters", filters)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:loadChapterLedger()
    return self:normalizeChapterLedger(self:getStore():readKey("chapter_ledger", {}))
end

function SuwayomiSettings:saveChapterLedger(ledger)
    local normalized = self:normalizeChapterLedger(ledger)
    local ok, err = self:getStore():saveKey("chapter_ledger", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:normalizeFinishedChapterCleanupJournal(value)
    return normalizeFinishedCleanupJournal(value)
end

function SuwayomiSettings:loadFinishedChapterCleanupJournal()
    local raw = self:getStore():readKey("finished_chapter_cleanup", nil)
    local journal, changed, error_code = normalizeFinishedCleanupJournal(raw)
    if error_code then return journal, error_code end
    if changed then
        self:saveFinishedChapterCleanupJournal(journal)
    end
    return journal
end

function SuwayomiSettings:saveFinishedChapterCleanupJournal(journal)
    local normalized, _, error_code = normalizeFinishedCleanupJournal(journal)
    if error_code then return normalized, error_code end
    local ok, err = self:getStore():saveKey("finished_chapter_cleanup", normalized)
    if not ok then
        return nil, err
    end
    return normalized
end

function SuwayomiSettings:clearFinishedChapterCleanupJournal()
    local journal = emptyFinishedCleanupJournal()
    local ok, err = self:getStore():saveKey("finished_chapter_cleanup", journal)
    if not ok then
        return nil, err
    end
    return journal
end

function SuwayomiSettings:loadReaderReturnContexts()
    local contexts = self:getStore():readKey("reader_return_contexts", {})
    if type(contexts) ~= "table" then
        return {}
    end
    local cloned = {}
    for k, v in pairs(contexts) do
        cloned[k] = v
    end
    return cloned
end

function SuwayomiSettings:saveReaderReturnContexts(contexts)
    if type(contexts) ~= "table" then
        contexts = {}
    end
    local ok, err = self:getStore():saveKey("reader_return_contexts", contexts)
    if not ok then
        return nil, err
    end
    return contexts
end

return SuwayomiSettings
