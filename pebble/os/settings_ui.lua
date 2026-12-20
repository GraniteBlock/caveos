-- pebble/os/settings_ui.lua
-- Simple settings screen for username, piece style (Letters/Unicode), palette, coordinates.

local Settings = require("pebble.os.settings")
local Storage = require("pebble.shared.storage")
local Themes = require("pebble.os.themes")

local SettingsUI = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

function SettingsUI.promptUsername(settings, theme, title)
    local msg = ""
    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " " .. (title or "PEBBLE CHESS"), theme.interface.text, theme.interface.panel)
        writePad(3, " Choose a username", theme.interface.text, theme.interface.background)
        writePad(4, " 3-16 chars: A-Z 0-9 _", theme.interface.muted, theme.interface.background)
        term.setCursorPos(2, 6)
        term.setBackgroundColor(theme.interface.panel)
        term.write(string.rep(" ", math.max(10, w - 2)))
        if msg ~= "" then
            writePad(8, " " .. msg, theme.interface.error, theme.interface.background)
        end
        writePad(h, " Enter=Continue", theme.interface.muted, theme.interface.background)
        term.setCursorPos(2, 6)
        term.setTextColor(theme.interface.text)
        term.setBackgroundColor(theme.interface.panel)
        term.setCursorBlink(true)
        local input = read(nil, nil, nil, settings.username or "")
        term.setCursorBlink(false)
        if input then
            local clean = input:gsub("^%s+", ""):gsub("%s+$", "")
            local ok, err = Storage.isValidUsername(clean)
            if ok then
                settings.username = clean
                settings.firstRunDone = true
                Settings.save(settings)
                return clean
            end
            msg = err
        end
    end
end

function SettingsUI.run(settings, theme)
    local cursor = 1
    local status = ""

    while true do
        local items = {
            { id = "user", label = "User: " .. (settings.username ~= "" and settings.username or "(set)") },
            { id = "pieces", label = "Pieces: " .. (settings.pieceStyle == "unicode" and "Unicode" or "Letters") },
            { id = "coords", label = "Coords: " .. (settings.showCoordinates and "On" or "Off") },
            { id = "hist", label = "History: " .. (settings.showMoveHistory and "On" or "Off") },
            { id = "orient", label = "Board: " .. settings.boardOrientation },
            { id = "pal", label = "Palette: " .. (settings.paletteRemapping and "Theme" or "Default") },
            { id = "theme", label = "Theme: " .. settings.themeName },
            { id = "back", label = "Back" },
        }
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Settings", theme.interface.text, theme.interface.panel)
        for i = 1, #items do
            local isSel = (i == cursor)
            writePad(2 + i, (isSel and " > " or "   ") .. items[i].label,
                isSel and theme.interface.accent or theme.interface.text,
                isSel and theme.interface.panel or theme.interface.background)
        end
        if status ~= "" then
            writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
        end
        writePad(h, " Enter=Toggle  Q=Back", theme.interface.text, theme.interface.panel)

        local ev, a, _, c = os.pullEvent()
        local pick = nil
        if ev == "key" then
            if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or #items
            elseif a == keys.down or a == keys.s then cursor = cursor < #items and cursor + 1 or 1
            elseif a == keys.enter then pick = items[cursor].id
            elseif a == keys.q or a == keys.escape then return theme end
        elseif ev == "mouse_click" then
            local row = c - 2
            if row >= 1 and row <= #items then
                cursor = row
                pick = items[row].id
            elseif c == h then
                return theme
            end
        end

        if pick == "user" then
            SettingsUI.promptUsername(settings, theme, "Change Username")
            status = "Username saved"
        elseif pick == "pieces" then
            settings.pieceStyle = (settings.pieceStyle == "letters") and "unicode" or "letters"
            Settings.save(settings)
            status = "Pieces: " .. settings.pieceStyle
        elseif pick == "coords" then
            settings.showCoordinates = not settings.showCoordinates
            Settings.save(settings)
        elseif pick == "hist" then
            settings.showMoveHistory = not settings.showMoveHistory
            Settings.save(settings)
        elseif pick == "orient" then
            settings.boardOrientation = (settings.boardOrientation == "white") and "black" or "white"
            Settings.save(settings)
        elseif pick == "pal" then
            settings.paletteRemapping = not settings.paletteRemapping
            Settings.save(settings)
            Themes.apply(term, theme, settings.paletteRemapping)
        elseif pick == "theme" then
            local names = Themes.list()
            local idx = 1
            for i, n in ipairs(names) do
                if n == settings.themeName then idx = (i % #names) + 1 break end
            end
            settings.themeName = names[idx]
            Settings.save(settings)
            theme = Themes.load(settings.themeName)
            Themes.apply(term, theme, settings.paletteRemapping)
        elseif pick == "back" then
            return theme
        end
    end
end

return SettingsUI
