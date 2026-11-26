#!/usr/bin/env python3
"""Process acceptance for the VisiDeck window.

Starts the real window, drives it with SDL events pushed through the
host's --control-stdin channel, and checks every result three ways: the
pixels of the outline row, the pixels of the canvas headline, and what a
separate dagda-client process sees over the window's socket.

    acceptance.py <visideck-acceptance> <visideck> <dagda-client> <measure> [capture-dir]

SDL_VIDEODRIVER and SDL_RENDER_DRIVER are passed through unchanged.
"""

import json
import math
import os
import select
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from pathlib import Path

TITLE_ROLE = "slide.title"
HEADLINE_ROLE = "canvas.headline"
STATUS_ROLE = "deck.status"
EDIT = "replace_text"

SLIDE_A = "Quarterly results"
SLIDE_B = "Next steps"
# "Cafe" followed by U+0301, a combining acute accent: one grapheme, two code points.
E_ACUTE = "é"
CAFE = "Caf" + E_ACUTE + " menu"

# Colours the host paints an editable field with.
CARET = (255, 206, 84)
PREEDIT_BG = (62, 78, 118)
SELECTION_BG = (58, 108, 190)
FOCUS_BORDER = (108, 178, 255)


class Window:
    def __init__(self, binary: Path, sock: Path, capture_dir: Path, document: Path | None = None, add_file: Path | None = None, umask: int | None = None, save_as_file: Path | None = None) -> None:
        self.sock = sock
        self.capture_dir = capture_dir
        self.shots = 0
        opened = ["--open", str(document)] if document else []
        if add_file:
            opened += ["--test-add-slide", str(add_file)]
        if save_as_file:
            opened += ["--test-save-as", str(save_as_file)]
        self.add_file = add_file
        self.proc = subprocess.Popen(
            [str(binary), *opened, "--socket", str(sock), "--control-stdin"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            bufsize=0,
            # The window's own umask, when a test wants one.
            preexec_fn=(lambda: os.umask(umask)) if umask is not None else None,
        )
        self.buf = bytearray()
        ready = self.read_line("startup")
        assert ready == f"Listening {sock}", f"unexpected startup line: {ready!r}"

    def read_line(self, stage: str, timeout: float = 10.0) -> str:
        deadline = time.monotonic() + timeout
        fd = self.proc.stdout.fileno()
        while True:
            nl = self.buf.find(b"\n")
            if nl >= 0:
                line = bytes(self.buf[:nl])
                del self.buf[: nl + 1]
                return line.decode("utf-8").rstrip("\r")
            remaining = deadline - time.monotonic()
            assert remaining > 0, f"timed out waiting for the window during {stage}"
            if select.select([fd], [], [], remaining)[0]:
                chunk = os.read(fd, 4096)
                assert chunk, f"the window exited during {stage}"
                self.buf.extend(chunk)

    def control(self, command: str) -> str:
        self.proc.stdin.write((command + "\n").encode("utf-8"))
        self.proc.stdin.flush()
        reply = self.read_line(f"control {command!r}")
        assert reply.startswith("CONTROL_OK"), f"control {command!r} failed: {reply!r}"
        return reply

    def click(self, x: float, y: float) -> None:
        self.control(f"click {x:.2f} {y:.2f}")

    def key(self, name: str, times: int = 1) -> None:
        for _ in range(times):
            self.control(f"key {name}")

    def text(self, text: str) -> None:
        self.control(f"text {text}")

    def preedit(self, text: str) -> None:
        self.control(f"preedit {text}")

    def screenshot(self, name: str) -> "Image":
        self.shots += 1
        path = self.capture_dir / f"{self.shots:02d}-{name}.png"
        self.control(f"screenshot {path}")
        return Image(path)

    def add_slide(self, title: str) -> None:
        """Asks the window to add a slide, without sending it any input: the
        title is put where --test-add-slide looks, and the window takes it."""
        pending = self.add_file.with_suffix(".writing")
        pending.write_text(title, encoding="utf-8")
        pending.rename(self.add_file)
        deadline = time.monotonic() + 5
        while self.add_file.exists():
            assert time.monotonic() < deadline, "the window did not take the request to add a slide"
            time.sleep(0.005)

    def quit(self) -> int:
        self.control("quit")
        code = self.proc.wait(timeout=5)
        self.close()
        return code

    def close(self) -> None:
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=3)
        for stream in (self.proc.stdin, self.proc.stdout):
            try:
                stream.close()
            except OSError:
                pass


class Agent:
    """Each call is a new dagda-client process talking to the window's socket."""

    def __init__(self, binary: Path, sock: Path) -> None:
        self.binary = binary
        self.sock = sock
        self.last_args: tuple[str, ...] = ()

    def call(self, *args: str) -> tuple[int, dict]:
        self.last_args = args
        done = subprocess.run([str(self.binary), str(self.sock), *args], capture_output=True, text=True, timeout=10)
        line = done.stdout.strip()
        assert line, f"dagda-client {args} printed nothing: {done.stderr!r}"
        return done.returncode, json.loads(line)

    def elements(self, role: str) -> list[dict]:
        code, reply = self.call("inspect", role)
        assert code == 0 and reply["ok"] is True, (role, code, reply)
        return reply["elements"]

    def any(self, role: str) -> list[dict]:
        """The elements with a role, which the frame may have none of."""
        code, reply = self.call("inspect", role)
        if code == 1 and reply == {"ok": False, "error": "Unknown_Role"}:
            return []
        assert code == 0 and reply["ok"] is True, (role, code, reply)
        return reply["elements"]

    def one(self, role: str) -> dict:
        found = self.elements(role)
        assert len(found) == 1, (role, found)
        return found[0]

    def title(self, title_id: int) -> dict:
        matches = [el for el in self.elements(TITLE_ROLE) if el["id"] == title_id]
        assert len(matches) == 1, f"title {title_id} must be discoverable exactly once: {matches}"
        return matches[0]

    def revision(self, title_id: int) -> int:
        code, reply = self.call("edits", str(title_id))
        assert code == 0 and reply["id"] == title_id, (code, reply)
        assert reply["edits"] == [{"name": EDIT, "argument": "text"}], reply
        return reply["revision"]

    def rename(self, op: str, title_id: int, base_revision: int, text: str) -> tuple[int, dict]:
        return self.call(op, str(title_id), EDIT, str(base_revision), "text", text)

    def status(self) -> tuple[int, int]:
        """The deck's own revision and how many changes can still be undone."""
        text = self.one(STATUS_ROLE)["text"]
        words = text.replace(",", "").split()
        assert words[0] == "revision" and words[2:4] == ["undo", "depth"], text
        return int(words[1]), int(words[4])


MENU_TITLE_ROLE = "menu.title"
MENU_ITEM_ROLE = "menu.item"
UNDO_ROLE = "deck.undo"
TOGGLE_TOOLBAR_ROLE = "view.toggle_toolbar"
# The menu each command is in.
COMMAND_MENUS = {
    "deck.save": "File",
    "deck.save_as": "File",
    "deck.undo": "Edit",
    "view.toggle_toolbar": "View",
    "deck.add_slide": "Slide",
    "deck.duplicate_slide": "Slide",
    "deck.move_up": "Slide",
    "deck.move_down": "Slide",
}
TOOLBAR_ROLES = ("deck.save", "deck.undo", "deck.add_slide")


def on_screen(el: dict) -> bool:
    """An element with no visible area is one the window keeps beside
    the canvas: a command that no toolbar or open menu is showing."""
    return el["visible_canvas_bounds"] is not None


def middle(el: dict) -> tuple[float, float]:
    box = el["bounds"]
    return box["x"] + box["width"] / 2, box["y"] + box["height"] / 2


def menu_title(agent: "Agent", text: str) -> dict:
    found = [el for el in agent.elements(MENU_TITLE_ROLE) if el["text"] == text]
    assert len(found) == 1 and found[0]["kind"] == "button" and on_screen(found[0]), (text, found)
    return found[0]


def open_menu(window: "Window", agent: "Agent", text: str) -> dict:
    """One click on a menu's title. Returns the title."""
    title = menu_title(agent, text)
    window.click(*middle(title))
    return title


def click_command(window: "Window", agent: "Agent", el: dict) -> None:
    """Click a command the way a person reaches it: where it is on the
    toolbar, or else in its menu, opened from its title with a click.
    An item that is not available does nothing and leaves its menu
    open, so the title is clicked again to close it."""
    if el["role"] in COMMAND_MENUS:
        # A caller may hold the element from before the selection moved.
        el = agent.one(el["role"])
    if on_screen(el):
        window.click(*middle(el))
        return
    title = open_menu(window, agent, COMMAND_MENUS[el["role"]])
    item = agent.one(el["role"])
    assert item["id"] == el["id"] and on_screen(item), f"opening {title['text']} did not show {el['role']}: {item}"
    assert item["bounds"]["x"] == title["bounds"]["x"] and item["bounds"]["y"] >= title["bounds"]["y"] + title["bounds"]["height"], (title, item)
    assert (item["kind"], item["actions"]) == (el["kind"], el["actions"]), "a command is available in its menu and not outside it, or the reverse"
    window.click(*middle(item))
    if on_screen(agent.one(el["role"])):
        assert item["kind"] == "label", "the menu stayed open after a command"
        window.click(*middle(title))
        assert not on_screen(agent.one(el["role"])), "the menu did not close"


class Image:
    def __init__(self, path: Path) -> None:
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n", path
        pos, idat = 8, bytearray()
        while pos < len(data):
            (length,) = struct.unpack(">I", data[pos : pos + 4])
            kind = data[pos + 4 : pos + 8]
            chunk = data[pos + 8 : pos + 8 + length]
            pos += 12 + length
            if kind == b"IHDR":
                self.width, self.height, depth, colour = struct.unpack(">IIBB", chunk[:10])
                assert depth == 8 and colour in (2, 6), (depth, colour)
                self.bpp = 3 if colour == 2 else 4
            elif kind == b"IDAT":
                idat.extend(chunk)
        raw = zlib.decompress(bytes(idat))
        stride = self.width * self.bpp
        self.rows = []
        for y in range(self.height):
            start = y * (stride + 1)
            assert raw[start] == 0, f"{path}: PNG row filter {raw[start]} is not supported"
            self.rows.append(raw[start + 1 : start + 1 + stride])
        self.path = path

    def pixels(self, bounds: dict, inset: int = 0):
        x0 = max(0, math.floor(bounds["x"]) + inset)
        y0 = max(0, math.floor(bounds["y"]) + inset)
        x1 = min(self.width, math.ceil(bounds["x"] + bounds["width"]) - inset)
        y1 = min(self.height, math.ceil(bounds["y"] + bounds["height"]) - inset)
        for y in range(y0, y1):
            row = self.rows[y]
            for x in range(x0, x1):
                i = x * self.bpp
                yield x, y, (row[i], row[i + 1], row[i + 2])

    def count(self, bounds: dict, colour: tuple[int, int, int]) -> int:
        return sum(1 for _, _, p in self.pixels(bounds) if close(p, colour))

    def ink_right_edge(self, bounds: dict) -> float:
        """x of the rightmost near-white glyph pixel inside the field, or -1."""
        edge = -1
        for x, _, p in self.pixels(bounds, inset=4):
            if min(p) >= 160 and x > edge:
                edge = x
        return edge


def close(p, target, tolerance: int = 8) -> bool:
    return all(abs(a - b) <= tolerance for a, b in zip(p, target))


class Metrics:
    """Where the host paints a field's text, from its inspected bounds.

    Insertion points come from the painter's prefix widths, measured by a
    separate helper process. Nothing here asks the hit test.
    """

    def __init__(self, measure: Path) -> None:
        self.measure = measure
        self.cache: dict[tuple[int, str], float] = {}

    @staticmethod
    def scale(el: dict) -> float:
        return el["bounds"]["width"] / el["canvas_bounds"]["width"]

    def px(self, el: dict) -> float:
        return max(24 * min(max(self.scale(el), 0.4), 2.0), 12)

    def text_x(self, el: dict) -> float:
        return el["bounds"]["x"] + max(16 * min(max(self.scale(el), 0.4), 2.0), 10)

    def mid_y(self, el: dict) -> float:
        return el["bounds"]["y"] + el["bounds"]["height"] * 0.5

    def width(self, el: dict, text: str) -> float:
        if not text:
            return 0.0
        px = self.px(el)
        key = (round(px), text)
        if key not in self.cache:
            out = subprocess.run([str(self.measure), f"{px:.4f}", text], capture_output=True, text=True, check=True)
            self.cache[key] = float(out.stdout.strip())
        return self.cache[key]

    def boundary_x(self, el: dict, prefix: str) -> float:
        assert el["text"].startswith(prefix), (el["text"], prefix)
        return self.text_x(el) + self.width(el, prefix)


class Acceptance:
    def __init__(self, window: Window, agent: Agent, metrics: Metrics) -> None:
        self.window = window
        self.agent = agent
        self.metrics = metrics
        titles = agent.elements(TITLE_ROLE)
        assert [el["text"] for el in titles] == [SLIDE_A, SLIDE_B], titles
        self.a, self.b = titles[0]["id"], titles[1]["id"]
        assert self.a != self.b

    def row(self, title_id: int | None = None) -> dict:
        return self.agent.title(self.b if title_id is None else title_id)

    def headline(self) -> dict:
        return self.agent.one(HEADLINE_ROLE)

    def click_boundary(self, el: dict, prefix: str) -> None:
        self.window.click(self.metrics.boundary_x(el, prefix), self.metrics.mid_y(el))

    def expect_painted(self, image: Image, el: dict, text: str) -> None:
        """The field's glyphs end where the painter would end this exact text."""
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"])
        assert abs(got - want) <= 4, f"{el['role']} does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def expect_title(self, name: str, text: str, revision: int) -> Image:
        """Outline row, headline and agent inspection all hold exactly `text`; slide A is as it began."""
        row, headline = self.row(), self.headline()
        assert row["text"].encode() == text.encode(), (row["text"], text)
        assert headline["text"].encode() == text.encode(), (headline["text"], text)
        assert headline["id"] != row["id"], "the two fields must be distinct elements"
        assert self.agent.revision(self.b) == revision, (self.agent.revision(self.b), revision)
        image = self.window.screenshot(name)
        self.expect_painted(image, row, text)
        self.expect_painted(image, headline, text)
        other = self.row(self.a)
        assert other["text"] == SLIDE_A and self.agent.revision(self.a) == 0, other
        self.expect_painted(image, other, SLIDE_A)
        return image

    # 0. One document target per title.
    def discovery(self) -> None:
        headline = self.headline()
        assert headline["text"] == SLIDE_A, "the canvas starts on slide A"
        assert headline["id"] not in (self.a, self.b)
        assert self.agent.revision(self.b) == 0
        code, reply = self.agent.call("edits", str(headline["id"]))
        assert code == 1 and reply == {"ok": False, "error": "Unknown_Object"}, reply
        code, reply = self.agent.rename("preview", headline["id"], 0, "x")
        assert code == 1 and reply == {"ok": False, "error": "Unknown_Object"}, reply
        print(f"[0] discovery: titles {self.a} and {self.b}; headline element {headline['id']} offers no edits")

    # 1. Click a known insertion point in slide B's outline row and type, twice.
    def outline_clicks(self) -> None:
        self.click_boundary(self.row(), "Next")
        self.window.text(" two")
        self.expect_title("outline-first-click", "Next two steps", 1)
        self.click_boundary(self.row(), "Next two")
        self.window.text(" big")
        self.expect_title("outline-second-click", "Next two big steps", 2)
        print("[1] outline: two clicks in slide B's row inserted at the clicked boundaries")

    # 1, continued: the same on the resized, scaled canvas.
    def canvas_clicks(self) -> None:
        before = self.headline()
        self.window.control("resize 940x700")
        after = self.headline()
        scale = self.metrics.scale(after)
        assert abs(scale - 1.0) > 0.05, f"the canvas is not scaled: {after}"
        if os.environ.get("SDL_VIDEODRIVER") in ("dummy", "offscreen"):
            assert abs(scale - 940 / 1180) < 1e-3, scale
            assert after["bounds"]["y"] > before["bounds"]["y"] * scale + 100, "the canvas is not letterboxed"
        self.click_boundary(after, "Next ")
        self.window.text("ten ")
        self.expect_title("canvas-first-click", "Next ten two big steps", 3)
        self.click_boundary(self.headline(), "Next ten")
        self.window.text(",")
        self.expect_title("canvas-second-click", "Next ten, two big steps", 4)
        print(f"[1] canvas: two clicks in the headline at scale {scale:.4f}, origin x {after['bounds']['x']:.2f}")

    # Placing or moving the caret is not an edit.
    def caret_only(self) -> None:
        status, revision = self.agent.status(), self.agent.revision(self.b)
        row, headline = self.row(), self.headline()
        for el, prefix in ((row, "Next"), (headline, "Next ten"), (headline, ""), (row, row["text"]), (row, "Ne")):
            self.click_boundary(el, prefix)
            self.window.key("left")
            self.window.key("shift+right", 2)
            self.window.key("home")
        assert self.agent.status() == status and self.agent.revision(self.b) == revision
        assert self.agent.revision(self.a) == 0
        print("[2] caret: five clicks with caret and selection movement changed no revision and no history")

    # A click can never land inside a combining sequence.
    def graphemes(self) -> None:
        revision = self.agent.revision(self.b)
        code, reply = self.agent.rename("commit", self.b, revision, CAFE)
        assert code == 0 and reply == {"ok": True, "id": self.b, "edit": EDIT, "revision": revision + 1}, reply
        revision += 1
        self.expect_title("agent-rename", CAFE, revision)
        before, after = "Caf|" + E_ACUTE + " menu", "Caf" + E_ACUTE + "| menu"
        for view in (self.row, self.headline):
            el = view()
            start, end = self.metrics.boundary_x(el, "Caf"), self.metrics.boundary_x(el, "Caf" + E_ACUTE)
            assert end - start >= 6, "the accented letter has no width to sweep across"
            seen = []
            x = start
            while x <= end:
                self.window.click(x, self.metrics.mid_y(el))
                self.window.text("|")
                got = view()["text"]
                assert got in (before, after), f"a click at x={x:.1f} split the grapheme: {got!r}"
                seen.append(got)
                self.window.key("ctrl+z")
                assert view()["text"].encode() == CAFE.encode()
                x += 1.0
            revision += 2 * len(seen)
            assert seen[0] == before and seen[-1] == after and seen == sorted(seen, reverse=True), seen
            # Backspace after the accented letter removes the whole grapheme.
            self.click_boundary(el, "Caf" + E_ACUTE)
            self.window.key("backspace")
            assert view()["text"] == "Caf menu", view()["text"]
            self.window.key("ctrl+z")
            revision += 2
            print(f"[3] graphemes: {len(seen)} clicks across the accented letter in {el['role']} never split it")
        self.expect_title("graphemes-restored", CAFE, revision)

    # 2 and 3. Composition against an agent's proposal.
    def composition(self) -> None:
        revision = self.agent.revision(self.b)
        code, _ = self.agent.rename("commit", self.b, revision, SLIDE_B)
        assert code == 0
        r = revision + 1
        original = self.expect_title("before-composition", SLIDE_B, r)
        deck_revision, undo_depth = self.agent.status()
        row, headline = self.row(), self.headline()
        original_bytes = row["text"].encode()

        # Select "steps" in the headline and start composing over it.
        self.click_boundary(headline, "Next ")
        self.window.key("shift+right", 5)
        selected = self.window.screenshot("selection")
        assert selected.count(headline["bounds"], SELECTION_BG) > 50, "the headline shows no selection"
        assert selected.count(row["bounds"], SELECTION_BG) == 0
        self.window.preedit("sute")

        def expect_composing(name: str) -> None:
            image = self.window.screenshot(name)
            assert image.count(headline["bounds"], PREEDIT_BG) > 50, f"no preedit in the headline ({image.path})"
            assert image.count(headline["bounds"], FOCUS_BORDER) > 50, "the headline lost focus"
            assert image.count(headline["bounds"], CARET) > 6, "no caret or preedit underline in the headline"
            for colour in (PREEDIT_BG, FOCUS_BORDER, CARET, SELECTION_BG):
                assert image.count(row["bounds"], colour) == 0, "the outline row shows editing state"
            # The headline paints "Next " + preedit; the row still paints the committed title.
            self.expect_painted(image, headline, "Next sute")
            self.expect_painted(image, row, SLIDE_B)
            assert self.row()["text"].encode() == original_bytes
            assert self.headline()["text"].encode() == original_bytes
            assert self.agent.revision(self.b) == r
            assert self.agent.status() == (deck_revision, undo_depth)

        expect_composing("preedit")
        code, proposal = self.agent.rename("preview", self.b, r, "Agent plan")
        assert code == 0 and proposal == {
            "ok": True,
            "id": self.b,
            "edit": EDIT,
            "revision": r,
            "argument": {"kind": "text", "text": "Agent plan"},
        }, proposal
        expect_composing("preedit-after-agent-preview")
        print(f"[4] preview at revision {r} returned during composition; focus, selection and preedit stayed in the headline")

        # Finish with text that differs from the preedit. Enter is the IME's, not an edit.
        self.window.key("enter")
        self.window.text("stages")
        self.expect_title("composition-committed", "Next stages", r + 1)
        assert self.agent.status() == (deck_revision + 1, undo_depth + 1), "expected exactly one edit and one undo entry"

        code, stale = self.agent.rename("commit", self.b, r, "Agent plan")
        assert code == 1 and stale == {"ok": False, "error": "Stale_Revision", "revision": r + 1}, stale
        assert self.row()["text"] == "Next stages" and self.agent.status() == (deck_revision + 1, undo_depth + 1)

        self.window.key("ctrl+z")
        restored = self.expect_title("composition-undone", SLIDE_B, r + 2)
        assert self.row()["text"].encode() == original_bytes and self.headline()["text"].encode() == original_bytes
        assert self.agent.status() == (deck_revision + 2, undo_depth)
        assert restored.ink_right_edge(headline["bounds"]) == original.ink_right_edge(headline["bounds"])
        print(f"[5] one commit at revision {r + 1}; the agent's commit at {r} was stale; one undo restored the title at {r + 2}")

    def conflicting_rename(self) -> None:
        for view in (self.row, self.headline):
            field = view()
            self.click_boundary(field, "Next")
            r = self.agent.revision(self.b)
            rev, depth = self.agent.status()
            self.window.preedit("sute")
            assert self.agent.rename("commit", self.b, r - 1, "Agent plan") == (
                1, {"ok": False, "error": "Stale_Revision", "revision": r}
            )
            assert self.agent.rename("commit", self.b, r, "Agent plan") == (
                1, {"ok": False, "error": "Busy_Composing"}
            )
            assert self.agent.status() == (rev, depth)
            other_revision = self.agent.revision(self.a)
            other_text = "Other title via " + field["role"]
            code, reply = self.agent.rename("commit", self.a, other_revision, other_text)
            assert code == 0 and reply["ok"], reply
            assert self.row(self.a)["text"] == other_text
            assert self.agent.revision(self.a) == other_revision + 1
            assert self.agent.status() == (rev + 1, depth + 1)
            assert self.agent.revision(self.b) == r
            assert self.row()["text"] == self.headline()["text"] == SLIDE_B
            image = self.window.screenshot("conflict-" + field["role"])
            assert image.count(field["bounds"], PREEDIT_BG) > 20
            self.window.key("enter")
            self.window.text("stages")
            assert self.row()["text"] == self.headline()["text"] == "Nextstages steps"
            assert self.agent.revision(self.b) == r + 1
            assert self.agent.status() == (rev + 2, depth + 2)
            self.window.key("ctrl+z")
            assert self.row()["text"] == self.headline()["text"] == SLIDE_B
            assert self.agent.revision(self.b) == r + 2
            assert self.agent.status() == (rev + 3, depth + 1)
            assert self.row(self.a)["text"] == other_text
            print(f"{field['role']}: stale and conflicting renames refused, other title renamed, final text committed and undone once")

    # What a click does while a composition is open.
    def clicks_during_composition(self) -> None:
        revision, status = self.agent.revision(self.b), self.agent.status()
        row, headline = self.row(), self.headline()
        self.click_boundary(headline, "Next")
        self.window.preedit("ab")
        # A click in the other field for the same title leaves the composition where it is.
        self.click_boundary(row, "Ne")
        image = self.window.screenshot("click-other-field-while-composing")
        assert image.count(headline["bounds"], PREEDIT_BG) > 20 and image.count(row["bounds"], FOCUS_BORDER) == 0
        # A click in the composing field cancels the preedit and places the caret.
        self.click_boundary(headline, "Next ")
        image = self.window.screenshot("click-same-field-while-composing")
        assert image.count(headline["bounds"], PREEDIT_BG) == 0 and image.count(headline["bounds"], FOCUS_BORDER) > 50
        self.expect_painted(image, headline, SLIDE_B)
        assert self.agent.revision(self.b) == revision and self.agent.status() == status
        self.window.text("small ")
        self.expect_title("typed-after-cancelled-composition", "Next small steps", revision + 1)
        print("[6] clicks during composition: another field keeps it; the same field cancels it; neither commits")


def write_document(path: Path, slides: list[tuple[int, int, str]]) -> None:
    """A version 1 VisiDeck document, laid out as deck/codec.odin describes."""
    body = b"VISIDECK" + struct.pack("<II", 1, len(slides))
    for slide_id, title_id, text in slides:
        raw = text.encode("utf-8")
        body += struct.pack("<QQI", slide_id, title_id, len(raw)) + raw
    path.write_bytes(body + struct.pack("<I", zlib.crc32(body)))


U64_MAX = 2**64 - 1
# Two title IDs exactly 2^32 apart, both above 2^53. Adding 2^32 to the
# lower one, to name its headline, gives the other title's outline row.
APART_LOW = 2**53 + 1
APART = [(2**33 + 2, APART_LOW + 2**32, "Upper title"), (2**33 + 1, APART_LOW, "Lower title")]
# The largest ID there is, again 2^32 above its neighbour.
MAXIMUM = [(2**63, U64_MAX, "Last title"), (2**63 + 1, U64_MAX - 2**32, "Near the end")]


class HighIds:
    """A loaded document whose title IDs no fixed offset can keep apart.

    slides[1]'s title is the one edited from the canvas; slides[0]'s is
    the other title, and starts selected.
    """

    def __init__(self, name: str, window: Window, agent: Agent, metrics: Metrics, slides: list[tuple[int, int, str]]) -> None:
        self.name = name
        self.window = window
        self.agent = agent
        self.metrics = metrics
        (_, self.other, self.other_text), (_, self.edited, self.edited_text) = slides

    def row(self, title_id: int) -> dict:
        return self.agent.title(title_id)

    def headline(self) -> dict:
        return self.agent.one(HEADLINE_ROLE)

    def click_boundary(self, el: dict, prefix: str) -> None:
        self.window.click(self.metrics.boundary_x(el, prefix), self.metrics.mid_y(el))

    def painted(self, image: Image, el: dict, text: str) -> None:
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"])
        assert abs(got - want) <= 4, f"{el['role']} does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def revision(self, title_id: int) -> int:
        """The title's revision, asked for by its exact decimal ID."""
        revision = self.agent.revision(title_id)
        assert self.agent.last_args == ("edits", str(title_id)), self.agent.last_args
        return revision

    def rename(self, title_id: int, base_revision: int, text: str) -> tuple[int, dict]:
        result = self.agent.rename("commit", title_id, base_revision, text)
        assert self.agent.last_args == ("commit", str(title_id), EDIT, str(base_revision), "text", text), self.agent.last_args
        return result

    def expect(self, name: str, selected: int, texts: dict[int, str], revisions: dict[int, int]) -> Image:
        """Each title is discoverable once under its exact ID; the outline rows,
        the headline of the selected title and the client all agree."""
        titles = self.agent.elements(TITLE_ROLE)
        assert [el["id"] for el in titles] == [self.other, self.edited], f"titles are not the document's: {titles}"
        headline = self.headline()
        assert headline["id"] not in (self.other, self.edited), f"the headline shares a title's ID: {headline}"
        assert headline["text"].encode() == texts[selected].encode(), (headline["text"], texts[selected])
        image = self.window.screenshot(f"{self.name}-{name}")
        self.painted(image, headline, texts[selected])
        for title in titles:
            assert title["text"].encode() == texts[title["id"]].encode(), (title, texts)
            assert self.revision(title["id"]) == revisions[title["id"]], (title["id"], revisions)
            self.painted(image, title, texts[title["id"]])
        return image

    def run(self) -> None:
        other, edited = self.other, self.edited
        texts = {other: self.other_text, edited: self.edited_text}
        # A loaded deck starts every title at revision 1.
        revisions = {other: 1, edited: 1}
        self.expect("loaded", other, texts, revisions)
        headline = self.headline()
        code, reply = self.agent.call("edits", str(headline["id"]))
        assert code == 1 and reply == {"ok": False, "error": "Unknown_Object"}, reply

        # Select the second slide by its outline row.
        self.click_boundary(self.row(edited), self.edited_text)
        assert self.headline()["text"] == self.edited_text, (
            f"pressing the row of title {edited} did not put its slide on the canvas: {self.headline()}"
        )
        self.expect("row-selected", edited, texts, revisions)

        # Click in its canvas headline and type.
        first_word = self.edited_text.split(" ")[0]
        self.click_boundary(self.headline(), first_word)
        self.window.text(" big")
        texts[edited] = self.edited_text.replace(first_word, first_word + " big", 1)
        revisions[edited] += 1
        image = self.expect("typed-in-headline", edited, texts, revisions)
        assert image.count(self.headline()["bounds"], FOCUS_BORDER) > 50, "the headline does not have the keyboard"
        assert image.count(self.row(edited)["bounds"], FOCUS_BORDER) == 0

        # Compose in that headline.
        headline = self.headline()
        self.click_boundary(headline, first_word)
        self.window.preedit("sute")
        r = self.revision(edited)
        status = self.agent.status()
        # The same title, at its current revision: the person is composing in it.
        assert self.rename(edited, r, "Agent plan") == (1, {"ok": False, "error": "Busy_Composing"}), (
            f"a rename of title {edited} was not held off while it is being composed in"
        )
        assert self.agent.status() == status
        # The other title is free.
        other_text = "Agent's title"
        code, reply = self.rename(other, revisions[other], other_text)
        assert code == 0 and reply["ok"] is True and reply.get("id", other) == other, reply
        texts[other] = other_text
        revisions[other] += 1
        composing = self.window.screenshot(f"{self.name}-composing")
        assert composing.count(headline["bounds"], PREEDIT_BG) > 20, "the composition did not survive the other rename"
        assert self.headline()["text"] == texts[edited] and self.row(edited)["text"] == texts[edited]
        assert self.row(other)["text"] == other_text
        assert self.revision(edited) == r and self.revision(other) == revisions[other]
        assert self.agent.status() == (status[0] + 1, status[1] + 1)

        # Finish the composition: it lands in the title being composed in.
        self.window.key("enter")
        self.window.text("gest")
        texts[edited] = texts[edited].replace(first_word, first_word + "gest", 1)
        revisions[edited] += 1
        self.expect("composition-committed", edited, texts, revisions)

        # Back to the first slide, and type in its headline too.
        self.click_boundary(self.row(other), other_text)
        self.click_boundary(self.headline(), "Agent")
        self.window.text("!")
        texts[other] = "Agent!'s title"
        revisions[other] += 1
        self.expect("first-slide-typed", other, texts, revisions)
        print(
            f"[{self.name}] titles {other} and {edited}: row selected, headline typed in, "
            f"Busy_Composing for {edited}, rename of {other} applied, both views and the client agree"
        )


FOUR_SLIDES = Path(__file__).resolve().parent.parent / "fixtures" / "four-slides-v1.visideck"
# What that document holds, in presentation order: (slide ID, title ID, text).
FOUR = [
    (5, 6, "Troisième — café"),
    (3, 4, "Renamed with a target from before the adds"),
    (1, 2, "Quarterly results"),
    (7, 8, "Fourth slide"),
]


class FourSlides:
    """The window opened on a deck that has grown to four slides.

    Everything is read by a separate dagda-client process. The window is
    driven with clicks, text and Ctrl+Z through its control channel.
    """

    def __init__(self, window: Window, agent: Agent, metrics: Metrics) -> None:
        self.window = window
        self.agent = agent
        self.metrics = metrics
        self.titles = [title for _, title, _ in FOUR]

    def painted(self, image: Image, el: dict, text: str) -> None:
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        if want > el["bounds"]["x"] + el["bounds"]["width"]:
            return  # wider than its field; the host does not clip, so there is no edge to find inside it
        got = image.ink_right_edge(el["bounds"])
        assert abs(got - want) <= 4, f"{el['role']} does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def expect(self, name: str, selected: int, texts: dict[int, str], revisions: dict[int, int], depth: int) -> Image:
        """Four rows in presentation order, each title discoverable once under
        its own ID with one advertised edit; the headline shows the selected
        title under an ID no title uses; client, rows and pixels agree."""
        rows = self.agent.elements(TITLE_ROLE)
        assert [el["id"] for el in rows] == self.titles, f"rows are not the document's four, in order: {rows}"
        tops = [el["bounds"]["y"] for el in rows]
        assert tops == sorted(tops) and len(set(tops)) == 4, f"rows are not laid out top to bottom: {tops}"
        status = self.agent.one(STATUS_ROLE)
        assert all(el["bounds"]["y"] + el["bounds"]["height"] <= status["bounds"]["y"] for el in rows), "the outline runs into the status line"
        headline = self.agent.one(HEADLINE_ROLE)
        assert headline["id"] not in self.titles, f"the headline shares a title's ID: {headline}"
        assert headline["text"].encode() == texts[selected].encode(), (headline["text"], texts[selected])
        code, reply = self.agent.call("edits", str(headline["id"]))
        assert code == 1 and reply == {"ok": False, "error": "Unknown_Object"}, reply
        assert self.agent.status()[1] == depth, self.agent.status()
        image = self.window.screenshot(f"four-slides-{name}")
        self.painted(image, headline, texts[selected])
        for row in rows:
            assert row["text"].encode() == texts[row["id"]].encode(), (row, texts)
            # agent.revision also checks that replace_text is advertised for the title.
            assert self.agent.revision(row["id"]) == revisions[row["id"]], (row["id"], self.agent.revision(row["id"]), revisions)
            self.painted(image, row, texts[row["id"]])
        return image

    def run(self) -> None:
        texts = {title: text for _, title, text in FOUR}
        # A loaded deck starts every title at revision 1.
        revisions = {title: 1 for title in self.titles}
        self.expect("opened", 6, texts, revisions, 0)
        print(f"[four slides] --open shows four rows in presentation order: titles {self.titles}")

        # Select slide 7 by its outline row, the fourth.
        row = self.agent.title(8)
        self.window.click(self.metrics.boundary_x(row, texts[8]), self.metrics.mid_y(row))
        self.expect("slide-7-selected", 8, texts, revisions, 0)

        # Edit title 8 from the canvas headline.
        headline = self.agent.one(HEADLINE_ROLE)
        self.window.click(self.metrics.boundary_x(headline, "Fourth"), self.metrics.mid_y(headline))
        self.window.text("!")
        edited = dict(texts)
        edited[8] = "Fourth! slide"
        image = self.expect("title-8-edited", 8, edited, {**revisions, 8: 2}, 1)
        assert image.count(self.agent.one(HEADLINE_ROLE)["bounds"], FOCUS_BORDER) > 50, f"the headline lost the keyboard ({image.path})"
        print(f"[four slides] slide 7 selected from its row; typing in the canvas headline made title 8 {edited[8]!r} at revision 2, as a separate dagda-client reads it; titles 6, 4 and 2 still at revision 1")

        # Undo once.
        self.window.key("ctrl+z")
        self.expect("undone", 8, texts, {**revisions, 8: 3}, 0)
        got = self.agent.title(8)["text"]
        assert got.encode() == b"Fourth slide", got.encode()
        print("[four slides] one Ctrl+Z put back exactly 'Fourth slide' (title 8 at revision 3, nothing left to undo); titles 6, 4 and 2 kept their text and revision 1")


MOVE_UP_ROLE, MOVE_DOWN_ROLE = "deck.move_up", "deck.move_down"


class MoveSlide(FourSlides):
    """Move Up and Move Down on the four-slide fixture, whose slides 5, 3,
    1, 7 have titles 6, 4, 2, 8.

    The window gets mouse clicks and one text event through
    --control-stdin. One move is a separate dagda-client's invoke.
    Everything is read by that client and in the pixels.
    """

    def controls(self) -> tuple[dict, dict]:
        return self.agent.one(MOVE_UP_ROLE), self.agent.one(MOVE_DOWN_ROLE)

    def click_middle(self, el: dict) -> None:
        click_command(self.window, self.agent, el)

    def available(self, up: bool, down: bool) -> None:
        """A direction that is available is a button offering activate; one that is not is a label offering nothing."""
        for el, on in zip(self.controls(), (up, down)):
            want = ("button", ["activate"]) if on else ("label", [])
            assert (el["kind"], el["actions"]) == want, (el, on)

    def state(self, name: str, order: list[int], deck_revision: int, texts: dict[int, str], revisions: dict[int, int], depth: int) -> Image:
        """The outline is these titles top to bottom; slide 7 is selected, its headline on the canvas; no title's revision moved."""
        deadline = time.monotonic() + 5
        while [el["id"] for el in self.agent.elements(TITLE_ROLE)] != order:
            assert time.monotonic() < deadline, f"the outline is {[el['id'] for el in self.agent.elements(TITLE_ROLE)]}, want {order}"
            time.sleep(0.01)
        self.titles = order
        image = self.expect(name, 8, texts, revisions, depth)
        assert self.agent.status() == (deck_revision, depth), (self.agent.status(), deck_revision, depth)
        assert self.agent.one(HEADLINE_ROLE)["id"] == self.headline_id, "the selected headline is a different element"
        return image

    def run(self) -> None:
        w, agent = self.window, self.agent
        texts = {title: text for _, title, text in FOUR}
        ones = {title: 1 for title in texts}
        deck_revision, depth = agent.status()
        assert depth == 0
        up, down = self.controls()
        assert (up["text"], down["text"]) == ("Move Up", "Move Down")
        # The window opens on the first slide: it cannot go up.
        self.available(up=False, down=True)

        # Select slide 7, the last: it cannot go down.
        row = agent.title(8)
        w.click(self.metrics.boundary_x(row, texts[8]), self.metrics.mid_y(row))
        self.headline_id = agent.one(HEADLINE_ROLE)["id"]
        self.state("move-selected-last", [6, 4, 2, 8], deck_revision, texts, ones, 0)
        self.available(up=True, down=False)
        # A boundary activation: a click and a client's invoke on Move Down change nothing.
        self.click_middle(down)
        time.sleep(0.2)
        code, reply = agent.call("invoke", str(down["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        self.state("move-down-at-the-end", [6, 4, 2, 8], deck_revision, texts, ones, 0)

        # Up twice: slides [5, 7, 3, 1].
        self.click_middle(up)
        self.state("move-up-once", [6, 4, 8, 2], deck_revision + 1, texts, ones, 0)
        self.available(up=True, down=True)
        self.click_middle(up)
        self.state("move-up-twice", [6, 8, 4, 2], deck_revision + 2, texts, ones, 0)
        self.available(up=True, down=True)
        assert [(el["id"], el["bounds"]) for el in self.controls()] == [(up["id"], up["bounds"]), (down["id"], down["bounds"])], "a control changed its ID or place"
        print(f"[move] slide 7 selected and moved up twice: titles top to bottom [6, 8, 4, 2] (slides [5, 7, 3, 1]); its headline is the same element {self.headline_id}; every title keeps its ID and revision 1; undo depth 0; deck revision {deck_revision} -> {deck_revision + 2}, one per move; Move Down at the last position was a label and a click and an invoke on it changed nothing")

        # Down once.
        self.click_middle(down)
        self.state("move-down", [6, 4, 8, 2], deck_revision + 3, texts, ones, 0)

        # An ordinary caret in the selected headline, then a move from a separate client.
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, "Fourth"), self.metrics.mid_y(headline))
        before = w.screenshot("four-slides-move-caret")
        box = headline["bounds"]
        assert before.count(box, FOCUS_BORDER) > 50 and before.count(box, CARET) > 6 and before.count(box, PREEDIT_BG) == 0, f"no plain caret in the headline ({before.path})"
        code, reply = agent.call("invoke", str(up["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        after = self.state("move-by-client", [6, 8, 4, 2], deck_revision + 4, texts, ones, 0)
        assert agent.one(HEADLINE_ROLE) == headline, (agent.one(HEADLINE_ROLE), headline)
        assert list(after.pixels(box)) == list(before.pixels(box)), f"the focused headline changed when the slide moved ({before.path} -> {after.path})"
        w.text("!")
        edited = {**texts, 8: "Fourth! slide"}
        image = self.state("move-then-typed", [6, 8, 4, 2], deck_revision + 5, edited, {**ones, 8: 2}, 1)
        assert image.count(box, FOCUS_BORDER) > 50, f"the headline lost the keyboard ({image.path})"
        print(f"[move] Move Down once, then with a caret after 'Fourth' in the headline a separate dagda-client invoked Move Up: order [6, 8, 4, 2], the headline pixel-identical with its caret; the next character typed landed there on title 8 ({edited[8]!r}, revision 2, one undo entry); titles 6, 4 and 2 still at revision 1")

        # To the top, where Move Up stops being a button.
        self.click_middle(up)
        self.state("move-to-top", [8, 6, 4, 2], deck_revision + 6, edited, {**ones, 8: 2}, 1)
        self.available(up=False, down=True)
        self.click_middle(up)
        time.sleep(0.2)
        code, reply = agent.call("invoke", str(up["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        self.state("move-up-at-the-top", [8, 6, 4, 2], deck_revision + 6, edited, {**ones, 8: 2}, 1)
        print(f"[move] at the first position Move Up is a label: a click and an invoke changed nothing (deck revision still {deck_revision + 6})")


SAVE_ROLE, SAVE_STATUS_ROLE = "deck.save", "deck.save_status"


def read_document_fields(path: Path) -> tuple[int, list[tuple[int, int, str, int, str]]]:
    """The format version, and (slide ID, title ID, title, body ID, body) in
    file order, checksum verified. A version 1 document has no bodies:
    its body IDs are 0 and its body texts empty."""
    raw = path.read_bytes()
    assert raw[:8] == b"VISIDECK" and zlib.crc32(raw[:-4]) == struct.unpack("<I", raw[-4:])[0], "not a valid document"
    version, count = struct.unpack_from("<II", raw, 8)
    assert version in (1, 2), version
    at, slides = 16, []
    for _ in range(count):
        slide, title, size = struct.unpack_from("<QQI", raw, at)
        at += 20
        text = raw[at:at + size].decode("utf-8")
        at += size
        body, body_text = 0, ""
        if version == 2:
            body, size = struct.unpack_from("<QI", raw, at)
            at += 12
            body_text = raw[at:at + size].decode("utf-8")
            at += size
        slides.append((slide, title, text, body, body_text))
    assert at == len(raw) - 4
    return version, slides


def read_document(path: Path) -> list[tuple[int, int, str]]:
    """(slide ID, title ID, title) in file order, from either version."""
    return [(slide, title, text) for slide, title, text, _, _ in read_document_fields(path)[1]]


class SaveDocument(MoveSlide):
    """Save on a temporary copy of the four-slide fixture: move slide 7,
    rename title 8, save, and reopen the same path in a fresh process.
    Then a save that cannot happen, because the document's directory
    does not allow a file to be created in it.

    The window gets mouse clicks, Ctrl+A and text through
    --control-stdin. It is read by a separate dagda-client, in its
    pixels, and in the bytes of the file.
    """

    RENAMED = "Quatrième — café"
    AGAIN = "Not on disk — naïve"

    def save_line(self) -> str:
        return self.agent.one(SAVE_STATUS_ROLE)["text"]

    def shown(self, image: Image, text: str) -> None:
        """The line under the slide paints this text. A label's text is centred."""
        el = self.agent.one(SAVE_STATUS_ROLE)
        assert el["text"] == text, (el["text"], text)
        box = el["bounds"]
        width = self.metrics.width(el, text)
        assert width < box["width"], f"{text!r} is wider than its line"
        want = box["x"] + box["width"] / 2 + width / 2
        got = image.ink_right_edge(box)
        assert abs(got - want) <= 6, f"the save line does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def click_save(self) -> None:
        save = self.agent.one(SAVE_ROLE)
        assert (save["kind"], save["text"], save["actions"]) == ("button", "Save", ["activate"]), save
        self.click_middle(save)

    def edit(self, path: Path) -> None:
        w, agent = self.window, self.agent
        texts = {title: text for _, title, text in FOUR}
        ones = {title: 1 for title in texts}
        original = path.read_bytes()
        assert self.save_line() == ""
        # The document is group-writable and this window's umask would not allow that on a new file.
        assert stat.S_IMODE(path.stat().st_mode) == 0o660
        neighbour = path.parent / "notes beside the deck.txt"
        neighbour.write_text("not the window's")

        # Move slide 7 up once and rename its title in the headline.
        row = agent.title(8)
        w.click(self.metrics.boundary_x(row, texts[8]), self.metrics.mid_y(row))
        self.headline_id = agent.one(HEADLINE_ROLE)["id"]
        self.click_middle(agent.one(MOVE_UP_ROLE))
        self.state("save-moved", [6, 4, 8, 2], 2, texts, ones, 0)
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, "Fourth"), self.metrics.mid_y(headline))
        w.key("ctrl+a")
        w.text(self.RENAMED)
        texts[8] = self.RENAMED
        revisions = {**ones, 8: 2}
        self.state("save-renamed", [6, 4, 8, 2], 3, texts, revisions, 1)
        assert path.read_bytes() == original, "the file changed before Save"

        # Save.
        self.click_save()
        deadline = time.monotonic() + 5
        while self.save_line() != "Saved":
            assert time.monotonic() < deadline, f"the window never said it saved: {self.save_line()!r}"
            time.sleep(0.01)
        image = self.state("save-saved", [6, 4, 8, 2], 3, texts, revisions, 1)
        self.shown(image, "Saved")
        assert read_document(path) == [(5, 6, texts[6]), (3, 4, texts[4]), (7, 8, self.RENAMED), (1, 2, texts[2])], read_document(path)
        assert sorted(p.name for p in path.parent.iterdir()) == sorted([path.name, neighbour.name]), f"something was left beside the document: {list(path.parent.iterdir())}"
        assert neighbour.read_text() == "not the window's"
        assert stat.S_IMODE(path.stat().st_mode) == 0o660, f"the saved document is {stat.S_IMODE(path.stat().st_mode):o}, not 660"
        neighbour.unlink()
        # Still an ordinary session: the rename can be undone, which takes "Saved" down.
        w.key("ctrl+z")
        self.state("save-undone-after", [6, 4, 8, 2], 4, {**texts, 8: "Fourth slide"}, {**ones, 8: 3}, 0)
        assert self.save_line() == ""
        print(f"[save] slide 7 moved up, title 8 renamed to {self.RENAMED!r}, one click on Save: the line under the slide reads 'Saved'; slide 7 still selected under the same headline element, deck revision 3, title revisions and undo depth 1 unchanged; the file beside the document untouched and nothing new left there; under umask 0077 the 0660 document is still 0660. Ctrl+Z afterwards still undid the rename in the window, not in the file")

    def reopened(self, path: Path) -> None:
        agent = self.agent
        texts = {title: text for _, title, text in FOUR}
        texts[8] = self.RENAMED
        rows = agent.elements(TITLE_ROLE)
        assert [(el["id"], el["text"].encode()) for el in rows] == [(6, texts[6].encode()), (4, texts[4].encode()), (8, self.RENAMED.encode()), (2, texts[2].encode())], rows
        assert read_document(path) == [(5, 6, texts[6]), (3, 4, texts[4]), (7, 8, self.RENAMED), (1, 2, texts[2])]
        assert agent.status() == (1, 0) and all(agent.revision(t) == 1 for t in texts), "a reopened document starts fresh"
        image = self.window.screenshot("save-reopened")
        for el in rows:
            self.painted(image, el, el["text"])
        print(f"[save] a fresh process opened the same path: slides [5, 3, 7, 1] with titles [6, 4, 8, 2], title 8 reading {self.RENAMED!r} byte for byte and title 6 {texts[6]!r}")

    def failure(self, path: Path) -> None:
        """The document's directory is moved away while the window is open,
        so there is nowhere to create the temporary file. That fails for
        any user, root included."""
        w, agent = self.window, self.agent
        texts = {title: text for _, title, text in FOUR}
        texts[8] = self.RENAMED
        on_disk = path.read_bytes()
        row = agent.title(8)
        w.click(self.metrics.boundary_x(row, texts[8]), self.metrics.mid_y(row))
        self.headline_id = agent.one(HEADLINE_ROLE)["id"]
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, "Quatr"), self.metrics.mid_y(headline))
        w.key("ctrl+a")
        w.text(self.AGAIN)
        texts[8] = self.AGAIN
        revisions = {6: 1, 4: 1, 8: 2, 2: 1}
        self.state("save-fail-edited", [6, 4, 8, 2], 2, texts, revisions, 1)

        away = path.parent.with_name(path.parent.name + "-moved")
        path.parent.rename(away)
        try:
            self.click_save()
            deadline = time.monotonic() + 5
            while not self.save_line().startswith("Not saved"):
                assert time.monotonic() < deadline, f"the window showed no error: {self.save_line()!r}"
                time.sleep(0.01)
            message = self.save_line()
            image = self.state("save-failed", [6, 4, 8, 2], 2, texts, revisions, 1)
            self.shown(image, message)
            assert not path.parent.exists(), "the failed save created the directory"
            assert (away / path.name).read_bytes() == on_disk, "a failed save changed the file"
            assert sorted(p.name for p in away.iterdir()) == [path.name]
        finally:
            away.rename(path.parent)
        # The deck is alive and saves once the document's directory is back.
        self.click_save()
        deadline = time.monotonic() + 5
        while self.save_line() != "Saved":
            assert time.monotonic() < deadline, f"the save after the failure did not work: {self.save_line()!r}"
            time.sleep(0.01)
        self.state("save-after-failure", [6, 4, 8, 2], 2, texts, revisions, 1)
        assert read_document(path)[2] == (7, 8, self.AGAIN) and sorted(p.name for p in path.parent.iterdir()) == [path.name]
        print(f"[save] with the document's directory moved away, Save showed {message!r} under the slide; the file was byte-identical, nothing was created, and the deck kept the unsaved rename, its revisions and undo depth; with the directory back the same window saved it")

    def untitled(self) -> None:
        save = self.agent.one(SAVE_ROLE)
        assert (save["kind"], save["text"], save["actions"]) == ("label", "Save", []), save
        self.click_middle(save)
        code, reply = self.agent.call("invoke", str(save["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        assert self.save_line() == ""
        print("[save] an untitled deck: Save is a label with nothing to activate")


SIX_SLIDES = Path(__file__).resolve().parent.parent / "fixtures" / "six-slides-v2.visideck"

# What six-slides-v2.visideck holds, as tests/fixtures/README.md states it:
# (slide ID, title ID, title, body ID, body) in presentation order.
SIX = [
    (1, 2, "Project update — November", U64_MAX, "Status: on track\nOwner: Zoë"),
    (11, 12, "Risks", U64_MAX - 5, "Vendor delay — 2 weeks\nMitigation: second source ✓"),
    (3, 4, "Progress", U64_MAX - 1, "Shipped: outline, save, bodies"),
    (5, 6, "Schedule", U64_MAX - 2, "Bêta: 12 déc.\nLaunch: janvier"),
    (7, 8, "Budget", U64_MAX - 3, "Spent €48k of €60k"),
    (9, 10, "Next steps", U64_MAX - 4, "1. Review\n2. 日本語 localisation\n3. Ship"),
]


class SixSlides:
    """The six-slide project update in the running window: pick the sixth
    slide from its row, move it with the Move Up and Move Down buttons,
    save, and reopen the file in a fresh process.

    The window gets mouse clicks only, through --control-stdin. It is
    read by a separate dagda-client, in its pixels, and in the bytes of
    the file. The window does not show bodies, so those are read from
    the file.
    """

    # Slide 9, the sixth, after three clicks on Move Up and one on Move Down.
    MOVED = [SIX[0], SIX[1], SIX[2], SIX[5], SIX[3], SIX[4]]

    def __init__(self, window: Window, agent: Agent, metrics: Metrics) -> None:
        self.window = window
        self.agent = agent
        self.metrics = metrics

    def click_middle(self, el: dict) -> None:
        click_command(self.window, self.agent, el)

    def shows(self, name: str, slides: list[tuple[int, int, str, int, str]], selected: str | None) -> None:
        """The outline is these slides' titles top to bottom, read by the
        client and painted; every row and control is on screen."""
        want = [(title, text.encode()) for _, title, text, _, _ in slides]
        deadline = time.monotonic() + 5
        while [(el["id"], el["text"].encode()) for el in self.agent.elements(TITLE_ROLE)] != want:
            assert time.monotonic() < deadline, f"the outline is {[(el['id'], el['text']) for el in self.agent.elements(TITLE_ROLE)]}, want {want}"
            time.sleep(0.01)
        outline_fits(self.agent)
        if selected is not None:
            assert self.agent.one(HEADLINE_ROLE)["text"] == selected, self.agent.one(HEADLINE_ROLE)
        image = self.window.screenshot(f"six-slides-{name}")
        for el in self.agent.elements(TITLE_ROLE):
            want_edge = self.metrics.text_x(el) + self.metrics.width(el, el["text"])
            got = image.ink_right_edge(el["bounds"])
            assert abs(got - want_edge) <= 4, f"row {el['id']} does not paint {el['text']!r}: ink ends at {got}, want {want_edge:.1f} ({image.path})"

    def edit(self, path: Path) -> None:
        w, agent = self.window, self.agent
        assert read_document_fields(path) == (2, SIX), "the fixture is not what it is stated to hold"
        self.shows("opened", SIX, SIX[0][2])
        deck_revision, depth = agent.status()
        revisions = {title: agent.revision(title) for _, title, _, _, _ in SIX}

        # Select the sixth slide from its row.
        row = agent.title(10)
        assert row == agent.elements(TITLE_ROLE)[5], "title 10 is not the sixth row"
        w.click(self.metrics.boundary_x(row, row["text"]), self.metrics.mid_y(row))
        headline = agent.one(HEADLINE_ROLE)
        assert headline["text"] == "Next steps", headline
        up, down = agent.one(MOVE_UP_ROLE), agent.one(MOVE_DOWN_ROLE)
        assert (up["kind"], down["kind"]) == ("button", "label"), (up, down)

        # Three clicks on Move Up, then one on Move Down.
        steps = [
            [SIX[0], SIX[1], SIX[2], SIX[3], SIX[5], SIX[4]],
            [SIX[0], SIX[1], SIX[2], SIX[5], SIX[3], SIX[4]],
            [SIX[0], SIX[1], SIX[5], SIX[2], SIX[3], SIX[4]],
        ]
        for n, order in enumerate(steps):
            self.click_middle(agent.one(MOVE_UP_ROLE))
            self.shows(f"up-{n + 1}", order, "Next steps")
        assert agent.one(MOVE_DOWN_ROLE)["kind"] == "button"
        self.click_middle(agent.one(MOVE_DOWN_ROLE))
        self.shows("moved", self.MOVED, "Next steps")
        # The same slide is selected under the same headline, and a move is
        # no edit: one deck revision each, no title revision, nothing to undo.
        assert agent.one(HEADLINE_ROLE)["id"] == headline["id"]
        assert agent.status() == (deck_revision + 4, depth), agent.status()
        assert {title: agent.revision(title) for title in revisions} == revisions
        assert (agent.one(MOVE_UP_ROLE), agent.one(MOVE_DOWN_ROLE)) == ({**up}, {**down, "kind": "button", "actions": ["activate"]}), "a move control changed place or ID"

        self.click_middle(agent.one(SAVE_ROLE))
        deadline = time.monotonic() + 5
        while agent.one(SAVE_STATUS_ROLE)["text"] != "Saved":
            assert time.monotonic() < deadline, agent.one(SAVE_STATUS_ROLE)
            time.sleep(0.01)
        assert read_document_fields(path) == (2, self.MOVED), read_document_fields(path)
        assert sorted(p.name for p in path.parent.iterdir()) == [path.name]
        print("[six slides] opened the six-slide project update: six rows on screen in the stated order; the sixth slide (9, 'Next steps') selected from its row and moved with three clicks on Move Up and one on Move Down to fourth place; Save wrote slides [1, 11, 3, 9, 5, 7] with every slide, title and body ID, title and body as stated")

    def reopened(self, path: Path) -> None:
        on_disk = path.read_bytes()
        self.shows("reopened", self.MOVED, self.MOVED[0][2])
        assert self.agent.status()[1] == 0
        assert read_document_fields(path) == (2, self.MOVED) and path.read_bytes() == on_disk
        print("[six slides] a fresh process opened the saved file: titles [2, 12, 4, 10, 6, 8] in that order, each reading as saved; the file's six bodies and body IDs are byte for byte as stated")


SAVE_AS_ROLE = "deck.save_as"


class SaveAs(SaveDocument):
    """Save As, in the acceptance executable started with --test-save-as
    <file>. There the chooser is not opened: each activation of Save As
    reads <file>, whose contents are the chosen path; no file is a cancel.
    Everything after the choice is the application's own path.

    The window gets mouse clicks and text through --control-stdin and is
    read by a separate dagda-client, in its pixels and in the files.
    """

    def __init__(self, window: Window, agent: Agent, metrics: Metrics, choice: Path) -> None:
        super().__init__(window, agent, metrics)
        self.choice = choice

    def choose(self, path: Path | None) -> None:
        """What the next Save As will be answered with."""
        if path is None:
            self.choice.unlink(missing_ok=True)
        else:
            self.choice.write_text(str(path), encoding="utf-8")

    def click_save_as(self) -> None:
        el = self.agent.one(SAVE_AS_ROLE)
        assert (el["kind"], el["text"], el["actions"]) == ("button", "Save As", ["activate"]), el
        self.click_middle(el)

    def wait_line(self, want: str) -> str:
        deadline = time.monotonic() + 5
        while not self.save_line().startswith(want):
            assert time.monotonic() < deadline, f"the line under the slide is {self.save_line()!r}, want {want!r}"
            time.sleep(0.01)
        return self.save_line()

    def save_kind(self) -> str:
        return self.agent.one(SAVE_ROLE)["kind"]

    def deck(self) -> list[tuple[int, str, int]]:
        return [(el["id"], el["text"], self.agent.revision(el["id"])) for el in self.agent.elements(TITLE_ROLE)]

    def type_in_headline(self, after: str, text: str) -> None:
        headline = self.agent.one(HEADLINE_ROLE)
        self.window.click(self.metrics.boundary_x(headline, after), self.metrics.mid_y(headline))
        self.window.text(text)

    def untitled(self, dest: Path) -> None:
        """Start untitled, cancel, Save As, edit again, Save."""
        w, agent = self.window, self.agent
        first = self.deck()
        status = agent.status()
        assert self.save_kind() == "label" and self.save_line() == "" and not dest.exists()

        # Cancel: nothing happens, and Save As can be used again.
        self.choose(None)
        self.click_save_as()
        time.sleep(0.3)
        assert self.save_line() == "" and self.save_kind() == "label" and self.deck() == first and agent.status() == status
        assert list(dest.parent.iterdir()) == [], "a cancelled Save As wrote something"

        # Save As to a new file.
        headline = agent.one(HEADLINE_ROLE)
        self.choose(dest)
        self.click_save_as()
        self.wait_line("Saved")
        image = w.screenshot("save-as-untitled-saved")
        self.shown(image, "Saved")
        assert self.deck() == first and agent.status() == status and agent.one(HEADLINE_ROLE) == headline, "Save As changed the deck or the selection"
        assert [(t, text) for _, t, text in read_document(dest)] == [(t, text) for t, text, _ in first], read_document(dest)
        assert self.save_kind() == "button", "Save is still unavailable after Save As gave the deck a file"

        # Edit again, then the ordinary Save, which must go to the same file.
        title, text, _ = first[0]
        self.type_in_headline(text, " — café")
        edited = text + " — café"
        deadline = time.monotonic() + 5
        while agent.title(title)["text"] != edited:
            assert time.monotonic() < deadline, agent.title(title)
            time.sleep(0.01)
        assert self.save_line() == "" and read_document(dest)[0][2] == text
        self.choose(None)  # Save must not ask anything
        self.click_save()
        self.wait_line("Saved")
        assert read_document(dest)[0][1:] == (title, edited), read_document(dest)
        assert sorted(p.name for p in dest.parent.iterdir()) == [dest.name]
        self.saved = read_document(dest)
        print(f"[save as] untitled deck: Save was a label; a cancelled Save As changed nothing; Save As to {dest.name!r} wrote the deck, kept selection, revisions and undo depth, and made Save a button; after typing in the headline, Save wrote {edited!r} to that same file")

    def reopened_as(self, dest: Path, want: list[tuple[int, int, str]], label: str) -> None:
        rows = [(el["id"], el["text"].encode()) for el in self.agent.elements(TITLE_ROLE)]
        assert rows == [(t, text.encode()) for _, t, text in want], (rows, want)
        assert read_document(dest) == want
        print(f"[save as] {label}: a fresh process opened {dest.name!r} and shows titles {[t for _, t, _ in want]} reading {[text for _, _, text in want]}")

    def from_a_to_b(self, a: Path, b: Path, missing: Path) -> None:
        """Open A, Save As B, edit, Save; then a cancel and a failed Save As."""
        w, agent = self.window, self.agent
        a_bytes = a.read_bytes()
        texts = {title: text for _, title, text in FOUR}
        assert self.save_kind() == "button"
        row = agent.title(8)
        w.click(self.metrics.boundary_x(row, texts[8]), self.metrics.mid_y(row))
        self.type_in_headline("Fourth", "!")
        deadline = time.monotonic() + 5
        while agent.title(8)["text"] != "Fourth! slide":
            assert time.monotonic() < deadline
            time.sleep(0.01)
        before, status, headline = self.deck(), agent.status(), agent.one(HEADLINE_ROLE)

        self.choose(b)
        self.click_save_as()
        self.wait_line("Saved")
        assert self.deck() == before and agent.status() == status and agent.one(HEADLINE_ROLE) == headline
        assert read_document(b)[3] == (7, 8, "Fourth! slide") and a.read_bytes() == a_bytes

        # A later edit and an ordinary Save: B gets it, A does not.
        self.type_in_headline("Fourth!", "!")
        deadline = time.monotonic() + 5
        while agent.title(8)["text"] != "Fourth!! slide":
            assert time.monotonic() < deadline
            time.sleep(0.01)
        self.choose(None)
        self.click_save()
        self.wait_line("Saved")
        assert read_document(b)[3] == (7, 8, "Fourth!! slide"), read_document(b)
        assert a.read_bytes() == a_bytes, "Save after Save As wrote to the old file"
        b_bytes = b.read_bytes()
        print(f"[save as] opened {a.name!r}, typed, Save As {b.name!r}, typed again, Save: {b.name!r} holds 'Fourth!! slide' and {a.name!r} is byte-identical to how it was opened; selection, revisions and undo depth did not move at either save")

        # A third edit that stays unsaved through a cancel and a failure.
        self.type_in_headline("Fourth!!", "?")
        deadline = time.monotonic() + 5
        while agent.title(8)["text"] != "Fourth!!? slide":
            assert time.monotonic() < deadline
            time.sleep(0.01)
        before, status = self.deck(), agent.status()
        self.choose(None)
        self.click_save_as()
        time.sleep(0.3)
        assert self.save_line() == "" and self.deck() == before and agent.status() == status
        assert a.read_bytes() == a_bytes and b.read_bytes() == b_bytes

        self.choose(missing)
        self.click_save_as()
        message = self.wait_line("Not saved")
        image = w.screenshot("save-as-failed")
        self.shown(image, message)
        assert self.deck() == before and agent.status() == status, "a failed Save As changed the deck"
        assert not missing.exists() and not missing.parent.exists()
        assert a.read_bytes() == a_bytes and b.read_bytes() == b_bytes
        # A named pipe with nobody writing to it. Opening it would wait for
        # ever; the window must refuse it at once and stay responsive.
        pipe = b.parent / "pipe.visideck"
        os.mkfifo(pipe, 0o600)
        self.choose(pipe)
        started = time.monotonic()
        self.click_save_as()
        while not self.save_line().endswith("not an ordinary file."):
            assert time.monotonic() - started < 5, f"no refusal of the pipe within 5 s: {self.save_line()!r}"
            time.sleep(0.01)
        took = time.monotonic() - started
        pipe_message = self.save_line()
        self.shown(w.screenshot("save-as-pipe"), pipe_message)
        assert stat.S_ISFIFO(pipe.stat().st_mode), "the pipe was replaced"
        assert sorted(p.name for p in b.parent.iterdir()) == sorted([a.name, b.name, pipe.name]), "a temporary file was left"
        assert self.deck() == before and agent.status() == status
        assert a.read_bytes() == a_bytes and b.read_bytes() == b_bytes
        # The document is still B: Save writes the unsaved edit there.
        self.choose(None)
        self.click_save()
        self.wait_line("Saved")
        assert read_document(b)[3] == (7, 8, "Fourth!!? slide") and a.read_bytes() == a_bytes
        assert stat.S_ISFIFO(pipe.stat().st_mode)
        pipe.unlink()
        assert sorted(p.name for p in b.parent.iterdir()) == sorted([a.name, b.name])
        print(f"[save as] Save As to a named pipe with no writer was refused in {took * 1000:.0f} ms with {pipe_message!r}; the pipe is still a pipe, nothing was left beside it, and the window kept answering")
        self.saved = read_document(b)
        print(f"[save as] a cancelled Save As changed nothing; Save As to a path in a directory that does not exist showed {message!r}, wrote nothing and kept the unsaved edit; the next Save still went to {b.name!r}")


# The highest ID there is, so the deck gives new slides the lowest IDs
# not in use: slide 3 with title 4, where a view element would sit.
GAPS = [(U64_MAX, 1, "Opening remarks"), (2, 5, "Next steps")]


class LiveAdd:
    """A slide is added to the deck while the window is open and the
    person is in the middle of composing in a headline.

    The slide is added by the engine, on the window's thread, when the
    test asks through --test-add-slide. No input reaches the window for
    it. Everything is read by a separate dagda-client and in the pixels.
    """

    ADDED = "Third slide — añadida"

    def __init__(self, name: str, window: Window, agent: Agent, metrics: Metrics, expected_title: int) -> None:
        self.name = name
        self.window = window
        self.agent = agent
        self.metrics = metrics
        self.expected_title = expected_title

    def painted(self, image: Image, el: dict, text: str) -> None:
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"])
        assert abs(got - want) <= 4, f"{el['role']} does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def shot(self, name: str) -> Image:
        return self.window.screenshot(f"{self.name}-{name}")

    def agree(self, name: str, title: int, text: str, revision: int) -> Image:
        """The title's row, the headline on the slide and the client hold the same text at the same revision."""
        row, headline = self.agent.title(title), self.agent.one(HEADLINE_ROLE)
        assert row["text"].encode() == text.encode(), (row["text"], text)
        assert headline["text"].encode() == text.encode(), (headline["text"], text)
        assert self.agent.revision(title) == revision, (self.agent.revision(title), revision)
        image = self.shot(name)
        self.painted(image, row, text)
        self.painted(image, headline, text)
        return image

    def run(self) -> None:
        w, agent = self.window, self.agent
        (a, b), (a_text, b_text) = [el["id"] for el in agent.elements(TITLE_ROLE)], [el["text"] for el in agent.elements(TITLE_ROLE)]
        assert b_text == "Next steps", b_text
        rev = {a: agent.revision(a), b: agent.revision(b)}
        view_ids = {role: agent.one(role)["id"] for role in (STATUS_ROLE, "canvas.slide")}

        # Select the second slide, select "steps" in its headline and compose over it.
        row_b = agent.title(b)
        w.click(self.metrics.boundary_x(row_b, b_text), self.metrics.mid_y(row_b))
        headline = agent.one(HEADLINE_ROLE)
        assert headline["text"] == b_text and headline["id"] not in (a, b), headline
        w.click(self.metrics.boundary_x(headline, "Next "), self.metrics.mid_y(headline))
        w.key("shift+right", 5)
        selected = self.shot("selection")
        assert selected.count(headline["bounds"], SELECTION_BG) > 50, f"the headline shows no selection ({selected.path})"
        w.preedit("sute")
        deck_revision, undo_depth = agent.status()
        before = self.shot("composing")
        assert before.count(headline["bounds"], PREEDIT_BG) > 50 and before.count(headline["bounds"], FOCUS_BORDER) > 50, f"not composing ({before.path})"
        self.painted(before, headline, "Next sute")

        # The engine adds a third slide. The window gets no input for it.
        w.add_slide(self.ADDED)
        deadline = time.monotonic() + 5
        while len(agent.elements(TITLE_ROLE)) != 3:
            assert time.monotonic() < deadline, "the new slide's row never appeared"
            time.sleep(0.01)
        after = self.shot("slide-added-while-composing")
        rows = agent.elements(TITLE_ROLE)
        assert [el["id"] for el in rows[:2]] == [a, b], rows
        new = rows[2]["id"]
        assert new == self.expected_title, f"the deck gave the new title ID {new}, the fixture expects {self.expected_title}"
        assert rows[2]["text"].encode() == self.ADDED.encode(), rows[2]
        assert rows[2]["bounds"]["y"] > rows[1]["bounds"]["y"], rows
        self.painted(after, rows[2], self.ADDED)
        # The deck: one structural change, nothing to undo, the new title at the new deck revision.
        assert agent.status() == (deck_revision + 1, undo_depth), agent.status()
        new_revision = agent.revision(new)
        assert new_revision == deck_revision + 1, new_revision
        assert (agent.revision(a), agent.revision(b)) == (rev[a], rev[b])
        # Every element from before is the same element: same ID, same place.
        assert agent.one(HEADLINE_ROLE) == headline, (agent.one(HEADLINE_ROLE), headline)
        assert {role: agent.one(role)["id"] for role in view_ids} == view_ids
        assert new not in (headline["id"], *view_ids.values())
        # The field the person is in looks exactly as it did: focus border,
        # preedit over the selection, caret, every pixel.
        box = headline["bounds"]
        assert list(after.pixels(box)) == list(before.pixels(box)), f"the composing headline changed when the slide was added ({before.path} -> {after.path})"
        assert after.count(box, PREEDIT_BG) > 50 and after.count(box, FOCUS_BORDER) > 50 and after.count(box, CARET) > 6
        self.painted(after, headline, "Next sute")
        for row in rows:
            for colour in (PREEDIT_BG, FOCUS_BORDER, CARET, SELECTION_BG):
                assert after.count(row["bounds"], colour) == 0, f"row {row['id']} shows editing state ({after.path})"
        print(f"[{self.name}] slide added while composing: row for title {new} appeared; headline element {headline['id']} kept its ID, focus, preedit over the selection and every pixel; deck revision {deck_revision} -> {deck_revision + 1}, undo depth still {undo_depth}")

        # Finish the composition, once.
        w.key("enter")
        w.text("stages")
        self.agree("composition-finished", b, "Next stages", rev[b] + 1)
        assert agent.status() == (deck_revision + 2, undo_depth + 1), agent.status()
        assert (agent.revision(a), agent.revision(new)) == (rev[a], new_revision)
        print(f"[{self.name}] composition finished once: title {b} 'Next stages' at revision {rev[b] + 1}, one undo entry; titles {a} and {new} untouched")

        # Select the new row and type in its headline.
        row_new = agent.title(new)
        w.click(self.metrics.boundary_x(row_new, self.ADDED), self.metrics.mid_y(row_new))
        new_headline = agent.one(HEADLINE_ROLE)
        assert new_headline["text"].encode() == self.ADDED.encode(), new_headline
        assert new_headline["id"] not in (a, b, new, headline["id"], *view_ids.values()), new_headline
        code, reply = agent.call("edits", str(new_headline["id"]))
        assert code == 1 and reply == {"ok": False, "error": "Unknown_Object"}, reply
        w.click(self.metrics.boundary_x(new_headline, "Third"), self.metrics.mid_y(new_headline))
        w.text("!")
        typed = self.ADDED.replace("Third", "Third!")
        image = self.agree("typed-in-new-headline", new, typed, new_revision + 1)
        assert image.count(agent.one(HEADLINE_ROLE)["bounds"], FOCUS_BORDER) > 50, f"the new headline does not have the keyboard ({image.path})"

        # A separate client discovers the new title and renames it.
        assert new in [el["id"] for el in agent.elements(TITLE_ROLE)]
        found = agent.revision(new)  # also: replace_text is advertised for it, once
        assert found == new_revision + 1, found
        code, stale = agent.rename("commit", new, new_revision, "Too late")
        assert code == 1 and stale == {"ok": False, "error": "Stale_Revision", "revision": found}, stale
        renamed = "Client rename — ça va"
        code, reply = agent.rename("commit", new, found, renamed)
        assert code == 0 and reply["ok"] is True, reply
        self.agree("renamed-by-client", new, renamed, found + 1)
        assert agent.title(b)["text"] == "Next stages" and agent.title(a)["text"] == a_text
        assert (agent.revision(a), agent.revision(b)) == (rev[a], rev[b] + 1)
        print(f"[{self.name}] new slide selected; typing in its headline made title {new} {typed!r} at revision {new_revision + 1}; a separate dagda-client discovered it and renamed it at that revision; row, headline and client agree on {renamed!r} at revision {found + 1}")


ADD_ROLE = "deck.add_slide"
UNTITLED = "Untitled slide"
# How many slides a deck holds: deck.MAX_SLIDES.
CAPACITY = 12


def outline_fits(agent: Agent) -> None:
    """Every slide has a row that is wholly on screen, the rows run top to
    bottom without touching, the last ends above the status line, and
    the menu bar and whatever the toolbar shows are wholly on screen
    above the outline. Every command is in the frame exactly once."""
    rows = agent.elements(TITLE_ROLE)
    status = agent.one(STATUS_ROLE)
    for el in rows:
        assert el["visible_canvas_bounds"] == el["canvas_bounds"], f"a row is partly off screen: {el}"
    for above, below in zip(rows, rows[1:]):
        assert above["bounds"]["y"] + above["bounds"]["height"] <= below["bounds"]["y"], (above, below)
    assert rows[-1]["bounds"]["y"] + rows[-1]["bounds"]["height"] <= status["bounds"]["y"], "the outline runs into the status line"
    # The mark in the margin is beside the row of the slide on the canvas.
    mark = agent.one("outline.selected")
    beside = [el for el in rows if el["bounds"]["y"] == mark["bounds"]["y"]]
    assert len(beside) == 1 and beside[0]["text"] == agent.one(HEADLINE_ROLE)["text"], (mark, beside)
    assert mark["bounds"]["x"] + mark["bounds"]["width"] <= beside[0]["bounds"]["x"], mark
    top = rows[0]["bounds"]["y"]
    titles = agent.elements(MENU_TITLE_ROLE)
    assert [el["text"] for el in titles] == ["File", "Edit", "View", "Slide"], titles
    shown = [agent.one(role) for role in COMMAND_MENUS if role != TOGGLE_TOOLBAR_ROLE]
    for control in titles + [el for el in shown if on_screen(el) and el["role"] in TOOLBAR_ROLES]:
        assert control["visible_canvas_bounds"] == control["canvas_bounds"], f"a control is partly off screen: {control}"
        assert control["bounds"]["y"] + control["bounds"]["height"] <= top, f"a control overlaps the outline: {control}"


class AddButton:
    """The Add Slide button, in the normal executable, from two slides to four.

    The window gets mouse clicks, Ctrl+A, text and Ctrl+Z through
    --control-stdin. Everything is read by a separate dagda-client and
    in the pixels.
    """

    def __init__(self, window: Window, agent: Agent, metrics: Metrics) -> None:
        self.window, self.agent, self.metrics = window, agent, metrics

    def painted(self, image: Image, el: dict, text: str) -> None:
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"])
        assert abs(got - want) <= 4, f"{el['role']} does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def click_middle(self, el: dict) -> None:
        click_command(self.window, self.agent, el)

    def titles(self) -> list[tuple[int, str, int]]:
        return [(el["id"], el["text"], self.agent.revision(el["id"])) for el in self.agent.elements(TITLE_ROLE)]

    def wait_rows(self, count: int) -> None:
        deadline = time.monotonic() + 5
        while len(self.agent.elements(TITLE_ROLE)) != count:
            assert time.monotonic() < deadline, f"expected {count} rows, the window shows {len(self.agent.elements(TITLE_ROLE))}"
            time.sleep(0.01)
        time.sleep(0.15)  # a second slide from the same click would show by now
        assert len(self.agent.elements(TITLE_ROLE)) == count, "one activation added more than one slide"

    def agree(self, name: str, title: int, text: str, revision: int) -> Image:
        row, headline = self.agent.title(title), self.agent.one(HEADLINE_ROLE)
        assert row["text"].encode() == text.encode() and headline["text"].encode() == text.encode(), (row["text"], headline["text"], text)
        assert headline["id"] != row["id"]
        assert self.agent.revision(title) == revision, (self.agent.revision(title), revision)
        image = self.window.screenshot(f"add-button-{name}")
        self.painted(image, row, text)
        self.painted(image, headline, text)
        return image

    def run(self) -> None:
        w, agent = self.window, self.agent
        start = self.titles()
        assert [(i, r) for i, _, r in start] == [(2, 0), (4, 0)], start
        deck_revision, undo_depth = agent.status()
        assert (deck_revision, undo_depth) == (0, 0)
        button = agent.one(ADD_ROLE)
        assert button["kind"] == "button" and button["text"] == "Add Slide" and button["actions"] == ["activate"], button
        assert agent.one(HEADLINE_ROLE)["text"] == start[0][1]

        # One click: a third slide, selected, with its headline on the canvas.
        self.click_middle(button)
        self.wait_rows(3)
        rows = self.titles()
        assert rows[:2] == start, rows
        new, text, revision = rows[2]
        assert new == 6 and text == UNTITLED and revision == deck_revision + 1, rows[2]
        assert agent.status() == (deck_revision + 1, 0), agent.status()
        image = self.agree("third-slide", new, UNTITLED, revision)
        headline = agent.one(HEADLINE_ROLE)
        assert headline["id"] not in (2, 4, 6, button["id"]), headline
        assert agent.one(ADD_ROLE) == button, (agent.one(ADD_ROLE), button)
        for row in agent.elements(TITLE_ROLE):
            self.painted(image, row, row["text"])
        print(f"[add button] one click: third row for title {new} {UNTITLED!r} at revision {revision}; its slide is selected and its headline (element {headline['id']}) is on the canvas; deck revision {deck_revision + 1}, nothing to undo")

        # Rename it in its headline, then undo once.
        w.click(self.metrics.boundary_x(headline, UNTITLED), self.metrics.mid_y(headline))
        w.key("ctrl+a")
        w.text("Roadmap")
        self.agree("renamed", new, "Roadmap", revision + 1)
        assert agent.status() == (deck_revision + 2, 1), agent.status()
        w.key("ctrl+z")
        self.agree("rename-undone", new, UNTITLED, revision + 2)
        assert agent.status() == (deck_revision + 3, 0), agent.status()
        assert [(i, t) for i, t, _ in self.titles()] == [(2, start[0][1]), (4, start[1][1]), (new, UNTITLED)]
        # There is nothing more to undo: the add is not in the history.
        w.key("ctrl+z")
        time.sleep(0.2)
        assert agent.status() == (deck_revision + 3, 0) and len(agent.elements(TITLE_ROLE)) == 3
        assert (agent.revision(2), agent.revision(4)) == (0, 0)
        print(f"[add button] typed 'Roadmap' over the new title (revision {revision + 1}, one undo entry); one Ctrl+Z put back {UNTITLED!r} at revision {revision + 2} and the slide stayed; a second Ctrl+Z changed nothing")

        # Leave an ordinary caret at ab|cd, then invoke from a separate client.
        w.key("ctrl+a")
        w.text("abcd")
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, "ab"), self.metrics.mid_y(headline))
        before_add = self.titles()
        before_revision, before_depth = agent.status()
        code, reply = agent.call("invoke", str(button["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        self.wait_rows(4)
        rows = self.titles()
        fourth = rows[3][0]
        assert fourth == 8 and rows[3][1] == UNTITLED, rows
        assert rows[:3] == before_add
        assert agent.status() == (before_revision + 1, before_depth)
        assert agent.one(HEADLINE_ROLE) == headline
        w.text("X")
        self.agree("driver-kept-caret", new, "abXcd", before_add[2][2] + 1)
        assert self.titles()[3] == rows[3]
        assert agent.status() == (before_revision + 2, before_depth + 1)
        still = agent.one(ADD_ROLE)
        assert still == button, (still, button)
        print(f"[add button] a separate dagda-client's invoke added the fourth slide (title {fourth}), preserving the caret at ab|cd; the control is still a button in the same place")

        # Click the visible control until the deck is full. Each click adds
        # one row, selects it, and leaves every earlier row where it was.
        for count in range(5, CAPACITY + 1):
            earlier = agent.elements(TITLE_ROLE)
            self.click_middle(agent.one(ADD_ROLE))
            self.wait_rows(count)
            rows = agent.elements(TITLE_ROLE)
            assert rows[:-1] == earlier, "adding a slide moved or changed an earlier row"
            assert rows[-1]["id"] == 2 * count and rows[-1]["text"] == UNTITLED, rows[-1]
            assert agent.one(HEADLINE_ROLE)["text"] == UNTITLED
            outline_fits(agent)
        image = w.screenshot("add-button-twelve-rows")
        for row in agent.elements(TITLE_ROLE):
            self.painted(image, row, row["text"])

        # The last of the twelve can be picked out and moved with the
        # controls on screen, and the first can be reached again.
        rows = agent.elements(TITLE_ROLE)
        last = rows[-1]
        w.click(self.metrics.boundary_x(rows[0], rows[0]["text"]), self.metrics.mid_y(rows[0]))
        assert agent.one(HEADLINE_ROLE)["text"] == rows[0]["text"]
        w.click(self.metrics.boundary_x(last, UNTITLED), self.metrics.mid_y(last))
        w.key("ctrl+a")
        w.text("Twelfth")
        assert agent.title(last["id"])["text"] == "Twelfth" and agent.one(HEADLINE_ROLE)["text"] == "Twelfth"
        up, down = agent.one(MOVE_UP_ROLE), agent.one(MOVE_DOWN_ROLE)
        assert up["kind"] == "button" and down["kind"] == "label", (up, down)
        order = [el["id"] for el in rows]
        self.click_middle(up)
        self.click_middle(up)
        moved = order[:-3] + [order[-1]] + order[-3:-1]
        deadline = time.monotonic() + 3
        while [el["id"] for el in agent.elements(TITLE_ROLE)] != moved:
            assert time.monotonic() < deadline, ([el["id"] for el in agent.elements(TITLE_ROLE)], moved)
            time.sleep(0.02)
        assert agent.one(HEADLINE_ROLE)["text"] == "Twelfth"
        assert agent.one(MOVE_DOWN_ROLE)["kind"] == "button"
        outline_fits(agent)
        image = w.screenshot("add-button-twelfth-moved")
        self.painted(image, agent.title(last["id"]), "Twelfth")
        print(f"[add button] ten clicks later the deck holds {CAPACITY} slides, every row inside the window above the status line; the twelfth row was selected, renamed 'Twelfth' and moved up twice with the Move Up button: titles {moved}")

        full = agent.one(ADD_ROLE)
        assert full["id"] == button["id"] and full["bounds"] == button["bounds"], full
        assert full["kind"] == "label" and full["text"] == "Deck is full" and full["actions"] == [], full

        # Full: neither a click nor an invoke changes anything.
        before = (self.titles(), agent.status(), agent.one(HEADLINE_ROLE))
        self.click_middle(full)
        self.click_middle(full)
        time.sleep(0.3)
        code, reply = agent.call("invoke", str(full["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        assert (self.titles(), agent.status(), agent.one(HEADLINE_ROLE)) == before, "activating the full deck's control changed something"
        assert len(agent.elements(TITLE_ROLE)) == CAPACITY
        image = w.screenshot("add-button-full")
        assert image.ink_right_edge(full["bounds"]) > full["bounds"]["x"], f"the full deck's control is not painted ({image.path})"
        print(f"[add button] at {CAPACITY} slides the control is a label reading 'Deck is full' with no action: two clicks and an invoke (Unsupported_Action) changed nothing")


class ButtonWhileComposing(AddButton):
    """Add Slide is activated while the person is composing over a
    selection in the second slide's headline.

    The preedit is an SDL text-editing event pushed through
    --control-stdin; no input method is running.
    """

    def compose(self, name: str) -> tuple[dict, Image, tuple[int, int]]:
        """Select the second slide, select "steps" in its headline, compose "sute" over it."""
        w, agent = self.window, self.agent
        row = agent.title(4)
        assert row["text"] == "Next steps"
        w.click(self.metrics.boundary_x(row, "Next steps"), self.metrics.mid_y(row))
        headline = agent.one(HEADLINE_ROLE)
        assert headline["text"] == "Next steps", headline
        w.click(self.metrics.boundary_x(headline, "Next "), self.metrics.mid_y(headline))
        w.key("shift+right", 5)
        selected = w.screenshot(f"{name}-selection")
        assert selected.count(headline["bounds"], SELECTION_BG) > 50, f"no selection ({selected.path})"
        w.preedit("sute")
        before = w.screenshot(f"{name}-composing")
        box = headline["bounds"]
        assert before.count(box, PREEDIT_BG) > 50 and before.count(box, FOCUS_BORDER) > 50, f"not composing ({before.path})"
        self.painted(before, headline, "Next sute")
        return headline, before, agent.status()

    def agent_invokes(self) -> None:
        w, agent = self.window, self.agent
        headline, before, (deck_revision, undo_depth) = self.compose("agent-add")
        button = agent.one(ADD_ROLE)
        code, reply = agent.call("invoke", str(button["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        self.wait_rows(3)
        after = w.screenshot("agent-add-slide-added")
        rows = self.titles()
        assert rows == [(2, "Quarterly results", 0), (4, "Next steps", 0), (6, UNTITLED, deck_revision + 1)], rows
        assert agent.status() == (deck_revision + 1, undo_depth), agent.status()
        # The person is where they were: same slide, same element, same pixels.
        assert agent.one(HEADLINE_ROLE) == headline, (agent.one(HEADLINE_ROLE), headline)
        box = headline["bounds"]
        assert list(after.pixels(box)) == list(before.pixels(box)), f"the composing headline changed ({before.path} -> {after.path})"
        assert after.count(box, PREEDIT_BG) > 50 and after.count(box, FOCUS_BORDER) > 50 and after.count(box, CARET) > 6
        self.painted(after, agent.title(6), UNTITLED)
        # Finish. Enter is the input method's; the text is what it commits.
        w.key("enter")
        w.text("stages")
        self.agree("agent-add-composition-finished", 4, "Next stages", 1)
        time.sleep(0.2)
        assert self.titles() == [(2, "Quarterly results", 0), (4, "Next stages", 1), (6, UNTITLED, deck_revision + 1)], self.titles()
        assert agent.status() == (deck_revision + 2, undo_depth + 1), agent.status()
        print(f"[composing, agent adds] a separate dagda-client invoked Add Slide: one slide (title 6 {UNTITLED!r}); the person stayed on their slide, headline element {headline['id']} pixel-identical with focus and preedit over the selection; the composition then landed once on title 4 ('Next stages', revision 1, one undo entry) and title 6 still reads {UNTITLED!r}")

    def person_clicks(self) -> None:
        w, agent = self.window, self.agent
        headline, _, (deck_revision, undo_depth) = self.compose("person-add")
        button = agent.one(ADD_ROLE)
        self.click_middle(button)
        self.wait_rows(3)
        want = [(2, "Quarterly results", 0), (4, "Next steps", 0), (6, UNTITLED, deck_revision + 1)]
        assert self.titles() == want, self.titles()
        assert agent.status() == (deck_revision + 1, undo_depth), agent.status()
        # The creator is on the new slide. The old headline is gone from the canvas.
        new_headline = agent.one(HEADLINE_ROLE)
        assert new_headline["text"] == UNTITLED and new_headline["id"] != headline["id"], new_headline
        image = w.screenshot("person-add-slide-added")
        box = new_headline["bounds"]
        self.painted(image, new_headline, UNTITLED)
        for colour in (PREEDIT_BG, SELECTION_BG, FOCUS_BORDER, CARET):
            assert image.count(box, colour) == 0, f"the new headline shows editing state ({image.path})"
        # The input method's commit arrives after the click. It has nowhere to land.
        w.text("stages")
        time.sleep(0.3)
        assert self.titles() == want, f"the old composition's text landed somewhere: {self.titles()}"
        assert agent.status() == (deck_revision + 1, undo_depth), agent.status()
        assert agent.one(HEADLINE_ROLE)["text"] == UNTITLED
        # Back on the original slide: the committed title, no preedit, nothing to undo.
        row = agent.title(4)
        w.click(self.metrics.boundary_x(row, "Next steps"), self.metrics.mid_y(row))
        back = agent.one(HEADLINE_ROLE)
        assert back["id"] == headline["id"] and back["text"] == "Next steps", back
        image = w.screenshot("person-add-back-on-original")
        self.painted(image, back, "Next steps")
        assert image.count(back["bounds"], PREEDIT_BG) == 0, f"the old preedit is still painted ({image.path})"
        print(f"[composing, person clicks] one click on Add Slide: one slide (title 6 {UNTITLED!r}), selected, its headline without focus or preedit; the host dropped the old preedit when the press landed outside the field; a late commit of 'stages' changed no title, revision or undo depth; title 4 still reads 'Next steps' at revision 0")

    def keyboard(self, key: str) -> None:
        w, agent = self.window, self.agent
        deck_revision, undo_depth = agent.status()
        # Tab goes through the two rows, the headline and the body, then
        # the toolbar, where Add Slide is the only button: an untitled
        # deck with nothing done has nothing to save or undo.
        assert [agent.one(role)["kind"] for role in TOOLBAR_ROLES] == ["label", "label", "button"]
        w.key("tab", 5)
        w.key(key)
        self.wait_rows(3)
        assert self.titles() == [(2, "Quarterly results", 0), (4, "Next steps", 0), (6, UNTITLED, deck_revision + 1)], self.titles()
        assert agent.status() == (deck_revision + 1, undo_depth), agent.status()
        assert agent.one(HEADLINE_ROLE)["text"] == UNTITLED
        # Clicking a row still selects its slide.
        row = agent.title(2)
        w.click(self.metrics.boundary_x(row, "Quarterly"), self.metrics.mid_y(row))
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"
        assert self.titles()[2] == (6, UNTITLED, deck_revision + 1) and agent.status() == (deck_revision + 1, undo_depth)
        print(f"[keyboard] Tab to the button and one {key}: one slide (title 6 {UNTITLED!r}), selected; clicking a row afterwards selects that row's slide as before")


DUPLICATE_ROLE = "deck.duplicate_slide"
BODY_ROLE = "slide.body"


class Duplicate(AddButton):
    """The Duplicate button on a copy of the six-slide project update, in
    the normal executable.

    The window gets mouse clicks, keys, text and one preedit through
    --control-stdin. One activation is a separate dagda-client's invoke.
    Everything is read by that client, in the pixels, and in the bytes
    of the saved file.
    """

    COPY_TITLE = "Risks — révisé"
    COPY_BODY = "Copy only: 佐藤\nsecond line"
    # The slide the person's click copies: Risks, second in the fixture,
    # with a body of two lines. Its copy gets the next IDs the deck has.
    SOURCE = SIX[1]
    COPY = (13, 14, SIX[1][2], U64_MAX - 6, SIX[1][4])
    # The slide a driver copies while the person is composing in it.
    DRIVER_SOURCE = SIX[2]
    DRIVER_COPY = (15, 16, SIX[2][2], U64_MAX - 7, SIX[2][4])
    COMPOSED = "Progression"

    def saved(self) -> list[tuple[int, int, str, int, str]]:
        copy = (13, 14, self.COPY_TITLE, U64_MAX - 6, self.COPY_BODY)
        composed = (3, 4, self.COMPOSED, SIX[2][3], SIX[2][4])
        return [SIX[0], SIX[1], copy, composed, self.DRIVER_COPY, SIX[3], SIX[4], SIX[5]]

    def select(self, title: int) -> None:
        row = self.agent.title(title)
        box = row["bounds"]
        self.window.click(box["x"] + 8, box["y"] + box["height"] / 2)
        self.window.control("window-info")

    def on_slide(self) -> tuple[str, int, bytes]:
        """The headline's text, and the ID and bytes of the body, of the slide on the canvas."""
        body = self.agent.one(BODY_ROLE)
        return self.agent.one(HEADLINE_ROLE)["text"], body["id"], body["text"].encode()

    def rows(self) -> list[tuple[int, bytes]]:
        return [(el["id"], el["text"].encode()) for el in self.agent.elements(TITLE_ROLE)]

    def field_revision(self, field: int) -> int:
        """A title's or a body's revision. A body that is not on the
        canvas has a revision and no edit on offer."""
        code, reply = self.agent.call("edits", str(field))
        assert code == 0 and reply["id"] == field, (code, reply)
        return reply["revision"]

    def marked_row(self) -> int:
        """Which row the mark in the margin is beside, counting from zero."""
        mark = self.agent.one("outline.selected")
        ys = [el["bounds"]["y"] for el in self.agent.elements(TITLE_ROLE)]
        assert mark["bounds"]["y"] in ys, (mark, ys)
        return ys.index(mark["bounds"]["y"])

    def edit(self, path: Path) -> None:
        w, agent = self.window, self.agent
        assert read_document_fields(path) == (2, SIX), "the fixture is not what it is stated to hold"
        source_slide, source_title, title_text, source_body, body_text = self.SOURCE
        self.select(source_title)
        assert self.on_slide() == (title_text, source_body, body_text.encode()), self.on_slide()
        source_headline = agent.one(HEADLINE_ROLE)
        button = agent.one(DUPLICATE_ROLE)
        assert button["kind"] == "button" and button["text"] == "Duplicate" and button["actions"] == ["activate"], button
        deck_revision, depth = agent.status()
        revisions = {field: self.field_revision(field) for _, title, _, body, _ in SIX for field in (title, body)}

        # One click: one slide, right after its source, selected.
        self.click_middle(button)
        self.wait_rows(7)
        _, copy_title, _, copy_body, _ = self.COPY
        want = [(t, text.encode()) for _, t, text, _, _ in (SIX[0], SIX[1], self.COPY, *SIX[2:])]
        assert self.rows() == want, self.rows()
        assert agent.status() == (deck_revision + 1, depth), agent.status()
        assert {field: self.field_revision(field) for field in revisions} == revisions, "the duplicate changed a field that was there before"
        assert agent.revision(copy_title) == deck_revision + 1 and agent.revision(copy_body) == deck_revision + 1
        assert self.on_slide() == (title_text, copy_body, body_text.encode()), self.on_slide()
        copy_headline = agent.one(HEADLINE_ROLE)
        assert copy_headline["id"] != source_headline["id"], "the headline on the canvas is still the source's"
        assert self.marked_row() == 2
        assert agent.one(DUPLICATE_ROLE) == button, "the Duplicate control changed"
        outline_fits(agent)
        image = w.screenshot("duplicate-clicked")
        for el in agent.elements(TITLE_ROLE):
            self.painted(image, el, el["text"])
        self.painted(image, copy_headline, title_text)
        print(f"[duplicate] one click on Duplicate with slide {source_slide} selected: seven rows, the copy (title {copy_title}, body {copy_body}) third, right after its source, selected, its title {title_text!r} and its two-line body byte for byte the source's; deck revision {deck_revision} -> {deck_revision + 1}, undo depth {depth}, no other field's revision moved")

        # Edit the copy's title and body. The source is as it was.
        w.click(self.metrics.boundary_x(copy_headline, title_text), self.metrics.mid_y(copy_headline))
        w.key("ctrl+a")
        w.text(self.COPY_TITLE)
        box = agent.one(BODY_ROLE)["bounds"]
        w.click(box["x"] + 8, box["y"] + 8)
        w.key("ctrl+a")
        first, second = self.COPY_BODY.split("\n")
        w.text(first)
        w.key("enter")
        w.text(second)
        w.control("window-info")
        assert self.on_slide() == (self.COPY_TITLE, copy_body, self.COPY_BODY.encode()), self.on_slide()
        assert self.field_revision(source_title) == revisions[source_title] and self.field_revision(source_body) == revisions[source_body]
        self.select(source_title)
        assert self.on_slide() == (title_text, source_body, body_text.encode()), f"editing the copy changed its source: {self.on_slide()}"
        assert agent.one(HEADLINE_ROLE)["id"] == source_headline["id"] and self.marked_row() == 1
        self.select(copy_title)
        assert self.on_slide() == (self.COPY_TITLE, copy_body, self.COPY_BODY.encode()), self.on_slide()
        # Ctrl+Z takes the copy's edits back, never the copy.
        edited = agent.status()
        w.key("ctrl+z")
        w.control("window-info")
        assert len(self.rows()) == 7 and agent.status() == (edited[0] + 1, edited[1] - 1), agent.status()
        box = agent.one(BODY_ROLE)["bounds"]
        w.click(box["x"] + 8, box["y"] + 8)
        w.key("ctrl+a")
        w.text(first)
        w.key("enter")
        w.text(second)
        w.control("window-info")
        assert self.on_slide() == (self.COPY_TITLE, copy_body, self.COPY_BODY.encode()), self.on_slide()
        print(f"[duplicate] the copy's title typed over as {self.COPY_TITLE!r} and its body as two new lines; the source still reads {title_text!r} with its own body at its old revisions; Ctrl+Z took back an edit of the copy and left seven slides")

        # A driver duplicates while the person is composing in another
        # slide's headline.
        slide, title, text, body, body_text = self.DRIVER_SOURCE
        self.select(title)
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, text), self.metrics.mid_y(headline))
        w.preedit("ion")
        before = w.screenshot("duplicate-composing")
        hbox = headline["bounds"]
        assert before.count(hbox, PREEDIT_BG) > 50 and before.count(hbox, FOCUS_BORDER) > 50, f"not composing ({before.path})"
        on_slide = self.on_slide()
        deck_revision, depth = agent.status()
        code, reply = agent.call("invoke", str(button["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        self.wait_rows(8)
        after = w.screenshot("duplicate-by-driver")
        _, driver_title, _, driver_body, _ = self.DRIVER_COPY
        rows = self.rows()
        assert [r[0] for r in rows] == [2, 12, 14, 4, driver_title, 6, 8, 10], rows
        # The copy holds the committed title: the preedit is not text yet.
        assert rows[3] == (title, text.encode()) and rows[4] == (driver_title, text.encode()), rows
        assert agent.status() == (deck_revision + 1, depth), agent.status()
        # The person is where they were: same slide, same elements, same pixels.
        assert agent.one(HEADLINE_ROLE) == headline, (agent.one(HEADLINE_ROLE), headline)
        assert self.on_slide() == on_slide and on_slide[1] == body, self.on_slide()
        assert self.marked_row() == 3
        assert list(after.pixels(hbox)) == list(before.pixels(hbox)), f"the composing headline changed ({before.path} -> {after.path})"
        w.key("enter")
        w.text("ion")
        w.control("window-info")
        assert agent.title(title)["text"] == self.COMPOSED and agent.one(HEADLINE_ROLE)["text"] == self.COMPOSED
        assert agent.title(driver_title)["text"] == text, "the composition landed in the copy"
        assert agent.status() == (deck_revision + 2, depth + 1), agent.status()
        outline_fits(agent)
        print(f"[duplicate] a separate dagda-client invoked Duplicate while the person was composing in slide {slide}'s headline: the copy (title {driver_title}) is right after it with the committed title {text!r}; the person stayed on slide {slide}, headline element {headline['id']} pixel-identical with focus and preedit, body element unchanged; the composition then finished once as {self.COMPOSED!r} in the original only")

        self.click_middle(agent.one("deck.save"))
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Saved":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        assert read_document_fields(path) == (2, self.saved()), read_document_fields(path)
        print("[duplicate] Save wrote eight slides [1, 11, 13, 3, 15, 5, 7, 9]: each copy after its source, both copies and both sources with their own slide, title and body IDs, titles and bodies as stated")

    def reopened(self, path: Path) -> None:
        w, agent = self.window, self.agent
        saved = self.saved()
        assert self.rows() == [(title, text.encode()) for _, title, text, _, _ in saved], self.rows()
        for _, title, text, body, body_text in saved:
            self.select(title)
            assert self.on_slide() == (text, body, body_text.encode()), (title, self.on_slide())
        assert agent.status()[1] == 0
        print("[duplicate] a fresh process opened the saved file: eight rows in the saved order, and each slide selected in turn shows its own title and body, the edited copy and its untouched source next to each other")

        # Duplicate up to the capacity with the visible control, then once more.
        self.select(saved[2][1])
        for count in range(len(saved) + 1, CAPACITY + 1):
            self.click_middle(agent.one(DUPLICATE_ROLE))
            self.wait_rows(count)
            assert self.marked_row() == count - 6, self.marked_row()
            outline_fits(agent)
        rows = self.rows()
        assert [r[1] for r in rows[2:7]] == [self.COPY_TITLE.encode()] * 5, rows
        assert sorted(r[0] for r in rows[3:7]) == [18, 20, 22, 24], rows
        full = agent.one(DUPLICATE_ROLE)
        assert full["kind"] == "label" and full["text"] == "Duplicate" and full["actions"] == [], full
        before = (self.titles(), agent.status(), agent.one(HEADLINE_ROLE), self.on_slide())
        on_disk = path.read_bytes()
        self.click_middle(full)
        self.click_middle(full)
        time.sleep(0.3)
        code, reply = agent.call("invoke", str(full["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        assert (self.titles(), agent.status(), agent.one(HEADLINE_ROLE), self.on_slide()) == before, "activating Duplicate in a full deck changed something"
        assert path.read_bytes() == on_disk
        # It is painted where a person meets it: in the Slide menu.
        title = open_menu(w, agent, "Slide")
        item = agent.one(DUPLICATE_ROLE)
        assert on_screen(item) and (item["id"], item["kind"]) == (full["id"], "label"), item
        image = w.screenshot("duplicate-full")
        assert image.ink_right_edge(item["bounds"]) > item["bounds"]["x"], f"the full deck's control is not painted ({image.path})"
        w.click(*middle(title))
        assert not on_screen(agent.one(DUPLICATE_ROLE)), "the Slide menu did not close"
        print(f"[duplicate] four more clicks filled the deck to {CAPACITY}, each copy after the selected slide and selected; at {CAPACITY} the control is a label with no action: two clicks and an invoke (Unsupported_Action) changed nothing")


class CompactMenu(Duplicate):
    """The Compact layout on a copy of the six-slide project update, in
    the normal executable: the File, Edit, View and Slide menus by mouse,
    the toolbar, Show and Hide Toolbar, and the keyboard as far as the
    host has one for buttons (Tab, Enter).

    The window gets mouse clicks, keys and text through --control-stdin.
    Some activations are a separate dagda-client's invoke. Everything is
    read by that client and in the pixels.
    """

    def painted_controls(self, name: str, controls: list[dict]) -> Image:
        image = self.window.screenshot(name)
        for el in controls:
            assert on_screen(el), el
            assert image.ink_right_edge(el["bounds"]) > el["bounds"]["x"] + 8, f"{el['role']} {el['text']!r} is not painted ({image.path})"
        return image

    def column(self, title: dict, items: list[dict]) -> None:
        """The items hang from the title, one under another, on screen."""
        below = title["bounds"]["y"] + title["bounds"]["height"]
        for el in items:
            assert on_screen(el) and el["visible_canvas_bounds"] == el["canvas_bounds"], el
            assert el["bounds"]["x"] == title["bounds"]["x"] and el["bounds"]["y"] >= below, (title, el)
            below = el["bounds"]["y"] + el["bounds"]["height"]

    def menu_closed(self) -> bool:
        parked = [self.agent.one(role) for role in ("deck.save_as", "deck.duplicate_slide", "deck.move_up", "deck.move_down")]
        return not any(on_screen(el) for el in parked) and self.agent.any(MENU_ITEM_ROLE) == [] and self.agent.any(TOGGLE_TOOLBAR_ROLE) == []

    def run(self, path: Path, slide_menu_shot: Path) -> None:
        w, agent = self.window, self.agent
        # Closed: a menu bar, a toolbar of three, and nothing else to click.
        outline_fits(agent)
        titles = agent.elements(MENU_TITLE_ROLE)
        save, undo, add = (agent.one(role) for role in TOOLBAR_ROLES)
        assert [(el["kind"], el["text"]) for el in (save, undo, add)] == [("button", "Save"), ("label", "Undo"), ("button", "Add Slide")], (save, undo, add)
        assert save["bounds"]["x"] < undo["bounds"]["x"] < add["bounds"]["x"]
        assert all(el["bounds"]["y"] >= titles[0]["bounds"]["y"] + titles[0]["bounds"]["height"] for el in (save, undo, add))
        assert self.menu_closed()
        self.painted_controls("compact-closed", titles + [save, undo, add])
        print("[compact] a menu bar (File, Edit, View, Slide) over a toolbar of Save, Undo and Add Slide, all above the outline; Save As, Duplicate, Move Up and Move Down are in the frame with no visible area")

        # The Slide menu, by mouse, with the second slide selected.
        _, source_title, source_text, source_body, source_body_text = SIX[1]
        self.select(source_title)
        headline = agent.one(HEADLINE_ROLE)
        deck_revision, depth = agent.status()
        title = open_menu(w, agent, "Slide")
        items = agent.elements(MENU_ITEM_ROLE) + [agent.one(role) for role in ("deck.duplicate_slide", "deck.move_up", "deck.move_down")]
        assert [(el["text"], el["kind"]) for el in items] == [("Add Slide", "button"), ("Duplicate", "button"), ("Move Up", "button"), ("Move Down", "button")], items
        self.column(title, items)
        assert on_screen(agent.one(ADD_ROLE)) and agent.one(ADD_ROLE) == add, "the toolbar's Add Slide changed when the menu opened"
        assert agent.status() == (deck_revision, depth) and agent.one(HEADLINE_ROLE) == headline
        image = self.painted_controls("compact-slide-menu", items)
        shutil.copyfile(image.path, slide_menu_shot)
        # The menu lies over the toolbar and the outline: a click on an
        # item reaches the item, not the row under it.
        rows = agent.elements(TITLE_ROLE)
        assert any(el["bounds"]["y"] < items[-1]["bounds"]["y"] + items[-1]["bounds"]["height"] for el in rows), "the menu does not reach the outline"
        w.click(*middle(items[1]))
        self.wait_rows(7)
        assert self.menu_closed(), "the menu stayed open after Duplicate"
        assert agent.status() == (deck_revision + 1, depth), agent.status()
        assert [r[0] for r in self.rows()] == [2, 12, 14, 4, 6, 8, 10], self.rows()
        assert self.on_slide() == (source_text, U64_MAX - 6, source_body_text.encode()), self.on_slide()
        assert agent.one(HEADLINE_ROLE)["id"] != headline["id"] and self.marked_row() == 2
        print(f"[compact] one click on Slide opened Add Slide, Duplicate, Move Up and Move Down in a column under the title, over the toolbar and outline; one click on Duplicate: the copy (title 14) right after its source, selected, with its title and two-line body; the menu closed; deck revision {deck_revision} -> {deck_revision + 1}")

        # A driver finds Duplicate by its role with the menu closed, and
        # again while the person has the menu open. Neither moves the
        # person's selection, and neither opens or closes a menu.
        self.select(source_title)
        headline, on_slide = agent.one(HEADLINE_ROLE), self.on_slide()
        duplicate = agent.one(DUPLICATE_ROLE)
        assert not on_screen(duplicate) and duplicate["actions"] == ["activate"], duplicate
        code, reply = agent.call("invoke", str(duplicate["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        self.wait_rows(8)
        assert self.menu_closed() and agent.one(HEADLINE_ROLE) == headline and self.on_slide() == on_slide and self.marked_row() == 1
        title = open_menu(w, agent, "Slide")
        shown = agent.one(DUPLICATE_ROLE)
        assert on_screen(shown) and shown["id"] == duplicate["id"]
        code, reply = agent.call("invoke", str(duplicate["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        self.wait_rows(9)
        assert agent.one(DUPLICATE_ROLE) == shown, "a driver's activation closed or moved the person's menu"
        assert agent.one(HEADLINE_ROLE) == headline and self.on_slide() == on_slide and self.marked_row() == 1
        assert [r[0] for r in self.rows()] == [2, 12, 18, 16, 14, 4, 6, 8, 10], self.rows()
        code, reply = agent.call("invoke", str(menu_title(agent, "File")["id"]), "activate")
        assert code == 1 and agent.one(DUPLICATE_ROLE) == shown, "a driver changed which menu is open"
        print("[compact] a separate dagda-client invoked Duplicate by its role twice, with the Slide menu closed and with it open: each copy is right after the selected slide; the person's selection, headline and body elements did not change, and their menu stayed as it was; the client could not open another menu")

        # Another title replaces the open menu, its own title closes it,
        # and so does a click anywhere else, which still selects a row.
        open_menu(w, agent, "File")
        assert not on_screen(agent.one(DUPLICATE_ROLE)) and on_screen(agent.one("deck.save_as"))
        assert [el["text"] for el in agent.elements(MENU_ITEM_ROLE)] == ["Save"]
        open_menu(w, agent, "File")
        assert self.menu_closed()
        open_menu(w, agent, "Slide")
        self.select(SIX[5][1])
        assert self.menu_closed() and agent.one(HEADLINE_ROLE)["text"] == SIX[5][2]

        # Edit > Undo and the toolbar's Undo are one command.
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, SIX[5][2]), self.metrics.mid_y(headline))
        w.text("!")
        w.control("window-info")
        assert agent.one(UNDO_ROLE)["kind"] == "button" and agent.title(SIX[5][1])["text"] == SIX[5][2] + "!"
        open_menu(w, agent, "Edit")
        (item,) = agent.elements(MENU_ITEM_ROLE)
        assert (item["text"], item["kind"]) == ("Undo", "button"), item
        w.click(*middle(item))
        w.control("window-info")
        assert self.menu_closed() and agent.title(SIX[5][1])["text"] == SIX[5][2]
        assert agent.one(UNDO_ROLE)["kind"] == "label", "nothing is left to undo and Undo is still a button"
        open_menu(w, agent, "Edit")
        (item,) = agent.elements(MENU_ITEM_ROLE)
        assert item["kind"] == "label", "Undo is available in the menu and not on the toolbar"
        open_menu(w, agent, "Edit")
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, SIX[5][2]), self.metrics.mid_y(headline))
        w.text("?")
        w.control("window-info")
        w.click(*middle(agent.one(UNDO_ROLE)))
        w.control("window-info")
        assert agent.title(SIX[5][1])["text"] == SIX[5][2] and agent.status()[1] == 0
        print("[compact] File replaced the open Slide menu and its own title closed it; a click on a row closed a menu and selected the row; an edit was undone from Edit > Undo and another from the toolbar's Undo, which are a label together when nothing is left to undo")

        # View > Hide Toolbar, then Show Toolbar.
        row_y = agent.elements(TITLE_ROLE)[0]["canvas_bounds"]["y"]
        open_menu(w, agent, "View")
        toggle = agent.one(TOGGLE_TOOLBAR_ROLE)
        assert (toggle["text"], toggle["kind"]) == ("Hide Toolbar", "button"), toggle
        w.click(*middle(toggle))
        w.control("window-info")
        assert self.menu_closed() and not any(on_screen(agent.one(role)) for role in TOOLBAR_ROLES), "the toolbar is still there"
        lifted = agent.elements(TITLE_ROLE)[0]["canvas_bounds"]["y"]
        assert lifted < row_y, "the outline did not move up into the toolbar's room"
        outline_fits(agent)
        self.painted_controls("compact-toolbar-hidden", agent.elements(MENU_TITLE_ROLE))
        # With no toolbar, Add Slide's own element is the menu's item.
        title = open_menu(w, agent, "Slide")
        add_item = agent.one(ADD_ROLE)
        assert on_screen(add_item) and add_item["id"] == add["id"] and agent.any(MENU_ITEM_ROLE) == [], add_item
        self.column(title, [add_item])
        w.click(*middle(add_item))
        self.wait_rows(10)
        assert agent.one(HEADLINE_ROLE)["text"] == UNTITLED
        open_menu(w, agent, "View")
        toggle = agent.one(TOGGLE_TOOLBAR_ROLE)
        assert toggle["text"] == "Show Toolbar", toggle
        w.click(*middle(toggle))
        w.control("window-info")
        assert agent.one(ADD_ROLE) == add and agent.elements(TITLE_ROLE)[0]["canvas_bounds"]["y"] == row_y
        print(f"[compact] View > Hide Toolbar took the toolbar away and moved the outline and slide up {row_y - lifted:g}; Add Slide was then the Slide menu's own item, and one click on it added a slide; View > Show Toolbar put everything back where it was")

        # The keyboard the host has for buttons: Tab to a title, Enter to
        # open it, Tab into the menu, Enter on the item.
        rows = agent.elements(TITLE_ROLE)
        self.select(rows[0]["id"])
        buttons = sum(1 for role in TOOLBAR_ROLES if agent.one(role)["kind"] == "button")
        w.key("tab", (len(rows) - 1) + 2 + buttons + 4)
        w.key("enter")
        w.control("window-info")
        assert on_screen(agent.one(DUPLICATE_ROLE)), "Tab to the Slide title and Enter did not open the Slide menu"
        w.key("tab")
        w.key("enter")
        self.wait_rows(11)
        assert self.menu_closed() and agent.one(HEADLINE_ROLE)["text"] == UNTITLED and self.marked_row() == 10
        print("[compact] keyboard: Tab to the Slide title, Enter opened the menu, Tab moved into it and Enter on Add Slide added a slide, selected it and closed the menu")

        # The twelve-slide limit, on the toolbar and in the menu together.
        w.click(*middle(agent.one(ADD_ROLE)))
        self.wait_rows(CAPACITY)
        full = agent.one(ADD_ROLE)
        assert (full["kind"], full["text"], full["actions"]) == ("label", "Deck is full", []), full
        title = open_menu(w, agent, "Slide")
        items = agent.elements(MENU_ITEM_ROLE) + [agent.one(DUPLICATE_ROLE)]
        assert [(el["text"], el["kind"], el["actions"]) for el in items] == [("Add Slide", "label", []), ("Duplicate", "label", [])], items
        before = (self.rows(), agent.status(), agent.one(HEADLINE_ROLE))
        for el in items:
            w.click(*middle(el))
            code, reply = agent.call("invoke", str(el["id"]), "activate")
            assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        time.sleep(0.3)
        assert (self.rows(), agent.status(), agent.one(HEADLINE_ROLE)) == before, "an unavailable menu item changed something"
        assert on_screen(agent.one(DUPLICATE_ROLE)), "a click on an unavailable item closed the menu"
        self.painted_controls("compact-full", items)
        w.click(*middle(title))
        assert self.menu_closed()
        assert read_document_fields(path) == (2, SIX), "the file changed without a save"
        print(f"[compact] at {CAPACITY} slides Add Slide is 'Deck is full' on the toolbar and a label in the Slide menu, and Duplicate is a label: clicks and invokes (Unsupported_Action) changed nothing")


def menu_keyboard_gaps(window: Window, agent: Agent, metrics: Metrics) -> None:
    """What the menus cannot do until the host can: Escape, the arrow
    keys, and giving the keyboard back to the field it came from. This
    asserts nothing. It prints what happens today, so the run says so
    and the checks are here to turn on."""
    row = agent.title(4)
    window.click(metrics.boundary_x(row, row["text"]), metrics.mid_y(row))
    headline = agent.one(HEADLINE_ROLE)
    window.click(metrics.boundary_x(headline, headline["text"]), metrics.mid_y(headline))
    window.key("ctrl+a")
    window.text("abcd")
    headline = agent.one(HEADLINE_ROLE)
    window.click(metrics.boundary_x(headline, "ab"), metrics.mid_y(headline))
    open_menu(window, agent, "File")
    opened = on_screen(agent.one("deck.save_as"))
    window.key("down")
    window.key("escape")
    window.control("window-info")
    still_open = on_screen(agent.one("deck.save_as"))
    window.text("X")
    window.control("window-info")
    text = agent.title(4)["text"]
    print(f"[compact, needs Dagda] caret at ab|cd, a click on File (menu open: {opened}), Down, Escape (menu still open: {still_open}), then X typed: the field reads {text!r}, want 'abXcd'")


def normal_build_has_no_add_slide_flag(normal: Path, acceptance: Path, tmp: Path) -> None:
    """--test-add-slide exists only in the acceptance executable. The
    normal one refuses it as it refuses any unknown argument, without
    opening a window or a socket, and never looks at the file."""
    flag = b"--test-add-slide"
    assert flag in acceptance.read_bytes(), "the acceptance executable was built without the flag"
    assert flag not in normal.read_bytes(), "the normal executable contains the test flag"
    assert b"--test-save-as" in acceptance.read_bytes() and b"--test-save-as" not in normal.read_bytes(), "--test-save-as is in the wrong executable"
    refused = subprocess.run([str(normal), "--test-save-as", str(tmp / "chosen"), "--control-stdin"], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
    assert refused.returncode == 2 and refused.stderr.startswith("usage: visideck") and "test-save-as" not in refused.stderr, (refused.returncode, refused.stderr)

    request = tmp / "normal-add-slide"
    content = "A title the normal build must not take".encode()
    request.write_bytes(content)
    os.utime(request, ns=(1_000_000_000, 1_000_000_000))
    before = request.stat()
    sock = tmp / "normal.sock"
    done = subprocess.run(
        [str(normal), "--test-add-slide", str(request), "--socket", str(sock), "--control-stdin"],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10,
    )
    assert done.returncode == 2, (done.returncode, done.stdout, done.stderr)
    assert done.stdout == "" and done.stderr.startswith("usage: visideck"), (done.stdout, done.stderr)
    assert "test-add-slide" not in done.stderr, done.stderr
    assert not sock.exists(), "the normal executable opened its socket"
    after = request.stat()
    assert request.read_bytes() == content, "the normal executable changed the file"
    assert (after.st_ino, after.st_mtime_ns, after.st_size) == (before.st_ino, before.st_mtime_ns, before.st_size), (before, after)
    # The same arguments start the acceptance executable, so the refusal is the flag's.
    print("[normal build] --test-add-slide refused with exit 2 and the usage line; the flag is not in the executable; the file was left as it was")


def check_multiline_document(normal: Path, client: Path, sock: Path, capture: Path, path: Path) -> None:
    shutil.copyfile(FOUR_SLIDES, path)
    expected = "Résumé\nSecond line: 日本語"
    body_id = U64_MAX - 3  # fourth slide in the v1 fixture

    def select_title(w, agent, title_id):
        box = agent.title(title_id)["bounds"]
        w.click(box["x"] + 8, box["y"] + box["height"] / 2)
        w.control("window-info")

    w = Window(normal, sock, capture, path)
    try:
        agent = Agent(client, sock)
        select_title(w, agent, 8)
        body = agent.one("slide.body")
        assert (body["id"], body["text"]) == (body_id, "")
        box = body["bounds"]
        w.click(box["x"] + 8, box["y"] + 8)
        # One control write: pending text must keep its bytes and land at the new caret.
        commands = ["text ab", "key left", "key enter", "text X", "text Y"]
        w.proc.stdin.write(("\n".join(commands) + "\n").encode())
        w.proc.stdin.flush()
        for _ in commands:
            assert w.read_line("body input batch").startswith("CONTROL_OK")
        w.control("window-info")
        assert agent.one("slide.body")["text"] == "a\nXYb"
        w.key("home")
        w.key("backspace")
        w.control("window-info")
        assert agent.one("slide.body")["text"] == "aXYb"
        w.key("ctrl+a")
        w.control("clipboard Première\\r\\nZweite")
        before = agent.status()
        w.key("ctrl+v")
        w.control("window-info")
        assert agent.one("slide.body")["text"] == "Première\nZweite"
        assert agent.status() == (before[0] + 1, before[1] + 1)
        w.key("ctrl+z")
        w.control("window-info")
        assert agent.one("slide.body")["text"] == "aXYb"
        assert agent.status() == (before[0] + 2, before[1])
        w.key("ctrl+a")
        w.key("ctrl+v")
        w.control("window-info")
        assert agent.one("slide.body")["text"] == "Première\nZweite"
        w.key("ctrl+a")  # preedit replaces a selection spanning both lines
        w.preedit("pre")
        image = w.screenshot("body-preedit")
        assert image.count(box, PREEDIT_BG) > 0
        r = agent.revision(body_id)
        code, preview = agent.rename("preview", body_id, r, expected)
        assert code == 0 and preview["argument"]["text"] == expected
        assert agent.rename("commit", body_id, r, expected) == (1, {"ok": False, "error": "Busy_Composing"})
        w.key("enter")
        w.text("é")
        w.control("window-info")
        assert agent.one("slide.body")["text"] == "é" and agent.revision(body_id) == r + 1
        assert agent.rename("commit", body_id, r, expected)[1]["error"] == "Stale_Revision"
        assert agent.rename("commit", body_id, r + 1, expected)[0] == 0
        assert agent.revision(8) == 1
        select_title(w, agent, 6)
        assert agent.one("slide.body")["text"] == ""
        select_title(w, agent, 8)
        assert agent.one("slide.body")["text"] == expected
        saved_body_revision = agent.revision(body_id)
        heading = agent.one(HEADLINE_ROLE)["bounds"]
        w.click(heading["x"] + 12, heading["y"] + heading["height"] / 2)
        w.key("ctrl+a")
        w.text("Quatrième")
        w.key("enter")
        w.control("window-info")
        assert agent.title(8)["text"] == "Quatrième" and agent.revision(8) == 2
        assert agent.revision(body_id) == saved_body_revision
        for role in ("deck.move_up", "deck.save"):
            assert agent.call("invoke", str(agent.one(role)["id"]), "activate")[0] == 0
        version, records = read_document_fields(path)
        assert version == 2 and [s[0] for s in records] == [5, 3, 7, 1]
        assert records[2] == (7, 8, "Quatrième", body_id, expected)
        assert w.quit() == 0
    finally:
        w.close()
    w = Window(normal, sock, capture, path)
    try:
        agent = Agent(client, sock)
        select_title(w, agent, 8)
        body = agent.one("slide.body")
        assert (body["id"], body["text"]) == (body_id, expected)
        assert w.quit() == 0
    finally:
        w.close()
    print("[multiline body] queued input, join, normalized paste/undo, preedit and driver conflicts, reorder, Save and fresh reopen passed")


def main() -> int:
    if len(sys.argv) < 5:
        print(__doc__, file=sys.stderr)
        return 2
    binary, normal, client, measure = (Path(p).resolve() for p in sys.argv[1:5])
    tmp = Path(tempfile.mkdtemp(prefix="visideck-window."))
    capture_dir = Path(sys.argv[5]).resolve() if len(sys.argv) > 5 else tmp / "capture"
    capture_dir.mkdir(parents=True, exist_ok=True)
    sock_dir = tmp / "sock"
    sock_dir.mkdir(mode=0o700)
    sock = sock_dir / "visideck.sock"
    window = None
    try:
        window = Window(binary, sock, capture_dir)
        print(f"window listening; SDL_VIDEODRIVER={os.environ.get('SDL_VIDEODRIVER', '(default)')}")
        run = Acceptance(window, Agent(client, sock), Metrics(measure))
        run.discovery()
        run.outline_clicks()
        run.canvas_clicks()
        run.caret_only()
        run.graphemes()
        run.composition()
        run.clicks_during_composition()
        window.key("ctrl+z")  # Restore "Next steps" for the original conflict reproduction.
        run.conflicting_rename()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())

        # Documents loaded before the window starts.
        for name, slides in (("ids-apart", APART), ("max-id", MAXIMUM)):
            document = tmp / f"{name}.visideck"
            write_document(document, slides)
            window = Window(binary, sock, capture_dir, document)
            HighIds(name, window, Agent(client, sock), Metrics(measure), slides).run()
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        # A deck that has grown to four slides.
        window = Window(binary, sock, capture_dir, FOUR_SLIDES)
        FourSlides(window, Agent(client, sock), Metrics(measure)).run()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        window = Window(normal, sock, capture_dir, FOUR_SLIDES)
        MoveSlide(window, Agent(client, sock), Metrics(measure)).run()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        # Save, on a copy of the fixture in a directory of its own.
        with tempfile.TemporaryDirectory() as save_dir:
            copy = Path(save_dir) / "copy — café.visideck"
            shutil.copyfile(FOUR_SLIDES, copy)
            copy.chmod(0o660)
            for step in ("edit", "reopened", "failure"):
                window = Window(normal, sock, capture_dir, copy, umask=0o077)
                saving = SaveDocument(window, Agent(client, sock), Metrics(measure))
                getattr(saving, step)(copy)
                if step != "failure":
                    code = window.quit()
                    window = None
                    assert code == 0 and not sock.exists(), (code, sock.exists())
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        check_multiline_document(normal, client, sock, capture_dir, tmp / "multiline.vdeck")
        with tempfile.TemporaryDirectory() as six_dir:
            copy = Path(six_dir) / "project update.visideck"
            shutil.copyfile(SIX_SLIDES, copy)
            for step in ("edit", "reopened"):
                window = Window(normal, sock, capture_dir, copy)
                getattr(SixSlides(window, Agent(client, sock), Metrics(measure)), step)(copy)
                code = window.quit()
                window = None
                assert code == 0 and not sock.exists(), (code, sock.exists())
        with tempfile.TemporaryDirectory() as dup_dir:
            copy = Path(dup_dir) / "project update.visideck"
            shutil.copyfile(SIX_SLIDES, copy)
            for step in ("edit", "reopened"):
                window = Window(normal, sock, capture_dir, copy)
                getattr(Duplicate(window, Agent(client, sock), Metrics(measure)), step)(copy)
                code = window.quit()
                window = None
                assert code == 0 and not sock.exists(), (code, sock.exists())
        with tempfile.TemporaryDirectory() as menu_dir:
            copy = Path(menu_dir) / "project update.visideck"
            shutil.copyfile(SIX_SLIDES, copy)
            window = Window(normal, sock, capture_dir, copy)
            CompactMenu(window, Agent(client, sock), Metrics(measure)).run(copy, capture_dir / "slide-menu-open.png")
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        window = Window(normal, sock, capture_dir)
        menu_keyboard_gaps(window, Agent(client, sock), Metrics(measure))
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        window = Window(normal, sock, capture_dir)
        SaveDocument(window, Agent(client, sock), Metrics(measure)).untitled()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        # Save As. The chooser's answer comes from a file; see SaveAs.
        with tempfile.TemporaryDirectory() as answers, tempfile.TemporaryDirectory() as docs:
            choice = Path(answers) / "chosen"
            dest = Path(docs) / "new deck — café.visideck"
            window = Window(binary, sock, capture_dir, save_as_file=choice)
            saving = SaveAs(window, Agent(client, sock), Metrics(measure), choice)
            saving.untitled(dest)
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
            window = Window(normal, sock, capture_dir, dest)
            SaveAs(window, Agent(client, sock), Metrics(measure), choice).reopened_as(dest, saving.saved, "untitled")
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        with tempfile.TemporaryDirectory() as answers, tempfile.TemporaryDirectory() as docs:
            choice = Path(answers) / "chosen"
            a, b = Path(docs) / "a.visideck", Path(docs) / "b — café.visideck"
            shutil.copyfile(FOUR_SLIDES, a)
            window = Window(binary, sock, capture_dir, a, save_as_file=choice)
            saving = SaveAs(window, Agent(client, sock), Metrics(measure), choice)
            saving.from_a_to_b(a, b, Path(docs) / "not-here" / "c.visideck")
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
            window = Window(normal, sock, capture_dir, b)
            SaveAs(window, Agent(client, sock), Metrics(measure), choice).reopened_as(b, saving.saved, "A to B")
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        # A slide added while the window is open. The built-in deck has
        # slides 1 and 3 with titles 2 and 4, so the new title is 6, the
        # ID the status line would have if it took the lowest ID no title
        # uses now. The second document's new title comes from a gap.
        add_file = tmp / "add-slide"
        normal_build_has_no_add_slide_flag(normal, binary, tmp)
        window = Window(normal, sock, capture_dir)
        AddButton(window, Agent(client, sock), Metrics(measure)).run()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        for case in ("agent_invokes", "person_clicks", "enter", "space"):
            window = Window(normal, sock, capture_dir)
            scenario = ButtonWhileComposing(window, Agent(client, sock), Metrics(measure))
            if case in ("enter", "space"):
                scenario.keyboard(case)
            else:
                getattr(scenario, case)()
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        gaps = tmp / "gaps.visideck"
        write_document(gaps, GAPS)
        for name, document, expected in (("live-add", None, 6), ("live-add-gap", gaps, 4)):
            window = Window(binary, sock, capture_dir, document, add_file)
            LiveAdd(name, window, Agent(client, sock), Metrics(measure), expected).run()
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        print("All window acceptance checks passed.")
        return 0
    finally:
        if window is not None:
            window.close()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
