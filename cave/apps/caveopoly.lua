-- cave/apps/caveopoly.lua
-- CaveOS Caveopoly client (32-tile Classic Edition).
-- Responsive 26x20 Pocket zoomed view + 51x19 CaveDesktop full 9x9 perimeter ring,
-- with 4 tabs (Map/Deeds/Trade/Log), Hotels, Utilities, Live Auctions, Trading,
-- Turn Timer countdown, End-Game Standings, and flicker-free blit rendering.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")

local CaveopolyApp = {}

local COL_MAP = {
    lime = colors.lime, brown = colors.brown, yellow = colors.yellow,
    gray = colors.gray, cyan = colors.cyan, white = colors.white,
    green = colors.green, orange = colors.orange, red = colors.red,
    purple = colors.purple, magenta = colors.magenta, lightBlue = colors.lightBlue,
}

local function isLight(bg)
    return bg == colors.white or bg == colors.yellow or bg == colors.lime
        or bg == colors.orange or bg == colors.cyan or bg == colors.lightBlue
end

local function writePad(y, text, fg, bg, w)
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function writeAt(x, y, text, fg, bg)
    term.setCursorPos(x, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    term.write(tostring(text or ""))
end

-- 9x9 perimeter coordinates for 32 tiles (clockwise from top-left = GO)
local PERIM32 = {}
for x = 0, 8 do PERIM32[#PERIM32 + 1] = { x, 0 } end -- 1..9
for y = 1, 8 do PERIM32[#PERIM32 + 1] = { 8, y } end -- 10..17
for x = 7, 0, -1 do PERIM32[#PERIM32 + 1] = { x, 8 } end -- 18..25
for y = 7, 1, -1 do PERIM32[#PERIM32 + 1] = { 0, y } end -- 26..32

function CaveopolyApp.run(settings, theme)
    local net = ClientNet.new()
    local buf = {}
    local w, h = term.getSize()
    term.setBackgroundColor(colors.black); term.clear()
    writePad(1, " Caveopoly 32", colors.black, colors.lime, w)
    writePad(3, " Connecting to Hub...", colors.lightGray, colors.black, w)
    if not ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken) then
        writePad(5, " Hub offline!", colors.red, colors.black, w)
        writePad(h, " Press any key...", colors.white, colors.gray, w)
        Storage.waitAnyKey(); return
    end

    local rooms = {}
    local snap = nil
    local cursor = 1
    local tab = "map" -- "map" | "deeds" | "trade" | "log"
    local tradeTargetIdx = 1
    local tradeOfferCash = 0
    local tradeWantCash = 0
    local tradeOfferTile = nil
    local tradeWantTile = nil
    local status = ""

    ClientNet.send(net, "opoly_list", {})
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    local uiTimer = os.startTimer(1)

    local function findMe()
        local myLower = tostring(settings.username or ""):lower()
        for i, pl in ipairs((snap and snap.players) or {}) do
            if pl.username:lower() == myLower then return pl, i end
        end
        return nil, 0
    end

    local function timeLeftStr(endsAt)
        if not endsAt or endsAt <= 0 then return "" end
        local now = (snap and snap.serverNow) or Storage.nowEpoch()
        local sec = math.max(0, math.ceil((endsAt - now) / 1000))
        return tostring(sec) .. "s"
    end

    local function drawTabs()
        local tabs = {
            { id = "map", l = "Map" },
            { id = "deeds", l = "Deeds" },
            { id = "trade", l = "Trade" },
            { id = "log", l = "Log" },
        }
        term.setCursorPos(1, 3)
        term.setBackgroundColor(colors.black)
        term.write(string.rep(" ", w))
        local x = 1
        local tw = math.floor(w / #tabs)
        for i = 1, #tabs do
            local t = tabs[i]
            local active = (tab == t.id)
            local lbl = t.l
            if t.id == "trade" and snap and snap.trades and #snap.trades > 0 then
                lbl = "Trd*"
            end
            local pad = tw - #lbl
            local seg = string.rep(" ", math.floor(pad / 2)) .. lbl .. string.rep(" ", math.ceil(pad / 2))
            writeAt(x, 3, seg, active and colors.black or colors.lightGray, active and colors.yellow or colors.gray)
            x = x + tw
        end
    end

    local function drawFullRing(oy)
        local tiles = snap.tiles or {}
        local players = snap.players or {}
        local cw = (w >= 48) and 5 or 4
        local ox = math.max(1, math.floor((w - cw * 9) / 2) + 1)
        local rowStep = (h >= 24) and 2 or 1
        for i = 1, 32 do
            local t = tiles[i]
            local pc = PERIM32[i]
            if t and pc then
                local tx = ox + pc[1] * cw
                local ty = oy + pc[2] * rowStep
                local bg = COL_MAP[t.color] or colors.gray
                local fg = isLight(bg) and colors.black or colors.white
                local toks = ""
                for pi = 1, #players do
                    if not players[pi].bankrupt and players[pi].pos == i then
                        toks = toks .. players[pi].token
                    end
                end
                local tag = (toks ~= "") and toks or t.code:sub(1, cw)
                if t.owner and #tag < cw then
                    local mk = (t.houses or 0) >= 5 and "H" or ((t.houses or 0) > 0 and tostring(t.houses) or tostring(t.owner))
                    tag = tag:sub(1, cw - 1) .. mk
                end
                if #tag > cw then tag = tag:sub(1, cw) end
                if #tag < cw then tag = tag .. string.rep(" ", cw - #tag) end
                if ty <= h - 3 then
                    writeAt(tx, ty, tag, t.mort and colors.red or fg, bg)
                    if rowStep == 2 and ty + 1 <= h - 3 then
                        local l2 = t.owner and ("P" .. t.owner .. ((t.houses or 0) >= 5 and "H" or ((t.houses or 0) > 0 and ("*" .. t.houses) or ""))) or (t.price > 0 and ("$" .. t.price) or "")
                        if #l2 > cw then l2 = l2:sub(1, cw) end
                        if #l2 < cw then l2 = l2 .. string.rep(" ", cw - #l2) end
                        writeAt(tx, ty + 1, l2, colors.yellow, t.owner and colors.gray or colors.black)
                    end
                end
            end
        end
        -- Center summary card inside ring
        local cx = ox + cw
        local cy = oy + rowStep
        local midW = cw * 7
        local curP = players[snap.turn]
        local dStr = (snap.dice[1] > 0) and (snap.dice[1] .. "+" .. snap.dice[2]) or "Roll"
        writeAt(cx, cy, ("  CAVEOPOLY 32   Pot $" .. tostring(snap.pot or 0)):sub(1, midW), colors.lime, colors.black)
        writeAt(cx, cy + 1, ("  Dice: " .. dStr .. "   Room: " .. tostring(snap.roomID)):sub(1, midW), colors.yellow, colors.black)
        if curP then
            writeAt(cx, cy + 2, ("  Turn: " .. curP.username:sub(1, 12) .. " " .. timeLeftStr(snap.turnEndsAt)):sub(1, midW), colors.white, colors.black)
            local ct = tiles[curP.pos]
            if ct then
                local ownTxt = ct.owner and (" [P" .. ct.owner .. " R$" .. ct.rent .. "]") or (ct.price > 0 and (" [$" .. ct.price .. "]") or "")
                writeAt(cx, cy + 3, ("  At: " .. ct.name .. ownTxt):sub(1, midW), colors.cyan, colors.black)
            end
        end
        if midW >= 24 then
            local logs = snap.log or {}
            local li = logs[#logs]
            if li then writeAt(cx, cy + 5, ("  > " .. li):sub(1, midW), colors.lightGray, colors.black) end
        end
    end

    local function drawPocketMap()
        local tiles = snap.tiles or {}
        local players = snap.players or {}
        local curP = players[snap.turn]
        local focus = curP and curP.pos or 1
        -- Mini strip showing previous, current, next 2 tiles around active player
        local rowY = 5
        local strip = { ((focus - 2) % 32) + 1, focus, (focus % 32) + 1, ((focus + 1) % 32) + 1 }
        local cw = math.floor(w / 4)
        for s = 1, 4 do
            local ti = strip[s]
            local t = tiles[ti]
            if t then
                local bg = COL_MAP[t.color] or colors.gray
                local fg = isLight(bg) and colors.black or colors.white
                local x = 1 + (s - 1) * cw
                local mark = (s == 2) and ">" or " "
                local l1 = mark .. t.code
                if #l1 < cw then l1 = l1 .. string.rep(" ", cw - #l1) end
                writeAt(x, rowY, l1:sub(1, cw), fg, bg)
                local toks = ""
                for pi = 1, #players do
                    if not players[pi].bankrupt and players[pi].pos == ti then toks = toks .. players[pi].token end
                end
                local l2 = (toks ~= "" and ("P" .. toks) or (t.owner and ("O" .. t.owner) or (t.price > 0 and ("$" .. t.price) or "-")))
                if (t.houses or 0) >= 5 then l2 = l2 .. "H" elseif (t.houses or 0) > 0 then l2 = l2 .. "*" .. t.houses end
                if #l2 < cw then l2 = l2 .. string.rep(" ", cw - #l2) end
                writeAt(x, rowY + 1, l2:sub(1, cw), colors.yellow, t.owner and colors.gray or colors.black)
            end
        end
        -- Focused Tile Deed Card
        local ct = tiles[focus]
        if ct then
            local bg = COL_MAP[ct.color] or colors.gray
            writePad(8, " #" .. ct.i .. " " .. ct.name, isLight(bg) and colors.black or colors.white, bg, w)
            local info = ""
            if ct.kind == "prop" or ct.kind == "rail" or ct.kind == "util" then
                local oName = ct.owner and (players[ct.owner] and players[ct.owner].username:sub(1, 8) or ("P" .. ct.owner)) or "Bank"
                local lvl = (ct.houses or 0) >= 5 and "HOTEL" or ((ct.houses or 0) > 0 and (ct.houses .. " Hse") or "Base")
                info = string.format(" $%d R$%d %s %s", ct.price, ct.rent, lvl, oName)
            else
                info = " Special tile"
            end
            writePad(9, info, colors.white, colors.gray, w)
        end
        -- Player strip
        for i = 1, math.min(4, #players) do
            local pl = players[i]
            local py = 10 + i
            local isT = (i == snap.turn)
            local tag = string.format("%s%d %-8s $%-4d P%d", isT and ">" or " ", i, pl.username:sub(1, 8), pl.cash, pl.props or 0)
            if pl.bankrupt then tag = " X " .. pl.username:sub(1, 8) .. " OUT" end
            writePad(py, tag, pl.bankrupt and colors.red or (isT and colors.lime or colors.white), colors.black, w)
        end
        -- Latest event line
        local logs = snap.log or {}
        if logs[#logs] and h >= 17 then
            writePad(16, " " .. logs[#logs]:sub(1, w - 2), colors.yellow, colors.black, w)
        end
    end

    local function drawDeeds(myIdx)
        local deeds = {}
        for i, t in ipairs(snap.tiles or {}) do
            if t.owner == myIdx then deeds[#deeds + 1] = t end
        end
        if #deeds == 0 then
            writePad(6, " No properties owned yet.", colors.lightGray, colors.black, w)
            writePad(8, " Land on tiles or bid in", colors.gray, colors.black, w)
            writePad(9, " auctions to build sets!", colors.gray, colors.black, w)
            return
        end
        if cursor > #deeds then cursor = #deeds end
        if cursor < 1 then cursor = 1 end
        local maxRows = h - 7
        local startI = math.max(1, cursor - math.floor(maxRows / 2))
        for r = 0, maxRows - 1 do
            local idx = startI + r
            local t = deeds[idx]
            if not t then break end
            local sel = (idx == cursor)
            local mk = t.mort and "MORT" or ((t.houses or 0) >= 5 and "HTL" or ((t.houses or 0) > 0 and ("H" .. t.houses) or (t.fullSet and "SET" or "-")))
            writePad(5 + r, string.format("%s%-10s R$%-4d %s", sel and ">" or " ", t.name:sub(1, 10), t.rent, mk), sel and colors.black or colors.white, sel and colors.lime or colors.black, w)
        end
        local sd = deeds[cursor]
        if sd then
            writePad(h - 2, string.format(" [B]Up:$%d [M]Mort/Sell", sd.houseCost > 0 and sd.houseCost or 0), colors.black, colors.yellow, w)
        end
    end

    local function drawTrade(myP, myIdx)
        local players = snap.players or {}
        -- Incoming trade banner first
        local incoming = nil
        for _, tr in ipairs(snap.trades or {}) do
            if tr.toIdx == myIdx then incoming = tr; break end
        end
        if incoming then
            writePad(5, " INCOMING TRADE OFFER!", colors.black, colors.yellow, w)
            writePad(6, " From: " .. incoming.fromName:sub(1, 12), colors.white, colors.black, w)
            writePad(7, string.format(" Gives: $%d + %d deed(s)", incoming.offerCash, #(incoming.offerTiles or {})), colors.lime, colors.black, w)
            writePad(8, string.format(" Wants: $%d + %d deed(s)", incoming.wantCash, #(incoming.wantTiles or {})), colors.orange, colors.black, w)
            writePad(10, " [Y] ACCEPT   [N] DECLINE", colors.black, colors.lime, w)
            return
        end
        local others = {}
        for i, pl in ipairs(players) do
            if i ~= myIdx and not pl.bankrupt then others[#others + 1] = { idx = i, pl = pl } end
        end
        if #others == 0 then
            writePad(6, " No players to trade.", colors.lightGray, colors.black, w)
            return
        end
        if tradeTargetIdx > #others then tradeTargetIdx = 1 end
        local tgt = others[tradeTargetIdx]
        writePad(5, " Trade w/: " .. tgt.pl.username:sub(1, 10) .. " [Tab]", colors.cyan, colors.black, w)
        writePad(7, string.format(" Offer $: %-4d [1]+50 [2]-", tradeOfferCash), colors.lime, colors.black, w)
        writePad(8, string.format(" Want  $: %-4d [3]+50 [4]-", tradeWantCash), colors.orange, colors.black, w)
        local myDeeds = {}
        for _, t in ipairs(snap.tiles or {}) do if t.owner == myIdx and (t.houses or 0) == 0 then myDeeds[#myDeeds + 1] = t end end
        local thDeeds = {}
        for _, t in ipairs(snap.tiles or {}) do if t.owner == tgt.idx and (t.houses or 0) == 0 then thDeeds[#thDeeds + 1] = t end end
        local oLbl = "None"
        if tradeOfferTile then for _, t in ipairs(myDeeds) do if t.i == tradeOfferTile then oLbl = t.code end end end
        local wLbl = "None"
        if tradeWantTile then for _, t in ipairs(thDeeds) do if t.i == tradeWantTile then wLbl = t.code end end end
        writePad(10, " Give Deed: " .. oLbl .. " [5]Next", colors.lime, colors.black, w)
        writePad(11, " Want Deed: " .. wLbl .. " [6]Next", colors.orange, colors.black, w)
        writePad(13, " [T] SEND TRADE OFFER", colors.black, colors.lime, w)
        if status ~= "" then writePad(15, " " .. status:sub(1, w - 2), colors.yellow, colors.black, w) end
    end

    local function drawLog()
        local logs = snap.log or {}
        local maxRows = h - 6
        local startI = math.max(1, #logs - maxRows + 1)
        for i = startI, #logs do
            writePad(4 + (i - startI), " " .. logs[i]:sub(1, w - 2), (i == #logs) and colors.yellow or colors.lightGray, colors.black, w)
        end
    end

    local function drawStandings()
        writePad(4, " FINAL STANDINGS", colors.black, colors.yellow, w)
        local st = snap.standings or {}
        for i = 1, math.min(4, #st) do
            local r = st[i]
            local col = (i == 1) and colors.lime or (r.bankrupt and colors.red or colors.white)
            writePad(5 + i, string.format(" #%d %-8s NW$%-4d H%d", r.rank, r.username:sub(1, 8), r.net, r.hotels), col, colors.black, w)
        end
        writePad(h - 1, " [S] REMATCH", colors.black, colors.lime, w)
        writePad(h, " [Q] Leave", colors.white, colors.gray, w)
    end

    local function draw()
        Storage.drawBuffered(term, buf, function()
            w, h = term.getSize()
            term.setBackgroundColor(colors.black); term.clear()

            if not snap then
                writePad(1, " Caveopoly 32 [Boards]", colors.black, colors.lime, w)
                writePad(2, " Hotels, Trade & Auctions", colors.yellow, colors.gray, w)
                if #rooms == 0 then
                    writePad(5, " No boards open yet.", colors.lightGray, colors.black, w)
                    writePad(7, " [N] Open 32-Tile Board", colors.lime, colors.black, w)
                    writePad(8, " (Mirror live on CaveTable)", colors.cyan, colors.black, w)
                else
                    for i = 1, math.min(#rooms, h - 6) do
                        local r = rooms[i]
                        local sel = (i == cursor)
                        writePad(3 + i, string.format("%s%s (%d/4) %s", sel and ">" or " ", r.name:sub(1, w - 13), r.players, r.phase:sub(1, 4):upper()), sel and colors.black or colors.white, sel and colors.lime or colors.black, w)
                    end
                end
                writePad(h - 1, " [N] New   [R] Refresh", colors.black, colors.lime, w)
                writePad(h, " [Ent]Join        [Q]Back", colors.white, colors.gray, w)
                return
            end

            local myP, myIdx = findMe()
            local curP = (snap.players or {})[snap.turn]
            local isMyTurn = curP and curP.username:lower() == tostring(settings.username or ""):lower()
            local tLeft = timeLeftStr(snap.turnEndsAt)
            local hdrR = (snap.phase == "playing" and tLeft ~= "") and (" " .. tLeft) or ""
            writePad(1, (" Caveopoly 32 #" .. tostring(snap.roomID) .. hdrR):sub(1, w), colors.black, colors.lime, w)
            writePad(2, string.format(" $%d Pot:$%d %s", myP and myP.cash or 0, snap.pot or 0, snap.winner and "END" or (isMyTurn and "YOUR TURN" or "WAIT")), isMyTurn and colors.lime or colors.yellow, colors.gray, w)

            if snap.phase == "lobby" then
                writePad(4, " Players (" .. #snap.players .. "/4):", colors.cyan, colors.black, w)
                for i, pl in ipairs(snap.players) do
                    writePad(5 + i, "  P" .. i .. " " .. pl.username .. (pl.isBot and " [AI]" or ""), colors.white, colors.black, w)
                end
                writePad(11, " Timer: " .. ((snap.timerSec or 0) == 0 and "OFF" or (snap.timerSec .. "s")) .. "  [T]Cycle", colors.yellow, colors.black, w)
                if (snap.watcherCount or 0) > 0 then
                    writePad(13, " Mirrored: " .. snap.watcherCount .. " CaveTable", colors.lime, colors.black, w)
                end
                writePad(h - 2, " [+] Add AI Bot", colors.white, colors.gray, w)
                writePad(h - 1, " [S] START 32-TILE GAME", colors.black, colors.lime, w)
                writePad(h, " [Q] Back", colors.white, colors.gray, w)
                return
            end

            if snap.phase == "ended" then
                drawStandings()
                return
            end

            drawTabs()
            if tab == "deeds" then drawDeeds(myIdx)
            elseif tab == "trade" then drawTrade(myP, myIdx)
            elseif tab == "log" then drawLog()
            elseif w >= 42 and h >= 18 then drawFullRing(4)
            else drawPocketMap() end

            -- Live Auction Overlay Bar (overrides bottom action)
            if snap.auction then
                local a = snap.auction
                writePad(h - 2, string.format(" AUCTION %s: $%d (%s)", a.code, a.highBid, timeLeftStr(a.endsAt)), colors.black, colors.orange, w)
                writePad(h - 1, " [1]+10 [2]+25 [3]+50 [F]", colors.black, colors.yellow, w)
                writePad(h, " [Tab]Views       [Q]Exit", colors.white, colors.gray, w)
            elseif snap.pendingBuy and isMyTurn then
                local bt = snap.tiles[snap.pendingBuy]
                writePad(h - 1, string.format(" [Y]Buy %s $%d [P]Auction", bt.code, bt.price), colors.black, colors.yellow, w)
                writePad(h, " [Tab]Views       [Q]Exit", colors.white, colors.gray, w)
            elseif isMyTurn and myP and myP.jail > 0 and not snap.rolled then
                writePad(h - 1, " [R]Roll   [J]Bail $50", colors.white, colors.purple, w)
                writePad(h, " [Tab]Views       [Q]Exit", colors.white, colors.gray, w)
            elseif isMyTurn and not snap.rolled then
                writePad(h - 1, " [R] ROLL DICE", colors.black, colors.lime, w)
                writePad(h, " [D]Deeds [B]Bld  [Q]Exit", colors.white, colors.gray, w)
            elseif isMyTurn and snap.rolled then
                writePad(h - 1, " [E] END TURN   [B]Build", colors.black, colors.cyan, w)
                writePad(h, " [D]Deeds [M]Mort [Q]Exit", colors.white, colors.gray, w)
            else
                local inc = false
                for _, tr in ipairs(snap.trades or {}) do if tr.toIdx == myIdx then inc = true end end
                writePad(h - 1, inc and " Trade waiting! [Tab]" or " Waiting for turn...", inc and colors.black or colors.lightGray, inc and colors.yellow or colors.gray, w)
                writePad(h, " [D]Deeds [T]Trd  [Q]Exit", colors.white, colors.gray, w)
            end
        end)
    end

    local function cycleOfferTile(myIdx, want)
        local list = {}
        local myP, _ = findMe()
        local others = {}
        for i, pl in ipairs(snap.players or {}) do
            if i ~= myIdx and not pl.bankrupt then others[#others + 1] = i end
        end
        local ownerIdx = want and others[tradeTargetIdx] or myIdx
        if not ownerIdx then return end
        for _, t in ipairs(snap.tiles or {}) do
            if t.owner == ownerIdx and (t.houses or 0) == 0 then list[#list + 1] = t.i end
        end
        if #list == 0 then
            if want then tradeWantTile = nil else tradeOfferTile = nil end
            return
        end
        local cur = want and tradeWantTile or tradeOfferTile
        local nextVal = list[1]
        for i = 1, #list do
            if list[i] == cur then nextVal = (i < #list) and list[i + 1] or nil; break end
        end
        if want then tradeWantTile = nextVal else tradeOfferTile = nextVal end
    end

    local function cycleTab()
        local order = { "map", "deeds", "trade", "log" }
        for i = 1, #order do
            if order[i] == tab then tab = order[(i % #order) + 1]; return end
        end
    end

    while true do
        draw()
        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "timer" and a == uiTimer then
            uiTimer = os.startTimer(1)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "opoly_rooms" and b.payload then
                rooms = b.payload.rooms or {}
            elseif b.type == "opoly_state" and b.payload then
                if b.payload.closed then snap = nil; ClientNet.send(net, "opoly_list", {})
                else snap = b.payload end
            end
        elseif ev == "char" then
            local ch = a:lower()
            local _, myIdx = findMe()
            if ch == "q" then
                if snap then ClientNet.send(net, "opoly_leave", {}); snap = nil; cursor = 1; tab = "map"
                else ClientNet.disconnect(net); return end
            elseif not snap then
                if ch == "n" then ClientNet.send(net, "opoly_create", { name = settings.username .. "'s Board" })
                elseif ch == "r" then ClientNet.send(net, "opoly_list", {}) end
            elseif snap.phase == "lobby" then
                if ch == "+" or ch == "=" then ClientNet.send(net, "opoly_add_bot", {})
                elseif ch == "t" then ClientNet.send(net, "opoly_set_timer", {})
                elseif ch == "s" then ClientNet.send(net, "opoly_start", {}) end
            elseif snap.phase == "ended" then
                if ch == "s" then ClientNet.send(net, "opoly_start", {}) end
            elseif snap.auction then
                if ch == "1" then ClientNet.send(net, "opoly_bid", { inc = 10 })
                elseif ch == "2" then ClientNet.send(net, "opoly_bid", { inc = 25 })
                elseif ch == "3" then ClientNet.send(net, "opoly_bid", { inc = 50 })
                elseif ch == "f" then ClientNet.send(net, "opoly_fold", {}) end
            elseif tab == "trade" then
                local incoming = nil
                for _, tr in ipairs(snap.trades or {}) do if tr.toIdx == myIdx then incoming = tr; break end end
                if incoming then
                    if ch == "y" then ClientNet.send(net, "opoly_trade_accept", { tradeID = incoming.id })
                    elseif ch == "n" then ClientNet.send(net, "opoly_trade_decline", { tradeID = incoming.id }) end
                elseif ch == "1" then tradeOfferCash = tradeOfferCash + 50
                elseif ch == "2" then tradeOfferCash = math.max(0, tradeOfferCash - 50)
                elseif ch == "3" then tradeWantCash = tradeWantCash + 50
                elseif ch == "4" then tradeWantCash = math.max(0, tradeWantCash - 50)
                elseif ch == "5" then cycleOfferTile(myIdx, false)
                elseif ch == "6" then cycleOfferTile(myIdx, true)
                elseif ch == "t" then
                    local others = {}
                    for i, pl in ipairs(snap.players or {}) do if i ~= myIdx and not pl.bankrupt then others[#others + 1] = i end end
                    local toIdx = others[tradeTargetIdx]
                    if toIdx then
                        ClientNet.send(net, "opoly_trade_offer", {
                            toIdx = toIdx,
                            offerCash = tradeOfferCash,
                            wantCash = tradeWantCash,
                            offerTiles = tradeOfferTile and { tradeOfferTile } or {},
                            wantTiles = tradeWantTile and { tradeWantTile } or {},
                        })
                        tradeOfferCash = 0; tradeWantCash = 0; tradeOfferTile = nil; tradeWantTile = nil
                        status = "Trade sent!"
                    end
                end
            else
                if ch == "d" then tab = (tab == "deeds") and "map" or "deeds"
                elseif ch == "t" then tab = "trade"
                elseif ch == "r" then ClientNet.send(net, "opoly_roll", {})
                elseif ch == "y" then ClientNet.send(net, "opoly_buy", {})
                elseif ch == "p" then ClientNet.send(net, "opoly_pass", {})
                elseif ch == "j" then ClientNet.send(net, "opoly_bail", {})
                elseif ch == "b" then
                    local ti = nil
                    if tab == "deeds" then
                        local list = {}
                        for _, t in ipairs(snap.tiles or {}) do if t.owner == myIdx then list[#list + 1] = t.i end end
                        ti = list[cursor]
                    end
                    ClientNet.send(net, "opoly_build", { tileIdx = ti })
                elseif ch == "m" then
                    local ti = nil
                    if tab == "deeds" then
                        local list = {}
                        for _, t in ipairs(snap.tiles or {}) do if t.owner == myIdx then list[#list + 1] = t.i end end
                        ti = list[cursor]
                    end
                    ClientNet.send(net, "opoly_mort", { tileIdx = ti })
                elseif ch == "e" then ClientNet.send(net, "opoly_end", {}) end
            end
        elseif ev == "key" then
            if a == keys.escape then
                if snap then ClientNet.send(net, "opoly_leave", {}); snap = nil; cursor = 1; tab = "map"
                else ClientNet.disconnect(net); return end
            elseif a == keys.tab and snap and snap.phase == "playing" then
                if tab == "trade" then
                    tradeTargetIdx = tradeTargetIdx + 1
                    tradeWantTile = nil
                else
                    cycleTab()
                end
            elseif a == keys.up then
                cursor = (cursor > 1) and (cursor - 1) or math.max(1, snap and 16 or #rooms)
            elseif a == keys.down then
                cursor = cursor + 1
                if not snap and cursor > math.max(1, #rooms) then cursor = 1 end
            elseif a == keys.enter and not snap and rooms[cursor] then
                ClientNet.send(net, "opoly_join", { roomID = rooms[cursor].id })
            end
        elseif ev == "mouse_click" then
            local mx, my = b, c
            if not snap then
                if my == h - 1 then
                    if mx <= 11 then ClientNet.send(net, "opoly_create", { name = settings.username .. "'s Board" })
                    else ClientNet.send(net, "opoly_list", {}) end
                elseif my == h then
                    if mx <= 10 and rooms[cursor] then ClientNet.send(net, "opoly_join", { roomID = rooms[cursor].id })
                    else ClientNet.disconnect(net); return end
                elseif my >= 4 and my < 4 + #rooms then
                    local idx = my - 3
                    if cursor == idx then ClientNet.send(net, "opoly_join", { roomID = rooms[idx].id }) else cursor = idx end
                end
            elseif my == 3 and snap.phase == "playing" then
                local tw = math.floor(w / 4)
                local idx = math.floor((mx - 1) / math.max(1, tw)) + 1
                local order = { "map", "deeds", "trade", "log" }
                if order[idx] then tab = order[idx] end
            elseif my == h then
                if mx >= w - 7 then ClientNet.send(net, "opoly_leave", {}); snap = nil; cursor = 1; tab = "map"
                elseif mx <= 9 then tab = (tab == "deeds") and "map" or "deeds"
                else tab = "trade" end
            elseif snap.phase == "lobby" then
                if my == 11 then ClientNet.send(net, "opoly_set_timer", {})
                elseif my == h - 2 then ClientNet.send(net, "opoly_add_bot", {})
                elseif my == h - 1 then ClientNet.send(net, "opoly_start", {}) end
            elseif snap.phase == "ended" and my == h - 1 then
                ClientNet.send(net, "opoly_start", {})
            elseif snap.auction and my == h - 1 then
                if mx <= 7 then ClientNet.send(net, "opoly_bid", { inc = 10 })
                elseif mx <= 14 then ClientNet.send(net, "opoly_bid", { inc = 25 })
                elseif mx <= 21 then ClientNet.send(net, "opoly_bid", { inc = 50 })
                else ClientNet.send(net, "opoly_fold", {}) end
            elseif my == h - 1 then
                if snap.pendingBuy then
                    if mx <= 14 then ClientNet.send(net, "opoly_buy", {}) else ClientNet.send(net, "opoly_pass", {}) end
                elseif not snap.rolled then
                    local _, myIdx = findMe()
                    local myP = myIdx > 0 and snap.players[myIdx] or nil
                    if myP and myP.jail > 0 and mx > 10 then ClientNet.send(net, "opoly_bail", {})
                    else ClientNet.send(net, "opoly_roll", {}) end
                else
                    if mx <= 14 then ClientNet.send(net, "opoly_end", {}) else ClientNet.send(net, "opoly_build", {}) end
                end
            end
        end
    end
end

return CaveopolyApp
