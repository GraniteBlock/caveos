-- cave/games/wordle_ui.lua
-- 26x20 Daily Wordle + Infinite Wordle + Server Leaderboard client for CaveOS.
-- Uses ev=="char" for all A-Z input (all keyboard layouts / Y-Z safe) + tappable on-screen QWERTY.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Wordle = require("cave.shared.wordle")
local ClientNet = require("cave.chess.client_net")
local Crypto = require("cave.shared.crypto")

local WordleUI = {}

local function writeAt(x, y, text, fg, bg)
    term.setCursorPos(x, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    term.write(text)
end

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function evalColors(code, theme)
    if code == "G" then
        return colors.black, colors.lime
    elseif code == "Y" then
        return colors.black, colors.yellow
    elseif code == "X" then
        return colors.lightGray, colors.gray
    end
    return theme.interface.text, theme.interface.panel
end

local function keyColors(st)
    if st == "G" then
        return colors.black, colors.lime
    elseif st == "Y" then
        return colors.black, colors.yellow
    elseif st == "X" then
        return colors.lightGray, colors.gray
    end
    return colors.black, colors.lightGray
end

local ROW_1 = { "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P" }
local ROW_2 = { "A", "S", "D", "F", "G", "H", "J", "K", "L" }
local ROW_3 = { "Z", "X", "C", "V", "B", "N", "M" }

function WordleUI.run(settings, theme)
    local net = ClientNet.new()
    local mOk, mErr = ClientNet.ensureModem()
    if not mOk then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(4, " Craft Pocket+EnderModem", theme.interface.text, theme.interface.background)
        writePad(5, " together to attach it.", theme.interface.muted, theme.interface.background)
        if mErr then writePad(7, " " .. tostring(mErr), theme.interface.muted, theme.interface.background) end
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " Wordle", theme.interface.text, theme.interface.panel)
    writePad(3, " Connecting to Hub...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    local tab = "daily" -- "daily" | "infinite" | "ranks"
    local gameMode = "daily" -- "daily" | "infinite"
    local typed = ""
    local feedback = " Type word or tap keys"
    local feedbackIsErr = false
    local busy = false
    local sharedFlag = false

    local state = {
        mode = "daily",
        dayKey = Wordle.getDayKey(),
        dateLabel = Wordle.formatDate(),
        roundNumber = 1,
        guesses = {},
        status = "playing",
        answer = nil,
        stats = {},
        dailyLeaders = {},
        infLeaders = {},
    }

    local function requestState(mode)
        busy = true
        ClientNet.send(net, "wordle_state_request", { mode = mode })
    end

    local function switchTab(nextTab)
        tab = nextTab
        typed = ""
        feedbackIsErr = false
        sharedFlag = false
        if nextTab == "daily" or nextTab == "infinite" then
            gameMode = nextTab
            feedback = " Loading..."
            requestState(gameMode)
        else
            requestState(gameMode)
        end
    end

    local function submitGuess()
        if busy or tab == "ranks" then return end
        if state.status ~= "playing" then
            if tab == "infinite" then
                busy = true
                typed = ""
                sharedFlag = false
                feedbackIsErr = false
                feedback = " Loading next word..."
                ClientNet.send(net, "wordle_next", { mode = "infinite" })
            end
            return
        end
        local okW, cleanOrErr = Wordle.isValidGuess(typed)
        if not okW then
            feedbackIsErr = true
            feedback = " " .. tostring(cleanOrErr)
            return
        end
        busy = true
        feedbackIsErr = false
        feedback = " Checking..."
        ClientNet.send(net, "wordle_guess", { mode = tab, guess = cleanOrErr })
    end

    local function nextInfiniteWord()
        if busy or tab ~= "infinite" then return end
        busy = true
        typed = ""
        sharedFlag = false
        feedbackIsErr = false
        feedback = " New word..."
        ClientNet.send(net, "wordle_next", { mode = "infinite" })
    end

    local function shareResult()
        if state.status == "playing" or sharedFlag then return end
        local streakVal = (tab == "daily") and (state.stats and state.stats.dailyStreak) or (state.stats and state.stats.infStreak)
        local text = Wordle.formatShareText(tab, state.dateLabel, state.roundNumber, state.guesses or {}, state.status, streakVal)
        local ct = Crypto.encrypt(Crypto.globalRoomKeyHex(), text, "global")
        if ct then
            ClientNet.send(net, "msg_send", { threadID = "global", text = ct })
            sharedFlag = true
            feedbackIsErr = false
            feedback = " Shared to Everyone!"
        else
            feedbackIsErr = true
            feedback = " Encrypt error"
        end
    end

    local function drawHeader(w)
        writePad(1, "", theme.interface.text, theme.interface.panel)
        writeAt(1, 1, " Wordle", theme.interface.text, theme.interface.panel)
        writeAt(10, 1, "[D]", tab == "daily" and colors.black or theme.interface.muted, tab == "daily" and colors.lime or theme.interface.panel)
        writeAt(14, 1, "[I]", tab == "infinite" and colors.black or theme.interface.muted, tab == "infinite" and colors.cyan or theme.interface.panel)
        writeAt(18, 1, "[R]", tab == "ranks" and colors.black or theme.interface.muted, tab == "ranks" and colors.yellow or theme.interface.panel)
        writeAt(w - 3, 1, "[X]", colors.white, colors.red)

        local st = state.stats or {}
        if tab == "daily" then
            local left = " " .. tostring(state.dateLabel or "Today")
            local right = "Strk:" .. tostring(st.dailyStreak or 0)
            local gap = math.max(1, w - #left - #right - 1)
            writePad(2, left .. string.rep(" ", gap) .. right, theme.interface.accent, theme.interface.background)
        elseif tab == "infinite" then
            local left = " Inf #" .. tostring(state.roundNumber or 1)
            local right = "Strk:" .. tostring(st.infStreak or 0)
            local gap = math.max(1, w - #left - #right - 1)
            writePad(2, left .. string.rep(" ", gap) .. right, colors.cyan, theme.interface.background)
        else
            writePad(2, " Daily & Inf Streaks", theme.interface.accent, theme.interface.background)
        end
    end

    local function drawBoard()
        local guesses = state.guesses or {}
        local activeRow = #guesses + 1
        for r = 1, 6 do
            local y = 3 + r
            local entry = guesses[r]
            for c = 1, 5 do
                local x = 4 + (c - 1) * 4
                if entry then
                    local ch = tostring(entry.word or ""):sub(c, c)
                    local code = tostring(entry.eval or ""):sub(c, c)
                    local fg, bg = evalColors(code, theme)
                    writeAt(x, y, " " .. (ch ~= "" and ch or " ") .. " ", fg, bg)
                elseif r == activeRow and state.status == "playing" then
                    local ch = typed:sub(c, c)
                    local isCur = (c == math.min(5, #typed + 1)) and (#typed < 5)
                    local bg = isCur and theme.interface.accent or theme.interface.panel
                    local fg = isCur and colors.black or colors.white
                    writeAt(x, y, " " .. (ch ~= "" and ch or "_") .. " ", fg, bg)
                else
                    writeAt(x, y, "   ", colors.lightGray, colors.gray)
                end
            end
        end

        local msgColor = feedbackIsErr and theme.interface.error or theme.interface.text
        if state.status == "won" then
            msgColor = colors.lime
        elseif state.status == "lost" then
            msgColor = theme.interface.warning
        end
        writePad(10, feedback, msgColor, theme.interface.background)

        local ks = Wordle.computeKeyboard(guesses)
        for i = 1, #ROW_1 do
            local ch = ROW_1[i]
            local fg, bg = keyColors(ks[ch])
            writeAt(4 + (i - 1) * 2, 13, ch, fg, bg)
        end
        for i = 1, #ROW_2 do
            local ch = ROW_2[i]
            local fg, bg = keyColors(ks[ch])
            writeAt(5 + (i - 1) * 2, 15, ch, fg, bg)
        end
        writeAt(2, 17, "ENT", colors.black, colors.lime)
        for i = 1, #ROW_3 do
            local ch = ROW_3[i]
            local fg, bg = keyColors(ks[ch])
            writeAt(6 + (i - 1) * 2, 17, ch, fg, bg)
        end
        writeAt(21, 17, "DEL", colors.white, colors.red)

        if state.status ~= "playing" then
            if tab == "infinite" then
                writePad(19, "", theme.interface.text, theme.interface.background)
                writeAt(2, 19, "[Next Word]", colors.black, colors.cyan)
                writeAt(15, 19, sharedFlag and "[Shared]" or "[Share]", colors.black, sharedFlag and colors.gray or colors.lime)
            else
                writePad(19, "", theme.interface.text, theme.interface.background)
                writeAt(2, 19, sharedFlag and "[Shared]" or "[Share]", colors.black, sharedFlag and colors.gray or colors.lime)
                writeAt(14, 19, "[Play Inf]", colors.black, colors.cyan)
            end
        elseif tab == "infinite" then
            writePad(19, "", theme.interface.muted, theme.interface.background)
            writeAt(2, 19, "Type A-Z + Ent", theme.interface.muted, theme.interface.background)
            writeAt(18, 19, "[New]", colors.white, theme.interface.panel)
        else
            writePad(19, " Type A-Z + Enter to guess", theme.interface.muted, theme.interface.background)
        end
    end

    local function drawRanks(w)
        writePad(3, " Today (" .. tostring(state.dateLabel or "") .. ")", colors.lime, theme.interface.background)
        local dList = state.dailyLeaders or {}
        if #dList == 0 then
            writePad(4, "  No solves yet today.", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(5, #dList) do
                local item = dList[i]
                local score = item.won and (tostring(item.tries) .. "/6") or "X/6"
                local line = string.format("  %d. %-14s %s", i, tostring(item.username):sub(1, 14), score)
                writePad(3 + i, line, theme.interface.text, theme.interface.background)
            end
        end

        writePad(10, " Infinite Best Streaks", colors.cyan, theme.interface.background)
        local iList = state.infLeaders or {}
        if #iList == 0 then
            writePad(11, "  No Infinite wins yet.", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(6, #iList) do
                local item = iList[i]
                local line = string.format("  %d. %-12s %dS %dW", i, tostring(item.username):sub(1, 12), item.bestStreak or 0, item.wins or 0)
                writePad(10 + i, line, theme.interface.text, theme.interface.background)
            end
        end

        local st = state.stats or {}
        local statLine = string.format(" You: D=%dW I=%dW Best=%d", st.dailyWins or 0, st.infWins or 0, st.infBest or 0)
        writePad(19, statLine:sub(1, w), theme.interface.accent, theme.interface.background)
    end

    local function drawFooter()
        writePad(20, "", theme.interface.text, theme.interface.panel)
        writeAt(2, 20, "[Daily]", tab == "daily" and colors.black or theme.interface.text, tab == "daily" and colors.lime or theme.interface.panel)
        writeAt(11, 20, "[Inf]", tab == "infinite" and colors.black or theme.interface.text, tab == "infinite" and colors.cyan or theme.interface.panel)
        writeAt(18, 20, "[Ranks]", tab == "ranks" and colors.black or theme.interface.text, tab == "ranks" and colors.yellow or theme.interface.panel)
    end

    requestState("daily")
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    while true do
        local w = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        drawHeader(w)
        if tab == "ranks" then
            drawRanks(w)
        else
            drawBoard()
        end
        drawFooter()
        local okN, Notify = pcall(require, "cave.os.notify")
        if okN and Notify then Notify.drawBanner(term, theme) end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" then
                if b.type == "wordle_state" and b.payload then
                    busy = false
                    state = b.payload
                    if state.mode == "daily" or state.mode == "infinite" then
                        gameMode = state.mode
                    end
                    if tab ~= "ranks" then
                        typed = ""
                        if state.status == "won" then
                            feedbackIsErr = false
                            feedback = " Solved in " .. tostring(#(state.guesses or {})) .. "/6!"
                        elseif state.status == "lost" then
                            feedbackIsErr = false
                            feedback = " Answer: " .. tostring(state.answer or "?????")
                        elseif not feedbackIsErr then
                            feedback = " Type A-Z or tap keys"
                        end
                    end
                elseif b.type == "error" and b.payload then
                    busy = false
                    feedbackIsErr = true
                    feedback = " " .. tostring(b.payload.message or "Invalid guess")
                else
                    ClientNet.handleIncoming(net, a, b)
                end
            else
                ClientNet.handleIncoming(net, a, b)
            end
        elseif ev == "char" then
            local ch = tostring(a):upper()
            if ch:match("^[A-Z]$") then
                if tab ~= "ranks" and state.status == "playing" then
                    if #typed < 5 then
                        typed = typed .. ch
                        feedbackIsErr = false
                        feedback = " Type A-Z or tap keys"
                    end
                elseif tab == "infinite" and state.status ~= "playing" and ch == "N" then
                    nextInfiniteWord()
                elseif tab ~= "ranks" and state.status ~= "playing" and ch == "S" then
                    shareResult()
                elseif state.status ~= "playing" and ch == "Q" then
                    ClientNet.disconnect(net)
                    return
                end
            end
        elseif ev == "key" then
            if a == keys.escape then
                ClientNet.disconnect(net)
                return
            elseif a == keys.tab then
                if tab == "daily" then
                    switchTab("infinite")
                elseif tab == "infinite" then
                    switchTab("ranks")
                else
                    switchTab("daily")
                end
            elseif a == keys.backspace then
                if tab ~= "ranks" and state.status == "playing" and #typed > 0 then
                    typed = typed:sub(1, #typed - 1)
                    feedbackIsErr = false
                end
            elseif a == keys.enter then
                submitGuess()
            end
        elseif ev == "mouse_click" then
            if okN and Notify and Notify.handleClick(b, c, w) then
                -- Banner dismissed
            elseif c == 1 then
                if b >= 10 and b <= 13 then switchTab("daily")
                elseif b >= 14 and b <= 17 then switchTab("infinite")
                elseif b >= 18 and b <= 21 then switchTab("ranks")
                elseif b >= w - 4 then ClientNet.disconnect(net); return end
            elseif c == 20 then
                if b <= 9 then switchTab("daily")
                elseif b <= 16 then switchTab("infinite")
                else switchTab("ranks") end
            elseif tab ~= "ranks" then
                if c == 13 and b >= 4 and b <= 23 and state.status == "playing" then
                    local idx = math.floor((b - 4) / 2) + 1
                    if ROW_1[idx] and #typed < 5 then typed = typed .. ROW_1[idx]; feedbackIsErr = false end
                elseif c == 15 and b >= 5 and b <= 22 and state.status == "playing" then
                    local idx = math.floor((b - 5) / 2) + 1
                    if ROW_2[idx] and #typed < 5 then typed = typed .. ROW_2[idx]; feedbackIsErr = false end
                elseif c == 17 then
                    if b >= 2 and b <= 5 then
                        submitGuess()
                    elseif b >= 6 and b <= 19 and state.status == "playing" then
                        local idx = math.floor((b - 6) / 2) + 1
                        if ROW_3[idx] and #typed < 5 then typed = typed .. ROW_3[idx]; feedbackIsErr = false end
                    elseif b >= 20 and b <= 25 and state.status == "playing" and #typed > 0 then
                        typed = typed:sub(1, #typed - 1)
                        feedbackIsErr = false
                    end
                elseif c == 19 then
                    if state.status ~= "playing" then
                        if tab == "infinite" then
                            if b <= 13 then nextInfiniteWord() else shareResult() end
                        else
                            if b <= 11 then shareResult() else switchTab("infinite") end
                        end
                    elseif tab == "infinite" and b >= 17 then
                        nextInfiniteWord()
                    end
                end
            end
        end
    end
end

return WordleUI
