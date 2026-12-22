-- cave/server/shops.lua
-- Hub-authoritative shop registry for CaveCorp Create & Chest Shops (Role 7).
-- Handles atomic C$ transfers (buyer -> owner), signed dispense orders, and automatic refunds.

local config = require("cave.shared.config")
local Protocol = require("cave.shared.protocol")

local Shops = {}

function Shops.newState()
    return {
        byId = {},       -- computerID -> shop record
        byCode = {},     -- "4821" -> computerID
        pending = {},    -- orderID -> { orderID, shopID, buyer, owner, total, itemName, qty, createdAt }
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

local function pruneStale(state, nowMs, ops)
    for id, s in pairs(state.byId) do
        if (nowMs - (s.lastSeen or 0)) > 90000 then
            if s.code and state.byCode[s.code] == id then
                state.byCode[s.code] = nil
            end
            state.byId[id] = nil
        end
    end
    -- Auto-refund timed-out dispense orders (> 20s without ack)
    for oid, ord in pairs(state.pending) do
        if (nowMs - (ord.createdAt or 0)) > 20000 then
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

    local shop = {
        shopID = senderID,
        code = code,
        name = tostring(p.name or ("Shop #" .. tostring(senderID))):sub(1, 26),
        owner = tostring(p.owner or ""):sub(1, 20),
        deliveryMode = tostring(p.deliveryMode or "chest"),
        items = items,
        lastSeen = nowMs,
    }
    state.byId[senderID] = shop
    state.byCode[code] = senderID

    ops.sendNet(senderID, Protocol.makeEnvelope("shop_register_ack", {
        code = code,
        shopID = senderID,
        hubName = config.network.serverDisplayName,
        canCoins = ops.canAccessCoins and true or false,
    }, { success = true }))
end

function Shops.listPublic(state, senderID, session, msg, nowMs, ops)
    pruneStale(state, nowMs, ops)
    local out = {}
    for _, s in pairs(state.byId) do
        out[#out + 1] = {
            shopID = s.shopID,
            code = s.code,
            name = s.name,
            owner = s.owner,
            deliveryMode = s.deliveryMode,
            items = s.items,
            itemCount = #s.items,
        }
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_list", {
        shops = out,
        canCoins = ops.canAccessCoins(session),
        balance = ops.ensureCoinWallet(session.username),
    }, { requestID = msg.requestID, success = true }))
end

function Shops.buy(state, senderID, session, msg, nowMs, ops)
    pruneStale(state, nowMs, ops)
    local p = msg.payload or {}
    if not ops.canAccessCoins(session) then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            message = "CaveCoins locked on Hub",
            balance = ops.ensureCoinWallet(session.username),
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local shopID = tonumber(p.shopID) or (p.code and state.byCode[tostring(p.code)])
    local shop = shopID and state.byId[shopID]
    if not shop then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
            message = "Shop is offline",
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
        createdAt = nowMs,
        requestID = msg.requestID,
    }

    -- Tell Shop Computer to dispense immediately
    ops.sendNet(shop.shopID, Protocol.makeEnvelope("shop_dispense", {
        orderID = oid,
        itemId = item.id,
        itemName = item.name,
        qty = totalQty,
        bundles = bundles,
        total = totalCost,
        buyer = session.username,
    }, { success = true }))

    -- Optimistic instant confirmation to buyer (auto-refunds if shop rejects)
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("shop_buy_result", {
        orderID = oid,
        itemName = item.name,
        qty = totalQty,
        total = totalCost,
        shopName = shop.name,
        pending = true,
        message = "Paid C$" .. totalCost .. "! Dispensing " .. totalQty .. "x " .. item.name,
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
            ops.sendNet(ord.buyerPhoneID, Protocol.makeEnvelope("shop_buy_result", {
                orderID = oid,
                delivered = true,
                itemName = ord.itemName,
                qty = ord.qty,
                total = ord.total,
                message = "Delivered " .. ord.qty .. "x " .. ord.itemName .. "!",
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

return Shops
