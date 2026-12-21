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
end)
