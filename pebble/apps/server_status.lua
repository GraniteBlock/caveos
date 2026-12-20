-- pebble/apps/server_status.lua
-- Compact Home Server health card + quick OTA update check for PebbleOS phones.

local config = require("pebble.shared.config")
local ClientNet = require("pebble.chess.client_net")
local Updater = require("pebble.os.updater")

local StatusApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

function StatusApp.run(settings, theme)
    local info = nil
    local errText = nil
    local mOk, mErr = ClientNet.ensureModem()
    if mOk then
        local net = ClientNet.new()
        local ok, err = ClientNet.connectAndJoin(net, settings.username, 3, settings.authToken)
        if ok then
            info = {
                name = net.serverName or "Pebble Server",
                lobbies = #(net.lobbies or {}),
                games = #(net.games or {}),
                serverID = net.serverID,
            }
            ClientNet.disconnect(net)
        else
            errText = tostring(err)
        end
    else
        errText = mErr or "Craft Pocket+EnderModem"
    end

    local _, h = term.getSize()
    while true do
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server & OS Status", theme.interface.text, theme.interface.panel)
        writePad(3, " PebbleOS: v" .. config.version, theme.interface.accent, theme.interface.background)
        if info then
            writePad(5, " Hub: " .. info.name, theme.interface.text, theme.interface.background)
            writePad(6, " Hub ID: #" .. tostring(info.serverID), theme.interface.muted, theme.interface.background)
            writePad(7, " Lobbies: " .. tostring(info.lobbies), theme.interface.text, theme.interface.background)
            writePad(8, " Games:   " .. tostring(info.games), theme.interface.text, theme.interface.background)
        else
            writePad(5, " Server: offline", theme.interface.error, theme.interface.background)
            writePad(6, " " .. tostring(errText), theme.interface.muted, theme.interface.background)
        end
        writePad(h, " [U] Update OS  [Q] Back", theme.interface.text, theme.interface.panel)
        local okN, Notify = pcall(require, "pebble.os.notify")
        if okN and Notify then Notify.drawBanner(term, theme) end

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "u" then
                Updater.autoCheckAndUpdate("pocket", true)
            elseif ch == "q" then
                return
            end
        elseif ev == "key" then
            if a == keys.escape then return end
        elseif ev == "mouse_click" then
            local w = term.getSize()
            if okN and Notify and Notify.handleClick(b, c, w) then
                -- Banner dismissed
            elseif c == h then
                if b <= 15 then Updater.autoCheckAndUpdate("pocket", true) else return end
            end
        end
    end
end

return StatusApp
