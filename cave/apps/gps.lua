-- cave/apps/gps.lua
-- GPS Radar & Player Locator for CaveOS (26x20).
-- Requires 4 chunk-loaded GPS host towers in the same dimension to compute coordinates.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local ClientNet = require("cave.chess.client_net")
local GpsClient = require("cave.os.gps_client")
local Settings = require("cave.os.settings")

local GpsApp = {}

local ZOOMS = { 25, 100, 250, 1000, 4000 }

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function distance2d(ax, az, bx, bz)
    local dx = bx - ax
    local dz = bz - az
    return math.floor(math.sqrt(dx * dx + dz * dz) + 0.5)
end

function GpsApp.run(settings, theme)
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

    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " GPS Radar", theme.interface.text, theme.interface.panel)
    writePad(3, " Connecting to Hub...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    writePad(4, " Getting GPS fix...", theme.interface.accent, theme.interface.background)
    local myFix = GpsClient.sendToNet(net, settings, ClientNet, true)
    local players = {}
    local view = "radar" -- "radar" | "list"
    local zoomIdx = 2 -- 100m default
    local scroll = 0
    local status = ""

    ClientNet.send(net, "gps_list_request", {})
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    local refreshTimer = os.startTimer(10)

    local function drawRadar(w, h)
        local radius = ZOOMS[zoomIdx]
        local rLeft = 2
        local rTop = 3
        local rW = 23
        local rH = 13
        local cx = rLeft + math.floor(rW / 2)
        local cy = rTop + math.floor(rH / 2)

        writePad(1, string.format(" CaveCorp GPS %12s", tostring(radius) .. "m"), colors.black, colors.lightBlue)

        -- Radar border frame with subtle corner ticks
        term.setBackgroundColor(theme.interface.background)
        term.setTextColor(colors.lightBlue)
        term.setCursorPos(rLeft - 1, rTop - 1); term.write("+" .. string.rep("-", rW) .. "+")
        term.setCursorPos(rLeft - 1, rTop + rH); term.write("+" .. string.rep("-", rW) .. "+")

        -- Dark radar field + faint crosshairs
        for y = rTop, rTop + rH - 1 do
            term.setCursorPos(rLeft - 1, y)
            term.setBackgroundColor(theme.interface.background)
            term.setTextColor(colors.lightBlue)
            term.write("|")
            term.setCursorPos(rLeft, y)
            term.setBackgroundColor(colors.gray)
            term.setTextColor(colors.lightGray)
            term.write(string.rep(" ", rW))
            term.setCursorPos(rLeft + rW, y)
            term.setBackgroundColor(theme.interface.background)
            term.setTextColor(colors.lightBlue)
            term.write("|")
        end
        for x = rLeft, rLeft + rW - 1 do
            term.setCursorPos(x, cy)
            term.setBackgroundColor(colors.gray)
            term.setTextColor(colors.lightGray)
            term.write("-")
        end
        for y = rTop, rTop + rH - 1 do
            term.setCursorPos(cx, y)
            term.setBackgroundColor(colors.gray)
            term.setTextColor(colors.lightGray)
            term.write("|")
        end
        -- Compass labels
        term.setBackgroundColor(colors.gray)
        term.setTextColor(colors.yellow)
        term.setCursorPos(cx, rTop); term.write("N")
        term.setTextColor(colors.white)
        term.setCursorPos(cx, rTop + rH - 1); term.write("S")
        term.setCursorPos(rLeft, cy); term.write("W")
        term.setCursorPos(rLeft + rW - 1, cy); term.write("E")

        local refX = myFix and myFix.x or 0
        local refZ = myFix and myFix.z or 0
        local halfW = math.floor(rW / 2) - 1
        local halfH = math.floor(rH / 2) - 1

        -- Plot tracked players (skip self)
        local closestText = "Players tracked: " .. tostring(#players)
        local bestDist = nil
        for _, p in ipairs(players) do
            if tostring(p.username):lower() ~= tostring(net.username):lower() then
                local dx = (p.x - refX)
                local dz = (p.z - refZ)
                local px = cx + math.floor((dx / radius) * halfW + 0.5)
                local py = cy + math.floor((dz / radius) * halfH + 0.5)
                if px < rLeft then px = rLeft end
                if px > rLeft + rW - 1 then px = rLeft + rW - 1 end
                if py < rTop then py = rTop end
                if py > rTop + rH - 1 then py = rTop + rH - 1 end
                term.setCursorPos(px, py)
                term.setBackgroundColor(p.online and colors.lime or colors.orange)
                term.setTextColor(colors.black)
                term.write(tostring(p.username or "?"):sub(1, 1):upper())

                if myFix then
                    local d = distance2d(myFix.x, myFix.z, p.x, p.z)
                    if not bestDist or d < bestDist then
                        bestDist = d
                        closestText = "Near: " .. tostring(p.username):sub(1, 10) .. " " .. tostring(d) .. "m"
                    end
                end
            end
        end

        -- Center marker (you)
        term.setCursorPos(cx, cy)
        term.setBackgroundColor(myFix and colors.cyan or colors.red)
        term.setTextColor(colors.white)
        term.write("+")

        if myFix then
            writePad(17, string.format(" %d,%d,%d (Always On)",
                math.floor(myFix.x + 0.5), math.floor(myFix.y + 0.5), math.floor(myFix.z + 0.5)),
                theme.interface.accent, theme.interface.background)
        else
            writePad(17, " No 4 GPS towers found", theme.interface.warning, theme.interface.background)
        end
        writePad(18, " " .. (status ~= "" and status or closestText), theme.interface.muted, theme.interface.background)
        writePad(19, " [+]In  [-]Out   [R]Sync", theme.interface.text, theme.interface.background)
        writePad(20, " [M]List        [Q]Home", theme.interface.text, theme.interface.panel)
    end

    local function drawList(w, h)
        writePad(1, " CaveCorp GPS (" .. tostring(#players) .. ")", colors.black, colors.lightBlue)
        local maxItems = math.max(1, math.floor((h - 4) / 2))
        if scroll > math.max(0, #players - maxItems) then
            scroll = math.max(0, #players - maxItems)
        end
        if #players == 0 then
            writePad(4, " No GPS fixes yet.", theme.interface.muted, theme.interface.background)
            writePad(6, " Build 4 GPS host towers", theme.interface.muted, theme.interface.background)
            writePad(7, " (install.lua -> Role 4)", theme.interface.muted, theme.interface.background)
        else
            for i = 1, maxItems do
                local p = players[scroll + i]
                if not p then break end
                local y = 2 + (i - 1) * 2
                local distStr = ""
                if myFix and tostring(p.username):lower() ~= tostring(net.username):lower() then
                    distStr = " " .. tostring(distance2d(myFix.x, myFix.z, p.x, p.z)) .. "m"
                end
                local tag = p.online and "ON" or "OFF"
                local line1 = string.format(" %-12s %s%s", tostring(p.username):sub(1, 12), tag, distStr)
                local line2 = string.format("   %d, %d, %d",
                    math.floor(p.x + 0.5), math.floor(p.y + 0.5), math.floor(p.z + 0.5))
                writePad(y, line1, p.online and theme.interface.accent or theme.interface.muted, theme.interface.background)
                writePad(y + 1, line2, theme.interface.text, theme.interface.background)
            end
        end
        writePad(19, " [R] Refresh  GPS: ON", theme.interface.text, theme.interface.background)
        writePad(20, " [M]Radar       [Q]Home", theme.interface.text, theme.interface.panel)
    end

    local function doRefresh()
        status = "Refreshing..."
        myFix = GpsClient.sendToNet(net, settings, ClientNet, true)
        ClientNet.send(net, "gps_list_request", {})
        status = myFix and "GPS updated" or "No 4 GPS towers"
    end

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        if view == "radar" then
            drawRadar(w, h)
        else
            drawList(w, h)
        end
        local okN, Notify = pcall(require, "cave.os.notify")
        if okN and Notify then Notify.drawBanner(term, theme) end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "timer" and a == refreshTimer then
            local fx = GpsClient.locate(0.8)
            if fx then
                myFix = fx
                ClientNet.send(net, "gps_update", { sharing = true, x = fx.x, y = fx.y, z = fx.z })
            end
            ClientNet.send(net, "gps_list_request", {})
            refreshTimer = os.startTimer(10)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" and b.type == "gps_list" and b.payload then
                players = b.payload.locations or {}
            else
                ClientNet.handleIncoming(net, a, b)
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "+" or ch == "=" or ch == "i" then zoomIdx = math.max(1, zoomIdx - 1)
            elseif ch == "-" or ch == "o" then zoomIdx = math.min(#ZOOMS, zoomIdx + 1)
            elseif ch == "m" then view = (view == "radar") and "list" or "radar"
            elseif ch == "r" then doRefresh()
            elseif ch == "w" then scroll = math.max(0, scroll - 1)
            elseif ch == "s" then scroll = scroll + 1
            elseif ch == "q" then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "key" then
            if a == keys.pageUp then zoomIdx = math.max(1, zoomIdx - 1)
            elseif a == keys.pageDown then zoomIdx = math.min(#ZOOMS, zoomIdx + 1)
            elseif a == keys.up then scroll = math.max(0, scroll - 1)
            elseif a == keys.down then scroll = scroll + 1
            elseif a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_scroll" then
            if view == "radar" then
                if a < 0 then zoomIdx = math.max(1, zoomIdx - 1)
                elseif a > 0 then zoomIdx = math.min(#ZOOMS, zoomIdx + 1) end
            else
                if a < 0 then scroll = math.max(0, scroll - 1)
                elseif a > 0 then scroll = scroll + 1 end
            end
        elseif ev == "mouse_click" then
            if okN and Notify and Notify.handleClick(b, c, w) then
                -- Banner dismissed
            elseif c == 20 then
                if b <= 10 then view = (view == "radar") and "list" or "radar"
                else ClientNet.disconnect(net); return end
            elseif c == 19 then
                if view == "radar" then
                    if b <= 7 then zoomIdx = math.max(1, zoomIdx - 1)
                    elseif b <= 15 then zoomIdx = math.min(#ZOOMS, zoomIdx + 1)
                    else doRefresh() end
                else
                    doRefresh()
                end
            end
        end
    end
end

return GpsApp
