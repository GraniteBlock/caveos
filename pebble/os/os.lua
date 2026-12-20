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
local ChessClient = require("pebble.chess.screens")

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

    -- Zero-config first-run setup: just ask for username once.
    if not settings.firstRunDone or settings.username == "" then
        SettingsUI.promptUsername(settings, theme, "Welcome to PebbleOS")
    end

    -- Attempt to open Ender/wireless modem automatically (non-fatal if absent).
    Transport.openWireless()

    local cursor = 1
    local clockTimer = os.startTimer(5)

    local function buildEntries()
        local list = {
            { id = "chess", label = "Pebble Chess", hint = "Online games" },
            { id = "store", label = "Get Apps", hint = "GitHub/Gist" },
            { id = "themes", label = "Themes", hint = "Edit colors" },
            { id = "settings", label = "Settings", hint = "Preferences" },
            { id = "files", label = "Files", hint = "Browse disk" },
        }
        -- Append installed third-party apps from App Store
        local installed = AppStore.loadInstalled()
        local extraIds = {}
        for id in pairs(installed) do extraIds[#extraIds + 1] = id end
        table.sort(extraIds)
        for _, id in ipairs(extraIds) do
            local a = installed[id]
            list[#list + 1] = {
                id = "app:" .. id,
                label = a.name,
                hint = "v" .. a.version,
                entry = a.entry,
            }
        end
        list[#list + 1] = { id = "shell", label = "Shell", hint = "CraftOS" }
        return list
    end

    while true do
        local entries = buildEntries()
        if cursor > #entries then cursor = #entries end

        local w, h = term.getSize()
        local modemLabel = Transport.hasWireless() and "M:OK" or "M:--"
        local cid = "#" .. tostring(os.getComputerID and os.getComputerID() or 0)
        local top = " " .. formatClock() .. "  " .. modemLabel .. string.rep(" ", math.max(1, w - 12 - #cid)) .. cid

        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, top, theme.interface.text, theme.interface.panel)
        writePad(2, " PebbleOS  " .. settings.username, theme.interface.accent, theme.interface.background)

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
            if chosen.id == "chess" then
                runSandboxed("Pebble Chess", function()
                    ChessClient.run(settings, theme)
                end, theme)
                theme = Themes.load(settings.themeName)
                Themes.apply(term, theme, settings.paletteRemapping)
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
            elseif chosen.entry then
                runSandboxed(chosen.label, function()
                    if fs.exists(chosen.entry) then
                        local ok, err = shell.run(chosen.entry)
                        if not ok then error(err or "App exited with error") end
                    else
                        error("Missing entry: " .. chosen.entry)
                    end
                end, theme)
                Themes.apply(term, theme, settings.paletteRemapping)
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
