#!/usr/bin/env python3
"""Write the three PowerPoint templates the import tests open.

    python3 tests/fixtures/templates/make_templates.py [out_dir]

Each file is a small but complete PresentationML package written by hand
(no third-party libraries), deterministic byte for byte:

- midnight.pptx: a dark theme (colour map bg1=dk1), a picture background
  and a logo picture and accent line on the master, a Title Slide layout
  that hides the master's art and draws a gradient band of its own, a
  Section Header layout with a background of its own, and footers.
- daylight.pptx: a light theme with Liberation Serif headings and
  Liberation Sans body text, a coloured title bar drawn on each layout
  with the title placeholder set in white over it, a pattern-filled strip
  and a text box of art, and a custom layout named "Quote".
- duo.pptx: two masters with their own themes and layouts, a grouped
  pair of shapes with a shadow on the second, and slides on both.

The tests check what each brings across, and what the import report says
about what could only be approximated.
"""

import struct
import sys
import zipfile
import zlib
from pathlib import Path

EMU_W, EMU_H = 12_192_000, 6_858_000

NS = ('xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"')
HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
CT = "application/vnd.openxmlformats-officedocument.presentationml."


def png(width, height, pixel):
    """A truecolour PNG where pixel(x, y) gives (r, g, b, a)."""
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows.extend(pixel(x, y))
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(rows), 9)) + chunk(b"IEND", b""))


def night_sky(x, y):
    """A dark blue background, lighter towards the bottom right."""
    t = (x / 159 + y / 89) / 2
    return (int(18 + 30 * t), int(24 + 36 * t), int(48 + 60 * t), 255)


def logo(x, y):
    """An amber disc on a transparent square."""
    dx, dy = x - 31.5, y - 31.5
    inside = dx * dx + dy * dy <= 30 * 30
    return (242, 169, 59, 255) if inside else (0, 0, 0, 0)


def xfrm(x, y, cx, cy, tag="a:xfrm", extra=""):
    return f'<{tag}{extra}><a:off x="{x}" y="{y}"/><a:ext cx="{cx}" cy="{cy}"/></{tag}>'


def tree(items):
    return ('<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/>'
            '<a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>' + "".join(items) + '</p:spTree>')


class Ids:
    def __init__(self):
        self.n = 1

    def __call__(self):
        self.n += 1
        return self.n


def ph(ids, name, type_, idx=None, rect=None, body="", lst="", text=None, bodypr="<a:bodyPr/>"):
    attrs = (f' type="{type_}"' if type_ else "") + (f' idx="{idx}"' if idx is not None else "")
    sppr = xfrm(*rect) if rect else ""
    paras = text if text is not None else '<a:p><a:endParaRPr lang="en-US"/></a:p>'
    return (f'<p:sp><p:nvSpPr><p:cNvPr id="{ids()}" name="{name}"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr>'
            f'<p:nvPr><p:ph{attrs}/></p:nvPr></p:nvSpPr><p:spPr>{sppr}</p:spPr>'
            f'<p:txBody>{bodypr}<a:lstStyle>{lst}</a:lstStyle>{paras}</p:txBody></p:sp>')


def shape(ids, name, prst, rect, fill, line="<a:ln><a:noFill/></a:ln>", text="", extra="", style=""):
    body = ""
    if text:
        body = f'<p:txBody><a:bodyPr anchor="ctr"/><a:lstStyle/>{text}</p:txBody>'
    return (f'<p:sp><p:nvSpPr><p:cNvPr id="{ids()}" name="{name}"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
            f'<p:spPr>{xfrm(*rect)}<a:prstGeom prst="{prst}"><a:avLst/></a:prstGeom>{fill}{line}{extra}</p:spPr>'
            f'{style}{body}</p:sp>')


def text_box(ids, name, rect, paras):
    return (f'<p:sp><p:nvSpPr><p:cNvPr id="{ids()}" name="{name}"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>'
            f'<p:spPr>{xfrm(*rect)}<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>'
            f'<p:txBody><a:bodyPr wrap="square" lIns="0" tIns="0" rIns="0" bIns="0"/><a:lstStyle/>{paras}</p:txBody></p:sp>')


def picture(ids, name, rid, rect):
    return (f'<p:pic><p:nvPicPr><p:cNvPr id="{ids()}" name="{name}"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>'
            f'<p:blipFill><a:blip r:embed="{rid}"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
            f'<p:spPr>{xfrm(*rect)}<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>')


def line(ids, name, rect, colour, width=19050):
    return (f'<p:cxnSp><p:nvCxnSpPr><p:cNvPr id="{ids()}" name="{name}"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr>'
            f'<p:spPr>{xfrm(*rect)}<a:prstGeom prst="line"><a:avLst/></a:prstGeom>'
            f'<a:ln w="{width}"><a:solidFill>{colour}</a:solidFill></a:ln></p:spPr></p:cxnSp>')


def para(text, attrs="", rpr=""):
    ppr = f"<a:pPr{attrs}/>" if attrs else ""
    return f'<a:p>{ppr}<a:r><a:rPr lang="en-US"{rpr}/><a:t>{text}</a:t></a:r></a:p>'


def scheme(name, mods=""):
    return f'<a:schemeClr val="{name}">{mods}</a:schemeClr>' if mods else f'<a:schemeClr val="{name}"/>'


def solid(colour):
    return f"<a:solidFill>{colour}</a:solidFill>"


def srgb(hex_):
    return f'<a:srgbClr val="{hex_}"/>'


def theme_xml(name, colours, major, minor):
    slots = ["dk1", "lt1", "dk2", "lt2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"]
    clr = "".join(f'<a:{s}><a:srgbClr val="{c}"/></a:{s}>' for s, c in zip(slots, colours))
    phfill = solid(scheme("phClr"))
    return (HEAD + f'<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="{name}"><a:themeElements>'
            f'<a:clrScheme name="{name}">{clr}</a:clrScheme>'
            f'<a:fontScheme name="{name}"><a:majorFont><a:latin typeface="{major}"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>'
            f'<a:minorFont><a:latin typeface="{minor}"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme>'
            f'<a:fmtScheme name="{name}"><a:fillStyleLst>{phfill}{phfill}{phfill}</a:fillStyleLst>'
            f'<a:lnStyleLst><a:ln w="6350">{phfill}</a:ln><a:ln w="12700">{phfill}</a:ln><a:ln w="19050">{phfill}</a:ln></a:lnStyleLst>'
            '<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>'
            f'<a:bgFillStyleLst>{phfill}{phfill}{phfill}</a:bgFillStyleLst></a:fmtScheme>'
            '</a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>')


def levels(size_steps, colour, font, bullet=None, algn="l"):
    out = []
    for i, size in enumerate(size_steps):
        marl = 342900 + i * 457200 if bullet else 0
        indent = -342900 if bullet else 0
        bu = f'<a:buFont typeface="Arial"/><a:buChar char="{bullet}"/>' if bullet else "<a:buNone/>"
        out.append(f'<a:lvl{i + 1}pPr marL="{marl}" indent="{indent}" algn="{algn}"><a:spcBef><a:spcPts val="600"/></a:spcBef>{bu}'
                   f'<a:defRPr sz="{size}" kern="1200">{solid(colour)}<a:latin typeface="{font}"/></a:defRPr></a:lvl{i + 1}pPr>')
    return "".join(out)




class Package:
    def __init__(self):
        self.files = {}
        self.overrides = []

    def add(self, name, data, ctype=None):
        self.files[name] = data.encode() if isinstance(data, str) else data
        if ctype:
            self.overrides.append((name, ctype))

    def rels(self, part, rels):
        folder, _, base = part.rpartition("/")
        body = "".join(f'<Relationship Id="{rid}" Type="{REL}{kind}" Target="{target}"/>' for rid, kind, target in rels)
        self.add(f"{folder}/_rels/{base}.rels",
                 HEAD + f'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{body}</Relationships>')

    def write(self, path):
        types = ('<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
                 '<Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>')
        types += "".join(f'<Override PartName="/{n}" ContentType="{c}"/>' for n, c in self.overrides)
        self.add("[Content_Types].xml", HEAD + f'<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">{types}</Types>')
        order = ["[Content_Types].xml", "_rels/.rels"] + sorted(n for n in self.files if n not in ("[Content_Types].xml", "_rels/.rels"))
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
            for name in order:
                info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                z.writestr(info, self.files[name])


def build(path, masters, slides, size=(EMU_W, EMU_H)):
    """masters: list of dicts with theme, master xml builder and layouts;
    slides: list of (layout_ref, slide spTree items, extra sld attrs, bg)."""
    pkg = Package()
    pkg.add("_rels/.rels", HEAD + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            f'<Relationship Id="rId1" Type="{REL}officeDocument" Target="ppt/presentation.xml"/></Relationships>')
    pres_rels = []
    master_ids = []
    layout_no = 0
    layout_parts = {}
    for mi, m in enumerate(masters, start=1):
        theme_part = f"ppt/theme/theme{mi}.xml"
        pkg.add(theme_part, m["theme"], "application/vnd.openxmlformats-officedocument.theme+xml")
        mrels = []
        layout_ids = []
        for li, (key, xml_text, lrels) in enumerate(m["layouts"], start=1):
            layout_no += 1
            part = f"ppt/slideLayouts/slideLayout{layout_no}.xml"
            pkg.add(part, xml_text, CT + "slideLayout+xml")
            pkg.rels(part, [("rId1", "slideMaster", f"../slideMasters/slideMaster{mi}.xml")] + lrels)
            layout_parts[key] = layout_no
            mrels.append((f"rId{li}", "slideLayout", f"../slideLayouts/slideLayout{layout_no}.xml"))
            layout_ids.append(f'<p:sldLayoutId id="{2147483648 + 100 * mi + li}" r:id="rId{li}"/>')
        n = len(mrels)
        mrels.append((f"rId{n + 1}", "theme", f"../theme/theme{mi}.xml"))
        for j, (kind, target) in enumerate(m.get("media", []), start=n + 2):
            mrels.append((f"rId{j}", kind, target))
        part = f"ppt/slideMasters/slideMaster{mi}.xml"
        pkg.add(part, m["master"]("".join(layout_ids)), CT + "slideMaster+xml")
        pkg.rels(part, mrels)
        pres_rels.append((f"rId{mi}", "slideMaster", f"slideMasters/slideMaster{mi}.xml"))
        master_ids.append(f'<p:sldMasterId id="{2147483648 + 1000 * mi}" r:id="rId{mi}"/>')
    for name, data in masters[0].get("files", {}).items():
        pkg.add(name, data)
    for m in masters[1:]:
        for name, data in m.get("files", {}).items():
            pkg.add(name, data)
    slide_ids = []
    base = len(masters)
    for si, (layout, items, attrs, bg, srels, *rest) in enumerate(slides, start=1):
        part = f"ppt/slides/slide{si}.xml"
        csld = f"<p:cSld>{bg}{tree(items)}</p:cSld>"
        ovr = rest[0] if rest else "<a:masterClrMapping/>"
        pkg.add(part, HEAD + f'<p:sld {NS}{attrs}>{csld}<p:clrMapOvr>{ovr}</p:clrMapOvr></p:sld>', CT + "slide+xml")
        pkg.rels(part, [("rId1", "slideLayout", f"../slideLayouts/slideLayout{layout_parts[layout]}.xml")] + srels)
        pres_rels.append((f"rId{base + si}", "slide", f"slides/slide{si}.xml"))
        slide_ids.append(f'<p:sldId id="{255 + si}" r:id="rId{base + si}"/>')
    default_style = ('<p:defaultTextStyle><a:defPPr><a:defRPr lang="en-US"/></a:defPPr>'
                     '<a:lvl1pPr marL="0" algn="l"><a:defRPr sz="1800" kern="1200">'
                     f'{solid(scheme("tx1"))}<a:latin typeface="+mn-lt"/></a:defRPr></a:lvl1pPr></p:defaultTextStyle>')
    pkg.add("ppt/presentation.xml", HEAD + f'<p:presentation {NS} saveSubsetFonts="1">'
            f'<p:sldMasterIdLst>{"".join(master_ids)}</p:sldMasterIdLst><p:sldIdLst>{"".join(slide_ids)}</p:sldIdLst>'
            f'<p:sldSz cx="{size[0]}" cy="{size[1]}"/><p:notesSz cx="6858000" cy="9144000"/>{default_style}</p:presentation>',
            CT + "presentation.main+xml")
    pkg.rels("ppt/presentation.xml", pres_rels)
    pkg.write(path)


def master_xml(bg, items, cmap, layout_ids, styles, hf=""):
    return (HEAD + f'<p:sldMaster {NS}><p:cSld>{bg}{tree(items)}</p:cSld>'
            f'<p:clrMap {cmap}/><p:sldLayoutIdLst>{layout_ids}</p:sldLayoutIdLst>{hf}<p:txStyles>{styles}</p:txStyles></p:sldMaster>')


def layout_xml(name, type_, items, extra_attrs="", bg="", ovr="<a:masterClrMapping/>"):
    return (HEAD + f'<p:sldLayout {NS} type="{type_}" preserve="1"{extra_attrs}><p:cSld name="{name}">{bg}{tree(items)}</p:cSld>'
            f'<p:clrMapOvr>{ovr}</p:clrMapOvr></p:sldLayout>')


DARK_MAP = ('bg1="dk1" tx1="lt1" bg2="dk2" tx2="lt2" accent1="accent1" accent2="accent2" accent3="accent3" '
            'accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"')
LIGHT_MAP = ('bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" '
             'accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"')

TITLE = (1_066_800, 609_600, 10_058_400, 1_143_000)
BODY = (1_066_800, 1_981_200, 10_058_400, 3_962_400)
DATE = (1_066_800, 6_248_400, 2_743_200, 365_125)
FOOTER = (4_038_600, 6_248_400, 4_114_800, 365_125)
NUMBER = (8_382_000, 6_248_400, 2_743_200, 365_125)


def footers(ids, colour):
    style = lambda algn: f'<a:lvl1pPr algn="{algn}"><a:defRPr sz="1200">{solid(colour)}</a:defRPr></a:lvl1pPr>'
    return [
        ph(ids, "Date Placeholder", "dt", 2, DATE, lst=style("l")),
        ph(ids, "Footer Placeholder", "ftr", 3, FOOTER, lst=style("ctr")),
        ph(ids, "Slide Number Placeholder", "sldNum", 4, NUMBER, lst=style("r"),
           text='<a:p><a:fld id="{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}" type="slidenum"><a:rPr lang="en-US"/><a:t>‹#›</a:t></a:fld></a:p>'),
    ]


def slide_footers(ids, footer_text):
    return [
        ph(ids, "Footer Placeholder", "ftr", 3, text=para(footer_text)),
        ph(ids, "Slide Number Placeholder", "sldNum", 4,
           text='<a:p><a:fld id="{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}" type="slidenum"><a:rPr lang="en-US"/><a:t>1</a:t></a:fld></a:p>'),
    ]


def bullets(*lines):
    return "".join(para(t) if lvl == 0 else para(t, f' lvl="{lvl}"') for lvl, t in lines)


# --- Midnight ---

def midnight(path):
    colours = ["141824", "FFFFFF", "232A3B", "C9D1E0", "F2A93B", "3BB2F2", "7BD88F", "E05D5D", "B48EF0", "F0E68C", "3BB2F2", "B48EF0"]
    ids = Ids()
    styles = (f'<p:titleStyle><a:lvl1pPr algn="l"><a:buNone/><a:defRPr sz="4000" b="1">{solid(scheme("accent1"))}<a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>'
              f'<p:bodyStyle>{levels([2400, 2000, 1800], scheme("tx2"), "+mn-lt", bullet="▪")}</p:bodyStyle>'
              f'<p:otherStyle><a:lvl1pPr><a:defRPr sz="1800">{solid(scheme("tx1"))}<a:latin typeface="+mn-lt"/></a:defRPr></a:lvl1pPr></p:otherStyle>')
    m_items = [
        ph(ids, "Title Placeholder 1", "title", None, TITLE, bodypr='<a:bodyPr anchor="b"/>'),
        ph(ids, "Text Placeholder 2", "body", 1, BODY),
        *footers(ids, scheme("tx2", '<a:lumMod val="75000"/>')),
        picture(ids, "Logo", "rId7", (11_201_400, 228_600, 685_800, 685_800)),
        line(ids, "Accent Rule", (1_066_800, 1_828_800, 10_058_400, 0), scheme("accent1")),
    ]
    bg = '<p:bg><p:bgPr><a:blipFill dpi="0" rotWithShape="1"><a:blip r:embed="rId6"/><a:srcRect/><a:stretch><a:fillRect/></a:stretch></a:blipFill><a:effectLst/></p:bgPr></p:bg>'
    hf = '<p:hf hdr="0" dt="0"/>'
    master = lambda lids: master_xml(bg, m_items, DARK_MAP, lids, styles, hf)
    lids = Ids()
    grad = ('<a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0">' + scheme("accent1") + '</a:gs>'
            '<a:gs pos="100000">' + scheme("accent2") + '</a:gs></a:gsLst><a:lin ang="0" scaled="0"/></a:gradFill>')
    title_slide = layout_xml("Title Slide", "title", [
        shape(lids, "Band", "rect", (0, 5_029_200, EMU_W, 457_200), grad),
        ph(lids, "Title 1", "ctrTitle", None, (1_524_000, 1_600_200, 9_144_000, 1_828_800),
           lst=f'<a:lvl1pPr algn="ctr"><a:defRPr sz="5400"/></a:lvl1pPr>', bodypr='<a:bodyPr anchor="b"/>'),
        ph(lids, "Subtitle 2", "subTitle", 1, (1_524_000, 3_505_200, 9_144_000, 1_143_000),
           lst=f'<a:lvl1pPr marL="0" indent="0" algn="ctr"><a:buNone/><a:defRPr sz="2400">{solid(scheme("accent2"))}</a:defRPr></a:lvl1pPr>'),
    ], extra_attrs=' showMasterSp="0"')
    content = layout_xml("Title and Content", "obj", [
        ph(lids, "Title 1", "title", None),
        ph(lids, "Content Placeholder 2", None, 1),
        ph(lids, "Footer Placeholder 4", "ftr", 11),
        ph(lids, "Slide Number Placeholder 5", "sldNum", 12),
    ])
    section = layout_xml("Section Header", "secHead", [
        ph(lids, "Title 1", "title", None, (1_066_800, 2_743_200, 10_058_400, 1_371_600), lst='<a:lvl1pPr><a:defRPr sz="4800"/></a:lvl1pPr>'),
        ph(lids, "Text Placeholder 2", "body", 1, (1_066_800, 4_191_000, 10_058_400, 762_000),
           lst='<a:lvl1pPr marL="0" indent="0"><a:buNone/><a:defRPr sz="2000"/></a:lvl1pPr>'),
    ], bg=f'<p:bg><p:bgPr>{solid(scheme("bg2"))}<a:effectLst/></p:bgPr></p:bg>')
    blank = layout_xml("Blank", "blank", [])
    files = {"ppt/media/image1.png": png(160, 90, night_sky), "ppt/media/image2.png": png(64, 64, logo)}
    masters = [{
        "theme": theme_xml("Midnight", colours, "Liberation Sans", "Liberation Sans"),
        "master": master,
        "layouts": [("title", title_slide, []), ("content", content, []), ("section", section, []), ("blank", blank, [])],
        "media": [("image", "../media/image1.png"), ("image", "../media/image2.png")],
        "files": files,
    }]
    s = Ids()
    slides = [
        ("title", [ph(s, "Title 1", "ctrTitle", None, text=para("Quarterly Review")),
                   ph(s, "Subtitle 2", "subTitle", 1, text=para("Midnight template"))], "", "", []),
        ("content", [ph(s, "Title 1", "title", None, text=para("Highlights")),
                     ph(s, "Content Placeholder 2", None, 1, text=bullets((0, "Revenue up 12%"), (1, "Strong in the north"), (0, "Two new hires"))),
                     *slide_footers(s, "Midnight Co.")], "", "", []),
        ("section", [ph(s, "Title 1", "title", None, text=para("Next Steps")),
                     ph(s, "Text Placeholder 2", "body", 1, text=para("Plans for the coming quarter"))], "", "", []),
        ("content", [ph(s, "Title 1", "title", None, (1_066_800, 304_800, 6_096_000, 914_400), text=para("Moved title")),
                     ph(s, "Content Placeholder 2", None, 1, text=bullets((0, "A slide whose title has a place of its own")))], "", "", []),
    ]
    build(path, masters, slides)


# --- Daylight ---

def daylight(path):
    colours = ["222222", "FFFFFF", "33415C", "EEF2F0", "0F6E56", "E8613C", "2F80ED", "F2C94C", "9B51E0", "27AE60", "2F80ED", "9B51E0"]
    ids = Ids()
    styles = (f'<p:titleStyle><a:lvl1pPr algn="l"><a:buNone/><a:defRPr sz="3600">{solid(scheme("tx1"))}<a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>'
              f'<p:bodyStyle>{levels([2000, 1800, 1600], scheme("tx2"), "+mn-lt", bullet="–")}</p:bodyStyle>'
              f'<p:otherStyle><a:lvl1pPr><a:defRPr sz="1800">{solid(scheme("tx1"))}<a:latin typeface="+mn-lt"/></a:defRPr></a:lvl1pPr></p:otherStyle>')
    m_items = [
        ph(ids, "Title Placeholder 1", "title", None, TITLE, bodypr='<a:bodyPr anchor="ctr"/>'),
        ph(ids, "Text Placeholder 2", "body", 1, BODY),
        *footers(ids, scheme("tx2")),
        text_box(ids, "Brand", (457_200, 6_400_800, 2_286_000, 304_800),
                 f'<a:p><a:r><a:rPr lang="en-US" sz="1200" b="1">{solid(scheme("accent2"))}</a:rPr><a:t>DAYLIGHT</a:t></a:r></a:p>'),
    ]
    bg = f'<p:bg><p:bgRef idx="1001">{scheme("bg1")}</p:bgRef></p:bg>'
    hf = '<p:hf hdr="0" dt="0" sldNum="0"/>'
    master = lambda lids: master_xml(bg, m_items, LIGHT_MAP, lids, styles, hf)
    lids = Ids()
    bar_rect = (0, 0, EMU_W, 1_600_200)
    white_title = f'<a:lvl1pPr><a:defRPr>{solid(scheme("bg1"))}</a:defRPr></a:lvl1pPr>'
    pattern = ('<a:pattFill prst="ltUpDiag"><a:fgClr>' + scheme("accent2") + '</a:fgClr><a:bgClr>' + scheme("bg1") + '</a:bgClr></a:pattFill>')

    def bar(ids_):
        return shape(ids_, "Title Bar", "rect", bar_rect, solid(scheme("accent1")))

    title_slide = layout_xml("Title Slide", "title", [
        shape(lids, "Title Bar", "rect", (0, 0, EMU_W, 3_429_000), solid(scheme("accent1"))),
        ph(lids, "Title 1", "ctrTitle", None, (914_400, 1_143_000, 10_363_200, 1_600_200), lst=f'<a:lvl1pPr algn="ctr"><a:defRPr sz="4400">{solid(scheme("bg1"))}</a:defRPr></a:lvl1pPr>'),
        ph(lids, "Subtitle 2", "subTitle", 1, (914_400, 3_886_200, 10_363_200, 1_143_000),
           lst='<a:lvl1pPr marL="0" indent="0" algn="ctr"><a:buNone/><a:defRPr sz="2400"/></a:lvl1pPr>'),
    ])
    content = layout_xml("Title and Content", "obj", [
        bar(lids),
        ph(lids, "Title 1", "title", None, (457_200, 228_600, 11_277_600, 1_143_000), lst=white_title),
        ph(lids, "Content Placeholder 2", None, 1, BODY),
    ])
    two = layout_xml("Two Content", "twoObj", [
        bar(lids),
        ph(lids, "Title 1", "title", None, (457_200, 228_600, 11_277_600, 1_143_000), lst=white_title),
        ph(lids, "Content Placeholder 2", None, 1, (457_200, 1_981_200, 5_486_400, 3_962_400)),
        ph(lids, "Content Placeholder 3", None, 2, (6_248_400, 1_981_200, 5_486_400, 3_962_400)),
        shape(lids, "Strip", "rect", (0, 6_172_200, EMU_W, 76_200), pattern),
    ])
    title_only = layout_xml("Title Only", "titleOnly", [
        bar(lids),
        ph(lids, "Title 1", "title", None, (457_200, 228_600, 11_277_600, 1_143_000), lst=white_title),
    ])
    quote = layout_xml("Quote", "cust", [
        shape(lids, "Quote Mark", "ellipse", (533_400, 1_524_000, 914_400, 914_400), solid(scheme("accent2"))),
        ph(lids, "Text Placeholder 1", "body", 13, (1_752_600, 1_524_000, 8_686_800, 2_286_000),
           lst=f'<a:lvl1pPr marL="0" indent="0"><a:buNone/><a:defRPr sz="3200" i="1">{solid(scheme("accent1"))}<a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr>'),
    ])
    masters = [{
        "theme": theme_xml("Daylight", colours, "Liberation Serif", "Liberation Sans"),
        "master": master,
        "layouts": [("title", title_slide, []), ("content", content, []), ("two", two, []), ("titleonly", title_only, []), ("quote", quote, [])],
    }]
    s = Ids()
    slides = [
        ("title", [ph(s, "Title 1", "ctrTitle", None, text=para("Field Notes")),
                   ph(s, "Subtitle 2", "subTitle", 1, text=para("Daylight template"))], "", "", []),
        ("content", [ph(s, "Title 1", "title", None, text=para("What we saw")),
                     ph(s, "Content Placeholder 2", None, 1, text=bullets((0, "Bright mornings"), (0, "Long afternoons"), (1, "Some rain")))], "", "", []),
        ("two", [ph(s, "Title 1", "title", None, text=para("Before and after")),
                 ph(s, "Content Placeholder 2", None, 1, text=bullets((0, "Before"))),
                 ph(s, "Content Placeholder 3", None, 2, text=bullets((0, "After")))], "", "", []),
        ("quote", [ph(s, "Text Placeholder 1", "body", 13, text=para("Light is the first of painters."))], "", "", []),
    ]
    build(path, masters, slides)


# --- Duo: two masters ---

def duo(path):
    light = ["1F2937", "FFFFFF", "374151", "F3F4F6", "2563EB", "DB2777", "059669", "D97706", "7C3AED", "DC2626", "2563EB", "7C3AED"]
    dark = ["0B0F19", "F9FAFB", "1F2937", "D1D5DB", "22D3EE", "F472B6", "34D399", "FBBF24", "A78BFA", "F87171", "22D3EE", "A78BFA"]

    def styles(title_colour, body_colour):
        return (f'<p:titleStyle><a:lvl1pPr algn="l"><a:buNone/><a:defRPr sz="3600">{solid(title_colour)}<a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>'
                f'<p:bodyStyle>{levels([2200, 2000], body_colour, "+mn-lt", bullet="•")}</p:bodyStyle>'
                f'<p:otherStyle><a:lvl1pPr><a:defRPr sz="1800">{solid(scheme("tx1"))}</a:defRPr></a:lvl1pPr></p:otherStyle>')

    a = Ids()
    a_items = [ph(a, "Title Placeholder 1", "title", None, TITLE), ph(a, "Text Placeholder 2", "body", 1, BODY),
               shape(a, "Corner", "rect", (0, 0, 228_600, EMU_H), solid(scheme("accent1")))]
    a_master = lambda lids: master_xml(f'<p:bg><p:bgPr>{solid(scheme("bg1"))}<a:effectLst/></p:bgPr></p:bg>', a_items, LIGHT_MAP, lids,
                                       styles(scheme("accent1"), scheme("tx1")))
    la = Ids()
    a_title = layout_xml("Title Slide", "title", [
        ph(la, "Title 1", "ctrTitle", None, (1_524_000, 2_286_000, 9_144_000, 1_371_600), lst='<a:lvl1pPr algn="ctr"/>'),
        ph(la, "Subtitle 2", "subTitle", 1, (1_524_000, 3_810_000, 9_144_000, 914_400), lst='<a:lvl1pPr marL="0" indent="0" algn="ctr"><a:buNone/></a:lvl1pPr>'),
    ])
    a_content = layout_xml("Title and Content", "obj", [ph(la, "Title 1", "title", None), ph(la, "Content Placeholder 2", None, 1)])

    b = Ids()
    shadow = '<a:effectLst><a:outerShdw blurRad="76200" dist="38100" dir="2700000"><a:srgbClr val="000000"><a:alpha val="40000"/></a:srgbClr></a:outerShdw></a:effectLst>'
    group = ('<p:grpSp><p:nvGrpSpPr><p:cNvPr id="40" name="Badge"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
             '<p:grpSpPr><a:xfrm><a:off x="10668000" y="5486400"/><a:ext cx="1066800" cy="914400"/>'
             '<a:chOff x="0" y="0"/><a:chExt cx="2133600" cy="1828800"/></a:xfrm></p:grpSpPr>'
             + shape(b, "Badge Back", "rect", (0, 0, 2_133_600, 1_828_800), solid(scheme("accent2")), extra=shadow)
             + shape(b, "Badge Dot", "ellipse", (533_400, 457_200, 1_066_800, 914_400), solid(scheme("bg1")))
             + '</p:grpSp>')
    b_items = [ph(b, "Title Placeholder 1", "title", None, TITLE), ph(b, "Text Placeholder 2", "body", 1, BODY), group]
    b_master = lambda lids: master_xml(f'<p:bg><p:bgPr>{solid(scheme("bg1"))}<a:effectLst/></p:bgPr></p:bg>', b_items, DARK_MAP, lids,
                                       styles(scheme("accent1"), scheme("tx2")))
    lb = Ids()
    b_title = layout_xml("Dark Title", "title", [
        shape(lb, "Halo", "ellipse", (4_572_000, 685_800, 3_048_000, 3_048_000), "<a:noFill/>",
              line=f'<a:ln w="38100">{solid(scheme("accent1"))}</a:ln>'),
        ph(lb, "Title 1", "ctrTitle", None, (1_524_000, 3_886_200, 9_144_000, 1_143_000), lst='<a:lvl1pPr algn="ctr"/>'),
    ])
    b_content = layout_xml("Dark Content", "obj", [ph(lb, "Title 1", "title", None), ph(lb, "Content Placeholder 2", None, 1)])
    masters = [
        {"theme": theme_xml("Duo Light", light, "Liberation Serif", "Liberation Sans"), "master": a_master,
         "layouts": [("a-title", a_title, []), ("a-content", a_content, [])]},
        {"theme": theme_xml("Duo Dark", dark, "Liberation Sans", "Liberation Sans"), "master": b_master,
         "layouts": [("b-title", b_title, []), ("b-content", b_content, [])]},
    ]
    s = Ids()
    slides = [
        ("a-title", [ph(s, "Title 1", "ctrTitle", None, text=para("Two Masters")), ph(s, "Subtitle 2", "subTitle", 1, text=para("Light and dark"))], "", "", []),
        ("a-content", [ph(s, "Title 1", "title", None, text=para("On the light master")), ph(s, "Content Placeholder 2", None, 1, text=bullets((0, "One"), (0, "Two")))], "", "", []),
        ("b-title", [ph(s, "Title 1", "ctrTitle", None, text=para("Dark Side"))], "", "", []),
        ("b-content", [ph(s, "Title 1", "title", None, text=para("On the dark master")), ph(s, "Content Placeholder 2", None, 1, text=bullets((0, "Three"), (1, "Four")))], "", "", []),
    ]
    build(path, masters, slides)


# --- Limits and fallbacks ---

def limits(path):
    """Nine masters (one over MAX_MASTERS), 34 layouts on the first (two
    over MAX_MASTER_LAYOUTS), 70 art objects on its master (six over
    MAX_ART_OBJECTS), on a 4:3 slide, with a slide that has a numbered
    list, vertical text, a rotated shape, a table, a custom shape, a
    dashed line, a tiled picture background and a slide colour map."""
    colours = ["000000", "FFFFFF", "1F497D", "EEECE1", "4F81BD", "C0504D", "9BBB59", "8064A2", "4BACC6", "F79646", "0000FF", "800080"]
    styles = (f'<p:titleStyle><a:lvl1pPr><a:defRPr sz="4400">{solid(scheme("tx1"))}<a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>'
              f'<p:bodyStyle>{levels([3200, 2800], scheme("tx1"), "+mn-lt", bullet="•")}</p:bodyStyle><p:otherStyle/>')
    masters = []
    for mi in range(9):
        ids = Ids()
        items = [ph(ids, "Title", "title", None, (457_200, 274_638, 8_229_600, 1_143_000)),
                 ph(ids, "Body", "body", 1, (457_200, 1_600_200, 8_229_600, 4_525_963))]
        if mi == 0:
            for k in range(70):
                items.append(shape(ids, f"Dot {k}", "rect", (100_000 * k, 6_600_000, 90_000, 90_000), solid(scheme("accent1"))))
        bg = f'<p:bg><p:bgPr>{solid(scheme("bg1"))}<a:effectLst/></p:bgPr></p:bg>'
        master = (lambda items_, bg_: lambda lids: master_xml(bg_, items_, LIGHT_MAP, lids, styles))(items, bg)
        layouts = []
        count = 34 if mi == 0 else 1
        lids = Ids()
        for li in range(count):
            layouts.append((f"m{mi}-l{li}", layout_xml(f"Layout {li + 1}", "obj" if li == 0 else "cust",
                                                       [ph(lids, "Title", "title", None), ph(lids, "Body", "body", 1)]), []))
        masters.append({"theme": theme_xml(f"Limit {mi + 1}", colours, "Liberation Sans", "Liberation Serif"), "master": master,
                        "layouts": layouts})
    tile = png(4, 4, lambda x, y: (200, 30, 30, 255) if (x + y) % 2 else (30, 30, 200, 255))
    masters[0]["files"] = {"ppt/media/tile.png": tile}
    s = Ids()
    numbered = ('<a:p><a:pPr><a:buAutoNum type="arabicPeriod"/></a:pPr><a:r><a:rPr lang="en-US"/><a:t>First</a:t></a:r></a:p>'
                '<a:p><a:pPr><a:buAutoNum type="arabicPeriod"/></a:pPr><a:r><a:rPr lang="en-US"/><a:t>Second</a:t></a:r></a:p>')
    rotated = ('<p:sp><p:nvSpPr><p:cNvPr id="90" name="Turned"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>'
               '<a:xfrm rot="2700000"><a:off x="914400" y="914400"/><a:ext cx="914400" cy="914400"/></a:xfrm>'
               f'<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>{solid(srgb("00AA00"))}</p:spPr></p:sp>')
    custom = ('<p:sp><p:nvSpPr><p:cNvPr id="91" name="Freeform"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>'
              f'{xfrm(2_000_000, 914_400, 914_400, 914_400)}<a:custGeom><a:pathLst><a:path w="10" h="10"><a:moveTo><a:pt x="0" y="0"/></a:moveTo>'
              f'<a:lnTo><a:pt x="10" y="10"/></a:lnTo></a:path></a:pathLst></a:custGeom>{solid(srgb("AA0000"))}</p:spPr></p:sp>')
    table = ('<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="92" name="Table"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>'
             '<p:xfrm><a:off x="3000000" y="914400"/><a:ext cx="914400" cy="914400"/></p:xfrm>'
             '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"/></a:graphic></p:graphicFrame>')
    dashed = ('<p:cxnSp><p:nvCxnSpPr><p:cNvPr id="93" name="Dashes"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr>'
              f'{xfrm(457_200, 5_000_000, 4_000_000, 0)}<a:prstGeom prst="line"><a:avLst/></a:prstGeom>'
              f'<a:ln w="12700"><a:solidFill>{srgb("333333")}</a:solidFill><a:prstDash val="dash"/></a:ln></p:spPr></p:cxnSp>')
    vertical = text_box(s, "Sideways", (6_000_000, 914_400, 457_200, 2_000_000), para("Up"))
    vertical = vertical.replace('<a:bodyPr wrap="square"', '<a:bodyPr vert="vert270" wrap="square"')
    tiled = ('<p:bg><p:bgPr><a:blipFill><a:blip r:embed="rId2"/><a:tile tx="0" ty="0" sx="100000" sy="100000"/></a:blipFill>'
             '<a:effectLst/></p:bgPr></p:bg>')
    slides = [
        ("m0-l0", [ph(s, "Title", "title", None, text=para("Limits")), ph(s, "Body", "body", 1, text=numbered),
                   rotated, custom, table, dashed, vertical], "", tiled, [("rId2", "image", "../media/tile.png")],
         '<a:overrideClrMapping bg1="dk1" tx1="lt1" bg2="dk2" tx2="lt2" accent1="accent1" accent2="accent2" accent3="accent3" '
         'accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>'),
        ("m8-l0", [ph(s, "Title", "title", None, text=para("On the ninth master"))], "", "", []),
    ]
    build(path, masters, slides, size=(9_144_000, 6_858_000))


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent
    out.mkdir(parents=True, exist_ok=True)
    midnight(out / "midnight.pptx")
    daylight(out / "daylight.pptx")
    duo(out / "duo.pptx")
    limits(out / "limits.pptx")
    for name in ("midnight", "daylight", "duo", "limits"):
        print(out / f"{name}.pptx", (out / f"{name}.pptx").stat().st_size, "bytes")


if __name__ == "__main__":
    main()
