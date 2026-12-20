-- pebble/apps/chat.lua
-- Live global Pebble Chat relayed through the Home Server Hub over Ender Modems.

local config = require("pebble.shared.config")
local ClientNet = require("pebble.chess.client_net")

local ChatApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

function ChatApp.run(settings, theme)
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end
    writePad(1, " Pebble Chat", theme.interface.text, theme.interface.panel)
    writePad(3, " Connecting...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Server Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key"); return
    end

    local messages = {}
    ClientNet.send(net, "chat_history_request", {})
    local hbTimer = os.startTimer(config.network.heartbeatInterval)

    local function composeAndSend()
        local w, h = term.getSize()
        writePad(h, "> ", theme.interface.text, theme.interface.panel)
        term.setCursorPos(3, h)
        term.setTextColor(theme.interface.text)
        term.setBackgroundColor(theme.interface.panel)
        term.setCursorBlink(true)
        local text = read()
        term.setCursorBlink(false)
        if text and text ~= "" then
            text = text:gsub("^%s+", ""):gsub("%s+$", "")
            if text ~= "" then
                ClientNet.send(net, "chat_send", { text = text:sub(1, 120) })
            end
        end
        return w
    end

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Pebble Chat", theme.interface.text, theme.interface.panel)

        -- Wrap long lines simply so every message is readable on 26-col pocket screens.
        local wrapped = {}
        for _, m in ipairs(messages) do
            local line = tostring(m.sender) .. ": " .. tostring(m.text)
            local pos = 1
            while pos <= #line do
                wrapped[#wrapped + 1] = { sender = m.sender, text = line:sub(pos, pos + w - 2) }
                pos = pos + w - 1
            end
        end

        local vis = h - 3
        local startIdx = math.max(1, #wrapped - vis + 1)
        if #wrapped == 0 then
            writePad(3, " No messages yet.", theme.interface.muted, theme.interface.background)
        else
            for i = startIdx, #wrapped do
                local wm = wrapped[i]
                writePad(2 + (i - startIdx), " " .. wm.text,
                    wm.sender == net.username and theme.interface.accent or theme.interface.text,
                    theme.interface.background)
            end
        end
        writePad(h, " [Enter] Type   [Q] Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbTimer then
            ClientNet.send(net, "heartbeat", {})
            hbTimer = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" then
            if a == net.serverID and type(b) == "table" then
                if b.type == "chat_history" and b.payload and type(b.payload.messages) == "table" then
                    messages = b.payload.messages
                elseif b.type == "chat_message" and b.payload then
                    messages[#messages + 1] = b.payload
                    if #messages > 40 then table.remove(messages, 1) end
                else
                    ClientNet.handleIncoming(net, a, b)
                end
            end
        elseif ev == "key" then
            if a == keys.enter or a == keys.t then
                composeAndSend()
            elseif a == keys.q or a == keys.escape then
                ClientNet.disconnect(net)
                return
            end
        elseif ev == "mouse_click" and c == h then
            if b >= 16 then
                ClientNet.disconnect(net)
                return
            else
                composeAndSend()
            end
        end
    end
end

return ChatApp
