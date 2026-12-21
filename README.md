# epubconverter.koplugin

KOReader plugin: long-press a file → «В EPUB». Converts TXT, FB2, FB2.ZIP, RTF,
DOC (Word 97–2003 and Word 6/95), DOCX, ODT (with pictures), HTML into EPUB 2 with chapters,
nested table of contents, cover, FB2 notes, language metadata (ru/uk/en
hyphenation) and a title page. Encoding is detected (UTF-8, UTF-16, CP1251,
KOI8-R/U); the real format is sniffed from content, not the extension.

Files: `main.lua` (KOReader UI), `epubconv.lua` (parsers + EPUB writer),
`epubconv_text.lua` (encodings, plain-text structure). Only these three plus
`_meta.lua` go to the device.

Tests (PC, LuaJIT): `luajit tests/run.lua book.fb2 out.epub`,
`luajit tests/ui_smoke.lua <dir>` (main.lua with stubbed KOReader),
`python3 -I tests/edgecases.py <workdir> [epubcheck.jar]` (60 odd inputs).
Validate with epubcheck.
