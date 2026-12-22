-- cave/casino/kiosk.lua
-- Multi-monitor CaveTable Mode runner for CaveOS.
-- Place ONE central computer with monitors in any direction: each runs independently OR teams up!
-- Connects with Pocket Phones for BOTH CaveCoins wallets AND private hands (UNO, Poker, Liar's Dice, Go Fish).
-- 100% touchscreen on monitors (monitor_touch + monitor_resize). Zero keyboard buttons.

local config = require("cave.shared.config")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")
local MonitorUI = require("cave.casino.ui")
local CasinoGames = require("cave.casino.games")
local CasinoPoker = require("cave.casino.poker")
local CasinoUno = require("cave.casino.uno")
local DiceTables = require("cave.casino.dice_tables")
local FamilyTables = require("cave.casino.family_tables")

local Kiosk = {}

local function genPairCode(kState)
    local used = {}
    if kState and kState.stations then
        for _, other in pairs(kState.stations) do
            if other.code then used[tostring(other.code)] = true end
        end
    end
    for _ = 1, 50 do
        local c = string.format("%04d", math.random(1000, 9999))
        if not used[c] then return c end
    end
    return string.format("%04d", math.random(1000, 9999))
end

local function makeStation(side, mon, kState)
    local st = {
        side = side,
        mon = mon,
        w = 30,
        h = 15,
        tier = "medium",
        scaleMode = "auto",
        lobbyPage = 1,
        hits = {},
        code = genPairCode(kState),
        mode = "lobby",
        chips = (config.casino and config.casino.defaultChips) or 250,
        wallet = nil,
        tablePlayers = {}, -- { username, phoneID }
        bj = { active = false, bet = 25, player = {}, dealer = {}, doubled = false, status = "Tap chips & DEAL" },
        roulette = { chip = 25, bets = {}, lastBets = {}, lastNum = nil, status = "Tap table spots & SPIN" },
        slots = { bet = 25, reels = { "7", "D", "7" }, won = false, status = "Tap SPIN" },
        dice = { bet = 25, roll = nil, won = false, status = "Pick LOW / HIGH / Exact #" },
        coinflip = { bet = 25, face = "HEADS", won = false, status = "Tap HEADS or TAILS" },
        uno = CasinoUno.newState(),
        onlinePoker = { snap = nil },
        pokerPeek = false,
        keypad = nil,
    }
    DiceTables.initStationFields(st)
    FamilyTables.initStationFields(st)
    MonitorUI.applyScale(st)
    return st
end

local function drawTerminalSummary(kState, net)
    term.setBackgroundColor(colors.black); term.clear(); term.setCursorPos(1, 1)
    term.setBackgroundColor(colors.lime); term.setTextColor(colors.black)
    local w = term.getSize(); local hdr = " CaveTable Multi-Monitor Tabletop"
    term.write(hdr .. string.rep(" ", math.max(0, w - #hdr)))
    term.setBackgroundColor(colors.black); term.setCursorPos(1, 3)
    term.setTextColor(net.serverID and colors.lime or colors.orange)
    print(net.serverID and (" Hub: #" .. tostring(net.serverID) .. " (C$ + Private Phones Ready)") or " Hub: Offline (Local Chips / Direct Phones)")
    print("")
    term.setTextColor(colors.white)
    local cnt = 0
    for side, st in pairs(kState.stations) do
        cnt = cnt + 1
        local pCnt = #(st.tablePlayers or {})
        local who = (st.wallet and st.wallet.linked) and (st.wallet.username .. " C$" .. tostring(st.wallet.balance)) or ("P:" .. pCnt .. " CH:" .. st.chips)
        print(string.format(" [%s] %dx%d %-11s #%s (%s)", MonitorUI.sideTag(side), st.w, st.h, st.mode, st.code, who))
    end
    if cnt == 0 then
        term.setTextColor(colors.red); print(" No Color Advanced Monitors detected!")
    end
    local _, th = term.getSize()
    term.setCursorPos(1, th)
    term.setTextColor(colors.lightGray)
    term.write(" " .. tostring(cnt) .. " mon(s) | 1 wallet/mon | Ctrl+T: Exit")
end

local function pushPrivateStates(kState)
    local tProto = config.network.tableProtocol or "cave_table"
    -- 1. UNO hands per monitor
    for _, st in pairs(kState.stations) do
        if st.mode == "table_uno" and st.uno then
            for i = 1, #(st.uno.seats or {}) do
                local seat = st.uno.seats[i]
                if seat.phoneID then
                    local snap = CasinoUno.buildPrivateSnapshot(st.uno, seat)
                    snap.side = st.side; snap.code = st.code
                    pcall(Transport.send, seat.phoneID, { type = "table_private", payload = snap }, tProto)
                end
            end
        elseif st.mode == "table_liars" and st.liars then
            for i = 1, #(st.liars.seats or {}) do
                local seat = st.liars.seats[i]
                if seat.phoneID then
                    local snap = DiceTables.buildLiarsPrivate(st.liars, seat)
                    snap.side = st.side; snap.code = st.code
                    pcall(Transport.send, seat.phoneID, { type = "table_private", payload = snap }, tProto)
                end
            end
        elseif st.mode == "table_gofish" and st.gofish then
            for i = 1, #(st.gofish.seats or {}) do
                local seat = st.gofish.seats[i]
                if seat.phoneID then
                    local snap = FamilyTables.buildGoFishPrivate(st.gofish, seat)
                    snap.side = st.side; snap.code = st.code
                    pcall(Transport.send, seat.phoneID, { type = "table_private", payload = snap }, tProto)
                end
            end
        elseif st.mode ~= "table_poker" then
            for _, tp in ipairs(st.tablePlayers or {}) do
                pcall(Transport.send, tp.phoneID, {
                    type = "table_private",
                    payload = { game = st.mode, side = st.side, code = st.code },
                }, tProto)
            end
        end
    end
    -- 2. Local Table Poker private hands
    local lp = kState.localPoker
    if lp then
        for i = 1, #(lp.seats or {}) do
            local seat = lp.seats[i]
            if seat.phoneID then
                local snap = CasinoPoker.buildPrivateSnapshot(lp, seat)
                snap.side = seat.side
                pcall(Transport.send, seat.phoneID, { type = "table_private", payload = snap }, tProto)
            end
        end
    end
end

local function renderStation(st, kState, net)
    MonitorUI.clearHits(st)
    if st.keypad then MonitorUI.drawKeypadOverlay(st); return end
    local m = st.mode
    if m == "lobby" then CasinoGames.drawLobby(st, kState)
    elseif m == "table_uno" then CasinoUno.drawMonitor(st, kState)
    elseif m == "table_gofish" then FamilyTables.drawGoFish(st)
    elseif m == "table_c4" then FamilyTables.drawConnect4(st)
    elseif m == "shutbox" then FamilyTables.drawShutBox(st)
    elseif m == "memory" then FamilyTables.drawMemory(st)
    elseif m == "mancala" then FamilyTables.drawMancala(st)
    elseif m == "pigdice" then FamilyTables.drawPig(st)
    elseif m == "table_liars" then DiceTables.drawLiars(st)
    elseif m == "craps" then DiceTables.drawCraps(st)
    elseif m == "chuck" then DiceTables.drawChuck(st)
    elseif m == "farkle" then DiceTables.drawFarkle(st)
    elseif m == "yacht" then DiceTables.drawYacht(st)
    elseif m == "poker3" then DiceTables.drawPoker3(st)
    elseif m == "blackjack" then CasinoGames.drawBlackjack(st, kState, false)
    elseif m == "table_bj" then CasinoGames.drawBlackjack(st, kState, true)
    elseif m == "roulette" then CasinoGames.drawRoulette(st)
    elseif m == "table_poker" then CasinoPoker.drawLocalPoker(st, kState)
    elseif m == "poker_online" then CasinoPoker.drawOnlinePoker(st, kState, net)
    elseif m == "marquee" then CasinoGames.drawMarquee(st, kState)
    elseif m == "slots" or m == "dice" or m == "coinflip" then CasinoGames.drawSimpleGame(st)
    else st.mode = "lobby"; CasinoGames.drawLobby(st, kState) end
end

local function renderAll(kState, net)
    for _, st in pairs(kState.stations) do
        pcall(renderStation, st, kState, net)
    end
    pcall(drawTerminalSummary, kState, net)
    pushPrivateStates(kState)
end

local function renderOne(st, kState, net)
    if not st then return end
    pcall(renderStation, st, kState, net)
    for _, other in pairs(kState.stations) do
        if other ~= st and other.mode == "marquee" then
            pcall(renderStation, other, kState, net)
        end
    end
    pcall(drawTerminalSummary, kState, net)
end

local function isSharedMode(m)
    return m == "table_uno" or m == "table_bj" or m == "table_poker" or m == "table_liars" or m == "table_gofish" or m == "marquee"
end

local function renderSmart(st, kState, net)
    if not st or isSharedMode(st.mode) then
        renderAll(kState, net)
    else
        renderOne(st, kState, net)
    end
end

local function registerStationsWithHub(kState, net)
    if not Transport.hasWireless() then return end
    local list = {}
    for side, st in pairs(kState.stations) do
        list[#list + 1] = {
            side = side, code = st.code, game = st.mode,
            label = "Monitor " .. MonitorUI.sideTag(side), size = st.w .. "x" .. st.h,
            linkedUser = (st.wallet and st.wallet.linked) and st.wallet.username or nil,
        }
    end
    local kName = "CaveTable #" .. tostring(os.getComputerID and os.getComputerID() or 0)
    pcall(Transport.broadcast, {
        type = "table_beacon",
        kioskID = os.getComputerID and os.getComputerID() or 0,
        name = kName,
        stations = list,
    }, config.network.tableProtocol or "cave_table")
    if net.serverID then
        pcall(Transport.send, net.serverID, Protocol.makeEnvelope("casino_table_register", {
            name = kName, stations = list,
        }))
    end
end

local function discoverHubNonBlocking()
    if not Transport.hasWireless() then return nil end
    local found = Transport.lookupServer(config.network.serverHostname)
    if found then return found end
    Transport.broadcast(Protocol.makeEnvelope("discover_request", { version = config.version }), config.network.hubProtocol)
    return nil
end

local function addTablePlayer(st, phoneID, username)
    st.tablePlayers = st.tablePlayers or {}
    for i = 1, #st.tablePlayers do
        if st.tablePlayers[i].phoneID == phoneID then
            st.tablePlayers[i].username = username; return
        end
    end
    st.tablePlayers[#st.tablePlayers + 1] = { phoneID = phoneID, username = username }
end

local function removeTablePlayer(kState, phoneID)
    for _, st in pairs(kState.stations) do
        for i = #(st.tablePlayers or {}), 1, -1 do
            if st.tablePlayers[i].phoneID == phoneID then table.remove(st.tablePlayers, i) end
        end
        CasinoUno.syncPlayers(st.uno, st, kState)
        DiceTables.syncLiarsSeats(st.liars, st)
        FamilyTables.syncGoFishSeats(st.gofish, st)
    end
    CasinoPoker.syncLocalSeats(kState.localPoker, kState)
end

function Kiosk.run()
    math.randomseed(os.epoch and (os.epoch("utc") % 2147483647) or os.time())
    Transport.openWireless()

    local kState = {
        stations = {},
        multiBj = { roundActive = false, dealer = {}, deck = {}, seats = {} },
        localPoker = CasinoPoker.newLocalTable(),
        onlinePokerTables = {},
        feed = {},
    }
    local net = { serverID = discoverHubNonBlocking() }
    for side, m in pairs(MonitorUI.scanMonitors()) do kState.stations[side] = makeStation(side, m, kState) end

    renderAll(kState, net)
    registerStationsWithHub(kState, net)
    local regTimer = os.startTimer(6)
    local animTimers = {}

    local function scheduleAnim(side, delay)
        if delay and delay > 0 then
            animTimers[side] = os.startTimer(delay)
        else
            animTimers[side] = nil
        end
    end

    while true do
        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == regTimer then
            if not net.serverID and Transport.hasWireless() then net.serverID = discoverHubNonBlocking() end
            registerStationsWithHub(kState, net)
            regTimer = os.startTimer(6)
        elseif ev == "timer" then
            for side, tid in pairs(animTimers) do
                if a == tid then
                    animTimers[side] = nil
                    local st = kState.stations[side]
                    if st then
                        local redraw, nextDelay = CasinoGames.stepRouletteAnim(st, kState)
                        if redraw then pcall(renderStation, st, kState, net) end
                        if nextDelay > 0 then scheduleAnim(side, nextDelay) else pcall(drawTerminalSummary, kState, net) end
                    end
                    break
                end
            end

        elseif ev == "peripheral" or ev == "peripheral_detach" then
            local mons = MonitorUI.scanMonitors()
            for side, oldSt in pairs(kState.stations) do
                if not mons[side] then
                    if net.serverID and oldSt.wallet and oldSt.wallet.grantToken then
                        pcall(Transport.send, net.serverID, Protocol.makeEnvelope("casino_unlink_table", {
                            grantToken = oldSt.wallet.grantToken, tableGrant = oldSt.wallet.grantToken, tableSide = side,
                        }))
                    end
                    animTimers[side] = nil
                    kState.stations[side] = nil
                end
            end
            for side, m in pairs(mons) do if not kState.stations[side] then kState.stations[side] = makeStation(side, m, kState) end end
            renderAll(kState, net); registerStationsWithHub(kState, net)

        elseif ev == "monitor_resize" then
            local st = kState.stations[a]
            if st then MonitorUI.applyScale(st); renderOne(st, kState, net) end

        elseif ev == "rednet_message" then
            local sender, msg, proto = a, b, c
            if proto == (config.network.tableProtocol or "cave_table") and type(msg) == "table" then
                if msg.type == "table_ping" then
                    registerStationsWithHub(kState, net)
                elseif msg.type == "table_seat_join" then
                    local targetSt = msg.side and kState.stations[msg.side] or nil
                    if not targetSt and msg.code then
                        for _, st in pairs(kState.stations) do if st.code == tostring(msg.code) then targetSt = st; break end end
                    end
                    if targetSt and msg.code and tostring(msg.code) == tostring(targetSt.code) then
                        removeTablePlayer(kState, sender)
                        addTablePlayer(targetSt, sender, tostring(msg.username or "Player"))
                        targetSt.uno.lastAction = tostring(msg.username or "Player") .. " joined table"
                        CasinoUno.syncPlayers(targetSt.uno, targetSt, kState)
                        DiceTables.syncLiarsSeats(targetSt.liars, targetSt)
                        FamilyTables.syncGoFishSeats(targetSt.gofish, targetSt)
                        CasinoPoker.syncLocalSeats(kState.localPoker, kState)
                        pcall(Transport.send, sender, {
                            type = "table_seat_joined",
                            kioskID = os.getComputerID and os.getComputerID() or 0,
                            side = targetSt.side,
                            code = targetSt.code,
                            game = targetSt.mode,
                        }, config.network.tableProtocol or "cave_table")
                        renderAll(kState, net)
                    end
                elseif msg.type == "table_seat_leave" then
                    removeTablePlayer(kState, sender)
                    renderAll(kState, net)
                elseif msg.type == "table_act" and msg.side and kState.stations[msg.side] then
                    local st = kState.stations[msg.side]
                    local act = tostring(msg.action or "")
                    if act:sub(1, 4) == "uno_" then
                        CasinoUno.handleAction(st.uno, st, kState, act, msg.data, sender)
                        renderAll(kState, net)
                    elseif act:sub(1, 4) == "lpk_" then
                        CasinoPoker.handleLocalAction(st, kState, act, msg.data, sender)
                        renderAll(kState, net)
                    elseif act:sub(1, 3) == "ld_" then
                        DiceTables.handleAction(st, kState, net, act, msg.data, sender)
                        renderAll(kState, net)
                    elseif act:sub(1, 3) == "gf_" then
                        FamilyTables.handleAction(st, kState, act, msg.data, sender)
                        renderAll(kState, net)
                    end
                end
            elseif type(msg) == "table" then
                local p = msg.payload or {}
                if msg.type == "server_announcement" and (not net.serverID or net.serverID == sender) then
                    local wasOffline = (net.serverID ~= sender)
                    net.serverID = sender
                    if wasOffline then registerStationsWithHub(kState, net) end
                    pcall(drawTerminalSummary, kState, net)
                elseif net.serverID and sender == net.serverID and msg.type == "casino_table_wallet" and p.side and kState.stations[p.side] then
                    local st = kState.stations[p.side]
                    if p.linked then
                        local curLower = st.wallet and st.wallet.linked and tostring(st.wallet.username or ""):lower() or nil
                        local incLower = tostring(p.username or ""):lower()
                        if (not curLower) or curLower == incLower then
                            st.wallet = {
                                linked = true, username = p.username, balance = math.floor(tonumber(p.balance) or 0),
                                canCoins = (p.canCoins == true), grantToken = p.grantToken,
                            }
                            renderOne(st, kState, net)
                        end
                    else
                        if st.wallet and (st.wallet.grantToken == p.grantToken or st.wallet.username == p.username) then
                            st.wallet = nil
                            st.code = genPairCode(kState)
                            registerStationsWithHub(kState, net)
                            renderOne(st, kState, net)
                        end
                    end
                elseif net.serverID and sender == net.serverID and msg.type == "casino_bet_result" and p.tableSide and kState.stations[p.tableSide] then
                    local st = kState.stations[p.tableSide]
                    if st.wallet then st.wallet.balance = math.floor(tonumber(p.balance) or st.wallet.balance or 0) end
                    if p.game == "roulette" and p.detail then
                        if st.roulette.spin then
                            local sp = st.roulette.spin
                            sp.target = p.detail.number
                            sp.won = (p.won == true)
                            sp.pendingMsg = tostring(p.message or "")
                            local curNumIdx = sp.idx
                            local tgtNumIdx = 1
                            local ord = { 0, 32, 15, 19, 4, 21, 2, 25, 17, 34, 6, 27, 13, 36, 11, 30, 8, 23, 10, 5, 24, 16, 33, 1, 20, 14, 31, 9, 22, 18, 29, 7, 28, 12, 35, 3, 26 }
                            for wi = 1, 37 do
                                if ord[wi] == sp.target then tgtNumIdx = wi; break end
                            end
                            local diff = (tgtNumIdx - curNumIdx) % 37
                            sp.step = 1
                            sp.maxSteps = 1 + diff + (diff < 6 and 37 or 0)
                        else
                            st.roulette.lastNum = p.detail.number; st.roulette.status = tostring(p.message or "")
                        end
                    elseif p.game == "craps" and p.detail then st.craps.d1 = p.detail.d1; st.craps.d2 = p.detail.d2; st.craps.status = tostring(p.message or ""); st.craps.won = (p.won == true)
                    elseif p.game == "chuck" and p.detail then st.chuck.dice = p.detail.dice or st.chuck.dice; st.chuck.status = tostring(p.message or ""); st.chuck.won = (p.won == true)
                    elseif st[p.game] then
                        st[p.game].status = tostring(p.message or ""); st[p.game].won = (p.won == true)
                        if p.game == "slots" and p.detail then st.slots.reels = p.detail.reels
                        elseif p.game == "dice" and p.detail then st.dice.roll = p.detail.roll
                        elseif p.game == "coinflip" and p.detail then st.coinflip.face = tostring(p.detail.landed or "HEADS"):upper() end
                    end
                    if p.won and p.game ~= "roulette" then CasinoGames.pushFeed(kState, st, p.message) end
                    renderOne(st, kState, net)
                elseif net.serverID and sender == net.serverID and msg.type == "blackjack_state" and p.tableSide and kState.stations[p.tableSide] then
                    local st = kState.stations[p.tableSide]
                    if st.wallet and p.balance ~= nil then st.wallet.balance = math.floor(tonumber(p.balance) or 0) end
                    st.bj.active = (p.active == true); st.bj.player = p.player or {}; st.bj.dealer = p.dealer or {}
                    st.bj.doubled = (p.doubled == true); st.bj.status = tostring(p.message or "")
                    st.bj.lastWon = (p.outcome == "win" or p.outcome == "blackjack")
                    if st.bj.lastWon then CasinoGames.pushFeed(kState, st, st.bj.status) end
                    renderOne(st, kState, net)
                elseif net.serverID and sender == net.serverID and msg.type == "poker_list" then
                    kState.onlinePokerTables = p.tables or {}; renderAll(kState, net)
                elseif net.serverID and sender == net.serverID and msg.type == "poker_state" then
                    if p.tableSide and kState.stations[p.tableSide] then
                        kState.stations[p.tableSide].onlinePoker.snap = p
                        renderOne(kState.stations[p.tableSide], kState, net)
                    end
                end
            end

        elseif ev == "monitor_touch" then
            local st = kState.stations[a]
            if st then
                local act, data = MonitorUI.hitTest(st, b, c)
                if act then
                    if st.keypad then MonitorUI.handleKeypadAction(st, act, data); renderOne(st, kState, net)
                    elseif act == "nav_modes" then
                        if st.mode == "poker_online" and st.onlinePoker.snap then
                            CasinoPoker.sendHubPoker(st, net, "poker_leave", {}); st.onlinePoker.snap = nil
                        end
                        st.mode = "lobby"; registerStationsWithHub(kState, net); renderOne(st, kState, net)
                    elseif act == "lobby_prev" then
                        st.lobbyPage = (st.lobbyPage > 1) and (st.lobbyPage - 1) or data; renderOne(st, kState, net)
                    elseif act == "lobby_next" then
                        st.lobbyPage = (st.lobbyPage % data) + 1; renderOne(st, kState, net)
                    elseif act == "cycle_scale" then
                        local order = { "auto", "0.5", "1.0", "1.5", "2.0" }; local idx = 1
                        for i = 1, #order do if order[i] == st.scaleMode then idx = (i % #order) + 1; break end end
                        st.scaleMode = order[idx]; MonitorUI.applyScale(st); renderOne(st, kState, net)
                    elseif act == "refill_chips" then
                        st.chips = math.max(st.chips, 250); renderOne(st, kState, net)
                    elseif act == "unlink_wallet" then
                        if net.serverID and st.wallet and st.wallet.grantToken then
                            Transport.send(net.serverID, Protocol.makeEnvelope("casino_unlink_table", {
                                grantToken = st.wallet.grantToken, tableGrant = st.wallet.grantToken, tableSide = st.side,
                            }))
                        end
                        st.wallet = nil
                        st.code = genPairCode(kState)
                        registerStationsWithHub(kState, net)
                        renderOne(st, kState, net)
                    elseif act == "pick_game" then
                        st.mode = data
                        if data == "poker_online" then CasinoPoker.sendHubPoker(st, net, "poker_list_request", {}) end
                        if data == "table_uno" then CasinoUno.syncPlayers(st.uno, st, kState) end
                        if data == "table_liars" then DiceTables.syncLiarsSeats(st.liars, st) end
                        if data == "table_gofish" then FamilyTables.syncGoFishSeats(st.gofish, st) end
                        if data == "table_poker" then CasinoPoker.syncLocalSeats(kState.localPoker, kState) end
                        registerStationsWithHub(kState, net); renderSmart(st, kState, net)
                    elseif act == "bet_add" or act == "bet_half" or act == "bet_dbl" or act == "bet_max" or act == "bet_clr" then
                        local targetObj = (st.mode == "table_bj") and kState.multiBj.seats[st.side] or ((st.mode == "blackjack") and st.bj or st[st.mode])
                        if targetObj and targetObj.bet ~= nil then
                            local isCoinsMode = (st.mode == "slots" or st.mode == "dice" or st.mode == "coinflip" or st.mode == "craps" or st.mode == "chuck" or st.mode == "blackjack")
                            local maxBal = isCoinsMode and CasinoGames.getBalance(st) or st.chips
                            if act == "bet_add" then targetObj.bet = math.min(math.max(1, maxBal), (targetObj.bet or 0) + data)
                            elseif act == "bet_half" then targetObj.bet = math.max(1, math.floor((targetObj.bet or 10) / 2))
                            elseif act == "bet_dbl" then targetObj.bet = math.min(math.max(1, maxBal), math.max(1, (targetObj.bet or 5) * 2))
                            elseif act == "bet_max" then targetObj.bet = math.max(1, maxBal)
                            elseif act == "bet_clr" then targetObj.bet = 1 end
                            renderSmart(st, kState, net)
                        end
                    elseif act:sub(1, 3) == "bj_" then CasinoGames.handleBlackjackAction(st, kState, net, act, data); renderSmart(st, kState, net)
                    elseif act:sub(1, 3) == "rl_" then
                        CasinoGames.handleRouletteAction(st, kState, net, act, data)
                        if st.roulette and st.roulette.spin and not animTimers[st.side] then
                            scheduleAnim(st.side, 0.06)
                        end
                        renderOne(st, kState, net)
                    elseif act:sub(1, 4) == "uno_" then CasinoUno.handleAction(st.uno, st, kState, act, data, nil); renderAll(kState, net)
                    elseif act:sub(1, 3) == "ld_" or act:sub(1, 3) == "cr_" or act:sub(1, 3) == "ck_" or act:sub(1, 3) == "fk_" or act:sub(1, 3) == "yt_" or act:sub(1, 3) == "p3_" then
                        DiceTables.handleAction(st, kState, net, act, data, nil); renderSmart(st, kState, net)
                    elseif act:sub(1, 3) == "gf_" or act:sub(1, 3) == "c4_" or act:sub(1, 3) == "sb_" or act:sub(1, 3) == "mm_" or act:sub(1, 3) == "mc_" or act:sub(1, 3) == "pg_" then
                        FamilyTables.handleAction(st, kState, act, data, nil); renderSmart(st, kState, net)
                    elseif act == "spin_slots" or act == "roll_dice" or act == "flip_coin" then CasinoGames.handleSimpleAction(st, kState, net, act, data); renderOne(st, kState, net)
                    elseif act == "pk_toggle_peek" then st.pokerPeek = not st.pokerPeek; renderOne(st, kState, net)
                    elseif act == "lpk_bet_custom" then
                        local seat = nil
                        for i = 1, #kState.localPoker.seats do if kState.localPoker.seats[i].side == st.side and not kState.localPoker.seats[i].phoneID then seat = kState.localPoker.seats[i]; break end end
                        if seat then
                            st.keypad = { title = "Raise / Bet To", buf = tostring(data), minV = data, maxV = seat.betRound + seat.stack,
                                onConfirm = function(amt) CasinoPoker.handleLocalAction(st, kState, "lpk_bet", amt, nil) end }
                            renderAll(kState, net)
                        end
                    elseif act:sub(1, 4) == "lpk_" then CasinoPoker.handleLocalAction(st, kState, act, data, nil); renderAll(kState, net)
                    elseif act == "opk_refresh" then CasinoPoker.sendHubPoker(st, net, "poker_list_request", {})
                    elseif act == "opk_create" then CasinoPoker.sendHubPoker(st, net, "poker_create", { currency = data or "CH", sb = 5, buyIn = 400 })
                    elseif act == "opk_join" and type(data) == "table" then
                        local buy = math.min(data.maxBuy or 400, math.max(data.minBuy or 50, (data.bb or 10) * 40))
                        CasinoPoker.sendHubPoker(st, net, "poker_join", { tableID = data.id, buyIn = buy })
                    elseif act == "opk_deal" then CasinoPoker.sendHubPoker(st, net, "poker_start", {})
                    elseif act == "opk_rebuy" then CasinoPoker.sendHubPoker(st, net, "poker_action", { action = "rebuy", amount = 200 })
                    elseif act == "opk_leave" then CasinoPoker.sendHubPoker(st, net, "poker_leave", {}); st.onlinePoker.snap = nil; renderAll(kState, net)
                    elseif act == "opk_fold" then CasinoPoker.sendHubPoker(st, net, "poker_action", { action = "fold" })
                    elseif act == "opk_call" then
                        local toCall = st.onlinePoker.snap and (st.onlinePoker.snap.toCall or 0) or 0
                        CasinoPoker.sendHubPoker(st, net, "poker_action", { action = toCall == 0 and "check" or "call" })
                    elseif act == "opk_allin" then CasinoPoker.sendHubPoker(st, net, "poker_action", { action = "allin" })
                    elseif act == "opk_bet" then
                        local curBet = st.onlinePoker.snap and (st.onlinePoker.snap.currentBet or 0) or 0
                        CasinoPoker.sendHubPoker(st, net, "poker_action", { action = curBet == 0 and "bet" or "raise", amount = data })
                    end
                end
            end
        elseif ev == "terminate" then
            return
        end
    end
end

return Kiosk
