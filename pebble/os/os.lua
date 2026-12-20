-- pebble/os/os.lua
-- PebbleOS: custom lightweight OS for CC:Tweaked Advanced Pocket Computers (26x20).
-- Features auto-boot, zero-config first-run wizard, xpcall app isolation, safe palette
-- restoration, Ender Modem indicator, App Store, Themes, Settings, Files, and Shell.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Transport = require("pebble.shared.transport")
local Palette = require("pebble.shared.palette")
local Settings = require("pebble.os.settings")
local Themes = require("pebble.os.themes")
local SettingsUI = require("pebble.os.settings_ui")
local ThemeEditor = require("pebble.os.theme_editor")
local AppStore = require("pebble.os.app_store")
local FilesApp = require("pebble.os.files_app")
local Updater = require("pebble.os.updater")

local PebbleOS = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function formatClock()
    if textutils and textutils.formatTime and os.time then
        local ok, s = pcall(textutils.formatTime, os.time(), true)
        if ok then return s end
    end
    return "--:--"
end

local function runSandboxed(name, fn, theme)
    local ok, err = xpcall(fn, function(e)
        return tostring(e)
    end)
    -- Always restore active theme palette if an app changed it.
    term.setCursorBlink(false)
    if not ok then
        Storage.log("ERROR", "App crashed [" .. tostring(name) .. "]: " .. tostring(err))
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " App Error", theme.interface.text, theme.interface.error)
        writePad(3, " " .. tostring(name) .. " stopped.", theme.interface.text, theme.interface.background)
        local msg = tostring(err)
        local row = 5
        local pos = 1
        local maxCols = math.max(10, w - 2)
        while pos <= #msg and row < h do
            writePad(row, " " .. msg:sub(pos, pos + maxCols - 1), theme.interface.muted, theme.interface.background)
            pos = pos + maxCols
            row = row + 1
        end
        writePad(h, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key")
    end
end

function PebbleOS.run()
    local settings = Settings.load()
    local theme = Themes.load(settings.themeName)
    Themes.apply(term, theme, settings.paletteRemapping)

    -- Zero-config first-run setup: ask for username + password once.
    if not settings.firstRunDone or settings.username == "" then
        SettingsUI.promptUsername(settings, theme, "Welcome to PebbleOS")
    end
    if not settings.authToken or settings.authToken == "" then
        SettingsUI.promptPassword(settings, theme, "Set Password", "Protects " .. settings.username)
    end

    -- Attempt to open Ender/wireless modem automatically (non-fatal if absent).
    Transport.openWireless()

    -- Check for OTA updates silently on boot (preserves /pebble_data/, never blocks offline).
    if settings.autoUpdate ~= false then
        pcall(Updater.autoCheckAndUpdate, "pocket", false)
        Themes.apply(term, theme, settings.paletteRemapping)
    end

    local function runModule(title, modName, fn)
        runSandboxed(title, function()
            local mod = require(modName)
            fn(mod)
        end, theme)
        theme = Themes.load(settings.themeName)
        Themes.apply(term, theme, settings.paletteRemapping)
    end

    local function runAppsDrawer()
        local cursor = 1
        local scroll = 0
        while true do
            local apps = {
                { id = "chess", label = "Pebble Chess", hint = "Online 8x8 chess" },
                { id = "connect4", label = "Connect 4", hint = "Online 7x6 game" },
                { id = "tictactoe", label = "Tic-Tac-Toe", hint = "Online 3x3 game" },
                { id = "chat", label = "Pebble Chat", hint = "Live server chat" },
                { id = "mail", label = "Pebble Mail", hint = "Offline inbox" },
                { id = "directory", label = "People Online", hint = "Players & ranks" },
                { id = "status", label = "Server Status", hint = "Hub info & update" },
            }
            local installed = AppStore.loadInstalled()
            local extraIds = {}
            for id in pairs(installed) do extraIds[#extraIds + 1] = id end
            table.sort(extraIds)
            for _, id in ipairs(extraIds) do
                local a = installed[id]
                apps[#apps + 1] = {
                    id = "app:" .. id,
                    label = a.name,
                    hint = "v" .. tostring(a.version),
                    entry = a.entry,
                }
            end
            apps[#apps + 1] = { id = "back", label = "Back", hint = "Home screen" }

            if cursor > #apps then cursor = #apps end
            local _, h = term.getSize()
            local listTop = 3
            local visible = math.max(1, h - 5)
            if cursor <= scroll then scroll = cursor - 1 end
            if cursor > scroll + visible then scroll = cursor - visible end

            term.setBackgroundColor(theme.interface.background)
            term.clear()
            writePad(1, " Apps (" .. tostring(#apps - 1) .. ")", theme.interface.text, theme.interface.panel)
            for i = 1, visible do
                local idx = scroll + i
                local a = apps[idx]
                if not a then break end
                local isSel = (idx == cursor)
                writePad(listTop + i - 1, (isSel and " > " or "   ") .. a.label,
                    isSel and theme.interface.text or theme.interface.muted,
                    isSel and theme.interface.panel or theme.interface.background)
            end
            if apps[cursor] then
                writePad(h - 1, " " .. apps[cursor].hint, theme.interface.muted, theme.interface.background)
            end
            writePad(h, " Ent/Tap Open  [Q] Back", theme.interface.text, theme.interface.panel)

            local ev, a, b, c = os.pullEvent()
            local pick = nil
            if ev == "key" then
                if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or #apps
                elseif a == keys.down or a == keys.s then cursor = cursor < #apps and cursor + 1 or 1
                elseif a == keys.enter then pick = apps[cursor]
                elseif a == keys.q or a == keys.escape then return end
            elseif ev == "mouse_click" then
                local idx = scroll + (c - listTop) + 1
                if c >= listTop and c < listTop + visible and apps[idx] then
                    cursor = idx
                    pick = apps[idx]
                elseif c == h then
                    return
                end
            elseif ev == "terminate" then
                return
            end

            if pick then
                if pick.id == "back" then
                    return
                elseif pick.id == "chess" then
                    runModule("Pebble Chess", "pebble.chess.screens", function(m) m.run(settings, theme) end)
                elseif pick.id == "connect4" then
                    runModule("Connect 4", "pebble.games.connect4_ui", function(m) m.run(settings, theme) end)
                elseif pick.id == "tictactoe" then
                    runModule("Tic-Tac-Toe", "pebble.games.tictactoe_ui", function(m) m.run(settings, theme) end)
                elseif pick.id == "chat" then
                    runModule("Pebble Chat", "pebble.apps.chat", function(m) m.run(settings, theme) end)
                elseif pick.id == "mail" then
                    runModule("Pebble Mail", "pebble.apps.mail", function(m) m.run(settings, theme) end)
                elseif pick.id == "directory" then
                    runModule("People Online", "pebble.apps.directory", function(m) m.run(settings, theme) end)
                elseif pick.id == "status" then
                    runModule("Server Status", "pebble.apps.server_status", function(m) m.run(settings, theme) end)
                elseif pick.entry then
                    runSandboxed(pick.label, function()
                        if fs.exists(pick.entry) then
                            local ok, err = shell.run(pick.entry)
                            if not ok then error(err or "App exited with error") end
                        else
                            error("Missing entry: " .. pick.entry)
                        end
                    end, theme)
                    Themes.apply(term, theme, settings.paletteRemapping)
                end
            end
        end
    end

    local cursor = 1
    local clockTimer = os.startTimer(5)

    local entries = {
        { id = "apps", label = "Apps", hint = "Games & online apps" },
        { id = "store", label = "Get Apps", hint = "GitHub/Gist store" },
        { id = "themes", label = "Themes", hint = "Edit colors" },
        { id = "settings", label = "Settings", hint = "Prefs & updates" },
        { id = "files", label = "Files", hint = "Browse disk" },
        { id = "shell", label = "Shell", hint = "CraftOS" },
    }

    while true do
        if cursor > #entries then cursor = #entries end

        local w, h = term.getSize()
        local modemLabel = Transport.hasWireless() and "M:OK" or "M:--"
        local cid = "#" .. tostring(os.getComputerID and os.getComputerID() or 0)
        local top = " " .. formatClock() .. "  " .. modemLabel .. string.rep(" ", math.max(1, w - 12 - #cid)) .. cid

        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, top, theme.interface.text, theme.interface.panel)
        writePad(2, " PebbleOS " .. config.version:sub(1, 3) .. " " .. settings.username, theme.interface.accent, theme.interface.background)

        local listTop = 4
        local maxRows = math.max(1, h - 5)
        for i = 1, math.min(#entries, maxRows) do
            local e = entries[i]
            local isSel = (i == cursor)
            local y = listTop + i - 1
            writePad(y, (isSel and " > " or "   ") .. e.label,
                isSel and theme.interface.text or theme.interface.muted,
                isSel and theme.interface.panel or theme.interface.background)
        end

        local sel = entries[cursor]
        if sel then
            writePad(h - 1, " " .. sel.hint, theme.interface.muted, theme.interface.background)
        end
        writePad(h, " Tap/Enter Open  Q=Shell", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        local chosen = nil
        if ev == "timer" and a == clockTimer then
            clockTimer = os.startTimer(10)
        elseif ev == "key" then
            if a == keys.up or a == keys.w then
                cursor = cursor > 1 and cursor - 1 or #entries
            elseif a == keys.down or a == keys.s then
                cursor = cursor < #entries and cursor + 1 or 1
            elseif a == keys.enter then
                chosen = entries[cursor]
            elseif a == keys.q then
                break
            end
        elseif ev == "mouse_click" then
            local row = c - listTop + 1
            if row >= 1 and row <= #entries then
                cursor = row
                chosen = entries[row]
            elseif c == h then
                break
            end
        elseif ev == "terminate" then
            break
        end

        if chosen then
            if chosen.id == "apps" then
                runAppsDrawer()
            elseif chosen.id == "store" then
                runSandboxed("App Store", function()
                    AppStore.runUI(settings, theme)
                end, theme)
            elseif chosen.id == "themes" then
                runSandboxed("Theme Editor", function()
                    theme = ThemeEditor.run(settings) or theme
                end, theme)
            elseif chosen.id == "settings" then
                runSandboxed("Settings", function()
                    theme = SettingsUI.run(settings, theme) or theme
                end, theme)
            elseif chosen.id == "files" then
                runSandboxed("Files", function()
                    FilesApp.run(theme)
                end, theme)
            elseif chosen.id == "shell" then
                break
            end
        end
    end

    Palette.restoreAll()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print(config.osName .. " closed. Run 'startup' to reopen.")
end

return PebbleOS
