-- cave/casino/ui.lua
-- Adaptive multi-monitor touchscreen framework for CaveCasino.
-- Zero keyboard dependency: strictly monitor_touch hitboxes + monitor_resize adaptation.

local MonitorUI = {}

local SUIT_COLORS = {
    H = colors.red,
    D = colors.red,
    S = colors.black,
    C = colors.black,
}

function MonitorUI.scanMonitors()
    local found = {}
    if not peripheral or not peripheral.getNames then return found end
    local names = peripheral.getNames()
    for i = 1, #names do
        local side = names[i]
        local isMon = false
        if peripheral.hasType then
            local ok, res = pcall(peripheral.hasType, side, "monitor")
            if ok and res then isMon = true end
        elseif peripheral.getType then
            local ok, ty = pcall(peripheral.getType, side)
            if ok and ty == "monitor" then isMon = true end
        end
        if isMon then
            local okW, m = pcall(peripheral.wrap, side)
            if okW and m and m.getSize and m.isColor and m.isColor() then
                found[side] = m
            end
        end
    end
    return found
end

function MonitorUI.sideTag(side)
    side = tostring(side or "mon")
    local shortMap = {
        left = "L", right = "R", top = "T", bottom = "BOT", front = "F", back = "B",
    }
    return shortMap[side] or side:sub(1, 5)
end

function MonitorUI.applyScale(st)
    if not st or not st.mon then return end
    local mon = st.mon
    if st.scaleMode == "auto" then
        pcall(mon.setTextScale, 1.0)
        local w1, h1 = mon.getSize()
        if w1 < 36 or h1 < 18 then
            pcall(mon.setTextScale, 0.5)
        end
    else
        local sNum = tonumber(st.scaleMode) or 1.0
        pcall(mon.setTextScale, sNum)
    end
    local w, h = mon.getSize()
    st.w = math.max(10, w or 15)
    st.h = math.max(6, h or 10)
    if st.w < 36 or st.h < 18 then
        st.tier = "small"
    elseif st.w < 58 or st.h < 26 then
        st.tier = "medium"
    else
        st.tier = "large"
    end
end

function MonitorUI.clearHits(st)
    st.hits = {}
end

function MonitorUI.fillRect(st, x, y, bw, bh, bg)
    local mon = st.mon
    local w, h = st.w, st.h
    if bw < 1 or bh < 1 then return end
    local x1 = math.max(1, x)
    local x2 = math.min(w, x + bw - 1)
    if x2 < x1 then return end
    local line = string.rep(" ", x2 - x1 + 1)
    mon.setBackgroundColor(bg or colors.black)
    for row = math.max(1, y), math.min(h, y + bh - 1) do
        mon.setCursorPos(x1, row)
        mon.write(line)
    end
end

function MonitorUI.writeAt(st, x, y, text, fg, bg)
    local mon = st.mon
    if y < 1 or y > st.h or x > st.w then return end
    local s = tostring(text or "")
    if x < 1 then
        s = s:sub(2 - x)
        x = 1
    end
    local maxLen = st.w - x + 1
    if maxLen <= 0 or #s == 0 then return end
    if #s > maxLen then s = s:sub(1, maxLen) end
    mon.setCursorPos(x, y)
    if fg then mon.setTextColor(fg) end
    if bg then mon.setBackgroundColor(bg) end
    mon.write(s)
end

function MonitorUI.centerAt(st, x, y, bw, text, fg, bg)
    local s = tostring(text or "")
    if #s > bw then s = s:sub(1, bw) end
    local padL = math.floor((bw - #s) / 2)
    local padR = bw - #s - padL
    MonitorUI.writeAt(st, x, y, string.rep(" ", padL) .. s .. string.rep(" ", padR), fg, bg)
end

function MonitorUI.addBtn(st, x, y, bw, bh, bg, fg, label, action, data)
    if bw < 1 or bh < 1 then return end
    MonitorUI.fillRect(st, x, y, bw, bh, bg)
    local midY = y + math.floor((bh - 1) / 2)
    MonitorUI.centerAt(st, x, midY, bw, label, fg, bg)
    st.hits[#st.hits + 1] = {
        x1 = x,
        y1 = y,
        x2 = x + bw - 1,
        y2 = y + bh - 1,
        action = action,
        data = data,
    }
end

function MonitorUI.hitTest(st, x, y)
    local hits = st.hits or {}
    for i = #hits, 1, -1 do
        local h = hits[i]
        if x >= h.x1 and x <= h.x2 and y >= h.y1 and y <= h.y2 then
            return h.action, h.data
        end
    end
    return nil, nil
end

function MonitorUI.drawBackground(st, feltColor)
    local bg = feltColor or colors.green
    st.mon.setBackgroundColor(bg)
    st.mon.clear()
    if st.tier == "large" and st.h >= 24 then
        MonitorUI.writeAt(st, 1, st.h, "+", colors.yellow, bg)
        MonitorUI.writeAt(st, st.w, st.h, "+", colors.yellow, bg)
    end
end

function MonitorUI.drawHeader(st, title, opts)
    opts = opts or {}
    local w = st.w
    MonitorUI.fillRect(st, 1, 1, w, 1, colors.black)
    local leftTag = " " .. tostring(title or "CaveCasino"):sub(1, math.max(6, w - 16))
    MonitorUI.writeAt(st, 1, 1, leftTag, colors.yellow, colors.black)

    local scLabel = st.scaleMode == "auto" and "SC:A" or ("SC:" .. tostring(st.scaleMode))
    local scW = #scLabel + 2
    local mLabel = opts.hideModes and "HOME" or "MENU"
    local mW = #mLabel + 2

    if w >= 22 then
        MonitorUI.addBtn(st, w - mW + 1, 1, mW, 1, colors.lime, colors.black, mLabel, "nav_modes", nil)
        MonitorUI.addBtn(st, w - mW - scW, 1, scW, 1, colors.gray, colors.white, scLabel, "cycle_scale", nil)
    else
        MonitorUI.addBtn(st, w - mW + 1, 1, mW, 1, colors.lime, colors.black, "MENU", "nav_modes", nil)
    end

    MonitorUI.fillRect(st, 1, 2, w, 1, colors.gray)
    local phoneCount = #(st.tablePlayers or {})
    local wlt = st.wallet
    if wlt and wlt.linked then
        local curLbl = wlt.canCoins and (tostring(wlt.balance or 0) .. "CC") or ("CH:" .. tostring(st.chips))
        local pTag = phoneCount > 1 and (" +" .. (phoneCount - 1) .. "P") or ""
        local uStr = " " .. tostring(wlt.username):sub(1, 9) .. " " .. curLbl .. pTag .. " #" .. tostring(st.code)
        MonitorUI.writeAt(st, 1, 2, uStr, colors.lime, colors.gray)
        local outW = (w >= 34) and 8 or 3
        local outLbl = (w >= 34) and "UNLINK" or "X"
        MonitorUI.addBtn(st, w - outW + 1, 2, outW, 1, colors.red, colors.white, outLbl, "unlink_wallet", nil)
    else
        local pInfo = phoneCount > 0 and (" P:" .. phoneCount) or ""
        local balStr = string.format(" CH:%d%s  Code:#%s", math.floor(st.chips or 0), pInfo, tostring(st.code or "0000"))
        if w < 26 then
            balStr = string.format(" CH:%d #%s", math.floor(st.chips or 0), tostring(st.code or "0000"))
        end
        MonitorUI.writeAt(st, 1, 2, balStr, colors.white, colors.gray)
        if (st.chips or 0) < 100 and w >= 24 then
            MonitorUI.addBtn(st, w - 6, 2, 7, 1, colors.cyan, colors.black, "+CHIPS", "refill_chips", nil)
        end
    end
end

function MonitorUI.cardDims(st)
    if st.tier == "large" then return 5, 3
    elseif st.tier == "medium" then return 3, 2
    else return 2, 1 end
end

function MonitorUI.drawCard(st, x, y, card)
    local cw, ch = MonitorUI.cardDims(st)
    if not card or card == "__" then
        MonitorUI.fillRect(st, x, y, cw, ch, colors.gray)
        if cw >= 3 then MonitorUI.centerAt(st, x, y + math.floor((ch - 1) / 2), cw, "__", colors.lightGray, colors.gray) end
        return
    end
    if card == "??" then
        MonitorUI.fillRect(st, x, y, cw, ch, colors.blue)
        local txt = cw >= 5 and "CAVE" or (cw >= 3 and "##" or "?")
        MonitorUI.centerAt(st, x, y + math.floor((ch - 1) / 2), cw, txt, colors.lightBlue, colors.blue)
        return
    end

    local r = card:sub(1, 1)
    local s = card:sub(2, 2)
    local fg = SUIT_COLORS[s] or colors.black
    MonitorUI.fillRect(st, x, y, cw, ch, colors.white)
    if cw >= 5 and ch >= 3 then
        MonitorUI.writeAt(st, x, y, r, fg, colors.white)
        MonitorUI.centerAt(st, x, y + 1, cw, s, fg, colors.white)
        MonitorUI.writeAt(st, x + cw - 1, y + 2, r, fg, colors.white)
    elseif cw >= 3 and ch >= 2 then
        MonitorUI.writeAt(st, x, y, r .. " ", fg, colors.white)
        MonitorUI.writeAt(st, x, y + 1, "  " .. s, fg, colors.white)
    else
        MonitorUI.writeAt(st, x, y, r .. s, fg, colors.white)
    end
end

function MonitorUI.drawChipRack(st, y, activeBet, maxBal)
    local w = st.w
    if st.tier == "small" then
        local chips = {
            { l = "+5", a = "bet_add", d = 5, bg = colors.red, fg = colors.white },
            { l = "+25", a = "bet_add", d = 25, bg = colors.blue, fg = colors.white },
            { l = "+100", a = "bet_add", d = 100, bg = colors.black, fg = colors.white },
            { l = "CLR", a = "bet_clr", d = 0, bg = colors.gray, fg = colors.white },
        }
        local bw = math.max(3, math.floor((w - 2) / #chips) - 1)
        local x = 2
        for i = 1, #chips do
            local c = chips[i]
            MonitorUI.addBtn(st, x, y, bw, 1, c.bg, c.fg, c.l, c.a, c.d)
            x = x + bw + 1
        end
    else
        local chips = {
            { l = "+5", a = "bet_add", d = 5, bg = colors.red, fg = colors.white },
            { l = "+25", a = "bet_add", d = 25, bg = colors.blue, fg = colors.white },
            { l = "+100", a = "bet_add", d = 100, bg = colors.black, fg = colors.white },
            { l = "+500", a = "bet_add", d = 500, bg = colors.purple, fg = colors.white },
            { l = "1/2", a = "bet_half", d = 0, bg = colors.gray, fg = colors.white },
            { l = "2X", a = "bet_dbl", d = 0, bg = colors.orange, fg = colors.black },
            { l = "MAX", a = "bet_max", d = maxBal, bg = colors.yellow, fg = colors.black },
            { l = "CLR", a = "bet_clr", d = 0, bg = colors.lightGray, fg = colors.black },
        }
        local bw = math.max(4, math.floor((w - 3) / #chips) - 1)
        local bh = (st.tier == "large") and 2 or 1
        local totalW = #chips * bw + (#chips - 1)
        local x = math.max(2, math.floor((w - totalW) / 2) + 1)
        for i = 1, #chips do
            local c = chips[i]
            if x + bw - 1 <= w then
                MonitorUI.addBtn(st, x, y, bw, bh, c.bg, c.fg, c.l, c.a, c.d)
            end
            x = x + bw + 1
        end
    end
end

function MonitorUI.drawKeypadOverlay(st)
    local kp = st.keypad
    if not kp then return end
    local w, h = st.w, st.h
    MonitorUI.drawBackground(st, colors.black)
    MonitorUI.fillRect(st, 1, 1, w, 1, colors.yellow)
    MonitorUI.writeAt(st, 1, 1, " " .. tostring(kp.title or "Enter Number"):sub(1, w - 2), colors.black, colors.yellow)

    local boxY = 3
    MonitorUI.fillRect(st, 3, boxY, math.max(6, w - 4), 1, colors.gray)
    local valTxt = (kp.buf ~= "" and kp.buf or "0")
    MonitorUI.centerAt(st, 3, boxY, math.max(6, w - 4), valTxt, colors.lime, colors.gray)
    MonitorUI.centerAt(st, 1, boxY + 1, w, string.format("Min:%d  Max:%d", kp.minV or 1, kp.maxV or 10000), colors.lightGray, colors.black)

    local keys = {
        { "1", "2", "3" },
        { "4", "5", "6" },
        { "7", "8", "9" },
        { "CLR", "0", "DEL" },
    }
    local kw = math.max(4, math.min(10, math.floor((w - 6) / 3)))
    local kh = (h >= 18) and 2 or 1
    local startX = math.max(2, math.floor((w - (kw * 3 + 2)) / 2) + 1)
    local startY = boxY + 3

    for r = 1, 4 do
        local ry = startY + (r - 1) * (kh + 1)
        if ry + kh - 1 <= h - 2 then
            for c = 1, 3 do
                local kx = startX + (c - 1) * (kw + 1)
                local lbl = keys[r][c]
                local bg = (lbl == "CLR" or lbl == "DEL") and colors.orange or colors.gray
                local fg = (lbl == "CLR" or lbl == "DEL") and colors.black or colors.white
                MonitorUI.addBtn(st, kx, ry, kw, kh, bg, fg, lbl, "kp_key", lbl)
            end
        end
    end

    local actY = math.max(startY + 4 * (kh + 1), h - 1)
    if actY > h then actY = h end
    local half = math.max(5, math.floor((w - 5) / 2))
    MonitorUI.addBtn(st, 2, actY, half, 1, colors.red, colors.white, "CANCEL", "kp_cancel", nil)
    MonitorUI.addBtn(st, 3 + half, actY, w - (3 + half), 1, colors.lime, colors.black, "CONFIRM", "kp_ok", nil)
end

function MonitorUI.handleKeypadAction(st, action, data)
    local kp = st.keypad
    if not kp then return nil end
    if action == "kp_key" then
        if data == "CLR" then kp.buf = ""
        elseif data == "DEL" then kp.buf = kp.buf:sub(1, math.max(0, #kp.buf - 1))
        elseif #kp.buf < 7 then kp.buf = (kp.buf == "0") and data or (kp.buf .. data) end
        return "redraw"
    elseif action == "kp_cancel" then
        st.keypad = nil
        return "cancel"
    elseif action == "kp_ok" then
        local n = math.floor(tonumber(kp.buf) or 0)
        if n < (kp.minV or 1) then n = (kp.minV or 1) end
        if kp.maxV and n > kp.maxV then n = kp.maxV end
        local cb = kp.onConfirm
        st.keypad = nil
        if cb then cb(n) end
        return "confirmed"
    end
    return nil
end

return MonitorUI
