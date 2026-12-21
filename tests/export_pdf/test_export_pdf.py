#!/usr/bin/env python3
"""Command-line test for the headless VisiDeck PDF exporter.

Builds the CLI exporter, exports fixture decks to PDF, and verifies:
1. pdftotext extracts every slide's title and body text in slide order
   (real selectable Unicode text, including accents, em dash, euro, checkmark, CJK).
2. pdfinfo reports the exact slide count and 16:9 page size (960 x 540 pts).
3. pdffonts reports embedded, subsetted TrueType fonts with ToUnicode maps,
   and the resulting PDF is far smaller than an unsubsetted font.
4. Ghostscript (when installed) renders every page cleanly without errors.
"""

import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ODIN = os.environ.get("ODIN") or "odin"
DAGDA_DIR = os.environ.get("DAGDA_DIR") or str(ROOT / ".deps" / "dagda")
OFFICE_FORMATS_DIR = os.environ.get("OFFICE_FORMATS_DIR") or str(ROOT / ".deps" / "office-formats")
FIXTURES = ROOT / "tests" / "fixtures"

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


def run(cmd: list[str]) -> str:
    res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if res.returncode != 0:
        raise AssertionError(f"command failed ({res.returncode}): {cmd}\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}")
    return res.stdout


def check_fixture(cli: Path, tmp: Path, fixture_name: str, expected_pages: list[list[str]]) -> None:
    src = FIXTURES / fixture_name
    out_pdf = tmp / (src.stem + ".pdf")
    run([str(cli), str(src), str(out_pdf)])

    size = out_pdf.stat().st_size
    assert size > 500, f"{fixture_name}: exported PDF unexpectedly tiny ({size} bytes)"
    assert size < 100_000, f"{fixture_name}: exported PDF too large ({size} bytes) — font may not be subsetted"

    # 1. Verify selectable text per slide with pdftotext.
    extracted = run(["pdftotext", str(out_pdf), "-"])
    pages = extracted.split("\f")
    if pages and pages[-1] == "":
        pages.pop()
    assert len(pages) == len(expected_pages), (
        f"{fixture_name}: expected {len(expected_pages)} pages from pdftotext, got {len(pages)}: {pages!r}"
    )
    for idx, (page_text, expected_lines) in enumerate(zip(pages, expected_pages), start=1):
        actual_lines = [line.strip() for line in page_text.splitlines() if line.strip()]
        assert actual_lines == expected_lines, (
            f"{fixture_name} slide {idx}:\n  expected: {expected_lines!r}\n  got:      {actual_lines!r}"
        )

    # 2. Verify 16:9 page geometry with pdfinfo (if installed).
    if shutil.which("pdfinfo"):
        info = run(["pdfinfo", str(out_pdf)])
        m_pages = re.search(r"^Pages:\s+(\d+)", info, re.MULTILINE)
        assert m_pages and int(m_pages.group(1)) == len(expected_pages), info
        m_size = re.search(r"^Page size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts", info, re.MULTILINE)
        assert m_size, info
        w, h = float(m_size.group(1)), float(m_size.group(2))
        assert abs(w - 960.0) < 0.1 and abs(h - 540.0) < 0.1, f"expected 960x540 (16:9), got {w}x{h}"

    # 3. Verify font embedding, subsetting, and ToUnicode with pdffonts (if installed).
    if shutil.which("pdffonts"):
        fonts_out = run(["pdffonts", str(out_pdf)])
        rows = [line for line in fonts_out.splitlines()[2:] if line.strip()]
        assert len(rows) >= 1, f"{fixture_name}: pdffonts listed no fonts:\n{fonts_out}"
        for row in rows:
            # Example: "ABCDEF+LiberationSans  CID TrueType  Identity-H  yes yes yes  7 0"
            assert re.search(r"^[A-Z]{6}\+\S+", row), f"missing 6-letter subset prefix in pdffonts row: {row!r}"
            assert re.search(r"\byes\s+yes\s+yes\b", row), f"expected emb=yes sub=yes uni=yes in pdffonts row: {row!r}"

    # 4. Verify Ghostscript renders every page cleanly (if installed).
    if shutil.which("gs"):
        gs_res = subprocess.run(
            ["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=nullpage", str(out_pdf)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert gs_res.returncode == 0 and not gs_res.stderr.strip(), (
            f"{fixture_name}: Ghostscript reported errors:\nstdout={gs_res.stdout}\nstderr={gs_res.stderr}"
        )

    print(f"PASS  {fixture_name} ({len(expected_pages)} slides, {size} bytes, 960x540, pdftotext + pdffonts verified)")


def write_document_v2(path: Path, slides: list[tuple[int, int, str, int, str]]) -> None:
    body = b"VISIDECK" + struct.pack("<II", 2, len(slides))
    for slide_id, title_id, title, body_id, body_text in slides:
        tb = title.encode("utf-8")
        bb = body_text.encode("utf-8")
        body += struct.pack("<QQI", slide_id, title_id, len(tb)) + tb
        body += struct.pack("<QI", body_id, len(bb)) + bb
    path.write_bytes(body + struct.pack("<I", zlib.crc32(body)))


def pdf_line_lefts(pdf_path: Path) -> list[tuple[float, str]]:
    """Return (xMin, line_text) for every visual line on page 1 using pdftotext -bbox."""
    xml_out = run(["pdftotext", "-bbox", str(pdf_path), "-"])
    root = ET.fromstring(xml_out)
    words: list[tuple[float, float, str]] = []
    for elem in root.iter():
        if elem.tag.endswith("word"):
            words.append((float(elem.attrib["yMin"]), float(elem.attrib["xMin"]), elem.text or ""))
    # Group words into visual lines by yMin proximity.
    lines: list[list[tuple[float, float, str]]] = []
    for y, x, text in sorted(words, key=lambda w: (w[0], w[1])):
        if not lines or abs(y - lines[-1][0][0]) > 4.0:
            lines.append([(y, x, text)])
        else:
            lines[-1].append((y, x, text))
    result: list[tuple[float, str]] = []
    for group in lines:
        group.sort(key=lambda w: w[1])
        result.append((group[0][1], " ".join(w[2] for w in group)))
    return result


def check_bullets(cli: Path, tmp: Path) -> None:
    doc = tmp / "bullets.vdeck"
    out_pdf = tmp / "bullets.pdf"
    long_item = "Width " * 24 + "end"
    body = f"Ordinary\n- First\n  • Nested\n    - Deep\n- {long_item}"
    write_document_v2(doc, [(1, 2, "Bullet slide", 3, body)])
    run([str(cli), str(doc), str(out_pdf)])

    # Selectable text has bullets converted to •, preserving ordinary text and levels.
    extracted = run(["pdftotext", str(out_pdf), "-"])
    text_lines = [line.strip() for line in extracted.splitlines() if line.strip()]
    assert text_lines[0] == "Bullet slide", text_lines
    assert text_lines[1] == "Ordinary", text_lines
    assert text_lines[2] == "• First", text_lines
    assert text_lines[3] == "• Nested", text_lines
    assert text_lines[4] == "• Deep", text_lines
    assert text_lines[5].startswith("• Width"), text_lines
    assert len(text_lines) >= 7, f"expected wrapped continuation lines: {text_lines!r}"

    # Verify visual x positions from pdftotext -bbox:
    # - level 0 bullet aligns with ordinary line
    # - level 1 > level 0, level 2 > level 1 with equal step (2 spaces per level)
    # - wrapped continuation lines use a hanging indent > level 0 bullet x
    visual = pdf_line_lefts(out_pdf)
    assert visual[0][1] == "Bullet slide", visual
    x_ord, t_ord = visual[1]
    x_lvl0, t_lvl0 = visual[2]
    x_lvl1, t_lvl1 = visual[3]
    x_lvl2, t_lvl2 = visual[4]
    x_wrap0, t_wrap0 = visual[5]
    assert t_ord == "Ordinary" and t_lvl0 == "• First" and t_lvl1 == "• Nested" and t_lvl2 == "• Deep", visual
    assert t_wrap0.startswith("• Width"), visual
    assert abs(x_lvl0 - x_ord) < 2.0, visual
    step1 = x_lvl1 - x_lvl0
    step2 = x_lvl2 - x_lvl1
    assert step1 > 4.0, f"level 1 must be indented right of level 0: {visual}"
    assert abs(step2 - step1) < 0.5, f"level steps must be equal (step1={step1}, step2={step2}): {visual}"
    assert abs(x_wrap0 - x_lvl0) < 0.5, visual
    for x_cont, t_cont in visual[6:]:
        assert not t_cont.startswith("•"), visual
        assert x_cont > x_wrap0 + 4.0, f"wrapped continuation must have hanging indent: {visual}"

    print(f"PASS  bullets ({len(visual) - 1} body lines, step={step1:.2f}pt, hanging={visual[6][0] - x_wrap0:.2f}pt)")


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


def check_notes_opt_in(cli: Path, tmp: Path) -> None:
    doc = tmp / "notes-v3.vdeck"
    slides_pdf = tmp / "notes-slides-only.pdf"
    notes_pdf = tmp / "notes-pages.pdf"
    write_document_v3(
        doc,
        [
            (1, 2, "Opening slide", 3, "Public bullet", 10, "Speaker reminder: mention Zoë & café ✓"),
            (4, 5, "Second slide", 6, "Summary", 11, ""),
        ],
    )
    # Default export is slides-only: 960x540 and omits speaker notes.
    run([str(cli), str(doc), str(slides_pdf)])
    slides_text = run(["pdftotext", str(slides_pdf), "-"])
    assert "Opening slide" in slides_text and "Public bullet" in slides_text, slides_text
    assert "Speaker reminder" not in slides_text, slides_text
    if shutil.which("pdfinfo"):
        info = run(["pdfinfo", str(slides_pdf)])
        m_size = re.search(r"^Page size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts", info, re.MULTILINE)
        assert m_size and abs(float(m_size.group(1)) - 960.0) < 0.1 and abs(float(m_size.group(2)) - 540.0) < 0.1, info

    # Opt-in --notes export produces portrait notes pages with slide + notes text.
    run([str(cli), str(doc), str(notes_pdf), "--notes"])
    extracted = run(["pdftotext", str(notes_pdf), "-"])
    pages = extracted.split("\f")
    if pages and pages[-1] == "":
        pages.pop()
    assert len(pages) == 2, pages
    assert "Opening slide" in pages[0] and "Public bullet" in pages[0], pages[0]
    assert "Speaker reminder: mention Zoë & café ✓" in pages[0], pages[0]
    assert "Second slide" in pages[1] and "Summary" in pages[1], pages[1]
    assert "Speaker reminder" not in pages[1], pages[1]
    if shutil.which("pdfinfo"):
        info = run(["pdfinfo", str(notes_pdf)])
        m_size = re.search(r"^Page size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts", info, re.MULTILINE)
        assert m_size and abs(float(m_size.group(1)) - 612.0) < 0.1 and abs(float(m_size.group(2)) - 792.0) < 0.1, info
    if shutil.which("gs"):
        gs_res = subprocess.run(
            ["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=nullpage", str(notes_pdf)],
            capture_output=True, text=True, check=False,
        )
        assert gs_res.returncode == 0 and not gs_res.stderr.strip(), (gs_res.stdout, gs_res.stderr)
    print("PASS  notes-opt-in (default slides-only 960x540 omits notes; --notes 612x792 includes notes)")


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


def png_rgb_pixels(png_path: Path) -> tuple[int, int, list[bytes]]:
    data = png_path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", png_path
    pos, idat = 8, bytearray()
    w = h = bpp = 0
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        kind = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            w, h, depth, colour = struct.unpack(">IIBB", chunk[:10])
            assert depth == 8 and colour in (2, 6), (depth, colour)
            bpp = 3 if colour == 2 else 4
        elif kind == b"IDAT":
            idat.extend(chunk)
    raw = zlib.decompress(bytes(idat))
    stride = w * bpp
    rows: list[bytes] = []
    prev = bytes(stride)
    for y in range(h):
        start = y * (stride + 1)
        filt = raw[start]
        line = bytearray(raw[start + 1 : start + 1 + stride])
        if filt == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif filt == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif filt == 3:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif filt == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 0xFF
        elif filt != 0:
            raise AssertionError(f"unsupported PNG filter {filt}")
        prev = bytes(line)
        rows.append(prev if bpp == 3 else bytes(prev[i + k] for i in range(0, stride, 4) for k in range(3)))
    return w, h, rows


def has_color(rows: list[bytes], target: tuple[int, int, int], tol: int = 12, min_count: int = 20) -> bool:
    tr, tg, tb = target
    hits = 0
    for row in rows:
        for i in range(0, len(row), 3):
            if abs(row[i] - tr) <= tol and abs(row[i + 1] - tg) <= tol and abs(row[i + 2] - tb) <= tol:
                hits += 1
                if hits >= min_count:
                    return True
    return False


def check_shapes_and_pictures(cli: Path, tmp: Path) -> None:
    png_bytes = (FIXTURES / "shape-tile.png").read_bytes()
    jpg_bytes = (FIXTURES / "shape-tile.jpg").read_bytes()
    png_hash = hashlib.sha256(png_bytes).digest()
    jpg_hash = hashlib.sha256(jpg_bytes).digest()
    zero_hash = b"\x00" * 32

    doc = tmp / "shapes-v4.vdeck"
    out_pdf = tmp / "shapes-v4.pdf"
    shapes = [
        (100, 0, 0, (600_000, 2_000_000, 2_400_000, 1_400_000), (57, 137, 81, 255), (20, 60, 35, 255), 25_400, 0, zero_hash),
        (101, 0, 0, (3_400_000, 2_000_000, 2_400_000, 1_400_000), (220, 120, 40, 255), (120, 60, 15, 255), 25_400, 200_000, zero_hash),
        (102, 1, 0, (6_200_000, 2_000_000, 2_400_000, 1_400_000), (45, 115, 210, 255), (20, 50, 110, 255), 25_400, 0, zero_hash),
        (103, 2, 12, (600_000, 3_800_000, 2_600_000, 1_000_000), (0, 0, 0, 0), (200, 30, 50, 255), 50_800, 0, zero_hash),
        (104, 3, 0, (3_800_000, 3_800_000, 2_000_000, 1_600_000), (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, png_hash),
        (105, 3, 0, (6_400_000, 3_800_000, 2_000_000, 1_600_000), (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, jpg_hash),
    ]
    write_document_v4(
        doc,
        [(1, 2, "Shapes & Pictures PDF", 3, "Caption below", 10, "", shapes)],
        [png_bytes, jpg_bytes],
    )
    run([str(cli), str(doc), str(out_pdf)])

    text = run(["pdftotext", str(out_pdf), "-"])
    assert "Shapes & Pictures PDF" in text and "Caption below" in text, text

    if shutil.which("gs"):
        rendered = tmp / "shapes-pdf-page1.png"
        gs_res = subprocess.run(
            ["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=png16m", "-r72", f"-sOutputFile={rendered}", str(out_pdf)],
            capture_output=True, text=True, check=False,
        )
        assert gs_res.returncode == 0 and not gs_res.stderr.strip(), (gs_res.stdout, gs_res.stderr)
        w, h, rows = png_rgb_pixels(rendered)
        assert w == 960 and h == 540, (w, h)
        assert has_color(rows, (57, 137, 81)), "missing green rectangle in rendered PDF"
        assert has_color(rows, (220, 120, 40)), "missing orange rounded rectangle in rendered PDF"
        assert has_color(rows, (45, 115, 210)), "missing blue ellipse in rendered PDF"
        assert has_color(rows, (200, 30, 50)), "missing red line in rendered PDF"
        assert has_color(rows, (226, 52, 131)), "missing magenta picture pixels in rendered PDF"

    soffice = shutil.which("soffice")
    if soffice:
        lo_out = tmp / "lo-pdf-rt"
        lo_profile = tmp / "lo-pdf-profile"
        lo_out.mkdir(exist_ok=True)
        lo_profile.mkdir(exist_ok=True)
        env = dict(os.environ)
        env["HOME"] = str(lo_profile)
        res = subprocess.run(
            [soffice, f"-env:UserInstallation=file://{lo_profile}", "--headless", "--norestore",
             "--convert-to", "png", "--outdir", str(lo_out), str(out_pdf)],
            env=env, capture_output=True, text=True, check=False,
        )
        assert res.returncode == 0, (res.stdout, res.stderr)
        lo_png = lo_out / (out_pdf.stem + ".png")
        assert lo_png.exists(), list(lo_out.iterdir())
        _, _, lo_rows = png_rgb_pixels(lo_png)
        assert has_color(lo_rows, (57, 137, 81)), "LibreOffice PDF render missing green rectangle"
        assert has_color(lo_rows, (45, 115, 210)), "LibreOffice PDF render missing blue ellipse"
        assert has_color(lo_rows, (226, 52, 131)), "LibreOffice PDF render missing picture"
    print("PASS  shapes-and-pictures (rect, roundRect, ellipse, line, PNG + JPEG verified via gs + LibreOffice)")


def check_symbol_fallback(cli: Path, tmp: Path) -> None:
    doc = tmp / "symbols-fallback.vdeck"
    out_pdf = tmp / "symbols-fallback.pdf"
    title = "Proof: ∀x ∈ S ⇒ x ★"
    body = "Currency ₹ and fraction ⅕"
    write_document_v2(doc, [(1, 2, title, 3, body)])
    run([str(cli), str(doc), str(out_pdf)])

    extracted = run(["pdftotext", str(out_pdf), "-"])
    for sym in ("∀", "∈", "⇒", "★", "₹", "⅕"):
        assert sym in extracted, f"missing symbol {sym!r} in pdftotext output: {extracted!r}"

    if shutil.which("pdffonts"):
        fonts_out = run(["pdffonts", str(out_pdf)])
        rows = [line for line in fonts_out.splitlines()[2:] if line.strip()]
        assert len(rows) >= 2, f"expected primary + fallback embedded font, got:\n{fonts_out}"
        for row in rows:
            assert re.search(r"^[A-Z]{6}\+\S+", row), row
            assert re.search(r"\byes\s+yes\s+yes\b", row), row

    if shutil.which("gs"):
        gs_res = subprocess.run(
            ["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=nullpage", str(out_pdf)],
            capture_output=True, text=True, check=False,
        )
        assert gs_res.returncode == 0 and not gs_res.stderr.strip(), (gs_res.stdout, gs_res.stderr)
    print("PASS  symbol-fallback (embedded fallback TrueType subset + pdftotext + pdffonts + gs verified)")


def main() -> int:
    if not shutil.which("pdftotext"):
        print("pdftotext is required for export PDF test", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory(prefix="visideck-pdf-test-") as td:
        tmp = Path(td)
        cli = tmp / "export-pdf"
        run([ODIN, "build", str(ROOT / "tests" / "export_pdf"), f"-collection:dagda={DAGDA_DIR}", f"-collection:office={OFFICE_FORMATS_DIR}", f"-out:{cli}"])
        check_fixture(cli, tmp, "six-slides-v2.vdeck", EXPECTED_SIX_SLIDES)
        check_fixture(cli, tmp, "two-slides-body-v2.vdeck", EXPECTED_TWO_SLIDES)
        check_fixture(cli, tmp, "four-slides-v2.vdeck", EXPECTED_FOUR_SLIDES)
        check_bullets(cli, tmp)
        check_notes_opt_in(cli, tmp)
        check_shapes_and_pictures(cli, tmp)
        check_symbol_fallback(cli, tmp)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
