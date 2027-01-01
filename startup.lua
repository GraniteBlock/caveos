-- startup.lua
-- Automatic bootloader for CaveOS (Pocket), Home Server Hub, and Wired Worker Nodes.
-- Runs automatically whenever the computer starts or its chunk reloads.
-- Hold Escape during the brief boot banner to drop into CraftOS shell safely.

local function addPath(p)
    if package and package.path and not package.path:find(p, 1, true) then
        package.path = p .. ";" .. package.path
    end
end

addPath("/?.lua")
addPath("/?/init.lua")

local function migrateLegacyData(src, dst)
    if not fs or not fs.exists or not fs.list or not fs.isDir then return end
    if not fs.exists(src) or not fs.isDir(src) then return end
    local function copyRec(s, d)
        if not fs.exists(s) then return end
        if fs.isDir(s) then
            if not fs.exists(d) then pcall(fs.makeDir, d) end
            local ok, list = pcall(fs.list, s)
            if ok and type(list) == "table" then
                for i = 1, #list do copyRec(s .. "/" .. list[i], d .. "/" .. list[i]) end
            end
        elseif not fs.exists(d) then
            local dir = d:match("^(.*)/[^/]+$")
            if dir and dir ~= "" and not fs.exists(dir) then pcall(fs.makeDir, dir) end
            pcall(fs.copy, s, d)
        end
    end
    pcall(copyRec, src, dst)
end

migrateLegacyData("/pebble_data", "/cave_data")

local function readRole()
    if not fs.exists("/cave_data/role.tbl") then
        return pocket and "pocket" or "hub"
    end
    local fh = fs.open("/cave_data/role.tbl", "r")
    if not fh then return pocket and "pocket" or "hub" end
    local raw = fh.readAll()
    fh.close()
    local ok, data = pcall(textutils.unserialize, raw)
    if ok and type(data) == "table" and data.role then
        return data.role
    end
    return pocket and "pocket" or "hub"
end

local role = readRole()
local label = (role == "hub" and "Cave Home Server")
    or (role == "worker" and "Cave Wired Worker")
    or (role == "gps" and "Cave GPS Tower")
    or (role == "casino" and "CaveTable Tabletop")
    or (role == "desktop" and "CaveDesktop OS")
    or (role == "shop" and "CaveCorp Shop")
    or (role == "storage" and "Cave Backup Storage")
    or (role == "music_box" and "CaveMusic Box")
    or (role == "cave_tv" and "CaveTV")
    or "CaveOS"

local isPhone = (role == "pocket")
local isColor = (term.isColor and term.isColor()) == true

local CAVECORP_LOGO = {
    "......YYYYYYYY......",
    "....YYYYYYYYYYYY....",
    "..YYYY........YYYY..",
    "YYYY............YYYY",
    "YYYY.....EE.....YYYY",
    "YYYY....EEEE........",
    "YYYY...EEEEEE.......",
    "YYYY..EEEEEEEE......",
    "YYYY...EEEEEE.......",
    "YYYY....DDDD........",
    "YYYY.....DD.....YYYY",
    "YYYY............YYYY",
    "..YYYY........YYYY..",
    "....YYYYYYYYYYYY....",
    "......YYYYYYYY......",
}

local function logoBlitChar(ch)
    if ch == "Y" then return "4" end
    if ch == "E" then return "5" end
    if ch == "D" then return "d" end
    return "f"
end

local function logoColor(ch)
    if ch == "Y" then return colors.yellow end
    if ch == "E" then return colors.lime end
    if ch == "D" then return colors.green end
    return colors.black
end

local function drawCaveCorpSplash(progress, note, fullDraw)
    local w, h = term.getSize()
    local logoW = 10
    local logoH = 5
    local startX = math.max(1, math.floor((w - logoW) / 2) + 1)
    local startY = math.max(2, math.floor((h - 12) / 2))
    local brandY = startY + logoH + 1
    local subY = brandY + 1

    if fullDraw ~= false then
        term.setBackgroundColor(colors.black)
        term.clear()

        for ty = 0, logoH - 1 do
            local py = ty * 3 + 1
            local r1 = CAVECORP_LOGO[py] or ""
            local r2 = CAVECORP_LOGO[py + 1] or ""
            local r3 = CAVECORP_LOGO[py + 2] or ""
            local chars = {}
            local fgs = {}
            local bgs = {}
            for tx = 0, logoW - 1 do
                local px = tx * 2 + 1
                local p = {
                    r1:sub(px, px), r1:sub(px + 1, px + 1),
                    r2:sub(px, px), r2:sub(px + 1, px + 1),
                    r3:sub(px, px), r3:sub(px + 1, px + 1),
                }
                local fgCh = "."
                for i = 1, 6 do
                    if p[i] ~= "." then fgCh = p[i]; break end
                end
                local mask = 0
                local bits = { 1, 2, 4, 8, 16, 32 }
                for i = 1, 6 do
                    if p[i] == fgCh then mask = mask + bits[i] end
                end
                local cChar, cFg, cBg
                if mask >= 32 then
                    cChar = string.char(128 + (63 - mask))
                    cFg = "."
                    cBg = fgCh
                else
                    cChar = string.char(128 + mask)
                    cFg = fgCh
                    cBg = "."
                end
                if term.blit then
                    chars[tx + 1] = cChar
                    fgs[tx + 1] = logoBlitChar(cFg)
                    bgs[tx + 1] = logoBlitChar(cBg)
                else
                    term.setCursorPos(startX + tx, startY + ty)
                    term.setTextColor(logoColor(cFg))
                    term.setBackgroundColor(logoColor(cBg))
                    term.write(cChar)
                end
            end
            if term.blit then
                term.setCursorPos(startX, startY + ty)
                term.blit(table.concat(chars), table.concat(fgs), table.concat(bgs))
            end
        end

        local leftTxt = "C A V E "
        local rightTxt = " C O R P"
        local totalBrand = #leftTxt + #rightTxt
        local brandX = math.max(1, math.floor((w - totalBrand) / 2) + 1)
        if brandY <= h then
            term.setCursorPos(brandX, brandY)
            term.setBackgroundColor(colors.black)
            term.setTextColor(colors.white)
            term.write(leftTxt)
            term.setTextColor(colors.yellow)
            term.write(rightTxt)
        end

        local subTxt = "CaveOS"
        if subY <= h then
            term.setCursorPos(math.max(1, math.floor((w - #subTxt) / 2) + 1), subY)
            term.setBackgroundColor(colors.black)
            term.setTextColor(colors.lightGray)
            term.write(subTxt)
        end
    end

    local barW = math.min(18, math.max(10, w - 8))
    local barX = math.max(1, math.floor((w - barW) / 2) + 1)
    local barY = subY + 2
    if barY < h - 1 then
        local filled = math.max(0, math.min(barW, math.floor(barW * (progress or 0) + 0.5)))
        term.setCursorPos(barX, barY)
        if filled > 0 then
            term.setBackgroundColor(colors.lime)
            term.write(string.rep(" ", filled))
        end
        if barW - filled > 0 then
            term.setBackgroundColor(colors.gray)
            term.write(string.rep(" ", barW - filled))
        end
    end

    if h >= 2 then
        term.setCursorPos(1, h)
        term.setBackgroundColor(colors.black)
        term.write(string.rep(" ", w))
        if note and note ~= "" then
            local nt = note:sub(1, w - 2)
            term.setCursorPos(math.max(1, math.floor((w - #nt) / 2) + 1), h)
            term.setTextColor(colors.gray)
            term.write(nt)
        end
    end
end

if isPhone and isColor then
    local totalMs = 1500
    local step = 0
    local steps = 6
    local stepSec = (totalMs / steps) / 1000
    drawCaveCorpSplash(0.08, "Esc: CraftOS shell", true)
    local stepTimer = os.startTimer(stepSec)
    while true do
        local ev, a = os.pullEvent()
        if ev == "key" and a == keys.escape then
            term.setBackgroundColor(colors.black)
            term.clear()
            term.setCursorPos(2, 2)
            term.setTextColor(colors.white)
            print("Boot cancelled. Type 'startup' anytime.")
            return
        elseif ev == "timer" and a == stepTimer then
            step = step + 1
            if step >= steps then
                drawCaveCorpSplash(0.50, "Starting CaveOS...", false)
                break
            end
            drawCaveCorpSplash(0.08 + (0.42 * (step / steps)), "Esc: CraftOS shell", false)
            stepTimer = os.startTimer(stepSec)
        end
    end
else
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(2, 2)
    term.setTextColor(colors.lime)
    term.write("Starting " .. label .. "...")
    term.setCursorPos(2, 4)
    term.setTextColor(colors.lightGray)
    term.write("Press Esc for CraftOS shell")

    local timer = os.startTimer(1.2)
    while true do
        local ev, a = os.pullEvent()
        if ev == "key" and a == keys.escape then
            term.setCursorPos(2, 6)
            term.setTextColor(colors.white)
            print("Boot cancelled. Type 'startup' anytime.")
            return
        elseif ev == "timer" and a == timer then
            break
        end
    end
end

local ok, err = xpcall(function()
    if role == "hub" then
        require("cave.server.hub").run()
    elseif role == "worker" then
        require("cave.server.worker").run()
    elseif role == "gps" then
        require("cave.server.gps_host").run()
    elseif role == "casino" then
        require("cave.casino.kiosk").run()
    elseif role == "desktop" then
        require("cave.desktop.os").run()
    elseif role == "shop" then
        require("cave.server.shop").run()
    elseif role == "storage" then
        require("cave.server.storage_node").run()
    elseif role == "music_box" then
        require("cave.server.music_box").run()
    elseif role == "cave_tv" then
        require("cave.tv.os").run()
    else
        require("cave.os.os").run()
    end
end, function(e)
    return tostring(e)
end)

if not ok then
    pcall(function()
        if term.isColor and term.isColor() then
            term.setBackgroundColor(colors.black)
            term.setTextColor(colors.red)
        end
    end)
    print("")
    print(label .. " crashed: " .. tostring(err))
    print("Check /cave_data/logs/latest.log or re-run install.lua to repair.")
end
