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
    or "CaveOS"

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
