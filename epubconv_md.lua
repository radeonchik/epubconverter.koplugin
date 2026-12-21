--[[
Markdown -> blocks for epubconv.lua.

Covers what notes and READMEs use: ATX and underlined headings, paragraphs,
**bold**, *italic*, ~~strike~~, `code`, fenced and indented code, quotes,
nested lists (with [ ] / [x] tasks), tables, rules, links (inline,
reference, <autolinks>), YAML front matter (title, author). Raw HTML is
dropped, except <br>; pictures leave their alt text.

    local blocks, meta = MD.parse(text)
    -- blocks: { kind = "h", level, html, text } | { kind = "raw", html }
    -- meta:   { title = ?, author = ? }
]]
local T = require("epubconv_text")
local esc, strip_tags = T.esc, T.strip_tags

local MD = {}

local function is_blank(l) return not l:find("%S") end

local function indent_of(l)
    local sp = l:match("^[ \t]*")
    return #(sp:gsub("\t", "    "))
end

-- drop up to n columns of leading indentation
local function dedent(l, n)
    local col, i = 0, 1
    while col < n do
        local c = l:sub(i, i)
        if c == " " then col = col + 1
        elseif c == "\t" then col = col + 4
        else break end
        i = i + 1
    end
    return l:sub(i)
end

local function is_rule(l)
    local t = l:gsub("%s", "")
    return #t >= 3 and (t:match("^%-+$") or t:match("^%*+$") or t:match("^_+$")) ~= nil
end

local function atx(l)
    local hashes, text = l:match("^ ? ? ?(#+)%s+(.-)%s*$")
    if not hashes then hashes = l:match("^ ? ? ?(#+)%s*$") text = "" end
    if not hashes or #hashes > 6 then return nil end
    text = text:gsub("%s+#+$", ""):gsub("^#+$", "")
    return #hashes, text
end

-- list marker: { indent, ordered, width (columns before the content), rest }
local function list_item(l)
    local ind, mark, sp, rest = l:match("^([ \t]*)([-*+])([ \t]+)(.*)$")
    if not ind then
        ind, mark, sp = l:match("^([ \t]*)([-*+])()$")
        if ind then sp, rest = "", "" end
    end
    if ind then
        local i = indent_of(ind)
        return { indent = i, ordered = false, mark = mark, width = i + 1 + math.min(#sp, 4), rest = rest }
    end
    local num, delim
    ind, num, delim, sp, rest = l:match("^([ \t]*)(%d+)([.)])([ \t]+)(.*)$")
    if ind and #num <= 9 then
        local i = indent_of(ind)
        return { indent = i, ordered = true, mark = delim, width = i + #num + 1 + math.min(#sp, 4), rest = rest }
    end
end

local function fence_of(l)
    local ind, f = l:match("^( ? ? ?)(```+)")
    if not f then ind, f = l:match("^( ? ? ?)(~~~+)") end
    return f
end

local function split_row(l)
    l = l:gsub("\\|", "\1"):gsub("^%s*|", ""):gsub("|%s*$", "")
    local cells = {}
    for c in (l .. "|"):gmatch("(.-)|") do cells[#cells + 1] = (c:gsub("\1", "|"):gsub("^%s+", ""):gsub("%s+$", "")) end
    return cells
end

local function is_table_delim(l)
    if not l:find("-", 1, true) then return false end
    local cells = split_row(l)
    if #cells == 0 then return false end
    for _, c in ipairs(cells) do
        if not c:match("^:?%-+:?$") then return false end
    end
    return true
end

local SAFE_URL = { http = true, https = true, mailto = true }
local function safe_url(u)
    local scheme = u:match("^(%a[%w+.-]*):")
    return scheme and SAFE_URL[scheme:lower()] or false
end

---------------------------------------------------------------- inline

local function inline(s, refs)
    local keep = {}
    local function stash(html)
        keep[#keep + 1] = html
        return "\1" .. #keep .. "\2"
    end
    local br = stash("<br/>")
    -- hard line breaks: two spaces or a backslash at the end of a line
    s = s:gsub("  +\n", br):gsub("\\\n", br)
    -- code spans first: nothing inside them is markup
    s = s:gsub("(`+)(.-)%1", function(_, code)
        if code == "" then return nil end
        code = code:gsub("\n", " "):gsub("^ (.*%S.*) $", "%1")
        return stash("<code>" .. esc(code) .. "</code>")
    end)
    s = s:gsub("\\(%p)", function(c) return stash(esc(c)) end)
    -- <https://...> autolinks, then any other raw HTML tag goes away
    s = s:gsub("<((%a[%w+.-]*):[^%s<>]+)>", function(u)
        if not safe_url(u) then return nil end
        return stash('<a href="' .. esc(u) .. '">' .. esc(u) .. "</a>")
    end)
    s = s:gsub("<[bB][rR]%s*/?>", br)
    s = s:gsub("</?%a[%w-]*%f[%s/>][^<>]*>", "")
    -- pictures leave their alt text
    s = s:gsub("!%[([^%]]*)%]%b()", function(alt)
        return alt:find("%S") and stash("<em>[") .. alt .. stash("]</em>") or ""
    end)
    s = s:gsub("!%[([^%]]*)%]%[[^%]]*%]", function(alt)
        return alt:find("%S") and stash("<em>[") .. alt .. stash("]</em>") or ""
    end)
    local function link(text, url)
        url = url and url:gsub("^<", ""):gsub(">$", "")
        if url and safe_url(url) then
            return stash('<a href="' .. esc(url) .. '">') .. text .. stash("</a>")
        end
        return text
    end
    s = s:gsub("%[([^%]]+)%](%b())", function(text, paren)
        local url = paren:sub(2, -2):match("^%s*(%S+)")
        return link(text, url)
    end)
    s = s:gsub("%[([^%]]+)%]%[([^%]]*)%]", function(text, id)
        local url = refs[(id ~= "" and id or text):lower()]
        if not url then return nil end
        return link(text, url)
    end)
    s = esc(s)
    s = " " .. s .. " "
    s = s:gsub("%*%*%*(%S.-)%*%*%*", "<strong><em>%1</em></strong>")
    s = s:gsub("%*%*(%S.-)%*%*", "<strong>%1</strong>")
    for _ = 1, 2 do s = s:gsub("([^%w_])__(%S.-)__([^%w_])", "%1<strong>%2</strong>%3") end
    s = s:gsub("%*([^%s*][^*]-)%*", "<em>%1</em>")
    for _ = 1, 2 do s = s:gsub("([^%w_])_([^%s_][^_]-)_([^%w_])", "%1<em>%2</em>%3") end
    s = s:gsub("~~(%S.-)~~", "<del>%1</del>")
    s = s:sub(2, -2):gsub("\n", " ")
    for _ = 1, 3 do
        local n
        s, n = s:gsub("\1(%d+)\2", function(i) return keep[tonumber(i)] end)
        if n == 0 then break end
    end
    return s
end

---------------------------------------------------------------- blocks

local parse_lines

-- tight: list item without blank lines, its paragraphs need no <p>
local function render(blocks, tight)
    local out, prev_p = {}, false
    for _, b in ipairs(blocks) do
        if b.kind == "p" and tight then
            out[#out + 1] = (prev_p and "<br/>" or "") .. b.html
        elseif b.kind == "p" then
            out[#out + 1] = '<p class="md">' .. b.html .. "</p>"
        elseif b.kind == "h" then
            out[#out + 1] = '<p class="md"><strong>' .. b.html .. "</strong></p>"
        else
            out[#out + 1] = b.html
        end
        prev_p = b.kind == "p"
    end
    return table.concat(out)
end

local function starts_block(l)
    return is_rule(l) or atx(l) or l:match("^%s*>") or fence_of(l) or list_item(l)
end

local function parse_list(lines, i, refs, depth)
    local first = list_item(lines[i])
    local ordered, base, mark = first.ordered, first.indent, first.mark
    local items, cur = {}, nil
    local loose, prev_blank = false, false
    while i <= #lines do
        local l = lines[i]
        local it = list_item(l)
        if it and not is_rule(l) and it.indent <= base + 1 and (not cur or it.indent < cur.width) then
            if it.ordered ~= ordered or it.mark ~= mark then break end   -- "-" then "*": a new list
            if cur and prev_blank then loose = true end
            cur = { width = it.width, lines = { it.rest } }
            items[#items + 1] = cur
            prev_blank = false
        elseif is_blank(l) then
            cur.lines[#cur.lines + 1] = ""
            prev_blank = true
        elseif indent_of(l) >= cur.width then
            if prev_blank then
                -- a blank line between blocks of one item makes the list loose,
                -- unless it only separates a nested list
                if not list_item(dedent(l, cur.width)) then loose = true end
            end
            cur.lines[#cur.lines + 1] = dedent(l, cur.width)
            prev_blank = false
        elseif not prev_blank and not starts_block(l) then
            cur.lines[#cur.lines + 1] = (l:gsub("^%s+", ""))     -- lazy continuation
        else
            break
        end
        i = i + 1
    end
    local tag = ordered and "ol" or "ul"
    local out = { "<" .. tag .. ">" }
    for _, item in ipairs(items) do
        while item.lines[#item.lines] == "" do item.lines[#item.lines] = nil end
        local check
        local head = item.lines[1] or ""
        local box, rest = head:match("^%[([ xX])%]%s+(.*)$")
        if box then
            item.lines[1] = rest
            check = box == " " and "☐ " or "☑ "
        end
        local html = render(parse_lines(item.lines, refs, depth + 1), not loose)
        out[#out + 1] = "<li>" .. (check or "") .. html .. "</li>"
    end
    out[#out + 1] = "</" .. tag .. ">"
    return table.concat(out), i
end

function parse_lines(lines, refs, depth)
    local blocks, para = {}, nil
    local function add(kind, html, extra)
        local b = extra or {}
        b.kind, b.html = kind, html
        blocks[#blocks + 1] = b
    end
    local function flush()
        if para then
            local html = inline(table.concat(para, "\n"), refs):gsub("^%s+", ""):gsub("%s+$", "")
            if strip_tags(html):find("%S") then add("p", html) end
            para = nil
        end
    end
    local i = 1
    while i <= #lines do
        local l = lines[i]
        local fence = fence_of(l)
        local level, htext = atx(l)
        if is_blank(l) then
            flush()
            i = i + 1
        elseif fence then
            flush()
            local mark, code = fence:sub(1, 1), {}
            local ind = indent_of(l)
            i = i + 1
            while i <= #lines do
                local close = lines[i]:match("^ ? ? ?([`~]+)%s*$")
                if close and close:sub(1, 1) == mark and #close >= #fence then i = i + 1 break end
                code[#code + 1] = dedent(lines[i], ind)
                i = i + 1
            end
            add("raw", "<pre><code>" .. esc(table.concat(code, "\n")) .. "</code></pre>")
        elseif para and #para > 0 and l:match("^ ? ? ?=+%s*$") then
            local html = inline(table.concat(para, "\n"), refs)
            para = nil
            add("h", html, { level = 1, text = strip_tags(html) })
            i = i + 1
        elseif para and #para > 0 and l:match("^ ? ? ?%-+%s*$") then
            local html = inline(table.concat(para, "\n"), refs)
            para = nil
            add("h", html, { level = 2, text = strip_tags(html) })
            i = i + 1
        elseif is_rule(l) then
            flush()
            add("raw", '<p class="scene">* * *</p>')
            i = i + 1
        elseif level then
            flush()
            local html = inline(htext, refs)
            if strip_tags(html):find("%S") then add("h", html, { level = level, text = strip_tags(html) }) end
            i = i + 1
        elseif l:match("^ ? ? ?>") then
            flush()
            local quoted = {}
            while i <= #lines do
                local q = lines[i]
                if q:match("^ ? ? ?>") then
                    quoted[#quoted + 1] = q:gsub("^ ? ? ?> ?", "")
                elseif not is_blank(q) and #quoted > 0 and not is_blank(quoted[#quoted]) and not starts_block(q) then
                    quoted[#quoted + 1] = q                           -- lazy continuation
                else
                    break
                end
                i = i + 1
            end
            add("raw", "<blockquote>" .. render(parse_lines(quoted, refs, depth + 1)) .. "</blockquote>")
        elseif list_item(l) and (not para or not list_item(l).ordered or l:match("^%s*1[.)]")) then
            flush()
            local html
            html, i = parse_list(lines, i, refs, depth)
            add("raw", html)
        elseif not para and indent_of(l) >= 4 then
            local code = {}
            while i <= #lines and (is_blank(lines[i]) or indent_of(lines[i]) >= 4) do
                code[#code + 1] = dedent(lines[i], 4)
                i = i + 1
            end
            while code[#code] and is_blank(code[#code]) do code[#code] = nil end
            add("raw", "<pre><code>" .. esc(table.concat(code, "\n")) .. "</code></pre>")
        elseif l:find("|", 1, true) and lines[i + 1] and is_table_delim(lines[i + 1])
               and #split_row(l) == #split_row(lines[i + 1]) then
            flush()
            local rows = { "<table>" }
            local head = split_row(l)
            local cells = {}
            for _, c in ipairs(head) do cells[#cells + 1] = "<th>" .. inline(c, refs) .. "</th>" end
            rows[#rows + 1] = "<tr>" .. table.concat(cells) .. "</tr>"
            i = i + 2
            while i <= #lines and not is_blank(lines[i]) and lines[i]:find("|", 1, true) do
                cells = {}
                local row = split_row(lines[i])
                for k = 1, #head do cells[#cells + 1] = "<td>" .. inline(row[k] or "", refs) .. "</td>" end
                rows[#rows + 1] = "<tr>" .. table.concat(cells) .. "</tr>"
                i = i + 1
            end
            rows[#rows + 1] = "</table>"
            add("raw", table.concat(rows))
        else
            para = para or {}
            para[#para + 1] = (l:gsub("^%s+", ""))
            i = i + 1
        end
    end
    flush()
    return blocks
end

-- YAML front matter at the very top: "---" ... "---"
local function front_matter(lines)
    if not (lines[1] and lines[1]:match("^%-%-%-%s*$")) then return {}, 1 end
    local meta = {}
    for i = 2, math.min(#lines, 80) do
        local l = lines[i]
        if l:match("^%-%-%-%s*$") or l:match("^%.%.%.%s*$") then return meta, i + 1 end
        local k, v = l:match("^([%w_-]+)%s*:%s*(.-)%s*$")
        if k then
            v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
            k = k:lower()
            if v ~= "" and (k == "title" or k == "author") then meta[k] = v end
        elseif not is_blank(l) and not l:match("^%s") and not l:match("^%s*%-") then
            return {}, 1                      -- not YAML after all
        end
    end
    return {}, 1
end

function MD.parse(text)
    text = text:gsub("\r\n?", "\n"):gsub("<!%-%-.-%-%->", "")
    local lines = {}
    for l in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = l end
    local meta, start = front_matter(lines)
    -- reference definitions: [id]: url
    local refs, body, in_code = {}, {}, nil
    for i = start, #lines do
        local l = lines[i]
        local f = fence_of(l)
        if f then in_code = not in_code end
        local id, url = l:match("^ ? ? ?%[([^%]]+)%]:%s*<?([^%s>]+)>?")
        if id and not in_code then
            refs[id:lower()] = url
        else
            body[#body + 1] = l
        end
    end
    return parse_lines(body, refs, 0), meta
end

return MD
