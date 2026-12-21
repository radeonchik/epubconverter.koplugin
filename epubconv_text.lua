-- Text helpers: encodings, escaping, plain-text structure detection.
-- Pure Lua (LuaJIT), no KOReader dependencies, so it can be tested on a PC.
local bit = require("bit")

local T = {}

---------------------------------------------------------------- UTF-8 basics

function T.utf8_char(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + bit.rshift(cp, 6), 0x80 + bit.band(cp, 0x3F))
    elseif cp < 0x10000 then
        return string.char(0xE0 + bit.rshift(cp, 12),
                           0x80 + bit.band(bit.rshift(cp, 6), 0x3F),
                           0x80 + bit.band(cp, 0x3F))
    else
        return string.char(0xF0 + bit.rshift(cp, 18),
                           0x80 + bit.band(bit.rshift(cp, 12), 0x3F),
                           0x80 + bit.band(bit.rshift(cp, 6), 0x3F),
                           0x80 + bit.band(cp, 0x3F))
    end
end
local utf8_char = T.utf8_char

-- Whole-string UTF-8 validation. ASCII runs are skipped with string.find,
-- so this is fast even for multi-megabyte books.
function T.is_utf8(s)
    local i, len = 1, #s
    local byte, find = string.byte, string.find
    while true do
        i = find(s, "[\128-\255]", i)
        if not i then return true end
        local c = byte(s, i)
        local n
        if c >= 0xC2 and c <= 0xDF then n = 1
        elseif c >= 0xE0 and c <= 0xEF then n = 2
        elseif c >= 0xF0 and c <= 0xF4 then n = 3
        else return false end
        if i + n > len then return false end
        for k = 1, n do
            local cc = byte(s, i + k)
            if cc < 0x80 or cc > 0xBF then return false end
        end
        i = i + n + 1
    end
end

-- Number of characters (not bytes) in a UTF-8 string.
function T.ulen(s)
    local _, cont = s:gsub("[\128-\191]", "")
    return #s - cont
end

---------------------------------------------------------------- code pages

local function make_map(high) -- high: table byte(0x80..0xFF) -> codepoint
    local m = {}
    for b = 0x80, 0xFF do
        local cp = high[b]
        m[string.char(b)] = cp and utf8_char(cp) or ""
    end
    return m
end

local cp1251 = {}
local CP1251_80_BF = {
    0x0402,0x0403,0x201A,0x0453,0x201E,0x2026,0x2020,0x2021,0x20AC,0x2030,0x0409,0x2039,0x040A,0x040C,0x040B,0x040F,
    0x0452,0x2018,0x2019,0x201C,0x201D,0x2022,0x2013,0x2014,nil,0x2122,0x0459,0x203A,0x045A,0x045C,0x045B,0x045F,
    0x00A0,0x040E,0x045E,0x0408,0x00A4,0x0490,0x00A6,0x00A7,0x0401,0x00A9,0x0404,0x00AB,0x00AC,0x00AD,0x00AE,0x0407,
    0x00B0,0x00B1,0x0406,0x0456,0x0491,0x00B5,0x00B6,0x00B7,0x0451,0x2116,0x0454,0x00BB,0x0458,0x0405,0x0455,0x0457,
}
for i = 1, 64 do cp1251[0x7F + i] = CP1251_80_BF[i] end
for b = 0xC0, 0xFF do cp1251[b] = 0x0410 + (b - 0xC0) end

local cp1252 = {}
local CP1252_80_9F = {
    0x20AC,nil,0x201A,0x0192,0x201E,0x2026,0x2020,0x2021,0x02C6,0x2030,0x0160,0x2039,0x0152,nil,0x017D,nil,
    nil,0x2018,0x2019,0x201C,0x201D,0x2022,0x2013,0x2014,0x02DC,0x2122,0x0161,0x203A,0x0153,nil,0x017E,0x0178,
}
for i = 1, 32 do cp1252[0x7F + i] = CP1252_80_9F[i] end
for b = 0xA0, 0xFF do cp1252[b] = b end

-- KOI8-U (a superset of KOI8-R for letters): lowercase at 0xC0, uppercase at 0xE0
local koi8 = {}
local koi8_low = "юабцдефгхийклмнопярстужвьызшэщчъ"
do
    local i = 0
    for ch in koi8_low:gmatch("[\208\209][\128-\191]") do
        local cp = (ch:byte(1) - 0xC0) * 64 + (ch:byte(2) - 0x80)
        koi8[0xC0 + i] = cp
        koi8[0xE0 + i] = (cp == 0x0451) and 0x0401 or (cp - 0x20)
        i = i + 1
    end
    koi8[0xA3], koi8[0xB3] = 0x0451, 0x0401 -- ё Ё
    koi8[0xA4], koi8[0xB4] = 0x0454, 0x0404 -- є Є
    koi8[0xA6], koi8[0xB6] = 0x0456, 0x0406 -- і І
    koi8[0xA7], koi8[0xB7] = 0x0457, 0x0407 -- ї Ї
    koi8[0xAD], koi8[0xBD] = 0x0491, 0x0490 -- ґ Ґ
    koi8[0x9A] = 0x00A0
end

local MAPS = { cp1251 = make_map(cp1251), cp1252 = make_map(cp1252), koi8 = make_map(koi8) }
T.CP1252_HIGH = cp1252

function T.decode_8bit(s, cp)
    return (s:gsub("[\128-\255]", MAPS[cp] or MAPS.cp1251))
end

function T.decode_utf16(s, big_endian)
    local out, n = {}, 0
    local byte = string.byte
    local i, len = 1, #s - 1
    while i <= len do
        local a, b = byte(s, i, i + 1)
        local u = big_endian and (a * 256 + b) or (b * 256 + a)
        i = i + 2
        if u >= 0xD800 and u <= 0xDBFF and i <= len then
            local c, d = byte(s, i, i + 1)
            local lo = big_endian and (c * 256 + d) or (d * 256 + c)
            if lo >= 0xDC00 and lo <= 0xDFFF then
                u = 0x10000 + (u - 0xD800) * 0x400 + (lo - 0xDC00)
                i = i + 2
            end
        end
        n = n + 1
        out[n] = u < 0x80 and string.char(u) or utf8_char(u)
        if n >= 4096 then out = { table.concat(out) }; n = 1 end
    end
    return table.concat(out)
end

-- true = big endian, false = little endian, nil = not UTF-16
function T.utf16_parity(s)
    local n = math.min(#s, 4000)
    if n < 8 then return nil end
    local even, odd = 0, 0
    local byte = string.byte
    for i = 1, n - 1, 2 do
        local a, b = byte(s, i, i + 1)
        if a == 0 or a == 4 then even = even + 1 end
        if b == 0 or b == 4 then odd = odd + 1 end
    end
    local pairs_ = math.floor(n / 2)
    if even > pairs_ * 0.6 and odd < pairs_ * 0.1 then return true end
    if odd > pairs_ * 0.6 and even < pairs_ * 0.1 then return false end
    return nil
end

-- Mostly-valid UTF-8 with a few stray bytes: keep the UTF-8, decode the
-- stray bytes as CP1251 (the usual source of such bytes in Cyrillic files).
-- Returns fixed string and number of bad bytes, or nil if it does not look like UTF-8.
function T.repair_utf8(s)
    local out, n, bad, good = {}, 0, 0, 0
    local i, len = 1, #s
    local byte, find, sub = string.byte, string.find, string.sub
    while i <= len do
        local j = find(s, "[\128-\255]", i)
        if not j then n = n + 1; out[n] = sub(s, i); break end
        if j > i then n = n + 1; out[n] = sub(s, i, j - 1) end
        local c = byte(s, j)
        local k = (c >= 0xC2 and c <= 0xDF) and 1 or (c >= 0xE0 and c <= 0xEF) and 2 or (c >= 0xF0 and c <= 0xF4) and 3 or 0
        local ok = k > 0 and j + k <= len
        if ok then
            for m = 1, k do
                local cc = byte(s, j + m)
                if cc < 0x80 or cc > 0xBF then ok = false break end
            end
        end
        if ok then
            n = n + 1; out[n] = sub(s, j, j + k); good = good + 1; i = j + k + 1
        else
            n = n + 1; out[n] = T.decode_8bit(sub(s, j, j), "cp1251"); bad = bad + 1; i = j + 1
        end
    end
    if good < bad * 20 then return nil end
    return table.concat(out), bad
end

-- Single-byte Cyrillic text: CP1251 or KOI8? Russian/Ukrainian prose is mostly
-- lowercase, and lowercase lives at 0xE0-0xFF in CP1251 but 0xC0-0xDF in KOI8.
local function guess_8bit(s)
    local sample = s:sub(1, 200000)
    local _, hi = sample:gsub("[\224-\255]", "")
    local _, mid = sample:gsub("[\192-\223]", "")
    local _, high = sample:gsub("[\128-\255]", "")
    -- Western text has few bytes in 0xC0-0xFF compared to all high bytes
    -- (smart quotes, dashes live in 0x80-0x9F); Cyrillic text is mostly there.
    if hi + mid == 0 or hi + mid < high * 0.5 then return "cp1252" end
    if mid == 0 then return "cp1251" end
    if hi == 0 then return "koi8" end
    -- lowercase dominates: CP1251 lowercase is 0xE0-0xFF, KOI8 lowercase is 0xC0-0xDF
    return hi >= mid and "cp1251" or "koi8"
end

-- Turn raw bytes of unknown encoding into UTF-8. `declared` is an encoding
-- name from an XML/HTML header, if any.
function T.to_utf8(s, declared)
    if s:sub(1, 3) == "\239\187\191" then return s:sub(4) end
    if s:sub(1, 2) == "\255\254" then return T.decode_utf16(s:sub(3), false) end
    if s:sub(1, 2) == "\254\255" then return T.decode_utf16(s:sub(3), true) end
    -- UTF-16 without BOM: the high byte of almost every character is 0x00
    -- (Latin, digits, spaces) or 0x04 (Cyrillic), always at the same parity.
    local be = T.utf16_parity(s)
    if be ~= nil then return T.decode_utf16(s, be) end
    declared = declared and declared:lower():gsub("[_%s]", "-")
    if declared and (declared:find("1251") or declared:find("cp1251")) then return T.decode_8bit(s, "cp1251") end
    if declared and declared:find("koi8") then return T.decode_8bit(s, "koi8") end
    if declared and (declared:find("1252") or declared:find("8859%-1") or declared == "latin1") then
        return T.decode_8bit(s, "cp1252")
    end
    if T.is_utf8(s) then return s end
    local fixed = T.repair_utf8(s)
    if fixed then return fixed end
    return T.decode_8bit(s, guess_8bit(s))
end

-- Not a text file? Returns a reason or nil.
local MAGIC = {
    { "^\137PNG", "картинка PNG" }, { "^\255\216\255", "картинка JPEG" }, { "^GIF8", "картинка GIF" },
    { "^%%PDF", "PDF (его KOReader открывает и так)" }, { "^AT&TFORM", "DjVu (его KOReader открывает и так)" },
    { "^Rar!", "архив RAR" }, { "^7z\188\175", "архив 7z" }, { "^\127ELF", "программа" }, { "^MZ", "программа Windows" },
    { "^ID3", "аудиофайл" }, { "^OggS", "аудиофайл" }, { "^RIFF", "аудио/видеофайл" }, { "^BOOKMOBI", "MOBI" },
    { "^\031\139", "архив gzip" },
}
function T.binary_reason(s)
    for _, m in ipairs(MAGIC) do
        if s:find(m[1]) then return m[2] end
    end
    if s:sub(61, 68) == "BOOKMOBI" then return "MOBI/AZW (KOReader открывает его и так)" end
    if T.utf16_parity(s) ~= nil or s:sub(1, 2) == "\255\254" or s:sub(1, 2) == "\254\255" then return nil end
    local sample = s:sub(1, 65536)
    local _, ctl = sample:gsub("[%z\1-\8\14-\26\28-\31\127]", "")
    if #sample > 0 and ctl > #sample * 0.02 then return "двоичные данные, а не текст" end
    return nil
end

---------------------------------------------------------------- escaping

local XML_ESC = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }
function T.esc(s)
    return (s:gsub('[&<>"]', XML_ESC))
end

-- Characters that are not allowed in XML 1.0 at all.
function T.strip_ctl(s)
    return (s:gsub("[%z\1-\8\11\12\14-\31]", ""))
end

local NAMED = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160" }
function T.unescape(s)
    return (s:gsub("&(#?[xX]?)(%w+);", function(kind, v)
        if kind == "" then return NAMED[v] end
        local cp = (kind == "#") and tonumber(v) or tonumber(v, 16)
        if cp and cp > 0 and cp < 0x110000 then return utf8_char(cp) end
    end))
end

-- Markup/XML fragment -> plain text (entities decoded; caller escapes again).
function T.strip_tags(s)
    s = s:gsub("<[^>]*>", " ")
    return (T.unescape(s):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

---------------------------------------------------------------- Cyrillic-aware lowercase

local LOWER = {}
for cp = 0x0410, 0x042F do LOWER[utf8_char(cp)] = utf8_char(cp + 0x20) end
for cp = 0x0400, 0x040F do LOWER[utf8_char(cp)] = utf8_char(cp + 0x50) end
LOWER[utf8_char(0x0490)] = utf8_char(0x0491)
function T.lower(s)
    return (s:lower():gsub("[\208\210][\128-\191]", LOWER))
end

-- Language guess for hyphenation: Ukrainian letters vs Russian-only letters.
function T.guess_lang(s)
    local sample = T.lower(s:sub(1, 300000))
    local _, cyr = sample:gsub("[\208\209][\128-\191]", "")
    local _, lat = sample:gsub("%a", "")
    if cyr < lat then return "en" end
    local uk_count = select(2, sample:gsub("і", "")) + select(2, sample:gsub("ї", "")) +
                     select(2, sample:gsub("є", "")) + select(2, sample:gsub("ґ", ""))
    local ru_count = select(2, sample:gsub("ы", "")) + select(2, sample:gsub("э", "")) +
                     select(2, sample:gsub("ъ", "")) + select(2, sample:gsub("ё", ""))
    return uk_count > ru_count and "uk" or "ru"
end

---------------------------------------------------------------- plain text structure

local HEADING_WORDS = {
    "глава", "розділ", "роздiл", "часть", "частина", "книга", "пролог", "эпилог", "епілог",
    "предисловие", "передмова", "послесловие", "післямова", "вступ", "введение", "вместо предисловия",
    "chapter", "part", "book", "prologue", "epilogue", "preface", "introduction", "contents",
}

local ROMAN = "^[IVXLCDM]+$"

-- Is a (single-line) paragraph a chapter heading?
function T.is_heading(line)
    local len = T.ulen(line)
    if len == 0 or len > 70 or line:find(",") then return false end
    local ends_punct = line:find("[,;:!%?…]%s*$") or line:find("[^%dIVXLCDM]%.%s*$")
    local low = T.lower(line)
    for _, w in ipairs(HEADING_WORDS) do
        if low:sub(1, #w) == w then
            local rest = low:sub(#w + 1)
            if rest == "" then return true end
            if rest:find("^[%s%.:%-]*[%divxlcdm]+[%.:%s]*$") then return true end
            if rest:find("^[%s%.:%-]") and not ends_punct and len <= 50 then return true end
        end
    end
    local bare = line:gsub("[%.%s]", "")
    if #bare <= 8 and bare:find(ROMAN) then return true end
    if #bare <= 3 and bare:find("^%d+$") then return true end
    return false
end

-- "ПРИ ОТЪЕЗДЕ ИЗ АББАТСТВА": a line without lowercase letters (poem titles in collections)
function T.is_caps_title(line)
    if T.ulen(line) > 60 then return false end
    if line:find("%l") or line:find("\208[\176-\191]") or line:find("\209[\128-\159]") or line:find("\210\145") then
        return false
    end
    local _, letters = line:gsub("[\208\209][\128-\191]", "")
    local _, latin = line:gsub("%u", "")
    return letters + latin >= 4
end

function T.is_scene_break(line)
    return line:find("^[%*%s]+$") and line:find("%*") or line:find("^[%-–—~#=_%s]+$") and #line >= 3
end

local function percentile(sorted, p)
    if #sorted == 0 then return 0 end
    return sorted[math.max(1, math.floor(#sorted * p))]
end

-- Split plain text into a list of blocks: {kind="p"|"h"|"scene"|"v"|"gap", text=...}
-- Handles three common TXT layouts:
--   * one paragraph per line (modern),
--   * hard-wrapped lines (lib.ru style), paragraphs marked by indent or blank lines,
--   * verse (short lines, stanzas separated by blank lines).
function T.text_blocks(text)
    text = T.strip_ctl(text:gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("\t", "    "))
    local lines = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line:gsub("%s+$", "")
    end

    local lens, indented, nonempty, blank, punct_end = {}, 0, 0, 0, 0
    for _, l in ipairs(lines) do
        if not l:find("%S") then
            blank = blank + 1
        else
            nonempty = nonempty + 1
            if l:find("[%.!%?…]%s*[»\"”]?$") then punct_end = punct_end + 1 end
            lens[#lens + 1] = T.ulen((l:gsub("^%s+", "")))
            if l:find("^%s%s+%S") then indented = indented + 1 end
        end
    end
    table.sort(lens)
    local p90, median = percentile(lens, 0.9), percentile(lens, 0.5)
    local long = 0
    for _, n in ipairs(lens) do if n >= p90 * 0.75 then long = long + 1 end end
    -- hard-wrapped prose: similar line lengths AND many lines ending mid-sentence
    local hard_wrapped = p90 >= 55 and p90 <= 110 and long >= nonempty * 0.55 and punct_end < nonempty * 0.6
    local indent_marks = indented >= nonempty * 0.05
    -- verse: short lines, stanza gaps, most lines not ending a sentence
    local verse = not hard_wrapped and median > 0 and median < 45 and p90 < 60
        and blank >= nonempty * 0.08 and punct_end < nonempty * 0.5

    local blocks, buf = {}, {}
    local function flush()
        if #buf == 0 then return end
        local s = table.concat(buf, " "):gsub("%s+", " "):gsub("^ ", "")
        buf = {}
        if s == "" then return end
        if T.is_scene_break(s) then
            blocks[#blocks + 1] = { kind = "scene", text = "* * *" }
        elseif T.is_heading(s) or (verse and T.is_caps_title(s)) then
            blocks[#blocks + 1] = { kind = "h", text = s }
        else
            blocks[#blocks + 1] = { kind = verse and "v" or "p", text = s }
        end
    end

    for _, l in ipairs(lines) do
        if not l:find("%S") then
            flush()
            if verse and blocks[#blocks] and blocks[#blocks].kind ~= "gap" then
                blocks[#blocks + 1] = { kind = "gap" }
            end
        elseif hard_wrapped then
            local starts_new = indent_marks and l:find("^%s%s+%S")
            local prev = buf[#buf]
            if starts_new then
                flush()
            elseif prev and T.ulen(prev) < p90 * 0.6 and prev:find("[%.!%?…»\"”:]%s*$") then
                flush()
            end
            buf[#buf + 1] = l
        else
            flush()
            buf[1] = l
            flush()
        end
    end
    flush()
    return blocks
end

return T
