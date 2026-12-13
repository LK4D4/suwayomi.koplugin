package.path = "?.lua;" .. package.path

describe("suwayomi/network/request_worker", function()
    local original_io_open
    local written
    local library_offsets

    local function clear_modules()
        for _, name in ipairs({
            "suwayomi/network/request_worker",
            "suwayomi/api",
            "suwayomi/subprocess/job",
        }) do
            package.loaded[name] = nil
            package.preload[name] = nil
        end
    end

    before_each(function()
        clear_modules()
        original_io_open = io.open
        written = {}
        library_offsets = {}

        package.preload["suwayomi/subprocess/job"] = function()
            return {
                writeResult = function(result_path, result)
                    written[result_path] = result
                    return true
                end,
                readResult = function(result_path, normalize)
                    local result = written[result_path]
                    if normalize then
                        return normalize(result)
                    end
                    return result
                end,
            }
        end
        package.preload["suwayomi/api"] = function()
            return {
                fetchCategories = function()
                    return { ok = true, categories = { { id = "reading", name = "Reading" } } }
                end,
                fetchLibraryManga = function(_, options)
                    table.insert(library_offsets, options.offset)
                    if options.offset == 0 then
                        local manga = {}
                        for index = 1, 100 do
                            manga[#manga + 1] = { id = "m" .. tostring(index) }
                        end
                        return { ok = true, manga = manga, total_count = 101, has_next_page = true }
                    end
                    return { ok = true, manga = { { id = "m101" } }, total_count = 101, has_next_page = false }
                end,
                updateMangaLibraryState = function(_, manga_id, in_library)
                    return {
                        ok = true,
                        manga = { id = manga_id, in_library = in_library },
                    }
                end,
            }
        end
    end)

    after_each(function()
        io.open = original_io_open
        clear_modules()
    end)

    it("paginates library manga inside the worker process", function()
        local Worker = require("suwayomi/network/request_worker")

        Worker:run({ server_url = "https://suwayomi.example" }, {
            action = "fetch_library_snapshot",
        }, "/settings/library.json")

        assert.are.same({ 0, 100 }, library_offsets)
        assert.is_true(written["/settings/library.json"].ok)
        assert.are.equal(101, #written["/settings/library.json"].manga)
    end)

    it("publishes categories and the complete Library together", function()
        local Worker = require("suwayomi/network/request_worker")
        local result = Worker:run({}, { action = "fetch_library_snapshot" }, "/settings/snapshot.json")

        assert.is_true(result.ok)
        assert.are.same({ { id = "reading", name = "Reading" } }, result.categories)
        assert.are.equal(101, result.total_count)
        assert.are.equal(101, #result.manga)
        assert.are.equal("m1", result.manga[1].id)
        assert.are.equal("m101", result.manga[101].id)
        assert.are.same(result, written["/settings/snapshot.json"])
    end)

    it("loads restricted metadata in bounded batches without changing membership or unrestricted rows", function()
        local api = require("suwayomi/api")
        local filters, batches = {}, {}
        for id = 1, 41 do filters["m" .. id] = "A" end
        api.fetchLibraryScanlatorMetadata = function(_, scopes)
            batches[#batches + 1] = #scopes
            local metadata = {}
            for _, scope in ipairs(scopes) do
                metadata[scope.manga_id] = { manga_id = scope.manga_id, filter = scope.filter, unread_count = 0 }
            end
            return { ok = true, metadata = metadata }
        end
        local result = require("suwayomi/network/request_worker"):run({},
            { action = "fetch_library_snapshot", scanlator_filters = filters }, "/settings/snapshot.json")
        assert.is_true(result.ok)
        assert.are.equal(101, #result.manga)
        assert.same({ 20, 20, 1 }, batches)
        assert.are.equal(0, result.manga[41].scanlator_metadata.unread_count)
        assert.is_nil(result.manga[42].scanlator_metadata)
    end)

    it("keeps complete membership when scoped metadata is unsupported or fails", function()
        local api = require("suwayomi/api")
        api.fetchLibraryScanlatorMetadata = function() return { ok = false } end
        local result = require("suwayomi/network/request_worker"):run({},
            { action = "fetch_library_snapshot", scanlator_filters = { m1 = "Absent group" } }, "/settings/snapshot.json")
        assert.is_true(result.ok)
        assert.are.equal(101, #result.manga)
        assert.is_nil(result.manga[1].scanlator_metadata)
        assert.is_true(result.manga[1].scanlator_metadata_failed)
    end)

    it("retains supported discovery metadata and capability in a complete Library snapshot", function()
        local api = require("suwayomi/api")
        api.fetchLibraryManga = function()
            return { ok = true, total_count = 1, has_next_page = false, arrivals_supported = true,
                manga = { { id = 7, latest_fetched_at = 1700000000, unread_count = 0 } } }
        end
        local result = require("suwayomi/network/request_worker"):run({},
            { action = "fetch_library_snapshot" }, "/settings/snapshot.json")
        assert.is_true(result.arrivals_supported)
        assert.are.equal(1700000000, result.manga[1].latest_fetched_at)
        assert.are.equal(0, result.manga[1].unread_count)
        api.fetchLibraryManga = function()
            return { ok = true, total_count = 0, has_next_page = false, manga = {}, arrivals_supported = false }
        end
        result = require("suwayomi/network/request_worker"):run({},
            { action = "fetch_library_snapshot" }, "/settings/snapshot.json")
        assert.is_false(result.arrivals_supported)
    end)

    local function snapshotWithPages(pages, categories)
        local api = require("suwayomi/api")
        local index = 0
        api.fetchCategories = function()
            return categories or { ok = true, categories = {} }
        end
        api.fetchLibraryManga = function()
            index = index + 1
            return pages[index]
        end
        return require("suwayomi/network/request_worker"):run(
            {}, { action = "fetch_library_snapshot" }, "/settings/snapshot.json")
    end

    local function libraryPage(first, last, total, has_next)
        local manga = {}
        for id = first, last do manga[#manga + 1] = { id = tostring(id) } end
        return { ok = true, manga = manga, total_count = total, has_next_page = has_next }
    end

    it("publishes an authoritative empty Library snapshot", function()
        assert.are.same({ ok = true, categories = {}, manga = {}, total_count = 0 },
            snapshotWithPages({ libraryPage(1, 0, 0, false) }))
    end)

    for name, later_page in pairs({
        ["a failed later page"] = { ok = false, error = "Unavailable" },
        ["a missing later page"] = {},
        ["an early end"] = libraryPage(101, 101, 102, false),
        ["an empty continuation"] = libraryPage(101, 100, 102, true),
        ["a short continuing page"] = libraryPage(101, 101, 102, true),
        ["a changed total"] = libraryPage(101, 101, 101, false),
        ["duplicate identities"] = libraryPage(100, 101, 102, false),
        ["a contradictory continuation"] = libraryPage(101, 102, 102, true),
        ["too many records"] = libraryPage(101, 103, 102, false),
        ["missing completion metadata"] = { ok = true, manga = { { id = "101" }, { id = "102" } } },
    }) do
        it("does not publish a partial snapshot after " .. name, function()
            local result = snapshotWithPages({ libraryPage(1, 100, 102, true), later_page })
            assert.is_false(result.ok)
            assert.is_nil(result.manga)
            assert.is_nil(result.categories)
            assert.is_nil(written["/settings/snapshot.json"].manga)
        end)
    end

    it("does not publish a snapshot when categories fail", function()
        local result = snapshotWithPages({ libraryPage(1, 0, 0, false) },
            { ok = false, error = "Unavailable", categories = { { id = "partial" } } })
        assert.is_false(result.ok)
        assert.is_nil(result.categories)
        assert.is_nil(result.manga)
    end)

    it("bounds the full snapshot envelope including categories", function()
        require("suwayomi/subprocess/job").max_result_bytes = 256
        local result = snapshotWithPages({ libraryPage(1, 1, 1, false) },
            { ok = true, categories = { { id = "1", name = string.rep("x", 256) } } })
        assert.is_false(result.ok)
        assert.is_nil(result.categories)
        assert.is_nil(result.manga)
    end)

    it("fails clearly before library worker results exceed the subprocess cap", function()
        package.loaded["suwayomi/network/request_worker"] = nil
        package.loaded["suwayomi/subprocess/job"] = nil
        package.loaded["suwayomi/api"] = nil
        package.preload["suwayomi/subprocess/job"] = function()
            return {
                max_result_bytes = 512,
                writeResult = function(result_path, result)
                    written[result_path] = result
                    return true
                end,
                readResult = function(result_path, normalize)
                    local result = written[result_path]
                    if normalize then
                        return normalize(result)
                    end
                    return result
                end,
            }
        end
        package.preload["suwayomi/api"] = function()
            return {
                fetchCategories = function() return { ok = true, categories = {} } end,
                fetchLibraryManga = function(_, options)
                    table.insert(library_offsets, options.offset)
                    local manga = {}
                    for index = 1, 100 do
                        manga[#manga + 1] = {
                            id = tostring(options.offset + index),
                            title = string.rep("x", 32),
                        }
                    end
                    return { ok = true, manga = manga, total_count = 300, has_next_page = true }
                end,
            }
        end

        local Worker = require("suwayomi/network/request_worker")

        Worker:run({ server_url = "https://suwayomi.example" }, {
            action = "fetch_library_snapshot",
        }, "/settings/large_library.json")

        local result = written["/settings/large_library.json"]
        assert.is_false(result.ok)
        assert.are.equal("too_large", result.error_kind)
        assert.are.equal(300, result.manga_count)
        assert.is_true(type(result.response_bytes) == "number" and result.response_bytes > 512)
        assert.is_nil(result.manga)
    end)

    it("loads large Library snapshots above 4 MB under the default 32 MB cap", function()
        package.loaded["suwayomi/network/request_worker"] = nil
        package.loaded["suwayomi/subprocess/job"] = nil
        package.preload["suwayomi/subprocess/job"] = nil
        local SubprocessJob = require("suwayomi/subprocess/job")
        local saved_result
        SubprocessJob.writeResult = function(_, result)
            saved_result = result
            return true
        end

        local api = require("suwayomi/api")
        local description = string.rep("d", 3000)
        api.fetchCategories = function() return { ok = true, categories = { { id = "1", name = "Reading" } } } end
        api.fetchLibraryManga = function(_, options)
            local manga = {}
            local remaining = math.min(100, 1737 - options.offset)
            for index = 1, remaining do
                local id = options.offset + index
                manga[#manga + 1] = {
                    id = tostring(id),
                    title = "Manga " .. tostring(id),
                    description = description,
                }
            end
            return {
                ok = true,
                manga = manga,
                total_count = 1737,
                has_next_page = options.offset + remaining < 1737,
            }
        end

        local Worker = require("suwayomi/network/request_worker")
        local result = Worker:run({ server_url = "https://suwayomi.example" }, {
            action = "fetch_library_snapshot",
        }, "/settings/large_library_ok.json")

        assert.is_true(result.ok)
        assert.are.equal(1737, #result.manga)
        assert.are.equal(result, saved_result)
    end)

    it("updates manga library state inside the worker process", function()
        local Worker = require("suwayomi/network/request_worker")

        Worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_manga_library_state",
            manga_id = "m1",
            in_library = true,
        }, "/settings/update.json")

        assert.are.same({
            ok = true,
            manga = { id = "m1", in_library = true },
        }, written["/settings/update.json"])
    end)


    it("normalizes missing and malformed result files to network request errors", function()
        local Worker = require("suwayomi/network/request_worker")

        assert.are.same({
            ok = false,
            error_kind = "worker_result_missing",
            failure_reason = "worker_result_missing",
            error = "Could not complete network request.",
        }, Worker:readResult("/settings/missing.json"))

        written["/settings/malformed.json"] = "not a result table"

        assert.are.same({
            ok = false,
            error_kind = "worker_result_missing",
            failure_reason = "worker_result_missing",
            error = "Could not complete network request.",
        }, Worker:readResult("/settings/malformed.json"))
    end)

    it("normalizes oversized result files to network request errors", function()
        package.loaded["suwayomi/network/request_worker"] = nil
        package.loaded["suwayomi/subprocess/job"] = nil
        package.preload["suwayomi/subprocess/job"] = nil

        local SubprocessJob = require("suwayomi/subprocess/job")
        local remaining = SubprocessJob.max_result_bytes + 1024
        io.open = function(path, mode)
            if path == "/settings/oversized.json" and mode == "r" then
                return {
                    read = function(_, what)
                        if type(what) == "number" then
                            if remaining <= 0 then
                                return nil
                            end
                            local take = math.min(what, remaining)
                            remaining = remaining - take
                            return string.rep("x", take)
                        end
                    end,
                    close = function() end,
                }
            end
            return original_io_open(path, mode)
        end

        local Worker = require("suwayomi/network/request_worker")

        assert.are.same({
            ok = false,
            error_kind = "worker_result_missing",
            failure_reason = "worker_result_missing",
            error = "Could not complete network request.",
        }, Worker:readResult("/settings/oversized.json"))
    end)

    it("records stage, failure_reason, and status_code on Library snapshot failures", function()
        local api = require("suwayomi/api")
        local worker = require("suwayomi/network/request_worker")

        api.fetchCategories = function()
            return { ok = false, error = "Authentication failed.", status_code = 401 }
        end
        local cat_fail = worker:run({}, { action = "fetch_library_snapshot" }, "/settings/cat_fail.json")
        assert.is_false(cat_fail.ok)
        assert.are.equal("categories", cat_fail.stage)
        assert.are.equal("incomplete", cat_fail.error_kind)
        assert.are.equal("categories_failed", cat_fail.failure_reason)
        assert.are.equal(401, cat_fail.status_code)

        api.fetchCategories = function() return { ok = true, categories = {} } end
        api.fetchLibraryManga = function()
            return { ok = false, error = "Connection timed out while waiting for Suwayomi." }
        end
        local manga_fail = worker:run({}, { action = "fetch_library_snapshot" }, "/settings/manga_fail.json")
        assert.is_false(manga_fail.ok)
        assert.are.equal("library_manga", manga_fail.stage)
        assert.are.equal("manga_page_failed", manga_fail.failure_reason)

        local dup = snapshotWithPages({ libraryPage(1, 100, 102, true), libraryPage(100, 101, 102, false) })
        assert.is_false(dup.ok)
        assert.are.equal("library_manga", dup.stage)
        assert.are.equal("duplicate_manga_id", dup.failure_reason)
    end)
end)
