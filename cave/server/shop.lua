-- cave/server/shop.lua
-- CaveCorp Create & Chest Shop Computer (Role 7).
-- Plug-and-play storefront that works with vanilla chests, barrels, shulkers, AND Create Mod
-- Item Vaults, Depots, Brass Funnels, Belts, Deployers, and Redstone contraptions.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")

local ShopHost = {}

local SHOP_PATH = "/cave_data/shop.tbl"
local SIDES = { "front", "back", "left", "right", "top", "bottom" }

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
        if ok and p and type(p.list) == "function" and type(p.pushItems) == "function" then
            local pType = peripheral.getType and tostring(peripheral.getType(name)) or "inventory"
            invs[#invs + 1] = { name = name, pType = pType }
        end
    end
    table.sort(invs, function(a, b) return a.name < b.name end)
    return invs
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
    if not okW or not inv or type(inv.list) ~= "function" then return counts end
    local okL, list = pcall(inv.list)
    if not okL or type(list) ~= "table" then return counts end
    for _, stack in pairs(list) do
        if type(stack) == "table" and stack.name then
            counts[stack.name] = (counts[stack.name] or 0) + (tonumber(stack.count) or 0)
        end
    end
    return counts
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

local function writePad(target, y, text, fg, bg)
    local w = target.getSize()
    target.setCursorPos(1, y)
    target.setTextColor(fg)
    target.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    target.write(s)
end

local function askLine(prompt, defaultVal)
    term.setBackgroundColor(colors.black)
    term.clear()
    writePad(term, 1, " CaveCorp Shop Setup", colors.black, colors.yellow)
    term.setCursorPos(2, 4)
    term.setTextColor(colors.white)
    print(prompt)
    if defaultVal and defaultVal ~= "" then
        term.setCursorPos(2, 6)
        term.setTextColor(colors.lightGray)
        print("Current: " .. tostring(defaultVal))
    end
    term.setCursorPos(2, 8)
    term.setTextColor(colors.lime)
    write("> ")
    term.setTextColor(colors.white)
    local v = read()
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
    local total = 4
    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(colors.black)
        term.clear()
        writePad(term, 1, " CaveCorp Shop Wiring Guide (" .. page .. "/" .. total .. ")", colors.black, colors.yellow)

        local lines = {}
        if page == 1 then
            writePad(term, 2, " STEP 1: Core Computer & Wireless Setup", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " What You Need:" },
                { fg = colors.white,  txt = "  1. Advanced Computer (placed at store)" },
                { fg = colors.white,  txt = "  2. Ender Modem on ANY side (top/back/etc)" },
                { fg = colors.white,  txt = "  3. (Optional) Color Monitor for display" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.cyan,   txt = " [Computer] + [Ender Modem] ~~> Cave Hub" },
                { fg = colors.lightGray, txt = "     |" },
                { fg = colors.lightGray, txt = "     +-- Wired Modems / Redstone (Next Pg)" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.lime,   txt = " Tip: Ender Modem links to Hub & Phones" },
                { fg = colors.lime,   txt = " automatically! Run install -> Role 7." },
            }
        elseif page == 2 then
            writePad(term, 2, " STEP 2: Chest / Create Vault & Depot", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Wire TWO Separate Containers:" },
                { fg = colors.white,  txt = "  [STOCK Chest/Vault] --(Cable)-- [Computer]" },
                { fg = colors.white,  txt = "                                      |" },
                { fg = colors.white,  txt = "  [OUTPUT Chest/Create Depot] <-------+" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.cyan,   txt = " Wired Modem Checklist:" },
                { fg = colors.white,  txt = "  1. Put Wired Modem on Computer, Stock," },
                { fg = colors.white,  txt = "     and Output (Chest / Vault / Depot)." },
                { fg = colors.white,  txt = "  2. Connect all 3 with Networking Cable." },
                { fg = colors.orange, txt = "  3. RIGHT-CLICK each modem -> turns RED!" },
                { fg = colors.lime,   txt = " (Direct touching chests also work!)" },
            }
        elseif page == 3 then
            writePad(term, 2, " STEP 3: Create Belts, Funnels & Redstone", colors.lime, colors.gray)
            lines = {
                { fg = colors.yellow, txt = " Create Contraption / Redstone Delivery:" },
                { fg = colors.white,  txt = "  Pick 'Redstone' or 'Both' in [S] Setup." },
                { fg = colors.cyan,   txt = "" },
                { fg = colors.cyan,   txt = "  [Computer Face] ==> Redstone Dust / Link" },
                { fg = colors.cyan,   txt = "                       |" },
                { fg = colors.cyan,   txt = "                       v" },
                { fg = colors.white,  txt = "  Brass Funnel / Deployer / Clutch / Dispenser" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.white,  txt = " * Fires 1 timed pulse per bundle bought!" },
                { fg = colors.white,  txt = " * Use 'Both' to push items into an Output" },
                { fg = colors.lime,   txt = "   Depot AND trigger your Create funnel!" },
            }
        else
            writePad(term, 2, " STEP 4: Stock, Price & Open Store!", colors.lime, colors.gray)
            lines = {
                { fg = colors.white,  txt = "  1. Press [S] Setup -> Set Name, Owner," },
                { fg = colors.white,  txt = "     Stock Vault, & Output Depot/Side." },
                { fg = colors.white,  txt = "  2. Press [A] Scan -> Loads Stock items!" },
                { fg = colors.white,  txt = "  3. Press [Enter] on item -> Set C$ price" },
                { fg = colors.white,  txt = "     and Qty per bundle (e.g. 1, 16, 64)." },
                { fg = colors.white,  txt = "  4. Press [T] Test -> Confirms dispense!" },
                { fg = colors.lightGray, txt = "" },
                { fg = colors.yellow, txt = " How Players Buy (One-Button):" },
                { fg = colors.lime,   txt = "  CaveOS > Shops > Pick Shop > [BUY]" },
                { fg = colors.lime,   txt = "  Instant C$ pay + automatic dispense!" },
            }
        end

        for i = 1, math.min(#lines, h - 5) do
            local ln = lines[i]
            writePad(term, 3 + i, ln.txt, ln.fg, colors.black)
        end
        writePad(term, h - 1, " Pages: [1]Core [2]Chests [3]Create [4]Go", colors.lightGray, colors.black)
        writePad(term, h, " [<]Prev   [Space/Enter]Next   [Q]Close", colors.black, colors.lime)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" or ch == "h" then return
            elseif ch == " " or ch == "d" or ch == "." or ch == ">" then
                if page < total then page = page + 1 else return end
            elseif ch == "a" or ch == "," or ch == "<" then
                page = page > 1 and (page - 1) or total
            elseif ch == "1" or ch == "2" or ch == "3" or ch == "4" then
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
                local slot = math.ceil(b / math.max(1, math.floor(w / 4)))
                if slot >= 1 and slot <= 4 then page = slot end
            elseif c == h then
                if b <= 10 then page = page > 1 and (page - 1) or total
                elseif b >= w - 9 then return
                else if page < total then page = page + 1 else return end end
            end
        end
    end
end

local function runWizard(cfg)
    if not cfg.configured then
        local firstPick = pickFromList("CaveCorp Shop Setup", {
            { label = "Start Guided Shop Setup", value = "setup" },
            { label = "Read Wiring Guide First (Chests/Create)", value = "guide" },
        })
        if firstPick == "guide" then
            showWiringGuide()
        end
    end
    local invs = listInventories()
    cfg.name = askLine("Store display name:", cfg.name or "CaveCorp Shop")
    if cfg.name == "" then cfg.name = "CaveCorp Shop" end
    cfg.owner = askLine("Owner CaveOS username (receives C$):", cfg.owner or "")

    local modes = {
        { label = "Chest/Vault -> Output (Depot/Funnel)", value = "chest" },
        { label = "Redstone Pulse (Create Belt/Deployer)", value = "redstone" },
        { label = "BOTH (Push Item + Fire Redstone)", value = "both" },
    }
    cfg.deliveryMode = pickFromList("Delivery Mode", modes) or cfg.deliveryMode or "chest"

    if cfg.deliveryMode == "chest" or cfg.deliveryMode == "both" then
        if #invs == 0 then
            term.clear()
            writePad(term, 1, " No Inventories Found!", colors.white, colors.red)
            term.setCursorPos(2, 4); term.setTextColor(colors.white)
            print("Attach chests, barrels, or Create")
            term.setCursorPos(2, 5); print("Item Vaults / Depots directly or")
            term.setCursorPos(2, 6); print("via Wired Modem cable (right-click).")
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
        else
            local opts = {}
            for _, iv in ipairs(invs) do
                opts[#opts + 1] = { label = iv.name .. " (" .. iv.pType .. ")", value = iv.name }
            end
            cfg.stockInv = pickFromList("Pick STOCK Vault / Chest", opts) or cfg.stockInv
            cfg.outputInv = pickFromList("Pick OUTPUT Chest / Create Depot", opts) or cfg.outputInv
        end
    end

    if cfg.deliveryMode == "redstone" or cfg.deliveryMode == "both" then
        local rsOpts = {}
        for _, s in ipairs(SIDES) do rsOpts[#rsOpts + 1] = { label = "Side: " .. s, value = s } end
        cfg.redstoneSide = pickFromList("Redstone Pulse Side", rsOpts) or cfg.redstoneSide or "front"
        local dur = tonumber(askLine("Redstone pulse seconds (0.2 - 3.0):", tostring(cfg.pulseSec or 0.4)))
        cfg.pulseSec = dur and math.max(0.15, math.min(3.0, dur)) or 0.4
    end

    if not cfg.code or #cfg.code ~= 4 then
        cfg.code = string.format("%04d", math.random(1000, 9999))
    end
    cfg.configured = true
    Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
end

local function drawMonitor(mon, cfg, stockMap, status)
    if not mon then return end
    pcall(mon.setTextScale, 1.0)
    local w, h = mon.getSize()
    mon.setBackgroundColor(colors.black)
    mon.clear()
    writePad(mon, 1, " " .. cfg.name .. "  [#" .. tostring(cfg.code or "----") .. "]", colors.black, colors.yellow)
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

function ShopHost.run()
    local cfg = Storage.loadTable(SHOP_PATH, {
        name = "CaveCorp Shop",
        owner = "",
        deliveryMode = "chest",
        stockInv = "",
        outputInv = "",
        redstoneSide = "front",
        pulseSec = 0.4,
        code = string.format("%04d", math.random(1000, 9999)),
        items = {},
        sales = {},
        revenue = 0,
        configured = false,
    })
    if type(cfg.items) ~= "table" then cfg.items = {} end
    if type(cfg.sales) ~= "table" then cfg.sales = {} end

    if not cfg.configured then
        runWizard(cfg)
    end

    local okModem = Transport.openWireless()
    local hubID = nil
    if okModem and rednet and rednet.lookup then
        hubID = rednet.lookup(config.network.protocol, config.network.serverHostname)
    end
    local monSide, mon = findMonitor()
    local cursor = 1
    local status = "Ready"

    local function save()
        Storage.writeAtomic(SHOP_PATH, textutils.serialize(cfg))
    end

    local function buildPayload()
        local sm = getStockMap(cfg.stockInv)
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
        return {
            code = cfg.code,
            name = cfg.name,
            owner = cfg.owner,
            deliveryMode = cfg.deliveryMode,
            items = list,
        }, sm
    end

    local function registerWithHub()
        if not okModem then return end
        local pl, sm = buildPayload()
        if not hubID and rednet and rednet.lookup then
            hubID = rednet.lookup(config.network.protocol, config.network.serverHostname)
        end
        if hubID then
            pcall(Transport.send, hubID, Protocol.makeEnvelope("shop_register", pl, { success = true }), config.network.protocol)
        end
        -- Also emit local nearby-shop beacon so phones find it immediately
        pcall(Transport.broadcast, {
            type = "cave_shop_beacon",
            shopID = os.getComputerID(),
            code = cfg.code,
            name = cfg.name,
            owner = cfg.owner,
            itemCount = #pl.items,
        }, "cave_shop_beacon")
        drawMonitor(mon, cfg, sm, status)
    end

    local function deliverItem(item, qty, bundles)
        local mode = cfg.deliveryMode
        local okP, msgP = true, ""
        if mode == "chest" or mode == "both" then
            okP, msgP = pushFromStock(cfg.stockInv, cfg.outputInv, item.id, qty)
            if not okP then return false, msgP end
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
        local sm = getStockMap(cfg.stockInv)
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
        local sm = getStockMap(cfg.stockInv)
        if cursor > #cfg.items then cursor = math.max(1, #cfg.items) end

        term.setBackgroundColor(colors.black)
        term.clear()
        writePad(term, 1, " CaveCorp Shop  |  " .. cfg.name .. "  [#" .. cfg.code .. "]", colors.black, colors.yellow)
        local linkTxt = hubID and ("Hub:#" .. hubID) or (okModem and "Hub:Searching" or "NO MODEM")
        local monTxt = monSide and ("Mon:" .. monSide) or "No Mon"
        writePad(term, 2, string.format(" %s | %s | Mode:%s | Rev:C$%d", linkTxt, monTxt, cfg.deliveryMode:upper(), math.floor(cfg.revenue or 0)),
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
            writePad(term, 7, "  Press [A] to auto-scan your Stock chest/vault", colors.lightGray, colors.black)
            writePad(term, 8, "  Press [H] for Wiring Guide, or [N] Add item.", colors.lime, colors.black)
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

        writePad(term, h - 1, " * " .. status, colors.yellow, colors.black)
        writePad(term, h, " [A]Scan [N]Add [T]Test [S]Set [H]Guide [D]Del [Q]X", colors.white, colors.gray)
        drawMonitor(mon, cfg, sm, status)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == beaconTimer then
            registerWithHub()
            beaconTimer = os.startTimer(6)
        elseif ev == "rednet_message" and type(b) == "table" then
            if b.type == "shop_register_ack" then
                hubID = a
                if b.payload and b.payload.code then cfg.code = b.payload.code end
            elseif b.type == "shop_dispense" and b.payload then
                local ord = b.payload
                local found = nil
                for _, it in ipairs(cfg.items) do
                    if it.id == ord.itemId then found = it; break end
                end
                local dOk, dMsg
                if not found then
                    dOk, dMsg = false, "Item removed"
                else
                    dOk, dMsg = deliverItem(found, tonumber(ord.qty) or found.qty, tonumber(ord.bundles) or 1)
                end
                if dOk then
                    cfg.revenue = (cfg.revenue or 0) + (tonumber(ord.total) or 0)
                    cfg.sales[#cfg.sales + 1] = tostring(ord.buyer) .. " x" .. tostring(ord.qty) .. " " .. tostring(ord.itemName) .. " C$" .. tostring(ord.total)
                    if #cfg.sales > 30 then table.remove(cfg.sales, 1) end
                    save()
                    status = "Sold " .. tostring(ord.qty) .. "x " .. tostring(ord.itemName) .. " (+C$" .. tostring(ord.total) .. ")"
                else
                    status = "Failed: " .. tostring(dMsg) .. " (refunded)"
                end
                pcall(Transport.send, a, Protocol.makeEnvelope("shop_dispense_ack", {
                    orderID = ord.orderID,
                    ok = dOk,
                    reason = dMsg,
                }, { success = dOk }), config.network.protocol)
                registerWithHub()
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then break
            elseif ch == "h" then showWiringGuide()
            elseif ch == "a" then scanStock()
            elseif ch == "s" then runWizard(cfg); registerWithHub()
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
                local tOk, tMsg = deliverItem(it, it.qty, 1)
                status = (tOk and "Test OK: " or "Test FAIL: ") .. tostring(tMsg)
            elseif ch == "d" and cfg.items[cursor] then
                local rem = table.remove(cfg.items, cursor)
                save()
                status = "Removed " .. tostring(rem and rem.name or "item")
                registerWithHub()
            elseif ch == "r" then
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
                    status = it.name .. " C$" .. it.price .. ": Buy on Phone > Shops > #" .. tostring(cfg.code)
                end
            else
                status = "Open CaveOS > Shops > #" .. tostring(cfg.code) .. " to BUY!"
            end
        elseif ev == "mouse_click" then
            if c == h then
                if b <= 8 then scanStock()
                elseif b <= 15 then
                    local iid = askLine("Item ID (e.g. minecraft:iron_ingot):", "")
                    if iid and iid ~= "" then
                        local it = { id = iid, name = cleanItemName(iid), price = 10, qty = 1 }
                        cfg.items[#cfg.items + 1] = it; cursor = #cfg.items; editItem(it)
                    end
                elseif b <= 23 and cfg.items[cursor] then
                    local it = cfg.items[cursor]
                    local tOk, tMsg = deliverItem(it, it.qty, 1)
                    status = (tOk and "Test OK: " or "Test FAIL: ") .. tostring(tMsg)
                elseif b <= 30 then runWizard(cfg); registerWithHub()
                elseif b <= 39 then showWiringGuide()
                elseif b <= 46 and cfg.items[cursor] then
                    local rem = table.remove(cfg.items, cursor); save()
                    status = "Removed " .. tostring(rem and rem.name or "item"); registerWithHub()
                elseif b >= 47 then break end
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
