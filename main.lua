--[[
EPUB Converter for KOReader.

Long-press a TXT / FB2 / FB2.ZIP / RTF / DOC / DOCX / ODT / HTML file in the
file browser -> "В EPUB". In selection mode the button converts every selected
file. The real format is detected from the file content, so a ".doc" that is
really RTF or DOCX still works.

Conversion logic lives in epubconv.lua / epubconv_text.lua (plain Lua, tested
on a PC with tests/run.lua).
]]
local Archiver = require("ffi/archiver")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local FileManager = require("apps/filemanager/filemanager")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

-- Loaded at plugin load time, while the plugin dir is on package.path.
local Conv = require("epubconv")

local EPUBConverter = WidgetContainer:extend{
    name = "epubconverter",
}

local SUPPORTED = { txt = true, fb2 = true, rtf = true, doc = true, docx = true, odt = true,
                    htm = true, html = true, xhtml = true }

local function is_supported(path)
    local low = path:lower()
    if low:find("%.fb2%.zip$") or low:find("%.txt%.zip$") then return true end
    local ext = low:match("%.([^%./]+)$")
    return ext and SUPPORTED[ext] or false
end

local function split_path(path)
    local dir, name = path:match("^(.*)/([^/]+)$")
    return dir or ".", name or path
end

local function exists(path)
    return lfs.attributes(path, "mode") ~= nil
end

-- "dir/name.ext" -> first free of "dir/name.ext", "dir/name (2).ext", ...
local function free_path(dir, stem, ext)
    local p = dir .. "/" .. stem .. ext
    local i = 2
    while exists(p) do
        p = string.format("%s/%s (%d)%s", dir, stem, i, ext)
        i = i + 1
    end
    return p
end

local function settings()
    local s = G_reader_settings:readSetting("epubconverter") or {}
    if s.backup_original == nil then s.backup_original = true end
    if s.open_after == nil then s.open_after = false end
    return s
end

local function save_settings(s)
    G_reader_settings:saveSetting("epubconverter", s)
end

---------------------------------------------------------------- archive adapters

local function open_zip(path)
    local r = Archiver.Reader:new()
    if not r:open(path) then return nil end
    local names = {}
    for entry in r:iterate() do
        if entry.mode == "file" then names[#names + 1] = entry.path end
    end
    return {
        list = function() return names end,
        read = function(_, name) return r:extractToMemory(name) end,
        close = function() r:close() end,
    }
end

local function epub_writer(path)
    local w = Archiver.Writer:new()
    if not w:open(path, "epub") then
        return nil, w.err or "не удалось создать файл"
    end
    local mtime = os.time()
    return {
        add = function(_, name, data, store)
            if store then w:setZipCompression("store") end
            local ok = w:addFileFromMemory(name, data, mtime)
            if store then w:setZipCompression("deflate") end
            if not ok then error("ошибка записи EPUB: " .. tostring(w.err)) end
        end,
        close = function() w:close() end,
    }
end

---------------------------------------------------------------- conversion

-- Returns output path or nil, error
function EPUBConverter:convertOne(path)
    local f = io.open(path, "rb")
    if not f then return nil, "не удалось открыть файл" end
    local raw = f:read("*a")
    f:close()

    local ok, book, err = pcall(Conv.convert, path, raw, open_zip)
    raw = nil -- luacheck: ignore
    if not ok then
        logger.warn("epubconverter: parser crashed on", path, book)
        return nil, "ошибка разбора: " .. tostring(book)
    end
    if not book then return nil, err end

    local dir, name = split_path(path)
    local stem = name:gsub("%.[^.]+$", ""):gsub("%.fb2$", ""):gsub("%.txt$", "")
    local out = free_path(dir, stem, ".epub")
    local tmp = out .. ".part"

    local writer, werr = epub_writer(tmp)
    if not writer then return nil, werr end
    local wok, werr2 = pcall(Conv.write_epub, book, writer)
    if not wok then
        pcall(writer.close)
        os.remove(tmp)
        logger.warn("epubconverter: writing failed", werr2)
        return nil, tostring(werr2)
    end
    local renamed, rerr = os.rename(tmp, out)
    if not renamed then
        os.remove(tmp)
        return nil, "не удалось сохранить: " .. tostring(rerr)
    end

    if settings().backup_original then
        local backup_dir = dir .. "/Backup"
        if not exists(backup_dir) then lfs.mkdir(backup_dir) end
        local bstem, bext = name:match("^(.-)(%.[^.]*)$")
        local dest = free_path(backup_dir, bstem or name, bext or "")
        local moved = os.rename(path, dest)
        if not moved then logger.warn("epubconverter: could not move original to", dest) end
    end
    return out
end

function EPUBConverter:refreshFileManager()
    local fm = FileManager.instance
    if fm and fm.file_chooser then fm.file_chooser:refreshPath() end
end

function EPUBConverter:convertFiles(files)
    local done, failed = {}, {}
    local idx = 0
    local progress

    local function finish()
        if progress then UIManager:close(progress) end
        self:refreshFileManager()
        if #failed == 0 and #done == 1 then
            local out = done[1]
            local _, out_name = split_path(out)
            if settings().open_after then
                local ReaderUI = require("apps/reader/readerui")
                ReaderUI:showReader(out)
            else
                UIManager:show(ConfirmBox:new{
                    text = "Готово: " .. out_name .. "\n\nОткрыть книгу?",
                    ok_text = "Открыть",
                    cancel_text = "Закрыть",
                    ok_callback = function()
                        local ReaderUI = require("apps/reader/readerui")
                        ReaderUI:showReader(out)
                    end,
                })
            end
            return
        end
        local lines = {}
        if #done > 0 then lines[#lines + 1] = "Сконвертировано: " .. #done end
        for _, f in ipairs(failed) do
            local _, n = split_path(f.path)
            lines[#lines + 1] = "✗ " .. n .. ": " .. f.err
        end
        UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
    end

    local function step()
        idx = idx + 1
        if idx > #files then return finish() end
        local path = files[idx]
        local _, name = split_path(path)
        if progress then UIManager:close(progress) end
        progress = InfoMessage:new{
            text = (#files > 1 and string.format("Конвертирую %d из %d…\n", idx, #files) or "Конвертирую…\n") .. name,
            dismissable = false,
        }
        UIManager:show(progress)
        UIManager:forceRePaint()
        local out, err = self:convertOne(path)
        if out then done[#done + 1] = out else failed[#failed + 1] = { path = path, err = err or "?" } end
        UIManager:nextTick(step)
    end
    UIManager:nextTick(step)
end

---------------------------------------------------------------- UI

-- The long-press dialog lives on different objects (file chooser, History,
-- Collections...), so close whatever ButtonDialog is on top.
local function close_file_dialog()
    local top = UIManager:getTopmostVisibleWidget()
    if top and getmetatable(top) == ButtonDialog then UIManager:close(top) end
end

local function selected_supported()
    local fm = FileManager.instance
    local list = {}
    if fm and fm.selected_files then
        for f in pairs(fm.selected_files) do
            if is_supported(f) then list[#list + 1] = f end
        end
        table.sort(list)
    end
    return list
end

function EPUBConverter:init()
    -- Registered on the FileManager class so it also shows up in History,
    -- Collections and File search dialogs (they use the same row list).
    FileManager.addFileDialogButtons(FileManager, "epubconverter", function(file, is_file)
        if not is_file then return nil end
        local selected = selected_supported()
        if #selected > 0 then
            return {{
                text = string.format("Выбранные в EPUB (%d)", #selected),
                callback = function()
                    close_file_dialog()
                    -- leave selection mode: converted originals may move to Backup
                    local fm = FileManager.instance
                    if fm and fm.selected_files then fm:onToggleSelectMode(false) end
                    self:convertFiles(selected)
                end,
            }}
        end
        if not is_supported(file) then return nil end
        return {{
            text = "В EPUB",
            callback = function()
                close_file_dialog()
                self:convertFiles({ file })
            end,
        }}
    end)
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function EPUBConverter:addToMainMenu(menu_items)
    menu_items.epubconverter = {
        text = "Конвертер в EPUB",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "Убирать исходный файл в папку Backup",
                checked_func = function() return settings().backup_original end,
                callback = function()
                    local s = settings()
                    s.backup_original = not s.backup_original
                    save_settings(s)
                end,
            },
            {
                text = "Сразу открывать книгу после конвертации",
                checked_func = function() return settings().open_after end,
                callback = function()
                    local s = settings()
                    s.open_after = not s.open_after
                    save_settings(s)
                end,
            },
            {
                text = "Как пользоваться",
                keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = "Долгое нажатие на файл в библиотеке → «В EPUB».\n\n"
                            .. "Форматы: TXT, FB2, FB2.ZIP, RTF, DOC, DOCX, ODT, HTML. "
                            .. "Кодировка (UTF-8, CP1251, KOI8, UTF-16) определяется сама.\n\n"
                            .. "Несколько файлов: включите режим выбора (значок «+» сверху → «Выбрать файлы»), "
                            .. "отметьте книги и долгим нажатием на любую из них выберите «Выбранные в EPUB».",
                    })
                end,
            },
        },
    }
end

return EPUBConverter
