-- Boundary: Browse extension management flow.
--
-- Responsibility: render extension menus, filter extensions by session language,
-- NSFW preference, and search query, and coordinate extension load/fetch/install/update/update_all/uninstall
-- worker results without blocking KOReader UI callbacks on network work.
-- Owned state: plugin-bound current extension menu/action, session language/search filters, and active worker.
-- Dependencies: KOReader UI helpers, plugin i18n facade, Suwayomi settings,
-- SourceLanguages, subprocess job helper, and Browse extension worker.
-- External data: extension records, source refresh results, credentials, and
-- worker files are treated as untrusted until normalized locally.

local UIManager = require("ui/uimanager")
local SuwayomiExtensionWorker = require("suwayomi/browse/extension_worker")
local SubprocessJob = require("suwayomi/subprocess/job")
local SuwayomiSettings = require("suwayomi/settings")
local SourceLanguages = require("suwayomi/source_languages")
local I18n = require("suwayomi/i18n")
local FFIUtil = require("ffi/util")

local Extensions = {}
local Methods = {}

local function getUI()
    return require("suwayomi/ui")
end

local function refreshVisibleSourceList(self, credentials, sources)
    if not self.current_sources_menu or type(sources) ~= "table" then
        return false
    end
    if type(self.filterSourcesByLanguage) ~= "function" or type(self.showSourceList) ~= "function" then
        return false
    end
    return self:showSourceList(self:filterSourcesByLanguage(sources), {
        credentials = credentials,
        all_sources = sources,
    })
end

local function trim(value)
    value = value == nil and "" or tostring(value)
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    return value
end

local function lower(value)
    return tostring(value or ""):lower()
end

local function credentialField(credentials, field)
    return tostring(type(credentials) == "table" and credentials[field] or "")
end

local function credentialsMatch(left, right)
    return credentialField(left, "server_url") == credentialField(right, "server_url")
        and credentialField(left, "auth_method") == credentialField(right, "auth_method")
        and credentialField(left, "username") == credentialField(right, "username")
        and credentialField(left, "password") == credentialField(right, "password")
end

local function addSearchField(fields, value)
    if value == nil or value == "" then
        return
    end
    table.insert(fields, tostring(value))
end

local function extensionMatchesSearch(extension, query)
    if query == "" then
        return true
    end
    if type(extension) ~= "table" then
        return false
    end

    local fields = {}
    addSearchField(fields, extension.name)
    addSearchField(fields, extension.pkg_name)
    addSearchField(fields, extension.apk_name)
    addSearchField(fields, extension.lang)
    addSearchField(fields, SourceLanguages.formatLabel(extension.lang))
    addSearchField(fields, extension.version_name)
    addSearchField(fields, extension.version_code)
    addSearchField(fields, extension.repository)
    addSearchField(fields, extension.repo)

    return lower(table.concat(fields, " ")):find(query, 1, true) ~= nil
end

local function filterExtensionsBySearch(extensions, query)
    query = lower(trim(query))
    if query == "" then
        return extensions
    end

    local filtered = {}
    for _ , extension in ipairs(extensions or {}) do
        if extensionMatchesSearch(extension, query) then
            table.insert(filtered, extension)
        end
    end
    return filtered
end

local function collectUpdatableExtensions(extensions)
    local pkg_names = {}
    local display_names = {}
    local seen = {}
    for _, extension in ipairs(extensions or {}) do
        if type(extension) == "table" and extension.has_update == true then
            local pkg_name = trim(extension.pkg_name)
            if pkg_name ~= "" and not seen[pkg_name] then
                seen[pkg_name] = true
                table.insert(pkg_names, pkg_name)
                local name = trim(extension.name)
                if name ~= "" then
                    display_names[pkg_name] = name
                end
            end
        end
    end
    return pkg_names, display_names
end

local function extensionTimeoutMessage(action)
    if action == "install" then
        return I18n.t("Extension install timed out.")
    end
    if action == "update" then
        return I18n.t("Extension update timed out.")
    end
    if action == "update_all" then
        return I18n.t("Batch extension update timed out.")
    end
    if action == "uninstall" then
        return I18n.t("Extension uninstall timed out.")
    end
    return I18n.t("Extension list loading timed out.")
end

local function refreshWarningMessage(action, refresh_kind, error_message)
    if not error_message or error_message == "" then
        return nil
    end
    if action == "install" and refresh_kind == "extension" then
        return I18n.f("Extension install succeeded, but extension list refresh failed: %1", error_message)
    end
    if action == "install" and refresh_kind == "source" then
        return I18n.f("Extension install succeeded, but source refresh failed: %1", error_message)
    end
    if action == "update" and refresh_kind == "extension" then
        return I18n.f("Extension update succeeded, but extension list refresh failed: %1", error_message)
    end
    if action == "update" and refresh_kind == "source" then
        return I18n.f("Extension update succeeded, but source refresh failed: %1", error_message)
    end
    if action == "update_all" and refresh_kind == "extension" then
        return I18n.f("Batch extension update finished, but extension list refresh failed: %1", error_message)
    end
    if action == "update_all" and refresh_kind == "source" then
        return I18n.f("Batch extension update finished, but source refresh failed: %1", error_message)
    end
    if action == "uninstall" and refresh_kind == "extension" then
        return I18n.f("Extension uninstall succeeded, but extension list refresh failed: %1", error_message)
    end
    if action == "uninstall" and refresh_kind == "source" then
        return I18n.f("Extension uninstall succeeded, but source refresh failed: %1", error_message)
    end
    return nil
end

local function showRefreshWarnings(self, result)
    if not result or not result.ok or not self.showMessage then
        return
    end
    local extension_warning = refreshWarningMessage(result.action, "extension", result.extension_refresh_error)
    if extension_warning then
        self:showMessage(extension_warning)
    end
    local source_warning = refreshWarningMessage(result.action, "source", result.source_refresh_error)
    if source_warning then
        self:showMessage(source_warning)
    end
end

local function closeExtensionLoading(owner, active)
    local loading_message = active and active.loading_message
    if not loading_message then
        return
    end
    active.loading_message = nil
    loading_message.dismiss_callback = nil
    owner:closeLoadingMessage(loading_message)
end

local function isReadOnlyExtensionAction(action)
    return action == "load" or action == "fetch"
end

function Methods:getExtensionWorkerResultPath()
    return SubprocessJob.buildResultPath("extensions")
end

function Methods:scheduleExtensionWorkerPoll()
    SubprocessJob.schedulePoll(self.extension_worker_active)
end

function Methods:startExtensionWorker(credentials, request, options)
    options = options or {}
    request = request or { action = "fetch" }
    if self.extension_worker_active then
        if not options.silent and self.showMessage then
            self:showMessage(I18n.t("Extension task already running."))
        end
        return false
    end

    local result_path = self:getExtensionWorkerResultPath()
    local active = {
        credentials = credentials,
        request = request,
        options = options,
        result_path = result_path,
    }
    if not options.silent then
        local dismiss_callback
        if isReadOnlyExtensionAction(request.action) then
            dismiss_callback = function()
                if self.extension_worker_active == active then
                    self:cancelExtensionWorker()
                end
            end
        end
        active.loading_message = self:showLoadingMessage(
            options.loading_message or I18n.t("Loading extensions..."),
            dismiss_callback
        )
    end

    local timeout_seconds = self.source_fetch_watchdog_timeout_seconds
    if request.action == "update_all" then
        local base = tonumber(self.source_fetch_watchdog_timeout_seconds) or 60
        local per_ext = 30
        local max_timeout = 600
        local pkg_count = type(request.pkg_names) == "table" and #request.pkg_names or 0
        timeout_seconds = math.min(max_timeout, base + (pkg_count * per_ext))
    end

    active = SubprocessJob.start({
        active = active,
        ffi_util = FFIUtil,
        ui_manager = UIManager,
        poll_interval_seconds = self.source_fetch_poll_interval_seconds,
        timeout_seconds = timeout_seconds,
        run = function(path)
            SuwayomiExtensionWorker:run(credentials, request, path)
        end,
        read_result = function(path)
            return SuwayomiExtensionWorker:readResult(path)
        end,
        on_finish = function(finished_active, result)
            self:finishExtensionWorker(finished_active, result)
        end,
        on_timeout = function(timed_out_active)
            if not timed_out_active or timed_out_active.canceled then
                return
            end
            if self.extension_worker_active == timed_out_active then
                self.extension_worker_active = nil
            end
            closeExtensionLoading(self, timed_out_active)
            if not options.silent then
                self:showMessage(extensionTimeoutMessage(timed_out_active and timed_out_active.request and timed_out_active.request.action))
            end
        end,
        on_cancel = function(canceled_active)
            if self.extension_worker_active == canceled_active then
                self.extension_worker_active = nil
            end
            closeExtensionLoading(self, canceled_active)
        end,
        on_cleanup = function(cleaned_active)
            if self.extension_worker_active == cleaned_active then
                self.extension_worker_active = nil
            end
        end,
        on_error = function(err)
            if self.extension_worker_active == active then
                self.extension_worker_active = nil
            end
            closeExtensionLoading(self, active)
            if not options.silent then
                local message = trim(err)
                if message ~= "" then
                    self:showMessage(I18n.f("Could not start extension task: %1", message))
                else
                    self:showMessage(I18n.t("Could not start extension task: unknown error"))
                end
            end
        end,
    })
    self.extension_worker_active = active and not active.cleaned and active or nil
    return active ~= nil
end

function Methods:cancelExtensionWorker()
    local active = self.extension_worker_active
    if not active then
        return false
    end
    self.extension_worker_active = nil
    closeExtensionLoading(self, active)
    if SubprocessJob.cancel then
        SubprocessJob.cancel(active)
    end
    active.canceled = true
    return true
end

local function formatFailedExtensionNames(failed)
    local labels = {}
    for _, entry in ipairs(failed or {}) do
        if type(entry) == "table" then
            local label = entry.name
            if not label or label == "" then
                label = entry.pkg_name
            end
            if label and label ~= "" then
                table.insert(labels, label)
            end
        end
    end
    return table.concat(labels, ", ")
end

function Methods:finishExtensionWorker(active, result)
    if active and active.canceled then
        return false
    end
    if self.extension_worker_active == active then
        self.extension_worker_active = nil
    end
    closeExtensionLoading(self, active)
    if not credentialsMatch(active and active.credentials, SuwayomiSettings:load()) then
        return false
    end
    if result
        and result.ok
        and type(result.sources) == "table"
        and result.action
        and result.action ~= "fetch"
        and result.action ~= "load"
        and result.source_refresh_ok ~= false
        and (result.action ~= "update_all" or #(result.updated_pkg_names or {}) > 0)
    then
        self:saveSourceCache(active and active.credentials, result.sources)
        refreshVisibleSourceList(self, active and active.credentials, result.sources)
    end
    showRefreshWarnings(self, result)

    if result and result.action == "update_all" then
        local updated = type(result.updated_pkg_names) == "table" and result.updated_pkg_names or {}
        local failed = type(result.failed) == "table" and result.failed or {}
        if #updated > 0 or #failed > 0 then
            if self.showMessage then
                if #updated > 0 and #failed == 0 then
                    self:showMessage(I18n.count(#updated, "Updated 1 extension.", "Updated %1 extensions."))
                elseif #updated > 0 and #failed > 0 then
                    local total = tonumber(result.requested_count) or (#updated + #failed)
                    self:showMessage(I18n.nf(
                        total,
                        "Updated %1 of %2 extension. Failed: %3",
                        "Updated %1 of %2 extensions. Failed: %3",
                        #updated,
                        total,
                        formatFailedExtensionNames(failed)
                    ))
                else
                    local first_error = type(failed[1]) == "table" and failed[1].error or nil
                    if not first_error or first_error == "" then
                        first_error = I18n.t("Unknown error")
                    end
                    self:showMessage(I18n.nf(
                        #failed,
                        "Failed to update 1 extension: %2",
                        "Failed to update %1 extensions: %2",
                        #failed,
                        first_error
                    ))
                end
            end
            if result.ok or result.extension_refresh_ok == true then
                self:showFetchedExtensions({
                    ok = true,
                    action = "update_all",
                    extensions = type(result.extensions) == "table" and result.extensions or {},
                }, {
                    credentials = active and active.credentials,
                    action = "update_all",
                    force_new = active and active.options and active.options.force_new,
                })
            end
            return true
        end
    end

    self:showFetchedExtensions(result, {
        credentials = active and active.credentials,
        action = result and result.action,
        updated_pkg_name = result
            and type(result.updated_extension) == "table"
            and result.updated_extension.pkg_name
            or nil,
        force_new = active and active.options and active.options.force_new,
    })
    return true
end

function Methods:pollExtensionWorker()
    SubprocessJob.poll(self.extension_worker_active)
end

function Methods:showExtensions()
    self.current_extension_search_query = nil
    local credentials = SuwayomiSettings:load()
    if credentials.server_url == "" then
        self:showMessage(I18n.t("Set up your Suwayomi server login first."))
        if self.showOnboardingSetup then
            self:showOnboardingSetup({ first_run = true })
        end
        return
    end
    return self:startExtensionWorker(credentials, {
        action = "load",
    }, {
        loading_message = I18n.t("Loading extensions..."),
        force_new = true,
    })
end

local function extensionActionMessage(action)
    if action == "install" then
        return I18n.t("Installing extension...")
    end
    if action == "update" then
        return I18n.t("Updating extension...")
    end
    if action == "uninstall" then
        return I18n.t("Uninstalling extension...")
    end
    return I18n.t("Updating extension...")
end

function Methods:showExtensionActions(extension)
    local SuwayomiUI = getUI()
    local extension_name = extension and (extension.name or extension.pkg_name or extension.apk_name)
        or I18n.c("extension title", "Extension")
    return SuwayomiUI.showExtensionActionMenu(extension, function(action)
        if action == "details" then
            return SuwayomiUI.showExtensionDetails(extension)
        end
        local credentials = self.current_extension_credentials
        local pkg_name = extension and extension.pkg_name
        if action == "uninstall" then
            return SuwayomiUI.showConfirm({
                text = I18n.f('Uninstall "%1"?', extension_name),
                ok_text = I18n.c("extension action", "Uninstall"),
                cancel_text = I18n.t("Cancel"),
                ok_callback = function()
                    return self:startExtensionWorker(credentials, {
                        action = "uninstall",
                        pkg_name = pkg_name,
                    }, {
                        loading_message = extensionActionMessage("uninstall"),
                    })
                end,
            })
        end
        return self:startExtensionWorker(credentials, {
            action = action,
            pkg_name = pkg_name,
        }, {
            loading_message = extensionActionMessage(action),
        })
    end, self.getTitleBarMenuOptions and self:getTitleBarMenuOptions({
        title = extension_name,
        actions = {},
    }) or {})
end

local function normalizeExtensionLanguage(lang)
    if lang == nil then
        return nil
    end
    lang = tostring(lang)
    if lang == "" then
        return nil
    end
    return lang
end

local function readBrowseSettings(self)
    if type(self.loadBrowseSettings) == "function" then
        local settings = self:loadBrowseSettings()
        if type(settings) == "table" then
            return settings
        end
    end
    if SuwayomiSettings and type(SuwayomiSettings.loadBrowseSettings) == "function" then
        local settings = SuwayomiSettings:loadBrowseSettings()
        if type(settings) == "table" then
            return settings
        end
    end
    return { show_nsfw_sources = false }
end

local function isUninstalledExtension(extension)
    return type(extension) == "table"
        and extension.is_installed ~= true
        and extension.has_update ~= true
end

local function extensionMatchesBrowseFilters(extension, selected_languages, browse_settings)
    if type(extension) ~= "table" then
        return false
    end
    if not isUninstalledExtension(extension) then
        return true
    end
    local lang = normalizeExtensionLanguage(extension.lang)
    if lang and selected_languages[lang] ~= true then
        return false
    end
    if browse_settings.show_nsfw_sources ~= true and extension.is_nsfw == true then
        return false
    end
    return true
end

local function filterVisibleExtensions(self, extensions, query)
    local selected_languages = self:getExtensionLanguageFilterSet()
    local browse_settings = readBrowseSettings(self)
    local filtered = {}
    for _ , extension in ipairs(extensions or {}) do
        if extensionMatchesBrowseFilters(extension, selected_languages, browse_settings) then
            table.insert(filtered, extension)
        end
    end
    return filterExtensionsBySearch(filtered, query)
end

local function currentSearchQuery(self)
    return trim(self.current_extension_search_query)
end

local function activeSearchQuery(self)
    local query = currentSearchQuery(self)
    return query ~= "" and query or nil
end

local function trackExtensionsMenu(self, target_menu)
    if target_menu and self.trackSuwayomiScreen then
        self:trackSuwayomiScreen("browse-extensions", target_menu)
    end
end

local buildExtensionMenuOptions

local function updateVisibleExtensions(self, target_menu, options)
    local SuwayomiUI = getUI()
    if target_menu and SuwayomiUI.updateExtensionsMenu then
        local visible = filterVisibleExtensions(self, self.current_extensions_all, currentSearchQuery(self))
        local function selectExtension(extension)
            return self:showExtensionActions(extension)
        end
        SuwayomiUI.updateExtensionsMenu(
            target_menu,
            visible,
            selectExtension,
            buildExtensionMenuOptions(self, target_menu, options)
        )
        trackExtensionsMenu(self, target_menu)
    end
    return target_menu
end

local function applySearch(self, query)
    self.current_extension_search_query = trim(query)
    return updateVisibleExtensions(self, self.current_extensions_menu)
end

local function showSearchPrompt(self)
    local SuwayomiUI = getUI()
    if SuwayomiUI.showExtensionSearchPrompt then
        return SuwayomiUI.showExtensionSearchPrompt(currentSearchQuery(self), function(query)
            return applySearch(self, query)
        end)
    end
    return false
end

buildExtensionMenuOptions = function(self, target_menu, options, get_menu)
    options = options or {}
    local credentials = options.credentials or self.current_extension_credentials
    local updatable_pkg_names, updatable_display_names = collectUpdatableExtensions(self.current_extensions_all)
    local can_update_all = #updatable_pkg_names >= 2
    local function confirmUpdateAll()
        local SuwayomiUI = getUI()
        return SuwayomiUI.showConfirm({
            text = I18n.count(#updatable_pkg_names, "Update 1 extension?", "Update %1 extensions?"),
            ok_text = I18n.t("Update all"),
            cancel_text = I18n.t("Cancel"),
            ok_callback = function()
                self:startExtensionWorker(credentials, {
                    action = "update_all",
                    pkg_names = updatable_pkg_names,
                    display_names = updatable_display_names,
                }, {
                    loading_message = I18n.count(
                        #updatable_pkg_names,
                        "Updating 1 extension...",
                        "Updating %1 extensions..."
                    ),
                })
            end,
        })
    end

    local query = activeSearchQuery(self)
    local summary = self:getExtensionLanguageFilterSummary()
    local actions = {
        {
            id = "search_extensions",
            text = query
                and I18n.cf("extension action", "Search extensions: %1", query)
                or I18n.c("extension action", "Search extensions"),
        },
    }
    if query then
        table.insert(actions, {
            id = "clear_extension_search",
            text = I18n.cf("extension action", "Clear search: %1", query),
        })
    end
    if can_update_all then
        table.insert(actions, {
            id = "update_all_extensions",
            text = I18n.f("Update all (%1)", #updatable_pkg_names),
        })
    end
    table.insert(actions, { id = "refresh_extensions", text = I18n.t("Refresh extension list") })
    table.insert(actions, {
        id = "filter_extension_languages",
        text = I18n.cf("extension action", "Extension languages: %1", summary),
    })

    local menu_options = {}
    if self.getTitleBarMenuOptions then
        menu_options = self:getTitleBarMenuOptions({
            title = I18n.t("Suwayomi Extensions"),
            actions = actions,
            onSelect = function(action, _, menu_context)
                if action and action.id == "search_extensions" then
                    return showSearchPrompt(self)
                elseif action and action.id == "clear_extension_search" then
                    return applySearch(self, "")
                elseif action and action.id == "update_all_extensions" then
                    return confirmUpdateAll()
                elseif action and action.id == "refresh_extensions" then
                    return self:startExtensionWorker(credentials, {
                        action = "fetch",
                    }, {
                        loading_message = I18n.t("Refreshing extensions..."),
                    })
                elseif action and action.id == "filter_extension_languages" then
                    return self:showExtensionLanguageFilterActions(
                        self:getExtensionLanguageFilterChoices(self.current_extensions_all),
                        menu_context
                    )
                end
            end,
        }) or {}
    end
    if can_update_all then
        menu_options.on_update_all = confirmUpdateAll
        menu_options.update_all_count = #updatable_pkg_names
    end
    menu_options.close_callback = function()
        local expected = target_menu or (get_menu and get_menu())
        if self.current_extensions_menu == expected then
            self.current_extensions_menu = nil
            self.current_extension_search_query = nil
        end
    end
    menu_options.thumbnail_credentials = credentials
    menu_options.subtitle = query
        and I18n.join({ I18n.f('Search: "%1"', query), I18n.f("Languages: %1", summary) }, " · ")
        or I18n.f("Languages: %1", summary)
    if query or options.action ~= "uninstall" then
        menu_options.focus_extension_pkg_name = options.updated_pkg_name
    elseif options.updated_pkg_name then
        menu_options.itemnumber = 1
    end
    if query then
        menu_options.empty_text = I18n.t("No matching extensions")
        menu_options.show_empty_extension_sections = true
        menu_options.on_close = function()
            applySearch(self, "")
            return true
        end
    else
        menu_options.empty_text = I18n.t("No extensions match the current filters")
    end
    return menu_options
end

function Methods:getExtensionLanguageFilterSet()
    if type(self.current_extension_language_filters) == "table" then
        return self.current_extension_language_filters
    end

    local selected
    local source_filters = type(self.getSourceLanguageFilterSet) == "function"
        and self:getSourceLanguageFilterSet()
        or nil
    if type(source_filters) == "table" then
        selected = {}
        for lang, enabled in pairs(source_filters) do
            if enabled then
                selected[lang] = true
            end
        end
    else
        selected = { en = true }
    end
    selected["all"] = true
    self.current_extension_language_filters = selected
    return self.current_extension_language_filters
end

function Methods:getExtensionLanguageFilterSummary()
    local selected_labels = {}
    for lang, selected in pairs(self:getExtensionLanguageFilterSet()) do
        if selected then
            table.insert(selected_labels, SourceLanguages.formatLabel(lang))
        end
    end
    table.sort(selected_labels, function(left, right)
        return left:lower() < right:lower()
    end)
    return #selected_labels > 0 and table.concat(selected_labels, ", ") or I18n.t("none")
end

function Methods:getExtensionLanguageFilterChoices(extensions)
    local seen = {}
    local languages = {}
    local selected = self:getExtensionLanguageFilterSet()
    for _ , extension in ipairs(extensions or self.current_extensions_all or {}) do
        if type(extension) == "table" then
            local lang = normalizeExtensionLanguage(extension.lang)
            if lang and not seen[lang] then
                seen[lang] = true
                table.insert(languages, lang)
            end
        end
    end
    table.sort(languages, SourceLanguages.compare)

    local choices = {}
    for _ , lang in ipairs(languages) do
        table.insert(choices, {
            code = lang,
            label = SourceLanguages.formatLabel(lang),
            enabled = selected[lang] == true,
        })
    end
    return choices
end

function Methods:toggleExtensionLanguageFilter(language, enabled)
    local lang = normalizeExtensionLanguage(language)
    if not lang then
        return false
    end
    local selected = self:getExtensionLanguageFilterSet()
    selected[lang] = enabled == true or nil
    if self.current_extensions_menu then
        updateVisibleExtensions(self, self.current_extensions_menu)
    end
    return true
end

function Methods:showExtensionLanguageFilterActions(choices, menu_context)
    local SuwayomiUI = getUI()
    if not SuwayomiUI.showLanguageMenu then
        return false
    end
    local language_menu
    local function refreshLanguageMenu()
        if SuwayomiUI.updateLanguageMenu then
            SuwayomiUI.updateLanguageMenu(language_menu, {
                title = I18n.t("Extension languages"),
                show_done = false,
                languages = self:getExtensionLanguageFilterChoices(self.current_extensions_all),
                anchor = menu_context and menu_context.anchor,
            }, function(code, enabled)
                self:toggleExtensionLanguageFilter(code, enabled)
                refreshLanguageMenu()
            end)
        end
    end
    language_menu = SuwayomiUI.showLanguageMenu({
        title = I18n.t("Extension languages"),
        show_done = false,
        languages = choices or self:getExtensionLanguageFilterChoices(self.current_extensions_all),
        anchor = menu_context and menu_context.anchor,
        onToggle = function(code, enabled)
            self:toggleExtensionLanguageFilter(code, enabled)
            refreshLanguageMenu()
        end,
    })
    return true
end

function Methods:showFetchedExtensions(result, options)
    local SuwayomiUI = getUI()
    options = options or {}
    if not result then
        self:showMessage(I18n.t("Could not load Suwayomi extensions."))
        return
    end
    if not result.ok then
        self:showMessage(result.error or I18n.t("Could not load Suwayomi extensions."))
        return
    end

    local extensions = type(result.extensions) == "table" and result.extensions or {}
    self.current_extensions_all = extensions
    self.current_extension_credentials = options.credentials
    if not options.force_new and self.current_extensions_menu and SuwayomiUI.updateExtensionsMenu then
        return updateVisibleExtensions(self, self.current_extensions_menu, options)
    end

    local menu
    local function selectExtension(extension)
        return self:showExtensionActions(extension)
    end
    local visible = filterVisibleExtensions(self, extensions, currentSearchQuery(self))
    menu = SuwayomiUI.showExtensionsMenu(visible, selectExtension, buildExtensionMenuOptions(self, nil, options, function()
        return menu
    end))
    self.current_extensions_menu = menu
    trackExtensionsMenu(self, menu)
    return self.current_extensions_menu
end

Extensions.methods = Methods

return Extensions
