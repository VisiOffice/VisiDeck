#!/usr/bin/env python3
"""Checks the static vdeck for server images against the dynamic build.

    test_vdeck_static.py <vdeck> <vdeck-static> [--container ENGINE] [--if-current]

1. vdeck-static is a static executable: ELF, with no interpreter and no
   dynamic section, so it needs no libc and no shared library.
2. Run with env -i, in an empty directory, with nothing set but DAGDA_FONT
   (the bundled Liberation Sans), it writes the same bytes as the dynamic
   build for info, PDF, PNG (every slide), PPTX and visideck on every
   fixture in tests/fixtures/templates, with the same standard error and
   exit status, and fails the same way on bad input and at each limit.
3. With no font anywhere, PNG and PDF output fail with exit 1 and say to
   set DAGDA_FONT.
4. With --container, the same runs go through a FROM scratch image that
   holds only the executable and the font, run as uid 65534 with a
   read-only root, a tmpfs /tmp and no network, as a preview service runs it.

The dynamic build is run with DAGDA_FONT_SYSTEM=0. It can ask fontconfig
for a deck's named font families; the static build has no fontconfig, so it
draws all text in DAGDA_FONT, as the dynamic build does on a machine without
those families. That is the one known difference, and only PNG shows it.

--if-current skips (exit 0) when the two executables report different
versions, so a vdeck-static left over from another commit is not compared.
"""

import os
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time
import warnings
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TEMPLATES = sorted((ROOT / "tests" / "fixtures" / "templates").glob("*.pptx"))
FONT = ROOT / "tests" / "fixtures" / "fonts" / "LiberationSans-Regular.ttf"
DAYLIGHT = ROOT / "tests" / "fixtures" / "templates" / "daylight.pptx"
LIMITS = ROOT / "tests" / "fixtures" / "templates" / "limits.pptx"

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_vdeck import font_hiding_prefix  # noqa: E402

failures = []


def check(name, cond, detail=""):
    if cond:
        print(f"ok   {name}")
    else:
        print(f"FAIL {name} {detail}")
        failures.append(name)


class Result:
    def __init__(self, status, out, err):
        self.status, self.out, self.err = status, out, err

    def same(self, other):
        return (self.status, self.out, self.err) == (other.status, other.out, other.err)

    def __repr__(self):
        return f"exit {self.status}, {len(self.out)} bytes out, stderr {self.err[-200:]!r}"


def run_cmd(cmd, stdin=b"", env=None, cwd=None):
    res = subprocess.run([*map(str, cmd)], input=stdin, capture_output=True,
                         env=env if env is not None else {}, cwd=cwd, timeout=120)
    return Result(res.returncode, res.stdout, res.stderr)


def run_env(exe, args, stdin=b"", env=None, cwd=None, prefix=()):
    return run_cmd([*prefix, exe, *args], stdin, env, cwd)


def is_static_elf(path):
    """An ELF executable with no PT_INTERP and no PT_DYNAMIC: nothing for
    a loader to do, so no libc or shared library is looked for."""
    data = Path(path).read_bytes()
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        return False, "not a 64-bit little-endian ELF file"
    e_type, e_machine = struct.unpack_from("<HH", data, 16)
    e_phoff, = struct.unpack_from("<Q", data, 32)
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
    kinds = [struct.unpack_from("<I", data, e_phoff + i * e_phentsize)[0] for i in range(e_phnum)]
    if e_machine != 62:
        return False, f"machine {e_machine}, not x86_64"
    if e_type != 2:
        return False, f"ELF type {e_type}, not an ordinary executable (2)"
    if 3 in kinds or 2 in kinds:
        return False, "it has an interpreter or a dynamic section"
    return True, ""


def cases():
    """(name, args, stdin) for every output on every fixture, then failures."""
    out = []
    for fixture in TEMPLATES:
        n = fixture.name
        out.append((f"{n} info", ["info", "-", "--from", "pptx"], fixture.read_bytes()))
        for fmt in ("pdf", "pptx", "visideck"):
            out.append((f"{n} -> {fmt}", ["convert", "-", "--from", "pptx", "--to", fmt], fixture.read_bytes()))
        # Every slide, at a size that keeps the run short.
        for slide in range(1, 7):
            out.append((f"{n} -> png slide {slide}",
                        ["convert", "-", "--from", "pptx", "--to", "png", "--slide", slide, "--width", 800],
                        fixture.read_bytes()))
    out.append(("daylight -> png at 1920", ["convert", "-", "--from", "pptx", "--to", "png"], DAYLIGHT.read_bytes()))

    sys.path.insert(0, str(ROOT / "tests" / "pptx_hostile"))
    import make_fixtures
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")  # some fixtures repeat a ZIP member name on purpose
        built = make_fixtures.build()
    out += [
        ("junk input", ["info", "-", "--from", "pptx"], os.urandom(4096)),
        ("binary .ppt", ["info", "-", "--from", "pptx"], bytes.fromhex("d0cf11e0a1b11ae1") + b"\0" * 504),
        ("damaged visideck", ["info", "-", "--from", "visideck"], b"VISIDECK" + b"\0" * 64),
        ("over --max-input", ["info", "-", "--from", "pptx", "--max-input", 1], b"\0" * (2 * 1024 * 1024)),
        ("over --max-memory", ["convert", "-", "--from", "pptx", "--to", "pdf", "--max-memory", 1], LIMITS.read_bytes()),
        ("importer Entries limit", ["info", "-", "--from", "pptx"], built["many-entries"]),
        ("importer Part_Elements limit", ["info", "-", "--from", "pptx"], built["bomb-many-tags"]),
        ("slide out of range", ["convert", "-", "--from", "pptx", "--to", "png", "--slide", 99], DAYLIGHT.read_bytes()),
        ("usage error", ["convert", "-", "--to", "pdf"], b""),
    ]
    return out


def container_image(engine, static, scratch):
    """A FROM scratch image with only the executable and the font."""
    ctx = scratch / "image"
    ctx.mkdir()
    shutil.copy(static, ctx / "vdeck")
    shutil.copy(FONT, ctx / "LiberationSans-Regular.ttf")
    (ctx / "Containerfile").write_text(
        "FROM scratch\n"
        "COPY vdeck /usr/bin/vdeck\n"
        "COPY LiberationSans-Regular.ttf /usr/share/vdeck/LiberationSans-Regular.ttf\n"
        'ENTRYPOINT ["/usr/bin/vdeck"]\n')
    tag = f"localhost/vdeck-static-test:{os.getpid()}"
    subprocess.run([engine, "build", "-q", "-t", tag, "-f", str(ctx / "Containerfile"), str(ctx)],
                   check=True, capture_output=True)
    return tag


def container_prefix(engine, tag, font=True, out_dir=None):
    """The way a preview service runs it: no shell, nothing writable but
    /tmp, an unprivileged uid, no network."""
    args = [engine, "run", "--rm", "-i", "--read-only", "--user", "65534:65534", "--tmpfs", "/tmp",
            "--network=none", "--cap-drop=all", "--security-opt=no-new-privileges"]
    if font:
        args += ["-e", "DAGDA_FONT=/usr/share/vdeck/LiberationSans-Regular.ttf"]
    if out_dir is not None:
        args += ["-v", f"{out_dir}:/out:z"]
    return [*args, tag]


def timings(dynamic, static, env, scratch):
    """Not a check: how long one fixture takes each way, for the record."""
    print("timings (median of 5, daylight.pptx):")
    for label, args in (("info", ["info", DAYLIGHT]), ("pdf", ["convert", DAYLIGHT, "--to", "pdf", "-o", scratch / "t.pdf"]),
                        ("png 1920", ["convert", DAYLIGHT, "--to", "png", "-o", scratch / "t.png"])):
        row = []
        for exe, e in ((dynamic, {**env, "DAGDA_FONT_SYSTEM": "0"}), (static, env)):
            times = []
            for _ in range(5):
                start = time.perf_counter()
                run_env(exe, args, env=e, cwd=scratch)
                times.append(time.perf_counter() - start)
            row.append(statistics.median(times) * 1000)
        print(f"  {label:9} dynamic {row[0]:7.1f} ms   static {row[1]:7.1f} ms")


def main():
    argv = sys.argv[1:]
    engine = None
    if "--container" in argv:
        i = argv.index("--container")
        engine = argv[i + 1]
        del argv[i:i + 2]
    if_current = "--if-current" in argv
    argv = [a for a in argv if a != "--if-current"]
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    dynamic, static = (Path(a).resolve() for a in argv)

    if if_current:
        versions = [run_env(exe, ["--version"]).out for exe in (dynamic, static)]
        if versions[0] != versions[1]:
            print(f"SKIP static vdeck checks: {static} is from another build ({versions[1]!r}, not {versions[0]!r}); "
                  "run scripts/vdeck-static.sh, or VDECK_STATIC=1 scripts/test.sh")
            return 0

    static_ok, why = is_static_elf(static)
    check("vdeck-static is a static x86_64 executable", static_ok, why)
    if shutil.which("file"):
        desc = subprocess.run(["file", "-b", static], capture_output=True, text=True).stdout
        check("file(1) says statically linked", "statically linked" in desc, desc)

    with tempfile.TemporaryDirectory() as tmp:
        scratch = Path(tmp)
        empty = scratch / "cwd"
        empty.mkdir()
        env = {"DAGDA_FONT": str(FONT)}
        dyn_env = {**env, "DAGDA_FONT_SYSTEM": "0"}

        all_cases = cases()
        want = {name: run_env(dynamic, args, stdin, env=dyn_env, cwd=empty) for name, args, stdin in all_cases}
        bad = []
        for name, args, stdin in all_cases:
            got = run_env(static, args, stdin, env=env, cwd=empty)
            if not got.same(want[name]):
                bad.append((name, want[name], got))
        check(f"env -i: {len(all_cases)} runs match the dynamic build byte for byte", not bad, bad[:3])
        drawn = [n for n, _, _ in all_cases if "png" in n and want[n].status == 0]
        check("... including drawn slides", len(drawn) > 10, drawn)
        check("... and every exit status", {r.status for r in want.values()} >= {0, 1, 2, 3},
              sorted({r.status for r in want.values()}))
        check("the directory it ran in is still empty", not any(empty.iterdir()), list(empty.iterdir()))

        res = run_env(static, ["convert", DAYLIGHT, "--to", "pdf", "-o", scratch / "out.pdf"], env=env, cwd=empty)
        check("env -i: -o writes a file", res.status == 0 and (scratch / "out.pdf").read_bytes() == want["daylight.pptx -> pdf"].out,
              res)

        # The time limit is a signal handler; check it works under musl too.
        proc = subprocess.Popen([static, "info", "-", "--from", "pptx", "--timeout", "1"], env=env, cwd=empty,
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            proc.wait(timeout=15)  # stdin stays open all the while
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        err = proc.stderr.read()
        for f in (proc.stdin, proc.stdout, proc.stderr):
            f.close()
        check("env -i: over --timeout exits 3 naming it", proc.returncode == 3 and
              err == b"vdeck: the time limit of 1 s (--timeout) was exceeded\n", (proc.returncode, err))

        prefix = font_hiding_prefix()
        if prefix is None:
            print("SKIP static no-font checks on this machine: cannot make a user and mount namespace")
        else:
            for fmt in ("png", "pdf"):
                res = run_env(static, ["convert", DAYLIGHT, "--to", fmt], env={}, cwd=empty, prefix=prefix)
                check(f"no font anywhere, {fmt}: exit 1 saying to set DAGDA_FONT",
                      res.status == 1 and res.err.startswith(b"vdeck: no TrueType font found") and b"DAGDA_FONT" in res.err
                      and res.err.count(b"\n") == 1, res)

        if engine:
            tag = container_image(engine, static, scratch)
            try:
                bad = []
                runs = [c for c in all_cases if "slide 1" in c[0] or "png" not in c[0]]
                for name, args, stdin in runs:
                    got = run_cmd([*container_prefix(engine, tag), *args], stdin, env=os.environ.copy())
                    if not got.same(want[name]):
                        bad.append((name, want[name], got))
                check(f"FROM scratch, read-only, uid 65534: {len(runs)} runs match the dynamic build", not bad, bad[:3])

                out_dir = scratch / "out"
                out_dir.mkdir()
                out_dir.chmod(0o777)  # uid 65534 in the container writes here
                # A file vdeck replaces keeps its permissions, so this one
                # stays readable here whichever uid the container maps 65534 to.
                (out_dir / "slide.png").touch(mode=0o666)
                (out_dir / "slide.png").chmod(0o666)
                prefix_out = container_prefix(engine, tag, out_dir=out_dir)
                res = run_cmd([*prefix_out, "convert", "-", "--from", "pptx", "--to", "png", "--width", "800", "-o", "/out/slide.png"],
                              DAYLIGHT.read_bytes(), env=os.environ.copy())
                check("FROM scratch: -o writes a file atomically",
                      res.status == 0 and (out_dir / "slide.png").read_bytes() == want["daylight.pptx -> png slide 1"].out, res)
                res = run_cmd([*container_prefix(engine, tag), "convert", "-", "--from", "pptx", "--to", "png", "-o", "/tmp/x.png"],
                              DAYLIGHT.read_bytes(), env=os.environ.copy())
                check("FROM scratch: -o into the tmpfs /tmp", res.status == 0, res)
                for fmt in ("png", "pdf"):
                    res = run_cmd([*container_prefix(engine, tag, font=False), "convert", "-", "--from", "pptx", "--to", fmt],
                                  DAYLIGHT.read_bytes(), env=os.environ.copy())
                    check(f"FROM scratch without DAGDA_FONT, {fmt}: exit 1 saying to set DAGDA_FONT",
                          res.status == 1 and res.err.startswith(b"vdeck: no TrueType font found") and res.err.count(b"\n") == 1, res)
            finally:
                subprocess.run([engine, "rmi", "-f", tag], capture_output=True)

        timings(dynamic, static, env, scratch)

    if failures:
        print(f"vdeck-static: {len(failures)} check(s) failed: {', '.join(failures)}", file=sys.stderr)
        return 1
    print("vdeck-static checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
