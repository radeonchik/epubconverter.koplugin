# EPUB Converter for KOReader

A KOReader plugin that converts TXT, FB2, DOC, DOCX, ODT, RTF and HTML to EPUB
on the device. Long-press a file → **To EPUB**.

What you get: chapters and a table of contents, the right text encoding,
paragraphs instead of broken lines, and the cover, pictures and footnotes when
the source has them.

## Install

Download `epubconverter.koplugin.zip` from [Releases](../../releases/latest),
unzip it and put the `epubconverter.koplugin` folder into KOReader's plugins
folder:

- Kindle: `koreader/plugins/`
- Kobo: `.adds/koreader/plugins/`
- PocketBook: `applications/koreader/plugins/`
- Android: `koreader/plugins/`

Restart KOReader.

## Use

Long-press a book in the file browser and tap **To EPUB**. To convert several
books, use **+** → **Select files**, mark them, long-press one and tap
**Selected to EPUB**.

Existing files are never overwritten. The original goes to a `Backup` folder
next to it; you can turn that off in **Tools → EPUB converter**.

## Notes

- DOC files lose bold and italic. DOCX and ODT keep them.
- EMF, WMF and TIFF pictures are skipped.
- The interface is in 22 languages. Strings are in `epubconv_i18n.lua`, and
  fixes are welcome.

## Tests

The converter is plain Lua and runs on a PC:

```sh
luajit tests/run.lua book.fb2 out.epub
python3 tests/edgecases.py /tmp/work epubcheck.jar
```

## License

AGPL-3.0, same as KOReader.
