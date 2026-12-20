-- pebble/games/battleship_ui.lua
local ClientNet = require("pebble.chess.client_net")
local Storage = require("pebble.shared.storage")

local BattleshipUI = {}
function BattleshipUI.run(settings, theme)
    local net = ClientNet.new()
    local ok = ClientNet.connectAndJoin(net, settings.username, 4, settings.authToken)
    if not ok then return end
    term.setBackgroundColor(colors.black); term.clear()
    term.setCursorPos(2, 2); term.setTextColor(colors.cyan)
    print("Battleship Lobby")
    term.setCursorPos(2, 4); term.setTextColor(colors.white)
    print("Press any key to return...")
    Storage.waitAnyKey()
    ClientNet.disconnect(net)
end
return BattleshipUI
