-- cave/server/shops.lua
-- Hub-authoritative shop registry for CaveCorp Shops & Logistics (Role 7).
-- Enforces Owner-verified Shopkeeps, atomic C$ buyer->owner checkout, GPS/Station routing, and auto-refunds.

local config = require("cave.shared.config")
local Protocol = require("cave.shared.protocol")

local Shops = {}

function Shops.newState()
    return {
        byId = {},         -- computerID -> shop record
        byCode = {},       -- "4821" -> computerID
        pending = {},      -- orderID -> { orderID, shopID, buyer, owner, total, itemName, qty, delivery, station, createdAt }
        recentOrders = {}, -- orderID -> { buyerPhoneID, buyer, itemName, qty }
        recentOrderList = {},
        nextOrder = 1,
    }
end

local function genCode(state)
    for _ = 1, 80 do
        local c = string.format("%04d", math.random(1000, 9999))
        if not state.byCode[c] then return c end
    end
    return tostring(math.random(1000, 9999))
end

local function trackRecent(state, oid, info)
    state.recentOrders[oid] = info
    state.recentOrderList[#state.recentOrderList + 1] = oid
    while #state.recentOrderList > 40 do
        local old = table.remove(state.recentOrderList, 1)
        if old then state.recentOrders[old] = nil end
    end
end

local function pruneStale(state, nowMs, ops)
    for id, s in pairs(state.byId) do
        if (nowMs - (s.lastSeen or 0)) > 90000 then
            if s.code and state.byCode[s.code] == id then
                state.byCode[s.code] = nil
            end
            state.byId[id] = nil
        end
    end
    -- Auto-refund timed-out dispense orders (> 35s without ack so train/drone relays have time)
    for oid, ord in pairs(state.pending) do
        if (nowMs - (ord.createdAt or 0)) > 35000 then
            state.pending[oid] = nil
            if ops then
                local buyerLower = tostring(ord.buyer or ""):lower()
                local ownerLower = tostring(ord.owner or ""):lower()
                if ownerLower ~= "" and buyerLower ~= "" and ownerLower ~= buyerLower then
                    local oBal = ops.ensureCoinWallet(ord.owner)
                    local bBal = ops.ensureCoinWallet(ord.buyer)
                    ops.coinsState.balances[ownerLower] = math.max(0, oBal - ord.total)
                    ops.coinsState.balances[buyerLower] = bBal + ord.total
                    ops.pushCoinTx(ord.owner, ord.buyer, ord.total, "Refund: timeout")
                    ops.saveCoins()
                end
                if ord.buyerPhoneID then
                    ops.sendNet(ord.buyerPhoneID, Protocol.makeEnvelope("shop_buy_result", {
                        orderID = oid,
                        refunded = true,
                        message = "Refunded C$" .. tostring(ord.total) .. ": Shop timed out",
                        balance = ops.ensureCoinWallet(ord.buyer),
                    }, { success = false }))
                end
            end
        end
    end
end

function Shops.register(state, senderID, payload, nowMs, ops)
    pruneStale(state, nowMs, ops)
    local p = type(payload) == "table" and payload or {}
    local existing = state.byId[senderID]
    local code = (existing and existing.code) or (type(p.code) == "string" and #p.code == 4 and p.code) or genCode(state)
    local ownerName = tostring(p.owner or ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 20)

    local authorized = (ops and ops.isShopkeep) and (ownerName ~= "" and ops.isShopkeep(ownerName)) or false
    if not authorized then
        if existing then
            if existing.code and state.byCode[existing.code] == senderID then
                state.byCode[existing.code] = nil
            end
            state.byId[senderID] = nil
        end
        local denyMsg = (ownerName == "")
            and "Set verified Owner in [S] Setup"
            or ("Unverified shopkeep: Owner must approve " .. ownerName)
        ops.sendNet(senderID, Protocol.makeEnvelope("shop_register_ack", {
            authorized = false,
            code = code,
            shopID = senderID,
            message = denyMsg,
        }, { success = false }))
        return
    end

    if existing and existing.code and existing.code ~= code then
        state.byCode[existing.code] = nil
    end

    local items = {}
    if type(p.items) == "table" then
        for i = 1, math.min(#p.items, 48) do
            local it = p.items[i]
            if type(it) == "table" and type(it.id) == "string" and it.id ~= "" then
                items[#items + 1] = {
                    id = it.id:sub(1, 64),
                    name = tostring(it.name or it.id):sub(1, 24),
                    price = math.max(1, math.floor(tonumber(it.price) or 1)),
                    qty = math.max(1, math.floor(tonumber(it.qty) or 1)),
                    stock = math.max(0, math.floor(tonumber(it.stock) or 0)),
                    mode = tostring(it.mode or p.deliveryMode or "chest"),
                }
            end
        end
    end

    local stations = {}
    if type(p.stations) == "table" then
        for i = 1, math.min(#p.stations, 16) do
            local st = tostring(p.stations[i] or ""):sub(1, 24)
            if st ~= "" then stations[#stations + 1] = st end
        end
    end

    local modes = {}
    if type(p.deliveryModes) == "table" then
        for i = 1, math.min(#p.deliveryModes, 8) do
            local m = tostring(p.deliveryModes[i] or "")
            if m ~= "" then modes[#modes + 1] = m end
        end
    end
    if #modes == 0 then
        modes[1] = tostring(p.deliveryMode or "chest")
    end

    local shop = {
        shopID = senderID,
        code = code,
        name = tostring(p.name or ("Shop #" .. tostring(senderID))):sub(1, 26),
        owner = ownerName,
        deliveryMode = tostring(p.deliveryMode or "chest"),
        deliveryModes = modes,
        stations = stations,
        droneEnabled = (p.droneEnabled == true),
        stockKeepers = math.max(0, math.floor(tonumber(p.stockKeepers) or 0)),
        items = items,
        lastSeen = nowMs,
    }
    state.byId[senderID] = shop
    state.byCode[code] = senderID

    ops.sendNet(senderID, Protocol.makeEnvelope("shop_register_ack", {
        authorized = true,
        code = code,
        shopID = senderID,
        hubName = config.network.serverDisplayName,
        canCoins = ops.canAccessCoins and true or false,
    }, { success = true }))
end

function Shops.listPublic(state, senderID, session, msg, nowMs, ops)
    pruneStale(state, nowMs, ops)
    local allowed = (ops and ops.isShopkeep) and ops.isShopkeep(session.username) or false
    if not allowed then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_list", {
            shops = {},
            denied = true,
            isShopkeep = false,
            canCoins = false,
            balance = ops.ensureCoinWallet(session.username),
            message = "Verified Shopkeeps only (ask Owner)",
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local out = {}
    for _, s in pairs(state.byId) do
        if ops.isShopkeep(s.owner) then
            out[#out + 1] = {
                shopID = s.shopID,
                code = s.code,
                name = s.name,
                owner = s.owner,
                deliveryMode = s.deliveryMode,
                deliveryModes = s.deliveryModes,
                stations = s.stations,
                droneEnabled = s.droneEnabled,
                stockKeepers = s.stockKeepers,
                items = s.items,
                itemCount = #s.items,
            }
        end
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    local gps = ops.getGpsCoords and ops.getGpsCoords(session.username) or nil
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_list", {
        shops = out,
        isShopkeep = true,
        gps = gps,
        canCoins = ops.canAccessCoins(session),
        balance = ops.ensureCoinWallet(session.username),
    }, { requestID = msg.requestID, success = true }))
end

function Shops.buy(state, senderID, session, msg, nowMs, ops)
    pruneStale(state, nowMs, ops)
    local p = msg.payload or {}
    local allowed = (ops and ops.isShopkeep) and ops.isShopkeep(session.username) or false
    if not allowed then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            denied = true,
            message = "Verified Shopkeep access only",
            balance = ops.ensureCoinWallet(session.username),
        }, { requestID = msg.requestID, success = false }))
        return
    end

    if not ops.canAccessCoins(session) then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            message = "CaveCoins locked on Hub",
            balance = ops.ensureCoinWallet(session.username),
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local shopID = tonumber(p.shopID) or (p.code and state.byCode[tostring(p.code)])
    local shop = shopID and state.byId[shopID]
    if not shop or not ops.isShopkeep(shop.owner) then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            message = "Shop is offline or unverified",
            balance = ops.ensureCoinWallet(session.username),
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local itemId = tostring(p.itemId or "")
    local bundles = math.max(1, math.min(64, math.floor(tonumber(p.bundles) or 1)))
    local item = nil
    for _, it in ipairs(shop.items) do
        if it.id == itemId then item = it; break end
    end
    if not item then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            message = "Item not sold here",
            balance = ops.ensureCoinWallet(session.username),
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local delivery = tostring(p.delivery or shop.deliveryMode or "chest")
    local station = tostring(p.station or ""):sub(1, 24)
    local coords = nil
    if type(p.coords) == "table" and tonumber(p.coords.x) and tonumber(p.coords.y) and tonumber(p.coords.z) then
        coords = {
            x = math.floor(tonumber(p.coords.x) + 0.5),
            y = math.floor(tonumber(p.coords.y) + 0.5),
            z = math.floor(tonumber(p.coords.z) + 0.5),
        }
    elseif ops.getGpsCoords then
        coords = ops.getGpsCoords(session.username)
    end

    local totalQty = item.qty * bundles
    local totalCost = item.price * bundles
    local buyerLower = session.username:lower()
    local buyerBal = ops.ensureCoinWallet(session.username)
    if buyerBal < totalCost then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            message = "Need C$" .. totalCost .. " (have C$" .. buyerBal .. ")",
            balance = buyerBal,
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local ownerName = (shop.owner ~= "") and shop.owner or "CaveCorp"
    local ownerLower = ownerName:lower()
    if ownerLower ~= buyerLower then
        local ownerBal = ops.ensureCoinWallet(ownerName)
        ops.coinsState.balances[buyerLower] = buyerBal - totalCost
        ops.coinsState.balances[ownerLower] = ownerBal + totalCost
        ops.pushCoinTx(session.username, ownerName, totalCost, ("Shop: " .. item.name):sub(1, 20))
        ops.saveCoins()
    end

    local oid = "ORD" .. tostring(state.nextOrder) .. "-" .. tostring(math.random(100, 999))
    state.nextOrder = state.nextOrder + 1
    state.pending[oid] = {
        orderID = oid,
        shopID = shop.shopID,
        buyer = session.username,
        buyerPhoneID = senderID,
        owner = ownerName,
        total = totalCost,
        itemId = item.id,
        itemName = item.name,
        qty = totalQty,
        bundles = bundles,
        delivery = delivery,
        station = station,
        coords = coords,
        createdAt = nowMs,
        requestID = msg.requestID,
    }
    trackRecent(state, oid, {
        shopID = shop.shopID,
        buyerPhoneID = senderID,
        buyer = session.username,
        itemName = item.name,
        qty = totalQty,
        total = totalCost,
    })

    ops.sendNet(shop.shopID, Protocol.makeEnvelope("shop_dispense", {
        orderID = oid,
        itemId = item.id,
        itemName = item.name,
        qty = totalQty,
        bundles = bundles,
        total = totalCost,
        buyer = session.username,
        delivery = delivery,
        station = station,
        coords = coords,
    }, { success = true }))

    local verb = (delivery == "train") and ("Train -> " .. (station ~= "" and station or "Station"))
        or ((delivery == "drone") and "Launching Drone")
        or ((delivery == "stock_keeper") and "Ordering Stock Keeper")
        or "Dispensing"
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
        orderID = oid,
        itemName = item.name,
        qty = totalQty,
        total = totalCost,
        shopName = shop.name,
        pending = true,
        message = "Paid C$" .. totalCost .. "! " .. verb .. " (" .. totalQty .. "x)",
        balance = ops.ensureCoinWallet(session.username),
    }, { requestID = msg.requestID, success = true }))
end

function Shops.handleDispenseAck(state, senderID, payload, ops)
    local p = type(payload) == "table" and payload or {}
    local oid = tostring(p.orderID or "")
    local ord = state.pending[oid]
    if not ord or ord.shopID ~= senderID then return end
    state.pending[oid] = nil

    if p.ok == true then
        if ord.buyerPhoneID then
            local detail = type(p.detail) == "string" and p.detail ~= "" and p.detail or nil
            local outMsg = detail or ("Delivered " .. ord.qty .. "x " .. ord.itemName .. "!")
            ops.sendNet(ord.buyerPhoneID, Protocol.makeEnvelope("shop_buy_result", {
                orderID = oid,
                delivered = true,
                itemName = ord.itemName,
                qty = ord.qty,
                total = ord.total,
                message = outMsg,
                balance = ops.ensureCoinWallet(ord.buyer),
            }, { success = true }))
        end
    else
        -- Auto-refund buyer cleanly (idempotent because ord removed from state.pending)
        local buyerLower = ord.buyer:lower()
        local ownerLower = ord.owner:lower()
        if ownerLower ~= buyerLower then
            local oBal = ops.ensureCoinWallet(ord.owner)
            local bBal = ops.ensureCoinWallet(ord.buyer)
            ops.coinsState.balances[ownerLower] = math.max(0, oBal - ord.total)
            ops.coinsState.balances[buyerLower] = bBal + ord.total
            ops.pushCoinTx(ord.owner, ord.buyer, ord.total, "Refund: " .. ord.itemName:sub(1, 12))
            ops.saveCoins()
        end
        if ord.buyerPhoneID then
            ops.sendNet(ord.buyerPhoneID, Protocol.makeEnvelope("shop_buy_result", {
                orderID = oid,
                refunded = true,
                message = "Refunded C$" .. ord.total .. ": " .. tostring(p.reason or "Out of stock"),
                balance = ops.ensureCoinWallet(ord.buyer),
            }, { success = false }))
        end
    end
end

function Shops.handleOrderStatus(state, senderID, payload, ops)
    local p = type(payload) == "table" and payload or {}
    local oid = tostring(p.orderID or "")
    local rec = state.recentOrders[oid]
    if not rec or rec.shopID ~= senderID then return end
    if rec.buyerPhoneID then
        ops.sendNet(rec.buyerPhoneID, Protocol.makeEnvelope("shop_buy_result", {
            orderID = oid,
            delivered = (p.done == true),
            progress = (p.done ~= true),
            message = tostring(p.message or "Order updated"),
            balance = ops.ensureCoinWallet(rec.buyer),
        }, { success = true }))
    end
end

return Shops
