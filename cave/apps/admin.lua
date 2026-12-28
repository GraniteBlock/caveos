-- cave/apps/admin.lua
-- CaveCorp Remote Admin Console for Pocket Computers (26x20).
-- Allows the Owner (default "Granite", editable on Hub) and Admins to manage
-- players, inspect ALL chat messages (global/groups/DMs), send broadcasts,
-- toggle maintenance mode, and control password-locked Experimental Mode.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Auth = require("cave.shared.auth")
local Notify = require("cave.os.notify")

local AdminApp = {}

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
    writePad(1, " " .. tostring(title or "Input"), theme.interface.text, theme.interface.panel)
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

local function waitReply(net, reqType, timeoutSec)
    local t = os.startTimer(timeoutSec or 3.5)
    while true do
        local ev, a, b = os.pullEvent()
        if ev == "timer" and a == t then
            return nil
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == reqType then
                return b
            elseif b.type == "error" and b.payload then
                return b
            end
        end
    end
end

local function inspectChatThread(net, thread, theme, hbRef)
    local messages = {}
    local scroll = 0
    ClientNet.send(net, "admin_chat_history_request", { threadID = thread.id })

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " " .. tostring(thread.name or thread.id):sub(1, w - 2), colors.black, colors.cyan)

        local lines = {}
        local maxLen = math.max(10, w - 2)
        for _, m in ipairs(messages) do
            local head = tostring(m.sender or "[ENC]") .. ":"
            local full = head .. " " .. tostring(m.text or "")
            local pos = 1
            while pos <= #full do
                lines[#lines + 1] = { text = full:sub(pos, pos + maxLen - 1), isHead = (pos == 1) }
                pos = pos + maxLen
            end
        end
        local avail = h - 2
        local endIdx = math.max(0, #lines - scroll)
        local startIdx = math.max(1, endIdx - avail + 1)
        if #lines == 0 then
            writePad(4, " No messages yet.", theme.interface.muted, theme.interface.background)
        else
            local ry = 2
            for i = startIdx, endIdx do
                if ry >= h then break end
                local ln = lines[i]
                writePad(ry, " " .. ln.text, ln.isHead and theme.interface.accent or theme.interface.muted, theme.interface.background)
                ry = ry + 1
            end
        end
        writePad(h, " [W/S]Scroll [R]Ref [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "admin_chat_history" and b.payload and b.payload.threadID == thread.id then
                messages = b.payload.messages or {}
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then scroll = scroll + 2
            elseif ch == "s" then scroll = math.max(0, scroll - 2)
            elseif ch == "r" then ClientNet.send(net, "admin_chat_history_request", { threadID = thread.id })
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.up then scroll = scroll + 2
            elseif a == keys.down then scroll = math.max(0, scroll - 2)
            elseif a == keys.escape then return end
        elseif ev == "mouse_click" and c == h and b >= 18 then
            return
        end
    end
end

local function playerActionMenu(net, p, isOwner, expEnabled, theme, hbRef)
    local acts = {
        { id = "kick", label = "Kick Player" },
        { id = p.muted and "unmute" or "mute", label = p.muted and "Unmute Chat" or "Mute Chat" },
        { id = p.banned and "unban" or "ban", label = p.banned and "Unban Player" or "Ban Player" },
    }
    if isOwner then
        acts[#acts + 1] = {
            id = (p.role == "admin") and "remove_admin" or "set_admin",
            label = (p.role == "admin") and "Remove Admin" or "Make Admin",
        }
        if p.role ~= "owner" then
            acts[#acts + 1] = {
                id = p.isShopkeep and "remove_shopkeep" or "set_shopkeep",
                label = p.isShopkeep and "Revoke Shopkeep" or "Verify Shopkeep",
            }
        end
        acts[#acts + 1] = { id = "reset_password", label = "Reset Password" }
        acts[#acts + 1] = { id = "coins_mint", label = "Mint Coins (+C$)" }
        acts[#acts + 1] = { id = "coins_set", label = "Set Coins (=C$)" }
    end
    if p.role ~= "owner" and (isOwner or p.role ~= "admin") then
        acts[#acts + 1] = { id = "delete_account", label = "Delete Account" }
    end

    local cursor = 1
    local status = ""
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        local rTag = p.role == "owner" and "OWN" or (p.role == "admin" and "ADM" or (p.isShopkeep and "SHP" or "PLY"))
        writePad(1, " " .. tostring(p.username):sub(1, 14) .. " [" .. rTag .. "]", colors.black, colors.yellow)
        writePad(2, string.format(" %s | C$%d", p.online and "ONLINE" or "OFFLINE", math.floor(p.coins or 0)), theme.interface.muted, theme.interface.background)
        if p.banned then writePad(3, " Status: BANNED", colors.red, theme.interface.background)
        elseif p.muted then writePad(3, " Status: MUTED", colors.orange, theme.interface.background) end

        for i = 1, #acts do
            local sel = (i == cursor)
            local fg = sel and colors.black or (acts[i].id == "delete_account" and colors.red or theme.interface.text)
            writePad(4 + i, (sel and "> " or "  ") .. acts[i].label, fg, sel and theme.interface.accent or theme.interface.background)
        end
        if status ~= "" then
            writePad(h - 1, " " .. status, colors.lime, theme.interface.background)
        end
        writePad(h, " Ent=Do  [Q]Back", theme.interface.text, theme.interface.panel)

        local function runSelected()
            local act = acts[cursor]
            local payload = { action = act.id, username = p.username }
            if act.id == "coins_mint" or act.id == "coins_set" then
                local rawAmt = askInput(act.label, "Amount of C$:", theme, expEnabled and "CaveCoins active" or "EXP mode (pre-adjust)", false)
                local n = tonumber(rawAmt)
                if not n then return end
                payload.amount = math.floor(n)
            elseif act.id == "delete_account" then
                local confirm = askInput("Delete Account?", "Type YES to delete:", theme, "Removes " .. tostring(p.username), false)
                if not confirm or confirm:upper() ~= "YES" then
                    status = "Cancelled"
                    return
                end
            end
            ClientNet.send(net, "admin_action", payload)
            local res = waitReply(net, "admin_result", 3.5)
            if res and res.payload then
                status = tostring(res.payload.message or "Done")
                if act.id == "delete_account" and res.success then
                    return true
                end
            else
                status = "No reply from Hub"
            end
            return false
        end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then cursor = cursor > 1 and cursor - 1 or #acts
            elseif ch == "s" then cursor = cursor < #acts and cursor + 1 or 1
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.up then cursor = cursor > 1 and cursor - 1 or #acts
            elseif a == keys.down then cursor = cursor < #acts and cursor + 1 or 1
            elseif a == keys.escape then return
            elseif a == keys.enter then
                if runSelected() then return end
            end
        elseif ev == "mouse_click" then
            if c == h then return
            elseif c >= 5 and c < 5 + #acts then
                local picked = c - 4
                if cursor == picked then
                    if runSelected() then return end
                else
                    cursor = picked
                end
            end
        end
    end
end

function AdminApp.run(settings, theme)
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
    writePad(1, " CaveCorp Admin", colors.black, colors.yellow)
    writePad(3, " Authenticating...", theme.interface.muted, theme.interface.background)
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Hub Offline", theme.interface.text, theme.interface.error)
        writePad(4, " " .. tostring(err), theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey(); return
    end

    ClientNet.send(net, "admin_status_request", {})
    local stResp = waitReply(net, "admin_status", 4)
    local st = (stResp and stResp.payload) or {}
    if not st.authorized then
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Access Denied", colors.white, colors.red)
        writePad(4, " Owner / Admin only.", theme.interface.text, theme.interface.background)
        writePad(6, " Owner: " .. tostring(st.ownerUsername or "Granite"), colors.yellow, theme.interface.background)
        writePad(8, " Set owner on Hub console", theme.interface.muted, theme.interface.background)
        writePad(9, " or promote an Admin.", theme.interface.muted, theme.interface.background)
        writePad(20, " Press any key...", theme.interface.text, theme.interface.panel)
        Storage.waitAnyKey()
        ClientNet.disconnect(net)
        return
    end

    local isOwner = (st.role == "owner")
    local tab = "overview" -- "overview" | "players" | "chats" | "exp"
    local players = {}
    local threads = {}
    local cursor = 1
    local scroll = 0
    local banner = ""
    local hbRef = { id = os.startTimer(config.network.heartbeatInterval) }

    local function doAction(action, extra)
        local p = extra or {}
        p.action = action
        ClientNet.send(net, "admin_action", p)
        local res = waitReply(net, "admin_result", 3.5)
        if res and res.payload then
            banner = tostring(res.payload.message or "OK")
            if type(res.payload.status) == "table" then
                st = res.payload.status
                st.authorized = true
                isOwner = (st.role == "owner")
            end
        else
            banner = "Hub timeout"
        end
    end

    local function manageAdmins()
        local bannerA = ""
        local sel = 1
        while true do
            local adminsList = type(st.admins) == "table" and st.admins or {}
            table.sort(adminsList, function(x, y) return tostring(x):lower() < tostring(y):lower() end)
            local _, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()
            writePad(1, " Selected Admins", colors.black, colors.yellow)
            writePad(2, " Owner: " .. tostring(st.ownerUsername or "Granite"), colors.yellow, theme.interface.background)
            writePad(4, " [+] Add Admin (+ key)", colors.lime, theme.interface.background)
            if #adminsList == 0 then
                writePad(6, " No extra admins yet.", theme.interface.muted, theme.interface.background)
                writePad(7, " Only you see Admin.", theme.interface.muted, theme.interface.background)
            else
                if sel < 1 then sel = 1 end
                if sel > #adminsList then sel = #adminsList end
                for i = 1, math.min(#adminsList, h - 8) do
                    local nm = tostring(adminsList[i])
                    local isSel = (i == sel)
                    writePad(5 + i, (isSel and "> " or "  ") .. nm:sub(1, 16) .. " [X]",
                        isSel and colors.black or theme.interface.text,
                        isSel and theme.interface.accent or theme.interface.background)
                end
            end
            if bannerA ~= "" then
                writePad(h - 1, " " .. bannerA, colors.lime, theme.interface.background)
            end
            writePad(h, " [+]Add [X]Remove [Q]Back", theme.interface.text, theme.interface.panel)

            local ev, a, b, c = os.pullEvent()
            if ev == "timer" and a == hbRef.id then
                ClientNet.send(net, "heartbeat", {})
                hbRef.id = os.startTimer(config.network.heartbeatInterval)
            elseif ev == "char" then
                local ch = tostring(a):lower()
                if ch == "q" then return
                elseif ch == "+" or ch == "=" or ch == "a" then
                    local nm = askInput("Add Admin", "Player username:", theme, "Shows Admin on their phone", false)
                    if nm then
                        doAction("set_admin", { username = nm })
                        bannerA = banner
                    end
                elseif ch == "w" and #adminsList > 0 then
                    sel = sel > 1 and sel - 1 or #adminsList
                elseif ch == "s" and #adminsList > 0 then
                    sel = sel < #adminsList and sel + 1 or 1
                elseif ch == "x" and adminsList[sel] then
                    doAction("remove_admin", { username = adminsList[sel] })
                    bannerA = banner
                end
            elseif ev == "key" then
                if a == keys.escape then return
                elseif a == keys.up and #adminsList > 0 then
                    sel = sel > 1 and sel - 1 or #adminsList
                elseif a == keys.down and #adminsList > 0 then
                    sel = sel < #adminsList and sel + 1 or 1
                elseif a == keys.enter and adminsList[sel] then
                    doAction("remove_admin", { username = adminsList[sel] })
                    bannerA = banner
                end
            elseif ev == "mouse_click" then
                if c == 4 then
                    local nm = askInput("Add Admin", "Player username:", theme, "Shows Admin on their phone", false)
                    if nm then
                        doAction("set_admin", { username = nm })
                        bannerA = banner
                    end
                elseif c >= 6 and c < 6 + #adminsList then
                    local idx = c - 5
                    if adminsList[idx] then
                        sel = idx
                        doAction("remove_admin", { username = adminsList[idx] })
                        bannerA = banner
                    end
                elseif c == h then
                    if b <= 8 then
                        local nm = askInput("Add Admin", "Player username:", theme, "Shows Admin on their phone", false)
                        if nm then
                            doAction("set_admin", { username = nm })
                            bannerA = banner
                        end
                    elseif b <= 18 and adminsList[sel] then
                        doAction("remove_admin", { username = adminsList[sel] })
                        bannerA = banner
                    else
                        return
                    end
                end
            end
        end
    end

    local function manageShopkeeps()
        local bannerS = ""
        local sel = 1
        while true do
            local skList = type(st.shopkeeps) == "table" and st.shopkeeps or {}
            table.sort(skList, function(x, y) return tostring(x):lower() < tostring(y):lower() end)
            local _, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()
            writePad(1, " Verified Shopkeeps", colors.black, colors.yellow)
            writePad(2, " Owner always verified.", colors.yellow, theme.interface.background)
            writePad(4, " [+] Add Shopkeep (+ key)", colors.lime, theme.interface.background)
            if #skList == 0 then
                writePad(6, " No extra shopkeeps yet.", theme.interface.muted, theme.interface.background)
                writePad(7, " Only Owner sees Shops.", theme.interface.muted, theme.interface.background)
            else
                if sel < 1 then sel = 1 end
                if sel > #skList then sel = #skList end
                for i = 1, math.min(#skList, h - 8) do
                    local nm = tostring(skList[i])
                    local isSel = (i == sel)
                    writePad(5 + i, (isSel and "> " or "  ") .. nm:sub(1, 16) .. " [X]",
                        isSel and colors.black or theme.interface.text,
                        isSel and theme.interface.accent or theme.interface.background)
                end
            end
            if bannerS ~= "" then
                writePad(h - 1, " " .. bannerS, colors.lime, theme.interface.background)
            end
            writePad(h, " [+]Add [X]Remove [Q]Back", theme.interface.text, theme.interface.panel)

            local ev, a, b, c = os.pullEvent()
            if ev == "timer" and a == hbRef.id then
                ClientNet.send(net, "heartbeat", {})
                hbRef.id = os.startTimer(config.network.heartbeatInterval)
            elseif ev == "char" then
                local ch = tostring(a):lower()
                if ch == "q" then return
                elseif ch == "+" or ch == "=" or ch == "a" then
                    local nm = askInput("Verify Shopkeep", "Player username:", theme, "Unlocks Shops app for player", false)
                    if nm then
                        doAction("set_shopkeep", { username = nm })
                        bannerS = banner
                    end
                elseif ch == "w" and #skList > 0 then
                    sel = sel > 1 and sel - 1 or #skList
                elseif ch == "s" and #skList > 0 then
                    sel = sel < #skList and sel + 1 or 1
                elseif ch == "x" and skList[sel] then
                    doAction("remove_shopkeep", { username = skList[sel] })
                    bannerS = banner
                end
            elseif ev == "key" then
                if a == keys.escape then return
                elseif a == keys.up and #skList > 0 then
                    sel = sel > 1 and sel - 1 or #skList
                elseif a == keys.down and #skList > 0 then
                    sel = sel < #skList and sel + 1 or 1
                elseif a == keys.enter and skList[sel] then
                    doAction("remove_shopkeep", { username = skList[sel] })
                    bannerS = banner
                end
            elseif ev == "mouse_click" then
                if c == 4 then
                    local nm = askInput("Verify Shopkeep", "Player username:", theme, "Unlocks Shops app for player", false)
                    if nm then
                        doAction("set_shopkeep", { username = nm })
                        bannerS = banner
                    end
                elseif c >= 6 and c < 6 + #skList then
                    local idx = c - 5
                    if skList[idx] then
                        sel = idx
                        doAction("remove_shopkeep", { username = skList[idx] })
                        bannerS = banner
                    end
                elseif c == h then
                    if b <= 8 then
                        local nm = askInput("Verify Shopkeep", "Player username:", theme, "Unlocks Shops app for player", false)
                        if nm then
                            doAction("set_shopkeep", { username = nm })
                            bannerS = banner
                        end
                    elseif b <= 18 and skList[sel] then
                        doAction("remove_shopkeep", { username = skList[sel] })
                        bannerS = banner
                    else
                        return
                    end
                end
            end
        end
    end

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        local badge = isOwner and "OWNER" or "ADMIN"
        writePad(1, " CaveCorp [" .. badge .. "]", colors.black, colors.yellow)

        -- Mini tab bar (row 2)
        local tabs = {
            { id = "overview", label = "Hub" },
            { id = "players", label = "Ply" },
            { id = "chats", label = "Chat" },
            { id = "exp", label = "Exp" },
        }
        writePad(2, "", theme.interface.muted, theme.interface.panel)
        local tx = 2
        for i = 1, #tabs do
            local tb = tabs[i]
            local act = (tb.id == tab)
            term.setCursorPos(tx, 2)
            term.setBackgroundColor(act and colors.cyan or theme.interface.panel)
            term.setTextColor(act and colors.black or theme.interface.text)
            term.write(" " .. tb.label .. " ")
            tx = tx + #tb.label + 3
        end

        if tab == "overview" then
            writePad(3, " +" .. string.rep("-", w - 4) .. "+", colors.yellow, theme.interface.background)
            writePad(4, string.format(" | ON:%-3d ACCTS:%-3d      |", st.onlineCount or 0, st.accountCount or 0), theme.interface.text, theme.interface.background)
            writePad(5, string.format(" | LOB:%-2d UP:%-6ds     |", st.lobbyCount or 0, st.uptimeSec or 0), theme.interface.text, theme.interface.background)
            writePad(6, " | OWN: " .. tostring(st.ownerUsername or "Granite"):sub(1, 16), colors.yellow, theme.interface.background)
            writePad(7, " +" .. string.rep("-", w - 4) .. "+", colors.yellow, theme.interface.background)
            writePad(8, " Maint: " .. (st.maintenance and "[ON]" or "[OFF]") .. "  Coins: " .. (st.expEnabled and "[ON]" or "[LOCK]"),
                st.maintenance and colors.red or colors.lime, theme.interface.background)

            local actions = {
                "[B] Broadcast Alert",
                "[L] Add Lobby",
            }
            if isOwner then
                actions[#actions + 1] = "[A] Admins (" .. tostring(type(st.admins) == "table" and #st.admins or 0) .. ")"
                actions[#actions + 1] = "[K] Shopkeeps (" .. tostring(type(st.shopkeeps) == "table" and #st.shopkeeps or 0) .. ")"
                actions[#actions + 1] = "[M] Toggle Maintenance"
                actions[#actions + 1] = "[O] Change Owner Name"
            end
            for i = 1, #actions do
                writePad(9 + i, " > " .. actions[i], theme.interface.accent, theme.interface.background)
            end
            if banner ~= "" then writePad(h - 1, " * " .. banner, colors.lime, theme.interface.background) end
            writePad(h, " [1-4]Tab [R]Ref [Q]Exit", theme.interface.text, theme.interface.panel)
        elseif tab == "players" then
            local maxRows = h - 4
            if cursor < 1 then cursor = 1 end
            if cursor > #players then cursor = math.max(1, #players) end
            if cursor <= scroll then scroll = cursor - 1 end
            if cursor > scroll + maxRows then scroll = cursor - maxRows end
            for i = 1, maxRows do
                local idx = scroll + i
                local p = players[idx]
                if not p then break end
                local sel = (idx == cursor)
                local tag = p.banned and "B" or (p.muted and "M" or (p.online and "*" or "."))
                local rt = p.role == "owner" and "O" or (p.role == "admin" and "A" or (p.isShopkeep and "S" or " "))
                local line = string.format("%s%s%s %-12s C$%d", sel and ">" or " ", rt, tag, tostring(p.username):sub(1, 12), math.floor(p.coins or 0))
                local rowFg = sel and colors.black or (p.banned and colors.red or (p.role == "owner" and colors.yellow or (p.role == "admin" and colors.cyan or (p.isShopkeep and colors.orange or theme.interface.text))))
                writePad(2 + i, line, rowFg, sel and theme.interface.accent or theme.interface.background)
            end
            if #players == 0 then writePad(4, " Loading players...", theme.interface.muted, theme.interface.background) end
            writePad(h, " Ent=Act [1-4]Tab [Q]Back", theme.interface.text, theme.interface.panel)
        elseif tab == "chats" then
            local maxRows = h - 4
            if cursor < 1 then cursor = 1 end
            if cursor > #threads then cursor = math.max(1, #threads) end
            if cursor <= scroll then scroll = cursor - 1 end
            if cursor > scroll + maxRows then scroll = cursor - maxRows end
            for i = 1, maxRows do
                local idx = scroll + i
                local t = threads[idx]
                if not t then break end
                local sel = (idx == cursor)
                local kt = t.kind == "global" and "E" or (t.kind == "group" and "G" or "D")
                local line = string.format("%s[%s] %-13s (%d)", sel and ">" or " ", kt, tostring(t.name or t.id):sub(1, 13), t.msgCount or 0)
                writePad(2 + i, line, sel and colors.black or theme.interface.text, sel and theme.interface.accent or theme.interface.background)
            end
            if #threads == 0 then writePad(4, " No chats found.", theme.interface.muted, theme.interface.background) end
            writePad(h, " Ent=Read [1-4]Tab [Q]Bk", theme.interface.text, theme.interface.panel)
        elseif tab == "exp" then
            writePad(4, " +" .. string.rep("-", w - 4) .. "+", colors.yellow, theme.interface.background)
            writePad(5, " | EXPERIMENTAL: COINS  |", colors.yellow, theme.interface.background)
            writePad(6, " | Status: " .. (st.expEnabled and "ENABLED      " or "LOCKED       ") .. "|", st.expEnabled and colors.lime or colors.orange, theme.interface.background)
            writePad(7, " | Pw Set: " .. (st.expHasPassword and "YES          " or "NO           ") .. "|", st.expHasPassword and colors.lime or colors.red, theme.interface.background)
            writePad(8, " | Supply: " .. string.format("C$%-9d |", math.floor(st.totalMinted or 0)), theme.interface.text, theme.interface.background)
            writePad(9, " +" .. string.rep("-", w - 4) .. "+", colors.yellow, theme.interface.background)
            if isOwner then
                writePad(11, " > [X] Set/Change Exp Pw", theme.interface.accent, theme.interface.background)
                writePad(12, " > [E] Toggle Exp (Pw req)", theme.interface.accent, theme.interface.background)
                writePad(13, " > [C] Open CaveCoins", theme.interface.accent, theme.interface.background)
            else
                writePad(11, " Owner only controls.", theme.interface.muted, theme.interface.background)
            end
            if banner ~= "" then writePad(h - 1, " * " .. banner, colors.lime, theme.interface.background) end
            writePad(h, " [1-4]Tab [Q]Exit", theme.interface.text, theme.interface.panel)
        end

        local ev, a, b, c = os.pullEvent()
        if ev == "timer" and a == hbRef.id then
            ClientNet.send(net, "heartbeat", {})
            hbRef.id = os.startTimer(config.network.heartbeatInterval)
        elseif ev == "rednet_message" and a == net.serverID and type(b) == "table" then
            if b.type == "admin_status" and b.payload then
                st = b.payload; isOwner = (st.role == "owner")
            elseif b.type == "admin_players" and b.payload then
                players = b.payload.players or {}
            elseif b.type == "admin_chat_threads" and b.payload then
                threads = b.payload.threads or {}
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then tab = "overview"; banner = ""; ClientNet.send(net, "admin_status_request", {})
            elseif ch == "2" then tab = "players"; cursor = 1; scroll = 0; banner = ""; ClientNet.send(net, "admin_players_request", {})
            elseif ch == "3" then tab = "chats"; cursor = 1; scroll = 0; banner = ""; ClientNet.send(net, "admin_chat_threads_request", {})
            elseif ch == "4" then tab = "exp"; banner = ""; ClientNet.send(net, "admin_status_request", {})
            elseif ch == "q" then
                ClientNet.disconnect(net)
                return
            elseif ch == "r" then
                ClientNet.send(net, "admin_status_request", {})
                if tab == "players" then ClientNet.send(net, "admin_players_request", {}) end
                if tab == "chats" then ClientNet.send(net, "admin_chat_threads_request", {}) end
            elseif tab == "overview" then
                if ch == "b" then
                    local msgTxt = askInput("Broadcast", "Alert message:", theme, "Pushed to all phones", false)
                    if msgTxt then doAction("broadcast", { text = msgTxt }) end
                elseif ch == "l" then
                    doAction("add_lobby", {})
                elseif ch == "a" and isOwner then
                    manageAdmins()
                elseif ch == "k" and isOwner then
                    manageShopkeeps()
                elseif ch == "m" and isOwner then
                    doAction("set_maintenance", { enabled = not st.maintenance })
                elseif ch == "o" and isOwner then
                    local newOwn = askInput("Owner", "New owner username:", theme, "Current: " .. tostring(st.ownerUsername), false)
                    if newOwn then doAction("set_owner", { username = newOwn }) end
                end
            elseif tab == "exp" and isOwner then
                if ch == "x" then
                    local pw1 = askInput("Exp Password", "New password (4+):", theme, "Locks CaveCoins mode", true)
                    if pw1 and #pw1 >= 4 then
                        local pw2 = askInput("Confirm Pw", "Re-enter password:", theme, "", true)
                        if pw1 == pw2 then
                            local tok = Auth.deriveClientToken("cave_exp", pw1)
                            doAction("exp_set_password", { passwordToken = tok })
                        else
                            banner = "Passwords did not match"
                        end
                    elseif pw1 then
                        banner = "Need 4+ characters"
                    end
                elseif ch == "e" then
                    local pw = askInput("Unlock Toggle", "Experimental password:", theme, "Turns Coins ON/LOCKED", true)
                    if pw then
                        local tok = Auth.deriveClientToken("cave_exp", pw)
                        doAction("exp_toggle", { passwordToken = tok })
                    end
                elseif ch == "c" then
                    ClientNet.disconnect(net)
                    local okC, CoinsApp = pcall(require, "cave.apps.coins")
                    if okC and CoinsApp then CoinsApp.run(settings, theme) end
                    return
                end
            elseif tab == "players" or tab == "chats" then
                local listLen = (tab == "players") and #players or #threads
                if ch == "w" then cursor = cursor > 1 and cursor - 1 or math.max(1, listLen)
                elseif ch == "s" then cursor = cursor < listLen and cursor + 1 or 1 end
            end
        elseif ev == "key" then
            if a == keys.escape then
                ClientNet.disconnect(net); return
            elseif tab == "players" or tab == "chats" then
                local listLen = (tab == "players") and #players or #threads
                if a == keys.up then cursor = cursor > 1 and cursor - 1 or math.max(1, listLen)
                elseif a == keys.down then cursor = cursor < listLen and cursor + 1 or 1
                elseif a == keys.enter then
                    if tab == "players" and players[cursor] then
                        playerActionMenu(net, players[cursor], isOwner, st.expEnabled, theme, hbRef)
                        ClientNet.send(net, "admin_players_request", {})
                    elseif tab == "chats" and threads[cursor] then
                        inspectChatThread(net, threads[cursor], theme, hbRef)
                        ClientNet.send(net, "admin_chat_threads_request", {})
                    end
                end
            end
        elseif ev == "mouse_scroll" and (tab == "players" or tab == "chats") then
            local listLen = (tab == "players") and #players or #threads
            if listLen > 0 then
                cursor = math.max(1, math.min(listLen, cursor + a))
            end
        elseif ev == "mouse_click" then
            if c == 2 then
                if b >= 2 and b <= 6 then tab = "overview"; ClientNet.send(net, "admin_status_request", {})
                elseif b >= 8 and b <= 12 then tab = "players"; cursor = 1; scroll = 0; ClientNet.send(net, "admin_players_request", {})
                elseif b >= 14 and b <= 19 then tab = "chats"; cursor = 1; scroll = 0; ClientNet.send(net, "admin_chat_threads_request", {})
                elseif b >= 21 then tab = "exp"; ClientNet.send(net, "admin_status_request", {}) end
            elseif c == h and b >= 18 then
                ClientNet.disconnect(net); return
            elseif (tab == "players" or tab == "chats") and c >= 3 and c < h - 1 then
                local idx = scroll + (c - 2)
                if tab == "players" and players[idx] then
                    cursor = idx
                    playerActionMenu(net, players[idx], isOwner, st.expEnabled, theme, hbRef)
                    ClientNet.send(net, "admin_players_request", {})
                elseif tab == "chats" and threads[idx] then
                    cursor = idx
                    inspectChatThread(net, threads[idx], theme, hbRef)
                    ClientNet.send(net, "admin_chat_threads_request", {})
                end
            end
        end
    end
end

return AdminApp
