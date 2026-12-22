-- cave/apps/server_status.lua
-- Compact Home Server health & connection diagnostics + quick OTA update check.

local config = require("cave.shared.config")
local Transport = require("cave.shared.transport")
local ClientNet = require("cave.chess.client_net")
local Updater = require("cave.os.updater")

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

local function runProbe(settings)
    local info = nil
    local errText = nil
    local myID = os.getComputerID and os.getComputerID() or 0
    local mOk, mSideOrErr = ClientNet.ensureModem()
    local modemSide = mOk and tostring(Transport.getWirelessSide() or mSideOrErr) or nil
    if mOk then
        local t0 = os.epoch and os.epoch("utc") or 0
        local net = ClientNet.new()
        local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
        local t1 = os.epoch and os.epoch("utc") or t0
        if ok then
            info = {
                name = net.serverName or "Cave Server",
                lobbies = #(net.lobbies or {}),
                games = #(net.games or {}),
                serverID = net.serverID,
                pingMs = math.max(0, t1 - t0),
            }
            ClientNet.disconnect(net)
        else
            errText = tostring(err)
        end
    else
        errText = tostring(mSideOrErr or "Craft Pocket+EnderModem")
    end
    return myID, modemSide, info, errText
end

function StatusApp.run(settings, theme)
    local myID, modemSide, info, errText = runProbe(settings)

    local _, h = term.getSize()
    while true do
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " CaveCorp | Status", colors.black, colors.cyan)
        local boxBar = " +" .. string.rep("-", 22) .. "+"
        writePad(3, boxBar, colors.cyan, theme.interface.background)
        writePad(4, " | CaveOS v" .. config.version .. " #" .. tostring(myID), theme.interface.accent, theme.interface.background)
        writePad(5, " | Modem: " .. (modemSide and (modemSide .. " [ON]") or "NONE"), modemSide and colors.lime or colors.red, theme.interface.background)
        writePad(6, boxBar, colors.cyan, theme.interface.background)
        if info then
            local pMs = tonumber(info.pingMs) or 0
            local pCol = pMs < 150 and colors.lime or (pMs < 500 and colors.yellow or colors.orange)
            writePad(8, " Hub: " .. info.name, colors.lime, theme.interface.background)
            writePad(9, " ID: #" .. tostring(info.serverID) .. "  Ping: " .. tostring(info.pingMs) .. "ms", pCol, theme.interface.background)
            writePad(10, " Lobbies: " .. tostring(info.lobbies) .. "  Games: " .. tostring(info.games), theme.interface.text, theme.interface.background)
        else
            writePad(8, " Hub: NO CONNECTION", colors.red, theme.interface.background)
            writePad(9, " " .. tostring(errText), theme.interface.warning, theme.interface.background)
            if modemSide then
                writePad(11, " Check:", colors.yellow, theme.interface.background)
                writePad(12, " 1. Use ENDER Modem (>64m)", theme.interface.muted, theme.interface.background)
                writePad(13, " 2. Hub is on & loaded", theme.interface.muted, theme.interface.background)
                writePad(14, " 3. Same MC dim/Ender", theme.interface.muted, theme.interface.background)
            else
                writePad(11, " Craft Pocket Computer +", theme.interface.muted, theme.interface.background)
                writePad(12, " Ender Modem together.", theme.interface.muted, theme.interface.background)
            end
        end
        writePad(h - 1, " [R] Retest Connection", colors.yellow, theme.interface.background)
        writePad(h, " [U] Update OS  [Q]Back", theme.interface.text, theme.interface.panel)
        local okN, Notify = pcall(require, "cave.os.notify")
        if okN and Notify then Notify.drawBanner(term, theme) end

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "u" then
                Updater.autoCheckAndUpdate("pocket", true)
            elseif ch == "r" then
                writePad(6, " Testing connection...", theme.interface.accent, theme.interface.background)
                myID, modemSide, info, errText = runProbe(settings)
            elseif ch == "q" then
                return
            end
        elseif ev == "key" then
            if a == keys.escape then return end
        elseif ev == "mouse_click" then
            local w = term.getSize()
            if okN and Notify and Notify.handleClick(b, c, w) then
                -- Banner dismissed
            elseif c == h - 1 then
                writePad(6, " Testing connection...", theme.interface.accent, theme.interface.background)
                myID, modemSide, info, errText = runProbe(settings)
            elseif c == h then
                if b <= 15 then Updater.autoCheckAndUpdate("pocket", true) else return end
            end
        end
    end
end

return StatusApp
