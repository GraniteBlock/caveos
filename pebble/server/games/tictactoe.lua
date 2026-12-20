-- pebble/server/games/tictactoe.lua
-- Authoritative Tic-Tac-Toe server plugin for Pebble Home Server Hub.

local Storage = require("pebble.shared.storage")

local TTT = {
    id = "tictactoe",
    name = "Tic-Tac-Toe",
    version = "1.0.0",
    description = "Fast 3x3 online Tic-Tac-Toe.",
    minPlayers = 2,
    maxPlayers = 2,
    supportsSpectators = true,
}

local LINES = {
    { 1, 2, 3 }, { 4, 5, 6 }, { 7, 8, 9 },
    { 1, 4, 7 }, { 2, 5, 8 }, { 3, 6, 9 },
    { 1, 5, 9 }, { 3, 5, 7 },
}

local function checkWinner(b)
    for _, line in ipairs(LINES) do
        local v = b[line[1]]
        if v ~= 0 and v == b[line[2]] and v == b[line[3]] then
            return v
        end
    end
    for i = 1, 9 do
        if b[i] == 0 then return nil end
    end
    return 0 -- draw
end

local function playerColor(match, sessionID)
    if match.white and match.white.sessionID == sessionID then return "white" end
    if match.black and match.black.sessionID == sessionID then return "black" end
    return nil
end

function TTT.createRoom(opts)
    return {
        id = opts.matchID or Storage.randomId("ttt"),
        lobbyID = opts.lobbyID,
        gameID = "tictactoe",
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
        board = { 0, 0, 0, 0, 0, 0, 0, 0, 0 }, -- 1 = X (white), 2 = O (black)
        sideToMove = "white",
        status = "active",
        winner = nil,
        reason = nil,
        moves = 0,
        spectators = {},
        rematchVotes = {},
        statsRecorded = false,
        createdAt = Storage.nowEpoch(),
        updatedAt = Storage.nowEpoch(),
    }
end

function TTT.onAction(match, actor, actionType, payload)
    payload = payload or {}
    if actionType == "spectate_join" then
        match.spectators[actor.sessionID] = actor.username
        return { ok = true, stateChanged = true, eventType = "spectator_update" }
    end
    if actionType == "spectate_leave" then
        match.spectators[actor.sessionID] = nil
        return { ok = true, stateChanged = true, eventType = "spectator_update" }
    end

    local color = playerColor(match, actor.sessionID)
    if not color then return { ok = false, error = "Spectators cannot play", code = "forbidden" } end

    if actionType == "move" or actionType == "place" then
        if match.status ~= "active" then return { ok = false, error = "Match ended" } end
        if color ~= match.sideToMove then return { ok = false, error = "Not your turn" } end
        local cell = tonumber(payload.cell)
        if not cell or cell < 1 or cell > 9 or math.floor(cell) ~= cell then
            return { ok = false, error = "Invalid square" }
        end
        if match.board[cell] ~= 0 then
            return { ok = false, error = "Square already taken" }
        end
        match.board[cell] = (color == "white") and 1 or 2
        match.moves = match.moves + 1
        match.updatedAt = Storage.nowEpoch()

        local res = checkWinner(match.board)
        if res == 1 or res == 2 then
            match.status = "checkmate"
            match.winner = (res == 1) and "white" or "black"
            match.reason = "three_in_a_row"
            return { ok = true, stateChanged = true, ended = true, eventType = "position_update", message = actor.username .. " wins!" }
        elseif res == 0 then
            match.status = "draw"
            match.winner = nil
            match.reason = "board_full"
            return { ok = true, stateChanged = true, ended = true, eventType = "position_update", message = "Draw!" }
        end
        match.sideToMove = (color == "white") and "black" or "white"
        return { ok = true, stateChanged = true, eventType = "position_update" }
    end

    if actionType == "resign" and match.status == "active" then
        match.status = "resigned"
        match.winner = (color == "white") and "black" or "white"
        match.reason = "resignation"
        return { ok = true, stateChanged = true, ended = true, eventType = "position_update" }
    end

    if actionType == "rematch" and match.status ~= "active" then
        match.rematchVotes[color] = true
        if match.rematchVotes.white and match.rematchVotes.black then
            local nextMatch = TTT.createRoom({
                lobbyID = match.lobbyID,
                whitePlayer = match.black,
                blackPlayer = match.white,
            })
            return { ok = true, stateChanged = true, rematch = nextMatch, eventType = "match_start" }
        end
        return { ok = true, stateChanged = true, eventType = "rematch_update" }
    end

    return { ok = false, error = "Unsupported action" }
end

function TTT.onDisconnect(match, sessionID, nowMs)
    local color = playerColor(match, sessionID)
    if not color then match.spectators[sessionID] = nil return false end
    local side = (color == "white") and match.white or match.black
    side.connected = false; side.disconnectedAt = nowMs; return true
end

function TTT.onReconnect(match, sessionID, newComputerID, nowMs)
    local color = playerColor(match, sessionID)
    if not color then return false end
    local side = (color == "white") and match.white or match.black
    side.connected = true; side.disconnectedAt = nil; side.computerID = newComputerID; match.updatedAt = nowMs; return true
end

function TTT.getPublicSnapshot(match)
    local copy = {}
    for i = 1, 9 do copy[i] = match.board[i] end
    return {
        id = match.id,
        lobbyID = match.lobbyID,
        gameID = "tictactoe",
        white = { username = match.white.username, connected = match.white.connected },
        black = { username = match.black.username, connected = match.black.connected },
        board = copy,
        sideToMove = match.sideToMove,
        status = match.status,
        winner = match.winner,
        reason = match.reason,
        moves = match.moves,
    }
end

function TTT.getLobbySummary(match)
    local sp = 0
    for _ in pairs(match.spectators) do sp = sp + 1 end
    return {
        id = match.id,
        gameID = "tictactoe",
        white = match.white.username,
        black = match.black.username,
        status = match.status,
        sideToMove = match.sideToMove,
        moves = match.moves,
        spectators = sp,
        winner = match.winner,
    }
end

return TTT
