-- cave/server/shop.lua
-- CaveCorp Create, Train, Drone & Chest Shop Suite (Role 7).
-- Supports 4 selectable computer roles under Role 7:
--   1) Main Shop Storefront (local Vault/Depot + wireless Stock Keeper + Train Post Office + PNC Drone dispatch)
--   2) Create Stock Keeper Node (wireless Rednet warehouse ordering & Create Packager/Stock Ticker bridge)
--   3) Create Train Station / Post Office Node (large-scale freight & Create_Station schedule/redstone dispatch)
--   4) PneumaticCraft Drone Bay (individual GPS package delivery via Drone Interface & Redstone)

local config = require("cave.shared.config")
local Auth = require("cave.shared.auth")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")

local ShopHost = {}

local SHOP_PATH = "/cave_data/shop.tbl"
local HUB_PROTOCOL = config.network.hubProtocol or Transport.PROTOCOL or "cave_hub"
local LOGISTICS_PROTO = "cave_stock"
local SIDES = { "front", "back", "left", "right", "top", "bottom" }

local function genSecret(len)
    local alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    local out = {}
    for i = 1, (len or 8) do
        local idx = math.random(1, #alphabet)
        out[i] = alphabet:sub(idx, idx)
    end
    return table.concat(out)
end

local function cleanItemName(itemId)
    local name = tostring(itemId or "item")
    name = name:gsub("^[a-z0-9_]+:", "")
    name = name:gsub("_", " ")
    return name:gsub("(%a)([%w_']*)", function(a, b) return a:upper() .. b:lower() end):sub(1, 22)
end

local function listInventories()
    local invs = {}
    if not peripheral or not peripheral.getNames then return invs end
    for _, name in ipairs(peripheral.getNames()) do
        local ok, p = pcall(peripheral.wrap, name)
        if ok and p and (type(p.list) == "function" or type(p.stock) == "function") then
            local pType = peripheral.getType and tostring(peripheral.getType(name)) or "inventory"
            invs[#invs + 1] = { name = name, pType = pType }
        end
    end
    table.sort(invs, function(a, b) return a.name < b.name end)
    return invs
end

local function findPeripheralsByHint(patterns)
    local out = {}
    if not peripheral or not peripheral.getNames then return out end
    for _, name in ipairs(peripheral.getNames()) do
        local okT, pType = pcall(peripheral.getType, name)
        local ty = okT and tostring(pType or ""):lower() or ""
        local nm = tostring(name):lower()
        local okW, p = pcall(peripheral.wrap, name)
        if okW and p then
            local match = false
            for _, pat in ipairs(patterns) do
                if ty:find(pat, 1, true) or nm:find(pat, 1, true) or type(p[pat]) == "function" then
                    match = true
                    break
                end
            end
            if match then
                out[#out + 1] = { name = name, pType = ty, obj = p }
            end
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

local function findMonitor()
    if not peripheral or not peripheral.getNames then return nil, nil end
    for _, name in ipairs(peripheral.getNames()) do
        local okT, ty = pcall(peripheral.getType, name)
        if okT and ty == "monitor" then
            local okW, m = pcall(peripheral.wrap, name)
            if okW and m and m.isColor and m.isColor() then
                return name, m
            end
        end
    end
    return nil, nil
end

local function getStockMap(invName)
    local counts = {}
    if not invName or invName == "" then return counts end
    local okW, inv = pcall(peripheral.wrap, invName)
    if not okW or not inv then return counts end
    if type(inv.stock) == "function" then
        local okS, sList = pcall(inv.stock)
        if not okS or type(sList) ~= "table" then
            okS, sList = pcall(inv.stock, false)
        end
        if okS and type(sList) == "table" then
            for _, stack in pairs(sList) do
                if type(stack) == "table" and stack.name then
                    counts[stack.name] = (counts[stack.name] or 0) + (tonumber(stack.count) or 0)
                end
            end
            return counts
        end
    end
    if type(inv.list) ~= "function" then return counts end
    local okL, list = pcall(inv.list)
    if not okL or type(list) ~= "table" then return counts end
    for _, stack in pairs(list) do
        if type(stack) == "table" and stack.name then
            counts[stack.name] = (counts[stack.name] or 0) + (tonumber(stack.count) or 0)
        end
    end
    return counts
end

local function mergeStockSources(sources)
    local counts = {}
    local seen = {}
    for _, srcName in ipairs(sources) do
        if type(srcName) == "string" and srcName ~= "" and not seen[srcName] then
            seen[srcName] = true
            local sub = getStockMap(srcName)
            for itemId, cnt in pairs(sub) do
                counts[itemId] = math.max(counts[itemId] or 0, tonumber(cnt) or 0)
            end
        end
    end
    return counts
end

local function packWithPackager(packagerName, addr)
    if not packagerName or packagerName == "" then return false, 0 end
    local okP, pk = pcall(peripheral.wrap, packagerName)
    if not okP or not pk or type(pk.makePackage) ~= "function" then return false, 0 end
    if type(pk.setAddress) == "function" and addr and addr ~= "" then
        pcall(pk.setAddress, tostring(addr):sub(1, 32))
    end
    local packs = 0
    for _ = 1, 8 do
        local okM, resM = pcall(pk.makePackage)
        if not okM or resM == false then break end
        packs = packs + 1
        if type(pk.list) == "function" then
            local okL, rem = pcall(pk.list)
            if okL and type(rem) == "table" and next(rem) ~= nil then
                sleep(0.25)
            else
                break
            end
        else
            break
        end
    end
    return packs > 0, packs
end

local function pushFromStock(stockName, outName, itemId, needQty)
    if not stockName or stockName == "" or not outName or outName == "" then
        return false, "Stock/Output not set"
    end
    if stockName == outName then
        return false, "Stock and Output must differ"
    end
    local okS, src = pcall(peripheral.wrap, stockName)
    if not okS or not src or type(src.list) ~= "function" or type(src.pushItems) ~= "function" then
        return false, "Stock vault offline"
    end
    local okL, list = pcall(src.list)
    if not okL or type(list) ~= "table" then
        return false, "Cannot read stock"
    end
    local avail = 0
    for _, stack in pairs(list) do
        if stack and stack.name == itemId then avail = avail + (stack.count or 0) end
    end
    if avail < needQty then
        return false, "Only " .. avail .. " in stock"
    end

    local moved = 0
    for slot, stack in pairs(list) do
        if stack and stack.name == itemId and moved < needQty then
            local want = math.min(stack.count or 0, needQty - moved)
            local okP, did = pcall(src.pushItems, outName, slot, want)
            if okP and type(did) == "number" then
                moved = moved + did
            end
        end
    end
    if moved < needQty then
        return false, "Output full (moved " .. moved .. "/" .. needQty .. ")"
    end
    return true, "Pushed " .. moved .. "x"
end

local function pulseRedstone(side, secs, pulses)
    if not rs or not rs.setOutput or not side or side == "" or side == "none" then
        return false, "Redstone side not set"
    end
    local dur = math.max(0.15, math.min(3.0, tonumber(secs) or 0.4))
    local cnt = math.max(1, math.min(16, math.floor(tonumber(pulses) or 1)))
    for i = 1, cnt do
        rs.setOutput(side, true)
        sleep(dur)
        rs.setOutput(side, false)
        if i < cnt then sleep(0.15) end
    end
    return true, "Pulsed " .. side .. " x" .. cnt
end

-- Dispatches an order via an attached Create 6 Stock Ticker, Redstone Requester, or Packager/Repackager
local function triggerCreateStockKeeper(periphName, packagerName, stockInv, outputInv, address, itemId, qty, rsSide, pulseSec)
    local didSomething = false
    local notes = {}
    local addr = tostring(address or "CaveShop"):sub(1, 32)

    if periphName and periphName ~= "" then
        local okW, sk = pcall(peripheral.wrap, periphName)
        if okW and sk then
            -- 1) Create 6 Stock Ticker (request / requestFiltered)
            if type(sk.request) == "function" and type(sk.setRequest) ~= "function" then
                local ok1, res1 = pcall(sk.request, addr, { name = itemId, count = qty })
                if ok1 and res1 ~= false and (type(res1) ~= "number" or res1 > 0) then
                    didSomething = true
                    notes[#notes + 1] = "StockTicker @" .. addr
                end
            end
            if not didSomething and type(sk.requestFiltered) == "function" then
                local ok1, res1 = pcall(sk.requestFiltered, addr, { name = itemId, count = qty })
                if not ok1 or res1 == 0 or res1 == false then
                    local ok2, res2 = pcall(sk.requestFiltered, addr, { { name = itemId, count = qty } })
                    if ok2 and res2 ~= false and (type(res2) ~= "number" or res2 > 0) then
                        didSomething = true
                        notes[#notes + 1] = "StockTicker @" .. addr
                    end
                else
                    didSomething = true
                    notes[#notes + 1] = "StockTicker @" .. addr
                end
            end
            -- 2) Create 6 Redstone Requester (setAddress + setRequest + request)
            if not didSomething and type(sk.setRequest) == "function" and type(sk.request) == "function" then
                if type(sk.setAddress) == "function" then pcall(sk.setAddress, addr) end
                local okR1 = pcall(sk.setRequest, { { name = itemId, count = qty } })
                if not okR1 then pcall(sk.setRequest, { name = itemId, count = qty }) end
                local okReq = pcall(sk.request)
                if okReq then
                    didSomething = true
                    notes[#notes + 1] = "Requester @" .. addr
                end
            end
        end
    end

    if packagerName and packagerName ~= "" then
        local okP, pk = pcall(peripheral.wrap, packagerName)
        if okP and pk then
            if not didSomething and stockInv and stockInv ~= "" and stockInv ~= packagerName then
                local pOk, pMsg = pushFromStock(stockInv, packagerName, itemId, qty)
                if not pOk and outputInv and outputInv ~= "" and outputInv ~= stockInv then
                    pOk, pMsg = pushFromStock(stockInv, outputInv, itemId, qty)
                end
                if not pOk then
                    -- Check if Packager already sits directly on stockInv holding this item
                    local pm = getStockMap(packagerName)
                    if (pm[itemId] or 0) < qty then
                        return false, pMsg
                    end
                end
            elseif not didSomething and (not stockInv or stockInv == "") then
                local pm = getStockMap(packagerName)
                if (pm[itemId] or 0) < qty then
                    return false, "Packager only has " .. tostring(pm[itemId] or 0)
                end
            end
            if type(pk.setAddress) == "function" then pcall(pk.setAddress, addr) end
            if type(pk.makePackage) == "function" then
                pcall(pk.makePackage)
                didSomething = true
                notes[#notes + 1] = "Packed @" .. addr
            elseif rsSide and rsSide ~= "" and rsSide ~= "none" then
                pulseRedstone(rsSide, pulseSec or 0.4, 1)
                didSomething = true
                notes[#notes + 1] = "Packager RS"
            end
        end
    end

    if not didSomething and rsSide and rsSide ~= "" and rsSide ~= "none" then
        local rOk, rMsg = pulseRedstone(rsSide, pulseSec or 0.4, 1)
        if rOk then
            didSomething = true
            notes[#notes + 1] = rMsg
        end
    end

    if not didSomething then
        return false, "No Create Stock Keeper/Packager ready"
    end
    return true, table.concat(notes, " + ")
end

-- Dispatches large-scale / Post Office orders via Create Train Station peripheral + Freight Inventory / Packager + Redstone
local function triggerCreateTrain(cfg, stationName, itemId, qty)
    local freight = (cfg.trainInv and cfg.trainInv ~= "") and cfg.trainInv or cfg.outputInv
    local notes = {}
    local didPack = false
    if cfg.packagerPeriph and cfg.packagerPeriph ~= "" and cfg.stockInv and cfg.stockInv ~= "" and cfg.stockInv ~= cfg.packagerPeriph then
        local pOk, pMsg = pushFromStock(cfg.stockInv, cfg.packagerPeriph, itemId, qty)
        if not pOk and freight and freight ~= "" and freight ~= cfg.stockInv then
            pOk, pMsg = pushFromStock(cfg.stockInv, freight, itemId, qty)
        end
        if not pOk then return false, pMsg end
        local pkOk, pkCnt = packWithPackager(cfg.packagerPeriph, stationName)
        if pkOk then
            didPack = true
            sleep(0.5)
            notes[#notes + 1] = string.format("Packed %dx (%d pkg) -> %s", qty, pkCnt or 1, stationName)
        else
            notes[#notes + 1] = "Loaded " .. qty .. "x -> " .. stationName
        end
    elseif cfg.stockKeeperPeriph and cfg.stockKeeperPeriph ~= "" then
        local skOk, skMsg = triggerCreateStockKeeper(cfg.stockKeeperPeriph, cfg.packagerPeriph, cfg.stockInv, freight, stationName, itemId, qty, cfg.stockRsSide, cfg.pulseSec)
        if not skOk then return false, skMsg end
        didPack = true
        sleep(0.5)
        notes[#notes + 1] = "Pkg @" .. stationName .. " (" .. tostring(skMsg) .. ")"
    elseif freight and freight ~= "" and cfg.stockInv and cfg.stockInv ~= "" then
        local pOk, pMsg = pushFromStock(cfg.stockInv, freight, itemId, qty)
        if not pOk then return false, pMsg end
        if cfg.packagerPeriph and cfg.packagerPeriph ~= "" then
            local pkOk, pkCnt = packWithPackager(cfg.packagerPeriph, stationName)
            if pkOk then
                didPack = true
                sleep(0.5)
                notes[#notes + 1] = string.format("Packed %dx (%d pkg) -> %s", qty, pkCnt or 1, stationName)
            end
        end
        if not didPack then
            notes[#notes + 1] = "Loaded " .. qty .. "x -> " .. stationName
        end
    elseif cfg.packagerPeriph and cfg.packagerPeriph ~= "" then
        local skOk, skMsg = triggerCreateStockKeeper("", cfg.packagerPeriph, cfg.stockInv, freight, stationName, itemId, qty, cfg.stockRsSide, cfg.pulseSec)
        if not skOk then return false, skMsg end
        didPack = true
        sleep(0.5)
        notes[#notes + 1] = skMsg
    end

    if cfg.trainStationPeriph and cfg.trainStationPeriph ~= "" then
        local okW, st = pcall(peripheral.wrap, cfg.trainStationPeriph)
        if okW and st then
            local hasTrain = false
            if type(st.isTrainPresent) == "function" then
                local okP, pres = pcall(st.isTrainPresent)
                hasTrain = (okP and pres == true)
            end
            if type(st.getTrainName) == "function" and hasTrain then
                local okN, tName = pcall(st.getTrainName)
                if okN and tName and tName ~= "" then
                    notes[#notes + 1] = "Train: " .. tostring(tName):sub(1, 14)
                end
            end
            -- If a station has a schedule saved in Lua or supports redstone departure, trigger pulse
            if type(st.setSchedule) == "function" and type(st.getSchedule) == "function" and hasTrain then
                local okS, curSched = pcall(st.getSchedule)
                if okS and type(curSched) == "table" and stationName ~= "" then
                    pcall(st.setSchedule, curSched)
                end
            end
        end
    end

    if cfg.trainRsSide and cfg.trainRsSide ~= "" and cfg.trainRsSide ~= "none" then
        pulseRedstone(cfg.trainRsSide, cfg.pulseSec or 0.4, 1)
        notes[#notes + 1] = "Signal:" .. cfg.trainRsSide
    end

    if #notes == 0 then
        return false, "Set Train Freight Chest, Packager, or Redstone"
    end
    return true, table.concat(notes, " | ")
end

-- Dispatches condensed Create Packages or loose items via PneumaticCraft Drone Interface + Pickup Chest
local function triggerPncDrone(cfg, coords, itemId, qty, buyerName)
    local pickupInv = (cfg.dronePickupInv and cfg.dronePickupInv ~= "") and cfg.dronePickupInv or cfg.outputInv
    local notes = {}
    local packedOrder = false
    local pkgAddr = tostring(buyerName or "Drone"):sub(1, 32)

    if cfg.packagerPeriph and cfg.packagerPeriph ~= "" and cfg.stockInv and cfg.stockInv ~= "" and cfg.stockInv ~= cfg.packagerPeriph then
        local pOk, pMsg = pushFromStock(cfg.stockInv, cfg.packagerPeriph, itemId, qty)
        if not pOk and pickupInv and pickupInv ~= "" and pickupInv ~= cfg.stockInv then
            pOk, pMsg = pushFromStock(cfg.stockInv, pickupInv, itemId, qty)
        end
        if not pOk then return false, pMsg end
        local pkOk, pkCnt = packWithPackager(cfg.packagerPeriph, pkgAddr)
        if pkOk then
            packedOrder = true
            sleep(0.5)
            notes[#notes + 1] = string.format("Packed %dx (%d pkg)", qty, pkCnt or 1)
        else
            notes[#notes + 1] = "Bay loaded " .. qty .. "x"
        end
    elseif cfg.stockKeeperPeriph and cfg.stockKeeperPeriph ~= "" and (not pickupInv or pickupInv == "" or not cfg.stockInv or cfg.stockInv == "") then
        local skOk, skMsg = triggerCreateStockKeeper(cfg.stockKeeperPeriph, cfg.packagerPeriph, cfg.stockInv, pickupInv, pkgAddr, itemId, qty, cfg.stockRsSide, cfg.pulseSec)
        if not skOk then return false, skMsg end
        packedOrder = true
        sleep(0.5)
        notes[#notes + 1] = "Pkg Drone (" .. tostring(skMsg) .. ")"
    elseif pickupInv and pickupInv ~= "" and cfg.stockInv and cfg.stockInv ~= "" then
        local pOk, pMsg = pushFromStock(cfg.stockInv, pickupInv, itemId, qty)
        if not pOk then return false, pMsg end
        if cfg.packagerPeriph and cfg.packagerPeriph ~= "" then
            local pkOk, pkCnt = packWithPackager(cfg.packagerPeriph, pkgAddr)
            if pkOk then
                packedOrder = true
                sleep(0.5)
                notes[#notes + 1] = string.format("Packed %dx (%d pkg)", qty, pkCnt or 1)
            end
        end
        if not packedOrder then
            notes[#notes + 1] = "Bay loaded " .. qty .. "x"
        end
    end

    local tx = coords and tonumber(coords.x) or tonumber(cfg.droneDefaultX)
    local ty = coords and tonumber(coords.y) or tonumber(cfg.droneDefaultY)
    local tz = coords and tonumber(coords.z) or tonumber(cfg.droneDefaultZ)
    local hasCoords = (tx ~= nil and ty ~= nil and tz ~= nil)

    local droneSent = false
    if cfg.dronePeriph and cfg.dronePeriph ~= "" then
        local okW, di = pcall(peripheral.wrap, cfg.dronePeriph)
        if okW and di then
            local conn = true
            if type(di.isConnectedToDrone) == "function" then
                local okC, resC = pcall(di.isConnectedToDrone)
                conn = (okC and resC == true)
            end
            if conn and hasCoords then
                if type(di.clearArea) == "function" then pcall(di.clearArea) end
                if type(di.addArea) == "function" then
                    local aOk = pcall(di.addArea, tx, ty, tz, tx, ty, tz, "fill")
                    if not aOk then pcall(di.addArea, tx, ty, tz) end
                end
                if type(di.clearWhitelistItems) == "function" then pcall(di.clearWhitelistItems) end
                if not packedOrder and type(di.addWhitelistItemFilter) == "function" then
                    local wOk = pcall(di.addWhitelistItemFilter, itemId, false, false, false)
                    if not wOk then pcall(di.addWhitelistItemFilter, itemId) end
                end
                if type(di.setAction) == "function" then
                    local acOk = pcall(di.setAction, "pneumaticcraft:inventory_export")
                    if not acOk then
                        acOk = pcall(di.setAction, "inventory_export")
                        if not acOk then pcall(di.setAction, "pneumaticcraft:drop_item") end
                    end
                end
                if type(di.go) == "function" then
                    pcall(di.go)
                    droneSent = true
                    notes[#notes + 1] = string.format("Drone->%d,%d,%d", math.floor(tx), math.floor(ty), math.floor(tz))
                end
            elseif not hasCoords and conn then
                notes[#notes + 1] = "Waiting for GPS coords"
            end
        end
    end

    if cfg.droneRsSide and cfg.droneRsSide ~= "" and cfg.droneRsSide ~= "none" then
        pulseRedstone(cfg.droneRsSide, cfg.pulseSec or 0.4, 1)
        droneSent = true
        if hasCoords then
            notes[#notes + 1] = string.format("Launch(%d,%d,%d)", math.floor(tx), math.floor(ty), math.floor(tz))
        else
            notes[#notes + 1] = "Drone Launch RS"
        end
    end

    if #notes == 0 then
        return false, "Set Drone Pickup Chest / Drone Interface / Launch RS"
    end
    if not droneSent and not hasCoords then
        return false, "Enable GPS on phone or set Drop X/Y/Z"
    end
    return true, table.concat(notes, " | ") .. " -> " .. tostring(buyerName or "")
end

local function writePad(target, y, text, fg, bg)
    local w = target.getSize()
    target.setCursorPos(1, y)
    target.setTextColor(fg)
    target.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    target.write(s)
end

local function askLine(prompt, defaultVal, masked)
    term.setBackgroundColor(colors.black)
    term.clear()
    writePad(term, 1, " CaveCorp Shop & Logistics Setup", colors.black, colors.yellow)
    term.setCursorPos(2, 4)
    term.setTextColor(colors.white)
    print(prompt)
    if not masked and defaultVal and defaultVal ~= "" then
        term.setCursorPos(2, 6)
        term.setTextColor(colors.lightGray)
        print("Current: " .. tostring(defaultVal))
    end
    term.setCursorPos(2, 8)
    term.setTextColor(colors.lime)
    write("> ")
    term.setTextColor(colors.white)
    local v = masked and read("*") or read()
    if v == "" and defaultVal then return defaultVal end
    return v
end

local function pickFromList(title, options)
    local idx = 1
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(colors.black)
        term.clear()
        writePad(term, 1, " " .. title, colors.black, colors.yellow)
        for i = 1, math.min(#options, h - 4) do
            local sel = (i == idx)
            writePad(term, 2 + i, (sel and " > " or "   ") .. options[i].label,
                sel and colors.black or colors.white,
                sel and colors.lime or colors.black)
        end
        writePad(term, h, " Up/Dn + Enter  [Q]Skip", colors.white, colors.gray)
        local ev, a = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then idx = idx > 1 and idx - 1 or #options
            elseif ch == "s" then idx = idx < #options and idx + 1 or 1
            elseif ch == "q" then return nil end
        elseif ev == "key" then
            if a == keys.up then idx = idx > 1 and idx - 1 or #options
            elseif a == keys.down then idx = idx < #options and idx + 1 or 1
            elseif a == keys.enter then return options[idx].value
            elseif a == keys.escape then return nil end
        end
    end
end

local function showWiringGuide()
    local page = 1
    local total = 7
    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(colors.black)
        term.clear()
        writePad(term, 1, " Shop & Logistics Guide (" .. page .. "/" .. total .. ")", colors.black, colors.yellow)

        local lines = {}
        if page == 1 then
            writePad(term, 2, " STEP 1: Core Build & Verified Shopkeep", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Blocks to Place (Main Shop):" },
                { fg = colors.white,  txt = "  * Computer + Ender Modem (top or back)" },
                { fg = colors.white,  txt = "  * Optional: Color Monitor (price board)" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.cyan,   txt = " [Pocket Phone] <~~(Ender)~~> [Cave Hub PC]" },
                { fg = colors.cyan,   txt = "   (Shopkeep)                      ^" },
                { fg = colors.cyan,   txt = "                                   |" },
                { fg = colors.cyan,   txt = " [Shop PC + Ender Modem] ~~~~~~~~~~+" },
                { fg = colors.cyan,   txt = "   (Role 7 -> Main Shop)" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.orange, txt = " REQUIRED: Owner opens Admin > Shopkeeps [K]" },
                { fg = colors.orange, txt = " and verifies your username before opening." },
                { fg = colors.lime,   txt = " Then enter same User + Pass in [S] Setup." },
            }
        elseif page == 2 then
            writePad(term, 2, " STEP 2: Chest / Create Vault & Output", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Option A - Touching PC (No Cable Needed):" },
                { fg = colors.cyan,   txt = "  [STOCK Chest/Vault][Shop PC][OUTPUT Depot]" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.yellow, txt = " Option B - Wired Modems (Remote Vaults):" },
                { fg = colors.cyan,   txt = "  [STOCK Vault]-[Modem]*==Cable==*[Modem]-[PC]" },
                { fg = colors.cyan,   txt = "                           |" },
                { fg = colors.cyan,   txt = "  [OUTPUT Chest/Depot]-[M]*" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.white,  txt = " 1. Wired Modem on PC, Stock, AND Output." },
                { fg = colors.white,  txt = " 2. Connect all 3 with Networking Cable." },
                { fg = colors.orange, txt = " 3. RIGHT-CLICK each modem -> ring turns RED!" },
                { fg = colors.lime,   txt = " 4. Stock & Output MUST be 2 separate blocks!" },
            }
        elseif page == 3 then
            writePad(term, 2, " STEP 3: Create Belts, Funnels & Redstone", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Side View (Redstone / Funnel Build):" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.cyan,   txt = "  [Vault] -> [Brass Funnel]==[Belt/Depot]=>You" },
                { fg = colors.cyan,   txt = "                  ^" },
                { fg = colors.cyan,   txt = "                  | (Redstone Dust / Link)" },
                { fg = colors.cyan,   txt = "             [Shop PC Face]" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.white,  txt = " * Pick 'Redstone' or 'BOTH' in [S] Setup." },
                { fg = colors.white,  txt = " * Select PC face touching Dust/Link/Dropper." },
                { fg = colors.white,  txt = " * Fires 1 timed pulse per bundle bought." },
                { fg = colors.lime,   txt = " * Tip: Press [Enter] on item to override." },
            }
        elseif page == 4 then
            writePad(term, 2, " STEP 4: Create 6 Packagers & Stock Keepers", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Opt A (Network): Vault+Packager+StockLink" },
                { fg = colors.cyan,   txt = "  [Ticker/Requester]*==(Cable)==*[Shop PC]" },
                { fg = colors.yellow, txt = " Opt B (Direct Packager + Buffer Chest):" },
                { fg = colors.cyan,   txt = "  [Vault]*==(Cable)==*[PC]*==*[Packager]>" },
                { fg = colors.cyan,   txt = "     (Pushes exact qty -> @Addr -> Packs!)" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.white,  txt = " * Works w/ Stock Ticker, Redstone Requester," },
                { fg = colors.white,  txt = "   Packager & Repackager (pick in [L] menu)." },
                { fg = colors.white,  txt = " * Opt C: 2nd PC at Vault -> Role 7 -> Stock" },
                { fg = colors.white,  txt = "   Keeper Node (needs #CODE + Relay Key)." },
                { fg = colors.lime,   txt = " * Auto-sets @Buyer or @Station package tag!" },
            }
        elseif page == 5 then
            writePad(term, 2, " STEP 5: Packaged Trains & Post Offices", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Condensed Train Freight (1 Pkg = 9 Stacks):" },
                { fg = colors.cyan,   txt = " [Vault]*=(Cable)=*[Buffer+Packager]->[Postbox]" },
                { fg = colors.cyan,   txt = "                                      |" },
                { fg = colors.cyan,   txt = " [Train Station]*=(Cable)=*[PC]   [Port. Int]" },
                { fg = colors.cyan,   txt = "    + Redstone launch             [Train Car]" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.white,  txt = " 1. Put Packager on a Buffer Barrel/Postbox;" },
                { fg = colors.white,  txt = "    pick it in [L] -> Packager (condenses!)" },
                { fg = colors.white,  txt = " 2. Wire Postbox + Train Station to Shop PC." },
                { fg = colors.white,  txt = " 3. Add Station Name in [L] -> Buyers [BUY]." },
                { fg = colors.lime,   txt = " 9 stacks fit in 1 Cardboard Package slot!" },
            }
        elseif page == 6 then
            writePad(term, 2, " STEP 6: Packaged PNC Drones (GPS)", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Condensed Drone Delivery (1 Pkg/Trip!):" },
                { fg = colors.cyan,   txt = " [Vault]*=(Cable)=*[Buffer+Packager]=>[Chute]" },
                { fg = colors.cyan,   txt = "                                        v" },
                { fg = colors.cyan,   txt = " [Compressor]->[Charger]  [Pickup Chest]+[DI]*" },
                { fg = colors.cyan,   txt = "                                         |" },
                { fg = colors.cyan,   txt = " [Shop / Drone PC] <=====(Cable)=========+" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.white,  txt = " 1. Packager drops 9-stack Package into Chest" },
                { fg = colors.white,  txt = "    so Drone hauls huge orders in 1 trip!" },
                { fg = colors.white,  txt = " 2. Wire Drone Interface + Chest -> [L] menu." },
                { fg = colors.lime,   txt = " 3. Build 4+ GPS Hosts -> Drone flies X,Y,Z!" },
            }
        else
            writePad(term, 2, " STEP 7: Exact Setup & Launch Order", colors.lime, colors.gray)
            lines = {
                { fg = colors.orange, txt = " 1. Owner verifies you: Phone > Admin > [K]" },
                { fg = colors.white,  txt = " 2. [S] Setup: Shop Name, User + Password" },
                { fg = colors.white,  txt = " 3. [S] Pick STOCK Inv -> OUTPUT Inv (diff!)" },
                { fg = colors.white,  txt = " 4. [L] Logistics: Save Relay Key, Stations," },
                { fg = colors.white,  txt = "        Stock Keeper & PNC Drone Bay." },
                { fg = colors.white,  txt = " 5. [A] Scan: Auto-imports stocked items." },
                { fg = colors.white,  txt = " 6. [Enter] item: Set C$ price & bundle qty." },
                { fg = colors.white,  txt = " 7. [T] Test: Dispenses 1 bundle locally." },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.yellow, txt = " Buying from Pocket Computer:" },
                { fg = colors.lime,   txt = "  CaveOS > Shops > Pick Shop > [BUY]!" },
            }
        end

        for i = 1, math.min(#lines, h - 5) do
            local ln = lines[i]
            writePad(term, 3 + i, ln.txt, ln.fg, colors.black)
        end
        writePad(term, h - 1, " [1]Core [2]Ch [3]RS [4]SK [5]Train [6]Drone [7]Go", colors.lightGray, colors.black)
        writePad(term, h, " [<]Prev   [Space/Enter]Next   [Q]Close", colors.black, colors.lime)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" or ch == "h" then return
            elseif ch == " " or ch == "d" or ch == "." or ch == ">" then
                if page < total then page = page + 1 else return end
            elseif ch == "a" or ch == "," or ch == "<" then
                page = page > 1 and (page - 1) or total
            elseif tonumber(ch) and tonumber(ch) >= 1 and tonumber(ch) <= total then
                page = tonumber(ch)
            end
        elseif ev == "key" then
            if a == keys.escape then return
            elseif a == keys.right or a == keys.down or a == keys.enter or a == keys.pageDown then
                if page < total then page = page + 1 else return end
            elseif a == keys.left or a == keys.up or a == keys.pageUp then
                page = page > 1 and (page - 1) or total
            end
        elseif ev == "mouse_click" then
            if c == h - 1 then
                local slot = math.ceil(b / math.max(1, math.floor(w / total)))
                if slot >= 1 and slot <= total then page = slot end
            elseif c == h then
                if b <= 10 then page = page > 1 and (page - 1) or total
                elseif b >= w - 9 then return
                else if page < total then page = page + 1 else return end end
            end
        end
    end
end

local function configureLogistics(cfg)
    if type(cfg.relaySecret) ~= "string" or #cfg.relaySecret < 6 then
        cfg.relaySecret = genSecret(8)
    end
    while true do
        local stList = type(cfg.stations) == "table" and cfg.stations or {}
        local choice = pickFromList("Shop Logistics (Relay Key: " .. tostring(cfg.relaySecret) .. ")", {
            { label = "1. Create Stock Keeper / Packager (" .. (cfg.stockKeeperPeriph ~= "" and cfg.stockKeeperPeriph or "none") .. ")", value = "sk" },
            { label = "2. Add Create Train Station / Post Office (" .. tostring(#stList) .. " saved)", value = "train_add" },
            { label = "3. Clear/Config Train Station Peripheral (" .. (cfg.trainStationPeriph ~= "" and cfg.trainStationPeriph or "none") .. ")", value = "train_hw" },
            { label = "4. PneumaticCraft Drone Bay (" .. (cfg.droneEnabled and "ON" or "OFF") .. ")", value = "drone" },
            { label = "5. Rotate Wireless Relay Key (" .. tostring(cfg.relaySecret) .. ")", value = "rekey" },
            { label = "6. Done", value = "done" },
        })
        if not choice or choice == "done" then break end
        if choice == "rekey" then
            cfg.relaySecret = genSecret(8)
        end

        if choice == "sk" then
            local cands = findPeripheralsByHint({ "stock_ticker", "stockticker", "stock_keeper", "redstone_requester", "requester", "packager", "repackager", "requestFiltered", "request", "setRequest", "makePackage", "setAddress", "stock" })
            local opts = { { label = "(None / Wireless Stock Keeper Only)", value = "" } }
            for _, x in ipairs(cands) do opts[#opts + 1] = { label = x.name .. " (" .. x.pType .. ")", value = x.name } end
            cfg.stockKeeperPeriph = pickFromList("Pick Stock Ticker / Redstone Requester", opts) or ""
            cfg.packagerPeriph = pickFromList("Pick Create Packager / Repackager", opts) or ""
            local rsOpts = { { label = "(No Redstone)", value = "none" } }
            for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
            cfg.stockRsSide = pickFromList("Packager / Requester Redstone Side", rsOpts) or "none"
            cfg.stockKeeperEnabled = true
        elseif choice == "train_add" then
            local nm = askLine("Post Office / Train Station Name (e.g. North Post Office):", "")
            if nm and nm ~= "" then
                cfg.stations = cfg.stations or {}
                cfg.stations[#cfg.stations + 1] = nm:sub(1, 24)
            end
        elseif choice == "train_hw" then
            local invs = listInventories()
            local invOpts = { { label = "(Use Shop Output)", value = "" } }
            for _, iv in ipairs(invs) do invOpts[#invOpts + 1] = { label = iv.name .. " (" .. iv.pType .. ")", value = iv.name } end
            cfg.trainInv = pickFromList("Train Freight / Postbox Inventory", invOpts) or ""
            local stCands = findPeripheralsByHint({ "station", "getTrainName", "setSchedule", "isTrainPresent" })
            local stOpts = { { label = "(None / Redstone only)", value = "" } }
            for _, x in ipairs(stCands) do stOpts[#stOpts + 1] = { label = x.name .. " (" .. x.pType .. ")", value = x.name } end
            cfg.trainStationPeriph = pickFromList("Create Train Station Peripheral", stOpts) or ""
            local rsOpts = { { label = "(No Redstone)", value = "none" } }
            for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
            cfg.trainRsSide = pickFromList("Train Dispatch Redstone Side", rsOpts) or "none"
            if cfg.trainInv ~= "" or cfg.trainStationPeriph ~= "" or cfg.trainRsSide ~= "none" then
                cfg.trainEnabled = true
            end
        elseif choice == "drone" then
            local dCands = findPeripheralsByHint({ "drone", "isConnectedToDrone", "addArea" })
            local dOpts = { { label = "(Redstone / Logistics Drone Only)", value = "" } }
            for _, x in ipairs(dCands) do dOpts[#dOpts + 1] = { label = x.name .. " (" .. x.pType .. ")", value = x.name } end
            cfg.dronePeriph = pickFromList("PneumaticCraft Drone Interface", dOpts) or ""
            local invs = listInventories()
            local invOpts = { { label = "(Use Shop Output)", value = "" } }
            for _, iv in ipairs(invs) do invOpts[#invOpts + 1] = { label = iv.name .. " (" .. iv.pType .. ")", value = iv.name } end
            cfg.dronePickupInv = pickFromList("Drone Export / Pickup Chest", invOpts) or ""
            local rsOpts = { { label = "(No Redstone)", value = "none" } }
            for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
            cfg.droneRsSide = pickFromList("Drone Launch Redstone Side", rsOpts) or "none"
            cfg.droneEnabled = true
        end
    end
    Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
end

local function runWizard(cfg)
    if not cfg.configured then
        local firstPick = pickFromList("CaveCorp Shop & Logistics", {
            { label = "Start Guided Setup", value = "setup" },
            { label = "Read Wiring Guide First (Create/Drones)", value = "guide" },
        })
        if firstPick == "guide" then
            showWiringGuide()
        end
    end

    local kindPick = pickFromList("Select Computer Role (Role 7)", {
        { label = "Main Shop Storefront (Catalog + Fulfillment)", value = "main" },
        { label = "Wireless Create Stock Keeper (Warehouse PC)", value = "stock_keeper" },
        { label = "Wireless Create Train Post Office / Station", value = "train_station" },
        { label = "Wireless PneumaticCraft Drone Bay", value = "drone_bay" },
    })
    cfg.nodeKind = kindPick or cfg.nodeKind or "main"

    if cfg.nodeKind ~= "main" then
        cfg.targetCode = askLine("4-digit #CODE of your Main Shop:", cfg.targetCode or cfg.code or "")
        cfg.relaySecret = askLine("Main Shop Relay Key (from Shop [L] menu):", cfg.relaySecret or "")
        cfg.owner = askLine("Verified Shopkeep username:", cfg.owner or "")
        if cfg.nodeKind == "train_station" then
            cfg.stationName = askLine("Station / Post Office display name:", cfg.stationName or "Post Office")
        end
        local invs = listInventories()
        local invOpts = { { label = "(Skip)", value = "" } }
        for _, iv in ipairs(invs) do invOpts[#invOpts + 1] = { label = iv.name .. " (" .. iv.pType .. ")", value = iv.name } end
        cfg.stockInv = pickFromList("Stock / Vault Inventory (optional)", invOpts) or cfg.stockInv or ""
        if cfg.nodeKind == "stock_keeper" then
            local cands = findPeripheralsByHint({ "stock_ticker", "stockticker", "stock_keeper", "redstone_requester", "requester", "packager", "repackager", "requestFiltered", "request", "setRequest", "makePackage", "setAddress", "stock" })
            local opts = { { label = "(Vault Push / Redstone)", value = "" } }
            for _, x in ipairs(cands) do opts[#opts + 1] = { label = x.name .. " (" .. x.pType .. ")", value = x.name } end
            cfg.stockKeeperPeriph = pickFromList("Pick Stock Ticker / Redstone Requester", opts) or ""
            cfg.packagerPeriph = pickFromList("Pick Create Packager / Repackager", opts) or ""
            local rsOpts = { { label = "(No Redstone)", value = "none" } }
            for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
            cfg.stockRsSide = pickFromList("Packager / Requester Redstone Side", rsOpts) or "none"
        elseif cfg.nodeKind == "train_station" then
            cfg.trainInv = pickFromList("Train Postbox / Freight Chest", invOpts) or ""
            local stCands = findPeripheralsByHint({ "station", "getTrainName", "setSchedule", "isTrainPresent" })
            local stOpts = { { label = "(None / Redstone only)", value = "" } }
            for _, x in ipairs(stCands) do stOpts[#stOpts + 1] = { label = x.name .. " (" .. x.pType .. ")", value = x.name } end
            cfg.trainStationPeriph = pickFromList("Create Train Station Peripheral", stOpts) or ""
            local rsOpts = { { label = "(No Redstone)", value = "none" } }
            for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
            cfg.trainRsSide = pickFromList("Train Dispatch Redstone Side", rsOpts) or "none"
        elseif cfg.nodeKind == "drone_bay" then
            cfg.dronePickupInv = pickFromList("Drone Pickup / Export Chest", invOpts) or ""
            local dCands = findPeripheralsByHint({ "drone", "isConnectedToDrone", "addArea" })
            local dOpts = { { label = "(Redstone / Logistics Drone)", value = "" } }
            for _, x in ipairs(dCands) do dOpts[#dOpts + 1] = { label = x.name .. " (" .. x.pType .. ")", value = x.name } end
            cfg.dronePeriph = pickFromList("PneumaticCraft Drone Interface", dOpts) or ""
            local rsOpts = { { label = "(No Redstone)", value = "none" } }
            for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
            cfg.droneRsSide = pickFromList("Drone Launch Redstone Side", rsOpts) or "none"
        end
        cfg.configured = true
        Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
        return
    end

    local invs = listInventories()
    cfg.name = askLine("Store display name:", cfg.name or "CaveCorp Shop")
    if cfg.name == "" then cfg.name = "CaveCorp Shop" end
    cfg.owner = askLine("Verified Shopkeep username (receives C$):", cfg.owner or "")
    if cfg.owner ~= "" then
        local pwPrompt = (type(cfg.ownerAuthToken) == "string" and #cfg.ownerAuthToken >= 16)
            and "Shopkeep account password (blank=keep current):"
            or "Shopkeep account password (verifies Hub access):"
        local pw = askLine(pwPrompt, "", true)
        if pw and pw ~= "" then
            cfg.ownerAuthToken = Auth.deriveClientToken(cfg.owner, pw)
        end
    end
    if type(cfg.relaySecret) ~= "string" or #cfg.relaySecret < 6 then
        cfg.relaySecret = genSecret(8)
    end

    local modes = {
        { label = "Chest/Vault -> Output (Depot/Funnel)", value = "chest" },
        { label = "Redstone Pulse (Create Belt/Deployer)", value = "redstone" },
        { label = "BOTH (Push Item + Fire Redstone)", value = "both" },
        { label = "Create Stock Keeper / Packager", value = "stock_keeper" },
        { label = "Multi-Channel (Chest + Trains + Drones)", value = "multi" },
    }
    cfg.deliveryMode = pickFromList("Default Delivery Mode", modes) or cfg.deliveryMode or "chest"

    if cfg.deliveryMode == "chest" or cfg.deliveryMode == "both" or cfg.deliveryMode == "multi" or cfg.deliveryMode == "stock_keeper" then
        if #invs == 0 and cfg.deliveryMode ~= "multi" then
            term.clear()
            writePad(term, 1, " No Inventories Found!", colors.white, colors.red)
            term.setCursorPos(2, 4); term.setTextColor(colors.white)
            print("Attach chests, Create Vaults, Stock")
            term.setCursorPos(2, 5); print("Tickers, or wireless Stock Keepers.")
            term.setCursorPos(2, 8); term.setTextColor(colors.lime); print("[H] Open Step-by-Step Wiring Guide")
            term.setCursorPos(2, 9); term.setTextColor(colors.yellow); print("[Any other key] Continue")
            while true do
                local ev, k = os.pullEvent()
                if ev == "char" then
                    if tostring(k):lower() == "h" then showWiringGuide() end
                    break
                elseif ev == "key" or ev == "mouse_click" then
                    break
                end
            end
        elseif #invs > 0 then
            local opts = {}
            for _, iv in ipairs(invs) do
                opts[#opts + 1] = { label = iv.name .. " (" .. iv.pType .. ")", value = iv.name }
            end
            cfg.stockInv = pickFromList("Pick STOCK Vault / Stock Ticker", opts) or cfg.stockInv
            if cfg.deliveryMode ~= "stock_keeper" then
                cfg.outputInv = pickFromList("Pick OUTPUT Chest / Create Depot", opts) or cfg.outputInv
            end
        end
    end

    if cfg.deliveryMode == "redstone" or cfg.deliveryMode == "both" then
        local rsOpts = {}
        for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
        cfg.redstoneSide = pickFromList("Redstone Pulse Side", rsOpts) or cfg.redstoneSide or "front"
        local dur = tonumber(askLine("Redstone pulse seconds (0.2 - 3.0):", tostring(cfg.pulseSec or 0.4)))
        cfg.pulseSec = dur and math.max(0.15, math.min(3.0, dur)) or 0.4
    end

    if cfg.deliveryMode == "stock_keeper" or cfg.deliveryMode == "multi" then
        configureLogistics(cfg)
    end

    if not cfg.code or #cfg.code ~= 4 then
        cfg.code = string.format("%04d", math.random(1000, 9999))
    end
    cfg.configured = true
    Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
end

local function drawMonitor(mon, cfg, stockMap, status, verified)
    if not mon then return end
    pcall(mon.setTextScale, 1.0)
    local w, h = mon.getSize()
    mon.setBackgroundColor(colors.black)
    mon.clear()
    local vTag = (verified == false) and " [UNVERIFIED]" or (" [#" .. tostring(cfg.code or "----") .. "]")
    writePad(mon, 1, " " .. cfg.name .. vTag, colors.black, (verified == false) and colors.red or colors.yellow)
    writePad(mon, 2, " Phone: Shops > #" .. tostring(cfg.code or "----") .. " > [BUY]", colors.lime, colors.black)
    writePad(mon, 3, " " .. string.rep("-", math.max(4, w - 2)), colors.gray, colors.black)

    local items = cfg.items or {}
    if #items == 0 then
        writePad(mon, 5, " Stocking shelves soon!", colors.lightGray, colors.black)
    else
        local maxR = math.max(1, h - 5)
        for i = 1, math.min(#items, maxR) do
            local it = items[i]
            local st = (cfg.deliveryMode == "redstone") and 999 or (stockMap[it.id] or 0)
            local stTxt = (cfg.deliveryMode == "redstone") and "READY" or (st >= it.qty and (tostring(st) .. "x") or "OUT  ")
            local line = string.format(" %-16s %2dx  C$%-5d %s", it.name:sub(1, 16), it.qty, it.price, stTxt)
            local fg = (cfg.deliveryMode == "redstone" or st >= it.qty) and colors.white or colors.red
            writePad(mon, 3 + i, line, fg, colors.black)
        end
    end
    if status and status ~= "" then
        writePad(mon, h - 1, " * " .. status, colors.yellow, colors.black)
    end
    writePad(mon, h, " Instant Buy on Phone | Own: " .. tostring(cfg.owner or "?"), colors.black, colors.lime)
end

-- Wireless Relay Node Loop (Stock Keeper / Create Train Station / PneumaticCraft Drone Bay)
local function runRelayNode(cfg)
    local okModem = Transport.openWireless()
    local myID = os.getComputerID and os.getComputerID() or 0
    local shopID = nil
    local status = "Ready (" .. tostring(cfg.nodeKind) .. ")"
    local handledCount = 0
    local logs = {}

    local function pushLog(msg)
        logs[#logs + 1] = tostring(msg)
        if #logs > 7 then table.remove(logs, 1) end
    end

    local function sendHello()
        if not okModem then return end
        local sm = mergeStockSources({ cfg.stockInv, cfg.stockKeeperPeriph, cfg.packagerPeriph })
        pcall(Transport.broadcast, {
            type = "node_hello",
            nodeID = myID,
            nodeKind = cfg.nodeKind,
            targetCode = tostring(cfg.targetCode or ""),
            relaySecret = tostring(cfg.relaySecret or ""),
            owner = tostring(cfg.owner or ""),
            stationName = tostring(cfg.stationName or ""),
            stock = sm,
        }, LOGISTICS_PROTO)
    end

    local function drawNode()
        local w, h = term.getSize()
        term.setBackgroundColor(colors.black)
        term.clear()
        local titleMap = {
            stock_keeper = "Create Stock Keeper Node",
            train_station = "Create Train Station: " .. tostring(cfg.stationName or "Post"),
            drone_bay = "PNC:R Drone Delivery Bay",
        }
        writePad(term, 1, " " .. (titleMap[cfg.nodeKind] or "Shop Relay") .. " #" .. myID, colors.black, colors.yellow)
        writePad(term, 2, string.format(" Target Shop:#%s | Own:%s | Handled:%d", tostring(cfg.targetCode or "----"), tostring(cfg.owner or "?"):sub(1, 10), handledCount),
            shopID and colors.lime or colors.orange, colors.gray)
        writePad(term, 3, " " .. status, colors.cyan, colors.black)
        writePad(term, 4, " " .. string.rep("-", math.max(4, w - 2)), colors.gray, colors.black)
        for i = 1, math.min(#logs, math.max(1, h - 6)) do
            writePad(term, 4 + i, " * " .. logs[i], colors.white, colors.black)
        end
        writePad(term, h, " [S]Setup [H]Guide [P]Ping [Q]Quit", colors.white, colors.gray)
    end

    sendHello()
    local hbTimer = os.startTimer(5)
    while true do
        drawNode()
        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            sendHello()
            hbTimer = os.startTimer(5)
        elseif ev == "rednet_message" and c == LOGISTICS_PROTO and type(b) == "table" then
            local hasSecret = (type(cfg.relaySecret) == "string" and cfg.relaySecret ~= "" and b.relaySecret == cfg.relaySecret)
            if hasSecret and b.type == "node_welcome" and tostring(b.targetCode or "") == tostring(cfg.targetCode or "") and (not shopID or a == shopID) then
                shopID = a
                status = "Linked to Shop #" .. tostring(shopID)
            elseif hasSecret and b.type == "stock_scan_req" and tostring(b.targetCode or "") == tostring(cfg.targetCode or "") and shopID and a == shopID then
                pcall(Transport.send, a, {
                    type = "stock_scan_res",
                    nodeID = myID,
                    targetCode = cfg.targetCode,
                    relaySecret = cfg.relaySecret,
                    stock = mergeStockSources({ cfg.stockInv, cfg.stockKeeperPeriph, cfg.packagerPeriph }),
                }, LOGISTICS_PROTO)
            elseif hasSecret and b.type == "logistics_dispatch" and tostring(b.targetCode or "") == tostring(cfg.targetCode or "") and shopID and a == shopID then
                local ord = b.order or {}
                local safeQty = Storage.safeInt(ord.qty, 1, 4096) or 1
                local dOk, dMsg = false, "Unsupported node"
                if cfg.nodeKind == "stock_keeper" and (b.channel == "stock_keeper" or not b.channel) then
                    dOk, dMsg = triggerCreateStockKeeper(cfg.stockKeeperPeriph, cfg.packagerPeriph, cfg.stockInv, cfg.outputInv, ord.buyer or ord.station or cfg.targetCode, ord.itemId, safeQty, cfg.stockRsSide, cfg.pulseSec)
                elseif cfg.nodeKind == "train_station" and b.channel == "train" then
                    local wanted = tostring(ord.station or ""):lower()
                    local mine = tostring(cfg.stationName or ""):lower()
                    if wanted == "" or wanted == mine then
                        dOk, dMsg = triggerCreateTrain(cfg, cfg.stationName or ord.station or "Station", ord.itemId, safeQty)
                    else
                        dOk = nil -- meant for a different station
                    end
                elseif cfg.nodeKind == "drone_bay" and b.channel == "drone" then
                    dOk, dMsg = triggerPncDrone(cfg, ord.coords, ord.itemId, safeQty, ord.buyer)
                end
                if dOk ~= nil then
                    if dOk then handledCount = handledCount + 1 end
                    pushLog((dOk and "OK: " or "FAIL: ") .. tostring(dMsg))
                    status = tostring(dMsg)
                    pcall(Transport.send, a, {
                        type = "logistics_ack",
                        orderID = ord.orderID,
                        relaySecret = cfg.relaySecret,
                        ok = dOk,
                        detail = dMsg,
                        nodeKind = cfg.nodeKind,
                    }, LOGISTICS_PROTO)
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then break
            elseif ch == "s" then
                runWizard(cfg)
                if cfg.nodeKind == "main" then return "switch_main" end
                sendHello()
            elseif ch == "h" then showWiringGuide()
            elseif ch == "p" then sendHello(); status = "Pinged Shop #" .. tostring(cfg.targetCode) end
        elseif ev == "mouse_click" and c == ({ term.getSize() })[2] then
            if b <= 9 then
                runWizard(cfg)
                if cfg.nodeKind == "main" then return "switch_main" end
                sendHello()
            elseif b <= 18 then showWiringGuide()
            elseif b <= 26 then sendHello()
            else break end
        elseif ev == "terminate" then
            break
        end
    end
    Transport.closeAll()
    return "quit"
end

function ShopHost.run()
    local cfg = Storage.loadTable(SHOP_PATH, {
        nodeKind = "main",
        name = "CaveCorp Shop",
        owner = "",
        targetCode = "",
        stationName = "Post Office",
        deliveryMode = "chest",
        stockInv = "",
        outputInv = "",
        redstoneSide = "front",
        stockKeeperEnabled = false,
        stockKeeperPeriph = "",
        packagerPeriph = "",
        stockRsSide = "none",
        trainEnabled = false,
        trainInv = "",
        trainStationPeriph = "",
        trainRsSide = "none",
        stations = {},
        droneEnabled = false,
        dronePeriph = "",
        dronePickupInv = "",
        droneRsSide = "none",
        pulseSec = 0.4,
        code = string.format("%04d", math.random(1000, 9999)),
        items = {},
        sales = {},
        revenue = 0,
        configured = false,
    })
    if type(cfg.items) ~= "table" then cfg.items = {} end
    if type(cfg.sales) ~= "table" then cfg.sales = {} end
    if type(cfg.stations) ~= "table" then cfg.stations = {} end
    if type(cfg.relaySecret) ~= "string" or #cfg.relaySecret < 6 then
        cfg.relaySecret = genSecret(8)
        Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
    end

    if not cfg.configured then
        runWizard(cfg)
    end

    if cfg.nodeKind and cfg.nodeKind ~= "main" then
        local res = runRelayNode(cfg)
        if res ~= "switch_main" then return end
    end

    local okModem = Transport.openWireless()
    local function lookupHub()
        if not okModem then return nil end
        if Transport.lookupServer then
            local id = Transport.lookupServer(config.network.serverHostname)
            if type(id) == "number" then return id end
        end
        if rednet and rednet.lookup and HUB_PROTOCOL and config.network.serverHostname then
            local okL, id = pcall(rednet.lookup, HUB_PROTOCOL, config.network.serverHostname)
            if okL and type(id) == "number" then return id end
        end
        return nil
    end
    local hubID = lookupHub()
    local monSide, mon = findMonitor()
    local cursor = 1
    local status = "Ready"
    local verified = nil -- nil=pending, true=approved shopkeep, false=denied
    local linkedNodes = {} -- nodeID -> { kind, stationName, stock, lastSeen }
    local pendingRelays = {} -- orderID -> { hubSender, ord, deadline }

    local function save()
        Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
    end

    local function pruneNodes(nowMs)
        for nid, nd in pairs(linkedNodes) do
            if (nowMs - (nd.lastSeen or 0)) > 20000 then
                linkedNodes[nid] = nil
            end
        end
    end

    local function mergedStockMap()
        local sm = mergeStockSources({ cfg.stockInv, cfg.stockKeeperPeriph, cfg.packagerPeriph })
        for _, nd in pairs(linkedNodes) do
            if nd.kind == "stock_keeper" and type(nd.stock) == "table" then
                for itemId, cnt in pairs(nd.stock) do
                    sm[itemId] = math.max(sm[itemId] or 0, tonumber(cnt) or 0)
                end
            end
        end
        return sm
    end

    local function collectStations()
        local seen = {}
        local list = {}
        for _, st in ipairs(cfg.stations or {}) do
            if type(st) == "string" and st ~= "" and not seen[st] then
                seen[st] = true; list[#list + 1] = st
            end
        end
        for _, nd in pairs(linkedNodes) do
            if nd.kind == "train_station" and nd.stationName and nd.stationName ~= "" and not seen[nd.stationName] then
                seen[nd.stationName] = true; list[#list + 1] = nd.stationName
            end
        end
        return list
    end

    local function collectDeliveryModes()
        local m = {}
        local seen = {}
        local function add(v) if not seen[v] then seen[v] = true; m[#m + 1] = v end end
        if cfg.deliveryMode == "redstone" then add("redstone")
        elseif cfg.deliveryMode == "both" then add("both")
        else add("chest") end

        local hasSK = cfg.stockKeeperEnabled or (cfg.stockKeeperPeriph ~= "" or cfg.packagerPeriph ~= "")
        local hasTrain = cfg.trainEnabled or (#collectStations() > 0)
        local hasDrone = cfg.droneEnabled or (cfg.dronePeriph ~= "" or cfg.dronePickupInv ~= "" or cfg.droneRsSide ~= "none")
        for _, nd in pairs(linkedNodes) do
            if nd.kind == "stock_keeper" then hasSK = true
            elseif nd.kind == "train_station" then hasTrain = true
            elseif nd.kind == "drone_bay" then hasDrone = true end
        end
        if hasSK or cfg.deliveryMode == "stock_keeper" then add("stock_keeper") end
        if hasTrain then add("train") end
        if hasDrone then add("drone") end
        return m, hasSK, hasTrain, hasDrone
    end

    local function buildPayload()
        local sm = mergedStockMap()
        local list = {}
        for _, it in ipairs(cfg.items) do
            list[#list + 1] = {
                id = it.id,
                name = it.name,
                price = it.price,
                qty = it.qty,
                stock = (cfg.deliveryMode == "redstone") and 999 or (sm[it.id] or 0),
                mode = it.rsSide and "both" or cfg.deliveryMode,
            }
        end
        local modes, hasSK, _, hasDrone = collectDeliveryModes()
        local skCount = (cfg.stockKeeperEnabled or cfg.stockKeeperPeriph ~= "") and 1 or 0
        for _, nd in pairs(linkedNodes) do
            if nd.kind == "stock_keeper" then skCount = skCount + 1 end
        end
        return {
            code = cfg.code,
            name = cfg.name,
            owner = cfg.owner,
            authToken = cfg.ownerAuthToken,
            deliveryMode = cfg.deliveryMode,
            deliveryModes = modes,
            stations = collectStations(),
            droneEnabled = hasDrone,
            stockKeepers = skCount,
            hasStockKeeper = hasSK,
            items = list,
        }, sm
    end

    local function registerWithHub()
        if not okModem then return end
        pruneNodes(Storage.nowEpoch())
        local pl, sm = buildPayload()
        if not hubID then
            hubID = lookupHub()
        end
        if hubID then
            pcall(Transport.send, hubID, Protocol.makeEnvelope("shop_register", pl, { success = true }), HUB_PROTOCOL)
        end
        pcall(Transport.broadcast, {
            type = "cave_shop_beacon",
            shopID = os.getComputerID(),
            code = cfg.code,
            name = cfg.name,
            owner = cfg.owner,
            itemCount = #pl.items,
        }, "cave_shop_beacon")
        drawMonitor(mon, cfg, sm, status, verified)
    end

    local function findRelayNode(kind, stationName)
        for nid, nd in pairs(linkedNodes) do
            if nd.kind == kind then
                if kind ~= "train_station" or not stationName or stationName == "" or tostring(nd.stationName):lower() == tostring(stationName):lower() then
                    return nid
                end
            end
        end
        return nil
    end

    local function deliverLocal(item, qty, bundles, ord)
        local mode = tostring((ord and ord.delivery) or cfg.deliveryMode or "chest")
        if mode == "multi" then mode = "chest" end

        if mode == "stock_keeper" then
            if cfg.stockKeeperPeriph ~= "" or cfg.packagerPeriph ~= "" or (cfg.stockRsSide and cfg.stockRsSide ~= "none") then
                return triggerCreateStockKeeper(cfg.stockKeeperPeriph, cfg.packagerPeriph, cfg.stockInv, cfg.outputInv, (ord and ord.buyer) or cfg.code, item.id, qty, cfg.stockRsSide, cfg.pulseSec)
            end
            return false, "No Stock Keeper/Packager linked"
        elseif mode == "train" then
            local stName = (ord and ord.station ~= "" and ord.station) or ((cfg.stations or {})[1]) or "Station"
            return triggerCreateTrain(cfg, stName, item.id, qty)
        elseif mode == "drone" then
            return triggerPncDrone(cfg, ord and ord.coords, item.id, qty, ord and ord.buyer)
        end

        local okP, msgP = true, ""
        if mode == "chest" or mode == "both" then
            okP, msgP = pushFromStock(cfg.stockInv, cfg.outputInv, item.id, qty)
            if not okP then return false, msgP end
            local addr = (ord and ord.buyer) or cfg.code
            local pkTarget = (cfg.packagerPeriph and cfg.packagerPeriph ~= "") and cfg.packagerPeriph or cfg.outputInv
            if pkTarget and pkTarget ~= "" and packWithPackager(pkTarget, addr) then
                msgP = msgP .. " + Packed"
            end
        end
        local rsSide = (item.rsSide and item.rsSide ~= "") and item.rsSide or cfg.redstoneSide
        if mode == "redstone" or mode == "both" or (item.rsSide and item.rsSide ~= "") then
            local okR, msgR = pulseRedstone(rsSide, cfg.pulseSec, bundles)
            if not okR and mode == "redstone" then return false, msgR end
            msgP = (msgP ~= "" and (msgP .. " + ") or "") .. msgR
        end
        return true, msgP
    end

    local function scanStock()
        for nid, nd in pairs(linkedNodes) do
            if nd.kind == "stock_keeper" then
                pcall(Transport.send, nid, { type = "stock_scan_req", targetCode = cfg.code, relaySecret = cfg.relaySecret }, LOGISTICS_PROTO)
            end
        end
        local sm = mergedStockMap()
        local known = {}
        for _, it in ipairs(cfg.items) do known[it.id] = true end
        local added = 0
        for itemId, cnt in pairs(sm) do
            if not known[itemId] and cnt > 0 then
                cfg.items[#cfg.items + 1] = {
                    id = itemId,
                    name = cleanItemName(itemId),
                    price = 10,
                    qty = 1,
                }
                added = added + 1
            end
        end
        save()
        status = added > 0 and ("Scanned +" .. added .. " new item(s)!") or "No new items in stock."
        registerWithHub()
    end

    local function editItem(it)
        if not it then return end
        local nm = askLine("Display name for " .. it.id .. ":", it.name)
        if nm and nm ~= "" then it.name = nm:sub(1, 22) end
        local pr = tonumber(askLine("Price in C$ per bundle:", tostring(it.price)))
        if pr and pr >= 1 then it.price = math.floor(pr) end
        local qt = tonumber(askLine("Quantity per bundle (e.g. 1, 16, 64):", tostring(it.qty)))
        if qt and qt >= 1 then it.qty = math.floor(qt) end
        local rsOvr = askLine("Optional redstone side override (front/left/blank):", it.rsSide or "")
        it.rsSide = (rsOvr and rsOvr ~= "" and rsOvr ~= "none") and rsOvr or nil
        save()
        status = "Saved " .. it.name .. " (C$" .. it.price .. ")"
        registerWithHub()
    end

    local scroll = 1
    local beaconTimer = os.startTimer(0.2)
    while true do
        local w, h = term.getSize()
        local sm = mergedStockMap()
        if cursor > #cfg.items then cursor = math.max(1, #cfg.items) end

        -- Expire any pending wireless relay timeouts
        local nowMs = Storage.nowEpoch()
        for oid, pr in pairs(pendingRelays) do
            if nowMs > pr.deadline then
                pendingRelays[oid] = nil
                pcall(Transport.send, pr.hubSender, Protocol.makeEnvelope("shop_dispense_ack", {
                    orderID = oid,
                    ok = false,
                    reason = "Wireless logistics node timed out",
                }, { success = false }), HUB_PROTOCOL)
                status = "Node timeout: " .. oid
            end
        end

        term.setBackgroundColor(colors.black)
        term.clear()
        local vLabel = (verified == true and "VERIFIED") or (verified == false and "DENIED") or "CHECKING"
        writePad(term, 1, " CaveCorp Shop | " .. cfg.name:sub(1, 15) .. " #" .. cfg.code .. " [" .. vLabel .. "]",
            colors.black, verified == false and colors.red or colors.yellow)
        local skCnt, stCnt, drCnt = 0, #collectStations(), cfg.droneEnabled and 1 or 0
        for _, nd in pairs(linkedNodes) do
            if nd.kind == "stock_keeper" then skCnt = skCnt + 1
            elseif nd.kind == "drone_bay" then drCnt = drCnt + 1 end
        end
        local linkTxt = hubID and ("Hub:#" .. hubID) or (okModem and "Hub:?" or "NO MODEM")
        writePad(term, 2, string.format(" %s | SK:%d Train:%d Drn:%d | Rev:C$%d", linkTxt, skCnt, stCnt, drCnt, math.floor(cfg.revenue or 0)),
            hubID and colors.lime or colors.orange, colors.gray)
        writePad(term, 3, " Stock: " .. (cfg.stockInv ~= "" and cfg.stockInv or "(none)") .. " -> " .. (cfg.outputInv ~= "" and cfg.outputInv or cfg.redstoneSide),
            colors.cyan, colors.black)
        writePad(term, 4, " " .. string.rep("-", math.max(4, w - 2)), colors.gray, colors.black)

        local maxRows = math.max(1, h - 7)
        if cursor < scroll then scroll = cursor end
        if cursor >= scroll + maxRows then scroll = cursor - maxRows + 1 end
        if scroll < 1 then scroll = 1 end

        if #cfg.items == 0 then
            writePad(term, 6, "  No items listed yet!", colors.yellow, colors.black)
            writePad(term, 7, "  [A] Scan Stock/Ticker  |  [N] Add item", colors.lightGray, colors.black)
            writePad(term, 8, "  [L] Trains/StockKeepers/Drones  |  [H] Guide", colors.lime, colors.black)
        else
            for row = 1, maxRows do
                local idx = scroll + row - 1
                local it = cfg.items[idx]
                if not it then break end
                local sel = (idx == cursor)
                local cnt = (cfg.deliveryMode == "redstone") and 999 or (sm[it.id] or 0)
                local line = string.format("%s %-18s %2dx  C$%-5d Stk:%d",
                    sel and ">" or " ", it.name:sub(1, 18), it.qty, it.price, cnt)
                writePad(term, 4 + row, line, sel and colors.black or colors.white, sel and colors.lime or colors.black)
            end
        end

        writePad(term, h - 1, " * " .. status, verified == false and colors.red or colors.yellow, colors.black)
        writePad(term, h, " [A]Scan [N]Add [T]Tst [L]Log [S]Set [H]Hlp [Q]X", colors.white, colors.gray)
        drawMonitor(mon, cfg, sm, status, verified)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == beaconTimer then
            registerWithHub()
            beaconTimer = os.startTimer(6)
        elseif ev == "rednet_message" and c == LOGISTICS_PROTO and type(b) == "table" then
            local validRelay = (type(cfg.relaySecret) == "string" and cfg.relaySecret ~= "" and b.relaySecret == cfg.relaySecret)
            if validRelay and b.type == "node_hello" and tostring(b.targetCode or "") == tostring(cfg.code) then
                linkedNodes[a] = {
                    kind = b.nodeKind,
                    stationName = b.stationName,
                    stock = b.stock,
                    lastSeen = Storage.nowEpoch(),
                }
                pcall(Transport.send, a, { type = "node_welcome", targetCode = cfg.code, relaySecret = cfg.relaySecret }, LOGISTICS_PROTO)
                registerWithHub()
            elseif validRelay and b.type == "stock_scan_res" and tostring(b.targetCode or "") == tostring(cfg.code) then
                if linkedNodes[a] then
                    linkedNodes[a].stock = b.stock
                    linkedNodes[a].lastSeen = Storage.nowEpoch()
                end
            elseif validRelay and b.type == "logistics_ack" and b.orderID and pendingRelays[b.orderID] and pendingRelays[b.orderID].relayID == a then
                local pr = pendingRelays[b.orderID]
                pendingRelays[b.orderID] = nil
                local ord = pr.ord
                if b.ok then
                    cfg.revenue = (cfg.revenue or 0) + (Storage.safeInt(ord.total, 0, 10000000) or 0)
                    cfg.sales[#cfg.sales + 1] = tostring(ord.buyer) .. " x" .. tostring(ord.qty) .. " " .. tostring(ord.itemName) .. " C$" .. tostring(ord.total)
                    if #cfg.sales > 30 then table.remove(cfg.sales, 1) end
                    save()
                    status = tostring(b.detail or ("Dispatched " .. tostring(ord.itemName)))
                else
                    status = "Failed: " .. tostring(b.detail or "Node error")
                end
                pcall(Transport.send, pr.hubSender, Protocol.makeEnvelope("shop_dispense_ack", {
                    orderID = ord.orderID,
                    ok = b.ok == true,
                    detail = b.detail,
                    reason = b.detail,
                }, { success = b.ok == true }), HUB_PROTOCOL)
                registerWithHub()
            end
        elseif ev == "rednet_message" and type(b) == "table" then
            if not hubID then
                hubID = lookupHub()
            end
            if b.type == "shop_register_ack" and (not hubID or a == hubID) then
                hubID = a
                if b.payload then
                    if b.payload.code then cfg.code = b.payload.code end
                    verified = (b.payload.authorized ~= false)
                    if verified == false then
                        status = tostring(b.payload.message or "Unverified shopkeep")
                    elseif status:find("Unverified", 1, true) or status:find("Verify Shopkeep", 1, true) then
                        status = "Verified Shopkeep"
                    end
                end
            elseif b.type == "shop_dispense" and b.payload and hubID and a == hubID then
                local ord = b.payload
                if verified == false then
                    pcall(Transport.send, a, Protocol.makeEnvelope("shop_dispense_ack", {
                        orderID = ord.orderID,
                        ok = false,
                        reason = "Shop owner is not a verified Shopkeep",
                    }, { success = false }), HUB_PROTOCOL)
                    status = "Blocked order (unverified)"
                else
                    local found = nil
                    for _, it in ipairs(cfg.items) do
                        if it.id == ord.itemId then found = it; break end
                    end
                    local safeQty = found and (Storage.safeInt(ord.qty, 1, 4096) or found.qty) or 1
                    local safeBundles = Storage.safeInt(ord.bundles, 1, 64) or 1
                    if not found then
                        pcall(Transport.send, a, Protocol.makeEnvelope("shop_dispense_ack", {
                            orderID = ord.orderID,
                            ok = false,
                            reason = "Item removed",
                        }, { success = false }), HUB_PROTOCOL)
                    else
                        local reqMode = tostring(ord.delivery or cfg.deliveryMode or "chest")
                        -- Check if a wireless logistics node should handle this channel
                        local relayKind = (reqMode == "train" and "train_station")
                            or (reqMode == "drone" and "drone_bay")
                            or (reqMode == "stock_keeper" and "stock_keeper")
                            or nil
                        local relayID = relayKind and findRelayNode(relayKind, ord.station) or nil
                        -- Prefer local peripheral if configured on the main shop PC, otherwise forward wirelessly
                        local useRelay = false
                        if relayID then
                            if relayKind == "train_station" and cfg.trainInv == "" and cfg.trainStationPeriph == "" then useRelay = true
                            elseif relayKind == "drone_bay" and cfg.dronePickupInv == "" and cfg.dronePeriph == "" then useRelay = true
                            elseif relayKind == "stock_keeper" and cfg.stockKeeperPeriph == "" and cfg.packagerPeriph == "" then useRelay = true end
                        end

                        if useRelay then
                            pendingRelays[ord.orderID] = {
                                hubSender = a,
                                relayID = relayID,
                                ord = ord,
                                deadline = Storage.nowEpoch() + 8000,
                            }
                            pcall(Transport.send, relayID, {
                                type = "logistics_dispatch",
                                targetCode = cfg.code,
                                relaySecret = cfg.relaySecret,
                                channel = reqMode,
                                order = ord,
                            }, LOGISTICS_PROTO)
                            status = "Relaying " .. reqMode .. " order..."
                        else
                            local dOk, dMsg = deliverLocal(found, safeQty, safeBundles, ord)
                            if dOk then
                                cfg.revenue = (cfg.revenue or 0) + (Storage.safeInt(ord.total, 0, 10000000) or 0)
                                cfg.sales[#cfg.sales + 1] = tostring(ord.buyer) .. " x" .. tostring(safeQty) .. " " .. tostring(ord.itemName) .. " C$" .. tostring(ord.total)
                                if #cfg.sales > 30 then table.remove(cfg.sales, 1) end
                                save()
                                status = tostring(dMsg ~= "" and dMsg or ("Sold " .. tostring(safeQty) .. "x " .. tostring(ord.itemName)))
                            else
                                status = "Failed: " .. tostring(dMsg) .. " (refunded)"
                            end
                            pcall(Transport.send, a, Protocol.makeEnvelope("shop_dispense_ack", {
                                orderID = ord.orderID,
                                ok = dOk,
                                detail = dOk and dMsg or nil,
                                reason = dMsg,
                            }, { success = dOk }), HUB_PROTOCOL)
                            registerWithHub()
                        end
                    end
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then break
            elseif ch == "h" then showWiringGuide()
            elseif ch == "a" then scanStock()
            elseif ch == "l" then configureLogistics(cfg); registerWithHub()
            elseif ch == "s" then
                runWizard(cfg)
                if cfg.nodeKind and cfg.nodeKind ~= "main" then
                    if runRelayNode(cfg) ~= "switch_main" then break end
                end
                registerWithHub()
            elseif ch == "n" then
                local iid = askLine("Item ID (e.g. minecraft:iron_ingot):", "")
                if iid and iid ~= "" then
                    local it = { id = iid, name = cleanItemName(iid), price = 10, qty = 1 }
                    cfg.items[#cfg.items + 1] = it
                    cursor = #cfg.items
                    editItem(it)
                end
            elseif ch == "t" and cfg.items[cursor] then
                local it = cfg.items[cursor]
                local tOk, tMsg = deliverLocal(it, it.qty, 1, { buyer = cfg.owner or "Test", delivery = cfg.deliveryMode })
                status = (tOk and "Test OK: " or "Test FAIL: ") .. tostring(tMsg)
            elseif ch == "d" and cfg.items[cursor] then
                local rem = table.remove(cfg.items, cursor)
                save()
                status = "Removed " .. tostring(rem and rem.name or "item")
                registerWithHub()
            elseif ch == "r" then
                hubID = lookupHub()
                monSide, mon = findMonitor()
                registerWithHub()
                status = "Refreshed peripherals & Hub"
            end
        elseif ev == "key" then
            if a == keys.up then cursor = cursor > 1 and cursor - 1 or math.max(1, #cfg.items)
            elseif a == keys.down then cursor = cursor < #cfg.items and cursor + 1 or 1
            elseif a == keys.enter and cfg.items[cursor] then editItem(cfg.items[cursor]) end
        elseif ev == "mouse_scroll" then
            if a < 0 and cursor > 1 then cursor = cursor - 1
            elseif a > 0 and cursor < #cfg.items then cursor = cursor + 1 end
        elseif ev == "monitor_touch" and monSide and a == monSide then
            if c >= 4 and c <= 3 + #cfg.items then
                local it = cfg.items[c - 3]
                if it then
                    status = it.name .. " C$" .. it.price .. ": Phone > Shops > #" .. tostring(cfg.code)
                end
            else
                status = "Open CaveOS > Shops > #" .. tostring(cfg.code) .. " to BUY!"
            end
        elseif ev == "mouse_click" then
            if c == h then
                if b <= 7 then scanStock()
                elseif b <= 14 then
                    local iid = askLine("Item ID (e.g. minecraft:iron_ingot):", "")
                    if iid and iid ~= "" then
                        local it = { id = iid, name = cleanItemName(iid), price = 10, qty = 1 }
                        cfg.items[#cfg.items + 1] = it; cursor = #cfg.items; editItem(it)
                    end
                elseif b <= 21 and cfg.items[cursor] then
                    local it = cfg.items[cursor]
                    local tOk, tMsg = deliverLocal(it, it.qty, 1, { buyer = cfg.owner or "Test", delivery = cfg.deliveryMode })
                    status = (tOk and "Test OK: " or "Test FAIL: ") .. tostring(tMsg)
                elseif b <= 28 then configureLogistics(cfg); registerWithHub()
                elseif b <= 35 then runWizard(cfg); registerWithHub()
                elseif b <= 43 then showWiringGuide()
                else break end
            elseif c >= 5 and c <= 4 + maxRows then
                local idx = scroll + (c - 5)
                if cfg.items[idx] then
                    if idx == cursor then editItem(cfg.items[idx]) else cursor = idx end
                end
            end
        end
    end
end

return ShopHost
