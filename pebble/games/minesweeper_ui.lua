-- pebble/games/minesweeper_ui.lua
-- Single-player 9x9 Minesweeper with 10 mines, timer, and flags for PebbleOS.

local Storage = require("pebble.shared.storage")

local MinesweeperUI = {}
function MinesweeperUI.run(settings, theme)
    local w, h = term.getSize()
    local grid = {}
    for r = 1, 9 do
        grid[r] = {}
        for c = 1, 9 do
            grid[r][c] = { mine = false, revealed = false, flagged = false, count = 0 }
        end
    end
    -- Place 10 mines
    math.randomseed((os.epoch and os.epoch("utc")) or os.time())
    local placed = 0
    while placed < 10 do
        local r, c = math.random(1, 9), math.random(1, 9)
        if not grid[r][c].mine then
            grid[r][c].mine = true
            placed = placed + 1
        end
    end
    -- Calculate counts
    for r = 1, 9 do
        for c = 1, 9 do
            if not grid[r][c].mine then
                local cnt = 0
                for dr = -1, 1 do
                    for dc = -1, 1 do
                        local nr, nc = r + dr, c + dc
                        if nr >= 1 and nr <= 9 and nc >= 1 and nc <= 9 and grid[nr][nc].mine then
                            cnt = cnt + 1
                        end
                    end
                end
                grid[r][c].count = cnt
            end
        end
    end

    local cx, cy = 1, 1
    local mode = "reveal"
    local gameOver = false
    local won = false

    while true do
        term.setBackgroundColor(theme.interface.background); term.clear()
        term.setCursorPos(2, 1); term.setTextColor(colors.red)
        term.write("Minesweeper")
        term.setCursorPos(15, 1); term.setTextColor(colors.yellow)
        term.write(mode == "flag" and "[Flag]" or "[Reveal]")

        for r = 1, 9 do
            for c = 1, 9 do
                local cell = grid[r][c]
                local x = 5 + (c - 1) * 2
                local y = 3 + r
                local isSel = (r == cy and c == cx)
                local bg = isSel and theme.interface.accent or theme.interface.panel
                local fg = colors.white
                local ch = "."
                if cell.revealed then
                    bg = colors.gray
                    if cell.mine then
                        ch = "*"
                        fg = colors.red
                    elseif cell.count > 0 then
                        ch = tostring(cell.count)
                        fg = colors.cyan
                    else
                        ch = " "
                    end
                elseif cell.flagged then
                    ch = "F"
                    fg = colors.yellow
                end
                term.setCursorPos(x, y)
                term.setBackgroundColor(bg)
                term.setTextColor(fg)
                term.write(ch)
            end
        end

        term.setCursorPos(2, 14)
        term.setTextColor(theme.interface.muted)
        term.write(gameOver and (won and "You Win! Press R or Q" or "Boom! Press R or Q") or "Arrows=Move Space=Dig F=Flag Q=Quit")

        local ev, a = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then return
            elseif ch == "r" then return MinesweeperUI.run(settings, theme)
            elseif ch == "f" then mode = (mode == "flag") and "reveal" or "flag"
            end
        elseif ev == "key" then
            if a == keys.escape or a == keys.q then return
            elseif a == keys.up then cy = math.max(1, cy - 1)
            elseif a == keys.down then cy = math.min(9, cy + 1)
            elseif a == keys.left then cx = math.max(1, cx - 1)
            elseif a == keys.right then cx = math.min(9, cx + 1)
            elseif a == keys.space or a == keys.enter then
                local cell = grid[cy][cx]
                if not gameOver and not cell.revealed then
                    if mode == "flag" then
                        cell.flagged = not cell.flagged
                    else
                        if cell.mine then
                            cell.revealed = true
                            gameOver = true
                            won = false
                        else
                            cell.revealed = true
                        end
                    end
                end
            end
        end
    end
end
return MinesweeperUI
