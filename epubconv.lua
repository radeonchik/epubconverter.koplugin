-- Book format parsers and EPUB writer.
-- Every parser returns a "book":
--   { title=, authors={}, lang=, annotation=html|nil,
--     chapters={ {title=|nil, level=1|2, html=} }, images={ {id=, href=, mime=, data=} },
--     cover=href|nil, notes=html|nil }
-- The archive I/O is injected (KOReader's ffi/archiver, or a stub in tests).
local bit = require("bit")
local T = require("epubconv_text")
local L = require("epubconv_i18n")

local esc, strip_tags = T.esc, T.strip_tags
local M = {}

local CHAPTER_SOFT_LIMIT = 120 * 1024 -- split long chapter files at paragraph boundaries

---------------------------------------------------------------- helpers

local function u16(s, p) local a, b = s:byte(p, p + 1) return a + b * 256 end
local function u32(s, p)
    local a, b, c, d = s:byte(p, p + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

local B64 = {}
do
    local abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, 64 do B64[abc:byte(i)] = i - 1 end
end
function M.base64_decode(s)
    s = s:gsub("[^%w%+/]", "")
    local out, n = {}, 0
    for i = 1, #s - 3, 4 do
        local a, b, c, d = B64[s:byte(i)], B64[s:byte(i + 1)], B64[s:byte(i + 2)], B64[s:byte(i + 3)]
        local v = bit.bor(bit.lshift(a, 18), bit.lshift(b, 12), bit.lshift(c, 6), d)
        n = n + 1
        out[n] = string.char(bit.rshift(v, 16), bit.band(bit.rshift(v, 8), 255), bit.band(v, 255))
    end
    local rem = #s % 4
    if rem >= 2 then
        local i = #s - rem + 1
        local a, b = B64[s:byte(i)], B64[s:byte(i + 1)]
        local c = rem == 3 and B64[s:byte(i + 2)] or 0
        local v = bit.bor(bit.lshift(a, 18), bit.lshift(b, 12), bit.lshift(c, 6))
        n = n + 1
        out[n] = rem == 3 and string.char(bit.rshift(v, 16), bit.band(bit.rshift(v, 8), 255))
                            or string.char(bit.rshift(v, 16))
    end
    return table.concat(out)
end

-- Iterate XML/HTML tokens: yields ("text", s) or ("tag", name, attrs_string, closing, selfclosing)
local function tokens(s)
    return coroutine.wrap(function()
        local pos, len = 1, #s
        while pos <= len do
            local lt = s:find("<", pos, true)
            if not lt then
                coroutine.yield("text", s:sub(pos))
                return
            end
            if lt > pos then coroutine.yield("text", s:sub(pos, lt - 1)) end
            if s:sub(lt, lt + 3) == "<!--" then
                local e = s:find("-->", lt + 4, true)
                pos = e and e + 3 or len + 1
            elseif s:sub(lt, lt + 8) == "<![CDATA[" then
                local e = s:find("]]>", lt + 9, true)
                coroutine.yield("text", esc(s:sub(lt + 9, (e or len + 1) - 1)))
                pos = e and e + 3 or len + 1
            elseif s:sub(lt + 1, lt + 1):find("[%?!]") then
                local e = s:find(">", lt, true)
                pos = e and e + 1 or len + 1
            else
                local e = s:find(">", lt, true)
                if not e then
                    coroutine.yield("text", esc(s:sub(lt)))
                    return
                end
                local inner = s:sub(lt + 1, e - 1)
                local closing = inner:sub(1, 1) == "/"
                local name, attrs = inner:match("^/?%s*([%w:_%-]+)(.*)$")
                if name then
                    local selfclosing = attrs:find("/%s*$") ~= nil
                    name = name:lower():gsub("^.*:", "")
                    coroutine.yield("tag", name, attrs, closing, selfclosing)
                end
                pos = e + 1
            end
        end
    end)
end
M.tokens = tokens

-- Iterate <tag ...>body</tag> and <tag .../> (exact tag name), yielding " attrs", body.
function M.elements(xml, tag)
    local pos = 1
    local open = "<" .. tag:gsub("%-", "%%-") .. "([%s/>])"
    local close = "</" .. tag .. ">"
    return function()
        while true do
            local s, e, ch = xml:find(open, pos)
            if not s then return nil end
            local gt = ch == ">" and e or xml:find(">", e, true)
            if not gt then return nil end
            local attrs = " " .. xml:sub(e, gt - 1):gsub("^[%s]", "")
            if attrs:find("/%s*$") then
                pos = gt + 1
                return attrs:gsub("/%s*$", ""), ""
            end
            local c = xml:find(close, gt + 1, true)
            if not c then return nil end
            pos = c + #close
            return attrs, xml:sub(gt + 1, c - 1)
        end
    end
end

local function attr(attrs, name)
    -- matches name="v", ns:name="v", name='v'
    return attrs:match("[%s:]" .. name .. "%s*=%s*\"([^\"]*)\"") or attrs:match("[%s:]" .. name .. "%s*=%s*'([^']*)'")
end
M.attr = attr

local function safe_id(id)
    return (id:gsub("[^%w%-_%.]", "_"))
end

-- Book title/author guess from a file name like "Title - Author.txt"
function M.meta_from_filename(base)
    base = base:gsub("_", " "):gsub("%s+", " "):gsub("^[%s%-]+", ""):gsub("[%s%-]+$", "")
    local title, author = base:match("^(.-)%s+%-%s+(.-)$")
    if title and title ~= "" then
        author = author and author:gsub("[%s%-%.]+$", "") or ""
        return title, author ~= "" and author or nil
    end
    return base, nil
end

---------------------------------------------------------------- plain text -> book

local function blocks_to_chapters(blocks)
    local chapters, cur, size = {}, nil, 0
    local function new_chapter(title)
        cur = { title = title, level = 1, parts = {} }
        chapters[#chapters + 1] = cur
        size = 0
    end
    for _, b in ipairs(blocks) do
        if b.kind == "h" then
            new_chapter(b.text)
            cur.parts[#cur.parts + 1] = "<h2>" .. esc(b.text) .. "</h2>"
        else
            if not cur or size > CHAPTER_SOFT_LIMIT then new_chapter(nil) end
            if b.kind == "gap" and (#cur.parts == 0 or cur.parts[#cur.parts]:find("^<h2>")) then
                goto continue
            end
            local html
            if b.kind == "scene" then html = '<p class="scene">* * *</p>'
            elseif b.kind == "gap" then html = '<p class="empty">&#160;</p>'
            elseif b.kind == "v" then html = '<p class="v">' .. esc(b.text) .. "</p>"
            else html = "<p>" .. esc(b.text) .. "</p>" end
            cur.parts[#cur.parts + 1] = html
            size = size + #html
        end
        ::continue::
    end
    for _, c in ipairs(chapters) do
        c.html = table.concat(c.parts, "\n")
        c.parts = nil
    end
    return chapters
end

function M.from_text(text)
    local blocks = T.text_blocks(text)
    local book = { chapters = blocks_to_chapters(blocks), lang = T.guess_lang(text) }
    -- Many TXT books start with "Title" / "Author" lines; remember them in case
    -- the file name is useless (transliterated, numeric...).
    local first, second = blocks[1], blocks[2]
    if first and first.text and T.ulen(first.text) <= 120 then
        book.text_title = first.text
        if second and second.text and T.ulen(second.text) <= 40 and not second.text:find("[%.!%?:;]$") then
            local words = select(2, second.text:gsub("%S+", ""))
            if words >= 2 and words <= 4 then book.text_author = second.text end
        end
    end
    return book
end

---------------------------------------------------------------- FB2

local FB2_MAP = {
    p = "p", emphasis = "em", strong = "strong", strikethrough = "del", sub = "sub", sup = "sup", code = "code",
    epigraph = 'div class="epigraph"', cite = 'div class="cite"', poem = 'div class="poem"',
    stanza = 'div class="stanza"', v = 'p class="v"', ["text-author"] = 'p class="author"',
    subtitle = 'p class="subtitle"', annotation = 'div class="annotation"',
    table = "table", tr = "tr", td = "td", th = "th",
}

local function fb2_meta(desc, book)
    local ti = desc:match("<title%-info[^>]*>(.-)</title%-info>") or desc
    local title = ti:match("<book%-title[^>]*>(.-)</book%-title>")
    if title then book.title = strip_tags(title) end
    book.authors = {}
    for a in ti:gmatch("<author[^>]*>(.-)</author>") do
        local parts = {}
        for _, k in ipairs({ "first%-name", "middle%-name", "last%-name" }) do
            local v = a:match("<" .. k .. "[^>]*>(.-)</" .. k .. ">")
            if v and v:find("%S") then parts[#parts + 1] = strip_tags(v) end
        end
        if #parts == 0 then
            local nick = a:match("<nickname[^>]*>(.-)</nickname>")
            if nick then parts[1] = strip_tags(nick) end
        end
        if #parts > 0 then book.authors[#book.authors + 1] = table.concat(parts, " ") end
    end
    local lang = ti:match("<lang[^>]*>%s*(.-)%s*</lang>")
    if lang and lang ~= "" then book.lang = lang:lower() end
    local ann = ti:match("<annotation[^>]*>(.-)</annotation>")
    if ann then book.annotation = M.fb2_fragment(ann) end
    local cov = ti:match("<coverpage[^>]*>(.-)</coverpage>")
    if cov then
        local href = cov:match("href%s*=%s*[\"']#?([^\"']+)[\"']")
        if href then book.cover_id = href end
    end
end

-- Convert a small FB2 fragment (annotation) without chapter logic.
function M.fb2_fragment(s)
    local out = {}
    local stack = {}
    for kind, a, attrs, closing, selfclosing in tokens(s) do
        if kind == "text" then
            out[#out + 1] = a
        else
            local m = FB2_MAP[a]
            if a == "empty-line" then
                out[#out + 1] = '<p class="empty">&#160;</p>'
            elseif m then
                local tagname = m:match("^%S+")
                if closing then out[#out + 1] = "</" .. tagname .. ">"
                elseif not selfclosing then out[#out + 1] = "<" .. m .. ">" end
            end
        end
    end
    return table.concat(out)
end

function M.from_fb2(raw)
    local declared = raw:sub(1, 200):match("encoding%s*=%s*[\"']([^\"']+)")
    local s = T.to_utf8(raw, declared)
    -- drop namespace prefixes from tag names: <fb:p> -> <p>
    s = s:gsub("<(/?)[%w_%-]+:([%w_%-]+)", "<%1%2")
    -- truncated file: close the last body so the text is not lost
    local last_open = 0
    for pos in s:gmatch("()<body[%s>]") do last_open = pos end
    if last_open > 0 and not s:find("</body>", last_open, true) then s = s .. "</body>" end
    local book = { chapters = {}, images = {} }

    local desc = s:match("<description[^>]*>(.-)</description>")
    if desc then fb2_meta(desc, book) end

    -- images
    local img_href = {}
    for attrs, data in s:gmatch("<binary([^>]*)>(.-)</binary>") do
        local id = attr(" " .. attrs, "id")
        local mime = attr(" " .. attrs, "content%-type") or "image/jpeg"
        local bytes = id and M.base64_decode(data)
        -- trust the bytes, not content-type; skip broken/unknown images
        local ext = bytes and (bytes:find("^\255\216\255") and "jpg" or bytes:find("^\137PNG\r\n\26\n") and "png"
                               or bytes:find("^GIF8[79]a") and "gif")
        if ext and #bytes > 32 and (ext ~= "jpg" or bytes:find("\255\217", -64, true)) then
            mime = ext == "png" and "image/png" or ext == "gif" and "image/gif" or "image/jpeg"
            local href = "images/" .. safe_id(id:gsub("%.[^.]+$", "")) .. "." .. ext
            img_href[id] = href
            book.images[#book.images + 1] = { id = "img_" .. safe_id(id), href = href, mime = mime, data = bytes }
        end
    end
    if book.cover_id and img_href[book.cover_id] then book.cover = img_href[book.cover_id] end

    -- bodies
    local id_file = {}      -- element id -> chapter file name (for link rewriting)
    local notes = {}
    local chapter_no = 0
    local cur

    local function new_chapter(title, level)
        chapter_no = chapter_no + 1
        cur = { title = title, level = level or 1, out = {}, file = string.format("ch%03d.xhtml", chapter_no), size = 0 }
        book.chapters[#book.chapters + 1] = cur
    end

    for body_attrs, body in s:gmatch("<body([^>]*)>(.-)</body>") do
        local body_name = attr(" " .. body_attrs, "name")
        local is_notes = body_name ~= nil
        local out = is_notes and notes or nil
        if not is_notes and not cur then new_chapter(nil, 1) end
        local depth, in_title, title_buf, title_depth = 0, false, nil, 0
        local title_first_p = true
        local function emit(x)
            if is_notes then out[#out + 1] = x
            else cur.out[#cur.out + 1] = x; cur.size = cur.size + #x end
        end
        local function file_now() return is_notes and "notes.xhtml" or cur.file end

        for kind, name, attrs, closing, selfclosing in tokens(body) do
            if kind == "text" then
                if in_title then title_buf[#title_buf + 1] = name end
                emit(name)
            elseif name == "section" then
                if closing then
                    depth = depth - 1
                else
                    depth = depth + 1
                    -- every part (depth 1) and chapter (depth 2) gets its own file;
                    -- deeper sections only split very long files
                    if not is_notes and depth <= 2 and #cur.out > 0 then new_chapter(nil, depth) end
                    if not is_notes and depth > 2 and cur.size > CHAPTER_SOFT_LIMIT then new_chapter(nil, 2) end
                    local id = attr(attrs, "id")
                    if id then
                        id_file[id] = file_now()
                        emit('<a id="' .. esc(id) .. '"></a>')
                    end
                end
            elseif name == "title" then
                if not closing then
                    in_title, title_buf, title_first_p = true, {}, true
                    title_depth = depth
                    if is_notes then
                        emit('<p class="notetitle">')
                    else
                        local h = math.min(depth + 1, 5)
                        if depth == 0 then h = 1 end
                        emit("<h" .. h .. ">")
                    end
                else
                    in_title = false
                    local text = strip_tags(table.concat(title_buf, " "))
                    if is_notes then
                        emit("</p>")
                    else
                        local h = math.min(title_depth + 1, 5)
                        if title_depth == 0 then h = 1 end
                        emit("</h" .. h .. ">")
                        if text ~= "" and title_depth >= 1 and title_depth <= 2 and not cur.title then
                            cur.title, cur.level = text, title_depth
                        end
                    end
                end
            elseif in_title and name == "p" then
                if not closing then
                    if not title_first_p then emit("<br/>"); title_buf[#title_buf + 1] = " " end
                    title_first_p = false
                end
            elseif name == "empty-line" then
                if not in_title then emit('<p class="empty">&#160;</p>') end
            elseif name == "image" then
                local href = attr(attrs, "href")
                href = href and href:gsub("^#", "")
                if href and img_href[href] then
                    emit('<div class="img"><img src="' .. img_href[href] .. '" alt=""/></div>')
                end
            elseif name == "a" then
                if closing then
                    emit("</a>")
                else
                    local href = attr(attrs, "href") or ""
                    local note = (attr(attrs, "type") == "note")
                    emit('<a href="' .. esc(href) .. '"' .. (note and ' class="note"' or "") .. ">")
                end
            else
                local m = FB2_MAP[name]
                if m then
                    local tagname = m:match("^%S+")
                    if closing then
                        emit("</" .. tagname .. ">")
                    elseif selfclosing then
                        emit("<" .. m .. "></" .. tagname .. ">")
                    else
                        local id = attr(attrs, "id")
                        if id then
                            id_file[id] = file_now()
                            emit("<" .. m .. ' id="' .. esc(id) .. '">')
                        else
                            emit("<" .. m .. ">")
                        end
                    end
                end
            end
        end
    end

    for _, c in ipairs(book.chapters) do
        c.html = table.concat(c.out)
        c.out = nil
    end
    -- the body-level book title alone is not a chapter (the title page already shows it)
    local first = book.chapters[1]
    if first and #book.chapters > 1 and not first.html:find("<p[ >]") and not first.html:find("<img") then
        table.remove(book.chapters, 1)
    end
    if #notes > 0 then book.notes = table.concat(notes) end

    -- rewrite internal links "#id" -> "file#id"
    local function fix_links(html)
        return (html:gsub('href="#([^"]+)"', function(id)
            local f = id_file[id]
            return f and ('href="' .. f .. "#" .. id .. '"') or "" -- dangling link in the source: keep text only
        end))
    end
    for _, c in ipairs(book.chapters) do c.html = fix_links(c.html) end
    if book.notes then book.notes = fix_links(book.notes) end

    if not book.lang or book.lang == "" then book.lang = T.guess_lang(s) end
    return book
end

---------------------------------------------------------------- headed blocks -> chapters

-- blocks: { {kind="h", level=n, html=, text=} | {kind="p", html=} }
-- The highest heading level present starts chapters, the next one becomes <h3>.
-- Image format by its bytes (only what EPUB readers must support).
function M.image_type(bytes)
    if type(bytes) ~= "string" or #bytes < 32 then return nil end
    if bytes:find("^\255\216\255") then return "jpg", "image/jpeg" end
    if bytes:find("^\137PNG\r\n\26\n") then return "png", "image/png" end
    if bytes:find("^GIF8[79]a") then return "gif", "image/gif" end
end

local IMAGE_BUDGET = 80 * 1024 * 1024   -- keep memory sane on the e-reader

-- Returns load(path) -> href|nil, collecting images into book.images.
local function image_loader(z, has, book)
    book.images = book.images or {}
    local by_path, total = {}, 0
    book.skipped_images = 0
    return function(path)
        if not path then return nil end
        local cached = by_path[path]
        if cached ~= nil then return cached or nil end
        by_path[path] = false
        if not has[path] then book.skipped_images = book.skipped_images + 1 return nil end
        local ok, data = pcall(z.read, z, path)
        local ext, mime = M.image_type(ok and data)
        if not ext or total + #data > IMAGE_BUDGET then
            book.skipped_images = book.skipped_images + 1   -- EMF/WMF/TIFF/BMP, broken, or too much
            return nil
        end
        total = total + #data
        local n = #book.images + 1
        local href = string.format("images/img%03d.%s", n, ext)
        book.images[n] = { id = string.format("img%03d", n), href = href, mime = mime, data = data }
        by_path[path] = href
        return href
    end
end

-- Normalize "word/../media/x.png" style paths.
local function zip_path(base, target)
    if target:sub(1, 1) == "/" then return target:sub(2) end
    local parts = {}
    for seg in (base .. target):gmatch("[^/]+") do
        if seg == ".." then parts[#parts] = nil elseif seg ~= "." then parts[#parts + 1] = seg end
    end
    return table.concat(parts, "/")
end

-- A paragraph's pieces (html strings and {img=href}) -> blocks; images
-- become their own centred blocks, text around them stays in order.
local function emit_paragraph(blocks, pieces, lvl)
    local seg, first = {}, true
    local function flush()
        local html = table.concat(seg):gsub("</strong><strong>", ""):gsub("</em><em>", "")
        seg = {}
        local text = T.strip_tags(html)
        if text:find("%S") then
            if lvl and lvl <= 3 and first then
                blocks[#blocks + 1] = { kind = "h", level = lvl, html = html, text = text }
            else
                blocks[#blocks + 1] = { kind = "p", html = html }
            end
            first = false
        end
    end
    for _, x in ipairs(pieces) do
        if type(x) == "table" then
            flush()
            blocks[#blocks + 1] = { kind = "img", html = '<div class="img"><img src="' .. x.img .. '" alt=""/></div>' }
        else
            seg[#seg + 1] = x
        end
    end
    flush()
end

local function headed_to_chapters(blocks)
    local min_level = 9
    for _, b in ipairs(blocks) do
        if b.kind == "h" and b.level < min_level then min_level = b.level end
    end
    local chapters, cur, size = {}, nil, 0
    for _, b in ipairs(blocks) do
        if b.kind == "h" and b.level == min_level then
            cur = { title = T.strip_tags(b.text), level = 1, parts = { "<h2>" .. b.html .. "</h2>" } }
            chapters[#chapters + 1] = cur
            size = 0
        else
            if not cur or size > CHAPTER_SOFT_LIMIT then
                cur = { level = 1, parts = {} }
                chapters[#chapters + 1] = cur
                size = 0
            end
            local html = b.kind == "h" and ("<h3>" .. b.html .. "</h3>")
                      or (b.kind == "img" or b.kind == "raw") and b.html or ("<p>" .. b.html .. "</p>")
            cur.parts[#cur.parts + 1] = html
            size = size + #html
        end
    end
    local all = {}
    for _, c in ipairs(chapters) do
        c.html = table.concat(c.parts, "\n")
        c.parts = nil
        all[#all + 1] = c.html
    end
    return chapters, T.strip_tags(table.concat(all, " "):sub(1, 400000))
end

---------------------------------------------------------------- Markdown

function M.from_markdown(text)
    local blocks, meta = require("epubconv_md").parse(text)
    -- "# Title" alone at the top is the book title; chapters are the next level
    local min_level, count = 9, 0
    for _, b in ipairs(blocks) do
        if b.kind == "h" then
            if b.level < min_level then min_level, count = b.level, 1
            elseif b.level == min_level then count = count + 1 end
        end
    end
    local title
    if count == 1 and blocks[1] and blocks[1].kind == "h" and blocks[1].level == min_level then
        title = blocks[1].text
        table.remove(blocks, 1)
    end
    for _, b in ipairs(blocks) do
        if b.kind == "p" then b.kind, b.html = "raw", '<p class="md">' .. b.html .. "</p>" end
    end
    local chapters, plain = headed_to_chapters(blocks)
    return {
        chapters = chapters,
        lang = T.guess_lang(plain),
        title = meta.title or title,
        authors = meta.author and { meta.author } or nil,
    }
end

---------------------------------------------------------------- DOCX

local function ooxml_on(attrs)
    local v = attrs and attr(attrs, "val")
    return not v or not (v == "0" or v == "false" or v == "off" or v == "none")
end

function M.from_docx(document_xml, styles_xml, rels_xml, load_image)
    -- style id -> heading level
    local heading = {}
    if styles_xml then
        for sattrs, sbody in M.elements(styles_xml, "w:style") do
            local id = attr(sattrs, "styleId")
            local name = sbody:match('<w:name w:val="([^"]+)"')
            local lvl = sbody:match('<w:outlineLvl w:val="(%d+)"')
            if id then
                local lname = name and T.lower(name) or ""
                local n = lname:match("^heading%s*(%d)") or lname:match("^заголовок%s*(%d)")
                if lname == "title" then n = 1 end
                if lvl then n = tonumber(lvl) + 1 end
                if n then heading[id] = tonumber(n) end
            end
        end
    end

    -- relationship id -> zip path of the picture
    local rel = {}
    if rels_xml then
        for a in rels_xml:gmatch("<Relationship%s([^>]*)") do
            local id, target, mode = attr(" " .. a, "Id"), attr(" " .. a, "Target"), attr(" " .. a, "TargetMode")
            if id and target and mode ~= "External" then rel[id] = zip_path("word/", target) end
        end
    end

    local blocks = {} -- {kind="h"/"p"/"img", level=, html=, text=}
    local P            -- current paragraph {pieces=, style=, outline=}
    local outer = {}   -- paragraphs suspended by a nested one (text boxes)
    local r_bold, r_ital, in_rpr, in_t, in_ppr = false, false, false, false, false
    local skip = 0 -- inside field instructions, deleted text, compatibility fallbacks...

    local function add_image(rid)
        local href = P and skip == 0 and load_image and rid and load_image(rel[rid])
        if href then P.pieces[#P.pieces + 1] = { img = href } end
    end

    for kind, name, attrs, closing, selfclosing in tokens(document_xml) do
        if kind == "text" then
            if in_t and skip == 0 and P then
                local t = name
                if r_bold then t = "<strong>" .. t .. "</strong>" end
                if r_ital then t = "<em>" .. t .. "</em>" end
                P.pieces[#P.pieces + 1] = t
            end
        elseif name == "p" then
            if not closing and not selfclosing then
                if P then outer[#outer + 1] = P end
                P = { pieces = {} }
            elseif closing and P then
                local lvl = P.outline or (P.style and heading[P.style])
                emit_paragraph(blocks, P.pieces, lvl)
                P = table.remove(outer)
            end
        elseif name == "ppr" then in_ppr = not closing and not selfclosing
        elseif name == "pstyle" and in_ppr and P then P.style = attr(attrs, "val")
        elseif name == "outlinelvl" and in_ppr and P then
            local v = tonumber(attr(attrs, "val") or "")
            P.outline = v and v + 1
        elseif name == "r" then
            if not closing then r_bold, r_ital = false, false end
        elseif name == "rpr" then in_rpr = not closing and not selfclosing
        elseif (name == "b") and in_rpr and not closing then r_bold = ooxml_on(attrs)
        elseif (name == "i") and in_rpr and not closing then r_ital = ooxml_on(attrs)
        elseif name == "t" then in_t = not closing and not selfclosing
        elseif name == "tab" and P and not in_ppr and skip == 0 then P.pieces[#P.pieces + 1] = " "
        elseif name == "br" and P and skip == 0 then
            if attr(attrs, "type") ~= "page" then P.pieces[#P.pieces + 1] = "<br/>" end
        elseif name == "blip" and not closing then add_image(attr(attrs, "embed"))
        elseif name == "imagedata" and not closing then add_image(attr(attrs, "id"))
        elseif name == "instrtext" or name == "deltext" or name == "del" or name == "fallback" then
            -- field codes, tracked deletions and mc:Fallback duplicates are not shown
            if not selfclosing then skip = skip + (closing and -1 or 1) end
            if skip < 0 then skip = 0 end
        end
    end

    local chapters, plain = headed_to_chapters(blocks)
    return { chapters = chapters, lang = T.guess_lang(plain) }
end

---------------------------------------------------------------- ODT

local function odt_style_level(name)
    if not name then return nil end
    local n = name:match("^Heading_20_(%d)") or name:match("^Heading(%d)") or name:match("^Заголовок_20_(%d)")
    if n then return tonumber(n) end
    if name == "Title" then return 1 end
end

function M.from_odt(content_xml, styles_xml, load_image)
    -- automatic styles: bold / italic / parent paragraph style
    local bold, ital, level = {}, {}, {}
    local function scan(xml)
        for sattrs, sbody in M.elements(xml, "style:style") do
            local name = attr(sattrs, "name")
            if name then
                if sbody:find('fo:font%-weight="bold"') then bold[name] = true end
                if sbody:find('fo:font%-style="italic"') then ital[name] = true end
                level[name] = odt_style_level(name) or odt_style_level(attr(sattrs, "parent%-style%-name"))
            end
        end
    end
    scan(content_xml)
    if styles_xml then scan(styles_xml) end

    local body = content_xml:match("<office:text[^>]*>(.*)</office:text>") or content_xml
    local blocks = {}
    local cur, outer, span_stack, skip = nil, {}, {}, 0
    local frame_taken = false
    for kind, name, attrs, closing, selfclosing in tokens(body) do
        if kind == "text" then
            if cur and skip == 0 then cur.pieces[#cur.pieces + 1] = name end
        elseif name == "note" or name == "annotation" then
            if not selfclosing then skip = math.max(0, skip + (closing and -1 or 1)) end
        elseif skip > 0 then
            -- inside a footnote body
        elseif name == "p" or name == "h" then
            if not closing and not selfclosing then
                local st = attr(attrs, "style%-name")
                local lvl = name == "h" and tonumber(attr(attrs, "outline%-level") or "") or (st and (level[st] or odt_style_level(st)))
                if cur then outer[#outer + 1] = cur end   -- caption/text box inside a frame
                cur = { pieces = {}, level = lvl }
            elseif closing and cur then
                emit_paragraph(blocks, cur.pieces, cur.level)
                cur = table.remove(outer)
            end
        elseif name == "frame" and not selfclosing then
            frame_taken = false   -- a frame may list the same picture twice (SVG + PNG fallback)
        elseif name == "image" and not closing and load_image and not frame_taken then
            local href = attr(attrs, "href")
            local src = href and not href:find("^%a+://") and load_image(zip_path("", href))
            if src then
                frame_taken = true
                if cur then cur.pieces[#cur.pieces + 1] = { img = src }
                else emit_paragraph(blocks, { { img = src } }) end   -- frame anchored to the page
            end
        elseif name == "span" and cur then
            if closing then
                local w = table.remove(span_stack)
                if w then cur.pieces[#cur.pieces + 1] = w end
            elseif not selfclosing then
                local st = attr(attrs, "style%-name")
                local open, close = "", ""
                if st and bold[st] then open, close = open .. "<strong>", "</strong>" .. close end
                if st and ital[st] then open, close = open .. "<em>", "</em>" .. close end
                cur.pieces[#cur.pieces + 1] = open
                span_stack[#span_stack + 1] = close
            end
        elseif name == "line-break" and cur then cur.pieces[#cur.pieces + 1] = "<br/>"
        elseif (name == "s" or name == "tab") and cur then cur.pieces[#cur.pieces + 1] = " "
        end
    end
    local chapters, plain = headed_to_chapters(blocks)
    return { chapters = chapters, lang = T.guess_lang(plain) }
end

---------------------------------------------------------------- DOC (Word 97-2003 binary)

-- Minimal OLE2 / Compound File reader: returns a function name -> stream bytes
local function cfb_open(s)
    if s:sub(1, 8) ~= "\208\207\17\224\161\177\26\225" then return nil, "not an OLE2 file" end
    local ssz = 2 ^ u16(s, 0x1E + 1)
    local mini_cutoff = u32(s, 0x38 + 1)
    local function sector(n) return s:sub((n + 1) * ssz + 1, (n + 2) * ssz) end
    -- FAT sector list from DIFAT
    local fat_secs = {}
    for i = 0, 108 do
        local v = u32(s, 0x4C + i * 4 + 1)
        if v < 0xFFFFFFFA then fat_secs[#fat_secs + 1] = v end
    end
    local difat, ndifat = u32(s, 0x44 + 1), u32(s, 0x48 + 1)
    local per = ssz / 4 - 1
    for _ = 1, ndifat do
        if difat >= 0xFFFFFFFA then break end
        local sec = sector(difat)
        for i = 0, per - 1 do
            local v = u32(sec, i * 4 + 1)
            if v < 0xFFFFFFFA then fat_secs[#fat_secs + 1] = v end
        end
        difat = u32(sec, per * 4 + 1)
    end
    local fat = {}
    for _, fs in ipairs(fat_secs) do
        local sec = sector(fs)
        for i = 0, ssz / 4 - 1 do fat[#fat + 1] = u32(sec, i * 4 + 1) end
    end
    local function chain(start, getter, nxt)
        local parts, n, guard = {}, start, 0
        while n < 0xFFFFFFFA and guard < 10000000 do
            parts[#parts + 1] = getter(n)
            n = nxt[n + 1]
            if not n then break end
            guard = guard + 1
        end
        return table.concat(parts)
    end
    local dir = chain(u32(s, 0x30 + 1), sector, fat)
    local entries = {}
    for off = 0, #dir - 128, 128 do
        local namelen = u16(dir, off + 0x40 + 1)
        if namelen >= 2 then
            local name = T.decode_utf16(dir:sub(off + 1, off + namelen - 2), false)
            entries[#entries + 1] = { name = name, type = dir:byte(off + 0x42 + 1),
                                      start = u32(dir, off + 0x74 + 1), size = u32(dir, off + 0x78 + 1) }
        end
    end
    local root = entries[1]
    local ministream, minifat
    local function get(name)
        for _, e in ipairs(entries) do
            if e.name == name and e.type == 2 then
                if e.size < mini_cutoff then
                    if not ministream then
                        ministream = chain(root.start, sector, fat)
                        minifat = {}
                        local mf = chain(u32(s, 0x3C + 1), sector, fat)
                        for i = 0, #mf / 4 - 1 do minifat[#minifat + 1] = u32(mf, i * 4 + 1) end
                    end
                    local data = chain(e.start, function(n) return ministream:sub(n * 64 + 1, n * 64 + 64) end, minifat)
                    return data:sub(1, e.size)
                end
                return chain(e.start, sector, fat):sub(1, e.size)
            end
        end
    end
    return get
end

local function word_cleanup(text)
    -- Field codes: \19 instruction \20 result \21 -> keep only the result
    local out, depth, in_instr = {}, 0, {}
    local pos = 1
    while true do
        local i = text:find("[\19\20\21]", pos)
        if not i then
            if not in_instr[depth] then out[#out + 1] = text:sub(pos) end
            break
        end
        if not in_instr[depth] and i > pos then out[#out + 1] = text:sub(pos, i - 1) end
        local c = text:byte(i)
        if c == 19 then depth = depth + 1; in_instr[depth] = true
        elseif c == 20 then in_instr[depth] = false
        elseif c == 21 then in_instr[depth] = nil; depth = math.max(0, depth - 1) end
        pos = i + 1
    end
    text = table.concat(out)
    text = text:gsub("\30", "-"):gsub("\31", ""):gsub("[\1\2\5\8]", "")
    text = text:gsub("[\7\11\12\13]", "\n"):gsub("\t", " ")
    return text
end

function M.from_doc(raw)
    local get, err = cfb_open(raw)
    if not get then return nil, err end
    local wd = get("WordDocument")
    if not wd or #wd < 0x200 then return nil, L.t("e_doc_text") end
    if u16(wd, 1) ~= 0xA5EC then return nil, L.t("e_doc_format") end
    local nfib = u16(wd, 3)
    local flags = u16(wd, 0x0A + 1)
    if bit.band(flags, 0x0100) ~= 0 then return nil, L.t("e_doc_password") end

    local text
    if nfib < 101 then
        -- Word 6/95: text is a single 8-bit run
        local fc_min, fc_mac = u32(wd, 0x18 + 1), u32(wd, 0x1C + 1)
        text = T.decode_8bit(wd:sub(fc_min + 1, fc_mac), "cp1251")
    else
        local tbl = get(bit.band(flags, 0x0200) ~= 0 and "1Table" or "0Table")
        if not tbl then return nil, L.t("e_doc_table") end
        local ccp_text = u32(wd, 0x4C + 1)
        local fc_clx, lcb_clx = u32(wd, 0x1A2 + 1), u32(wd, 0x1A6 + 1)
        local pos = fc_clx + 1
        local clx_end = pos + lcb_clx
        while pos < clx_end and tbl:byte(pos) == 1 do
            pos = pos + 3 + u16(tbl, pos + 1)
        end
        if tbl:byte(pos) ~= 2 then return nil, L.t("e_doc_struct") end
        local lcb = u32(tbl, pos + 1)
        local plc = pos + 5
        local n = (lcb - 4) / 12
        local parts = {}
        local cp_base = plc + 4 * (n + 1)
        for i = 0, n - 1 do
            local cp_start, cp_end = u32(tbl, plc + 4 * i), u32(tbl, plc + 4 * (i + 1))
            if cp_start >= ccp_text then break end
            if cp_end > ccp_text then cp_end = ccp_text end
            local count = cp_end - cp_start
            local fcv = u32(tbl, cp_base + 8 * i + 2)
            if bit.band(fcv, 0x40000000) ~= 0 then
                local fc = bit.rshift(bit.band(fcv, 0x3FFFFFFF), 1)
                parts[#parts + 1] = T.decode_8bit(wd:sub(fc + 1, fc + count), "cp1252")
            else
                parts[#parts + 1] = T.decode_utf16(wd:sub(fcv + 1, fcv + 2 * count), false)
            end
        end
        text = table.concat(parts)
    end
    text = T.strip_ctl(word_cleanup(text))
    -- Word paragraphs are real paragraphs: one per line.
    local blocks = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local l = line:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        if l ~= "" then
            if T.is_scene_break(l) then blocks[#blocks + 1] = { kind = "scene" }
            elseif T.is_heading(l) then blocks[#blocks + 1] = { kind = "h", text = l }
            else blocks[#blocks + 1] = { kind = "p", text = T.strip_ctl(l) } end
        end
    end
    return { chapters = blocks_to_chapters(blocks), lang = T.guess_lang(text) }
end

---------------------------------------------------------------- RTF

local RTF_SKIP_DEST = {
    fonttbl = true, colortbl = true, stylesheet = true, info = true, pict = true, object = true,
    header = true, footer = true, headerl = true, headerr = true, headerf = true, footerl = true,
    footerr = true, footerf = true, listtable = true, listoverridetable = true, rsidtbl = true,
    generator = true, xmlnstbl = true, themedata = true, colorschememapping = true, latentstyles = true,
    datastore = true, fldinst = true, filetbl = true, revtbl = true, pgdsctbl = true, bkmkstart = true,
    bkmkend = true, shppict = true, nonshppict = true, footnote = true, annotation = true,
}

function M.from_rtf(s)
    local cp = "cp1251"
    local ansicpg = s:sub(1, 2000):match("\\ansicpg(%d+)")
    if ansicpg == "1252" and not s:find("\\fcharset204") then cp = "cp1252" end

    local paras, cur = {}, {}
    local bold, ital = false, false
    local stack = {}
    local skip_depth = nil -- group depth where skipping started
    local uc = 1
    local skip_chars = 0
    local open_b, open_i = false, false

    local function put(text)
        if skip_depth then return end
        if skip_chars > 0 then
            local n = math.min(skip_chars, #text)
            skip_chars = skip_chars - n
            text = text:sub(n + 1)
            if text == "" then return end
        end
        if bold ~= open_b or ital ~= open_i then
            -- close in reverse order and reopen, so tags never cross
            if open_i then cur[#cur + 1] = "</em>" end
            if open_b then cur[#cur + 1] = "</strong>" end
            if bold then cur[#cur + 1] = "<strong>" end
            if ital then cur[#cur + 1] = "<em>" end
            open_b, open_i = bold, ital
        end
        cur[#cur + 1] = text
    end
    local function end_par()
        if open_i then cur[#cur + 1] = "</em>"; open_i = false end
        if open_b then cur[#cur + 1] = "</strong>"; open_b = false end
        local p = table.concat(cur):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        if T.strip_tags(p) ~= "" then paras[#paras + 1] = p end
        cur = {}
    end

    local pos, len = 1, #s
    local pending_bytes = {}
    local function flush_bytes()
        if #pending_bytes > 0 then
            put(esc(T.decode_8bit(table.concat(pending_bytes), cp)))
            pending_bytes = {}
        end
    end
    local first_group = true
    while pos <= len do
        local c = s:sub(pos, pos)
        if c == "{" then
            flush_bytes()
            stack[#stack + 1] = { bold, ital, uc }
            pos = pos + 1
            -- destination check: "{\*\dest" or "{\fonttbl"
            if not skip_depth then
                local star, word = s:match("^(\\%*)\\(%a+)", pos)
                if star then
                    skip_depth = #stack
                else
                    word = s:match("^\\(%a+)", pos)
                    if word and RTF_SKIP_DEST[word] then skip_depth = #stack end
                end
            end
        elseif c == "}" then
            flush_bytes()
            if skip_depth and #stack <= skip_depth then skip_depth = nil end
            local st = table.remove(stack)
            if st then bold, ital, uc = st[1], st[2], st[3] end
            pos = pos + 1
        elseif c == "\\" then
            local nxt = s:sub(pos + 1, pos + 1)
            if nxt == "'" then
                local hex = s:sub(pos + 2, pos + 3)
                if skip_chars > 0 then
                    skip_chars = skip_chars - 1
                elseif not skip_depth then
                    pending_bytes[#pending_bytes + 1] = string.char(tonumber(hex, 16) or 63)
                end
                pos = pos + 4
            elseif nxt:find("[%a]") then
                flush_bytes()
                local word, num, sp = s:match("^(%a+)(%-?%d*)( ?)", pos + 1)
                pos = pos + 1 + #word + #num + #sp
                local n = tonumber(num)
                if word == "par" or word == "sect" or word == "page" or word == "row" then
                    if not skip_depth then end_par() end
                elseif word == "line" then put("<br/>")
                elseif word == "tab" or word == "cell" then put(" ")
                elseif word == "b" then bold = (n ~= 0)
                elseif word == "i" then ital = (n ~= 0)
                elseif word == "plain" then bold, ital = false, false
                elseif word == "uc" then uc = n or 1
                elseif word == "u" and n then
                    if n < 0 then n = n + 65536 end
                    put(esc(T.utf8_char(n)))
                    skip_chars = uc
                elseif word == "emdash" then put("—")
                elseif word == "endash" then put("–")
                elseif word == "lquote" then put("‘")
                elseif word == "rquote" then put("’")
                elseif word == "ldblquote" then put("“")
                elseif word == "rdblquote" then put("”")
                elseif word == "bullet" then put("•")
                elseif word == "bin" and n then pos = pos + n
                end
            else
                flush_bytes()
                if nxt == "~" then put("&#160;")
                elseif nxt == "_" then put("-")
                elseif nxt == "-" then -- optional hyphen
                elseif nxt == "\n" or nxt == "\r" then if not skip_depth then end_par() end
                else put(esc(nxt)) end
                pos = pos + 2
            end
        elseif c == "\r" or c == "\n" then
            pos = pos + 1
        else
            flush_bytes()
            local run = s:match("^[^\\{}\r\n]+", pos)
            if run:find("[\128-\255]") and not T.is_utf8(run) then run = T.decode_8bit(run, cp) end
            put(esc(run))
            pos = pos + #run
        end
    end
    flush_bytes()
    end_par()

    local blocks = {}
    for _, p in ipairs(paras) do
        local plain = T.strip_tags(p)
        if T.is_scene_break(plain) then blocks[#blocks + 1] = { kind = "scene" }
        elseif T.is_heading(plain) then blocks[#blocks + 1] = { kind = "h", text = plain }
        else blocks[#blocks + 1] = { kind = "raw", html = p } end
    end
    -- reuse chapter splitting; "raw" keeps inline formatting
    local chapters, chap, size = {}, nil, 0
    for _, b in ipairs(blocks) do
        if b.kind == "h" then
            chap = { title = b.text, level = 1, parts = { "<h2>" .. esc(b.text) .. "</h2>" } }
            chapters[#chapters + 1] = chap
            size = 0
        else
            if not chap or size > CHAPTER_SOFT_LIMIT then
                chap = { level = 1, parts = {} }
                chapters[#chapters + 1] = chap
                size = 0
            end
            local html = b.kind == "scene" and '<p class="scene">* * *</p>' or ("<p>" .. b.html .. "</p>")
            chap.parts[#chap.parts + 1] = html
            size = size + #html
        end
    end
    local all = {}
    for _, ch in ipairs(chapters) do ch.html = table.concat(ch.parts, "\n"); ch.parts = nil; all[#all + 1] = ch.html end
    return { chapters = chapters, lang = T.guess_lang(T.strip_tags(table.concat(all, " "):sub(1, 400000))) }
end

---------------------------------------------------------------- HTML

local HTML_ENT = {
    nbsp = 160, mdash = 8212, ndash = 8211, laquo = 171, raquo = 187, hellip = 8230, copy = 169, reg = 174,
    trade = 8482, bull = 8226, middot = 183, lsquo = 8216, rsquo = 8217, ldquo = 8220, rdquo = 8221,
    bdquo = 8222, sbquo = 8218, shy = 173, deg = 176, plusmn = 177, times = 215, divide = 247, euro = 8364,
    sect = 167, para = 182, iexcl = 161, iquest = 191, apos = 39, thinsp = 8201, ensp = 8194, emsp = 8195,
    prime = 8242, Prime = 8243, larr = 8592, rarr = 8594, numero = 8470,
}
local function fix_entities(t)
    t = t:gsub("&(#?[%w]+);", function(e)
        if e == "amp" or e == "lt" or e == "gt" or e == "quot" or e:sub(1, 1) == "#" then return "&" .. e .. ";" end
        local cp = HTML_ENT[e]
        return cp and ("&#" .. cp .. ";") or ("&amp;" .. e .. ";")
    end)
    -- bare ampersands
    t = t:gsub("&([^#%w])", "&amp;%1"):gsub("&$", "&amp;")
    return t
end

local HTML_BLOCK = { p = 1, div = 1, h1 = 1, h2 = 1, h3 = 1, h4 = 1, h5 = 1, h6 = 1, blockquote = 1, pre = 1,
                     ul = 1, ol = 1, li = 1, table = 1, tr = 1, td = 1, th = 1, dl = 1, dt = 1, dd = 1 }
local HTML_INLINE = { b = "strong", strong = "strong", i = "em", em = "em", u = "em", s = "del", strike = "del",
                      del = "del", sub = "sub", sup = "sup", code = "code", span = "span", a = "a", small = "small",
                      big = "big", cite = "em", q = "q" }
local HTML_DROP = { script = true, style = true, noscript = true, iframe = true, svg = true, nav = true,
                    form = true, button = true, select = true, textarea = true, template = true, object = true }

function M.from_html(raw)
    local declared = raw:sub(1, 4000):match("charset%s*=%s*[\"']?([%w%-_]+)")
    local s = T.to_utf8(raw, declared)
    local book = {}
    local title = s:match("<[Tt][Ii][Tt][Ll][Ee][^>]*>(.-)</[Tt][Ii][Tt][Ll][Ee]>")
    if title then book.title = T.strip_tags(fix_entities(title)) end
    local body = s:match("<[Bb][Oo][Dd][Yy][^>]*>(.*)</[Bb][Oo][Dd][Yy]>") or s

    local out, stack = {}, {}
    local drop = 0
    local function close_to(name)
        for i = #stack, 1, -1 do
            if stack[i] == name then
                for j = #stack, i, -1 do out[#out + 1] = "</" .. stack[j] .. ">"; stack[j] = nil end
                return
            end
        end
    end
    for kind, name, attrs, closing, selfclosing in tokens(body) do
        if kind == "text" then
            if drop == 0 then out[#out + 1] = fix_entities(name) end
        elseif HTML_DROP[name] then
            if not selfclosing then drop = math.max(0, drop + (closing and -1 or 1)) end
        elseif drop > 0 then
            -- inside dropped element
        elseif name == "br" then out[#out + 1] = "<br/>"
        elseif name == "hr" then out[#out + 1] = '<p class="scene">* * *</p>'
        elseif HTML_BLOCK[name] then
            local tag = (name == "div") and "div" or name
            if closing then
                close_to(tag)
            else
                if stack[#stack] == "p" then close_to("p") end
                if selfclosing then
                    out[#out + 1] = "<" .. tag .. "></" .. tag .. ">"
                else
                    local id = attr(attrs, "id")
                    out[#out + 1] = "<" .. tag .. (id and (' id="' .. esc(id) .. '"') or "") .. ">"
                    stack[#stack + 1] = tag
                end
            end
        elseif HTML_INLINE[name] then
            local tag = HTML_INLINE[name]
            if closing then
                close_to(tag)
            elseif not selfclosing then
                local extra = ""
                if tag == "a" then
                    local href = attr(attrs, "href")
                    if href and href:sub(1, 1) == "#" then extra = ' href="' .. esc(href) .. '"' end
                    local id = attr(attrs, "id") or attr(attrs, "name")
                    if id then extra = extra .. ' id="' .. esc(id) .. '"' end
                end
                out[#out + 1] = "<" .. tag .. extra .. ">"
                stack[#stack + 1] = tag
            end
        end
    end
    for j = #stack, 1, -1 do out[#out + 1] = "</" .. stack[j] .. ">" end
    local html = table.concat(out)

    -- split into chapters at h1/h2
    local chapters = {}
    local pos = 1
    local starts = {}
    local top = html:find("<h1[ >]") and "1" or "2"
    for p in html:gmatch("()<h" .. top .. "[ >]") do starts[#starts + 1] = p end
    if #starts == 0 or starts[1] > 1 then table.insert(starts, 1, 1) end
    for i, st in ipairs(starts) do
        local chunk = html:sub(st, (starts[i + 1] or #html + 1) - 1)
        if chunk:find("%S") then
            local h = chunk:match("^<h" .. top .. "[^>]*>(.-)</h" .. top .. ">")
            chapters[#chapters + 1] = { title = h and T.strip_tags(h) or nil, level = 1, html = chunk }
        end
    end
    book.chapters = chapters
    book.lang = T.guess_lang(T.strip_tags(html):sub(1, 300000))
    return book
end

---------------------------------------------------------------- XHTML sanitizer
-- Last line of defence for every chapter, whatever parser produced it:
-- balanced tags, legal nesting, valid unique ids, links that match them.

local VOID = { br = true, img = true, hr = true }
local INLINE = { strong = true, em = true, a = true, span = true, sup = true, sub = true, del = true, code = true,
                 small = true, big = true, q = true, b = true, i = true, tt = true }
local CONTAINER = { div = true, blockquote = true, li = true, td = true, th = true, dd = true, body = true }
local LISTS = { ul = true, ol = true }
local CELL = { close = { td = true, th = true }, stop = { tr = true, table = true } }
local DEFN = { close = { dt = true, dd = true }, stop = { dl = true } }
local SIBLINGS = {
    li = { close = { li = true }, stop = LISTS },
    td = CELL, th = CELL,
    tr = { close = { tr = true }, stop = { table = true, tbody = true, thead = true } },
    dt = DEFN, dd = DEFN,
}

function M.xml_id(v)
    v = v:gsub("[^%w%-_%.]", "_")
    if not v:find("^[%a_]") then v = "x" .. v end
    return v
end

function M.well_formed(html)
    local out, stack, seen = {}, {}, {}
    local n = 0
    local function push_out(x) n = n + 1; out[n] = x end
    local function pop_to(i) for j = #stack, i, -1 do push_out("</" .. stack[j] .. ">"); stack[j] = nil end end
    local function find_open(name, stop)
        for i = #stack, 1, -1 do
            if stack[i] == name then return i end
            if stop and stop[stack[i]] then return nil end
        end
    end
    local function fix_attrs(a)
        a = a:gsub('(%sid=")([^"]*)(")', function(pre, v, post)
            v = M.xml_id(v)
            local base, k = v, 1
            while seen[v] do k = k + 1; v = base .. "_" .. k end
            seen[v] = true
            return pre .. v .. post
        end)
        a = a:gsub('(%shref=")([^"#]*)#([^"]*)(")', function(pre, file, frag, post)
            return pre .. file .. "#" .. M.xml_id(frag) .. post
        end)
        return a
    end
    local pos, len = 1, #html
    while pos <= len do
        local lt = html:find("<", pos, true)
        if not lt then push_out(html:sub(pos)); break end
        if lt > pos then push_out(html:sub(pos, lt - 1)) end
        local close, name, attrs, selfc, e = html:match("^<(/?)([%a][%w]*)([^<>]-)(/?)>()", lt)
        if not name then
            push_out("&lt;")          -- stray "<" (e.g. truncated tag)
            pos = lt + 1
        else
            pos = e
            name = name:lower()
            if close == "/" then
                local i = find_open(name)
                if i then pop_to(i) end   -- unmatched closer is dropped
            elseif VOID[name] or selfc == "/" then
                push_out("<" .. name .. fix_attrs(attrs):gsub("%s*/?$", "") .. "/>")
            else
                if not INLINE[name] then
                    -- a block closes open paragraphs/inline elements up to its container
                    while #stack > 0 and (INLINE[stack[#stack]] or stack[#stack] == "p"
                          or (stack[#stack]:find("^h%d$"))) do pop_to(#stack) end
                    -- an unclosed sibling (<li>, <td>, <tr>...) is closed by the next one
                    local sib = SIBLINGS[name]
                    if sib then
                        for i = #stack, 1, -1 do
                            local t = stack[i]
                            if sib.stop[t] then break end
                            if sib.close[t] then pop_to(i) break end
                        end
                    end
                elseif name == "a" then
                    local i = find_open("a", CONTAINER)
                    if i then pop_to(i) end
                end
                push_out("<" .. name .. fix_attrs(attrs) .. ">")
                stack[#stack + 1] = name
            end
        end
    end
    pop_to(1)
    return table.concat(out)
end

---------------------------------------------------------------- EPUB writer

local CSS = [[
body { margin: 0 2%; }
p { text-indent: 1.5em; margin: 0; text-align: justify; }
h1, h2, h3, h4, h5 { text-align: center; text-indent: 0; margin: 1.2em 0 0.6em; page-break-after: avoid; hyphens: none; }
h1 { font-size: 1.5em; } h2 { font-size: 1.3em; } h3 { font-size: 1.15em; } h4, h5 { font-size: 1em; }
p.scene { text-align: center; text-indent: 0; margin: 0.8em 0; }
p.empty { text-indent: 0; margin: 0; }
p.v { text-indent: 0; text-align: left; }
p.subtitle { text-align: center; text-indent: 0; font-weight: bold; margin: 0.8em 0; }
p.author { text-align: right; text-indent: 0; font-style: italic; margin-bottom: 0.8em; }
div.epigraph { margin: 1em 0 1em 30%; font-style: italic; }
div.epigraph p { text-indent: 0; }
div.cite { margin: 0.8em 5%; }
div.poem { margin: 1em 0 1em 10%; }
div.poem p { text-indent: 0; text-align: left; }
div.stanza { margin-bottom: 0.8em; }
div.annotation { font-style: italic; margin: 1em 0; }
div.img { text-align: center; text-indent: 0; margin: 1em 0; }
img { max-width: 100%; }
a.note { vertical-align: super; font-size: 0.75em; text-decoration: none; }
p.notetitle { font-weight: bold; text-indent: 0; margin-top: 0.8em; }
div.titlepage { text-align: center; margin-top: 30%; }
div.titlepage p { text-indent: 0; text-align: center; }
p.booktitle { font-size: 1.6em; font-weight: bold; margin-bottom: 1em; }
p.bookauthor { font-size: 1.2em; }
td, th { border: 1px solid #888; padding: 0.2em; }
table { border-collapse: collapse; margin: 0.5em 0; }
p.md { text-indent: 0; margin: 0 0 0.6em; text-align: left; }
pre { white-space: pre-wrap; font-family: monospace; font-size: 0.85em; margin: 0.6em 0; text-align: left; }
code { font-family: monospace; font-size: 0.9em; }
blockquote { margin: 0.6em 0 0.6em 1em; padding-left: 0.6em; border-left: 2px solid #888; }
li { text-align: left; margin-bottom: 0.2em; }
li p, blockquote p { text-indent: 0; }
]]

local function xhtml(title, lang, body)
    return '<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">\n'
        .. '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="' .. lang .. '">\n<head>\n<title>'
        .. esc(title) .. '</title>\n<link rel="stylesheet" type="text/css" href="style.css"/>\n</head>\n<body>\n'
        .. body .. "\n</body>\n</html>\n"
end

local function uuid()
    math.randomseed(os.time() + math.floor((os.clock() * 1e6) % 1e6))
    return (("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"):gsub("[xy]", function(c)
        local v = c == "x" and math.random(0, 15) or math.random(8, 11)
        return string.format("%x", v)
    end))
end

-- writer: object with :add(path, data, store_uncompressed) and :close()
function M.write_epub(book, writer)
    local title = book.title or L.book((book.lang or "ru"):match("^%a+"), "untitled")
    local lang = (book.lang or "ru"):match("^%a+") or "ru"
    local authors = book.authors or {}
    local id = uuid()

    writer:add("mimetype", "application/epub+zip", true)
    writer:add("META-INF/container.xml", '<?xml version="1.0" encoding="UTF-8"?>\n'
        .. '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
        .. '  <rootfiles>\n    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>\n'
        .. '  </rootfiles>\n</container>\n')
    writer:add("OEBPS/style.css", CSS)

    local manifest, spine, nav = {}, {}, {}
    local function item(iid, href, mime, props)
        manifest[#manifest + 1] = string.format('    <item id="%s" href="%s" media-type="%s"/>', iid, href, mime)
    end
    item("css", "style.css", "text/css")
    item("ncx", "toc.ncx", "application/x-dtbncx+xml")

    local cover_item
    if book.cover then
        for _, img in ipairs(book.images or {}) do
            if img.href == book.cover then cover_item = img.id end
        end
        writer:add("OEBPS/cover.xhtml", xhtml(title, lang,
            '<div class="img" style="margin:0"><img src="' .. book.cover .. '" alt="cover"/></div>'))
        item("cover", "cover.xhtml", "application/xhtml+xml")
        spine[#spine + 1] = '    <itemref idref="cover" linear="no"/>'
    end

    -- title page
    local tp = { '<div class="titlepage">', '<p class="booktitle">' .. esc(title) .. "</p>" }
    for _, a in ipairs(authors) do tp[#tp + 1] = '<p class="bookauthor">' .. esc(a) .. "</p>" end
    tp[#tp + 1] = "</div>"
    if book.annotation then tp[#tp + 1] = '<div class="annotation">' .. book.annotation .. "</div>" end
    writer:add("OEBPS/title.xhtml", xhtml(title, lang, table.concat(tp, "\n")))
    item("titlepage", "title.xhtml", "application/xhtml+xml")
    spine[#spine + 1] = '    <itemref idref="titlepage"/>'
    nav[#nav + 1] = { title = title, src = "title.xhtml", level = 1 }

    for i, ch in ipairs(book.chapters) do
        if not T.is_utf8(ch.html) then ch.html = T.repair_utf8(ch.html) or T.decode_8bit(ch.html, "cp1251") end
        if ch.title and not T.is_utf8(ch.title) then ch.title = T.decode_8bit(ch.title, "cp1251") end
        ch.html = M.well_formed(ch.html)
        local file = ch.file or string.format("ch%03d.xhtml", i)
        ch.file = file
        writer:add("OEBPS/" .. file, xhtml(ch.title or title, lang, '<div class="chapter">' .. ch.html .. "</div>"))
        local iid = "ch" .. i
        item(iid, file, "application/xhtml+xml")
        spine[#spine + 1] = '    <itemref idref="' .. iid .. '"/>'
        if ch.title then
            nav[#nav + 1] = { title = ch.title, src = file, level = ch.level or 1 }
        end
        for _, sub in ipairs(ch.sub or {}) do
            nav[#nav + 1] = { title = sub.title, src = file .. "#" .. sub.anchor, level = 2 }
        end
    end
    if book.notes then
        writer:add("OEBPS/notes.xhtml", xhtml(L.book(lang, "notes"), lang, '<div class="notes">' .. book.notes .. "</div>"))
        item("notes", "notes.xhtml", "application/xhtml+xml")
        spine[#spine + 1] = '    <itemref idref="notes"/>'
        nav[#nav + 1] = { title = L.book(lang, "notes"),
                          src = "notes.xhtml", level = 1 }
    end
    for _, img in ipairs(book.images or {}) do
        writer:add("OEBPS/" .. img.href, img.data)
        item(img.id, img.href, img.mime)
    end

    local meta = {
        "    <dc:title>" .. esc(title) .. "</dc:title>",
        '    <dc:identifier id="bookid">urn:uuid:' .. id .. "</dc:identifier>",
        "    <dc:language>" .. lang .. "</dc:language>",
    }
    for _, a in ipairs(authors) do meta[#meta + 1] = '    <dc:creator opf:role="aut">' .. esc(a) .. "</dc:creator>" end
    if book.annotation then
        meta[#meta + 1] = "    <dc:description>" .. esc(strip_tags(book.annotation)) .. "</dc:description>"
    end
    if cover_item then meta[#meta + 1] = '    <meta name="cover" content="' .. cover_item .. '"/>' end

    writer:add("OEBPS/content.opf", '<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">\n'
        .. '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">\n'
        .. table.concat(meta, "\n") .. "\n  </metadata>\n  <manifest>\n" .. table.concat(manifest, "\n")
        .. '\n  </manifest>\n  <spine toc="ncx">\n' .. table.concat(spine, "\n") .. "\n  </spine>\n"
        .. (book.cover and '  <guide>\n    <reference type="cover" title="Cover" href="cover.xhtml"/>\n  </guide>\n' or "")
        .. "</package>\n")

    -- NCX with nesting (level 2 under the previous level 1)
    local points, order = {}, 0
    local open_l1 = false
    for _, n in ipairs(nav) do
        order = order + 1
        local np = string.format('<navPoint id="np%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/>',
            order, order, esc(n.title), n.src)
        if n.level == 2 and open_l1 then
            points[#points + 1] = np .. "</navPoint>"
        else
            if open_l1 then points[#points + 1] = "</navPoint>" end
            points[#points + 1] = np
            open_l1 = true
        end
    end
    if open_l1 then points[#points + 1] = "</navPoint>" end
    writer:add("OEBPS/toc.ncx", '<?xml version="1.0" encoding="UTF-8"?>\n'
        .. '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n'
        .. '  <head><meta name="dtb:uid" content="urn:uuid:' .. id .. '"/><meta name="dtb:depth" content="2"/>'
        .. '<meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head>\n'
        .. "  <docTitle><text>" .. esc(title) .. "</text></docTitle>\n  <navMap>\n"
        .. table.concat(points, "\n") .. "\n  </navMap>\n</ncx>\n")
    writer:close()
    return true
end

---------------------------------------------------------------- dispatcher

-- Detect the real format by content, not by extension.
-- zip: object with :list() -> {names} and :read(name) -> data  (only for zip-based inputs)
function M.sniff(raw)
    if raw:sub(1, 2) == "PK" then return "zip" end
    if raw:sub(1, 8) == "\208\207\17\224\161\177\26\225" then return "doc" end
    local head = raw:sub(1, 1024)
    if head:find("^%s*{\\rtf") or head:find("^\239\187\191{\\rtf") then return "rtf" end
    if raw:sub(1, 4096):find("<[%w_%-]*:?FictionBook") then return "fb2" end
    local low = head:lower()
    if low:find("<html") or low:find("<!doctype html") or low:find("<body") then return "html" end
    return "txt"
end

-- open_zip(path) -> zip object with :list() and :read(name); provided by the caller
function M.convert(path, raw, open_zip)
    local kind = M.sniff(raw)
    local low = path:lower()
    if (kind == "txt" or kind == "html") and (low:find("%.md$") or low:find("%.markdown$")) then kind = "md" end
    local book, err
    if kind == "zip" then
        local z = open_zip(path)
        if not z then return nil, L.t("e_zip_open") end
        local names = z:list() or {}
        local zread = z.read
        function z.read(self, name)
            local d = zread(self, name)
            if not d then error(L.t("e_zip_read", name), 0) end
            return d
        end
        local has = {}
        for _, n in ipairs(names) do has[n] = true end
        if has["word/document.xml"] then
            local img_book = {}
            book = M.from_docx(z:read("word/document.xml"), has["word/styles.xml"] and z:read("word/styles.xml"),
                               has["word/_rels/document.xml.rels"] and z:read("word/_rels/document.xml.rels"),
                               image_loader(z, has, img_book))
            book.images, book.skipped_images = img_book.images, img_book.skipped_images
            local core = has["docProps/core.xml"] and z:read("docProps/core.xml")
            if core then
                local t = core:match("<dc:title>(.-)</dc:title>")
                local a = core:match("<dc:creator>(.-)</dc:creator>")
                if t and t:find("%S") then book.title = strip_tags(t) end
                if a and a:find("%S") then book.authors = { strip_tags(a) } end
            end
        elseif has["content.xml"] and has["mimetype"] then
            local img_book = {}
            book = M.from_odt(z:read("content.xml"), has["styles.xml"] and z:read("styles.xml"), image_loader(z, has, img_book))
            book.images, book.skipped_images = img_book.images, img_book.skipped_images
            local meta = has["meta.xml"] and z:read("meta.xml")
            if meta then
                local t = meta:match("<dc:title>(.-)</dc:title>")
                local a = meta:match("<meta:initial%-creator>(.-)</meta:initial%-creator>")
                if t and t:find("%S") then book.title = strip_tags(t) end
                if a and a:find("%S") then book.authors = { strip_tags(a) } end
            end
        else
            for _, n in ipairs(names) do
                if n:lower():find("%.fb2$") then book = M.from_fb2(z:read(n)) break end
            end
            if not book then
                for _, n in ipairs(names) do
                    if n:lower():find("%.txt$") then book = M.from_text(T.to_utf8(z:read(n))) break end
                end
            end
        end
        z:close()
        if not book then return nil, L.t("e_zip_none") end
    elseif kind == "doc" then
        book, err = M.from_doc(raw)
        if not book then return nil, err end
    elseif kind == "rtf" then
        book = M.from_rtf(raw)
    elseif kind == "fb2" then
        book = M.from_fb2(raw)
    elseif kind == "md" then
        local why = T.binary_reason(raw)
        if why then return nil, L.t("e_binary", L.t(why)) end
        book = M.from_markdown(T.to_utf8(raw))
    elseif kind == "html" then
        book = M.from_html(raw)
        -- a saved server error page ("503 Service Unavailable", "404 Not Found")
        local text = 0
        for _, ch in ipairs(book.chapters or {}) do text = text + #T.strip_tags(ch.html) end
        local t = book.title or ""
        if text < 3000 and (t:find("^%s*[45]%d%d%f[%D]") or t:find("Not Found") or t:find("Service.-Unavailable")
                            or t:find("Forbidden") or t:find("Bad Gateway") or t:find("Too Many Requests")) then
            return nil, L.t("e_errpage", t)
        end
    else
        local why = T.binary_reason(raw)
        if why then return nil, L.t("e_binary", L.t(why)) end
        book = M.from_text(T.to_utf8(raw))
    end
    if not book.chapters or #book.chapters == 0 then return nil, L.t("e_empty") end

    local base = path:match("([^/]+)$"):gsub("%.[^.]+$", ""):gsub("%.fb2$", "")
    local ftitle, fauthor = M.meta_from_filename(base)
    -- A file name without any non-ASCII letters for a Cyrillic book is usually a
    -- transliteration ("vtka-galya-abo..."): prefer the title line from the text.
    local translit = not base:find("[\128-\255]") and book.lang ~= "en"
    if (not book.title or book.title == "") and translit and book.text_title then
        book.title = book.text_title
        if book.text_author and not fauthor then fauthor = book.text_author end
    end
    if not book.title or book.title == "" then book.title = ftitle end
    if (not book.authors or #book.authors == 0) and fauthor then book.authors = { fauthor } end
    book.format = kind
    return book
end

return M
