-- pebble/apps/directory.lua
-- Live People Online & Leaderboard directory from the Pebble Home Server Hub.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local ClientNet = require("pebble.chess.client_net")

local Directory = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

function Directory.run(settings, theme)
    local net = ClientNet.new()
    local mOk, mErr = ClientNet.ensureModem()
    if not mOk then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(4, " Craft Pocket+EnderModem", theme.interface.text, theme.interface.background)
        writePad(5, " together to attach it.", theme.interface.muted, theme.interface.background)
        if mErr then writePad(7, " " .. tostring(mErr), theme.interface.muted, theme.interface.background) end
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    local tab = "online" -- "online" | "leaders"
    local online = {}
    local leaders = {}
    ClientNet.send(net, "directory_request", {})
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, tab == "online" and " People Online" or " Top Winners", theme.interface.text, theme.interface.panel)
        local list = tab == "online" and online or leaders
        if #list == 0 then
            writePad(4, " None yet.", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(#list, h - 3) do
                local item = list[i]
                local line
                if tab == "online" then
                    line = string.format(" %-15s %s", tostring(item.username):sub(1, 15), tostring(item.status):sub(1, 8))
                else
                    line = string.format(" %d. %-13s %dW", i, tostring(item.username):sub(1, 13), item.wins or 0)
                end
                writePad(2 + i, line, theme.interface.text, theme.interface.background)
            end
        end
        writePad(h, " [T]Tab [R]Ref [Q]Back", theme.interface.text, theme.interface.panel)
        local okN, Notify = pcall(require, "pebble.os.notify")
        if okN and Notify then Notify.drawBanner(term, theme) end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" and b.type == "directory_snapshot" and b.payload then
                online = b.payload.online or {}
                leaders = b.payload.leaders or {}
            else
                ClientNet.handleIncoming(net, a, b)
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "t" then tab = tab == "online" and "leaders" or "online"
            elseif ch == "r" then ClientNet.send(net, "directory_request", {})
            elseif ch == "q" then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "key" then
            if a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_click" then
            local w = term.getSize()
            if okN and Notify and Notify.handleClick(b, c, w) then
                -- Banner dismissed
            elseif c == h then
                if b <= 8 then tab = tab == "online" and "leaders" or "online"
                elseif b <= 15 then ClientNet.send(net, "directory_request", {})
                else ClientNet.disconnect(net); return end
            end
        end
    end
end

return Directory
