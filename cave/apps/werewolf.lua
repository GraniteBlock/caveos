-- cave/apps/werewolf.lua
-- CaveOS Werewolf client (26x20 Pocket + 51x19 CaveDesktop responsive).
-- Private role secrecy toggle [H], Night/Day/Vote phases, bot fill, chat & hunter revenge.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")

local WerewolfApp = {}

local function writePad(y, text, fg, bg, w)
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function phaseColors(phase)
    if phase == "night" then return colors.blue, colors.white
    elseif phase == "vote" then return colors.red, colors.white
    elseif phase == "day" then return colors.orange, colors.black
    elseif phase == "hunter_shot" then return colors.purple, colors.yellow
    elseif phase == "ended" then return colors.lime, colors.black
    else return colors.cyan, colors.black end
end

local function roleColor(role)
    if role == "werewolf" then return colors.red
    elseif role == "seer" then return colors.lightBlue
    elseif role == "doctor" then return colors.lime
    elseif role == "hunter" then return colors.orange
    else return colors.white end
end

function WerewolfApp.run(settings, theme)
    local net = ClientNet.new()
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " Werewolf", colors.white, colors.red, w)
    writePad(3, " Connecting to Hub...", theme.interface.muted, theme.interface.background, w)
    if not ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken) then
        writePad(5, " Hub offline!", colors.red, theme.interface.background, w)
        writePad(h, " Press any key...", colors.white, colors.gray, w)
        Storage.waitAnyKey(); return
    end

    local rooms = {}
    local snap = nil
    local cursor = 1
    local hideRole = false
    local tab = "players" -- "players" | "log"
    local status = ""

    ClientNet.send(net, "wolf_list", {})
    local hbTimer = os.startTimer(config.network.heartbeatInterval)
    local uiTimer = os.startTimer(1)

    local function draw()
        w, h = term.getSize()
        term.setBackgroundColor(colors.black); term.clear()

        if not snap then
            writePad(1, " Werewolf  [Villages]", colors.white, colors.red, w)
            writePad(2, " Private phone party game", colors.yellow, colors.gray, w)
            if #rooms == 0 then
                writePad(5, " No open villages yet.", colors.lightGray, colors.black, w)
                writePad(7, " Tap [N] to host one!", colors.lime, colors.black, w)
                writePad(8, " (Auto-fills with bots!)", colors.gray, colors.black, w)
            else
                for i = 1, math.min(#rooms, h - 6) do
                    local r = rooms[i]
                    local sel = (i == cursor)
                    local line = string.format("%s%s (%d/%d) %s", sel and ">" or " ", r.name:sub(1, w - 14), r.players, r.maxPlayers, r.phase:sub(1, 4):upper())
                    writePad(3 + i, line, sel and colors.black or colors.white, sel and colors.lime or colors.black, w)
                end
            end
            if status ~= "" then writePad(h - 2, " " .. status, colors.yellow, colors.black, w) end
            writePad(h - 1, " [N] New   [R] Refresh", colors.black, colors.lime, w)
            writePad(h, " [Ent]Join        [Q]Back", colors.white, colors.gray, w)
            return
        end

        local hdrBg, hdrFg = phaseColors(snap.phase)
        local tStr = (snap.timeLeft and snap.timeLeft > 0) and (" " .. tostring(snap.timeLeft) .. "s") or ""
        local title = string.format(" %s D%d%s", snap.phase:upper(), snap.day or 0, tStr)
        writePad(1, title, hdrFg, hdrBg, w)

        if snap.phase == "lobby" then
            writePad(2, " " .. snap.name .. " (" .. #snap.players .. "/10)", colors.yellow, colors.gray, w)
        elseif hideRole then
            writePad(2, " ROLE: [HIDDEN] [H]Peek", colors.lightGray, colors.gray, w)
        else
            local aliveTag = snap.myAlive and "" or " (DEAD)"
            writePad(2, " " .. (snap.myRoleLabel or "?") .. aliveTag .. " [H]Hide", roleColor(snap.myRole), colors.gray, w)
        end

        writePad(3, " " .. tostring(snap.headline or ""):sub(1, w - 2), colors.yellow, colors.black, w)

        if tab == "log" then
            local logs = snap.log or {}
            local showMax = h - 6
            local startI = math.max(1, #logs - showMax + 1)
            for i = startI, #logs do
                writePad(4 + (i - startI), " " .. logs[i]:sub(1, w - 2), colors.lightGray, colors.black, w)
            end
            if snap.seerNotes and #snap.seerNotes > 0 and not hideRole then
                local lastN = snap.seerNotes[#snap.seerNotes]
                writePad(h - 3, " Seer: " .. lastN.name .. "=" .. lastN.result, colors.lightBlue, colors.black, w)
            end
        else
            local list = snap.players or {}
            local listRows = h - 6
            local topIdx = math.max(1, cursor - listRows + 1)
            local y = 4
            for i = topIdx, math.min(#list, topIdx + listRows - 1) do
                local pl = list[i]
                local sel = (i == cursor)
                local tag = ""
                if not pl.alive then
                    tag = "X " .. (pl.roleLabel and pl.roleLabel:sub(1, 4) or "DEAD")
                elseif snap.phase == "vote" then
                    local vc = snap.voteCounts and snap.voteCounts[pl.name:lower()] or 0
                    tag = (pl.voted and "V" or ".") .. (vc > 0 and ("(" .. vc .. ")") or "")
                elseif snap.phase == "night" and pl.acted then
                    tag = "*"
                elseif pl.roleLabel and not hideRole then
                    tag = pl.roleLabel:sub(1, 4)
                end
                local nm = pl.name:sub(1, math.max(6, w - 10))
                local line = string.format("%s%-*s %s", sel and ">" or " ", math.max(6, w - 10), nm, tag)
                local fg = sel and colors.black or (pl.alive and colors.white or colors.gray)
                local bg = sel and colors.lime or (pl.role == "werewolf" and not hideRole and colors.brown or colors.black)
                writePad(y, line, fg, bg, w)
                y = y + 1
            end
            if snap.phase == "night" and not hideRole and snap.myRoleDesc and snap.myRoleDesc ~= "" then
                writePad(h - 3, " " .. snap.myRoleDesc:sub(1, w - 2), colors.lightBlue, colors.black, w)
            end
        end

        if snap.phase == "lobby" then
            writePad(h - 2, " [+]Bot [-]Bot [C]Chat", colors.white, colors.gray, w)
            writePad(h - 1, " [S] START GAME (min 4)", colors.black, colors.lime, w)
            writePad(h, " [L]Log           [Q]Exit", colors.white, colors.gray, w)
        elseif snap.phase == "ended" then
            writePad(h - 2, " [L]Log  " .. (snap.winner == "town" and "TOWN WON!" or "WOLVES WON!"), colors.yellow, colors.black, w)
            writePad(h - 1, " [S] PLAY AGAIN", colors.black, colors.lime, w)
            writePad(h, " [Q] Back to Villages", colors.white, colors.gray, w)
        elseif snap.phase == "hunter_shot" then
            writePad(h - 1, " [Ent] Shoot target", colors.yellow, colors.purple, w)
            writePad(h, " [L]Log [H]Role   [Q]Exit", colors.white, colors.gray, w)
        elseif snap.phase == "vote" then
            writePad(h - 2, " [Ent]Vote  [K]Skip Vote", colors.white, colors.red, w)
            writePad(h - 1, " [C]Chat  [L]Log  [H]Role", colors.black, colors.yellow, w)
            writePad(h, " Up/Dn/Tap        [Q]Exit", colors.white, colors.gray, w)
        elseif snap.phase == "day" then
            writePad(h - 2, " [V] Start Vote Now", colors.black, colors.orange, w)
            writePad(h - 1, " [C]Chat  [L]Log  [H]Role", colors.black, colors.yellow, w)
            writePad(h, " Discuss!         [Q]Exit", colors.white, colors.gray, w)
        else
            local actLbl = snap.myActionDone and " Night action saved!" or (snap.myRole == "villager" and " Sleep tight..." or " [Ent] Pick target")
            writePad(h - 2, actLbl, colors.white, colors.blue, w)
            writePad(h - 1, " [C]Chat  [L]Log  [H]Role", colors.black, colors.yellow, w)
            writePad(h, " Up/Dn/Tap        [Q]Exit", colors.white, colors.gray, w)
        end
    end

    local function doPromptChat()
        Notify.setInputBusy(true)
        writePad(h, " Say: ", colors.black, colors.yellow, w)
        term.setCursorPos(7, h); term.setBackgroundColor(colors.yellow); term.setTextColor(colors.black)
        term.setCursorBlink(true)
        local txt = read()
        term.setCursorBlink(false)
        Notify.setInputBusy(false)
        if txt and txt ~= "" then ClientNet.send(net, "wolf_say", { text = txt }) end
    end

    while true do
        draw()
        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "timer" and a == uiTimer then
            if snap and snap.timeLeft and snap.timeLeft > 0 then
                snap.timeLeft = math.max(0, snap.timeLeft - 1)
            end
            uiTimer = os.startTimer(1)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "wolf_rooms" and b.payload then
                rooms = b.payload.rooms or {}
                if cursor > math.max(1, #rooms) then cursor = math.max(1, #rooms) end
            elseif b.type == "wolf_state" and b.payload then
                snap = b.payload
                status = ""
                if cursor > math.max(1, #(snap.players or {})) then cursor = math.max(1, #(snap.players or {})) end
            elseif b.type == "wolf_error" and b.payload then
                status = tostring(b.payload.message or "Error")
            end
        elseif ev == "char" then
            local ch = a:lower()
            if ch == "q" then
                if snap then ClientNet.send(net, "wolf_leave", {}); snap = nil; cursor = 1
                else ClientNet.disconnect(net); return end
            elseif not snap then
                if ch == "n" then ClientNet.send(net, "wolf_create", { name = settings.username .. "'s Village" })
                elseif ch == "r" then ClientNet.send(net, "wolf_list", {}); status = "Refreshed" end
            else
                if ch == "h" then hideRole = not hideRole
                elseif ch == "l" then tab = (tab == "players") and "log" or "players"
                elseif ch == "c" then doPromptChat()
                elseif ch == "s" and (snap.phase == "lobby" or snap.phase == "ended") then ClientNet.send(net, "wolf_start", {})
                elseif ch == "+" or ch == "=" then ClientNet.send(net, "wolf_add_bot", {})
                elseif ch == "-" then ClientNet.send(net, "wolf_rem_bot", {})
                elseif ch == "k" and snap.phase == "vote" then ClientNet.send(net, "wolf_act", { target = "skip" })
                elseif ch == "v" and snap.phase == "day" then ClientNet.send(net, "wolf_act", { skipDay = true }) end
            end
        elseif ev == "key" then
            if a == keys.escape then
                if snap then ClientNet.send(net, "wolf_leave", {}); snap = nil; cursor = 1
                else ClientNet.disconnect(net); return end
            elseif a == keys.up then
                local n = snap and #(snap.players or {}) or #rooms
                if n > 0 then cursor = (cursor > 1) and (cursor - 1) or n end
            elseif a == keys.down then
                local n = snap and #(snap.players or {}) or #rooms
                if n > 0 then cursor = (cursor < n) and (cursor + 1) or 1 end
            elseif a == keys.enter then
                if not snap then
                    if rooms[cursor] then ClientNet.send(net, "wolf_join", { roomID = rooms[cursor].id }) end
                else
                    local pl = (snap.players or {})[cursor]
                    if pl then
                        if snap.phase == "hunter_shot" then
                            ClientNet.send(net, "wolf_hunter", { target = pl.name })
                        elseif snap.phase == "night" or snap.phase == "vote" then
                            ClientNet.send(net, "wolf_act", { target = pl.name })
                        end
                    end
                end
            end
        elseif ev == "mouse_click" then
            local mx, my = b, c
            if not snap then
                if my == h - 1 then
                    if mx <= 11 then ClientNet.send(net, "wolf_create", { name = settings.username .. "'s Village" })
                    else ClientNet.send(net, "wolf_list", {}); status = "Refreshed" end
                elseif my == h then
                    if mx <= 10 and rooms[cursor] then ClientNet.send(net, "wolf_join", { roomID = rooms[cursor].id })
                    else ClientNet.disconnect(net); return end
                elseif my >= 4 and my < 4 + #rooms then
                    local idx = my - 3
                    if cursor == idx then ClientNet.send(net, "wolf_join", { roomID = rooms[idx].id }) else cursor = idx end
                end
            else
                if my == 2 then hideRole = not hideRole
                elseif my == h then
                    if mx <= 8 then tab = (tab == "players") and "log" or "players"
                    elseif mx >= w - 8 then ClientNet.send(net, "wolf_leave", {}); snap = nil; cursor = 1 end
                elseif my == h - 1 then
                    if snap.phase == "lobby" or snap.phase == "ended" then ClientNet.send(net, "wolf_start", {})
                    elseif mx <= 8 then doPromptChat()
                    elseif mx <= 16 then tab = (tab == "players") and "log" or "players"
                    else hideRole = not hideRole end
                elseif my == h - 2 then
                    if snap.phase == "lobby" then
                        if mx <= 7 then ClientNet.send(net, "wolf_add_bot", {})
                        elseif mx <= 14 then ClientNet.send(net, "wolf_rem_bot", {})
                        else doPromptChat() end
                    elseif snap.phase == "vote" then
                        if mx >= 12 then ClientNet.send(net, "wolf_act", { target = "skip" })
                        else
                            local pl = (snap.players or {})[cursor]
                            if pl then ClientNet.send(net, "wolf_act", { target = pl.name }) end
                        end
                    elseif snap.phase == "day" then
                        ClientNet.send(net, "wolf_act", { skipDay = true })
                    end
                elseif tab == "players" and my >= 4 and my <= h - 4 then
                    local list = snap.players or {}
                    local listRows = h - 6
                    local topIdx = math.max(1, cursor - listRows + 1)
                    local idx = topIdx + (my - 4)
                    if list[idx] then
                        if cursor == idx and (snap.phase == "night" or snap.phase == "vote" or snap.phase == "hunter_shot") then
                            if snap.phase == "hunter_shot" then ClientNet.send(net, "wolf_hunter", { target = list[idx].name })
                            else ClientNet.send(net, "wolf_act", { target = list[idx].name }) end
                        else cursor = idx end
                    end
                end
            end
        end
    end
end

return WerewolfApp
