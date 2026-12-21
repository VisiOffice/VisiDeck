#!/usr/bin/env python3
"""Command-line test for the headless VisiDeck PowerPoint (.pptx) exporter.

Builds the CLI exporter, exports fixture decks and a bullet/escaping deck to
.pptx, and verifies:
1. `unzip -t` validates the ZIP archive cleanly.
2. Exporting the same deck twice produces byte-identical files (no timestamps).
3. Every XML/rels entry parses cleanly, and bullet levels appear as `lvl` on
   `<a:pPr>` in the slide XML while non-bullet lines carry `<a:buNone/>`.
4. LibreOffice (`soffice --headless --convert-to pdf`) opens and converts each
   .pptx, and `pdftotext` verifies every slide's title and body/bullet lines
   appear in order on the right page (skipped with a notice if `soffice` is
   not installed).
"""

import hashlib
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ODIN = os.environ.get("ODIN") or "odin"
DAGDA_DIR = os.environ.get("DAGDA_DIR") or str(ROOT / ".deps" / "dagda")
OFFICE_FORMATS_DIR = os.environ.get("OFFICE_FORMATS_DIR") or str(ROOT / ".deps" / "office-formats")
FIXTURES = ROOT / "tests" / "fixtures"

A_NS = "{http://schemas.openxmlformats.org/drawingml/2006/main}"

EXPECTED_SIX_SLIDES = [
    ["Project update — November", "Status: on track", "Owner: Zoë"],
    ["Risks", "Vendor delay — 2 weeks", "Mitigation: second source ✓"],
    ["Progress", "Shipped: outline, save, bodies"],
    ["Schedule", "Bêta: 12 déc.", "Launch: janvier"],
    ["Budget", "Spent €48k of €60k"],
    ["Next steps", "1. Review", "2. 日本語 localisation", "3. Ship"],
]

EXPECTED_TWO_SLIDES = [
    ["Results, renamed", "Première ligne — café ✓", "Second line: 日本語"],
    ["Résumé — Q4 café"],
]

EXPECTED_FOUR_SLIDES = [
    ["Troisième — café"],
    ["Renamed with a target from before the adds"],
    ["Quarterly results"],
    ["Fourth slide"],
]


def run(cmd: list[str], env: dict[str, str] | None = None) -> str:
    res = subprocess.run(cmd, capture_output=True, text=True, check=False, env=env)
    if res.returncode != 0:
        raise AssertionError(
            f"command failed ({res.returncode}): {cmd}\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}"
        )
    return res.stdout


def write_document_v2(path: Path, slides: list[tuple[int, int, str, int, str]]) -> None:
    body = b"VISIDECK" + struct.pack("<II", 2, len(slides))
    for slide_id, title_id, title, body_id, body_text in slides:
        tb = title.encode("utf-8")
        bb = body_text.encode("utf-8")
        body += struct.pack("<QQI", slide_id, title_id, len(tb)) + tb
        body += struct.pack("<QI", body_id, len(bb)) + bb
    path.write_bytes(body + struct.pack("<I", zlib.crc32(body)))


def verify_zip_and_xml(pptx_path: Path, expected_slides: int) -> None:
    if shutil.which("unzip"):
        run(["unzip", "-t", str(pptx_path)])
    with zipfile.ZipFile(pptx_path, "r") as zf:
        bad = zf.testzip()
        assert bad is None, f"{pptx_path}: corrupted ZIP entry {bad}"
        names = zf.namelist()
        for required in (
            "[Content_Types].xml",
            "_rels/.rels",
            "ppt/presentation.xml",
            "ppt/_rels/presentation.xml.rels",
            "ppt/theme/theme1.xml",
            "ppt/slideMasters/slideMaster1.xml",
            "ppt/slideLayouts/slideLayout1.xml",
        ):
            assert required in names, f"missing {required} in {names}"
        for i in range(1, expected_slides + 1):
            assert f"ppt/slides/slide{i}.xml" in names, names
            assert f"ppt/slides/_rels/slide{i}.xml.rels" in names, names
        for name in names:
            if name.endswith(".xml") or name.endswith(".rels"):
                ET.fromstring(zf.read(name))


def verify_libreoffice_pdf(pptx_path: Path, tmp: Path, expected_pages: list[list[str]], name: str) -> None:
    soffice = shutil.which("soffice")
    if not soffice:
        print(f"SKIP  {name}: LibreOffice conversion skipped ('soffice' not found)")
        return
    if not shutil.which("pdftotext"):
        print(f"SKIP  {name}: pdftotext verification skipped ('pdftotext' not found)")
        return
    out_dir = tmp / f"lo-{pptx_path.stem}"
    profile_dir = tmp / f"lo-profile-{pptx_path.stem}"
    out_dir.mkdir(parents=True, exist_ok=True)
    profile_dir.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env["HOME"] = str(profile_dir)
    run(
        [
            soffice,
            f"-env:UserInstallation=file://{profile_dir}",
            "--headless",
            "--norestore",
            "--convert-to",
            "pdf",
            "--outdir",
            str(out_dir),
            str(pptx_path),
        ],
        env=env,
    )
    pdf_path = out_dir / (pptx_path.stem + ".pdf")
    assert pdf_path.exists(), f"LibreOffice did not produce {pdf_path}"
    extracted = run(["pdftotext", str(pdf_path), "-"])
    pages = extracted.split("\f")
    if pages and pages[-1] == "":
        pages.pop()
    assert len(pages) == len(expected_pages), (
        f"{name}: expected {len(expected_pages)} pages from LibreOffice PDF, got {len(pages)}: {pages!r}"
    )
    for idx, (page_text, expected_lines) in enumerate(zip(pages, expected_pages), start=1):
        actual_lines = [line.strip() for line in page_text.splitlines() if line.strip()]
        # Strip leading bullet glyph LibreOffice emits before bullet text when comparing text order.
        normalized = [line.lstrip("•").strip() for line in actual_lines]
        pos = 0
        for want in expected_lines:
            found = False
            for j in range(pos, len(normalized)):
                if want in normalized[j] or want in actual_lines[j]:
                    pos = j + 1
                    found = True
                    break
            assert found, (
                f"{name} slide {idx}: missing {want!r} in order\n"
                f"  expected: {expected_lines!r}\n  got:      {actual_lines!r}"
            )


def check_fixture(cli: Path, tmp: Path, fixture_name: str, expected_pages: list[list[str]]) -> None:
    src = FIXTURES / fixture_name
    out1 = tmp / (src.stem + ".pptx")
    out2 = tmp / (src.stem + "-second.pptx")
    run([str(cli), str(src), str(out1)])
    run([str(cli), str(src), str(out2)])
    assert out1.read_bytes() == out2.read_bytes(), f"{fixture_name}: PPTX output is not deterministic"
    verify_zip_and_xml(out1, len(expected_pages))
    verify_libreoffice_pdf(out1, tmp, expected_pages, fixture_name)
    print(f"PASS  {fixture_name} ({len(expected_pages)} slides, {out1.stat().st_size} bytes, unzip + deterministic verified)")


def check_bullets_and_escaping(cli: Path, tmp: Path) -> None:
    doc = tmp / "bullets-pptx.vdeck"
    out1 = tmp / "bullets-pptx.pptx"
    out2 = tmp / "bullets-pptx-2.pptx"
    body1 = "Ordinary <plain> & line\n- Top Zoë\n  • Second café\n    - Third level\nAfter list"
    body2 = "- Only bullet\n  - Child & \"quoted\""
    write_document_v2(
        doc,
        [
            (1, 2, "Zoë's <Roadmap> & Goals", 3, body1),
            (4, 5, "Second slide", 6, body2),
        ],
    )
    run([str(cli), str(doc), str(out1)])
    run([str(cli), str(doc), str(out2)])
    assert out1.read_bytes() == out2.read_bytes(), "bullets PPTX output is not deterministic"
    verify_zip_and_xml(out1, 2)

    # Verify bullet levels show up as `lvl` on `<a:pPr>` in slide1.xml.
    with zipfile.ZipFile(out1, "r") as zf:
        root = ET.fromstring(zf.read("ppt/slides/slide1.xml"))
    body_sp = None
    for sp in root.iter("{http://schemas.openxmlformats.org/presentationml/2006/main}sp"):
        for ph in sp.iter("{http://schemas.openxmlformats.org/presentationml/2006/main}ph"):
            if ph.attrib.get("type") == "body":
                body_sp = sp
    assert body_sp is not None, "body placeholder not found in slide1.xml"
    paras = list(body_sp.iter(f"{A_NS}p"))
    assert len(paras) == 5, len(paras)

    def para_info(p: ET.Element) -> tuple[str | None, bool, str]:
        ppr = p.find(f"{A_NS}pPr")
        lvl = ppr.attrib.get("lvl") if ppr is not None else None
        has_bu_none = ppr is not None and ppr.find(f"{A_NS}buNone") is not None
        text = "".join(t.text or "" for t in p.iter(f"{A_NS}t"))
        return lvl, has_bu_none, text

    got = [para_info(p) for p in paras]
    want = [
        (None, True, "Ordinary <plain> & line"),
        ("0", False, "Top Zoë"),
        ("1", False, "Second café"),
        ("2", False, "Third level"),
        (None, True, "After list"),
    ]
    assert got == want, f"bullet XML mismatch:\n  want: {want!r}\n  got:  {got!r}"

    verify_libreoffice_pdf(
        out1,
        tmp,
        [
            ["Zoë's <Roadmap> & Goals", "Ordinary <plain> & line", "Top Zoë", "Second café", "Third level", "After list"],
            ["Second slide", "Only bullet", 'Child & "quoted"'],
        ],
        "bullets-pptx",
    )
    print(f"PASS  bullets-pptx (lvl 0/1/2 XML + LibreOffice PDF + deterministic verified)")


def write_document_v3(path: Path, slides: list[tuple[int, int, str, int, str, int, str]]) -> None:
    default_title_rect = (727_881, 909_851, 10_736_239, 1_213_134)
    default_body_rect = (727_881, 2_365_612, 10_736_239, 3_882_030)
    body = b"VISIDECK" + struct.pack("<II", 3, len(slides))
    for slide_id, title_id, title, body_id, body_text, notes_id, notes_text in slides:
        tb = title.encode("utf-8")
        bb = body_text.encode("utf-8")
        nb = notes_text.encode("utf-8")
        body += struct.pack("<QQI", slide_id, title_id, len(tb)) + tb
        body += struct.pack("<QI", body_id, len(bb)) + bb
        body += struct.pack("<8i", *default_title_rect, *default_body_rect)
        body += struct.pack("<QI", notes_id, len(nb)) + nb
    path.write_bytes(body + struct.pack("<I", zlib.crc32(body)))


def verify_libreoffice_notes(pptx_path: Path, tmp: Path, expected_notes: list[list[str]], name: str) -> None:
    soffice = shutil.which("soffice")
    if not soffice:
        print(f"SKIP  {name}: LibreOffice notes check skipped ('soffice' not found)")
        return
    out_dir = tmp / f"lo-odp-{pptx_path.stem}"
    profile_dir = tmp / f"lo-odp-profile-{pptx_path.stem}"
    out_dir.mkdir(parents=True, exist_ok=True)
    profile_dir.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env["HOME"] = str(profile_dir)
    run(
        [
            soffice,
            f"-env:UserInstallation=file://{profile_dir}",
            "--headless",
            "--norestore",
            "--convert-to",
            "odp",
            "--outdir",
            str(out_dir),
            str(pptx_path),
        ],
        env=env,
    )
    odp_path = out_dir / (pptx_path.stem + ".odp")
    assert odp_path.exists(), f"LibreOffice did not produce {odp_path}"
    with zipfile.ZipFile(odp_path, "r") as zf:
        content = ET.fromstring(zf.read("content.xml"))
    draw_ns = "{urn:oasis:names:tc:opendocument:xmlns:drawing:1.0}"
    pres_ns = "{urn:oasis:names:tc:opendocument:xmlns:presentation:1.0}"
    pages = list(content.iter(f"{draw_ns}page"))
    assert len(pages) == len(expected_notes), f"{name}: expected {len(expected_notes)} ODP pages, got {len(pages)}"
    for idx, (page, want_lines) in enumerate(zip(pages, expected_notes), start=1):
        notes_el = page.find(f"{pres_ns}notes")
        got_text = "".join(notes_el.itertext()) if notes_el is not None else ""
        for want in want_lines:
            assert want in got_text, (
                f"{name} slide {idx}: LibreOffice ODP notes missing {want!r}; got {got_text!r}"
            )
        if not want_lines:
            assert got_text.strip() == "", f"{name} slide {idx}: expected empty notes, got {got_text!r}"


def check_speaker_notes(cli: Path, tmp: Path) -> None:
    doc = tmp / "speaker-notes-v3.vdeck"
    out1 = tmp / "speaker-notes.pptx"
    out2 = tmp / "speaker-notes-2.pptx"
    write_document_v3(
        doc,
        [
            (1, 2, "Opening", 3, "- Point A", 10, "Remind audience about Zoë's <Q4> & café demo\nSecond line of notes"),
            (4, 5, "No notes slide", 6, "Plain body", 11, ""),
            (7, 8, "Closing", 9, "- Q&A", 12, 'Final note: "thank you"'),
        ],
    )
    run([str(cli), str(doc), str(out1)])
    run([str(cli), str(doc), str(out2)])
    assert out1.read_bytes() == out2.read_bytes(), "speaker notes PPTX is not deterministic"
    verify_zip_and_xml(out1, 3)

    with zipfile.ZipFile(out1, "r") as zf:
        names = zf.namelist()
        assert "ppt/notesMasters/notesMaster1.xml" in names, names
        assert "ppt/notesMasters/_rels/notesMaster1.xml.rels" in names, names
        assert "ppt/notesSlides/notesSlide1.xml" in names, names
        assert "ppt/notesSlides/_rels/notesSlide1.xml.rels" in names, names
        assert "ppt/notesSlides/notesSlide2.xml" in names, names
        assert "ppt/notesSlides/notesSlide3.xml" in names, names
        assert "ppt/notesSlides/_rels/notesSlide3.xml.rels" in names, names

        def targets(part):
            return {rel.attrib["Type"].rsplit("/", 1)[-1]: rel.attrib["Target"]
                    for rel in ET.fromstring(zf.read(part))}

        for number in range(1, 4):
            forward = targets(f"ppt/slides/_rels/slide{number}.xml.rels")
            back = targets(f"ppt/notesSlides/_rels/notesSlide{number}.xml.rels")
            assert forward["notesSlide"] == f"../notesSlides/notesSlide{number}.xml"
            assert back["slide"] == f"../slides/slide{number}.xml"
            assert back["notesMaster"] == "../notesMasters/notesMaster1.xml"

    verify_libreoffice_pdf(
        out1,
        tmp,
        [
            ["Opening", "Point A"],
            ["No notes slide", "Plain body"],
            ["Closing", "Q&A"],
        ],
        "speaker-notes",
    )
    verify_libreoffice_notes(
        out1,
        tmp,
        [
            ["Remind audience about Zoë's <Q4> & café demo", "Second line of notes"],
            [],
            ['Final note: "thank you"'],
        ],
        "speaker-notes",
    )
    print("PASS  speaker-notes (notesMaster + notesSlides + LibreOffice ODP notes round-trip + deterministic verified)")


def write_document_v4(
    path: Path,
    slides: list[tuple[int, int, str, int, str, int, str, list[tuple]]],
    assets: list[bytes],
) -> None:
    default_title_rect = (727_881, 909_851, 10_736_239, 1_213_134)
    default_body_rect = (727_881, 2_365_612, 10_736_239, 3_882_030)
    body = b"VISIDECK" + struct.pack("<II", 4, len(slides))
    for slide_id, title_id, title, body_id, body_text, notes_id, notes_text, shapes in slides:
        tb = title.encode("utf-8")
        bb = body_text.encode("utf-8")
        nb = notes_text.encode("utf-8")
        body += struct.pack("<QQI", slide_id, title_id, len(tb)) + tb
        body += struct.pack("<QI", body_id, len(bb)) + bb
        body += struct.pack("<8i", *default_title_rect, *default_body_rect)
        body += struct.pack("<QI", notes_id, len(nb)) + nb
        body += struct.pack("<I", len(shapes))
        for sid, kind, line_ends, rect, fill, outline, outline_w, corner_r, img_hash in shapes:
            body += struct.pack(
                "<QBB4i4B4Bii",
                sid, kind, line_ends,
                *rect, *fill, *outline, outline_w, corner_r,
            ) + img_hash
    for raw in assets:
        body += hashlib.sha256(raw).digest() + struct.pack("<I", len(raw)) + raw
    path.write_bytes(body + struct.pack("<I", zlib.crc32(body)))


def check_shapes_and_pictures(cli: Path, tmp: Path) -> None:
    png_bytes = (FIXTURES / "shape-tile.png").read_bytes()
    jpg_bytes = (FIXTURES / "shape-tile.jpg").read_bytes()
    png_hash = hashlib.sha256(png_bytes).digest()
    jpg_hash = hashlib.sha256(jpg_bytes).digest()
    zero_hash = b"\x00" * 32

    doc = tmp / "shapes-pptx-v4.vdeck"
    out1 = tmp / "shapes-pptx.pptx"
    out2 = tmp / "shapes-pptx-2.pptx"
    shapes = [
        (100, 0, 0, (600_000, 2_000_000, 2_400_000, 1_400_000), (57, 137, 81, 255), (20, 60, 35, 255), 25_400, 0, zero_hash),
        (101, 0, 0, (3_400_000, 2_000_000, 2_400_000, 1_400_000), (220, 120, 40, 255), (120, 60, 15, 255), 25_400, 200_000, zero_hash),
        (102, 1, 0, (6_200_000, 2_000_000, 2_400_000, 1_400_000), (45, 115, 210, 255), (20, 50, 110, 255), 25_400, 0, zero_hash),
        (103, 2, 9, (600_000, 3_800_000, 2_600_000, 1_000_000), (0, 0, 0, 0), (200, 30, 50, 255), 50_800, 0, zero_hash),
        (104, 3, 0, (3_800_000, 3_800_000, 2_000_000, 1_600_000), (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, png_hash),
        (105, 3, 0, (6_400_000, 3_800_000, 2_000_000, 1_600_000), (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, jpg_hash),
    ]
    write_document_v4(
        doc,
        [(1, 2, "Shapes & Pictures PPTX", 3, "- With media", 10, "Visual slide note", shapes)],
        [png_bytes, jpg_bytes],
    )
    run([str(cli), str(doc), str(out1)])
    run([str(cli), str(doc), str(out2)])
    assert out1.read_bytes() == out2.read_bytes(), "shapes PPTX is not deterministic"
    verify_zip_and_xml(out1, 1)

    with zipfile.ZipFile(out1, "r") as zf:
        names = zf.namelist()
        assert "ppt/media/image1.png" in names and zf.read("ppt/media/image1.png") == png_bytes, names
        assert "ppt/media/image2.jpg" in names and zf.read("ppt/media/image2.jpg") == jpg_bytes, names
        slide_xml = zf.read("ppt/slides/slide1.xml").decode("utf-8")
        for prst in ('prst="rect"', 'prst="roundRect"', 'prst="ellipse"', 'prst="line"'):
            assert prst in slide_xml, f"missing {prst} in slide1.xml"
        assert slide_xml.count("<p:pic>") == 2, slide_xml
        assert 'flipH="1"' in slide_xml, slide_xml

    verify_libreoffice_pdf(out1, tmp, [["Shapes & Pictures PPTX", "With media"]], "shapes-pptx")
    soffice = shutil.which("soffice")
    if soffice:
        lo_odp_dir = tmp / "lo-shapes-odp"
        lo_profile = tmp / "lo-shapes-profile"
        lo_odp_dir.mkdir(exist_ok=True)
        lo_profile.mkdir(exist_ok=True)
        env = dict(os.environ)
        env["HOME"] = str(lo_profile)
        run(
            [soffice, f"-env:UserInstallation=file://{lo_profile}", "--headless", "--norestore",
             "--convert-to", "odp", "--outdir", str(lo_odp_dir), str(out1)],
            env=env,
        )
        odp_path = lo_odp_dir / (out1.stem + ".odp")
        assert odp_path.exists(), odp_path
        with zipfile.ZipFile(odp_path, "r") as zf:
            odp_names = zf.namelist()
            odp_pictures = [n for n in odp_names if n.startswith("Pictures/")]
            assert len(odp_pictures) >= 2, f"LibreOffice ODP missing Pictures/: {odp_names}"
            content_xml = zf.read("content.xml").decode("utf-8")
            assert "draw:custom-shape" in content_xml, "LibreOffice ODP missing custom shapes"
            assert "draw:line" in content_xml, "LibreOffice ODP missing line shape"
            assert "draw:image" in content_xml, "LibreOffice ODP missing embedded image frames"
            assert "Visual slide note" in content_xml, "LibreOffice ODP missing speaker note"
    print("PASS  shapes-pptx (rect/roundRect/ellipse/line + PNG/JPEG media + LibreOffice PDF & ODP round-trip verified)")


R_NS = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
P_NS = "{http://schemas.openxmlformats.org/presentationml/2006/main}"
PKG_NS = "{http://schemas.openxmlformats.org/package/2006/relationships}"
CT_NS = "{http://schemas.openxmlformats.org/package/2006/content-types}"
TEMPLATES = FIXTURES / "templates"


def rels_name(part: str) -> str:
    folder, _, name = part.rpartition("/")
    return f"{folder}/_rels/{name}.rels" if folder else f"_rels/{name}.rels"


def resolve_target(part: str, target: str) -> str:
    parts = part.split("/")[:-1]
    for piece in target.split("/"):
        if piece == "..":
            parts.pop()
        elif piece not in ("", "."):
            parts.append(piece)
    return "/".join(parts)


def verify_package(pptx_path: Path) -> dict[str, dict[str, tuple[str, str]]]:
    """Checks an OPC package: every part has a content type and every
    override names a part; every relationship targets a part and its IDs
    are unique; every r:id, r:embed and r:link names a relationship of its
    part; master and layout IDs are unique and at least 2147483648; each
    layout is listed by the master it names; each slide names one layout.
    Returns each part's relationships (ID -> type, target)."""
    with zipfile.ZipFile(pptx_path, "r") as zf:
        names = set(zf.namelist())
        types = ET.fromstring(zf.read("[Content_Types].xml"))
        defaults = {d.get("Extension").lower() for d in types.iter(f"{CT_NS}Default")}
        overrides = {o.get("PartName").lstrip("/") for o in types.iter(f"{CT_NS}Override")}
        for o in overrides:
            assert o in names, f"{pptx_path.name}: content type for missing part {o}"
        for n in names:
            assert n in overrides or n.rsplit(".", 1)[-1].lower() in defaults, f"{pptx_path.name}: {n} has no content type"
        rels: dict[str, dict[str, tuple[str, str]]] = {}
        for n in sorted(names):
            if not n.endswith(".rels"):
                continue
            folder, _, file = n.rpartition("/")
            source = (folder[: -len("_rels")] + file[: -len(".rels")]).lstrip("/")
            table: dict[str, tuple[str, str]] = {}
            for r in ET.fromstring(zf.read(n)).iter(f"{PKG_NS}Relationship"):
                rid = r.get("Id")
                assert rid not in table, f"{pptx_path.name}: {n} repeats {rid}"
                target = resolve_target(source, r.get("Target")) if source else r.get("Target").lstrip("/")
                if r.get("TargetMode") != "External":
                    assert target in names, f"{pptx_path.name}: {n} {rid} targets missing {target}"
                table[rid] = (r.get("Type").rsplit("/", 1)[-1], target)
            rels[source] = table
        for n in sorted(names):
            if not n.endswith(".xml") or n == "[Content_Types].xml":
                continue
            own = rels.get(n, {})
            for el in ET.fromstring(zf.read(n)).iter():
                for key, value in el.attrib.items():
                    if key in (f"{R_NS}id", f"{R_NS}embed", f"{R_NS}link"):
                        assert value in own, f"{pptx_path.name}: {n} uses {value}, which its relationships lack"
        ids: list[int] = []
        pres = ET.fromstring(zf.read("ppt/presentation.xml"))
        masters = [rels["ppt/presentation.xml"][m.get(f"{R_NS}id")][1] for m in pres.iter(f"{P_NS}sldMasterId")]
        ids += [int(m.get("id")) for m in pres.iter(f"{P_NS}sldMasterId")]
        listed: dict[str, str] = {}
        for master in masters:
            for l in ET.fromstring(zf.read(master)).iter(f"{P_NS}sldLayoutId"):
                ids.append(int(l.get("id")))
                kind, layout = rels[master][l.get(f"{R_NS}id")]
                assert kind == "slideLayout", f"{pptx_path.name}: {master} lists a {kind} as a layout"
                listed[layout] = master
        assert all(i >= 2147483648 for i in ids), f"{pptx_path.name}: master or layout ID below 2147483648: {ids}"
        assert len(set(ids)) == len(ids), f"{pptx_path.name}: master and layout IDs repeat: {ids}"
        for n in names:
            if n.startswith("ppt/slideLayouts/") and n.endswith(".xml"):
                to = [t for k, t in rels[n].values() if k == "slideMaster"]
                assert len(to) == 1 and listed.get(n) == to[0], f"{pptx_path.name}: {n} is not listed by its master"
            if n.startswith("ppt/slides/") and n.endswith(".xml"):
                to = [t for k, t in rels[n].values() if k == "slideLayout"]
                assert len(to) == 1 and to[0] in listed, f"{pptx_path.name}: {n} does not name one layout"
        return rels


def slide_titles(pptx_path: Path) -> list[list[str]]:
    """Each slide's title text, in presentation order."""
    with zipfile.ZipFile(pptx_path, "r") as zf:
        rels = {r.get("Id"): r.get("Target") for r in ET.fromstring(zf.read("ppt/_rels/presentation.xml.rels")).iter(f"{PKG_NS}Relationship")}
        pages = []
        for s in ET.fromstring(zf.read("ppt/presentation.xml")).iter(f"{P_NS}sldId"):
            slide = ET.fromstring(zf.read("ppt/" + rels[s.get(f"{R_NS}id")]))
            titles = []
            for sp in slide.iter(f"{P_NS}sp"):
                ph = sp.find(f".//{P_NS}ph")
                if ph is not None and ph.get("type") in ("title", "ctrTitle"):
                    titles.append("".join(t.text or "" for t in sp.iter(f"{A_NS}t")))
            pages.append([t for t in titles if t])
        return pages


def check_templates(cli: Path, tmp: Path) -> None:
    """Each template imported and exported again keeps its masters and
    layouts as parts of their own, in a valid package LibreOffice opens."""
    for name, masters, layouts in (("daylight", 1, 5), ("duo", 2, 4), ("midnight", 1, 4)):
        src = TEMPLATES / f"{name}.pptx"
        out1 = tmp / f"{name}-exported.pptx"
        out2 = tmp / f"{name}-exported-second.pptx"
        run([str(cli), str(src), str(out1)])
        run([str(cli), str(src), str(out2)])
        assert out1.read_bytes() == out2.read_bytes(), f"{name}: export is not deterministic"
        verify_zip_and_xml(out1, len(slide_titles(src)))
        rels = verify_package(out1)
        got_masters = [p for p in rels if p.startswith("ppt/slideMasters/")]
        got_layouts = [p for p in rels if p.startswith("ppt/slideLayouts/")]
        assert len(got_masters) == masters and len(got_layouts) == layouts, (name, got_masters, got_layouts)
        verify_libreoffice_pdf(out1, tmp, slide_titles(src), f"{name}-template")
        print(f"PASS  {name}-template ({masters} master(s), {layouts} layouts, package and LibreOffice verified)")
    # The built-in template is written as before: one master, one layout.
    src = FIXTURES / "six-slides-v2.vdeck"
    out = tmp / "six-slides-builtin.pptx"
    run([str(cli), str(src), str(out)])
    rels = verify_package(out)
    assert sum(p.startswith("ppt/slideMasters/") for p in rels) == 1 and sum(p.startswith("ppt/slideLayouts/") for p in rels) == 1, list(rels)
    print("PASS  builtin-template (one generic master and layout)")


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="visideck-pptx-test-") as td:
        tmp = Path(td)
        cli = tmp / "export-pptx"
        run([ODIN, "build", str(ROOT / "tests" / "export_pptx"), f"-collection:dagda={DAGDA_DIR}", f"-collection:office={OFFICE_FORMATS_DIR}", f"-out:{cli}"])
        check_fixture(cli, tmp, "six-slides-v2.vdeck", EXPECTED_SIX_SLIDES)
        check_fixture(cli, tmp, "two-slides-body-v2.vdeck", EXPECTED_TWO_SLIDES)
        check_fixture(cli, tmp, "four-slides-v2.vdeck", EXPECTED_FOUR_SLIDES)
        check_bullets_and_escaping(cli, tmp)
        check_speaker_notes(cli, tmp)
        check_shapes_and_pictures(cli, tmp)
        check_templates(cli, tmp)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
