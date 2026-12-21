#!/usr/bin/env python3
"""Generate odd input documents, convert each with tests/run.lua, check results.

usage: python3 -I tests/edgecases.py <workdir> [epubcheck.jar] [case-filter]
Run from the plugin root. Each case declares what must (not) be in the book.
"""
import io, os, re, subprocess, sys, time, zipfile, random, html

WORK = os.path.abspath(sys.argv[1])
EPUBCHECK = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2].endswith(".jar") else None
FILTER = sys.argv[3] if len(sys.argv) > 3 else (sys.argv[2] if len(sys.argv) > 2 and not sys.argv[2].endswith(".jar") else None)
IN, OUT = os.path.join(WORK, "in"), os.path.join(WORK, "out")
os.makedirs(IN, exist_ok=True)
os.makedirs(OUT, exist_ok=True)

UK = "Ґанок, їжак, єнот і «лапки» — тире… №5"
RU = "Съешь же ещё этих мягких французских булок, да выпей чаю."
MOJIBAKE = ["Ð", "Ñ", "Ã", "\ufffd", "Р°", "Рѕ", "Ð°"]

CASES = []
def case(name, data, ok=True, has=(), lacks=(), title=None, chapters=None, author=None, lang=None, opf_has=(), opf_lacks=(),
         images=None, order=None):
    CASES.append(dict(name=name, data=data, ok=ok, has=list(has), lacks=list(lacks) + (MOJIBAKE if ok else []),
                      title=title, chapters=chapters, author=author, lang=lang, opf_has=opf_has, opf_lacks=opf_lacks,
                      images=images, order=order))

def zbytes(files, broken=False):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w", zipfile.ZIP_DEFLATED) as z:
        for n, d in files.items():
            z.writestr(n, d)
    v = b.getvalue()
    return v[: len(v) // 2] if broken else v

# ------------------------------------------------------------------ TXT
case("empty.txt", b"", ok=False)
case("whitespace.txt", b"   \r\n\t\n\n   \n", ok=False)
case("bom-crlf.txt", ("\ufeff" + f"Глава 1\r\n\r\n{RU}\r\n\r\nГлава 2\r\n\r\n{UK}\r\n").encode("utf-8"),
     has=[RU, UK, "Глава 2"], lacks=["\ufeff"], chapters=(2, 2))
case("utf16le-bom.txt", ("\ufeff" + f"{UK}\n{RU}\n").encode("utf-16-le"), has=[UK, RU])
case("utf16be-nobom.txt", f"{UK}\n{RU}\n".encode("utf-16-be"), has=[UK, RU])
case("koi8r.txt", f"ГЛАВА ПЕРВАЯ\n\n{RU}\n".encode("koi8_r"), has=[RU, "ГЛАВА ПЕРВАЯ"])
case("koi8u.txt", "Розділ 1\n\nҐанок, їжак, єнот і хата.\n".encode("koi8_u"), has=["Ґанок, їжак, єнот і хата."], lang="uk")
case("cp1251-ukr.txt", f"Розділ 1\n\n{UK}\n".encode("cp1251"), has=[UK], lang="uk")
case("cp1251-few-cyr.txt", "This is an English text with one word: привет.\nAnd more English here.\n".encode("cp1251"),
     has=["привет"])
case("mac-cr.txt", f"Глава 1\r\r{RU}\rВторая строка.\r".encode("utf-8"), has=[RU, "Вторая строка."])
case("utf8-one-bad-byte.txt", (f"Глава 1\n\n{RU}\n{UK}\n" * 50).encode("utf-8")[:700] + b"\xff" +
     (f"\n{RU}\n" * 50).encode("utf-8"), has=[RU])
case("one-huge-line.txt", ((RU + " ") * 40000).encode("utf-8"), has=["французских булок"])
case("xml-specials.txt", "Цитата: <b>не тег</b> & \"кавычки\" 'апостроф' a<b && c>d ]]> \x00\x0b\x1b конец.\n".encode("utf-8"),
     has=["<b>не тег</b>", "a<b && c>d", "конец."])
case("only-headings.txt", "Глава 1\n\nГлава 2\n\nГлава 3\n".encode("utf-8"), has=["Глава 3"])
case("libru-hardwrap.txt", ("     " + "Это первый абзац, который в духе lib.ru жёстко перенесён по ширине\n"
     "строки около семидесяти символов, и продолжается на следующей строке\n"
     "ещё и ещё раз, пока не кончится.\n"
     "     Второй абзац начинается с отступа и тоже переносится по ширине\n"
     "строки около семидесяти символов, чтобы проверить склейку строк.\n") .encode("utf-8") * 30,
     has=["жёстко перенесён по ширине строки около семидесяти символов, и продолжается на следующей строке ещё"])
case("no-headings-long.txt", ("\n".join([RU] * 12000)).encode("utf-8"), chapters=(3, 200))
case("many-chapters.txt", "".join(f"Глава {i}\n\nТекст главы {i}.\n\n" for i in range(1, 1001)).encode("utf-8"),
     has=["Текст главы 1000."], chapters=(1000, 1000))
case("emoji-rtl.txt", "Эмодзи 😀🎉 и иврит שלום и арабский مرحبا и CJK 漢字.\n".encode("utf-8"), has=["😀🎉", "שלום", "漢字"])
case("scene-breaks.txt", f"{RU}\n\n* * *\n\n{RU}\n\n***\n\n---\n\n{UK}\n".encode("utf-8"), has=["* * *", UK])
case("dialog-heavy.txt", ("— Да.\n— Нет.\n— Почему?\n— Потому что так.\n" * 200 + RU + "\n").encode("utf-8"),
     has=["— Почему?"], lacks=['html:class="v"'])
_rng = random.Random(1)
case("binary-garbage.txt", bytes(_rng.randrange(256) for _ in range(20000)), ok=False)
case("png-renamed.txt", b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 20, ok=False)
case("Книга & <кавычки> \"x\" - Автор Авторов.txt", f"{RU}\n".encode("utf-8"),
     title="Книга & <кавычки> \"x\"", author="Автор Авторов")
case("НАЗВАНИЕ.TXT", f"{RU}\n".encode("utf-8"), has=[RU])
case("- Только автор.txt", f"{RU}\n".encode("utf-8"), has=[RU])
case("noext", f"{RU}\n".encode("utf-8"), has=[RU])
case("huge-20mb.txt", ("".join(f"Глава {i}\n\n" + (RU + "\n") * 2000 for i in range(1, 160))).encode("utf-8"),
     chapters=(159, 400))

# ------------------------------------------------------------------ FB2
FB2_HEAD = '<?xml version="1.0" encoding="{enc}"?>\n<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">'
def fb2(body, desc="", binaries="", enc="utf-8", head=None):
    h = (head or FB2_HEAD).format(enc=enc)
    return (h + desc + body + binaries + "</FictionBook>").encode(enc)
DESC = ('<description><title-info><genre>prose</genre><author><first-name>Іван</first-name><last-name>Франко</last-name></author>'
        '<author><nickname>Анонім</nickname></author><book-title>Захар Беркут &amp; інші</book-title>'
        '<annotation><p>Опис <emphasis>книги</emphasis>.</p></annotation><lang>uk</lang>'
        '<coverpage><image l:href="#cover.jpg"/></coverpage></title-info></description>')
import base64, struct, zlib
def _png(w=4, h=4):
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    raw = b"".join(b"\x00" + b"\xff\x00\x00" * w for _ in range(h))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
PNG = base64.b64encode(_png()).decode()
JPEG = PNG  # real PNG bytes declared as image/jpeg: converter must trust the bytes
case("full.fb2", fb2(
    '<body><title><p>Захар Беркут</p></title>'
    '<epigraph><p>Епіграф</p><text-author>Хтось</text-author></epigraph>'
    '<section id="p1"><title><p>Частина перша</p><p>Початок</p></title>'
    '<section id="c1"><title><p>Розділ 1</p></title><p>Текст<a l:href="#n1" type="note">[1]</a> і <strong>жирний</strong>.</p>'
    '<empty-line/><poem><title><p>Вірш</p></title><stanza><v>рядок один</v><v>рядок два</v></stanza></poem>'
    '<cite><p>цитата</p><text-author>автор цитати</text-author></cite>'
    '<table><tr><th>а</th><td>б</td></tr></table><subtitle>підзаголовок</subtitle>'
    '<section><title><p>Підрозділ глибокий</p></title><section><p>Дуже глибоко <a l:href="#nowhere">битий лінк</a></p></section></section>'
    '<image l:href="#pic.png"/><p>Картинка без бінарника: <image l:href="#missing.jpg"/></p></section>'
    '<section id="c2"><title><p>Розділ 2</p></title><p>Другий розділ.</p></section></section></body>'
    '<body name="notes"><title><p>Примітки</p></title><section id="n1"><title><p>1</p></title><p>Текст примітки.</p></section></body>'
    '<body name="comments"><section id="k1"><p>Коментар.</p></section></body>',
    DESC, f'<binary id="cover.jpg" content-type="image/jpeg">{JPEG}</binary><binary id="pic.png" content-type="image/png">iVBORw0KGgo=</binary><binary id="pic2.png" content-type="image/png">{PNG}</binary>'),
    has=["Текст примітки.", "рядок два", "цитата", "Другий розділ.", "Дуже глибоко", "битий лінк", "Коментар."],
    title="Захар Беркут & інші", author="Іван Франко", lang="uk", opf_has=['properties="cover-image"' if False else 'name="cover"', "images/pic2.png"], opf_lacks=["images/pic.png"])
case("cp1251.fb2", fb2(f'<body><section><title><p>Глава</p></title><p>{RU}</p></section></body>', enc="cp1251"), has=[RU])
case("no-desc-no-sections.fb2", fb2(f"<body><p>{RU}</p><p>{UK}</p></body>"), has=[RU, UK])
case("ns-prefix.fb2", ('<?xml version="1.0" encoding="utf-8"?><fb:FictionBook xmlns:fb="http://www.gribuser.ru/xml/fictionbook/2.0" '
     f"xmlns:xlink='http://www.w3.org/1999/xlink'><fb:body><fb:section><fb:title><fb:p>Заголовок</fb:p></fb:title><fb:p>{RU}</fb:p>"
     "<!-- коментар <p>не текст</p> --><fb:p><![CDATA[a < b & c]]></fb:p><fb:p>nbsp:&nbsp;кінець</fb:p></fb:section></fb:body></fb:FictionBook>").encode(),
     has=[RU, "a < b & c", "кінець"], lacks=["не текст"])
case("truncated.fb2", fb2(f'<body><section><title><p>Глава 1</p></title><p>{RU}</p>' * 20 + "<section><p>обірван")[:-200], has=[RU])
case("weird-ids.fb2", fb2('<body><section id="a b/c"><title><p>X</p></title><p>текст<a l:href="#a b/c">посилання</a></p></section>'
     '<section id="a b/c"><p>дубль id</p></section></body>'), has=["дубль id"])
case("multi.fb2.zip", zbytes({"readme.txt": "читай мене", "dir/book.fb2": fb2(f"<body><section><p>{RU}</p></section></body>")}), has=[RU])
case("nofb2.fb2.zip", zbytes({"a.jpg": b"\xff\xd8"}), ok=False)
case("broken.fb2.zip", zbytes({"book.fb2": fb2(f"<body><p>{RU}</p></body>") * 50}, broken=True), ok=False)
case("txt-in.zip.txt.zip", zbytes({"book.txt": f"Глава 1\n\n{UK}\n".encode("cp1251")}), has=[UK])

# ------------------------------------------------------------------ DOCX
W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
def docx(body, styles=None, core=None, broken=False):
    files = {
        "[Content_Types].xml": '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
        "word/document.xml": f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document {W}><w:body>{body}</w:body></w:document>',
    }
    if styles: files["word/styles.xml"] = f'<?xml version="1.0"?><w:styles {W}>{styles}</w:styles>'
    if core: files["docProps/core.xml"] = core
    return zbytes(files, broken)
def p(text, style=None, rpr=""):
    st = f'<w:pPr><w:pStyle w:val="{style}"/></w:pPr>' if style else ""
    return f"<w:p>{st}<w:r>{rpr}<w:t xml:space=\"preserve\">{text}</w:t></w:r></w:p>"
STY = ('<w:style w:type="paragraph" w:styleId="1"><w:name w:val="heading 1"/></w:style>'
       '<w:style w:type="paragraph" w:styleId="2"><w:name w:val="heading 2"/></w:style>'
       '<w:style w:type="paragraph" w:styleId="a3"><w:name w:val="Title"/></w:style>')
case("empty.docx", docx(""), ok=False)
case("localized-styles.docx", docx(p("Назва книги", "a3") + p("Розділ один", "1") + p(UK) + p("Підрозділ", "2") + p(RU) +
     p("Розділ два", "1") + p("кінець"), STY,
     core='<cp:coreProperties xmlns:cp="x" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Метадані &amp; назва</dc:title><dc:creator>Автор Д.</dc:creator></cp:coreProperties>'),
     has=[UK, RU, "кінець", "Розділ два"], title="Метадані & назва", author="Автор Д.")
case("bold-val0.docx", docx(p("не жирний", rpr='<w:rPr><w:b w:val="0"/><w:bCs/></w:rPr>') + p("жирний", rpr="<w:rPr><w:b/></w:rPr>")),
     has=["не жирний", "html:<strong>жирний</strong>"], lacks=["html:<strong>не жирний"])
case("tracked-fields.docx", docx(
    '<w:p><w:r><w:t>видно</w:t></w:r><w:del><w:r><w:delText>видалено</w:delText></w:r></w:del>'
    '<w:ins><w:r><w:t> вставлено</w:t></w:r></w:ins></w:p>'
    '<w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText>HYPERLINK "http://x"</w:instrText></w:r>'
    '<w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>текст посилання</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>'
    '<w:tbl><w:tr><w:tc>' + p("клітинка") + "</w:tc></w:tr></w:tbl>"
    '<w:p><w:r><w:t>з</w:t></w:r><w:r><w:tab/><w:t>табом</w:t><w:br/><w:t>і переносом</w:t></w:r></w:p>'
    '<w:p><w:r><w:t>&lt;не тег&gt; &amp; амперсанд</w:t></w:r></w:p>'),
    has=["видно", "вставлено", "текст посилання", "клітинка", "табом", "і переносом", "<не тег> & амперсанд"],
    lacks=["видалено", "HYPERLINK"])
case("broken.docx", docx(p(RU) * 200, broken=True), ok=False)
case("epub-as.docx", zbytes({"mimetype": "application/epub+zip", "OEBPS/x.html": "<p>x</p>"}), ok=False)

# ------------------------------------------------------------------ ODT
ODT_NS = ('xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
          'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"')
def odt(body, auto=""):
    return zbytes({"mimetype": "application/vnd.oasis.opendocument.text",
                   "content.xml": f'<?xml version="1.0"?><office:document-content {ODT_NS}><office:automatic-styles>{auto}</office:automatic-styles>'
                                  f"<office:body><office:text>{body}</office:text></office:body></office:document-content>"})
case("notes-lists.odt", odt(
    '<text:h text:outline-level="1">Перший</text:h><text:p>Текст<text:note><text:note-body><text:p>виноска</text:p></text:note-body></text:note> далі</text:p>'
    '<text:list><text:list-item><text:p>пункт списку</text:p></text:list-item></text:list>'
    '<text:p>вкладені <text:span text:style-name="B">жирний <text:span text:style-name="I">і курсив</text:span></text:span> кінець</text:p>'
    '<text:h text:outline-level="1">Другий</text:h><text:p>з<text:s text:c="3"/>пробілами<text:line-break/>новий рядок</text:p>',
    '<style:style style:name="B"><style:text-properties fo:font-weight="bold"/></style:style>'
    '<style:style style:name="I"><style:text-properties fo:font-style="italic"/></style:style>'),
    has=["пункт списку", "html:<strong>жирний <em>і курсив</em></strong>", "новий рядок", "Текст далі"], lacks=["виноска"], chapters=(2, 2))

# ------------------------------------------------------------------ pictures in DOCX / ODT
from PIL import Image
def _img(fmt, w=40, h=30, color=(200, 30, 30), noise=False):
    im = Image.new("RGB", (w, h), color)
    if noise:
        im = Image.frombytes("RGB", (w, h), os.urandom(w * h * 3))
    b = io.BytesIO(); im.save(b, fmt); return b.getvalue()
PNG_A, JPG_B, GIF_C = _img("PNG"), _img("JPEG", color=(30, 200, 30)), _img("GIF", color=(30, 30, 200))
EMF = b"\x01\x00\x00\x00" + b"\x00" * 36 + b" EMF" + b"\x00" * 200
TIFF = _img("TIFF")

R = 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"'
def drawing(rid):
    return ('<w:r><w:drawing><wp:inline><wp:docPr id="1" name="Pic" descr="опис"/><a:graphic><a:graphicData>'
            f'<pic:pic><pic:blipFill><a:blip r:embed="{rid}"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>')
def run(t): return f'<w:r><w:t xml:space="preserve">{t}</w:t></w:r>'
def docx_img(body, rels, media):
    files = {
        "[Content_Types].xml": '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
        "word/document.xml": f'<?xml version="1.0" encoding="UTF-8"?><w:document {W} {R} xmlns:wp="wp" xmlns:a="a" xmlns:pic="pic" '
                             f'xmlns:mc="mc" xmlns:v="v" xmlns:wps="wps"><w:body>{body}</w:body></w:document>',
        "word/_rels/document.xml.rels": '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            + "".join(f'<Relationship Id="{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="{t}"{x}/>'
                      for i, t, x in rels) + "</Relationships>",
    }
    files.update(media)
    return zbytes(files)
case("pictures.docx", docx_img(
    p("Розділ перший", "1") +
    "<w:p>" + drawing("rIdA") + "</w:p>" +                                       # picture-only paragraph
    "<w:p>" + run("до картинки ") + drawing("rIdB") + run(" після картинки") + "</w:p>" +   # picture mid-paragraph
    "<w:p><w:r><w:pict><v:shape><v:imagedata r:id=\"rIdC\" o:title=\"\"/></v:shape></w:pict></w:r>" + run("VML-підпис") + "</w:p>" +
    "<w:p>" + drawing("rIdA") + "</w:p>" +                                       # same picture again -> one file
    "<w:p>" + drawing("rIdEmf") + run("емф пропущено") + "</w:p>" +
    "<w:p>" + drawing("rIdTif") + drawing("rIdExt") + drawing("rIdMissing") + drawing("rIdNone") + run("решта пропущена") + "</w:p>" +
    # Word 2010+ text box: Choice (wps) with nested paragraphs, Fallback (VML) duplicate
    "<w:p>" + run("перед блоком ") + '<w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing><wps:txbx><w:txbxContent>'
    + p("текст у рамці") + "<w:p>" + drawing("rIdB") + "</w:p>" +
    '</w:txbxContent></wps:txbx></w:drawing></mc:Choice><mc:Fallback><w:pict><v:textbox><w:txbxContent>' + p("текст у рамці") +
    '<w:p><w:r><w:pict><v:imagedata r:id="rIdB"/></w:pict></w:r></w:p></w:txbxContent></v:textbox></w:pict></mc:Fallback></mc:AlternateContent></w:r>'
    + run("після блоку") + "</w:p>" +
    p("Розділ другий", "1") + "<w:p>" + drawing("rIdUp") + "</w:p>" + p("кінець"),
    [("rIdA", "media/a.png", ""), ("rIdB", "media/b.jpeg", ""), ("rIdC", "/word/media/c.gif", ""), ("rIdEmf", "media/x.emf", ""),
     ("rIdTif", "media/t.tiff", ""), ("rIdExt", "http://example.com/x.png", ' TargetMode="External"'),
     ("rIdMissing", "media/nope.png", ""), ("rIdUp", "../word/media/./a.png", "")],
    {"word/media/a.png": PNG_A, "word/media/b.jpeg": JPG_B, "word/media/c.gif": GIF_C, "word/media/x.emf": EMF, "word/media/t.tiff": TIFF}),
    images=3, has=["емф пропущено", "решта пропущена"],
    order=["Розділ перший", "[IMG]", "до картинки", "[IMG]", "після картинки", "[IMG]", "VML-підпис", "[IMG]",
           "емф пропущено", "решта пропущена", "текст у рамці", "[IMG]", "перед блоком", "після блоку",
           "Розділ другий", "[IMG]", "кінець"],
    lacks=["текст у рамці текст у рамці"], chapters=(2, 2))

def _with_styles(data):
    b = io.BytesIO(data); zin = zipfile.ZipFile(b); out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for n in zin.namelist(): z.writestr(n, zin.read(n))
        z.writestr("word/styles.xml", f'<?xml version="1.0"?><w:styles {W}>{STY}</w:styles>')
    return out.getvalue()
CASES[-1]["data"] = _with_styles(CASES[-1]["data"])

def odt_img(body, media, auto=""):
    files = {"mimetype": "application/vnd.oasis.opendocument.text",
             "content.xml": f'<?xml version="1.0"?><office:document-content {ODT_NS} xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" '
                            f'xmlns:xlink="http://www.w3.org/1999/xlink"><office:automatic-styles>{auto}</office:automatic-styles>'
                            f"<office:body><office:text>{body}</office:text></office:body></office:document-content>"}
    files.update(media)
    return zbytes(files)
def frame(*hrefs, inner=""):
    return '<draw:frame draw:name="f" text:anchor-type="as-char">' + "".join(f'<draw:image xlink:href="{h}" xlink:type="simple"/>' for h in hrefs) + inner + "</draw:frame>"
case("pictures.odt", odt_img(
    '<text:h text:outline-level="1">Перший</text:h>'
    + frame("Pictures/a.png") +                                           # page-anchored, outside any paragraph
    '<text:p>' + frame("Pictures/a.png") + '</text:p>'                    # same image again
    '<text:p>до ' + frame("Pictures/b.jpg") + ' після</text:p>'
    '<text:p>' + frame("Pictures/vector.svg", "Pictures/c.gif") + "</text:p>"   # SVG with PNG/GIF fallback: one picture
    # LibreOffice caption: frame > text-box > paragraph with image frame and caption text
    '<text:p><draw:frame draw:name="cap"><draw:text-box><text:p>' + frame("Pictures/b.jpg") +
    'Рисунок 1: підпис</text:p></draw:text-box></draw:frame>текст після рамки</text:p>'
    '<text:p>' + frame("http://example.com/x.png") + frame("Pictures/missing.png") + frame("Pictures/t.tiff") +
    '<draw:frame><draw:object xlink:href="./Object 1"/><draw:image xlink:href="./ObjectReplacements/Object 1"/></draw:frame>формула пропущена</text:p>'
    '<text:h text:outline-level="1">Другий</text:h><text:p>кінець</text:p>',
    {"Pictures/a.png": PNG_A, "Pictures/b.jpg": JPG_B, "Pictures/c.gif": GIF_C, "Pictures/vector.svg": b"<svg xmlns='http://www.w3.org/2000/svg'/>" + b" " * 40,
     "Pictures/t.tiff": TIFF, "ObjectReplacements/Object 1": b"VCLMTF" + b"\x00" * 100}),
    images=3, chapters=(2, 2),
    order=["Перший", "[IMG]", "[IMG]", "до", "[IMG]", "після", "[IMG]", "[IMG]", "Рисунок 1: підпис", "текст після рамки",
           "формула пропущена", "Другий", "кінець"])
BIG = _img("PNG", 3000, 3000, noise=True)   # ~27 MB of incompressible pixels
case("huge-pictures.docx", docx_img("".join("<w:p>" + drawing(f"r{i}") + "</w:p>" for i in range(4)) + p("текст"),
     [(f"r{i}", f"media/big{i}.png", "") for i in range(4)], {f"word/media/big{i}.png": BIG for i in range(4)}),
     images=min(4, (80 * 1024 * 1024) // len(BIG)), has=["текст"])

# ------------------------------------------------------------------ DOC (fake / disguised)
case("rtf-as.doc", f"{{\\rtf1\\ansi\\ansicpg1251 {{\\b Жирний}} текст \\u1111?\\par}}".encode("cp1251"), has=["Жирний"])
case("html-as.doc", f"<html><body><p>{RU}</p></body></html>".encode("utf-8"), has=[RU])
case("text-as.doc", f"{RU}\n".encode("cp1251"), has=[RU])
case("ole-not-word.doc", b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1" + b"\x00" * 4000, ok=False)

# ------------------------------------------------------------------ RTF
case("unicode.rtf", (r"{\rtf1\ansi\ansicpg1252\uc1{\fonttbl{\f0\fcharset0 Arial;}}{\*\generator Test;}"
     r"\u1055?\u1088?\u1080?\u1074?\u1110?\u1090? {\uc2\u1103??} {\uc0\u1108\u1111}\par"
     r"{\pict\pngblip 89504e470d0a1a0a0000}\par"
     r'{\field{\*\fldinst HYPERLINK "http://x"}{\fldrslt посилання}}\par'
     r"\b жирний\b0  звичайний \i курсив\i0\par"
     r"\'e0\'e1\'e2 hex\par}").encode("utf-8"),
     has=["Привіт", "я", "html:<strong>жирний</strong>", "html:<em>курсив</em>", "посилання", "àáâ hex"],
     lacks=["fldinst", "89504e", "Test;"])
case("fcharset204.rtf", (r"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0\fcharset204 Times;}}\f0 \'cf\'f0\'e8\'e2\'e5\'f2\par}").encode(), has=["Привет"])
case("no-par.rtf", r"{\rtf1 just one line without par}".encode(), has=["just one line without par"])
case("unbalanced.rtf", (r"{\rtf1{\b open bold {\i nested " + "текст").encode("cp1251"), has=["nested"])
case("bin.rtf", rb"{\rtf1 before {\*\objdata \bin4 " + b"\x00\x01{}" + rb"} after\par}", has=["before", "after"])

# ------------------------------------------------------------------ HTML
case("cp1251.html", ("<HTML><HEAD><META http-equiv=Content-Type content='text/html; charset=windows-1251'><TITLE>Заголовок сторінки</TITLE>"
     "<STYLE>p{color:red}</STYLE><SCRIPT>var a='<p>не текст</p>';</SCRIPT></HEAD><BODY>"
     f"<H1>Глава</H1><P>{UK}<P>другий абзац без закриття<BR>перенос<UL><LI>пункт<LI>пункт 2</UL>"
     "&foo; &copy; & bare <!-- comment --><img src=x.jpg><a href=http://x>лінк</a></BODY></HTML>").encode("cp1251"),
     has=[UK, "другий абзац без закриття", "пункт 2", "лінк", "©"], lacks=["не текст", "color:red", "comment"],
     title="Заголовок сторінки")
case("fragment.htm", f"<p>{RU}</p><p>друга</p>".encode("utf-8"), has=[RU])
case("only-script.html", b"<html><body><script>alert(1)</script></body></html>", ok=False)
case("tag-soup.html", ("<html><body><h2>Розділ</h2><b><p>жирний блок</p></b><u>підкреслене</u>"
     "<a href='#x'>зовнішнє <a name='x'>вкладене</a></a><p>абзац <div>див у абзаці</div> хвіст"
     "<table><tr><td>клітинка<td>друга</table><font color=red>шрифт</font><center>центр</center>"
     "<p id='дубль'>раз</p><p id='дубль'>два</p><p id='1num'>число</p><h3>під<br>заголовок</h3>"
     "</i></b></span>зайві закриття<p>кінець").encode("utf-8"),
     has=["жирний блок", "підкреслене", "вкладене", "див у абзаці", "хвіст", "друга", "шрифт", "центр", "два", "кінець", "зайві закриття"])
case("error-503.fb2", b"<html><head><title>503 Service Temporarily Unavailable</title></head><body><center><h1>503 Service Temporarily Unavailable</h1></center><hr><center>nginx</center></body></html>", ok=False)
case("article-404-in-title.html", ("<html><head><title>404 способа приготовить картошку</title></head><body>" + f"<p>{RU}</p>" * 80 + "</body></html>").encode(), has=[RU])
case("page.xhtml", (f'<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>X</title></head>'
     f"<body><h2>Розділ</h2><p>{RU}</p></body></html>").encode("utf-8"), has=[RU])

# ------------------------------------------------------------------ Markdown
case("notes.md", (f"---\ntitle: Нотатки\nauthor: Леся Українка\n---\n\n# Нотатки\n\n{UK} **жирне** і *курсив*, `a<b`.\n\n"
     "## Перший розділ\n\n1. один\n2. два\n   - вкладений\n\n- [x] зроблено\n\n> цитата\n\n```\nif a < b & c then\n```\n\n"
     "| A | B |\n|---|---|\n| x \\| y | z |\n\n## Другий розділ\n\n[посилання](https://example.com) і [внутрішнє](other.md)\n").encode("utf-8"),
     has=[UK, "html:<strong>жирне</strong>", "html:<em>курсив</em>", "html:<code>a&lt;b</code>", "html:<ol><li>один</li>",
          "html:<ul><li>вкладений</li></ul>", "☑ зроблено", "html:<blockquote>", "html:<pre><code>if a &lt; b &amp; c then</code></pre>",
          "html:<td>x | y</td>", 'html:<a href="https://example.com">посилання</a>', "внутрішнє"],
     lacks=["---", "**", "```", "author:", "other.md"], title="Нотатки", author="Леся Українка", chapters=(3, 3), lang="uk")
case("readme-html.md", ('<p align="center"><img src="logo.png" width="200"></p>\n<h1 align="center">Tool</h1>\n\n'
     "A tool.<br>Second line.\n\n<details><summary>More</summary>\n\nHidden text.\n\n</details>\n\n<!-- note\nhidden -->\n").encode(),
     has=["A tool.", "Second line.", "Hidden text.", "html:<br/>"], lacks=["<img", "details", "hidden", "align"])
case("setext-and-rules.md", f"Розділ\n======\n\n{UK}\n\n***\n\nДругий\n------\n\n{UK}\n".encode("utf-8"),
     has=[UK, "html:* * *"], chapters=(2, 2))
case("only-text.markdown", f"{RU}\n\n{RU}\n".encode("utf-8"), has=[RU], title="only-text")
case("crlf-cp1251.md", f"# Глава\r\n\r\n{RU}\r\n".encode("cp1251"), has=[RU])
case("binary.md", b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 20, ok=False)
case("unclosed.md", "**жирный без конца и `код без конца\n\n```\nнезакрытый блок кода <x>\n".encode("utf-8"),
     has=["незакрытый блок кода <x>"])
case("html-inside.md", b"<html><body><p>Not really HTML, it is markdown with a tag.</p></body></html>\n\n# Head\n\ntext\n",
     has=["Not really HTML", "text"])


# ------------------------------------------------------------------ run
def epub_text(path):
    with zipfile.ZipFile(path) as z:
        parts = []
        for n in z.namelist():
            if n.endswith(".xhtml"):
                parts.append(z.read(n).decode("utf-8"))
        opf = z.read("OEBPS/content.opf").decode("utf-8")
        ncx = z.read("OEBPS/toc.ncx").decode("utf-8")
        mt = z.infolist()[0]
    return "\n".join(parts), opf, ncx, mt

results = []
for c in CASES:
    if FILTER and FILTER not in c["name"]:
        continue
    src = os.path.join(IN, c["name"])
    with open(src, "wb") as f:
        f.write(c["data"])
    out = os.path.join(OUT, c["name"] + ".epub")
    if os.path.exists(out):
        os.remove(out)
    t0 = time.time()
    r = subprocess.run(["luajit", "tests/run.lua", src, out], capture_output=True, text=True, timeout=600)
    dt = time.time() - t0
    problems = []
    converted = r.returncode == 0 and r.stdout.startswith("OK")
    if not converted and c["ok"]:
        problems.append("conversion failed: " + (r.stdout + r.stderr).strip().splitlines()[-1][:200])
    if converted and not c["ok"]:
        problems.append("should have been rejected, but produced a book")
    if converted:
        body, opf, ncx, mt = epub_text(out)
        plain = html.unescape(re.sub(r"<[^>]+>", "", re.sub(r"<img[^>]*>", " [IMG] ", body)))
        for s in c["has"]:
            hay, s = (body, s[5:]) if s.startswith("html:") else (plain, s)
            if s not in hay:
                problems.append(f"missing {s[:60]!r}")
        for s in c["lacks"]:
            hay, s = (body, s[5:]) if s.startswith("html:") else (plain, s)
            if s in hay:
                problems.append(f"unexpected {s[:60]!r}")
        if c["title"]:
            m = re.search(r"<dc:title>(.*?)</dc:title>", opf, re.S)
            got = html.unescape(m.group(1)) if m else None
            if got != c["title"]:
                problems.append(f"title {got!r} != {c['title']!r}")
        if c["author"]:
            if html.escape(c["author"], quote=False) not in opf:
                problems.append(f"author {c['author']!r} not in OPF")
        if c["lang"]:
            m = re.search(r"<dc:language>(.*?)</dc:language>", opf)
            if not m or m.group(1) != c["lang"]:
                problems.append(f"lang {m and m.group(1)!r} != {c['lang']!r}")
        if c["chapters"]:
            n = len(re.findall(r'<itemref idref="ch\d+"', opf))
            lo, hi = c["chapters"]
            if not (lo <= n <= hi):
                problems.append(f"chapters {n} not in {lo}..{hi}")
        if c["images"] is not None:
            n = len(re.findall(r'media-type="image/', opf))
            if n != c["images"]: problems.append(f"images {n} != {c['images']}")
        if c["order"]:
            flat = " ".join(plain.split())
            pos = 0
            for x in c["order"]:
                i = flat.find(x, pos)
                if i < 0:
                    problems.append(f"order: {x!r} not found after {flat[max(0,pos-40):pos]!r}")
                    break
                pos = i + len(x)
        for x in c["opf_has"]:
            if x not in opf: problems.append(f"OPF lacks {x!r}")
        for x in c["opf_lacks"]:
            if x in opf: problems.append(f"OPF has {x!r}")
        if mt.filename != "mimetype" or mt.compress_type != 0:
            problems.append("mimetype not first/stored")
        if EPUBCHECK:
            ec = subprocess.run(["java", "-jar", EPUBCHECK, out], capture_output=True, text=True)
            m = re.search(r"Messages: (\d+) fatals / (\d+) errors", ec.stdout + ec.stderr)
            if not m or m.group(1) != "0" or m.group(2) != "0":
                errs = [l for l in (ec.stdout + ec.stderr).splitlines() if l.startswith(("ERROR", "FATAL"))]
                problems.append("epubcheck: " + (errs[0][:220] if errs else "?"))
    status = "PASS" if not problems else "FAIL"
    detail = (r.stdout.strip().splitlines() or [""])[-1] if converted else ((r.stdout + r.stderr).strip().splitlines() or [""])[-1]
    results.append((status, c["name"], dt, problems, detail))
    print(f"{status} {c['name']:<45} {dt:6.2f}s  " + ("; ".join(problems) if problems else detail[:110]), flush=True)

fails = [r for r in results if r[0] == "FAIL"]
print(f"\n{len(results) - len(fails)}/{len(results)} passed")
sys.exit(1 if fails else 0)
