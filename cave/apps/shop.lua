-- cave/apps/shop.lua
-- CaveCorp Shop Browser & Checkout App for CaveOS (26x20).
-- Discover Create & Chest shops by Hub listing, nearby beacon, or 4-digit #CODE.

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

local function browseShop(net, shop, balRef, theme, hbRef)
    local cursor = 1
    local scroll = 1
    local status = ""
    local items = shop.items or {}

    local function triggerBuy(it, bundles)
        if not it then return end
        local bCnt = math.max(1, math.floor(tonumber(bundles) or 1))
        ClientNet.send(net, "shop_buy", { shopID = shop.shopID, code = shop.code, itemId = it.id, bundles = bCnt })
        status = "Dispensing " .. tostring(it.qty * bCnt) .. "x " .. tostring(it.name):sub(1, 10) .. "..."
    end

    while true do
        local w, h = term.getSize()
        if cursor > #items then cursor = math.max(1, #items) end
        local maxR = math.max(1, math.floor((h - 6) / 2))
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
        writePad(h, " [B]Buy [M]Qty [R]Ref [Q]", theme.interface.text, theme.interface.panel)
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
            if c == h - 2 and items[cursor] then
                triggerBuy(items[cursor], 1)
            elseif c == h then
                if b <= 8 and items[cursor] then triggerBuy(items[cursor], 1)
                elseif b <= 15 and items[cursor] then
                    local it = items[cursor]
                    local bRaw = askInput("Buy " .. it.name, "Bundles of " .. it.qty .. "x (C$" .. it.price .. " ea):", theme)
                    local bCnt = math.floor(tonumber(bRaw) or 0)
                    if bCnt >= 1 then triggerBuy(it, bCnt) end
                elseif b <= 22 then ClientNet.send(net, "shop_list_request", {}); status = "Refreshing..."
                else return end
            elseif c >= 3 and c < h - 2 then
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
            writePad(8, " -> Role 7 (Create Shop)", colors.yellow, theme.interface.background)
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
                writePad(y + 1, string.format("   %s | %d items", tostring(s.owner or "?"):sub(1, 10), #(s.items or {})),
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
                shops = b.payload.shops or {}
                balRef.bal = b.payload.balance or 0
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
                browseShop(net, shops[cursor], balRef, theme, hbRef)
                ClientNet.send(net, "shop_list_request", {})
            elseif ch == "c" then
                local code = askInput("Shop Code", "Enter 4-digit #CODE:", theme)
                if code then
                    for _, s in ipairs(shops) do
                        if tostring(s.code) == tostring(code):gsub("#", "") then
                            browseShop(net, s, balRef, theme, hbRef)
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
                browseShop(net, shops[cursor], balRef, theme, hbRef)
                ClientNet.send(net, "shop_list_request", {})
            end
        elseif ev == "mouse_scroll" then
            if a < 0 and cursor > 1 then cursor = cursor - 1
            elseif a > 0 and cursor < #shops then cursor = cursor + 1 end
        elseif ev == "mouse_click" then
            if c == h - 2 then
                if shops[cursor] then
                    browseShop(net, shops[cursor], balRef, theme, hbRef)
                    ClientNet.send(net, "shop_list_request", {})
                else
                    local code = askInput("Shop Code", "Enter 4-digit #CODE:", theme)
                    if code then
                        for _, s in ipairs(shops) do
                            if tostring(s.code) == tostring(code):gsub("#", "") then
                                browseShop(net, s, balRef, theme, hbRef)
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
                                browseShop(net, s, balRef, theme, hbRef)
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
                    browseShop(net, shops[idx], balRef, theme, hbRef)
                    ClientNet.send(net, "shop_list_request", {})
                end
            end
        end
    end
end

return ShopApp
