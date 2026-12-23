-- cave/server/console.lua
-- Clean, minimal operator console for the Home Server Hub (and optional attached monitor).

local config = require("cave.shared.config")

local Console = {}

local function writeLine(target, y, text, fg, bg)
    local w = target.getSize()
    if bg then target.setBackgroundColor(bg) end
    if fg then target.setTextColor(fg) end
    target.setCursorPos(1, y)
    local s = tostring(text or "")
    if #s > w then
        s = s:sub(1, w)
    else
        s = s .. string.rep(" ", w - #s)
    end
    target.write(s)
end

function Console.draw(target, state)
    if not target then return end
    local w, h = target.getSize()
    local isCol = target.isColor and target.isColor()

    local bg = colors.black
    local barBg = isCol and colors.gray or colors.white
    local barFg = isCol and colors.white or colors.black
    local tabBg = isCol and colors.black or colors.black
    local fg = colors.white
    local dim = isCol and colors.lightGray or colors.white
    local okCol = isCol and colors.lime or colors.white
    local warnCol = isCol and colors.orange or colors.white
    local errCol = isCol and colors.red or colors.white
    local accentCol = isCol and colors.cyan or colors.white
    local goldCol = isCol and colors.yellow or colors.white

    target.setBackgroundColor(bg)
    target.clear()

    local maintTag = state.maintenance and " [MAINT]" or ""
    local expTag = state.expEnabled and " [EXP:ON]" or ""
    local title = " CaveCorp Hub  |  " .. config.network.serverDisplayName .. " #" .. tostring(state.computerID) .. maintTag .. expTag
    writeLine(target, 1, title, state.maintenance and colors.white or colors.black, state.maintenance and errCol or goldCol)

    -- Tab bar (row 2)
    local view = state.view or "lobbies"
    local tabs = {
        { id = "lobbies", label = "1:Lob" },
        { id = "players", label = "2:Ply" },
        { id = "chats", label = "3:Chat" },
        { id = "gps", label = "4:GPS" },
        { id = "exp", label = "5:Exp" },
    }
    target.setCursorPos(1, 2)
    target.setBackgroundColor(isCol and colors.gray or colors.black)
    target.write(string.rep(" ", w))
    local tx = 2
    for i = 1, #tabs do
        local tb = tabs[i]
        local active = (tb.id == view)
        if tx + #tb.label + 1 <= w then
            target.setCursorPos(tx, 2)
            target.setBackgroundColor(active and accentCol or (isCol and colors.gray or tabBg))
            target.setTextColor(active and colors.black or fg)
            target.write(" " .. tb.label .. " ")
            tx = tx + #tb.label + 3
        end
    end

    local divLine = " " .. string.rep("-", math.max(4, w - 2))
    local y = 3
    if state.statusBanner and state.statusBanner ~= "" then
        writeLine(target, y, " * " .. tostring(state.statusBanner), goldCol, bg)
        y = y + 1
    end

    if view == "players" then
        local list = state.players or {}
        local sel = state.playerCursor or 1
        local hdr = string.format(" PLAYERS (%d)  |  Owner: %s", #list, tostring(state.ownerUsername or "Granite"))
        writeLine(target, y, hdr, okCol, bg)
        y = y + 1
        writeLine(target, y, divLine, dim, bg)
        y = y + 1
        local maxRows = math.max(1, h - y - 1)
        local startIdx = math.max(1, sel - math.floor(maxRows / 2))
        if startIdx + maxRows - 1 > #list then
            startIdx = math.max(1, #list - maxRows + 1)
        end
        if #list == 0 then
            writeLine(target, y, "  No registered players yet.", dim, bg)
        else
            for i = startIdx, math.min(#list, startIdx + maxRows - 1) do
                local p = list[i]
                local isSel = (i == sel)
                local roleTag = p.role == "owner" and "OWN" or (p.role == "admin" and "ADM" or (p.isShopkeep and "SHP" or "PLY"))
                local flags = p.banned and "BAN" or (p.muted and "MUT" or (p.online and "ON " or "OFF"))
                local line = string.format("%s%-12s  [%s]  %s  C$%d",
                    isSel and "> " or "  ",
                    tostring(p.username):sub(1, 12),
                    roleTag,
                    flags,
                    math.floor(p.coins or 0)
                )
                local rowBg = isSel and barBg or bg
                local rowFg = p.banned and errCol or (p.role == "owner" and goldCol or (p.role == "admin" and accentCol or (p.isShopkeep and okCol or (p.online and fg or dim))))
                writeLine(target, y, line, rowFg, rowBg)
                y = y + 1
            end
        end
        writeLine(target, h, " [K]Kick [M]Mut [B]Ban [D]Del [P]Pw [O]Own [Q]Q", fg, barBg)
        return
    elseif view == "chats" then
        local activeChat = state.activeChat
        if activeChat then
            local hdr = " CHAT: " .. tostring(activeChat.name or activeChat.id):sub(1, w - 18) .. "   [ESC] Back"
            writeLine(target, y, hdr, okCol, bg)
            y = y + 1
            writeLine(target, y, divLine, dim, bg)
            y = y + 1
            local msgs = activeChat.messages or {}
            local avail = math.max(1, h - y)
            local scroll = state.chatMsgScroll or 0
            local endIdx = math.max(0, #msgs - scroll)
            local startIdx = math.max(1, endIdx - avail + 1)
            if #msgs == 0 then
                writeLine(target, y, "  (No messages in this thread)", dim, bg)
            else
                for i = startIdx, endIdx do
                    local m = msgs[i]
                    local line = " " .. tostring(m.sender or "?") .. ": " .. tostring(m.text or "")
                    writeLine(target, y, line, fg, bg)
                    y = y + 1
                end
            end
            writeLine(target, h, " [W/S]Scroll  [ESC/Q]Threads  [S]Broadcast", fg, barBg)
            return
        else
            local threads = state.chatThreads or {}
            local sel = state.chatCursor or 1
            writeLine(target, y, string.format(" CHAT INSPECTOR (%d)  |  Enter to read", #threads), okCol, bg)
            y = y + 1
            writeLine(target, y, divLine, dim, bg)
            y = y + 1
            local maxRows = math.max(1, h - y - 1)
            local startIdx = math.max(1, sel - math.floor(maxRows / 2))
            if startIdx + maxRows - 1 > #threads then
                startIdx = math.max(1, #threads - maxRows + 1)
            end
            if #threads == 0 then
                writeLine(target, y, "  No chat threads yet.", dim, bg)
            else
                for i = startIdx, math.min(#threads, startIdx + maxRows - 1) do
                    local t = threads[i]
                    local isSel = (i == sel)
                    local kindTag = t.kind == "global" and "ALL" or (t.kind == "group" and "GRP" or "DM ")
                    local line = string.format("%s[%s] %-14s (%d) %s",
                        isSel and "> " or "  ",
                        kindTag,
                        tostring(t.name or t.id):sub(1, 14),
                        t.msgCount or 0,
                        tostring(t.lastText or ""):sub(1, math.max(1, w - 29))
                    )
                    writeLine(target, y, line, isSel and goldCol or fg, isSel and barBg or bg)
                    y = y + 1
                end
            end
            writeLine(target, h, " [W/S]Sel [Enter]Read [S]Broadcast [1-5]Tab [Q]Quit", fg, barBg)
            return
        end
    elseif view == "gps" then
        writeLine(target, y, " GPS TRACKING RADAR  |  Live Positions", accentCol, bg)
        y = y + 1
        writeLine(target, y, divLine, dim, bg)
        y = y + 1
        local list = state.gpsList or {}
        if #list == 0 and y < h then
            writeLine(target, y, "  No GPS fixes yet (need 4 chunk-loaded towers).", dim, bg)
        else
            for i = 1, #list do
                if y >= h - 1 then break end
                local loc = list[i]
                local tag = loc.online and "[ON] " or "[OFF]"
                local line = string.format("  %-12s  %s  X:%-5d Y:%-4d Z:%-5d",
                    tostring(loc.username):sub(1, 12), tag,
                    math.floor(loc.x + 0.5), math.floor(loc.y + 0.5), math.floor(loc.z + 0.5))
                writeLine(target, y, line, loc.online and okCol or dim, bg)
                y = y + 1
            end
        end
        writeLine(target, h, " [1-5]Tab  [S]Broadcast  [U]Upd  [Q]Quit", fg, barBg)
        return
    elseif view == "exp" then
        writeLine(target, y, " EXPERIMENTAL MODE  |  Password-Locked Economy", goldCol, bg)
        y = y + 1
        writeLine(target, y, divLine, dim, bg)
        y = y + 1
        local expTxt = state.expEnabled and "ENABLED  (CaveCoins live)" or "LOCKED   (Password required)"
        writeLine(target, y, "  Status:   " .. expTxt, state.expEnabled and okCol or warnCol, bg)
        y = y + 1
        writeLine(target, y, "  Password: " .. (state.expHasPassword and "SET (salted hash)" or "NOT SET  (press [X])"), state.expHasPassword and okCol or errCol, bg)
        y = y + 1
        writeLine(target, y, "  Setup PW: " .. (state.setupHasPassword and "SET (gates install)" or "NOT SET  (press [I])"), state.setupHasPassword and okCol or errCol, bg)
        y = y + 1
        writeLine(target, y, string.format("  Supply:   C$%d minted   |   Owner: %s", math.floor(state.totalMinted or 0), tostring(state.ownerUsername or "Granite")), fg, bg)
        y = y + 2
        if y < h then
            writeLine(target, y, " TOP BALANCES:", accentCol, bg)
            y = y + 1
            writeLine(target, y, divLine, dim, bg)
            y = y + 1
            local top = state.topCoins or {}
            if #top == 0 and y < h then
                writeLine(target, y, "  No wallets created yet.", dim, bg)
            else
                for i = 1, math.min(#top, h - y - 1) do
                    local c = top[i]
                    local rFg = (i == 1) and goldCol or ((i == 2) and accentCol or fg)
                    writeLine(target, y, string.format("  #%d  %-14s  C$%d", i, tostring(c.username):sub(1, 14), math.floor(c.balance or 0)), rFg, bg)
                    y = y + 1
                end
            end
        end
        writeLine(target, h, " [E]Toggle [X]ExpPw [I]SetupPw [C]Coins [1-5]Tab [Q]Quit", fg, barBg)
        return
    end

    -- Default view: Lobbies & Overview
    if y <= h then
        local modemText = state.wirelessSide and ("Ender: " .. state.wirelessSide) or "Ender: MISSING"
        local wiredText = state.wiredSide
            and ("W:" .. tostring(#state.workers) .. " V:" .. tostring(state.vaultCount or 0))
            or "Single-PC"
        writeLine(target, y, " " .. modemText .. "  |  " .. wiredText .. "  |  Own: " .. tostring(state.ownerUsername or "Granite"), state.wirelessSide and okCol or warnCol, bg)
        y = y + 1
    end
    if y <= h then
        local statsBar = string.format(" ON:%-2d  ACCTS:%-3d  LOB:%-2d  ADM:%-2d  UP:%ds",
            state.onlineCount or 0,
            state.accountCount or 0,
            #(state.lobbies or {}),
            state.adminCount or 0,
            math.floor(state.uptimeSec or 0)
        )
        writeLine(target, y, statsBar, goldCol, isCol and colors.gray or bg)
        y = y + 1
    end
    y = y + 1
    if y <= h then
        writeLine(target, y, " ACTIVE LOBBIES:", accentCol, bg)
        y = y + 1
        writeLine(target, y, divLine, dim, bg)
        y = y + 1
    end
    for i = 1, #(state.lobbies or {}) do
        if y >= h - 4 then break end
        local l = state.lobbies[i]
        local names = (type(l.playerNames) == "table" and #l.playerNames > 0)
            and table.concat(l.playerNames, ", ")
            or "empty"
        local wTag = (l.worker and l.worker ~= "hub") and ("[" .. tostring(l.worker) .. "] ") or ""
        local line = string.format("  %-8s  %dp  %dm  %s%s",
            l.name:sub(1, 8), l.players or 0, l.activeMatches or 0, wTag, names)
        writeLine(target, y, line, (l.players or 0) > 0 and okCol or fg, bg)
        y = y + 1
    end

    if #(state.logs or {}) > 0 and y < h - 1 then
        y = math.max(y + 1, h - 4)
        writeLine(target, y, " RECENT EVENTS:", dim, bg)
        y = y + 1
        local startIdx = math.max(1, #state.logs - (h - y - 1))
        for i = startIdx, #state.logs do
            if y >= h then break end
            writeLine(target, y, "  * " .. state.logs[i], dim, bg)
            y = y + 1
        end
    end

    writeLine(target, h, " [L]Lob [B]Sync [R]Rest [T]Mnt [S]Msg [U]Up [Q]Q", fg, barBg)
end

return Console
