-- cave/casino/uno.lua
-- Interactable Tabletop UNO for CaveCasino Monitors + Private Pocket Phone Hands!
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
    -- Merge phones connected to this monitor + local multi-monitor seats (if other monitors set to table_uno)
    local kept = {}
    local seenId = {}
    for _, tp in ipairs(st.tablePlayers or {}) do
        local key = "p:" .. tostring(tp.phoneID)
        if not seenId[key] then
            seenId[key] = true
            local prev = findSeatByActor(uno, tp.phoneID, nil)
            kept[#kept + 1] = {
                id = key,
                name = tostring(tp.username or "Player"),
                phoneID = tp.phoneID,
                side = st.side,
                hand = prev and prev.hand or {},
                saidUno = false,
            }
        end
    end
    for mSide, mSt in pairs(kState.stations or {}) do
        if mSt.mode == "table_uno" and (#(mSt.tablePlayers or {}) == 0 or mSide ~= st.side) then
            -- Allow computer-monitor guests to sit right on any UNO monitor
            for _, s in ipairs(uno.seats) do
                if s.side == mSide and not s.phoneID and not seenId[s.id] then
                    seenId[s.id] = true
                    kept[#kept + 1] = s
                end
            end
        end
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

    -- Seated players across row 4..5
    local seats = uno.seats
    if #seats == 0 then
        MonitorUI.centerAt(st, 1, 5, w, "Connect Phones (#" .. tostring(st.code) .. ") or +SEAT", colors.yellow, colors.green)
    else
        local cw = math.max(7, math.floor((w - 2) / math.max(1, math.min(4, #seats))))
        for i = 1, math.min(8, #seats) do
            local s = seats[i]
            local row = (i <= 4) and 0 or 1
            local col = (i - 1) % 4
            local sx = 2 + col * cw
            local sy = 4 + row
            if sx + cw - 1 <= w and sy <= h - 4 then
                local isTurn = uno.started and (uno.turnIdx == i)
                local bg = isTurn and colors.yellow or ((#s.hand == 1) and colors.red or colors.black)
                local fg = (bg == colors.yellow) and colors.black or colors.white
                local lbl = string.format("%s(%d)", tostring(s.name):sub(1, math.max(3, cw - 5)), #s.hand)
                MonitorUI.fillRect(st, sx, sy, cw - 1, 1, bg)
                MonitorUI.writeAt(st, sx, sy, lbl, fg, bg)
            end
        end
    end

    -- Center Shared Tabletop: Big Draw Pile + Huge Colored Top Discard Card
    local top = uno.discard[#uno.discard]
    local dirStr = (uno.dir == 1) and "CW >>" or "<< CCW"
    local colTxt = COLOR_NAMES[uno.activeColor] or "WILD"
    local centerY = (#seats > 4) and 7 or 6
    MonitorUI.centerAt(st, 1, centerY, w, string.format("ACTIVE: %s   DIR: %s", colTxt, dirStr), colors.white, colors.green)

    local cardW = (st.tier == "large") and 12 or ((st.tier == "medium") and 9 or 6)
    local cardH = (st.tier == "large") and 5 or ((st.tier == "medium") and 3 or 3)
    local pileY = centerY + 1
    local leftX = math.max(2, math.floor(w / 2) - cardW - 2)
    local rightX = leftX + cardW + 3

    MonitorUI.fillRect(st, leftX, pileY, cardW, cardH, colors.blue)
    MonitorUI.drawBox(st, leftX, pileY, cardW, cardH, colors.lightBlue)
    MonitorUI.centerAt(st, leftX, pileY + math.floor(cardH / 2), cardW, "DECK", colors.white, colors.blue)
    if top then
        local cBg = COLOR_BG[uno.activeColor] or COLOR_BG[top.c] or colors.black
        local cFg = COLOR_FG[uno.activeColor] or colors.white
        MonitorUI.fillRect(st, rightX, pileY, cardW, cardH, cBg)
        MonitorUI.drawBox(st, rightX, pileY, cardW, cardH, cFg)
        MonitorUI.centerAt(st, rightX, pileY + math.floor(cardH / 2), cardW, tostring(top.v), cFg, cBg)
    else
        MonitorUI.fillRect(st, rightX, pileY, cardW, cardH, colors.gray)
        MonitorUI.drawBox(st, rightX, pileY, cardW, cardH, colors.white)
        MonitorUI.centerAt(st, rightX, pileY + math.floor(cardH / 2), cardW, "UNO", colors.white, colors.gray)
    end

    local statY = math.min(h - 2, pileY + cardH + 1)
    MonitorUI.fillRect(st, 1, statY, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, statY, w, tostring(uno.lastAction or ""), uno.winner and colors.lime or colors.yellow, colors.black)

    -- Bottom Tabletop Buttons
    if not uno.started then
        local half = math.max(6, math.floor((w - 5) / 2))
        MonitorUI.addBtn(st, 2, h, half, 1, colors.cyan, colors.black, "+ SEAT", "uno_join_local", nil)
        MonitorUI.addBtn(st, 3 + half, h, w - (3 + half), 1, (#seats >= 2) and colors.lime or colors.gray, colors.black, "START UNO", "uno_start", nil)
    elseif uno.pendingWildSeat then
        local cw4 = math.max(3, math.floor((w - 6) / 4))
        MonitorUI.addBtn(st, 2, h, cw4, 1, colors.red, colors.white, "RED", "uno_color", "R")
        MonitorUI.addBtn(st, 3 + cw4, h, cw4, 1, colors.yellow, colors.black, "YEL", "uno_color", "Y")
        MonitorUI.addBtn(st, 4 + cw4 * 2, h, cw4, 1, colors.lime, colors.black, "GRN", "uno_color", "G")
        MonitorUI.addBtn(st, 5 + cw4 * 3, h, w - (5 + cw4 * 3), 1, colors.blue, colors.white, "BLU", "uno_color", "B")
    else
        local b3 = math.max(5, math.floor((w - 5) / 3))
        MonitorUI.addBtn(st, 2, h, b3, 1, colors.lightBlue, colors.black, "DRAW", "uno_draw", nil)
        MonitorUI.addBtn(st, 3 + b3, h, b3, 1, colors.orange, colors.black, "CATCH!", "uno_catch", nil)
        MonitorUI.addBtn(st, 4 + b3 * 2, h, w - (4 + b3 * 2), 1, colors.yellow, colors.black, "UNO!", "uno_call", nil)
    end
end

return CasinoUno
