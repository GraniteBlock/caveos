-- pebble/os/files_app.lua
-- Lightweight read-only file browser for PebbleOS (26x20 pocket friendly).

local FilesApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

function FilesApp.run(theme)
    local dir = ""
    local cursor = 1
    local scroll = 0

    while true do
        local w, h = term.getSize()
        local entries = {}
        if dir ~= "" then entries[#entries + 1] = { name = "..", isDir = true } end
        local ok, list = pcall(fs.list, dir == "" and "/" or dir)
        if ok and type(list) == "table" then
            table.sort(list, function(a, b) return a:lower() < b:lower() end)
            for _, item in ipairs(list) do
                local full = (dir == "" and "" or (dir .. "/")) .. item
                entries[#entries + 1] = { name = item, isDir = fs.isDir(full), path = full }
            end
        end
        if cursor > #entries then cursor = math.max(1, #entries) end

        local visible = h - 3
        if cursor <= scroll then scroll = cursor - 1 end
        if cursor > scroll + visible then scroll = cursor - visible end

        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " Files /" .. dir, theme.interface.text, theme.interface.panel)
        for i = 1, visible do
            local e = entries[scroll + i]
            if not e then break end
            local isSel = (scroll + i == cursor)
            local prefix = e.isDir and "[D] " or "    "
            writePad(1 + i, (isSel and ">" or " ") .. prefix .. e.name,
                isSel and theme.interface.accent or (e.isDir and theme.interface.muted or theme.interface.text),
                isSel and theme.interface.panel or theme.interface.background)
        end
        writePad(h, " Enter=Open  Q=Back", theme.interface.text, theme.interface.panel)
        require("pebble.os.notify").drawBanner(term, theme)

        local ev, a = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "w" then cursor = cursor > 1 and cursor - 1 or #entries
            elseif ch == "s" then cursor = cursor < #entries and cursor + 1 or 1
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.up then cursor = cursor > 1 and cursor - 1 or #entries
            elseif a == keys.down then cursor = cursor < #entries and cursor + 1 or 1
            elseif a == keys.enter and entries[cursor] then
                local e = entries[cursor]
                if e.name == ".." then
                    dir = dir:match("^(.*)/[^/]+$") or ""
                    cursor = 1; scroll = 0
                elseif e.isDir then
                    dir = e.path
                    cursor = 1; scroll = 0
                end
            elseif a == keys.escape then
                return
            end
        end
    end
end

return FilesApp
