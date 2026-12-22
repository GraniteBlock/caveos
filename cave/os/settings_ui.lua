-- cave/os/settings_ui.lua
-- Simple settings screen for username, piece style (Letters/Unicode), palette, coordinates.

local Settings = require("cave.os.settings")
local Storage = require("cave.shared.storage")
local Auth = require("cave.shared.auth")
local Themes = require("cave.os.themes")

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

function SettingsUI.promptPassword(settings, theme, title, subtitle)
    local msg = ""
    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " " .. (title or "Account Password"), theme.interface.text, theme.interface.panel)
        writePad(3, " " .. (subtitle or ("User: " .. tostring(settings.username))), theme.interface.accent, theme.interface.background)
        writePad(4, " Min 4 chars (hidden)", theme.interface.muted, theme.interface.background)
        term.setCursorPos(2, 6)
        term.setBackgroundColor(theme.interface.panel)
        term.write(string.rep(" ", math.max(10, w - 2)))
        if msg ~= "" then
            writePad(8, " " .. msg, theme.interface.error, theme.interface.background)
        end
        writePad(h, " Enter=Save", theme.interface.muted, theme.interface.background)
        term.setCursorPos(2, 6)
        term.setTextColor(theme.interface.text)
        term.setBackgroundColor(theme.interface.panel)
        term.setCursorBlink(true)
        local input = read("*")
        term.setCursorBlink(false)
        if input then
            local ok, err = Auth.isValidPassword(input)
            if ok then
                settings.authToken = Auth.deriveClientToken(settings.username, input)
                Settings.save(settings)
                return settings.authToken
            end
            msg = err
        end
    end
end

function SettingsUI.promptUsername(settings, theme, title)
    local msg = ""
    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " " .. (title or "CAVE CHESS"), theme.interface.text, theme.interface.panel)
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
                local changed = (settings.username:lower() ~= clean:lower())
                settings.username = clean
                if changed then settings.authToken = "" end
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
            { id = "pass", label = "Set/Change Pass" },
            { id = "pieces", label = "Pieces: " .. (settings.pieceStyle == "unicode" and "Unicode" or "Letters") },
            { id = "coords", label = "Coords: " .. (settings.showCoordinates and "On" or "Off") },
            { id = "hist", label = "History: " .. (settings.showMoveHistory and "On" or "Off") },
            { id = "orient", label = "Board: " .. settings.boardOrientation },
            { id = "pal", label = "Palette: " .. (settings.paletteRemapping and "Theme" or "Default") },
            { id = "theme", label = "Theme: " .. settings.themeName },
            { id = "autoup", label = "Auto-Upd: " .. (settings.autoUpdate ~= false and "On" or "Off") },
            { id = "gps", label = "GPS: Always On" },
            { id = "chkupd", label = "Check Updates" },
            { id = "back", label = "Back" },
        }
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " CaveCorp Settings", colors.black, colors.yellow)
        writePad(2, " " .. string.rep("-", 24), theme.interface.muted, theme.interface.background)
        for i = 1, #items do
            local isSel = (i == cursor)
            writePad(2 + i, (isSel and " > " or "   ") .. items[i].label,
                isSel and colors.black or theme.interface.text,
                isSel and colors.yellow or theme.interface.background)
        end
        if status ~= "" then
            writePad(h - 1, " * " .. status, colors.lime, theme.interface.background)
        end
        writePad(h, " Enter=Toggle  [Q]Back", theme.interface.text, theme.interface.panel)
        require("cave.os.notify").drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        local pick = nil
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then cursor = cursor > 1 and cursor - 1 or #items
            elseif ch == "s" then cursor = cursor < #items and cursor + 1 or 1
            elseif ch == "q" then return theme end
        elseif ev == "key" then
            if a == keys.up then cursor = cursor > 1 and cursor - 1 or #items
            elseif a == keys.down then cursor = cursor < #items and cursor + 1 or 1
            elseif a == keys.enter then pick = items[cursor].id
            elseif a == keys.escape then return theme end
        elseif ev == "mouse_click" then
            local w = term.getSize()
            if not require("cave.os.notify").handleClick(b, c, w) then
                local row = c - 2
                if row >= 1 and row <= #items then
                    cursor = row
                    pick = items[row].id
                elseif c == h then
                    return theme
                end
            end
        end

        if pick == "user" then
            local prevName = settings.username
            SettingsUI.promptUsername(settings, theme, "Switch Account")
            if settings.username ~= prevName or settings.authToken == "" then
                SettingsUI.promptPassword(settings, theme, "Account Password", "Enter password to lock/login")
            end
            status = "Account updated"
        elseif pick == "pass" then
            local oldToken = settings.authToken
            if oldToken == "" then
                SettingsUI.promptPassword(settings, theme, "Set Password", "Locks your username on server")
                status = "Password saved"
            else
                local w, h = term.getSize()
                term.setBackgroundColor(theme.interface.background)
                term.clear()
                writePad(1, " New Password", theme.interface.text, theme.interface.panel)
                writePad(3, " Min 4 chars (hidden)", theme.interface.muted, theme.interface.background)
                term.setCursorPos(2, 5)
                term.setBackgroundColor(theme.interface.panel)
                term.write(string.rep(" ", math.max(10, w - 2)))
                term.setCursorPos(2, 5)
                term.setTextColor(theme.interface.text)
                term.setCursorBlink(true)
                local newPw = read("*")
                term.setCursorBlink(false)
                local vOk, vErr = Auth.isValidPassword(newPw)
                if not vOk then
                    status = vErr
                else
                    local newToken = Auth.deriveClientToken(settings.username, newPw)
                    local ClientNet = require("cave.chess.client_net")
                    local net = ClientNet.new()
                    local jOk, jErr = ClientNet.connectAndJoin(net, settings.username, 3, oldToken)
                    if not jOk then
                        status = tostring(jErr or "Server offline")
                    else
                        local _, reqID = ClientNet.send(net, "password_change_request", {
                            oldToken = oldToken,
                            newToken = newToken,
                        })
                        local wt = os.startTimer(4)
                        status = "No server reply"
                        while true do
                            local ev2, a2, b2 = os.pullEvent()
                            if ev2 == "rednet_message" and a2 == net.serverID and type(b2) == "table"
                                and b2.type == "password_change_result" and b2.requestID == reqID then
                                if b2.success then
                                    settings.authToken = newToken
                                    Settings.save(settings)
                                    status = "Password updated!"
                                else
                                    status = b2.payload and b2.payload.message or "Update failed"
                                end
                                break
                            elseif ev2 == "timer" and a2 == wt then
                                break
                            end
                        end
                        ClientNet.disconnect(net)
                    end
                end
            end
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
        elseif pick == "autoup" then
            settings.autoUpdate = not (settings.autoUpdate ~= false)
            Settings.save(settings)
            status = "Auto-update: " .. (settings.autoUpdate and "On" or "Off")
        elseif pick == "gps" then
            settings.gpsShare = true
            Settings.save(settings)
            status = "GPS is always tracked"
        elseif pick == "chkupd" then
            local okU, Updater = pcall(require, "cave.os.updater")
            if okU and Updater then
                Updater.autoCheckAndUpdate("pocket", true)
            else
                status = "Updater missing"
            end
            Themes.apply(term, theme, settings.paletteRemapping)
        elseif pick == "back" then
            return theme
        end
    end
end

return SettingsUI
