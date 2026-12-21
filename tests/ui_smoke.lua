-- Smoke test of main.lua with stubbed KOReader modules.
-- luajit tests/ui_smoke.lua <workdir-with-books> [scan|settings]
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
    check(#formats == 7, "7 format switches")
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
    local forget = root[#root - 3]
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
