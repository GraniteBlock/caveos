-- cave/tests/test_server_cluster.lua
-- Tests multi-lobby capacity (3+ concurrent), username rules, dedup cache, challenges,
-- spectator read-only guard, and wired cluster failover.

local Storage = require("cave.shared.storage")
local Registry = require("cave.server.games.plugin_registry")
local Sessions = require("cave.server.sessions")
local Challenges = require("cave.server.challenges")
local Lobby = require("cave.server.lobby")
local Cluster = require("cave.server.cluster")
local Protocol = require("cave.shared.protocol")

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
    assertFn(Lobby.get(lm, "lobby_1").gameID == "any", "Default lobbies are universal (any game)")
    assertFn(Lobby.get(lm, "lobby_1").name == "Lobby 1", "First lobby is named Lobby 1")
    assertFn(Lobby.get(lm, "lobby_2").name == "Lobby 2", "Second lobby is named Lobby 2")
    local customAttempt = Lobby.create(lm, { id = "Chess", name = "Chess", gameID = "any" })
    assertFn(customAttempt ~= nil and customAttempt.name == "Lobby 4", "Additional lobbies normalize to Lobby 4")

    -- Sessions + case-insensitive uniqueness + bounded dedup
    local ss = Sessions.new()
    local s1 = Sessions.register(ss, 10, "Alice")
    local s2 = Sessions.register(ss, 11, "Bob")
    local dupUser = Sessions.register(ss, 12, "alice")
    assertFn(s1 ~= nil and s2 ~= nil and dupUser == nil, "Case-insensitive username uniqueness enforced")
    local s1Re, _, s1Reconnected = Sessions.register(ss, 10, "Alice")
    assertFn(s1Re ~= nil and s1Reconnected == true and s1Re.sessionID == s1.sessionID, "Same computerID reclaims session after restart")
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

    -- Lobby summary includes all joined players + leave cleanup
    Lobby.join(lm, "lobby_1", s1)
    Lobby.join(lm, "lobby_1", s2)
    assertFn(s2.lobbyID == "lobby_1", "Player joins lobby_1")
    local summaries = Lobby.listSummaries(lm, Registry, ss, Sessions)
    assertFn(summaries[1].players == 2 and summaries[1].playerNames[1] == "Alice" and summaries[1].playerNames[2] == "Bob", "Lobby summary includes sorted playerNames")
    Lobby.leave(lm, "lobby_1", s1)
    Lobby.leave(lm, "lobby_1", s2)
    assertFn(s2.lobbyID == nil, "Leaving lobby clears session lobbyID")

    -- Connect 4 plugin rules (gravity drop + 4-in-a-row win) inside universal lobby_1
    local c4 = Registry.get("connect4")
    assertFn(c4 ~= nil, "Connect 4 plugin registered")
    if c4 then
        local room = c4.createRoom({ lobbyID = "lobby_1", whitePlayer = s1, blackPlayer = s2 })
        c4.onAction(room, s1, "move", { col = 1 })
        c4.onAction(room, s2, "move", { col = 2 })
        c4.onAction(room, s1, "move", { col = 1 })
        c4.onAction(room, s2, "move", { col = 2 })
        c4.onAction(room, s1, "move", { col = 1 })
        c4.onAction(room, s2, "move", { col = 2 })
        local win = c4.onAction(room, s1, "move", { col = 1 })
        assertFn(win.ok and win.ended and room.winner == "white", "Connect 4 vertical 4-in-a-row wins")
    end

    -- Tic-Tac-Toe plugin rules inside the same universal lobby_1
    local ttt = Registry.get("tictactoe")
    assertFn(ttt ~= nil, "Tic-Tac-Toe plugin registered")
    if ttt then
        local room = ttt.createRoom({ lobbyID = "lobby_1", whitePlayer = s1, blackPlayer = s2 })
        ttt.onAction(room, s1, "move", { cell = 1 })
        ttt.onAction(room, s2, "move", { cell = 4 })
        ttt.onAction(room, s1, "move", { cell = 2 })
        ttt.onAction(room, s2, "move", { cell = 5 })
        local win = ttt.onAction(room, s1, "move", { cell = 3 })
        assertFn(win.ok and win.ended and room.winner == "white", "Tic-Tac-Toe row win detected")
    end

    -- Universal lobby challenge supports multiple games in lobby_1
    local c4Ch = Challenges.create(cs, "lobby_1", "connect4", s1, s2)
    assertFn(c4Ch ~= nil and c4Ch.gameID == "connect4", "Universal lobby accepts connect4 challenge")
    local snapCh = Challenges.listForLobby(cs, "lobby_1")
    assertFn(#snapCh == 1 and snapCh[1].gameID == "connect4", "Lobby challenge snapshot preserves connect4 gameID")
    Challenges.respond(cs, c4Ch.id, s2.sessionID, false, ss, Sessions)

    -- Updater checksum sanity
    local upOk, Updater = pcall(require, "cave.os.updater")
    if upOk and Updater then
        local h1 = Updater.hashString("hello\r\nworld")
        local h2 = Updater.hashString("hello\nworld")
        assertFn(#h1 == 8 and h1 == h2, "Updater normalizes CRLF hashes consistently")
    end

    -- Salted password auth checks
    local Auth = require("cave.shared.auth")
    assertFn(Auth.isValidPassword("123") == false, "Short password rejected")
    assertFn(Auth.isValidPassword("hunter2") == true, "Valid password accepted")
    local tok1 = Auth.deriveClientToken("Alice", "hunter2")
    local tok2 = Auth.deriveClientToken("alice", "hunter2")
    local tokBad = Auth.deriveClientToken("Alice", "wrongpw")
    assertFn(tok1 == tok2 and tok1 ~= tokBad and #tok1 == 32, "Client token case-normalizes username and differs by password")
    local srvHash, srvSalt = Auth.hashForServer(tok1, "fixedsalt123456")
    assertFn(Auth.verifyServer(tok1, srvSalt, srvHash) == true, "Server verifies correct salted password token")
    assertFn(Auth.verifyServer(tokBad, srvSalt, srvHash) == false, "Server rejects wrong password token")
    assertFn(Auth.verifyServer(tok1, "othersalt999999", srvHash) == false, "Different salt invalidates hash")

    -- Unified Messages, Groups, and GPS protocol & config paths (v1.3.0)
    local cfg = require("cave.shared.config")
    assertFn(cfg.paths.serverGroups ~= nil and cfg.paths.serverDms ~= nil, "Messages group/DM storage paths configured")
    assertFn(cfg.paths.serverLocations ~= nil and cfg.paths.gpsHost ~= nil, "GPS storage paths configured")
    assertFn(Protocol.TYPES["msg_threads_request"] == true and Protocol.SPECTATOR_ALLOWED["msg_send"] == true, "Messages protocol enabled")
    assertFn(Protocol.TYPES["msg_create_group"] == true and Protocol.SPECTATOR_ALLOWED["msg_group_add"] == true, "Group chat protocol enabled")
    assertFn(Protocol.TYPES["gps_update"] == true and Protocol.SPECTATOR_ALLOWED["gps_list_request"] == true, "GPS protocol enabled")
    assertFn(Protocol.TYPES["notify_ping"] == true and Protocol.SPECTATOR_ALLOWED["notify_ping"] == true, "Notify presence protocol enabled")
    assertFn(Protocol.TYPES["wordle_guess"] == true and Protocol.SPECTATOR_ALLOWED["wordle_next"] == true, "Wordle protocol enabled")
    assertFn(cfg.paths.serverAdmin ~= nil and cfg.paths.serverCoins ~= nil and cfg.admin.defaultOwner == "Granite", "Admin and Experimental CaveCoins config ready")
    assertFn(Protocol.TYPES["admin_status_request"] == true and Protocol.TYPES["admin_chat_threads_request"] == true and Protocol.TYPES["admin_action"] == true and Protocol.TYPES["role_update"] == true, "Admin console protocol enabled")
    assertFn(Protocol.TYPES["exp_unlock_request"] == true and Protocol.TYPES["coins_send"] == true and Protocol.TYPES["coins_claim_daily"] == true, "Experimental CaveCoins protocol enabled")
    assertFn(cfg.paths.serverMarket ~= nil and cfg.market.maxListings >= 20 and cfg.casino.minBet >= 1, "Market and Casino config paths ready")
    assertFn(Protocol.TYPES["market_list_request"] == true and Protocol.TYPES["market_post"] == true and Protocol.TYPES["market_claim"] == true and Protocol.TYPES["market_close"] == true, "Market & Jobs protocol enabled")
    assertFn(Protocol.TYPES["casino_bet_request"] == true and Protocol.TYPES["blackjack_action"] == true and Protocol.SPECTATOR_ALLOWED["casino_bet_request"] == true and Protocol.SPECTATOR_ALLOWED["blackjack_action"] == true, "Casino & Blackjack betting protocol enabled")

    -- Wordle Daily + Infinite engine tests
    local Wordle = require("cave.shared.wordle")
    assertFn(Wordle.evaluate("FLINT", "FLINT") == "GGGGG", "Wordle exact match evaluates to GGGGG")
    assertFn(Wordle.evaluate("KEBAB", "ABBEY") == "XYGYY", "Wordle 2-pass duplicate letter evaluation accurate")
    assertFn(Wordle.evaluate("OOOOH", "ROBOT") == "XGYGX", "Wordle extra duplicate letters marked gray when exhausted")
    local dw1 = Wordle.pickDailyWord(20807)
    local dw2 = Wordle.pickDailyWord(20807)
    assertFn(type(dw1) == "string" and #dw1 == 5 and dw1 == dw2, "Daily Wordle deterministic for same dayKey")
    local okBadW = Wordle.isValidGuess("AAAAA")
    local okGoodW = Wordle.isValidGuess("crane")
    assertFn(okBadW == false and okGoodW == true, "Wordle validates real guesses and blocks repeated spam")
    local kb = Wordle.computeKeyboard({
        { word = "ROBOT", eval = "XYGXX" },
        { word = "CRANE", eval = "XXGXY" },
    })
    assertFn(kb["B"] == "G" and kb["O"] == "Y" and kb["C"] == "X", "Wordle keyboard keeps strongest clue per letter")

    -- Poker protocol & 7-card evaluator tests
    assertFn(Protocol.TYPES["poker_create"] == true and Protocol.TYPES["poker_state"] == true and Protocol.SPECTATOR_ALLOWED["poker_action"] == true, "Multiplayer Poker protocol enabled")
    local okPk, Poker = pcall(require, "cave.server.poker")
    if okPk and Poker then
        local scFlush, nmFlush = Poker.evalHand({ "AS", "KS", "QS", "JS", "TS", "2D", "3C" })
        local scPair, nmPair = Poker.evalHand({ "AH", "AD", "9C", "7S", "4D", "2C", "5H" })
        assertFn(nmFlush == "Str Flush" and nmPair == "Pair" and scFlush > scPair, "Poker 7-card evaluator ranks Straight Flush above Pair")
    end

    -- CaveTable multi-monitor tables, exclusive 1:1 wallets, Dice & Roulette tests (v1.5.17)
    assertFn(Protocol.TYPES["casino_table_register"] == true and Protocol.TYPES["casino_link_table"] == true and Protocol.SPECTATOR_ALLOWED["casino_table_list_request"] == true, "CaveTable monitor table pairing protocol enabled")
    local okCT, CasinoTables = pcall(require, "cave.server.casino_tables")
    if okCT and CasinoTables then
        local ts = CasinoTables.newState()
        CasinoTables.registerKiosk(ts, 42, {
            name = "MainFloor",
            stations = {
                { side = "left", code = "1234", game = "table_uno", label = "Monitor L", size = "50x19" },
                { side = "right", code = "5678", game = "roulette", label = "Monitor R", size = "50x19" },
            },
        }, 1000)
        local tList = CasinoTables.listTables(ts, 1100)
        assertFn(#tList == 2 and tList[1].code == "????" and tList[2].code == "????", "Hub tracks multiple directional stations and redacts PINs remotely")
        local linkReply = nil
        local mockOps = {
            canAccessCoins = function() return true end,
            ensureCoinWallet = function() return 500 end,
            sendReply = function(_, _, _, env) linkReply = env end,
            sendNet = function() end,
            pushLog = function() end,
        }
        -- Missing/blank PIN must be rejected even with valid kioskID + side
        CasinoTables.linkPhone(ts, 99, { username = "Alice" }, { kioskID = 42, side = "right" }, { requestID = "req_nopin" }, mockOps, 1190)
        assertFn(linkReply ~= nil and linkReply.payload.linked == false, "Table link rejects missing PIN even when kioskID and side are given")
        linkReply = nil
        CasinoTables.linkPhone(ts, 99, { username = "Alice" }, { kioskID = 42, side = "right", code = "5678" }, { requestID = "req1" }, mockOps, 1200)
        local grantTok = linkReply and linkReply.payload and linkReply.payload.grantToken
        assertFn(linkReply ~= nil and linkReply.payload.linked == true and type(grantTok) == "string", "Phone links to monitor station by side & code")
        -- Second player MUST be rejected on the same station (strict 1-to-1 wallet lock)
        linkReply = nil
        CasinoTables.linkPhone(ts, 100, { username = "Bob" }, { kioskID = 42, side = "right", code = "5678" }, { requestID = "req2" }, mockOps, 1210)
        assertFn(linkReply ~= nil and linkReply.payload.linked == false, "Second wallet rejected from occupied monitor station")
        -- Alice moving to left station frees right station for Bob
        CasinoTables.linkPhone(ts, 99, { username = "Alice" }, { kioskID = 42, side = "left", code = "1234" }, { requestID = "req3" }, mockOps, 1220)
        CasinoTables.linkPhone(ts, 100, { username = "Bob" }, { kioskID = 42, side = "right", code = "5678" }, { requestID = "req4" }, mockOps, 1230)
        grantTok = linkReply and linkReply.payload and linkReply.payload.grantToken
        assertFn(linkReply ~= nil and linkReply.payload.linked == true and linkReply.payload.username == "Bob", "Freed station accepts next wallet cleanly")
        assertFn(CasinoTables.resolveDelegatedSession(ts, 999, { tableGrant = grantTok, tableSide = "right" }) == nil, "Spoofed kiosk ID cannot reuse wallet grant")
        local rSession = CasinoTables.resolveDelegatedSession(ts, 42, { tableGrant = grantTok, tableSide = "right" })
        assertFn(rSession ~= nil and rSession.username == "Bob" and rSession.sessionID ~= nil and type(rSession.recentReqMap) == "table", "Monitor resolves delegated session with dedup map and sessionID")
        -- Admin revocation immediately kills table grant
        CasinoTables.revokeByUser(ts, "Bob", mockOps, "Banned")
        assertFn(CasinoTables.resolveDelegatedSession(ts, 42, { tableGrant = grantTok, tableSide = "right" }) == nil, "revokeByUser immediately invalidates active table grant")
        -- Detaching monitor revokes its wallet grant
        CasinoTables.linkPhone(ts, 99, { username = "Alice" }, { kioskID = 42, side = "left", code = "1234" }, { requestID = "req5" }, mockOps, 1240)
        local aliceTok = linkReply and linkReply.payload and linkReply.payload.grantToken
        CasinoTables.registerKiosk(ts, 42, {
            name = "MainFloor",
            stations = { { side = "right", code = "5678", game = "roulette", label = "Monitor R", size = "50x19" } },
        }, 1250, mockOps)
        assertFn(CasinoTables.resolveDelegatedSession(ts, 42, { tableGrant = aliceTok, tableSide = "left" }) == nil, "Detached monitor revokes active wallet grant")
        local stake, betErr = CasinoTables.computeRouletteStake({
            bets = { { kind = "red", bet = 10 }, { kind = "straight", pick = 17, bet = 5 } },
        }, 1, 1000)
        assertFn(stake == 15 and betErr == nil, "Roulette validates multi-bet stake total")
        local pay, rDet, rMsg = CasinoTables.spinRoulette({ bets = { { kind = "straight", pick = 0, bet = 5 } } })
        assertFn(type(pay) == "number" and rDet and rDet.number >= 0 and rDet.number <= 36 and (rDet.color == "green" or rDet.color == "red" or rDet.color == "black") and type(rMsg) == "string", "Roulette spin returns valid 0-36 outcome")
        local cPay, cDet = CasinoTables.playCraps(10, { mode = "pass" })
        assertFn(type(cPay) == "number" and cDet and cDet.sum >= 2 and cDet.sum <= 12, "Craps roll resolves 2d6 outcome")
        local kPay, kDet = CasinoTables.playChuck(10, { mode = "high" })
        assertFn(type(kPay) == "number" and kDet and #(kDet.dice or {}) == 3, "Chuck-a-Luck resolves 3d6 outcome")
    end
    local okDT, DiceTables = pcall(require, "cave.casino.dice_tables")
    if okDT and DiceTables then
        local fScore, fUsed = DiceTables.scoreFarkleSet({ 1, 1, 1, 5 })
        assertFn(fScore == 1050 and fUsed == 4, "Farkle scores triple 1s + 5 cleanly")
        local yLarge = DiceTables.scoreYachtCat({ 2, 3, 4, 5, 6 }, "lg_str")
        local yYacht = DiceTables.scoreYachtCat({ 4, 4, 4, 4, 4 }, "yacht")
        assertFn(yLarge == 40 and yYacht == 50, "Yacht scores straights and 5-of-a-kind accurately")
    end
    local okFT, FamilyTables = pcall(require, "cave.casino.family_tables")
    if okFT and FamilyTables then
        assertFn(FamilyTables.hasShutBoxMove({ true, true, false, false, false, false, false, false, false }, 3) == true, "Shut the Box finds 1+2 sum for 3")
        assertFn(FamilyTables.hasShutBoxMove({ false, false, false, false, false, false, false, false, false }, 7) == false, "Shut the Box detects zero valid moves cleanly")
        local mockSt = { tablePlayers = { { phoneID = 99, username = "Tester" } } }
        FamilyTables.initStationFields(mockSt)
        FamilyTables.syncGoFishSeats(mockSt.gofish, mockSt)
        assertFn(mockSt.gofish.seats[1].phoneID == 99 and #mockSt.gofish.seats == 4, "Go Fish seat sync safely handles phone player join without nil id crash")
    end

    -- Wired Backup Storage Vault protocol & hashing tests (v2.0)
    assertFn(Protocol.CLUSTER_TYPES["storage_hello"] == true and Protocol.CLUSTER_TYPES["storage_put"] == true and Protocol.CLUSTER_TYPES["storage_snapshot_req"] == true, "Wired Storage Vault cluster protocol types registered")
    assertFn(Protocol.TYPES["shop_order_status"] == true and Protocol.SPECTATOR_ALLOWED["shop_list_request"] == true, "Verified Shopkeeps & logistics status protocol registered")
    local okSS, StorageSync = pcall(require, "cave.server.storage_sync")
    if okSS and StorageSync then
        local ssState = StorageSync.newState()
        assertFn(StorageSync.hashStr("abc\r\ndef") == StorageSync.hashStr("abc\ndef"), "StorageSync hash normalizes CRLF consistently")
        assertFn(StorageSync.countNodes(ssState) == 0, "StorageSync starts with zero connected vault nodes")
        local okH = StorageSync.handleMessage(ssState, {
            clusterVersion = 1,
            type = "storage_hello",
            storageID = 77,
            fileCount = 4,
            totalBytes = 512,
        })
        assertFn(okH == true and StorageSync.countNodes(ssState) == 1, "StorageSync registers wired Storage Vault node on hello")
        assertFn(StorageSync.mirrorFile(ssState, "/cave_data/server/accounts.tbl.tmp", "x") == 0, "StorageSync skips temporary .tmp files during live mirror")
        StorageSync.sweep(ssState, Storage.nowEpoch() + 60000)
        assertFn(StorageSync.countNodes(ssState) == 0, "StorageSync sweeps timed-out Storage Vault nodes cleanly")
    end

    -- Verified Shopkeeps gate & Create/Train/Drone fulfillment tests (v2.0)
    local okSh, Shops = pcall(require, "cave.server.shops")
    if okSh and Shops then
        local shState = Shops.newState()
        local lastReply = nil
        local lastNet = nil
        local coinsMock = { balances = { alice = 100, granite = 50, bob = 100 } }
        local shOps = {
            isShopkeep = function(name)
                local l = tostring(name or ""):lower()
                return l == "granite" or l == "alice"
            end,
            canAccessCoins = function() return true end,
            ensureCoinWallet = function(name)
                local l = tostring(name or ""):lower()
                coinsMock.balances[l] = coinsMock.balances[l] or 0
                return coinsMock.balances[l]
            end,
            coinsState = coinsMock,
            pushCoinTx = function() end,
            saveCoins = function() end,
            getGpsCoords = function(name)
                if tostring(name or ""):lower() == "alice" then return { x = 12, y = 64, z = -30 } end
                return nil
            end,
            sendNet = function(_, env) lastNet = env end,
            sendReply = function(_, _, _, env) lastReply = env end,
        }
        -- Unverified shop owner rejected
        Shops.register(shState, 88, { name = "BobMart", owner = "Bob", items = { { id = "minecraft:iron_ingot", name = "Iron", price = 5, qty = 4, stock = 20 } } }, 1000, shOps)
        assertFn(lastNet ~= nil and lastNet.payload and lastNet.payload.authorized == false, "Unverified owner rejected from registering shop")
        -- Verified shopkeep accepted with Create Train station + Drone delivery
        Shops.register(shState, 89, {
            name = "GraniteDepot",
            owner = "Granite",
            deliveryMode = "chest",
            deliveryModes = { "chest", "stock_keeper", "train", "drone" },
            stations = { "Central Station", "North Post" },
            droneEnabled = true,
            items = { { id = "create:brass_ingot", name = "Brass", price = 10, qty = 8, stock = 40 } },
        }, 1050, shOps)
        assertFn(lastNet ~= nil and lastNet.payload and lastNet.payload.authorized == true and shState.byId[89] ~= nil, "Verified shopkeep registers multi-mode shop cleanly")
        -- Unverified player denied listing
        lastReply = nil
        Shops.listPublic(shState, 200, { username = "Bob" }, { requestID = "l1" }, 1100, shOps)
        assertFn(lastReply ~= nil and lastReply.payload and lastReply.payload.denied == true and #(lastReply.payload.shops or {}) == 0, "Unverified player denied access to Shops list")
        -- Verified shopkeep receives shops + live GPS coords + places Drone delivery order
        lastReply = nil
        Shops.listPublic(shState, 201, { username = "Alice" }, { requestID = "l2" }, 1110, shOps)
        assertFn(lastReply ~= nil and lastReply.payload and lastReply.payload.isShopkeep == true and #(lastReply.payload.shops or {}) == 1 and lastReply.payload.gps and lastReply.payload.gps.x == 12, "Verified shopkeep lists shops with live GPS coords")
        lastNet = nil
        Shops.buy(shState, 201, { username = "Alice" }, { requestID = "b1", payload = { shopID = 89, itemId = "create:brass_ingot", bundles = 2, delivery = "drone" } }, 1120, shOps)
        assertFn(lastNet ~= nil and lastNet.type == "shop_dispense" and lastNet.payload.delivery == "drone" and lastNet.payload.coords and lastNet.payload.coords.x == 12 and coinsMock.balances["alice"] == 80, "Drone shop order deducts C$ and dispatches GPS coordinates")
        assertFn(coinsMock.balances["granite"] == 50, "Escrow holds C$ until shop confirms physical dispense")
        local okOid = lastNet.payload.orderID
        Shops.handleDispenseAck(shState, 89, { orderID = okOid, ok = true, detail = "Delivered" }, shOps)
        assertFn(coinsMock.balances["granite"] == 70, "Confirmed dispense releases escrowed C$ to seller")
        -- Failed dispense when seller has 0 balance refunds buyer cleanly without creating free C$
        coinsMock.balances["granite"] = 0
        lastNet = nil
        Shops.buy(shState, 201, { username = "Alice" }, { requestID = "b2", payload = { shopID = 89, itemId = "create:brass_ingot", bundles = 2 } }, 1130, shOps)
        local failOid = lastNet and lastNet.payload and lastNet.payload.orderID
        assertFn(coinsMock.balances["alice"] == 60 and coinsMock.balances["granite"] == 0, "Pending escrow keeps buyer C$ out of seller wallet")
        Shops.handleDispenseAck(shState, 89, { orderID = failOid, ok = false, reason = "Empty" }, shOps)
        assertFn(coinsMock.balances["alice"] == 80 and coinsMock.balances["granite"] == 0, "Failed order refunds buyer cleanly with zero inflation")
        -- #CODE hijack and forged owner authToken must be blocked
        local shop89Code = shState.byId[89].code
        Shops.register(shState, 90, { name = "Hijack", owner = "Alice", code = shop89Code, items = {} }, 1140, shOps)
        assertFn(shState.byId[90] and shState.byId[90].code ~= shop89Code and shState.byCode[shop89Code] == 89, "Shop cannot hijack another shop's #CODE")
        local authOps = {}
        for k, v in pairs(shOps) do authOps[k] = v end
        authOps.verifyShopOwner = function(owner, tok) return owner == "Granite" and tok == "valid_granite_token_123456" end
        lastNet = nil
        Shops.register(shState, 91, { name = "FakeGranite", owner = "Granite", authToken = "wrong_tok" }, 1150, authOps)
        assertFn(lastNet ~= nil and lastNet.payload and lastNet.payload.authorized == false, "Spoofed owner authToken rejected by Hub shop registry")
    end

    -- Non-finite (NaN / Inf) payload rejection & safe integer helpers
    assertFn(Storage.isFiniteNumber(42) == true and Storage.isFiniteNumber(0 / 0) == false and Storage.isFiniteNumber(math.huge) == false, "Storage.isFiniteNumber rejects NaN and Inf")
    assertFn(Storage.safeInt(25, 1, 100) == 25 and Storage.safeInt(0 / 0, 1, 100) == nil and Storage.safeInt(-5, 1, 100) == nil, "Storage.safeInt validates bounds and non-finite inputs")
    local okNan, errNan = Protocol.validate({
        protocolVersion = Protocol.VERSION,
        type = "coins_send",
        senderRole = "client",
        timestamp = 1000,
        payload = { to = "Bob", amount = 0 / 0 },
    })
    assertFn(okNan == false, "Protocol.validate blocks NaN values (" .. tostring(errNan) .. ")")
    local okInf = Protocol.validate({
        protocolVersion = Protocol.VERSION,
        type = "casino_bet_request",
        senderRole = "client",
        timestamp = 1000,
        payload = { game = "coinflip", bet = math.huge },
    })
    assertFn(okInf == false, "Protocol.validate blocks Inf values")

    -- Poker mid-hand disconnect preserves chips via deadBets
    if okPk and Poker then
        local pkState = Poker.newState()
        local pkCoins = { balances = { p1 = 500, p2 = 500, p3 = 500 } }
        local pkOps = {
            canAccessCoins = function() return true end,
            ensureCoinWallet = function(nm) return pkCoins.balances[nm:lower()] or 0 end,
            coinsState = pkCoins,
            pushCoinTx = function() end,
            saveCoins = function() end,
            sendReply = function() end,
            sendNet = function() end,
        }
        local pkSess = Sessions.new()
        local sp1 = Sessions.register(pkSess, 301, "P1")
        local sp2 = Sessions.register(pkSess, 302, "P2")
        local sp3 = Sessions.register(pkSess, 303, "P3")
        Poker.handleMessage(pkState, 301, sp1, { type = "poker_create", requestID = "pc1", payload = { currency = "CC", sb = 5, buyIn = 200 } }, pkSess, pkOps)
        local tid = pkState.order[1]
        Poker.handleMessage(pkState, 302, sp2, { type = "poker_join", requestID = "pj1", payload = { tableID = tid, buyIn = 200 } }, pkSess, pkOps)
        Poker.handleMessage(pkState, 303, sp3, { type = "poker_join", requestID = "pj2", payload = { tableID = tid, buyIn = 200 } }, pkSess, pkOps)
        Poker.handleMessage(pkState, 301, sp1, { type = "poker_start", requestID = "ps1", payload = {} }, pkSess, pkOps)
        local tbl = pkState.tables[tid]
        assertFn(tbl ~= nil and tbl.street == "preflop", "Poker test table started hand")
        -- P3 disconnects mid-hand; remaining players fold so hand resolves cleanly and conserves 100% of chips
        Poker.leaveOrCashout(pkState, "P3", "Leave", pkSess, pkOps)
        assertFn((tbl.deadBets or 0) > 0, "Mid-hand disconnect saves departed player's pot contribution in deadBets")
        local acting = tbl.seats[tbl.turnSeat]
        local actSess = acting.lower == "p1" and sp1 or sp2
        local actCid = actSess.computerID
        Poker.handleMessage(pkState, actCid, actSess, { type = "poker_action", requestID = "pf1", payload = { action = "fold" } }, pkSess, pkOps)
        local remCash = pkCoins.balances["p1"] + pkCoins.balances["p2"] + pkCoins.balances["p3"]
        for _, st in ipairs(tbl.seats) do remCash = remCash + st.stack end
        assertFn(remCash == 1500, "Poker deadBets preserves total chip supply across mid-hand leave + showdown (sum=" .. tostring(remCash) .. ")")
    end
end

return ServerTests
