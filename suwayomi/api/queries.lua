-- Boundary: pure Suwayomi GraphQL request builders.
--
-- Responsibility: build JSON-encoded GraphQL queries and mutations without
-- knowing how they are transported or parsed.
-- Owned state: none.
-- Dependencies: dkjson only.
-- External data: caller-provided IDs, pagination, and filter values are coerced
-- into GraphQL-safe request bodies before leaving the plugin.

local Queries = {}
local json = require("dkjson")

local function normalizeNumber(value, fallback)
    local number = tonumber(value)
    if number then
        return number
    end
    return fallback
end

local EXTENSION_FIELDS = "pkgName name lang versionName versionCode isNsfw isInstalled hasUpdate isObsolete iconUrl apkName repo"
local LEGACY_EXTENSION_FIELDS = "pkgName name lang versionName versionCode isNsfw isInstalled hasUpdate isObsolete"
local LEGACY_MANGA_FIELDS = "id title inLibrary initialized thumbnailUrl"
local LEGACY_REFRESH_MANGA_FIELDS = "id title initialized thumbnailUrl"
local MANGA_FIELDS = "id title author artist description genre status inLibrary initialized thumbnailUrl"
local SAVED_SEARCHES_META_KEY = "webUI_savedSearches"
local SOURCE_FILTER_FIELDS = table.concat({
    "__typename",
    "... on HeaderFilter { name }",
    "... on SeparatorFilter { name }",
    "... on SelectFilter { name values selectDefault: default }",
    "... on TextFilter { name textDefault: default }",
    "... on CheckBoxFilter { name checkBoxDefault: default }",
    "... on TriStateFilter { name triStateDefault: default }",
    "... on SortFilter { name values sortDefault: default { index ascending } }",
}, " ")
local GROUP_FILTER_FIELDS_DEPTH_1 = SOURCE_FILTER_FIELDS
    .. " ... on GroupFilter { name filters { "
    .. SOURCE_FILTER_FIELDS
    .. " } }"
local GROUP_FILTER_FIELDS = SOURCE_FILTER_FIELDS
    .. " ... on GroupFilter { name filters { "
    .. GROUP_FILTER_FIELDS_DEPTH_1
    .. " } }"

function Queries._buildSourcesQuery()
    return json.encode({
        query = "query getSources { sources { nodes { id name displayName lang iconUrl isNsfw supportsLatest } } }",
    })
end

function Queries._buildConnectionTestQuery()
    return json.encode({
        query = "query { categories { nodes { id } } }",
    })
end

function Queries._buildLegacySourcesQuery()
    return json.encode({
        query = "query getSources { sources { nodes { id name displayName lang } } }",
    })
end

function Queries._buildSourceFiltersQuery(source_id)
    local encoded_source_id = json.encode(tostring(source_id or ""))
    return json.encode({
        query = "query GET_SOURCE_FILTERS { source(id: "
            .. encoded_source_id
            .. ") { id displayName name filters { "
            .. GROUP_FILTER_FIELDS
            .. " } } }",
    })
end

function Queries._buildSourceMetadataQuery(source_id)
    local encoded_source_id = json.encode(tostring(source_id or ""))
    return json.encode({
        query = "query GET_SOURCE_METADATA { source(id: "
            .. encoded_source_id
            .. ") { id meta { key value } } }",
    })
end

function Queries._buildSetSourceSavedSearchesMutation(source_id, saved_searches_json)
    return json.encode({
        query = "mutation SET_SOURCE_METAS($input: SetSourceMetasInput!) { setSourceMetas(input: $input) { metas { key value sourceId } } }",
        variables = {
            input = {
                items = {
                    {
                        sourceIds = { tostring(source_id or "") },
                        metas = {
                            {
                                key = SAVED_SEARCHES_META_KEY,
                                value = tostring(saved_searches_json or "{}"),
                            },
                        },
                    },
                },
            },
        },
    })
end

function Queries._buildExtensionsQuery()
    return json.encode({
        query = "query GET_EXTENSIONS { extensions { nodes { " .. EXTENSION_FIELDS .. " } } }",
    })
end

function Queries._buildLegacyExtensionsQuery()
    return json.encode({
        query = "query GET_EXTENSIONS { extensions { nodes { " .. LEGACY_EXTENSION_FIELDS .. " } } }",
    })
end

function Queries._buildFetchExtensionsMutation()
    return json.encode({
        query = "mutation FETCH_EXTENSIONS { fetchExtensions(input: {}) { extensions { " .. EXTENSION_FIELDS .. " } } }",
    })
end

function Queries._buildLegacyFetchExtensionsMutation()
    return json.encode({
        query = "mutation FETCH_EXTENSIONS { fetchExtensions(input: {}) { extensions { " .. LEGACY_EXTENSION_FIELDS .. " } } }",
    })
end

local function buildUpdateExtensionMutation(pkg_name, action, fields)
    local patch = {}
    if action == "install" then
        patch.install = true
    elseif action == "update" then
        patch.update = true
    elseif action == "uninstall" then
        patch.uninstall = true
    end

    return json.encode({
        query = "mutation UPDATE_EXTENSION($input: UpdateExtensionInput!) { updateExtension(input: $input) { extension { " .. fields .. " } } }",
        variables = {
            input = {
                id = tostring(pkg_name or ""),
                patch = patch,
            },
        },
    })
end

function Queries._buildUpdateExtensionMutation(pkg_name, action)
    return buildUpdateExtensionMutation(pkg_name, action, EXTENSION_FIELDS)
end

function Queries._buildLegacyUpdateExtensionMutation(pkg_name, action)
    return buildUpdateExtensionMutation(pkg_name, action, LEGACY_EXTENSION_FIELDS)
end

local function buildMangaQuery(options, fields)
    options = options or {}
    local input = {
        source = tostring(options.source_id),
        page = normalizeNumber(options.page, 1),
        type = options.type or "POPULAR",
    }
    if options.query and options.query ~= "" then
        input.query = options.query
    end
    if input.type == "SEARCH" and options.filters then
        input.filters = options.filters
    end

    return json.encode({
        query = "mutation GET_SOURCE_MANGAS_FETCH($input: FetchSourceMangaInput!) { fetchSourceManga(input: $input) { hasNextPage mangas { "
            .. fields
            .. " chapters { totalCount } source { id displayName name lang } } } }",
        variables = {
            input = input,
        },
    })
end

function Queries._buildMangaQuery(options)
    return buildMangaQuery(options, MANGA_FIELDS)
end

function Queries._buildLegacyMangaQuery(options)
    return buildMangaQuery(options, LEGACY_MANGA_FIELDS)
end

local function buildLibraryMangaQuery(options, fields)
    options = options or {}
    local filter = {
        inLibrary = {
            equalTo = true,
        },
    }
    if options.default_category then
        filter.categoryId = {
            isNull = true,
        }
    elseif options.category_ids and #options.category_ids > 0 then
        local ids = {}
        for _, id in ipairs(options.category_ids) do
            local num = tonumber(id)
            if num and num > 0 and num == math.floor(num) then
                ids[#ids + 1] = num
            end
        end
        if #ids > 0 then
            table.sort(ids)
            filter.categoryId = {
                ["in"] = ids,
            }
        end
    end
    local variables = {
        filter = filter,
        first = normalizeNumber(options.first, 100),
        offset = normalizeNumber(options.offset, 0),
    }
    if options.order then
        variables.order = options.order
    end

    return json.encode({
        query = "query GET_LIBRARY_MANGAS($filter: MangaFilterInput, $first: Int, $offset: Int, $order: [MangaOrderInput!]) { mangas(filter: $filter, first: $first, offset: $offset, order: $order) { totalCount "
            .. (options.require_complete and "pageInfo { hasNextPage } " or "") .. "nodes { "
            .. fields
            .. (options.arrivals_supported ~= false and " latestFetchedChapter { fetchedAt }" or "")
            .. " unreadCount downloadCount source { id displayName name lang } categories { nodes { id name order } } firstUnreadChapter { id name chapterNumber sourceOrder scanlator isRead } } } }",
        variables = variables,
    })
end

function Queries._buildLibraryMangaQuery(options)
    return buildLibraryMangaQuery(options, MANGA_FIELDS)
end

function Queries._buildLegacyLibraryMangaQuery(options)
    return buildLibraryMangaQuery(options, LEGACY_MANGA_FIELDS)
end

function Queries._buildLibraryScanlatorQuery(scopes)
    local declarations, fields, variables = {}, {}, {}
    for index, scope in ipairs(scopes) do
        local unread, latest = "unread" .. index, "latest" .. index
        declarations[#declarations + 1] = "$" .. unread .. ": ChapterFilterInput!"
        declarations[#declarations + 1] = "$" .. latest .. ": ChapterFilterInput!"
        variables[unread] = { mangaId = { equalTo = tonumber(scope.manga_id) or scope.manga_id },
            scanlator = { equalTo = scope.filter }, isRead = { equalTo = false } }
        variables[latest] = { mangaId = variables[unread].mangaId, scanlator = variables[unread].scanlator,
            fetchedAt = { greaterThan = "0", lessThanOrEqualTo = "9007199254740991" } }
        fields[#fields + 1] = unread .. ": chapters(filter: $" .. unread .. ", first: 0) { totalCount }"
        fields[#fields + 1] = latest .. ": chapters(filter: $" .. latest
            .. ", first: 1, order: [{by: FETCHED_AT, byType: DESC}]) { totalCount nodes { fetchedAt } }"
    end
    return json.encode({ query = "query GET_LIBRARY_SCANLATORS(" .. table.concat(declarations, ", ")
        .. ") { " .. table.concat(fields, " ") .. " }", variables = variables })
end

local function buildMangaByIdQuery(manga_id, fields)
    return json.encode({
        query = "query GET_MANGA_BY_ID($filter: MangaFilterInput, $first: Int) { mangas(filter: $filter, first: $first) { totalCount nodes { "
            .. fields
            .. " source { id displayName name lang } } } }",
        variables = {
            filter = {
                id = {
                    equalTo = tonumber(manga_id) or manga_id,
                },
            },
            first = 1,
        },
    })
end

function Queries._buildMangaByIdQuery(manga_id)
    return buildMangaByIdQuery(manga_id, MANGA_FIELDS)
end

function Queries._buildLegacyMangaByIdQuery(manga_id)
    return buildMangaByIdQuery(manga_id, LEGACY_MANGA_FIELDS)
end

function Queries._buildCategoryQuery(options)
    return json.encode({
        query = "query GET_LIBRARY_CATEGORIES { categories { "
            .. (options and options.require_complete and "totalCount pageInfo { hasNextPage } " or "")
            .. "nodes { id name order mangas { totalCount } } } }",
    })
end

function Queries._buildUpdateMangaLibraryMutation(manga_id, in_library)
    return json.encode({
        query = "mutation UPDATE_MANGA_LIBRARY($input: UpdateMangaInput!) { updateManga(input: $input) { manga { id inLibrary inLibraryAt } } }",
        variables = {
            input = {
                id = tonumber(manga_id) or manga_id,
                patch = {
                    inLibrary = in_library == true,
                },
            },
        },
    })
end

local function buildRefreshMangaMutation(manga_id, fields)
    return json.encode({
        query = "mutation REFRESH_MANGA($manga: FetchMangaInput!, $chapters: FetchChaptersInput!) { fetchManga(input: $manga) { manga { "
            .. fields
            .. " source { id displayName name lang } } } fetchChapters(input: $chapters) { chapters { id name chapterNumber sourceOrder scanlator isRead } } }",
        variables = {
            manga = {
                id = tonumber(manga_id) or manga_id,
            },
            chapters = {
                mangaId = tonumber(manga_id) or manga_id,
            },
        },
    })
end

function Queries._buildRefreshMangaMutation(manga_id)
    return buildRefreshMangaMutation(manga_id, MANGA_FIELDS)
end

function Queries._buildLegacyRefreshMangaMutation(manga_id)
    return buildRefreshMangaMutation(manga_id, LEGACY_REFRESH_MANGA_FIELDS)
end

function Queries._buildChapterQuery(manga_id)
    return json.encode({
        query = "mutation GET_MANGA_CHAPTERS_FETCH($input: FetchChaptersInput!) { fetchChapters(input: $input) { chapters { id name chapterNumber sourceOrder scanlator isRead } } }",
        variables = {
            input = {
                mangaId = tonumber(manga_id) or manga_id,
            },
        },
    })
end

function Queries._buildChapterPagesQuery(chapter_id)
    return json.encode({
        query = "mutation Pages($input: FetchChapterPagesInput!) { fetchChapterPages(input: $input) { pages chapter { id name chapterNumber sourceOrder manga { title } } } }",
        variables = {
            input = {
                chapterId = tonumber(chapter_id) or chapter_id,
            },
        },
    })
end

function Queries._buildStoredChapterQuery(manga_id, offset)
    return json.encode({
        query = "query GET_CHAPTERS_MANGA($filter: ChapterFilterInput, $first: Int, $offset: Int, $order: [ChapterOrderInput!]) { chapters(filter: $filter, first: $first, offset: $offset, order: $order) { totalCount pageInfo { hasNextPage } nodes { id name chapterNumber sourceOrder scanlator isRead } } }",
        variables = {
            filter = {
                mangaId = {
                    equalTo = tonumber(manga_id) or manga_id,
                },
            },
            first = 200,
            offset = offset or 0,
            order = {
                {
                    by = "SOURCE_ORDER",
                    byType = "ASC",
                },
                { by = "ID", byType = "ASC" },
            },
        },
    })
end

function Queries._buildUpdateChapterReadMutation(chapter_id, is_read)
    return json.encode({
        query = "mutation UPDATE_CHAPTER_READ($input: UpdateChapterInput!) { updateChapter(input: $input) { chapter { id isRead } } }",
        variables = {
            input = {
                id = tonumber(chapter_id) or chapter_id,
                patch = {
                    isRead = is_read == true,
                },
            },
        },
    })
end

function Queries._buildUpdateChaptersReadMutation(chapter_ids, is_read)
    local ids = {}
    for _, chapter_id in ipairs(chapter_ids or {}) do
        table.insert(ids, tonumber(chapter_id) or chapter_id)
    end

    return json.encode({
        query = "mutation UPDATE_CHAPTERS_READ($input: UpdateChaptersInput!) { updateChapters(input: $input) { chapters { id isRead } } }",
        variables = {
            input = {
                ids = ids,
                patch = {
                    isRead = is_read == true,
                },
            },
        },
    })
end

function Queries._buildMarkChapterReadMutation(chapter_id)
    return Queries._buildUpdateChapterReadMutation(chapter_id, true)
end

function Queries._buildMarkChapterUnreadMutation(chapter_id)
    return Queries._buildUpdateChapterReadMutation(chapter_id, false)
end

return Queries
