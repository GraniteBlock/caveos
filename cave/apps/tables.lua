-- cave/apps/tables.lua
-- CaveOS Phone App: Connect to nearby CaveTable Monitor Tables!
-- Serves TWO purposes:
--   1. Link your CaveCoins (CC) wallet safely without typing passwords onto public monitors.
--   2. Hold PRIVATE CARDS & PRIVATE CONTROLS on your Phone for Tabletop UNO & Table Poker!

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local ClientNet = require("cave.chess.client_net")
local Notify = require("cave.os.notify")

local TablesApp = {}

local UNO_BG = { R = colors.red, Y = colors.yellow, G = colors.lime, B = colors.blue, W = colors.black }
local UNO_FG = { R = colors.white, Y = colors.black, G = colors.black, B = colors.white, W = colors.white }

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function promptCode(theme)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " Pair Table Code", colors.black, colors.lime)
    writePad(3, " Enter 4-digit code", theme.interface.text, theme.interface.background)
    writePad(4, " shown on the monitor:", theme.interface.muted, theme.interface.background)
    writePad(6, string.rep(" ", w), theme.interface.text, theme.interface.panel)
    writePad(h, " Enter=Link  Empty=Back", theme.interface.muted, theme.interface.panel)
    Notify.setInputBusy(true)
    term.setCursorPos(2, 6); term.setBackgroundColor(theme.interface.panel); term.setTextColor(theme.interface.text)
    term.setCursorBlink(true); local raw = read(); term.setCursorBlink(false)
    Notify.setInputBusy(false)
    if not raw then return nil end
    local clean = raw:gsub("^%s+", ""):gsub("%s+$", "")
    return clean ~= "" and clean or nil
end

function TablesApp.run(settings, theme)
    local tProto = config.network.tableProtocol or "cave_table"
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Tables (No Modem)", colors.white, colors.red)
        writePad(4, " Attach an Ender Modem", theme.interface.text, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " Nearby Tables", colors.black, colors.lime)
    writePad(3, " Scanning nearby monitors...", theme.interface.muted, theme.interface.background)
    local hubOk = ClientNet.connectAndJoin(net, settings.username, 2.5, settings.authToken)

    local tables = {}
    local canCoins = false
    local ccBal = 0
    local activeLink = nil
    local priv = nil
    local cursor = 1
    local unoScroll = 1
    local unoCursor = 1
    local liarQty, liarFace = 1, 2
    local gfScroll, gfRankIdx = 1, 1
    local status = ""

    local function sendTableAct(action, data)
        if not activeLink or not activeLink.kioskID then return end
        pcall(Transport.send, activeLink.kioskID, {
            type = "table_act",
            side = activeLink.side,
            action = action,
            data = data,
        }, tProto)
    end

    local function refreshTables()
        tables = {}
        local seen = {}
        local gotBeacon = false
        local gotHub = (not hubOk or not net.serverID)
        pcall(Transport.broadcast, { type = "table_ping" }, tProto)
        if hubOk and net.serverID then ClientNet.send(net, "casino_table_list_request", {}) end
        local deadline = os.startTimer(0.75)
        local graceTimer = nil
        while true do
            local ev, a, b, c = os.pullEvent()
            if ev == "rednet_message" then
                if c == tProto and type(b) == "table" and b.type == "table_beacon" then
                    gotBeacon = true
                    for _, s in ipairs(b.stations or {}) do
                        local key = tostring(b.kioskID or a) .. ":" .. tostring(s.side)
                        if not seen[key] then
                            seen[key] = true
                            tables[#tables + 1] = {
                                kioskID = b.kioskID or a,
                                side = s.side,
                                game = s.game,
                                code = s.code,
                                linkedUser = s.linkedUser,
                                near = true,
                            }
                        end
                    end
                    if gotHub and not graceTimer then graceTimer = os.startTimer(0.18) end
                elseif hubOk and a == net.serverID and type(b) == "table" and b.type == "casino_table_list" and b.payload then
                    gotHub = true
                    local p = b.payload
                    canCoins = (p.canCoins == true)
                    ccBal = math.floor(tonumber(p.ccBalance) or 0)
                    for _, s in ipairs(p.tables or {}) do
                        local key = tostring(s.kioskID) .. ":" .. tostring(s.side)
                        if not seen[key] then
                            seen[key] = true
                            tables[#tables + 1] = {
                                kioskID = s.kioskID, side = s.side, game = s.game, code = s.code,
                                linkedUser = s.linkedUser, near = false,
                            }
                        else
                            for ti = 1, #tables do
                                if tostring(tables[ti].kioskID) .. ":" .. tostring(tables[ti].side) == key then
                                    tables[ti].linkedUser = s.linkedUser
                                    break
                                end
                            end
                        end
                    end
                    if p.activeLink and not activeLink then activeLink = p.activeLink end
                    if gotBeacon and not graceTimer then graceTimer = os.startTimer(0.18) end
                end
            elseif ev == "timer" and (a == deadline or a == graceTimer) then
                break
            end
        end
        table.sort(tables, function(x, y)
            if x.near ~= y.near then return x.near end
            return tostring(x.code or "") < tostring(y.code or "")
        end)
        if cursor > math.max(1, #tables) then cursor = math.max(1, #tables) end
    end

    local function doConnect(kioskID, side, code)
        local targetEntry = nil
        if kioskID and side then
            for i = 1, #tables do
                if tables[i].kioskID == kioskID and tables[i].side == side then targetEntry = tables[i]; break end
            end
        elseif code and code ~= "????" then
            for i = 1, #tables do
                if tables[i].code == tostring(code) then
                    kioskID = tables[i].kioskID; side = tables[i].side; targetEntry = tables[i]; break
                end
            end
        end
        local myLower = tostring(settings.username or ""):lower()
        if targetEntry and targetEntry.linkedUser and tostring(targetEntry.linkedUser):lower() ~= myLower then
            status = "In use by " .. tostring(targetEntry.linkedUser)
            return
        end
        if not code or code == "" or code == "????" then
            code = promptCode(theme)
            if not code then
                status = "Enter 4-digit table code"
                return
            end
        end
        if hubOk and net.serverID then
            ClientNet.send(net, "casino_link_table", { kioskID = kioskID, side = side, code = code })
            local dl = os.startTimer(2.5)
            local gotReply = false
            while true do
                local ev, a, b, c = os.pullEvent()
                if ev == "rednet_message" then
                    if a == net.serverID and type(b) == "table" and b.type == "casino_link_result" then
                        gotReply = true
                        local p = b.payload or {}
                        if b.success and p.linked then
                            activeLink = {
                                kioskID = p.kioskID, side = p.side, grantToken = p.grantToken,
                                balance = math.floor(tonumber(p.balance) or 0), canCoins = (p.canCoins == true), code = code,
                            }
                            ccBal = activeLink.balance; canCoins = activeLink.canCoins; status = tostring(p.message or "Linked!")
                            pcall(Transport.send, p.kioskID, {
                                type = "table_seat_join", side = p.side, code = code, username = settings.username,
                            }, tProto)
                        else
                            status = tostring(p.message or "Could not link table")
                        end
                        break
                    end
                elseif ev == "timer" and a == dl then
                    break
                end
            end
            if not gotReply then
                status = "Hub timeout - try again"
            end
        elseif kioskID then
            pcall(Transport.send, kioskID, {
                type = "table_seat_join", side = side, code = code, username = settings.username,
            }, tProto)
            activeLink = { kioskID = kioskID, side = side, code = code, balance = ccBal, canCoins = canCoins }
            status = "Connected (offline seat)"
        end
    end

    local function doUnlink()
        if activeLink and activeLink.kioskID then
            pcall(Transport.send, activeLink.kioskID, { type = "table_seat_leave" }, tProto)
        end
        if hubOk and net.serverID then
            ClientNet.send(net, "casino_unlink_table", { grantToken = activeLink and activeLink.grantToken })
        end
        activeLink = nil; priv = nil; status = "Disconnected from table"
    end

    refreshTables()
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    local UNO_NAMES = { R = "RED", Y = "YEL", G = "GRN", B = "BLU", W = "WILD" }
    local function unoShort(val)
        val = tostring(val or "")
        if val == "SKP" then return "SK"
        elseif val == "REV" then return "RV"
        elseif val == "WLD" or val == "WILD" then return "WD"
        elseif val == "+4" or val == "+2" then return val
        elseif #val == 1 then return " " .. val
        else return val:sub(1, 2) end
    end

    local function drawMiniUnoCard(cx, cy, card, okPlay, isSel)
        local bg = UNO_BG[card.c] or colors.black
        local fg = UNO_FG[card.c] or colors.white
        if card.c == "W" then fg = colors.magenta end
        local topBg = isSel and (card.c == "Y" and colors.white or colors.yellow) or bg
        local topFg = isSel and colors.black or (okPlay and fg or bg)
        local topTxt = isSel and "==" or (okPlay and "--" or "  ")
        local botTxt = isSel and "^^" or (okPlay and ".." or "  ")
        term.setCursorPos(cx, cy)
        term.setBackgroundColor(topBg); term.setTextColor(topFg)
        term.write(topTxt)
        term.setCursorPos(cx, cy + 1)
        term.setBackgroundColor(bg); term.setTextColor(fg)
        term.write(unoShort(card.v))
        term.setCursorPos(cx, cy + 2)
        term.setBackgroundColor(topBg); term.setTextColor(topFg)
        term.write(botTxt)
    end

    local function drawPhoneCard(cx, cy, code)
        if not code or code == "--" or code == "__" then
            term.setBackgroundColor(colors.green); term.setTextColor(colors.lime)
            term.setCursorPos(cx, cy);     term.write("+---+")
            term.setCursorPos(cx, cy + 1); term.write("| . |")
            term.setCursorPos(cx, cy + 2); term.write("+---+")
            return
        end
        if code == "??" then
            term.setBackgroundColor(colors.blue); term.setTextColor(colors.lightBlue)
            term.setCursorPos(cx, cy);     term.write("/###\\")
            term.setCursorPos(cx, cy + 1); term.write("|*C*|")
            term.setCursorPos(cx, cy + 2); term.write("\\###/")
            return
        end
        local r = tostring(code):sub(1, 1)
        local s = tostring(code):sub(2, 2)
        local dispR = (r == "T") and "10" or r
        local isRed = (s == "H" or s == "D")
        local fg = isRed and colors.red or colors.black
        term.setBackgroundColor(colors.white)
        term.setCursorPos(cx, cy)
        term.setTextColor(fg); term.write(dispR)
        term.setTextColor(colors.lightGray); term.write(string.rep(" ", 5 - #dispR))
        term.setCursorPos(cx, cy + 1)
        term.setTextColor(colors.lightGray); term.write("| ")
        term.setTextColor(fg); term.write(s)
        term.setTextColor(colors.lightGray); term.write(" |")
        term.setCursorPos(cx, cy + 2)
        term.setTextColor(colors.lightGray); term.write(string.rep(" ", 5 - #dispR))
        term.setTextColor(fg); term.write(dispR)
    end

    local function drawConnectedScreen()
        local w, h = term.getSize()
        local g = priv and priv.game or ""
        if g == "table_uno" then
            local top = priv.topCard
            local topBg = UNO_BG[priv.activeColor] or colors.red
            local topFg = UNO_FG[priv.activeColor] or colors.white
            writePad(1, " UNO Hand #" .. tostring(priv.code or "") .. "  " .. tostring(#(priv.hand or {})) .. " cards", topFg, topBg)
            local topStr = top and (tostring(UNO_NAMES[priv.activeColor] or priv.activeColor) .. " " .. tostring(top.v)) or "Wait..."
            writePad(2, " Top:" .. topStr .. " | " .. (priv.isMyTurn and "YOUR TURN!" or tostring(priv.turnName or "Wait"):sub(1, 7)),
                priv.isMyTurn and colors.lime or colors.yellow, colors.black)
            writePad(3, " " .. tostring(priv.lastAction or ""):sub(1, w - 2), theme.interface.muted, theme.interface.background)

            if not priv.started then
                writePad(7, priv.winner and (" *** WINNER: " .. priv.winner .. "! ***") or " Seated at UNO Table!", colors.lime, theme.interface.background)
                writePad(10, "  [S] START UNO ROUND", colors.black, colors.lime)
            elseif priv.needWildColor then
                writePad(5, " PICK WILD COLOR:", colors.yellow, theme.interface.background)
                writePad(7, "  [1] RED", colors.white, colors.red)
                writePad(9, "  [2] YELLOW", colors.black, colors.yellow)
                writePad(11, "  [3] GREEN", colors.black, colors.lime)
                writePad(13, "  [4] BLUE", colors.white, colors.blue)
            else
                local hand = priv.hand or {}
                local perPage = 16 -- 8 cards/row x 2 rows of 2x3 mini-cards!
                if #hand == 0 then
                    unoScroll = 1; unoCursor = 1
                else
                    if unoCursor < 1 then unoCursor = 1 end
                    if unoCursor > #hand then unoCursor = #hand end
                    unoScroll = math.floor((unoCursor - 1) / perPage) * perPage + 1
                end
                for slot = 0, perPage - 1 do
                    local hi = unoScroll + slot
                    local card = hand[hi]
                    if card then
                        local row = math.floor(slot / 8)
                        local col = slot % 8
                        local cx = 2 + col * 3
                        local cy = 5 + row * 4
                        local okPlay = (priv.playable and priv.playable[hi]) == true
                        local isSel = (hi == unoCursor)
                        drawMiniUnoCard(cx, cy, card, okPlay, isSel)
                    end
                end
                -- Selected card preview banner on row 13
                local selCard = hand[unoCursor]
                if selCard then
                    local okSel = (priv.playable and priv.playable[unoCursor]) == true
                    local sBg = UNO_BG[selCard.c] or colors.black
                    local sFg = UNO_FG[selCard.c] or colors.white
                    if selCard.c == "W" then sFg = colors.magenta end
                    local cName = UNO_NAMES[selCard.c] or selCard.c
                    local hint = okSel and "Ent=PLAY" or (priv.isMyTurn and "No match" or "Wait")
                    writePad(13, string.format(" >[%s %s] %s", cName, tostring(selCard.v), hint), sFg, sBg)
                else
                    writePad(13, " (No cards)", theme.interface.muted, theme.interface.background)
                end
                local totalPg = math.max(1, math.ceil(#hand / perPage))
                local curPg = math.floor((unoScroll - 1) / perPage) + 1
                writePad(15, string.format(" [<]Prev  %d/%d  Next[>]", curPg, totalPg), theme.interface.text, theme.interface.panel)
                writePad(17, " [W]DRAW [U]UNO! [K]CATCH", colors.black, colors.yellow)
            end
            writePad(h, " [D]Disconnect [Q]Back", theme.interface.text, theme.interface.panel)
        elseif g == "table_poker" then
            writePad(1, " Hold'em Seat #" .. tostring(activeLink.side or ""), colors.black, colors.yellow)
            writePad(2, string.format(" Stack:%d  Pot:%d [%s]", tonumber(priv.stack or 0), tonumber(priv.pot or 0), tostring(priv.street or ""):upper()),
                colors.yellow, colors.black)
            -- Felt background band for crisp framed hole cards
            for ry = 3, 11 do writePad(ry, "", colors.white, colors.green) end
            writePad(4, "  YOUR SECRET HOLE CARDS:", colors.yellow, colors.green)
            local h1 = (priv.hole and priv.hole[1]) or "--"
            local h2 = (priv.hole and priv.hole[2]) or "--"
            drawPhoneCard(6, 6, h1)
            drawPhoneCard(15, 6, h2)
            writePad(10, " Rank: " .. tostring(priv.rankName or "Waiting"), colors.lime, colors.green)
            writePad(11, " " .. tostring(priv.lastAction or ""):sub(1, w - 2), colors.white, colors.black)

            if priv.canDeal then
                writePad(13, "  [S] DEAL NEXT HAND", colors.black, colors.lime)
                writePad(15, "  [B] +500 CHIPS", colors.black, colors.cyan)
            elseif priv.isMyTurn then
                local toCall = math.floor(tonumber(priv.toCall) or 0)
                local potAmt = math.max(priv.bb or 10, math.floor((priv.pot or 20) / 2))
                writePad(13, " >>> YOUR TURN! <<<", colors.black, colors.yellow)
                writePad(15, " [1]Fold  " .. (toCall == 0 and "[2]Check" or ("[2]Call " .. toCall)), colors.white, colors.black)
                writePad(16, " [3]Bet " .. potAmt .. "  [4]All-In", colors.lime, colors.black)
            else
                writePad(14, " Turn: " .. tostring(priv.turnName or "Waiting..."), colors.lightGray, theme.interface.background)
            end
            writePad(h, " [D]Disconnect [Q]Back", theme.interface.text, theme.interface.panel)
        elseif g == "table_liars" then
            writePad(1, " Liar's Dice Cup #" .. tostring(priv.code or ""), colors.black, colors.purple)
            local bStr = ((priv.bidQty or 0) > 0) and (priv.bidQty .. " x [" .. priv.bidFace .. "]s (1s Wild)") or "Opening Bid"
            writePad(2, " Bid: " .. bStr, colors.yellow, colors.black)
            writePad(3, " " .. tostring(priv.lastAction or ""):sub(1, w - 2), theme.interface.muted, theme.interface.background)
            writePad(5, " YOUR SECRET CUP (" .. tostring(priv.diceCount or 0) .. " dice):", colors.white, theme.interface.background)
            local dLine = "   "
            for _, d in ipairs(priv.dice or {}) do dLine = dLine .. "[" .. tostring(d) .. "] " end
            writePad(7, (#(priv.dice or {}) > 0) and dLine or "   (No dice rolled)", colors.black, colors.white)
            if not priv.started then
                writePad(10, priv.winner and (" WINNER: " .. priv.winner .. "!") or " Waiting to start...", colors.lime, theme.interface.background)
                writePad(12, "  [S] START ROLL!", colors.black, colors.lime)
            elseif priv.isMyTurn then
                writePad(10, " >>> YOUR TURN! <<<", colors.black, colors.yellow)
                writePad(12, string.format(" Draft: %d x [%d]s", liarQty, liarFace), colors.lime, theme.interface.background)
                writePad(14, " [-]QTY-  [+]QTY+  [F]FACE", colors.white, colors.gray)
                writePad(16, ((priv.bidQty or 0) > 0) and "   [B] BID!     [L] LIAR!" or "        [B] OPEN BID!", colors.black, colors.lime)
            else
                writePad(12, " Turn: " .. tostring(priv.turnName or "Waiting..."), colors.lightGray, theme.interface.background)
            end
            writePad(h, " [D]Disconnect [Q]Back", theme.interface.text, theme.interface.panel)
        elseif g == "table_gofish" then
            writePad(1, " Go Fish Hand #" .. tostring(priv.code or ""), colors.black, colors.lightBlue)
            local bkStr = (#(priv.books or {}) > 0) and table.concat(priv.books, ",") or "None"
            writePad(2, " Books:" .. bkStr .. " | Pond:" .. tostring(priv.deckLeft or 0), colors.yellow, colors.black)
            writePad(3, " " .. tostring(priv.lastAction or ""):sub(1, w - 2), theme.interface.muted, theme.interface.background)
            if not priv.started then
                writePad(7, priv.winner and (" WINNER: " .. priv.winner .. "!") or " Seated at Go Fish Pond!", colors.lime, theme.interface.background)
                writePad(10, "  [S] DEAL GO FISH!", colors.black, colors.lime)
            else
                writePad(4, " Ask -> " .. tostring(priv.targetName or "?") .. "  [T]Switch", colors.cyan, theme.interface.background)
                local rks = priv.ranks or {}
                if gfRankIdx > math.max(1, #rks) then gfRankIdx = 1 end
                if gfScroll > math.max(1, #rks) then gfScroll = 1 end
                for idx = 0, 8 do
                    local ri = gfScroll + idx
                    local item = rks[ri]
                    local rowY = 6 + idx
                    if item then
                        local sel = (ri == gfRankIdx)
                        writePad(rowY, string.format("%s [%s] x%d card(s)", sel and ">" or " ", item.rank, item.count),
                            sel and colors.black or theme.interface.text, sel and colors.yellow or theme.interface.background)
                    else
                        writePad(rowY, "", theme.interface.text, theme.interface.background)
                    end
                end
                writePad(15, " [<]Prev [>]Next (" .. #(priv.hand or {}) .. " cards)", theme.interface.muted, theme.interface.panel)
                local selR = rks[gfRankIdx] and rks[gfRankIdx].rank or "?"
                local btnLbl = priv.isMyTurn and ("  [A] ASK FOR " .. selR .. "!") or ("  Wait: " .. tostring(priv.turnName or ""))
                writePad(17, btnLbl, colors.black, priv.isMyTurn and colors.lime or colors.gray)
            end
            writePad(h, " [D]Disconnect [Q]Back", theme.interface.text, theme.interface.panel)
        else
            writePad(1, " Wallet Linked to Table", colors.black, colors.lime)
            writePad(3, " Table: #" .. tostring(activeLink.kioskID) .. " (" .. tostring(activeLink.side) .. ")", theme.interface.text, theme.interface.background)
            writePad(5, " Player: " .. tostring(settings.username), theme.interface.muted, theme.interface.background)
            local balLine = activeLink.canCoins and (" Balance: C$" .. tostring(activeLink.balance or ccBal)) or " Chips / Private Mode"
            writePad(7, balLine, activeLink.canCoins and colors.yellow or colors.lightBlue, theme.interface.background)
            writePad(10, " Walk up & tap games on", theme.interface.muted, theme.interface.background)
            writePad(11, " the monitor tabletop!", theme.interface.muted, theme.interface.background)
            if status ~= "" then writePad(13, " " .. status:sub(1, w - 2), colors.lime, theme.interface.background) end
            writePad(16, "  [D] DISCONNECT", colors.white, colors.red)
            writePad(h, " [D]Unlink [Q]Back", theme.interface.text, theme.interface.panel)
        end
    end

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()

        if activeLink then
            drawConnectedScreen()
        else
            writePad(1, " Nearby CaveTable", colors.black, colors.lime)
            local balTxt = hubOk and (canCoins and ("Wallet: C$" .. ccBal) or "Coins locked (CH/Priv ok)") or "Offline (Direct Tables ok)"
            writePad(2, " " .. balTxt, canCoins and colors.yellow or colors.lightBlue, theme.interface.background)
            writePad(4, " [C] Link by 4-Digit Code", colors.lime, theme.interface.background)

            if #tables == 0 then
                writePad(7, " No monitor tables found.", theme.interface.muted, theme.interface.background)
                writePad(8, " Tap [R] to scan again.", theme.interface.muted, theme.interface.background)
            else
                local myLower = tostring(settings.username or ""):lower()
                for i = 1, math.min(#tables, h - 8) do
                    local t = tables[i]
                    local sel = (i == cursor)
                    local nearTag = t.near and "*" or " "
                    local ownerTag = "FREE"
                    if t.linkedUser and t.linkedUser ~= "" then
                        ownerTag = (t.linkedUser:lower() == myLower) and "YOU" or tostring(t.linkedUser):sub(1, 5)
                    end
                    local line = string.format("%s%s%-4s %-6s #%s %s", sel and ">" or " ", nearTag, tostring(t.side):sub(1, 4), tostring(t.game):sub(1, 6), tostring(t.code), ownerTag)
                    local rowFg = sel and colors.black or ((ownerTag ~= "FREE" and ownerTag ~= "YOU") and colors.orange or theme.interface.text)
                    writePad(5 + i, line, rowFg, sel and theme.interface.accent or theme.interface.background)
                end
            end
            if status ~= "" then writePad(h - 1, " " .. status:sub(1, w - 2), colors.orange, theme.interface.background) end
            writePad(h, " Ent=Link [C]Code [R]Ref [Q]", theme.interface.text, theme.interface.panel)
        end
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            if hubOk and net.serverID then ClientNet.send(net, "heartbeat", {}) end
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if c == tProto and type(b) == "table" and b.type == "table_private" and activeLink then
                local pp = b.payload
                if pp and (not pp.side or pp.side == activeLink.side) and (not activeLink.kioskID or a == activeLink.kioskID) then
                    priv = pp
                end
                if priv and priv.game == "table_liars" then
                    local bq = math.floor(tonumber(priv.bidQty) or 0)
                    local bf = math.floor(tonumber(priv.bidFace) or 2)
                    if bq == 0 then
                        if liarQty < 1 then liarQty = 1 end
                    elseif liarQty < bq then
                        liarQty = bq
                        liarFace = (bf < 6) and (bf + 1) or 6
                    elseif liarQty == bq and liarFace <= bf then
                        if bf < 6 then liarFace = bf + 1 else liarQty = bq + 1; liarFace = 2 end
                    end
                end
            elseif hubOk and a == net.serverID and type(b) == "table" and b.type == "casino_table_wallet" and b.payload then
                local p = b.payload
                if p.linked then
                    if activeLink then activeLink.balance = math.floor(tonumber(p.balance) or activeLink.balance or 0); ccBal = activeLink.balance end
                    status = tostring(p.message or "")
                else
                    activeLink = nil; priv = nil; status = tostring(p.message or "Table unlinked")
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then
                if activeLink then doUnlink() end
                if hubOk then ClientNet.disconnect(net) end
                return
            elseif activeLink then
                local g = priv and priv.game or ""
                if ch == "d" then doUnlink()
                elseif g == "table_uno" then
                    if ch == "s" and not priv.started then sendTableAct("uno_start")
                    elseif priv.needWildColor then
                        if ch == "1" then sendTableAct("uno_color", "R")
                        elseif ch == "2" then sendTableAct("uno_color", "Y")
                        elseif ch == "3" then sendTableAct("uno_color", "G")
                        elseif ch == "4" then sendTableAct("uno_color", "B") end
                    else
                        local hand = priv.hand or {}
                        local num = tonumber(ch)
                        if ch == "w" then sendTableAct("uno_draw")
                        elseif ch == "u" then sendTableAct("uno_call")
                        elseif ch == "k" then sendTableAct("uno_catch")
                        elseif ch == " " and hand[unoCursor] then sendTableAct("uno_play", unoCursor)
                        elseif num and num >= 1 and num <= 8 and hand[unoScroll + num - 1] then
                            unoCursor = unoScroll + num - 1
                            sendTableAct("uno_play", unoCursor)
                        elseif ch == "[" and #hand > 0 then
                            unoCursor = math.max(1, unoCursor - 16)
                            unoScroll = math.floor((unoCursor - 1) / 16) * 16 + 1
                        elseif ch == "]" and #hand > 0 then
                            unoCursor = math.min(#hand, unoCursor + 16)
                            unoScroll = math.floor((unoCursor - 1) / 16) * 16 + 1
                        end
                    end
                elseif g == "table_poker" then
                    if ch == "s" and priv.canDeal then sendTableAct("lpk_deal")
                    elseif ch == "b" and priv.canDeal then sendTableAct("lpk_rebuy")
                    elseif priv.isMyTurn then
                        if ch == "1" then sendTableAct("lpk_fold")
                        elseif ch == "2" then sendTableAct("lpk_call")
                        elseif ch == "3" then
                            local minT = math.max((priv.currentBet or 0) + (priv.minRaise or priv.bb or 10), priv.bb or 10)
                            local potAmt = math.max(minT, math.floor((priv.pot or 20) / 2))
                            sendTableAct("lpk_bet", potAmt)
                        elseif ch == "4" then sendTableAct("lpk_allin") end
                    end
                elseif g == "table_liars" then
                    if ch == "s" and not priv.started then sendTableAct("ld_start")
                    elseif priv.isMyTurn then
                        if ch == "-" or ch == "z" then liarQty = math.max(math.max(1, priv.bidQty or 1), liarQty - 1)
                        elseif ch == "+" or ch == "=" or ch == "x" then liarQty = math.min(40, liarQty + 1)
                        elseif ch == "f" then liarFace = (liarFace % 6) + 1
                        elseif ch == "b" then sendTableAct("ld_bid", { qty = liarQty, face = liarFace })
                        elseif ch == "l" and (priv.bidQty or 0) > 0 then sendTableAct("ld_liar") end
                    end
                elseif g == "table_gofish" then
                    if ch == "s" and not priv.started then sendTableAct("gf_start")
                    elseif priv.started then
                        local rks = priv.ranks or {}
                        if ch == "t" then sendTableAct("gf_tgt")
                        elseif ch == "w" and #rks > 0 then gfRankIdx = gfRankIdx > 1 and gfRankIdx - 1 or #rks
                        elseif ch == "a" and priv.isMyTurn and rks[gfRankIdx] then
                            sendTableAct("gf_ask", { rank = rks[gfRankIdx].rank, targetIdx = priv.targetIdx })
                        end
                    end
                end
            else
                if ch == "w" and #tables > 0 then cursor = cursor > 1 and cursor - 1 or #tables
                elseif ch == "s" and #tables > 0 then cursor = cursor < #tables and cursor + 1 or 1
                elseif ch == "r" then refreshTables(); status = "Scanned"
                elseif ch == "c" then local code = promptCode(theme); if code then doConnect(nil, nil, code) end end
            end
        elseif ev == "key" then
            if a == keys.escape then
                if activeLink then doUnlink() end
                if hubOk then ClientNet.disconnect(net) end
                return
            elseif activeLink and priv and priv.game == "table_uno" and priv.started and not priv.needWildColor then
                local hand = priv.hand or {}
                if #hand > 0 then
                    if a == keys.left then unoCursor = (unoCursor > 1) and (unoCursor - 1) or #hand
                    elseif a == keys.right then unoCursor = (unoCursor < #hand) and (unoCursor + 1) or 1
                    elseif a == keys.up then unoCursor = math.max(1, unoCursor - 8)
                    elseif a == keys.down then unoCursor = math.min(#hand, unoCursor + 8)
                    elseif a == keys.enter and hand[unoCursor] then sendTableAct("uno_play", unoCursor) end
                    unoScroll = math.floor((unoCursor - 1) / 16) * 16 + 1
                end
            elseif not activeLink then
                if a == keys.up and #tables > 0 then cursor = cursor > 1 and cursor - 1 or #tables
                elseif a == keys.down and #tables > 0 then cursor = cursor < #tables and cursor + 1 or 1
                elseif a == keys.enter and tables[cursor] then
                    local t = tables[cursor]; doConnect(t.kioskID, t.side, t.code)
                end
            end
        elseif ev == "mouse_click" then
            if activeLink then
                local g = priv and priv.game or ""
                if c == h then
                    if b <= 11 then doUnlink() else if activeLink then doUnlink() end if hubOk then ClientNet.disconnect(net) end return end
                elseif g == "table_uno" then
                    if not priv.started and c == 10 then sendTableAct("uno_start")
                    elseif priv.needWildColor then
                        if c == 7 then sendTableAct("uno_color", "R")
                        elseif c == 9 then sendTableAct("uno_color", "Y")
                        elseif c == 11 then sendTableAct("uno_color", "G")
                        elseif c == 13 then sendTableAct("uno_color", "B") end
                    else
                        local hand = priv.hand or {}
                        local rowHit = nil
                        if c >= 5 and c <= 7 then rowHit = 0
                        elseif c >= 9 and c <= 11 then rowHit = 1 end
                        if rowHit ~= nil and b >= 2 and b <= 24 and ((b - 2) % 3) < 2 then
                            local colHit = math.floor((b - 2) / 3)
                            local idx = unoScroll + rowHit * 8 + colHit
                            if hand[idx] then
                                local okPlay = (priv.playable and priv.playable[idx]) == true
                                local wasSel = (unoCursor == idx)
                                unoCursor = idx
                                if okPlay or wasSel then sendTableAct("uno_play", idx) end
                            end
                        elseif c == 15 and #hand > 0 then
                            if b <= 9 then unoCursor = math.max(1, unoCursor - 16)
                            elseif b >= 16 then unoCursor = math.min(#hand, unoCursor + 16) end
                            unoScroll = math.floor((unoCursor - 1) / 16) * 16 + 1
                        elseif c == 17 then
                            if b <= 8 then sendTableAct("uno_draw")
                            elseif b <= 16 then sendTableAct("uno_call")
                            else sendTableAct("uno_catch") end
                        end
                    end
                elseif g == "table_poker" then
                    if priv.canDeal and c == 13 then sendTableAct("lpk_deal")
                    elseif priv.canDeal and c == 15 then sendTableAct("lpk_rebuy")
                    elseif priv.isMyTurn and c == 15 then
                        if b <= 10 then sendTableAct("lpk_fold") else sendTableAct("lpk_call") end
                    elseif priv.isMyTurn and c == 16 then
                        if b <= 13 then
                            local minT = math.max((priv.currentBet or 0) + (priv.minRaise or priv.bb or 10), priv.bb or 10)
                            local potAmt = math.max(minT, math.floor((priv.pot or 20) / 2))
                            sendTableAct("lpk_bet", potAmt)
                        else sendTableAct("lpk_allin") end
                    end
                elseif g == "table_liars" then
                    if not priv.started and c == 12 then sendTableAct("ld_start")
                    elseif priv.isMyTurn then
                        if c == 14 then
                            if b <= 9 then liarQty = math.max(math.max(1, priv.bidQty or 1), liarQty - 1)
                            elseif b <= 17 then liarQty = math.min(40, liarQty + 1)
                            else liarFace = (liarFace % 6) + 1 end
                        elseif c == 16 then
                            if (priv.bidQty or 0) > 0 and b > 14 then sendTableAct("ld_liar")
                            else sendTableAct("ld_bid", { qty = liarQty, face = liarFace }) end
                        end
                    end
                elseif g == "table_gofish" then
                    if not priv.started and c == 10 then sendTableAct("gf_start")
                    elseif priv.started then
                        local rks = priv.ranks or {}
                        if c == 4 then sendTableAct("gf_tgt")
                        elseif c >= 6 and c <= 14 then
                            local ri = gfScroll + (c - 6)
                            if rks[ri] then gfRankIdx = ri end
                        elseif c == 15 then
                            if b <= 9 and gfScroll > 1 then gfScroll = math.max(1, gfScroll - 9)
                            elseif b > 9 and gfScroll + 9 <= #rks then gfScroll = gfScroll + 9 end
                        elseif c == 17 and priv.isMyTurn and rks[gfRankIdx] then
                            sendTableAct("gf_ask", { rank = rks[gfRankIdx].rank, targetIdx = priv.targetIdx })
                        end
                    end
                elseif c == 16 then
                    doUnlink()
                end
            else
                if c == 4 then
                    local code = promptCode(theme); if code then doConnect(nil, nil, code) end
                elseif c == h then
                    if b <= 8 then local t = tables[cursor]; if t then doConnect(t.kioskID, t.side, t.code) end
                    elseif b <= 15 then local code = promptCode(theme); if code then doConnect(nil, nil, code) end
                    elseif b <= 22 then refreshTables(); status = "Scanned"
                    else if hubOk then ClientNet.disconnect(net) end return end
                elseif c >= 6 and c < 6 + math.min(#tables, h - 8) then
                    local idx = c - 5
                    if cursor == idx then local t = tables[idx]; doConnect(t.kioskID, t.side, t.code) else cursor = idx end
                end
            end
        end
    end
end

return TablesApp
