-- pebble/games/tictactoe_ui.lua
-- Online-only Tic-Tac-Toe client for 26x20 PebbleOS Pocket Computers.

local config = require("pebble.shared.config")
local ClientNet = require("pebble.chess.client_net")

local TicTacToeUI = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function isOver(st)
    return st == "checkmate" or st == "draw" or st == "resigned" or st == "abandoned"
end

local function playMatch(net, theme, spectating)
    local cell = 5
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    while true do
        local m = net.lastMatch
        if not m or not m.board then return end
        local myColor = (m.white and m.white.username == net.username) and "white"
            or ((m.black and m.black.username == net.username) and "black" or nil)
        if not myColor then spectating = true end

        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Tic-Tac-Toe", theme.interface.text, theme.interface.panel)

        -- 3x3 board centered cleanly in 26x20 (each cell 5x3)
        for r = 0, 2 do
            for c = 0, 2 do
                local idx = r * 3 + c + 1
                local val = m.board[idx]
                local x = 6 + c * 6
                local y = 4 + r * 4
                local bg = (idx == cell) and theme.interface.panel or colors.gray
                local fg = val == 1 and colors.lime or (val == 2 and colors.orange or theme.interface.muted)
                local glyph = val == 1 and "X" or (val == 2 and "O" or " ")
                for ty = 0, 2 do
                    term.setCursorPos(x, y + ty)
                    term.setBackgroundColor(bg)
                    term.setTextColor(fg)
                    term.write(ty == 1 and ("  " .. glyph .. "  ") or "     ")
                end
            end
        end

        local statusLine
        if isOver(m.status) then
            statusLine = m.winner and ((m.winner == "white" and m.white.username or m.black.username) .. " WINS! [M]Rem") or "DRAW! [M]Rem"
        elseif spectating then
            statusLine = "SPECTATING"
        elseif m.sideToMove == myColor then
            statusLine = "YOUR TURN (" .. (myColor == "white" and "X" or "O") .. ")"
        else
            statusLine = "OPPONENT TURN"
        end
        writePad(h - 1, " " .. statusLine, theme.interface.accent, theme.interface.background)
        writePad(h, spectating and " [Q] Leave" or " Tap/Ent Place  [Q] Leave", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            ClientNet.handleIncoming(net, a, b)
        elseif ev == "key" then
            if a == keys.left or a == keys.a then cell = ((cell - 1) % 3 == 0) and (cell + 2) or (cell - 1)
            elseif a == keys.right or a == keys.d then cell = (cell % 3 == 0) and (cell - 2) or (cell + 1)
            elseif a == keys.up or a == keys.w then cell = cell > 3 and cell - 3 or cell + 6
            elseif a == keys.down or a == keys.s then cell = cell <= 6 and cell + 3 or cell - 6
            elseif a == keys.enter and not spectating and not isOver(m.status) then
                ClientNet.send(net, "move_request", { cell = cell }, { matchID = m.id })
            elseif a == keys.m and isOver(m.status) and not spectating then
                ClientNet.send(net, "rematch_request", {}, { matchID = m.id })
            elseif a == keys.q or a == keys.escape then
                if spectating then ClientNet.send(net, "spectate_request", { leave = true }, { matchID = m.id }) end
                return
            end
        elseif ev == "mouse_click" then
            if c == h then
                if spectating then ClientNet.send(net, "spectate_request", { leave = true }, { matchID = m.id }) end
                return
            elseif not spectating and not isOver(m.status) then
                local colIdx = math.floor((b - 6) / 6)
                local rowIdx = math.floor((c - 4) / 4)
                if colIdx >= 0 and colIdx <= 2 and rowIdx >= 0 and rowIdx <= 2 then
                    cell = rowIdx * 3 + colIdx + 1
                    ClientNet.send(net, "move_request", { cell = cell }, { matchID = m.id })
                end
            end
        end
    end
end

function TicTacToeUI.run(settings, theme)
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end
    writePad(1, " Tic-Tac-Toe", theme.interface.text, theme.interface.panel)
    writePad(3, " Connecting...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end

    local targetLobby = nil
    for _, l in ipairs(net.lobbies or {}) do
        if l.gameID == "tictactoe" then targetLobby = l.id break end
    end
    if not targetLobby then
        ClientNet.send(net, "lobby_create_request", { gameID = "tictactoe", name = "TicTacToe" })
        local wt = os.startTimer(3)
        while true do
            local ev, a, b = os.pullEvent()
            if ev == "rednet_message" and ClientNet.handleIncoming(net, a, b) == "lobby_list" then
                for _, l in ipairs(net.lobbies or {}) do
                    if l.gameID == "tictactoe" then targetLobby = l.id break end
                end
                break
            elseif ev == "timer" and a == wt then break end
        end
    end
    if not targetLobby then ClientNet.disconnect(net); return end

    ClientNet.send(net, "lobby_join_request", { lobbyID = targetLobby })
    local cursor = 1
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    while true do
        local snap = net.lastSnapshot or { players = {}, matches = {} }
        local rows = {}
        for _, p in ipairs(snap.players or {}) do rows[#rows + 1] = { kind = "player", data = p } end
        for _, m in ipairs(snap.matches or {}) do rows[#rows + 1] = { kind = "match", data = m } end
        if cursor > #rows then cursor = math.max(1, #rows) end

        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Tic-Tac-Toe Lobby", theme.interface.text, theme.interface.panel)
        writePad(2, " Online: " .. #(snap.players or {}), theme.interface.accent, theme.interface.background)
        for i = 1, math.min(#rows, h - 6) do
            local r = rows[i]
            local sel = (i == cursor)
            local lbl = (r.kind == "player")
                and string.format("%s %-14s %s", sel and ">" or " ", r.data.username:sub(1, 14), r.data.username == net.username and "YOU" or tostring(r.data.status):sub(1, 5))
                or string.format("%s [SP] %sv%s", sel and ">" or " ", tostring(r.data.white):sub(1, 6), tostring(r.data.black):sub(1, 6))
            writePad(3 + i, lbl, sel and theme.interface.text or theme.interface.muted, sel and theme.interface.panel or theme.interface.background)
        end
        if net.pendingChallenge then
            writePad(h - 3, " " .. net.pendingChallenge.challenger .. " wants to play", theme.interface.warning, theme.interface.background)
            writePad(h - 2, " [Y] Accept   [N] Decline", theme.interface.accent, theme.interface.panel)
        end
        writePad(h, " Ent=Play   [Q] Leave", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if ClientNet.handleIncoming(net, a, b) == "match_start" then
                playMatch(net, theme, false)
                ClientNet.send(net, "lobby_join_request", { lobbyID = targetLobby })
            end
        elseif ev == "key" then
            if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or math.max(1, #rows)
            elseif a == keys.down or a == keys.s then cursor = cursor < #rows and cursor + 1 or 1
            elseif a == keys.y and net.pendingChallenge then
                ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = true })
            elseif a == keys.n and net.pendingChallenge then
                ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = false })
                net.pendingChallenge = nil
            elseif a == keys.enter and rows[cursor] then
                local r = rows[cursor]
                if r.kind == "player" and r.data.username ~= net.username then
                    ClientNet.send(net, "challenge_request", { target = r.data.username })
                elseif r.kind == "match" then
                    ClientNet.send(net, "spectate_request", { matchID = r.data.id })
                    local wt = os.startTimer(3)
                    while true do
                        local se, sa, sb = os.pullEvent()
                        if se == "rednet_message" and ClientNet.handleIncoming(net, sa, sb) == "spectator_update" then
                            playMatch(net, theme, true); break
                        elseif se == "timer" and sa == wt then break end
                    end
                end
            elseif a == keys.q or a == keys.escape then
                ClientNet.send(net, "lobby_leave_request", { lobbyID = targetLobby })
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_click" and c == h then
            ClientNet.send(net, "lobby_leave_request", { lobbyID = targetLobby })
            ClientNet.disconnect(net)
            return
        end
    end
end

return TicTacToeUI
