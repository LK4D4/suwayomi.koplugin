package.path = "?.lua;" .. package.path

local helper = require("spec/support/suwayomi_client_spec_helper")

local LAZY_DEPENDENCIES = {
    { method = "getSubprocessJob", field = "subprocess_job", module_name = "suwayomi/subprocess/job" },
    { method = "getGlobalSearchWorker", field = "global_search_worker", module_name = "suwayomi/browse/global_search_worker" },
    { method = "getSourceFilterWorker", field = "source_filter_worker", module_name = "suwayomi/browse/source_filter_worker" },
    { method = "getSourceMangaWorker", field = "source_manga_worker", module_name = "suwayomi/browse/source_manga_worker" },
    { method = "getChapterCountWorker", field = "chapter_count_worker", module_name = "suwayomi/browse/chapter_count_worker" },
    { method = "getNetworkRequestJob", field = "network_request_job", module_name = "suwayomi/network/request_job" },
    { method = "getFFIUtil", field = "ffi_util", module_name = "ffi/util" },
    { method = "getUIManager", field = "ui_manager", module_name = "ui/uimanager" },
}

describe("suwayomi/client/runtime", function()
    local saved_preload
    local saved_loaded

    before_each(function()
        saved_preload = {}
        saved_loaded = {}
        helper.clearClientModules()
        for _, dep in ipairs(LAZY_DEPENDENCIES) do
            saved_preload[dep.module_name] = package.preload[dep.module_name]
            saved_loaded[dep.module_name] = package.loaded[dep.module_name]
            package.loaded[dep.module_name] = nil
        end
    end)

    after_each(function()
        for _, dep in ipairs(LAZY_DEPENDENCIES) do
            package.preload[dep.module_name] = saved_preload[dep.module_name]
            package.loaded[dep.module_name] = saved_loaded[dep.module_name]
        end
        helper.clearClientModules()
    end)

    it("identifies local sources by language code", function()
        local Client = require("suwayomi/client")
        local client = Client:new{}

        assert.is_falsy(client:isLocalSource(nil))
        assert.is_false(client:isLocalSource({ lang = "en" }))
        assert.is_false(client:isLocalSource({}))
        assert.is_true(client:isLocalSource({ lang = "localsourcelang" }))
    end)

    it("returns injected dependencies without requiring modules", function()
        local Client = require("suwayomi/client")
        local injected = {}
        local options = {}
        for _, dep in ipairs(LAZY_DEPENDENCIES) do
            local sentinel = { name = dep.field }
            injected[dep.field] = sentinel
            options[dep.field] = sentinel
            package.preload[dep.module_name] = function()
                error("should not require " .. dep.module_name)
            end
        end

        local client = Client:new(options)
        for _, dep in ipairs(LAZY_DEPENDENCIES) do
            assert.are.equal(injected[dep.field], client[dep.method](client))
        end
    end)

    it("lazily requires and caches dependencies on first lookup", function()
        local Client = require("suwayomi/client")
        local counts = {}
        local loaded = {}
        for _, dep in ipairs(LAZY_DEPENDENCIES) do
            counts[dep.module_name] = 0
            loaded[dep.module_name] = { name = dep.module_name }
            package.preload[dep.module_name] = function()
                counts[dep.module_name] = counts[dep.module_name] + 1
                return loaded[dep.module_name]
            end
        end

        local client = Client:new{}
        for _, dep in ipairs(LAZY_DEPENDENCIES) do
            assert.are.equal(loaded[dep.module_name], client[dep.method](client))
            package.loaded[dep.module_name] = nil
            assert.are.equal(loaded[dep.module_name], client[dep.method](client))
            assert.are.equal(1, counts[dep.module_name])
        end
    end)

    it("validates positive concurrency limits and falls back to defaults", function()
        local Client = require("suwayomi/client")

        assert.are.equal(3, Client:new{}:getGlobalSearchMaxActiveSources())
        assert.are.equal(4, Client:new{}:getChapterCountMaxActive())

        assert.are.equal(5, Client:new{ plugin = { global_search_max_active_sources = 5 } }:getGlobalSearchMaxActiveSources())
        assert.are.equal(2, Client:new{ plugin = { global_search_max_active_sources = "2" } }:getGlobalSearchMaxActiveSources())
        assert.are.equal(6, Client:new{ plugin = { chapter_count_max_active = 6 } }:getChapterCountMaxActive())
        assert.are.equal(1, Client:new{ plugin = { chapter_count_max_active = "1" } }:getChapterCountMaxActive())

        for _, invalid in ipairs({ 0, -3, "abc", 0 / 0 }) do
            assert.are.equal(3, Client:new{ plugin = { global_search_max_active_sources = invalid } }:getGlobalSearchMaxActiveSources())
            assert.are.equal(4, Client:new{ plugin = { chapter_count_max_active = invalid } }:getChapterCountMaxActive())
        end
    end)

    it("resolves poll interval and timeout fallback chains", function()
        local Client = require("suwayomi/client")
        local defaults = Client:new{}

        assert.are.equal(0.5, defaults:getGlobalSearchPollIntervalSeconds())
        assert.are.equal(15, defaults:getGlobalSearchSourceTimeoutSeconds())
        assert.are.equal(0.5, defaults:getSourceMangaPollIntervalSeconds())
        assert.are.equal(15, defaults:getSourceMangaTimeoutSeconds())
        assert.are.equal(0.5, defaults:getChapterCountPollIntervalSeconds())
        assert.are.equal(15, defaults:getChapterCountTimeoutSeconds())
        assert.are.equal(30, defaults:getNetworkRequestTimeoutSeconds())
        assert.are.equal(120, defaults:getLibraryRefreshTimeoutSeconds())

        local inherited = Client:new{
            plugin = {
                global_search_poll_interval_seconds = 0.25,
                global_search_source_timeout_seconds = 22,
                chapter_count_poll_interval_seconds = 1.5,
                chapter_count_timeout_seconds = 25,
                network_request_timeout_seconds = 45,
            },
        }
        assert.are.equal(0.25, inherited:getGlobalSearchPollIntervalSeconds())
        assert.are.equal(22, inherited:getGlobalSearchSourceTimeoutSeconds())
        assert.are.equal(0.25, inherited:getSourceMangaPollIntervalSeconds())
        assert.are.equal(22, inherited:getSourceMangaTimeoutSeconds())
        assert.are.equal(1.5, inherited:getChapterCountPollIntervalSeconds())
        assert.are.equal(25, inherited:getChapterCountTimeoutSeconds())
        assert.are.equal(45, inherited:getNetworkRequestTimeoutSeconds())
        assert.are.equal(45, inherited:getLibraryRefreshTimeoutSeconds())

        local overridden = Client:new{
            plugin = {
                global_search_poll_interval_seconds = 0.25,
                global_search_source_timeout_seconds = 22,
                source_manga_poll_interval_seconds = 0.1,
                source_manga_timeout_seconds = 9,
                network_request_timeout_seconds = 45,
                library_refresh_timeout_seconds = 90,
            },
        }
        assert.are.equal(0.1, overridden:getSourceMangaPollIntervalSeconds())
        assert.are.equal(9, overridden:getSourceMangaTimeoutSeconds())
        assert.are.equal(90, overridden:getLibraryRefreshTimeoutSeconds())
    end)
end)
