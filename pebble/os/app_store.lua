-- pebble/os/app_store.lua
-- Built-in PebbleOS App Downloader for GitHub raw URLs, GitHub Gists, and Pastebin.
-- Validates manifests, rejects path traversal, checks file sizes, asks before installing,
-- and writes every file atomically with .bak recovery. Never executes code via load().

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")

local AppStore = {}

local function normalizeSourceUrl(input)
    if type(input) ~= "string" then return nil, "Empty source" end
    local s = input:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil, "Empty source" end

    -- Allow short pastebin codes (e.g. "AbCd1234")
    if s:match("^[A-Za-z0-9]+$") and #s >= 6 and #s <= 12 then
        if not config.appStore.allowPastebin then
            return nil, "Pastebin downloads are disabled"
        end
        return "https://pastebin.com/raw/" .. s, "pastebin"
    end

    -- Allow github:user/repo/branch/path shorthand
    local ghShort = s:match("^github:(.+)$")
    if ghShort then
        if not config.appStore.allowGithub then
            return nil, "GitHub downloads are disabled"
        end
        return "https://raw.githubusercontent.com/" .. ghShort, "github"
    end

    -- Allow gist:user/id/raw or gist:id
    local gistShort = s:match("^gist:(.+)$")
    if gistShort then
        if not config.appStore.allowGist then
            return nil, "Gist downloads are disabled"
        end
        return "https://gist.githubusercontent.com/" .. gistShort, "gist"
    end

    -- Rewrite standard github.com/.../blob/... URLs to raw URLs
    local ghUser, ghRepo, ghRest = s:match("^https://github%.com/([^/]+)/([^/]+)/blob/(.+)$")
    if ghUser then
        return "https://raw.githubusercontent.com/" .. ghUser .. "/" .. ghRepo .. "/" .. ghRest, "github"
    end

    if s:match("^https://raw%.githubusercontent%.com/") then return s, "github" end
    if s:match("^https://gist%.githubusercontent%.com/") then return s, "gist" end
    if s:match("^https://pastebin%.com/raw/") then return s, "pastebin" end
    if s:match("^https?://") then return s, "http" end

    return nil, "Unsupported URL format"
end

AppStore.normalizeSourceUrl = normalizeSourceUrl

function AppStore.httpGet(url)
    if not http or not http.get then
        return nil, "HTTP API is disabled in CC:Tweaked config"
    end
    local norm, normErr = normalizeSourceUrl(url)
    if not norm then return nil, normErr end

    local ok, res, err = pcall(http.get, norm)
    if not ok or not res then
        return nil, tostring(err or res or "Download failed")
    end
    local body = res.readAll()
    res.close()
    if type(body) ~= "string" then
        return nil, "Empty response"
    end
    if #body > config.appStore.maxFileBytes then
        return nil, "File exceeds safety size limit"
    end
    return body
end

function AppStore.loadInstalled()
    return Storage.loadTable(config.paths.appsRegistry, {})
end

function AppStore.saveInstalled(reg)
    return Storage.saveTable(config.paths.appsRegistry, reg)
end

-- Validates a single app entry from apps.json.
function AppStore.validateAppEntry(app)
    if type(app) ~= "table" then return false, "App entry must be object" end
    if type(app.id) ~= "string" or not app.id:match("^[a-z0-9_]+$") then
        return false, "Invalid app id (lowercase letters, digits, _)"
    end
    if type(app.name) ~= "string" or app.name == "" then
        return false, "Missing app name"
    end
    if type(app.entry) ~= "string" or not Storage.isSafeRelativePath(app.entry) then
        return false, "Unsafe entry path"
    end
    if type(app.files) ~= "table" or #app.files == 0 then
        return false, "App has no files listed"
    end
    if #app.files > config.appStore.maxFilesPerApp then
        return false, "Too many files in app manifest"
    end
    for i = 1, #app.files do
        local f = app.files[i]
        if type(f) ~= "table" or not Storage.isSafeRelativePath(f.path) or type(f.url) ~= "string" then
            return false, "Invalid file entry #" .. tostring(i)
        end
    end
    return true
end

function AppStore.fetchRegistry(registryUrl)
    local raw, err = AppStore.httpGet(registryUrl)
    if not raw then return nil, err end
    local data, jErr = Storage.safeDecodeJSON(raw)
    if not data then return nil, jErr end
    if type(data.apps) ~= "table" then
        return nil, "Manifest missing 'apps' array"
    end
    return data.apps
end

function AppStore.installApp(app, onProgress)
    local valid, vErr = AppStore.validateAppEntry(app)
    if not valid then return false, vErr end

    local baseDir = config.paths.appsDir .. "/" .. app.id
    Storage.ensureDir(baseDir)

    local downloaded = {}
    for i = 1, #app.files do
        local f = app.files[i]
        if onProgress then onProgress(i, #app.files, f.path) end
        local body, err = AppStore.httpGet(f.url)
        if not body then
            return false, "Failed " .. f.path .. ": " .. tostring(err)
        end
        downloaded[#downloaded + 1] = {
            target = baseDir .. "/" .. f.path,
            content = body,
        }
    end

    for i = 1, #downloaded do
        local ok, wErr = Storage.writeAtomic(downloaded[i].target, downloaded[i].content)
        if not ok then
            return false, "Write failed: " .. tostring(wErr)
        end
    end

    local reg = AppStore.loadInstalled()
    reg[app.id] = {
        id = app.id,
        name = app.name:sub(1, 18),
        version = tostring(app.version or "1.0.0"),
        description = tostring(app.description or ""),
        entry = baseDir .. "/" .. app.entry,
        dir = baseDir,
        installedAt = Storage.nowEpoch(),
    }
    AppStore.saveInstalled(reg)
    return true
end

function AppStore.installDirectFile(appName, sourceUrl)
    local slug = tostring(appName or ""):lower():gsub("[^a-z0-9_]", "_")
    if slug == "" then return false, "Invalid app name" end
    local app = {
        id = slug,
        name = appName:sub(1, 18),
        version = "1.0.0",
        description = "Installed from direct link",
        entry = "main.lua",
        files = {
            { path = "main.lua", url = sourceUrl },
        },
    }
    return AppStore.installApp(app)
end

function AppStore.uninstall(appId)
    local reg = AppStore.loadInstalled()
    local entry = reg[appId]
    if not entry then return false, "App not installed" end
    if fs and entry.dir and fs.exists(entry.dir) then
        pcall(fs.delete, entry.dir)
    end
    reg[appId] = nil
    AppStore.saveInstalled(reg)
    return true
end

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function askInput(title, prompt, defaultVal, theme)
    term.setBackgroundColor(theme.interface.background)
    term.clear()
    writePad(1, " " .. title, theme.interface.text, theme.interface.panel)
    term.setCursorPos(2, 3)
    term.setTextColor(theme.interface.muted)
    term.write(prompt)
    term.setCursorPos(2, 5)
    term.setTextColor(theme.interface.text)
    term.setBackgroundColor(theme.interface.panel)
    local w = term.getSize()
    term.write(string.rep(" ", w - 2))
    term.setCursorPos(2, 5)
    term.setCursorBlink(true)
    local val = read(nil, nil, nil, defaultVal or "")
    term.setCursorBlink(false)
    if not val then return nil end
    return val:gsub("^%s+", ""):gsub("%s+$", "")
end

function AppStore.runUI(settings, theme)
    local status = http and http.get and "Ready" or "HTTP disabled in CC config"
    local menu = {
        { id = "browse", label = "Browse Registry" },
        { id = "direct", label = "Install URL/Code" },
        { id = "manage", label = "Installed Apps" },
        { id = "seturl", label = "Set Registry URL" },
        { id = "back", label = "Back" },
    }
    local cursor = 1

    local function browseRegistry()
        if not settings.registryUrl or settings.registryUrl == "" then
            local url = askInput("Registry URL", "GitHub/Gist apps.json:", "", theme)
            if not url or url == "" then status = "No registry URL set" return end
            settings.registryUrl = url
            require("pebble.os.settings").save(settings)
        end
        status = "Fetching registry..."
        local apps, err = AppStore.fetchRegistry(settings.registryUrl)
        if not apps then
            status = tostring(err)
            return
        end
        if #apps == 0 then
            status = "Registry is empty"
            return
        end
        local installed = AppStore.loadInstalled()
        local idx = 1
        while true do
            local w, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()
            writePad(1, " Get Apps (" .. #apps .. ")", theme.interface.text, theme.interface.panel)
            for i = 1, math.min(#apps, h - 4) do
                local a = apps[i]
                local flag = installed[a.id] and (installed[a.id].version == tostring(a.version) and " OK" or " UP") or ""
                local line = (i == idx and ">" or " ") .. " " .. tostring(a.name):sub(1, 17) .. flag
                writePad(2 + i, line, i == idx and theme.interface.accent or theme.interface.text,
                    i == idx and theme.interface.panel or theme.interface.background)
            end
            writePad(h - 1, " " .. tostring(apps[idx].description or ""):sub(1, w - 2), theme.interface.muted, theme.interface.background)
            writePad(h, " Enter=Install  Q=Back", theme.interface.text, theme.interface.panel)
            require("pebble.os.notify").drawBanner(term, theme)

            local ev, a = os.pullEvent()
            local openInstall = false
            if ev == "char" then
                local ch = tostring(a):lower()
                if ch == "w" then idx = idx > 1 and idx - 1 or #apps
                elseif ch == "s" then idx = idx < #apps and idx + 1 or 1
                elseif ch == "q" then return end
            elseif ev == "key" then
                if a == keys.up then idx = idx > 1 and idx - 1 or #apps
                elseif a == keys.down then idx = idx < #apps and idx + 1 or 1
                elseif a == keys.escape then return
                elseif a == keys.enter then openInstall = true end
            end
            if openInstall then
                local target = apps[idx]
                term.setBackgroundColor(theme.interface.background)
                term.clear()
                writePad(1, " Confirm Install", theme.interface.text, theme.interface.panel)
                writePad(3, " " .. tostring(target.name) .. " v" .. tostring(target.version or "1.0"), theme.interface.text, theme.interface.background)
                writePad(4, " Files: " .. tostring(#(target.files or {})), theme.interface.muted, theme.interface.background)
                writePad(6, " [Y] Install  [N] Cancel", theme.interface.accent, theme.interface.background)
                while true do
                    local kev, ka = os.pullEvent()
                    local kch = (kev == "char" and type(ka) == "string") and ka:lower() or nil
                    if kch == "y" or (kev == "key" and ka == keys.enter) then
                        local ok, iErr = AppStore.installApp(target, function(i, total)
                            writePad(8, string.format(" Downloading %d/%d...", i, total), theme.interface.muted, theme.interface.background)
                        end)
                        status = ok and ("Installed " .. target.name) or tostring(iErr)
                        installed = AppStore.loadInstalled()
                        break
                    elseif kch == "n" or kch == "q" or (kev == "key" and ka == keys.escape) then
                        status = "Cancelled"
                        break
                    end
                end
            end
        end
    end

    local function manageInstalled()
        local idx = 1
        while true do
            local reg = AppStore.loadInstalled()
            local list = {}
            for _, a in pairs(reg) do list[#list + 1] = a end
            table.sort(list, function(x, y) return x.name:lower() < y.name:lower() end)
            if idx > #list then idx = math.max(1, #list) end

            local w, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()
            writePad(1, " Installed Apps", theme.interface.text, theme.interface.panel)
            if #list == 0 then
                writePad(4, " No extra apps yet.", theme.interface.muted, theme.interface.background)
            else
                for i = 1, math.min(#list, h - 3) do
                    local a = list[i]
                    local line = (i == idx and ">" or " ") .. " " .. a.name .. " v" .. a.version
                    writePad(2 + i, line, i == idx and theme.interface.accent or theme.interface.text,
                        i == idx and theme.interface.panel or theme.interface.background)
                end
            end
            writePad(h, " [X] Remove  [Q] Back", theme.interface.text, theme.interface.panel)
            require("pebble.os.notify").drawBanner(term, theme)

            local ev, a = os.pullEvent()
            if ev == "char" then
                local ch = tostring(a):lower()
                if ch == "w" then idx = idx > 1 and idx - 1 or math.max(1, #list)
                elseif ch == "s" then idx = idx < #list and idx + 1 or 1
                elseif ch == "x" and list[idx] then
                    AppStore.uninstall(list[idx].id)
                    status = "Removed " .. list[idx].name
                elseif ch == "q" then
                    return
                end
            elseif ev == "key" then
                if a == keys.up then idx = idx > 1 and idx - 1 or math.max(1, #list)
                elseif a == keys.down then idx = idx < #list and idx + 1 or 1
                elseif a == keys.escape then
                    return
                end
            end
        end
    end

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " PebbleOS App Store", theme.interface.text, theme.interface.panel)
        for i = 1, #menu do
            local isSel = (i == cursor)
            writePad(3 + i, (isSel and " > " or "   ") .. menu[i].label,
                isSel and theme.interface.accent or theme.interface.text,
                isSel and theme.interface.panel or theme.interface.background)
        end
        writePad(h - 2, " GitHub / Gist / Pastebin", theme.interface.muted, theme.interface.background)
        writePad(h - 1, " " .. status:sub(1, w - 2), theme.interface.accent, theme.interface.background)
        writePad(h, " Tap/Enter Select  Q=Back", theme.interface.text, theme.interface.panel)
        require("pebble.os.notify").drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        local chosen = nil
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then cursor = cursor > 1 and cursor - 1 or #menu
            elseif ch == "s" then cursor = cursor < #menu and cursor + 1 or 1
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.up then cursor = cursor > 1 and cursor - 1 or #menu
            elseif a == keys.down then cursor = cursor < #menu and cursor + 1 or 1
            elseif a == keys.enter then chosen = menu[cursor].id
            elseif a == keys.escape then return end
        elseif ev == "mouse_click" then
            local nAct = require("pebble.os.notify").handleClick(b, c, w)
            if not nAct then
                local row = c - 3
                if row >= 1 and row <= #menu then
                    cursor = row
                    chosen = menu[row].id
                elseif c == h then
                    return
                end
            end
        end

        if chosen == "browse" then
            browseRegistry()
        elseif chosen == "direct" then
            local name = askInput("Install App", "App name (short):", "", theme)
            if name and name ~= "" then
                local src = askInput("Source", "Pastebin code / raw URL:", "", theme)
                if src and src ~= "" then
                    local ok, err = AppStore.installDirectFile(name, src)
                    status = ok and ("Installed " .. name) or tostring(err)
                end
            end
        elseif chosen == "manage" then
            manageInstalled()
        elseif chosen == "seturl" then
            local url = askInput("Registry URL", "GitHub/Gist apps.json:", settings.registryUrl, theme)
            if url ~= nil then
                settings.registryUrl = url
                require("pebble.os.settings").save(settings)
                status = url == "" and "Cleared registry URL" or "Registry URL saved"
            end
        elseif chosen == "back" then
            return
        end
    end
end

return AppStore
