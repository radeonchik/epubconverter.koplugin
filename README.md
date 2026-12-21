# epubconverter.koplugin

KOReader plugin: long-press a file → «В EPUB». Converts TXT, FB2, FB2.ZIP, RTF,
DOC (Word 97–2003 and Word 6/95), DOCX, ODT (with pictures), HTML into EPUB 2 with chapters,
nested table of contents, cover, FB2 notes, language metadata (ru/uk/en
hyphenation) and a title page. Encoding is detected (UTF-8, UTF-16, CP1251,
KOI8-R/U); the real format is sniffed from content, not the extension.

Interface languages (follows KOReader's language, English otherwise):
English, Русский, Українська, Español, Français, Português (BR, PT), Deutsch,
Italiano, Polski, Nederlands, Türkçe, العربية, فارسی, हिन्दी, বাংলা,
Bahasa Indonesia, Tiếng Việt, 简体中文, 繁體中文, 日本語, 한국어.
To add one, copy the `en` block in `epubconv_i18n.lua` and run
`luajit tests/i18n_check.lua`.

Files: `main.lua` (KOReader UI), `epubconv.lua` (parsers + EPUB writer),
`epubconv_text.lua` (encodings, plain-text structure), `epubconv_i18n.lua`
(translations). These four plus `_meta.lua` go to the device.

Tests (PC, LuaJIT): `luajit tests/run.lua book.fb2 out.epub`,
`luajit tests/ui_smoke.lua <dir>` (main.lua with stubbed KOReader),
`python3 -I tests/edgecases.py <workdir> [epubcheck.jar]` (60 odd inputs).
Validate with epubcheck.
