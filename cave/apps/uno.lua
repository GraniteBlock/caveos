-- cave/apps/uno.lua
-- Standalone CaveCorp UNO for CaveOS Pocket Computers (26x20) & CaveDesktop.
-- Features 2x3 color-coded mini-cards (16 visible at once), 1-3 smart AI bots,
-- full UNO rules (0-9, Skip, Reverse, Draw +2, Wild, Wild +4), UNO! call,
-- wild color picker, paging, mouse/touch hitboxes, and keyboard shortcuts.

local Themes = require("cave.os.themes")
local Notify = require("cave.os.notify")

local UnoApp = {}

local COLORS_ORDER = { "R", "Y", "G", "B" }
local COLOR_NAMES = { R = "RED", Y = "YEL", G = "GRN", B = "BLU" }
local COLOR_BG = {
    R = colors.red,
    Y = colors.yellow,
    G = colors.green,
    B = colors.blue,
    W = colors.black,
}
local COLOR_FG = {
    R = colors.white,
    Y = colors.black,
    G = colors.white,
    B = colors.white,
    W = colors.yellow,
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

local function makeDeck()
    local deck = {}
    for _, col in ipairs(COLORS_ORDER) do
        deck[#deck + 1] = { c = col, v = "0" }
        for n = 1, 9 do
            deck[#deck + 1] = { c = col, v = tostring(n) }
            deck[#deck + 1] = { c = col, v = tostring(n) }
        end
        for _, sp in ipairs({ "S", "R", "+2" }) do
            deck[#deck + 1] = { c = col, v = sp }
            deck[#deck + 1] = { c = col, v = sp }
        end
    end
    for _ = 1, 4 do
        deck[#deck + 1] = { c = "W", v = "W" }
        deck[#deck + 1] = { c = "W", v = "+4" }
    end
    for i = #deck, 2, -1 do
        local j = math.random(1, i)
        deck[i], deck[j] = deck[j], deck[i]
    end
    return deck
end

local function refillDeck(game)
    if #game.deck > 0 then return end
    if #game.discard <= 1 then
        game.deck = makeDeck()
        return
    end
    local top = table.remove(game.discard)
    for i = 1, #game.discard do
        game.deck[#game.deck + 1] = game.discard[i]
    end
    game.discard = { top }
    for i = #game.deck, 2, -1 do
        local j = math.random(1, i)
        game.deck[i], game.deck[j] = game.deck[j], game.deck[i]
    end
end

local function drawCards(game, pIdx, count)
    local p = game.players[pIdx]
    for _ = 1, count do
        refillDeck(game)
        local card = table.remove(game.deck)
        if card then
            p.hand[#p.hand + 1] = card
        end
    end
    p.saidUno = false
end

local function cardCode2(card)
    local v = tostring(card.v or "?")
    if v == "W" then return "WI" end
    if v == "+4" then return "+4" end
    if v == "+2" then return "+2" end
    if v == "S" then return "SK" end
    if v == "R" then return "RV" end
    return " " .. v:sub(1, 1)
end

local function cardLabel(card)
    if not card then return "?" end
    if card.c == "W" then
        return (card.v == "+4") and "WILD +4" or "WILD COLOR"
    end
    local cn = COLOR_NAMES[card.c] or "?"
    if card.v == "S" then return cn .. " SKIP" end
    if card.v == "R" then return cn .. " REV" end
    if card.v == "+2" then return cn .. " +2" end
    return cn .. " " .. tostring(card.v)
end

local function canPlay(card, topCard, activeColor)
    if not card then return false end
    if card.c == "W" then return true end
    if card.c == activeColor then return true end
    if topCard and card.v == topCard.v then return true end
    return false
end

local function bestBotColor(hand)
    local counts = { R = 0, Y = 0, G = 0, B = 0 }
    for _, c in ipairs(hand) do
        if counts[c.c] then counts[c.c] = counts[c.c] + 1 end
    end
    local bestC, bestN = "R", -1
    for _, col in ipairs(COLORS_ORDER) do
        if counts[col] > bestN then bestC, bestN = col, counts[col] end
    end
    return bestC
end

local function chooseBotCard(hand, topCard, activeColor)
    local bestIdx, bestScore = nil, -1
    for i = 1, #hand do
        local c = hand[i]
        if canPlay(c, topCard, activeColor) then
            local score = 10
            if c.v == "+4" then score = 5
            elseif c.v == "W" then score = 4
            elseif c.v == "+2" then score = 20
            elseif c.v == "S" or c.v == "R" then score = 16
            else score = 12 + (tonumber(c.v) or 0) * 0.2 end
            if score > bestScore then bestIdx, bestScore = i, score end
        end
    end
    return bestIdx
end

local function newGame(botCount, playerName)
    local players = {
        { name = tostring(playerName or "You"):sub(1, 10), isBot = false, hand = {}, saidUno = false },
    }
    local botNames = { "BotRed", "BotBlu", "BotGrn" }
    for i = 1, botCount do
        players[#players + 1] = { name = botNames[i] or ("Bot" .. i), isBot = true, hand = {}, saidUno = false }
    end
    local game = {
        deck = makeDeck(),
        discard = {},
        players = players,
        turn = 1,
        dir = 1,
        activeColor = "R",
        winner = nil,
        status = "Your turn! Tap or pick a card.",
        pendingWildIdx = nil,
        unoArmed = false,
    }
    for p = 1, #players do
        drawCards(game, p, 7)
    end
    local first = table.remove(game.deck)
    while first and first.c == "W" do
        table.insert(game.deck, 1, first)
        first = table.remove(game.deck)
    end
    game.discard[#game.discard + 1] = first or { c = "R", v = "0" }
    game.activeColor = game.discard[1].c
    return game
end

local function nextSeat(game, steps)
    local n = #game.players
    local idx = game.turn
    local s = steps or 1
    for _ = 1, s do
        idx = idx + game.dir
        if idx < 1 then idx = n elseif idx > n then idx = 1 end
    end
    return idx
end

local function applyPlayedCard(game, pIdx, cardIdx, chosenColor)
    local p = game.players[pIdx]
    local card = table.remove(p.hand, cardIdx)
    if not card then return false end
    game.discard[#game.discard + 1] = card

    if card.c == "W" then
        game.activeColor = (COLOR_BG[chosenColor] and chosenColor ~= "W") and chosenColor or bestBotColor(p.hand)
    else
        game.activeColor = card.c
    end

    -- Win check
    if #p.hand == 0 then
        game.winner = p.name
        game.status = p.name .. " WINS UNO!"
        return true
    end

    -- Check UNO! reminder / penalty for human
    local unoNote = ""
    if #p.hand == 1 then
        if p.isBot then
            p.saidUno = true
            unoNote = " [UNO!]"
        elseif game.unoArmed or p.saidUno then
            p.saidUno = true
            game.unoArmed = false
            unoNote = " [UNO!]"
        else
            -- Friendly auto-penalty only if they forgot to arm UNO
            drawCards(game, pIdx, 2)
            unoNote = " (Forgot UNO! +2)"
        end
    else
        game.unoArmed = false
    end

    local skip = 1
    local extraMsg = ""
    if card.v == "R" then
        if #game.players == 2 then
            skip = 2
            extraMsg = " (Skip)"
        else
            game.dir = -game.dir
            extraMsg = " (Rev)"
        end
    elseif card.v == "S" then
        skip = 2
        extraMsg = " (Skip)"
    elseif card.v == "+2" then
        local victim = nextSeat(game, 1)
        drawCards(game, victim, 2)
        skip = 2
        extraMsg = " (" .. game.players[victim].name .. " +2)"
    elseif card.v == "+4" then
        local victim = nextSeat(game, 1)
        drawCards(game, victim, 4)
        skip = 2
        extraMsg = " (" .. game.players[victim].name .. " +4)"
    end

    game.status = p.name .. ": " .. cardLabel(card) .. extraMsg .. unoNote
    game.turn = nextSeat(game, skip)
    return true
end

local function drawMiniCard(x, y, card, selected, playable)
    local bg = COLOR_BG[card.c] or colors.gray
    local fg = COLOR_FG[card.c] or colors.white
    local code = cardCode2(card)
    local topBar = selected and "==" or (playable and ".." or "  ")
    local botBar = selected and "==" or "  "
    local topFg = selected and colors.white or (playable and colors.white or fg)
    term.setBackgroundColor(bg)
    term.setCursorPos(x, y)
    term.setTextColor(topFg)
    term.write(topBar)
    term.setCursorPos(x, y + 1)
    term.setTextColor(fg)
    term.write(code)
    term.setCursorPos(x, y + 2)
    term.setTextColor(selected and colors.white or fg)
    term.write(botBar)
end

local function drawTopPileCard(x, y, card, activeColor)
    local bg = COLOR_BG[activeColor] or colors.red
    local fg = COLOR_FG[activeColor] or colors.white
    local v = tostring(card.v or "?")
    local mid = (#v == 1) and (" " .. v .. " ") or (v:sub(1, 3))
    term.setBackgroundColor(bg)
    term.setTextColor(fg)
    term.setCursorPos(x, y);     term.write("+---+")
    term.setCursorPos(x, y + 1); term.write("|" .. mid .. string.rep(" ", math.max(0, 3 - #mid)) .. "|")
    term.setCursorPos(x, y + 2); term.write("+---+")
end

local function pickBotCount(theme)
    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " CaveCorp UNO", colors.black, colors.red)
        writePad(3, " +" .. string.rep("-", math.max(6, w - 4)) .. "+", colors.yellow, theme.interface.background)
        writePad(4, " |   SOLO / BOT UNO     |", colors.yellow, theme.interface.background)
        writePad(5, " |   2x3 Color Cards!   |", colors.lime, theme.interface.background)
        writePad(6, " +" .. string.rep("-", math.max(6, w - 4)) .. "+", colors.yellow, theme.interface.background)
        writePad(8, "  [1] You vs 1 Bot", colors.white, theme.interface.background)
        writePad(10, "  [2] You vs 2 Bots", colors.lime, theme.interface.background)
        writePad(12, "  [3] You vs 3 Bots", colors.cyan, theme.interface.background)
        writePad(15, " Tip: Tap UNO! when you", theme.interface.muted, theme.interface.background)
        writePad(16, " play down to 1 card.", theme.interface.muted, theme.interface.background)
        writePad(h, " Pick [1/2/3]   [Q]Exit", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, _, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then return 1
            elseif ch == "2" then return 2
            elseif ch == "3" then return 3
            elseif ch == "q" then return nil end
        elseif ev == "key" and a == keys.escape then
            return nil
        elseif ev == "mouse_click" then
            if c == 8 then return 1
            elseif c == 10 then return 2
            elseif c == 12 then return 3
            elseif c == h then return nil end
        end
    end
end

local function pickWildColor(theme)
    while true do
        local _, h = term.getSize()
        writePad(12, "  Pick WILD color:", colors.yellow, colors.black)
        term.setCursorPos(2, 13)
        term.setBackgroundColor(colors.red);    term.setTextColor(colors.white); term.write(" [R] ")
        term.setBackgroundColor(colors.black);  term.write(" ")
        term.setBackgroundColor(colors.yellow); term.setTextColor(colors.black); term.write(" [Y] ")
        term.setBackgroundColor(colors.black);  term.write(" ")
        term.setBackgroundColor(colors.green);  term.setTextColor(colors.white); term.write(" [G] ")
        term.setBackgroundColor(colors.black);  term.write(" ")
        term.setBackgroundColor(colors.blue);   term.setTextColor(colors.white); term.write(" [B] ")
        writePad(h, " Tap color or R/Y/G/B", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):upper()
            if COLOR_BG[ch] and ch ~= "W" then return ch end
        elseif ev == "mouse_click" and c == 13 then
            if b >= 2 and b <= 6 then return "R"
            elseif b >= 8 and b <= 12 then return "Y"
            elseif b >= 14 and b <= 18 then return "G"
            elseif b >= 20 and b <= 24 then return "B" end
        end
    end
end

function UnoApp.run(settings, theme)
    theme = theme or Themes.load(settings and settings.themeName or "cave_dark")
    local botCount = pickBotCount(theme)
    if not botCount then return end

    local game = newGame(botCount, settings and settings.username or "You")
    local cursor = 1
    local page = 1
    local botTimer = nil
    local PER_ROW = 8
    local PER_PAGE = 16

    local function syncCursor()
        local hand = game.players[1].hand
        if #hand == 0 then cursor = 1; page = 1; return end
        if cursor < 1 then cursor = 1 end
        if cursor > #hand then cursor = #hand end
        page = math.floor((cursor - 1) / PER_PAGE) + 1
    end

    while true do
        syncCursor()
        local w, h = term.getSize()
        local me = game.players[1]
        local hand = me.hand
        local top = game.discard[#game.discard]
        local myTurn = (game.turn == 1 and not game.winner)
        local totalPages = math.max(1, math.ceil(#hand / PER_PAGE))
        if page > totalPages then page = totalPages end
        local startIdx = (page - 1) * PER_PAGE + 1

        term.setBackgroundColor(colors.green)
        term.clear()

        -- Header
        local dirLbl = (game.dir == 1) and "CW" or "CCW"
        writePad(1, string.format(" CaveCorp UNO | %s | %s", COLOR_NAMES[game.activeColor] or "?", dirLbl),
            COLOR_FG[game.activeColor] or colors.white, COLOR_BG[game.activeColor] or colors.red)

        -- Opponents strip (row 2)
        term.setCursorPos(1, 2)
        term.setBackgroundColor(colors.black)
        term.write(string.rep(" ", w))
        local ox = 2
        for i = 2, #game.players do
            local op = game.players[i]
            local act = (game.turn == i and not game.winner)
            term.setCursorPos(ox, 2)
            term.setBackgroundColor(act and colors.yellow or colors.black)
            term.setTextColor(act and colors.black or (op.saidUno and colors.red or colors.lightGray))
            local tag = string.format("%s:%d", op.name:sub(1, 4), #op.hand)
            term.write(" " .. tag .. " ")
            ox = ox + #tag + 3
            if ox > w - 5 then break end
        end

        -- Center pile area (rows 3..5)
        drawTopPileCard(3, 3, top, game.activeColor)
        term.setBackgroundColor(colors.blue); term.setTextColor(colors.yellow)
        term.setCursorPos(10, 3); term.write("+----+")
        term.setCursorPos(10, 4); term.write("|DK" .. string.format("%2d", #game.deck) .. "|")
        term.setCursorPos(10, 5); term.write("+----+")
        term.setBackgroundColor(colors.green); term.setTextColor(colors.white)
        term.setCursorPos(18, 3); term.write("HAND:")
        term.setCursorPos(18, 4); term.setTextColor(colors.yellow); term.write(tostring(#hand) .. " crds")
        if game.unoArmed then
            term.setCursorPos(18, 5); term.setBackgroundColor(colors.red); term.setTextColor(colors.white); term.write(" UNO! ")
        end

        -- Status bar (row 6)
        writePad(6, " " .. tostring(game.status):sub(1, w - 2),
            game.winner and colors.black or (myTurn and colors.yellow or colors.white),
            game.winner and colors.yellow or colors.gray)

        -- 2x3 color-coded UNO mini-cards (rows 7..9 and 10..12, 8 per row)
        local gridX = 2
        if game.winner then
            writePad(9, "   * " .. game.winner .. " WINS! *", colors.black, colors.yellow)
            writePad(11, "  [N] Play Again", colors.black, colors.lime)
            writePad(13, "  [Q] Back to CaveOS", colors.white, colors.gray)
        else
            for slot = 0, PER_PAGE - 1 do
                local idx = startIdx + slot
                local card = hand[idx]
                if not card then break end
                local r = math.floor(slot / PER_ROW)
                local col = slot % PER_ROW
                local cx = gridX + col * 3
                local cy = 7 + r * 3
                local sel = (idx == cursor)
                local okPlay = myTurn and canPlay(card, top, game.activeColor)
                drawMiniCard(cx, cy, card, sel, okPlay)
            end
        end

        -- Selected card preview bar (row 13)
        if not game.winner and hand[cursor] then
            local sc = hand[cursor]
            local playable = myTurn and canPlay(sc, top, game.activeColor)
            local pTag = playable and " [PLAY]" or (myTurn and " [X]" or " [WAIT]")
            writePad(13, " > " .. cardLabel(sc) .. pTag,
                playable and colors.lime or colors.lightGray, colors.black)
        end

        -- Paging / turn info (row 15)
        if totalPages > 1 then
            writePad(15, string.format(" Pg %d/%d", page, totalPages), colors.white, colors.green)
            term.setCursorPos(16, 15)
            term.setBackgroundColor(page > 1 and colors.yellow or colors.gray)
            term.setTextColor(colors.black); term.write("[<]")
            term.setBackgroundColor(colors.green); term.write(" ")
            term.setBackgroundColor(page < totalPages and colors.yellow or colors.gray)
            term.setTextColor(colors.black); term.write("[>]")
        else
            writePad(15, myTurn and " YOUR TURN - Tap card!" or " Bot thinking...",
                myTurn and colors.yellow or colors.white, colors.green)
        end

        -- Action buttons (row 17)
        if not game.winner then
            term.setCursorPos(2, 17)
            term.setBackgroundColor(myTurn and colors.lime or colors.gray)
            term.setTextColor(colors.black); term.write(" DRAW ")
            term.setBackgroundColor(colors.green); term.write(" ")
            term.setBackgroundColor(game.unoArmed and colors.red or colors.yellow)
            term.setTextColor(game.unoArmed and colors.white or colors.black); term.write(" UNO! ")
            term.setBackgroundColor(colors.green); term.write(" ")
            term.setBackgroundColor(colors.cyan)
            term.setTextColor(colors.black); term.write(" NEW  ")
        end

        writePad(h, " Ent=Play [D]Drw [U]Uno", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        -- Schedule bot turn
        if not game.winner and game.turn ~= 1 and not botTimer then
            botTimer = os.startTimer(0.75)
        end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == botTimer then
            botTimer = nil
            if not game.winner and game.turn ~= 1 then
                local bIdx = game.turn
                local bHand = game.players[bIdx].hand
                local pick = chooseBotCard(bHand, top, game.activeColor)
                if pick then
                    local chosenCol = (bHand[pick].c == "W") and bestBotColor(bHand) or nil
                    applyPlayedCard(game, bIdx, pick, chosenCol)
                else
                    drawCards(game, bIdx, 1)
                    game.status = game.players[bIdx].name .. " drew 1 card."
                    game.turn = nextSeat(game, 1)
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then
                return
            elseif ch == "n" then
                game = newGame(botCount, settings and settings.username or "You")
                cursor = 1; page = 1; botTimer = nil
            elseif ch == "u" and not game.winner then
                game.unoArmed = not game.unoArmed
                game.status = game.unoArmed and "UNO! armed for next play!" or "UNO! disarmed."
            elseif ch == "d" and myTurn then
                drawCards(game, 1, 1)
                game.status = "You drew 1 card."
                game.turn = nextSeat(game, 1)
            elseif ch >= "1" and ch <= "8" and not game.winner then
                local target = startIdx + (tonumber(ch) - 1)
                if hand[target] then cursor = target end
            end
        elseif ev == "key" then
            if a == keys.escape then
                return
            elseif a == keys.left and not game.winner then
                cursor = cursor > 1 and cursor - 1 or math.max(1, #hand)
            elseif a == keys.right and not game.winner then
                cursor = cursor < #hand and cursor + 1 or 1
            elseif a == keys.up and not game.winner then
                cursor = math.max(1, cursor - PER_ROW)
            elseif a == keys.down and not game.winner then
                cursor = math.min(math.max(1, #hand), cursor + PER_ROW)
            elseif a == keys.enter or a == keys.space then
                if game.winner then
                    game = newGame(botCount, settings and settings.username or "You")
                    cursor = 1; page = 1; botTimer = nil
                elseif myTurn and hand[cursor] then
                    if canPlay(hand[cursor], top, game.activeColor) then
                        local wCol = (hand[cursor].c == "W") and pickWildColor(theme) or nil
                        applyPlayedCard(game, 1, cursor, wCol)
                        syncCursor()
                    else
                        game.status = "Can't play " .. cardLabel(hand[cursor]) .. "!"
                    end
                end
            end
        elseif ev == "mouse_click" then
            local nAct = Notify.handleClick(b, c, w)
            if nAct then
                -- Banner handled
            elseif game.winner then
                if c == 11 then
                    game = newGame(botCount, settings and settings.username or "You")
                    cursor = 1; page = 1; botTimer = nil
                elseif c == 13 or c == h then
                    return
                end
            elseif c == 15 and totalPages > 1 then
                if b >= 16 and b <= 18 and page > 1 then
                    page = page - 1; cursor = (page - 1) * PER_PAGE + 1
                elseif b >= 20 and b <= 22 and page < totalPages then
                    page = page + 1; cursor = (page - 1) * PER_PAGE + 1
                end
            elseif c == 17 then
                if b >= 2 and b <= 7 and myTurn then
                    drawCards(game, 1, 1)
                    game.status = "You drew 1 card."
                    game.turn = nextSeat(game, 1)
                elseif b >= 9 and b <= 14 then
                    game.unoArmed = not game.unoArmed
                    game.status = game.unoArmed and "UNO! armed!" or "UNO! disarmed."
                elseif b >= 16 and b <= 21 then
                    game = newGame(botCount, settings and settings.username or "You")
                    cursor = 1; page = 1; botTimer = nil
                end
            elseif c >= 7 and c <= 12 and b >= gridX and b < gridX + PER_ROW * 3 then
                local r = (c >= 10) and 1 or 0
                local col = math.floor((b - gridX) / 3)
                local idx = startIdx + r * PER_ROW + col
                if hand[idx] then
                    if idx == cursor and myTurn then
                        if canPlay(hand[idx], top, game.activeColor) then
                            local wCol = (hand[idx].c == "W") and pickWildColor(theme) or nil
                            applyPlayedCard(game, 1, idx, wCol)
                            syncCursor()
                        else
                            game.status = "Can't play " .. cardLabel(hand[idx]) .. "!"
                        end
                    else
                        cursor = idx
                    end
                end
            elseif c == h and b >= w - 7 then
                return
            end
        end
    end
end

return UnoApp
