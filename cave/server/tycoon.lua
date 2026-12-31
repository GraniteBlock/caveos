-- cave/server/tycoon.lua
-- Authoritative Hub engine for CaveTycoon (Persistent Idle & Tech Empire Sim).
-- Features: 6 businesses, managers, upgrades, live market events, offline earnings,
-- IPO Prestige Shares (permanent multiplier), and server-wide Net Worth leaderboard.

local Protocol = require("cave.shared.protocol")
local Storage = require("cave.shared.storage")

local Tycoon = {}

local SAVE_PATH = "/cave_data/server/tycoon.tbl"

local BUSINESSES = {
    { id = "cobble",   name = "Cobble Rig",    baseCost = 25,     baseInc = 1,     mgrCost = 250,     growth = 1.15 },
    { id = "foundry",  name = "Iron Foundry",  baseCost = 200,    baseInc = 8,     mgrCost = 2000,    growth = 1.16 },
    { id = "redstone", name = "Redstone Fab",  baseCost = 1500,   baseInc = 55,    mgrCost = 15000,   growth = 1.17 },
    { id = "fiber",    name = "Fiber Relay",   baseCost = 12000,  baseInc = 360,   mgrCost = 100000,  growth = 1.18 },
    { id = "cloud",    name = "CaveCloud DC",  baseCost = 95000,  baseInc = 2400,  mgrCost = 750000,  growth = 1.19 },
    { id = "quantum",  name = "Quantum Core",  baseCost = 850000, baseInc = 18000, mgrCost = 5000000, growth = 1.20 },
}

local UPGRADES = {
    { id = "pick",   name = "Auto-Work x3",  cost = 150,    desc = "Work click pays 3x" },
    { id = "cool",   name = "Liquid Cool",   cost = 1200,   desc = "+30% all output" },
    { id = "mkt",    name = "Brand Deals",   cost = 8000,   desc = "+40% all output" },
    { id = "bulk",   name = "Bulk Supply",   cost = 30000,  desc = "-10% unit costs" },
    { id = "offline",name = "24/7 Ops",      cost = 50000,  desc = "12h offline cap" },
    { id = "over",   name = "Overclock II",  cost = 250000, desc = "+60% all output" },
}

local MARKETS = {
    { name = "NORMAL",    mult = 1.0 },
    { name = "BOOM +50%", mult = 1.5 },
    { name = "BULL 2x",   mult = 2.0 },
    { name = "DIP -20%",  mult = 0.8 },
    { name = "TECH +35%", mult = 1.35 },
}

function Tycoon.newState()
    local saved = Storage.loadTable and Storage.loadTable(SAVE_PATH, nil) or nil
    if type(saved) ~= "table" then
        saved = { players = {}, marketIdx = 1, marketAt = 0 }
    end
    if type(saved.players) ~= "table" then saved.players = {} end
    saved.marketIdx = tonumber(saved.marketIdx) or 1
    saved.marketAt = tonumber(saved.marketAt) or 0
    return saved
end

local function save(state)
    if Storage.saveTable then
        pcall(Storage.saveTable, SAVE_PATH, state)
    elseif Storage.writeTableAtomic then
        pcall(Storage.writeTableAtomic, SAVE_PATH, state)
    end
end

local function nowSec()
    return math.floor((Storage.nowEpoch and Storage.nowEpoch() or (os.time() * 1000)) / 1000)
end

local function ensureMarket(state)
    local t = nowSec()
    if (t - (state.marketAt or 0)) >= 90 then
        state.marketIdx = math.random(1, #MARKETS)
        state.marketAt = t
    end
    return MARKETS[state.marketIdx] or MARKETS[1]
end

local function ensurePlayer(state, username)
    local key = tostring(username or ""):lower()
    local p = state.players[key]
    if not p then
        p = {
            username = username,
            cash = 25,
            lifetime = 25,
            shares = 0,
            units = {},
            managers = {},
            upgrades = {},
            lastAt = nowSec(),
        }
        state.players[key] = p
    end
    p.username = username
    p.units = p.units or {}
    p.managers = p.managers or {}
    p.upgrades = p.upgrades or {}
    p.cash = tonumber(p.cash) or 0
    p.lifetime = tonumber(p.lifetime) or p.cash
    p.shares = math.floor(tonumber(p.shares) or 0)
    p.lastAt = tonumber(p.lastAt) or nowSec()
    return p
end

local function calcGlobalMult(p, market)
    local m = 1 + (p.shares * 0.15)
    if p.upgrades.cool then m = m * 1.30 end
    if p.upgrades.mkt then m = m * 1.40 end
    if p.upgrades.over then m = m * 1.60 end
    return m * (market and market.mult or 1.0)
end

local function calcIncomePerSec(p, market)
    local raw = 0
    for i = 1, #BUSINESSES do
        local b = BUSINESSES[i]
        local lvl = math.floor(tonumber(p.units[b.id]) or 0)
        if lvl > 0 then
            local bMult = p.managers[b.id] and 1.75 or 1.0
            raw = raw + lvl * b.baseInc * bMult
        end
    end
    return raw * calcGlobalMult(p, market)
end

local function calcBuyCost(p, b, qty)
    local lvl = math.floor(tonumber(p.units[b.id]) or 0)
    local disc = p.upgrades.bulk and 0.90 or 1.0
    local total = 0
    for k = 0, qty - 1 do
        total = total + b.baseCost * (b.growth ^ (lvl + k)) * disc
    end
    return math.floor(total + 0.5)
end

local function accrue(state, p)
    local t = nowSec()
    local elapsed = math.max(0, t - (p.lastAt or t))
    local cap = p.upgrades.offline and (12 * 3600) or (2 * 3600)
    if elapsed > cap then elapsed = cap end
    local mkt = ensureMarket(state)
    local ips = calcIncomePerSec(p, mkt)
    local earned = ips * elapsed
    if earned > 0 then
        p.cash = p.cash + earned
        p.lifetime = p.lifetime + earned
    end
    p.lastAt = t
    return earned, elapsed, ips, mkt
end

local function buildLeaderboard(state)
    local rows = {}
    for _, p in pairs(state.players) do
        rows[#rows + 1] = {
            username = p.username,
            lifetime = math.floor(p.lifetime or 0),
            cash = math.floor(p.cash or 0),
            shares = math.floor(p.shares or 0),
        }
    end
    table.sort(rows, function(a, b)
        if a.shares ~= b.shares then return a.shares > b.shares end
        return a.lifetime > b.lifetime
    end)
    local out = {}
    for i = 1, math.min(10, #rows) do out[i] = rows[i] end
    return out
end

local function buildSnapshot(state, p, offlineEarned, offlineSec)
    local mkt = ensureMarket(state)
    local ips = calcIncomePerSec(p, mkt)
    local bizList = {}
    for i = 1, #BUSINESSES do
        local b = BUSINESSES[i]
        local lvl = math.floor(tonumber(p.units[b.id]) or 0)
        bizList[i] = {
            id = b.id,
            name = b.name,
            lvl = lvl,
            cost1 = calcBuyCost(p, b, 1),
            cost10 = calcBuyCost(p, b, 10),
            mgr = (p.managers[b.id] == true),
            mgrCost = b.mgrCost,
            inc = math.floor((lvl * b.baseInc * (p.managers[b.id] and 1.75 or 1.0) * calcGlobalMult(p, mkt)) * 10) / 10,
        }
    end
    local upList = {}
    for i = 1, #UPGRADES do
        local u = UPGRADES[i]
        upList[i] = {
            id = u.id,
            name = u.name,
            cost = u.cost,
            desc = u.desc,
            owned = (p.upgrades[u.id] == true),
        }
    end
    local ipoGain = math.max(0, math.floor(math.sqrt((p.lifetime or 0) / 100000)) - (p.shares or 0))
    return {
        cash = math.floor(p.cash or 0),
        lifetime = math.floor(p.lifetime or 0),
        ips = math.floor(ips * 10) / 10,
        shares = p.shares or 0,
        ipoGain = ipoGain,
        workPay = math.max(5, math.floor((5 + ips * 0.6) * (p.upgrades.pick and 3 or 1))),
        market = mkt.name,
        marketMult = mkt.mult,
        offlineEarned = math.floor(offlineEarned or 0),
        offlineSec = math.floor(offlineSec or 0),
        businesses = bizList,
        upgrades = upList,
        top = buildLeaderboard(state),
    }
end

function Tycoon.handleMessage(state, senderID, session, msg, sessions, ops)
    local mtype = msg.type
    local payload = msg.payload or {}
    local p = ensurePlayer(state, session.username)
    local earned, elapsed = accrue(state, p)
    local note = nil

    if mtype == "tycoon_state" then
        -- Just return fresh accrued state
    elseif mtype == "tycoon_work" then
        local mkt = ensureMarket(state)
        local ips = calcIncomePerSec(p, mkt)
        local pay = math.max(5, math.floor((5 + ips * 0.6) * (p.upgrades.pick and 3 or 1)))
        p.cash = p.cash + pay
        p.lifetime = p.lifetime + pay
        earned = 0
        elapsed = 0
    elseif mtype == "tycoon_buy" then
        local qty = (tonumber(payload.qty) == 10) and 10 or 1
        for i = 1, #BUSINESSES do
            local b = BUSINESSES[i]
            if b.id == payload.id then
                local cost = calcBuyCost(p, b, qty)
                if p.cash >= cost then
                    p.cash = p.cash - cost
                    p.units[b.id] = (p.units[b.id] or 0) + qty
                    note = "Bought " .. qty .. "x " .. b.name
                else
                    note = "Need $" .. cost
                end
                break
            end
        end
    elseif mtype == "tycoon_mgr" then
        for i = 1, #BUSINESSES do
            local b = BUSINESSES[i]
            if b.id == payload.id and not p.managers[b.id] then
                if p.cash >= b.mgrCost then
                    p.cash = p.cash - b.mgrCost
                    p.managers[b.id] = true
                    note = b.name .. " Manager hired!"
                else
                    note = "Need $" .. b.mgrCost
                end
                break
            end
        end
    elseif mtype == "tycoon_up" then
        for i = 1, #UPGRADES do
            local u = UPGRADES[i]
            if u.id == payload.id and not p.upgrades[u.id] then
                if p.cash >= u.cost then
                    p.cash = p.cash - u.cost
                    p.upgrades[u.id] = true
                    note = "Unlocked " .. u.name .. "!"
                else
                    note = "Need $" .. u.cost
                end
                break
            end
        end
    elseif mtype == "tycoon_ipo" then
        local gain = math.max(0, math.floor(math.sqrt((p.lifetime or 0) / 100000)) - (p.shares or 0))
        if gain > 0 then
            p.shares = (p.shares or 0) + gain
            p.cash = 25
            p.units = {}
            p.managers = {}
            p.upgrades = {}
            note = "IPO! +" .. gain .. " Shares (+" .. (gain * 15) .. "%)"
        else
            note = "Reach $100K+ lifetime"
        end
    end

    save(state)
    local snap = buildSnapshot(state, p, elapsed >= 20 and earned or 0, elapsed)
    snap.note = note
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("tycoon_snap", snap, { requestID = msg.requestID, success = true }))
end

return Tycoon
