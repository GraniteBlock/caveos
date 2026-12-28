-- cave/apps/sketch.lua
-- Pixel Sketchpad for CaveOS (26x20).
-- 12x8 full 16-color pixel canvas with Brush, Eraser, Flood Fill, Clear,
-- local gallery save/load, and Send-to-Chat (renders live inside Messages!).

local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")
local Crypto = require("cave.shared.crypto")

local SketchApp = {}

local W = 12
local H = 8
local CANVAS_X = 2 -- 2..25 (each pixel = 2 chars wide)
local CANVAS_Y = 3 -- 3..10
local SAVE_PATH = "/cave_data/sketches.tbl"

local HEX_CHARS = "0123456789abcdef"
local function colorToHex(col)
    for i = 0, 15 do
        if col == 2 ^ i then return HEX_CHARS:sub(i + 1, i + 1) end
    end
    return "f"
end

local function hexToColor(ch)
    local idx = HEX_CHARS:find(tostring(ch or "f"):lower(), 1, true)
    if not idx then return colors.black end
    return 2 ^ (idx - 1)
end

local function makeBlank(bgHex)
    local fill = bgHex or "f"
    local g = {}
    for y = 1, H do
        g[y] = {}
        for x = 1, W do g[y][x] = fill end
    end
    return g
end

function SketchApp.encode(grid)
    local parts = { "DOODLE:" }
    for y = 1, H do
        for x = 1, W do
            parts[#parts + 1] = tostring((grid[y] and grid[y][x]) or "f"):sub(1, 1)
        end
    end
    return table.concat(parts)
end

function SketchApp.decode(str)
    if type(str) ~= "string" or str:sub(1, 7) ~= "DOODLE:" then return nil end
    local data = str:sub(8)
    if #data < W * H then return nil end
    local g = makeBlank("f")
    local i = 1
    for y = 1, H do
        for x = 1, W do
            g[y][x] = data:sub(i, i):lower()
            i = i + 1
        end
    end
    return g
end

local function floodFill(grid, sx, sy, newHex)
    local oldHex = grid[sy][sx]
    if oldHex == newHex then return end
    local q = { { sx, sy } }
    local head = 1
    while head <= #q do
        local p = q[head]; head = head + 1
        local x, y = p[1], p[2]
        if x >= 1 and x <= W and y >= 1 and y <= H and grid[y][x] == oldHex then
            grid[y][x] = newHex
            q[#q + 1] = { x + 1, y }
            q[#q + 1] = { x - 1, y }
            q[#q + 1] = { x, y + 1 }
            q[#q + 1] = { x, y - 1 }
        end
    end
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

local function askInput(title, label, theme, hint)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background); term.clear()
    writePad(1, " " .. title, colors.black, colors.magenta)
    writePad(3, " " .. label, theme.interface.muted, theme.interface.background)
    writePad(5, string.rep(" ", w), theme.interface.text, theme.interface.panel)
    if hint then writePad(7, " " .. hint, theme.interface.muted, theme.interface.background) end
    writePad(h, " Enter=OK  Empty=Cancel", theme.interface.muted, theme.interface.panel)
    Notify.setInputBusy(true)
    term.setCursorPos(2, 5)
    term.setTextColor(theme.interface.text)
    term.setBackgroundColor(theme.interface.panel)
    term.setCursorBlink(true)
    local raw = read()
    term.setCursorBlink(false)
    Notify.setInputBusy(false)
    if not raw then return nil end
    local clean = raw:gsub("^%s+", ""):gsub("%s+$", "")
    return clean ~= "" and clean or nil
end

local function sendDoodleToChat(settings, theme, encoded)
    local target = askInput("Send Doodle", "Peer name or 'all':", theme, "Type 'all' for Everyone")
    if not target then return "Cancelled" end
    local net = ClientNet.new()
    if not ClientNet.ensureModem() then return "No Ender Modem" end
    local ok, err = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then return tostring(err or "Hub offline") end
    local ks = Crypto.loadOrCreateKeys()
    ks.owner = net.username
    ClientNet.send(net, "chat_pubkey_set", { pubKey = ks.pubHex })

    local payload = {}
    local encKey = nil
    local tid = "global"
    if target:lower() == "all" or target:lower() == "everyone" then
        tid = "global"
        payload.threadID = "global"
        encKey = Crypto.globalRoomKeyHex()
    else
        payload.peer = target
        local a = settings.username:lower()
        local b = target:lower()
        tid = (a <= b) and ("dm:" .. a .. ":" .. b) or ("dm:" .. b .. ":" .. a)
        payload.threadID = tid
        local okReq, reqId = ClientNet.send(net, "chat_pubkey_request", { username = target })
        local peerPub = Crypto.getPeerKey(ks, target)
        if okReq then
            local dl = os.clock() + 2.5
            while os.clock() < dl do
                local sid, env = ClientNet.receive(0.3)
                if sid == net.serverID and type(env) == "table" and env.type == "chat_pubkey_response" and env.requestID == reqId then
                    if env.payload and env.payload.pubKey then
                        Crypto.pinPeerKey(ks, target, env.payload.pubKey)
                        peerPub = env.payload.pubKey
                    end
                    break
                end
            end
        end
        if not peerPub then
            ClientNet.disconnect(net)
            return target .. " needs CaveOS 2.1.31+"
        end
        encKey = Crypto.getSharedKeyForPub(ks, peerPub, tid)
    end
    local ct, eErr = Crypto.encrypt(encKey, encoded, tid)
    if not ct then
        ClientNet.disconnect(net)
        return tostring(eErr or "Encrypt failed")
    end
    payload.text = ct
    ClientNet.send(net, "msg_send", payload)
    os.sleep(0.35)
    ClientNet.disconnect(net)
    return "Sent encrypted to " .. target .. "!"
end

local function openGallery(theme)
    local saved = Storage.loadTable(SAVE_PATH, {})
    local names = {}
    for k in pairs(saved) do names[#names + 1] = k end
    table.sort(names)
    local idx = 1
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Saved Sketches", colors.black, colors.magenta)
        if #names == 0 then
            writePad(4, " No saved sketches yet.", theme.interface.muted, theme.interface.background)
        else
            for i = 1, math.min(#names, h - 3) do
                local sel = (i == idx)
                writePad(2 + i, (sel and "> " or "  ") .. names[i],
                    sel and colors.black or theme.interface.text,
                    sel and theme.interface.accent or theme.interface.background)
            end
        end
        writePad(h, " Ent=Load [X]Del [Q]Back", theme.interface.text, theme.interface.panel)
        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then idx = idx > 1 and idx - 1 or math.max(1, #names)
            elseif ch == "s" then idx = idx < #names and idx + 1 or 1
            elseif ch == "x" and names[idx] then
                saved[names[idx]] = nil
                Storage.saveTable(SAVE_PATH, saved)
                table.remove(names, idx)
                if idx > #names then idx = math.max(1, #names) end
            elseif ch == "q" then return nil end
        elseif ev == "key" then
            if a == keys.up then idx = idx > 1 and idx - 1 or math.max(1, #names)
            elseif a == keys.down then idx = idx < #names and idx + 1 or 1
            elseif a == keys.enter and names[idx] then
                return SketchApp.decode(saved[names[idx]])
            elseif a == keys.escape then return nil end
        elseif ev == "mouse_click" then
            if c == h then return nil
            elseif c >= 3 and c < 3 + #names then
                return SketchApp.decode(saved[names[c - 2]])
            end
        end
    end
end

function SketchApp.run(settings, theme)
    local grid = makeBlank("f")
    local colIdx = 1 -- 0..15 palette index (0=white, 1=orange, ...)
    local curX, curY = 6, 4
    local tool = "draw" -- "draw" | "erase" | "fill"
    local status = "Tap/drag to draw!"

    local function drawUI()
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " CaveCorp Sketchpad", colors.black, colors.magenta)

        -- Double-accented canvas frame
        writePad(2, " +" .. string.rep("=", W * 2) .. "+", colors.magenta, theme.interface.background)
        writePad(11, " +" .. string.rep("=", W * 2) .. "+", colors.magenta, theme.interface.background)
        for y = 1, H do
            local rowY = CANVAS_Y + y - 1
            term.setCursorPos(1, rowY)
            term.setBackgroundColor(theme.interface.background)
            term.setTextColor(theme.interface.muted)
            term.write("|")
            for x = 1, W do
                local hx = grid[y][x]
                term.setCursorPos(CANVAS_X + (x - 1) * 2, rowY)
                term.setBackgroundColor(hexToColor(hx))
                term.setTextColor(hx == "0" and colors.black or colors.white)
                if x == curX and y == curY then
                    term.write("[]")
                else
                    term.write("  ")
                end
            end
            term.setCursorPos(CANVAS_X + W * 2, rowY)
            term.setBackgroundColor(theme.interface.background)
            term.setTextColor(theme.interface.muted)
            term.write("|")
        end

        -- 16-color palette (rows 13-14, 8 swatches per row, 3 wide each)
        for i = 0, 15 do
            local pr = 13 + math.floor(i / 8)
            local pc = 2 + (i % 8) * 3
            term.setCursorPos(pc, pr)
            term.setBackgroundColor(2 ^ i)
            term.setTextColor((i == 0 or i == 4 or i == 5 or i == 8) and colors.black or colors.white)
            term.write(i == colIdx and " * " or "   ")
        end

        -- Tool bar (row 16)
        local tools = {
            { id = "draw", lbl = "Draw" },
            { id = "erase", lbl = "Erse" },
            { id = "fill", lbl = "Fill" },
        }
        term.setCursorPos(2, 16)
        for i = 1, #tools do
            local act = (tool == tools[i].id)
            term.setBackgroundColor(act and colors.yellow or theme.interface.panel)
            term.setTextColor(act and colors.black or theme.interface.text)
            term.write(" " .. tools[i].lbl .. " ")
            term.setBackgroundColor(theme.interface.background); term.write(" ")
        end
        term.setBackgroundColor(colors.red); term.setTextColor(colors.white)
        term.write(" Clr ")

        writePad(18, " " .. status, theme.interface.accent, theme.interface.background)
        writePad(19, " [P]Send [S]Save [O]Open", theme.interface.text, theme.interface.panel)
        writePad(h,  " Drag=Draw  [Q]Exit", theme.interface.muted, theme.interface.panel)
    end

    local function applyAt(px, py)
        if px < 1 or px > W or py < 1 or py > H then return end
        curX, curY = px, py
        local hex = HEX_CHARS:sub(colIdx + 1, colIdx + 1)
        if tool == "erase" then
            grid[py][px] = "f"
        elseif tool == "fill" then
            floodFill(grid, px, py, hex)
        else
            grid[py][px] = hex
        end
    end

    while true do
        drawUI()
        local ev, a, b, c = os.pullEvent()
        if ev == "mouse_click" or ev == "mouse_drag" then
            if c >= CANVAS_Y and c < CANVAS_Y + H and b >= CANVAS_X and b < CANVAS_X + W * 2 then
                local px = math.floor((b - CANVAS_X) / 2) + 1
                local py = c - CANVAS_Y + 1
                applyAt(px, py)
            elseif ev == "mouse_click" then
                if c == 13 or c == 14 then
                    local slot = math.floor((b - 2) / 3)
                    if slot >= 0 and slot <= 7 then
                        colIdx = (c - 13) * 8 + slot
                        if tool == "erase" then tool = "draw" end
                    end
                elseif c == 16 then
                    if b >= 2 and b <= 7 then tool = "draw"
                    elseif b >= 9 and b <= 14 then tool = "erase"
                    elseif b >= 16 and b <= 21 then tool = "fill"
                    elseif b >= 22 then grid = makeBlank("f"); status = "Cleared" end
                elseif c == 19 then
                    if b <= 8 then
                        status = sendDoodleToChat(settings, theme, SketchApp.encode(grid))
                    elseif b <= 16 then
                        local name = askInput("Save Sketch", "Name:", theme, "Saved locally")
                        if name then
                            local saved = Storage.loadTable(SAVE_PATH, {})
                            saved[name:sub(1, 16)] = SketchApp.encode(grid)
                            Storage.saveTable(SAVE_PATH, saved)
                            status = "Saved " .. name:sub(1, 10)
                        end
                    else
                        local loaded = openGallery(theme)
                        if loaded then grid = loaded; status = "Loaded!" end
                    end
                elseif c == 20 and b >= 12 then
                    return
                end
            end
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then curY = math.max(1, curY - 1)
            elseif ch == "s" then
                local name = askInput("Save Sketch", "Name:", theme, "Saved locally")
                if name then
                    local saved = Storage.loadTable(SAVE_PATH, {})
                    saved[name:sub(1, 16)] = SketchApp.encode(grid)
                    Storage.saveTable(SAVE_PATH, saved)
                    status = "Saved " .. name:sub(1, 10)
                end
            elseif ch == "o" then
                local loaded = openGallery(theme)
                if loaded then grid = loaded; status = "Loaded!" end
            elseif ch == "p" then
                status = sendDoodleToChat(settings, theme, SketchApp.encode(grid))
            elseif ch == "f" then tool = "fill"
            elseif ch == "e" then tool = "erase"
            elseif ch == "c" then grid = makeBlank("f"); status = "Cleared"
            elseif ch == "[" then colIdx = (colIdx - 1) % 16
            elseif ch == "]" then colIdx = (colIdx + 1) % 16
            elseif ch == " " then applyAt(curX, curY)
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.up then curY = math.max(1, curY - 1)
            elseif a == keys.down then curY = math.min(H, curY + 1)
            elseif a == keys.left then curX = math.max(1, curX - 1)
            elseif a == keys.right then curX = math.min(W, curX + 1)
            elseif a == keys.enter or a == keys.space then applyAt(curX, curY)
            elseif a == keys.escape then return end
        end
    end
end

return SketchApp
