#!/usr/bin/env python3
"""Imports every hostile PPTX fixture and checks it fails cleanly.

    run.py [--sanitize] [--report-only] [--only NAME ...]

Generates the fixtures (make_fixtures.py) into build/pptx_hostile_fixtures, builds
the driver (main.odin), and imports each fixture in a process of its own,
so one crash cannot hide the rest. Each import must:

- finish within TIME_LIMIT seconds and stay under RSS_LIMIT bytes,
- exit cleanly: no crash, no assert, no leak or bad free (the driver
  tracks every allocation), and a deck that imported must save and load,
- and say what expectations.txt says it must, where it says anything
  (make_fixtures.py's EXPECT lists the forms).

--sanitize builds the driver with -sanitize:address, when the compiler
and platform support it, and allows ASan's slower runs and larger RSS.
--report-only prints every result without failing, for comparing builds.
"""

import os
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
ODIN = os.environ.get("ODIN") or "odin"
DAGDA_DIR = os.environ.get("DAGDA_DIR") or str(ROOT / ".deps" / "dagda")
OFFICE_FORMATS_DIR = os.environ.get("OFFICE_FORMATS_DIR") or str(ROOT / ".deps" / "office-formats")
BUILD = ROOT / "build"
FIXTURES = BUILD / "pptx_hostile_fixtures"

# A preview server imports untrusted files one after another; these are
# what one import may take. The importer's own limits (export/pptx_import.odin)
# keep a hostile file far below them; they leave room for a debug build.
TIME_LIMIT = 20.0
RSS_LIMIT = 1536 * 1024 * 1024
ASAN_TIME_LIMIT = 120.0
ASAN_RSS_LIMIT = 6 * 1024 * 1024 * 1024


def build_driver(sanitize: bool) -> Path:
    out = BUILD / ("pptx_hostile_asan" if sanitize else "pptx_hostile")
    cmd = [ODIN, "build", str(HERE), f"-collection:dagda={DAGDA_DIR}", f"-collection:office={OFFICE_FORMATS_DIR}", f"-out:{out}", "-o:speed" if not sanitize else "-debug"]
    if sanitize:
        cmd.append("-sanitize:address")
    subprocess.run(cmd, check=True, cwd=ROOT)
    return out


def measure(driver: Path, path: Path, time_limit: float):
    # ru_maxrss over RUSAGE_CHILDREN is the largest child so far, so each
    # import runs under a fresh wrapper process to get its own peak.
    code = (
        "import resource,subprocess,sys;"
        "r=subprocess.run(sys.argv[1:],capture_output=True);"
        "sys.stdout.buffer.write(r.stdout);sys.stderr.buffer.write(r.stderr);"
        "print('rss=%d'%(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*1024));"
        "sys.exit(r.returncode if r.returncode>=0 else 128-r.returncode)"
    )
    start = time.monotonic()
    env = dict(os.environ)
    env.setdefault("ASAN_OPTIONS", "detect_leaks=0:allocator_may_return_null=1")
    try:
        res = subprocess.run([sys.executable, "-I", "-c", code, str(driver), str(path)], capture_output=True, timeout=time_limit, env=env)
    except subprocess.TimeoutExpired:
        return "timeout", {}, time.monotonic() - start, 0
    elapsed = time.monotonic() - start
    fields = {}
    for word in res.stdout.decode(errors="replace").split():
        k, _, v = word.partition("=")
        fields[k] = v
    rss = int(fields.get("rss", "0"))
    if res.returncode > 128:
        return f"crash({signal.Signals(res.returncode - 128).name})", fields, elapsed, rss
    if res.returncode != 0:
        tail = res.stderr.decode(errors="replace").strip().splitlines()[-3:]
        return f"exit({res.returncode}): {' | '.join(tail)}", fields, elapsed, rss
    return "clean", fields, elapsed, rss


def check_expectation(expect: str, fields: dict[str, str]) -> str:
    ok = fields.get("ok") == "true"
    notes = set(filter(None, fields.get("notes", "").split(",")))
    if expect == "ok":
        return "" if ok else "expected to import"
    if expect == "fail":
        return "" if not ok else "expected to be refused"
    kind, _, value = expect.partition("=")
    if kind == "notes":
        missing = set(value.split(",")) - notes
        if not ok:
            return f"expected to import with notes {value}"
        return f"missing notes {','.join(sorted(missing))}" if missing else ""
    if kind == "exact":
        want = set(filter(None, value.split(",")))
        if not ok:
            return f"expected to import with notes {value or '(none)'}"
        return "" if notes == want else f"expected exactly notes {value or '(none)'}, got {','.join(sorted(notes)) or '(none)'}"
    if kind == "limit":
        if ok:
            return f"expected to be refused at limit {value}"
        return "" if fields.get("limit") == value else f"expected limit {value}, got {fields.get('limit')}"
    return f"unknown expectation {expect}"


def main() -> int:
    args = sys.argv[1:]
    sanitize = "--sanitize" in args
    report_only = "--report-only" in args
    only = set(args[args.index("--only") + 1:]) if "--only" in args else set()
    subprocess.run([sys.executable, str(HERE / "make_fixtures.py"), str(FIXTURES)], check=True)
    try:
        driver = build_driver(sanitize)
    except subprocess.CalledProcessError:
        if sanitize:
            print("pptx hostile ASan run SKIPPED: the compiler could not build with -sanitize:address", file=sys.stderr)
            return 0
        raise
    time_limit = ASAN_TIME_LIMIT if sanitize else TIME_LIMIT
    rss_limit = ASAN_RSS_LIMIT if sanitize else RSS_LIMIT
    expectations = {}
    for line in (FIXTURES / "expectations.txt").read_text().splitlines():
        name, _, expect = line.partition(" ")
        expectations[name] = expect
    failures = []
    for path in sorted(FIXTURES.glob("*.pptx")):
        name = path.stem
        if only and name not in only:
            continue
        status, fields, elapsed, rss = measure(driver, path, time_limit)
        problems = []
        if status != "clean":
            problems.append(status)
        if rss > rss_limit:
            problems.append(f"rss {rss // (1024 * 1024)} MB over {rss_limit // (1024 * 1024)} MB")
        if status == "clean" and name in expectations and not sanitize:
            if why := check_expectation(expectations[name], fields):
                problems.append(why)
        summary = " ".join(f"{k}={fields[k]}" for k in ("ok", "slides", "notes", "limit", "ms", "peak", "leaks") if k in fields)
        print(f"{'FAIL' if problems else 'ok  '} {name:36} {elapsed:6.2f}s rss={rss // (1024 * 1024)}MB {summary}"
              + (f"  <- {'; '.join(problems)}" if problems else ""), flush=True)
        if problems:
            failures.append(name)
    label = "pptx hostile (ASan)" if sanitize else "pptx hostile"
    if failures and not report_only:
        print(f"{label}: {len(failures)} fixture(s) failed: {', '.join(failures)}", file=sys.stderr)
        return 1
    print(f"{label}: done")
    return 0


if __name__ == "__main__":
    sys.exit(main())
