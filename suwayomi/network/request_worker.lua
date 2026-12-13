-- Boundary: generic Suwayomi network request worker process.
--
-- Responsibility: run selected API facade calls in a subprocess and persist a
-- compact result file for the UI process.
-- Owned state: none.
-- Dependencies: dkjson, Suwayomi API facade, and shared subprocess result IO.
-- External data: request tables and API results are normalized before writing;
-- complete Library snapshots and chapter results must fit the result-file budget.

local json = require("dkjson")
local SuwayomiAPI = require("suwayomi/api")
local SubprocessJob = require("suwayomi/subprocess/job")

local RequestWorker = {}
local LIBRARY_TOO_LARGE_ERROR = "Suwayomi library is too large to load at once."
local DEFAULT_MAX_RESULT_BYTES = 32 * 1024 * 1024

local function incompleteLibraryLoad(reason, details)
    local failure = {
        ok = false,
        error_kind = "incomplete",
        error = reason or "Suwayomi server returned an incomplete library.",
    }
    if type(details) == "table" then
        failure.stage = details.stage
        failure.status_code = details.status_code
        failure.failure_reason = details.failure_reason
    end
    return failure
end

local function fetchLibraryMangaPages(credentials, categories)
    local page_size = 100
    local all_manga, seen = {}, {}
    local snapshot = { ok = true, categories = categories, manga = all_manga }
    local total_count
    local result_bytes
    local limit = tonumber(SubprocessJob.max_result_bytes) or DEFAULT_MAX_RESULT_BYTES

    while true do
        local result = SuwayomiAPI.fetchLibraryManga(credentials, {
            first = page_size,
            offset = #all_manga,
            require_complete = true,
        })
        if type(result) ~= "table" or result.ok ~= true then
            return incompleteLibraryLoad(type(result) == "table" and result.error or nil, {
                stage = "library_manga",
                status_code = type(result) == "table" and result.status_code or nil,
                failure_reason = (type(result) == "table" and result.error_kind) or "manga_page_failed",
            })
        end
        local page_manga = result.manga
        local total = result.total_count
        if type(page_manga) ~= "table" or type(total) ~= "number"
            or total < 0 or total > 9007199254740991 or total ~= math.floor(total)
            or type(result.has_next_page) ~= "boolean"
            or (total_count ~= nil and total_count ~= total) then
            return incompleteLibraryLoad(nil, { stage = "library_manga", failure_reason = "invalid_pagination" })
        end
        total_count = total
        snapshot.total_count = total_count
        if #all_manga == 0 then
            snapshot.arrivals_supported = result.arrivals_supported
        elseif snapshot.arrivals_supported ~= result.arrivals_supported then
            return incompleteLibraryLoad(nil, { stage = "library_manga", failure_reason = "arrivals_capability_changed" })
        end
        if not result_bytes then result_bytes = #json.encode(snapshot) end
        if #page_manga > page_size or #all_manga + #page_manga > total_count then
            return incompleteLibraryLoad(nil, { stage = "library_manga", failure_reason = "page_overflow" })
        end
        for _, manga in ipairs(page_manga) do
            if type(manga) ~= "table" or manga.id == nil or seen[tostring(manga.id)] then
                return incompleteLibraryLoad(nil, { stage = "library_manga", failure_reason = "duplicate_manga_id" })
            end
            seen[tostring(manga.id)] = true
            result_bytes = result_bytes + #json.encode(manga) + (#all_manga > 0 and 1 or 0)
            if result_bytes > limit then
                return { ok = false, error_kind = "too_large", stage = "library_manga",
                    failure_reason = "too_large", response_bytes = result_bytes, manga_count = total_count,
                    error = LIBRARY_TOO_LARGE_ERROR }
            end
            all_manga[#all_manga + 1] = manga
        end
        if result_bytes > limit then
            return { ok = false, error_kind = "too_large", stage = "library_manga",
                failure_reason = "too_large", response_bytes = result_bytes, manga_count = total_count,
                error = LIBRARY_TOO_LARGE_ERROR }
        end
        if #all_manga == total_count and result.has_next_page == false then
            return snapshot
        end
        if #page_manga < page_size or #all_manga == total_count or result.has_next_page == false then
            return incompleteLibraryLoad(nil, { stage = "library_manga", failure_reason = "continuation_mismatch" })
        end
    end
end

local function fetchLibrarySnapshot(credentials, filters)
    local result = SuwayomiAPI.fetchCategories(credentials, { require_complete = true })
    if type(result) ~= "table" or result.ok ~= true or type(result.categories) ~= "table" then
        return incompleteLibraryLoad(type(result) == "table" and result.error or nil, {
            stage = "categories",
            status_code = type(result) == "table" and result.status_code or nil,
            failure_reason = (type(result) == "table" and result.error_kind) or "categories_failed",
        })
    end
    local snapshot = fetchLibraryMangaPages(credentials, result.categories)
    if not snapshot.ok then return snapshot end
    local batch = {}
    local function loadBatch()
        if #batch == 0 then return end
        local scoped = SuwayomiAPI.fetchLibraryScanlatorMetadata(credentials, batch)
        for _, scope in ipairs(batch) do
            local manga = scope.manga
            manga.scanlator_metadata = scoped.ok and scoped.metadata[tostring(manga.id)] or nil
            manga.scanlator_metadata_failed = not scoped.ok or nil
        end
        batch = {}
    end
    for _, manga in ipairs(snapshot.manga) do
        local filter = type(filters) == "table" and filters[tostring(manga.id)]
        if type(filter) == "string" and filter ~= "" then
            batch[#batch + 1] = { manga_id = manga.id, filter = filter, manga = manga }
            if #batch == 20 then loadBatch() end
        end
    end
    loadBatch()
    local encoded_bytes = #json.encode(snapshot)
    if encoded_bytes > (tonumber(SubprocessJob.max_result_bytes) or DEFAULT_MAX_RESULT_BYTES) then
        return { ok = false, error_kind = "too_large", stage = "snapshot_size",
            failure_reason = "too_large", response_bytes = encoded_bytes, manga_count = #snapshot.manga,
            error = LIBRARY_TOO_LARGE_ERROR }
    end
    return snapshot
end


local function normalizeResult(result)
    if type(result) ~= "table" then
        return {
            ok = false,
            error_kind = "worker_result_missing",
            failure_reason = "worker_result_missing",
            error = "Could not complete network request.",
        }
    end
    result.ok = result.ok == true
    if not result.ok then
        result.error = result.error or "Could not complete network request."
    end
    return result
end

function RequestWorker:writeResult(result_path, result)
    return SubprocessJob.writeResult(result_path, normalizeResult(result))
end

function RequestWorker:readResult(result_path)
    return normalizeResult(SubprocessJob.readResult(result_path, normalizeResult))
end

function RequestWorker:run(credentials, request, result_path)
    request = request or {}
    local ok, result = pcall(function()
        if request.action == "fetch_chapters_for_manga" then
            return SuwayomiAPI.fetchChaptersForManga(credentials, request.manga_id, {
                max_result_bytes = SubprocessJob.max_result_bytes,
            })
        end
        if request.action == "fetch_refill_context" then
            local chapters = SuwayomiAPI.fetchChaptersForManga(credentials, request.manga_id, {
                max_result_bytes = SubprocessJob.max_result_bytes,
            })
            if not chapters.ok then return chapters end
            local manga = request.manga
            if type(manga) ~= "table" or not manga.title or manga.title == "" or type(manga.source) ~= "table"
                or not (manga.source.name or manga.source.displayName or manga.source.display_name) then
                local metadata = SuwayomiAPI.fetchMangaById(credentials, request.manga_id)
                if not metadata.ok then return metadata end
                manga = metadata.manga
            end
            chapters.manga = manga
            return chapters
        end
        if request.action == "refresh_manga" then
            return SuwayomiAPI.refreshManga(credentials, request.manga_id)
        end
        if request.action == "update_manga_library_state" then
            return SuwayomiAPI.updateMangaLibraryState(credentials, request.manga_id, request.in_library == true)
        end
        if request.action == "fetch_library_snapshot" then
            return fetchLibrarySnapshot(credentials, request.scanlator_filters)
        end
        return {
            ok = false,
            error = "Unsupported network request.",
        }
    end)

    if not ok then
        result = {
            ok = false,
            error_kind = "worker_exception",
            failure_reason = "worker_exception",
            error = tostring(result),
        }
    end
    if type(result) == "table" and result.ok and type(result.chapters) == "table"
        and #json.encode(result) > (tonumber(SubprocessJob.max_result_bytes) or DEFAULT_MAX_RESULT_BYTES)
    then
        result = { ok = false, error_kind = "too_large", error = "Chapter list is too large to load completely." }
    end
    self:writeResult(result_path, result)
    return result
end

return RequestWorker
