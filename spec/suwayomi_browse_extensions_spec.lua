package.path = "?.lua;" .. package.path

local helper = require("spec/support/controller_module_spec_helper")

local ui_calls

local function resetModules()
    for _, name in ipairs({
        "suwayomi/browse/extensions",
        "suwayomi/ui/browse",
        "suwayomi/ui",
        "suwayomi/ui/list_rows",
        "suwayomi/settings",
        "suwayomi/subprocess/job",
        "suwayomi/browse/extension_worker",
        "suwayomi/i18n",
        "gettext",
        "ffi/util",
    }) do
        package.loaded[name] = nil
        package.preload[name] = nil
    end
end

local function installMarkerI18n()
    local function substitute(template, values)
        return (tostring(template):gsub("%%(%d+)", function(index)
            return tostring(values[tonumber(index)] or "")
        end))
    end

    package.preload["suwayomi/i18n"] = function()
        return {
            t = function(text)
                return "tx:" .. tostring(text)
            end,
            f = function(template, ...)
                return "tx:" .. substitute(template, { ... })
            end,
            c = function(context, text)
                return "ctx:" .. tostring(context) .. ":" .. tostring(text)
            end,
            cf = function(context, template, ...)
                return "ctx:" .. tostring(context) .. ":" .. substitute(template, { ... })
            end,
            join = function(parts, separator)
                local rendered = {}
                local source = parts or {}
                for index = 1, table.maxn(source) do
                    local part = source[index]
                    if part ~= nil and part ~= "" then
                        table.insert(rendered, tostring(part))
                    end
                end
                return table.concat(rendered, "tx:" .. tostring(separator or " "))
            end,
            count = function(count, singular, plural)
                local text = tonumber(count) == 1 and singular or plural
                return "tx:" .. substitute(text, { count })
            end,
            nf = function(count, singular, plural, ...)
                local text = tonumber(count) == 1 and singular or plural
                return "tx:" .. substitute(text, { ... })
            end,
        }
    end
end

local function stubDependencies(options)
    options = options or {}
    helper.stubControllerDependencies()
    installMarkerI18n()
    ui_calls = {}

    package.preload["suwayomi/ui"] = function()
        return {
            showExtensionsMenu = function(extensions, onSelect, menu_options)
                ui_calls.extensions_menu = {
                    extensions = extensions,
                    onSelect = onSelect,
                    options = menu_options,
                }
                return { kind = "extensions-menu" }
            end,
            updateExtensionsMenu = function(menu, extensions, onSelect, menu_options)
                ui_calls.updated_extensions_menu = {
                    menu = menu,
                    extensions = extensions,
                    onSelect = onSelect,
                    options = menu_options,
                }
            end,
            showExtensionActionMenu = function(extension, onSelect, menu_options)
                ui_calls.extension_actions = {
                    extension = extension,
                    onSelect = onSelect,
                    options = menu_options,
                }
                return { kind = "extension-actions-menu" }
            end,
            showExtensionSearchPrompt = function(query, onSearch)
                ui_calls.extension_search_prompt = {
                    query = query,
                    onSearch = onSearch,
                }
                return { kind = "extension-search-prompt" }
            end,
            showConfirm = function(confirm_options)
                ui_calls.confirm = confirm_options
                return { kind = "confirm-dialog" }
            end,
            showExtensionDetails = function(extension, details_options)
                ui_calls.extension_details = {
                    extension = extension,
                    options = details_options,
                }
                return { kind = "extension-details" }
            end,
            showLanguageMenu = function(menu_options)
                ui_calls.language_menu = {
                    options = menu_options,
                }
                return { kind = "language-menu" }
            end,
            updateLanguageMenu = function(menu, menu_options, onToggle)
                ui_calls.updated_language_menu = {
                    menu = menu,
                    options = menu_options,
                    onToggle = onToggle,
                }
            end,
        }
    end

    package.preload["suwayomi/settings"] = function()
        local settings = {
            load = function()
                if options.loadCredentials then
                    return options.loadCredentials()
                end
                return options.credentials or { server_url = "https://suwayomi.example" }
            end,
        }
        if options.loadBrowseSettings or options.browse_settings then
            settings.loadBrowseSettings = function()
                if options.loadBrowseSettings then
                    return options.loadBrowseSettings()
                end
                return options.browse_settings
            end
        end
        return settings
    end

    package.preload["suwayomi/browse/extension_worker"] = function()
        return {
            run = function() end,
            readResult = function() end,
        }
    end
end

local function loadExtensions(options)
    resetModules()
    stubDependencies(options)
    return require("suwayomi/browse/extensions")
end

local function loadExtensionsWithSubprocessStub(onStart, options, subprocess_overrides)
    resetModules()
    stubDependencies(options)
    subprocess_overrides = subprocess_overrides or {}
    package.preload["suwayomi/subprocess/job"] = function()
        return {
            buildResultPath = subprocess_overrides.buildResultPath or function()
                return "/settings/extensions.json"
            end,
            start = subprocess_overrides.start or function(start_options)
                if onStart then
                    onStart(start_options)
                end
                return start_options.active
            end,
            cancel = subprocess_overrides.cancel,
            schedulePoll = subprocess_overrides.schedulePoll or function() end,
            poll = subprocess_overrides.poll or function() end,
        }
    end
    return require("suwayomi/browse/extensions")
end

local function buildController(extension_module, overrides)
    local controller
    controller = {
        messages = {},
        saved_source_cache = nil,
        getTitleBarMenuOptions = function(_, options)
            controller.title_menu_options = options
            return { title_bar_left_icon = "appbar.menu" }
        end,
        showMessage = function(self, message)
            table.insert(self.messages, message)
        end,
        showLoadingMessage = function(_, message, dismiss_callback)
            local loading = {
                message = message,
                dismiss_callback = dismiss_callback,
            }
            controller.last_loading = loading
            return loading
        end,
        closeLoadingMessage = function(_, loading_message)
            controller.closed_loading = loading_message
        end,
        saveSourceCache = function(_, credentials, sources)
            controller.saved_source_cache = {
                credentials = credentials,
                sources = sources,
            }
        end,
    }
    for name, method in pairs(extension_module.methods) do
        controller[name] = method
    end
    for key, value in pairs(overrides or {}) do
        controller[key] = value
    end
    return controller
end

describe("suwayomi/browse/extensions", function()
    after_each(resetModules)

    it("exports plugin-bound extension management methods", function()
        local extensions = loadExtensions()

        assert(type(extensions.methods.showExtensions) == "function")
        assert(type(extensions.methods.showFetchedExtensions) == "function")
        assert(type(extensions.methods.showExtensionActions) == "function")
        assert(type(extensions.methods.startExtensionWorker) == "function")
        assert(type(extensions.methods.pollExtensionWorker) == "function")
    end)

    it("opens onboarding setup when extension credentials are missing", function()
        local extensions = loadExtensions({ credentials = { server_url = "" } })
        local controller = buildController(extensions, {
            showOnboardingSetup = function(self, options)
                self.setup_options = options
            end,
            startExtensionWorker = function()
                error("unexpected worker")
            end,
        })

        controller:showExtensions()

        assert.are.equal("tx:Set up your Suwayomi server login first.", controller.messages[#controller.messages])
        assert.is_true(controller.setup_options.first_run)
    end)

    it("renders fetched extension rows with refresh action", function()
        local extensions = loadExtensions()
        local started
        local controller = buildController(extensions, {
            startExtensionWorker = function(_, credentials, request)
                started = {
                    credentials = credentials,
                    request = request,
                }
            end,
        })

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex" },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        assert.are.equal("pkg.mangadex", ui_calls.extensions_menu.extensions[1].pkg_name)
        assert.are.equal("search_extensions", controller.title_menu_options.actions[1].id)
        assert.are.equal("refresh_extensions", controller.title_menu_options.actions[2].id)
        assert.are.equal("ctx:extension action:Search extensions", controller.title_menu_options.actions[1].text)
        assert.are.equal("tx:Refresh extension list", controller.title_menu_options.actions[2].text)
        assert.are.equal("tx:Suwayomi Extensions", controller.title_menu_options.title)
        controller.title_menu_options.onSelect(controller.title_menu_options.actions[2])
        assert.are.equal("fetch", started.request.action)
    end)

    it("filters fetched extensions from title menu search and clears the query", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions, {
            getSourceLanguageFilterSet = function()
                return { en = true, vi = true }
            end,
        })

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.akuma", name = "Akuma", lang = "en", is_installed = true },
                { pkg_name = "pkg.buondua", name = "Buon Dua", lang = "vi", is_installed = false },
                { pkg_name = "pkg.comick", name = "Comick", lang = "all", has_update = true },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        assert.are.equal("search_extensions", controller.title_menu_options.actions[1].id)
        controller.title_menu_options.onSelect({ id = "search_extensions" })
        assert.are.equal("", ui_calls.extension_search_prompt.query)

        ui_calls.extension_search_prompt.onSearch(" buon ")

        assert.are.equal("buon", controller.current_extension_search_query)
        assert.are.equal("pkg.buondua", ui_calls.updated_extensions_menu.extensions[1].pkg_name)
        assert.are.equal(1, #ui_calls.updated_extensions_menu.extensions)
        assert.are.equal("clear_extension_search", controller.title_menu_options.actions[2].id)
        assert.are.equal("ctx:extension action:Search extensions: buon", controller.title_menu_options.actions[1].text)
        assert.are.equal("ctx:extension action:Clear search: buon", controller.title_menu_options.actions[2].text)
        assert.are.equal("tx:No matching extensions", ui_calls.updated_extensions_menu.options.empty_text)

        controller.title_menu_options.onSelect({ id = "clear_extension_search" })

        assert.are.equal("", controller.current_extension_search_query)
        assert.are.equal(3, #ui_calls.updated_extensions_menu.extensions)
        assert.are.equal("search_extensions", controller.title_menu_options.actions[1].id)
        assert.are.equal("refresh_extensions", controller.title_menu_options.actions[2].id)
    end)

    it("keeps the tracked extensions screen current after search updates", function()
        local extensions = loadExtensions()
        local tracked = {}
        local controller = buildController(extensions, {
            trackSuwayomiScreen = function(_, route_id, menu)
                table.insert(tracked, {
                    route_id = route_id,
                    menu = menu,
                })
            end,
        })

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("quartz")

        controller.title_menu_options.onSelect({ id = "clear_extension_search" })

        assert.are.equal(3, #tracked)
        assert.are.equal("browse-extensions", tracked[1].route_id)
        assert.are.equal(tracked[1].menu, tracked[2].menu)
        assert.are.equal(tracked[1].menu, tracked[3].menu)
    end)

    it("clears active extension search on first close and resets query when menu closes", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("quartz")

        assert.is_function(ui_calls.updated_extensions_menu.options.on_close)
        assert.is_true(ui_calls.updated_extensions_menu.options.on_close())
        assert.are.equal("", controller.current_extension_search_query)
        assert.are.equal(2, #ui_calls.updated_extensions_menu.extensions)
        assert.is_nil(ui_calls.updated_extensions_menu.options.on_close)
        assert.is_not_nil(controller.current_extensions_menu)

        ui_calls.updated_extensions_menu.options.close_callback()
        assert.is_nil(controller.current_extensions_menu)
        assert.is_nil(controller.current_extension_search_query)
    end)

    it("clears stale search query when Extensions menu closes directly and ignores replaced menus", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        local first_close_callback = ui_calls.extensions_menu.options.close_callback
        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("quartz")

        local replacement_menu = { kind = "replacement-menu" }
        controller.current_extensions_menu = replacement_menu
        first_close_callback()
        assert.are.equal(replacement_menu, controller.current_extensions_menu)
        assert.are.equal("quartz", controller.current_extension_search_query)

        controller.current_extensions_menu = ui_calls.updated_extensions_menu.menu
        ui_calls.updated_extensions_menu.options.close_callback()
        assert.is_nil(controller.current_extensions_menu)
        assert.is_nil(controller.current_extension_search_query)
    end)

    it("keeps searched extension visible and focused after install moves it to installed", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("quartz")

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Installing extension..." },
        }, {
            ok = true,
            action = "install",
            updated_extension = { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = true },
            sources = {
                { id = "source-quartz", name = "Quartz Node" },
            },
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = true },
            },
        })

        assert.are.equal("quartz", controller.current_extension_search_query)
        assert.are.equal("pkg.quartz", ui_calls.updated_extensions_menu.extensions[1].pkg_name)
        assert.are.equal("pkg.quartz", ui_calls.updated_extensions_menu.options.focus_extension_pkg_name)
        assert.is_true(ui_calls.updated_extensions_menu.options.show_empty_extension_sections)
    end)

    it("keeps searched extension visible and focused after uninstall moves it to available", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = true },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("quartz")

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Uninstalling extension..." },
        }, {
            ok = true,
            action = "uninstall",
            updated_extension = { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            sources = {},
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            },
        })

        assert.are.equal("quartz", controller.current_extension_search_query)
        assert.are.equal("pkg.quartz", ui_calls.updated_extensions_menu.extensions[1].pkg_name)
        assert.are.equal("pkg.quartz", ui_calls.updated_extensions_menu.options.focus_extension_pkg_name)
        assert.is_nil(ui_calls.updated_extensions_menu.options.itemnumber)
        assert.is_true(ui_calls.updated_extensions_menu.options.show_empty_extension_sections)
    end)

    it("does not jump to an uninstalled extension in the unfiltered list", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = true },
                { pkg_name = "pkg.fallback", name = "Fallback", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Uninstalling extension..." },
        }, {
            ok = true,
            action = "uninstall",
            updated_extension = { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
            sources = {},
            extensions = {
                { pkg_name = "pkg.orchid", name = "Orchid Gate", is_installed = true },
                { pkg_name = "pkg.quartz", name = "Quartz Node", is_installed = false },
                { pkg_name = "pkg.fallback", name = "Fallback", is_installed = false },
            },
        })

        assert.is_nil(ui_calls.updated_extensions_menu.options.focus_extension_pkg_name)
        assert.are.equal(1, ui_calls.updated_extensions_menu.options.itemnumber)
        assert.is_nil(ui_calls.updated_extensions_menu.options.show_empty_extension_sections)
    end)

    it("opens extension list loads as a new menu and resets stale search query", function()
        local extensions = loadExtensions()
        local started
        local controller = buildController(extensions, {
            current_extension_search_query = "stale",
            startExtensionWorker = function(_, credentials, request, options)
                started = {
                    credentials = credentials,
                    request = request,
                    options = options,
                }
            end,
        })

        controller:showExtensions()

        assert.is_nil(controller.current_extension_search_query)
        assert.are.equal("load", started.request.action)
        assert.is_true(started.options.force_new)
    end)

    it("shows feedback when an extension task is already running", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions, {
            extension_worker_active = { request = { action = "install" } },
        })

        local started = controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "install",
            pkg_name = "pkg.mangadex",
        })

        assert.is_false(started)
        assert.are.same({ "tx:Extension task already running." }, controller.messages)
    end)

    it("clears active extension fetch state and closes loading UI on timeout", function()
        local started_options
        local extensions = loadExtensionsWithSubprocessStub(function(options)
            started_options = options
        end)
        local controller = buildController(extensions)

        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "fetch",
        }))
        started_options.active.loading_message = { message = "Loading extensions..." }
        started_options.on_timeout(started_options.active)

        assert.is_nil(controller.extension_worker_active)
        assert.are.equal("Loading extensions...", controller.closed_loading.message)
        assert.are.same({ "tx:Extension list loading timed out." }, controller.messages)
        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "fetch",
        }))
    end)

    it("cancels extension workers and ignores late completions after plugin close", function()
        local started_options
        local canceled = {}
        local controller = buildController(loadExtensionsWithSubprocessStub(function(options)
            started_options = options
        end, nil, {
            cancel = function(active)
                table.insert(canceled, active)
                active.canceled = true
            end,
        }))
        local rendered = false
        controller.showFetchedExtensions = function()
            rendered = true
        end

        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, { action = "fetch" }))
        assert.is_true(controller:cancelExtensionWorker())
        assert.are.equal(1, #canceled)
        assert.is_nil(controller.extension_worker_active)

        controller:finishExtensionWorker(started_options.active, {
            ok = true,
            extensions = {
                { pkg_name = "pkg.late", name = "Late Extension" },
            },
        })

        assert.is_false(rendered)
    end)

    it("cancels read-only load and fetch workers from loading overlay dismiss and ignores late results", function()
        for _, action in ipairs({ "load", "fetch" }) do
            local started_options
            local canceled = {}
            local terminated = {}
            local controller = buildController(loadExtensionsWithSubprocessStub(function(options)
                started_options = options
            end, nil, {
                cancel = function(active)
                    table.insert(canceled, active)
                    active.canceled = true
                    table.insert(terminated, active)
                    if active.on_cancel then
                        active.on_cancel(active)
                    end
                end,
            }))
            local rendered = false
            controller.showFetchedExtensions = function()
                rendered = true
            end

            assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, { action = action }))
            assert.is_function(started_options.on_cancel)
            local first_active = controller.extension_worker_active
            local first_loading = controller.last_loading
            local dismiss = first_loading.dismiss_callback
            assert.is_function(dismiss)

            dismiss()

            assert.are.equal(1, #canceled)
            assert.are.equal(first_active, canceled[1])
            assert.is_true(first_active.canceled)
            assert.is_nil(controller.extension_worker_active)
            assert.are.equal(first_loading, controller.closed_loading)
            assert.is_nil(first_loading.dismiss_callback)

            -- Replacement worker cannot be canceled by a stale dismiss callback
            assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, { action = action }))
            local replacement_active = controller.extension_worker_active
            dismiss()
            assert.are.equal(replacement_active, controller.extension_worker_active)
            assert.are.equal(1, #terminated)

            -- Late result for canceled first worker never opens or updates menu
            assert.is_false(controller:finishExtensionWorker(first_active, {
                ok = true,
                action = action,
                extensions = { { pkg_name = "pkg.late", name = "Late" } },
            }))
            assert.is_false(rendered)
            assert.are.equal(replacement_active, controller.extension_worker_active)
        end
    end)

    it("does not attach a cancel callback to mutating extension workers", function()
        for _, action in ipairs({ "install", "update", "uninstall", "update_all" }) do
            local started_options
            local controller = buildController(loadExtensionsWithSubprocessStub(function(options)
                started_options = options
            end))

            assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
                action = action,
                pkg_name = "pkg.mangadex",
            }))
            assert.is_not_nil(controller.last_loading)
            assert.is_nil(controller.last_loading.dismiss_callback)
            assert.is_not_nil(started_options.active)
        end
    end)

    it("drops stale extension worker results after credentials change", function()
        local started_options
        local current_credentials = { server_url = "https://new.example" }
        local old_credentials = { server_url = "https://old.example" }
        local extensions = loadExtensionsWithSubprocessStub(function(options)
            started_options = options
        end, {
            loadCredentials = function()
                return current_credentials
            end,
        })
        local controller = buildController(extensions, {
            current_extension_credentials = current_credentials,
        })

        assert.is_true(controller:startExtensionWorker(old_credentials, {
            action = "fetch",
        }))
        started_options.active.loading_message = { message = "Loading extensions..." }
        started_options.on_finish(started_options.active, {
            ok = true,
            action = "fetch",
            extensions = {
                { pkg_name = "pkg.old", name = "Old Server Extension" },
            },
        })

        assert.is_nil(controller.extension_worker_active)
        assert.are.equal("Loading extensions...", controller.closed_loading.message)
        assert.are.equal(current_credentials, controller.current_extension_credentials)
        assert.is_nil(ui_calls.extensions_menu)
    end)

    it("uses action-aware timeout feedback for extension mutations", function()
        local started_options
        local extensions = loadExtensionsWithSubprocessStub(function(options)
            started_options = options
        end)
        local controller = buildController(extensions)

        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "install",
            pkg_name = "pkg.mangadex",
        }))
        started_options.active.loading_message = { message = "Installing extension..." }
        started_options.on_timeout(started_options.active)

        assert.is_nil(controller.extension_worker_active)
        assert.are.equal("Installing extension...", controller.closed_loading.message)
        assert.are.same({ "tx:Extension install timed out." }, controller.messages)
        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "update",
            pkg_name = "pkg.mangadex",
        }))
    end)

    it("starts install/update actions from extension action menus", function()
        local extensions = loadExtensions()
        local started
        local controller = buildController(extensions, {
            current_extension_credentials = { server_url = "https://suwayomi.example" },
            startExtensionWorker = function(_, credentials, request)
                started = {
                    credentials = credentials,
                    request = request,
                }
            end,
        })

        controller:showExtensionActions({
            pkg_name = "pkg.mangadex",
            name = "MangaDex",
            is_installed = false,
        })

        ui_calls.extension_actions.onSelect("install")

        assert.are.equal("install", started.request.action)
        assert.are.equal("pkg.mangadex", started.request.pkg_name)
        assert.are.equal("https://suwayomi.example", started.credentials.server_url)
    end)

    it("confirms before uninstalling an extension and captures credentials", function()
        local extensions = loadExtensions()
        local started
        local original_credentials = { server_url = "https://suwayomi.example" }
        local controller = buildController(extensions, {
            current_extension_credentials = original_credentials,
            startExtensionWorker = function(_, credentials, request, options)
                started = {
                    credentials = credentials,
                    request = request,
                    options = options,
                }
            end,
        })

        controller:showExtensionActions({
            pkg_name = "pkg.mangadex",
            name = "MangaDex",
            is_installed = true,
        })

        ui_calls.extension_actions.onSelect("uninstall")

        assert.is_nil(started)
        assert.is_table(ui_calls.confirm)
        assert.are.equal('tx:Uninstall "MangaDex"?', ui_calls.confirm.text)
        assert.are.equal("ctx:extension action:Uninstall", ui_calls.confirm.ok_text)
        assert.are.equal("tx:Cancel", ui_calls.confirm.cancel_text)

        controller.current_extension_credentials = { server_url = "https://changed.example" }
        ui_calls.confirm.ok_callback()

        assert.are.equal("uninstall", started.request.action)
        assert.are.equal("pkg.mangadex", started.request.pkg_name)
        assert.are.equal("https://suwayomi.example", started.credentials.server_url)
        assert.are.equal("tx:Uninstalling extension...", started.options.loading_message)
    end)

    it("opens extension details from extension action menus without starting a worker", function()
        local extensions = loadExtensions()
        local worker_called = false
        local controller = buildController(extensions, {
            current_extension_credentials = { server_url = "https://suwayomi.example" },
            startExtensionWorker = function()
                worker_called = true
            end,
        })
        local extension = {
            pkg_name = "pkg.mangadex",
            name = "MangaDex",
            lang = "en",
            is_installed = true,
        }

        controller:showExtensionActions(extension)
        ui_calls.extension_actions.onSelect("details")

        assert.is_false(worker_called)
        assert.are.equal(extension, ui_calls.extension_details.extension)
    end)

    it("uses translated fallback title for extension action menus", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions, {
            current_extension_credentials = { server_url = "https://suwayomi.example" },
        })

        controller:showExtensionActions(nil)

        assert.are.equal("ctx:extension title:Extension", controller.title_menu_options.title)
    end)

    it("passes translated fallback title through to the action dialog when extension is nil", function()
        resetModules()
        installMarkerI18n()

        local shown_dialog
        package.preload["suwayomi/ui"] = function()
            return {
                showActionMenu = function(options, onSelect)
                    shown_dialog = {
                        title = options.title,
                        actions = options.actions,
                        onSelect = onSelect,
                    }
                    return shown_dialog
                end,
            }
        end
        package.preload["suwayomi/ui/list_rows"] = function()
            return {
                getExtensionTitle = function()
                    return ""
                end,
            }
        end

        local browse_ui = require("suwayomi/ui/browse")

        browse_ui.showExtensionActionMenu(nil, function() end, {
            title = "ctx:extension title:Extension",
        })

        assert.are.equal("ctx:extension title:Extension", shown_dialog.title)
        assert.are.equal("tx:No actions available", shown_dialog.actions[1].text)
    end)

    it("updates source cache from successful install results without showing source menu", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Installing extension..." },
        }, {
            ok = true,
            action = "install",
            sources = {
                { id = "source-mangadex", name = "MangaDex" },
            },
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
            },
        })

        assert.are.equal("source-mangadex", controller.saved_source_cache.sources[1].id)
        assert.are.equal("https://suwayomi.example", controller.saved_source_cache.credentials.server_url)
        assert.are.equal("pkg.mangadex", ui_calls.extensions_menu.extensions[1].pkg_name)
        assert.are.equal("Installing extension...", controller.closed_loading.message)
    end)

    it("keeps old source cache when extension update source refresh fails", function()
        local extensions = loadExtensions()
        local refreshed_sources
        local controller = buildController(extensions, {
            current_sources_menu = { kind = "sources-menu" },
            filterSourcesByLanguage = function(_, sources)
                return sources
            end,
            showSourceList = function(_, sources, options)
                refreshed_sources = {
                    sources = sources,
                    options = options,
                }
            end,
        })
        controller.saved_source_cache = {
            credentials = { server_url = "https://suwayomi.example" },
            sources = {
                { id = "old-source", name = "Old Source" },
            },
        }

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Updating extension..." },
        }, {
            ok = true,
            action = "update",
            source_refresh_ok = false,
            source_refresh_error = "Connection timed out while waiting for Suwayomi.",
            sources = {},
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
            },
        })

        assert.are.equal("old-source", controller.saved_source_cache.sources[1].id)
        assert.is_nil(refreshed_sources)
        assert.are.equal(
            "tx:Extension update succeeded, but source refresh failed: Connection timed out while waiting for Suwayomi.",
            controller.messages[#controller.messages]
        )
        assert.are.equal("pkg.mangadex", ui_calls.extensions_menu.extensions[1].pkg_name)
        assert.are.equal("Updating extension...", controller.closed_loading.message)
    end)

    it("warns when extension action succeeds but extension list refresh fails", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Installing extension..." },
        }, {
            ok = true,
            action = "install",
            extension_refresh_ok = false,
            extension_refresh_error = "Extension catalog timed out.",
            source_refresh_ok = true,
            sources = {
                { id = "source-mangadex", name = "MangaDex" },
            },
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
            },
        })

        assert.are.equal(
            "tx:Extension install succeeded, but extension list refresh failed: Extension catalog timed out.",
            controller.messages[#controller.messages]
        )
        assert.are.equal("source-mangadex", controller.saved_source_cache.sources[1].id)
        assert.are.equal("pkg.mangadex", ui_calls.extensions_menu.extensions[1].pkg_name)
        assert.are.equal("Installing extension...", controller.closed_loading.message)
    end)

    it("translates extension refresh warning frames while keeping raw errors", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "install",
            extension_refresh_ok = false,
            extension_refresh_error = "HTTP 504 upstream timeout",
            source_refresh_ok = false,
            source_refresh_error = "worker: source refresh blew up",
            sources = {},
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
            },
        })

        assert.are.same({
            "tx:Extension install succeeded, but extension list refresh failed: HTTP 504 upstream timeout",
            "tx:Extension install succeeded, but source refresh failed: worker: source refresh blew up",
        }, controller.messages)
    end)

    it("translates full warning sentences for update and uninstall refresh failures", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "update",
            extension_refresh_ok = false,
            extension_refresh_error = "stale extension cache",
            sources = {},
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
            },
        })

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "uninstall",
            source_refresh_ok = false,
            source_refresh_error = "worker: source cleanup crashed",
            sources = {},
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = false },
            },
        })

        assert.are.same({
            "tx:Extension update succeeded, but extension list refresh failed: stale extension cache",
            "tx:Extension uninstall succeeded, but source refresh failed: worker: source cleanup crashed",
        }, controller.messages)
    end)

    it("skips refresh warnings for unknown actions", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "mystery",
            extension_refresh_ok = false,
            extension_refresh_error = "should stay hidden",
            sources = {},
            extensions = {},
        })

        assert.are.same({}, controller.messages)
    end)

    it("shows full translated fallback when extension task start error is unknown", function()
        local extensions = loadExtensionsWithSubprocessStub(nil, nil, {
            start = function(start_options)
                start_options.on_error(nil)
                return nil
            end,
        })
        local controller = buildController(extensions)

        assert.is_false(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "fetch",
        }))

        assert.are.same({ "tx:Could not start extension task: unknown error" }, controller.messages)
    end)

    it("keeps raw startup errors as placeholders in translated task start message", function()
        local extensions = loadExtensionsWithSubprocessStub(nil, nil, {
            start = function(start_options)
                start_options.on_error("spawn failed: EPIPE")
                return nil
            end,
        })
        local controller = buildController(extensions)

        assert.is_false(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "fetch",
        }))

        assert.are.same({ "tx:Could not start extension task: spawn failed: EPIPE" }, controller.messages)
    end)

    it("keeps raw extension worker errors untranslated", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = false,
            error = "worker panic: pkg.mangadex exploded",
        }, { credentials = { server_url = "https://suwayomi.example" } })

        assert.are.same({ "worker panic: pkg.mangadex exploded" }, controller.messages)
    end)

    it("does not touch source cache or open source menu from extension list load or fetch results", function()
        for _, action in ipairs({ "load", "fetch" }) do
            local extensions = loadExtensions()
            local refreshed_sources
            local controller = buildController(extensions, {
                current_sources_menu = { kind = "sources-menu" },
                filterSourcesByLanguage = function(_, sources)
                    return sources
                end,
                showSourceList = function(_, sources, options)
                    refreshed_sources = {
                        sources = sources,
                        options = options,
                    }
                end,
            })
            controller.saved_source_cache = {
                credentials = { server_url = "https://suwayomi.example" },
                sources = {
                    { id = "old-source", name = "Old Source" },
                },
            }

            controller:finishExtensionWorker({
                credentials = { server_url = "https://suwayomi.example" },
            }, {
                ok = true,
                action = action,
                sources = {},
                extensions = {
                    { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = false },
                },
            })

            assert.are.equal("old-source", controller.saved_source_cache.sources[1].id)
            assert.is_nil(refreshed_sources)
            assert.are.equal("pkg.mangadex", ui_calls.extensions_menu.extensions[1].pkg_name)
        end
    end)

    it("terminates real SubprocessJob and cleans up on loading overlay dismiss", function()
        resetModules()
        package.loaded["ui/uimanager"] = nil
        package.preload["ui/uimanager"] = nil
        stubDependencies()
        local terminated = {}
        local done = false
        local scheduled = {}
        local original_remove = os.remove
        local removed_paths = {}
        os.remove = function(path)
            removed_paths[path] = true
            return original_remove(path)
        end

        package.loaded["ffi/util"] = nil
        package.preload["ffi/util"] = function()
            return {
                runInSubProcess = function()
                    return 4242
                end,
                isSubProcessDone = function()
                    return done
                end,
                terminateSubProcess = function(pid)
                    table.insert(terminated, pid)
                end,
            }
        end
        package.loaded["ui/uimanager"] = nil
        package.preload["ui/uimanager"] = function()
            return {
                scheduleIn = function(_, _, fn)
                    table.insert(scheduled, fn)
                end,
            }
        end

        local ok_test, err_test = pcall(function()
            local extensions = require("suwayomi/browse/extensions")
            local controller = buildController(extensions, {
                getExtensionWorkerResultPath = function()
                    return "/tmp/suwayomi_ext_cancel_test.json"
                end,
            })

            assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
                action = "load",
            }))
            local active = controller.extension_worker_active
            local loading = controller.last_loading
            assert.is_not_nil(active)
            assert.is_function(loading.dismiss_callback)

            loading.dismiss_callback()

            assert.are.same({ 4242 }, terminated)
            assert.is_true(active.canceled)
            assert.is_nil(controller.extension_worker_active)
            assert.are.equal(loading, controller.closed_loading)
            assert.is_nil(loading.dismiss_callback)

            done = true
            local poll_fn = scheduled[#scheduled]
            assert.is_function(poll_fn)
            poll_fn()

            assert.is_true(active.cleaned)
            assert.is_true(removed_paths["/tmp/suwayomi_ext_cancel_test.json"])
            assert.is_nil(ui_calls.extensions_menu)
        end)

        os.remove = original_remove
        package.loaded["ui/uimanager"] = nil
        package.preload["ui/uimanager"] = nil
        if not ok_test then
            error(err_test)
        end
    end)

    it("refreshes an open source menu after extension install changes sources", function()
        local extensions = loadExtensions()
        local refreshed_sources
        local controller = buildController(extensions, {
            current_sources_menu = { kind = "sources-menu" },
            filterSourcesByLanguage = function(_, sources)
                return sources
            end,
            showSourceList = function(_, sources, options)
                refreshed_sources = {
                    sources = sources,
                    options = options,
                }
            end,
        })

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "install",
            sources = {
                { id = "source-mangadex", name = "MangaDex" },
            },
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = true },
            },
        })

        assert.are.equal("source-mangadex", refreshed_sources.sources[1].id)
        assert.are.equal("source-mangadex", refreshed_sources.options.all_sources[1].id)
        assert.are.equal("https://suwayomi.example", refreshed_sources.options.credentials.server_url)
    end)

    it("refreshes an open source menu after extension uninstall removes all sources", function()
        local extensions = loadExtensions()
        local refreshed_sources
        local controller = buildController(extensions, {
            current_sources_menu = { kind = "sources-menu" },
            filterSourcesByLanguage = function(_, sources)
                return sources
            end,
            showSourceList = function(_, sources, options)
                refreshed_sources = {
                    sources = sources,
                    options = options,
                }
            end,
        })

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "uninstall",
            sources = {},
            extensions = {
                { pkg_name = "pkg.mangadex", name = "MangaDex", is_installed = false },
            },
        })

        assert.are.equal(0, #controller.saved_source_cache.sources)
        assert.are.equal(0, #refreshed_sources.sources)
        assert.are.equal(0, #refreshed_sources.options.all_sources)
    end)

    it("seeds extension language filters from source filters plus all without mutating source filters, and falls back to en plus all", function()
        local extensions = loadExtensions()
        local source_filters = { ja = true, es = true }
        local controller = buildController(extensions, {
            getSourceLanguageFilterSet = function()
                return source_filters
            end,
        })

        local seeded = controller:getExtensionLanguageFilterSet()
        assert.are.same({ ja = true, es = true, all = true }, seeded)
        assert.is_nil(source_filters.all)

        -- Mutating extension filter set does not mutate source_filters and is reused across calls.
        controller:toggleExtensionLanguageFilter("fr", true)
        assert.is_nil(source_filters.fr)
        assert.are.equal(seeded, controller:getExtensionLanguageFilterSet())
        assert.is_true(controller:getExtensionLanguageFilterSet().fr)

        local fallback_controller = buildController(extensions)
        assert.are.same({ en = true, all = true }, fallback_controller:getExtensionLanguageFilterSet())
    end)

    it("opens extension language picker, toggles filters in place without network calls, and keeps installed/update/obsolete/no-lang extensions visible", function()
        local extensions = loadExtensions()
        local worker_started = false
        local controller = buildController(extensions, {
            startExtensionWorker = function()
                worker_started = true
            end,
        })

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.inst_ja", name = "Installed JA", lang = "ja", is_installed = true },
                { pkg_name = "pkg.upd_fr", name = "Update FR", lang = "fr", is_installed = true, has_update = true },
                { pkg_name = "pkg.obs_de", name = "Obsolete DE", lang = "de", is_installed = true, is_obsolete = true },
                { pkg_name = "pkg.avail_en", name = "Available EN", lang = "en", is_installed = false },
                { pkg_name = "pkg.avail_all", name = "Available All", lang = "all", is_installed = false },
                { pkg_name = "pkg.avail_ja", name = "Available JA", lang = "ja", is_installed = false },
                { pkg_name = "pkg.avail_nolang", name = "Available NoLang", lang = "", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        -- Initial render filters out Available JA while keeping EN, All, NoLang, Installed, Update, Obsolete.
        local initial_pkgs = {}
        for _, ext in ipairs(ui_calls.extensions_menu.extensions) do
            initial_pkgs[ext.pkg_name] = true
        end
        assert.is_true(initial_pkgs["pkg.inst_ja"])
        assert.is_true(initial_pkgs["pkg.upd_fr"])
        assert.is_true(initial_pkgs["pkg.obs_de"])
        assert.is_true(initial_pkgs["pkg.avail_en"])
        assert.is_true(initial_pkgs["pkg.avail_all"])
        assert.is_true(initial_pkgs["pkg.avail_nolang"])
        assert.is_nil(initial_pkgs["pkg.avail_ja"])

        assert.are.equal("filter_extension_languages", controller.title_menu_options.actions[3].id)
        assert.are.equal("ctx:extension action:Extension languages: All, English", controller.title_menu_options.actions[3].text)
        assert.are.equal("tx:Languages: All, English", ui_calls.extensions_menu.options.subtitle)

        controller.title_menu_options.onSelect({ id = "filter_extension_languages" }, nil, { anchor = "ext-anchor" })
        assert.are.equal("tx:Extension languages", ui_calls.language_menu.options.title)
        assert.is_false(ui_calls.language_menu.options.show_done)
        assert.are.equal("ext-anchor", ui_calls.language_menu.options.anchor)
        assert.are.same({
            { code = "all", label = "All", enabled = true },
            { code = "de", label = "Deutsch", enabled = false },
            { code = "en", label = "English", enabled = true },
            { code = "fr", label = "Français", enabled = false },
            { code = "ja", label = "日本語", enabled = false },
        }, ui_calls.language_menu.options.languages)

        ui_calls.language_menu.options.onToggle("ja", true)

        assert.is_false(worker_started)
        local updated_pkgs = {}
        for _, ext in ipairs(ui_calls.updated_extensions_menu.extensions) do
            updated_pkgs[ext.pkg_name] = true
        end
        assert.is_true(updated_pkgs["pkg.avail_ja"])
        assert.are.equal("tx:Languages: All, English, 日本語", ui_calls.updated_extensions_menu.options.subtitle)
        assert.are.equal("ctx:extension action:Extension languages: All, English, 日本語", controller.title_menu_options.actions[3].text)
        assert.are.equal("tx:Extension languages", ui_calls.updated_language_menu.options.title)

        -- Disable all languages and verify summary falls back to "none".
        ui_calls.updated_language_menu.onToggle("all", false)
        ui_calls.updated_language_menu.onToggle("en", false)
        ui_calls.updated_language_menu.onToggle("ja", false)
        assert.are.equal("tx:none", controller:getExtensionLanguageFilterSummary())
        assert.are.equal("tx:Languages: tx:none", ui_calls.updated_extensions_menu.options.subtitle)
        assert.is_false(worker_started)

        -- Direct filter changes are reflected lazily when reopening the picker from the stale title menu callback.
        local stale_on_select = controller.title_menu_options.onSelect
        controller:toggleExtensionLanguageFilter("fr", true)
        stale_on_select({ id = "filter_extension_languages" }, nil, { anchor = "ext-anchor" })
        assert.are.same({
            { code = "all", label = "All", enabled = false },
            { code = "de", label = "Deutsch", enabled = false },
            { code = "en", label = "English", enabled = false },
            { code = "fr", label = "Français", enabled = true },
            { code = "ja", label = "日本語", enabled = false },
        }, ui_calls.language_menu.options.languages)
    end)

    it("filters uninstalled NSFW extensions according to browse settings while keeping installed NSFW extensions visible", function()
        local extensions = loadExtensions({
            browse_settings = { show_nsfw_sources = false },
        })
        local controller = buildController(extensions)

        local sample = {
            { pkg_name = "pkg.nsfw_avail", name = "NSFW Avail", lang = "en", is_installed = false, is_nsfw = true },
            { pkg_name = "pkg.sfw_avail", name = "SFW Avail", lang = "en", is_installed = false, is_nsfw = false },
            { pkg_name = "pkg.nsfw_inst", name = "NSFW Inst", lang = "en", is_installed = true, is_nsfw = true },
            { pkg_name = "pkg.nsfw_upd", name = "NSFW Upd", lang = "en", is_installed = false, has_update = true, is_nsfw = true },
            { pkg_name = "pkg.nsfw_obs", name = "NSFW Obs", lang = "en", is_installed = true, is_obsolete = true, is_nsfw = true },
        }

        controller:showFetchedExtensions({ ok = true, extensions = sample }, {
            credentials = { server_url = "https://suwayomi.example" },
        })

        local hidden_pkgs = {}
        for _, ext in ipairs(ui_calls.extensions_menu.extensions) do
            hidden_pkgs[ext.pkg_name] = true
        end
        assert.is_nil(hidden_pkgs["pkg.nsfw_avail"])
        assert.is_true(hidden_pkgs["pkg.sfw_avail"])
        assert.is_true(hidden_pkgs["pkg.nsfw_inst"])
        assert.is_true(hidden_pkgs["pkg.nsfw_upd"])
        assert.is_true(hidden_pkgs["pkg.nsfw_obs"])

        -- Controller loadBrowseSettings takes precedence and shows uninstalled NSFW when true.
        controller.loadBrowseSettings = function()
            return { show_nsfw_sources = true }
        end
        controller:showFetchedExtensions({ ok = true, extensions = sample }, {
            credentials = { server_url = "https://suwayomi.example" },
            force_new = true,
        })

        local shown_pkgs = {}
        for _, ext in ipairs(ui_calls.extensions_menu.extensions) do
            shown_pkgs[ext.pkg_name] = true
        end
        assert.is_true(shown_pkgs["pkg.nsfw_avail"])
    end)

    it("formats empty-filter options and combined search plus language subtitle", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.ja_only", name = "JA Only", lang = "ja", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        assert.are.equal(0, #ui_calls.extensions_menu.extensions)
        assert.are.equal("tx:No extensions match the current filters", ui_calls.extensions_menu.options.empty_text)
        assert.is_nil(ui_calls.extensions_menu.options.show_empty_extension_sections)
        assert.are.equal("tx:Languages: All, English", ui_calls.extensions_menu.options.subtitle)

        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("only")

        assert.are.equal("tx:No matching extensions", ui_calls.updated_extensions_menu.options.empty_text)
        assert.is_true(ui_calls.updated_extensions_menu.options.show_empty_extension_sections)
        assert.are.equal(
            'tx:Search: "only"tx: · tx:Languages: All, English',
            ui_calls.updated_extensions_menu.options.subtitle
        )
    end)

    it("exposes Update all only when 2+ deduplicated extensions in current_extensions_all have updates, even while filtered", function()
        local extensions = loadExtensions()
        local controller = buildController(extensions)

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.alpha", name = "Alpha", has_update = true },
                { pkg_name = "pkg.beta", name = "Beta", is_installed = true, has_update = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        assert.is_nil(ui_calls.extensions_menu.options.on_update_all)
        assert.is_nil(ui_calls.extensions_menu.options.update_all_count)
        for _, action in ipairs(controller.title_menu_options.actions) do
            assert.are_not.equal("update_all_extensions", action.id)
        end

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.alpha", name = "Alpha", has_update = true },
                { pkg_name = " pkg.alpha ", name = "Alpha Dup", has_update = true },
                { pkg_name = "", name = "Nameless", has_update = true },
                { pkg_name = "pkg.gamma", name = "Gamma", has_update = true },
                { pkg_name = "pkg.other", name = "Other", is_installed = false },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        assert.is_function(ui_calls.updated_extensions_menu.options.on_update_all)
        assert.are.equal(2, ui_calls.updated_extensions_menu.options.update_all_count)
        local update_all_action
        for _, action in ipairs(controller.title_menu_options.actions) do
            if action.id == "update_all_extensions" then
                update_all_action = action
            end
        end
        assert.is_table(update_all_action)
        assert.are.equal("tx:Update all (2)", update_all_action.text)

        ui_calls.updated_extensions_menu = nil
        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("other")

        assert.are.equal(1, #ui_calls.updated_extensions_menu.extensions)
        assert.is_function(ui_calls.updated_extensions_menu.options.on_update_all)
        assert.are.equal(2, ui_calls.updated_extensions_menu.options.update_all_count)
        local filtered_action
        for _, action in ipairs(controller.title_menu_options.actions) do
            if action.id == "update_all_extensions" then
                filtered_action = action
            end
        end
        assert.is_table(filtered_action)
        assert.are.equal("tx:Update all (2)", filtered_action.text)
    end)

    it("prompts for confirmation before starting update_all worker, preserves credentials after filtering, and respects cancel", function()
        local extensions = loadExtensions()
        local started
        local controller = buildController(extensions, {
            startExtensionWorker = function(_, credentials, request, options)
                started = {
                    credentials = credentials,
                    request = request,
                    options = options,
                }
            end,
        })

        controller:showFetchedExtensions({
            ok = true,
            extensions = {
                { pkg_name = "pkg.alpha", name = "Alpha", has_update = true },
                { pkg_name = "pkg.beta", name = "Beta", has_update = true },
            },
        }, { credentials = { server_url = "https://suwayomi.example" } })

        ui_calls.extensions_menu.options.on_update_all()
        assert.is_table(ui_calls.confirm)
        assert.are.equal("tx:Update 2 extensions?", ui_calls.confirm.text)
        assert.is_nil(started)

        ui_calls.confirm = nil
        controller.title_menu_options.onSelect({ id = "update_all_extensions" })

        assert.is_table(ui_calls.confirm)
        assert.are.equal("tx:Update 2 extensions?", ui_calls.confirm.text)
        assert.are.equal("tx:Update all", ui_calls.confirm.ok_text)
        assert.are.equal("tx:Cancel", ui_calls.confirm.cancel_text)
        assert.is_nil(started)

        ui_calls.confirm.ok_callback()
        assert.are.equal("https://suwayomi.example", started.credentials.server_url)
        assert.are.equal("update_all", started.request.action)
        assert.are.same({ "pkg.alpha", "pkg.beta" }, started.request.pkg_names)
        assert.are.same({ ["pkg.alpha"] = "Alpha", ["pkg.beta"] = "Beta" }, started.request.display_names)
        assert.are.equal("tx:Updating 2 extensions...", started.options.loading_message)

        -- Refreshing via search or language toggle passes options = nil; confirmUpdateAll still uses saved credentials.
        started = nil
        controller.title_menu_options.onSelect({ id = "search_extensions" })
        ui_calls.extension_search_prompt.onSearch("alpha")
        ui_calls.updated_extensions_menu.options.on_update_all()
        ui_calls.confirm.ok_callback()
        assert.is_table(started)
        assert.are.equal("https://suwayomi.example", started.credentials.server_url)
        assert.are.equal("update_all", started.request.action)

        started = nil
        controller:toggleExtensionLanguageFilter("ja", true)
        controller.title_menu_options.onSelect({ id = "update_all_extensions" })
        ui_calls.confirm.ok_callback()
        assert.is_table(started)
        assert.are.equal("https://suwayomi.example", started.credentials.server_url)
        assert.are.equal("update_all", started.request.action)
    end)

    it("scales update_all watchdog timeout with batch size, caps at 600s, and shows batch timeout message", function()
        local started_options
        local extensions = loadExtensionsWithSubprocessStub(function(options)
            started_options = options
        end)
        local controller = buildController(extensions, {
            source_fetch_watchdog_timeout_seconds = 60,
        })

        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = { "pkg.a", "pkg.b" },
        }))
        assert.are.equal(120, started_options.timeout_seconds)
        started_options.on_timeout(started_options.active)
        assert.are.same({ "tx:Batch extension update timed out." }, controller.messages)

        local many = {}
        for index = 1, 25 do
            table.insert(many, "pkg." .. tostring(index))
        end
        assert.is_true(controller:startExtensionWorker({ server_url = "https://suwayomi.example" }, {
            action = "update_all",
            pkg_names = many,
        }))
        assert.are.equal(600, started_options.timeout_seconds)
    end)

    it("handles update_all full success, partial failure with warnings, and total failure completion", function()
        local extensions = loadExtensions()
        local refreshed_sources
        local controller = buildController(extensions, {
            current_extensions_menu = { kind = "extensions-menu" },
            current_sources_menu = { kind = "sources-menu" },
            filterSourcesByLanguage = function(_, sources)
                return sources
            end,
            showSourceList = function(_, sources, options)
                refreshed_sources = {
                    sources = sources,
                    options = options,
                }
            end,
        })

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
            loading_message = { message = "Updating 2 extensions..." },
        }, {
            ok = true,
            action = "update_all",
            requested_count = 2,
            updated_pkg_names = { "pkg.alpha", "pkg.beta" },
            failed = {},
            extension_refresh_ok = true,
            source_refresh_ok = true,
            sources = {
                { id = "s1", name = "Alpha Source" },
            },
            extensions = {
                { pkg_name = "pkg.alpha", name = "Alpha", is_installed = true, has_update = false },
                { pkg_name = "pkg.beta", name = "Beta", is_installed = true, has_update = false },
            },
        })

        assert.are.same({ "tx:Updated 2 extensions." }, controller.messages)
        assert.are.equal("s1", controller.saved_source_cache.sources[1].id)
        assert.are.equal("s1", refreshed_sources.sources[1].id)
        assert.are.equal(2, #ui_calls.updated_extensions_menu.extensions)

        controller.messages = {}
        refreshed_sources = nil
        ui_calls.updated_extensions_menu = nil
        controller.saved_source_cache = {
            credentials = { server_url = "https://suwayomi.example" },
            sources = { { id = "old-source", name = "Old Source" } },
        }

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = true,
            action = "update_all",
            requested_count = 3,
            updated_pkg_names = { "pkg.beta" },
            failed = {
                { pkg_name = "pkg.alpha", name = "Alpha", error = "HTTP 500" },
                { pkg_name = "pkg.gamma", error = "timeout" },
            },
            extension_refresh_ok = false,
            extension_refresh_error = "catalog error",
            source_refresh_ok = false,
            source_refresh_error = "source error",
            sources = {},
            extensions = {
                { pkg_name = "pkg.beta", name = "Beta", is_installed = true, has_update = false },
            },
        })

        assert.are.same({
            "tx:Batch extension update finished, but extension list refresh failed: catalog error",
            "tx:Batch extension update finished, but source refresh failed: source error",
            "tx:Updated 1 of 3 extensions. Failed: Alpha, pkg.gamma",
        }, controller.messages)
        assert.are.equal("old-source", controller.saved_source_cache.sources[1].id)
        assert.is_nil(refreshed_sources)
        assert.are.equal("pkg.beta", ui_calls.updated_extensions_menu.extensions[1].pkg_name)

        controller.messages = {}
        ui_calls.updated_extensions_menu = nil

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = false,
            action = "update_all",
            requested_count = 2,
            updated_pkg_names = {},
            failed = {
                { pkg_name = "pkg.alpha", name = "Alpha", error = "APK failed" },
                { pkg_name = "pkg.gamma", name = "Gamma", error = "APK failed 2" },
            },
            extension_refresh_ok = true,
            sources = {},
            extensions = {
                { pkg_name = "pkg.alpha", name = "Alpha", is_installed = true, has_update = true },
                { pkg_name = "pkg.gamma", name = "Gamma", is_installed = true, has_update = true },
            },
        })

        assert.are.same({ "tx:Failed to update 2 extensions: APK failed" }, controller.messages)
        assert.are.equal("old-source", controller.saved_source_cache.sources[1].id)
        assert.is_nil(refreshed_sources)
        assert.are.equal(2, #ui_calls.updated_extensions_menu.extensions)

        controller.messages = {}
        ui_calls.updated_extensions_menu = nil

        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = false,
            action = "update_all",
            requested_count = 2,
            updated_pkg_names = {},
            failed = {
                { pkg_name = "pkg.alpha", name = "Alpha" },
                { pkg_name = "pkg.gamma", name = "Gamma" },
            },
            extension_refresh_ok = false,
            sources = {},
            extensions = {},
        })

        assert.are.same({ "tx:Failed to update 2 extensions: tx:Unknown error" }, controller.messages)
        assert.is_nil(ui_calls.updated_extensions_menu)

        controller.messages = {}
        controller:finishExtensionWorker({
            credentials = { server_url = "https://suwayomi.example" },
        }, {
            ok = false,
            action = "update_all",
            error = "Missing Suwayomi server URL.",
            updated_pkg_names = {},
            failed = {},
            sources = {},
            extensions = {},
        })

        assert.are.same({ "Missing Suwayomi server URL." }, controller.messages)
    end)
end)
