--[[
EPUB Converter for KOReader.

Long-press a TXT / FB2 / FB2.ZIP / RTF / DOC / DOCX / ODT / HTML file in the
file browser -> "To EPUB" (translated, see epubconv_i18n.lua). In selection mode the button converts every selected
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
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

-- Loaded at plugin load time, while the plugin dir is on package.path.
local Conv = require("epubconv")
local L = require("epubconv_i18n")
local Scan = require("epubconv_scan")
local Update = require("epubconv_update")
local T = L.t

local EPUBConverter = WidgetContainer:extend{
    name = "epubconverter",
}

local is_supported = Scan.is_supported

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
    if s.auto_scan == nil then s.auto_scan = true end
    if s.auto_update == nil then s.auto_update = true end
    -- s.last_update_check: os.time() of the last successful check; s.skip_version: "Skip this version"
    s.declined = s.declined or {}   -- files the user chose not to convert
    s.formats = s.formats or {}     -- format id -> false when switched off
    -- s.scan_dir: folder to search; nil = KOReader's home folder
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
        close = function()
            if r then r:close() r = nil end
        end,
    }
end

local function epub_writer(path)
    local w = Archiver.Writer:new()
    if not w:open(path, "epub") then
        return nil, w.err or T("e_create")
    end
    local mtime = os.time()
    return {
        add = function(_, name, data, store)
            if store then w:setZipCompression("store") end
            local ok = w:addFileFromMemory(name, data, mtime)
            if store then w:setZipCompression("deflate") end
            if not ok then error(T("e_write", tostring(w.err))) end
        end,
        close = function() w:close() end,
    }
end

---------------------------------------------------------------- conversion

-- Returns output path or nil, error
function EPUBConverter:convertOne(path)
    local f = io.open(path, "rb")
    if not f then return nil, T("e_open") end
    local raw = f:read("*a")
    f:close()

    local ok, book, err = pcall(Conv.convert, path, raw, open_zip)
    raw = nil -- luacheck: ignore
    if not ok then
        logger.warn("epubconverter: parser crashed on", path, book)
        return nil, T("e_parse", tostring(book))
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
        return nil, T("e_save", tostring(rerr))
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
    L.set_lang(L.koreader_lang())
    local done, failed = {}, {}
    local idx = 0
    local progress
    local stopped = false

    local function finish()
        if progress then UIManager:close(progress) progress = nil end
        self:refreshFileManager()
        if #failed == 0 and #done == 1 and not stopped then
            local out = done[1]
            local _, out_name = split_path(out)
            if settings().open_after then
                local ReaderUI = require("apps/reader/readerui")
                ReaderUI:showReader(out)
            else
                UIManager:show(ConfirmBox:new{
                    text = T("done_q", out_name),
                    ok_text = T("open"),
                    cancel_text = T("close"),
                    ok_callback = function()
                        local ReaderUI = require("apps/reader/readerui")
                        ReaderUI:showReader(out)
                    end,
                })
            end
            return
        end
        local lines = {}
        if stopped then
            lines[#lines + 1] = T("stopped_n", #done, #files)
        elseif #done > 0 then
            lines[#lines + 1] = T("converted_n", #done)
        end
        for _, f in ipairs(failed) do
            local _, n = split_path(f.path)
            lines[#lines + 1] = "✗ " .. n .. ": " .. f.err
        end
        UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
    end

    local function step()
        idx = idx + 1
        if stopped or idx > #files then return finish() end
        local path = files[idx]
        local _, name = split_path(path)
        if progress then UIManager:close(progress) end
        local batch = #files > 1
        progress = InfoMessage:new{
            text = (batch and T("converting_n", idx, #files) or T("converting")) .. "\n" .. name
                .. (batch and ("\n\n" .. T("progress_stop")) or ""),
            dismissable = batch,
        }
        if batch then
            -- a tap stops after the current book (its dismiss_callback also fires on our own close)
            local function stop(w)
                stopped = true
                UIManager:close(w)
                if progress == w then progress = nil end
                return true
            end
            progress.onTapClose = stop
            progress.onAnyKeyPressed = stop
        end
        UIManager:show(progress)
        UIManager:forceRePaint()
        local out, err = self:convertOne(path)
        if out then done[#done + 1] = out else failed[#failed + 1] = { path = path, err = err or "?" } end
        UIManager:nextTick(step)
    end
    UIManager:nextTick(step)
end


---------------------------------------------------------------- updates from GitHub

local installed_version      -- read from our own _meta.lua at init
local update_ready           -- version installed this session, waiting for a restart
local update_checked_this_session = false

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local UA = "KOReader-epubconverter"

-- GET url -> body | nil, err
local function http_get(url)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local chunks = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local code, _, status = socket.skip(1, http.request{
        url = url,
        method = "GET",
        headers = { ["User-Agent"] = UA, ["Accept"] = "application/vnd.github+json" },
        sink = socketutil.table_sink(chunks),
        redirect = true,
    })
    socketutil:reset_timeout()
    if code == 200 then return table.concat(chunks) end
    -- GitHub explains rate limits and the like in the JSON body
    local body = table.concat(chunks)
    local msg = body:match('"message"%s*:%s*"([^"]+)"')
    return nil, msg or tostring(status or code)
end

-- download url into path -> true | nil, err
local function http_download(url, path)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local f, err = io.open(path, "wb")
    if not f then return nil, err end
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local code, _, status = socket.skip(1, http.request{
        url = url,
        method = "GET",
        headers = { ["User-Agent"] = UA },
        sink = socketutil.file_sink(f),
        redirect = true,
    })
    socketutil:reset_timeout()
    pcall(f.close, f)     -- the sink closes it on success; harmless twice
    if code ~= 200 then
        os.remove(path)
        return nil, tostring(status or code)
    end
    return true
end

local real_fs = {
    write = function(path, data)
        local f, err = io.open(path, "wb")
        if not f then return nil, err end
        local ok, werr = f:write(data)
        local cok, cerr = f:close()
        if not ok then return nil, werr end
        if not cok then return nil, cerr end
        return true
    end,
    rename = os.rename,
    remove = os.remove,
    mkdir = function(path) return lfs.mkdir(path) end,
    is_dir = function(path) return lfs.attributes(path, "mode") == "directory" end,
}

-- manual: from the menu (says what happened, may ask to turn Wi-Fi on);
-- otherwise the daily check (silent unless there is a new version)
function EPUBConverter:checkForUpdates(manual)
    L.set_lang(L.koreader_lang())
    if update_ready then
        if manual then UIManager:show(InfoMessage:new{ text = T("upd_pending", update_ready) }) end
        return
    end
    local msg
    if manual then
        msg = InfoMessage:new{ text = T("upd_checking"), dismissable = false }
        UIManager:show(msg)
        UIManager:forceRePaint()
    end
    UIManager:nextTick(function()
        local json = require("json")
        local ok, info, err = pcall(Update.check, http_get, json.decode, installed_version)
        if msg then UIManager:close(msg) end
        if not ok then info, err = nil, info end
        if not info then
            logger.warn("epubconverter: update check failed", err)
            if manual then UIManager:show(InfoMessage:new{ text = T("upd_check_failed", tostring(err)) }) end
            return
        end
        local s = settings()
        s.last_update_check = os.time()
        save_settings(s)
        update_checked_this_session = true
        if not info.newer then
            if manual then UIManager:show(InfoMessage:new{ text = T("upd_latest", installed_version or "?") }) end
            return
        end
        if not manual and s.skip_version == info.version then return end
        self:offerUpdate(info, manual)
    end)
end

function EPUBConverter:offerUpdate(info, manual)
    local text = T("upd_available", info.version, installed_version or "?")
    if info.notes ~= "" then text = text .. "\n\n" .. info.notes end
    local box = ConfirmBox:new{
        text = text,
        ok_text = T("upd_install"),
        cancel_text = T("upd_later"),
        ok_callback = function() self:installUpdate(info) end,
        other_buttons_first = true,
        other_buttons = not manual and {{
            {
                text = T("upd_skip"),
                callback = function()
                    local s = settings()
                    s.skip_version = info.version
                    save_settings(s)
                end,
            },
        }} or nil,
    }
    UIManager:show(box)
end

function EPUBConverter:installUpdate(info)
    if not info.url then
        UIManager:show(InfoMessage:new{ text = T("upd_failed", "no " .. Update.ASSET .. " in the release") })
        return
    end
    local msg = InfoMessage:new{ text = T("upd_downloading", info.version), dismissable = false }
    UIManager:show(msg)
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local zip_path = self.path .. ".update.zip"    -- next to the plugin folder
        local function fail(err)
            os.remove(zip_path)
            UIManager:close(msg)
            logger.warn("epubconverter: update failed", err)
            UIManager:show(InfoMessage:new{ text = T("upd_failed", tostring(err)) })
        end
        local ok, err = http_download(info.url, zip_path)
        if not ok then return fail(err) end
        local size = lfs.attributes(zip_path, "size")
        if info.size and size ~= info.size then
            return fail(string.format("download incomplete (%s of %d bytes)", tostring(size), info.size))
        end
        local zip = open_zip(zip_path)
        if not zip then return fail(T("e_zip_open")) end
        local pok, version, ierr = pcall(Update.install, zip, self.path, real_fs, installed_version)
        pcall(zip.close, zip)
        if not pok then version, ierr = nil, version end
        if not version then return fail(ierr) end
        os.remove(zip_path)
        UIManager:close(msg)
        update_ready = version
        UIManager:show(ConfirmBox:new{
            text = T("upd_done", version),
            ok_text = T("upd_restart"),
            cancel_text = T("upd_later"),
            ok_callback = function() UIManager:askForRestart() end,
        })
    end)
end

-- Once a day, only if Wi-Fi is already on; never turns it on.
function EPUBConverter:updateOnStartup()
    local s = settings()
    if update_checked_this_session or not s.auto_update or not installed_version then return end
    if not Update.due(s.last_update_check, os.time()) then return end
    update_checked_this_session = true
    local tries = 0
    local function attempt()
        tries = tries + 1
        local fm = FileManager.instance
        if not fm or fm.tearing_down then
            update_checked_this_session = false     -- try with the next file browser
            return
        end
        -- wait while something else is on screen (the list of found books, a book, a menu)
        local ReaderUI = package.loaded["apps/reader/readerui"]
        local busy = (ReaderUI and ReaderUI.instance) or UIManager:getTopmostVisibleWidget() ~= fm
        if busy then
            if tries < 20 then UIManager:scheduleIn(30, attempt) else update_checked_this_session = false end
            return
        end
        local okn, NetworkMgr = pcall(require, "ui/network/manager")
        if not okn or not NetworkMgr:isConnected() or not NetworkMgr:isOnline() then return end
        self:checkForUpdates(false)
    end
    UIManager:scheduleIn(15, attempt)
end


---------------------------------------------------------------- finding books in the home folder

local CHECK = "✓"
local scanned_this_session = false

local function home_dir()
    local h = G_reader_settings:readSetting("home_dir")
    if not h then
        local ok, fmu = pcall(require, "apps/filemanager/filemanagerutil")
        h = ok and fmu.getDefaultDir and fmu.getDefaultDir()
    end
    if not h or h == "" or h == "." then return nil end
    return h
end

-- Remember declined files; forget ones that no longer exist.
local function remember_declined(paths)
    local s = settings()
    for p in pairs(s.declined) do
        if not exists(p) then s.declined[p] = nil end
    end
    for _, p in ipairs(paths) do s.declined[p] = true end
    save_settings(s)
end

-- Folder to search: the chosen one if it still exists, else the home folder.
local function scan_root()
    local dir = settings().scan_dir
    if dir and lfs.attributes(dir, "mode") == "directory" then return dir end
    return home_dir()
end

local function enabled_formats()
    local s, set = settings(), {}
    for _, f in ipairs(Scan.FORMATS) do
        if s.formats[f.id] ~= false then set[f.id] = true end
    end
    return set
end

function EPUBConverter:findBooks(include_declined)
    local root = scan_root()
    if not root then return {}, nil end
    local s = settings()
    local files = Scan.find(root, lfs, { skip = not include_declined and s.declined or nil, formats = enabled_formats() })
    return files, root
end

-- Once per KOReader session, a moment after the file browser appears.
local scan_pending = false
function EPUBConverter:scanOnStartup()
    if scanned_this_session or scan_pending or not settings().auto_scan then return end
    if not self.ui or self.ui.document then return end   -- reader, not the file browser
    scan_pending = true
    UIManager:scheduleIn(2, function()
        scan_pending = false
        -- the user may have opened a book meanwhile: try again next time the browser shows
        local fm = FileManager.instance
        if not fm or fm ~= self.ui or fm.tearing_down then return end
        local ReaderUI = package.loaded["apps/reader/readerui"]
        if ReaderUI and ReaderUI.instance then return end
        scanned_this_session = true
        local ok, files, home = pcall(self.findBooks, self, false)
        if not ok then
            logger.warn("epubconverter: scan failed", files)
            return
        end
        if #files > 0 then self:showFoundBooks(files, home) end
    end)
end

-- Search with a "Looking for books…" message, then call found(files, root).
function EPUBConverter:searchThen(found)
    L.set_lang(L.koreader_lang())
    local msg = InfoMessage:new{ text = T("scan_searching"), dismissable = false }
    UIManager:show(msg)
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local ok, files, root = pcall(self.findBooks, self, true)
        UIManager:close(msg)
        if not ok then
            logger.warn("epubconverter: scan failed", files)
            files = {}
        end
        if #files == 0 then
            UIManager:show(InfoMessage:new{ text = T("scan_nothing", root or "?") })
        else
            found(files, root)
        end
    end)
end

function EPUBConverter:scanNow()
    self:searchThen(function(files, root) self:showFoundBooks(files, root) end)
end

-- Everything found, declined books included, after one confirmation.
function EPUBConverter:convertAll()
    self:searchThen(function(files, root)
        local dialog
        dialog = ButtonDialog:new{
            title = T("all_found", #files),
            buttons = {
                {
                    { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
                    { text = T("show_list"), callback = function()
                        UIManager:close(dialog)
                        self:showFoundBooks(files, root)
                    end },
                },
                {
                    { text = T("convert_all_btn", #files), callback = function()
                        UIManager:close(dialog)
                        self:convertFiles(files)
                    end },
                },
            },
        }
        UIManager:show(dialog)
    end)
end

-- Full-screen list, everything ticked. Tap a book to (un)tick it.
-- "Don't convert" (or the X) changes nothing on disk.
function EPUBConverter:showFoundBooks(files, home)
    L.set_lang(L.koreader_lang())
    local selected = {}
    for _, f in ipairs(files) do selected[f] = true end
    local menu

    local function count()
        local n = 0
        for _ in pairs(selected) do n = n + 1 end
        return n
    end
    local function shown_name(p)
        if home and p:sub(1, #home + 1) == home .. "/" then return p:sub(#home + 2) end
        return p
    end
    local function items()
        local t = {
            { text = T("scan_convert", count()), bold = true, action = "convert" },
            { text = T("scan_skip"), action = "skip" },
        }
        for _, f in ipairs(files) do
            t[#t + 1] = { text = shown_name(f), path = f, mandatory = selected[f] and CHECK or "  ", dim = not selected[f] }
        end
        return t
    end
    local function refresh()
        -- -1 keeps the current page
        menu:switchItemTable(T("scan_title", #files), items(), -1, nil, T("scan_selected", count(), #files))
    end
    local function finish(convert)
        UIManager:close(menu)
        local chosen, declined = {}, {}
        for _, f in ipairs(files) do
            if convert and selected[f] then chosen[#chosen + 1] = f else declined[#declined + 1] = f end
        end
        remember_declined(declined)
        if #chosen > 0 then self:convertFiles(chosen) end
    end
    local function select_all(on)
        for _, f in ipairs(files) do selected[f] = on or nil end
        refresh()
    end

    menu = Menu:new{
        title = T("scan_title", #files),
        subtitle = T("scan_selected", count(), #files),
        item_table = items(),
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        title_bar_left_icon = "appbar.menu",
        onLeftButtonTap = function()
            local dialog
            dialog = ButtonDialog:new{
                buttons = {
                    {
                        { text = T("scan_all"), callback = function() UIManager:close(dialog) select_all(true) end },
                        { text = T("scan_none"), callback = function() UIManager:close(dialog) select_all(false) end },
                    },
                    {
                        { text = T("scan_skip"), callback = function() UIManager:close(dialog) finish(false) end },
                        { text = T("scan_convert", count()), callback = function() UIManager:close(dialog) finish(true) end },
                    },
                },
            }
            UIManager:show(dialog)
        end,
        onMenuChoice = function(_, item)
            if item.action == "convert" then finish(true)
            elseif item.action == "skip" then finish(false)
            elseif item.path then
                selected[item.path] = (not selected[item.path]) or nil
                refresh()
            end
            return true
        end,
    }
    UIManager:show(menu)
end

---------------------------------------------------------------- cleaning Backup folders

local OLD_DAYS = 30

local function friendly_size(bytes)
    if util.getFriendlySize then return util.getFriendlySize(bytes) end
    if bytes >= 1024 * 1024 then return string.format("%.1f MB", bytes / 1024 / 1024) end
    return string.format("%d KB", math.ceil(bytes / 1024))
end

-- Folders to look in: the home folder, and the search folder if it is elsewhere.
local function backup_roots()
    local roots = {}
    local home = home_dir()
    if home then roots[#roots + 1] = home end
    local dir = scan_root()
    if dir and (not home or (dir .. "/"):sub(1, #home + 1) ~= home .. "/") then roots[#roots + 1] = dir end
    return roots
end

function EPUBConverter:cleanBackups()
    L.set_lang(L.koreader_lang())
    local msg = InfoMessage:new{ text = T("bk_searching"), dismissable = false }
    UIManager:show(msg)
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local ok, files, total = pcall(Scan.find_backups, backup_roots(), lfs)
        UIManager:close(msg)
        if not ok then
            logger.warn("epubconverter: backup scan failed", files)
            files, total = {}, 0
        end
        if #files == 0 then
            UIManager:show(InfoMessage:new{ text = T("bk_none") })
            return
        end
        local cutoff = os.time() - OLD_DAYS * 24 * 3600
        local old, old_size = {}, 0
        for _, f in ipairs(files) do
            if f.time > 0 and f.time < cutoff then
                old[#old + 1] = f
                old_size = old_size + f.size
            end
        end
        local title = T("bk_found", #files, friendly_size(total))
        if #old > 0 and #old < #files then title = title .. "\n\n" .. T("bk_old", #old, friendly_size(old_size)) end
        local dialog
        local function delete(list)
            UIManager:close(dialog)
            self:deleteBackups(list)
        end
        local row = {}
        if #old > 0 and #old < #files then
            row[#row + 1] = { text = T("bk_del_old", #old), callback = function() delete(old) end }
        end
        row[#row + 1] = { text = T("bk_del_all", #files), callback = function() delete(files) end }
        dialog = ButtonDialog:new{
            title = title,
            buttons = {
                { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
                row,
            },
        }
        UIManager:show(dialog)
    end)
end

function EPUBConverter:deleteBackups(list)
    local deleted, freed, dirs, failed = 0, 0, {}, 0
    for _, f in ipairs(list) do
        if os.remove(f.path) then
            deleted = deleted + 1
            freed = freed + f.size
            dirs[f.path:match("^(.*)/[^/]+$")] = true
        else
            failed = failed + 1
        end
    end
    -- a Backup folder left empty goes too (rmdir refuses a folder with anything in it)
    for dir in pairs(dirs) do
        local empty = true
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then empty = false break end
        end
        if empty then lfs.rmdir(dir) end
    end
    self:refreshFileManager()
    local text = T("bk_deleted", deleted, friendly_size(freed))
    if failed > 0 then text = text .. "\n" .. T("bk_failed", failed) end
    UIManager:show(InfoMessage:new{ text = text })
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
    L.set_lang(L.koreader_lang())
    -- Registered on the FileManager class so it also shows up in History,
    -- Collections and File search dialogs (they use the same row list).
    FileManager.addFileDialogButtons(FileManager, "epubconverter", function(file, is_file)
        if not is_file then return nil end
        local selected = selected_supported()
        if #selected > 0 then
            return {{
                text = T("btn_many", #selected),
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
            text = T("btn_one"),
            callback = function()
                close_file_dialog()
                self:convertFiles({ file })
            end,
        }}
    end)
    if not installed_version and self.path then
        installed_version = Update.meta_version(read_file(self.path .. "/_meta.lua"))
    end
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    self:scanOnStartup()
    self:updateOnStartup()
end

local function toggle(key)
    return {
        checked_func = function() return settings()[key] end,
        callback = function()
            local s = settings()
            s[key] = not s[key]
            save_settings(s)
        end,
    }
end

local function with(t, extra)
    for k, v in pairs(extra) do t[k] = v end
    return t
end

function EPUBConverter:addToMainMenu(menu_items)
    local format_items = {}
    for _, f in ipairs(Scan.FORMATS) do
        format_items[#format_items + 1] = {
            text = f.label,
            keep_menu_open = true,
            checked_func = function() return settings().formats[f.id] ~= false end,
            callback = function()
                local s = settings()
                if s.formats[f.id] == false then s.formats[f.id] = nil else s.formats[f.id] = false end
                save_settings(s)
            end,
        }
    end

    menu_items.epubconverter = {
        text = T("name"),
        sorting_hint = "tools",
        sub_item_table = {
            -- actions
            { text = T("convert_all"), callback = function() self:convertAll() end },
            { text = T("scan_now"), callback = function() self:scanNow() end, separator = true },
            -- what to look for
            with(toggle("auto_scan"), { text = T("opt_autoscan") }),
            {
                text = T("folder"),
                sub_item_table = {
                    {
                        text = T("folder_home"),
                        radio = true,
                        checked_func = function() return settings().scan_dir == nil end,
                        callback = function()
                            local s = settings()
                            s.scan_dir = nil
                            save_settings(s)
                        end,
                    },
                    {
                        text_func = function()
                            local d = settings().scan_dir
                            return d and T("folder_custom", d) or T("folder_choose")
                        end,
                        radio = true,
                        checked_func = function() return settings().scan_dir ~= nil end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            local PathChooser = require("ui/widget/pathchooser")
                            UIManager:show(PathChooser:new{
                                select_directory = true,
                                select_file = false,
                                show_files = false,
                                path = scan_root() or "/",
                                onConfirm = function(dir)
                                    local s = settings()
                                    s.scan_dir = dir
                                    save_settings(s)
                                    if touchmenu_instance then touchmenu_instance:updateItems() end
                                end,
                            })
                        end,
                    },
                },
            },
            { text = T("formats"), help_text = T("formats_help"), sub_item_table = format_items },
            {
                text_func = function()
                    local n = 0
                    for _ in pairs(settings().declined) do n = n + 1 end
                    return T("forget", n)
                end,
                enabled_func = function() return next(settings().declined) ~= nil end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local s = settings()
                    s.declined = {}
                    save_settings(s)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
                separator = true,
            },
            -- what happens to files
            with(toggle("backup_original"), { text = T("opt_backup") }),
            { text = T("bk_clean"), callback = function() self:cleanBackups() end },
            with(toggle("open_after"), { text = T("opt_open"), separator = true }),
            {
                text = T("upd_menu"),
                sub_item_table = {
                    { text = T("upd_check"), callback = function()
                        local NetworkMgr = require("ui/network/manager")
                        NetworkMgr:runWhenOnline(function() self:checkForUpdates(true) end)
                    end },
                    with(toggle("auto_update"), { text = T("upd_auto"), help_text = T("upd_auto_help") }),
                    {
                        text_func = function() return T("upd_version", installed_version or "?") end,
                        enabled_func = function() return false end,
                    },
                },
            },
            {
                text = T("help"),
                keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{
                        -- "Select files" is KOReader's own button, so take its own translation
                        text = T("help_text", T("btn_one"), _("Select files"), T("btn_many_plain")),
                    })
                end,
            },
        },
    }
end

return EPUBConverter
