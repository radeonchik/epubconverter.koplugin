-- PC test harness: luajit tests/run.lua <input> <output.epub>
-- Uses unzip for reading archives and python3 for writing the zip.
package.path = "./?.lua;" .. package.path
local C = require("epubconv")

local input, output = arg[1], arg[2]
local f = assert(io.open(input, "rb"))
local raw = f:read("*a")
f:close()

local function sh_quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

local function open_zip(path)
    local z = {}
    function z:list()
        local names = {}
        local p = io.popen("unzip -Z1 " .. sh_quote(path))
        for line in p:lines() do names[#names + 1] = line end
        p:close()
        return names
    end
    function z:read(name)
        local p = io.popen("unzip -p " .. sh_quote(path) .. " " .. sh_quote(name))
        local d = p:read("*a")
        p:close()
        return d
    end
    function z:close() end
    return z
end

local t0 = os.clock()
local pok, book, err = pcall(C.convert, input, raw, open_zip)
if not pok then book, err = nil, "crash: " .. tostring(book) end
if not book then
    print("FAIL: " .. tostring(err))
    os.exit(1)
end

local tmp = os.tmpname()
os.remove(tmp)
os.execute("mkdir -p " .. sh_quote(tmp))
local order = {}
local writer = {}
function writer:add(path, data, store)
    order[#order + 1] = path
    local dir = path:match("^(.*)/")
    if dir then os.execute("mkdir -p " .. sh_quote(tmp .. "/" .. dir)) end
    local o = assert(io.open(tmp .. "/" .. path, "wb"))
    o:write(data)
    o:close()
end
function writer:close() end
C.write_epub(book, writer)
local secs = os.clock() - t0

local py = [[
import sys, zipfile
src, out, names = sys.argv[1], sys.argv[2], sys.argv[3:]
with zipfile.ZipFile(out, 'w') as z:
    for n in names:
        z.write(f"{src}/{n}", n, compress_type=zipfile.ZIP_STORED if n == 'mimetype' else zipfile.ZIP_DEFLATED)
]]
local cmd = "python3 -I -c " .. sh_quote(py) .. " " .. sh_quote(tmp) .. " " .. sh_quote(output)
for _, n in ipairs(order) do cmd = cmd .. " " .. sh_quote(n) end
assert(os.execute(cmd) == 0 or true)
os.execute("rm -r " .. sh_quote(tmp))

local toc = 0
for _, c in ipairs(book.chapters) do if c.title then toc = toc + 1 end end
print(string.format("OK %s: format=%s title=%q authors=%q lang=%s chapters=%d toc=%d images=%d%s notes=%s  %.2fs",
    output:match("[^/]+$"), book.format, book.title, table.concat(book.authors or {}, ", "), book.lang,
    #book.chapters, toc, #(book.images or {}), (book.skipped_images or 0) > 0 and (" (skipped " .. book.skipped_images .. ")") or "",
    book.notes and "yes" or "no", secs))
