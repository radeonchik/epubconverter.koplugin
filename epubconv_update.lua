--[[
Self-update from GitHub releases.

Plain Lua: the network, zip reader and file system come in as arguments,
so tests/update_test.lua runs it on a PC.

  check(get, decode, current)      -> info | nil, err     (info.newer tells if it is an update)
  install(zip, plugin_dir, fs, current) -> new_version | nil, err

Install never leaves a half-updated plugin on a bad download: it reads and
checks the whole archive first (paths, _meta.lua version, every .lua file
compiles), writes all files next to the old ones as *.upd, and only then
renames them into place.
]]
local U = {}

U.REPO = "radeonchik/epubconverter.koplugin"
U.API_URL = "https://api.github.com/repos/" .. U.REPO .. "/releases/latest"
U.ASSET = "epubconverter.koplugin.zip"
U.MAX_TOTAL = 8 * 1024 * 1024   -- the whole plugin is ~250 KB
U.DAY = 24 * 3600

-- "v2.10.1" -> {2, 10, 1}; nil if there is no number
function U.parse_version(s)
    if type(s) ~= "string" then return nil end
    local t = {}
    for n in s:gsub("^[vV]", ""):gmatch("%d+") do t[#t + 1] = tonumber(n) end
    return #t > 0 and t or nil
end

-- true if version string a is newer than b
function U.newer(a, b)
    local x, y = U.parse_version(a), U.parse_version(b)
    if not x then return false end
    if not y then return true end
    for i = 1, math.max(#x, #y) do
        local p, q = x[i] or 0, y[i] or 0
        if p ~= q then return p > q end
    end
    return false
end

-- Release notes for a small screen: no markdown, at most max_len bytes.
function U.notes_text(body, max_len)
    if type(body) ~= "string" then return "" end
    max_len = max_len or 700
    local lines = {}
    for line in (body:gsub("\r", "") .. "\n"):gmatch("(.-)\n") do
        line = line:gsub("^#+%s*", ""):gsub("%*%*", ""):gsub("__", ""):gsub("`", "")
        line = line:gsub("^%s*[-*]%s+", "• ")
        line = line:gsub("%[([^%]]+)%]%([^)]+%)", "%1")       -- [text](url) -> text
        if not (line:match("^%s*$") and (#lines == 0 or lines[#lines] == "")) then
            lines[#lines + 1] = line:match("^%s*$") and "" or line
        end
    end
    while lines[#lines] == "" do lines[#lines] = nil end
    local text = table.concat(lines, "\n")
    if #text > max_len then
        local cut = max_len
        -- do not split a UTF-8 character
        while cut > 0 and text:byte(cut + 1) and text:byte(cut + 1) >= 0x80 and text:byte(cut + 1) < 0xC0 do
            cut = cut - 1
        end
        text = text:sub(1, cut):gsub("%s+%S*$", "") .. "…"
    end
    return text
end

-- Read the latest release.
-- get(url) -> body | nil, err;  decode(json) -> table
function U.check(get, decode, current)
    local body, err = get(U.API_URL)
    if not body then return nil, err or "network" end
    local ok, rel = pcall(decode, body)
    if not ok or type(rel) ~= "table" then return nil, "bad answer" end
    if type(rel.tag_name) ~= "string" then
        return nil, type(rel.message) == "string" and rel.message or "bad answer"
    end
    local url, size
    if type(rel.assets) == "table" then
        for _, a in ipairs(rel.assets) do
            if type(a) == "table" and a.name == U.ASSET and type(a.browser_download_url) == "string" then
                url, size = a.browser_download_url, tonumber(a.size)
            end
        end
    end
    local version = rel.tag_name:gsub("^[vV]", "")
    return {
        version = version,
        newer = U.newer(version, current),
        url = url,
        size = size,
        notes = U.notes_text(rel.body),
        page = type(rel.html_url) == "string" and rel.html_url or nil,
    }
end

-- Version from the text of a _meta.lua
function U.meta_version(src)
    return type(src) == "string" and src:match('version%s*=%s*"([^"]+)"') or nil
end

local function safe_rel(p)
    if p == "" or p:find("^/") or p:find("\\", 1, true) or p:find("%z") then return false end
    for part in p:gmatch("[^/]+") do
        if part == ".." or part == "." then return false end
    end
    return true
end

--[[ Install the plugin archive into plugin_dir.
zip: { list(), read(name), close() }, called with ":" like the zip adapter in main.lua
fs:  { write(path, data) -> true | nil, err;  rename(a, b) -> true | nil, err;
       remove(path);  mkdir(path);  is_dir(path) -> bool }
]]
function U.install(zip, plugin_dir, fs, current)
    local names = zip:list()
    -- the release zip holds "epubconverter.koplugin/<files>"; accept a flat zip too
    local prefix = ""
    for _, n in ipairs(names) do
        if n:match("^[^/]+/_meta%.lua$") then prefix = n:match("^([^/]+/)") end
    end
    local files, total, seen_meta, seen_main = {}, 0, false, false
    for _, n in ipairs(names) do
        if n:sub(1, #prefix) == prefix and not n:find("/$") then
            local rel = n:sub(#prefix + 1)
            if rel:match("^%._") or rel:match("/%._") or rel:match("^__MACOSX/") then
                rel = nil                                    -- macOS litter
            elseif not safe_rel(rel) then
                return nil, "bad path in archive: " .. rel
            end
            if rel then
                local data = zip:read(n)
                if type(data) ~= "string" then return nil, "cannot read " .. rel end
                total = total + #data
                if total > U.MAX_TOTAL then return nil, "archive too large" end
                if rel:match("%.lua$") then
                    local f, cerr = loadstring(data, "=" .. rel)
                    if not f then return nil, "broken file " .. rel .. ": " .. tostring(cerr) end
                end
                if rel == "_meta.lua" then seen_meta = data end
                if rel == "main.lua" then seen_main = true end
                files[#files + 1] = { rel = rel, data = data }
            end
        end
    end
    zip:close()
    if not seen_meta or not seen_main then return nil, "not a plugin archive" end
    local version = U.meta_version(seen_meta)
    if not version then return nil, "no version in _meta.lua" end
    if current and not U.newer(version, current) then
        return nil, "archive is not newer (" .. version .. ")"
    end

    -- write everything aside first
    local written = {}
    local function undo()
        for _, p in ipairs(written) do fs.remove(p) end
    end
    for _, f in ipairs(files) do
        local dir = f.rel:match("^(.*)/[^/]+$")
        if dir then
            local acc = plugin_dir
            for part in dir:gmatch("[^/]+") do
                acc = acc .. "/" .. part
                if not fs.is_dir(acc) then fs.mkdir(acc) end
            end
        end
        local tmp = plugin_dir .. "/" .. f.rel .. ".upd"
        local ok, werr = fs.write(tmp, f.data)
        if not ok then
            undo()
            return nil, "cannot write " .. f.rel .. ": " .. tostring(werr)
        end
        written[#written + 1] = tmp
    end
    -- _meta.lua last, so a plugin with an old version number is never "new"
    table.sort(files, function(a, b)
        if (a.rel == "_meta.lua") ~= (b.rel == "_meta.lua") then return b.rel == "_meta.lua" end
        return a.rel < b.rel
    end)
    for _, f in ipairs(files) do
        local dst = plugin_dir .. "/" .. f.rel
        local ok, rerr = fs.rename(dst .. ".upd", dst)
        if not ok then
            undo()
            return nil, "cannot replace " .. f.rel .. ": " .. tostring(rerr)
        end
    end
    return version
end

-- Should the automatic check run now?
function U.due(last_check, now)
    return type(last_check) ~= "number" or now - last_check >= U.DAY or now < last_check
end

return U
