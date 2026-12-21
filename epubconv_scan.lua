--[[
Find files under a folder that the converter can turn into EPUB.

Plain Lua: the file system is passed in (KOReader's lfs on the device, a stub
in tests), so this is testable on a PC.

    local Scan = require("epubconv_scan")
    local files = Scan.find("/mnt/us/documents", lfs, { skip = { [path] = true } })
]]
local Scan = {}

local SUPPORTED = { txt = true, fb2 = true, rtf = true, doc = true, docx = true, odt = true,
                    htm = true, html = true, xhtml = true }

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

function Scan.is_supported(path)
    local low = path:lower()
    if low:find("%.fb2%.zip$") or low:find("%.txt%.zip$") then return true end
    local ext = low:match("%.([^%./]+)$")
    return ext and SUPPORTED[ext] or false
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
-- Returns sorted list of paths, and true if the walk was cut short.
function Scan.find(root, fs, opts)
    opts = opts or {}
    local skip = opts.skip or {}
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
                    elseif attr.mode == "file" and Scan.is_supported(name)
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

return Scan
