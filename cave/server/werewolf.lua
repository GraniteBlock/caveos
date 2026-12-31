-- cave/server/werewolf.lua
-- Authoritative Hub server module for CaveOS Werewolf (Social Deduction).
-- Supports 1-10 players per room with smart bot fill, private role delivery,
-- Night/Day/Vote phase timers, Hunter revenge shots, and clean disconnect handling.

local Protocol = require("cave.shared.protocol")
local Storage = require("cave.shared.storage")

local Werewolf = {}

local BOT_NAMES = { "Oak", "Birch", "Flint", "Slate", "Quartz", "Amber", "Copper", "Moss", "Pine" }

local ROLE_INFO = {
    werewolf = { label = "Werewolf", team = "wolves", desc = "Pick a villager to eliminate each night." },
    seer     = { label = "Seer",     team = "town",   desc = "Inspect one player nightly (Wolf/Town)." },
    doctor   = { label = "Doctor",   team = "town",   desc = "Protect one player nightly from wolves." },
    hunter   = { label = "Hunter",   team = "town",   desc = "If eliminated, shoot one suspect." },
    villager = { label = "Villager", team = "town",   desc = "Find the wolves and vote them out." },
}

function Werewolf.newState()
    return {
        rooms = {},
        nextRoom = 1,
    }
end

local function nowSec()
    return math.floor((Storage.nowEpoch and Storage.nowEpoch() or (os.time() * 1000)) / 1000)
end

local function shuffle(list)
    for i = #list, 2, -1 do
        local j = math.random(1, i)
        list[i], list[j] = list[j], list[i]
    end
end

local function getRoom(state, roomId)
    return state.rooms[tostring(roomId or "")]
end

local function findPlayer(room, nameLower)
    for i = 1, #room.players do
        if room.players[i].lower == nameLower then
            return room.players[i], i
        end
    end
    return nil, nil
end

local function findPlayerByUser(state, username)
    local uLower = tostring(username or ""):lower()
    for _, room in pairs(state.rooms) do
        local p = findPlayer(room, uLower)
        if p then return room, p end
    end
    return nil, nil
end

local function alivePlayers(room)
    local out = {}
    for i = 1, #room.players do
        if room.players[i].alive then out[#out + 1] = room.players[i] end
    end
    return out
end

local function addLog(room, text)
    room.log[#room.log + 1] = tostring(text or "")
    if #room.log > 14 then table.remove(room.log, 1) end
end

local function assignRoles(room)
    local n = #room.players
    local roles = {}
    local numWolves = (n >= 7) and 2 or 1
    for _ = 1, numWolves do roles[#roles + 1] = "werewolf" end
    if n >= 4 then roles[#roles + 1] = "seer" end
    if n >= 5 then roles[#roles + 1] = "doctor" end
    if n >= 6 then roles[#roles + 1] = "hunter" end
    while #roles < n do roles[#roles + 1] = "villager" end
    shuffle(roles)
    for i = 1, n do
        local p = room.players[i]
        p.role = roles[i]
        p.alive = true
        p.lastProtect = nil
        p.seerResults = {}
    end
end

local function checkWin(room)
    local wolves, town = 0, 0
    for i = 1, #room.players do
        local p = room.players[i]
        if p.alive then
            if p.role == "werewolf" then wolves = wolves + 1 else town = town + 1 end
        end
    end
    if wolves == 0 then
        room.phase = "ended"
        room.winner = "town"
        room.headline = "TOWN WINS! All wolves gone."
        addLog(room, "GAME OVER: Town wins!")
        return true
    elseif wolves >= town then
        room.phase = "ended"
        room.winner = "wolves"
        room.headline = "WOLVES WIN! Town outnumbered."
        addLog(room, "GAME OVER: Wolves win!")
        return true
    end
    return false
end

local function buildPublicRoomList(state)
    local out = {}
    for id, r in pairs(state.rooms) do
        out[#out + 1] = {
            id = id,
            name = r.name,
            phase = r.phase,
            day = r.day,
            players = #r.players,
            maxPlayers = r.maxPlayers,
            host = r.host,
        }
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

local function buildSnapshotFor(room, viewerName)
    local vLower = tostring(viewerName or ""):lower()
    local me = findPlayer(room, vLower)
    local isEnded = (room.phase == "ended")
    local myRole = me and me.role or nil
    local players = {}
    for i = 1, #room.players do
        local p = room.players[i]
        local showRole = nil
        if isEnded or (not p.alive) then
            showRole = p.role
        elseif p.lower == vLower then
            showRole = p.role
        elseif myRole == "werewolf" and p.role == "werewolf" then
            showRole = "werewolf"
        end
        local voted = false
        if room.phase == "vote" and room.votes[p.lower] then voted = true end
        local acted = false
        if room.phase == "night" then
            if p.role == "werewolf" and room.night.wolfTargets[p.lower] then acted = true
            elseif p.role == "seer" and room.night.seerTarget then acted = true
            elseif p.role == "doctor" and room.night.doctorTarget then acted = true end
        end
        players[#players + 1] = {
            name = p.username,
            alive = p.alive,
            isBot = (p.isBot == true),
            role = showRole,
            roleLabel = showRole and (ROLE_INFO[showRole] and ROLE_INFO[showRole].label or showRole) or nil,
            voted = voted,
            acted = acted,
            isMe = (p.lower == vLower),
        }
    end

    local voteCounts = {}
    if room.phase == "vote" or room.phase == "day" then
        for _, tgt in pairs(room.votes or {}) do
            voteCounts[tgt] = (voteCounts[tgt] or 0) + 1
        end
    end

    local myActionDone = false
    local myTarget = nil
    if me and me.alive then
        if room.phase == "night" then
            if me.role == "werewolf" then
                myTarget = room.night.wolfTargets[me.lower]
                myActionDone = (myTarget ~= nil)
            elseif me.role == "seer" then
                myTarget = room.night.seerTarget
                myActionDone = (myTarget ~= nil)
            elseif me.role == "doctor" then
                myTarget = room.night.doctorTarget
                myActionDone = (myTarget ~= nil)
            else
                myActionDone = true
            end
        elseif room.phase == "vote" then
            myTarget = room.votes[me.lower]
            myActionDone = (myTarget ~= nil)
        elseif room.phase == "hunter_shot" and room.pendingHunter == me.lower then
            myActionDone = false
        end
    end

    local timeLeft = 0
    if room.phaseEndsAt and room.phaseEndsAt > 0 then
        timeLeft = math.max(0, room.phaseEndsAt - nowSec())
    end

    local rInfo = myRole and ROLE_INFO[myRole] or nil
    local logCopy = {}
    for i = 1, #room.log do logCopy[i] = room.log[i] end

    local seerNotes = {}
    if me and me.seerResults then
        for i = 1, #me.seerResults do seerNotes[i] = me.seerResults[i] end
    end

    return {
        roomID = room.id,
        name = room.name,
        host = room.host,
        phase = room.phase,
        day = room.day,
        timeLeft = timeLeft,
        headline = room.headline or "",
        winner = room.winner,
        pendingHunter = room.pendingHunterName,
        myRole = myRole,
        myRoleLabel = rInfo and rInfo.label or "",
        myRoleDesc = rInfo and rInfo.desc or "",
        myTeam = rInfo and rInfo.team or "",
        myAlive = me and me.alive or false,
        myActionDone = myActionDone,
        myTarget = myTarget,
        lastProtect = me and me.lastProtect or nil,
        seerNotes = seerNotes,
        players = players,
        voteCounts = voteCounts,
        log = logCopy,
    }
end

local function broadcastRoom(room, sessions, ops)
    if not ops or not ops.sendToSession then return end
    local pool = (sessions and sessions.byId) or sessions or {}
    for _, sess in pairs(pool) do
        if type(sess) == "table" and sess.connected then
            local p = findPlayer(room, tostring(sess.username or ""):lower())
            if p and not p.isBot then
                local snap = buildSnapshotFor(room, sess.username)
                ops.sendToSession(sess, Protocol.makeEnvelope("wolf_state", snap, { success = true }))
            end
        end
    end
end

local function killPlayer(room, targetPlayer, cause)
    if not targetPlayer or not targetPlayer.alive then return false end
    targetPlayer.alive = false
    local rLabel = ROLE_INFO[targetPlayer.role] and ROLE_INFO[targetPlayer.role].label or targetPlayer.role
    addLog(room, targetPlayer.username .. " (" .. rLabel .. ") " .. cause)
    if targetPlayer.role == "hunter" then
        room.pendingHunter = targetPlayer.lower
        room.pendingHunterName = targetPlayer.username
        room.afterHunterPhase = room.phase
    end
    return true
end

local function enterNight(room)
    room.day = room.day + 1
    room.phase = "night"
    room.phaseEndsAt = nowSec() + 35
    room.votes = {}
    room.night = { wolfTargets = {}, seerTarget = nil, doctorTarget = nil }
    room.headline = "Night " .. tostring(room.day) .. " falls. Roles act!"
    addLog(room, "--- Night " .. tostring(room.day) .. " ---")
end

local function enterDay(room, summary)
    room.phase = "day"
    room.phaseEndsAt = nowSec() + 18
    room.votes = {}
    room.headline = summary or ("Day " .. tostring(room.day) .. ": Discuss!")
end

local function enterVote(room)
    room.phase = "vote"
    room.phaseEndsAt = nowSec() + 35
    room.votes = {}
    room.headline = "Vote who to eliminate (or SKIP)."
    addLog(room, "Voting opened.")
end

local function runBotNightActions(room)
    local alive = alivePlayers(room)
    for i = 1, #alive do
        local bot = alive[i]
        if bot.isBot then
            local cands = {}
            for j = 1, #alive do
                local t = alive[j]
                if t.lower ~= bot.lower then
                    if bot.role == "werewolf" then
                        if t.role ~= "werewolf" then cands[#cands + 1] = t end
                    elseif bot.role == "doctor" then
                        if t.lower ~= bot.lastProtect then cands[#cands + 1] = t end
                    else
                        cands[#cands + 1] = t
                    end
                end
            end
            if #cands > 0 then
                local pick = cands[math.random(1, #cands)]
                if bot.role == "werewolf" and not room.night.wolfTargets[bot.lower] then
                    room.night.wolfTargets[bot.lower] = pick.lower
                elseif bot.role == "seer" and not room.night.seerTarget then
                    room.night.seerTarget = pick.lower
                    local res = (pick.role == "werewolf") and "WOLF!" or "Town"
                    bot.seerResults[#bot.seerResults + 1] = { name = pick.username, result = res }
                elseif bot.role == "doctor" and not room.night.doctorTarget then
                    room.night.doctorTarget = pick.lower
                end
            end
        end
    end
end

local function runBotVotes(room)
    local alive = alivePlayers(room)
    for i = 1, #alive do
        local bot = alive[i]
        if bot.isBot and not room.votes[bot.lower] then
            local pick = nil
            if bot.role == "seer" then
                for k = 1, #(bot.seerResults or {}) do
                    local sr = bot.seerResults[k]
                    if sr.result == "WOLF!" then
                        local tp = findPlayer(room, sr.name:lower())
                        if tp and tp.alive then pick = tp.lower; break end
                    end
                end
            end
            if not pick then
                local cands = {}
                for j = 1, #alive do
                    local t = alive[j]
                    if t.lower ~= bot.lower and (bot.role ~= "werewolf" or t.role ~= "werewolf") then
                        cands[#cands + 1] = t
                    end
                end
                if #cands > 0 and math.random(1, 10) <= 8 then
                    pick = cands[math.random(1, #cands)].lower
                else
                    pick = "skip"
                end
            end
            room.votes[bot.lower] = pick
        end
    end
end

local function allNightDone(room)
    local alive = alivePlayers(room)
    for i = 1, #alive do
        local p = alive[i]
        if not p.isBot then
            if p.role == "werewolf" and not room.night.wolfTargets[p.lower] then return false end
            if p.role == "seer" and not room.night.seerTarget then return false end
            if p.role == "doctor" and not room.night.doctorTarget then return false end
        end
    end
    return true
end

local function allVotesDone(room)
    local alive = alivePlayers(room)
    for i = 1, #alive do
        local p = alive[i]
        if not p.isBot and not room.votes[p.lower] then return false end
    end
    return true
end

local function resolveNight(room)
    runBotNightActions(room)
    -- Tally wolf target
    local tally = {}
    local bestTgt, bestCnt = nil, 0
    for _, tgt in pairs(room.night.wolfTargets or {}) do
        tally[tgt] = (tally[tgt] or 0) + 1
        if tally[tgt] > bestCnt then bestCnt = tally[tgt]; bestTgt = tgt end
    end
    local docTgt = room.night.doctorTarget
    for i = 1, #room.players do
        if room.players[i].role == "doctor" and room.players[i].alive then
            room.players[i].lastProtect = docTgt
        end
    end

    local msg = "A quiet night. No one died."
    if bestTgt and bestTgt ~= docTgt then
        local victim = findPlayer(room, bestTgt)
        if victim and victim.alive then
            killPlayer(room, victim, "was attacked by wolves!")
            msg = victim.username .. " was eliminated overnight!"
        end
    elseif bestTgt and bestTgt == docTgt then
        addLog(room, "Doctor saved someone last night!")
        msg = "Doctor saved the target!"
    end

    if room.pendingHunter then
        local hp = findPlayer(room, room.pendingHunter)
        if hp and hp.isBot then
            local alive = alivePlayers(room)
            if #alive > 0 then
                local shot = alive[math.random(1, #alive)]
                killPlayer(room, shot, "was shot by Hunter " .. hp.username .. "!")
                msg = msg .. " Hunter shot " .. shot.username .. "!"
            end
            room.pendingHunter = nil; room.pendingHunterName = nil
        else
            room.phase = "hunter_shot"
            room.phaseEndsAt = nowSec() + 25
            room.afterHunterPhase = "day"
            room.headline = room.pendingHunterName .. " (Hunter): pick a target!"
            return
        end
    end
    if checkWin(room) then return end
    enterDay(room, msg)
end

local function resolveVote(room)
    runBotVotes(room)
    local counts = {}
    local best, bestN, tie = nil, 0, false
    for _, tgt in pairs(room.votes or {}) do
        counts[tgt] = (counts[tgt] or 0) + 1
    end
    for tgt, n in pairs(counts) do
        if n > bestN then
            best = tgt; bestN = n; tie = false
        elseif n == bestN then
            tie = true
        end
    end

    local msg = "Vote tied - no one eliminated."
    if best and not tie and best ~= "skip" then
        local vp = findPlayer(room, best)
        if vp and vp.alive then
            killPlayer(room, vp, "was voted out (" .. bestN .. " votes).")
            msg = vp.username .. " was voted out!"
        end
    elseif best == "skip" and not tie then
        msg = "Town skipped the vote."
    end

    if room.pendingHunter then
        local hp = findPlayer(room, room.pendingHunter)
        if hp and hp.isBot then
            local alive = alivePlayers(room)
            if #alive > 0 then
                local shot = alive[math.random(1, #alive)]
                killPlayer(room, shot, "was shot by Hunter " .. hp.username .. "!")
                msg = msg .. " Hunter shot " .. shot.username .. "!"
            end
            room.pendingHunter = nil; room.pendingHunterName = nil
        else
            room.phase = "hunter_shot"
            room.phaseEndsAt = nowSec() + 25
            room.afterHunterPhase = "night"
            room.headline = room.pendingHunterName .. " (Hunter): pick a target!"
            return
        end
    end
    if checkWin(room) then return end
    enterNight(room)
    room.headline = msg .. " Night " .. tostring(room.day) .. " begins."
end

function Werewolf.tick(state, nowEpoch, sessions, ops)
    local t = nowSec()
    for id, room in pairs(state.rooms) do
        if #room.players == 0 then
            state.rooms[id] = nil
        elseif room.phase ~= "lobby" and room.phase ~= "ended" and room.phaseEndsAt and t >= room.phaseEndsAt then
            if room.phase == "night" then
                resolveNight(room)
            elseif room.phase == "day" then
                enterVote(room)
            elseif room.phase == "vote" then
                resolveVote(room)
            elseif room.phase == "hunter_shot" then
                room.pendingHunter = nil; room.pendingHunterName = nil
                if not checkWin(room) then
                    if room.afterHunterPhase == "night" then enterNight(room) else enterDay(room, "Day resumes!") end
                end
            end
            broadcastRoom(room, sessions, ops)
        end
    end
end

function Werewolf.leavePlayer(state, username, sessions, ops)
    local room, p, idx = nil, nil, nil
    local uLower = tostring(username or ""):lower()
    for id, r in pairs(state.rooms) do
        local fp, fi = findPlayer(r, uLower)
        if fp then room = r; p = fp; idx = fi; break end
    end
    if not room then return end
    if room.phase == "lobby" or room.phase == "ended" then
        table.remove(room.players, idx)
        if room.host:lower() == uLower then
            local nextHost = nil
            for i = 1, #room.players do if not room.players[i].isBot then nextHost = room.players[i].username; break end end
            room.host = nextHost or ""
        end
    else
        p.alive = false
        p.isBot = true
        addLog(room, p.username .. " left the village.")
        checkWin(room)
    end
    local humans = 0
    for i = 1, #room.players do if not room.players[i].isBot then humans = humans + 1 end end
    if humans == 0 then
        state.rooms[room.id] = nil
    else
        broadcastRoom(room, sessions, ops)
    end
end

function Werewolf.handleMessage(state, senderID, session, msg, sessions, ops)
    local mtype = msg.type
    local p = msg.payload or {}
    local user = session.username
    local uLower = user:lower()

    if mtype == "wolf_list" then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_rooms", {
            rooms = buildPublicRoomList(state),
        }, { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "wolf_create" then
        Werewolf.leavePlayer(state, user, sessions, ops)
        local id = "W" .. tostring(state.nextRoom)
        state.nextRoom = state.nextRoom + 1
        local room = {
            id = id,
            name = tostring(p.name or (user .. "'s Village")):sub(1, 18),
            host = user,
            phase = "lobby",
            day = 0,
            maxPlayers = 10,
            players = {
                { username = user, lower = uLower, isBot = false, alive = true, role = nil, seerResults = {} },
            },
            votes = {},
            night = { wolfTargets = {}, seerTarget = nil, doctorTarget = nil },
            log = { "Village created by " .. user },
            headline = "Add bots or friends, then START!",
        }
        state.rooms[id] = room
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_state", buildSnapshotFor(room, user), { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "wolf_join" then
        local room = getRoom(state, p.roomID)
        if not room then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_error", { message = "Room not found" }, { requestID = msg.requestID, success = false }))
            return
        end
        if not findPlayer(room, uLower) then
            if room.phase ~= "lobby" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_error", { message = "Game in progress" }, { requestID = msg.requestID, success = false }))
                return
            end
            if #room.players >= room.maxPlayers then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_error", { message = "Room is full" }, { requestID = msg.requestID, success = false }))
                return
            end
            Werewolf.leavePlayer(state, user, sessions, ops)
            room.players[#room.players + 1] = { username = user, lower = uLower, isBot = false, alive = true, role = nil, seerResults = {} }
            addLog(room, user .. " joined.")
        end
        broadcastRoom(room, sessions, ops)
        return
    end

    local room, me = findPlayerByUser(state, user)
    if not room then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_error", { message = "Not in a village" }, { requestID = msg.requestID, success = false }))
        return
    end

    if mtype == "wolf_leave" then
        Werewolf.leavePlayer(state, user, sessions, ops)
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wolf_rooms", { rooms = buildPublicRoomList(state) }, { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "wolf_add_bot" and room.phase == "lobby" and #room.players < room.maxPlayers then
        local bName = "Bot" .. tostring(#room.players + 1)
        for i = 1, #BOT_NAMES do
            local cand = BOT_NAMES[i] .. "Bot"
            if not findPlayer(room, cand:lower()) then bName = cand; break end
        end
        room.players[#room.players + 1] = { username = bName, lower = bName:lower(), isBot = true, alive = true, seerResults = {} }
        addLog(room, bName .. " joined (AI).")
        broadcastRoom(room, sessions, ops)
        return
    end

    if mtype == "wolf_rem_bot" and room.phase == "lobby" then
        for i = #room.players, 1, -1 do
            if room.players[i].isBot then
                addLog(room, room.players[i].username .. " removed.")
                table.remove(room.players, i)
                break
            end
        end
        broadcastRoom(room, sessions, ops)
        return
    end

    if mtype == "wolf_start" and (room.phase == "lobby" or room.phase == "ended") then
        -- Auto-pad with bots if under 4 players so anyone can play instantly
        while #room.players < 4 do
            local bName = BOT_NAMES[(#room.players % #BOT_NAMES) + 1] .. "Bot"
            if findPlayer(room, bName:lower()) then bName = "Bot" .. tostring(#room.players + 1) end
            room.players[#room.players + 1] = { username = bName, lower = bName:lower(), isBot = true, alive = true, seerResults = {} }
        end
        room.day = 0
        room.winner = nil
        room.pendingHunter = nil; room.pendingHunterName = nil
        room.log = { "Roles dealt! Keep yours secret." }
        assignRoles(room)
        enterNight(room)
        broadcastRoom(room, sessions, ops)
        return
    end

    if mtype == "wolf_act" and me and me.alive then
        local targetName = tostring(p.target or "")
        local tLower = targetName:lower()
        if room.phase == "night" then
            local tp = findPlayer(room, tLower)
            if not tp or not tp.alive then return end
            if me.role == "werewolf" then
                if tp.role == "werewolf" then return end
                room.night.wolfTargets[me.lower] = tp.lower
                if allNightDone(room) then resolveNight(room) end
            elseif me.role == "seer" then
                if tp.lower == me.lower or room.night.seerTarget then return end
                room.night.seerTarget = tp.lower
                local res = (tp.role == "werewolf") and "WOLF!" or "Town"
                me.seerResults[#me.seerResults + 1] = { name = tp.username, result = res }
                addLog(room, "You inspected someone...")
                if allNightDone(room) then resolveNight(room) end
            elseif me.role == "doctor" then
                if tp.lower == me.lastProtect then return end
                room.night.doctorTarget = tp.lower
                if allNightDone(room) then resolveNight(room) end
            end
            broadcastRoom(room, sessions, ops)
            return
        elseif room.phase == "day" and p.skipDay then
            enterVote(room)
            broadcastRoom(room, sessions, ops)
            return
        elseif room.phase == "vote" then
            if tLower == "skip" then
                room.votes[me.lower] = "skip"
            else
                local tp = findPlayer(room, tLower)
                if not tp or not tp.alive or tp.lower == me.lower then return end
                room.votes[me.lower] = tp.lower
            end
            if allVotesDone(room) then resolveVote(room) end
            broadcastRoom(room, sessions, ops)
            return
        end
    end

    if mtype == "wolf_hunter" and room.phase == "hunter_shot" and room.pendingHunter == uLower then
        local tp = findPlayer(room, tostring(p.target or ""):lower())
        if tp and tp.alive and tp.lower ~= uLower then
            killPlayer(room, tp, "was shot by Hunter " .. user .. "!")
            room.pendingHunter = nil; room.pendingHunterName = nil
            if not checkWin(room) then
                if room.afterHunterPhase == "night" then enterNight(room) else enterDay(room, "Hunter shot " .. tp.username .. "!") end
            end
            broadcastRoom(room, sessions, ops)
        end
        return
    end

    if mtype == "wolf_say" and room.phase ~= "ended" then
        local text = tostring(p.text or ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32)
        if text ~= "" then
            addLog(room, user:sub(1, 6) .. ": " .. text)
            broadcastRoom(room, sessions, ops)
        end
    end
end

return Werewolf
