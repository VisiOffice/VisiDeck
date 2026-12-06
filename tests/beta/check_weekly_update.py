#!/usr/bin/env python3
"""Automated generator and verifier for the #12 five-slide weekly update fixture.

1. Generates a deterministic 16:9 photo JPEG from a fixed seed.
2. Runs the Odin weekly-update tool to build and save the 5-slide .vdeck and
   export slides PDF, notes PDF, and PPTX.
3. Validates the PPTX ZIP/XML structure, embedded media, shapes, and notesSlides.
4. Opens the PPTX in LibreOffice (headless PDF + ODP conversion), checking:
   - Zero repair/corrupt/error prompts
   - Exact 5 slides with all text/captions/bullets in order
   - Speaker notes absent from projected slides and present in LibreOffice notes
   - Embedded photo and shapes preserved in LibreOffice ODP
5. Verifies VisiDeck's own PPTX reimport preserves every slide's text, styles
   (bold/italic/underline), paragraph alignments, and styled speaker notes while
   leaving the original PPTX untouched.
6. Verifies VisiDeck's native PDF and notes-PDF exports with pdftotext.
"""

import argparse
import hashlib
import io
import os
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

from PIL import Image, ImageDraw

REPAIR_PATTERNS = ("repair", "corrupt", "damaged", "recovery", "error loading")

EXPECTED_SLIDE_LINES = [
    ["Weekly Product Update — Q4 Launch", "Photo credit: Field Studio — Zoë Martin"],
    ["Executive Summary", "Revenue grew 18% to €48k this sprint.", "Key milestone: beta format v7 shipped.", "Next checkpoint: Friday 15:00 CET"],
    ["Engineering Milestones", "Core deliverables:", "Format v7 text styling (bold, italic, underline)", "Paragraph alignment in editor, Present, PDF & PPTX", "LibreOffice round-trip verified", "Slide Sorter grid and drag reorder", "Ready for Linux beta testing."],
    ["Delivery Track & Diagram", "Left column tracks schedule:", "Beta fixtures automated", "Recipient review in progress"],
    ["Risks & Next Steps", "Complete recipient validation (#12)", "Address any picture autosave stalls (#13)", "Gather beta feedback from Zoë & team"],
]

EXPECTED_NOTES = [
    ["Welcome everyone.", "Highlight the café field test and Q4 launch window."],
    ["Call out €48k revenue before moving to milestones."],
    ["Pause for engineering questions.", "Remind reviewers about Slide Sorter shortcuts."],
    ["Point to the moved callout box on the right."],
    ["Thank the team and open Q&A.", "Share follow-up notes after the call."],
]


def run(cmd: list[str], env: dict[str, str] | None = None) -> tuple[str, str]:
    res = subprocess.run(cmd, capture_output=True, text=True, check=False, env=env)
    if res.returncode != 0:
        raise AssertionError(
            f"command failed ({res.returncode}): {cmd}\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}"
        )
    return res.stdout, res.stderr


def make_hero_photo_jpeg(out_path: Path, seed: int = 20261212) -> bytes:
    """Create a deterministic 16:9 (1920x1080) scenic-gradient + textured JPEG."""
    w, h = 1920, 1080
    img = Image.new("RGB", (w, h))
    px = img.load()
    # Soft sky-to-horizon gradient with bright lower band so dark ocean-theme text stays readable.
    for y in range(h):
        t = y / (h - 1)
        if t < 0.62:
            u = t / 0.62
            r = int(28 + 110 * u)
            g = int(78 + 115 * u)
            b = int(128 + 90 * u)
        else:
            u = (t - 0.62) / 0.38
            r = int(218 + 22 * u)
            g = int(235 + 14 * u)
            b = int(244 + 8 * u)
        for x in range(w):
            px[x, y] = (r, g, b)
    draw = ImageDraw.Draw(img)
    # Stylized sun and mountain ridges for recognizable visual proportions
    draw.ellipse([1420, 110, 1660, 350], fill=(252, 232, 168))
    draw.polygon([(0, 670), (420, 360), (920, 670)], fill=(45, 92, 126))
    draw.polygon([(520, 670), (1120, 290), (1760, 670)], fill=(31, 74, 108))
    draw.polygon([(1240, 670), (1680, 410), (1920, 670)], fill=(54, 106, 138))

    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=88, subsampling=2, progressive=False)
    data = buf.getvalue()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(data)
    return data


def verify_pptx_structure(pptx_path: Path, photo_bytes: bytes) -> None:
    if shutil.which("unzip"):
        run(["unzip", "-t", str(pptx_path)])
    with zipfile.ZipFile(pptx_path, "r") as zf:
        assert zf.testzip() is None, f"{pptx_path}: corrupted ZIP entry"
        names = zf.namelist()
        for i in range(1, 6):
            assert f"ppt/slides/slide{i}.xml" in names, names
            assert f"ppt/notesSlides/notesSlide{i}.xml" in names, names
        assert "ppt/media/image1.jpg" in names and zf.read("ppt/media/image1.jpg") == photo_bytes
        for name in names:
            if name.endswith(".xml") or name.endswith(".rels"):
                ET.fromstring(zf.read(name))
        s1_xml = zf.read("ppt/slides/slide1.xml").decode("utf-8")
        assert "<p:pic>" in s1_xml, "slide 1 missing full-slide photo"
        s4_xml = zf.read("ppt/slides/slide4.xml").decode("utf-8")
        for prst in ('prst="roundRect"', 'prst="ellipse"', 'prst="line"'):
            assert prst in s4_xml, f"slide 4 missing {prst}"
    print(f"PASS  PPTX structure ({pptx_path.stat().st_size:,} bytes, 5 slides, 5 notesSlides, photo + shapes verified)")


def verify_libreoffice(pptx_path: Path, tmp: Path) -> None:
    soffice = shutil.which("soffice")
    assert soffice, "LibreOffice ('soffice') is required for #12 automated PPTX check"
    pdftotext = shutil.which("pdftotext")
    assert pdftotext, "'pdftotext' is required to inspect LibreOffice PDF output"

    lo_ver, _ = run([soffice, "--version"])
    lo_ver = lo_ver.strip()

    for fmt in ("pdf", "odp"):
        out_dir = tmp / f"lo-{fmt}"
        profile_dir = tmp / f"lo-profile-{fmt}"
        out_dir.mkdir(parents=True, exist_ok=True)
        profile_dir.mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env["HOME"] = str(profile_dir)
        stdout, stderr = run(
            [
                soffice,
                f"-env:UserInstallation=file://{profile_dir}",
                "--headless",
                "--norestore",
                "--convert-to",
                fmt,
                "--outdir",
                str(out_dir),
                str(pptx_path),
            ],
            env=env,
        )
        combined = (stdout + "\n" + stderr).lower()
        for bad in REPAIR_PATTERNS:
            assert bad not in combined, f"LibreOffice ({fmt}) reported {bad!r}:\nstdout={stdout}\nstderr={stderr}"

    # Verify projected slides PDF: 5 pages, all text present, speaker notes absent.
    lo_pdf = tmp / "lo-pdf" / (pptx_path.stem + ".pdf")
    assert lo_pdf.exists(), lo_pdf
    extracted, _ = run([pdftotext, str(lo_pdf), "-"])
    pages = extracted.split("\f")
    if pages and pages[-1] == "":
        pages.pop()
    assert len(pages) == 5, f"expected 5 LibreOffice PDF pages, got {len(pages)}"
    for idx, (page_text, want_lines, note_lines) in enumerate(zip(pages, EXPECTED_SLIDE_LINES, EXPECTED_NOTES), start=1):
        actual = [line.strip() for line in page_text.splitlines() if line.strip()]
        normalized = [line.lstrip("•").strip() for line in actual]
        pos = 0
        for want in want_lines:
            found = False
            for j in range(pos, len(normalized)):
                if want in normalized[j] or want in actual[j]:
                    pos = j + 1
                    found = True
                    break
            assert found, f"LibreOffice slide {idx}: missing {want!r} in order; got {actual!r}"
        for note in note_lines:
            assert note not in page_text, f"LibreOffice slide {idx}: speaker note leaked onto projected slide: {note!r}"

    # Verify ODP conversion: embedded photo, shapes, and all 5 slides' speaker notes intact.
    lo_odp = tmp / "lo-odp" / (pptx_path.stem + ".odp")
    assert lo_odp.exists(), lo_odp
    with zipfile.ZipFile(lo_odp, "r") as zf:
        odp_names = zf.namelist()
        assert any(n.startswith("Pictures/") for n in odp_names), f"LibreOffice ODP missing Pictures/: {odp_names}"
        content = ET.fromstring(zf.read("content.xml"))
    draw_ns = "{urn:oasis:names:tc:opendocument:xmlns:drawing:1.0}"
    pres_ns = "{urn:oasis:names:tc:opendocument:xmlns:presentation:1.0}"
    odp_pages = list(content.iter(f"{draw_ns}page"))
    assert len(odp_pages) == 5, f"expected 5 ODP pages, got {len(odp_pages)}"
    content_raw = ET.tostring(content, encoding="unicode")
    assert "custom-shape" in content_raw and "image" in content_raw, "LibreOffice ODP missing shape/image frames"
    for idx, (page, want_notes) in enumerate(zip(odp_pages, EXPECTED_NOTES), start=1):
        notes_el = page.find(f"{pres_ns}notes")
        got = "".join(notes_el.itertext()) if notes_el is not None else ""
        for want in want_notes:
            assert want in got, f"LibreOffice ODP slide {idx} notes missing {want!r}; got {got!r}"

    print(f"PASS  LibreOffice ({lo_ver}): opened without repair prompt; 5 slides, photo, shapes, and speaker notes verified (notes absent from projected slides)")


def verify_native_pdfs(pdf_path: Path, pdf_notes_path: Path) -> None:
    pdftotext = shutil.which("pdftotext")
    if not pdftotext:
        print("SKIP  native PDF pdftotext check ('pdftotext' not found)")
        return
    slides_text, _ = run([pdftotext, str(pdf_path), "-"])
    pages = slides_text.split("\f")
    if pages and pages[-1] == "":
        pages.pop()
    assert len(pages) == 5, f"native PDF expected 5 pages, got {len(pages)}"
    for idx, (page_text, want_lines, note_lines) in enumerate(zip(pages, EXPECTED_SLIDE_LINES, EXPECTED_NOTES), start=1):
        for want in want_lines:
            assert want in page_text, f"native PDF slide {idx} missing {want!r}"
        for note in note_lines:
            assert note not in page_text, f"native PDF slide {idx} leaked note {note!r}"

    notes_text, _ = run([pdftotext, str(pdf_notes_path), "-"])
    for idx, note_lines in enumerate(EXPECTED_NOTES, start=1):
        for note in note_lines:
            assert note in notes_text, f"native notes PDF slide {idx} missing note {note!r}"
    print(f"PASS  Native PDF exports ({pdf_path.stat().st_size:,} B slides + {pdf_notes_path.stat().st_size:,} B notes verified)")


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate and validate the #12 five-slide weekly update fixture.")
    ap.add_argument("--tool", type=Path, required=True, help="Compiled weekly-update Odin binary")
    ap.add_argument("--out-dir", type=Path, default=Path("build/beta/weekly-update"))
    args = ap.parse_args()

    out = args.out_dir
    out.mkdir(parents=True, exist_ok=True)
    photo = out / "weekly-update-hero.jpg"
    vdeck = out / "weekly-update.vdeck"
    pdf = out / "weekly-update.pdf"
    pdf_notes = out / "weekly-update-notes.pdf"
    pptx = out / "weekly-update.pptx"

    photo_bytes = make_hero_photo_jpeg(photo)
    stdout, _ = run([str(args.tool), "generate", str(photo), str(vdeck), str(pdf), str(pdf_notes), str(pptx)])
    print(stdout.strip())

    # Determinism check: exporting a second time yields identical PPTX bytes.
    with tempfile.TemporaryDirectory(prefix="visideck-weekly-check-") as td:
        tmp = Path(td)
        vdeck2, pdf2, pdf_notes2, pptx2 = tmp / "w2.vdeck", tmp / "w2.pdf", tmp / "w2-notes.pdf", tmp / "w2.pptx"
        run([str(args.tool), "generate", str(photo), str(vdeck2), str(pdf2), str(pdf_notes2), str(pptx2)])
        assert vdeck.read_bytes() == vdeck2.read_bytes(), "weekly update .vdeck is not deterministic"
        assert pptx.read_bytes() == pptx2.read_bytes(), "weekly update .pptx is not deterministic"

        verify_pptx_structure(pptx, photo_bytes)
        verify_native_pdfs(pdf, pdf_notes)
        verify_libreoffice(pptx, tmp)
        reimp_out, _ = run([str(args.tool), "reimport-check", str(vdeck), str(pptx)])
        print(reimp_out.strip())

    print(f"Artifacts ready in {out} (sha256={hashlib.sha256(pptx.read_bytes()).hexdigest()[:16]}...)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
