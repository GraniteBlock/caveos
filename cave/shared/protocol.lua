-- cave/shared/protocol.lua
-- Structured message envelope & defensive validation for Cave Hub and Games.
-- Never sends or executes Lua strings. Never trusts client-supplied authority.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")

local Protocol = {}

Protocol.HUB_PROTOCOL = config.network.hubProtocol
Protocol.VERSION = config.protocolVersion

-- Every required Cave Chess & multi-lobby Cave Server message type
Protocol.TYPES = {
    -- Discovery & connection
    discover_request = true,
    server_announcement = true,
    join_request = true,
    join_result = true,
    heartbeat = true,
    leave_request = true,
    disconnect_notice = true,
    error = true,

    -- Multi-game & multi-lobby directory
    lobby_list_request = true,
    lobby_list = true,
    lobby_create_request = true,
    lobby_join_request = true,
    lobby_leave_request = true,
    lobby_snapshot = true,

    -- Challenges
    challenge_request = true,
    challenge_received = true,
    challenge_response = true,
    challenge_update = true,

    -- Matches & game actions
    match_start = true,
    move_request = true,
    move_result = true,
    action_request = true,
    action_result = true,
    position_update = true,
    resign_request = true,
    draw_offer = true,
    draw_response = true,
    rematch_request = true,
    rematch_update = true,

    -- Spectators (server-enforced read-only)
    spectate_request = true,
    spectator_update = true,

    -- Profile sync (read-only from server)
    profile_request = true,
    profile_snapshot = true,

    -- Online apps: Chat, Mail, Unified Messages (WhatsApp-style), Groups, GPS, Directory
    chat_send = true,
    chat_history_request = true,
    chat_message = true,
    chat_history = true,
    mail_send = true,
    mail_list_request = true,
    mail_list = true,
    mail_delete = true,
    mail_result = true,
    msg_threads_request = true,
    msg_threads = true,
    msg_history_request = true,
    msg_history = true,
    msg_send = true,
    msg_received = true,
    msg_create_group = true,
    msg_group_add = true,
    msg_group_leave = true,
    msg_group_result = true,
    chat_pubkey_set = true,
    chat_pubkey_request = true,
    chat_pubkey_response = true,
    msg_group_key_get = true,
    msg_group_key_data = true,
    msg_group_key_set = true,
    gps_update = true,
    gps_list_request = true,
    gps_list = true,
    notify_ping = true,
    directory_request = true,
    directory_snapshot = true,

    -- Account password management
    password_change_request = true,
    password_change_result = true,

    -- Wordle (Daily & Infinite)
    wordle_state_request = true,
    wordle_state = true,
    wordle_guess = true,
    wordle_next = true,

    -- CaveCorp Admin Console & Owner Remote Access
    admin_status_request = true,
    admin_status = true,
    admin_players_request = true,
    admin_players = true,
    admin_action = true,
    admin_result = true,
    admin_chat_threads_request = true,
    admin_chat_threads = true,
    admin_chat_history_request = true,
    admin_chat_history = true,
    admin_broadcast = true,
    role_update = true,

    -- Password-locked Experimental Mode (CaveCoins)
    exp_status_request = true,
    exp_status = true,
    exp_unlock_request = true,
    exp_unlock_result = true,
    coins_state_request = true,
    coins_state = true,
    coins_send = true,
    coins_claim_daily = true,
    coins_result = true,

    -- Market & Jobs Board (WTB / WTS / SVC / JOB)
    market_list_request = true,
    market_list = true,
    market_post = true,
    market_claim = true,
    market_close = true,
    market_result = true,

    -- CaveTable & Blackjack (server-authoritative when CaveCoins unlocked)
    casino_bet_request = true,
    casino_bet_result = true,
    blackjack_action = true,
    blackjack_state = true,

    -- Multiplayer Texas Hold'em Poker
    poker_list_request = true,
    poker_list = true,
    poker_create = true,
    poker_join = true,
    poker_leave = true,
    poker_start = true,
    poker_action = true,
    poker_state = true,

    -- CaveTable Monitor Table Pairing (Phone <-> Hub <-> Multi-Monitor Kiosk)
    casino_table_register = true,
    casino_table_list_request = true,
    casino_table_list = true,
    casino_link_table = true,
    casino_link_result = true,
    casino_unlink_table = true,
    casino_table_wallet = true,

    -- CaveCorp Create & Chest Shops (Role 7)
    shop_register = true,
    shop_register_ack = true,
    shop_list_request = true,
    shop_list = true,
    shop_buy = true,
    shop_buy_result = true,
    shop_dispense = true,
    shop_dispense_ack = true,
    shop_order_status = true,

    -- CaveMusic Song & Playlist Sharing
    music_share_send = true,
    music_share_result = true,
    music_share_get = true,
    music_share_data = true,
    music_inbox_request = true,
    music_inbox = true,
    music_inbox_delete = true,
    music_catalog_request = true,
    music_catalog_sync = true,
    music_catalog = true,

    -- CaveCorp Owner Setup Password Verification
    setup_auth_verify = true,
    setup_auth_result = true,
}

-- Messages allowed from a spectator (strictly read-only for matches)
Protocol.SPECTATOR_ALLOWED = {
    discover_request = true,
    heartbeat = true,
    lobby_list_request = true,
    lobby_join_request = true,
    lobby_leave_request = true,
    spectate_request = true,
    leave_request = true,
    disconnect_notice = true,
    profile_request = true,
    chat_send = true,
    chat_history_request = true,
    mail_send = true,
    mail_list_request = true,
    mail_delete = true,
    msg_threads_request = true,
    msg_history_request = true,
    msg_send = true,
    msg_create_group = true,
    msg_group_add = true,
    msg_group_leave = true,
    chat_pubkey_set = true,
    chat_pubkey_request = true,
    msg_group_key_get = true,
    msg_group_key_set = true,
    gps_update = true,
    gps_list_request = true,
    notify_ping = true,
    directory_request = true,
    wordle_state_request = true,
    wordle_guess = true,
    wordle_next = true,
    admin_status_request = true,
    admin_players_request = true,
    admin_action = true,
    admin_chat_threads_request = true,
    admin_chat_history_request = true,
    exp_status_request = true,
    exp_unlock_request = true,
    coins_state_request = true,
    coins_send = true,
    coins_claim_daily = true,
    market_list_request = true,
    market_post = true,
    market_claim = true,
    market_close = true,
    casino_bet_request = true,
    blackjack_action = true,
    poker_list_request = true,
    poker_create = true,
    poker_join = true,
    poker_leave = true,
    poker_start = true,
    poker_action = true,
    casino_table_list_request = true,
    casino_link_table = true,
    casino_unlink_table = true,
    shop_list_request = true,
    shop_buy = true,
    music_share_send = true,
    music_share_get = true,
    music_inbox_request = true,
    music_inbox_delete = true,
    music_catalog_request = true,
    music_catalog_sync = true,
}

-- Internal wired-modem cluster messages (never sent over wireless)
Protocol.CLUSTER_TYPES = {
    worker_hello = true,
    worker_welcome = true,
    worker_heartbeat = true,
    assign_lobby = true,
    release_lobby = true,
    lobby_event = true,
    lobby_action = true,
    lobby_result = true,
    lobby_broadcast = true,
    worker_tick = true,
    storage_hello = true,
    storage_welcome = true,
    storage_heartbeat = true,
    storage_put = true,
    storage_ack = true,
    storage_snapshot_req = true,
    storage_snapshot_file = true,
    storage_snapshot_done = true,
}

function Protocol.makeEnvelope(msgType, payload, opts)
    opts = opts or {}
    return {
        protocolVersion = Protocol.VERSION,
        type = msgType,
        requestID = opts.requestID or Storage.randomId("req"),
        sessionID = opts.sessionID,
        gameID = opts.gameID,
        lobbyID = opts.lobbyID,
        matchID = opts.matchID,
        success = opts.success,
        payload = payload or {},
    }
end

function Protocol.makeError(requestID, code, message)
    return {
        protocolVersion = Protocol.VERSION,
        type = "error",
        requestID = requestID,
        success = false,
        payload = {
            code = tostring(code or "invalid_request"),
            message = tostring(message or "Request rejected"),
        },
    }
end

local function estimateSize(val, depth)
    depth = depth or 0
    if depth > 8 then return 999999 end
    local t = type(val)
    if t == "string" then return #val + 2 end
    if t == "number" then
        if val ~= val or val == math.huge or val == -math.huge then
            return 999999
        end
        return 8
    end
    if t == "boolean" then return 8 end
    if t == "nil" then return 4 end
    if t ~= "table" then return 999999 end
    local total = 2
    local count = 0
    for k, v in pairs(val) do
        count = count + 1
        if count > 256 then return 999999 end
        total = total + estimateSize(k, depth + 1) + estimateSize(v, depth + 1)
        if total > config.network.maxMessageBytes then return total end
    end
    return total
end

local function hasSafeValues(val, depth)
    depth = depth or 0
    if depth > 8 then return false end
    local t = type(val)
    if t == "number" then
        return val == val and val ~= math.huge and val ~= -math.huge
    end
    if t == "string" or t == "boolean" or t == "nil" then
        return true
    end
    if t ~= "table" then return false end
    local count = 0
    for k, v in pairs(val) do
        count = count + 1
        if count > 256 then return false end
        if not hasSafeValues(k, depth + 1) or not hasSafeValues(v, depth + 1) then
            return false
        end
    end
    return true
end

function Protocol.validate(msg)
    if type(msg) ~= "table" then
        return false, "Message must be a table"
    end
    if msg.protocolVersion ~= Protocol.VERSION then
        return false, "Unsupported protocol version"
    end
    if type(msg.type) ~= "string" or not Protocol.TYPES[msg.type] then
        return false, "Unknown message type"
    end
    if msg.requestID ~= nil and (type(msg.requestID) ~= "string" or #msg.requestID > 64) then
        return false, "Invalid requestID"
    end
    if msg.sessionID ~= nil and (type(msg.sessionID) ~= "string" or #msg.sessionID > 64) then
        return false, "Invalid sessionID"
    end
    if msg.lobbyID ~= nil and (type(msg.lobbyID) ~= "string" or #msg.lobbyID > 40) then
        return false, "Invalid lobbyID"
    end
    if msg.gameID ~= nil and (type(msg.gameID) ~= "string" or #msg.gameID > 32) then
        return false, "Invalid gameID"
    end
    if msg.matchID ~= nil and (type(msg.matchID) ~= "string" or #msg.matchID > 48) then
        return false, "Invalid matchID"
    end
    if msg.payload ~= nil and type(msg.payload) ~= "table" then
        return false, "Invalid payload"
    end
    if not hasSafeValues(msg) then
        return false, "Invalid or non-finite value"
    end
    if estimateSize(msg) > config.network.maxMessageBytes then
        return false, "Message exceeds size limit"
    end
    return true
end

function Protocol.validateCluster(msg)
    if type(msg) ~= "table" then return false, "Cluster message must be table" end
    if msg.clusterVersion ~= 1 then return false, "Bad cluster version" end
    if type(msg.type) ~= "string" or not Protocol.CLUSTER_TYPES[msg.type] then
        return false, "Unknown cluster type"
    end
    if not hasSafeValues(msg) then
        return false, "Invalid cluster value"
    end
    return true
end

return Protocol
