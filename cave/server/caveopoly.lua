-- cave/server/caveopoly.lua
-- Authoritative Hub server module for Caveopoly (32-tile Classic Edition).
-- Features: 8 color sets, Hotels (Tier 5), 4 Minecart Rails, 2 Utilities (4x/10x),
-- Chance & Community Chest, Free Parking pot, Jail, Auctions, Player Trading,
-- configurable Turn Timer, End-Game Standings, AI Bots, and CaveTable live mirroring.

local Protocol = require("cave.shared.protocol")
local Storage = require("cave.shared.storage")

local Caveopoly = {}

-- 32-tile classic-length board (9x9 perimeter ring, clockwise starting at top-left = GO)
local BOARD = {
    { i = 1,  code = "GO",  name = "GO (+200)",     kind = "go",   color = "lime" },
    { i = 2,  code = "DRT", name = "Dirt Hut",      kind = "prop", group = "br", color = "brown",     price = 60,  houseCost = 50,  rents = { 4, 20, 60, 160, 320, 500 } },
    { i = 3,  code = "CC1", name = "Comm Chest",    kind = "cc",   color = "lightBlue" },
    { i = 4,  code = "CBL", name = "Cobble Rd",     kind = "prop", group = "br", color = "brown",     price = 80,  houseCost = 50,  rents = { 6, 30, 90, 220, 400, 600 } },
    { i = 5,  code = "MC1", name = "Rail North",    kind = "rail", group = "rl", color = "white",     price = 150, rent = 25 },
    { i = 6,  code = "OAK", name = "Oak Cabin",     kind = "prop", group = "lb", color = "lightBlue", price = 100, houseCost = 50,  rents = { 8, 40, 110, 260, 460, 680 } },
    { i = 7,  code = "CH1", name = "Chance",        kind = "ch",   color = "yellow" },
    { i = 8,  code = "BCH", name = "Birch Pier",    kind = "prop", group = "lb", color = "lightBlue", price = 120, houseCost = 50,  rents = { 10, 50, 130, 300, 520, 750 } },
    { i = 9,  code = "JIL", name = "Jail / Visit",  kind = "jail", color = "gray" },
    { i = 10, code = "MGS", name = "Moss Garden",   kind = "prop", group = "mg", color = "magenta",   price = 140, houseCost = 100, rents = { 12, 60, 160, 360, 600, 850 } },
    { i = 11, code = "PWR", name = "Redstone Pwr",  kind = "util", group = "ut", color = "yellow",    price = 150, rent = 0 },
    { i = 12, code = "SHM", name = "Shroom Cafe",   kind = "prop", group = "mg", color = "magenta",   price = 160, houseCost = 100, rents = { 14, 70, 180, 400, 660, 920 } },
    { i = 13, code = "MC2", name = "Rail East",     kind = "rail", group = "rl", color = "white",     price = 150, rent = 25 },
    { i = 14, code = "QTZ", name = "Quartz Hall",   kind = "prop", group = "or", color = "orange",    price = 180, houseCost = 100, rents = { 16, 80, 200, 440, 720, 1000 } },
    { i = 15, code = "CC2", name = "Comm Chest",    kind = "cc",   color = "lightBlue" },
    { i = 16, code = "NTH", name = "Nether Gate",   kind = "prop", group = "or", color = "orange",    price = 200, houseCost = 100, rents = { 18, 90, 220, 480, 780, 1100 } },
    { i = 17, code = "FRK", name = "Free Parking",  kind = "free", color = "green" },
    { i = 18, code = "BLZ", name = "Blaze Forge",   kind = "prop", group = "rd", color = "red",       price = 220, houseCost = 150, rents = { 20, 100, 250, 520, 840, 1180 } },
    { i = 19, code = "CH2", name = "Chance",        kind = "ch",   color = "yellow" },
    { i = 20, code = "MAG", name = "Magma Baths",   kind = "prop", group = "rd", color = "red",       price = 240, houseCost = 150, rents = { 22, 110, 280, 560, 900, 1250 } },
    { i = 21, code = "MC3", name = "Rail South",    kind = "rail", group = "rl", color = "white",     price = 150, rent = 25 },
    { i = 22, code = "GLD", name = "Gold Vault",    kind = "prop", group = "yl", color = "yellow",    price = 260, houseCost = 150, rents = { 24, 120, 300, 600, 960, 1350 } },
    { i = 23, code = "WTR", name = "Waterworks",    kind = "util", group = "ut", color = "cyan",      price = 150, rent = 0 },
    { i = 24, code = "SUN", name = "Sun Temple",    kind = "prop", group = "yl", color = "yellow",    price = 280, houseCost = 150, rents = { 26, 130, 320, 640, 1020, 1420 } },
    { i = 25, code = "GTJ", name = "Go To Jail",    kind = "gtj",  color = "purple" },
    { i = 26, code = "EMR", name = "Emerald Row",   kind = "prop", group = "gn", color = "green",     price = 300, houseCost = 200, rents = { 28, 140, 350, 700, 1100, 1550 } },
    { i = 27, code = "SLM", name = "Slime Lab",     kind = "prop", group = "gn", color = "green",     price = 320, houseCost = 200, rents = { 30, 150, 380, 750, 1180, 1650 } },
    { i = 28, code = "TAX", name = "Server Tax",    kind = "tax",  color = "red",       amount = 100 },
    { i = 29, code = "MC4", name = "Rail West",     kind = "rail", group = "rl", color = "white",     price = 150, rent = 25 },
    { i = 30, code = "END", name = "Ender Tower",   kind = "prop", group = "dm", color = "lime",      price = 350, houseCost = 200, rents = { 35, 175, 450, 900, 1380, 1900 } },
    { i = 31, code = "LUX", name = "Luxury Tax",    kind = "tax",  color = "red",       amount = 150 },
    { i = 32, code = "DMD", name = "Diamond HQ",    kind = "prop", group = "dm", color = "lime",      price = 400, houseCost = 200, rents = { 50, 220, 550, 1050, 1600, 2200 } },
}

local GROUP_SIZES = { br = 2, lb = 2, mg = 2, or = 2, rd = 2, yl = 2, gn = 2, dm = 2, rl = 4, ut = 2 }
local JAIL_IDX = 9
local START_CASH = 1500
local MAX_LEVEL = 5 -- 1..4 houses, 5 = Hotel
local TIMER_OPTIONS = { 0, 45, 60 }
local AUCTION_DURATION_MS = 20000

local BOT_NAMES = { "SteveBot", "AlexBot", "CreeperAI", "VillagerAI" }
local TOKEN_CHARS = { "1", "2", "3", "4" }

local CHANCE_CARDS = {
    { text = "Bug bounty! Collect $150", cash = 150 },
    { text = "Advance to GO (+$200)!", gotoIdx = 1, payGo = true },
    { text = "Warp straight to Jail!", gotoJail = true },
    { text = "Creeper repair! Pay $75", cash = -75, toPot = true },
    { text = "Speed ticket! Pay $50", cash = -50, toPot = true },
    { text = "Ride to Diamond HQ!", gotoIdx = 32 },
    { text = "Express to Rail North!", gotoIdx = 5 },
    { text = "Bank error! Collect $120", cash = 120 },
    { text = "Lost pickaxe! Pay $60", cash = -60, toPot = true },
    { text = "Dividend payout! +$100", cash = 100 },
}

local CHEST_CARDS = {
    { text = "Market rebate! +$100", cash = 100 },
    { text = "Spawn donation! +$200", cash = 200 },
    { text = "Server upkeep! Pay $50", cash = -50, toPot = true },
    { text = "Potion bill! Pay $80", cash = -80, toPot = true },
    { text = "Birthday emeralds! +$75", cash = 75 },
    { text = "Advance to GO (+$200)!", gotoIdx = 1, payGo = true },
    { text = "Tax audit! Pay $100", cash = -100, toPot = true },
    { text = "Guild payout! +$150", cash = 150 },
}

function Caveopoly.newState()
    return { rooms = {}, nextRoom = 1, nextTrade = 1 }
end

local function nowMs(nowEpoch)
    if type(nowEpoch) == "number" and nowEpoch > 0 then return nowEpoch end
    return (Storage and Storage.nowEpoch and Storage.nowEpoch()) or 0
end

local function addLog(room, text)
    room.log[#room.log + 1] = tostring(text or "")
    if #room.log > 14 then table.remove(room.log, 1) end
end

local function findPlayer(room, uLower)
    for i = 1, #room.players do
        if room.players[i].lower == uLower then return room.players[i], i end
    end
    return nil, nil
end

local function findRoomByUser(state, username)
    local uLower = tostring(username or ""):lower()
    for _, r in pairs(state.rooms) do
        local p = findPlayer(r, uLower)
        if p then return r, p end
    end
    return nil, nil
end

local function countGroupOwned(room, playerIdx, group)
    if not group then return 0 end
    local have = 0
    for i = 1, #BOARD do
        local t = BOARD[i]
        if t.group == group and room.owners[i] == playerIdx and not room.mortgaged[i] then
            have = have + 1
        end
    end
    return have
end

local function ownsFullGroup(room, playerIdx, group)
    if not group or group == "rl" or group == "ut" then return false end
    return countGroupOwned(room, playerIdx, group) >= (GROUP_SIZES[group] or 99)
end

local function isBuyable(tile)
    return tile and (tile.kind == "prop" or tile.kind == "rail" or tile.kind == "util")
end

local function calcRent(room, tileIdx, diceSum)
    local t = BOARD[tileIdx]
    local owner = room.owners[tileIdx]
    if not t or not owner or room.mortgaged[tileIdx] then return 0 end
    if t.kind == "rail" then
        local cnt = countGroupOwned(room, owner, "rl")
        local railScale = { 25, 50, 100, 200 }
        return railScale[math.max(1, math.min(4, cnt))] or 25
    elseif t.kind == "util" then
        local cnt = countGroupOwned(room, owner, "ut")
        local roll = diceSum or ((room.d1 or 0) + (room.d2 or 0))
        if roll <= 0 then roll = 7 end
        return roll * ((cnt >= 2) and 10 or 4)
    end
    local rents = t.rents
    local h = room.houses[tileIdx] or 0
    if rents then
        if h > 0 then
            return rents[math.min(6, h + 1)] or rents[1]
        elseif ownsFullGroup(room, owner, t.group) then
            return rents[1] * 2
        end
        return rents[1]
    end
    return t.rent or 0
end

local function netWorth(room, playerIdx)
    local p = room.players[playerIdx]
    if not p then return 0 end
    local total = p.cash
    for i = 1, #BOARD do
        if room.owners[i] == playerIdx then
            local val = math.floor((BOARD[i].price or 0) * (room.mortgaged[i] and 0.5 or 1))
            local hv = (room.houses[i] or 0) * (BOARD[i].houseCost or 0)
            total = total + val + hv
        end
    end
    return total
end

local function countAssets(room, playerIdx)
    local props, hotels = 0, 0
    for i = 1, #BOARD do
        if room.owners[i] == playerIdx then
            props = props + 1
            if (room.houses[i] or 0) >= MAX_LEVEL then hotels = hotels + 1 end
        end
    end
    return props, hotels
end

local function buildStandings(room)
    local out = {}
    for i = 1, #room.players do
        local p = room.players[i]
        local props, hotels = countAssets(room, i)
        out[#out + 1] = {
            idx = i,
            username = p.username,
            token = TOKEN_CHARS[i] or tostring(i),
            cash = p.cash,
            props = props,
            hotels = hotels,
            net = netWorth(room, i),
            bankrupt = (p.bankrupt == true),
            isBot = (p.isBot == true),
        }
    end
    table.sort(out, function(a, b)
        if a.bankrupt ~= b.bankrupt then return not a.bankrupt end
        if a.net ~= b.net then return a.net > b.net end
        return a.cash > b.cash
    end)
    for r = 1, #out do out[r].rank = r end
    return out
end

local function refreshTurnTimer(room, nowEpoch)
    if room.phase == "playing" and (room.timerSec or 0) > 0 then
        room.turnEndsAt = nowMs(nowEpoch) + room.timerSec * 1000
    else
        room.turnEndsAt = 0
    end
end

local function checkWin(room)
    local aliveIdx = nil
    local aliveCnt = 0
    for i = 1, #room.players do
        if not room.players[i].bankrupt then
            aliveCnt = aliveCnt + 1
            aliveIdx = i
        end
    end
    if aliveCnt <= 1 and #room.players >= 2 then
        room.phase = "ended"
        room.auction = nil
        room.pendingBuy = nil
        room.trades = {}
        room.turnEndsAt = 0
        room.winner = aliveIdx and room.players[aliveIdx].username or "Nobody"
        addLog(room, "WINNER: " .. room.winner .. "!")
        return true
    end
    return false
end

local function bankruptPlayer(room, pIdx, creditorIdx)
    local p = room.players[pIdx]
    if not p or p.bankrupt then return end
    p.bankrupt = true
    local cash = math.max(0, p.cash)
    p.cash = 0
    if creditorIdx and room.players[creditorIdx] then
        room.players[creditorIdx].cash = room.players[creditorIdx].cash + cash
    else
        room.pot = room.pot + cash
    end
    for i = 1, #BOARD do
        if room.owners[i] == pIdx then
            room.owners[i] = creditorIdx or nil
            room.houses[i] = 0
            room.mortgaged[i] = false
        end
    end
    -- Remove any trades involving bankrupt player
    if room.trades then
        for i = #room.trades, 1, -1 do
            local tr = room.trades[i]
            if tr.fromIdx == pIdx or tr.toIdx == pIdx then table.remove(room.trades, i) end
        end
    end
    addLog(room, p.username:sub(1, 8) .. " went bankrupt!")
    checkWin(room)
end

local function chargePlayer(room, pIdx, amount, creditorIdx, toPot)
    local p = room.players[pIdx]
    if not p or p.bankrupt then return end
    p.cash = p.cash - amount
    if creditorIdx and room.players[creditorIdx] then
        room.players[creditorIdx].cash = room.players[creditorIdx].cash + amount
    elseif toPot then
        room.pot = room.pot + amount
    end
    if p.cash < 0 and p.isBot then
        for i = 1, #BOARD do
            if room.owners[i] == pIdx and (room.houses[i] or 0) > 0 then
                while (room.houses[i] or 0) > 0 and p.cash < 0 do
                    room.houses[i] = room.houses[i] - 1
                    p.cash = p.cash + math.floor((BOARD[i].houseCost or 0) * 0.5)
                end
            end
        end
        for i = 1, #BOARD do
            if room.owners[i] == pIdx and not room.mortgaged[i] and p.cash < 0 then
                room.mortgaged[i] = true
                p.cash = p.cash + math.floor((BOARD[i].price or 0) * 0.5)
            end
        end
        if p.cash < 0 then bankruptPlayer(room, pIdx, creditorIdx) end
    end
end

local function buildSnapshot(room)
    local tiles = {}
    local dSum = (room.d1 or 0) + (room.d2 or 0)
    for i = 1, #BOARD do
        local t = BOARD[i]
        local baseRent = t.rents and t.rents[1] or (t.rent or 0)
        tiles[i] = {
            i = i,
            code = t.code,
            name = t.name,
            kind = t.kind,
            group = t.group,
            color = t.color,
            price = t.price or 0,
            rent = room.owners[i] and calcRent(room, i, dSum > 0 and dSum or 7) or baseRent,
            houseCost = t.houseCost or 0,
            owner = room.owners[i],
            houses = room.houses[i] or 0,
            mort = (room.mortgaged[i] == true),
            fullSet = room.owners[i] and ownsFullGroup(room, room.owners[i], t.group) or false,
        }
    end
    local players = {}
    for i = 1, #room.players do
        local p = room.players[i]
        local props, hotels = countAssets(room, i)
        players[i] = {
            username = p.username,
            token = TOKEN_CHARS[i] or tostring(i),
            cash = p.cash,
            pos = p.pos,
            jail = p.jail,
            bankrupt = (p.bankrupt == true),
            isBot = (p.isBot == true),
            net = netWorth(room, i),
            props = props,
            hotels = hotels,
        }
    end
    local logCopy = {}
    for i = 1, #room.log do logCopy[i] = room.log[i] end
    local aucSnap = nil
    if room.auction then
        local a = room.auction
        local bt = BOARD[a.tileIdx]
        aucSnap = {
            tileIdx = a.tileIdx,
            code = bt and bt.code or "?",
            name = bt and bt.name or "?",
            price = bt and bt.price or 0,
            highBid = a.highBid,
            highBidder = a.highBidder,
            highName = a.highName or "None",
            endsAt = a.endsAt,
            passed = a.passed,
        }
    end
    local trSnap = {}
    for i = 1, #(room.trades or {}) do
        local tr = room.trades[i]
        trSnap[#trSnap + 1] = {
            id = tr.id,
            fromIdx = tr.fromIdx,
            toIdx = tr.toIdx,
            fromName = room.players[tr.fromIdx] and room.players[tr.fromIdx].username or "?",
            toName = room.players[tr.toIdx] and room.players[tr.toIdx].username or "?",
            offerCash = tr.offerCash,
            wantCash = tr.wantCash,
            offerTiles = tr.offerTiles,
            wantTiles = tr.wantTiles,
        }
    end
    local watcherCount = 0
    for _ in pairs(room.watchers or {}) do watcherCount = watcherCount + 1 end
    return {
        roomID = room.id,
        name = room.name,
        phase = room.phase,
        boardSize = #BOARD,
        turn = room.turn,
        rolled = room.rolled,
        pendingBuy = room.pendingBuy,
        dice = { room.d1 or 0, room.d2 or 0 },
        pot = room.pot,
        winner = room.winner,
        timerSec = room.timerSec or 0,
        turnEndsAt = room.turnEndsAt or 0,
        serverNow = Storage.nowEpoch(),
        auction = aucSnap,
        trades = trSnap,
        standings = buildStandings(room),
        watcherCount = watcherCount,
        tiles = tiles,
        players = players,
        log = logCopy,
    }
end

local function buildRoomList(state)
    local out = {}
    for id, r in pairs(state.rooms) do
        local cur = r.players[r.turn]
        out[#out + 1] = {
            id = id,
            name = r.name,
            phase = r.phase,
            players = #r.players,
            pot = r.pot or 0,
            turnName = cur and cur.username or "",
            hasAuction = (r.auction ~= nil),
        }
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

local function broadcastRoom(room, sessions, ops)
    if not ops then return end
    local snap = buildSnapshot(room)
    local env = Protocol.makeEnvelope("opoly_state", snap, { success = true })
    if ops.sendToSession then
        local pool = (sessions and sessions.byId) or sessions or {}
        for _, sess in pairs(pool) do
            if type(sess) == "table" and sess.connected and findPlayer(room, tostring(sess.username or ""):lower()) then
                ops.sendToSession(sess, env)
            end
        end
    end
    if ops.sendNet and room.watchers then
        for wid in pairs(room.watchers) do
            pcall(ops.sendNet, wid, env)
        end
    end
end

local function notifyClosedRoom(room, ops)
    if not ops or not ops.sendNet or not room.watchers then return end
    local env = Protocol.makeEnvelope("opoly_state", { roomID = room.id, closed = true }, { success = true })
    for wid in pairs(room.watchers) do
        pcall(ops.sendNet, wid, env)
    end
end

local function finalizeAuction(room, nowEpoch)
    local a = room.auction
    if not a then return end
    local t = BOARD[a.tileIdx]
    if a.highBidder and room.players[a.highBidder] and not room.players[a.highBidder].bankrupt and a.highBid > 0 then
        local wp = room.players[a.highBidder]
        if wp.cash >= a.highBid then
            wp.cash = wp.cash - a.highBid
            room.owners[a.tileIdx] = a.highBidder
            addLog(room, "SOLD " .. (t and t.code or "?") .. " to " .. wp.username:sub(1, 7) .. " $" .. a.highBid)
        else
            addLog(room, "Auction void: low funds.")
        end
    else
        addLog(room, "No bids on " .. (t and t.code or "?") .. ".")
    end
    room.auction = nil
    room.pendingBuy = nil
    refreshTurnTimer(room, nowEpoch)
end

local function maybeBotAuction(room, nowEpoch)
    local a = room.auction
    if not a then return end
    local t = BOARD[a.tileIdx]
    if not t then finalizeAuction(room, nowEpoch); return end
    local safety = 0
    while room.auction and safety < 8 do
        safety = safety + 1
        local acted = false
        for i = 1, #room.players do
            local pl = room.players[i]
            if pl.isBot and not pl.bankrupt and not a.passed[i] and a.highBidder ~= i then
                local completes = false
                if t.group and t.group ~= "rl" and t.group ~= "ut" then
                    if countGroupOwned(room, i, t.group) + 1 >= (GROUP_SIZES[t.group] or 99) then completes = true end
                end
                local maxBid = math.floor(t.price * (completes and 1.05 or 0.72))
                local nextBid = math.max(10, a.highBid + 10)
                if nextBid <= maxBid and pl.cash >= nextBid + 80 then
                    a.highBid = nextBid
                    a.highBidder = i
                    a.highName = pl.username
                    a.endsAt = nowMs(nowEpoch) + AUCTION_DURATION_MS
                    addLog(room, pl.username:sub(1, 6) .. " bid $" .. nextBid .. " on " .. t.code)
                    acted = true
                else
                    a.passed[i] = true
                end
            end
        end
        local active = 0
        local lastActive = nil
        for i = 1, #room.players do
            if not room.players[i].bankrupt and not a.passed[i] then
                active = active + 1
                lastActive = i
            end
        end
        if active == 0 or (active == 1 and a.highBidder == lastActive) then
            finalizeAuction(room, nowEpoch)
            return
        end
        if not acted then break end
    end
end

local function startAuction(room, tileIdx, nowEpoch)
    local t = BOARD[tileIdx]
    if not t or room.owners[tileIdx] then
        room.pendingBuy = nil
        return
    end
    room.pendingBuy = nil
    local passed = {}
    for i = 1, #room.players do
        if room.players[i].bankrupt then passed[i] = true end
    end
    room.auction = {
        tileIdx = tileIdx,
        highBid = 0,
        highBidder = nil,
        highName = "None",
        passed = passed,
        endsAt = nowMs(nowEpoch) + AUCTION_DURATION_MS,
    }
    addLog(room, "AUCTION: " .. t.code .. " ($" .. t.price .. ")!")
    maybeBotAuction(room, nowEpoch)
end

local function evalTradeBot(room, tr)
    local toIdx = tr.toIdx
    local fromIdx = tr.fromIdx
    local giveVal = tr.wantCash or 0
    local getVal = tr.offerCash or 0
    for _, ti in ipairs(tr.wantTiles or {}) do
        local t = BOARD[ti]
        if t then
            local mult = 1.0
            if countGroupOwned(room, toIdx, t.group) >= (GROUP_SIZES[t.group] or 99) then mult = 1.4 end
            giveVal = giveVal + math.floor((t.price or 0) * mult)
        end
    end
    for _, ti in ipairs(tr.offerTiles or {}) do
        local t = BOARD[ti]
        if t then
            local mult = 1.0
            if t.group and t.group ~= "rl" and t.group ~= "ut" and countGroupOwned(room, toIdx, t.group) + 1 >= (GROUP_SIZES[t.group] or 99) then
                mult = 1.35
            end
            getVal = getVal + math.floor((t.price or 0) * mult)
        end
    end
    -- Bot accepts if getting >= 98% of perceived value and can afford cash part
    local botP = room.players[toIdx]
    if botP and botP.cash >= (tr.wantCash or 0) + 50 and getVal >= math.floor(giveVal * 0.98) then
        return true
    end
    return false
end

local function executeTrade(room, tr)
    local pf = room.players[tr.fromIdx]
    local pt = room.players[tr.toIdx]
    if not pf or not pt or pf.bankrupt or pt.bankrupt then return false, "Player unavailable" end
    local oc = math.max(0, math.floor(tonumber(tr.offerCash) or 0))
    local wc = math.max(0, math.floor(tonumber(tr.wantCash) or 0))
    if pf.cash < oc or pt.cash < wc then return false, "Low cash" end
    for _, ti in ipairs(tr.offerTiles or {}) do
        if room.owners[ti] ~= tr.fromIdx or (room.houses[ti] or 0) > 0 then return false, "Invalid offer deed" end
    end
    for _, ti in ipairs(tr.wantTiles or {}) do
        if room.owners[ti] ~= tr.toIdx or (room.houses[ti] or 0) > 0 then return false, "Invalid want deed" end
    end
    pf.cash = pf.cash - oc + wc
    pt.cash = pt.cash + oc - wc
    for _, ti in ipairs(tr.offerTiles or {}) do room.owners[ti] = tr.toIdx end
    for _, ti in ipairs(tr.wantTiles or {}) do room.owners[ti] = tr.fromIdx end
    addLog(room, "TRADE: " .. pf.username:sub(1, 6) .. " <-> " .. pt.username:sub(1, 6))
    return true
end

local function resolveCard(room, pIdx, deck, label)
    local p = room.players[pIdx]
    local card = deck[math.random(1, #deck)]
    addLog(room, label .. ": " .. card.text)
    if card.cash and card.cash > 0 then
        p.cash = p.cash + card.cash
    elseif card.cash and card.cash < 0 then
        chargePlayer(room, pIdx, -card.cash, nil, card.toPot)
    elseif card.gotoIdx then
        local oldPos = p.pos
        p.pos = card.gotoIdx
        if card.payGo or (card.gotoIdx < oldPos and card.gotoIdx ~= 1) then
            p.cash = p.cash + 200
            addLog(room, p.username:sub(1, 6) .. " collected $200 GO!")
        end
        if isBuyable(BOARD[p.pos]) then
            local owner = room.owners[p.pos]
            if not owner then
                room.pendingBuy = p.pos
            elseif owner ~= pIdx and not room.mortgaged[p.pos] then
                local rent = calcRent(room, p.pos, (room.d1 or 0) + (room.d2 or 0))
                chargePlayer(room, pIdx, rent, owner, false)
                addLog(room, p.username:sub(1, 6) .. " paid $" .. rent .. " to " .. room.players[owner].username:sub(1, 6))
            end
        end
    elseif card.gotoJail then
        p.pos = JAIL_IDX; p.jail = 2
    end
end

local function resolveLanding(room, pIdx)
    local p = room.players[pIdx]
    local tile = BOARD[p.pos]
    room.pendingBuy = nil
    if isBuyable(tile) then
        local owner = room.owners[p.pos]
        if not owner then
            room.pendingBuy = p.pos
            addLog(room, p.username:sub(1, 6) .. " on " .. tile.code .. " ($" .. tile.price .. ")")
        elseif owner ~= pIdx and not room.mortgaged[p.pos] then
            local rent = calcRent(room, p.pos, (room.d1 or 0) + (room.d2 or 0))
            chargePlayer(room, pIdx, rent, owner, false)
            addLog(room, p.username:sub(1, 6) .. " paid $" .. rent .. " to " .. room.players[owner].username:sub(1, 6))
        end
    elseif tile.kind == "tax" then
        chargePlayer(room, pIdx, tile.amount or 100, nil, true)
        addLog(room, p.username:sub(1, 6) .. " paid $" .. (tile.amount or 100) .. " tax")
    elseif tile.kind == "free" then
        if room.pot > 0 then
            p.cash = p.cash + room.pot
            addLog(room, p.username:sub(1, 6) .. " won Pot $" .. room.pot .. "!")
            room.pot = 0
        else
            addLog(room, p.username:sub(1, 6) .. " rests at Parking.")
        end
    elseif tile.kind == "gtj" then
        p.pos = JAIL_IDX; p.jail = 2
        addLog(room, p.username:sub(1, 6) .. " sent to JAIL!")
    elseif tile.kind == "ch" then
        resolveCard(room, pIdx, CHANCE_CARDS, "CH")
    elseif tile.kind == "cc" then
        resolveCard(room, pIdx, CHEST_CARDS, "CC")
    end
end

local function advanceTurn(room, nowEpoch)
    room.rolled = false
    room.pendingBuy = nil
    room.doublesStreak = 0
    if checkWin(room) then return end
    for _ = 1, #room.players do
        room.turn = (room.turn % #room.players) + 1
        if not room.players[room.turn].bankrupt then break end
    end
    refreshTurnTimer(room, nowEpoch)
end

local function doRoll(room, pIdx, nowEpoch)
    local p = room.players[pIdx]
    local d1, d2 = math.random(1, 6), math.random(1, 6)
    room.d1, room.d2 = d1, d2
    local dbl = (d1 == d2)
    if p.jail > 0 then
        if dbl then
            p.jail = 0
            addLog(room, p.username:sub(1, 6) .. " rolled doubles, freed!")
        else
            p.jail = p.jail - 1
            addLog(room, p.username:sub(1, 6) .. " in Jail (" .. d1 .. "+" .. d2 .. ")")
            room.rolled = true
            refreshTurnTimer(room, nowEpoch)
            return
        end
    end
    if dbl then
        room.doublesStreak = (room.doublesStreak or 0) + 1
        if room.doublesStreak >= 3 then
            p.pos = JAIL_IDX; p.jail = 2; room.rolled = true; room.doublesStreak = 0
            addLog(room, p.username:sub(1, 6) .. " 3 doubles -> JAIL!")
            refreshTurnTimer(room, nowEpoch)
            return
        end
    else
        room.doublesStreak = 0
    end
    local oldPos = p.pos
    p.pos = ((p.pos - 1 + d1 + d2) % #BOARD) + 1
    if p.pos < oldPos then
        p.cash = p.cash + 200
        addLog(room, p.username:sub(1, 6) .. " passed GO (+$200)!")
    end
    room.rolled = not dbl
    resolveLanding(room, pIdx)
    refreshTurnTimer(room, nowEpoch)
end

local function runBotTurns(room, nowEpoch)
    local safety = 0
    while room.phase == "playing" and not room.auction and safety < 10 do
        safety = safety + 1
        local p = room.players[room.turn]
        if not p or not p.isBot or p.bankrupt then break end
        if p.jail > 0 and p.cash >= 220 then
            p.cash = p.cash - 50; p.jail = 0
            addLog(room, p.username:sub(1, 6) .. " paid $50 bail.")
        end
        doRoll(room, room.turn, nowEpoch)
        if room.pendingBuy and not p.bankrupt then
            local tile = BOARD[room.pendingBuy]
            if tile and p.cash >= tile.price + 120 then
                p.cash = p.cash - tile.price
                room.owners[room.pendingBuy] = room.turn
                addLog(room, p.username:sub(1, 6) .. " bought " .. tile.code)
                room.pendingBuy = nil
            else
                startAuction(room, room.pendingBuy, nowEpoch)
                if room.auction then break end
            end
        end
        -- Smart house/hotel building (even build across monopolies)
        for i = 1, #BOARD do
            local t = BOARD[i]
            if t.kind == "prop" and room.owners[i] == room.turn and ownsFullGroup(room, room.turn, t.group) then
                local curH = room.houses[i] or 0
                if curH < MAX_LEVEL and p.cash >= (t.houseCost or 100) + 220 then
                    p.cash = p.cash - t.houseCost
                    room.houses[i] = curH + 1
                    local lbl = (room.houses[i] == MAX_LEVEL) and "HOTEL" or ("H" .. room.houses[i])
                    addLog(room, p.username:sub(1, 6) .. " built " .. lbl .. " " .. t.code)
                end
            end
        end
        if room.rolled or p.bankrupt then
            advanceTurn(room, nowEpoch)
        end
    end
end

function Caveopoly.tick(state, nowEpoch, sessions, ops)
    local now = nowMs(nowEpoch)
    for id, room in pairs(state.rooms) do
        local humans = 0
        for i = 1, #room.players do if not room.players[i].isBot then humans = humans + 1 end end
        if humans == 0 then
            notifyClosedRoom(room, ops)
            state.rooms[id] = nil
        elseif room.phase == "playing" then
            local changed = false
            if room.auction and now >= (room.auction.endsAt or 0) then
                finalizeAuction(room, now)
                runBotTurns(room, now)
                changed = true
            elseif (not room.auction) and (room.turnEndsAt or 0) > 0 and now >= room.turnEndsAt then
                local cur = room.players[room.turn]
                if cur and not cur.bankrupt then
                    if room.pendingBuy then
                        addLog(room, "Timer: " .. cur.username:sub(1, 6) .. " passed to auction.")
                        startAuction(room, room.pendingBuy, now)
                    elseif not room.rolled then
                        addLog(room, "Timer: auto-roll " .. cur.username:sub(1, 6))
                        doRoll(room, room.turn, now)
                        if room.pendingBuy then startAuction(room, room.pendingBuy, now) end
                    else
                        if cur.cash < 0 then bankruptPlayer(room, room.turn, nil) end
                        advanceTurn(room, now)
                        runBotTurns(room, now)
                    end
                    changed = true
                end
            end
            if changed then broadcastRoom(room, sessions, ops) end
        end
    end
end

function Caveopoly.leavePlayer(state, username, sessions, ops)
    local room, p, idx = nil, nil, nil
    local uLower = tostring(username or ""):lower()
    for _, r in pairs(state.rooms) do
        local fp, fi = findPlayer(r, uLower)
        if fp then room = r; p = fp; idx = fi; break end
    end
    if not room then return end
    if room.phase == "lobby" then
        table.remove(room.players, idx)
    else
        p.isBot = true
        addLog(room, p.username:sub(1, 8) .. " -> AI Bot.")
        if room.auction then maybeBotAuction(room, Storage.nowEpoch()) end
        if room.turn == idx and not room.auction then runBotTurns(room, Storage.nowEpoch()) end
    end
    local humans = 0
    for i = 1, #room.players do if not room.players[i].isBot then humans = humans + 1 end end
    if humans == 0 then
        notifyClosedRoom(room, ops)
        state.rooms[room.id] = nil
    else
        broadcastRoom(room, sessions, ops)
    end
end

-- Unauthenticated public handlers for CaveTable live mirroring monitors.
function Caveopoly.handlePublicMessage(state, senderID, msg, sessions, ops)
    local mtype = msg.type
    local p = msg.payload or {}
    if mtype == "opoly_list" then
        if ops and ops.sendNet then
            ops.sendNet(senderID, Protocol.makeEnvelope("opoly_rooms", {
                rooms = buildRoomList(state),
            }, { requestID = msg.requestID, success = true }))
        end
        return true
    elseif mtype == "opoly_watch" then
        local rid = tostring(p.roomID or "")
        local room = state.rooms[rid]
        if room then
            room.watchers = room.watchers or {}
            room.watchers[senderID] = true
            if ops and ops.sendNet then
                ops.sendNet(senderID, Protocol.makeEnvelope("opoly_state", buildSnapshot(room), { requestID = msg.requestID, success = true }))
            end
        elseif ops and ops.sendNet then
            ops.sendNet(senderID, Protocol.makeEnvelope("opoly_rooms", {
                rooms = buildRoomList(state),
            }, { requestID = msg.requestID, success = true }))
        end
        return true
    elseif mtype == "opoly_unwatch" then
        for _, r in pairs(state.rooms) do
            if r.watchers then r.watchers[senderID] = nil end
        end
        return true
    end
    return false
end

function Caveopoly.handleMessage(state, senderID, session, msg, sessions, ops)
    local mtype = msg.type
    local p = msg.payload or {}
    local user = session.username
    local uLower = user:lower()
    local now = Storage.nowEpoch()

    if mtype == "opoly_list" then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("opoly_rooms", {
            rooms = buildRoomList(state),
        }, { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "opoly_watch" or mtype == "opoly_unwatch" then
        Caveopoly.handlePublicMessage(state, senderID, msg, sessions, ops)
        return
    end

    if mtype == "opoly_create" then
        Caveopoly.leavePlayer(state, user, sessions, ops)
        local id = "O" .. tostring(state.nextRoom)
        state.nextRoom = state.nextRoom + 1
        local room = {
            id = id,
            name = tostring(p.name or (user .. "'s Board")):sub(1, 18),
            phase = "lobby",
            turn = 1,
            rolled = false,
            pendingBuy = nil,
            doublesStreak = 0,
            d1 = 0, d2 = 0,
            pot = 0,
            winner = nil,
            timerSec = 45,
            turnEndsAt = 0,
            auction = nil,
            trades = {},
            watchers = {},
            owners = {},
            houses = {},
            mortgaged = {},
            players = { { username = user, lower = uLower, cash = START_CASH, pos = 1, jail = 0, bankrupt = false, isBot = false } },
            log = { "32-tile board opened by " .. user },
        }
        state.rooms[id] = room
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("opoly_state", buildSnapshot(room), { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "opoly_join" then
        local room = state.rooms[tostring(p.roomID or "")]
        if not room then return end
        if not findPlayer(room, uLower) and room.phase == "lobby" and #room.players < 4 then
            Caveopoly.leavePlayer(state, user, sessions, ops)
            room.players[#room.players + 1] = { username = user, lower = uLower, cash = START_CASH, pos = 1, jail = 0, bankrupt = false, isBot = false }
            addLog(room, user .. " joined board.")
        end
        broadcastRoom(room, sessions, ops)
        return
    end

    local room, me = findRoomByUser(state, user)
    if not room then return end
    local _, myIdx = findPlayer(room, uLower)

    if mtype == "opoly_leave" then
        Caveopoly.leavePlayer(state, user, sessions, ops)
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("opoly_rooms", { rooms = buildRoomList(state) }, { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "opoly_set_timer" and room.phase == "lobby" then
        local cur = room.timerSec or 0
        local nxt = 45
        for i = 1, #TIMER_OPTIONS do
            if TIMER_OPTIONS[i] == cur then nxt = TIMER_OPTIONS[(i % #TIMER_OPTIONS) + 1]; break end
        end
        room.timerSec = nxt
        addLog(room, "Turn timer: " .. (nxt == 0 and "OFF" or (nxt .. "s")))
        broadcastRoom(room, sessions, ops)
        return
    end

    if mtype == "opoly_add_bot" and room.phase == "lobby" and #room.players < 4 then
        local bName = BOT_NAMES[(#room.players % #BOT_NAMES) + 1]
        room.players[#room.players + 1] = { username = bName, lower = bName:lower(), cash = START_CASH, pos = 1, jail = 0, bankrupt = false, isBot = true }
        addLog(room, bName .. " joined (AI).")
        broadcastRoom(room, sessions, ops)
        return
    end

    if mtype == "opoly_start" and (room.phase == "lobby" or room.phase == "ended") then
        if #room.players < 2 then
            local bName = BOT_NAMES[1]
            room.players[#room.players + 1] = { username = bName, lower = bName:lower(), cash = START_CASH, pos = 1, jail = 0, bankrupt = false, isBot = true }
        end
        room.phase = "playing"; room.turn = 1; room.rolled = false; room.pendingBuy = nil
        room.owners = {}; room.houses = {}; room.mortgaged = {}; room.pot = 0; room.winner = nil
        room.d1 = 0; room.d2 = 0; room.auction = nil; room.trades = {}; room.doublesStreak = 0
        for i = 1, #room.players do
            local pl = room.players[i]
            pl.cash = START_CASH; pl.pos = 1; pl.jail = 0; pl.bankrupt = false
        end
        room.log = { "Caveopoly 32-tile started! Roll!" }
        refreshTurnTimer(room, now)
        runBotTurns(room, now)
        broadcastRoom(room, sessions, ops)
        return
    end

    if room.phase ~= "playing" then return end

    -- Auction bidding (any non-bankrupt player can act)
    if room.auction then
        local a = room.auction
        if mtype == "opoly_bid" and not me.bankrupt and not a.passed[myIdx] then
            local inc = math.floor(tonumber(p.inc) or 10)
            local amt = math.floor(tonumber(p.amount) or (a.highBid + math.max(10, inc)))
            if amt > a.highBid and me.cash >= amt then
                a.highBid = amt
                a.highBidder = myIdx
                a.highName = me.username
                a.endsAt = now + AUCTION_DURATION_MS
                addLog(room, me.username:sub(1, 6) .. " bid $" .. amt)
                maybeBotAuction(room, now)
                if not room.auction then runBotTurns(room, now) end
                broadcastRoom(room, sessions, ops)
            end
        elseif mtype == "opoly_fold" and not me.bankrupt then
            a.passed[myIdx] = true
            addLog(room, me.username:sub(1, 6) .. " folded auction.")
            maybeBotAuction(room, now)
            local active, lastIdx = 0, nil
            for i = 1, #room.players do
                if not room.players[i].bankrupt and not a.passed[i] then active = active + 1; lastIdx = i end
            end
            if room.auction and (active == 0 or (active == 1 and a.highBidder == lastIdx)) then
                finalizeAuction(room, now)
                runBotTurns(room, now)
            end
            broadcastRoom(room, sessions, ops)
        end
        return
    end

    -- Trading actions (any non-bankrupt player can offer/accept/decline/cancel)
    if mtype == "opoly_trade_offer" and not me.bankrupt then
        local toIdx = tonumber(p.toIdx)
        local target = toIdx and room.players[toIdx]
        if target and toIdx ~= myIdx and not target.bankrupt then
            local oTiles, wTiles = {}, {}
            if type(p.offerTiles) == "table" then
                for _, ti in ipairs(p.offerTiles) do
                    if room.owners[ti] == myIdx and (room.houses[ti] or 0) == 0 then oTiles[#oTiles + 1] = ti end
                end
            end
            if type(p.wantTiles) == "table" then
                for _, ti in ipairs(p.wantTiles) do
                    if room.owners[ti] == toIdx and (room.houses[ti] or 0) == 0 then wTiles[#wTiles + 1] = ti end
                end
            end
            local oc = math.max(0, math.min(me.cash, math.floor(tonumber(p.offerCash) or 0)))
            local wc = math.max(0, math.min(target.cash, math.floor(tonumber(p.wantCash) or 0)))
            if oc > 0 or wc > 0 or #oTiles > 0 or #wTiles > 0 then
                local tr = {
                    id = "T" .. tostring(state.nextTrade),
                    fromIdx = myIdx,
                    toIdx = toIdx,
                    offerCash = oc,
                    wantCash = wc,
                    offerTiles = oTiles,
                    wantTiles = wTiles,
                }
                state.nextTrade = state.nextTrade + 1
                -- Replace any prior outgoing trade by same sender
                for i = #room.trades, 1, -1 do
                    if room.trades[i].fromIdx == myIdx then table.remove(room.trades, i) end
                end
                if target.isBot then
                    if evalTradeBot(room, tr) then
                        executeTrade(room, tr)
                    else
                        addLog(room, target.username:sub(1, 7) .. " declined trade.")
                    end
                else
                    room.trades[#room.trades + 1] = tr
                    addLog(room, me.username:sub(1, 6) .. " sent trade to " .. target.username:sub(1, 6))
                end
                broadcastRoom(room, sessions, ops)
            end
        end
        return
    elseif mtype == "opoly_trade_accept" then
        local tid = tostring(p.tradeID or "")
        for i = #room.trades, 1, -1 do
            local tr = room.trades[i]
            if tr.id == tid and tr.toIdx == myIdx then
                local ok = executeTrade(room, tr)
                if not ok then addLog(room, "Trade failed.") end
                table.remove(room.trades, i)
                broadcastRoom(room, sessions, ops)
                return
            end
        end
        return
    elseif mtype == "opoly_trade_decline" then
        local tid = tostring(p.tradeID or "")
        for i = #room.trades, 1, -1 do
            local tr = room.trades[i]
            if tr.id == tid and (tr.toIdx == myIdx or tr.fromIdx == myIdx) then
                table.remove(room.trades, i)
                addLog(room, "Trade closed.")
                broadcastRoom(room, sessions, ops)
                return
            end
        end
        return
    end

    -- Build/mortgage allowed during your turn OR anytime to recover from negative cash
    if mtype == "opoly_build" and room.turn == myIdx then
        local ti = tonumber(p.tileIdx) or me.pos
        local t = BOARD[ti]
        if t and t.kind == "prop" and room.owners[ti] == myIdx and ownsFullGroup(room, myIdx, t.group) then
            local curH = room.houses[ti] or 0
            if curH < MAX_LEVEL and me.cash >= t.houseCost then
                me.cash = me.cash - t.houseCost
                room.houses[ti] = curH + 1
                local lbl = (room.houses[ti] == MAX_LEVEL) and "HOTEL" or ("H" .. room.houses[ti])
                addLog(room, "Built " .. lbl .. " on " .. t.code)
            end
        end
        broadcastRoom(room, sessions, ops)
        return
    elseif mtype == "opoly_mort" then
        local ti = tonumber(p.tileIdx) or me.pos
        local t = BOARD[ti]
        if t and room.owners[ti] == myIdx then
            if (room.houses[ti] or 0) > 0 then
                room.houses[ti] = room.houses[ti] - 1
                me.cash = me.cash + math.floor((t.houseCost or 0) * 0.5)
                addLog(room, "Sold upgrade on " .. t.code)
            elseif not room.mortgaged[ti] then
                room.mortgaged[ti] = true
                me.cash = me.cash + math.floor((t.price or 0) * 0.5)
                addLog(room, "Mortgaged " .. t.code)
            elseif me.cash >= math.floor((t.price or 0) * 0.55) then
                me.cash = me.cash - math.floor((t.price or 0) * 0.55)
                room.mortgaged[ti] = false
                addLog(room, "Unmortgaged " .. t.code)
            end
        end
        broadcastRoom(room, sessions, ops)
        return
    end

    if room.turn ~= myIdx then return end

    if mtype == "opoly_roll" and not room.rolled and not room.pendingBuy then
        doRoll(room, myIdx, now)
        broadcastRoom(room, sessions, ops)
    elseif mtype == "opoly_buy" and room.pendingBuy then
        local tile = BOARD[room.pendingBuy]
        if tile and me.cash >= tile.price then
            me.cash = me.cash - tile.price
            room.owners[room.pendingBuy] = myIdx
            addLog(room, me.username:sub(1, 6) .. " bought " .. tile.code .. "!")
            room.pendingBuy = nil
            refreshTurnTimer(room, now)
        end
        broadcastRoom(room, sessions, ops)
    elseif mtype == "opoly_pass" and room.pendingBuy then
        startAuction(room, room.pendingBuy, now)
        if not room.auction and room.rolled then
            advanceTurn(room, now)
            runBotTurns(room, now)
        end
        broadcastRoom(room, sessions, ops)
    elseif mtype == "opoly_bail" and me.jail > 0 and me.cash >= 50 then
        me.cash = me.cash - 50; me.jail = 0
        addLog(room, me.username:sub(1, 6) .. " paid $50 bail.")
        broadcastRoom(room, sessions, ops)
    elseif mtype == "opoly_end" and room.rolled and not room.pendingBuy then
        if me.cash < 0 then bankruptPlayer(room, myIdx, nil) end
        advanceTurn(room, now)
        runBotTurns(room, now)
        broadcastRoom(room, sessions, ops)
    end
end

return Caveopoly
