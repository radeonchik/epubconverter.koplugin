# EPUB Converter for KOReader

A KOReader plugin that converts TXT, FB2, DOC, DOCX, ODT, RTF, HTML and
Markdown to EPUB on the device. Long-press a file → **To EPUB**.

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

When KOReader starts, the plugin checks the home folder and lists the books it
can convert, all ticked. Untick the ones you don't want, or tap **Don't
convert** to leave everything as is. It won't ask about those books again.

Everything else is in **Tools → EPUB converter**: convert all found books at
once, which folder to search, which formats to look for, the startup check,
and whether to move originals to a `Backup` folder (on by default). Existing
files are never overwritten. **Delete originals from Backup** frees the space
once you are happy with the EPUBs; it only removes files whose EPUB is still
there.

The plugin checks for a new version once a day when Wi-Fi is on, and asks
before installing it. You can switch this off in **Updates**.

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
luajit tests/update_test.lua /tmp/work
```

## AI usage

Vibecoded? Yes. AI slop? Hopefully no.

The code was written with Claude and is checked by the tests above on real
books and broken files. The translations are machine-made too, so corrections
from native speakers are welcome.

## License

AGPL-3.0, same as KOReader.
