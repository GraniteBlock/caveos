-- pebble/os/theme_editor.lua
-- Interactive 26x20-compatible Theme Editor with live board preview.
-- Supports Save, Save As, Reset, Cancel, Set as Default, and safe palette remapping.

local Themes = require("pebble.os.themes")
local Settings = require("pebble.os.settings")
local Storage = require("pebble.shared.storage")

local ThemeEditor = {}

local EDIT_SLOTS = {
    { section = "board", key = "light", label = "Light Sq" },
    { section = "board", key = "dark", label = "Dark Sq" },
    { section = "board", key = "selected", label = "Selected" },
    { section = "board", key = "legal", label = "Legal" },
    { section = "board", key = "capture", label = "Capture" },
    { section = "board", key = "lastMove", label = "Last Move" },
    { section = "board", key = "check", label = "In Check" },
    { section = "pieces", key = "white", label = "White Pc" },
    { section = "pieces", key = "black", label = "Black Pc" },
    { section = "interface", key = "background", label = "UI Bg" },
    { section = "interface", key = "panel", label = "Panel" },
    { section = "interface", key = "text", label = "Text" },
    { section = "interface", key = "accent", label = "Accent" },
    { section = "interface", key = "warning", label = "Warn" },
    { section = "interface", key = "error", label = "Error" },
}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function drawMiniPreview(theme, yStart)
    local b = theme.board
    local pc = theme.pieces
    local rows = {
        { { b.light, "R", pc.black }, { b.dark, " ", pc.black }, { b.selected, "N", pc.white }, { b.legal, ".", pc.black } },
        { { b.dark, " ", pc.white }, { b.lastMove, "P", pc.white }, { b.capture, "p", pc.black }, { b.check, "K", pc.white } },
    }
    for r = 1, #rows do
        term.setCursorPos(2, yStart + r - 1)
        for c = 1, #rows[r] do
            local cell = rows[r][c]
            term.setBackgroundColor(cell[1])
            term.setTextColor(cell[3])
            term.write(" " .. cell[2] .. " ")
        end
    end
end

local function pickColor(current, label, theme)
    local w, h = term.getSize()
    local idx = 1
    for i, ch in ipairs(Themes.COLOR_CHOICES) do
        if ch.value == current then idx = i break end
    end

    while true do
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Color: " .. label, theme.interface.text, theme.interface.panel)
        for i, ch in ipairs(Themes.COLOR_CHOICES) do
            local y = 2 + i
            if y < h then
                term.setCursorPos(1, y)
                term.setBackgroundColor(i == idx and theme.interface.panel or theme.interface.background)
                term.setTextColor(theme.interface.text)
                term.write((i == idx and ">" or " ") .. " ")
                term.setBackgroundColor(ch.value)
                term.write("   ")
                term.setBackgroundColor(i == idx and theme.interface.panel or theme.interface.background)
                term.write(" " .. ch.name .. string.rep(" ", math.max(0, w - 7 - #ch.name)))
            end
        end
        writePad(h, " Enter=OK  Esc=Cancel", theme.interface.muted, theme.interface.panel)
        require("pebble.os.notify").drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then idx = idx > 1 and idx - 1 or #Themes.COLOR_CHOICES
            elseif ch == "s" then idx = idx < #Themes.COLOR_CHOICES and idx + 1 or 1
            elseif ch == "q" then return nil end
        elseif ev == "key" then
            if a == keys.up then
                idx = idx > 1 and idx - 1 or #Themes.COLOR_CHOICES
            elseif a == keys.down then
                idx = idx < #Themes.COLOR_CHOICES and idx + 1 or 1
            elseif a == keys.enter then
                return Themes.COLOR_CHOICES[idx].value
            elseif a == keys.escape then
                return nil
            end
        elseif ev == "mouse_click" then
            local row = c - 2
            if row >= 1 and row <= #Themes.COLOR_CHOICES then
                return Themes.COLOR_CHOICES[row].value
            elseif c == h then
                return nil
            end
        end
    end
end

local function promptName(defaultName, theme)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background)
    term.clear()
    writePad(1, " Save Theme As", theme.interface.text, theme.interface.panel)
    term.setCursorPos(2, 4)
    term.setTextColor(theme.interface.text)
    term.write("Name (max 16):")
    term.setCursorPos(2, 6)
    term.setBackgroundColor(theme.interface.panel)
    term.write(string.rep(" ", math.min(20, w - 2)))
    term.setCursorPos(2, 6)
    term.setCursorBlink(true)
    local input = read(nil, nil, nil, defaultName or "")
    term.setCursorBlink(false)
    if not input then return nil end
    input = input:gsub("^%s+", ""):gsub("%s+$", "")
    if input == "" then return nil end
    return input:sub(1, 16)
end

function ThemeEditor.run(settings)
    local names = Themes.list()
    local original = Themes.load(settings.themeName)
    local draft = Storage.deepCopy(original)
    local cursor = 1
    local scroll = 0
    local statusMsg = ""
    local dirty = false

    Themes.apply(term, draft, settings.paletteRemapping)

    while true do
        local w, h = term.getSize()
        term.setBackgroundColor(draft.interface.background)
        term.clear()

        writePad(1, " Theme: " .. draft.name .. (dirty and "*" or ""), draft.interface.text, draft.interface.panel)
        drawMiniPreview(draft, 3)

        -- Right of mini preview: quick preset cycle + toggle info
        term.setBackgroundColor(draft.interface.background)
        term.setTextColor(draft.interface.muted)
        term.setCursorPos(15, 3)
        term.write("[P] Preset")
        term.setCursorPos(15, 4)
        term.write("[S] Save")

        local listTop = 6
        local listBottom = h - 3
        local visible = math.max(1, listBottom - listTop + 1)
        if cursor <= scroll then scroll = cursor - 1 end
        if cursor > scroll + visible then scroll = cursor - visible end

        for i = 1, visible do
            local idx = scroll + i
            local slot = EDIT_SLOTS[idx]
            if not slot then break end
            local y = listTop + i - 1
            local col = draft[slot.section][slot.key]
            local isSel = (idx == cursor)
            term.setCursorPos(1, y)
            term.setBackgroundColor(isSel and draft.interface.panel or draft.interface.background)
            term.setTextColor(draft.interface.text)
            local lbl = (isSel and ">" or " ") .. " " .. slot.label
            term.write(lbl .. string.rep(" ", math.max(1, 14 - #lbl)))
            term.setBackgroundColor(col)
            term.write("    ")
            term.setBackgroundColor(isSel and draft.interface.panel or draft.interface.background)
            term.write(string.rep(" ", math.max(0, w - 18)))
        end

        writePad(h - 2, " " .. statusMsg, draft.interface.accent, draft.interface.background)
        writePad(h - 1, " [A] SaveAs [R] Reset [D] Default", draft.interface.muted, draft.interface.background)
        writePad(h, " [Enter] Edit  [Q/Esc] Back", draft.interface.text, draft.interface.panel)
        require("pebble.os.notify").drawBanner(term, draft)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then
                cursor = cursor > 1 and cursor - 1 or #EDIT_SLOTS
            elseif ch == "p" then
                names = Themes.list()
                local nextIdx = 1
                for i, n in ipairs(names) do
                    if n == draft.name then nextIdx = (i % #names) + 1 break end
                end
                draft = Themes.load(names[nextIdx])
                Themes.apply(term, draft, settings.paletteRemapping)
                dirty = true
                statusMsg = "Preview: " .. draft.name
            elseif ch == "s" then
                local ok, err = Themes.save(draft)
                if ok then
                    dirty = false
                    statusMsg = "Saved " .. draft.name
                else
                    statusMsg = "Save failed: " .. tostring(err)
                end
            elseif ch == "a" then
                local newName = promptName(draft.name, draft)
                if newName then
                    draft.name = newName
                    local ok = Themes.save(draft)
                    if ok then
                        settings.themeName = newName
                        Settings.save(settings)
                        dirty = false
                        statusMsg = "Saved as " .. newName
                    end
                end
            elseif ch == "r" then
                draft = Themes.BUILTINS[draft.name] and Storage.deepCopy(Themes.BUILTINS[draft.name]) or Storage.deepCopy(original)
                Themes.apply(term, draft, settings.paletteRemapping)
                dirty = true
                statusMsg = "Reset theme"
            elseif ch == "d" then
                Themes.save(draft)
                settings.themeName = draft.name
                Settings.save(settings)
                dirty = false
                statusMsg = "Active: " .. draft.name
            elseif ch == "q" then
                local active = Themes.load(settings.themeName)
                Themes.apply(term, active, settings.paletteRemapping)
                return active
            end
        elseif ev == "key" then
            if a == keys.up then
                cursor = cursor > 1 and cursor - 1 or #EDIT_SLOTS
            elseif a == keys.down then
                cursor = cursor < #EDIT_SLOTS and cursor + 1 or 1
            elseif a == keys.enter then
                local slot = EDIT_SLOTS[cursor]
                local picked = pickColor(draft[slot.section][slot.key], slot.label, draft)
                if picked then
                    draft[slot.section][slot.key] = picked
                    dirty = true
                    statusMsg = "Updated " .. slot.label
                end
            elseif a == keys.escape then
                local active = Themes.load(settings.themeName)
                Themes.apply(term, active, settings.paletteRemapping)
                return active
            end
        elseif ev == "mouse_click" then
            local nAct = require("pebble.os.notify").handleClick(b, c, w)
            if nAct then
                -- Banner dismissed
            elseif c == 3 and b >= 15 then
                names = Themes.list()
                local nextIdx = 1
                for i, n in ipairs(names) do
                    if n == draft.name then nextIdx = (i % #names) + 1 break end
                end
                draft = Themes.load(names[nextIdx])
                Themes.apply(term, draft, settings.paletteRemapping)
                dirty = true
                statusMsg = "Preview: " .. draft.name
            elseif c == 4 and b >= 15 then
                Themes.save(draft)
                dirty = false
                statusMsg = "Saved " .. draft.name
            elseif c >= listTop and c <= listBottom then
                local idx = scroll + (c - listTop) + 1
                if EDIT_SLOTS[idx] then
                    cursor = idx
                    local slot = EDIT_SLOTS[cursor]
                    local picked = pickColor(draft[slot.section][slot.key], slot.label, draft)
                    if picked then
                        draft[slot.section][slot.key] = picked
                        dirty = true
                        statusMsg = "Updated " .. slot.label
                    end
                end
            elseif c == h then
                local active = Themes.load(settings.themeName)
                Themes.apply(term, active, settings.paletteRemapping)
                return active
            end
        elseif ev == "terminate" then
            local active = Themes.load(settings.themeName)
            Themes.apply(term, active, settings.paletteRemapping)
            return active
        end
    end
end

return ThemeEditor
