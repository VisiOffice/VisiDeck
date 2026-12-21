#!/usr/bin/env python3
"""End-to-end tests for vdeck, the command-line converter.

    test_vdeck.py <path to vdeck>

Every run has DISPLAY, WAYLAND_DISPLAY and SDL_VIDEODRIVER removed from its
environment, so everything here is also the check that vdeck needs no
display. Covers the interface other programs build against: the info JSON,
"note: " lines, stdin and stdout, exit statuses 0/1/2/3 with a one-line
"vdeck: " reason, help and version, and broken or hostile input.
"""

import io
import json
import os
import pty
import random
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import warnings
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "tests" / "fixtures"
DAYLIGHT = FIXTURES / "templates" / "daylight.pptx"
LIMITS = FIXTURES / "templates" / "limits.pptx"
SIX = FIXTURES / "six-slides-v2.vdeck"

ENV = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY", "SDL_VIDEODRIVER")}

VDECK = ""
SCRATCH = Path()
failures = []


def run(*args, stdin=b"", timeout=60):
    return subprocess.run([VDECK, *map(str, args)], input=stdin, capture_output=True, env=ENV, timeout=timeout)


def check(name, cond, detail=""):
    if cond:
        print(f"ok   {name}")
    else:
        print(f"FAIL {name} {detail}")
        failures.append(name)


def ok(res):
    return res.returncode == 0


def one_line_reason(res):
    """A failure says why on exactly one line starting "vdeck: "."""
    err = res.stderr.decode("utf-8", "replace")
    lines = err.splitlines()
    return len(lines) == 1 and lines[0].startswith("vdeck: ") and res.stdout == b""


def info(*args, stdin=b""):
    res = run("info", *args, stdin=stdin)
    assert ok(res), res.stderr
    return json.loads(res.stdout)


def png_size(data):
    assert data[:8] == b"\x89PNG\r\n\x1a\n", data[:8]
    return struct.unpack(">II", data[16:24])


def pdf_pages(data):
    return len(re.findall(rb"/Type /Page\b(?!s)", data))


def with_hidden_slide(src, dst, number):
    """Copy a .pptx, marking slide number as hidden (show="0")."""
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            if item.filename == f"ppt/slides/slide{number}.xml":
                data = re.sub(rb"<p:sld\b", b'<p:sld show="0"', data, count=1)
            zout.writestr(item, data)


def test_help_and_version():
    res = run("--help")
    out = res.stdout.decode()
    check("--help exits 0", ok(res))
    check("--help documents every command and limit",
          all(w in out for w in ("convert", "info", "--to", "--from", "--max-input", "--max-memory", "--timeout", "exit status")))
    check("help never names the vendor", "PowerPoint" not in out)
    for args in (("help", "convert"), ("convert", "--help"), ("help", "info"), ("info", "--help")):
        res = run(*args)
        check(f"{' '.join(args)} exits 0 with usage", ok(res) and res.stdout.startswith(b"usage: vdeck " + args[0 if args[0] != "help" else 1].encode()))
    res = run("--version")
    check("--version prints 'vdeck <version>'", ok(res) and re.fullmatch(rb"vdeck \S+\n", res.stdout) is not None, res.stdout)


def test_info_json():
    doc = info(LIMITS)
    check("info has exactly the agreed keys",
          list(doc) == ["format", "slide_count", "slide_size", "slides", "notes", "partial"], list(doc))
    check("info format", doc["format"] == "pptx")
    check("info slide size in EMU (a 4:3 file keeps its size)", doc["slide_size"] == {"width_emu": 9144000, "height_emu": 6858000}, doc["slide_size"])
    check("info of a 16:9 file", info(DAYLIGHT)["slide_size"] == {"width_emu": 12192000, "height_emu": 6858000})
    check("info slides counted from 1", [s["index"] for s in doc["slides"]] == list(range(1, doc["slide_count"] + 1)))
    check("info slide keys", all(list(s) == ["index", "title", "hidden"] for s in doc["slides"]))
    check("info lists import notes", len(doc["notes"]) > 3 and all(isinstance(n, str) and n for n in doc["notes"]), doc["notes"])
    check("info partial when there are notes", doc["partial"] is True)
    check("info notes never name the vendor", not any("PowerPoint" in n for n in doc["notes"]))

    doc = info(SIX)
    check("info on a visideck file", doc["format"] == "visideck" and doc["notes"] == [] and doc["partial"] is False, doc)
    check("info titles", [s["title"] for s in doc["slides"]] ==
          ["Project update — November", "Risks", "Progress", "Schedule", "Budget", "Next steps"])

    hidden = SCRATCH / "hidden.pptx"
    with_hidden_slide(DAYLIGHT, hidden, 2)
    doc = info(hidden)
    check("info reports hidden slides", [s["hidden"] for s in doc["slides"]][:2] == [False, True], doc["slides"])
    res = run("convert", hidden, "--to", "pdf")
    check("a PDF leaves hidden slides out", ok(res) and pdf_pages(res.stdout) == doc["slide_count"] - 1)


def test_round_trips():
    base = info(DAYLIGHT)
    vd, back = SCRATCH / "daylight.visideck", SCRATCH / "daylight-again.pptx"
    res = run("convert", DAYLIGHT, "--to", "visideck", "-o", vd)
    check("pptx -> visideck", ok(res) and vd.read_bytes().startswith(b"VISIDECK"))
    res = run("convert", vd, "-o", back)  # the format follows -o's name
    check("visideck -> pptx", ok(res) and res.stderr == b"")
    with zipfile.ZipFile(back) as z:
        check("written pptx is a valid archive", z.testzip() is None and "ppt/presentation.xml" in z.namelist())
    again = info(back)
    check("pptx -> visideck -> pptx keeps every slide and title",
          [(s["title"], s["hidden"]) for s in again["slides"]] == [(s["title"], s["hidden"]) for s in base["slides"]])

    res = run("convert", SIX, "--to", "pptx")
    roundtrip = run("convert", "-", "--from", "pptx", "--to", "visideck", stdin=res.stdout)
    check("visideck -> pptx -> visideck through pipes", ok(res) and ok(roundtrip))
    titles = [s["title"] for s in info("-", "--from", "visideck", stdin=roundtrip.stdout)["slides"]]
    check("... keeps the titles", titles == [s["title"] for s in info(SIX)["slides"]], titles)

    res = run("convert", DAYLIGHT, "--to", "pdf")
    check("pptx -> pdf", ok(res) and res.stdout.startswith(b"%PDF-") and pdf_pages(res.stdout) == base["slide_count"])
    if shutil.which("pdftotext"):
        pdf = SCRATCH / "daylight.pdf"
        pdf.write_bytes(res.stdout)
        text = subprocess.run(["pdftotext", pdf, "-"], capture_output=True, text=True).stdout
        check("pdf carries the slide titles", all(s["title"] in text for s in base["slides"] if s["title"]))


def test_png():
    for width, want in ((640, (640, 360)), (333, (333, 187)), (1920, (1920, 1080))):
        res = run("convert", DAYLIGHT, "--to", "png", "--width", width)
        check(f"png width {width}", ok(res) and png_size(res.stdout) == want)
    res = run("convert", SIX, "--to", "png", "--slide", 6, "--width", 320, "-o", SCRATCH / "six.png")
    check("png of a later slide to a file", ok(res) and png_size((SCRATCH / "six.png").read_bytes()) == (320, 180))
    one = run("convert", SIX, "--to", "png", "--slide", 1, "--width", 320).stdout
    six = (SCRATCH / "six.png").read_bytes()
    check("different slides draw differently", one != six)
    check("default png is 1920 wide", png_size(run("convert", SIX, "--to", "png").stdout) == (1920, 1080))


def test_stdin_and_notes():
    data = DAYLIGHT.read_bytes()
    res = run("convert", "-", "--from", "pptx", "--to", "png", "--slide", 1, "--width", 640, stdin=data)
    check("stdin pptx -> stdout png", ok(res) and png_size(res.stdout) == (640, 360))
    check("info from stdin matches info from the file", info("-", "--from", "pptx", stdin=data) == info(DAYLIGHT))
    res = run("convert", DAYLIGHT, "--to", "pdf", "-o", "-")
    check("-o - is stdout", ok(res) and res.stdout.startswith(b"%PDF-"))

    res = run("convert", LIMITS, "--to", "pdf", "-o", SCRATCH / "limits.pdf")
    notes = info(LIMITS)["notes"]
    got = res.stderr.decode().splitlines()
    check("convert with omissions exits 0", ok(res))
    check("convert lists the same notes on stderr as 'note: ' lines", got == [f"note: {n}" for n in notes], got)


def with_slide_size(src, dst, cx, cy):
    """Copy a .pptx, giving it another slide size."""
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            if item.filename == "ppt/presentation.xml":
                data = re.sub(rb'<p:sldSz\b[^>]*/>', f'<p:sldSz cx="{cx}" cy="{cy}"/>'.encode(), data, count=1)
            zout.writestr(item, data)


def test_slide_size():
    """A deck's slide size reaches every output (#23)."""
    res = run("convert", LIMITS, "--to", "pptx")
    with zipfile.ZipFile(io.BytesIO(res.stdout)) as z:
        pres = z.read("ppt/presentation.xml")
    check("4:3 pptx -> pptx keeps sldSz", ok(res) and b'<p:sldSz cx="9144000" cy="6858000" type="screen4x3"/>' in pres, pres[:400])
    res = run("convert", LIMITS, "--to", "pdf")
    check("4:3 pdf page is 720 x 540", ok(res) and b"/MediaBox [0 0 720.00 540.00]" in res.stdout)
    res = run("convert", LIMITS, "--to", "png", "--width", 640)
    check("4:3 png is 640 x 480", ok(res) and png_size(res.stdout) == (640, 480))
    with_slide_size(DAYLIGHT, SCRATCH / "wide.pptx", 9144000, 5715000)
    doc = info(SCRATCH / "wide.pptx")
    check("16:10 pptx keeps its size", doc["slide_size"] == {"width_emu": 9144000, "height_emu": 5715000}, doc["slide_size"])
    check("16:10 pptx has no size note", not any("stretched to 16:9" in n for n in doc["notes"]), doc["notes"])
    with_slide_size(DAYLIGHT, SCRATCH / "tiny.pptx", 457200, 457200)
    doc = info(SCRATCH / "tiny.pptx")
    check("out-of-range size is stretched to 16:9", doc["slide_size"] == {"width_emu": 12192000, "height_emu": 6858000}, doc["slide_size"])
    check("out-of-range size has a note", any("stretched to 16:9" in n for n in doc["notes"]), doc["notes"])


def test_failures():
    def failure(name, status, *args, stdin=b"", says=b""):
        res = run(*args, stdin=stdin)
        check(f"{name}: exit {status}", res.returncode == status, f"got {res.returncode}: {res.stderr!r}")
        check(f"{name}: one-line reason", one_line_reason(res), res.stderr)
        if says:
            check(f"{name}: names {says.decode()}", says in res.stderr, res.stderr)

    junk = SCRATCH / "junk.pptx"
    junk.write_bytes(os.urandom(4096))
    ole = SCRATCH / "old.pptx"
    ole.write_bytes(bytes.fromhex("d0cf11e0a1b11ae1") + b"\0" * 504)
    named_ppt = SCRATCH / "talk.ppt"
    named_ppt.write_bytes(b"whatever")
    unknown = SCRATCH / "notes.txt"
    unknown.write_bytes(b"plain text")

    failure("missing file", 1, "info", SCRATCH / "absent.pptx")
    failure("directory", 1, "info", SCRATCH)
    failure("junk pptx", 1, "info", junk)
    failure("binary ppt by contents", 1, "convert", ole, "--to", "pdf")
    failure("binary ppt on stdin", 1, "info", "-", "--from", "pptx", stdin=ole.read_bytes())
    failure("binary ppt by name", 1, "info", named_ppt)
    failure("--from ppt", 1, "info", "-", "--from", "ppt")
    failure("unknown format", 1, "info", unknown)
    failure("damaged visideck", 1, "info", "-", "--from", "visideck", stdin=SIX.read_bytes()[:-9])
    res = run("info", ole)
    check(".ppt reason says .ppt", b".ppt" in res.stderr and b"PowerPoint" not in res.stderr)

    failure("no command", 2)
    failure("unknown command", 2, "frobnicate")
    failure("no --to", 2, "convert", DAYLIGHT)
    failure("stdin without --from", 2, "info", "-", stdin=DAYLIGHT.read_bytes())
    failure("unknown option", 2, "info", DAYLIGHT, "--bogus")
    failure("bad width", 2, "convert", DAYLIGHT, "--to", "png", "--width", "9")
    failure("slide out of range", 2, "convert", DAYLIGHT, "--to", "png", "--slide", 99)
    failure("--slide without png", 2, "convert", DAYLIGHT, "--to", "pdf", "--slide", 1)

    big = SCRATCH / "big.pptx"
    with open(big, "wb") as f:
        f.truncate(3 * 1024 * 1024)  # sparse: refused before it is read
    failure("file over the input limit", 3, "info", big, "--max-input", 2, says=b"limit of 2 MiB (--max-input)")
    failure("stdin over the input limit", 3, "info", "-", "--from", "pptx", "--max-input", 1, stdin=b"\0" * (2 * 1024 * 1024),
            says=b"limit of 1 MiB (--max-input)")
    failure("over the memory limit", 3, "convert", LIMITS, "--to", "pdf", "--max-memory", 1, says=b"limit of 1 MiB (--max-memory)")

    # Standard input that never ends: only the clock can stop this run.
    start = time.monotonic()
    proc = subprocess.Popen([VDECK, "info", "-", "--from", "pptx", "--timeout", "1"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=ENV)
    try:
        proc.wait(timeout=15)  # stdin stays open all the while
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()
    err = proc.stderr.read()
    proc.stdin.close()
    proc.stdout.close()
    proc.stderr.close()
    elapsed = time.monotonic() - start
    check("over the time limit: exit 3", proc.returncode == 3, proc.returncode)
    check("over the time limit: one-line reason naming --timeout",
          err.decode().splitlines() == ["vdeck: the time limit of 1 s (--timeout) was exceeded"], err)
    check("the time limit is kept", elapsed < 5, elapsed)

    res = run("convert", DAYLIGHT, "--to", "pdf", "-o", SCRATCH)
    check("output onto a directory: exit 1", res.returncode == 1 and one_line_reason(res), res.stderr)

    # Binary output is not sprayed onto a terminal.
    master, slave = pty.openpty()
    try:
        res = subprocess.run([VDECK, "convert", DAYLIGHT, "--to", "png"], stdout=slave, stderr=subprocess.PIPE, env=ENV, timeout=60)
    finally:
        os.close(slave)
        os.close(master)
    check("binary to a terminal: exit 2", res.returncode == 2 and res.stderr.startswith(b"vdeck: "), res.stderr)


def test_import_limits():
    """A file the importer refuses at one of its own limits exits 3, and the
    line names that limit (report.limit) so a caller knows raising vdeck's
    options will not help."""
    sys.path.insert(0, str(ROOT / "tests" / "pptx_hostile"))
    import make_fixtures  # the hostile-file generator; it knows which file meets which limit
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")  # some fixtures repeat a ZIP member name on purpose
        built = make_fixtures.build()
    for fixture, limit in (("many-entries", "Entries"), ("bomb-huge-part", "Part_Size"),
                           ("bomb-many-tags", "Part_Elements"), ("bomb-one-slide-200-times", "Bytes"),
                           ("deep-xml-plain", "Part_Depth"), ("huge-attribute", "Part_Text")):
        res = run("info", "-", "--from", "pptx", stdin=built[fixture], timeout=90)
        check(f"{fixture}: exit 3", res.returncode == 3, f"got {res.returncode}: {res.stderr!r}")
        check(f"{fixture}: one line naming the {limit} limit",
              one_line_reason(res) and f"importer's {limit} limit".encode() in res.stderr, res.stderr)


def font_hiding_prefix():
    """A command prefix that runs vdeck where no font can be found: a user
    and mount namespace with an empty /usr/share/fonts and libfontconfig
    replaced by an empty file. None when namespaces are not available."""
    libs = sorted({str(p) for d in ("/usr/lib", "/usr/lib64", "/lib", "/lib64", "/usr/lib/x86_64-linux-gnu", "/lib/x86_64-linux-gnu")
                   for p in Path(d).glob("libfontconfig.so*") if p.exists()})
    script = ("set -e; [ ! -d /usr/share/fonts ] || mount -t tmpfs tmpfs /usr/share/fonts; "
              'for f in "$@"; do case $f in --) shift; break;; esac; mount --bind /dev/null "$f"; shift; done; exec "$@"')
    prefix = ["unshare", "--user", "--map-root-user", "--mount", "sh", "-c", script, "sh", *libs, "--"]
    if shutil.which("unshare") is None or subprocess.run([*prefix, "true"], capture_output=True).returncode != 0:
        return None
    return prefix


def test_no_font():
    """With no usable font, PNG output fails as PDF output does: exit 1 and
    one line saying to set DAGDA_FONT."""
    prefix = font_hiding_prefix()
    if prefix is None:
        print("SKIP no-font checks: cannot make a user and mount namespace here")
        return
    env = {**ENV, "DAGDA_FONT": str(SCRATCH / "no-such-font.ttf")}
    reasons = {}
    for fmt in ("pdf", "png"):
        res = subprocess.run([*prefix, VDECK, "convert", DAYLIGHT, "--to", fmt], capture_output=True, env=env, timeout=60)
        check(f"no font, {fmt}: exit 1", res.returncode == 1, f"got {res.returncode}: {res.stderr!r}")
        check(f"no font, {fmt}: one line saying to set DAGDA_FONT",
              one_line_reason(res) and b"no TrueType font found" in res.stderr and b"DAGDA_FONT" in res.stderr, res.stderr)
        reasons[fmt] = res.stderr.replace(fmt.encode(), b"<format>")
    check("no font: png says what pdf says", reasons["pdf"] == reasons["png"], reasons)


def test_broken_pptx():
    """Truncated and mutated files fail cleanly: an exit status from the
    contract and one line, never a crash or a hang."""
    data = DAYLIGHT.read_bytes()
    rng = random.Random(89)
    cases = [("truncated at %d" % n, data[:n]) for n in (0, 1, 4, 30, 100, len(data) // 3, len(data) // 2, len(data) - 22, len(data) - 1)]
    for i in range(24):
        b = bytearray(data)
        for _ in range(rng.choice((1, 4, 32))):
            b[rng.randrange(len(b))] = rng.randrange(256)
        cases.append((f"mutated #{i}", bytes(b)))
    # An archive whose one part inflates far past the memory limit.
    bomb = io.BytesIO()
    with zipfile.ZipFile(bomb, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", "<Types/>")
        z.writestr("ppt/presentation.xml", b"<p:presentation>" + b" " * (64 * 1024 * 1024))
    cases.append(("zip bomb", bomb.getvalue()))

    bad = []
    for name, blob in cases:
        for args in (("info", "-", "--from", "pptx", "--max-memory", 32),
                     ("convert", "-", "--from", "pptx", "--to", "png", "--width", 160, "--max-memory", 64)):
            res = run(*args, stdin=blob, timeout=90)
            fine = res.returncode in (0, 1, 3)
            if res.returncode != 0:
                fine = fine and one_line_reason(res)
            if not fine:
                bad.append((name, args[0], res.returncode, res.stderr[-200:]))
    check(f"{len(cases)} broken pptx files fail cleanly", not bad, bad)


def main():
    global VDECK, SCRATCH
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    VDECK = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as scratch:
        SCRATCH = Path(scratch)
        for test in (test_help_and_version, test_info_json, test_slide_size, test_round_trips, test_png,
                     test_stdin_and_notes, test_failures, test_import_limits, test_no_font, test_broken_pptx):
            test()
    if failures:
        print(f"vdeck: {len(failures)} check(s) failed: {', '.join(failures)}", file=sys.stderr)
        return 1
    print("vdeck end-to-end checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
