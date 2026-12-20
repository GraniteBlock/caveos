-- pebble/apps/mail.lua
-- Persistent Pebble Mail inbox stored on the Home Server Hub (works even when offline!).

local config = require("pebble.shared.config")
local ClientNet = require("pebble.chess.client_net")

local MailApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function prompt(title, label, theme)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " " .. title, theme.interface.text, theme.interface.panel)
    writePad(3, " " .. label, theme.interface.muted, theme.interface.background)
    writePad(5, string.rep(" ", w), theme.interface.text, theme.interface.panel)
    writePad(h, " Enter=Next  Empty=Cancel", theme.interface.muted, theme.interface.background)
    term.setCursorPos(2, 5)
    term.setTextColor(theme.interface.text)
    term.setBackgroundColor(theme.interface.panel)
    term.setCursorBlink(true)
    local val = read()
    term.setCursorBlink(false)
    if not val then return nil end
    return val:gsub("^%s+", ""):gsub("%s+$", "")
end

function MailApp.run(settings, theme)
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end

    local inbox = {}
    local cursor = 1
    local status = ""
    ClientNet.send(net, "mail_list_request", {})
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    local function readMsg(m)
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " From: " .. tostring(m.from), theme.interface.text, theme.interface.panel)
        local text = tostring(m.body or "")
        local row = 3
        local pos = 1
        while pos <= #text and row < h - 1 do
            writePad(row, " " .. text:sub(pos, pos + w - 2), theme.interface.text, theme.interface.background)
            pos = pos + w - 1
            row = row + 1
        end
        writePad(h, " [X] Delete  [Q] Back", theme.interface.text, theme.interface.panel)
        while true do
            local _, k = os.pullEvent("key")
            if k == keys.x then
                ClientNet.send(net, "mail_delete", { id = m.id })
                return
            elseif k == keys.q or k == keys.escape or k == keys.enter then
                return
            end
        end
    end

    while true do
        if cursor > #inbox then cursor = math.max(1, #inbox) end
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Pebble Mail (" .. #inbox .. ")", theme.interface.text, theme.interface.panel)
        if #inbox == 0 then
            writePad(4, " Inbox empty.", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(#inbox, h - 4) do
                local m = inbox[i]
                local sel = (i == cursor)
                local line = (sel and ">" or " ") .. " " .. tostring(m.from):sub(1, 8) .. ": " .. tostring(m.body):sub(1, 13)
                writePad(2 + i, line, sel and theme.interface.accent or theme.interface.text,
                    sel and theme.interface.panel or theme.interface.background)
            end
        end
        if status ~= "" then
            writePad(h - 1, " " .. status, theme.interface.accent, theme.interface.background)
        end
        writePad(h, " [N]New Ent=Read [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" then
                if b.type == "mail_list" and b.payload and type(b.payload.messages) == "table" then
                    inbox = b.payload.messages
                elseif b.type == "mail_result" and b.payload then
                    status = tostring(b.payload.message or "Sent")
                    ClientNet.send(net, "mail_list_request", {})
                else
                    ClientNet.handleIncoming(net, a, b)
                end
            end
        elseif ev == "key" then
            if a == keys.up or a == keys.w then cursor = cursor > 1 and cursor - 1 or math.max(1, #inbox)
            elseif a == keys.down or a == keys.s then cursor = cursor < #inbox and cursor + 1 or 1
            elseif a == keys.n then
                local recipient = prompt("New Mail", "To username:", theme)
                if recipient and recipient ~= "" then
                    local body = prompt("Message", "Text (max 160):", theme)
                    if body and body ~= "" then
                        ClientNet.send(net, "mail_send", { to = recipient, body = body:sub(1, 160) })
                        status = "Sending..."
                    end
                end
            elseif a == keys.enter and inbox[cursor] then
                readMsg(inbox[cursor])
            elseif a == keys.q or a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        end
    end
end

return MailApp
