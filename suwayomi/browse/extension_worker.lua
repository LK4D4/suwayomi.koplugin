-- Boundary: Browse extension management worker process.
--
-- Responsibility: load/fetch/install/update/update_all/uninstall extensions in a subprocess-friendly
-- module and write compact JSON results for Browse controller polling.
-- Owned state: none.
-- Dependencies: Suwayomi API facade and shared subprocess result-file helpers.
-- External data: credentials, extension package names, API responses, and
-- result paths are normalized into explicit result records.

local SuwayomiAPI = require("suwayomi/api")
local SubprocessJob = require("suwayomi/subprocess/job")

local ExtensionWorker = {}
local SOURCE_REFRESH_RETRY_DELAYS_SECONDS = { 0.5, 1, 2 }

local function trim(value)
    if value == nil then
        return ""
    end
    return tostring(value):gsub("^%s+", ""):gsub("%s+$", "")
end

local function normalizePkgNames(pkg_names)
    local normalized = {}
    local seen = {}
    if type(pkg_names) ~= "table" then
        return normalized
    end
    for _, pkg_name in ipairs(pkg_names) do
        if type(pkg_name) == "string" or type(pkg_name) == "number" then
            local trimmed = trim(pkg_name)
            if trimmed ~= "" and not seen[trimmed] then
                seen[trimmed] = true
                table.insert(normalized, trimmed)
            end
        end
    end
    return normalized
end

local function normalizeDisplayNames(display_names)
    local normalized = {}
    if type(display_names) ~= "table" then
        return normalized
    end
    for key, value in pairs(display_names) do
        if type(key) == "string" or type(key) == "number" then
            local trimmed_key = trim(key)
            if trimmed_key ~= "" and (type(value) == "string" or type(value) == "number") then
                local trimmed_value = trim(value)
                if trimmed_value ~= "" then
                    normalized[trimmed_key] = trimmed_value
                end
            end
        end
    end
    return normalized
end

local function normalizeRequest(request)
    request = type(request) == "table" and request or {}
    return {
        action = request.action or "fetch",
        pkg_name = request.pkg_name,
        pkg_names = normalizePkgNames(request.pkg_names),
        display_names = normalizeDisplayNames(request.display_names),
    }
end

local function normalizeResult(result)
    result = type(result) == "table" and result or {}
    result.ok = result.ok == true
    result.extensions = type(result.extensions) == "table" and result.extensions or {}
    result.sources = type(result.sources) == "table" and result.sources or {}
    if result.action == "update_all" or result.updated_pkg_names ~= nil then
        local normalized_updated = {}
        if type(result.updated_pkg_names) == "table" then
            for _, pkg_name in ipairs(result.updated_pkg_names) do
                if type(pkg_name) == "string" and pkg_name ~= "" then
                    table.insert(normalized_updated, pkg_name)
                end
            end
        end
        result.updated_pkg_names = normalized_updated
    end
    if result.action == "update_all" or result.failed ~= nil then
        local normalized_failed = {}
        if type(result.failed) == "table" then
            for _, entry in ipairs(result.failed) do
                if type(entry) == "table" then
                    local item = {
                        pkg_name = entry.pkg_name ~= nil and tostring(entry.pkg_name) or "",
                        error = entry.error ~= nil and tostring(entry.error) or nil,
                    }
                    if entry.name ~= nil and entry.name ~= "" then
                        item.name = tostring(entry.name)
                    end
                    table.insert(normalized_failed, item)
                end
            end
        end
        result.failed = normalized_failed
    end
    if result.requested_count ~= nil then
        result.requested_count = tonumber(result.requested_count)
    end
    return result
end

local function sourceCount(result)
    if result and result.ok and type(result.sources) == "table" then
        return #result.sources
    end
    return nil
end

local function sourceCatalogChanged(action, before_count, after_result)
    if before_count == nil then
        return true
    end
    local after_count = sourceCount(after_result)
    if after_count == nil then
        return true
    end
    if action == "install" then
        return after_count > before_count
    end
    if action == "uninstall" then
        return after_count < before_count
    end
    return true
end

local function sleep(seconds)
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.sleep then
        socket.sleep(seconds)
    end
end

local function fetchSourcesAfterAction(credentials, action, before_count)
    local sources = SuwayomiAPI.fetchSources(credentials) or {}
    if action ~= "install" and action ~= "uninstall" then
        return sources
    end
    for _, delay in ipairs(SOURCE_REFRESH_RETRY_DELAYS_SECONDS) do
        if sourceCatalogChanged(action, before_count, sources) then
            return sources
        end
        sleep(delay)
        sources = SuwayomiAPI.fetchSources(credentials) or sources
    end
    return sources
end

local function isExtensionsSchemaError(result)
    if type(result) ~= "table" then
        return false
    end
    if result.schema_error == true then
        return true
    end
    local message = tostring(result.error or "")
    local mentions_extensions = message:match("%f[%w_]extensions%f[^%w_]") ~= nil
    local mentions_optional_field = message:match("iconUrl")
        or message:match("apkName")
        or message:match("repo")
    local looks_like_schema_error = message:match("Cannot query field")
        or message:match("Unknown field")
        or message:match("FieldUndefined")
    return mentions_extensions and not mentions_optional_field and looks_like_schema_error ~= nil
end

local function loadExtensions(credentials, fallback_on_empty)
    local queried = SuwayomiAPI.queryExtensions(credentials) or {
        ok = false,
        error = "Could not load Suwayomi extensions.",
    }
    if isExtensionsSchemaError(queried) then
        return SuwayomiAPI.fetchExtensions(credentials) or {
            ok = false,
            error = "Could not fetch Suwayomi extensions.",
        }
    end
    if fallback_on_empty
        and queried.ok == true
        and (type(queried.extensions) ~= "table" or #queried.extensions == 0)
    then
        return SuwayomiAPI.fetchExtensions(credentials) or {
            ok = false,
            error = "Could not fetch Suwayomi extensions.",
        }
    end
    return queried
end

local function fallbackExtensionList(extensions_result, updated_extension)
    if extensions_result and extensions_result.ok == true then
        return extensions_result.extensions
    end
    if type(updated_extension) == "table" then
        return { updated_extension }
    end
    return {}
end

local function runSafely(action, callback)
    local ok, result = pcall(callback)
    if ok then
        return result
    end
    return {
        ok = false,
        action = action,
        error = tostring(result),
        extensions = {},
        sources = {},
    }
end

function ExtensionWorker:writeResult(result_path, result)
    return SubprocessJob.writeResult(result_path, normalizeResult(result))
end

function ExtensionWorker:readResult(result_path)
    return SubprocessJob.readResult(result_path, normalizeResult)
end

function ExtensionWorker:run(credentials, request, result_path)
    request = normalizeRequest(request)
    local result

    if not credentials or credentials.server_url == "" then
        result = {
            ok = false,
            error = "Missing Suwayomi server URL.",
        }
    elseif request.action == "load" then
        result = runSafely(request.action, function()
            local loaded = loadExtensions(credentials, true)
            loaded.action = request.action
            return loaded
        end)
    elseif request.action == "fetch" then
        result = runSafely(request.action, function()
            local fetched = SuwayomiAPI.fetchExtensions(credentials) or {
                ok = false,
                error = "Could not fetch Suwayomi extensions.",
            }
            fetched.action = request.action
            return fetched
        end)
    elseif request.action == "install" or request.action == "update" or request.action == "uninstall" then
        result = runSafely(request.action, function()
            local previous_sources
            if request.action == "install" or request.action == "uninstall" then
                previous_sources = SuwayomiAPI.fetchSources(credentials)
            end
            local updated = SuwayomiAPI.updateExtension(credentials, request.pkg_name, request.action) or {
                ok = false,
                error = "Could not update Suwayomi extension.",
            }
            if updated.ok then
                local extensions = loadExtensions(credentials, false)
                local sources = fetchSourcesAfterAction(credentials, request.action, sourceCount(previous_sources))
                local extensions_ok = extensions.ok == true
                local sources_ok = sources.ok == true
                return {
                    ok = true,
                    action = request.action,
                    updated_extension = updated.extension,
                    extension_refresh_ok = extensions_ok,
                    extension_refresh_error = not extensions_ok and extensions.error or nil,
                    source_refresh_ok = sources_ok,
                    source_refresh_error = not sources_ok and sources.error or nil,
                    extensions = fallbackExtensionList(extensions, updated.extension),
                    sources = sources_ok and sources.sources or {},
                }
            else
                updated.action = request.action
                return updated
            end
        end)
    elseif request.action == "update_all" then
        result = runSafely(request.action, function()
            if #request.pkg_names == 0 then
                return {
                    ok = false,
                    action = "update_all",
                    error = "No extensions to update.",
                    updated_pkg_names = {},
                    failed = {},
                    extensions = {},
                    sources = {},
                }
            end

            local updated_pkg_names = {}
            local updated_extensions = {}
            local failed = {}
            for _, pkg_name in ipairs(request.pkg_names) do
                local call_ok, updated = pcall(SuwayomiAPI.updateExtension, credentials, pkg_name, "update")
                if call_ok and type(updated) == "table" and updated.ok then
                    table.insert(updated_pkg_names, pkg_name)
                    if type(updated.extension) == "table" then
                        table.insert(updated_extensions, updated.extension)
                    end
                else
                    local err_msg
                    if not call_ok then
                        err_msg = tostring(updated)
                    elseif type(updated) == "table" and updated.error ~= nil and updated.error ~= "" then
                        err_msg = tostring(updated.error)
                    else
                        err_msg = "Could not update Suwayomi extension."
                    end
                    table.insert(failed, {
                        pkg_name = pkg_name,
                        name = request.display_names[pkg_name],
                        error = err_msg,
                    })
                end
            end

            local ext_call_ok, extensions = pcall(loadExtensions, credentials, false)
            if not ext_call_ok then
                extensions = { ok = false, error = tostring(extensions) }
            elseif type(extensions) ~= "table" then
                extensions = {}
            end
            local extensions_ok = extensions.ok == true

            local source_refresh_ok
            local source_refresh_error
            local refreshed_sources = {}
            if #updated_pkg_names > 0 then
                local src_call_ok, sources = pcall(fetchSourcesAfterAction, credentials, "update", nil)
                if not src_call_ok then
                    sources = { ok = false, error = tostring(sources) }
                elseif type(sources) ~= "table" then
                    sources = {}
                end
                local sources_ok = sources.ok == true
                source_refresh_ok = sources_ok
                if not sources_ok then
                    source_refresh_error = sources.error
                elseif type(sources.sources) == "table" then
                    refreshed_sources = sources.sources
                end
            end

            return {
                ok = #updated_pkg_names > 0,
                action = "update_all",
                requested_count = #request.pkg_names,
                updated_pkg_names = updated_pkg_names,
                failed = failed,
                extension_refresh_ok = extensions_ok,
                extension_refresh_error = not extensions_ok and extensions.error or nil,
                source_refresh_ok = source_refresh_ok,
                source_refresh_error = source_refresh_error,
                extensions = extensions_ok and type(extensions.extensions) == "table"
                    and extensions.extensions
                    or updated_extensions,
                sources = refreshed_sources,
            }
        end)
    else
        result = {
            ok = false,
            error = "Unsupported extension action.",
        }
    end

    result = normalizeResult(result)
    self:writeResult(result_path, result)
    return result
end

return ExtensionWorker
