-- cave/apps/tycoon.lua
-- CaveOS CaveTycoon client (26x20 Pocket + 51x19 CaveDesktop).
-- 3 crisp tabs: Businesses, Upgrades/IPO, and Leaderboard. Instant Work button + offline earnings.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")

local TycoonApp = {}

local function fmt(n)
    n = tonumber(n) or 0
    if n >= 1e9 then return string.format("%.2fB", n / 1e9)
    elseif n >= 1e6 then return string.format("%.2fM", n / 1e6)
    elseif n >= 1e3 then return string.format("%.1fK", n / 1e3)
    else return tostring(math.floor(n)) end
end

local function writePad(y, text, fg, bg, w)
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

function TycoonApp.run(settings, theme)
    local net = ClientNet.new()
    local w, h = term.getSize()
    term.setBackgroundColor(colors.black); term.clear()
    writePad(1, " CaveTycoon", colors.black, colors.yellow, w)
    writePad(3, " Syncing empire...", colors.lightGray, colors.black, w)
    if not ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken) then
        writePad(5, " Hub offline!", colors.red, colors.black, w)
        writePad(h, " Press any key...", colors.white, colors.gray, w)
        Storage.waitAnyKey(); return
    end

    local snap = nil
    local tab = "biz" -- "biz" | "up" | "top"
    local cursor = 1
    local buyQty = 1
    local status = ""

    ClientNet.send(net, "tycoon_state", {})
    local syncTimer = os.startTimer(2)
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    local function draw()
        w, h = term.getSize()
        term.setBackgroundColor(colors.black); term.clear()
        if not snap then
            writePad(1, " CaveTycoon", colors.black, colors.yellow, w)
            writePad(4, " Loading your company...", colors.white, colors.black, w)
            return
        end

        writePad(1, string.format(" CaveTycoon  [S:%d]", snap.shares or 0), colors.black, colors.yellow, w)
        writePad(2, string.format(" $%s  +$%s/s", fmt(snap.cash), fmt(snap.ips)), colors.lime, colors.gray, w)
        local mCol = (snap.marketMult and snap.marketMult > 1) and colors.lime or ((snap.marketMult and snap.marketMult < 1) and colors.red or colors.lightGray)
        writePad(3, " Market: " .. tostring(snap.market or "NORMAL"), mCol, colors.black, w)

        -- Tabs
        local tStr = string.format("%s1:Biz %s2:Up %s3:Top", tab == "biz" and "*" or " ", tab == "up" and "*" or " ", tab == "top" and "*" or " ")
        writePad(4, tStr, colors.white, colors.gray, w)

        if tab == "biz" then
            local list = snap.businesses or {}
            local y = 5
            for i = 1, #list do
                local b = list[i]
                local sel = (i == cursor)
                local cost = (buyQty == 10) and b.cost10 or b.cost1
                local mgr = b.mgr and "*" or " "
                local can = (snap.cash >= cost)
                local line = string.format("%s%s%-11s L%-2d $%s", sel and ">" or " ", mgr, b.name:sub(1, 11), b.lvl, fmt(cost))
                writePad(y, line, sel and colors.black or (can and colors.lime or colors.lightGray), sel and colors.lime or colors.black, w)
                y = y + 1
            end
            local curB = list[cursor]
            if curB and y + 1 <= h - 3 then
                writePad(y + 1, string.format(" Out: $%s/s  Mgr: %s", fmt(curB.inc), curB.mgr and "HIRED" or ("$" .. fmt(curB.mgrCost))), colors.cyan, colors.black, w)
            end
        elseif tab == "up" then
            local list = snap.upgrades or {}
            local y = 5
            for i = 1, #list do
                local u = list[i]
                local sel = (i == cursor)
                local tag = u.owned and "DONE" or ("$" .. fmt(u.cost))
                local line = string.format("%s%-14s %s", sel and ">" or " ", u.name:sub(1, 14), tag)
                writePad(y, line, sel and colors.black or (u.owned and colors.gray or (snap.cash >= u.cost and colors.lime or colors.white)), sel and colors.yellow or colors.black, w)
                y = y + 1
            end
            local curU = list[cursor]
            if curU and y + 1 <= h - 3 then
                writePad(y + 1, " " .. curU.desc, colors.cyan, colors.black, w)
            end
            if y + 3 <= h - 3 then
                local ipoCol = (snap.ipoGain > 0) and colors.lime or colors.gray
                writePad(y + 3, string.format(" [P] IPO Reset (+%d Sh)", snap.ipoGain or 0), ipoCol, colors.black, w)
            end
        else
            local top = snap.top or {}
            writePad(5, " #  Player      Shares", colors.yellow, colors.black, w)
            for i = 1, math.min(9, #top) do
                local row = top[i]
                writePad(5 + i, string.format(" %d. %-10s S:%-2d $%s", i, row.username:sub(1, 10), row.shares, fmt(row.lifetime)), i == 1 and colors.lime or colors.white, colors.black, w)
            end
        end

        if status ~= "" then writePad(h - 2, " " .. status:sub(1, w - 2), colors.yellow, colors.black, w) end
        writePad(h - 1, string.format(" [W]WORK +$%s [B]x%d [M]Mgr", fmt(snap.workPay), buyQty), colors.black, colors.lime, w)
        writePad(h, " [1-3]Tab [T]Qty  [Q]Exit", colors.white, colors.gray, w)
    end

    while true do
        draw()
        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == syncTimer then
            ClientNet.send(net, "tycoon_state", {})
            syncTimer = os.startTimer(2.5)
        elseif ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" and b.type == "tycoon_snap" and b.payload then
            snap = b.payload
            if snap.note then status = snap.note
            elseif snap.offlineEarned and snap.offlineEarned > 0 then
                status = "Idle +$" .. fmt(snap.offlineEarned) .. "!"
            end
        elseif ev == "char" then
            local ch = a:lower()
            if ch == "q" then ClientNet.disconnect(net); return
            elseif ch == "1" then tab = "biz"; cursor = 1
            elseif ch == "2" then tab = "up"; cursor = 1
            elseif ch == "3" then tab = "top"; cursor = 1
            elseif ch == "w" or ch == " " then ClientNet.send(net, "tycoon_work", {})
            elseif ch == "t" then buyQty = (buyQty == 1) and 10 or 1
            elseif ch == "p" then ClientNet.send(net, "tycoon_ipo", {})
            elseif ch == "b" and snap then
                if tab == "biz" and snap.businesses[cursor] then
                    ClientNet.send(net, "tycoon_buy", { id = snap.businesses[cursor].id, qty = buyQty })
                elseif tab == "up" and snap.upgrades[cursor] then
                    ClientNet.send(net, "tycoon_up", { id = snap.upgrades[cursor].id })
                end
            elseif ch == "m" and tab == "biz" and snap and snap.businesses[cursor] then
                ClientNet.send(net, "tycoon_mgr", { id = snap.businesses[cursor].id })
            end
        elseif ev == "key" then
            if a == keys.escape then ClientNet.disconnect(net); return
            elseif a == keys.up then
                local n = (tab == "biz" and snap and #snap.businesses) or (tab == "up" and snap and #snap.upgrades) or 1
                cursor = (cursor > 1) and (cursor - 1) or n
            elseif a == keys.down then
                local n = (tab == "biz" and snap and #snap.businesses) or (tab == "up" and snap and #snap.upgrades) or 1
                cursor = (cursor < n) and (cursor + 1) or 1
            elseif a == keys.enter and snap then
                if tab == "biz" and snap.businesses[cursor] then
                    ClientNet.send(net, "tycoon_buy", { id = snap.businesses[cursor].id, qty = buyQty })
                elseif tab == "up" and snap.upgrades[cursor] then
                    ClientNet.send(net, "tycoon_up", { id = snap.upgrades[cursor].id })
                end
            end
        elseif ev == "mouse_click" then
            local mx, my = b, c
            if my == 4 then
                if mx <= 7 then tab = "biz"; cursor = 1
                elseif mx <= 13 then tab = "up"; cursor = 1
                else tab = "top"; cursor = 1 end
            elseif my == h then
                if mx <= 9 then tab = (tab == "biz") and "up" or ((tab == "up") and "top" or "biz"); cursor = 1
                elseif mx <= 17 then buyQty = (buyQty == 1) and 10 or 1
                else ClientNet.disconnect(net); return end
            elseif my == h - 1 then
                if mx <= 14 then ClientNet.send(net, "tycoon_work", {})
                elseif mx <= 20 and snap then
                    if tab == "biz" and snap.businesses[cursor] then ClientNet.send(net, "tycoon_buy", { id = snap.businesses[cursor].id, qty = buyQty })
                    elseif tab == "up" and snap.upgrades[cursor] then ClientNet.send(net, "tycoon_up", { id = snap.upgrades[cursor].id }) end
                elseif tab == "biz" and snap and snap.businesses[cursor] then
                    ClientNet.send(net, "tycoon_mgr", { id = snap.businesses[cursor].id })
                end
            elseif tab == "biz" and my >= 5 and snap and snap.businesses[my - 4] then
                local idx = my - 4
                if cursor == idx then ClientNet.send(net, "tycoon_buy", { id = snap.businesses[idx].id, qty = buyQty }) else cursor = idx end
            elseif tab == "up" and my >= 5 and snap and snap.upgrades[my - 4] then
                local idx = my - 4
                if cursor == idx then ClientNet.send(net, "tycoon_up", { id = snap.upgrades[idx].id }) else cursor = idx end
            elseif tab == "up" and my >= 13 then
                ClientNet.send(net, "tycoon_ipo", {})
            end
        end
    end
end

return TycoonApp
