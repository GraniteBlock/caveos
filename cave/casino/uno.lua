-- cave/casino/uno.lua
-- Interactable Tabletop UNO for CaveTable Monitors + Private Pocket Phone Hands!
-- Shared Monitor shows top card, tappable Draw Pile, turn direction, seats, and UNO! catch button.
-- Each connected Phone (or directional monitor) holds & taps ONLY its own private hand!

local MonitorUI = require("cave.casino.ui")

local CasinoUno = {}

local COLORS = { "R", "Y", "G", "B" }
local COLOR_BG = {
    R = colors.red,
    Y = colors.yellow,
    G = colors.lime,
    B = colors.blue,
    W = colors.black,
}
local COLOR_FG = {
    R = colors.white,
    Y = colors.black,
    G = colors.black,
    B = colors.white,
    W = colors.white,
}
local COLOR_NAMES = { R = "RED", Y = "YELLOW", G = "GREEN", B = "BLUE" }

function CasinoUno.newState()
    return {
        started = false,
        winner = nil,
        deck = {},
        discard = {},
        activeColor = "R",
        dir = 1, -- 1 = CW, -1 = CCW
        turnIdx = 1,
        seats = {
            { id = "m:1", name = "Seat 1", phoneID = nil, hand = {}, saidUno = false },
            { id = "m:2", name = "Seat 2", phoneID = nil, hand = {}, saidUno = false },
            { id = "m:3", name = "Seat 3", phoneID = nil, hand = {}, saidUno = false },
            { id = "m:4", name = "Seat 4", phoneID = nil, hand = {}, saidUno = false },
        },
        pendingWildSeat = nil,
        lastAction = "4 Seats Ready! Start UNO or Connect Phones",
    }
end

local function makeUnoDeck()
    local d = {}
    for _, c in ipairs(COLORS) do
        d[#d + 1] = { c = c, v = "0" }
        for _, v in ipairs({ "1", "2", "3", "4", "5", "6", "7", "8", "9", "SKP", "REV", "+2" }) do
            d[#d + 1] = { c = c, v = v }
            d[#d + 1] = { c = c, v = v }
        end
    end
    for _ = 1, 4 do
        d[#d + 1] = { c = "W", v = "WILD" }
        d[#d + 1] = { c = "W", v = "+4" }
    end
    for i = #d, 2, -1 do
        local j = math.random(1, i)
        d[i], d[j] = d[j], d[i]
    end
    return d
end

local function drawOne(uno)
    if #uno.deck == 0 then
        if #uno.discard <= 1 then return nil end
        local top = table.remove(uno.discard)
        for i = 1, #uno.discard do uno.deck[#uno.deck + 1] = uno.discard[i] end
        uno.discard = { top }
        for i = #uno.deck, 2, -1 do
            local j = math.random(1, i)
            uno.deck[i], uno.deck[j] = uno.deck[j], uno.deck[i]
        end
    end
    return table.remove(uno.deck)
end

local function findSeatByActor(uno, phoneID, side)
    for i = 1, #uno.seats do
        local s = uno.seats[i]
        if phoneID and s.phoneID == phoneID then return s, i end
        if (not phoneID) and side and s.side == side and not s.phoneID then return s, i end
    end
    return nil, nil
end

function CasinoUno.syncPlayers(uno, st, kState)
    if uno.started then return end
    local kept, seen = {}, {}
    for _, tp in ipairs(st.tablePlayers or {}) do
        local key = "p:" .. tostring(tp.phoneID)
        if not seen[key] then
            seen[key] = true
            local prev = findSeatByActor(uno, tp.phoneID, nil)
            kept[#kept + 1] = {
                id = key,
                name = tostring(tp.username or "Player"),
                phoneID = tp.phoneID,
                side = st.side,
                hand = prev and prev.hand or {},
                saidUno = prev and prev.saidUno or false,
            }
        end
    end
    for idx, s in ipairs(uno.seats or {}) do
        if not s.phoneID then
            local sid = s.id or ("m:" .. tostring(idx))
            s.id = sid
            if not seen[sid] and (#kept < 4 or s.custom) then
                seen[sid] = true
                kept[#kept + 1] = s
            end
        end
    end
    local pad = 1
    while #kept < 4 do
        local sId = "m:" .. tostring(pad)
        if not seen[sId] then
            seen[sId] = true
            kept[#kept + 1] = { id = sId, name = "Seat " .. tostring(#kept + 1), phoneID = nil, side = st.side, hand = {}, saidUno = false }
        end
        pad = pad + 1
        if pad > 8 then break end
    end
    uno.seats = kept
end

function CasinoUno.canPlay(card, top, activeColor)
    if not card or not top then return false end
    if card.c == "W" then return true end
    if card.c == activeColor then return true end
    if card.v == top.v then return true end
    return false
end

local function stepTurn(uno, steps)
    local n = #uno.seats
    if n == 0 then return end
    steps = steps or 1
    local cur = uno.turnIdx or 1
    for _ = 1, steps do
        cur = ((cur - 1 + uno.dir) % n) + 1
    end
    uno.turnIdx = cur
end

function CasinoUno.startRound(uno)
    if #uno.seats < 2 then
        uno.lastAction = "Need 2+ seated players!"
        return false
    end
    uno.deck = makeUnoDeck()
    uno.discard = {}
    uno.dir = 1
    uno.turnIdx = 1
    uno.winner = nil
    uno.pendingWildSeat = nil
    for i = 1, #uno.seats do
        uno.seats[i].hand = {}
        uno.seats[i].saidUno = false
        for _ = 1, 7 do
            local c = drawOne(uno)
            if c then uno.seats[i].hand[#uno.seats[i].hand + 1] = c end
        end
    end
    -- Flip first non-wild card onto discard
    local first = drawOne(uno)
    while first and first.c == "W" do
        table.insert(uno.deck, 1, first)
        first = drawOne(uno)
    end
    uno.discard = { first or { c = "R", v = "1" } }
    uno.activeColor = uno.discard[1].c
    uno.started = true
    uno.lastAction = "UNO started! Turn: " .. uno.seats[1].name
    return true
end

function CasinoUno.handleAction(uno, st, kState, act, data, phoneID)
    if act == "uno_join_local" then
        if uno.started then return end
        if #uno.seats >= 8 then uno.lastAction = "Table full (8)"; return end
        local idx = #uno.seats + 1
        uno.seats[idx] = {
            id = "m:" .. tostring(st.side) .. ":" .. tostring(idx),
            name = "Seat " .. tostring(idx),
            phoneID = nil,
            side = st.side,
            hand = {},
            saidUno = false,
        }
        uno.lastAction = "Seat " .. idx .. " joined!"
        return
    elseif act == "uno_start" then
        CasinoUno.startRound(uno)
        return
    elseif not uno.started or uno.winner then
        return
    end

    local curSeat = uno.seats[uno.turnIdx]
    local actorSeat, actorIdx = findSeatByActor(uno, phoneID, st.side)
    if not actorSeat and not phoneID and curSeat and not curSeat.phoneID then
        actorSeat = curSeat; actorIdx = uno.turnIdx
    end

    if act == "uno_call" and actorSeat then
        if #actorSeat.hand <= 2 then
            actorSeat.saidUno = true
            uno.lastAction = actorSeat.name .. " shouted UNO!"
        end
        return
    elseif act == "uno_catch" then
        local caught = false
        for i = 1, #uno.seats do
            local s = uno.seats[i]
            if #s.hand == 1 and not s.saidUno and i ~= actorIdx then
                local c1, c2 = drawOne(uno), drawOne(uno)
                if c1 then s.hand[#s.hand + 1] = c1 end
                if c2 then s.hand[#s.hand + 1] = c2 end
                uno.lastAction = "CAUGHT " .. s.name .. "! +2 penalty cards"
                caught = true
                break
            end
        end
        if not caught then uno.lastAction = "No uncalled UNO to catch" end
        return
    end

    if not curSeat then return end
    if actorIdx and actorIdx ~= uno.turnIdx then return end

    if uno.pendingWildSeat then
        if act == "uno_color" and COLOR_BG[data] then
            uno.activeColor = data
            local card = uno.discard[#uno.discard]
            local nextVictim = ((uno.turnIdx - 1 + uno.dir) % #uno.seats) + 1
            uno.pendingWildSeat = nil
            if card and card.v == "+4" then
                local vs = uno.seats[nextVictim]
                for _ = 1, 4 do local c = drawOne(uno); if c then vs.hand[#vs.hand + 1] = c end end
                vs.saidUno = false
                uno.lastAction = curSeat.name .. " -> " .. COLOR_NAMES[data] .. " & " .. vs.name .. " +4!"
                stepTurn(uno, 2)
            else
                uno.lastAction = curSeat.name .. " chose " .. COLOR_NAMES[data]
                stepTurn(uno, 1)
            end
        end
        return
    end

    if act == "uno_draw" then
        local c = drawOne(uno)
        if c then
            curSeat.hand[#curSeat.hand + 1] = c
            curSeat.saidUno = false
            uno.lastAction = curSeat.name .. " drew 1 card"
        end
        stepTurn(uno, 1)
    elseif act == "uno_play" then
        local cardIdx = tonumber(data)
        local card = cardIdx and curSeat.hand[cardIdx] or nil
        local top = uno.discard[#uno.discard]
        if not card or not CasinoUno.canPlay(card, top, uno.activeColor) then
            uno.lastAction = "Card does not match!"
            return
        end
        table.remove(curSeat.hand, cardIdx)
        uno.discard[#uno.discard + 1] = card
        if #curSeat.hand > 1 then curSeat.saidUno = false end

        if #curSeat.hand == 0 then
            uno.winner = curSeat.name
            uno.started = false
            uno.lastAction = curSeat.name .. " WINS UNO!"
            return
        end

        if card.c == "W" then
            uno.pendingWildSeat = uno.turnIdx
            uno.lastAction = curSeat.name .. " played " .. card.v .. " - Pick Color!"
            return
        end

        uno.activeColor = card.c
        if card.v == "REV" then
            if #uno.seats == 2 then
                uno.lastAction = curSeat.name .. " REVERSE (Plays again)"
                return
            end
            uno.dir = -uno.dir
            uno.lastAction = curSeat.name .. " REVERSED direction!"
            stepTurn(uno, 1)
        elseif card.v == "SKP" then
            local skipped = uno.seats[((uno.turnIdx - 1 + uno.dir) % #uno.seats) + 1]
            uno.lastAction = curSeat.name .. " SKIPPED " .. skipped.name
            stepTurn(uno, 2)
        elseif card.v == "+2" then
            local vs = uno.seats[((uno.turnIdx - 1 + uno.dir) % #uno.seats) + 1]
            for _ = 1, 2 do local c = drawOne(uno); if c then vs.hand[#vs.hand + 1] = c end end
            vs.saidUno = false
            uno.lastAction = curSeat.name .. " hit " .. vs.name .. " +2!"
            stepTurn(uno, 2)
        else
            uno.lastAction = curSeat.name .. " played " .. COLOR_NAMES[card.c] .. " " .. card.v
            stepTurn(uno, 1)
        end
    end
end

function CasinoUno.buildPrivateSnapshot(uno, seat)
    local top = uno.discard[#uno.discard]
    local isMyTurn = uno.started and (uno.seats[uno.turnIdx] == seat)
    local playable = {}
    for i = 1, #(seat.hand or {}) do
        playable[i] = isMyTurn and (not uno.pendingWildSeat) and CasinoUno.canPlay(seat.hand[i], top, uno.activeColor) or false
    end
    local cur = uno.seats[uno.turnIdx]
    return {
        game = "table_uno",
        started = uno.started,
        winner = uno.winner,
        isMyTurn = isMyTurn,
        turnName = cur and cur.name or "",
        activeColor = uno.activeColor,
        topCard = top,
        hand = seat.hand or {},
        playable = playable,
        saidUno = seat.saidUno,
        needWildColor = (isMyTurn and uno.pendingWildSeat == uno.turnIdx),
        lastAction = uno.lastAction,
        canCatch = (function()
            for i = 1, #uno.seats do
                if uno.seats[i] ~= seat and #uno.seats[i].hand == 1 and not uno.seats[i].saidUno then return true end
            end
            return false
        end)(),
    }
end

function CasinoUno.drawMonitor(st, kState)
    local uno = st.uno
    CasinoUno.syncPlayers(uno, st, kState)
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Table UNO")
    local w, h = st.w, st.h

    -- Seated players with active-turn spotlight and UNO! red alert badge
    local seats = uno.seats
    local seatStartY = (h >= 14) and 4 or 3
    local seatRowsUsed = 1
    if #seats == 0 then
        MonitorUI.centerAt(st, 1, seatStartY, w, "Link Phones (#" .. tostring(st.code) .. ") or +SEAT", colors.yellow, colors.green)
    else
        local perRow = (w >= 38) and 4 or ((w >= 20) and 2 or 1)
        local count = math.min(8, #seats)
        local cols = math.min(perRow, count)
        local cw = math.max(5, math.floor((w - 2) / math.max(1, cols)))
        seatRowsUsed = math.ceil(count / perRow)
        if seatStartY + seatRowsUsed > h - 4 then seatRowsUsed = math.max(1, h - 4 - seatStartY) end
        for i = 1, count do
            local s = seats[i]
            local row = math.floor((i - 1) / perRow)
            local col = (i - 1) % perRow
            if row < seatRowsUsed then
                local sx = 2 + col * cw
                local sy = seatStartY + row
                local bw = math.min(cw - 1, w - sx + 1)
                if bw >= 3 and sy <= h - 3 then
                    local isTurn = uno.started and (uno.turnIdx == i)
                    local isUnoAlert = uno.started and (#s.hand == 1)
                    local bg = isTurn and colors.yellow or (isUnoAlert and colors.red or colors.black)
                    local fg = (bg == colors.yellow) and colors.black or colors.white
                    local nameMax = math.max(1, bw - (isTurn and 5 or 3))
                    local tag = isUnoAlert and "!" or ""
                    local core = string.format("%s(%d)%s", tostring(s.name):sub(1, nameMax), #s.hand, tag)
                    local lbl = isTurn and (">" .. core .. "<") or core
                    MonitorUI.fillRect(st, sx, sy, bw, 1, bg)
                    MonitorUI.centerAt(st, sx, sy, bw, lbl, fg, bg)
                end
            end
        end
    end

    -- Center Shared Tabletop: Ornate Draw Pile + Color-Coded Giant Discard Card
    local top = uno.discard[#uno.discard]
    local dirStr = (uno.dir == 1) and "CW >>>" or "<<< CCW"
    local colTxt = COLOR_NAMES[uno.activeColor] or "WILD"
    local activeBg = COLOR_BG[uno.activeColor] or colors.black
    local activeFg = COLOR_FG[uno.activeColor] or colors.white
    local statY = math.max(seatStartY + seatRowsUsed + 2, h - 2)
    local centerY = seatStartY + seatRowsUsed + ((h >= 16) and 1 or 0)
    if centerY < statY - 1 then
        local pillW = math.min(w - 2, 26)
        local pillX = math.max(1, math.floor((w - pillW) / 2) + 1)
        MonitorUI.fillRect(st, pillX, centerY, pillW, 1, activeBg)
        MonitorUI.centerAt(st, pillX, centerY, pillW, string.format(" %s  |  %s ", colTxt, dirStr), activeFg, activeBg)
    end

    local pileY = centerY + 1
    local availH = math.max(1, statY - pileY - ((h >= 16) and 1 or 0))
    local cardH = math.max(1, math.min(7, availH))
    local cardW = math.max(5, math.min(13, math.floor((w - 8) / 2)))
    if cardW >= 4 and cardH >= 2 and cardW % 2 == 0 and cardW > 6 then cardW = cardW - 1 end
    local gap = (w >= 28) and 4 or 2
    local totalW = cardW * 2 + gap
    local leftX = math.max(1, math.floor((w - totalW) / 2) + 1)
    local rightX = leftX + cardW + gap
    if cardH >= 5 and availH > cardH then
        pileY = pileY + math.floor((availH - cardH) / 2)
    end

    if pileY <= statY - 1 then
        -- Draw pile card back with diagonal gold accent
        MonitorUI.fillRect(st, leftX, pileY, cardW, cardH, colors.blue)
        if cardH >= 3 and cardW >= 5 then
            MonitorUI.drawDoubleBox(st, leftX, pileY, cardW, cardH, colors.lightBlue, colors.blue)
        end
        if cardH >= 5 and cardW >= 7 then
            MonitorUI.centerAt(st, leftX + 1, pileY + 1, cardW - 2, "CAVE", colors.lightBlue, colors.blue)
            MonitorUI.centerAt(st, leftX + 1, pileY + cardH - 2, cardW - 2, tostring(#uno.deck) .. " LEFT", colors.cyan, colors.blue)
        end
        local midL = pileY + math.floor((cardH - 1) / 2)
        local dLbl = (cardW >= 6) and "DECK" or "DK"
        MonitorUI.centerAt(st, leftX + 1, midL, math.max(1, cardW - 2), dLbl, colors.yellow, colors.blue)

        -- Framed top discard card with crisp inner white badge
        local cBg = top and (COLOR_BG[uno.activeColor] or COLOR_BG[top.c] or colors.black) or colors.gray
        local cFg = top and (COLOR_FG[uno.activeColor] or colors.white) or colors.white
        local valStr = top and tostring(top.v) or "UNO"
        MonitorUI.fillRect(st, rightX, pileY, cardW, cardH, cBg)
        if cardH >= 3 and cardW >= 5 then
            MonitorUI.drawDoubleBox(st, rightX, pileY, cardW, cardH, colors.white, cBg)
            if cardH >= 5 and cardW >= 7 then
                MonitorUI.writeAt(st, rightX + 1, pileY + 1, valStr:sub(1, 3), cFg, cBg)
                MonitorUI.writeAt(st, rightX + cardW - 1 - math.min(3, #valStr), pileY + cardH - 2, valStr:sub(1, 3), cFg, cBg)
            end
        end
        local midR = pileY + math.floor((cardH - 1) / 2)
        if cardW >= 7 and cardH >= 5 then
            local badgeW = math.min(cardW - 4, math.max(5, #valStr + 2))
            local badgeX = rightX + math.floor((cardW - badgeW) / 2)
            MonitorUI.fillRect(st, badgeX, midR, badgeW, 1, colors.white)
            local badgeFg = (cBg == colors.yellow or cBg == colors.lime) and colors.black or cBg
            MonitorUI.centerAt(st, badgeX, midR, badgeW, valStr, badgeFg, colors.white)
        else
            MonitorUI.centerAt(st, rightX, midR, cardW, valStr, cFg, cBg)
        end
    end

    -- Status / Win Banner
    if uno.winner then
        MonitorUI.fillRect(st, 1, statY, w, 1, colors.yellow)
        MonitorUI.centerAt(st, 1, statY, w, "*** WINNER: " .. tostring(uno.winner):upper() .. "! ***", colors.black, colors.yellow)
    else
        MonitorUI.fillRect(st, 1, statY, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, statY, w, tostring(uno.lastAction or ""), colors.yellow, colors.black)
    end

    -- Bottom Tabletop Buttons
    if not uno.started then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "+ SEAT", a = "uno_join_local" },
            { bg = (#seats >= 2) and colors.lime or colors.gray, fg = colors.black, l = "START UNO", a = "uno_start" },
        })
    elseif uno.pendingWildSeat then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.red, fg = colors.white, l = "RED", a = "uno_color", d = "R" },
            { bg = colors.yellow, fg = colors.black, l = "YEL", a = "uno_color", d = "Y" },
            { bg = colors.lime, fg = colors.black, l = "GRN", a = "uno_color", d = "G" },
            { bg = colors.blue, fg = colors.white, l = "BLU", a = "uno_color", d = "B" },
        })
    else
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.lightBlue, fg = colors.black, l = "DRAW", a = "uno_draw" },
            { bg = colors.orange, fg = colors.black, l = "CATCH!", a = "uno_catch" },
            { bg = colors.yellow, fg = colors.black, l = "UNO!", a = "uno_call" },
        })
    end
end

return CasinoUno
