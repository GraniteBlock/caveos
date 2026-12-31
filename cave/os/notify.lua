-- cave/os/notify.lua
-- System-wide message pop-up notification manager & 2-row pocket banner renderer.

local Storage = require("cave.shared.storage")
local okCrypto, Crypto = pcall(require, "cave.shared.crypto")
if not okCrypto then Crypto = nil end

local Notify = {}

local current = nil
local queue = {}
local activeThreadID = nil
local pendingOpen = nil
local inputBusy = false
local seenOrder = {}
local seenMap = {}
local unreadCount = 0

local function markSeen(id)
    if type(id) ~= "string" or id == "" then return false end
    if seenMap[id] then return true end
    seenMap[id] = true
    seenOrder[#seenOrder + 1] = id
    while #seenOrder > 40 do
        local old = table.remove(seenOrder, 1)
        if old then seenMap[old] = nil end
    end
    return false
end

function Notify.getUnreadCount()
    return unreadCount or 0
end

function Notify.clearUnread()
    unreadCount = 0
    if os.queueEvent then
        os.queueEvent("cave_notify")
    end
end

function Notify.decrementUnread(amt)
    local a = amt or 1
    unreadCount = math.max(0, (unreadCount or 0) - a)
    if os.queueEvent then
        os.queueEvent("cave_notify")
    end
end

function Notify.setActiveThread(tid)
    activeThreadID = tid
end

function Notify.getActiveThread()
    return activeThreadID
end

function Notify.setInputBusy(flag)
    inputBusy = (flag == true)
end

function Notify.setPendingOpenThread(info)
    pendingOpen = info
end

function Notify.consumePendingOpenThread()
    local p = pendingOpen
    pendingOpen = nil
    return p
end

local function advanceQueue(now)
    while #queue > 0 do
        local nxt = table.remove(queue, 1)
        if nxt then
            nxt.expiresAt = now + (nxt.durationMs or 5000)
            current = nxt
            return current
        end
    end
    current = nil
    return nil
end

local function enqueueToast(toast)
    local now = Storage.nowEpoch()
    if not current or now >= (current.expiresAt or 0) then
        toast.expiresAt = now + (toast.durationMs or 5000)
        current = toast
    else
        -- Keep queue crisp (max 6 waiting toasts)
        if #queue >= 6 then table.remove(queue, 1) end
        queue[#queue + 1] = toast
    end
    if os.queueEvent then
        os.queueEvent("cave_notify", toast.id or "toast")
    end
    return true, toast
end

function Notify.getActive()
    local now = Storage.nowEpoch()
    if not current then
        return advanceQueue(now)
    end
    if now >= (current.expiresAt or 0) then
        return advanceQueue(now)
    end
    return current
end

function Notify.getQueueCount()
    return #queue
end

function Notify.dismiss()
    advanceQueue(Storage.nowEpoch())
end

function Notify.pushToast(title, body, kind, durationMs)
    return enqueueToast({
        id = Storage.randomId("toast"),
        sender = "CaveOS",
        threadID = nil,
        threadKind = kind or "game",
        threadName = "",
        title = tostring(title or "Notice"),
        body = tostring(body or ""),
        at = Storage.nowEpoch(),
        durationMs = durationMs or 4200,
    })
end

function Notify.pushFromEnvelope(msg, myUsername)
    if type(msg) ~= "table" or msg.type ~= "msg_received" then return false end
    local p = msg.payload
    if type(p) ~= "table" then return false end
    if markSeen(p.id) then return false end

    local sender = tostring(p.sender or "?")
    if myUsername and myUsername ~= "" and sender:lower() == tostring(myUsername):lower() then
        return false
    end
    if activeThreadID and p.threadID == activeThreadID then
        return false
    end

    local kind = tostring(p.threadKind or "global")
    local tName = tostring(p.threadName or "Chat")
    local title
    if kind == "dm" or tostring(p.threadID or ""):sub(1, 3) == "dm:" then
        kind = "dm"
        title = "DM: " .. sender
    elseif kind == "group" then
        title = tName:sub(1, 9) .. ": " .. sender
    else
        title = "All: " .. sender
    end

    local now = Storage.nowEpoch()
    unreadCount = unreadCount + 1
    local rawBody = tostring(p.text or "")
    if Crypto and Crypto.isEncrypted(rawBody) then
        local ks = Crypto.loadOrCreateKeys()
        local dec, okDec = Crypto.decryptThreadMessage(ks, p.threadID or "global", myUsername, sender, rawBody)
        rawBody = okDec and dec or "[Encrypted message]"
    end
    if rawBody:sub(1, 7) == "DOODLE:" then
        rawBody = "[Doodle]"
    elseif rawBody:sub(1, 6) == "MUSIC:" then
        local rest = rawBody:sub(7)
        local sep = rest:find("|", 1, true)
        local lbl = sep and rest:sub(sep + 1) or "Shared Music"
        rawBody = "[Music] " .. lbl
    end
    return enqueueToast({
        id = p.id,
        sender = sender,
        threadID = p.threadID or "global",
        threadKind = kind,
        threadName = tName,
        title = title,
        body = rawBody,
        at = p.at or now,
        durationMs = 5000,
    })
end

function Notify.pushBroadcast(msg)
    if type(msg) ~= "table" or msg.type ~= "admin_broadcast" then return false end
    local p = msg.payload
    if type(p) ~= "table" then return false end
    if p.id and markSeen(p.id) then return false end
    local now = Storage.nowEpoch()
    return enqueueToast({
        id = p.id or Storage.randomId("bcast"),
        sender = tostring(p.sender or "CaveCorp"),
        threadID = "global",
        threadKind = "broadcast",
        threadName = "CaveCorp",
        title = tostring(p.title or "CaveCorp Alert"),
        body = tostring(p.text or ""),
        at = p.at or now,
        durationMs = 7500,
    })
end

function Notify.drawBanner(target, theme)
    if inputBusy then return false end
    local t = target or term
    if not t or not t.getSize or not t.setCursorPos or not t.write then return false end
    local n = Notify.getActive()
    if not n then return false end

    local w = t.getSize()
    local isBroadcast = (n.threadKind == "broadcast")
    local isGame = (n.threadKind == "game")
    local headerBg = isBroadcast and colors.yellow or (isGame and colors.cyan or colors.lime)
    local prefix = isBroadcast and " ! " or (isGame and " > " or " * ")
    local qTag = (#queue > 0) and ("+" .. tostring(#queue) .. " ") or ""
    local titleSpace = math.max(4, w - 7 - #qTag)
    local topLeft = prefix .. tostring(n.title):sub(1, titleSpace)
    local rightTxt = qTag .. "[X] "
    local pad1 = math.max(0, w - #topLeft - #rightTxt)
    local line1 = topLeft .. string.rep(" ", pad1) .. rightTxt

    t.setCursorPos(1, 1)
    t.setBackgroundColor(headerBg)
    t.setTextColor(colors.black)
    t.write(line1:sub(1, w))

    local body = " " .. tostring(n.body):sub(1, math.max(1, w - 2))
    if #body < w then
        body = body .. string.rep(" ", w - #body)
    else
        body = body:sub(1, w)
    end
    t.setCursorPos(1, 2)
    t.setBackgroundColor(colors.black)
    t.setTextColor(isBroadcast and colors.yellow or (isGame and colors.cyan or colors.white))
    t.write(body)
    return true
end

function Notify.handleClick(x, y, w)
    local n = Notify.getActive()
    if not n or not y or y > 2 then return nil end
    local sw = w or (term and term.getSize and term.getSize()) or 26
    if x and x >= sw - 3 then
        Notify.dismiss()
        return "dismissed"
    end
    if n.threadKind == "broadcast" or n.threadKind == "game" then
        Notify.dismiss()
        return "dismissed"
    end
    local info = {
        threadID = n.threadID,
        threadKind = n.threadKind,
        threadName = n.threadName,
        sender = n.sender,
    }
    Notify.dismiss()
    Notify.clearUnread()
    return "open", info
end

return Notify
