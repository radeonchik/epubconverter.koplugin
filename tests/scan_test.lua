-- luajit tests/scan_test.lua [real_dir]   (synthetic tree always; real dir is listed only)
package.path = "./?.lua;./tests/?.lua;" .. package.path
local Scan = require("epubconv_scan")
local fs = require("fs_shim")
local function q(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local root = os.tmpname() os.remove(root)
local book = string.rep("Текст книги. ", 200)
local function put(rel, data)
    local p = root .. "/" .. rel
    os.execute("mkdir -p " .. q(p:match("^(.*)/")))
    local f = assert(io.open(p, "wb")) f:write(data or book) f:close()
end
put("a.txt"); put("Б книга.FB2"); put("sub/deep/x/c.docx"); put("sub/d.odt"); put("story.rtf"); put("page.html")
put("Книга - Автор.fb2.zip"); put("old.DOC")
put("done.txt"); put("done.epub")               -- converted already
put("done2.fb2"); put("done2.fb2.epub")         -- other tool's naming
put("Backup/orig.txt")                          -- our own backups
put("._a.txt")                                  -- macOS leftovers
put(".hidden/h.txt"); put("book.sdr/notes.txt") -- hidden, KOReader sidecar
put("koreader/help.html"); put("system/x.txt"); put("fonts/readme2.txt")
put("README.txt"); put("LICENSE.txt")           -- software files
put("tiny.txt", "short")                        -- < 1 KB
put("image.png"); put("book.epub"); put("book.pdf")
put("declined.txt")
os.execute("ln -s " .. q(root) .. " " .. q(root .. "/sub/loop"))   -- symlink loop

local found = Scan.find(root, fs, { skip = { [root .. "/declined.txt"] = true } })
local got = {}
for _, p in ipairs(found) do got[#got + 1] = p:sub(#root + 2) end
local expect = { "a.txt", "old.DOC", "page.html", "story.rtf", "sub/d.odt", "sub/deep/x/c.docx", "Б книга.FB2", "Книга - Автор.fb2.zip" }
table.sort(expect, function(a, b) return a:lower() < b:lower() end)
local ok = table.concat(got, "\n") == table.concat(expect, "\n")
print(ok and "PASS synthetic tree (" .. #got .. " files)" or "FAIL synthetic tree\n got:\n  " .. table.concat(got, "\n  ") .. "\n expected:\n  " .. table.concat(expect, "\n  "))
local all = Scan.find(root, fs)
print(#all == #expect + 1 and "PASS without skip list" or "FAIL without skip list: " .. #all)
print(#Scan.find(root .. "/nonexistent", fs) == 0 and "PASS missing folder" or "FAIL missing folder")
local only = Scan.find(root, fs, { formats = { fb2 = true, docx = true } })
local names = {}
for _, p in ipairs(only) do names[#names + 1] = p:match("[^/]+$") end
local fok = table.concat(names, "|") == "c.docx|Б книга.FB2|Книга - Автор.fb2.zip"
print(fok and "PASS format filter" or "FAIL format filter: " .. table.concat(names, "|"))
ok = ok and fok
print(#Scan.find(root, fs, { formats = {} }) == 0 and "PASS no formats -> nothing" or "FAIL no formats")

-- Backup folders: only originals whose EPUB is still next to the folder
local b = os.tmpname() os.remove(b)
local function bput(rel) local p = b .. "/" .. rel os.execute("mkdir -p " .. q(p:match("^(.*)/"))) local f = io.open(p, "wb") f:write("x") f:close() end
bput("A.epub"); bput("Backup/A.txt")                        -- ours
bput("B (2).epub"); bput("Backup/B.docx")                   -- epub got " (2)"
bput("C.epub"); bput("Backup/C (2).rtf")                    -- backup got " (2)"
bput("D.epub"); bput("Backup/D.fb2.zip")                    -- double extension
bput("Backup/E.txt")                                        -- its EPUB was deleted: keep
bput("F.epub"); bput("Backup/F.jpg")                        -- not a format we convert
bput("Backup/photos/A.txt")                                 -- in a subfolder of Backup
bput("Backup/.A.txt")                                       -- hidden
bput("sub/G.epub"); bput("sub/Backup/G.odt")                -- deeper
bput("sub/backup/A.txt")                                    -- "backup" is not our folder name
bput("other/Backup/A.txt")                                  -- A.epub is not next to this one
os.execute("ln -s " .. q(b .. "/A.epub") .. " " .. q(b .. "/sub/A.epub"))
os.execute("ln -s " .. q(b .. "/Backup/A.txt") .. " " .. q(b .. "/sub/Backup/A.txt"))   -- symlink: never delete
local bk, total = Scan.find_backups({ b }, fs)
local bn = {}
for _, x in ipairs(bk) do bn[#bn + 1] = x.path:sub(#b + 2) end
local bexp = "Backup/A.txt|Backup/B.docx|Backup/C (2).rtf|Backup/D.fb2.zip|sub/Backup/G.odt"
local bok = table.concat(bn, "|") == bexp and total == 5 and bk[1].time and bk[1].time > 0
print(bok and "PASS backup originals (" .. #bk .. ")" or "FAIL backup originals: " .. table.concat(bn, "|") .. " total=" .. tostring(total))
ok = ok and bok
local bk2 = Scan.find_backups({ b, b .. "/sub" }, fs)
print(#bk2 == #bk and "PASS overlapping roots counted once" or "FAIL overlapping roots: " .. #bk2)
os.execute("rm -rf " .. q(b))
os.execute("rm -rf " .. q(root))
if arg[1] then
    local t0 = os.clock()
    local real, cut = Scan.find(arg[1], fs)
    print(string.format("\n%s: %d candidates%s", arg[1], #real, cut and " (truncated)" or ""))
    for _, p in ipairs(real) do print("  " .. p:sub(#arg[1] + 2)) end
end
os.exit(ok and 0 or 1)
