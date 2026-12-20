-- pebble/games/connect4_ui.lua
-- Online-only Connect 4 client for 26x20 PebbleOS Pocket Computers.
-- Connects exclusively through the Pebble Home Server Hub.

local config = require("pebble.shared.config")
local ClientNet = require("pebble.chess.client_net")

local Connect4UI = {}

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
    local col = 4
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    while true do
        local m = net.lastMatch
        if not m or not m.board then return end
        local myColor = (m.white and m.white.username == net.username) and "white"
            or ((m.black and m.black.username == net.username) and "black" or nil)
        if not myColor then spectating = true end

        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Connect 4  " .. tostring(m.white.username):sub(1, 6) .. "v" .. tostring(m.black.username):sub(1, 6),
            theme.interface.text, theme.interface.panel)

        -- Column selector arrow
        term.setCursorPos(3, 3)
        term.setBackgroundColor(theme.interface.background)
        for c = 1, 7 do
            term.setTextColor(c == col and theme.interface.accent or theme.interface.muted)
            term.write(c == col and " v " or " " .. tostring(c) .. " ")
        end

        -- 7x6 board (3 chars wide x 2 rows tall per cell)
        for r = 1, 6 do
            local y = 4 + (r - 1) * 2
            for ty = 0, 1 do
                term.setCursorPos(3, y + ty)
                for c = 1, 7 do
                    local cell = m.board[r][c]
                    local bg = colors.blue
                    local fg = colors.white
                    local ch = "."
                    if cell == 1 then bg = colors.red; ch = "R"
                    elseif cell == 2 then bg = colors.yellow; fg = colors.black; ch = "Y" end
                    term.setBackgroundColor(bg)
                    term.setTextColor(fg)
                    term.write(ty == 0 and (" " .. ch .. " ") or "   ")
                end
            end
        end

        local statusLine
        if isOver(m.status) then
            statusLine = m.winner and ((m.winner == "white" and m.white.username or m.black.username) .. " WINS! [M]Rematch") or "DRAW! [M]Rematch"
        elseif spectating then
            statusLine = "SPECTATING  " .. (m.sideToMove == "white" and "RED" or "YELLOW")
        elseif m.sideToMove == myColor then
            statusLine = "YOUR TURN (" .. (myColor == "white" and "RED" or "YEL") .. ")"
        else
            statusLine = "OPPONENT'S TURN"
        end
        writePad(h - 1, " " .. statusLine, theme.interface.accent, theme.interface.background)
        writePad(h, spectating and " [Q] Leave" or " <>/Tap Drop [R]Res [Q]Lv", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            ClientNet.handleIncoming(net, a, b)
        elseif ev == "key" then
            if a == keys.left or a == keys.a then col = col > 1 and col - 1 or 7
            elseif a == keys.right or a == keys.d then col = col < 7 and col + 1 or 1
            elseif (a == keys.enter or a == keys.space) and not spectating and not isOver(m.status) then
                ClientNet.send(net, "move_request", { col = col }, { matchID = m.id })
            elseif a == keys.m and isOver(m.status) and not spectating then
                ClientNet.send(net, "rematch_request", {}, { matchID = m.id })
            elseif a == keys.r and not spectating and not isOver(m.status) then
                ClientNet.send(net, "resign_request", {}, { matchID = m.id })
            elseif a == keys.q or a == keys.escape then
                if spectating then ClientNet.send(net, "spectate_request", { leave = true }, { matchID = m.id }) end
                return
            end
        elseif ev == "mouse_click" then
            if c == h then
                if spectating then ClientNet.send(net, "spectate_request", { leave = true }, { matchID = m.id }) end
                return
            elseif c >= 3 and c <= 15 and b >= 3 and b <= 23 and not spectating and not isOver(m.status) then
                local tappedCol = math.floor((b - 3) / 3) + 1
                if tappedCol >= 1 and tappedCol <= 7 then
                    col = tappedCol
                    ClientNet.send(net, "move_request", { col = col }, { matchID = m.id })
                end
            end
        end
    end
end

function Connect4UI.run(settings, theme)
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(4, " Attach an Ender Modem", theme.interface.text, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end
    writePad(1, " Connect 4", theme.interface.text, theme.interface.panel)
    writePad(3, " Connecting to server...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end

    -- Let player pick any universal lobby (Lobby 1, 2, 3, ... or create a new one with [N]).
    local function pickLobby()
        local cursor = 1
        local hb = os.startTimer(config.network.heartbeatInterval)
        ClientNet.send(net, "lobby_list_request", {})
        while true do
            local lobbies = net.lobbies or {}
            if cursor > #lobbies then cursor = math.max(1, #lobbies) end
            local _, h = term.getSize()
            term.setBackgroundColor(theme.interface.background); term.clear()
            writePad(1, " Connect 4 - Lobbies", theme.interface.text, theme.interface.panel)
            writePad(2, " Choose a Lobby (" .. #lobbies .. ")", theme.interface.accent, theme.interface.background)
            if #lobbies == 0 then
                writePad(4, " [N] Create Lobby", theme.interface.muted, theme.interface.background)
            else
                for i = 1, math.min(#lobbies, h - 5) do
                    local l = lobbies[i]
                    local sel = (i == cursor)
                    local line = string.format("%s %-10s %dp %dm", sel and ">" or " ", tostring(l.name):sub(1, 10), l.players or 0, l.activeMatches or 0)
                    writePad(3 + i, line, sel and theme.interface.text or theme.interface.muted, sel and theme.interface.panel or theme.interface.background)
                end
            end
            writePad(h - 1, " [N] New Lobby  [R] Refresh", theme.interface.muted, theme.interface.background)
            writePad(h, " Ent=Join   [Q] Back", theme.interface.text, theme.interface.panel)
            local ev, a, b, c = os.pullEvent()
            if ev == "timer" and a == hb then
                ClientNet.send(net, "heartbeat", {})
                hb = os.startTimer(config.network.heartbeatInterval)
            elseif ev == "rednet_message" then
                ClientNet.handleIncoming(net, a, b)
            elseif ev == "key" then
                if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or math.max(1, #lobbies)
                elseif a == keys.down or a == keys.s then cursor = cursor < #lobbies and cursor + 1 or 1
                elseif a == keys.r then ClientNet.send(net, "lobby_list_request", {})
                elseif a == keys.n then ClientNet.send(net, "lobby_create_request", { gameID = "any" })
                elseif a == keys.enter and lobbies[cursor] then return lobbies[cursor].id
                elseif a == keys.q or a == keys.escape then return nil end
            elseif ev == "mouse_click" then
                if c == h then return nil
                elseif c >= 4 and c <= 3 + #lobbies then return lobbies[c - 3].id end
            end
        end
    end

    local targetLobby = pickLobby()
    if not targetLobby then ClientNet.disconnect(net); return end

    ClientNet.send(net, "lobby_join_request", { lobbyID = targetLobby })
    local cursor = 1
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    while true do
        local snap = net.lastSnapshot or { name = "Lobby", players = {}, matches = {} }
        local rows = {}
        for _, p in ipairs(snap.players or {}) do rows[#rows + 1] = { kind = "player", data = p } end
        for _, m in ipairs(snap.matches or {}) do
            if m.gameID == "connect4" then rows[#rows + 1] = { kind = "match", data = m } end
        end
        if cursor > #rows then cursor = math.max(1, #rows) end

        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " " .. tostring(snap.name or "Lobby"):sub(1, 12) .. " - Connect 4", theme.interface.text, theme.interface.panel)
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
            local chGame = tostring(net.pendingChallenge.gameID or "chess")
            if chGame == "connect4" then
                writePad(h - 3, " " .. tostring(net.pendingChallenge.challenger) .. " (Connect 4)", theme.interface.warning, theme.interface.background)
                writePad(h - 2, " [Y] Accept   [N] Decline", theme.interface.accent, theme.interface.panel)
            else
                writePad(h - 3, " " .. tostring(net.pendingChallenge.challenger) .. " (" .. chGame .. ")", theme.interface.warning, theme.interface.background)
                writePad(h - 2, " Use " .. chGame .. " app  [N]Dec", theme.interface.accent, theme.interface.panel)
            end
        elseif net.statusMessage ~= "" then
            writePad(h - 1, " " .. net.statusMessage, theme.interface.muted, theme.interface.background)
        end
        writePad(h, " Ent=Play   [Q] Leave", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if ClientNet.handleIncoming(net, a, b) == "match_start" then
                if net.lastMatch and net.lastMatch.gameID == "connect4" then
                    playMatch(net, theme, false)
                    ClientNet.send(net, "lobby_join_request", { lobbyID = targetLobby })
                else
                    net.statusMessage = "Open " .. tostring(net.lastMatch and net.lastMatch.gameID or "game") .. " app"
                end
            end
        elseif ev == "key" then
            if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or math.max(1, #rows)
            elseif a == keys.down or a == keys.s then cursor = cursor < #rows and cursor + 1 or 1
            elseif a == keys.y and net.pendingChallenge then
                local chGame = tostring(net.pendingChallenge.gameID or "chess")
                if chGame == "connect4" then
                    ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = true })
                else
                    net.statusMessage = "Open " .. chGame .. " app to accept"
                end
            elseif a == keys.n and net.pendingChallenge then
                ClientNet.send(net, "challenge_response", { challengeID = net.pendingChallenge.id, accepted = false })
                net.pendingChallenge = nil
            elseif a == keys.enter and rows[cursor] then
                local r = rows[cursor]
                if r.kind == "player" and r.data.username ~= net.username then
                    ClientNet.send(net, "challenge_request", { target = r.data.username, gameID = "connect4" })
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

return Connect4UI
