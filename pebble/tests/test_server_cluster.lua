-- pebble/tests/test_server_cluster.lua
-- Tests multi-lobby capacity (3+ concurrent), username rules, dedup cache, challenges,
-- spectator read-only guard, and wired cluster failover.

local Storage = require("pebble.shared.storage")
local Registry = require("pebble.server.games.plugin_registry")
local Sessions = require("pebble.server.sessions")
local Challenges = require("pebble.server.challenges")
local Lobby = require("pebble.server.lobby")
local Cluster = require("pebble.server.cluster")
local Protocol = require("pebble.shared.protocol")

local ServerTests = {}

function ServerTests.run(assertFn)
    -- Username validation
    assertFn(Storage.isValidUsername("Knight_1") == true, "Valid username allowed")
    assertFn(Storage.isValidUsername("ab") == false, "Too short username rejected")
    assertFn(Storage.isValidUsername("ADMIN") == false, "Reserved username rejected")
    assertFn(Storage.isValidUsername("bad name") == false, "Space in username rejected")

    -- At least 3 concurrent lobbies
    Registry.loadDefaults()
    assertFn(Registry.get("chess") ~= nil, "Chess plugin registered")
    local lm = Lobby.newManager()
    Lobby.ensureDefaultLobbies(lm, Registry)
    assertFn(#lm.order >= 3, "At least 3 default concurrent lobbies created")

    -- Sessions + case-insensitive uniqueness + bounded dedup
    local ss = Sessions.new()
    local s1 = Sessions.register(ss, 10, "Alice")
    local s2 = Sessions.register(ss, 11, "Bob")
    local dupUser = Sessions.register(ss, 12, "alice")
    assertFn(s1 ~= nil and s2 ~= nil and dupUser == nil, "Case-insensitive username uniqueness enforced")
    assertFn(Sessions.authenticate(ss, 99, s1.sessionID) == nil, "Sender ID spoofing rejected")

    Sessions.recordResponse(s1, "r1", { ok = true })
    local isDup = Sessions.checkDuplicate(s1, "r1")
    assertFn(isDup == true, "Duplicate requestID caught")

    -- Challenge lifecycle
    local cs = Challenges.new()
    assertFn(Challenges.create(cs, "lobby_1", "chess", s1, s1) == nil, "Self-challenge rejected")
    local ch = Challenges.create(cs, "lobby_1", "chess", s1, s2)
    assertFn(ch ~= nil and s1.status == "CHALLENGED", "Challenge transitions both players to CHALLENGED")
    local resCh = Challenges.respond(cs, ch.id, s2.sessionID, false, ss, Sessions)
    assertFn(resCh.status == "declined" and s1.status == "AVAILABLE", "Declining challenge frees players")

    -- Spectator read-only protocol rule
    assertFn(Protocol.SPECTATOR_ALLOWED["move_request"] == nil, "Spectators blocked from move_request")
    assertFn(Protocol.SPECTATOR_ALLOWED["heartbeat"] == true, "Spectators allowed heartbeat")

    -- Cluster load balancing & failover
    local cluster = Cluster.new()
    cluster.workers[50] = { id = 50, games = { "chess" }, lastSeen = 1000, lobbies = {}, healthy = true }
    cluster.workers[51] = { id = 51, games = { "chess" }, lastSeen = 1000, lobbies = {}, healthy = true }
    local wA = Cluster.pickWorker(cluster, "chess")
    wA.lobbies["lobby_1"] = true
    local wB = Cluster.pickWorker(cluster, "chess")
    assertFn(wA.id ~= wB.id, "Cluster balances lobbies across least-loaded wired workers")
    local l1 = Lobby.get(lm, "lobby_1")
    l1.workerID = wA.id
    local failed = Cluster.sweep(cluster, lm, 1000 + 20000)
    assertFn(#failed == 1 and l1.workerID == nil, "Dead wired worker fails over lobby back to Hub")
end

return ServerTests
