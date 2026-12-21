-- cave/apps/coins.lua
-- CaveCoins (EXPERIMENTAL MODE) app for CaveOS (26x20).
-- Protected behind the Hub's password-locked Experimental Mode.
-- Experimental Mode currently includes CaveCoins ONLY.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Auth = require("cave.shared.auth")
local Notify = require("cave.os.notify")

local CoinsApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function askInput(title, label, theme, hint, masked)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background)
    term.clear()
    writePad(1, " " .. tostring(title or "Input"), colors.black, colors.yellow)
    writePad(3, " " .. tostring(label or ""), theme.interface.muted, theme.interface.background)
    writePad(5, string.rep(" ", w), theme.interface.text, theme.interface.panel)
    if hint then
        writePad(7, " " .. tostring(hint), theme.interface.muted, theme.interface.background)
    end
    writePad(h, " Enter=OK   Empty=Cancel", theme.interface.muted, theme.interface.panel)
    Notify.setInputBusy(true)
    term.setCursorPos(2, 5)
    term.setTextColor(theme.interface.text)
    term.setBackgroundColor(theme.interface.panel)
    term.setCursorBlink(true)
    local raw = masked and read("*") or read()
    term.setCursorBlink(false)
    Notify.setInputBusy(false)
    if not raw then return nil end
    local clean = raw:gsub("^%s+", ""):gsub("%s+$", "")
    if clean == "" then return nil end
    return clean
end

local function waitReply(net, types, timeoutSec)
    local wanted = {}
    for _, t in ipairs(types) do wanted[t] = true end
    local t = os.startTimer(timeoutSec or 3.5)
    while true do
        local ev, a, b = os.pullEvent()
        if ev == "timer" and a == t then
            return nil
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" and wanted[b.type] then
            return b
        end
    end
end

function CoinsApp.run(settings, theme)
    local net = ClientNet.new()
    local mOk, mErr = ClientNet.ensureModem()
    if not mOk then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " No Ender Modem", theme.interface.text, theme.interface.error)
        writePad(4, " Attach an Ender Modem.", theme.interface.text, theme.interface.background)
        if mErr then writePad(6, " " .. tostring(mErr), theme.interface.muted, theme.interface.background) end
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " CaveCoins [EXP]", colors.black, colors.yellow)
    writePad(3, " Connecting...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Hub Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    ClientNet.send(net, "exp_status_request", {})
    local expResp = waitReply(net, { "exp_status" }, 4)
    local exp = (expResp and expResp.payload) or {}

    if not exp.expEnabled and not exp.sessionUnlocked then
        local lockMsg = exp.expHasPassword and "Enter password to test" or "Set pw in Hub [5] Exp"
        while true do
            term.setBackgroundColor(theme.interface.background); term.clear()
            writePad(1, " Experimental Locked", colors.white, colors.orange)
            writePad(4, " CaveCoins is inside", theme.interface.text, theme.interface.background)
            writePad(5, " Experimental Mode.", theme.interface.text, theme.interface.background)
            writePad(8, " " .. lockMsg, colors.yellow, theme.interface.background)
            if exp.expHasPassword then
                writePad(11, " [Enter] Unlock w/ Pw", colors.lime, theme.interface.background)
            end
            writePad(20, " [Q] Back to Home", theme.interface.text, theme.interface.panel)
            local ev, a, b, c = os.pullEvent()
            if ev == "char" and tostring(a):lower() == "q" then
                ClientNet.disconnect(net); return
            elseif ev == "key" and a == keys.escape then
                ClientNet.disconnect(net); return
            elseif exp.expHasPassword and ((ev == "key" and a == keys.enter) or (ev == "mouse_click" and c == 11)) then
                local pw = askInput("Experimental Mode", "Password:", theme, "CaveCoins preview", true)
                if pw then
                    local tok = Auth.deriveClientToken("cave_exp", pw)
                    ClientNet.send(net, "exp_unlock_request", { passwordToken = tok })
                    local uResp = waitReply(net, { "exp_unlock_result" }, 3.5)
                    if uResp and uResp.success then
                        break
                    else
                        lockMsg = (uResp and uResp.payload and uResp.payload.message) or "Wrong password"
                    end
                end
            elseif ev == "mouse_click" and c == 20 then
                ClientNet.disconnect(net); return
            end
        end
    end

    local tab = "wallet" -- "wallet" | "ranks" | "log"
    local state = { balance = 0, totalMinted = 0, dailyReady = false, dailyAmount = 25, leaderboard = {}, txLog = {} }
    local status = ""
    local hbRef = { id = os.startTimer(config.network.heartbeatInterval) }
    ClientNet.send(net, "coins_state_request", {})

    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " CaveCoins [EXP]", colors.black, colors.yellow)

        if tab == "wallet" then
            writePad(3, " Balance:", theme.interface.muted, theme.interface.background)
            writePad(4, "  " .. tostring(math.floor(state.balance or 0)) .. " CC", colors.lime, theme.interface.background)
            writePad(6, " Supply: " .. tostring(math.floor(state.totalMinted or 0)) .. " CC", theme.interface.muted, theme.interface.background)
            writePad(8, " [S] Send Coins", theme.interface.accent, theme.interface.background)
            local dTxt = state.dailyReady and (" [C] Claim +" .. tostring(state.dailyAmount or 25) .. " CC") or " [C] Daily Claimed"
            writePad(9, dTxt, state.dailyReady and colors.yellow or theme.interface.muted, theme.interface.background)
            writePad(11, " [L] Leaderboard", theme.interface.text, theme.interface.background)
            writePad(12, " [H] Recent Ledger", theme.interface.text, theme.interface.background)
            writePad(14, " Only feature in EXP:", theme.interface.muted, theme.interface.background)
            writePad(15, " CaveCoins (test v1)", theme.interface.muted, theme.interface.background)
        elseif tab == "ranks" then
            writePad(3, " Top Balances:", colors.yellow, theme.interface.background)
            local lb = state.leaderboard or {}
            if #lb == 0 then
                writePad(5, " No wallets yet.", theme.interface.muted, theme.interface.background)
            else
                for i = 1, math.min(#lb, h - 5) do
                    local r = lb[i]
                    writePad(3 + i, string.format(" %d. %-12s %dPC", i, tostring(r.username):sub(1, 12), math.floor(r.balance or 0)), theme.interface.text, theme.interface.background)
                end
            end
        elseif tab == "log" then
            writePad(3, " Recent Transactions:", colors.yellow, theme.interface.background)
            local tx = state.txLog or {}
            if #tx == 0 then
                writePad(5, " No transactions yet.", theme.interface.muted, theme.interface.background)
            else
                local startIdx = math.max(1, #tx - (h - 6))
                local ry = 4
                for i = #tx, startIdx, -1 do
                    local item = tx[i]
                    local line = string.format(" %s>%s %d", tostring(item.from):sub(1, 6), tostring(item.to):sub(1, 6), math.floor(item.amount or 0))
                    writePad(ry, line, theme.interface.text, theme.interface.background)
                    ry = ry + 1
                end
            end
        end

        if status ~= "" then writePad(h - 1, " " .. status, colors.lime, theme.interface.background) end
        writePad(h, " [W]Wal [L]Top [H]Log [Q]X", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "coins_state" and b.payload then
                state = b.payload
            elseif b.type == "coins_result" and b.payload then
                status = tostring(b.payload.message or "")
                if type(b.payload.state) == "table" then state = b.payload.state end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then tab = "wallet"; status = ""
            elseif ch == "l" then tab = "ranks"; status = ""; ClientNet.send(net, "coins_state_request", {})
            elseif ch == "h" then tab = "log"; status = ""; ClientNet.send(net, "coins_state_request", {})
            elseif ch == "r" then ClientNet.send(net, "coins_state_request", {})
            elseif ch == "c" then
                ClientNet.send(net, "coins_claim_daily", {})
            elseif ch == "s" then
                local toUser = askInput("Send Coins", "Recipient username:", theme, "Works even if offline", false)
                if toUser then
                    local rawAmt = askInput("Amount", "How many PC?", theme, "Bal: " .. tostring(state.balance or 0) .. " PC", false)
                    local n = tonumber(rawAmt)
                    if n and n > 0 then
                        ClientNet.send(net, "coins_send", { to = toUser, amount = math.floor(n) })
                        status = "Sending..."
                    end
                end
            elseif ch == "q" then
                ClientNet.disconnect(net); return
            end
        elseif ev == "key" and a == keys.escape then
            ClientNet.disconnect(net); return
        elseif ev == "mouse_click" then
            if c == h then
                if b <= 7 then tab = "wallet"
                elseif b <= 14 then tab = "ranks"; ClientNet.send(net, "coins_state_request", {})
                elseif b <= 21 then tab = "log"; ClientNet.send(net, "coins_state_request", {})
                else ClientNet.disconnect(net); return end
            elseif tab == "wallet" and c == 8 then
                local toUser = askInput("Send Coins", "Recipient username:", theme, "Works even if offline", false)
                if toUser then
                    local rawAmt = askInput("Amount", "How many PC?", theme, "Bal: " .. tostring(state.balance or 0) .. " PC", false)
                    local n = tonumber(rawAmt)
                    if n and n > 0 then
                        ClientNet.send(net, "coins_send", { to = toUser, amount = math.floor(n) })
                    end
                end
            elseif tab == "wallet" and c == 9 then
                ClientNet.send(net, "coins_claim_daily", {})
            end
        end
    end
end

return CoinsApp
