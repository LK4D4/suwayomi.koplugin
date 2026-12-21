package.path = "?.lua;" .. package.path

describe("suwayomi/browse/extension_worker", function()
    local original_io_open
    local original_os_rename
    local original_os_remove
    local files

    local function install_file_mock()
        original_io_open = io.open
        original_os_rename = os.rename
        original_os_remove = os.remove
        files = {}

        io.open = function(path, mode)
            if tostring(path):match("extension") then
                if mode == "w" then
                    local chunks = {}
                    return {
                        write = function(_, ...)
                            for _, chunk in ipairs({...}) do
                                table.insert(chunks, chunk)
                            end
                        end,
                        close = function()
                            files[path] = table.concat(chunks)
                        end,
                    }
                end

                local content = files[path]
                if not content then
                    return nil
                end
                return {
                    read = function(_, what)
                        if what == "*a" then
                            return content
                        end
                    end,
                    close = function() end,
                }
            end
            return original_io_open(path, mode)
        end

        os.rename = function(from, to)
            if tostring(from):match("extension") or tostring(to):match("extension") then
                files[to] = files[from]
                files[from] = nil
                return true
            end
            return original_os_rename(from, to)
        end

        os.remove = function(path)
            if tostring(path):match("extension") then
                files[path] = nil
                return true
            end
            return original_os_remove(path)
        end
    end

    before_each(function()
        install_file_mock()
        package.loaded["suwayomi/browse/extension_worker"] = nil
        package.loaded["suwayomi/api"] = nil
        package.loaded.socket = nil
    end)

    after_each(function()
        io.open = original_io_open
        os.rename = original_os_rename
        os.remove = original_os_remove
        package.loaded["suwayomi/browse/extension_worker"] = nil
        package.loaded["suwayomi/api"] = nil
        package.loaded.socket = nil
        package.preload["suwayomi/api"] = nil
        package.preload.socket = nil
    end)

    it("fetches extensions directly via fetchExtensions without calling queryExtensions", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return { ok = true, extensions = {} }
                end,
                fetchExtensions = function(credentials)
                    table.insert(calls, "fetchExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex" },
                        },
                        server_url = credentials.server_url,
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "fetch",
        }, "/settings/extensions.json")

        assert.is_true(result.ok)
        assert.are.equal("fetch", result.action)
        assert.are.same({ "fetchExtensions" }, calls)
        assert.are.equal("pkg.mangadex", result.extensions[1].pkg_name)
        assert.are.same(result, worker:readResult("/settings/extensions.json"))
    end)

    it("writes normalized error results when fetch throws", function()
        package.preload["suwayomi/api"] = function()
            return {
                fetchExtensions = function()
                    error("extension fetch exploded")
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "fetch",
        }, "/settings/extensions_fetch_error.json")

        assert.is_false(result.ok)
        assert.are.equal("fetch", result.action)
        assert.truthy(result.error:match("extension fetch exploded"))
        assert.are.same({}, result.extensions)
        assert.are.same({}, result.sources)
        assert.are.same(result, worker:readResult("/settings/extensions_fetch_error.json"))
    end)

    it("writes normalized error results when update throws", function()
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function()
                    error("install exploded")
                end,
                fetchSources = function()
                    return { ok = true, sources = {} }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "install",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_install_error.json")

        assert.is_false(result.ok)
        assert.are.equal("install", result.action)
        assert.truthy(result.error:match("install exploded"))
        assert.are.same({}, result.extensions)
        assert.are.same({}, result.sources)
        assert.are.same(result, worker:readResult("/settings/extensions_install_error.json"))
    end)

    it("loads stored extensions via queryExtensions without calling fetchExtensions", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                queryExtensions = function(credentials)
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex" },
                        },
                        server_url = credentials.server_url,
                    }
                end,
                fetchExtensions = function()
                    table.insert(calls, "fetchExtensions")
                    return { ok = true, extensions = {} }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "load",
        }, "/settings/extensions_load.json")

        assert.is_true(result.ok)
        assert.are.equal("load", result.action)
        assert.are.same({ "queryExtensions" }, calls)
        assert.are.equal("pkg.mangadex", result.extensions[1].pkg_name)
        assert.are.same(result, worker:readResult("/settings/extensions_load.json"))
    end)

    it("falls back once to fetchExtensions when load returns an empty stored list", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return { ok = true, extensions = {} }
                end,
                fetchExtensions = function()
                    table.insert(calls, "fetchExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex" },
                        },
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "load",
        }, "/settings/extensions_load_empty.json")

        assert.is_true(result.ok)
        assert.are.equal("load", result.action)
        assert.are.same({ "queryExtensions", "fetchExtensions" }, calls)
        assert.are.equal("pkg.mangadex", result.extensions[1].pkg_name)
    end)

    it("falls back once to fetchExtensions when load hits an extensions schema error", function()
        for _, query_result in ipairs({
            { ok = false, schema_error = true, error = "Unsupported query" },
            { ok = false, error = 'Cannot query field "extensions" on type "Query"' },
            { ok = false, error = "Validation error (FieldUndefined@[extensions]) : Field 'extensions' is undefined" },
        }) do
            local calls = {}
            package.loaded["suwayomi/browse/extension_worker"] = nil
            package.loaded["suwayomi/api"] = nil
            package.preload["suwayomi/api"] = function()
                return {
                    queryExtensions = function()
                        table.insert(calls, "queryExtensions")
                        return query_result
                    end,
                    fetchExtensions = function()
                        table.insert(calls, "fetchExtensions")
                        return {
                            ok = true,
                            extensions = {
                                { pkg_name = "pkg.fallback", name = "Fallback" },
                            },
                        }
                    end,
                }
            end

            local worker = require("suwayomi/browse/extension_worker")
            local result = worker:run({ server_url = "https://suwayomi.example" }, {
                action = "load",
            }, "/settings/extensions_load_schema_fallback.json")

            assert.is_true(result.ok)
            assert.are.equal("load", result.action)
            assert.are.same({ "queryExtensions", "fetchExtensions" }, calls)
            assert.are.equal("pkg.fallback", result.extensions[1].pkg_name)
        end
    end)

    it("does not fall back to fetchExtensions on non-schema queryExtensions errors", function()
        for _, query_result in ipairs({
            { ok = false, error = "Connection timed out." },
            { ok = false, error = 'Cannot query field "iconUrl" on type "Extension"' },
        }) do
            local calls = {}
            package.loaded["suwayomi/browse/extension_worker"] = nil
            package.loaded["suwayomi/api"] = nil
            package.preload["suwayomi/api"] = function()
                return {
                    queryExtensions = function()
                        table.insert(calls, "queryExtensions")
                        return query_result
                    end,
                    fetchExtensions = function()
                        table.insert(calls, "fetchExtensions")
                        return { ok = true, extensions = {} }
                    end,
                }
            end

            local worker = require("suwayomi/browse/extension_worker")
            local result = worker:run({ server_url = "https://suwayomi.example" }, {
                action = "load",
            }, "/settings/extensions_load_error.json")

            assert.is_false(result.ok)
            assert.are.equal("load", result.action)
            assert.are.equal(query_result.error, result.error)
            assert.are.same({ "queryExtensions" }, calls)
        end
    end)

    it("installs an extension, refreshes extensions via queryExtensions, and returns refreshed sources for cache update", function()
        local calls = {}
        local fetch_source_count = 0
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "MangaDex", is_installed = true },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
                        },
                    }
                end,
                fetchExtensions = function()
                    table.insert(calls, "fetchExtensions")
                    return { ok = true, extensions = {} }
                end,
                fetchSources = function()
                    fetch_source_count = fetch_source_count + 1
                    table.insert(calls, "fetchSources")
                    if fetch_source_count == 1 then
                        return {
                            ok = true,
                            sources = {},
                        }
                    end
                    return {
                        ok = true,
                        sources = {
                            { id = "source-mangadex", name = "MangaDex", lang = "en" },
                        },
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "install",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_install.json")

        assert.is_true(result.ok)
        assert.are.same({ "fetchSources", "install:pkg.mangadex", "queryExtensions", "fetchSources" }, calls)
        assert.is_true(result.updated_extension.is_installed)
        assert.are.equal("source-mangadex", result.sources[1].id)
    end)

    it("keeps install successful when extension list refresh fails but sources refresh", function()
        local calls = {}
        local fetch_source_count = 0
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "MangaDex", is_installed = true },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = false,
                        error = "Extension catalog timed out.",
                    }
                end,
                fetchSources = function()
                    fetch_source_count = fetch_source_count + 1
                    table.insert(calls, "fetchSources")
                    if fetch_source_count == 1 then
                        return {
                            ok = true,
                            sources = {},
                        }
                    end
                    return {
                        ok = true,
                        sources = {
                            { id = "source-mangadex", name = "MangaDex", lang = "en" },
                        },
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "install",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_partial_success.json")

        assert.is_true(result.ok)
        assert.is_false(result.extension_refresh_ok)
        assert.are.equal("Extension catalog timed out.", result.extension_refresh_error)
        assert.are.equal("source-mangadex", result.sources[1].id)
        assert.are.equal("pkg.mangadex", result.extensions[1].pkg_name)
        assert.are.same({ "fetchSources", "install:pkg.mangadex", "queryExtensions", "fetchSources" }, calls)
    end)

    it("retries source refresh after install until the catalog changes", function()
        local calls = {}
        local fetch_source_count = 0
        package.preload.socket = function()
            return {
                sleep = function(seconds)
                    table.insert(calls, "sleep:" .. tostring(seconds))
                end,
            }
        end
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "MangaDex", is_installed = true },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
                        },
                    }
                end,
                fetchSources = function()
                    fetch_source_count = fetch_source_count + 1
                    table.insert(calls, "fetchSources:" .. tostring(fetch_source_count))
                    if fetch_source_count < 3 then
                        return {
                            ok = true,
                            sources = {
                                { id = "source-existing", name = "Existing", lang = "en" },
                            },
                        }
                    end
                    return {
                        ok = true,
                        sources = {
                            { id = "source-existing", name = "Existing", lang = "en" },
                            { id = "source-new", name = "New Source", lang = "en" },
                        },
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "install",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_install_retry.json")

        assert.is_true(result.ok)
        assert.are.same({
            "fetchSources:1",
            "install:pkg.mangadex",
            "queryExtensions",
            "fetchSources:2",
            "sleep:0.5",
            "fetchSources:3",
        }, calls)
        assert.are.equal("source-new", result.sources[2].id)
    end)

    it("falls back to fetchExtensions after mutation only on schema error, not empty uninstall list", function()
        local update_calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(update_calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "MangaDex", is_installed = true },
                    }
                end,
                queryExtensions = function()
                    table.insert(update_calls, "queryExtensions")
                    return { ok = false, schema_error = true, error = 'Cannot query field "extensions"' }
                end,
                fetchExtensions = function()
                    table.insert(update_calls, "fetchExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
                        },
                    }
                end,
                fetchSources = function()
                    table.insert(update_calls, "fetchSources")
                    return { ok = true, sources = {} }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local updated = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_update_schema_fallback.json")

        assert.is_true(updated.ok)
        assert.are.same({ "update:pkg.mangadex", "queryExtensions", "fetchExtensions", "fetchSources" }, update_calls)

        local uninstall_calls = {}
        local uninstall_source_count = 0
        package.loaded["suwayomi/browse/extension_worker"] = nil
        package.loaded["suwayomi/api"] = nil
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(uninstall_calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "MangaDex", is_installed = false },
                    }
                end,
                queryExtensions = function()
                    table.insert(uninstall_calls, "queryExtensions")
                    return { ok = true, extensions = {} }
                end,
                fetchExtensions = function()
                    table.insert(uninstall_calls, "fetchExtensions")
                    return { ok = true, extensions = { { pkg_name = "pkg.unexpected" } } }
                end,
                fetchSources = function()
                    uninstall_source_count = uninstall_source_count + 1
                    table.insert(uninstall_calls, "fetchSources")
                    if uninstall_source_count == 1 then
                        return { ok = true, sources = { { id = "source-mangadex", name = "MangaDex", lang = "en" } } }
                    end
                    return { ok = true, sources = {} }
                end,
            }
        end

        worker = require("suwayomi/browse/extension_worker")
        local uninstalled = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "uninstall",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_uninstall_empty.json")

        assert.is_true(uninstalled.ok)
        assert.is_true(uninstalled.extension_refresh_ok)
        assert.are.same({}, uninstalled.extensions)
        assert.are.same({ "fetchSources", "uninstall:pkg.mangadex", "queryExtensions", "fetchSources" }, uninstall_calls)
    end)

    it("uninstalls an extension and refreshes extension/source state", function()
        local calls = {}
        local fetch_source_count = 0
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "MangaDex", is_installed = false },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = false },
                        },
                    }
                end,
                fetchSources = function()
                    fetch_source_count = fetch_source_count + 1
                    table.insert(calls, "fetchSources")
                    if fetch_source_count == 1 then
                        return {
                            ok = true,
                            sources = {
                                { id = "source-mangadex", name = "MangaDex", lang = "en" },
                            },
                        }
                    end
                    return {
                        ok = true,
                        sources = {},
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "uninstall",
            pkg_name = "pkg.mangadex",
        }, "/settings/extensions_uninstall.json")

        assert.is_true(result.ok)
        assert.are.same({ "fetchSources", "uninstall:pkg.mangadex", "queryExtensions", "fetchSources" }, calls)
        assert.is_false(result.updated_extension.is_installed)
        assert.are.equal(0, #result.sources)
    end)

    it("updates all deduplicated extensions sequentially and refreshes stored extensions and sources once on full success", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = pkg_name, is_installed = true, has_update = false },
                    }
                end,
                updateExtensions = function()
                    error("updateExtensions must not be called")
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.alpha", name = "Alpha", is_installed = true, has_update = false },
                            { pkg_name = "pkg.beta", name = "Beta", is_installed = true, has_update = false },
                        },
                    }
                end,
                fetchExtensions = function()
                    error("fetchExtensions must not be called when queryExtensions succeeds")
                end,
                fetchSources = function()
                    table.insert(calls, "fetchSources")
                    return {
                        ok = true,
                        sources = {
                            { id = "s1", name = "Alpha Source" },
                            { id = "s2", name = "Beta Source" },
                        },
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { " pkg.alpha ", "", "pkg.beta", "pkg.alpha" },
            display_names = { ["pkg.alpha"] = "Alpha", ["pkg.beta"] = "Beta" },
        }, "/settings/extensions_update_all_ok.json")

        assert.is_true(result.ok)
        assert.are.equal("update_all", result.action)
        assert.are.equal(2, result.requested_count)
        assert.are.same({ "pkg.alpha", "pkg.beta" }, result.updated_pkg_names)
        assert.are.same({}, result.failed)
        assert.is_true(result.extension_refresh_ok)
        assert.is_true(result.source_refresh_ok)
        assert.are.equal(2, #result.extensions)
        assert.are.equal(2, #result.sources)
        assert.are.same({
            "update:pkg.alpha",
            "update:pkg.beta",
            "queryExtensions",
            "fetchSources",
        }, calls)
        assert.are.same(result, worker:readResult("/settings/extensions_update_all_ok.json"))
    end)

    it("continues update_all on thrown errors and ok=false responses and records partial failures", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    if pkg_name == "pkg.throw" then
                        error("network timeout")
                    end
                    if pkg_name == "pkg.fail" then
                        return {
                            ok = false,
                            error = "HTTP 500",
                        }
                    end
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = "Good Ext", is_installed = true, has_update = false },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.good", name = "Good Ext", is_installed = true, has_update = false },
                        },
                    }
                end,
                fetchExtensions = function()
                    error("fetchExtensions must not be called when queryExtensions succeeds")
                end,
                fetchSources = function()
                    table.insert(calls, "fetchSources")
                    return {
                        ok = true,
                        sources = {
                            { id = "s-good", name = "Good Source" },
                        },
                    }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { "pkg.throw", "pkg.good", "pkg.fail" },
            display_names = { ["pkg.throw"] = "Throw Ext", ["pkg.good"] = "Good Ext", ["pkg.fail"] = "Fail Ext" },
        }, "/settings/extensions_update_all_partial.json")

        assert.is_true(result.ok)
        assert.are.equal(3, result.requested_count)
        assert.are.same({ "pkg.good" }, result.updated_pkg_names)
        assert.are.equal(2, #result.failed)
        assert.are.equal("pkg.throw", result.failed[1].pkg_name)
        assert.are.equal("Throw Ext", result.failed[1].name)
        assert.truthy(result.failed[1].error:match("network timeout"))
        assert.are.same({
            pkg_name = "pkg.fail",
            name = "Fail Ext",
            error = "HTTP 500",
        }, result.failed[2])
        assert.are.same({
            "update:pkg.throw",
            "update:pkg.good",
            "update:pkg.fail",
            "queryExtensions",
            "fetchSources",
        }, calls)
        assert.are.same(result, worker:readResult("/settings/extensions_update_all_partial.json"))
    end)

    it("falls back to fetchExtensions after update_all only on queryExtensions schema error", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = pkg_name, is_installed = true, has_update = false },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return { ok = false, schema_error = true, error = 'Cannot query field "extensions"' }
                end,
                fetchExtensions = function()
                    table.insert(calls, "fetchExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.alpha", name = "Alpha", is_installed = true, has_update = false },
                            { pkg_name = "pkg.beta", name = "Beta", is_installed = true, has_update = false },
                        },
                    }
                end,
                fetchSources = function()
                    table.insert(calls, "fetchSources")
                    return { ok = true, sources = {} }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { "pkg.alpha", "pkg.beta" },
        }, "/settings/extensions_update_all_schema_fallback.json")

        assert.is_true(result.ok)
        assert.is_true(result.extension_refresh_ok)
        assert.are.equal(2, #result.extensions)
        assert.are.same({
            "update:pkg.alpha",
            "update:pkg.beta",
            "queryExtensions",
            "fetchExtensions",
            "fetchSources",
        }, calls)
    end)

    it("retains every updated extension when update_all refresh fails without schema error", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = true,
                        extension = { pkg_name = pkg_name, name = pkg_name, is_installed = true, has_update = false },
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return { ok = false, error = "Extension catalog timed out." }
                end,
                fetchExtensions = function()
                    error("fetchExtensions must not be called on non-schema error")
                end,
                fetchSources = function()
                    table.insert(calls, "fetchSources")
                    return { ok = true, sources = {} }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { "pkg.alpha", "pkg.beta" },
        }, "/settings/extensions_update_all_refresh_fail.json")

        assert.is_true(result.ok)
        assert.is_false(result.extension_refresh_ok)
        assert.are.equal("Extension catalog timed out.", result.extension_refresh_error)
        assert.are.equal(2, #result.extensions)
        assert.are.equal("pkg.alpha", result.extensions[1].pkg_name)
        assert.are.equal("pkg.beta", result.extensions[2].pkg_name)
        assert.are.same({
            "update:pkg.alpha",
            "update:pkg.beta",
            "queryExtensions",
            "fetchSources",
        }, calls)
    end)

    it("skips source refresh and refreshes stored extensions once when every update_all item fails", function()
        local calls = {}
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function(_, pkg_name, action)
                    table.insert(calls, action .. ":" .. pkg_name)
                    return {
                        ok = false,
                        error = "APK download failed",
                    }
                end,
                queryExtensions = function()
                    table.insert(calls, "queryExtensions")
                    return {
                        ok = true,
                        extensions = {
                            { pkg_name = "pkg.one", name = "One", is_installed = true, has_update = true },
                            { pkg_name = "pkg.two", name = "Two", is_installed = true, has_update = true },
                        },
                    }
                end,
                fetchExtensions = function()
                    error("fetchExtensions must not be called when queryExtensions succeeds")
                end,
                fetchSources = function()
                    table.insert(calls, "fetchSources")
                    return { ok = true, sources = {} }
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { "pkg.one", "pkg.two" },
            display_names = { ["pkg.one"] = "One", ["pkg.two"] = "Two" },
        }, "/settings/extensions_update_all_fail.json")

        assert.is_false(result.ok)
        assert.are.equal("update_all", result.action)
        assert.are.equal(2, result.requested_count)
        assert.are.same({}, result.updated_pkg_names)
        assert.are.equal(2, #result.failed)
        assert.is_true(result.extension_refresh_ok)
        assert.is_nil(result.source_refresh_ok)
        assert.are.equal(2, #result.extensions)
        assert.are.same({}, result.sources)
        assert.are.same({
            "update:pkg.one",
            "update:pkg.two",
            "queryExtensions",
        }, calls)
    end)

    it("returns an error when update_all receives no valid package names", function()
        package.preload["suwayomi/api"] = function()
            return {
                updateExtension = function()
                    error("should not call updateExtension")
                end,
            }
        end

        local worker = require("suwayomi/browse/extension_worker")
        local result = worker:run({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { "", "   " },
        }, "/settings/extensions_update_all_empty.json")

        assert.is_false(result.ok)
        assert.are.equal("update_all", result.action)
        assert.are.equal("No extensions to update.", result.error)
        assert.are.same({}, result.updated_pkg_names)
        assert.are.same({}, result.failed)
    end)
end)
