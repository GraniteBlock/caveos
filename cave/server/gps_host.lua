-- cave/server/gps_host.lua
-- Auto-booting CC:Tweaked GPS Tower Host node.
-- Place 4 computers with Ender Modems in a 3D spread (3 on one level, 1 higher)
-- and chunk-load them so CaveOS phones can run gps.locate() anywhere in the dimension.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")

local GpsHost = {}

function GpsHost.run()
    local data = Storage.loadTable(config.paths.gpsHost, nil)
    if not data or type(data.x) ~= "number" or type(data.y) ~= "number" or type(data.z) ~= "number" then
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.orange)
        print("GPS Host coordinates not set.")
        term.setTextColor(colors.white)
        print("Re-run install.lua and choose Role 4.")
        print("")
        print("Press any key to exit...")
        Storage.waitAnyKey()
        return
    end

    local ok, sideOrErr = Transport.openWireless()
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setBackgroundColor(colors.lightBlue)
    term.setTextColor(colors.black)
    local w = term.getSize()
    local title = " CaveCorp GPS Tower Host"
    term.write(title .. string.rep(" ", math.max(0, w - #title)))
    term.setBackgroundColor(colors.black)
    term.setCursorPos(1, 3)
    if not ok then
        term.setTextColor(colors.red)
        print(" ERROR: " .. tostring(sideOrErr))
        print(" Attach an Ender Modem and reboot.")
        Storage.waitAnyKey()
        return
    end

    local boxW = math.min(w - 2, 40)
    local hBar = "+" .. string.rep("-", math.max(2, boxW - 2)) .. "+"
    term.setTextColor(colors.lightBlue); term.setCursorPos(2, 3); print(hBar)
    term.setTextColor(colors.lime);      term.setCursorPos(2, 4); print(string.format("  COORDS: X=%d  Y=%d  Z=%d", data.x, data.y, data.z))
    term.setTextColor(colors.yellow);    term.setCursorPos(2, 5); print("  MODEM:  " .. tostring(sideOrErr) .. " (active)")
    term.setTextColor(colors.lightGray); term.setCursorPos(2, 6); print("  TIP:    Keep this chunk loaded!")
    term.setTextColor(colors.lightBlue); term.setCursorPos(2, 7); print(hBar)
    term.setCursorPos(1, 9)
    term.setTextColor(colors.white)
    shell.run("gps", "host", tostring(data.x), tostring(data.y), tostring(data.z))
end

return GpsHost
