-- Smoke test of main.lua with stubbed KOReader modules.
-- luajit tests/ui_smoke.lua <workdir-with-books> [scan|settings|update|backup]
--   default: long-press "To EPUB" on every file
--   scan:    startup scan of the home folder, checklist, convert / don't convert
package.path = "./?.lua;./tests/?.lua;" .. package.path
local work = assert(arg[1], "workdir")

local function sh_quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local log = {}
local function note(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end log[#log + 1] = table.concat(t, " ") end

-- ---------- stubs
local queue = {}
local window_stack = {}
local UIManager = {
    show = function(_, w) window_stack[#window_stack + 1] = w; note("SHOW", w.text or w.name or "?") end,
    close = function(_, w)
        for i = #window_stack, 1, -1 do if window_stack[i] == w then table.remove(window_stack, i) end end
    end,
    forceRePaint = function() end,
    nextTick = function(_, f) queue[#queue + 1] = f end,
    getTopmostVisibleWidget = function() return window_stack[#window_stack] end,
    scheduleIn = function(_, secs, f) queue[#queue + 1] = f end,
}
local function widget_class()
    local C = {}
    C.__index = C
    function C:new(o) o = o or {} setmetatable(o, self) self.__index = self return o end
    function C:extend(o) o = o or {} setmetatable(o, self) self.__index = self return o end
    return C
end
local ButtonDialog = widget_class()
local Menu = widget_class()
function Menu:switchItemTable(title, items, n, match, subtitle)
    if title then self.title = title end
    if items then self.item_table = items end
    if subtitle then self.subtitle = subtitle end
end
local ConfirmBox = widget_class()
local InfoMessage = widget_class()
local WidgetContainer = widget_class()

local FileManager = { instance = { file_chooser = { refreshPath = function() note("REFRESH") end } } }
function FileManager.addFileDialogButtons(self, id, fn)
    self.file_dialog_added_buttons = self.file_dialog_added_buttons or { index = {} }
    table.insert(self.file_dialog_added_buttons, fn)
end
function FileManager.instance:onToggleSelectMode() self.selected_files = nil; note("SELECT MODE OFF") end

local function open_zip_cli(path)
    return path
end
local Reader = {}
Reader.__index = Reader
function Reader:new() return setmetatable({}, Reader) end
function Reader:open(path) self.path = path return true end
function Reader:iterate()
    local p = io.popen("unzip -Z1 " .. sh_quote(self.path))
    local names = {}
    for l in p:lines() do names[#names + 1] = { path = l, mode = l:sub(-1) == "/" and "dir" or "file" } end
    p:close()
    local i = 0
    return function() i = i + 1 return names[i] end
end
function Reader:extractToMemory(name)
    local p = io.popen("unzip -p " .. sh_quote(self.path) .. " " .. sh_quote(name))
    local d = p:read("*a") p:close() return d
end
function Reader:close() end
local Writer = {}
Writer.__index = Writer
function Writer:new() return setmetatable({ files = {}, comp = "deflate" }, Writer) end
function Writer:open(path, fmt) assert(fmt == "epub") self.path = path return true end
function Writer:setZipCompression(m) self.comp = m return true end
function Writer:addFileFromMemory(name, data) self.files[#self.files + 1] = { name, data, self.comp } return true end
function Writer:close()
    local dir = os.tmpname() os.remove(dir) os.execute("mkdir -p " .. sh_quote(dir))
    local args = {}
    for i, f in ipairs(self.files) do
        local fn = dir .. "/" .. i
        local o = io.open(fn, "wb") o:write(f[2]) o:close()
        args[#args + 1] = sh_quote(fn) .. " " .. sh_quote(f[1]) .. " " .. f[3]
    end
    local py = [[
import sys, zipfile
out = sys.argv[1]; a = sys.argv[2:]
with zipfile.ZipFile(out, 'w') as z:
    for i in range(0, len(a), 3):
        z.write(a[i], a[i+1], compress_type=zipfile.ZIP_STORED if a[i+2] == 'store' else zipfile.ZIP_DEFLATED)
]]
    os.execute("python3 -I -c " .. sh_quote(py) .. " " .. sh_quote(self.path) .. " " .. table.concat(args, " "))
    os.execute("rm -r " .. sh_quote(dir))
end

local lfs = require("fs_shim")
local settings_store = {}
_G.G_reader_settings = {
    readSetting = function(_, k) return settings_store[k] end,
    saveSetting = function(_, k, v) settings_store[k] = v end,
}
package.preload["ffi/archiver"] = function() return { Reader = Reader, Writer = Writer } end
package.preload["ui/widget/buttondialog"] = function() return ButtonDialog end
package.preload["ui/widget/confirmbox"] = function() return ConfirmBox end
package.preload["ui/widget/infomessage"] = function() return InfoMessage end
package.preload["ui/widget/menu"] = function() return Menu end
local PathChooser = widget_class()
package.preload["ui/widget/pathchooser"] = function() return PathChooser end
package.preload["ui/widget/container/widgetcontainer"] = function() return WidgetContainer end
package.preload["apps/filemanager/filemanager"] = function() return FileManager end
package.preload["ui/uimanager"] = function() return UIManager end
package.preload["libs/libkoreader-lfs"] = function() return lfs end
package.preload["logger"] = function() return { warn = function(...) note("WARN", ...) end, dbg = function() end } end
package.preload["util"] = function() return {} end
package.preload["gettext"] = function()
    return setmetatable({ current_lang = os.getenv("UI_LANG") or "C" }, { __call = function(_, s) return s end })
end
package.preload["apps/reader/readerui"] = function() return { showReader = function(_, f) note("OPEN", f) end } end

-- ---------- run
local function run_queue()
    while #queue > 0 do table.remove(queue, 1)() end
end
local function find_item(items, key)
    for _, it in ipairs(items) do if it.key == key then return it end end
end

if arg[2] == "backup" then
    settings_store.home_dir = work
    local function check(cond, msg) print((cond and "PASS " or "FAIL ") .. msg) if not cond then os.exit(1) end end
    local function top() return window_stack[#window_stack] end
    local function exists(p) return os.execute("test -e " .. sh_quote(p)) == true or os.execute("test -e " .. sh_quote(p)) == 0 end
    local function count(pattern)
        local p = io.popen("cd " .. sh_quote(work) .. " && find . -path " .. sh_quote(pattern) .. " | wc -l")
        local n = tonumber(p:read("*l")) p:close() return n
    end
    local Plugin = dofile("main.lua")
    local fm = FileManager.instance
    local items = {}
    fm.menu = { registerToMainMenu = function(_, p) p:addToMainMenu(items) end }
    local plugin = Plugin:new{ ui = fm }
    plugin:init()
    queue = {}
    local clean
    for _, it in ipairs(items.epubconverter.sub_item_table) do
        if it.text == "Delete originals from Backup…" then clean = it end
    end
    check(clean ~= nil, "menu item present")

    -- nothing converted yet
    clean.callback() run_queue()
    check(top().text:find("No originals to delete", 1, true), "nothing to delete at first")
    UIManager:close(top())

    -- convert everything for real; originals go to Backup folders
    local books = {}
    local p = io.popen("cd " .. sh_quote(work) .. " && find . -type f ! -name '*.epub' | sort")
    for l in p:lines() do books[#books + 1] = work .. l:sub(2) end
    p:close()
    plugin:convertFiles(books) run_queue()
    UIManager:close(top())
    local n = count("*/Backup/*")
    check(n == #books, n .. " originals in Backup folders")
    -- the user's own file in a Backup folder, and an original whose EPUB was deleted
    local f = io.open(work .. "/Backup/my-own-notes.jpg", "wb") f:write("x") f:close()
    local sub_epub = io.popen("cd " .. sh_quote(work) .. " && ls sub/*.epub | head -1"):read("*l")
    os.remove(work .. "/" .. sub_epub)
    -- two of the root books were converted long ago
    os.execute("cd " .. sh_quote(work) .. " && for e in $(ls *.epub | head -2); do touch -d '40 days ago' \"$e\"; done")

    clean.callback() run_queue()
    local dlg = top()
    check(getmetatable(dlg) == ButtonDialog and dlg.title:find(tostring(#books - 1) .. " originals", 1, true),
          "dialog counts " .. (#books - 1) .. " (not the jpg, not the one without EPUB): " .. dlg.title:gsub("\n", " | "))
    check(dlg.title:find("more than 30 days ago: 2", 1, true), "two are old")
    local row = dlg.buttons[2]
    check(row[1].text == "Delete older (2)" and row[2].text == "Delete all (" .. (#books - 1) .. ")", "buttons: " .. row[1].text .. " / " .. row[2].text)
    row[1].callback()
    check(top().text:find("Deleted: 2 files", 1, true), "deleted old: " .. top().text)
    UIManager:close(top())
    check(count("*/Backup/*") == n + 1 - 2, "two originals gone")

    -- Cancel changes nothing
    clean.callback() run_queue()
    dlg = top()
    check(#dlg.buttons[2] == 1, "only Delete all left when nothing is old")
    dlg.buttons[1][1].callback()
    check(count("*/Backup/*") == n - 1, "cancel keeps files")

    clean.callback() run_queue()
    top().buttons[2][1].callback()
    UIManager:close(top())
    check(exists(work .. "/Backup/my-own-notes.jpg"), "the user's own file in Backup stays")
    check(count("*/Backup/*") == 2, "left: the jpg and the original without EPUB")
    check(not exists(work .. "/sub/deeper/Backup"), "an emptied Backup folder is removed")
    check(count("*.epub") == #books - 1, "all EPUB books stay")
    clean.callback() run_queue()
    check(top().text:find("No originals to delete", 1, true), "nothing left to delete")
    os.exit(0)
end

if arg[2] == "update" then
    local function check(cond, msg) print((cond and "PASS " or "FAIL ") .. msg) if not cond then os.exit(1) end end
    local function top() return window_stack[#window_stack] end
    local function read(path) local f = io.open(path, "rb") if not f then return nil end local d = f:read("*a") f:close() return d end
    local fm = FileManager.instance
    window_stack[1] = fm                                 -- the file browser is on screen
    -- a copy of the plugin that will update itself
    local dir = work .. "/plugins/epubconverter.koplugin"
    os.execute("rm -rf " .. sh_quote(work .. "/plugins") .. " && mkdir -p " .. sh_quote(dir) .. " && cp *.lua " .. sh_quote(dir))
    -- the new release: same code, version 9.9
    local zip = work .. "/release.zip"
    os.execute("python3 -I -c " .. sh_quote([[
import sys, zipfile, glob, os, re
out = sys.argv[1]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for f in sorted(glob.glob("*.lua")):
        data = open(f, encoding="utf-8").read()
        if f == "_meta.lua": data = re.sub(r'version = "[^"]+"', 'version = "9.9"', data)
        z.writestr("epubconverter.koplugin/" + f, data)
]]) .. " " .. sh_quote(zip))
    local zip_data = read(zip)

    -- network stubs
    local net = { online = true, calls = 0, release_status = 200, asset_status = 200, version = "v9.9" }
    local function release_json()
        return string.format('{"tag_name":"%s","html_url":"https://x","body":"### New\\n- **Self-update**",'
            .. '"assets":[{"name":"epubconverter.koplugin.zip","browser_download_url":"https://dl/p.zip","size":%d}]}',
            net.version, #zip_data)
    end
    package.preload["socket"] = function() return { skip = function(n, ...) return select(n + 1, ...) end } end
    package.preload["socketutil"] = function()
        return {
            LARGE_BLOCK_TIMEOUT = 10, LARGE_TOTAL_TIMEOUT = 30, FILE_BLOCK_TIMEOUT = 15, FILE_TOTAL_TIMEOUT = 60,
            set_timeout = function() end, reset_timeout = function() end,
            table_sink = function(t) return function(chunk) if chunk then t[#t + 1] = chunk end return 1 end end,
            file_sink = function(f) return function(chunk) if chunk then return f:write(chunk) end f:close() return 1 end end,
        }
    end
    package.preload["socket.http"] = function()
        return { request = function(req)
            net.calls = net.calls + 1
            net.last_ua = req.headers and req.headers["User-Agent"]
            if req.url:find("api.github.com", 1, true) then
                if net.release_status ~= 200 then return 1, net.release_status, {}, "HTTP/1.1 " .. net.release_status end
                req.sink(release_json()) req.sink(nil)
            else
                if net.asset_status ~= 200 then return 1, net.asset_status, {}, "HTTP/1.1 " .. net.asset_status .. " Not Found" end
                req.sink(net.truncate and zip_data:sub(1, 100) or zip_data) req.sink(nil)
            end
            return 1, 200, {}, "HTTP/1.1 200 OK"
        end }
    end
    -- KOReader's json: decode with python, as in tests/update_test.lua
    package.preload["json"] = function()
        return { decode = function(text)
            local tmp = work .. "/j.json"
            local f = io.open(tmp, "wb") f:write(text) f:close()
            local pp = io.popen("python3 -I -c " .. sh_quote([[
import json, sys
def lua(v):
    if v is None: return "nil"
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return repr(v)
    if isinstance(v, str): return "'" + "".join("\\%d" % b for b in v.encode()) + "'"
    if isinstance(v, list): return "{" + ",".join(lua(x) for x in v) + "}"
    return "{" + ",".join("[" + lua(k) + "]=" + lua(x) for k, x in v.items()) + "}"
print("return " + lua(json.load(open(sys.argv[1], encoding="utf-8"))))
]]) .. " " .. sh_quote(tmp))
            local src = pp:read("*a") pp:close()
            return assert(loadstring(src))()
        end }
    end
    local NetworkMgr = {
        isConnected = function() return net.online end,
        isOnline = function() return net.online end,
        runWhenOnline = function(_, cb) if net.online then cb() else net.asked_wifi = true end end,
    }
    package.preload["ui/network/manager"] = function() return NetworkMgr end
    local restarted = false
    UIManager.askForRestart = function() restarted = true end

    local items
    local function start()
        -- a fresh KOReader session: module state starts over
        package.loaded["epubconv_update"] = nil
        local Plugin = dofile("main.lua")
        items = {}
        fm.menu = { registerToMainMenu = function(_, p) p:addToMainMenu(items) end }
        local plugin = Plugin:new{ ui = fm, path = dir }
        plugin:init()
        return plugin
    end
    local function upd_menu()
        for _, it in ipairs(items.epubconverter.sub_item_table) do
            if it.text == "Updates" then return it.sub_item_table end
        end
    end
    local function close_all() while #window_stack > 1 do table.remove(window_stack) end end

    settings_store.home_dir = work .. "/nonexistent"     -- no startup book scan here
    -- 1. automatic check at startup offers the update, with "Skip this version"
    local plugin = start()
    run_queue()
    local box = top()
    check(getmetatable(box) == ConfirmBox and box.text:find("9.9", 1, true) and box.text:find("• Self-update", 1, true),
          "startup check offers 9.9: " .. tostring(box.text):gsub("\n", " | "))
    check(net.last_ua == "KOReader-epubconverter", "generic User-Agent")
    check(box.other_buttons and box.other_buttons[1][1].text == "Skip this version", "skip button on the automatic offer")
    box.other_buttons[1][1].callback() close_all()
    check(settings_store.epubconverter.skip_version == "9.9", "skipped version remembered")
    local version_item = upd_menu()[3]
    local cur = read("_meta.lua"):match('version = "([^"]+)"')
    check(version_item.text_func():find(cur, 1, true) and not version_item.enabled_func(), "menu shows installed version " .. cur)

    -- 2. next day: skipped version is not offered again; no second check the same day
    settings_store.epubconverter.last_update_check = os.time() - 25 * 3600
    plugin = start() run_queue()
    check(top() == fm, "skipped version stays quiet")
    local calls = net.calls
    plugin = start() run_queue()
    check(net.calls == calls, "no second automatic check the same day")

    -- 3. Wi-Fi off: the automatic check does nothing at all
    settings_store.epubconverter.last_update_check = nil
    net.online = false calls = net.calls
    plugin = start() run_queue()
    check(net.calls == calls and top() == fm, "no Wi-Fi: no request, nothing shown")
    net.online = true

    -- 4. waits while something else is on screen
    settings_store.epubconverter.last_update_check = nil
    settings_store.epubconverter.skip_version = nil
    plugin = start()
    local blocker = InfoMessage:new{ text = "list of found books" }
    window_stack[#window_stack + 1] = blocker
    table.remove(queue, 1)()                             -- first attempt
    check(#queue == 1 and top() == blocker, "busy screen: check postponed")
    close_all() run_queue()
    check(getmetatable(top()) == ConfirmBox, "offered once the screen is free")
    close_all()

    -- 5. manual check: offer has no skip button; a failed download leaves the plugin as it was
    local before = read(dir .. "/main.lua") .. read(dir .. "/_meta.lua")
    net.asset_status = 404
    upd_menu()[1].callback() run_queue()
    box = top()
    check(getmetatable(box) == ConfirmBox and box.other_buttons == nil, "manual offer without skip button")
    box.ok_callback() run_queue()
    check(top().text:find("Couldn't update", 1, true) and top().text:find("404", 1, true), "404: " .. top().text:gsub("\n", " | "))
    check(read(dir .. "/main.lua") .. read(dir .. "/_meta.lua") == before and not read(dir .. ".update.zip"),
          "failed download: plugin unchanged, no leftover zip")
    close_all()
    net.asset_status = 200 net.truncate = true
    upd_menu()[1].callback() run_queue() top().ok_callback() run_queue()
    check(top().text:find("incomplete", 1, true) and read(dir .. "/_meta.lua") .. "" ~= nil
          and read(dir .. "/main.lua") .. read(dir .. "/_meta.lua") == before, "cut-off download refused: " .. top().text:gsub("\n", " | "))
    close_all() net.truncate = false

    -- 6. the real install
    upd_menu()[1].callback() run_queue() top().ok_callback() run_queue()
    box = top()
    check(getmetatable(box) == ConfirmBox and box.text:find("Updated to version 9.9", 1, true), "installed: " .. box.text:gsub("\n", " | "))
    check(read(dir .. "/_meta.lua"):find('version = "9.9"', 1, true) and not read(dir .. ".update.zip"), "files on disk are 9.9, zip removed")
    local leftovers = io.popen("find " .. sh_quote(dir) .. " -name '*.upd'"):read("*a")
    check(leftovers == "", "no .upd files left")
    box.ok_callback()
    check(restarted, "Restart now asks KOReader to restart")
    close_all()
    upd_menu()[1].callback() run_queue()
    check(top().text:find("Version 9.9 is installed. Restart", 1, true), "second check before restart: " .. top().text)
    close_all()

    -- 7. after the restart: up to date; offline manual check asks for Wi-Fi
    plugin = start()
    check(upd_menu()[3].text_func():find("9.9", 1, true), "menu shows 9.9 after restart")
    upd_menu()[1].callback() run_queue()
    check(top().text:find("You have the latest version (9.9)", 1, true), "up to date: " .. top().text)
    close_all()
    net.online = false
    upd_menu()[1].callback() run_queue()
    check(net.asked_wifi and top() == fm, "offline manual check goes through KOReader's Wi-Fi prompt")
    net.online = true
    net.release_status = 403
    upd_menu()[1].callback() run_queue()
    check(top().text:find("Couldn't check for updates", 1, true), "API error shown: " .. top().text)
    close_all()

    -- 8. switch off automatic checks
    local auto = upd_menu()[2]
    check(auto.checked_func(), "automatic checks on by default")
    auto.callback()
    settings_store.epubconverter.last_update_check = nil
    net.release_status = 200 net.version = "v10.0" calls = net.calls
    plugin = start() run_queue()
    check(not auto.checked_func() and net.calls == calls, "switched off: no automatic request")
    os.exit(0)
end

if arg[2] == "settings" then
    settings_store.home_dir = work
    local function check(cond, msg) print((cond and "PASS " or "FAIL ") .. msg) if not cond then os.exit(1) end end
    local function top() return window_stack[#window_stack] end
    local function epubs()
        local p = io.popen("cd " .. sh_quote(work) .. " && find . -name '*.epub' | sort")
        local t = {} for l in p:lines() do t[#t + 1] = l end p:close() return t
    end
    local Plugin = dofile("main.lua")
    local fm = FileManager.instance
    local items = {}
    fm.menu = { registerToMainMenu = function(_, p) p:addToMainMenu(items) end }
    local plugin = Plugin:new{ ui = fm }
    plugin:init()
    queue = {}                                   -- no startup scan here
    local root = items.epubconverter.sub_item_table
    local function by_text(list, text)
        for _, it in ipairs(list) do
            local t = it.text or (it.text_func and it.text_func())
            if t == text or (t and t:find(text, 1, true) == 1) then return it end
        end
    end
    print("  menu:")
    for _, it in ipairs(root) do
        print("    " .. (it.text or it.text_func()) .. (it.sub_item_table and " ▸" or "")
              .. (it.checked_func and (it.checked_func() and " [x]" or " [ ]") or "")
              .. (it.enabled_func and not it.enabled_func() and " (disabled)" or ""))
    end

    -- formats: switch TXT off
    local formats = by_text(root, "Formats to look for").sub_item_table
    check(#formats == 8 and formats[8].text == "Markdown", "8 format switches, Markdown last")
    local txt = by_text(formats, "TXT")
    check(txt.checked_func(), "TXT on by default")
    txt.callback()
    check(not txt.checked_func(), "TXT switched off")
    plugin:scanNow(); run_queue()
    local list = top()
    local has_txt = false
    for _, it in ipairs(list.item_table) do if it.path and it.path:lower():find("%.txt$") then has_txt = true end end
    check(getmetatable(list) == Menu and not has_txt, "list has no TXT when TXT is off")
    UIManager:close(list)
    txt.callback()
    check(txt.checked_func(), "TXT back on")

    -- folder: choose the subfolder, then back to home
    local folder = by_text(root, "Folder to search").sub_item_table
    check(folder[1].checked_func(), "home folder by default")
    folder[2].callback()
    local chooser = top()
    check(getmetatable(chooser) == PathChooser and chooser.select_directory and not chooser.select_file, "folder chooser opens")
    chooser.onConfirm(work .. "/sub")
    check(folder[2].checked_func() and folder[2].text_func():find("/sub", 1, true), "custom folder shown: " .. folder[2].text_func())
    plugin:scanNow(); run_queue()
    list = top()
    local outside = false
    for _, it in ipairs(list.item_table) do if it.path and not it.path:find("/sub/", 1, true) then outside = true end end
    check(not outside, "search limited to the chosen folder")
    UIManager:close(list)
    folder[1].callback()
    check(folder[1].checked_func(), "back to home folder")

    -- decline one book, then "ask again"
    plugin:scanNow(); run_queue(); list = top()
    local n_found = 0
    for _, it in ipairs(list.item_table) do if it.path then n_found = n_found + 1 end end
    list.onMenuChoice(list, list.item_table[3])           -- untick first book
    list.onMenuChoice(list, list.item_table[2])           -- don't convert -> all declined
    local forget = by_text(root, "Ask again about declined books")
    check(forget.enabled_func() and forget.text_func():find(tostring(n_found)), "declined counted: " .. forget.text_func())
    forget.callback()
    check(not forget.enabled_func(), "declined list cleared")

    -- convert all, stop after the first book
    by_text(root, "Convert all found books").callback()
    run_queue()
    local dlg = top()
    check(getmetatable(dlg) == ButtonDialog and dlg.title:find(tostring(n_found)), "confirmation: " .. dlg.title)
    dlg.buttons[2][1].callback()                          -- Convert all (N)
    -- run the first step only, then tap the progress message
    local first = table.remove(queue, 1); first()
    local progress = top()
    check(progress.dismissable and progress.text:find("Tap to stop", 1, true), "progress can be stopped")
    progress:onTapClose()
    run_queue()
    local summary = top()
    check(summary.text:find("Stopped", 1, true), "summary: " .. summary.text:gsub("\n", " | "))
    local after_stop = #epubs()
    check(after_stop == 1, "stopped after one book (" .. after_stop .. " epub)")

    -- convert all again, to the end
    by_text(root, "Convert all found books").callback(); run_queue()
    top().buttons[2][1].callback(); run_queue()
    check(#epubs() == n_found, "all " .. n_found .. " converted")
    plugin:scanNow(); run_queue()
    check(top().text and top().text:find("No books to convert in", 1, true), "nothing left: " .. (top().text or "?"))
    os.exit(0)
end

if arg[2] == "scan" then
    -- home folder = work dir
    settings_store.home_dir = work
    local function files_now()
        local p = io.popen("cd " .. sh_quote(work) .. " && find . -type f | sort")
        local t = p:read("*a") p:close() return t
    end
    local function session()
        local Plugin = dofile("main.lua")
        local fm = FileManager.instance
        fm.menu = { registerToMainMenu = function(_, p) end }
        local plugin = Plugin:new{ ui = fm }
        plugin:init()
        return plugin
    end
    local function top() return window_stack[#window_stack] end
    local function check(cond, msg) print((cond and "PASS " or "FAIL ") .. msg) if not cond then os.exit(1) end end

    -- session 1: list appears with everything ticked
    session()
    run_queue()
    local menu = top()
    check(getmetatable(menu) == Menu, "list shown at startup")
    local books = {}
    for _, it in ipairs(menu.item_table) do if it.path then books[#books + 1] = it end end
    check(#books >= 3, "found " .. #books .. " books")
    local all_ticked = true
    for _, b in ipairs(books) do if b.mandatory ~= "✓" or b.dim then all_ticked = false end end
    check(all_ticked, "all ticked by default")
    check(menu.item_table[1].action == "convert" and menu.item_table[2].action == "skip", "actions on top")
    print("  " .. menu.title .. " | " .. menu.subtitle .. " | " .. menu.item_table[1].text)
    -- untick the second book, tick/untick the third back and forth
    local untick = books[2].path
    menu.onMenuChoice(menu, books[2])
    menu.onMenuChoice(menu, books[3]); menu.onMenuChoice(menu, books[3])
    local row2
    for _, it in ipairs(menu.item_table) do if it.path == untick then row2 = it end end
    check(row2.mandatory ~= "✓" and row2.dim, "tap unticks")
    print("  " .. menu.subtitle .. " | " .. menu.item_table[1].text)
    -- left icon: deselect all, select all
    menu.onLeftButtonTap()
    local dlg = top()
    dlg.buttons[1][2].callback()
    check(menu.item_table[1].text:find("%(0%)") ~= nil, "deselect all")
    menu.onLeftButtonTap(); top().buttons[1][1].callback()
    menu.onMenuChoice(menu, (function() for _, it in ipairs(menu.item_table) do if it.path == untick then return it end end end)())
    -- convert
    menu.onMenuChoice(menu, menu.item_table[1])
    check(top() ~= menu, "list closed")
    run_queue()
    local converted = 0
    for _, b in ipairs(books) do
        local base = b.path:gsub("%.fb2%.zip$", ""):gsub("%.[^./]+$", "")
        local f = io.open(base .. ".epub")
        if f then f:close() converted = converted + 1 end
    end
    check(converted == #books - 1, "converted " .. converted .. " of " .. #books .. " (one unticked)")
    check(settings_store.epubconverter.declined[untick], "unticked book remembered")

    -- session 2: nothing new -> no list
    window_stack = {}
    session()
    run_queue()
    check(top() == nil or getmetatable(top()) ~= Menu, "no list on next start")

    -- "find books" from the menu shows the declined one again; "Don't convert" touches nothing
    local before = files_now()
    local plugin = session()
    queue = {}
    plugin:scanNow()
    run_queue()
    menu = top()
    check(getmetatable(menu) == Menu and #menu.item_table == 3, "manual search shows the declined book")
    menu.onMenuChoice(menu, menu.item_table[2])
    run_queue()
    check(files_now() == before, "don't convert changes no files")
    check(top() ~= menu, "list closed after don't convert")

    -- X button: also nothing happens
    plugin:scanNow(); run_queue(); menu = top()
    UIManager:close(menu); run_queue()
    check(files_now() == before, "closing the list changes no files")
    os.exit(0)
end

local Plugin = dofile("main.lua")
local menu_items = {}
local plugin = Plugin:new{ ui = { menu = { registerToMainMenu = function(_, p) p:addToMainMenu(menu_items) end } } }
plugin:init()
assert(menu_items.epubconverter, "menu not registered")
note("MENU", menu_items.epubconverter.text)
for _, it in ipairs(menu_items.epubconverter.sub_item_table) do note("  ITEM", it.text) end
for _, it in ipairs(menu_items.epubconverter.sub_item_table) do
    if it.keep_menu_open then it.callback() end   -- "How to use"
end
local meta = dofile("_meta.lua")
note("META", meta.fullname, "|", meta.description:sub(1, 60))
local row_fn = FileManager.file_dialog_added_buttons[1]

queue = {}   -- skip the startup scan in this mode

-- 1) single file, via the long-press button
local files = {}
for name in io.popen("ls " .. sh_quote(work)):lines() do files[#files + 1] = work .. "/" .. name end
for _, f in ipairs(files) do
    local row = row_fn(f, true)
    if row then
        local dlg = ButtonDialog:new{ name = "dialog" }
        UIManager:show(dlg)
        note("BUTTON", row[1].text, f:match("[^/]+$"))
        row[1].callback()
        assert(not UIManager:getTopmostVisibleWidget() or UIManager:getTopmostVisibleWidget() ~= dlg, "dialog not closed")
        run_queue()
    else
        note("NO BUTTON", f:match("[^/]+$"))
    end
end
assert(row_fn(work, false) == nil, "button shown for a folder")
for _, l in ipairs(log) do print(l) end
print("--- files now:")
os.execute("cd " .. sh_quote(work) .. " && find . -type f | sort")
