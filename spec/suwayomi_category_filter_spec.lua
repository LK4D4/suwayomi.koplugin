package.path = "?.lua;" .. package.path

local helper = require("spec/support/controller_module_spec_helper")

describe("suwayomi library category filter (Issue #83)", function()
    local json = require("dkjson")

    before_each(function()
        helper.stubControllerDependencies()
        package.preload["suwayomi/ui/list_menu"] = function()
            return {
                show = function(options)
                    options = options or {}
                    options.updateItems = function() end
                    return options
                end,
            }
        end
    end)

    after_each(function()
        package.loaded["suwayomi/api/queries"] = nil
        package.loaded["suwayomi/settings"] = nil
        package.loaded["suwayomi/network/request_worker"] = nil
        package.loaded["suwayomi/ui/browse"] = nil
        package.loaded["suwayomi/client/library"] = nil
        package.loaded["suwayomi/client"] = nil
        package.loaded["suwayomi/ui/list_menu"] = nil
    end)

    describe("GraphQL query builder", function()
        local queries

        before_each(function()
            queries = require("suwayomi/api/queries")
        end)

        it("builds library query without category filter by default", function()
            local payload = json.decode(queries._buildLibraryMangaQuery({ offset = 0, first = 50 }))
            assert.is_table(payload)
            assert.is_table(payload.variables)
            assert.is_table(payload.variables.filter)
            assert.is_nil(payload.variables.filter.categoryId)
        end)

        it("builds library query filtering for default category with isNull: true", function()
            local payload = json.decode(queries._buildLibraryMangaQuery({ offset = 0, first = 50, default_category = true }))
            assert.is_table(payload)
            assert.is_table(payload.variables)
            assert.is_table(payload.variables.filter)
            assert.is_table(payload.variables.filter.categoryId)
            assert.is_true(payload.variables.filter.categoryId.isNull)
            assert.is_nil(payload.variables.filter.categoryId["in"])
        end)

        it("builds library query filtering for positive category IDs with in filter", function()
            local payload = json.decode(queries._buildLibraryMangaQuery({
                offset = 0,
                first = 50,
                category_ids = { "5", 2, "10", 0, -1, "invalid" },
            }))
            assert.is_table(payload)
            assert.is_table(payload.variables)
            assert.is_table(payload.variables.filter)
            assert.is_table(payload.variables.filter.categoryId)
            assert.is_nil(payload.variables.filter.categoryId.isNull)
            -- 0, -1, invalid filtered out; 2, 5, 10 sorted
            assert.are.same({ 2, 5, 10 }, payload.variables.filter.categoryId["in"])
        end)
    end)

    describe("Settings normalization and cache scoping", function()
        local settings

        before_each(function()
            settings = require("suwayomi/settings")
            settings:setStore(require("spec/support/checked_queue_settings")():getStore())
        end)

        it("normalizes category filter array", function()
            assert.is_nil(settings:normalizeLibraryCategoryFilter(nil))
            assert.is_nil(settings:normalizeLibraryCategoryFilter({}))
            assert.is_nil(settings:normalizeLibraryCategoryFilter({ "invalid", -1 }))

            -- Retains "0" and positive integers sorted numerically
            local normalized = settings:normalizeLibraryCategoryFilter({ 12, "0", 3, "5", "0", 3 })
            assert.are.same({ "0", "3", "5", "12" }, normalized)
        end)

        it("persists and isolates category filter by endpoint scope", function()
            local creds_a = { server_url = "https://server-a.example" }
            local creds_b = { server_url = "https://server-b.example" }

            assert.is_nil(settings:loadLibraryCategoryFilter(creds_a))

            local saved = settings:saveLibraryCategoryFilter(creds_a, { "1", "2" })
            assert.is_table(saved)
            assert.are.same({ "1", "2" }, settings:loadLibraryCategoryFilter(creds_a))
            assert.is_nil(settings:loadLibraryCategoryFilter(creds_b))

            -- Clearing filter resets to nil
            assert.is_nil(settings:saveLibraryCategoryFilter(creds_a, nil))
            assert.is_nil(settings:loadLibraryCategoryFilter(creds_a))
        end)

        it("validates category filter matching on library cache load", function()
            local creds = { server_url = "https://server.example" }

            -- Cache saved with no filter (All categories)
            local listing_all = {
                manga = { { id = 1, title = "Manga 1" } },
                categories = { { id = 1, name = "Cat 1" } },
            }
            local saved_cache = settings:saveLibraryCache(creds, listing_all)
            assert.is_table(saved_cache)

            -- Loads when no filter is active
            local loaded = settings:loadLibraryCache(creds)
            assert.truthy(loaded)
            assert.are.equal(1, #loaded.manga)

            -- Rejected when a category filter is active
            assert.is_table(settings:saveLibraryCategoryFilter(creds, { "1" }))
            assert.is_nil(settings:loadLibraryCache(creds))

            -- Save cache with matching filter
            local listing_filtered = {
                manga = { { id = 1, title = "Manga 1" } },
                categories = { { id = 1, name = "Cat 1" } },
                category_filter = { "1" },
            }
            assert.is_table(settings:saveLibraryCache(creds, listing_filtered))

            loaded = settings:loadLibraryCache(creds)
            assert.truthy(loaded)
            assert.are.same({ "1" }, loaded.category_filter)

            -- Changing filter invalidates loaded cache
            assert.is_table(settings:saveLibraryCategoryFilter(creds, { "1", "2" }))
            assert.is_nil(settings:loadLibraryCache(creds))

            -- Full categories can still be loaded via loadLibraryCategories
            local categories = settings:loadLibraryCategories(creds)
            assert.truthy(categories)
            assert.are.equal(1, #categories)
            assert.are.equal("Cat 1", categories[1].name)
        end)
    end)

    describe("Request worker filtered library snapshot", function()
        local RequestWorker

        before_each(function()
            RequestWorker = require("suwayomi/network/request_worker")
        end)

        it("handles fetch_categories action", function()
            local SuwayomiAPI = require("suwayomi/api")
            local prev_fetch = SuwayomiAPI.fetchCategories
            SuwayomiAPI.fetchCategories = function()
                return {
                    ok = true,
                    categories = {
                        { id = "0", name = "Default", order = 0 },
                        { id = "1", name = "Action", order = 1 },
                    },
                }
            end

            local result = RequestWorker:run(
                { server_url = "https://server.example" },
                { action = "fetch_categories" }
            )

            SuwayomiAPI.fetchCategories = prev_fetch

            assert.is_true(result.ok)
            assert.are.equal(2, #result.categories)
            assert.are.equal("Default", result.categories[1].name)
        end)

        it("returns empty snapshot with no_matching_categories when none match server", function()
            local SuwayomiAPI = require("suwayomi/api")
            local prev_fetch = SuwayomiAPI.fetchCategories
            SuwayomiAPI.fetchCategories = function()
                return {
                    ok = true,
                    categories = {
                        { id = "5", name = "Comedy", order = 1 },
                    },
                }
            end

            local result = RequestWorker:run(
                { server_url = "https://server.example" },
                {
                    action = "fetch_library_snapshot",
                    category_filter = { "1", "2" },
                }
            )

            SuwayomiAPI.fetchCategories = prev_fetch

            assert.is_true(result.ok)
            assert.is_true(result.no_matching_categories)
            assert.are.same({}, result.manga)
            assert.are.equal(1, #result.categories)
            assert.are.same({ "1", "2" }, result.category_filter)
        end)

        it("merges two passes and deduplicates when Default and other categories are selected", function()
            local SuwayomiAPI = require("suwayomi/api")
            local prev_fetch = SuwayomiAPI.fetchCategories
            local prev_manga = SuwayomiAPI.fetchLibraryManga

            SuwayomiAPI.fetchCategories = function()
                return {
                    ok = true,
                    categories = {
                        { id = "0", name = "Default", order = 0 },
                        { id = "1", name = "Action", order = 1 },
                    },
                }
            end

            local passes_received = {}
            SuwayomiAPI.fetchLibraryManga = function(_, query_options)
                table.insert(passes_received, query_options)
                if query_options.default_category then
                    return {
                        ok = true,
                        total_count = 2,
                        has_next_page = false,
                        arrivals_supported = true,
                        manga = {
                            { id = "101", title = "Manga In Both" },
                            { id = "102", title = "Manga In Default" },
                        },
                    }
                else
                    return {
                        ok = true,
                        total_count = 2,
                        has_next_page = false,
                        arrivals_supported = true,
                        manga = {
                            { id = "101", title = "Manga In Both" },
                            { id = "103", title = "Manga In Action" },
                        },
                    }
                end
            end

            local result = RequestWorker:run(
                { server_url = "https://server.example" },
                {
                    action = "fetch_library_snapshot",
                    category_filter = { "0", "1" },
                }
            )

            SuwayomiAPI.fetchCategories = prev_fetch
            SuwayomiAPI.fetchLibraryManga = prev_manga

            assert.is_true(result.ok)
            assert.are.equal(2, #passes_received)
            -- Deduplicated to 3 manga (101, 102, 103)
            assert.are.equal(3, #result.manga)
            local titles = {}
            for _, m in ipairs(result.manga) do
                titles[m.title] = true
            end
            assert.is_true(titles["Manga In Both"])
            assert.is_true(titles["Manga In Default"])
            assert.is_true(titles["Manga In Action"])
        end)

        it("rejects duplicate manga ID within a single pass", function()
            local SuwayomiAPI = require("suwayomi/api")
            local prev_fetch = SuwayomiAPI.fetchCategories
            local prev_manga = SuwayomiAPI.fetchLibraryManga

            SuwayomiAPI.fetchCategories = function()
                return {
                    ok = true,
                    categories = { { id = "1", name = "Action", order = 1 } },
                }
            end

            SuwayomiAPI.fetchLibraryManga = function()
                return {
                    ok = true,
                    total_count = 2,
                    has_next_page = false,
                    arrivals_supported = true,
                    manga = {
                        { id = "101", title = "Manga Dupe" },
                        { id = "101", title = "Manga Dupe" },
                    },
                }
            end

            local result = RequestWorker:run(
                { server_url = "https://server.example" },
                {
                    action = "fetch_library_snapshot",
                    category_filter = { "1" },
                }
            )

            SuwayomiAPI.fetchCategories = prev_fetch
            SuwayomiAPI.fetchLibraryManga = prev_manga

            assert.is_false(result.ok)
            assert.are.equal("duplicate_manga_id", result.failure_reason)
        end)
    end)

    describe("BrowseUI showCategoriesToLoadMenu", function()
        local BrowseUI

        before_each(function()
            BrowseUI = require("suwayomi/ui/browse")
        end)

        it("renders categories menu and toggles selections", function()
            local applied_filter
            local categories = {
                { id = "0", name = "Default", manga_count = 5 },
                { id = "1", name = "Action", manga_count = 10 },
                { id = "2", name = "Romance", manga_count = 0 },
            }

            local menu = BrowseUI.showCategoriesToLoadMenu({
                categories = categories,
                current_filter = { "1" },
                on_apply = function(selected_ids)
                    applied_filter = selected_ids
                end,
            })

            assert.is_table(menu)
            local items = menu.item_table
            -- 1: All categories
            -- 2: Default (0)
            -- 3: Action (1) [checked]
            -- 4: Romance (2)
            assert.are.equal(4, #items)
            assert.is_false(items[1].checked)
            assert.is_false(items[2].checked)
            assert.is_true(items[3].checked)
            assert.is_false(items[4].checked)

            -- Tap Romance to toggle it on
            items[4].callback()
            items = menu.item_table
            assert.is_true(items[3].checked)
            assert.is_true(items[4].checked)

            -- Apply saves {"1", "2"}
            menu.apply()
            assert.are.same({ "1", "2" }, applied_filter)

            -- Tap All categories: clears filter
            items[1].callback()
            items = menu.item_table
            assert.is_true(items[1].checked)
            assert.is_false(items[2].checked)
            assert.is_false(items[3].checked)
            assert.is_false(items[4].checked)

            menu.apply()
            assert.is_nil(applied_filter)
        end)

        it("reverts to All categories when all items are deselected", function()
            local applied_filter
            local categories = {
                { id = "1", name = "Action" },
            }

            local menu = BrowseUI.showCategoriesToLoadMenu({
                categories = categories,
                current_filter = { "1" },
                on_apply = function(selected_ids)
                    applied_filter = selected_ids
                end,
            })

            local items = menu.item_table
            assert.is_true(items[2].checked)

            -- Deselect the only category
            items[2].callback()
            items = menu.item_table
            assert.is_true(items[1].checked) -- All categories checked
            assert.is_false(items[2].checked)

            menu.apply()
            assert.is_nil(applied_filter)
        end)
    end)

    describe("Library client category choices and subtitle indicator", function()
        local SuwayomiClient

        before_each(function()
            SuwayomiClient = require("suwayomi/client")
        end)

        it("computes effective categories from filter", function()
            local client = SuwayomiClient:new({
                settings = require("suwayomi/settings"),
                plugin = {},
                ui = require("suwayomi/ui"),
            })
            local all = {
                { id = "0", name = "Default" },
                { id = "1", name = "Action" },
                { id = "2", name = "Romance" },
            }

            -- No filter returns all
            assert.are.same(all, client:getEffectiveLibraryCategories({}, all))

            -- Filter restricts
            local effective = client:getEffectiveLibraryCategories({ category_filter = { "0", "2" } }, all)
            assert.are.equal(2, #effective)
            assert.are.equal("Default", effective[1].name)
            assert.are.equal("Romance", effective[2].name)
        end)

        it("includes All manga only when 2 or more effective categories exist", function()
            local client = SuwayomiClient:new({
                settings = require("suwayomi/settings"),
                plugin = {},
                ui = require("suwayomi/ui"),
            })
            local two_categories = {
                { id = "1", name = "Action" },
                { id = "2", name = "Romance" },
            }

            local choices_two = client:buildLibraryCategoryChoices(two_categories)
            assert.are.equal(3, #choices_two)
            assert.are.equal("All manga", choices_two[1].name)

            local one_category = {
                { id = "1", name = "Action" },
            }
            local choices_one_filtered = client:buildLibraryCategoryChoices(one_category, true)
            assert.are.equal(1, #choices_one_filtered)
            assert.are.equal("1", choices_one_filtered[1].id)

            local choices_one_unfiltered = client:buildLibraryCategoryChoices(one_category, false)
            assert.are.equal(2, #choices_one_unfiltered)
            assert.are.equal("All manga", choices_one_unfiltered[1].name)
        end)
    end)

    describe("SuwayomiClient showCategoriesToLoad", function()
        local function makeHarness(options)
            options = options or {}
            local settings = require("suwayomi/settings")
            local store = require("spec/support/checked_queue_settings")():getStore()
            settings:setStore(store)
            local credentials = { server_url = "https://server.example" }
            settings:save(credentials)
            if options.initial_filter ~= nil then
                settings:saveLibraryCategoryFilter(credentials, options.initial_filter)
            end
            if options.cached_categories then
                settings:saveLibraryCache(credentials, {
                    manga = {},
                    categories = options.cached_categories,
                })
            end

            local messages = {}
            local started_jobs = {}
            local tracked_screens = {}
            local opened_picker
            local updated_menus = 0
            local plugin = {
                suwayomi_host_retired = false,
                showMessage = function(_, message)
                    messages[#messages + 1] = message
                end,
                isSuwayomiScreenActive = function()
                    return true
                end,
            }
            local ui = {
                showCategoriesToLoadMenu = function(menu_options)
                    opened_picker = menu_options
                    return menu_options
                end,
                updateLibraryCategoryMenu = function()
                    updated_menus = updated_menus + 1
                end,
            }
            local SuwayomiClient = require("suwayomi/client")
            local client = SuwayomiClient:new({
                settings = settings,
                plugin = plugin,
                ui = ui,
            })
            client.getNetworkRequestJob = function()
                return {
                    start = function(job_options)
                        if options.start_error then
                            error(options.start_error)
                        end
                        if options.start_inactive then
                            return nil
                        end
                        local job = { options = job_options }
                        started_jobs[#started_jobs + 1] = job
                        return job
                    end,
                    cancel = function() end,
                }
            end
            client.getTitleBarMenuOptions = function(_, title_options)
                return title_options
            end
            client.trackScreen = function(_, name, widget)
                tracked_screens[#tracked_screens + 1] = { name = name, widget = widget }
            end
            local session = {
                credentials = credentials,
                scope = settings:normalizeEndpointScope(credentials.server_url),
                category_filter = options.initial_filter,
                listing = {
                    manga = {},
                    categories = options.cached_categories or {},
                },
                category_menu = { id = "library-categories" },
            }
            client.library_session = session

            return {
                client = client,
                settings = settings,
                store = store,
                credentials = credentials,
                session = session,
                messages = messages,
                started_jobs = started_jobs,
                tracked_screens = tracked_screens,
                getPicker = function()
                    return opened_picker
                end,
                getUpdatedMenus = function()
                    return updated_menus
                end,
            }
        end

        it("fetches categories, saves filter changes, and refreshes the active library session", function()
            local h = makeHarness({ initial_filter = { "1" } })
            local extra_calls = {}

            h.client:showCategoriesToLoad(h.session, {
                on_apply = function(selected_ids, changed)
                    extra_calls[#extra_calls + 1] = { selected_ids = selected_ids, changed = changed }
                end,
            })

            assert.are.equal(1, #h.started_jobs)
            assert.are.equal("fetch_categories", h.started_jobs[1].options.request.action)

            h.started_jobs[1].options.on_finish({
                ok = true,
                categories = {
                    { id = "1", name = "Action" },
                    { id = "2", name = "Comedy" },
                },
            })

            local picker = h.getPicker()
            assert.is_table(picker)
            assert.are.same({ "1" }, picker.current_filter)
            assert.are.equal(2, #picker.categories)
            assert.are.equal("categories-to-load", h.tracked_screens[1].name)

            picker.on_apply({ "1", "2" })

            assert.are.same({ "1", "2" }, h.settings:loadLibraryCategoryFilter(h.credentials))
            assert.are.equal(2, #h.started_jobs)
            assert.are.equal("fetch_library_snapshot", h.started_jobs[2].options.request.action)
            assert.are.same({ "1", "2" }, h.started_jobs[2].options.request.category_filter)
            assert.are.same({ { selected_ids = { "1", "2" }, changed = true } }, extra_calls)
            assert.are.equal(0, #h.messages)
            assert.are.equal(1, h.getUpdatedMenus())
        end)

        it("treats clearing the filter as success even when saveLibraryCategoryFilter returns nil, nil", function()
            local h = makeHarness({ initial_filter = { "1" } })
            local extra_calls = {}

            h.client:showCategoriesToLoad(h.session, {
                on_apply = function(selected_ids, changed)
                    extra_calls[#extra_calls + 1] = { selected_ids = selected_ids, changed = changed }
                end,
            })
            h.started_jobs[1].options.on_finish({
                ok = true,
                categories = { { id = "1", name = "Action" } },
            })

            h.getPicker().on_apply(nil)

            assert.is_nil(h.settings:loadLibraryCategoryFilter(h.credentials))
            assert.are.equal(2, #h.started_jobs)
            assert.are.equal("fetch_library_snapshot", h.started_jobs[2].options.request.action)
            assert.is_nil(h.started_jobs[2].options.request.category_filter)
            assert.are.same({ { selected_ids = nil, changed = true } }, extra_calls)
            assert.are.equal(0, #h.messages)
        end)

        it("skips library refresh when the selected filter is unchanged", function()
            local h = makeHarness({ initial_filter = { "1", "2" } })
            local extra_calls = {}

            h.client:showCategoriesToLoad(h.session, {
                on_apply = function(selected_ids, changed)
                    extra_calls[#extra_calls + 1] = { selected_ids = selected_ids, changed = changed }
                end,
            })
            h.started_jobs[1].options.on_finish({
                ok = true,
                categories = {
                    { id = "1", name = "Action" },
                    { id = "2", name = "Comedy" },
                },
            })

            h.getPicker().on_apply({ "1", "2" })

            assert.are.equal(1, #h.started_jobs)
            assert.are.same({ { selected_ids = { "1", "2" }, changed = false } }, extra_calls)
            assert.are.equal(0, #h.messages)
        end)

        it("shows the save error and skips refresh when saving the filter fails", function()
            local h = makeHarness({ initial_filter = { "1" } })
            local extra_calls = {}

            h.client:showCategoriesToLoad(h.session, {
                on_apply = function(selected_ids, changed)
                    extra_calls[#extra_calls + 1] = { selected_ids = selected_ids, changed = changed }
                end,
            })
            h.started_jobs[1].options.on_finish({
                ok = true,
                categories = {
                    { id = "1", name = "Action" },
                    { id = "2", name = "Comedy" },
                },
            })

            h.store.saveKey = function()
                return nil, "write_failed"
            end

            h.getPicker().on_apply({ "2" })

            assert.are.same({ "write_failed" }, h.messages)
            assert.are.equal(1, #h.started_jobs)
            assert.are.same({}, extra_calls)
            assert.are.same({ "1" }, h.settings:loadLibraryCategoryFilter(h.credentials))
        end)

        it("falls back to cached categories when fetch fails or job launch is inactive", function()
            local cached = { { id = "3", name = "Drama" } }
            local h_fetch_fail = makeHarness({ cached_categories = cached })
            h_fetch_fail.client:showCategoriesToLoad(h_fetch_fail.session)
            h_fetch_fail.started_jobs[1].options.on_finish({ ok = false })

            assert.is_table(h_fetch_fail.getPicker())
            assert.are.same(cached, h_fetch_fail.getPicker().categories)
            assert.are.equal(0, #h_fetch_fail.messages)

            local h_inactive = makeHarness({ cached_categories = cached, start_inactive = true })
            local menu = h_inactive.client:showCategoriesToLoad(h_inactive.session)

            assert.is_table(menu)
            assert.are.same(cached, menu.categories)
            assert.are.equal(0, #h_inactive.messages)
        end)

        it("reports an error when categories cannot be fetched and no cache exists", function()
            local h_fetch_fail = makeHarness()
            h_fetch_fail.client:showCategoriesToLoad(h_fetch_fail.session)
            h_fetch_fail.started_jobs[1].options.on_finish({ ok = false })

            assert.is_nil(h_fetch_fail.getPicker())
            assert.are.same({
                "Could not load categories from server, and no cached categories are available.",
            }, h_fetch_fail.messages)

            local h_start_err = makeHarness({ start_error = "spawn_failed" })
            h_start_err.client:showCategoriesToLoad(h_start_err.session)

            assert.is_nil(h_start_err.getPicker())
            assert.are.same({
                "Could not load categories from server, and no cached categories are available.",
            }, h_start_err.messages)
        end)
    end)
end)
