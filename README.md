# EPUB Converter for KOReader

Turn TXT, FB2, DOC, DOCX, ODT, RTF and HTML books into proper EPUB right on
your e-reader. Long-press a file in [KOReader](https://koreader.rocks) and tap
**To EPUB**.

KOReader can open plain text and Word files, but they read poorly. You get no
chapters and no table of contents, the encoding is often wrong, lines break in
the middle of sentences, and hyphenation is off. This plugin rebuilds the book
with real structure and writes a standard EPUB next to the original.

## Features

| Source | What ends up in the EPUB |
|---|---|
| **TXT** | Chapters found by their headings (*Chapter 1*, *Part II*, *Глава*, *Розділ*, Roman numerals…) and listed in the table of contents. Hard-wrapped lines are joined back into paragraphs, poems keep their line breaks, and `* * *` scene breaks are kept. |
| **FB2**, **FB2.ZIP** | Title, authors, annotation, cover, images, footnotes with working links, nested parts and chapters, poems, epigraphs, citations, tables. |
| **DOCX** | Headings become chapters (style names in any language, outline levels), plus bold, italic, pictures and text boxes. Tracked deletions and field codes are left out. |
| **ODT** | Headings, bold and italic, pictures with their captions. |
| **DOC** (Word 97–2003, Word 6/95) | Text and chapters. Bold and italic are not kept. |
| **RTF** | Bold, italic, Unicode, Windows code pages. |
| **HTML**, **XHTML** | Messy markup is cleaned up and the book is split at the top heading level. |

Also:

- **Encoding is detected automatically.** Supported: UTF-8 (including files
  with a few broken bytes), UTF-16 with or without BOM, Windows-1251,
  KOI8-R/U and Windows-1252.
- **The format is detected from the file's content, not its extension.** A
  `.doc` that is really RTF or HTML still converts. A picture, PDF or archive
  renamed to `.txt` is refused with a clear message, and so is a saved
  "503 Service Unavailable" page.
- **Language and metadata.** The book language (English, Russian or
  Ukrainian) is detected so KOReader hyphenates correctly. The title and author
  come from the document metadata, or from a file name like
  `Title - Author.txt`.
- **The output is valid EPUB 2.** Every book in the test suite passes
  [epubcheck](https://github.com/w3c/epubcheck) with zero errors. Each book
  gets a title page and a nested table of contents.
- **Batch conversion.** Select several files and convert them in one go.
- **Your files are safe.** Nothing is ever overwritten: an existing `Book.epub`
  makes the new file `Book (2).epub`. The EPUB is written to a temporary file
  first and renamed only when it is complete. By default the original moves to
  a `Backup` folder next to it; you can turn this off.
- **The interface is translated into 22 languages** and follows KOReader's
  language setting. See [Translations](#translations).

## Installation

1. Download `epubconverter.koplugin.zip` from the
   [latest release](../../releases/latest) and unzip it. You get a folder
   called `epubconverter.koplugin`.
2. Copy that folder into KOReader's `plugins` folder:

   | Device | Folder |
   |---|---|
   | Kindle | `koreader/plugins/` |
   | Kobo | `.adds/koreader/plugins/` |
   | PocketBook | `applications/koreader/plugins/` |
   | Android | `koreader/plugins/` in internal storage |
   | Linux desktop | `~/.config/koreader/plugins/` |

3. Restart KOReader.

To update, replace the folder's files and restart KOReader.

## Usage

- **One file.** In the file browser, long-press a book and tap **To EPUB**.
- **Several files.** Tap the **+** icon at the top right of the file browser
  and choose **Select files**. Mark the books, then long-press any of them and
  tap **Selected to EPUB (N)**.

When a single book is done, the plugin offers to open it. Problems are reported
per file, and a file that failed to convert stays where it was.

Settings are under **Tools → EPUB converter**:

- **Move the original file to the Backup folder**: on by default.
- **Open the book right after conversion**: skips the question.

## Limitations

- Pictures in EMF/WMF/TIFF format and pictures linked from the web are skipped,
  because EPUB readers can't show them. The text around them is kept.
- Bold and italic are not kept from binary `.doc` files; the text and chapters
  are.
- A book can carry up to 80 MB of pictures, to stay within e-reader memory.
- Password-protected Word documents cannot be converted.
- Automatic language detection covers English, Russian and Ukrainian. Books in
  other languages convert fine but are marked as English.

## Translations

English, Русский, Українська, Español, Français, Português (Brasil),
Português (Portugal), Deutsch, Italiano, Polski, Nederlands, Türkçe, العربية,
فارسی, हिन्दी, বাংলা, Bahasa Indonesia, Tiếng Việt, 简体中文, 繁體中文, 日本語,
한국어.

English, Russian and Ukrainian are maintained by the author. The rest are
careful machine-assisted translations, and corrections from native speakers
are very welcome. All strings live in
[`epubconv_i18n.lua`](epubconv_i18n.lua). To add a language:

1. Copy the `en` block and name it after the KOReader locale, e.g. `S.cs`.
2. Translate the values. Keep every `%s` and `%d` in the same order.
3. Run `luajit tests/i18n_check.lua`.

## Development

The conversion code is plain Lua with no KOReader dependencies, so it runs and
is tested on a PC with [LuaJIT](https://luajit.org).

| File | Purpose |
|---|---|
| `main.lua` | KOReader integration: menu, file dialog button, progress, backups |
| `epubconv.lua` | Format parsers, XHTML sanitizer and EPUB writer |
| `epubconv_text.lua` | Encodings and plain-text structure detection |
| `epubconv_i18n.lua` | Translations |
| `tests/` | PC test harness, not needed on the device |

```sh
luajit tests/run.lua book.fb2 out.epub          # convert one file
luajit tests/ui_smoke.lua some/dir              # run main.lua with stubbed KOReader
luajit tests/i18n_check.lua                     # translations are complete
python3 tests/edgecases.py /tmp/work epubcheck.jar   # 63 tricky inputs, checked with epubcheck
```

`edgecases.py` needs Python 3 with Pillow, and `unzip`.
[epubcheck](https://github.com/w3c/epubcheck/releases) needs Java.

Bug reports are most useful with a sample file that fails to convert.

## License

[AGPL-3.0](LICENSE), the same license as KOReader.
