-- cave/apps/shop.lua
-- CaveCorp Shop & Logistics Checkout App for CaveOS (26x20).
-- Available exclusively to Owner-verified Shopkeeps. Supports 1-button Chest buy,
-- wireless Create Stock Keepers, Create Train Stations / Post Offices, and PNC:R Drones.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Notify = require("cave.os.notify")
local Storage = require("cave.shared.storage")
local GpsClient = require("cave.os.gps_client")

local ShopApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function askInput(title, prompt, theme)
    Notify.setInputBusy(true)
    term.setBackgroundColor(theme.interface.background)
    term.clear()
    writePad(1, " " .. title, colors.black, colors.yellow)
    writePad(4, " " .. prompt, theme.interface.text, theme.interface.background)
    term.setCursorPos(2, 6)
    term.setBackgroundColor(theme.interface.panel)
    term.setTextColor(colors.white)
    term.write(string.rep(" ", 22))
    term.setCursorPos(3, 6)
    local val = read()
    Notify.setInputBusy(false)
    if not val or val == "" then return nil end
    return val
end

local function pickDeliveryMethod(shop, gpsRef, theme)
    local opts = {}
    local modes = type(shop.deliveryModes) == "table" and shop.deliveryModes or { shop.deliveryMode or "chest" }
    local seen = {}
    for _, m in ipairs(modes) do
        if m == "chest" or m == "both" or m == "redstone" then
            if not seen["local"] then
                seen["local"] = true
                opts[#opts + 1] = { label = "Shop Pickup / Chest", delivery = m, station = "" }
            end
        elseif m == "stock_keeper" then
            opts[#opts + 1] = { label = "Create Stock Keeper", delivery = "stock_keeper", station = "" }
        elseif m == "train" then
            local sts = type(shop.stations) == "table" and shop.stations or {}
            if #sts == 0 then
                opts[#opts + 1] = { label = "Train -> Main Station", delivery = "train", station = "Main Station" }
            else
                for _, sName in ipairs(sts) do
                    opts[#opts + 1] = { label = "Train: " .. tostring(sName):sub(1, 16), delivery = "train", station = tostring(sName) }
                end
            end
        elseif m == "drone" then
            local fix = GpsClient.getLastFix() or gpsRef.gps
            local cTag = fix and string.format("%d,%d,%d", math.floor(fix.x), math.floor(fix.y), math.floor(fix.z)) or "Set X,Y,Z"
            opts[#opts + 1] = { label = "Drone (" .. cTag .. ")", delivery = "drone", coords = fix, askCoords = (fix == nil) }
            opts[#opts + 1] = { label = "Drone (Custom X,Y,Z)", delivery = "drone", askCoords = true }
        end
    end
    if #opts <= 1 then
        return opts[1] or { delivery = shop.deliveryMode or "chest", station = "" }
    end

    local idx = 1
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Delivery Method", colors.black, colors.yellow)
        for i = 1, math.min(#opts, h - 4) do
            local sel = (i == idx)
            writePad(2 + i, (sel and "> " or "  ") .. opts[i].label,
                sel and colors.black or theme.interface.text,
                sel and colors.lime or theme.interface.background)
        end
        writePad(h, " Ent=Pick   [Q]Cancel", theme.interface.text, theme.interface.panel)
        local ev, a, _, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then idx = idx > 1 and idx - 1 or #opts
            elseif ch == "s" then idx = idx < #opts and idx + 1 or 1
            elseif ch == "q" then return nil end
        elseif ev == "key" then
            if a == keys.up then idx = idx > 1 and idx - 1 or #opts
            elseif a == keys.down then idx = idx < #opts and idx + 1 or 1
            elseif a == keys.enter then break
            elseif a == keys.escape then return nil end
        elseif ev == "mouse_click" then
            if c == h then return nil
            elseif c >= 3 and c < 3 + #opts then idx = c - 2; break end
        end
    end

    local picked = opts[idx]
    if picked.askCoords then
        local raw = askInput("Drone Drop Coords", "Enter X Y Z (spaces):", theme)
        if not raw then return nil end
        local x, y, z = raw:match("^%s*(%-?%d+)[,%s]+(%-?%d+)[,%s]+(%-?%d+)%s*$")
        if not x then return nil end
        picked.coords = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
    end
    return picked
end

local function browseShop(net, shop, balRef, gpsRef, theme, hbRef)
    local cursor = 1
    local scroll = 1
    local status = ""
    local items = shop.items or {}
    local curMethod = {
        label = (shop.deliveryMode == "stock_keeper" and "StockKeeper")
            or (shop.deliveryMode == "train" and "Train")
            or (shop.deliveryMode == "drone" and "Drone")
            or "Shop/Chest",
        delivery = (shop.deliveryMode == "multi" and "chest") or shop.deliveryMode or "chest",
        station = (type(shop.stations) == "table" and shop.stations[1]) or "",
        coords = GpsClient.getLastFix() or gpsRef.gps,
    }
    local multiOpt = (type(shop.deliveryModes) == "table" and #shop.deliveryModes > 1) or shop.droneEnabled or (#(shop.stations or {}) > 0)

    local function triggerBuy(it, bundles)
        if not it then return end
        local bCnt = math.max(1, math.floor(tonumber(bundles) or 1))
        local coords = curMethod.coords or GpsClient.getLastFix() or gpsRef.gps
        if curMethod.delivery == "drone" and not coords then
            local raw = askInput("Drone GPS Coords", "Enter X Y Z:", theme)
            if not raw then status = "Drone needs X Y Z"; return end
            local x, y, z = raw:match("^%s*(%-?%d+)[,%s]+(%-?%d+)[,%s]+(%-?%d+)%s*$")
            if not x then status = "Bad coords (use: X Y Z)"; return end
            coords = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
            curMethod.coords = coords
        end
        ClientNet.send(net, "shop_buy", {
            shopID = shop.shopID,
            code = shop.code,
            itemId = it.id,
            bundles = bCnt,
            delivery = curMethod.delivery,
            station = curMethod.station,
            coords = coords,
        })
        status = "Sending " .. tostring(it.qty * bCnt) .. "x via " .. curMethod.label .. "..."
    end

    while true do
        local w, h = term.getSize()
        if cursor > #items then cursor = math.max(1, #items) end
        local maxR = math.max(1, math.floor((h - 7) / 2))
        if cursor < scroll then scroll = cursor end
        if cursor >= scroll + maxR then scroll = cursor - maxR + 1 end
        if scroll < 1 then scroll = 1 end

        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " " .. tostring(shop.name):sub(1, w - 7) .. " #" .. tostring(shop.code), colors.black, colors.yellow)
        writePad(2, " Bal: C$" .. tostring(balRef.bal or 0) .. "  Own:" .. tostring(shop.owner or "?"):sub(1, 9),
            colors.lime, theme.interface.panel)

        if #items == 0 then
            writePad(5, " No items stocked yet.", theme.interface.muted, theme.interface.background)
        else
            for row = 1, maxR do
                local idx = scroll + row - 1
                local it = items[idx]
                if not it then break end
                local sel = (idx == cursor)
                local bg = sel and theme.interface.panel or theme.interface.background
                local y = 3 + (row - 1) * 2
                writePad(y, string.format("%s %-15s C$%d", sel and ">" or " ", it.name:sub(1, 15), it.price),
                    sel and colors.yellow or colors.white, bg)
                local stk = (it.mode == "redstone") and "READY" or (tostring(it.stock or 0) .. " left")
                writePad(y + 1, string.format("   %dx / bundle   %s", it.qty, stk), theme.interface.muted, bg)
            end
        end

        if multiOpt then
            writePad(h - 3, " [D]Via: " .. tostring(curMethod.label):sub(1, 16), colors.cyan, theme.interface.panel)
        end

        local selItem = items[cursor]
        if selItem then
            local bTxt = string.format(" [  BUY %dx  (C$%d)  ]", selItem.qty, selItem.price)
            writePad(h - 2, bTxt, colors.black, colors.lime)
        else
            writePad(h - 2, " (Select an item)", theme.interface.muted, theme.interface.panel)
        end

        if status ~= "" then
            writePad(h - 1, " * " .. status, colors.yellow, theme.interface.background)
        end
        writePad(h, " [B]Buy [D]Via [M]xN [Q]", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "shop_buy_result" and b.payload then
                status = tostring(b.payload.message or "")
                if b.payload.balance then balRef.bal = b.payload.balance end
                if b.payload.delivered or b.payload.refunded then
                    ClientNet.send(net, "shop_list_request", {})
                end
            elseif b.type == "shop_list" and b.payload then
                balRef.bal = b.payload.balance or balRef.bal
                if b.payload.gps then gpsRef.gps = b.payload.gps end
                for _, s in ipairs(b.payload.shops or {}) do
                    if s.shopID == shop.shopID then
                        shop = s; items = s.items or {}; break
                    end
                end
            else
                ClientNet.handleIncoming(net, a, b)
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then return
            elseif ch == "w" then cursor = cursor > 1 and cursor - 1 or math.max(1, #items)
            elseif ch == "s" then cursor = cursor < #items and cursor + 1 or 1
            elseif ch == "b" or ch == " " then triggerBuy(items[cursor], 1)
            elseif ch == "d" then
                local m = pickDeliveryMethod(shop, gpsRef, theme)
                if m then curMethod = m; status = "Delivery: " .. m.label end
            elseif ch == "m" and items[cursor] then
                local it = items[cursor]
                local bRaw = askInput("Buy " .. it.name, "Bundles of " .. it.qty .. "x (C$" .. it.price .. " ea):", theme)
                local bCnt = math.floor(tonumber(bRaw) or 0)
                if bCnt >= 1 then triggerBuy(it, bCnt) end
            elseif ch == "r" then ClientNet.send(net, "shop_list_request", {}); status = "Refreshing..." end
        elseif ev == "key" then
            if a == keys.escape then return
            elseif a == keys.up then cursor = cursor > 1 and cursor - 1 or math.max(1, #items)
            elseif a == keys.down then cursor = cursor < #items and cursor + 1 or 1
            elseif a == keys.pageUp then cursor = math.max(1, cursor - maxR)
            elseif a == keys.pageDown then cursor = math.min(math.max(1, #items), cursor + maxR)
            elseif a == keys.enter and items[cursor] then
                triggerBuy(items[cursor], 1)
            end
        elseif ev == "mouse_scroll" then
            if a < 0 and cursor > 1 then cursor = cursor - 1
            elseif a > 0 and cursor < #items then cursor = cursor + 1 end
        elseif ev == "mouse_click" then
            if c == h - 3 and multiOpt then
                local m = pickDeliveryMethod(shop, gpsRef, theme)
                if m then curMethod = m; status = "Delivery: " .. m.label end
            elseif c == h - 2 and items[cursor] then
                triggerBuy(items[cursor], 1)
            elseif c == h then
                if b <= 7 and items[cursor] then triggerBuy(items[cursor], 1)
                elseif b <= 14 then
                    local m = pickDeliveryMethod(shop, gpsRef, theme)
                    if m then curMethod = m; status = "Delivery: " .. m.label end
                elseif b <= 20 and items[cursor] then
                    local it = items[cursor]
                    local bRaw = askInput("Buy " .. it.name, "Bundles of " .. it.qty .. "x (C$" .. it.price .. " ea):", theme)
                    local bCnt = math.floor(tonumber(bRaw) or 0)
                    if bCnt >= 1 then triggerBuy(it, bCnt) end
                else return end
            elseif c >= 3 and c < h - 3 then
                local idx = scroll + math.floor((c - 3) / 2)
                if items[idx] then
                    if idx == cursor then
                        triggerBuy(items[idx], 1)
                    else
                        cursor = idx
                    end
                end
            end
        end
    end
end

function ShopApp.run(settings, theme)
    local net = ClientNet.new()
    local mOk = ClientNet.ensureModem()
    if not mOk then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " CaveCorp Shops", colors.black, colors.red)
        writePad(4, " Attach an Ender Modem!", theme.interface.text, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end
    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " CaveCorp Shops", colors.black, colors.yellow)
    writePad(4, " Connecting to Hub...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Hub Offline", colors.white, colors.red)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end
    pcall(GpsClient.sendToNet, net, settings, ClientNet, false)

    local shops = {}
    local balRef = { bal = 0 }
    local gpsRef = { gps = GpsClient.getLastFix() }
    local canCoins = false
    local cursor = 1
    local scroll = 1
    local status = "Loading shops..."
    local hbRef = { id = os.startTimer(config.network.heartbeatInterval) }
    ClientNet.send(net, "shop_list_request", {})

    while true do
        local _, h = term.getSize()
        if cursor > #shops then cursor = math.max(1, #shops) end
        local maxR = math.max(1, math.floor((h - 6) / 2))
        if cursor < scroll then scroll = cursor end
        if cursor >= scroll + maxR then scroll = cursor - maxR + 1 end
        if scroll < 1 then scroll = 1 end

        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " CaveCorp Shops (" .. #shops .. ")", colors.black, colors.yellow)
        writePad(2, canCoins and (" Wallet: C$" .. tostring(balRef.bal)) or " CaveCoins locked on Hub",
            canCoins and colors.lime or colors.orange, theme.interface.panel)

        if #shops == 0 then
            writePad(5, " No online shops yet.", theme.interface.muted, theme.interface.background)
            writePad(7, " Build one: install.lua", theme.interface.muted, theme.interface.background)
            writePad(8, " -> Role 7 (Shop/Logistics)", colors.yellow, theme.interface.background)
        else
            for row = 1, maxR do
                local idx = scroll + row - 1
                local s = shops[idx]
                if not s then break end
                local sel = (idx == cursor)
                local bg = sel and theme.interface.panel or theme.interface.background
                local y = 3 + (row - 1) * 2
                writePad(y, string.format("%s %-16s #%s", sel and ">" or " ", s.name:sub(1, 16), s.code),
                    sel and colors.yellow or colors.white, bg)
                local tags = {}
                if #(s.stations or {}) > 0 then tags[#tags + 1] = "TRN" end
                if s.droneEnabled then tags[#tags + 1] = "DRN" end
                local tStr = #tags > 0 and (" " .. table.concat(tags, "/")) or ""
                writePad(y + 1, string.format("   %s | %d itm%s", tostring(s.owner or "?"):sub(1, 8), #(s.items or {}), tStr),
                    theme.interface.muted, bg)
            end
        end

        if shops[cursor] then
            writePad(h - 2, " [  OPEN SHOP #" .. tostring(shops[cursor].code) .. "  ]", colors.black, colors.lime)
        else
            writePad(h - 2, " [C] Enter 4-Digit #CODE", colors.white, theme.interface.panel)
        end
        if status ~= "" then writePad(h - 1, " * " .. status, colors.yellow, theme.interface.background) end
        writePad(h, " [C]Code [R]Ref  [Q]Exit", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "shop_list" and b.payload then
                if b.payload.denied then
                    term.setBackgroundColor(theme.interface.background); term.clear()
                    writePad(1, " Verified Shopkeeps Only", colors.white, colors.red)
                    writePad(4, " Access restricted by Owner.", theme.interface.text, theme.interface.background)
                    writePad(6, " Ask Owner to verify you in", theme.interface.muted, theme.interface.background)
                    writePad(7, " Admin > Shopkeeps.", colors.yellow, theme.interface.background)
                    writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
                    Storage.waitAnyKey()
                    ClientNet.disconnect(net)
                    return
                end
                shops = b.payload.shops or {}
                balRef.bal = b.payload.balance or 0
                if b.payload.gps then gpsRef.gps = b.payload.gps end
                canCoins = (b.payload.canCoins == true)
                status = (#shops > 0) and "Pick shop -> [BUY]!" or "No shops online"
            else
                ClientNet.handleIncoming(net, a, b)
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then ClientNet.disconnect(net); return
            elseif ch == "w" then cursor = cursor > 1 and cursor - 1 or math.max(1, #shops)
            elseif ch == "s" then cursor = cursor < #shops and cursor + 1 or 1
            elseif ch == "r" then ClientNet.send(net, "shop_list_request", {}); status = "Refreshing..."
            elseif ch == " " and shops[cursor] then
                browseShop(net, shops[cursor], balRef, gpsRef, theme, hbRef)
                ClientNet.send(net, "shop_list_request", {})
            elseif ch == "c" then
                local code = askInput("Shop Code", "Enter 4-digit #CODE:", theme)
                if code then
                    for _, s in ipairs(shops) do
                        if tostring(s.code) == tostring(code):gsub("#", "") then
                            browseShop(net, s, balRef, gpsRef, theme, hbRef)
                            ClientNet.send(net, "shop_list_request", {})
                            break
                        end
                    end
                end
            end
        elseif ev == "key" then
            if a == keys.escape then ClientNet.disconnect(net); return
            elseif a == keys.up then cursor = cursor > 1 and cursor - 1 or math.max(1, #shops)
            elseif a == keys.down then cursor = cursor < #shops and cursor + 1 or 1
            elseif a == keys.pageUp then cursor = math.max(1, cursor - maxR)
            elseif a == keys.pageDown then cursor = math.min(math.max(1, #shops), cursor + maxR)
            elseif a == keys.enter and shops[cursor] then
                browseShop(net, shops[cursor], balRef, gpsRef, theme, hbRef)
                ClientNet.send(net, "shop_list_request", {})
            end
        elseif ev == "mouse_scroll" then
            if a < 0 and cursor > 1 then cursor = cursor - 1
            elseif a > 0 and cursor < #shops then cursor = cursor + 1 end
        elseif ev == "mouse_click" then
            if c == h - 2 then
                if shops[cursor] then
                    browseShop(net, shops[cursor], balRef, gpsRef, theme, hbRef)
                    ClientNet.send(net, "shop_list_request", {})
                else
                    local code = askInput("Shop Code", "Enter 4-digit #CODE:", theme)
                    if code then
                        for _, s in ipairs(shops) do
                            if tostring(s.code) == tostring(code):gsub("#", "") then
                                browseShop(net, s, balRef, gpsRef, theme, hbRef)
                                ClientNet.send(net, "shop_list_request", {})
                                break
                            end
                        end
                    end
                end
            elseif c == h then
                if b <= 8 then
                    local code = askInput("Shop Code", "Enter 4-digit #CODE:", theme)
                    if code then
                        for _, s in ipairs(shops) do
                            if tostring(s.code) == tostring(code):gsub("#", "") then
                                browseShop(net, s, balRef, gpsRef, theme, hbRef)
                                ClientNet.send(net, "shop_list_request", {})
                                break
                            end
                        end
                    end
                elseif b <= 16 then ClientNet.send(net, "shop_list_request", {}); status = "Refreshing..."
                else ClientNet.disconnect(net); return end
            elseif c >= 3 and c < h - 2 then
                local idx = scroll + math.floor((c - 3) / 2)
                if shops[idx] then
                    cursor = idx
                    browseShop(net, shops[idx], balRef, gpsRef, theme, hbRef)
                    ClientNet.send(net, "shop_list_request", {})
                end
            end
        end
    end
end

return ShopApp
