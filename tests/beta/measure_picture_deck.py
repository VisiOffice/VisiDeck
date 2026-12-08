#!/usr/bin/env python3
"""Measurement and crash-recovery harness for the 100-slide picture deck (#13).

Drives the normal VisiDeck Linux executable through Dagda's --socket and
--control-stdin driver and records:
  - Machine, build, display backend, and fixture size/composition
  - Cold open time
  - Time to first editable slide
  - Typing latency (baseline and while autosave runs)
  - Drag latency (baseline and while autosave runs)
  - Peak memory (VmHWM / VmRSS from /proc/<pid>/status)
  - Save time (Ctrl+S)
  - Crash recovery: SIGKILL after a confirmed recovery write, then restore,
    save, and verify the latest edits and every picture survive intact.

Usage:
  ./tests/beta/run_picture_bench.sh
"""

import argparse
import hashlib
import json
import os
import platform
import shutil
import signal
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests" / "native_window"))
import acceptance as host  # noqa: E402


def read_cpu_and_ram() -> dict:
    cpu = "unknown"
    try:
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                cpu = line.split(":", 1)[1].strip()
                break
    except OSError:
        pass
    mem_kb = 0
    try:
        for line in Path("/proc/meminfo").read_text().splitlines():
            if line.startswith("MemTotal:"):
                mem_kb = int(line.split()[1])
                break
    except OSError:
        pass
    return {
        "platform": platform.platform(),
        "machine": platform.machine(),
        "cpu": cpu,
        "cpu_count": os.cpu_count() or 0,
        "ram_mib": round(mem_kb / 1024.0, 1),
    }


def read_proc_memory_kb(pid: int) -> tuple[int, int]:
    """Return (vm_rss_kb, vm_hwm_kb) from /proc/<pid>/status, or (0, 0) if exited."""
    rss = 0
    hwm = 0
    try:
        for line in Path(f"/proc/{pid}/status").read_text().splitlines():
            if line.startswith("VmRSS:"):
                rss = int(line.split()[1])
            elif line.startswith("VmHWM:"):
                hwm = int(line.split()[1])
    except OSError:
        pass
    return rss, hwm


class MemorySampler:
    def __init__(self, pid: int, interval_s: float = 0.02) -> None:
        self.pid = pid
        self.interval_s = interval_s
        self.peak_rss_kb = 0
        self.peak_hwm_kb = 0
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def _run(self) -> None:
        while not self._stop.is_set():
            rss, hwm = read_proc_memory_kb(self.pid)
            if rss > self.peak_rss_kb:
                self.peak_rss_kb = rss
            if hwm > self.peak_hwm_kb:
                self.peak_hwm_kb = hwm
            self._stop.wait(self.interval_s)

    def stop(self) -> tuple[int, int]:
        rss, hwm = read_proc_memory_kb(self.pid)
        self.peak_rss_kb = max(self.peak_rss_kb, rss)
        self.peak_hwm_kb = max(self.peak_hwm_kb, hwm)
        self._stop.set()
        self._thread.join(timeout=2.0)
        return self.peak_rss_kb, self.peak_hwm_kb


def parse_vdeck_full(path: Path) -> dict:
    """Verify CRC-32 and parse all slides, text fields, picture refs, and assets from a v7-v10 document."""
    raw = path.read_bytes()
    if len(raw) < 21 or raw[:8] != b"VISIDECK":
        raise AssertionError(f"{path}: invalid magic")
    stored_crc = struct.unpack_from("<I", raw, len(raw) - 4)[0]
    actual_crc = zlib.crc32(raw[:-4]) & 0xFFFFFFFF
    if stored_crc != actual_crc:
        raise AssertionError(f"{path}: CRC mismatch (stored={stored_crc:#x}, actual={actual_crc:#x})")
    version, count = struct.unpack_from("<II", raw, 8)
    if version == 10:
        sections: dict[bytes, bytes] = {}
        at, end = 16, len(raw) - 4
        while at < end:
            tag = raw[at : at + 4]
            (slen,) = struct.unpack_from("<I", raw, at + 4)
            sections[tag] = raw[at + 8 : at + 8 + slen]
            at += 8 + slen
        if at != end or b"MSTR" not in sections or b"SLDS" not in sections:
            raise AssertionError(f"{path}: malformed v10 sections")
        theme = sections[b"MSTR"][10] if len(sections[b"MSTR"]) > 10 else 0
        slds = sections[b"SLDS"]
        p = 0
        slides = []
        for _ in range(count):
            slide_id, layout_id, sflags = struct.unpack_from("<QQB", slds, p)
            p += 17
            p = host._v10_skip_bg(slds, p)
            if sflags & 4:
                p = host._v10_skip_hf(slds, p)
            notes_id, nlen = struct.unpack_from("<QI", slds, p)
            p += 12
            notes = slds[p : p + nlen].decode("utf-8")
            p += nlen
            if sflags & 8:
                p = host._v10_skip_formatting(slds, p)
            (obj_count,) = struct.unpack_from("<H", slds, p)
            p += 2
            title_id, title, body_id, body = 0, "", 0, ""
            pic_hashes = []
            for _ in range(obj_count):
                tag = slds[p]
                p += 1
                if tag == 0:
                    oid, pkind, pflags, pidx = struct.unpack_from("<QBBI", slds, p)
                    p += 14
                    if pflags & 2:
                        p += 16
                    p = host._v10_skip_body_props(slds, p)
                    if pflags & 8:
                        pic_hashes.append(slds[p : p + 32].hex())
                        p += 32
                    (tlen,) = struct.unpack_from("<I", slds, p)
                    p += 4
                    text = slds[p : p + tlen].decode("utf-8")
                    p += tlen
                    if pflags & 4:
                        p = host._v10_skip_formatting(slds, p)
                    if pflags & 16:
                        p = host._v10_skip_ext(slds, p)
                    if pkind == 0 and (title_id == 0 or pidx == 0):
                        title_id, title = oid, text
                    elif pkind in (1, 2) and (body_id == 0 or pidx == 1):
                        body_id, body = oid, text
                elif tag == 1:
                    _oid, skind, shflags, _le = struct.unpack_from("<QBBB", slds, p)
                    p += 51
                    if skind == 3:
                        pic_hashes.append(slds[p : p + 32].hex())
                        p += 32
                    if shflags & 2:
                        p += 2
                        p = host._v10_skip_body_props(slds, p)
                        (tlen,) = struct.unpack_from("<I", slds, p)
                        p += 4 + tlen
                        if shflags & 4:
                            p = host._v10_skip_formatting(slds, p)
                    if shflags & 8:
                        p = host._v10_skip_ext(slds, p)
                elif tag == 2:
                    _oid, tbflags = struct.unpack_from("<QB", slds, p)
                    p += 27
                    p = host._v10_skip_body_props(slds, p)
                    (tlen,) = struct.unpack_from("<I", slds, p)
                    p += 4 + tlen
                    if tbflags & 2:
                        p = host._v10_skip_formatting(slds, p)
                    if tbflags & 4:
                        p = host._v10_skip_ext(slds, p)
                else:
                    raise AssertionError(f"{path}: unknown v10 object tag {tag}")
            if sflags & 16:
                p = host._v10_skip_ext(slds, p)
            slides.append({
                "slide_id": slide_id,
                "title_id": title_id,
                "title": title,
                "body_id": body_id,
                "body": body,
                "notes_id": notes_id,
                "notes": notes,
                "layout": layout_id,
                "picture_hashes": pic_hashes,
            })
        if p != len(slds):
            raise AssertionError(f"{path}: trailing bytes in SLDS ({p} != {len(slds)})")
        assets: dict[str, int] = {}
        if b"ASET" in sections:
            aset = sections[b"ASET"]
            ap = 0
            while ap < len(aset):
                h = aset[ap : ap + 32]
                (alen,) = struct.unpack_from("<I", aset, ap + 32)
                ap += 36
                payload = aset[ap : ap + alen]
                ap += alen
                if hashlib.sha256(payload).digest() != h:
                    raise AssertionError(f"{path}: corrupted asset hash {h.hex()}")
                assets[h.hex()] = alen
        return {
            "bytes": len(raw),
            "version": version,
            "theme": theme,
            "slides": slides,
            "assets": assets,
        }
    if version not in (7, 8, 9):
        raise AssertionError(f"{path}: unsupported format v{version}")
    at = 16
    slides = []
    for _ in range(count):
        slide_id, title_id, tlen = struct.unpack_from("<QQI", raw, at)
        at += 20
        title = raw[at : at + tlen].decode("utf-8")
        at += tlen
        body_id, blen = struct.unpack_from("<QI", raw, at)
        at += 12
        body = raw[at : at + blen].decode("utf-8")
        at += blen
        at += 32  # title_rect + body_rect
        notes_id, nlen = struct.unpack_from("<QI", raw, at)
        at += 12
        notes = raw[at : at + nlen].decode("utf-8")
        at += nlen
        layout = raw[at]
        at += 1
        (raw_shapes,) = struct.unpack_from("<I", raw, at)
        at += 4
        formatted = (raw_shapes & 0x80000000) != 0
        has_layers = version >= 8 and bool(raw_shapes & 0x40000000)
        shape_count = raw_shapes & (0x3FFFFFFF if version >= 8 else 0x7FFFFFFF)
        pic_hashes = []
        for _ in range(shape_count):
            sid, kind, _ends = struct.unpack_from("<QBB", raw, at)
            img_hash = raw[at + 42 : at + 74]
            if kind == 3:
                pic_hashes.append(img_hash.hex())
            at += 74
        if formatted:
            for _ in range(3):
                runs, aligns = struct.unpack_from("<II", raw, at)
                at += 8 + runs * (16 if version >= 9 else 9) + aligns * 5
        if has_layers:
            layer_bytes, = struct.unpack_from("<I", raw, at)
            at += 4 + layer_bytes
        slides.append({
            "slide_id": slide_id,
            "title_id": title_id,
            "title": title,
            "body_id": body_id,
            "body": body,
            "notes_id": notes_id,
            "notes": notes,
            "layout": layout,
            "picture_hashes": pic_hashes,
        })
    assets_end = len(raw) - 5  # 1 byte theme + 4 bytes CRC
    theme = raw[assets_end]
    if version >= 9 and theme & 0x80:
        font_bytes, = struct.unpack_from("<I", raw, assets_end - 4)
        assets_end -= 4 + font_bytes
        theme &= 0x7f
    assets: dict[str, int] = {}
    while at < assets_end:
        h = raw[at : at + 32]
        (alen,) = struct.unpack_from("<I", raw, at + 32)
        at += 36
        payload = raw[at : at + alen]
        at += alen
        if hashlib.sha256(payload).digest() != h:
            raise AssertionError(f"{path}: corrupted asset hash {h.hex()}")
        assets[h.hex()] = alen
    if at != assets_end:
        raise AssertionError(f"{path}: trailing bytes before theme ({at} != {assets_end})")
    return {
        "bytes": len(raw),
        "version": version,
        "theme": theme,
        "slides": slides,
        "assets": assets,
    }


class TimedAgent(host.Agent):
    """Agent wrapper with a longer timeout so >10s stalls on heavy decks are measured rather than aborted."""

    def call(self, *args: str) -> tuple[int, dict]:
        done = subprocess.run([str(self.binary), str(self.sock), *args], capture_output=True, text=True, timeout=120)
        line = done.stdout.strip().splitlines()[-1] if done.stdout.strip() else ""
        assert line, f"dagda-client {args} printed nothing: {done.stderr!r}"
        return done.returncode, json.loads(line)


def start_window_timed(
    binary: Path,
    sock: Path,
    capture_dir: Path,
    doc: Path,
    state_home: Path,
    client: Path,
    expect_roles: set[str] | None = None,
):
    """Launch VisiDeck and measure exact open time from Popen to expected elements rendered."""
    want_roles = expect_roles or {host.HEADLINE_ROLE, "shape.picture"}
    env = dict(os.environ)
    env["XDG_STATE_HOME"] = str(state_home)
    env.setdefault("SDL_VIDEODRIVER", "dummy")
    env.setdefault("SDL_RENDER_DRIVER", "software")
    env.setdefault("DAGDA_CARET_BLINK", "0")
    sock.parent.mkdir(parents=True, exist_ok=True)
    if sock.exists():
        sock.unlink()

    t_launch = time.perf_counter()
    proc = subprocess.Popen(
        [str(binary), "--open", str(doc), "--socket", str(sock), "--control-stdin"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
        bufsize=1,
        env=env,
    )
    sampler = MemorySampler(proc.pid)
    sampler.start()

    # Wait for socket to appear (visideck prints "Listening <sock>" on stdout once ready)
    # and respond with slide 0's headline + picture element.
    assert proc.stdout is not None
    listening = proc.stdout.readline().strip()
    listening_ms = (time.perf_counter() - t_launch) * 1000.0
    if not listening.startswith("Listening "):
        raise RuntimeError(f"visideck failed to start ({proc.poll()}): {listening!r}")

    agent = TimedAgent(client, sock)
    deadline = t_launch + 120.0
    while not sock.exists():
        if proc.poll() is not None:
            raise RuntimeError(f"visideck exited early ({proc.returncode})")
        if time.perf_counter() > deadline:
            raise RuntimeError("timed out waiting for visideck socket")
        time.sleep(0.005)

    elements = None
    while time.perf_counter() < deadline:
        code, reply = agent.call("inspect")
        if code == 0 and reply.get("ok"):
            els = reply.get("elements", [])
            roles = {e["role"] for e in els}
            if want_roles.issubset(roles):
                elements = els
                break
        if proc.poll() is not None:
            raise RuntimeError(f"visideck exited during open ({proc.returncode})")
        time.sleep(0.005)
    if elements is None:
        raise RuntimeError(f"timed out waiting for roles {sorted(want_roles)}")
    cold_open_ms = (time.perf_counter() - t_launch) * 1000.0

    # Wrap proc in a lightweight controller matching host.Window's control protocol.
    class Driver:
        def __init__(self) -> None:
            self.proc = proc
            self.t_launch = t_launch
            self.listening_ms = listening_ms
            self.sampler = sampler

        def control(self, cmd: str) -> tuple[str, float]:
            t0 = time.perf_counter()
            assert self.proc.stdin is not None and self.proc.stdout is not None
            self.proc.stdin.write(cmd + "\n")
            self.proc.stdin.flush()
            reply = self.proc.stdout.readline().strip()
            dt_ms = (time.perf_counter() - t0) * 1000.0
            if not reply.startswith("CONTROL_OK"):
                raise AssertionError(f"control {cmd!r} failed: {reply!r}")
            return reply, dt_ms

        def click(self, x: float, y: float) -> float:
            return self.control(f"click {x:.1f} {y:.1f}")[1]

        def key(self, name: str) -> float:
            return self.control(f"key {name}")[1]

        def text(self, s: str) -> float:
            return self.control(f"text {s}")[1]

        def pointer(self, phase: str, x: float, y: float) -> float:
            return self.control(f"{phase} {x:.2f} {y:.2f}")[1]

        def settle(self) -> float:
            return self.control("window-info")[1]

        def quit(self) -> int:
            try:
                self.control("quit")
            except Exception:
                pass
            return self.proc.wait(timeout=15)

        def kill(self) -> int:
            os.kill(self.proc.pid, signal.SIGKILL)
            return self.proc.wait(timeout=10)

    return Driver(), agent, cold_open_ms


def latest_recovery_mtime(recovery_dir: Path, pid: int, doc: Path) -> tuple[Path | None, float]:
    best_path = None
    best_mtime = 0.0
    if not recovery_dir.exists():
        return None, 0.0
    for p in recovery_dir.glob("*.vdeck"):
        side = Path(f"{p}.json")
        if not side.exists():
            continue
        try:
            meta = json.loads(side.read_text())
        except Exception:
            continue
        if meta.get("pid") == pid and meta.get("original_path") == str(doc):
            mt = p.stat().st_mtime
            if mt >= best_mtime:
                best_mtime = mt
                best_path = p
    return best_path, best_mtime


def wait_for_recovery_write(recovery_dir: Path, pid: int, doc: Path, after_mtime: float, timeout_s: float = 20.0) -> tuple[Path, float]:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        p, mt = latest_recovery_mtime(recovery_dir, pid, doc)
        if p is not None and mt > after_mtime:
            return p, mt
        time.sleep(0.02)
    raise AssertionError(f"timed out waiting for recovery write after mtime={after_mtime}")


def summarize_ms(samples: list[float]) -> dict:
    ordered = sorted(samples)
    p95_idx = min(len(ordered) - 1, max(0, int(round(0.95 * (len(ordered) - 1)))))
    return {
        "n": len(samples),
        "min_ms": round(ordered[0], 2),
        "median_ms": round(statistics.median(ordered), 2),
        "p95_ms": round(ordered[p95_idx], 2),
        "max_ms": round(ordered[-1], 2),
        "samples_ms": [round(x, 2) for x in samples],
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Measure VisiDeck on a 100-slide picture deck (#13).")
    ap.add_argument("--binary", type=Path, required=True, help="Path to normal visideck binary")
    ap.add_argument("--client", type=Path, required=True, help="Path to dagda-client binary")
    ap.add_argument("--deck", type=Path, required=True, help="Path to generated 100-slide .vdeck")
    ap.add_argument("--manifest", type=Path, required=True, help="Path to generator JSON manifest")
    ap.add_argument("--report", type=Path, default=Path("build/beta/picture-bench-report.json"))
    args = ap.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    git_sha = subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()
    dagda_sha = subprocess.check_output(["git", "-C", str(ROOT / ".deps" / "dagda"), "rev-parse", "HEAD"], text=True).strip()
    odin_ver = subprocess.check_output([os.environ.get("ODIN", "odin"), "version"], text=True).strip()

    with tempfile.TemporaryDirectory(prefix="visideck-pic-bench-") as td:
        tmp = Path(td)
        work_deck = tmp / "picture-deck-100.vdeck"
        shutil.copyfile(args.deck, work_deck)
        state_home = tmp / "state"
        recovery_dir = state_home / "visideck" / "recovery"
        capture_dir = tmp / "captures"
        capture_dir.mkdir()

        # 1. Cold open + time to first editable slide
        print("[bench] 1/7 cold open...", flush=True)
        win, agent, cold_open_ms = start_window_timed(
            args.binary, tmp / "run1.sock", capture_dir, work_deck, state_home, args.client
        )
        rss_after_open_kb, hwm_after_open_kb = read_proc_memory_kb(win.proc.pid)
        print(f"[bench] cold open done: {cold_open_ms:.1f} ms (listening={win.listening_ms:.1f} ms, RSS={rss_after_open_kb/1024:.1f} MiB)", flush=True)

        headline = agent.one(host.HEADLINE_ROLE)
        win.click(*host.middle(headline))
        win.key("end")
        win.text("!")
        first_edit_text = agent.one(host.HEADLINE_ROLE)["text"]
        assert first_edit_text.endswith("!"), first_edit_text
        first_editable_ms = (time.perf_counter() - win.t_launch) * 1000.0
        print(f"[bench] first editable slide: {first_editable_ms:.1f} ms", flush=True)
        # Undo probe char so slide 0 title is clean, and clear any initial recovery via Ctrl+S
        win.key("backspace")
        win.settle()

        # 2. Baseline typing latency (autosave NOT running; all edits within < 1.0s)
        print("[bench] 2/7 baseline typing...", flush=True)
        body = agent.one(host.BODY_ROLE)
        win.click(body["bounds"]["x"] + 12, body["bounds"]["y"] + 12)
        win.key("end")
        win.text(" ")
        baseline_type_samples = []
        for ch in "abcdefghij":
            baseline_type_samples.append(win.text(ch))
        baseline_type_stats = summarize_ms(baseline_type_samples)
        print(f"[bench] baseline typing done: median={baseline_type_stats['median_ms']} ms max={baseline_type_stats['max_ms']} ms", flush=True)

        # Probe the event loop throughout a whole debounce and publication. A
        # read-only request leaves the debounce deadline alone, unlike typing.
        _, old_mtime = latest_recovery_mtime(recovery_dir, win.proc.pid, work_deck)
        win.text(" ")
        probes = []
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            probes.append(win.settle())
            _, mtime = latest_recovery_mtime(recovery_dir, win.proc.pid, work_deck)
            if mtime > old_mtime:
                break
            time.sleep(0.005)
        else:
            raise AssertionError("autosave never published during UI latency check")
        max_pause = max(probes)
        print(f"[bench] maximum UI round trip through autosave: {max_pause:.1f} ms", flush=True)

        # 3. Typing near the next autosave deadline.
        print("[bench] 3/7 typing during autosave...", flush=True)
        _, prev_rec_mt = latest_recovery_mtime(recovery_dir, win.proc.pid, work_deck)
        win.text(" ")
        time.sleep(2.04)
        autosave_type_samples = []
        for ch in "KLMNO":
            autosave_type_samples.append(win.text(ch))
        rec_path, prev_rec_mt = wait_for_recovery_write(recovery_dir, win.proc.pid, work_deck, prev_rec_mt)
        autosave_type_stats = summarize_ms(autosave_type_samples)
        rss_after_autosave_kb, hwm_after_autosave_kb = read_proc_memory_kb(win.proc.pid)
        print(f"[bench] autosave typing done: median={autosave_type_stats['median_ms']} ms max={autosave_type_stats['max_ms']} ms (samples={autosave_type_stats['samples_ms']})", flush=True)

        # 4. Baseline drag latency (drag slide 0's rectangle right by 40px while autosave is NOT due)
        print("[bench] 4/7 baseline drag...", flush=True)
        rect_el = agent.one("shape.rectangle")
        rb = rect_el["bounds"]
        cx, cy = rb["x"] + rb["width"] / 2.0, rb["y"] + rb["height"] / 2.0
        # Trigger an edit on rect or just ensure timer is reset >1.5s away by typing 1 char
        win.text(" ")
        t_drag0 = time.perf_counter()
        baseline_drag_steps = [win.pointer("down", cx, cy)]
        for step in range(1, 6):
            baseline_drag_steps.append(win.pointer("move", cx + step * 8.0, cy))
        baseline_drag_steps.append(win.pointer("up", cx + 40.0, cy))
        baseline_drag_total_ms = (time.perf_counter() - t_drag0) * 1000.0
        rect_after_base = agent.one("shape.rectangle")["bounds"]
        assert rect_after_base["x"] > rb["x"] + 5.0, (rb, rect_after_base)
        print(f"[bench] baseline drag done: total={baseline_drag_total_ms:.1f} ms max_step={max(baseline_drag_steps):.1f} ms", flush=True)

        # 5. Drag latency while autosave runs:
        print("[bench] 5/7 drag during autosave...", flush=True)
        rb2 = rect_after_base
        cx2, cy2 = rb2["x"] + rb2["width"] / 2.0, rb2["y"] + rb2["height"] / 2.0
        time.sleep(2.04)
        t_drag1 = time.perf_counter()
        autosave_drag_steps = [win.pointer("down", cx2, cy2)]
        for step in range(1, 6):
            autosave_drag_steps.append(win.pointer("move", cx2 - step * 8.0, cy2))
        autosave_drag_steps.append(win.pointer("up", cx2 - 40.0, cy2))
        autosave_drag_total_ms = (time.perf_counter() - t_drag1) * 1000.0
        _, prev_rec_mt = wait_for_recovery_write(recovery_dir, win.proc.pid, work_deck, prev_rec_mt)
        print(f"[bench] autosave drag done: total={autosave_drag_total_ms:.1f} ms max_step={max(autosave_drag_steps):.1f} ms", flush=True)

        # 6. Save time (Ctrl+S)
        print("[bench] 6/7 save (Ctrl+S)...", flush=True)
        mtime_before_save = work_deck.stat().st_mtime_ns
        t_save0 = time.perf_counter()
        save_key_ms = win.key("ctrl+s")
        save_deadline = time.monotonic() + 60.0
        while True:
            st = agent.one(host.SAVE_STATUS_ROLE)["text"]
            if st == "Saved" and work_deck.stat().st_mtime_ns != mtime_before_save:
                break
            if time.monotonic() > save_deadline:
                raise AssertionError(f"timed out waiting for Saved status (got {st!r})")
            time.sleep(0.005)
        save_total_ms = (time.perf_counter() - t_save0) * 1000.0
        rss_after_save_kb, hwm_after_save_kb = read_proc_memory_kb(win.proc.pid)
        print(f"[bench] save done: {save_total_ms:.1f} ms (blocking key={save_key_ms:.1f} ms)", flush=True)

        # 7. Crash recovery check:
        print("[bench] 7/7 crash recovery (SIGKILL -> restore -> save)...", flush=True)
        #    Make distinct edits to Slide 0's headline AND body, wait for confirmed
        #    recovery write, SIGKILL immediately, relaunch, restore, save, and verify
        #    latest edits + all 48 distinct pictures & all 219 picture refs survive.
        RECOVERED_TITLE_SUFFIX = " [RECOVERED-13]"
        RECOVERED_BODY_MARKER = "RECOVERED-MARKER-CAFE"
        headline = agent.one(host.HEADLINE_ROLE)
        win.click(*host.middle(headline))
        win.key("end")
        win.text(RECOVERED_TITLE_SUFFIX)
        expected_title = agent.one(host.HEADLINE_ROLE)["text"]
        assert expected_title.endswith(RECOVERED_TITLE_SUFFIX), expected_title

        body = agent.one(host.BODY_ROLE)
        win.click(body["bounds"]["x"] + 12, body["bounds"]["y"] + 12)
        win.key("end")
        win.text(" " + RECOVERED_BODY_MARKER)
        expected_body = agent.one(host.BODY_ROLE)["text"]
        assert RECOVERED_BODY_MARKER in expected_body, expected_body

        # Wait (without sending SDL events) for a confirmed recovery write containing our marker.
        t_rec_wait0 = time.perf_counter()
        confirmed_rec = None
        last_rec_err = "no recovery file appeared"
        deadline = time.monotonic() + 30.0
        while time.monotonic() < deadline:
            p, mt = latest_recovery_mtime(recovery_dir, win.proc.pid, work_deck)
            if p is not None and mt > prev_rec_mt:
                try:
                    parsed_rec = parse_vdeck_full(p)
                    if (
                        parsed_rec["slides"][0]["title"] == expected_title
                        and RECOVERED_BODY_MARKER in parsed_rec["slides"][0]["body"]
                    ):
                        confirmed_rec = p
                        break
                    last_rec_err = (
                        f"mismatch in {p.name}: title={parsed_rec['slides'][0]['title']!r} (want {expected_title!r}), "
                        f"body={parsed_rec['slides'][0]['body']!r}"
                    )
                except Exception as exc:
                    last_rec_err = f"parse error on {p.name}: {type(exc).__name__}"
            time.sleep(0.05)
        assert confirmed_rec is not None, f"recovery copy with latest edits did not appear ({last_rec_err})"
        recovery_write_elapsed_ms = (time.perf_counter() - t_rec_wait0) * 1000.0

        peak_rss_run1_kb, peak_hwm_run1_kb = win.sampler.stop()
        kill_rc = win.kill()
        assert kill_rc == -signal.SIGKILL, kill_rc

        # Relaunch on the same file with the same XDG_STATE_HOME, restore, and save.
        win2, agent2, reopen_ms = start_window_timed(
            args.binary, tmp / "run2.sock", capture_dir, work_deck, state_home, args.client,
            expect_roles={"recovery.restore"},
        )
        t_restore0 = time.perf_counter()
        restore_btn = agent2.one("recovery.restore")
        code, reply = agent2.call("invoke", str(restore_btn["id"]), "activate")
        assert (code, reply["ok"]) == (0, True), reply
        win2.settle()
        restore_ms = (time.perf_counter() - t_restore0) * 1000.0

        got_title = agent2.one(host.HEADLINE_ROLE)["text"]
        got_body = agent2.one(host.BODY_ROLE)["text"]
        got_status = agent2.one(host.SAVE_STATUS_ROLE)["text"]
        assert got_title == expected_title, (got_title, expected_title)
        assert got_body == expected_body, (got_body, expected_body)
        assert got_status == "Recovered, not saved yet", got_status

        mtime_before_resave = work_deck.stat().st_mtime_ns
        t_resave0 = time.perf_counter()
        win2.key("ctrl+s")
        resave_deadline = time.monotonic() + 30.0
        while True:
            st2 = agent2.one(host.SAVE_STATUS_ROLE)["text"]
            if st2 == "Saved" and work_deck.stat().st_mtime_ns != mtime_before_resave:
                break
            if time.monotonic() > resave_deadline:
                raise AssertionError(f"timed out waiting for resave Saved status (got {st2!r})")
            time.sleep(0.005)
        resave_ms = (time.perf_counter() - t_resave0) * 1000.0
        peak_rss_run2_kb, peak_hwm_run2_kb = win2.sampler.stop()
        assert win2.quit() == 0

        # Verify every slide, latest edit, and every picture survived in the saved .vdeck!
        saved_parsed = parse_vdeck_full(work_deck)
        assert len(saved_parsed["slides"]) == manifest["slide_count"]
        assert saved_parsed["slides"][0]["title"] == expected_title
        assert saved_parsed["slides"][0]["body"] == expected_body
        assert saved_parsed["assets"] == manifest["assets"], (
            f"picture assets mismatch: got {len(saved_parsed['assets'])}, want {len(manifest['assets'])}"
        )
        got_refs = [s["picture_hashes"] for s in saved_parsed["slides"]]
        assert got_refs == manifest["slide_picture_hashes"], "slide picture references mismatch after recovery"

        report = {
            "machine": read_cpu_and_ram(),
            "build": {
                "engine_commit": git_sha,
                "dagda_commit": dagda_sha,
                "odin_version": odin_ver,
                "binary_bytes": args.binary.stat().st_size,
            },
            "display_backend": {
                "SDL_VIDEODRIVER": os.environ.get("SDL_VIDEODRIVER", "dummy"),
                "SDL_RENDER_DRIVER": os.environ.get("SDL_RENDER_DRIVER", "software"),
            },
            "deck": {
                "seed": manifest["seed"],
                "slides": manifest["slide_count"],
                "bytes": manifest["deck_bytes"],
                "mib": round(manifest["deck_bytes"] / (1024 * 1024), 2),
                "sha256": manifest["deck_sha256"],
                "distinct_pictures": manifest["distinct_pictures"],
                "total_picture_refs": manifest["total_picture_refs"],
                "categories": manifest["categories"],
            },
            "measurements": {
                "cold_open_listening_ms": round(win.listening_ms, 2),
                "cold_open_ms": round(cold_open_ms, 2),
                "first_editable_slide_ms": round(first_editable_ms, 2),
                "autosave_ui_max_ms": round(max_pause, 2),
                "typing_baseline": baseline_type_stats,
                "typing_during_autosave": autosave_type_stats,
                "drag_baseline": {
                    "total_ms": round(baseline_drag_total_ms, 2),
                    "steps": summarize_ms(baseline_drag_steps),
                },
                "drag_during_autosave": {
                    "total_ms": round(autosave_drag_total_ms, 2),
                    "steps": summarize_ms(autosave_drag_steps),
                },
                "save_time_ms": round(save_total_ms, 2),
                "save_key_blocking_ms": round(save_key_ms, 2),
                "memory_mib": {
                    "after_open_rss": round(rss_after_open_kb / 1024.0, 1),
                    "after_autosave_rss": round(rss_after_autosave_kb / 1024.0, 1),
                    "after_save_rss": round(rss_after_save_kb / 1024.0, 1),
                    "peak_vm_hwm_run1": round(peak_hwm_run1_kb / 1024.0, 1),
                    "peak_vm_hwm_run2": round(peak_hwm_run2_kb / 1024.0, 1),
                    "peak_vm_hwm_overall": round(max(peak_hwm_run1_kb, peak_hwm_run2_kb) / 1024.0, 1),
                },
                "recovery": {
                    "confirmed_write_elapsed_ms": round(recovery_write_elapsed_ms, 2),
                    "reopen_with_prompt_ms": round(reopen_ms, 2),
                    "restore_ms": round(restore_ms, 2),
                    "resave_ms": round(resave_ms, 2),
                    "latest_edits_survived": True,
                    "distinct_pictures_verified": len(saved_parsed["assets"]),
                    "total_picture_refs_verified": sum(len(x) for x in got_refs),
                },
            },
        }

        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

        m = report["measurements"]
        print("=== VisiDeck #13 Picture-Heavy Deck Benchmark ===")
        print(f"Machine:  {report['machine']['cpu']} ({report['machine']['cpu_count']} CPUs, {report['machine']['ram_mib']} MiB RAM), {report['machine']['platform']}")
        print(f"Build:    engine {git_sha[:7]}, dagda {dagda_sha[:7]}, {odin_ver}")
        print(f"Backend:  SDL_VIDEODRIVER={report['display_backend']['SDL_VIDEODRIVER']} SDL_RENDER_DRIVER={report['display_backend']['SDL_RENDER_DRIVER']}")
        print(f"Deck:     {report['deck']['slides']} slides, {report['deck']['bytes']:,} bytes ({report['deck']['mib']} MiB), {report['deck']['distinct_pictures']} distinct pictures ({report['deck']['total_picture_refs']} refs), sha256={manifest['deck_sha256'][:16]}...")
        print(f"Cold open:               {m['cold_open_ms']:.1f} ms (listening={m['cold_open_listening_ms']:.1f} ms)")
        print(f"First editable slide:    {m['first_editable_slide_ms']:.1f} ms")
        print(f"Typing (baseline):       median={m['typing_baseline']['median_ms']:.1f} ms, p95={m['typing_baseline']['p95_ms']:.1f} ms, max={m['typing_baseline']['max_ms']:.1f} ms")
        print(f"Typing (during autosave):median={m['typing_during_autosave']['median_ms']:.1f} ms, p95={m['typing_during_autosave']['p95_ms']:.1f} ms, max={m['typing_during_autosave']['max_ms']:.1f} ms")
        print(f"Drag (baseline):         total={m['drag_baseline']['total_ms']:.1f} ms, max_step={m['drag_baseline']['steps']['max_ms']:.1f} ms")
        print(f"Drag (during autosave):  total={m['drag_during_autosave']['total_ms']:.1f} ms, max_step={m['drag_during_autosave']['steps']['max_ms']:.1f} ms")
        print(f"Save (Ctrl+S):           {m['save_time_ms']:.1f} ms (blocking key={m['save_key_blocking_ms']:.1f} ms)")
        print(f"Peak memory (VmHWM):     {m['memory_mib']['peak_vm_hwm_overall']:.1f} MiB (open RSS={m['memory_mib']['after_open_rss']:.1f} MiB, autosave RSS={m['memory_mib']['after_autosave_rss']:.1f} MiB, save RSS={m['memory_mib']['after_save_rss']:.1f} MiB)")
        print(f"Recovery (SIGKILL->save):write={m['recovery']['confirmed_write_elapsed_ms']:.1f} ms, restore={m['recovery']['restore_ms']:.1f} ms, resave={m['recovery']['resave_ms']:.1f} ms; {m['recovery']['distinct_pictures_verified']}/{manifest['distinct_pictures']} pictures & {m['recovery']['total_picture_refs_verified']}/{manifest['total_picture_refs']} refs intact")
        print(f"Report written to {args.report}")
        assert max_pause < 150, f"autosave blocked the UI for {max_pause:.1f} ms (limit 150 ms)"
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
