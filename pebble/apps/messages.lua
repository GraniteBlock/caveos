-- pebble/apps/messages.lua
-- Unified WhatsApp-style Messages app for PebbleOS (26x20).
-- Combines Everyone (shared group chat), custom Group Chats, and offline 1-on-1 DMs.
-- All messages persist on the Home Server Hub over Ender Modems.

local config = require("pebble.shared.config")
local ClientNet = require("pebble.chess.client_net")
local GpsClient = require("pebble.os.gps_client")
local Storage = require("pebble.shared.storage")
local Notify = require("pebble.os.notify")

local MessagesApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function askInput(title, label, defaultVal, theme, hint)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background)
    term.clear()
    writePad(1, " " .. tostring(title or "Input"), theme.interface.text, theme.interface.panel)
    writePad(3, " " .. tostring(label or ""), theme.interface.muted, theme.interface.background)
    writePad(5, string.rep(" ", w), theme.interface.text, theme.interface.panel)
    if hint then
        writePad(7, " " .. tostring(hint), theme.interface.muted, theme.interface.background)
    end
    writePad(h, " Enter=OK   Empty=Cancel", theme.interface.muted, theme.interface.panel)
    term.setCursorPos(2, 5)
    term.setTextColor(theme.interface.text)
    term.setBackgroundColor(theme.interface.panel)
    term.setCursorBlink(true)
    local val = read(nil, nil, nil, defaultVal or "")
    term.setCursorBlink(false)
    if not val then return nil end
    local clean = val:gsub("^%s+", ""):gsub("%s+$", "")
    if clean == "" then return nil end
    return clean
end

local function wrapWords(text, maxW)
    local lines = {}
    local s = tostring(text or "")
    if s == "" then return { "" } end
    local cur = ""
    for word in s:gmatch("%S+") do
        while #word > maxW do
            if cur ~= "" then
                lines[#lines + 1] = cur
                cur = ""
            end
            lines[#lines + 1] = word:sub(1, maxW)
            word = word:sub(maxW + 1)
        end
        if cur == "" then
            cur = word
        elseif #cur + 1 + #word <= maxW then
            cur = cur .. " " .. word
        else
            lines[#lines + 1] = cur
            cur = word
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    if #lines == 0 then lines[1] = "" end
    return lines
end

local function dmThreadId(userA, userB)
    local a = tostring(userA):lower()
    local b = tostring(userB):lower()
    if a > b then a, b = b, a end
    return "dm:" .. a .. ":" .. b
end

local function showGroupInfo(net, thread, theme, hbRef)
    local status = ""
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " " .. tostring(thread.name or "Group"):sub(1, 20), theme.interface.text, theme.interface.panel)
        local members = thread.members or {}
        writePad(3, " Members (" .. tostring(#members) .. "):", theme.interface.accent, theme.interface.background)
        for i = 1, math.min(#members, h - 7) do
            writePad(3 + i, "  " .. tostring(members[i]), theme.interface.text, theme.interface.background)
        end
        if status ~= "" then
            writePad(h - 2, " " .. status, theme.interface.accent, theme.interface.background)
        end
        writePad(h - 1, " [A] Add   [L] Leave Grp", theme.interface.text, theme.interface.background)
        writePad(h, " [Q] Back to Chat", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" then
                if b.type == "msg_group_result" and b.payload then
                    status = tostring(b.payload.message or "Updated")
                    if status == "Left group" then
                        return "left"
                    end
                    ClientNet.send(net, "msg_history_request", { threadID = thread.id })
                elseif b.type == "msg_history" and b.payload and b.payload.thread and b.payload.thread.id == thread.id then
                    thread.members = b.payload.thread.members or thread.members
                    thread.memberCount = b.payload.thread.memberCount or thread.memberCount
                else
                    ClientNet.handleIncoming(net, a, b)
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "a" then
                local u = askInput("Add Member", "Username to add:", "", theme)
                if u then
                    local ok, err = Storage.isValidUsername(u)
                    if ok then
                        ClientNet.send(net, "msg_group_add", { threadID = thread.id, username = u })
                        status = "Adding " .. u .. "..."
                    else
                        status = tostring(err)
                    end
                end
            elseif ch == "l" then
                ClientNet.send(net, "msg_group_leave", { threadID = thread.id })
                status = "Leaving..."
            elseif ch == "q" then
                return "back"
            end
        elseif ev == "key" then
            if a == keys.escape then
                return "back"
            end
        elseif ev == "mouse_click" then
            local w = term.getSize()
            if Notify.handleClick(b, c, w) then
                -- Banner dismissed
            elseif c == h then
                return "back"
            elseif c == h - 1 then
                if b <= 11 then
                    local u = askInput("Add Member", "Username to add:", "", theme)
                    if u then
                        ClientNet.send(net, "msg_group_add", { threadID = thread.id, username = u })
                        status = "Adding " .. u .. "..."
                    end
                else
                    ClientNet.send(net, "msg_group_leave", { threadID = thread.id })
                    status = "Leaving..."
                end
            end
        end
    end
end

local function openThread(net, thread, theme, hbRef)
    local messages = {}
    local status = ""
    local scrollOffset = 0
    Notify.setActiveThread(thread.id)
    Notify.clearUnread()
    if not thread.isNewDm then
        ClientNet.send(net, "msg_history_request", { threadID = thread.id })
    end

    local function composeAndSend()
        local w, h = term.getSize()
        writePad(h, "> ", theme.interface.text, theme.interface.panel)
        term.setCursorPos(3, h)
        term.setTextColor(theme.interface.text)
        term.setBackgroundColor(theme.interface.panel)
        term.setCursorBlink(true)
        local raw = read()
        term.setCursorBlink(false)
        if not raw then return end
        local text = raw:gsub("^%s+", ""):gsub("%s+$", "")
        if text == "" then return end
        local payload = { threadID = thread.id, text = text:sub(1, 160) }
        if thread.isNewDm and thread.peer then
            payload.peer = thread.peer
        end
        ClientNet.send(net, "msg_send", payload)
        scrollOffset = 0
    end

    local function runThreadLoop()
        while true do
            local w, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()

            -- Thread header bar
            local titleRight = (thread.kind == "group") and "[I]" or ""
            local maxTitle = w - 2 - #titleRight
            local title = " " .. tostring(thread.name or "Chat"):sub(1, maxTitle)
            writePad(1, title, theme.interface.text, theme.interface.panel)
            if titleRight ~= "" then
                term.setCursorPos(w - #titleRight, 1)
                term.setBackgroundColor(theme.interface.panel)
                term.setTextColor(theme.interface.accent)
                term.write(titleRight)
            end

            -- Build WhatsApp-style bubble rows (left = others, right = you)
            local maxBubbleText = math.max(10, w - 7) -- leaves side margin + 1px bubble padding
            local renderRows = {}
            local isMulti = (thread.kind == "global" or thread.kind == "group")

            for _, m in ipairs(messages) do
                local isMine = (tostring(m.sender):lower() == tostring(net.username):lower())
                local wrapped = wrapWords(m.text, maxBubbleText)
                local bubbleInner = 0
                for _, ln in ipairs(wrapped) do
                    if #ln > bubbleInner then bubbleInner = #ln end
                end
                if isMulti and not isMine then
                    local sLabel = tostring(m.sender):sub(1, maxBubbleText)
                    if #sLabel > bubbleInner then bubbleInner = #sLabel end
                    renderRows[#renderRows + 1] = {
                        kind = "sender",
                        text = sLabel,
                        innerW = bubbleInner,
                        mine = false,
                    }
                end
                for _, ln in ipairs(wrapped) do
                    renderRows[#renderRows + 1] = {
                        kind = "line",
                        text = ln,
                        innerW = bubbleInner,
                        mine = isMine,
                    }
                end
                renderRows[#renderRows + 1] = { kind = "gap" }
            end

            local bodyTop = 2
            local bodyBottom = (status ~= "") and (h - 2) or (h - 1)
            local vis = math.max(1, bodyBottom - bodyTop + 1)
            local maxScroll = math.max(0, #renderRows - vis)
            if scrollOffset > maxScroll then scrollOffset = maxScroll end
            if scrollOffset < 0 then scrollOffset = 0 end

            if #renderRows == 0 then
                writePad(4, " No messages yet.", theme.interface.muted, theme.interface.background)
                writePad(5, " Press Enter to say hi!", theme.interface.muted, theme.interface.background)
            else
                local endIdx = #renderRows - scrollOffset
                local startIdx = math.max(1, endIdx - vis + 1)
                local y = bodyTop
                for i = startIdx, endIdx do
                    local r = renderRows[i]
                    if r.kind == "gap" then
                        y = y + 1
                    else
                        local bw = r.innerW + 2
                        local bx = r.mine and math.max(2, w - bw) or 2
                        local bg = r.mine and colors.green or colors.gray
                        local fg = colors.white
                        if r.kind == "sender" then fg = colors.lime end
                        term.setCursorPos(bx, y)
                        term.setBackgroundColor(bg)
                        term.setTextColor(fg)
                        local padded = " " .. r.text .. string.rep(" ", math.max(0, r.innerW - #r.text)) .. " "
                        term.write(padded)
                        y = y + 1
                    end
                end
            end

            if status ~= "" then
                writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
            end
            writePad(h, " [Enter] Message    [Q] ", theme.interface.text, theme.interface.panel)
            Notify.drawBanner(term, theme)

            local ev, a, b, c = os.pullEvent()
            if ev == "timer" and a == hbRef.id then
                ClientNet.send(net, "heartbeat", {})
                hbRef.id = os.startTimer(config.network.heartbeatInterval)
            elseif ev == "rednet_message" then
                if a == net.serverID and type(b) == "table" then
                    if b.type == "msg_history" and b.payload then
                        if b.payload.thread and (b.payload.thread.id == thread.id or thread.isNewDm) then
                            thread.id = b.payload.thread.id
                            thread.name = b.payload.thread.name or thread.name
                            thread.kind = b.payload.thread.kind or thread.kind
                            thread.members = b.payload.thread.members or thread.members
                            thread.memberCount = b.payload.thread.memberCount or thread.memberCount
                            thread.isNewDm = false
                            Notify.setActiveThread(thread.id)
                            messages = b.payload.messages or {}
                            scrollOffset = 0
                        end
                    elseif b.type == "msg_received" and b.payload then
                        if b.payload.threadID == thread.id then
                            messages[#messages + 1] = b.payload
                            if #messages > 60 then table.remove(messages, 1) end
                            status = ""
                        else
                            Notify.pushFromEnvelope(b, net.username)
                        end
                    elseif b.type == "action_result" and b.payload then
                        if b.payload.threadID then
                            thread.id = b.payload.threadID
                            thread.isNewDm = false
                            Notify.setActiveThread(thread.id)
                        end
                        if b.success == false and b.payload.message then
                            status = tostring(b.payload.message)
                        end
                    elseif b.type == "error" and b.payload then
                        status = tostring(b.payload.message or "Error")
                    else
                        ClientNet.handleIncoming(net, a, b)
                    end
                end
            elseif ev == "char" then
                local ch = tostring(a):lower()
                if ch == "t" then
                    composeAndSend()
                elseif ch == "i" and thread.kind == "group" then
                    local res = showGroupInfo(net, thread, theme, hbRef)
                    if res == "left" then return end
                elseif ch == "q" then
                    return
                end
            elseif ev == "key" then
                if a == keys.enter then
                    composeAndSend()
                elseif a == keys.up or a == keys.pageUp then
                    scrollOffset = math.min(maxScroll, scrollOffset + 3)
                elseif a == keys.down or a == keys.pageDown then
                    scrollOffset = math.max(0, scrollOffset - 3)
                elseif a == keys.escape then
                    return
                end
            elseif ev == "mouse_scroll" then
                scrollOffset = math.max(0, math.min(maxScroll, scrollOffset - a * 2))
            elseif ev == "mouse_click" then
                local nAct, nInfo = Notify.handleClick(b, c, w)
                if nAct == "open" and nInfo and nInfo.threadID and nInfo.threadID ~= thread.id then
                    return nInfo
                elseif nAct then
                    -- Banner dismissed
                elseif c == 1 and thread.kind == "group" and b >= w - 4 then
                    local res = showGroupInfo(net, thread, theme, hbRef)
                    if res == "left" then return end
                elseif c == h then
                    if b >= w - 4 then
                        return
                    else
                        composeAndSend()
                    end
                end
            end
        end
    end

    local switchTo = runThreadLoop()
    Notify.setActiveThread(nil)
    if switchTo and switchTo.threadID then
        openThread(net, {
            id = switchTo.threadID,
            kind = switchTo.threadKind or "global",
            name = switchTo.threadName or switchTo.sender or "Chat",
        }, theme, hbRef)
    end
end

function MessagesApp.run(settings, theme)
    Notify.clearUnread()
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
    writePad(1, " Messages", theme.interface.text, theme.interface.panel)
    writePad(3, " Connecting...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    pcall(GpsClient.sendToNet, net, settings, ClientNet, false)

    local threads = {
        { id = "global", kind = "global", name = "Everyone", memberCount = 1, lastText = "Loading..." },
    }
    local cursor = 1
    local scroll = 0
    local status = ""
    local hbRef = { id = os.startTimer(config.network.heartbeatInterval) }
    local jump = Notify.consumePendingOpenThread()
    if jump and jump.threadID then
        openThread(net, {
            id = jump.threadID,
            kind = jump.threadKind or "global",
            name = jump.threadName or jump.sender or "Chat",
        }, theme, hbRef)
    end
    ClientNet.send(net, "msg_threads_request", {})

    local function startNewDm()
        local peer = askInput("New DM", "Friend's username:", "", theme, "Works even if offline")
        if not peer then return end
        local okU, uErr = Storage.isValidUsername(peer)
        if not okU then status = tostring(uErr); return end
        if peer:lower() == net.username:lower() then status = "Pick another player"; return end
        local tid = dmThreadId(net.username, peer)
        openThread(net, { id = tid, kind = "dm", name = peer, peer = peer, isNewDm = true }, theme, hbRef)
        ClientNet.send(net, "msg_threads_request", {})
    end

    local function startNewGroup()
        local gname = askInput("New Group", "Group name:", "", theme, "e.g. Base Crew")
        if not gname then return end
        local memRaw = askInput("Add Members", "Usernames (comma):", "", theme, "e.g. Steve,Alex")
        local members = {}
        if memRaw then
            for part in memRaw:gmatch("[^,]+") do
                local clean = part:gsub("^%s+", ""):gsub("%s+$", "")
                if clean ~= "" then members[#members + 1] = clean end
            end
        end
        ClientNet.send(net, "msg_create_group", { name = gname:sub(1, 18), members = members })
        status = "Creating group..."
    end

    while true do
        if cursor > #threads then cursor = math.max(1, #threads) end
        local w, h = term.getSize()
        local rowStart = 3
        local maxRows = math.max(1, math.floor((h - 4) / 2))
        if cursor <= scroll then scroll = cursor - 1 end
        if cursor > scroll + maxRows then scroll = cursor - maxRows end

        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Messages (" .. tostring(#threads) .. ")", theme.interface.text, theme.interface.panel)

        for i = 1, maxRows do
            local idx = scroll + i
            local t = threads[idx]
            if not t then break end
            local y = rowStart + (i - 1) * 2
            local sel = (idx == cursor)
            local rowBg = sel and theme.interface.panel or theme.interface.background
            local badgeBg = colors.orange
            local badgeCh = tostring(t.name or "?"):sub(1, 1):upper()
            if t.kind == "global" then
                badgeBg = colors.green; badgeCh = "E"
            elseif t.kind == "group" then
                badgeBg = colors.cyan; badgeCh = "G"
            end

            -- 2-row WhatsApp chat item
            writePad(y, "", theme.interface.text, rowBg)
            writePad(y + 1, "", theme.interface.muted, rowBg)
            term.setCursorPos(2, y)
            term.setBackgroundColor(badgeBg)
            term.setTextColor(colors.black)
            term.write(" " .. badgeCh .. " ")
            term.setCursorPos(2, y + 1)
            term.write("   ")

            local label = tostring(t.name or "Chat"):sub(1, w - 10)
            local tag = (t.kind ~= "dm") and (" " .. tostring(t.memberCount or 0)) or ""
            term.setCursorPos(6, y)
            term.setBackgroundColor(rowBg)
            term.setTextColor(sel and theme.interface.accent or theme.interface.text)
            term.write(label)
            if tag ~= "" then
                term.setCursorPos(w - #tag, y)
                term.setTextColor(theme.interface.muted)
                term.write(tag)
            end

            term.setCursorPos(6, y + 1)
            term.setTextColor(theme.interface.muted)
            term.write(tostring(t.lastText or ""):sub(1, w - 7))
        end

        if status ~= "" then
            writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
        end
        writePad(h, " [N]DM [G]Grp   [Q]Home", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" then
                if b.type == "msg_threads" and b.payload and type(b.payload.threads) == "table" then
                    threads = b.payload.threads
                elseif b.type == "msg_group_result" and b.payload then
                    status = tostring(b.payload.message or "")
                    if type(b.payload.threads) == "table" then
                        threads = b.payload.threads
                    else
                        ClientNet.send(net, "msg_threads_request", {})
                    end
                    if b.success and b.payload.threadID then
                        for _, t in ipairs(threads) do
                            if t.id == b.payload.threadID then
                                openThread(net, t, theme, hbRef)
                                ClientNet.send(net, "msg_threads_request", {})
                                break
                            end
                        end
                    end
                elseif b.type == "msg_received" then
                    Notify.pushFromEnvelope(b, net.username)
                    ClientNet.send(net, "msg_threads_request", {})
                else
                    ClientNet.handleIncoming(net, a, b)
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then
                cursor = cursor > 1 and cursor - 1 or #threads
            elseif ch == "s" then
                cursor = cursor < #threads and cursor + 1 or 1
            elseif ch == "n" then
                startNewDm()
            elseif ch == "g" then
                startNewGroup()
            elseif ch == "r" then
                ClientNet.send(net, "msg_threads_request", {})
                status = "Refreshed"
            elseif ch == "q" then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "key" then
            if a == keys.up then
                cursor = cursor > 1 and cursor - 1 or #threads
            elseif a == keys.down then
                cursor = cursor < #threads and cursor + 1 or 1
            elseif a == keys.enter and threads[cursor] then
                status = ""
                openThread(net, threads[cursor], theme, hbRef)
                ClientNet.send(net, "msg_threads_request", {})
            elseif a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_click" then
            local nAct, nInfo = Notify.handleClick(b, c, w)
            if nAct == "open" and nInfo and nInfo.threadID then
                openThread(net, {
                    id = nInfo.threadID,
                    kind = nInfo.threadKind or "global",
                    name = nInfo.threadName or nInfo.sender or "Chat",
                }, theme, hbRef)
                ClientNet.send(net, "msg_threads_request", {})
            elseif nAct then
                -- Banner dismissed
            elseif c == h then
                if b <= 7 then startNewDm()
                elseif b <= 15 then startNewGroup()
                else ClientNet.disconnect(net); return end
            elseif c >= rowStart and c < rowStart + maxRows * 2 then
                local slot = math.floor((c - rowStart) / 2) + 1
                local idx = scroll + slot
                if threads[idx] then
                    cursor = idx
                    status = ""
                    openThread(net, threads[idx], theme, hbRef)
                    ClientNet.send(net, "msg_threads_request", {})
                end
            end
        end
    end
end

return MessagesApp
