#!/usr/bin/env python3
"""Writes hostile and broken PPTX packages for the importer's hardening test.

    make_fixtures.py <out-dir>

Each fixture is built from tests/fixtures/templates/midnight.pptx (a file
with a template of its own) or from a minimal package without a master,
which takes the importer's plain path, so both paths meet every attack.
They are generated rather than kept in git: several decompress to
gigabytes and are only small because they compress so well.

A fixture's name says what it attacks. expectations.txt lists, for some,
what the importer must say about it (see run.py).
"""

import io
import os
import random
import struct
import sys
import warnings
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MIDNIGHT = ROOT / "tests" / "fixtures" / "templates" / "midnight.pptx"

NS = (
    'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"'
)
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
MB = 1024 * 1024


def rels(*items: tuple[str, str, str], external: set[str] = frozenset()) -> bytes:
    out = [HEAD, '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">']
    for rid, kind, target in items:
        mode = ' TargetMode="External"' if rid in external else ""
        out.append(f'<Relationship Id="{rid}" Type="{REL}/{kind}" Target="{target}"{mode}/>')
    out.append("</Relationships>")
    return "".join(out).encode()


def presentation(slide_rids: list[str], masters: list[str] = ()) -> bytes:
    m = "".join(f'<p:sldMasterId id="{2147483648 + i}" r:id="{rid}"/>' for i, rid in enumerate(masters))
    s = "".join(f'<p:sldId id="{256 + i}" r:id="{rid}"/>' for i, rid in enumerate(slide_rids))
    master_list = f"<p:sldMasterIdLst>{m}</p:sldMasterIdLst>" if masters else ""
    return (
        f"{HEAD}<p:presentation {NS}>{master_list}<p:sldIdLst>{s}</p:sldIdLst>"
        '<p:sldSz cx="12192000" cy="6858000"/></p:presentation>'
    ).encode()


def slide(tree: str = "", extra: str = "") -> bytes:
    return (
        f"{HEAD}<p:sld {NS}><p:cSld>{extra}<p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/>"
        f"<p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>{tree}</p:spTree></p:cSld></p:sld>"
    ).encode()


def title(text: str = "Title", sid: int = 2) -> str:
    return (
        f'<p:sp><p:nvSpPr><p:cNvPr id="{sid}" name="Title 1"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>'
        f"<p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:t>{text}</a:t></a:r></a:p></p:txBody></p:sp>"
    )


def rect(i: int, x="0", y="0", cx="914400", cy="914400", extra_pr="", body="") -> str:
    return (
        f'<p:sp><p:nvSpPr><p:cNvPr id="{i}" name="R{i}"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
        f'<p:spPr><a:xfrm><a:off x="{x}" y="{y}"/><a:ext cx="{cx}" cy="{cy}"/></a:xfrm>'
        f'<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>{extra_pr}</p:spPr>{body}</p:sp>'
    )


def pic(i: int, rid: str = "rIdImg", nv_extra: str = "") -> str:
    return (
        f'<p:pic><p:nvPicPr><p:cNvPr id="{i}" name="P{i}"/><p:cNvPicPr/><p:nvPr>{nv_extra}</p:nvPr></p:nvPicPr>'
        f'<p:blipFill><a:blip r:embed="{rid}"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
        f'<p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/></a:xfrm>'
        f'<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>'
    )


def frame(i: int, uri: str, inner: str = "") -> str:
    return (
        f'<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="{i}" name="F{i}"/><p:cNvGraphicFramePr/><p:nvPr/>'
        f'</p:nvGraphicFramePr><p:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/></p:xfrm>'
        f'<a:graphic><a:graphicData uri="{uri}">{inner}</a:graphicData></a:graphic></p:graphicFrame>'
    )


def group(inner: str, i: int = 50) -> str:
    return (
        f'<p:grpSp><p:nvGrpSpPr><p:cNvPr id="{i}" name="G{i}"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        f'<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/>'
        f'<a:chOff x="0" y="0"/><a:chExt cx="914400" cy="914400"/></a:xfrm></p:grpSpPr>{inner}</p:grpSp>'
    )


def png(width: int, height: int, idat: bytes | None = None, text: bytes = b"") -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    if idat is None:
        raw = b"".join(b"\x00" + b"\x00\x00\x00" * width for _ in range(height))
        idat = zlib.compress(raw, 9)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    extra = chunk(b"tEXt", b"Comment\x00" + text) if text else b""
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + extra + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def huge_png(width: int, height: int, text: bytes = b"") -> bytes:
    # Rows of zeros deflate about 1000:1, so the decoded size is what costs.
    comp = zlib.compressobj(9)
    row = b"\x00" * (1 + 3 * width)
    out = [comp.compress(row) for _ in range(height)]
    out.append(comp.flush())
    return png(width, height, b"".join(out), text)


TINY_PNG = png(2, 2)


def plain(slides: dict[str, bytes], order: list[str] | None = None, slide_rels: dict[str, bytes] | None = None,
          more: dict[str, bytes] | None = None) -> dict[str, bytes]:
    """A package without a master: the importer's plain path."""
    names = list(slides)
    order = order if order is not None else [f"rId{i + 1}" for i in range(len(names))]
    parts = {
        "[Content_Types].xml": f'{HEAD}<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>'.encode(),
        "_rels/.rels": rels(("rId1", "officeDocument", "ppt/presentation.xml")),
        "ppt/presentation.xml": presentation(order),
        "ppt/_rels/presentation.xml.rels": rels(*[(f"rId{i + 1}", "slide", f"slides/{n}") for i, n in enumerate(names)]),
    }
    for n, body in slides.items():
        parts[f"ppt/slides/{n}"] = body
    for n, body in (slide_rels or {}).items():
        parts[f"ppt/slides/_rels/{n}.rels"] = body
    parts.update(more or {})
    return parts


def midnight() -> dict[str, bytes]:
    with zipfile.ZipFile(MIDNIGHT) as z:
        return {i.filename: z.read(i.filename) for i in z.infolist()}


def zip_bytes(parts, stored: set[str] = frozenset(), level: int = 9) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        items = parts.items() if isinstance(parts, dict) else parts
        for name, data in items:
            info = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))
            if name in stored:
                info.compress_type = zipfile.ZIP_STORED
            else:
                info.compress_type = zipfile.ZIP_DEFLATED
                info._compresslevel = level
            z.writestr(info, data)
    return buf.getvalue()


def patch_central(data: bytes, name: str, **fields) -> bytes:
    """Rewrites fields of name's central and local headers."""
    b = bytearray(data)
    key = name.encode()
    at = 0
    while True:
        at = b.find(b"PK\x01\x02", at)
        if at < 0:
            raise KeyError(name)
        nlen = struct.unpack_from("<H", b, at + 28)[0]
        if bytes(b[at + 46:at + 46 + nlen]) == key:
            break
        at += 4
    local = struct.unpack_from("<I", b, at + 42)[0]
    offsets = {"method": (10, 8, "<H"), "crc": (16, 14, "<I"), "csize": (20, 18, "<I"), "size": (24, 22, "<I"), "flags": (8, 6, "<H")}
    for f, v in fields.items():
        c, l, fmt = offsets[f]
        struct.pack_into(fmt, b, at + c, v)
        struct.pack_into(fmt, b, local + l, v)
    return bytes(b)


def with_slide1(parts: dict[str, bytes], body: bytes) -> dict[str, bytes]:
    out = dict(parts)
    out["ppt/slides/slide1.xml"] = body
    return out


def nested(open_tag: str, close_tag: str, depth: int, core: str = "") -> str:
    return open_tag * depth + core + close_tag * depth


def build() -> dict[str, bytes]:
    f: dict[str, bytes] = {}
    base = zip_bytes(midnight())
    plain_ok = plain({"slide1.xml": slide(title("Plain") + rect(3))})

    # --- Not a package, or a broken one ---
    f["empty"] = b""
    f["garbage"] = random.Random(1).randbytes(4096)
    f["only-end-record"] = b"PK\x05\x06" + struct.pack("<HHHHIIH", 0, 0, 0xFFFF, 0xFFFF, 0xFFFFFFF0, 0xFFFFFFF0, 0)
    for frac in (10, 50, 90):
        f[f"truncated-{frac}pct"] = base[: len(base) * frac // 100]
    f["truncated-last-byte"] = base[:-1]
    f["truncated-before-end-record"] = base[: base.rfind(b"PK\x05\x06")]
    f["no-presentation"] = zip_bytes({k: v for k, v in midnight().items() if k != "ppt/presentation.xml"})
    f["no-presentation-rels"] = zip_bytes({k: v for k, v in midnight().items() if k != "ppt/_rels/presentation.xml.rels"})
    f["missing-slide-part"] = zip_bytes({k: v for k, v in midnight().items() if k != "ppt/slides/slide2.xml"})
    f["missing-layout-and-master"] = zip_bytes({k: v for k, v in midnight().items() if "slideLayout" not in k and "slideMaster" not in k or "_rels/presentation" in k})
    f["lying-uncompressed-size"] = patch_central(base, "ppt/slides/slide1.xml", size=10)
    f["lying-huge-size"] = patch_central(base, "ppt/slides/slide1.xml", size=0xFFFFFFF0)
    f["bad-crc"] = patch_central(base, "ppt/slides/slide1.xml", crc=0x12345678)
    f["unknown-method"] = patch_central(base, "ppt/slides/slide1.xml", method=99)
    f["encrypted-flag"] = patch_central(base, "ppt/presentation.xml", flags=1)
    dup = list(midnight().items()) + [("ppt/slides/slide1.xml", b"<not xml")]
    f["duplicate-entries"] = zip_bytes(dup)
    dup_first = [("ppt/presentation.xml", b"\xff\xfe garbage")] + list(midnight().items())
    f["duplicate-entries-bad-first"] = zip_bytes(dup_first)
    many = list(plain_ok.items()) + [(f"junk/{i}", b"") for i in range(40_000)]
    f["many-entries"] = zip_bytes(many, stored={n for n, _ in many})

    # --- Bombs: small files that decompress or expand to a lot ---
    # Each part is under the per-part limits; together they are not.
    pad = " " * (15 * MB)
    f["bomb-one-slide-200-times"] = zip_bytes(plain({"slide1.xml": slide(title("Bomb") + pad)}, order=["rId1"] * 200))
    big = {f"slide{i}.xml": slide(title(f"S{i}") + " " * (10 * MB)) for i in range(1, 41)}
    f["bomb-40-big-slides"] = zip_bytes(plain(big))
    f["bomb-huge-part"] = zip_bytes(plain({"slide1.xml": slide(title("Tags") + "<a:x/>" * (10 * MB))}))
    f["bomb-many-tags"] = zip_bytes(plain({"slide1.xml": slide(title("Tags") + "<a:x/>" * 600_000)}))
    blob = b"\x89PNG\r\n\x1a\n" + b"\x00" * (23 * MB)
    pics = "".join(pic(10 + i) for i in range(150))
    srels = rels(("rIdImg", "image", "../media/blob.png"))
    f["bomb-picture-reused-plain"] = zip_bytes(plain(
        {f"slide{i}.xml": slide(title("Pics") + pics) for i in range(1, 41)},
        slide_rels={f"slide{i}.xml": srels for i in range(1, 41)},
        more={"ppt/media/blob.png": blob}))
    mid = midnight()
    for i in range(1, 5):
        mid[f"ppt/media/giant{i}.png"] = huge_png(8192, 8192, str(i).encode())  # distinct bytes, same pixels
    mid["ppt/slides/slide1.xml"] = slide(title("Giant") + "".join(pic(10 + i, f"rIdG{i}") for i in range(1, 5)))
    mid["ppt/slides/_rels/slide1.xml.rels"] = rels(
        ("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
        *[(f"rIdG{i}", "image", f"../media/giant{i}.png") for i in range(1, 5)])
    f["bomb-giant-pictures"] = zip_bytes(mid)
    # 70 distinct pictures of 4096 x 4096 are 2^30 pixels and more.
    distinct = midnight()
    tile = huge_png(4096, 4096)
    for i in range(1, 71):
        distinct[f"ppt/media/p{i}.png"] = tile[:33] + png(1, 1, b"", str(i).encode())[33:-24] + tile[33:]
    distinct["ppt/slides/slide1.xml"] = slide(title("Many") + "".join(pic(10 + i, f"rIdP{i}") for i in range(1, 71)))
    distinct["ppt/slides/_rels/slide1.xml.rels"] = rels(
        ("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
        *[(f"rIdP{i}", "image", f"../media/p{i}.png") for i in range(1, 71)])
    f["bomb-many-large-pictures"] = zip_bytes(distinct)

    # --- XML that is deep, huge or hostile ---
    deep_text = (
        '<p:sp><p:nvSpPr><p:cNvPr id="9" name="Date"/><p:cNvSpPr/><p:nvPr><p:ph type="dt"/></p:nvPr></p:nvSpPr>'
        "<p:spPr/><p:txBody><a:bodyPr/><a:p>" + nested("<a:x>", "</a:x>", 200_000) + "</a:p></p:txBody></p:sp>"
    )
    f["deep-xml-plain"] = zip_bytes(plain({"slide1.xml": slide(title("Deep") + deep_text)}))
    f["deep-xml-template"] = zip_bytes(with_slide1(midnight(), slide(title("Deep") + deep_text)))
    grp_open = '<p:grpSp><p:nvGrpSpPr><p:cNvPr id="5" name="G"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>'
    f["deep-groups"] = zip_bytes(with_slide1(midnight(), slide(title("Groups") + nested("<p:grpSp>", "</p:grpSp>", 200_000, rect(3)))))
    f["deep-groups-shallow"] = zip_bytes(with_slide1(midnight(), slide(title("Groups") + nested(grp_open, "</p:grpSp>", 40, rect(3)))))
    alt = '<mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Fallback>'
    f["deep-alternate-content"] = zip_bytes(with_slide1(midnight(), slide(title("Alt") + nested(alt, "</mc:Fallback></mc:AlternateContent>", 100_000, rect(3)))))
    f["deep-alternate-content-40"] = zip_bytes(with_slide1(midnight(), slide(title("Alt") + nested(alt, "</mc:Fallback></mc:AlternateContent>", 40, rect(3)))))
    name = "N" * (12 * MB)
    f["huge-attribute"] = zip_bytes(with_slide1(midnight(), slide(title("Attr") + rect(3).replace('name="R3"', f'name="{name}"'))))
    many_attrs = " ".join(f'x{i}="1"' for i in range(200))
    f["many-attributes"] = zip_bytes(with_slide1(midnight(), slide(title("Attrs") + rect(3).replace('name="R3"', f'name="R3" {many_attrs}'))))
    f["huge-text"] = zip_bytes(plain({"slide1.xml": slide(title("T" * (12 * MB)))}))
    f["huge-text-template"] = zip_bytes(with_slide1(midnight(), slide(title("T" * (12 * MB)))))
    runs = "".join("<a:r><a:rPr b=\"1\"/><a:t>x</a:t></a:r>" if i % 2 else "<a:r><a:t>y</a:t></a:r>" for i in range(60_000))
    body = f'<p:txBody><a:bodyPr/><a:p>{runs}</a:p></p:txBody>'
    f["many-runs"] = zip_bytes(plain({"slide1.xml": slide(title("Runs") + rect(3, body=body))}))
    f["many-runs-template"] = zip_bytes(with_slide1(midnight(), slide(title("Runs") + rect(3, body=body))))
    paras = "<a:p><a:pPr algn=\"r\"/><a:r><a:t>p</a:t></a:r></a:p>" * 60_000
    f["many-paragraphs"] = zip_bytes(plain({"slide1.xml": slide(title("Paras") + rect(3, body=f"<p:txBody><a:bodyPr/>{paras}</p:txBody>"))}))
    f["many-paragraphs-template"] = zip_bytes(with_slide1(midnight(), slide(title("Paras") + rect(3, body=f"<p:txBody><a:bodyPr/>{paras}</p:txBody>"))))
    laughs = (
        '<?xml version="1.0"?><!DOCTYPE p:sld [<!ENTITY lol "lol">'
        + "".join(f'<!ENTITY lol{i} "{("&lol" + str(i - 1) + ";") * 10 if i > 1 else "&lol;" * 10}">' for i in range(1, 10))
        + "]>"
    )
    f["billion-laughs"] = zip_bytes(with_slide1(midnight(), (laughs + slide(title("&lol9;")).decode().split("?>", 1)[1]).encode()))
    xxe = '<?xml version="1.0"?><!DOCTYPE p:sld [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>'
    f["external-entity"] = zip_bytes(with_slide1(midnight(), (xxe + slide(title("&xxe;")).decode().split("?>", 1)[1]).encode()))
    f["malformed-xml"] = zip_bytes(with_slide1(midnight(), b"<p:sld><p:cSld><p:spTree><p:sp attr=unquoted></p:sld"))
    f["non-utf8-text"] = zip_bytes(with_slide1(midnight(), slide(title("X")).replace(b"X", b"caf\xe9 \xff\xfe \xc0\xaf \xed\xa0\x80 \xf4\x90\x80\x80")))
    f["non-utf8-plain"] = zip_bytes(plain({"slide1.xml": slide(title("X") + rect(3).replace('name="R3"', 'name="\xff"')).replace(b"X", b"\xe9\xe9\x80")}))
    f["utf16-slide"] = zip_bytes(with_slide1(midnight(), slide(title("Wide")).decode().replace("UTF-8", "UTF-16").encode("utf-16")))
    f["nul-bytes"] = zip_bytes(with_slide1(midnight(), slide(title("a\x00b"))))
    f["control-chars-in-names"] = zip_bytes(with_slide1(midnight(), slide(title("t") + rect(3).replace('name="R3"', 'name="&#1;&#27;[31m"'))))

    # --- Relationships: missing, cyclic, or pointing out of the package ---
    def mid_rel(target: str, kind: str = "slideLayout", external: bool = False) -> bytes:
        parts = midnight()
        parts["ppt/slides/_rels/slide1.xml.rels"] = rels(("rId1", kind, target), external={"rId1"} if external else set())
        return zip_bytes(parts)

    f["rel-slide-layout-is-itself"] = mid_rel("slide1.xml")
    f["rel-slide-layout-missing"] = mid_rel("../slideLayouts/nope.xml")
    f["rel-escapes-package"] = mid_rel("../../../../../../etc/passwd")
    f["rel-absolute-path"] = mid_rel("/etc/passwd")
    f["rel-file-url"] = mid_rel("file:///etc/passwd")
    f["rel-http-url"] = mid_rel("http://127.0.0.1:9/x.xml")
    f["rel-external-mode"] = mid_rel("http://127.0.0.1:9/x.xml", external=True)
    f["rel-unc-path"] = mid_rel("\\\\server\\share\\x.xml")
    cyc = midnight()
    cyc["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = rels(
        ("rId1", "slideLayout", "slideMaster1.xml"), ("rId2", "slideLayout", "../slideLayouts/slideLayout1.xml"),
        ("rId3", "theme", "slideMaster1.xml"))
    cyc["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = rels(("rId1", "slideMaster", "../slideLayouts/slideLayout1.xml"))
    f["rel-cycle-master-layout"] = zip_bytes(cyc)
    notes = midnight()
    notes["ppt/slides/_rels/slide1.xml.rels"] = rels(("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rId2", "notesSlide", "slide1.xml"))
    f["rel-notes-is-the-slide"] = zip_bytes(notes)
    img_self = midnight()
    img_self["ppt/slides/slide1.xml"] = slide(title("Img") + pic(10, "rId1"))
    f["rel-image-is-a-layout"] = zip_bytes(img_self)
    pres_self = midnight()
    pres_self["ppt/_rels/presentation.xml.rels"] = rels(("rId1", "slideMaster", "presentation.xml"), ("rId2", "slide", "presentation.xml"))
    f["rel-everything-is-presentation"] = zip_bytes(pres_self)
    f["rel-unknown-rid"] = zip_bytes({**midnight(), "ppt/presentation.xml": midnight()["ppt/presentation.xml"].replace(b'r:id="rId3"', b'r:id="rId999"')})
    f["rel-empty-rid"] = zip_bytes({**midnight(), "ppt/presentation.xml": midnight()["ppt/presentation.xml"].replace(b'r:id="rId3"', b'r:id=""')})
    f["plain-rel-escapes"] = zip_bytes(plain({"slide1.xml": slide(title("Esc") + pic(10))},
        slide_rels={"slide1.xml": rels(("rIdImg", "image", "../../../../etc/passwd"))}))

    # --- Absurd counts and numbers ---
    p = midnight()
    p["ppt/presentation.xml"] = presentation(["rId2"] * 100_000, ["rId1"])
    f["slide-id-100000-times"] = zip_bytes(p)
    f["plain-slide-id-100000-times"] = zip_bytes(plain({"slide1.xml": slide(title("S"))}, order=["rId1"] * 100_000))
    m = midnight()
    m["ppt/presentation.xml"] = presentation(["rId2"], ["rId1"] * 5_000)
    f["master-id-5000-times"] = zip_bytes(m)
    red = '<a:solidFill><a:srgbClr val="FF0000"/></a:solidFill>'
    many_shapes = "".join(rect(10 + i, extra_pr=red) for i in range(5_000))
    f["many-shapes-plain"] = zip_bytes(plain({"slide1.xml": slide(title("Shapes") + many_shapes)}))
    f["many-shapes-template"] = zip_bytes(with_slide1(midnight(), slide(title("Shapes") + many_shapes)))
    many_groups = "".join(group(rect(10 + i, extra_pr=red), 200_000 + i) for i in range(5_000))
    f["many-groups"] = zip_bytes(with_slide1(midnight(), slide(title("Groups") + many_groups)))
    weird = [
        ("-9223372036854775808", "9223372036854775807", "99999999999999999999", "-1"),
        ("2147483647", "2147483647", "2147483647", "2147483647"),
        ("1e309", "NaN", "inf", "0x10"),
        ("", "", "", ""),
        ("-2147483648", "-2147483648", "0", "0"),
    ]
    shapes = "".join(rect(10 + i, *w, extra_pr='<a:ln w="99999999999999"/>') for i, w in enumerate(weird))
    shapes += rect(20, extra_pr='<a:prstGeom prst="roundRect"><a:avLst><a:gd name="adj" fmla="val -99999999999"/></a:avLst></a:prstGeom>')
    shapes += rect(21, body='<p:txBody><a:bodyPr lIns="-5" tIns="99999999999" rIns="x"/><a:lstStyle><a:lvl1pPr><a:defRPr sz="-7"/></a:lvl1pPr></a:lstStyle>'
                   '<a:p><a:pPr lvl="2147483647"><a:buChar char="x"/></a:pPr><a:r><a:rPr sz="99999999999"/><a:t>z</a:t></a:r></a:p></p:txBody>')
    grp = ('<p:grpSp><p:nvGrpSpPr><p:cNvPr id="30" name="G"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm rot="-2147483648">'
           '<a:off x="9223372036854775807" y="-9223372036854775808"/><a:ext cx="9223372036854775807" cy="1"/>'
           '<a:chOff x="-9223372036854775808" y="0"/><a:chExt cx="1" cy="0"/></a:xfrm></p:grpSpPr>' + rect(31) + "</p:grpSp>")
    f["absurd-numbers-plain"] = zip_bytes(plain({"slide1.xml": slide(title("Nums") + shapes)}))
    f["absurd-numbers-template"] = zip_bytes(with_slide1(midnight(), slide(title("Nums") + shapes + grp)))
    sz = midnight()
    sz["ppt/presentation.xml"] = sz["ppt/presentation.xml"].replace(b'cx="12192000" cy="6858000"', b'cx="1" cy="9223372036854775807"')
    f["absurd-slide-size"] = zip_bytes(sz)

    # --- Bad pictures ---
    def with_picture(data: bytes, template: bool = True) -> bytes:
        if template:
            parts = midnight()
            parts["ppt/media/bad.png"] = data
            parts["ppt/slides/slide1.xml"] = slide(title("Pic") + pic(10, "rIdB"))
            parts["ppt/slides/_rels/slide1.xml.rels"] = rels(("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rIdB", "image", "../media/bad.png"))
            return zip_bytes(parts)
        return zip_bytes(plain({"slide1.xml": slide(title("Pic") + pic(10, "rIdB"))},
                               slide_rels={"slide1.xml": rels(("rIdB", "image", "../media/bad.png"))},
                               more={"ppt/media/bad.png": data}))

    bad_pictures = {
        "empty": b"",
        "magic-only": b"\x89PNG\r\n\x1a\n",
        "png-huge-header": png(0x7FFFFFFF, 0x7FFFFFFF, b""),
        "png-over-cap": png(70_000, 70_000, b""),
        "png-truncated": TINY_PNG[:40],
        "png-bad-idat": png(16, 16, b"\x78\x9c\xff\xff\xff\xff"),
        "png-zero-size": png(0, 0, b""),
        "jpeg-header-only": b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00",
        "jpeg-huge-sof": b"\xff\xd8\xff\xc0\x00\x11\x08\xff\xff\xff\xff\x03\x01\x22\x00\x02\x11\x01\x03\x11\x01\xff\xd9",
        "jpeg-garbage": b"\xff\xd8" + random.Random(2).randbytes(20000),
        "gif": b"GIF89a\x01\x00\x01\x00\x00\x00\x00;",
    }
    for label, data in bad_pictures.items():
        f[f"picture-{label}"] = with_picture(data)
        f[f"picture-{label}-plain"] = with_picture(data, template=False)
    bg = midnight()
    bg["ppt/media/bad.png"] = bad_pictures["png-huge-header"]
    bg["ppt/slides/slide1.xml"] = slide(title("Bg"), extra='<p:bg><p:bgPr><a:blipFill><a:blip r:embed="rIdB"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg>')
    bg["ppt/slides/_rels/slide1.xml.rels"] = rels(("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rIdB", "image", "../media/bad.png"))
    f["picture-bad-background"] = zip_bytes(bg)

    # --- Things a preview drops, which the report must name ---
    content = (
        frame(40, "http://schemas.openxmlformats.org/drawingml/2006/table", "<a:tbl/>")
        + frame(41, "http://schemas.openxmlformats.org/drawingml/2006/chart", '<c:chart xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" r:id="rIdC"/>')
        + frame(42, "http://schemas.openxmlformats.org/drawingml/2006/diagram", "<dgm:relIds xmlns:dgm=\"http://schemas.openxmlformats.org/drawingml/2006/diagram\"/>")
        + frame(43, "http://schemas.openxmlformats.org/presentationml/2006/ole", "<p:oleObj/>")
        + pic(44, "rIdImg", nv_extra='<a:videoFile r:link="rIdV"/>')
        + pic(45, "rIdImg", nv_extra='<a:audioFile r:link="rIdA"/>')
        + group(rect(46) + rect(47))
        # A group that scales its members: kept as a group on both paths.
        + group(rect(48), 51).replace('<a:chExt cx="914400"', '<a:chExt cx="457200"')
        + '<p:contentPart r:id="rIdInk"/>'
    )
    media_rels = rels(("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rIdImg", "image", "../media/image2.png"),
                      ("rIdV", "video", "http://127.0.0.1:9/v.mp4"), ("rIdA", "audio", "../media/a.wav"), external={"rIdV"})
    rich = midnight()
    rich["ppt/slides/slide1.xml"] = slide(title("Rich") + content)
    rich["ppt/slides/_rels/slide1.xml.rels"] = media_rels
    f["rich-content-template"] = zip_bytes(rich)
    f["rich-content-plain"] = zip_bytes(plain({"slide1.xml": slide(title("Rich") + content)},
                                              slide_rels={"slide1.xml": media_rels},
                                              more={"ppt/media/image2.png": TINY_PNG}))

    # --- Groups whose child transform moves or scales their members ---
    def xgroup(inner: str, i: int, off=(0, 0), ext=(914400, 914400), ch_off=(0, 0), ch_ext=(914400, 914400), attrs="") -> str:
        return (
            f'<p:grpSp><p:nvGrpSpPr><p:cNvPr id="{i}" name="G{i}"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            f'<p:grpSpPr><a:xfrm{attrs}><a:off x="{off[0]}" y="{off[1]}"/><a:ext cx="{ext[0]}" cy="{ext[1]}"/>'
            f'<a:chOff x="{ch_off[0]}" y="{ch_off[1]}"/><a:chExt cx="{ch_ext[0]}" cy="{ch_ext[1]}"/></a:xfrm></p:grpSpPr>{inner}</p:grpSp>'
        )

    def plain_slide(tree: str) -> bytes:
        return zip_bytes(plain({"slide1.xml": slide(title("Groups") + tree)}))

    f["group-scaled-plain"] = plain_slide(xgroup(rect(60) + rect(61, x="914400"), 70, ext=(914400, 457200), ch_ext=(1828800, 914400)))
    f["group-offset-plain"] = plain_slide(xgroup(rect(62, x="5000000", y="3000000"), 71, off=(1000000, 500000), ch_off=(5000000, 3000000)))
    f["group-nested-plain"] = plain_slide(xgroup(
        rect(63) + xgroup(rect(64, x="100", y="100", cx="200", cy="200"), 73, off=(914400, 0), ext=(914400, 914400), ch_off=(100, 100), ch_ext=(200, 200)),
        72, ext=(1828800, 1828800), ch_ext=(1828800, 914400)))
    f["group-flipped-plain"] = plain_slide(xgroup(rect(65) + rect(66, x="457200", cx="457200"), 74, attrs=' flipH="1"'))
    f["group-rotated-plain"] = plain_slide(xgroup(rect(67) + rect(68, x="457200"), 75, attrs=' rot="5400000"'))
    # A group scaled by infinity: its members do not fit and are left out.
    f["group-inf-scale-plain"] = plain_slide(xgroup(rect(69), 76, ext=(2147483647, 2147483647), ch_ext=(1, 1)))
    return f


# What the importer must say about some fixtures: "ok" (imports), "fail"
# (refused), "notes=A,B" (imports, with at least these notes), "exact=A,B"
# (imports, with these notes and no others; "exact=" for none) or
# "limit=Name" (refused at that limit). Unlisted fixtures may do either,
# so long as they finish cleanly.
EXPECT = {
    "empty": "fail", "garbage": "fail", "only-end-record": "fail",
    "truncated-10pct": "fail", "truncated-50pct": "fail", "truncated-last-byte": "fail",
    "no-presentation": "fail", "no-presentation-rels": "fail",
    "many-entries": "limit=Entries",
    "bomb-one-slide-200-times": "limit=Bytes",
    "bomb-40-big-slides": "limit=Bytes",
    "bomb-huge-part": "limit=Part_Size",
    "bomb-many-tags": "limit=Part_Elements",
    "bomb-giant-pictures": "ok",
    "bomb-many-large-pictures": "notes=Picture_Budget",
    "duplicate-entries": "fail",
    # The XML parser (office-formats) refuses parts nested more than 128
    # deep, attributes over 64 KiB or more than 128 on an element, and any
    # DOCTYPE, so a file with one is refused whole.
    "deep-xml-plain": "limit=Part_Depth", "deep-xml-template": "limit=Part_Depth",
    "deep-groups": "limit=Part_Depth",
    "deep-groups-shallow": "ok",
    "deep-alternate-content": "limit=Part_Depth",
    "deep-alternate-content-40": "notes=Group_Depth",
    "huge-attribute": "limit=Part_Text",
    "many-attributes": "limit=Part_Attributes",
    "billion-laughs": "fail", "external-entity": "fail",
    "rel-escapes-package": "ok", "rel-file-url": "ok", "rel-http-url": "ok", "rel-external-mode": "ok",
    "slide-id-100000-times": "notes=Too_Many_Slides",
    "many-shapes-template": "notes=Too_Many_Objects",
    "many-shapes-plain": "notes=Too_Many_Objects",
    "many-groups": "notes=Too_Many_Objects",
    "many-runs": "ok", "many-runs-template": "ok", "many-paragraphs": "ok", "many-paragraphs-template": "ok",
    "plain-slide-id-100000-times": "notes=Too_Many_Slides",
    "bomb-picture-reused-plain": "notes=Picture_Budget",
    "rich-content-template": "notes=Table,Chart,Diagram,OLE_Object,Media,Graphic_Frame",
    "rich-content-plain": "notes=Table,Chart,Diagram,OLE_Object,Media,Graphic_Frame",
    "group-scaled-plain": "exact=", "group-offset-plain": "exact=", "group-nested-plain": "exact=",
    "group-flipped-plain": "exact=", "group-rotated-plain": "exact=Rotation", "group-inf-scale-plain": "ok",
    "plain-rel-escapes": "notes=Picture_Missing",
    "picture-png-bad-idat": "notes=Picture_Format", "picture-png-bad-idat-plain": "notes=Picture_Format",
    "picture-png-huge-header": "notes=Picture_Format",
}


def main() -> None:
    warnings.filterwarnings("ignore", "Duplicate name")
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for old in out.glob("*.pptx"):
        old.unlink()
    fixtures = build()
    for name, data in fixtures.items():
        (out / f"{name}.pptx").write_bytes(data)
    (out / "expectations.txt").write_text("".join(f"{k} {v}\n" for k, v in EXPECT.items()))
    total = sum(len(v) for v in fixtures.values())
    print(f"wrote {len(fixtures)} fixtures, {total / MB:.1f} MB, to {out}")


if __name__ == "__main__":
    main()
