--[[
Find files under a folder that the converter can turn into EPUB.

Plain Lua: the file system is passed in (KOReader's lfs on the device, a stub
in tests), so this is testable on a PC.

    local Scan = require("epubconv_scan")
    local files = Scan.find("/mnt/us/documents", lfs, { skip = { [path] = true } })
]]
local Scan = {}

-- extension -> format group (what the user switches on and off)
local GROUP = { txt = "txt", fb2 = "fb2", doc = "doc", docx = "docx", odt = "odt", rtf = "rtf",
                htm = "html", html = "html", xhtml = "html", md = "md", markdown = "md" }

-- Format groups in menu order, with their labels.
Scan.FORMATS = {
    { id = "txt", label = "TXT" }, { id = "fb2", label = "FB2, FB2.ZIP" }, { id = "doc", label = "DOC" },
    { id = "docx", label = "DOCX" }, { id = "odt", label = "ODT" }, { id = "rtf", label = "RTF" },
    { id = "html", label = "HTML, XHTML" }, { id = "md", label = "Markdown" },
}

-- Folders that never hold the user's books (device root, Android storage...).
local SKIP_DIRS = {
    backup = true, koreader = true, system = true, extensions = true, fonts = true,
    screensaver = true, screensavers = true, audible = true, music = true, voice = true,
    android = true, ["lost+found"] = true, ["$recycle.bin"] = true, ["system volume information"] = true,
    mrpackages = true, kpm = true, libkh = true, usbnetlite = true,
}

-- Small text files that come with software, not books.
local SKIP_NAMES = { readme = true, license = true, licence = true, copying = true, changelog = true,
                     changes = true, authors = true, notice = true, install = true, news = true, todo = true }

local MIN_SIZE = 1024
local MAX_DEPTH = 10
local MAX_ENTRIES = 50000   -- stop walking huge trees: the e-reader is slow
local MAX_RESULTS = 2000

-- "book.fb2.zip" -> "fb2", "a.HTM" -> "html", "x.pdf" -> nil
function Scan.format_of(path)
    local low = path:lower()
    if low:find("%.fb2%.zip$") then return "fb2" end
    if low:find("%.txt%.zip$") then return "txt" end
    local ext = low:match("%.([^%./]+)$")
    return ext and GROUP[ext]
end

function Scan.is_supported(path)
    return Scan.format_of(path) ~= nil
end

-- "dir/Book.fb2.zip" -> "Book"; "dir/Book.txt" -> "Book"
function Scan.stem(name)
    local low = name:lower()
    if low:find("%.fb2%.zip$") or low:find("%.txt%.zip$") then return name:sub(1, -9) end
    return (name:gsub("%.[^.]+$", ""))
end

-- Already converted: "Book.epub" or "Book.txt.epub" (other tools) next to it.
local function has_epub(dir, name, exists)
    local stem = Scan.stem(name)
    for _, cand in ipairs({ stem .. ".epub", stem .. ".EPUB", name .. ".epub", name .. ".EPUB" }) do
        if exists(dir .. "/" .. cand) then return true end
    end
    return false
end

-- fs: { dir = function(path) -> iterator of names, attributes = function(path) -> table|nil,
--       symlinkattributes = optional }
-- opts.skip: set of paths not to return (declined earlier)
-- opts.formats: set of format groups to look for (nil = all)
-- Returns sorted list of paths, and true if the walk was cut short.
function Scan.find(root, fs, opts)
    opts = opts or {}
    local skip = opts.skip or {}
    local formats = opts.formats
    local found, visited, truncated = {}, 0, false
    root = root:gsub("/+$", "")
    if root == "" then return found end

    local function exists(p) return fs.attributes(p) ~= nil end

    local function walk(dir, depth)
        if depth > MAX_DEPTH or truncated then return end
        local ok, iter, state, init = pcall(fs.dir, dir)
        if not ok or not iter then return end
        local entries = {}
        -- lfs.dir can throw mid-iteration on unreadable entries
        pcall(function()
            for name in iter, state, init do
                if name ~= "." and name ~= ".." then entries[#entries + 1] = name end
            end
        end)
        for _, name in ipairs(entries) do
            visited = visited + 1
            if visited > MAX_ENTRIES or #found >= MAX_RESULTS then truncated = true return end
            -- hidden files, macOS "._" leftovers, KOReader sidecars (*.sdr)
            if name:sub(1, 1) ~= "." and not name:find("%.sdr$") then
                local path = dir .. "/" .. name
                local link = fs.symlinkattributes and fs.symlinkattributes(path)
                local attr = fs.attributes(path)
                if attr and not (link and link.mode == "link" and attr.mode == "directory") then
                    if attr.mode == "directory" then
                        if not SKIP_DIRS[name:lower()] then walk(path, depth + 1) end
                    elseif attr.mode == "file" and Scan.format_of(name)
                           and (not formats or formats[Scan.format_of(name)])
                           and (attr.size or 0) >= MIN_SIZE
                           and not SKIP_NAMES[Scan.stem(name):lower()]
                           and not skip[path]
                           and not has_epub(dir, name, exists) then
                        found[#found + 1] = path
                    end
                end
            end
        end
    end
    walk(root, 0)
    table.sort(found, function(a, b) return a:lower() < b:lower() end)
    return found, truncated
end

--[[ Originals that the converter moved to "Backup" folders.
A file counts only if it is a format we convert and its EPUB is still next to
the Backup folder: "dir/Backup/Book.txt" with "dir/Book.epub" (or
"dir/Book (2).epub"). Anything else in a Backup folder is the user's own.
Returns a sorted list of { path, size, time } (time = when the EPUB was made)
and the total size. ]]
local function original_stem(name)
    -- free_path() may have added " (2)": "Book (2).txt", "Book.fb2 (2).zip"
    name = name:gsub(" %(%d+%)(%.[^.]*)$", "%1"):gsub(" %(%d+%)$", "")
    return (name:gsub("%.[^.]+$", ""):gsub("%.fb2$", ""):gsub("%.txt$", ""))
end

function Scan.find_backups(roots, fs)
    local found, total, visited, seen_dir = {}, 0, 0, {}
    local function list(dir)
        local ok, iter, state, init = pcall(fs.dir, dir)
        local entries = {}
        if ok and iter then
            pcall(function()
                for name in iter, state, init do
                    if name ~= "." and name ~= ".." then entries[#entries + 1] = name end
                end
            end)
        end
        return entries
    end
    local function walk(dir, depth)
        if depth > MAX_DEPTH or visited > MAX_ENTRIES or seen_dir[dir] then return end
        seen_dir[dir] = true
        local entries = list(dir)
        local epubs, backup = {}, nil
        for _, name in ipairs(entries) do
            local stem = name:match("^(.*)%.[eE][pP][uU][bB]$")
            if stem then
                stem = stem:gsub(" %(%d+%)$", "")
                local a = fs.attributes(dir .. "/" .. name)
                if a and a.mode == "file" then
                    epubs[stem] = math.max(epubs[stem] or 0, a.modification or 0)
                end
            end
        end
        for _, name in ipairs(entries) do
            visited = visited + 1
            if name:sub(1, 1) ~= "." and not name:find("%.sdr$") then
                local path = dir .. "/" .. name
                local link = fs.symlinkattributes and fs.symlinkattributes(path)
                local attr = fs.attributes(path)
                if attr and attr.mode == "directory" and not (link and link.mode == "link") then
                    if name == "Backup" then
                        backup = path
                    elseif not SKIP_DIRS[name:lower()] then
                        walk(path, depth + 1)
                    end
                end
            end
        end
        if backup and next(epubs) then
            for _, name in ipairs(list(backup)) do
                local path = backup .. "/" .. name
                local link = fs.symlinkattributes and fs.symlinkattributes(path)
                local attr = fs.attributes(path)
                if attr and attr.mode == "file" and not (link and link.mode == "link")
                   and name:sub(1, 1) ~= "." and Scan.format_of((name:gsub(" %(%d+%)(%.[^.]*)$", "%1"))) then
                    local made = epubs[original_stem(name)]
                    if made then
                        found[#found + 1] = { path = path, size = attr.size or 0, time = made }
                        total = total + (attr.size or 0)
                    end
                end
            end
        end
    end
    for _, root in ipairs(roots) do
        root = root:gsub("/+$", "")
        if root ~= "" then walk(root, 0) end
    end
    table.sort(found, function(a, b) return a.path:lower() < b.path:lower() end)
    return found, total
end

return Scan
