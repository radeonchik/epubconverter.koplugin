-- Minimal lfs replacement for PC tests (uses coreutils).
local function q(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local fs = {}
function fs.dir(path)
    local p = io.popen("LC_ALL=C ls -A1 -- " .. q(path) .. " 2>/dev/null")
    local names = {}
    for l in p:lines() do names[#names + 1] = l end
    p:close()
    local i = 0
    return function() i = i + 1 return names[i] end
end
local function stat(path, follow)
    local p = io.popen("LC_ALL=C stat " .. (follow and "-L " or "") .. "-c '%F|%s|%Y' -- " .. q(path) .. " 2>/dev/null")
    local l = p:read("*l") p:close()
    if not l then return nil end
    local kind, size, mtime = l:match("^(.-)|(%d+)|(%d+)$")
    local mode = kind == "directory" and "directory" or kind == "symbolic link" and "link"
                 or kind:find("regular") and "file" or "other"
    return { mode = mode, size = tonumber(size), modification = tonumber(mtime) }
end
function fs.attributes(path, what)
    local a = stat(path, true)
    if what then return a and a[what] end
    return a
end
function fs.symlinkattributes(path) return stat(path, false) end
function fs.mkdir(path) return os.execute("mkdir -p " .. q(path)) == 0 end
function fs.rmdir(path) local r = os.execute("rmdir -- " .. q(path) .. " 2>/dev/null") return r == true or r == 0 end
return fs
