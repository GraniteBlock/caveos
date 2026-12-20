-- pebble/server/games/connect4.lua
-- Authoritative Connect 4 server plugin for Pebble Home Server Hub.
-- 7 columns x 6 rows, gravity drop, H/V/diagonal win check, draw, rematch swap, spectators.

local Storage = require("pebble.shared.storage")

local Connect4 = {
    id = "connect4",
    name = "Connect 4",
    version = "1.0.0",
    description = "Classic 7x6 gravity drop multiplayer game.",
    minPlayers = 2,
    maxPlayers = 2,
    supportsSpectators = true,
}

local COLS = 7
local ROWS = 6

local function emptyBoard()
    local b = {}
    for r = 1, ROWS do
        b[r] = {}
        for c = 1, COLS do b[r][c] = 0 end
    end
    return b
end

local function checkWin(b, r, c, player)
    local dirs = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }
    for _, d in ipairs(dirs) do
        local count = 1
        for _, sign in ipairs({ 1, -1 }) do
            local rr = r + d[2] * sign
            local cc = c + d[1] * sign
            while rr >= 1 and rr <= ROWS and cc >= 1 and cc <= COLS and b[rr][cc] == player do
                count = count + 1
                rr = rr + d[2] * sign
                cc = cc + d[1] * sign
            end
        end
        if count >= 4 then return true end
    end
    return false
end

local function isBoardFull(b)
    for c = 1, COLS do
        if b[1][c] == 0 then return false end
    end
    return true
end

function Connect4.createRoom(opts)
    return {
        id = opts.matchID or Storage.randomId("c4"),
        lobbyID = opts.lobbyID,
        gameID = "connect4",
        white = {
            username = opts.whitePlayer.username,
            sessionID = opts.whitePlayer.sessionID,
            computerID = opts.whitePlayer.computerID,
            connected = true,
            disconnectedAt = nil,
        },
        black = {
            username = opts.blackPlayer.username,
            sessionID = opts.blackPlayer.sessionID,
            computerID = opts.blackPlayer.computerID,
            connected = true,
            disconnectedAt = nil,
        },
        board = emptyBoard(), -- 0 = empty, 1 = Red (white slot), 2 = Yellow (black slot)
        sideToMove = "white",
        status = "active",
        winner = nil,
        reason = nil,
        lastCol = nil,
        lastRow = nil,
        moves = 0,
        spectators = {},
        rematchVotes = {},
        statsRecorded = false,
        createdAt = Storage.nowEpoch(),
        updatedAt = Storage.nowEpoch(),
    }
end

local function playerColor(match, sessionID)
    if match.white and match.white.sessionID == sessionID then return "white" end
    if match.black and match.black.sessionID == sessionID then return "black" end
    return nil
end

function Connect4.onAction(match, actor, actionType, payload)
    payload = payload or {}

    if actionType == "spectate_join" then
        match.spectators[actor.sessionID] = actor.username
        return { ok = true, stateChanged = true, eventType = "spectator_update", message = actor.username .. " watching" }
    end
    if actionType == "spectate_leave" then
        match.spectators[actor.sessionID] = nil
        return { ok = true, stateChanged = true, eventType = "spectator_update" }
    end

    local color = playerColor(match, actor.sessionID)
    if not color then
        return { ok = false, error = "Spectators cannot play", code = "forbidden" }
    end

    if actionType == "move" or actionType == "drop" then
        if match.status ~= "active" then
            return { ok = false, error = "Match has ended", code = "ended" }
        end
        if color ~= match.sideToMove then
            return { ok = false, error = "Not your turn", code = "wrong_turn" }
        end
        local col = tonumber(payload.col)
        if not col or col < 1 or col > COLS or math.floor(col) ~= col then
            return { ok = false, error = "Invalid column (1-7)", code = "bad_col" }
        end
        local targetRow = nil
        for r = ROWS, 1, -1 do
            if match.board[r][col] == 0 then
                targetRow = r
                break
            end
        end
        if not targetRow then
            return { ok = false, error = "Column is full", code = "col_full" }
        end
        local piece = (color == "white") and 1 or 2
        match.board[targetRow][col] = piece
        match.lastCol = col
        match.lastRow = targetRow
        match.moves = match.moves + 1
        match.updatedAt = Storage.nowEpoch()

        if checkWin(match.board, targetRow, col, piece) then
            match.status = "checkmate"
            match.winner = color
            match.reason = "four_in_a_row"
            return { ok = true, stateChanged = true, ended = true, eventType = "position_update", message = actor.username .. " wins!" }
        elseif isBoardFull(match.board) then
            match.status = "draw"
            match.winner = nil
            match.reason = "board_full"
            return { ok = true, stateChanged = true, ended = true, eventType = "position_update", message = "Draw!" }
        end
        match.sideToMove = (color == "white") and "black" or "white"
        return { ok = true, stateChanged = true, eventType = "position_update", message = "Dropped in col " .. col }
    end

    if actionType == "resign" and match.status == "active" then
        match.status = "resigned"
        match.winner = (color == "white") and "black" or "white"
        match.reason = "resignation"
        match.updatedAt = Storage.nowEpoch()
        return { ok = true, stateChanged = true, ended = true, eventType = "position_update", message = actor.username .. " resigned" }
    end

    if actionType == "rematch" and match.status ~= "active" then
        match.rematchVotes[color] = true
        if match.rematchVotes.white and match.rematchVotes.black then
            local nextMatch = Connect4.createRoom({
                lobbyID = match.lobbyID,
                whitePlayer = match.black,
                blackPlayer = match.white,
            })
            return { ok = true, stateChanged = true, rematch = nextMatch, eventType = "match_start", message = "Rematch started" }
        end
        return { ok = true, stateChanged = true, eventType = "rematch_update", message = "Waiting for rematch" }
    end

    return { ok = false, error = "Unsupported action" }
end

function Connect4.onDisconnect(match, sessionID, nowMs)
    local color = playerColor(match, sessionID)
    if not color then match.spectators[sessionID] = nil return false end
    local side = (color == "white") and match.white or match.black
    side.connected = false; side.disconnectedAt = nowMs; return true
end

function Connect4.onReconnect(match, sessionID, newComputerID, nowMs)
    local color = playerColor(match, sessionID)
    if not color then return false end
    local side = (color == "white") and match.white or match.black
    side.connected = true; side.disconnectedAt = nil; side.computerID = newComputerID; match.updatedAt = nowMs; return true
end

function Connect4.getPublicSnapshot(match)
    local boardCopy = {}
    for r = 1, ROWS do
        boardCopy[r] = {}
        for c = 1, COLS do boardCopy[r][c] = match.board[r][c] end
    end
    return {
        id = match.id,
        lobbyID = match.lobbyID,
        gameID = "connect4",
        white = { username = match.white.username, connected = match.white.connected },
        black = { username = match.black.username, connected = match.black.connected },
        board = boardCopy,
        sideToMove = match.sideToMove,
        status = match.status,
        winner = match.winner,
        reason = match.reason,
        lastCol = match.lastCol,
        lastRow = match.lastRow,
        moves = match.moves,
    }
end

function Connect4.getLobbySummary(match)
    local sp = 0
    for _ in pairs(match.spectators) do sp = sp + 1 end
    return {
        id = match.id,
        gameID = "connect4",
        white = match.white.username,
        black = match.black.username,
        status = match.status,
        sideToMove = match.sideToMove,
        moves = match.moves,
        spectators = sp,
        winner = match.winner,
    }
end

return Connect4
