-- cave/apps/messages.lua
-- Unified WhatsApp-style Messages app for CaveOS (26x20).
-- Combines Everyone (shared group chat), custom Group Chats, and offline 1-on-1 DMs.
-- All messages persist on the Home Server Hub over Ender Modems.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local GpsClient = require("cave.os.gps_client")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")
local Crypto = require("cave.shared.crypto")

local MessagesApp = {}

local function dmPeerFromId(tid, myUser)
    local a, b = tostring(tid or ""):match("^dm:([a-z0-9_]+):([a-z0-9_]+)$")
    if not a or not b then return nil end
    local ml = tostring(myUser or ""):lower()
    return (ml == a) and b or a
end

local function fetchPubKeySync(net, ks, username, timeoutSec)
    if not username or username == "" then return nil end
    local okSend, reqId = ClientNet.send(net, "chat_pubkey_request", { username = username })
    if not okSend then return Crypto.getPeerKey(ks, username) end
    local dl = os.clock() + (timeoutSec or 2.0)
    while os.clock() < dl do
        local sid, env = ClientNet.receive(0.25)
        if sid == net.serverID and type(env) == "table" and env.type == "chat_pubkey_response" and env.requestID == reqId then
            if env.payload and env.payload.pubKey and Crypto.isValidHex(env.payload.pubKey, 64) then
                Crypto.pinPeerKey(ks, username, env.payload.pubKey)
                return env.payload.pubKey:lower()
            end
            return nil
        end
    end
    return Crypto.getPeerKey(ks, username)
end

local function decodeMessageCopy(ks, tid, myUser, m, cache)
    if type(m) ~= "table" then return nil end
    local copy = {
        id = m.id,
        threadID = m.threadID or tid,
        sender = tostring(m.sender or "?"),
        at = m.at,
        text = tostring(m.text or ""),
    }
    local raw = copy.text
    if Crypto.isEncrypted(raw) then
        local cKey = tostring(m.id or "") .. "|" .. raw
        if type(cache) == "table" and cache[cKey] ~= nil then
            copy.text = cache[cKey]
        else
            local ok, pt = pcall(Crypto.decryptThreadMessage, ks, tid, myUser, copy.sender, raw)
            if ok and pt ~= nil then
                copy.text = tostring(pt)
                if type(cache) == "table" then cache[cKey] = copy.text end
            else
                copy.text = "[Old/Unreadable msg]"
            end
        end
        copy.rawCipher = raw
    end
    return copy
end

local function formatPreview(ks, myUser, t, cache)
    if type(t) ~= "table" then return "" end
    local raw = tostring(t.lastText or "")
    if Crypto.isEncrypted(raw) then
        local cKey = tostring(t.id or "") .. "|" .. raw
        if type(cache) == "table" and cache[cKey] ~= nil then
            raw = cache[cKey]
        else
            local ok, pt, okDec = pcall(Crypto.decryptThreadMessage, ks, t.id, myUser, t.lastSender or t.peer, raw)
            if not ok or not okDec then
                if type(cache) == "table" then cache[cKey] = "[Encrypted]" end
                return "[Encrypted]"
            end
            raw = tostring(pt or "")
            if type(cache) == "table" then cache[cKey] = raw end
        end
    end
    if raw:sub(1, 7) == "DOODLE:" then return "[Doodle]" end
    if raw:sub(1, 6) == "MUSIC:" then return "[Music]" end
    if t.kind ~= "dm" and t.lastSender and t.lastSender ~= "" and raw ~= "" then
        return tostring(t.lastSender) .. ": " .. raw
    end
    return raw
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

local function showGroupInfo(net, ks, thread, theme, hbRef)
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
                        local gKey = ks and ks.groupKeys and ks.groupKeys[thread.id]
                        if gKey then
                            local pub = fetchPubKeySync(net, ks, u, 2.0)
                            if pub then
                                local wk = Crypto.wrapGroupKey(ks, thread.id, u, pub, gKey)
                                if wk then
                                    os.sleep(0.15)
                                    ClientNet.send(net, "msg_group_key_set", { threadID = thread.id, username = u, wrappedKey = wk })
                                    status = "Added + key shared!"
                                else
                                    status = "Added (key wrap err)"
                                end
                            else
                                status = "Added (needs 2.1.31+)"
                            end
                        else
                            status = "Adding " .. u .. "..."
                        end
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

local THREAD_CACHE_PATH = "/cave_data/msg_threads_cache.tbl"

local function openThread(net, ks, thread, settings, theme, hbRef)
    local messages = {}
    local rawMessages = {}
    local status = ""
    local scrollOffset = 0
    local historyLoaded = (thread.isNewDm == true)
    local retryTimer = (not historyLoaded) and os.startTimer(2.0) or nil
    local retryCount = 0
    Notify.setActiveThread(thread.id)
    Notify.clearUnread()

    if thread.kind == "dm" then
        local peerName = thread.peer or dmPeerFromId(thread.id, net.username)
        if thread.peerPub and Crypto.isValidHex(thread.peerPub, 64) and peerName then
            local _, pinStatus = Crypto.pinPeerKey(ks, peerName, thread.peerPub)
            if pinStatus == "changed" then
                status = "Peer key updated!"
            end
        elseif peerName and not Crypto.getPeerKey(ks, peerName) then
            ClientNet.send(net, "chat_pubkey_request", { username = peerName })
        end
    elseif thread.kind == "group" then
        if not (ks.groupKeys and ks.groupKeys[thread.id]) then
            ClientNet.send(net, "msg_group_key_get", { threadID = thread.id })
        end
    end

    local function getActiveKey()
        if thread.kind == "global" or thread.id == "global" then
            return Crypto.globalRoomKeyHex(), true
        elseif thread.kind == "dm" then
            local peerName = thread.peer or dmPeerFromId(thread.id, net.username)
            if not peerName then return nil, false end
            local k = Crypto.getDmKey(ks, peerName, thread.id)
            return k, (k ~= nil)
        else
            local k = ks.groupKeys and ks.groupKeys[thread.id]
            return k, (k ~= nil)
        end
    end

    local decryptCache = {}
    local function redecryptAll()
        messages = {}
        local total = #rawMessages
        local startIdx = math.max(1, total - 30 + 1)
        for i = startIdx, total do
            local dec = decodeMessageCopy(ks, thread.id, net.username, rawMessages[i], decryptCache)
            if dec then
                messages[#messages + 1] = dec
            end
        end
    end

    if not thread.isNewDm then
        ClientNet.send(net, "msg_history_request", { threadID = thread.id })
    end

    local function composeAndSend()
        local activeKey, hasKey = getActiveKey()
        if not hasKey then
            if thread.kind == "dm" then
                local peerName = thread.peer or dmPeerFromId(thread.id, net.username)
                if peerName then
                    status = "Fetching key..."
                    writePad(select(2, term.getSize()) - 1, " " .. status, theme.interface.accent, theme.interface.background)
                    local pub = fetchPubKeySync(net, ks, peerName, 2.0)
                    if pub then
                        activeKey, hasKey = getActiveKey()
                    end
                end
            end
            if not hasKey then
                status = (thread.kind == "dm") and "Peer needs CaveOS 2.1.31+" or "Waiting for group key"
                return
            end
        end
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
        local plain = text:sub(1, 160)
        local ct, eErr = Crypto.encrypt(activeKey, plain, thread.id)
        if not ct then
            status = tostring(eErr or "Encrypt error")
            return
        end
        local payload = { threadID = thread.id, text = ct }
        if thread.peer then
            payload.peer = thread.peer
        end
        ClientNet.send(net, "msg_send", payload)
        scrollOffset = 0
    end

    local function runThreadLoop()
        local threadBuf = {}
        local needsDraw = true
        local maxScroll, vis, hasScrollBar, bodyTop, bodyBottom, musicHits = 0, 1, false, 2, 18, {}
        local function drawThread()
            Storage.drawBuffered(term, threadBuf, function()
            local w, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()

            -- Clean thread header bar (full width for chat title; no privacy badge)
            local grpBtn = (thread.kind == "group") and "[I]" or ""
            local maxTitle = w - 2 - #grpBtn
            local title = " " .. tostring(thread.name or "Chat"):sub(1, math.max(1, maxTitle))
            writePad(1, title, theme.interface.text, theme.interface.panel)
            if grpBtn ~= "" then
                term.setCursorPos(w - #grpBtn + 1, 1)
                term.setBackgroundColor(theme.interface.panel)
                term.setTextColor(theme.interface.accent)
                term.write(grpBtn)
            end

            -- Build WhatsApp-style bubble rows (left = others, right = you)
            local maxBubbleText = math.max(10, w - 7) -- leaves side margin + 1px bubble padding
            local renderRows = {}
            local isMulti = (thread.kind == "global" or thread.kind == "group")

            for _, m in ipairs(messages) do
                if type(m) == "table" then
                local isMine = (tostring(m.sender):lower() == tostring(net.username):lower())
                local rawTxt = tostring(m.text or "")
                local isDoodle = (rawTxt:sub(1, 7) == "DOODLE:" and #rawTxt >= 103 and rawTxt:sub(8, 103):lower():match("^[0-9a-f]+$") ~= nil)
                if isDoodle then
                    local data = rawTxt:sub(8, 103):lower()
                    if isMulti and not isMine then
                        renderRows[#renderRows + 1] = {
                            kind = "sender",
                            text = tostring(m.sender):sub(1, maxBubbleText),
                            innerW = 12,
                            mine = false,
                        }
                    end
                    for dy = 0, 7 do
                        local slice = data:sub(dy * 12 + 1, dy * 12 + 12)
                        renderRows[#renderRows + 1] = {
                            kind = "doodle",
                            rowHex = slice,
                            innerW = 12,
                            mine = isMine,
                        }
                    end
                    renderRows[#renderRows + 1] = { kind = "gap" }
                elseif rawTxt:sub(1, 6) == "MUSIC:" then
                    local rest = rawTxt:sub(7)
                    local sep = rest:find("|", 1, true)
                    local shareId = sep and rest:sub(1, sep - 1) or rest
                    local shareLabel = sep and rest:sub(sep + 1) or "Shared Music"
                    local mLine1 = "[Music] " .. shareLabel:sub(1, math.max(6, maxBubbleText - 8))
                    local mLine2 = "Tap to Save/Play"
                    local bIn = math.max(#mLine1, #mLine2)
                    if isMulti and not isMine then
                        local sLabel = tostring(m.sender):sub(1, maxBubbleText)
                        if #sLabel > bIn then bIn = #sLabel end
                        renderRows[#renderRows + 1] = {
                            kind = "sender",
                            text = sLabel,
                            innerW = bIn,
                            mine = false,
                        }
                    end
                    renderRows[#renderRows + 1] = { kind = "music", text = mLine1, innerW = bIn, mine = isMine, shareId = shareId, label = shareLabel }
                    renderRows[#renderRows + 1] = { kind = "music_sub", text = mLine2, innerW = bIn, mine = isMine, shareId = shareId, label = shareLabel }
                    renderRows[#renderRows + 1] = { kind = "gap" }
                else
                    local wrapped = wrapWords(rawTxt, maxBubbleText)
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
                end
            end

            bodyTop = 2
            bodyBottom = (status ~= "") and (h - 2) or (h - 1)
            vis = math.max(1, bodyBottom - bodyTop + 1)
            maxScroll = math.max(0, #renderRows - vis)
            if scrollOffset > maxScroll then scrollOffset = maxScroll end
            if scrollOffset < 0 then scrollOffset = 0 end

            hasScrollBar = (maxScroll > 0)
            local rightPad = hasScrollBar and 1 or 0
            musicHits = {}
            if #renderRows == 0 then
                if not historyLoaded then
                    writePad(4, " Loading messages...", theme.interface.muted, theme.interface.background)
                else
                    writePad(4, " No messages yet.", theme.interface.muted, theme.interface.background)
                    writePad(5, " Press Enter to say hi!", theme.interface.muted, theme.interface.background)
                end
            else
                local endIdx = #renderRows - scrollOffset
                local startIdx = math.max(1, endIdx - vis + 1)
                local y = bodyTop
                for i = startIdx, endIdx do
                    local r = renderRows[i]
                    if r.kind == "gap" then
                        y = y + 1
                    elseif r.kind == "doodle" then
                        local bx = r.mine and math.max(2, w - 13 - rightPad) or 2
                        term.setCursorPos(bx, y)
                        local rowHex = tostring(r.rowHex or "")
                        local validHex = (#rowHex == 12 and rowHex:match("^[0-9a-f]+$") ~= nil)
                        if term.blit and validHex then
                            local okBlit = pcall(term.blit, string.rep(" ", 12), string.rep("0", 12), rowHex)
                            if not okBlit then
                                term.setBackgroundColor(colors.gray)
                                term.write("[Doodle]")
                            end
                        else
                            term.setBackgroundColor(colors.gray)
                            term.write("[Doodle]")
                        end
                        y = y + 1
                    elseif r.kind == "music" or r.kind == "music_sub" then
                        local bw = r.innerW + 2
                        local bx = r.mine and math.max(2, w - bw - rightPad) or 2
                        local bg = (r.kind == "music") and colors.cyan or colors.blue
                        local fg = (r.kind == "music") and colors.black or colors.white
                        term.setCursorPos(bx, y)
                        term.setBackgroundColor(bg)
                        term.setTextColor(fg)
                        local padded = " " .. r.text .. string.rep(" ", math.max(0, r.innerW - #r.text)) .. " "
                        term.write(padded)
                        musicHits[#musicHits + 1] = { y = y, x1 = bx, x2 = bx + bw - 1, shareId = r.shareId, label = r.label }
                        y = y + 1
                    else
                        local bw = r.innerW + 2
                        local bx = r.mine and math.max(2, w - bw - rightPad) or 2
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

            -- Right-edge scrollbar with tappable ^ / v controls
            if hasScrollBar then
                local trackH = math.max(1, vis - 2)
                local thumbPos = (trackH > 1) and math.floor(((maxScroll - scrollOffset) / maxScroll) * (trackH - 1) + 0.5) or 0
                for sy = bodyTop, bodyBottom do
                    term.setCursorPos(w, sy)
                    if sy == bodyTop then
                        term.setBackgroundColor(scrollOffset < maxScroll and colors.lime or colors.gray)
                        term.setTextColor(colors.black)
                        term.write("^")
                    elseif sy == bodyBottom then
                        term.setBackgroundColor(scrollOffset > 0 and colors.lime or colors.gray)
                        term.setTextColor(colors.black)
                        term.write("v")
                    else
                        local ti = sy - (bodyTop + 1)
                        local isThumb = (ti == thumbPos)
                        term.setBackgroundColor(isThumb and colors.yellow or colors.gray)
                        term.setTextColor(isThumb and colors.black or colors.lightGray)
                        term.write(isThumb and "#" or "|")
                    end
                end
            end

            if status ~= "" then
                writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
            end
            writePad(h, " [Enter] Message    [Q] ", theme.interface.text, theme.interface.panel)
            Notify.drawBanner(term, theme)
            end)
        end

        while true do
            local w, h = term.getSize()
            if needsDraw then
                drawThread()
                needsDraw = false
            end

            local ev, a, b, c = os.pullEvent()
            if ev == "timer" and a == hbRef.id then
                ClientNet.send(net, "heartbeat", {})
                if not historyLoaded and not thread.isNewDm then
                    ClientNet.send(net, "msg_history_request", { threadID = thread.id })
                end
                hbRef.id = os.startTimer(config.network.heartbeatInterval)
            elseif ev == "timer" and retryTimer and a == retryTimer then
                retryTimer = nil
                if not historyLoaded and not thread.isNewDm then
                    retryCount = retryCount + 1
                    ClientNet.send(net, "msg_history_request", { threadID = thread.id })
                    if retryCount >= 2 then
                        status = "Syncing with Hub..."
                        needsDraw = true
                    end
                    if retryCount < 6 then
                        retryTimer = os.startTimer(2.5)
                    end
                end
            elseif ev == "cave_notify" or ev == "cave_notify_expire" then
                needsDraw = true
            elseif ev == "rednet_message" then
                if a == net.serverID and type(b) == "table" then
                    if b.type == "msg_history" and b.payload then
                        if b.payload.thread and (b.payload.thread.id == thread.id or thread.isNewDm) then
                            thread.id = b.payload.thread.id
                            thread.name = b.payload.thread.name or thread.name
                            thread.kind = b.payload.thread.kind or thread.kind
                            thread.members = b.payload.thread.members or thread.members
                            thread.memberCount = b.payload.thread.memberCount or thread.memberCount
                            if b.payload.thread.peerPub and Crypto.isValidHex(b.payload.thread.peerPub, 64) then
                                local peerName = b.payload.thread.peer or thread.peer or dmPeerFromId(thread.id, net.username)
                                if peerName then Crypto.pinPeerKey(ks, peerName, b.payload.thread.peerPub) end
                            end
                            thread.isNewDm = false
                            historyLoaded = true
                            retryTimer = nil
                            retryCount = 0
                            status = ""
                            Notify.setActiveThread(thread.id)
                            rawMessages = b.payload.messages or {}
                            redecryptAll()
                            scrollOffset = 0
                            needsDraw = true
                        end
                    elseif b.type == "chat_pubkey_response" and b.payload then
                        if b.payload.username and b.payload.pubKey and Crypto.isValidHex(b.payload.pubKey, 64) then
                            local _, pinSt = Crypto.pinPeerKey(ks, b.payload.username, b.payload.pubKey)
                            if pinSt == "changed" then status = "Peer key updated!" end
                            redecryptAll()
                            needsDraw = true
                        end
                    elseif b.type == "msg_group_key_data" and b.payload and b.payload.threadID == thread.id then
                        if b.payload.wrappedKey then
                            local gk = Crypto.unwrapGroupKey(ks, thread.id, net.username, b.payload.wrappedKey)
                            if gk then
                                redecryptAll()
                                status = ""
                                needsDraw = true
                            end
                        end
                    elseif b.type == "msg_received" and b.payload then
                        if b.payload.threadID == thread.id then
                            local dup = false
                            if b.payload.id then
                                for mi = #rawMessages, math.max(1, #rawMessages - 10), -1 do
                                    if rawMessages[mi].id == b.payload.id then
                                        dup = true
                                        break
                                    end
                                end
                            end
                            if not dup then
                                rawMessages[#rawMessages + 1] = b.payload
                                messages[#messages + 1] = decodeMessageCopy(ks, thread.id, net.username, b.payload)
                                if #rawMessages > 60 then table.remove(rawMessages, 1) end
                                if #messages > 60 then table.remove(messages, 1) end
                            end
                            historyLoaded = true
                            status = ""
                            needsDraw = true
                        else
                            if Notify.pushFromEnvelope(b, net.username) then needsDraw = true end
                        end
                    elseif b.type == "action_result" and b.payload then
                        if b.payload.threadID then
                            thread.id = b.payload.threadID
                            thread.isNewDm = false
                            Notify.setActiveThread(thread.id)
                            needsDraw = true
                        end
                        if b.success == false and b.payload.message then
                            status = tostring(b.payload.message)
                            needsDraw = true
                        end
                    elseif b.type == "error" and b.payload then
                        if b.payload.code == "auth_required" and settings then
                            status = "Reconnecting..."
                            writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
                            local rOk = ClientNet.connectAndJoin(net, settings.username, 3, settings.authToken)
                            if rOk then
                                status = ""
                                ClientNet.send(net, "chat_pubkey_set", { pubKey = ks.pubHex })
                                if not thread.isNewDm then
                                    ClientNet.send(net, "msg_history_request", { threadID = thread.id })
                                end
                            else
                                status = "Hub rebooting..."
                            end
                            needsDraw = true
                        else
                            status = tostring(b.payload.message or "Error")
                            needsDraw = true
                        end
                    else
                        ClientNet.handleIncoming(net, a, b)
                    end
                end
            elseif ev == "char" then
                local ch = tostring(a):lower()
                if ch == "t" then
                    composeAndSend()
                    needsDraw = true
                elseif ch == "i" and thread.kind == "group" then
                    local res = showGroupInfo(net, ks, thread, theme, hbRef)
                    if res == "left" then return end
                    needsDraw = true
                elseif ch == "q" then
                    return
                end
            elseif ev == "key" then
                if a == keys.enter then
                    composeAndSend()
                    needsDraw = true
                elseif a == keys.up then
                    scrollOffset = math.min(maxScroll, scrollOffset + 3)
                    needsDraw = true
                elseif a == keys.down then
                    scrollOffset = math.max(0, scrollOffset - 3)
                    needsDraw = true
                elseif a == keys.pageUp then
                    scrollOffset = math.min(maxScroll, scrollOffset + math.max(4, vis - 2))
                    needsDraw = true
                elseif a == keys.pageDown then
                    scrollOffset = math.max(0, scrollOffset - math.max(4, vis - 2))
                    needsDraw = true
                elseif a == keys.home then
                    scrollOffset = maxScroll
                    needsDraw = true
                elseif a == keys["end"] then
                    scrollOffset = 0
                    needsDraw = true
                elseif a == keys.escape then
                    return
                end
            elseif ev == "mouse_scroll" then
                local nextOff = math.max(0, math.min(maxScroll, scrollOffset - a * 2))
                if nextOff ~= scrollOffset then
                    scrollOffset = nextOff
                    needsDraw = true
                end
            elseif ev == "mouse_click" then
                local nAct, nInfo = Notify.handleClick(b, c, w)
                if nAct == "open" and nInfo and nInfo.threadID and nInfo.threadID ~= thread.id then
                    return nInfo
                elseif nAct then
                    needsDraw = true
                elseif c == 1 and thread.kind == "group" and b >= w - 9 then
                    local res = showGroupInfo(net, ks, thread, theme, hbRef)
                    if res == "left" then return end
                    needsDraw = true
                elseif hasScrollBar and b == w and c >= bodyTop and c <= bodyBottom then
                    if c == bodyTop then
                        scrollOffset = math.min(maxScroll, scrollOffset + 3)
                    elseif c == bodyBottom then
                        scrollOffset = math.max(0, scrollOffset - 3)
                    elseif c < bodyTop + math.floor(vis / 2) then
                        scrollOffset = math.min(maxScroll, scrollOffset + math.max(4, vis - 2))
                    else
                        scrollOffset = math.max(0, scrollOffset - math.max(4, vis - 2))
                    end
                    needsDraw = true
                elseif c == h then
                    if b >= w - 4 then
                        return
                    else
                        composeAndSend()
                        needsDraw = true
                    end
                else
                    for mi = 1, #musicHits do
                        local mh = musicHits[mi]
                        if c == mh.y and b >= mh.x1 and b <= mh.x2 then
                            status = "Loading music..."
                            writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
                            local okSend, rid = ClientNet.send(net, "music_share_get", { id = mh.shareId })
                            local fetched = nil
                            if not okSend then
                                status = tostring(rid or "Send failed")
                            else
                                local dl = os.clock() + 3.5
                                while os.clock() < dl do
                                    local sid, env = ClientNet.receive(0.35)
                                    if sid == net.serverID and type(env) == "table" then
                                        if env.type == "music_share_data" and env.requestID == rid and env.payload then
                                            fetched = env.payload.item
                                            break
                                        elseif env.type == "error" and env.requestID == rid then
                                            status = tostring((env.payload and env.payload.message) or "Share missing")
                                            break
                                        elseif env.type == "msg_received" and env.payload then
                                            if env.payload.threadID == thread.id then
                                                rawMessages[#rawMessages + 1] = env.payload
                                                messages[#messages + 1] = decodeMessageCopy(ks, thread.id, net.username, env.payload)
                                                if #rawMessages > 60 then table.remove(rawMessages, 1) end
                                                if #messages > 60 then table.remove(messages, 1) end
                                            else
                                                Notify.pushFromEnvelope(env, net.username)
                                            end
                                        end
                                    end
                                end
                            end
                            if fetched then
                                local libPath = "/cave_data/music_library.tbl"
                                local lib = Storage.loadTable(libPath, { volume = 1.0, loop = "off", shuffle = false, autoSave = false, searchApi = "", streamApi = "", songs = {}, playlists = {} })
                                if type(lib.songs) ~= "table" then lib.songs = {} end
                                if type(lib.playlists) ~= "table" then lib.playlists = {} end
                                if fetched.kind == "playlist" and type(fetched.tracks) == "table" then
                                    lib.playlists[#lib.playlists + 1] = {
                                        id = Storage.randomId("pl"),
                                        name = tostring(fetched.name or "Shared List"):sub(1, 24),
                                        tracks = fetched.tracks,
                                    }
                                    Storage.saveTable(libPath, lib)
                                    status = "Saved playlist to CaveMusic!"
                                elseif fetched.url then
                                    local exists = false
                                    for si = 1, #lib.songs do
                                        if tostring(lib.songs[si].url or "") == tostring(fetched.url) then
                                            exists = true
                                            break
                                        end
                                    end
                                    if exists then
                                        status = "Already in CaveMusic!"
                                    else
                                        lib.songs[#lib.songs + 1] = {
                                            id = Storage.randomId("trk"),
                                            title = tostring(fetched.name or "Shared Song"):sub(1, 40),
                                            artist = tostring(fetched.artist or ""):sub(1, 28),
                                            url = tostring(fetched.url),
                                            addedAt = Storage.nowEpoch(),
                                        }
                                        Storage.saveTable(libPath, lib)
                                        status = "Saved song to CaveMusic!"
                                    end
                                end
                            elseif status == "Loading music..." then
                                status = "Hub timeout"
                            end
                            needsDraw = true
                            break
                        end
                    end
                end
            end
        end
    end

    local switchTo = runThreadLoop()
    Notify.setActiveThread(nil)
    if switchTo and switchTo.threadID then
        openThread(net, ks, {
            id = switchTo.threadID,
            kind = switchTo.threadKind or "global",
            name = switchTo.threadName or switchTo.sender or "Chat",
        }, settings, theme, hbRef)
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

    -- Load local E2EE keypair and publish ONLY the public key to the Hub
    local ks = Crypto.loadOrCreateKeys()
    ks.owner = net.username
    ClientNet.send(net, "chat_pubkey_set", { pubKey = ks.pubHex })

    local pendingGroupKeyHex = nil
    local pendingGroupMembers = nil

    local cachedThreads = Storage.loadTable(THREAD_CACHE_PATH, nil)
    local threads = (type(cachedThreads) == "table" and #cachedThreads > 0) and cachedThreads or {
        { id = "global", kind = "global", name = "Everyone", memberCount = 1, lastText = "Syncing..." },
    }
    local threadsLoaded = false
    local threadsRetryTimer = os.startTimer(2.0)
    local threadsRetryCount = 0
    local cursor = 1
    local scroll = 0
    local followCursor = true
    local status = ""
    local hbRef = { id = os.startTimer(config.network.heartbeatInterval) }
    local jump = Notify.consumePendingOpenThread()
    if jump and jump.threadID then
        openThread(net, ks, {
            id = jump.threadID,
            kind = jump.threadKind or "global",
            name = jump.threadName or jump.sender or "Chat",
            peer = (jump.threadKind == "dm") and (jump.sender or jump.threadName) or nil,
            isNewDm = (jump.threadKind == "dm"),
        }, settings, theme, hbRef)
    end
    ClientNet.send(net, "msg_threads_request", {})

    local function startNewDm()
        local peer = askInput("New DM", "Friend's username:", "", theme, "Works even if offline")
        if not peer then return end
        local okU, uErr = Storage.isValidUsername(peer)
        if not okU then status = tostring(uErr); return end
        if peer:lower() == net.username:lower() then status = "Pick another player"; return end
        local tid = dmThreadId(net.username, peer)
        openThread(net, ks, { id = tid, kind = "dm", name = peer, peer = peer, isNewDm = true }, settings, theme, hbRef)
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
        pendingGroupKeyHex = Crypto.randomHex(32)
        pendingGroupMembers = members
        ClientNet.send(net, "msg_create_group", { name = gname:sub(1, 18), members = members })
        status = "Creating encrypted grp..."
    end

    local inboxBuf = {}
    local previewCache = {}
    local needsDraw = true
    local w, h = term.getSize()
    local rowStart, maxRows, maxScroll, hasScrollBar, listEnd = 3, 1, 0, false, 3

    local function drawInbox()
        Storage.drawBuffered(term, inboxBuf, function()
            if cursor > #threads then cursor = math.max(1, #threads) end
            if cursor < 1 then cursor = 1 end
            w, h = term.getSize()
            rowStart = 3
            maxRows = math.max(1, math.floor((h - 4) / 2))
            maxScroll = math.max(0, #threads - maxRows)
            hasScrollBar = (maxScroll > 0)
            local rightPad = hasScrollBar and 1 or 0
            if followCursor then
                if cursor <= scroll then scroll = cursor - 1 end
                if cursor > scroll + maxRows then scroll = cursor - maxRows end
                followCursor = false
            end
            if scroll > maxScroll then scroll = maxScroll end
            if scroll < 0 then scroll = 0 end

            term.setBackgroundColor(theme.interface.background)
            term.clear()
            writePad(1, " CaveCorp Messages (" .. tostring(#threads) .. ")", colors.black, colors.lime)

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

                local label = tostring(t.name or "Chat"):sub(1, w - 10 - rightPad)
                local tag = (t.kind ~= "dm") and (" " .. tostring(t.memberCount or 0)) or ""
                term.setCursorPos(6, y)
                term.setBackgroundColor(rowBg)
                term.setTextColor(sel and theme.interface.accent or theme.interface.text)
                term.write(label)
                if tag ~= "" then
                    term.setCursorPos(w - #tag - rightPad, y)
                    term.setTextColor(theme.interface.muted)
                    term.write(tag)
                end

                term.setCursorPos(6, y + 1)
                term.setTextColor(theme.interface.muted)
                term.write(formatPreview(ks, net.username, t, previewCache):sub(1, w - 7 - rightPad))
            end

            -- Right-edge scrollbar with tappable ^ / v controls when list overflows
            listEnd = rowStart + maxRows * 2 - 1
            if hasScrollBar then
                local trackTop = rowStart
                local trackBot = listEnd
                local trackH = math.max(1, (trackBot - trackTop + 1) - 2)
                local thumbPos = (trackH > 1) and math.floor((scroll / maxScroll) * (trackH - 1) + 0.5) or 0
                for sy = trackTop, trackBot do
                    term.setCursorPos(w, sy)
                    if sy == trackTop then
                        term.setBackgroundColor(scroll > 0 and colors.lime or colors.gray)
                        term.setTextColor(colors.black)
                        term.write("^")
                    elseif sy == trackBot then
                        term.setBackgroundColor(scroll < maxScroll and colors.lime or colors.gray)
                        term.setTextColor(colors.black)
                        term.write("v")
                    else
                        local ti = sy - (trackTop + 1)
                        local isThumb = (ti == thumbPos)
                        term.setBackgroundColor(isThumb and colors.yellow or colors.gray)
                        term.setTextColor(isThumb and colors.black or colors.lightGray)
                        term.write(isThumb and "#" or "|")
                    end
                end
            end

            if status ~= "" then
                writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
            elseif hasScrollBar then
                local visEnd = math.min(#threads, scroll + maxRows)
                writePad(h - 1, string.format(" %d-%d/%d   Scroll/Tap ^v", scroll + 1, visEnd, #threads), theme.interface.muted, theme.interface.background)
            end
            writePad(h, " [N]DM [G]Grp   [Q]Home", theme.interface.text, theme.interface.panel)
            Notify.drawBanner(term, theme)
        end)
    end

    while true do
        if needsDraw then
            drawInbox()
            needsDraw = false
        end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            ClientNet.send(net, "msg_threads_request", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "timer" and threadsRetryTimer and a == threadsRetryTimer then
            threadsRetryTimer = nil
            if not threadsLoaded then
                threadsRetryCount = threadsRetryCount + 1
                ClientNet.send(net, "msg_threads_request", {})
                if threadsRetryCount >= 2 then
                    status = "Syncing with Hub..."
                    needsDraw = true
                end
                if threadsRetryCount < 6 then
                    threadsRetryTimer = os.startTimer(2.5)
                end
            end
        elseif ev == "cave_notify" or ev == "cave_notify_expire" then
            needsDraw = true
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" then
                if b.type == "msg_threads" and b.payload and type(b.payload.threads) == "table" then
                    if #b.payload.threads > 0 then
                        threads = b.payload.threads
                        for ti = 1, #threads do
                            local tt = threads[ti]
                            if tt.kind == "dm" and tt.peer and tt.peerPub and Crypto.isValidHex(tt.peerPub, 64) then
                                Crypto.pinPeerKey(ks, tt.peer, tt.peerPub)
                            end
                        end
                        Storage.saveTable(THREAD_CACHE_PATH, threads)
                    end
                    threadsLoaded = true
                    threadsRetryTimer = nil
                    threadsRetryCount = 0
                    if status == "Syncing with Hub..." or status == "Reconnecting..." then
                        status = ""
                    end
                    needsDraw = true
                elseif b.type == "msg_group_result" and b.payload then
                    status = tostring(b.payload.message or "")
                    if b.success and b.payload.threadID and pendingGroupKeyHex then
                        local gid = b.payload.threadID
                        ks.groupKeys[gid] = pendingGroupKeyHex
                        Crypto.saveKeys(ks)
                        local selfWk = Crypto.wrapGroupKey(ks, gid, net.username, ks.pubHex, pendingGroupKeyHex)
                        if selfWk then
                            ClientNet.send(net, "msg_group_key_set", { threadID = gid, username = net.username, wrappedKey = selfWk })
                        end
                        if pendingGroupMembers then
                            for _, mu in ipairs(pendingGroupMembers) do
                                local pub = fetchPubKeySync(net, ks, mu, 1.5)
                                if pub then
                                    local wk = Crypto.wrapGroupKey(ks, gid, mu, pub, pendingGroupKeyHex)
                                    if wk then
                                        ClientNet.send(net, "msg_group_key_set", { threadID = gid, username = mu, wrappedKey = wk })
                                    end
                                end
                            end
                        end
                        pendingGroupKeyHex = nil
                        pendingGroupMembers = nil
                    end
                    if type(b.payload.threads) == "table" and #b.payload.threads > 0 then
                        threads = b.payload.threads
                        Storage.saveTable(THREAD_CACHE_PATH, threads)
                        threadsLoaded = true
                    else
                        ClientNet.send(net, "msg_threads_request", {})
                    end
                    if b.success and b.payload.threadID then
                        for _, t in ipairs(threads) do
                            if t.id == b.payload.threadID then
                                openThread(net, ks, t, settings, theme, hbRef)
                                ClientNet.send(net, "msg_threads_request", {})
                                break
                            end
                        end
                    end
                    needsDraw = true
                elseif b.type == "msg_received" then
                    Notify.pushFromEnvelope(b, net.username)
                    ClientNet.send(net, "msg_threads_request", {})
                    needsDraw = true
                elseif b.type == "admin_broadcast" then
                    Notify.pushBroadcast(b)
                    needsDraw = true
                elseif b.type == "error" and b.payload then
                    if b.payload.code == "auth_required" then
                        status = "Reconnecting..."
                        writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
                        local rOk = ClientNet.connectAndJoin(net, settings.username, 3, settings.authToken)
                        if rOk then
                            status = ""
                            ClientNet.send(net, "msg_threads_request", {})
                        else
                            status = "Hub rebooting..."
                        end
                    else
                        status = tostring(b.payload.message or "Hub error")
                    end
                    needsDraw = true
                else
                    ClientNet.handleIncoming(net, a, b)
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then
                cursor = cursor > 1 and cursor - 1 or #threads
                followCursor = true
                needsDraw = true
            elseif ch == "s" then
                cursor = cursor < #threads and cursor + 1 or 1
                followCursor = true
                needsDraw = true
            elseif ch == "n" then
                startNewDm()
                needsDraw = true
            elseif ch == "g" then
                startNewGroup()
                needsDraw = true
            elseif ch == "r" then
                ClientNet.send(net, "msg_threads_request", {})
                status = "Refreshed"
                needsDraw = true
            elseif ch == "q" then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "key" then
            if a == keys.up then
                cursor = cursor > 1 and cursor - 1 or #threads
                followCursor = true
                needsDraw = true
            elseif a == keys.down then
                cursor = cursor < #threads and cursor + 1 or 1
                followCursor = true
                needsDraw = true
            elseif a == keys.pageUp then
                cursor = math.max(1, cursor - maxRows)
                followCursor = true
                needsDraw = true
            elseif a == keys.pageDown then
                cursor = math.min(math.max(1, #threads), cursor + maxRows)
                followCursor = true
                needsDraw = true
            elseif a == keys.home then
                cursor = 1; scroll = 0; followCursor = true
                needsDraw = true
            elseif a == keys["end"] then
                cursor = math.max(1, #threads); scroll = maxScroll; followCursor = true
                needsDraw = true
            elseif a == keys.enter and threads[cursor] then
                status = ""
                openThread(net, ks, threads[cursor], settings, theme, hbRef)
                ClientNet.send(net, "msg_threads_request", {})
                needsDraw = true
            elseif a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_scroll" then
            if maxScroll > 0 then
                scroll = math.max(0, math.min(maxScroll, scroll + a))
                followCursor = false
                needsDraw = true
            end
        elseif ev == "mouse_click" then
            local nAct, nInfo = Notify.handleClick(b, c, w)
            if nAct == "open" and nInfo and nInfo.threadID then
                openThread(net, ks, {
                    id = nInfo.threadID,
                    kind = nInfo.threadKind or "global",
                    name = nInfo.threadName or nInfo.sender or "Chat",
                }, settings, theme, hbRef)
                ClientNet.send(net, "msg_threads_request", {})
                needsDraw = true
            elseif nAct then
                needsDraw = true
            elseif hasScrollBar and b == w and c >= rowStart and c <= listEnd then
                local mid = rowStart + maxRows
                if c == rowStart then
                    scroll = math.max(0, scroll - 1)
                elseif c == listEnd then
                    scroll = math.min(maxScroll, scroll + 1)
                elseif c < mid then
                    scroll = math.max(0, scroll - maxRows)
                else
                    scroll = math.min(maxScroll, scroll + maxRows)
                end
                followCursor = false
                needsDraw = true
            elseif c == h then
                if b <= 7 then startNewDm(); needsDraw = true
                elseif b <= 15 then startNewGroup(); needsDraw = true
                else ClientNet.disconnect(net); return end
            elseif c >= rowStart and c <= listEnd then
                local slot = math.floor((c - rowStart) / 2) + 1
                local idx = scroll + slot
                if threads[idx] then
                    cursor = idx
                    followCursor = true
                    status = ""
                    openThread(net, ks, threads[idx], settings, theme, hbRef)
                    ClientNet.send(net, "msg_threads_request", {})
                    needsDraw = true
                end
            end
        end
    end
end

return MessagesApp
