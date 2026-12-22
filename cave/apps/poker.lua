-- cave/apps/poker.lua
-- Multiplayer Texas Hold'em Poker for 26x20 CaveOS Pocket Computers.
-- Supports CaveCoins (CC) when Experimental Mode is unlocked AND Practice Chips (CH).

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local ClientNet = require("cave.chess.client_net")
local Notify = require("cave.os.notify")

local PokerApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function drawCard(x, y, card, theme)
    if not card or card == "__" then
        term.setBackgroundColor(colors.green)
        term.setTextColor(colors.lime)
        term.setCursorPos(x, y);     term.write("+-+")
        term.setCursorPos(x, y + 1); term.write("|.|")
        term.setCursorPos(x, y + 2); term.write("+-+")
    elseif card == "??" then
        term.setBackgroundColor(colors.blue)
        term.setTextColor(colors.lightBlue)
        term.setCursorPos(x, y);     term.write("/#\\")
        term.setTextColor(colors.yellow)
        term.setCursorPos(x, y + 1); term.write("|*|")
        term.setTextColor(colors.lightBlue)
        term.setCursorPos(x, y + 2); term.write("\\#/")
    else
        local r = card:sub(1, 1)
        local s = card:sub(2, 2)
        local dispR = (r == "T") and "10" or r
        local isRed = (s == "H" or s == "D")
        local fg = isRed and colors.red or colors.black
        term.setBackgroundColor(colors.white)
        term.setCursorPos(x, y)
        term.setTextColor(fg); term.write(dispR)
        if #dispR == 1 then term.setTextColor(colors.lightGray); term.write(" .") else term.setTextColor(colors.lightGray); term.write(" ") end
        term.setCursorPos(x, y + 1)
        term.setTextColor(colors.lightGray); term.write("|")
        term.setTextColor(fg); term.write(s)
        term.setTextColor(colors.lightGray); term.write("|")
        term.setCursorPos(x, y + 2)
        term.setTextColor(colors.lightGray); term.write(". ")
        term.setTextColor(fg); term.write(s)
    end
end

local function askNumber(title, prompt, defaultVal, minV, maxV, theme)
    local w, h = term.getSize()
    local errMsg = ""
    while true do
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " " .. title, colors.black, colors.lime)
        writePad(3, " " .. prompt, theme.interface.text, theme.interface.background)
        writePad(4, " Range: " .. minV .. ".." .. maxV, theme.interface.muted, theme.interface.background)
        writePad(6, string.rep(" ", w), theme.interface.text, theme.interface.panel)
        if errMsg ~= "" then
            writePad(8, " " .. errMsg, colors.red, theme.interface.background)
        end
        writePad(h, " Enter=OK  Empty=Cancel", theme.interface.muted, theme.interface.panel)
        Notify.setInputBusy(true)
        term.setCursorPos(2, 6)
        term.setBackgroundColor(theme.interface.panel)
        term.setTextColor(theme.interface.text)
        term.setCursorBlink(true)
        local raw = read(nil, nil, nil, tostring(defaultVal or ""))
        term.setCursorBlink(false)
        Notify.setInputBusy(false)
        if not raw then return nil end
        local clean = raw:gsub("^%s+", ""):gsub("%s+$", "")
        if clean == "" then return nil end
        local n = tonumber(clean)
        if not n or math.floor(n) ~= n then
            errMsg = "Whole numbers only"
        elseif n < minV or n > maxV then
            errMsg = "Must be " .. minV .. ".." .. maxV
        else
            return n
        end
    end
end

local function pickCurrency(canCoins, ccBal, theme)
    if not canCoins then return "CH" end
    local _, h = term.getSize()
    while true do
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Table Currency", colors.black, colors.lime)
        writePad(3, " Bal: C$" .. ccBal, colors.yellow, theme.interface.background)
        writePad(6, " [1] CaveCoins (C$)", colors.lime, theme.interface.background)
        writePad(8, " [2] Practice Chips (CH)", colors.lightBlue, theme.interface.background)
        writePad(h, " Pick [1/2]  [Q]Cancel", theme.interface.text, theme.interface.panel)
        local ev, a, _, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then return "CC"
            elseif ch == "2" then return "CH"
            elseif ch == "q" then return nil end
        elseif ev == "key" and a == keys.escape then
            return nil
        elseif ev == "mouse_click" then
            if c == 6 then return "CC"
            elseif c == 8 then return "CH"
            elseif c == h then return nil end
        end
    end
end

local function waitPokerReply(net, expectType, timeout)
    local t0 = os.clock()
    while (os.clock() - t0) < (timeout or 3.0) do
        local sender, msg = ClientNet.receive(0.25)
        if sender and msg then
            ClientNet.handleIncoming(net, sender, msg)
            if msg.type == expectType or msg.type == "poker_state" or msg.type == "poker_list" or msg.type == "error" then
                return msg
            end
        end
    end
    return nil
end

local function playTable(net, initialSnap, myUser, theme)
    local snap = initialSnap
    local myLower = tostring(myUser or ""):lower()
    local status = snap.lastAction or ""
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    local pollTimer = os.startTimer(2.5)

    local function draw()
        local w, h = term.getSize()
        term.setBackgroundColor(colors.green)
        term.clear()
        -- Top bar
        local hdr = string.format(" %s %s %d/%d",
            tostring(snap.name or "Poker"):sub(1, 9),
            tostring(snap.currency or "CH"),
            tonumber(snap.sb or 5),
            tonumber(snap.bb or 10)
        )
        writePad(1, hdr, colors.black, colors.yellow)

        -- 6 Seats grid (rows 2-5, 2 rows x 3 cols)
        local seatCols = { 1, 10, 19 }
        for idx = 1, 6 do
            local s = snap.seats and snap.seats[idx]
            local rowIdx = (idx <= 3) and 1 or 2
            local colIdx = ((idx - 1) % 3) + 1
            local sx = seatCols[colIdx]
            local sy = 1 + (rowIdx - 1) * 2 + 1 -- row 2 & row 4
            term.setCursorPos(sx, sy)
            if s then
                local isMe = (tostring(s.username or ""):lower() == myLower)
                local bg = s.isTurn and colors.lime or (isMe and colors.cyan or colors.black)
                local fg = (s.isTurn or isMe) and colors.black or (s.folded and colors.gray or colors.white)
                term.setBackgroundColor(bg); term.setTextColor(fg)
                local dTag = s.isDealer and "D" or " "
                term.write(dTag .. tostring(s.username):sub(1, 7) .. string.rep(" ", math.max(0, 7 - #tostring(s.username))))
                term.setCursorPos(sx, sy + 1)
                term.setBackgroundColor(colors.gray)
                local tag2 = s.allIn and "ALL" or (s.folded and "FLD" or (tostring(s.stack)))
                term.setTextColor(s.allIn and colors.orange or (s.folded and colors.lightGray or colors.yellow))
                local sub = tag2 .. (s.betRound > 0 and ("(" .. s.betRound .. ")") or "")
                sub = sub:sub(1, 8)
                term.write(sub .. string.rep(" ", 8 - #sub))
            else
                term.setBackgroundColor(colors.green); term.setTextColor(colors.lime)
                term.write(" [Empty]")
                term.setCursorPos(sx, sy + 1)
                term.write("        ")
            end
        end

        -- Pot & Street
        local potTxt = string.format(" POT:%-5d  [%s]", tonumber(snap.pot or 0), tostring(snap.street or "wait"):upper())
        writePad(6, potTxt, colors.yellow, colors.black)

        -- 5 Framed 3x3 Community Cards on rows 7..9
        writePad(7, "", colors.white, colors.green)
        writePad(8, "", colors.white, colors.green)
        writePad(9, "", colors.white, colors.green)
        local comm = snap.community or {}
        for i = 1, 5 do
            drawCard(4 + (i - 1) * 4, 7, comm[i] or "__", theme)
        end

        -- Viewer Hole Cards & Hand Rank on rows 10..12
        local mySeat = nil
        for i = 1, #(snap.seats or {}) do
            if snap.seats[i].lower == myLower or tostring(snap.seats[i].username):lower() == myLower then
                mySeat = snap.seats[i]; break
            end
        end
        writePad(10, "", colors.white, colors.green)
        writePad(11, "", colors.white, colors.green)
        writePad(12, "", colors.white, colors.green)
        term.setCursorPos(2, 11); term.setBackgroundColor(colors.green); term.setTextColor(colors.white)
        term.write("YOU:")
        if mySeat and #(mySeat.hole or {}) == 2 then
            drawCard(6, 10, mySeat.hole[1], theme)
            drawCard(10, 10, mySeat.hole[2], theme)
            term.setCursorPos(14, 11); term.setBackgroundColor(colors.green); term.setTextColor(colors.yellow)
            term.write(tostring(mySeat.rankName or ""):sub(1, 12))
        else
            term.setCursorPos(7, 11); term.setTextColor(colors.lightGray)
            term.write("-- --")
        end

        -- Status / Winners (row 13-14)
        local msg1 = status ~= "" and status or tostring(snap.lastAction or "")
        writePad(13, " " .. msg1:sub(1, w - 2), colors.white, colors.black)

        local isWaiting = (snap.street == "waiting" or snap.street == "showdown")
        local isMyTurn = (not isWaiting) and (tostring(snap.turnUser or ""):lower() == myLower)

        writePad(14, "", colors.white, colors.green)
        writePad(15, "", colors.white, colors.green)
        writePad(16, "", colors.white, colors.green)
        writePad(17, "", colors.white, colors.green)
        writePad(18, "", colors.white, colors.green)

        if isWaiting then
            if #(snap.seats or {}) >= 2 then
                writePad(15, "  [S] DEAL NEXT HAND", colors.black, colors.lime)
            else
                writePad(15, "  Waiting for 2+ players", colors.yellow, colors.green)
            end
            writePad(17, "  [B] Rebuy  [Q] Cash Out", colors.white, colors.gray)
        elseif isMyTurn then
            local toCall = math.floor(tonumber(snap.toCall) or 0)
            local myStack = mySeat and math.floor(tonumber(mySeat.stack) or 0) or 0
            writePad(14, " >>> YOUR TURN! <<<", colors.black, colors.yellow)
            writePad(16, " [1]Fold   " .. (toCall == 0 and "[2]Check" or ("[2]Call " .. toCall)), colors.white, colors.black)
            local actLbl = (tonumber(snap.currentBet) or 0) == 0 and "[3]Bet  " or "[3]Raise"
            writePad(17, " " .. actLbl .. "   [4]All-In(" .. myStack .. ")", colors.lime, colors.black)
        else
            writePad(15, " Turn: " .. tostring(snap.turnUser or "..."), colors.yellow, colors.green)
            writePad(17, " [Q] Fold & Cash Out", colors.lightGray, colors.gray)
        end

        local balNote = (snap.currency == "CC" and snap.ccBalance) and ("Wallet:C$" .. snap.ccBalance) or ("Stack:" .. (mySeat and mySeat.stack or 0))
        writePad(h, " " .. balNote:sub(1, 16) .. "  [Q]Exit", colors.black, colors.lightGray)
        Notify.drawBanner(term, theme)
    end

    local function sendAction(msgType, payload)
        ClientNet.send(net, msgType, payload or {})
        local res = waitPokerReply(net, "poker_state", 3.0)
        if res then
            if res.type == "poker_state" and res.payload then
                snap = res.payload
                status = tostring(snap.lastAction or "")
            elseif res.type == "error" and res.payload then
                status = tostring(res.payload.message or "Rejected")
            end
        else
            status = "Hub timeout"
        end
    end

    while true do
        draw()
        local isWaiting = (snap.street == "waiting" or snap.street == "showdown")
        local isMyTurn = (not isWaiting) and (tostring(snap.turnUser or ""):lower() == myLower)
        local mySeat = nil
        for i = 1, #(snap.seats or {}) do
            if snap.seats[i].lower == myLower or tostring(snap.seats[i].username):lower() == myLower then
                mySeat = snap.seats[i]; break
            end
        end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "timer" and a == pollTimer then
            ClientNet.send(net, "poker_action", { action = "state" })
            pollTimer = os.startTimer(2.5)
        elseif ev == "rednet_message" then
            if type(b) == "table" and b.protocolVersion == config.protocolVersion then
                ClientNet.handleIncoming(net, a, b)
                if b.type == "poker_state" and b.payload then
                    snap = b.payload
                    status = tostring(snap.lastAction or "")
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then
                ClientNet.send(net, "poker_leave", {})
                waitPokerReply(net, "poker_list", 2.0)
                return
            elseif ch == "s" and isWaiting and #(snap.seats or {}) >= 2 then
                sendAction("poker_start", {})
            elseif ch == "b" and isWaiting and mySeat then
                local roomLeft = math.max(0, (snap.maxBuy or 500) - (mySeat.stack or 0))
                if roomLeft < (snap.minBuy or 20) then
                    status = "Max stack is " .. (snap.maxBuy or 500)
                else
                    local amt = askNumber("Poker Rebuy", "Add " .. snap.currency .. ":", math.min(roomLeft, (snap.bb or 10) * 20), snap.minBuy or 10, roomLeft, theme)
                    if amt then sendAction("poker_action", { action = "rebuy", amount = amt }) end
                end
            elseif isMyTurn then
                if ch == "1" then
                    sendAction("poker_action", { action = "fold" })
                elseif ch == "2" then
                    local toCall = math.floor(tonumber(snap.toCall) or 0)
                    sendAction("poker_action", { action = toCall == 0 and "check" or "call" })
                elseif ch == "3" and mySeat then
                    local minTarget = math.max((snap.currentBet or 0) + (snap.minRaise or snap.bb or 10), snap.bb or 10)
                    local maxTarget = (mySeat.betRound or 0) + (mySeat.stack or 0)
                    if minTarget > maxTarget then minTarget = maxTarget end
                    local amt = askNumber("Bet / Raise To", "Total street bet:", minTarget, math.min(minTarget, maxTarget), maxTarget, theme)
                    if amt then
                        sendAction("poker_action", { action = (snap.currentBet or 0) == 0 and "bet" or "raise", amount = amt })
                    end
                elseif ch == "4" then
                    sendAction("poker_action", { action = "allin" })
                end
            end
        elseif ev == "key" and a == keys.escape then
            ClientNet.send(net, "poker_leave", {})
            waitPokerReply(net, "poker_list", 2.0)
            return
        elseif ev == "mouse_click" then
            local _, h = term.getSize()
            if c == h and b >= 18 then
                ClientNet.send(net, "poker_leave", {})
                waitPokerReply(net, "poker_list", 2.0)
                return
            elseif isWaiting and c == 15 and #(snap.seats or {}) >= 2 then
                sendAction("poker_start", {})
            elseif isWaiting and c == 17 then
                if b <= 11 and mySeat then
                    local roomLeft = math.max(0, (snap.maxBuy or 500) - (mySeat.stack or 0))
                    if roomLeft < (snap.minBuy or 20) then
                        status = "Max stack is " .. (snap.maxBuy or 500)
                    else
                        local amt = askNumber("Poker Rebuy", "Add " .. snap.currency .. ":", math.min(roomLeft, (snap.bb or 10) * 20), snap.minBuy or 10, roomLeft, theme)
                        if amt then sendAction("poker_action", { action = "rebuy", amount = amt }) end
                    end
                elseif b >= 13 then
                    ClientNet.send(net, "poker_leave", {})
                    waitPokerReply(net, "poker_list", 2.0)
                    return
                end
            elseif isMyTurn then
                if c == 16 then
                    if b <= 10 then
                        sendAction("poker_action", { action = "fold" })
                    else
                        local toCall = math.floor(tonumber(snap.toCall) or 0)
                        sendAction("poker_action", { action = toCall == 0 and "check" or "call" })
                    end
                elseif c == 17 then
                    if b <= 11 and mySeat then
                        local minTarget = math.max((snap.currentBet or 0) + (snap.minRaise or snap.bb or 10), snap.bb or 10)
                        local maxTarget = (mySeat.betRound or 0) + (mySeat.stack or 0)
                        if minTarget > maxTarget then minTarget = maxTarget end
                        local amt = askNumber("Bet / Raise To", "Total street bet:", minTarget, math.min(minTarget, maxTarget), maxTarget, theme)
                        if amt then
                            sendAction("poker_action", { action = (snap.currentBet or 0) == 0 and "bet" or "raise", amount = amt })
                        end
                    elseif b >= 12 then
                        sendAction("poker_action", { action = "allin" })
                    end
                end
            end
        end
    end
end

function PokerApp.run(settings, theme)
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Poker (No Modem)", colors.white, colors.red)
        writePad(4, " Attach an Ender Modem", theme.interface.text, theme.interface.background)
        writePad(5, " for multiplayer Poker.", theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " Cave Hold'em Poker", colors.black, colors.lime)
    writePad(3, " Connecting to Hub...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 3.5, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Hub Offline", colors.white, colors.red)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    local tables = {}
    local canCoins = false
    local ccBal = 0
    local cursor = 1
    local status = ""

    local function refreshList()
        ClientNet.send(net, "poker_list_request", {})
        local res = waitPokerReply(net, "poker_list", 2.5)
        if res and res.type == "poker_state" and res.payload then
            playTable(net, res.payload, settings.username, theme)
            ClientNet.send(net, "poker_list_request", {})
            res = waitPokerReply(net, "poker_list", 2.5)
        end
        if res and res.type == "poker_list" and res.payload then
            tables = res.payload.tables or {}
            canCoins = (res.payload.canCoins == true)
            ccBal = math.floor(tonumber(res.payload.ccBalance) or 0)
            if cursor > math.max(1, #tables) then cursor = math.max(1, #tables) end
        end
    end

    local function createNewTable()
        local curr = pickCurrency(canCoins, ccBal, theme)
        if curr then
            local sb = askNumber("Small Blind", "SB (" .. curr .. ", BB=2x):", 5, 1, 1000, theme)
            if sb then
                local minB, maxB = sb * 20, sb * 200
                local capB = (curr == "CC") and math.min(maxB, math.max(minB, ccBal)) or maxB
                local buy = askNumber("Poker Buy-In", "Stack (" .. curr .. "):", math.min(capB, sb * 80), minB, maxB, theme)
                if buy then
                    ClientNet.send(net, "poker_create", { currency = curr, sb = sb, buyIn = buy })
                    local res = waitPokerReply(net, "poker_state", 3.0)
                    if res and res.type == "poker_state" and res.payload then
                        playTable(net, res.payload, settings.username, theme)
                        refreshList()
                    elseif res and res.type == "error" and res.payload then
                        status = tostring(res.payload.message or "Cannot create")
                    end
                end
            end
        end
    end

    local function joinSelectedTable()
        local t = tables[cursor]
        if not t then return end
        local defBuy = math.min(t.maxBuy, math.max(t.minBuy, (t.bb or 10) * 40))
        local buy = askNumber("Join " .. t.name, "Buy-In (" .. t.currency .. "):", defBuy, t.minBuy, t.maxBuy, theme)
        if buy then
            ClientNet.send(net, "poker_join", { tableID = t.id, buyIn = buy })
            local res = waitPokerReply(net, "poker_state", 3.0)
            if res and res.type == "poker_state" and res.payload then
                playTable(net, res.payload, settings.username, theme)
                refreshList()
            elseif res and res.type == "error" and res.payload then
                status = tostring(res.payload.message or "Cannot join")
            end
        end
    end

    refreshList()
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Texas Hold'em Poker", colors.black, colors.lime)
        local balTxt = canCoins and ("C$" .. ccBal .. " | Practice CH ok") or "Practice Chips (CH)"
        writePad(2, " " .. balTxt, canCoins and colors.yellow or colors.lightBlue, theme.interface.background)
        writePad(4, " [N] Open New Table", colors.lime, theme.interface.background)

        if #tables == 0 then
            writePad(7, " No open tables yet.", theme.interface.muted, theme.interface.background)
            writePad(8, " Press [N] to host one!", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(#tables, h - 8) do
                local t = tables[i]
                local sel = (i == cursor)
                local stLbl = (t.street == "waiting" or t.street == "showdown") and "OPEN" or "LIVE"
                local line = string.format("%s%-8s %s %d/%d %d/6 %s",
                    sel and ">" or " ",
                    tostring(t.name):sub(1, 8),
                    tostring(t.currency),
                    t.sb, t.bb, t.players or 0, stLbl
                )
                writePad(5 + i, line, sel and colors.black or theme.interface.text, sel and theme.interface.accent or theme.interface.background)
            end
        end

        if status ~= "" then writePad(h - 1, " " .. status:sub(1, w - 2), colors.orange, theme.interface.background) end
        writePad(h, " [N]New [R]Ref Ent=Join [Q]X", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" and #tables > 0 then cursor = cursor > 1 and cursor - 1 or #tables
            elseif ch == "s" and #tables > 0 then cursor = cursor < #tables and cursor + 1 or 1
            elseif ch == "r" then refreshList(); status = "Refreshed"
            elseif ch == "n" then createNewTable()
            elseif ch == "q" then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "key" then
            if a == keys.up and #tables > 0 then cursor = cursor > 1 and cursor - 1 or #tables
            elseif a == keys.down and #tables > 0 then cursor = cursor < #tables and cursor + 1 or 1
            elseif a == keys.escape then
                ClientNet.disconnect(net)
                return
            elseif a == keys.enter and tables[cursor] then
                joinSelectedTable()
            end
        elseif ev == "mouse_click" then
            if c == 4 then
                createNewTable()
            elseif c == h then
                if b <= 7 then createNewTable()
                elseif b <= 14 then refreshList(); status = "Refreshed"
                elseif b >= 23 then ClientNet.disconnect(net); return end
            elseif c >= 6 and c < 6 + #tables then
                local idx = c - 5
                if cursor == idx then
                    joinSelectedTable()
                else
                    cursor = idx
                end
            end
        end
    end
end

return PokerApp
