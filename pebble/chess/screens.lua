-- pebble/chess/screens.lua
-- Online-only Pebble Chess UI for PebbleOS (26x20 Pocket Computers) and Advanced Monitors.
-- Every multiplayer match runs through a Pebble Home Server over Ender Modems.
-- Zero AI. Zero avatars. Zero local pass-and-play.

local config = require("pebble.shared.config")
local Chess = require("pebble.core.chess")
local Notation = require("pebble.core.notation")
local BoardUI = require("pebble.chess.board_ui")
local ClientNet = require("pebble.chess.client_net")
local Settings = require("pebble.os.settings")
local Themes = require("pebble.os.themes")

local Screens = {}

local function writePad(target, y, text, fg, bg)
    local w = target.getSize()
    target.setCursorPos(1, y)
    target.setTextColor(fg)
    target.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    target.write(s)
end

local function showNotice(target, theme, title, line1, line2, footer)
    local _, h = target.getSize()
    target.setBackgroundColor(theme.interface.background)
    target.clear()
    writePad(target, 1, " " .. title, theme.interface.text, theme.interface.panel)
    writePad(target, 4, " " .. (line1 or ""), theme.interface.text, theme.interface.background)
    writePad(target, 6, " " .. (line2 or ""), theme.interface.muted, theme.interface.background)
    writePad(target, h, " " .. (footer or "[R] Retry  [Q] Back"), theme.interface.text, theme.interface.panel)
end

local function choosePromotion(target, theme)
    local opts = {
        { code = "Q", label = "Queen  (Q)" },
        { code = "R", label = "Rook   (R)" },
        { code = "B", label = "Bishop (B)" },
        { code = "N", label = "Knight (N)" },
    }
    local idx = 1
    while true do
        local _, h = target.getSize()
        target.setBackgroundColor(theme.interface.background)
        target.clear()
        writePad(target, 1, " Promote Pawn", theme.interface.text, theme.interface.panel)
        for i = 1, #opts do
            writePad(target, 3 + i, (i == idx and " > " or "   ") .. opts[i].label,
                i == idx and theme.interface.accent or theme.interface.text,
                i == idx and theme.interface.panel or theme.interface.background)
        end
        writePad(target, h, " Enter=OK  Esc=Cancel", theme.interface.muted, theme.interface.panel)

        local ev, a, _, c = os.pullEvent()
        if ev == "key" then
            if a == keys.up or a == keys.w then idx = idx > 1 and idx - 1 or 4
            elseif a == keys.down or a == keys.s then idx = idx < 4 and idx + 1 or 1
            elseif a == keys.enter then return opts[idx].code
            elseif a == keys.escape then return nil end
        elseif ev == "mouse_click" or ev == "monitor_touch" then
            local row = c - 3
            if row >= 1 and row <= 4 then return opts[row].code end
            if c == h then return nil end
        end
    end
end

local function confirmDialog(target, theme, title, message)
    local _, h = target.getSize()
    target.setBackgroundColor(theme.interface.background)
    target.clear()
    writePad(target, 1, " " .. title, theme.interface.text, theme.interface.panel)
    writePad(target, 4, " " .. message, theme.interface.text, theme.interface.background)
    writePad(target, 7, "  [Y] Confirm   [N] Cancel", theme.interface.accent, theme.interface.background)
    writePad(target, h, " Press Y or N", theme.interface.muted, theme.interface.panel)
    while true do
        local ev, a = os.pullEvent("key")
        if a == keys.y or a == keys.enter then return true end
        if a == keys.n or a == keys.escape or a == keys.q then return false end
    end
end

local function showHistory(target, matchSnap, theme)
    local pairs = Notation.formatPairs(matchSnap.moveHistory or {})
    local scroll = math.max(0, #pairs - 14)
    while true do
        local _, h = target.getSize()
        local vis = h - 2
        target.setBackgroundColor(theme.interface.background)
        target.clear()
        writePad(target, 1, " Move History (" .. #(matchSnap.moveHistory or {}) .. ")", theme.interface.text, theme.interface.panel)
        if #pairs == 0 then
            writePad(target, 3, " No moves yet.", theme.interface.muted, theme.interface.background)
        else
            for i = 1, vis do
                local line = pairs[scroll + i]
                if not line then break end
                writePad(target, 1 + i, " " .. line, theme.interface.text, theme.interface.background)
            end
        end
        writePad(target, h, " Up/Down  [Q/Esc] Back", theme.interface.text, theme.interface.panel)
        local ev, a = os.pullEvent()
        if ev == "key" then
            if a == keys.up or a == keys.w then scroll = math.max(0, scroll - 1)
            elseif a == keys.down or a == keys.s then scroll = math.min(math.max(0, #pairs - vis), scroll + 1)
            elseif a == keys.q or a == keys.escape or a == keys.enter then return end
        elseif ev == "mouse_click" or ev == "monitor_touch" then
            return
        end
    end
end

local function showProfile(target, net, theme)
    local p = net.profile or { username = net.username or "?", wins = 0, losses = 0, draws = 0, gamesPlayed = 0 }
    local _, h = target.getSize()
    target.setBackgroundColor(theme.interface.background)
    target.clear()
    writePad(target, 1, " Player Profile", theme.interface.text, theme.interface.panel)
    writePad(target, 3, " Name:   " .. tostring(p.username), theme.interface.accent, theme.interface.background)
    writePad(target, 5, " Games:  " .. tostring(p.gamesPlayed or 0), theme.interface.text, theme.interface.background)
    writePad(target, 6, " Wins:   " .. tostring(p.wins or 0), theme.interface.text, theme.interface.background)
    writePad(target, 7, " Losses: " .. tostring(p.losses or 0), theme.interface.text, theme.interface.background)
    writePad(target, 8, " Draws:  " .. tostring(p.draws or 0), theme.interface.text, theme.interface.background)
    writePad(target, h, " Press any key...", theme.interface.muted, theme.interface.panel)
    os.pullEvent("key")
end

local function showResultScreen(target, matchSnap, net, theme)
    local headline = "GAME OVER"
    if matchSnap.winner == "white" then
        headline = (matchSnap.white and matchSnap.white.username or "White") .. " WINS"
    elseif matchSnap.winner == "black" then
        headline = (matchSnap.black and matchSnap.black.username or "Black") .. " WINS"
    else
        headline = "DRAW"
    end
    local reason = tostring(matchSnap.reason or "finished"):upper()
    while true do
        local _, h = target.getSize()
        target.setBackgroundColor(theme.interface.background)
        target.clear()
        writePad(target, 1, " Match Result", theme.interface.text, theme.interface.panel)
        writePad(target, 4, " " .. headline, theme.interface.accent, theme.interface.background)
        writePad(target, 6, " BY " .. reason, theme.interface.muted, theme.interface.background)
        writePad(target, 9, " [M] Rematch", theme.interface.text, theme.interface.background)
        writePad(target, 11, " [Q] Back to Lobby", theme.interface.text, theme.interface.background)
        writePad(target, h, " " .. tostring(net.statusMessage or ""), theme.interface.muted, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "rednet_message" then
            local kind = ClientNet.handleIncoming(net, a, b)
            if kind == "match_start" then return "rematch" end
        elseif ev == "key" then
            if a == keys.m then
                ClientNet.send(net, "rematch_request", {}, { matchID = matchSnap.id })
                net.statusMessage = "Rematch requested..."
            elseif a == keys.q or a == keys.escape or a == keys.enter then
                return "lobby"
            end
        elseif ev == "mouse_click" or ev == "monitor_touch" then
            if c == 9 then
                ClientNet.send(net, "rematch_request", {}, { matchID = matchSnap.id })
                net.statusMessage = "Rematch requested..."
            elseif c == 11 or c == h then
                return "lobby"
            end
        end
    end
end

local function isTerminalStatus(st)
    return st == "checkmate" or st == "stalemate" or st == "draw" or st == "resigned" or st == "abandoned"
end

-- Runs the live interactive match screen (player OR read-only spectator).
local function runMatchScreen(target, net, settings, theme, spectating)
    local matchSnap = net.lastMatch
    if not matchSnap then return end

    local myColor = nil
    if not spectating then
        if matchSnap.white and matchSnap.white.username == net.username then
            myColor = "white"
        elseif matchSnap.black and matchSnap.black.username == net.username then
            myColor = "black"
        else
            spectating = true
        end
    end

    local orientation = myColor or settings.boardOrientation or "white"
    local selectedSq = nil
    local legalMap = {}
    local cursorSq = "e2"
    local statusOverride = nil
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    local function computeLegalFor(sq)
        legalMap = {}
        if spectating or not sq or not matchSnap.fen then return end
        local pos = Chess.loadFEN(matchSnap.fen)
        if not pos or pos.sideToMove ~= myColor then return end
        local moves = Chess.getLegalMoves(pos, sq)
        for i = 1, #moves do
            legalMap[moves[i].to] = { capture = moves[i].capture, promotion = moves[i].promotion ~= nil }
        end
    end

    local function handleSquareTap(sq)
        cursorSq = sq
        if spectating or not sq then return end
        if isTerminalStatus(matchSnap.status) then return end

        local pos = Chess.loadFEN(matchSnap.fen)
        if not pos then return end
        local piece = Chess.getPiece(pos.board, sq)

        if selectedSq and legalMap[sq] then
            local promo = nil
            if legalMap[sq].promotion then
                promo = choosePromotion(target, theme)
                if not promo then
                    statusOverride = "Promotion cancelled"
                    return
                end
            end
            ClientNet.send(net, "move_request", { from = selectedSq, to = sq, promotion = promo }, {
                matchID = matchSnap.id,
            })
            selectedSq = nil
            legalMap = {}
            statusOverride = "Sending move..."
            return
        end

        if piece and piece.color == myColor and pos.sideToMove == myColor then
            selectedSq = sq
            computeLegalFor(sq)
            statusOverride = "Selected " .. sq
        else
            selectedSq = nil
            legalMap = {}
            if piece and piece.color == myColor then
                statusOverride = "Wait for your turn"
            end
        end
    end

    local function moveCursor(df, dr)
        local f = string.byte(cursorSq:sub(1, 1)) - 96 + df
        local r = tonumber(cursorSq:sub(2, 2)) + dr
        f = math.max(1, math.min(8, f))
        r = math.max(1, math.min(8, r))
        cursorSq = string.char(96 + f) .. tostring(r)
    end

    while true do
        local stLine = statusOverride or (
            matchSnap.drawOffer and not spectating and matchSnap.drawOffer.fromColor ~= myColor
                and "DRAW OFFER: [Y]es [N]o" or nil
        )
        local layout = BoardUI.draw(target, matchSnap, theme, {
            orientation = orientation,
            pieceStyle = settings.pieceStyle,
            showCoordinates = settings.showCoordinates,
            showHistory = settings.showMoveHistory,
            selectedSquare = selectedSq,
            legalMap = legalMap,
            cursorSquare = cursorSq,
            spectating = spectating,
            statusLine = stLine,
        })

        if isTerminalStatus(matchSnap.status) then
            if spectating then
                os.sleep(1.5)
                return
            end
            local nextAction = showResultScreen(target, matchSnap, net, theme)
            if nextAction == "rematch" then
                matchSnap = net.lastMatch
                myColor = (matchSnap.white and matchSnap.white.username == net.username) and "white" or "black"
                orientation = myColor
                selectedSq = nil
                legalMap = {}
                statusOverride = "Rematch!"
            else
                return
            end
        end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)

        elseif ev == "rednet_message" then
            local kind = ClientNet.handleIncoming(net, a, b)
            if kind == "position_update" or kind == "spectator_update" or kind == "match_start" then
                matchSnap = net.lastMatch
                selectedSq = nil
                legalMap = {}
                statusOverride = nil
            elseif kind == "move_result" or kind == "action_result" or kind == "error" then
                statusOverride = net.statusMessage
            end

        elseif ev == "mouse_click" or ev == "monitor_touch" then
            local x, y = b, c
            if y == layout.screenH then
                -- Action bar hit areas
                if x >= layout.screenW - 5 then
                    if spectating then
                        ClientNet.send(net, "spectate_request", { leave = true }, { matchID = matchSnap.id })
                        return
                    elseif confirmDialog(target, theme, "Leave Match", "Leave match view?") then
                        return
                    end
                elseif x <= 7 then
                    showHistory(target, matchSnap, theme)
                end
            else
                local sq = BoardUI.squareFromPoint(layout, x, y)
                if sq then handleSquareTap(sq) end
            end

        elseif ev == "key" then
            if a == keys.w or a == keys.up then moveCursor(0, orientation == "white" and 1 or -1)
            elseif a == keys.s or a == keys.down then moveCursor(0, orientation == "white" and -1 or 1)
            elseif a == keys.a or a == keys.left then moveCursor(orientation == "white" and -1 or 1, 0)
            elseif a == keys.d then
                if selectedSq then
                    moveCursor(orientation == "white" and 1 or -1, 0)
                elseif not spectating then
                    if confirmDialog(target, theme, "Offer Draw", "Send draw offer?") then
                        ClientNet.send(net, "draw_offer", {}, { matchID = matchSnap.id })
                        statusOverride = "Draw offer sent"
                    end
                else
                    moveCursor(orientation == "white" and 1 or -1, 0)
                end
            elseif a == keys.right then moveCursor(orientation == "white" and 1 or -1, 0)
            elseif a == keys.enter then handleSquareTap(cursorSq)
            elseif a == keys.escape then selectedSq = nil; legalMap = {}; statusOverride = nil
            elseif a == keys.h then showHistory(target, matchSnap, theme)
            elseif a == keys.o then orientation = orientation == "white" and "black" or "white"
            elseif a == keys.u then
                settings.pieceStyle = settings.pieceStyle == "letters" and "unicode" or "letters"
                Settings.save(settings)
            elseif a == keys.y and matchSnap.drawOffer and not spectating and matchSnap.drawOffer.fromColor ~= myColor then
                ClientNet.send(net, "draw_response", { accepted = true }, { matchID = matchSnap.id })
            elseif a == keys.n and matchSnap.drawOffer and not spectating and matchSnap.drawOffer.fromColor ~= myColor then
                ClientNet.send(net, "draw_response", { accepted = false }, { matchID = matchSnap.id })
            elseif a == keys.r and not spectating then
                if confirmDialog(target, theme, "Resign", "Forfeit this match?") then
                    ClientNet.send(net, "resign_request", {}, { matchID = matchSnap.id })
                end
            elseif a == keys.q then
                if spectating then
                    ClientNet.send(net, "spectate_request", { leave = true }, { matchID = matchSnap.id })
                    return
                elseif confirmDialog(target, theme, "Leave Match", "Disconnect from view?") then
                    return
                end
            end
        elseif ev == "terminate" then
            return
        end
    end
end

-- Interactive lobby screen (challenge players, accept/decline incoming, spectate active games).
local function runLobbyScreen(target, net, settings, theme)
    local cursor = 1
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    while true do
        local snap = net.lastSnapshot or { name = net.lobbyID or "Lobby", players = {}, matches = {}, worker = "hub" }
        local rows = {}
        for i = 1, #(snap.players or {}) do
            local p = snap.players[i]
            rows[#rows + 1] = { kind = "player", data = p }
        end
        for i = 1, #(snap.matches or {}) do
            local m = snap.matches[i]
            if not m.gameID or m.gameID == "chess" then
                rows[#rows + 1] = { kind = "match", data = m }
            end
        end
        if cursor > #rows then cursor = math.max(1, #rows) end

        local _, h = target.getSize()
        target.setBackgroundColor(theme.interface.background)
        target.clear()
        writePad(target, 1, " " .. tostring(snap.name) .. "  [" .. tostring(snap.worker or "hub") .. "]", theme.interface.text, theme.interface.panel)
        writePad(target, 2, " You: " .. tostring(net.username) .. "  Online: " .. tostring(#(snap.players or {})), theme.interface.accent, theme.interface.background)

        local y = 4
        local maxY = net.pendingChallenge and (h - 4) or (h - 2)
        for i = 1, #rows do
            if y > maxY then break end
            local r = rows[i]
            local isSel = (i == cursor)
            local label
            if r.kind == "player" then
                local p = r.data
                local tag = (p.username == net.username) and "YOU" or tostring(p.status):sub(1, 5)
                label = string.format("%s %-15s %s", isSel and ">" or " ", p.username:sub(1, 15), tag)
            else
                local m = r.data
                label = string.format("%s [SP] %s vs %s", isSel and ">" or " ", tostring(m.white):sub(1, 7), tostring(m.black):sub(1, 7))
            end
            writePad(target, y, label, isSel and theme.interface.text or theme.interface.muted, isSel and theme.interface.panel or theme.interface.background)
            y = y + 1
        end

        if net.pendingChallenge then
            local chGame = tostring(net.pendingChallenge.gameID or "chess")
            if chGame == "chess" then
                writePad(target, h - 3, " " .. tostring(net.pendingChallenge.challenger) .. " (Chess)", theme.interface.warning, theme.interface.background)
                writePad(target, h - 2, " [Y] Accept   [N] Decline", theme.interface.accent, theme.interface.panel)
            else
                writePad(target, h - 3, " " .. tostring(net.pendingChallenge.challenger) .. " (" .. chGame .. ")", theme.interface.warning, theme.interface.background)
                writePad(target, h - 2, " Use " .. chGame .. " app  [N]Dec", theme.interface.accent, theme.interface.panel)
            end
        elseif net.statusMessage ~= "" then
            writePad(target, h - 1, " " .. net.statusMessage, theme.interface.muted, theme.interface.background)
        end

        writePad(target, h, " Ent=Act [P]Prof [Q]Leave", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            local kind = ClientNet.handleIncoming(net, a, b)
            if kind == "match_start" then
                if net.lastMatch and (not net.lastMatch.gameID or net.lastMatch.gameID == "chess") then
                    runMatchScreen(target, net, settings, theme, false)
                    ClientNet.send(net, "lobby_join_request", { lobbyID = net.lobbyID })
                else
                    net.statusMessage = "Open " .. tostring(net.lastMatch and net.lastMatch.gameID or "game") .. " app"
                end
            end
        elseif ev == "key" then
            if a == keys.up or a == keys.w then
                cursor = cursor > 1 and cursor - 1 or math.max(1, #rows)
            elseif a == keys.down or a == keys.s then
                cursor = cursor < #rows and cursor + 1 or 1
            elseif a == keys.y and net.pendingChallenge then
                local chGame = tostring(net.pendingChallenge.gameID or "chess")
                if chGame == "chess" then
                    ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = true })
                else
                    net.statusMessage = "Open " .. chGame .. " app to accept"
                end
            elseif a == keys.n and net.pendingChallenge then
                ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = false })
                net.pendingChallenge = nil
            elseif a == keys.p then
                ClientNet.send(net, "profile_request", {})
                showProfile(target, net, theme)
            elseif a == keys.enter and rows[cursor] then
                local r = rows[cursor]
                if r.kind == "player" then
                    if r.data.username == net.username then
                        net.statusMessage = "Cannot challenge yourself"
                    elseif r.data.status == "AVAILABLE" then
                        ClientNet.send(net, "challenge_request", { target = r.data.username, gameID = "chess" })
                        net.statusMessage = "Challenged " .. r.data.username
                    else
                        net.statusMessage = r.data.username .. " is busy"
                    end
                elseif r.kind == "match" then
                    ClientNet.send(net, "spectate_request", { matchID = r.data.id })
                    -- Wait briefly for spectator snapshot
                    local wt = os.startTimer(3)
                    while true do
                        local se, sa, sb = os.pullEvent()
                        if se == "rednet_message" then
                            local k = ClientNet.handleIncoming(net, sa, sb)
                            if k == "spectator_update" then
                                runMatchScreen(target, net, settings, theme, true)
                                break
                            elseif k == "error" then
                                break
                            end
                        elseif se == "timer" and sa == wt then
                            break
                        end
                    end
                end
            elseif a == keys.q or a == keys.escape then
                ClientNet.send(net, "lobby_leave_request", { lobbyID = net.lobbyID })
                net.lobbyID = nil
                net.lastSnapshot = nil
                net.pendingChallenge = nil
                net.statusMessage = "Left lobby"
                return
            end
        elseif ev == "mouse_click" or ev == "monitor_touch" then
            if c == h then
                if b <= 8 and rows[cursor] then
                    -- Tapped "Ent=Act" area on bottom bar
                    local r = rows[cursor]
                    if r.kind == "player" and r.data.username ~= net.username and r.data.status == "AVAILABLE" then
                        ClientNet.send(net, "challenge_request", { target = r.data.username, gameID = "chess" })
                        net.statusMessage = "Challenged " .. r.data.username
                    elseif r.kind == "match" then
                        ClientNet.send(net, "spectate_request", { matchID = r.data.id })
                        local wt = os.startTimer(3)
                        while true do
                            local se, sa, sb = os.pullEvent()
                            if se == "rednet_message" then
                                local k = ClientNet.handleIncoming(net, sa, sb)
                                if k == "spectator_update" then
                                    runMatchScreen(target, net, settings, theme, true)
                                    break
                                elseif k == "error" then
                                    break
                                end
                            elseif se == "timer" and sa == wt then
                                break
                            end
                        end
                    end
                elseif b >= 9 and b <= 16 then
                    ClientNet.send(net, "profile_request", {})
                    showProfile(target, net, theme)
                else
                    ClientNet.send(net, "lobby_leave_request", { lobbyID = net.lobbyID })
                    net.lobbyID = nil
                    net.lastSnapshot = nil
                    net.pendingChallenge = nil
                    net.statusMessage = "Left lobby"
                    return
                end
            elseif net.pendingChallenge and c == h - 2 then
                local chGame = tostring(net.pendingChallenge.gameID or "chess")
                if b >= 14 then
                    ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = false })
                    net.pendingChallenge = nil
                elseif chGame == "chess" then
                    ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = true })
                else
                    net.statusMessage = "Open " .. chGame .. " app to accept"
                end
            elseif c >= 4 and c <= maxY then
                local idx = c - 3
                if rows[idx] then cursor = idx end
            end
        end
    end
end

-- Entry point from PebbleOS (or standalone monitor client).
function Screens.run(settings, theme, displayTarget)
    local target = displayTarget or term
    local net = ClientNet.new()

    -- Verify Ender/wireless modem is attached (strictly online-only).
    local mOk = ClientNet.ensureModem()
    while not mOk do
        showNotice(target, theme, "No Ender Modem", "Attach an Ender Modem", "to play on Pebble Server.", "[R] Retry  [Q] Back")
        local ev, a = os.pullEvent("key")
        if a == keys.q or a == keys.escape then return end
        if a == keys.r then mOk = ClientNet.ensureModem() end
    end

    -- Connect & register session with Home Server Hub.
    while not net.connected do
        showNotice(target, theme, "Pebble Servers", "Searching for Home", "Server over Ender Modem...", "Please wait")
        local ok, err, code = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
        if not ok then
            if code == "bad_password" or code == "auth_required" then
                local SettingsUI = require("pebble.os.settings_ui")
                SettingsUI.promptPassword(settings, theme, "Wrong Password", tostring(err))
            else
                showNotice(target, theme, "Server Offline", tostring(err), "Check that the Home", "[R] Retry  [Q] Back")
                while true do
                    local ev, a = os.pullEvent("key")
                    if a == keys.q or a == keys.escape then return end
                    if a == keys.r then break end
                end
            end
        end
    end

    -- If reconnected straight into an active match, resume immediately!
    if net.lastMatch and not isTerminalStatus(net.lastMatch.status) then
        runMatchScreen(target, net, settings, theme, false)
    end

    local cursor = 1
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    ClientNet.send(net, "lobby_list_request", {})

    while true do
        local lobbies = net.lobbies or {}
        if cursor > #lobbies then cursor = math.max(1, #lobbies) end
        local _, h = target.getSize()

        target.setBackgroundColor(theme.interface.background)
        target.clear()
        writePad(target, 1, " " .. tostring(net.serverName or "Pebble Server"), theme.interface.text, theme.interface.panel)
        writePad(target, 2, " Choose a Lobby (" .. tostring(#lobbies) .. ")", theme.interface.accent, theme.interface.background)

        if #lobbies == 0 then
            writePad(target, 4, " Loading lobbies...", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(#lobbies, h - 5) do
                local l = lobbies[i]
                local isSel = (i == cursor)
                local line = string.format("%s %-9s %dp %dm %s",
                    isSel and ">" or " ",
                    tostring(l.name):sub(1, 9),
                    l.players or 0,
                    l.activeMatches or 0,
                    tostring(l.gameID):sub(1, 5))
                writePad(target, 3 + i, line, isSel and theme.interface.text or theme.interface.muted, isSel and theme.interface.panel or theme.interface.background)
            end
        end

        if net.statusMessage ~= "" then
            writePad(target, h - 2, " " .. net.statusMessage, theme.interface.accent, theme.interface.background)
        end
        writePad(target, h - 1, " [N] New Lobby  [R] Refresh", theme.interface.muted, theme.interface.background)
        writePad(target, h, " Ent=Join [P]Prof [Q]Exit", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            ClientNet.handleIncoming(net, a, b)
        elseif ev == "key" then
            if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or math.max(1, #lobbies)
            elseif a == keys.down or a == keys.s then cursor = cursor < #lobbies and cursor + 1 or 1
            elseif a == keys.r then ClientNet.send(net, "lobby_list_request", {})
            elseif a == keys.n then
                ClientNet.send(net, "lobby_create_request", { gameID = "any" })
            elseif a == keys.p then
                ClientNet.send(net, "profile_request", {})
                showProfile(target, net, theme)
            elseif a == keys.enter and lobbies[cursor] then
                local chosen = lobbies[cursor]
                ClientNet.send(net, "lobby_join_request", { lobbyID = chosen.id })
                local wt = os.startTimer(3)
                while true do
                    local le, la, lb = os.pullEvent()
                    if le == "rednet_message" then
                        local k = ClientNet.handleIncoming(net, la, lb)
                        if k == "lobby_snapshot" then
                            runLobbyScreen(target, net, settings, theme)
                            ClientNet.send(net, "lobby_list_request", {})
                            break
                        elseif k == "error" then
                            break
                        end
                    elseif le == "timer" and la == wt then
                        break
                    end
                end
            elseif a == keys.q or a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_click" or ev == "monitor_touch" then
            if c == h then
                ClientNet.disconnect(net)
                return
            elseif c >= 4 and c <= 3 + #lobbies then
                cursor = c - 3
                local chosen = lobbies[cursor]
                ClientNet.send(net, "lobby_join_request", { lobbyID = chosen.id })
                local wt = os.startTimer(3)
                while true do
                    local le, la, lb = os.pullEvent()
                    if le == "rednet_message" then
                        local k = ClientNet.handleIncoming(net, la, lb)
                        if k == "lobby_snapshot" then
                            runLobbyScreen(target, net, settings, theme)
                            ClientNet.send(net, "lobby_list_request", {})
                            break
                        elseif k == "error" then
                            break
                        end
                    elseif le == "timer" and la == wt then
                        break
                    end
                end
            end
        end
    end
end

return Screens
