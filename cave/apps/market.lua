-- cave/apps/market.lua
-- Cave Market & Jobs Board for CaveOS (26x20).
-- Zero-trust player-to-player listings (WTB / WTS / SVC / JOB) with direct DM links.
-- Never accesses player inventories or chests.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")

local MarketApp = {}

local CATS = { "ALL", "WTB", "WTS", "SVC", "JOB" }
local CAT_COLORS = {
    WTB = colors.lightBlue,
    WTS = colors.lime,
    SVC = colors.magenta,
    JOB = colors.yellow,
}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function askInput(title, label, theme, hint)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background)
    term.clear()
    writePad(1, " " .. tostring(title or "Input"), colors.black, colors.lime)
    writePad(3, " " .. tostring(label or ""), theme.interface.muted, theme.interface.background)
    writePad(5, string.rep(" ", w), theme.interface.text, theme.interface.panel)
    if hint and hint ~= "" then
        writePad(7, " " .. tostring(hint), theme.interface.muted, theme.interface.background)
    end
    writePad(h, " Enter=OK   Empty=Cancel", theme.interface.muted, theme.interface.panel)
    Notify.setInputBusy(true)
    term.setCursorPos(2, 5)
    term.setTextColor(theme.interface.text)
    term.setBackgroundColor(theme.interface.panel)
    term.setCursorBlink(true)
    local raw = read()
    term.setCursorBlink(false)
    Notify.setInputBusy(false)
    if not raw then return nil end
    local clean = raw:gsub("^%s+", ""):gsub("%s+$", "")
    if clean == "" then return nil end
    return clean
end

local function dmThreadId(u1, u2)
    local a = tostring(u1 or ""):lower()
    local b = tostring(u2 or ""):lower()
    if a <= b then return "dm:" .. a .. ":" .. b end
    return "dm:" .. b .. ":" .. a
end

local function waitReply(net, types, timeoutSec)
    local want = {}
    for _, t in ipairs(types) do want[t] = true end
    local t = os.startTimer(timeoutSec or 3.5)
    while true do
        local ev, a, b = os.pullEvent()
        if ev == "timer" and a == t then
            return nil
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" and want[b.type] then
            return b
        end
    end
end

local function pickCategory(theme)
    local opts = {
        { id = "WTS", label = "Selling Item (WTS)" },
        { id = "WTB", label = "Looking For (WTB)" },
        { id = "SVC", label = "Offer Service (SVC)" },
        { id = "JOB", label = "Post Job/Bounty (JOB)" },
    }
    local idx = 1
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Post Category", colors.black, colors.lime)
        for i = 1, #opts do
            local sel = (i == idx)
            writePad(3 + i, (sel and "> " or "  ") .. opts[i].label,
                sel and colors.black or theme.interface.text,
                sel and theme.interface.accent or theme.interface.background)
        end
        writePad(h, " Ent=Pick   [Q]Cancel", theme.interface.text, theme.interface.panel)
        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then idx = idx > 1 and idx - 1 or #opts
            elseif ch == "s" then idx = idx < #opts and idx + 1 or 1
            elseif ch == "q" then return nil end
        elseif ev == "key" then
            if a == keys.up then idx = idx > 1 and idx - 1 or #opts
            elseif a == keys.down then idx = idx < #opts and idx + 1 or 1
            elseif a == keys.enter then return opts[idx].id
            elseif a == keys.escape then return nil end
        elseif ev == "mouse_click" then
            if c >= 4 and c < 4 + #opts then return opts[c - 3].id
            elseif c == h then return nil end
        end
    end
end

local function openListingDetail(net, settings, item, theme, hbRef)
    local status = ""
    local isMine = tostring(item.author or ""):lower() == tostring(net.username or ""):lower()
    local roleMatch = (tostring(settings.cachedRoleUser or ""):lower() == tostring(settings.username or ""):lower())
    local isStaff = roleMatch and (settings.cachedRole == "owner" or settings.cachedRole == "admin")

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        local catBg = CAT_COLORS[item.category] or colors.lime
        writePad(1, " [" .. tostring(item.category) .. "] " .. tostring(item.title):sub(1, w - 8), colors.black, catBg)
        writePad(3, " By: " .. tostring(item.author or "?"), theme.interface.text, theme.interface.background)
        local priceLine = " Price: " .. tostring(item.price or "Offer")
        if (tonumber(item.coinPrice) or 0) > 0 then
            priceLine = priceLine .. " (" .. math.floor(item.coinPrice) .. "PC)"
        end
        writePad(4, priceLine, colors.yellow, theme.interface.background)
        writePad(5, " Status: " .. tostring(item.status or "open"):upper(),
            item.status == "claimed" and colors.orange or colors.lime, theme.interface.background)
        if item.claimedBy then
            writePad(6, " Claimed: " .. tostring(item.claimedBy), theme.interface.muted, theme.interface.background)
        end

        -- Wrap description
        local desc = tostring(item.desc or "")
        if desc == "" then desc = "No extra details." end
        local maxCols = math.max(10, w - 2)
        local ry = 8
        local pos = 1
        while pos <= #desc and ry <= h - 6 do
            writePad(ry, " " .. desc:sub(pos, pos + maxCols - 1), theme.interface.text, theme.interface.background)
            pos = pos + maxCols
            ry = ry + 1
        end

        local rowAct = h - 4
        if not isMine then
            writePad(rowAct, " [M] Message " .. tostring(item.author):sub(1, 10), theme.interface.accent, theme.interface.background)
            rowAct = rowAct + 1
            if item.status == "open" then
                writePad(rowAct, " [C] Claim / Accept", colors.lime, theme.interface.background)
                rowAct = rowAct + 1
            end
        end
        if isMine or isStaff then
            writePad(rowAct, " [X] Close Listing", colors.red, theme.interface.background)
        end

        if status ~= "" then
            writePad(h - 1, " " .. status, colors.yellow, theme.interface.background)
        end
        writePad(h, " [M]DM [C]Claim [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then return "back"
            elseif ch == "m" and not isMine then
                Notify.setPendingOpenThread({
                    threadID = dmThreadId(net.username, item.author),
                    threadKind = "dm",
                    threadName = item.author,
                    sender = item.author,
                })
                return "dm"
            elseif ch == "c" and not isMine and item.status == "open" then
                ClientNet.send(net, "market_claim", { id = item.id })
                local r = waitReply(net, { "market_result" }, 3.5)
                if r and r.payload then
                    status = tostring(r.payload.message or "Updated")
                    if r.success and r.payload.listing then item = r.payload.listing end
                else
                    status = "Hub timeout"
                end
            elseif ch == "x" and (isMine or isStaff) then
                ClientNet.send(net, "market_close", { id = item.id })
                local r = waitReply(net, { "market_result" }, 3.5)
                if r and r.success then return "closed" end
                status = (r and r.payload and r.payload.message) or "Failed"
            end
        elseif ev == "key" and a == keys.escape then
            return "back"
        elseif ev == "mouse_click" then
            if c == h then
                if b <= 7 and not isMine then
                    Notify.setPendingOpenThread({
                        threadID = dmThreadId(net.username, item.author),
                        threadKind = "dm",
                        threadName = item.author,
                        sender = item.author,
                    })
                    return "dm"
                elseif b <= 15 and not isMine and item.status == "open" then
                    ClientNet.send(net, "market_claim", { id = item.id })
                    local r = waitReply(net, { "market_result" }, 3.5)
                    if r and r.payload then
                        status = tostring(r.payload.message or "Updated")
                        if r.success and r.payload.listing then item = r.payload.listing end
                    end
                else
                    return "back"
                end
            end
        end
    end
end

function MarketApp.run(settings, theme)
    local net = ClientNet.new()
    local mOk, mErr = ClientNet.ensureModem()
    if not mOk then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(4, " Attach an Ender Modem.", theme.interface.text, theme.interface.background)
        if mErr then writePad(6, " " .. tostring(mErr), theme.interface.muted, theme.interface.background) end
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " Market & Jobs", colors.black, colors.lime)
    writePad(3, " Connecting to Hub...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Hub Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    local catIdx = 1
    local listings = {}
    local cursor = 1
    local scroll = 0
    local status = "Zero-trust board"
    local hbRef = { id = os.startTimer(config.network.heartbeatInterval) }
    ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })

    local function doPost()
        local cat = pickCategory(theme)
        if not cat then return end
        local title = askInput("Post " .. cat, "Short title (max 28):", theme, "e.g. 64 Iron Ingots")
        if not title then return end
        local price = askInput("Price / Reward", "Price or trade offer:", theme, "e.g. 8 diamonds / 50 CC") or "Offer"
        local desc = askInput("Details", "Optional description:", theme, "Meeting spot, qty, notes") or ""
        local coinRaw = askInput("CaveCoins?", "Optional CC amount (0=none):", theme, "Purely informational")
        local coinVal = math.max(0, math.floor(tonumber(coinRaw) or 0))
        ClientNet.send(net, "market_post", {
            category = cat,
            title = title,
            price = price,
            desc = desc,
            coinPrice = coinVal,
        })
        local r = waitReply(net, { "market_result" }, 3.5)
        if r and r.payload then
            status = tostring(r.payload.message or "Posted")
            if type(r.payload.listings) == "table" then
                ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })
            end
        else
            status = "Hub timeout"
        end
    end

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Market & Jobs Board", colors.black, colors.lime)

        -- Category filter bar (row 2)
        writePad(2, "", theme.interface.muted, theme.interface.panel)
        local tx = 1
        for i = 1, #CATS do
            local act = (i == catIdx)
            term.setCursorPos(tx, 2)
            term.setBackgroundColor(act and (CAT_COLORS[CATS[i]] or colors.white) or theme.interface.panel)
            term.setTextColor(act and colors.black or theme.interface.text)
            local lbl = " " .. CATS[i] .. " "
            term.write(lbl)
            tx = tx + #lbl
        end

        local listStart = 3
        local maxRows = math.max(1, math.floor((h - 5) / 2))
        if cursor < 1 then cursor = 1 end
        if cursor > #listings then cursor = math.max(1, #listings) end
        if cursor <= scroll then scroll = cursor - 1 end
        if cursor > scroll + maxRows then scroll = cursor - maxRows end

        if #listings == 0 then
            writePad(5, " No listings in " .. CATS[catIdx] .. ".", theme.interface.muted, theme.interface.background)
            writePad(7, " Press [P] to post one!", theme.interface.accent, theme.interface.background)
        else
            for i = 1, maxRows do
                local idx = scroll + i
                local item = listings[idx]
                if not item then break end
                local ry = listStart + (i - 1) * 2
                local sel = (idx == cursor)
                local bg = sel and theme.interface.panel or theme.interface.background
                local tag = "[" .. tostring(item.category or "?") .. "]"
                writePad(ry, "", theme.interface.text, bg)
                term.setCursorPos(1, ry)
                term.setBackgroundColor(bg)
                term.setTextColor(CAT_COLORS[item.category] or colors.lime)
                term.write(sel and ">" or " ")
                term.write(tag .. " ")
                term.setTextColor(sel and colors.white or theme.interface.text)
                term.write(tostring(item.title):sub(1, w - 7))
                local sub = "  " .. tostring(item.author):sub(1, 10) .. " | " .. tostring(item.price):sub(1, 10)
                if item.status == "claimed" then sub = "  [CLAIMED] " .. tostring(item.claimedBy or "") end
                writePad(ry + 1, sub, item.status == "claimed" and colors.orange or theme.interface.muted, bg)
            end
        end

        if status ~= "" then
            writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
        end
        writePad(h, " [P]Post [Tab]Cat [Q]Exit", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "market_list" and b.payload then
                listings = b.payload.listings or {}
                cursor = 1; scroll = 0
            elseif b.type == "msg_received" then
                Notify.pushFromEnvelope(b, net.username)
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then cursor = cursor > 1 and cursor - 1 or math.max(1, #listings)
            elseif ch == "s" then cursor = cursor < #listings and cursor + 1 or 1
            elseif ch == "p" then doPost()
            elseif ch == "r" then ClientNet.send(net, "market_list_request", { category = CATS[catIdx] }); status = "Refreshed"
            elseif ch == "q" then ClientNet.disconnect(net); return end
        elseif ev == "key" then
            if a == keys.up then cursor = cursor > 1 and cursor - 1 or math.max(1, #listings)
            elseif a == keys.down then cursor = cursor < #listings and cursor + 1 or 1
            elseif a == keys.tab then
                catIdx = (catIdx % #CATS) + 1
                ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })
            elseif a == keys.enter and listings[cursor] then
                local res = openListingDetail(net, settings, listings[cursor], theme, hbRef)
                if res == "dm" then
                    ClientNet.disconnect(net)
                    local okM, MessagesApp = pcall(require, "cave.apps.messages")
                    if okM and MessagesApp then MessagesApp.run(settings, theme) end
                    return
                end
                ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })
            elseif a == keys.escape then
                ClientNet.disconnect(net); return
            end
        elseif ev == "mouse_click" then
            local nAct = Notify.handleClick(b, c, w)
            if not nAct then
                if c == 2 then
                    local x = 1
                    for i = 1, #CATS do
                        local lw = #CATS[i] + 2
                        if b >= x and b < x + lw then
                            catIdx = i
                            ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })
                            break
                        end
                        x = x + lw
                    end
                elseif c == h then
                    if b <= 8 then doPost()
                    elseif b <= 18 then
                        catIdx = (catIdx % #CATS) + 1
                        ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })
                    else ClientNet.disconnect(net); return end
                elseif c >= listStart and c < listStart + maxRows * 2 then
                    local slot = math.floor((c - listStart) / 2) + 1
                    local idx = scroll + slot
                    if listings[idx] then
                        cursor = idx
                        local res = openListingDetail(net, settings, listings[idx], theme, hbRef)
                        if res == "dm" then
                            ClientNet.disconnect(net)
                            local okM, MessagesApp = pcall(require, "cave.apps.messages")
                            if okM and MessagesApp then MessagesApp.run(settings, theme) end
                            return
                        end
                        ClientNet.send(net, "market_list_request", { category = CATS[catIdx] })
                    end
                end
            end
        end
    end
end

return MarketApp
