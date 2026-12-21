-- Smoke test of main.lua with stubbed KOReader modules.
-- luajit tests/ui_smoke.lua <workdir-with-books>
package.path = "./?.lua;" .. package.path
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
}
local function widget_class()
    local C = {}
    C.__index = C
    function C:new(o) o = o or {} setmetatable(o, self) self.__index = self return o end
    function C:extend(o) o = o or {} setmetatable(o, self) self.__index = self return o end
    return C
end
local ButtonDialog = widget_class()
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

local lfs = {
    attributes = function(p, what)
        local f = io.open(p, "rb")
        if f then f:close() return "file" end
        local ok = os.execute("test -d " .. sh_quote(p)) == 0
        return ok and "directory" or nil
    end,
    mkdir = function(p) os.execute("mkdir -p " .. sh_quote(p)) return true end,
}
local settings_store = {}
_G.G_reader_settings = {
    readSetting = function(_, k) return settings_store[k] end,
    saveSetting = function(_, k, v) settings_store[k] = v end,
}
package.preload["ffi/archiver"] = function() return { Reader = Reader, Writer = Writer } end
package.preload["ui/widget/buttondialog"] = function() return ButtonDialog end
package.preload["ui/widget/confirmbox"] = function() return ConfirmBox end
package.preload["ui/widget/infomessage"] = function() return InfoMessage end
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
local Plugin = dofile("main.lua")
local menu_items = {}
local plugin = Plugin:new{ ui = { menu = { registerToMainMenu = function(_, p) p:addToMainMenu(menu_items) end } } }
plugin:init()
assert(menu_items.epubconverter, "menu not registered")
note("MENU", menu_items.epubconverter.text)
for _, it in ipairs(menu_items.epubconverter.sub_item_table) do note("  ITEM", it.text) end
menu_items.epubconverter.sub_item_table[3].callback()
local meta = dofile("_meta.lua")
note("META", meta.fullname, "|", meta.description:sub(1, 60))
local row_fn = FileManager.file_dialog_added_buttons[1]

local function run_queue()
    while #queue > 0 do table.remove(queue, 1)() end
end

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
