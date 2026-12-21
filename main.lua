local WidgetContainer = require("ui/widget/container/widgetcontainer")
local FileManager = require("apps/filemanager/filemanager")
local UIManager = require("ui/uimanager")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local Archiver = require("ffi/archiver")
local util = require("util")
local _ = require("gettext")
local lfs = require("libs/libkoreader-lfs")

local EPUBConverter = WidgetContainer:extend{
    name = "epubconverter",
}

-- UTF-8 Validation
local function is_utf8(str)
    local i = 1
    local len = #str
    while i <= len do
        local c = string.byte(str, i)
        if c >= 128 then
            if c >= 194 and c <= 223 then
                if i + 1 > len then return false end
                local c2 = string.byte(str, i+1)
                if c2 < 128 or c2 > 191 then return false end
                i = i + 2
            elseif c >= 224 and c <= 239 then
                if i + 2 > len then return false end
                local c2 = string.byte(str, i+1)
                local c3 = string.byte(str, i+2)
                if c2 < 128 or c2 > 191 or c3 < 128 or c3 > 191 then return false end
                i = i + 3
            elseif c >= 240 and c <= 244 then
                if i + 3 > len then return false end
                local c2 = string.byte(str, i+1)
                local c3 = string.byte(str, i+2)
                local c4 = string.byte(str, i+3)
                if c2 < 128 or c2 > 191 or c3 < 128 or c3 > 191 or c4 < 128 or c4 > 191 then return false end
                i = i + 4
            else
                return false
            end
        else
            i = i + 1
        end
    end
    return true
end

-- CP1251 to UTF-8 Static Map and Fast Converter
local cp1251_map = {}
for c = 128, 255 do
    local char_code = string.char(c)
    if c >= 192 and c <= 239 then
        cp1251_map[char_code] = string.char(208, c - 112)
    elseif c >= 240 and c <= 255 then
        cp1251_map[char_code] = string.char(209, c - 160)
    elseif c == 168 then
        cp1251_map[char_code] = string.char(208, 129)
    elseif c == 184 then
        cp1251_map[char_code] = string.char(209, 145)
    elseif c == 150 then
        cp1251_map[char_code] = "–"
    elseif c == 171 then
        cp1251_map[char_code] = "«"
    elseif c == 187 then
        cp1251_map[char_code] = "»"
    elseif c == 160 then
        cp1251_map[char_code] = " "
    else
        cp1251_map[char_code] = "?"
    end
end

local function cp1251_to_utf8(str)
    return (str:gsub("([\128-\255])", cp1251_map))
end

-- Ensure text is UTF-8 encoded (with 8KB fast sampling check)
local function ensure_utf8(content)
    local sample = content:sub(1, 8192)
    if is_utf8(sample) then
        return content
    else
        return cp1251_to_utf8(content)
    end
end

-- 1. TXT Parser
local function convertTxt(content)
    content = ensure_utf8(content)
    content = content:gsub("\r\n", "\n"):gsub("\r", "\n")
    
    local paragraphs = {}
    -- Detect double newlines as paragraph breaks
    if content:find("\n%s*\n") then
        local placeholder = "\1"
        local normalized = content:gsub("\n%s*\n", placeholder)
        for block in normalized:gmatch("[^\1]+") do
            local clean_block = block:gsub("\n", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
            if clean_block ~= "" then
                local escaped = clean_block:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
                table.insert(paragraphs, "<p>" .. escaped .. "</p>")
            end
        end
    else
        -- Fallback: split by single newlines
        for line in content:gmatch("([^\n]+)") do
            local clean_line = line:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
            if clean_line ~= "" then
                local escaped = clean_line:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
                table.insert(paragraphs, "<p>" .. escaped .. "</p>")
            end
        end
    end
    
    if #paragraphs == 0 then
        local escaped = content:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
        paragraphs = { "<p>" .. escaped .. "</p>" }
    end
    return table.concat(paragraphs, "\n")
end

-- 2. HTML Parser
local function convertHtml(content)
    content = ensure_utf8(content)
    local body = content:match("<%s*body[^>]*>(.*)<%s*/%s*body%s*>")
    if not body then
        body = content:match("<%s*BODY[^>]*>(.*)<%s*/%s*BODY%s*>")
    end
    if body then
        return body
    else
        local clean = content:gsub("<%!%s*[Dd][Oo][Cc][Tt][Yy][Pp][Ee][^>]*>", "")
                             :gsub("<%s*[Hh][Tt][Mm][Ll][^>]*>", "")
                             :gsub("<%s*/%s*[Hh][Tt][Mm][Ll]%s*>", "")
                             :gsub("<%s*[Hh][Ee][Aa][Dd][^>]*>.-<%s*/%s*[Hh][Ee][Aa][Dd]%s*>", "")
        return clean
    end
end

-- 3. FB2 Parser
local function convertFb2(content)
    content = ensure_utf8(content)
    local body = content:match("<body[^>]*>(.*)</body>") or content:match("<BODY[^>]*>(.*)</BODY>")
    if not body then
        body = content
    end
    
    local html = body
    html = html:gsub("<section[^>]*>", "<div>")
    html = html:gsub("</section>", "</div>")
    html = html:gsub("<title[^>]*>(.-)</title>", "<h2>%1</h2>")
    html = html:gsub("<subtitle[^>]*>(.-)</subtitle>", "<h3>%1</h3>")
    html = html:gsub("<emphasis[^>]*>(.-)</emphasis>", "<em>%1</em>")
    html = html:gsub("<strong[^>]*>(.-)</strong>", "<strong>%1</strong>")
    html = html:gsub("<cite[^>]*>(.-)</cite>", "<blockquote>%1</blockquote>")
    html = html:gsub("<empty%-line%s*/>", "<br/>")
    
    -- Clean unknown FB2 tags but preserve paragraphs & headers
    html = html:gsub("<%s*[^>]+/?>", function(tag)
        local tag_name = tag:match("^<%s*/?%s*([%a%d%-]+)")
        if tag_name then
            tag_name = tag_name:lower()
            if tag_name == "p" or tag_name == "div" or tag_name == "h2" or tag_name == "h3" or
               tag_name == "em" or tag_name == "strong" or tag_name == "blockquote" or tag_name == "br" then
                return tag
            end
        end
        return ""
    end)
    return html
end

-- 4. RTF Parser
local function convertRtf(content)
    content = ensure_utf8(content)
    local clean = content
    
    -- Strip tables (fonttbl, colortbl, stylesheet, info)
    clean = clean:gsub("%b{}", function(group)
        if group:find("^{%\\fonttbl") or group:find("^{%\\colortbl") or group:find("^{%\\stylesheet") or group:find("^{%\\info") then
            return ""
        end
        return group
    end)

    -- Paragraphs and lines
    clean = clean:gsub("\\par%s*", "</p>\n<p>")
    clean = clean:gsub("\\line%s*", "<br/>")
    
    -- Bold / Italic toggle
    clean = clean:gsub("\\b0%s*", "</strong>")
    clean = clean:gsub("\\b%s*", "<strong>")
    clean = clean:gsub("\\i0%s*", "</em>")
    clean = clean:gsub("\\i%s*", "<em>")

    -- Clean RTF control words
    clean = clean:gsub("\\[%a%d%-]+%s*", "")
    
    -- Unescape RTF hexadecimal characters (e.g., \'e1)
    clean = clean:gsub("\\'[0-9a-fA-F][0-9a-fA-F]", function(hex)
        local code = tonumber(hex:sub(3), 16)
        -- Convert Cyrillic CP1251 characters to UTF-8
        if code >= 192 and code <= 255 then
            if code <= 239 then
                return string.char(208, code - 112)
            else
                return string.char(209, code - 112 - 48)
            end
        elseif code == 168 then return string.char(208, 129)
        elseif code == 184 then return string.char(209, 145)
        end
        return string.char(code)
    end)

    -- Strip braces
    clean = clean:gsub("[{}]", "")
    
    -- Normalize spaces
    clean = clean:gsub("%s+", " ")
    clean = "<p>" .. clean .. "</p>"
    clean = clean:gsub("<p>%s*</p>", "")
    return clean
end

-- Extract DOCX XML
local function readDocxXml(path)
    local Archiver = require("ffi/archiver")
    local reader = Archiver:new(path)
    local tmp_xml = path .. ".tmp.xml"
    local success = reader:extractFile("word/document.xml", tmp_xml)
    if not success then
        return nil, "Not a valid DOCX or missing word/document.xml"
    end
    local f = io.open(tmp_xml, "rb")
    if not f then
        os.remove(tmp_xml)
        return nil, "Cannot read extracted XML"
    end
    local xml_content = f:read("*a")
    f:close()
    os.remove(tmp_xml)
    return xml_content
end

-- 5. DOCX Parser
local function convertDocx(xml_content)
    xml_content = ensure_utf8(xml_content)
    local paragraphs = {}
    for w_p in xml_content:gmatch("<w:p[^>]*>(.-)</w:p>") do
        local p_text_parts = {}
        for w_r in w_p:gmatch("<w:r[^>]*>(.-)</w:r>") do
            local is_bold = w_r:find("<w:b%s*/>") or w_r:find("<w:b%s*")
            local is_italic = w_r:find("<w:i%s*/>") or w_r:find("<w:i%s*")
            local t = w_r:match("<w:t[^>]*>(.-)</w:t>")
            if t then
                local clean_t = t:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
                if is_bold then clean_t = "<strong>" .. clean_t .. "</strong>" end
                if is_italic then clean_t = "<em>" .. clean_t .. "</em>" end
                table.insert(p_text_parts, clean_t)
            end
        end
        local p_text = table.concat(p_text_parts)
        if p_text ~= "" then
            table.insert(paragraphs, "<p>" .. p_text .. "</p>")
        end
    end
    return table.concat(paragraphs, "\n")
end

-- 6. Binary DOC Fallback Extractor
local function extractBinaryDocText(content)
    local recovered = {}
    for word in content:gmatch("[%a%d%s%p\128-\255]{4,}") do
        local clean = word:gsub("[%z\1-\31]", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        if #clean > 15 then
            local escaped = clean:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
            table.insert(recovered, "<p>" .. escaped .. "</p>")
        end
    end
    if #recovered == 0 then
        return nil, "Binary .doc format is not supported natively. Please save as .docx"
    end
    return table.concat(recovered, "\n")
end

function EPUBConverter:init()
    self.supported_exts = {
        txt = true,
        fb2 = true,
        rtf = true,
        doc = true,
        html = true,
        htm = true,
    }
    -- Register with the correct signature: row_func(file_path, is_file)
    FileManager:addFileDialogButtons("epubconverter_action", function(file_path, is_file)
        return self:genFileDialogButtons(file_path, is_file)
    end)
end

function EPUBConverter:genFileDialogButtons(file_path, is_file)
    if not is_file or not file_path then
        return nil
    end

    local file_name = file_path:match("([^/]+)$")
    if not file_name then return nil end

    local ext = file_name:match("%.([^%.]+)$")
    if ext and self.supported_exts[ext:lower()] then
        return {
            {
                text = _("Convert to EPUB"),
                callback = function()
                    self:confirmConversion(file_path, file_name)
                end,
            }
        }
    end
    return nil
end

function EPUBConverter:confirmConversion(file_path, file_name)
    UIManager:show(ConfirmBox:new{
        text = _("Convert ") .. file_name .. _(" to EPUB?\nOriginal file will be moved to the 'Backup' folder."),
        ok_text = _("Convert"),
        cancel_text = _("Cancel"),
        ok_callback = function()
            self:doConvert(file_path, file_name)
        end,
    })
end

function EPUBConverter:doConvert(file_path, file_name)
    local ok, ProgressbarDialog = pcall(require, "ui/widget/progressbardialog")
    local progressbar_dialog
    if ok and ProgressbarDialog then
        progressbar_dialog = ProgressbarDialog:new{
            title = _("Converting to EPUB"),
            subtitle = file_name,
            progress_max = 100,
            refresh_time_seconds = 0.1
        }
        if progressbar_dialog.progress_bar then  
            progressbar_dialog.progress_bar.fillcolor = require("ffi/blitbuffer").COLOR_BLACK
        end
        progressbar_dialog:show()
    end

    local function progress(val, subtitle)
        if progressbar_dialog then
            if subtitle then
                progressbar_dialog.subtitle = subtitle
            end
            progressbar_dialog:reportProgress(val)
            UIManager:setDirty(progressbar_dialog)
        end
    end

    -- Step 1: Initialize (10%)
    progress(10, _("Reading file..."))

    local input_path = file_path
    local base_name = file_name:match("(.+)%.[^%.]+$") or file_name
    local output_dir = file_path:match("(.*)/[^/]+$") or "."
    local output_path = output_dir .. "/" .. base_name .. ".epub"

    -- Step 2: Read file (25%)
    progress(25, _("Processing text..."))

    local success, err = self:generateEpub(input_path, output_path, base_name, progress)

    -- Close progress dialog
    if progressbar_dialog then
        progressbar_dialog:close()
        UIManager:setDirty("all", "full")
    end

    if success then
        -- Move original to Backup folder
        local backup_dir = output_dir .. "/Backup"
        lfs.mkdir(backup_dir)
        local backup_path = backup_dir .. "/" .. file_name
        
        -- Try renaming
        local rename_ok, rename_err = os.rename(input_path, backup_path)
        if not rename_ok then
            -- Fallback: copy and delete
            local fin = io.open(input_path, "rb")
            local fout = io.open(backup_path, "wb")
            if fin and fout then
                fout:write(fin:read("*a"))
                fin:close()
                fout:close()
                os.remove(input_path)
            end
        end

        UIManager:show(InfoMessage:new{
            text = _("Conversion successful!\nSaved as: ") .. base_name .. ".epub",
            timeout = 3,
        })
    else
        UIManager:show(InfoMessage:new{
            text = _("Conversion failed: ") .. tostring(err),
            timeout = 5,
        })
    end
end

function EPUBConverter:generateEpub(input_path, output_path, title, progress_callback)
    local report = progress_callback or function() end

    local ext = input_path:match("%.([^%.]+)$")
    if not ext then return false, "Cannot determine file extension" end
    ext = ext:lower()

    report(30, _("Reading content..."))
    local f = io.open(input_path, "rb")
    if not f then return false, "Cannot open input file" end
    local content = f:read("*a")
    f:close()

    report(45, _("Converting layout..."))
    local html_content = ""
    local err

    if ext == "txt" then
        html_content = convertTxt(content)
    elseif ext == "html" or ext == "htm" then
        html_content = convertHtml(content)
    elseif ext == "fb2" then
        html_content = convertFb2(content)
    elseif ext == "rtf" then
        html_content = convertRtf(content)
    elseif ext == "doc" then
        -- Check if doc is actually a docx (ZIP archive)
        if content:sub(1, 2) == "PK" then
            local xml, docx_err = readDocxXml(input_path)
            if xml then
                html_content = convertDocx(xml)
            else
                return false, "DOCX extract failed: " .. tostring(docx_err)
            end
        else
            -- Binary .doc fallback
            local recovered, rec_err = extractBinaryDocText(content)
            if recovered then
                html_content = recovered
            else
                return false, rec_err
            end
        end
    else
        return false, "Unsupported format: " .. ext
    end

    if not html_content or html_content == "" then
        return false, "Extracted content is empty"
    end

    report(65, _("Creating EPUB container..."))
    -- Write the EPUB file using Archiver
    local epub = Archiver.Writer:new{}
    
    if not epub:open(output_path, "epub") then
        return false, "Cannot create output epub file"
    end

    local mtime = os.time()

    -- 1. mimetype (Must be uncompressed "store" mode)
    epub:setZipCompression("store")
    epub:addFileFromMemory("mimetype", "application/epub+zip", mtime)
    epub:setZipCompression("deflate")

    -- 2. META-INF/container.xml
    epub:addFileFromMemory("META-INF/container.xml", [[
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>]], mtime)

    -- 3. OEBPS/content.opf
    local opf = string.format([[
<?xml version='1.0' encoding='utf-8'?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>%s</dc:title>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="content" href="content.html" media-type="application/xhtml+xml"/>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="content"/>
  </spine>
</package>]], title)
    epub:addFileFromMemory("OEBPS/content.opf", opf, mtime)

    -- 4. OEBPS/content.html
    local html = string.format([[
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<title>%s</title>
</head>
<body>
<div>%s</div>
</body>
</html>]], title, html_content)
    epub:addFileFromMemory("OEBPS/content.html", html, mtime)

    -- 5. OEBPS/toc.ncx (Minimal Table of Contents)
    local ncx = string.format([[
<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="bookid"/></head>
  <docTitle><text>%s</text></docTitle>
  <navMap>
    <navPoint id="navPoint-1" playOrder="1">
      <navLabel><text>Start</text></navLabel>
      <content src="content.html"/>
    </navPoint>
  </navMap>
</ncx>]], title)
    epub:addFileFromMemory("OEBPS/toc.ncx", ncx, mtime)

    -- Finalize and close the archive
    epub:close()
    
    return true
end

return EPUBConverter
