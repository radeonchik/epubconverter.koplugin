-- Self-update logic on a PC.
-- luajit tests/update_test.lua <workdir>          offline cases
-- luajit tests/update_test.lua <workdir> live     also asks GitHub for the real latest release
package.path = "./?.lua;" .. package.path
local U = require("epubconv_update")

local work = assert(arg[1], "usage: update_test.lua <workdir> [live]")
local failed = 0
local function check(cond, msg)
    print((cond and "PASS " or "FAIL ") .. msg)
    if not cond then failed = failed + 1 end
end
local function sh_quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local function sh(cmd) local ok = os.execute(cmd) return ok == true or ok == 0 end
local function read(path)
    local f = io.open(path, "rb") if not f then return nil end
    local d = f:read("*a") f:close() return d
end

-- JSON -> Lua table via python (KOReader has its own json module)
local function decode(text)
    local tmp = work .. "/j.json"
    local f = assert(io.open(tmp, "wb")) f:write(text) f:close()
    local p = io.popen("python3 -I -c " .. sh_quote([[
import json, sys
def lua(v):
    if v is None: return "nil"
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return repr(v)
    if isinstance(v, str): return "'" + "".join("\\%d" % b for b in v.encode()) + "'"
    if isinstance(v, list): return "{" + ",".join(lua(x) for x in v) + "}"
    return "{" + ",".join("[" + lua(k) + "]=" + lua(x) for k, x in v.items()) + "}"
print("return " + lua(json.load(open(sys.argv[1], encoding="utf-8"))))
]]) .. " " .. sh_quote(tmp) .. " 2>/dev/null")
    local src = p:read("*a") p:close()
    return assert(loadstring(src))()
end

local function open_zip(path)
    local names = {}
    local p = io.popen("unzip -Z1 " .. sh_quote(path) .. " 2>/dev/null")
    for l in p:lines() do names[#names + 1] = l end
    p:close()
    if #names == 0 then return nil end
    return {
        list = function() return names end,
        read = function(_, name)
            local q = io.popen("unzip -p " .. sh_quote(path) .. " " .. sh_quote(name:gsub("([%[%]%*%?])", "\\%1")))
            local d = q:read("*a") q:close() return d
        end,
        close = function() end,
    }
end

local fs = {
    write = function(path, data)
        local f, err = io.open(path, "wb")
        if not f then return nil, err end
        f:write(data) f:close() return true
    end,
    rename = os.rename,
    remove = os.remove,
    mkdir = function(path) return sh("mkdir " .. sh_quote(path)) end,
    is_dir = function(path) return sh("test -d " .. sh_quote(path)) end,
}

-- build a zip from {name = content}
local function make_zip(path, files)
    local spec = work .. "/spec.lua.txt"
    local f = assert(io.open(spec, "wb"))
    for name, data in pairs(files) do
        f:write(#name, "\n", name, #data, "\n", data)
    end
    f:close()
    assert(sh("python3 -I -c " .. sh_quote([[
import sys, zipfile
spec, out = sys.argv[1], sys.argv[2]
b = open(spec, "rb").read(); i = 0
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    while i < len(b):
        j = b.index(b"\n", i); n = int(b[i:j]); name = b[j+1:j+1+n].decode(); i = j + 1 + n
        j = b.index(b"\n", i); n = int(b[i:j]); z.writestr(name, b[j+1:j+1+n]); i = j + 1 + n
]]) .. " " .. sh_quote(spec) .. " " .. sh_quote(path)))
end

-- a copy of the plugin to update
local function fresh_plugin(name)
    local dir = work .. "/" .. name .. "/epubconverter.koplugin"
    sh("rm -rf " .. sh_quote(work .. "/" .. name) .. " && mkdir -p " .. sh_quote(dir) ..
       " && cp *.lua " .. sh_quote(dir))
    return dir
end
local function snapshot(dir)
    local p = io.popen("cd " .. sh_quote(dir) .. " && find . -type f | sort | xargs md5sum")
    local s = p:read("*a") p:close() return s
end

---------------------------------------------------------------- versions, notes
check(U.newer("2.3", "2.2") and U.newer("v2.10", "2.9") and U.newer("3", "2.9.9"), "newer versions")
check(not U.newer("2.2", "2.2") and not U.newer("v2.2.0", "2.2") and not U.newer("2.1", "2.2"), "same or older is not newer")
check(U.newer("2.3", nil) and not U.newer("beta", "2.2"), "missing or bad versions")
check(U.due(nil, 1000) and not U.due(1000, 1000 + 3600) and U.due(1000, 1000 + U.DAY) and U.due(5000, 1000),
      "daily check timing (clock moved back counts as due)")
local notes = U.notes_text("**Install:** see [README](https://x)\r\n\r\n\r\n### New\n- **Finds** books\n* `code` here\n\n")
check(notes == "Install: see README\n\nNew\n• Finds books\n• code here", "release notes cleaned: " .. notes:gsub("\n", " | "))
local long = U.notes_text(string.rep("Книга ", 300), 100)
check(#long <= 104 and long:find("…$") and long:sub(1, -4):find("^[%z\1-\127\194-\244][\128-\191]*") ~= nil
      and select(2, long:sub(1, -4):gsub("[\192-\255]", "")) == select(2, long:sub(1, -4):gsub("[\208-\209]", "")),
      "long notes cut on a character boundary")

---------------------------------------------------------------- check()
local release = [[{"tag_name":"v2.3","html_url":"https://github.com/r/p/releases/tag/v2.3",
 "body":"### New\n- Self-update","assets":[{"name":"other.zip","browser_download_url":"https://x/other.zip","size":1},
 {"name":"epubconverter.koplugin.zip","browser_download_url":"https://x/p.zip","size":1234}]}]]
local asked
local info = U.check(function(url) asked = url return release end, decode, "2.2")
check(asked == U.API_URL, "asks the releases API")
check(info and info.version == "2.3" and info.newer and info.url == "https://x/p.zip" and info.size == 1234
      and info.notes == "New\n• Self-update", "release parsed")
info = U.check(function() return release end, decode, "2.3")
check(info and not info.newer, "same version is not offered")
local i2, err = U.check(function() return nil, "timeout" end, decode, "2.2")
check(not i2 and err == "timeout", "network error passed on")
i2, err = U.check(function() return '{"message":"API rate limit exceeded"}' end, decode, "2.2")
check(not i2 and err == "API rate limit exceeded", "GitHub error message passed on")
i2, err = U.check(function() return "<html>captive portal</html>" end, decode, "2.2")
check(not i2 and err == "bad answer", "non-JSON answer (hotel Wi-Fi page)")
info = U.check(function() return '{"tag_name":"v2.4","assets":[]}' end, decode, "2.2")
check(info and info.newer and info.url == nil and info.notes == "", "release without the zip")

---------------------------------------------------------------- install()
local function plugin_files(version, extra)
    local t = {}
    for _, n in ipairs({ "main.lua", "epubconv.lua", "epubconv_text.lua", "epubconv_i18n.lua",
                         "epubconv_scan.lua", "epubconv_update.lua" }) do
        t["epubconverter.koplugin/" .. n] = read(n) .. "\n-- " .. version .. "\n"
    end
    t["epubconverter.koplugin/_meta.lua"] = read("_meta.lua"):gsub('version = "[^"]+"', 'version = "' .. version .. '"')
    t["epubconverter.koplugin/README.md"] = "readme " .. version
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end

local dir = fresh_plugin("good")
make_zip(work .. "/good.zip", plugin_files("9.1"))
local v, ierr = U.install(open_zip(work .. "/good.zip"), dir, fs, "2.2")
check(v == "9.1", "installs a good archive: " .. tostring(v or ierr))
check(U.meta_version(read(dir .. "/_meta.lua")) == "9.1" and read(dir .. "/main.lua"):find("%-%- 9.1\n$")
      and read(dir .. "/README.md") == "readme 9.1", "files replaced")
check(snapshot(dir):find("%.upd") == nil, "no leftover .upd files")

-- every bad archive must leave the plugin exactly as it was
local function rejected(name, files, current, expect)
    local d = fresh_plugin(name)
    local before = snapshot(d)
    make_zip(work .. "/" .. name .. ".zip", files)
    local ver, e = U.install(open_zip(work .. "/" .. name .. ".zip"), d, fs, current or "2.2")
    check(not ver and tostring(e):find(expect, 1, true) and snapshot(d) == before,
          name .. " rejected, plugin untouched: " .. tostring(e))
end
rejected("broken-lua", plugin_files("9.2", { ["epubconverter.koplugin/epubconv.lua"] = "local x = = 1" }), nil, "broken file epubconv.lua")
rejected("not-newer", plugin_files("2.2"), "2.2", "not newer")
rejected("older", plugin_files("2.0"), "2.2", "not newer")
rejected("escape", plugin_files("9.3", { ["epubconverter.koplugin/../evil.lua"] = "return 1" }), nil, "bad path")
local no_main = plugin_files("9.4") no_main["epubconverter.koplugin/main.lua"] = nil
rejected("no-main", no_main, nil, "not a plugin archive")
rejected("not-plugin", { ["photo.jpg"] = "\255\216\255" }, nil, "not a plugin archive")
local no_ver = plugin_files("9.5") no_ver["epubconverter.koplugin/_meta.lua"] = "return {}"
rejected("no-version", no_ver, nil, "no version")

-- a flat zip (files at the top) and macOS litter
dir = fresh_plugin("flat")
local flat = {}
for k, val in pairs(plugin_files("9.6")) do flat[k:gsub("^epubconverter%.koplugin/", "")] = val end
flat["__MACOSX/._main.lua"] = "junk"
make_zip(work .. "/flat.zip", flat)
v = U.install(open_zip(work .. "/flat.zip"), dir, fs, "2.2")
check(v == "9.6" and not read(dir .. "/__MACOSX/._main.lua"), "flat zip installs, macOS junk skipped")

-- a write failure halfway leaves no trace
dir = fresh_plugin("diskfull")
local before = snapshot(dir)
make_zip(work .. "/diskfull.zip", plugin_files("9.7"))
local writes = 0
local full_fs = setmetatable({ write = function(p, d)
    writes = writes + 1
    if writes == 4 then return nil, "No space left on device" end
    return fs.write(p, d)
end }, { __index = fs })
v, ierr = U.install(open_zip(work .. "/diskfull.zip"), dir, full_fs, "2.2")
check(not v and ierr:find("No space left", 1, true) and snapshot(dir) == before, "disk full: plugin untouched")

---------------------------------------------------------------- the real release on GitHub
if arg[2] == "live" then
    local function curl_get(url)
        local p = io.popen("curl -sfL -H 'Accept: application/vnd.github+json' -A KOReader-epubconverter " .. sh_quote(url))
        local d = p:read("*a") local ok = p:close()
        if not ok or d == "" then return nil, "curl failed" end
        return d
    end
    local live, lerr = U.check(curl_get, decode, "0.1")
    check(live and live.newer and live.url, "live: latest release " .. tostring(live and live.version or lerr))
    if live and live.url then
        local zip = work .. "/live.zip"
        check(sh("curl -sfL -A KOReader-epubconverter -o " .. sh_quote(zip) .. " " .. sh_quote(live.url)),
              "live: asset downloaded through the redirect")
        local size = tonumber(io.popen("stat -c %s " .. sh_quote(zip)):read("*l"))
        check(size == live.size, "live: size matches the API (" .. tostring(size) .. ")")
        dir = fresh_plugin("live")
        v, ierr = U.install(open_zip(zip), dir, fs, "0.1")
        check(v == live.version, "live: installs " .. tostring(v or ierr))
        print("  notes shown on the Kindle:\n    " .. live.notes:gsub("\n", "\n    "))
    end
end

print(failed == 0 and "all passed" or (failed .. " failed"))
os.exit(failed == 0 and 0 or 1)
