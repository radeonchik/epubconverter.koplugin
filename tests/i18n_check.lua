-- luajit tests/i18n_check.lua : every language has every key, same placeholders, valid UTF-8
package.path = "./?.lua;" .. package.path
local L = require("epubconv_i18n")
local T = require("epubconv_text")
local en = L.strings.en
local function specs(s) local t = {} for x in s:gmatch("%%[%-%d%.]*[sdq%%]") do t[#t + 1] = x end return table.concat(t, " ") end
-- same word as English, and correct
local SAME_OK = { ["pl.folder_custom"] = true, ["id.folder_custom"] = true }
local bad, langs = 0, 0
local function fail(...) bad = bad + 1 print("FAIL", ...) end
for lang, tbl in pairs(L.strings) do
    langs = langs + 1
    for k, v in pairs(en) do
        local tv = tbl[k]
        if not tv then fail(lang, "missing", k)
        else
            if specs(tv) ~= specs(v) then fail(lang, k, "placeholders [" .. specs(tv) .. "] vs [" .. specs(v) .. "]") end
            if not T.is_utf8(tv) then fail(lang, k, "invalid UTF-8") end
            if lang ~= "en" and tv == v and not k:find("^b_") and k ~= "btn_one" and not SAME_OK[lang .. "." .. k] then
                -- identical to English is suspicious except for format names
                if not tv:find("^[%w%s/%.%(%)]+$") then fail(lang, k, "not translated") end
            end
            -- every key of a binary-file reason must exist for the converter
        end
    end
    for k in pairs(tbl) do if not en[k] then fail(lang, "extra key", k) end end
end
-- every key the code uses exists
for _, f in ipairs({ "main.lua", "epubconv.lua", "epubconv_text.lua", "_meta.lua" }) do
    local src = io.open(f):read("*a")
    for k in src:gmatch('[%W]T%("([%w_]+)"') do if not en[k] then fail(f, "unknown key", k) end end
    for k in src:gmatch('L%.t%("([%w_]+)"') do if not en[k] then fail(f, "unknown key", k) end end
    for k in src:gmatch('"(b_[%w_]+)"') do if not en[k] then fail(f, "unknown key", k) end end
end
-- locale resolution
local cases = { { "pt_PT", "pt_PT" }, { "pt_BR", "pt_BR" }, { "pt", "pt_BR" }, { "es_ES", "es" }, { "it_IT", "it" },
    { "ko_KR", "ko" }, { "nl_NL", "nl" }, { "zh_TW", "zh_TW" }, { "zh", "zh_CN" }, { "zh_CN.UTF-8", "zh_CN" },
    { "C", "en" }, { "en_GB", "en" }, { "ru", "ru" }, { "uk", "uk" }, { "ka", "en" }, { "", "en" }, { nil, "en" } }
for _, c in ipairs(cases) do
    local got = L.resolve(c[1])
    if got ~= c[2] then fail("resolve", tostring(c[1]), got, "expected", c[2]) end
end
-- formatting does not throw in any language
for lang in pairs(L.strings) do
    L.set_lang(lang)
    local ok, err = pcall(function()
        L.t("btn_many", 3); L.t("converting_n", 1, 5); L.t("done_q", "x.epub"); L.t("converted_n", 2)
        L.t("help_text", "a", "b", "c"); L.t("e_errpage", "503 % x"); L.t("e_binary", L.t("b_png")); L.t("e_zip_read", "a/b")
    end)
    if not ok then fail(lang, "format error", err) end
end
print(string.format("%d languages, %d keys, %d problems", langs, (function() local n = 0 for _ in pairs(en) do n = n + 1 end return n end)(), bad))
os.exit(bad == 0 and 0 or 1)
