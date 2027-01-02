#!/usr/bin/env python3
"""Process acceptance for the VisiDeck window.

Starts the real window, drives it with SDL events pushed through the
host's --control-stdin channel, and checks every result three ways: the
pixels of the outline row, the pixels of the canvas headline, and what a
separate dagda-client process sees over the window's socket.

    acceptance.py <visideck-acceptance> <visideck> <dagda-client> <measure> [capture-dir]

SDL_VIDEODRIVER and SDL_RENDER_DRIVER are passed through unchanged.
"""

import collections
import datetime
import hashlib
import re
import json
import math
import os
import select
import shutil
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
import zipfile
import zlib
from pathlib import Path

TITLE_ROLE = "slide.title"
HEADLINE_ROLE = "canvas.headline"
STATUS_ROLE = "deck.status"
POSITION_ROLE = "status.position"
STATUS_NOTES_ROLE = "status.notes"
SLIDE_ROLE = "canvas.slide"
NOTES_ROLE = "slide.notes"
NOTES_PLACEHOLDER_ROLE = "notes.placeholder"
TOGGLE_NOTES_ROLE = "view.toggle_notes"
EDIT = "replace_text"

SLIDE_A = "Quarterly results"
SLIDE_B = "Next steps"
# "Cafe" followed by U+0301, a combining acute accent: one grapheme, two code points.
E_ACUTE = "é"
CAFE = "Caf" + E_ACUTE + " menu"

# Colours the host paints an editable field with: VisiDeck's EDITING_COLORS.
# Since Dagda v0.3.5 the caret is the text colour, so pixels cannot tell it
# from lettering; where typing lands is checked by the text it produces.
PREEDIT_BG = (62, 78, 118)
SELECTION_BG = (58, 108, 190)
FOCUS_BORDER = (108, 178, 255)
# Context-menu target outline follows Dark tokens' accent (#238).
CONTEXT_OUTLINE = (47, 107, 224)


# Where the window looks for Omarchy's theme (native/desktop.odin). Empty
# keeps every window here on VisiDeck's own light and dark, whatever the
# desktop running the checks looks like; check_desktop_appearance points
# it at a fake theme.
OMARCHY_STATE_ENV = "VISIDECK_OMARCHY_STATE"


class Window:
    def __init__(self, binary: Path, sock: Path, capture_dir: Path, document: Path | None = None, add_file: Path | None = None, umask: int | None = None, save_as_file: Path | None = None, positional: bool = False, state_home: Path | None = None, config_home: Path | None = None, url_log_file: Path | None = None, driven_clock: bool = False, size: str | None = None, env: dict | None = None) -> None:
        self.sock = sock
        self.capture_dir = capture_dir
        self.shots = 0
        opened = [str(document)] if document and positional else (["--open", str(document)] if document else [])
        if size:
            opened += ["--size", size]
        if driven_clock:
            opened.append("--driven-clock")
        if add_file:
            opened += ["--test-add-slide", str(add_file)]
        if save_as_file:
            opened += ["--test-save-as", str(save_as_file)]
        if url_log_file:
            opened += ["--test-url-log", str(url_log_file)]
        self.add_file = add_file
        self.proc = subprocess.Popen(
            [str(binary), *opened, "--socket", str(sock), "--control-stdin"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            bufsize=0,
            env={
                **os.environ,
                "XDG_STATE_HOME": str(state_home or tempfile.mkdtemp(dir=sock.parent)),
                **({"XDG_CONFIG_HOME": str(config_home)} if config_home is not None else {}),
                **(env or {}),
            },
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

    def control_reply(self, command: str) -> str:
        self.proc.stdin.write((command + "\n").encode("utf-8"))
        self.proc.stdin.flush()
        return self.read_line(f"control {command!r}")

    def control(self, command: str) -> str:
        reply = self.control_reply(command)
        assert reply.startswith("CONTROL_OK"), f"control {command!r} failed: {reply!r}"
        return reply

    def batch(self, *commands: str) -> None:
        self.proc.stdin.write(("\n".join(commands) + "\n").encode())
        self.proc.stdin.flush()
        for command in commands:
            assert self.read_line(command).startswith("CONTROL_OK"), command

    def click(self, x: float, y: float) -> None:
        self.control(f"click {x:.2f} {y:.2f}")

    def double_click(self, x: float, y: float) -> None:
        self.control(f"double-click {x:.2f} {y:.2f}")

    def key(self, name: str, times: int = 1) -> None:
        for _ in range(times):
            self.control(f"key {name}")

    def text(self, text: str) -> None:
        self.control(f"text {text}")

    def preedit(self, text: str) -> None:
        self.control(f"preedit {text}")

    def right_click(self, x: float, y: float) -> None:
        self.control(f"right-click {x:.2f} {y:.2f}")

    def settle(self) -> None:
        """Returns once everything sent before it has been handled."""
        self.control("window-info")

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

    def elements(self, role: str = "") -> list[dict]:
        code, reply = self.call("inspect", role) if role else self.call("inspect")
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
        assert reply["edits"][:4] == [{"name": EDIT, "argument": "text"}, {"name": "set_rect", "argument": "rect"}, {"name": "set_character_style", "argument": "text"}, {"name": "set_paragraph_alignment", "argument": "text"}], reply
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
UNDO_ROLE = "deck.undo"
TOGGLE_TOOLBAR_ROLE = "view.toggle_toolbar"
# The menu each command is in. A command's role is its menu item's, which
# the host lists to a driver whether or not the menu is open.
COMMAND_MENUS = {
    **{f"edit.{cmd}": "Edit" for cmd in ("cut", "copy", "paste", "paste_plain", "find", "replace")},
    **{f"design.{theme}": "Design" for theme in ("office_light", "office_dark", "slate", "ocean", "sand")},
    "design.format_background": "Design",
    "design.slide_size": "Design",
    "insert.shapes": "Insert",
    **{f"insert.{kind}": "Insert" for kind in ("rectangle", "ellipse", "line", "picture", "text_box", "symbol",
                                                                    "header_footer", "date_time", "slide_number", "placeholder")},
    "shape.delete": "Edit", "object.duplicate": "Edit", "edit.select": "Edit", "edit.review_agents": "Edit",
    "shape.bring_forward": "Arrange", "shape.send_backward": "Arrange",
    **{f"arrange.{cmd}": "Arrange" for cmd in ("align_left_edge", "align_right_edge", "align_top",
                                                    "align_bottom", "distribute_horizontal", "distribute_vertical", "lock",
                                                    "group", "ungroup", "stack_layout", "rotate")},
    "arrange.center_on_slide": "Arrange", "arrange.middle_on_slide": "Arrange",
    "picture.fill_slide": "Arrange", "arrange.bring_to_front": "Arrange", "arrange.send_to_back": "Arrange",
    "file.new": "File",
    "file.open": "File",
    "deck.redo": "Edit",
    "deck.save": "File",
    "deck.save_as": "File",
    "file.export": "File",
    "deck.undo": "Edit",
    "view.toggle_toolbar": "View",
    "view.toggle_notes": "View",
    "view.toggle_selection_pane": "View",
    "view.layers": "View",
    "view.comments": "View",
    "insert.comment": "Insert",
    "view.zoom_in": "View",
    "view.zoom_out": "View",
    "view.zoom_fit": "View",
    "view.present": "View",
    "view.present_first": "View",
    "view.use_presenter_view": "View",
    "view.audience_display": "View",
    "view.slide_sorter": "View",
    "view.slide_master": "View",
    "view.grid_guides": "View",
    "view.ruler": "View",
    "view.snap": "View",
    "view.appearance": "View",
    "deck.add_slide": "Slide",
    "deck.duplicate_slide": "Slide",
    "deck.move_up": "Slide",
    "deck.move_down": "Slide",
    "deck.delete_slide": "Slide",
    "slide.layout": "Slide",
    "slide.reset": "Slide",
    "slide.hide": "Slide",
    "help.getting_started": "Help",
    "help.keyboard_shortcuts": "Help",
    "help.report_problem": "Help",
    "help.about": "Help",
    **{"format." + name: "Format" for name in ("bold", "italic", "underline", "align_left", "align_center", "align_right", "smaller_text", "larger_text",
                                                  "strikethrough", "highlight", "clear_formatting")},
}
# Insert > Shapes (#53), as agents name them too.
PRESET_SHAPES = ("rounded_rectangle", "triangle", "right_arrow", "left_arrow", "up_arrow", "down_arrow", "chevron", "star", "callout")
# Commands housed inside a menu-bar submenu: role -> (top-level menu, submenu trigger role).
COMMAND_SUBMENUS = {
    "deck.export_pdf": ("File", "file.export"),
    "deck.export_pptx": ("File", "file.export"),
    "deck.export_png": ("File", "file.export"),
    **{f"view.{cmd}": ("View", "view.grid_guides") for cmd in ("show_grid", "show_guides", "add_vertical_guide", "add_horizontal_guide")},
    **{f"view.appearance_{cmd}": ("View", "view.appearance") for cmd in ("system", "light", "dark")},
    **{f"design.slide_size_{size}": ("Design", "design.slide_size") for size in ("16_9", "4_3", "custom")},
    **{f"insert.{kind}": ("Insert", "insert.shapes") for kind in PRESET_SHAPES},
    **{f"view.snap_{cmd}": ("View", "view.snap") for cmd in ("objects", "slide", "guides", "grid")},
    **{f"insert.placeholder_{kind}": ("Insert", "insert.placeholder") for kind in ("title", "content", "text", "picture", "date", "footer", "slide_number")},
    **{f"format.{case}": ("Format", "format.change_case") for case in ("sentence_case", "lowercase", "uppercase", "capitalize_words")},
    **{f"format.text_{where}": ("Format", "format.vertical_alignment") for where in ("top", "middle", "bottom")},
    **{f"format.{cmd}": ("Format", "format.bullets_numbering") for cmd in ("bullets", "numbering", "increase_indent", "decrease_indent")},
    **{f"arrange.{cmd}": ("Arrange", "arrange.rotate") for cmd in ("rotate_right", "rotate_left", "flip_horizontal", "flip_vertical")},
}
# The toolbar's button for a command, which has a role of its own.
TOOLBAR_ROLES = {"deck.undo": "toolbar.undo", "deck.redo": "toolbar.redo", "deck.add_slide": "toolbar.add_slide", "view.present": "toolbar.present"}
PRESENT_ROLE = "view.present"
# An outline row's and sorter tile's menu, in its order. Every visible row/tile has these.
ROW_ROLES = (
    "outline.cut_slide",
    "outline.copy_slide",
    "outline.paste_slide",
    "outline.new_slide",
    "outline.duplicate_slide",
    "outline.delete_slide",
    "outline.layout_menu",
    "outline.reset_slide",
    "outline.hide_slide",
    "outline.move_up",
    "outline.move_down",
    "outline.present",
)
ROW_TEXTS = (
    "Cut",
    "Copy",
    "Paste",
    "New Slide",
    "Duplicate Slide",
    "Delete Slide",
    "Layout",
    "Reset Slide",
    "Hide Slide",
    "Move Up",
    "Move Down",
    "Present from This Slide",
)
WINDOW_W, WINDOW_H = 1180, 612
HOST_MENU_BAR = 32
# The host draws an unavailable menu item's text in this colour (Dark tokens #238).
DISABLED_TEXT = (116, 120, 129)


def same_box(a: dict, b: dict, tol: float = 1.0) -> bool:
    """Selection and lock frames snap to whole device pixels, so each edge
    of a frame lies within one device pixel of its object's edge."""
    def edges(r: dict) -> tuple[float, float, float, float]:
        x, y = float(r["x"]), float(r["y"])
        return x, y, x + float(r["width"]), y + float(r["height"])
    return all(abs(p - q) <= tol for p, q in zip(edges(a), edges(b)))


def box_in(b: dict, boxes: list) -> bool:
    return any(same_box(b, x) for x in boxes)


def on_screen(el: dict) -> bool:
    """Whether an element is drawn: a canvas element always is; a menu
    item only while its menu is open. The host lists a closed menu's
    items with empty bounds."""
    box = el["bounds"]
    return box["width"] > 0 and box["height"] > 0


def middle(el: dict) -> tuple[float, float]:
    box = el["bounds"]
    return box["x"] + box["width"] / 2, box["y"] + box["height"] / 2


def menu_title(agent: "Agent", text: str) -> dict:
    found = [el for el in agent.elements(MENU_TITLE_ROLE) if el["text"] == text]
    assert len(found) == 1 and on_screen(found[0]), (text, found)
    return found[0]


def open_menu(window: "Window", agent: "Agent", text: str) -> dict:
    """One click on a menu's title. Returns the title."""
    title = menu_title(agent, text)
    window.click(*middle(title))
    window.settle()
    return title


def thumbnail_title(agent, tile):
    rows = agent.elements(TITLE_ROLE)
    slot = next(i for i, row in enumerate(rows) if row["id"] == tile["id"])
    return agent.elements("thumbnail.title")[slot]


def assert_thumbnail_title(agent, image, tile, text):
    label = thumbnail_title(agent, tile)
    assert label["text"] == text and label["style"]["box"] == "none", label
    if text:
        assert any(max(p) < 170 for _, _, p in image.pixels(label["bounds"])), (label, image.path)


def open_items(agent: "Agent") -> list[dict]:
    """The items of whichever menu is open, top to bottom: none when no
    menu is."""
    items = [el for el in agent.elements() if el["role"] in COMMAND_MENUS or el["role"].replace("thumbnail.", "outline.") in ROW_ROLES or el["role"] == "file.recent"]
    return sorted((el for el in items if on_screen(el)), key=lambda el: el["bounds"]["y"])


def click_command(window: "Window", agent: "Agent", el: dict) -> None:
    """Click a command the way a person reaches it: its button on the
    toolbar, if the toolbar shows one, or else its item in its menu,
    opened from its title with a click. An item that is not available
    does nothing and leaves its menu open, so the title is clicked again
    to close it."""
    role = el["role"]
    if role in TOOLBAR_ROLES and agent.any(TOOLBAR_ROLES[role]):
        window.click(*middle(agent.one(TOOLBAR_ROLES[role])))
        window.settle()
        return
    if role in COMMAND_SUBMENUS:
        menu_name, parent_role = COMMAND_SUBMENUS[role]
        el = agent.one(role)
        title = open_menu(window, agent, menu_name)
        parent = agent.one(parent_role)
        assert on_screen(parent), f"opening {title['text']} did not show {parent_role}: {parent}"
        px, py = middle(parent)
        window.control(f"hover {px:.2f} {py:.2f}")
        window.settle()
        item = agent.one(role)
        assert item["id"] == el["id"] and on_screen(item), f"hovering {parent_role} did not show {role}: {item}"
        assert (item["kind"], item["actions"]) == (el["kind"], el["actions"]), "a submenu command is available in its menu and not outside it, or the reverse"
        window.click(*middle(item))
        window.settle()
        if not agent.any(role):
            assert agent.any("dialog.backdrop"), f"{role} disappeared without opening a modal"
            return
        if on_screen(agent.one(role)):
            assert item["kind"] == "label", "the menu stayed open after a command"
            window.click(*middle(title))
            window.settle()
            assert not on_screen(agent.one(role)), "the menu did not close"
        return
    if role not in COMMAND_MENUS:
        window.click(*middle(el))
        window.settle()
        return
    el = agent.one(role)
    title = open_menu(window, agent, COMMAND_MENUS[role])
    item = agent.one(role)
    assert item["id"] == el["id"] and on_screen(item), f"opening {title['text']} did not show {role}: {item}"
    assert item["bounds"]["x"] >= title["bounds"]["x"] and item["bounds"]["y"] >= title["bounds"]["y"] + title["bounds"]["height"], (title, item)
    assert (item["kind"], item["actions"]) == (el["kind"], el["actions"]), "a command is available in its menu and not outside it, or the reverse"
    window.click(*middle(item))
    window.settle()
    if role == "slide.layout":
        return
    if not agent.any(role):
        assert agent.any("dialog.backdrop"), f"{role} disappeared without opening a modal"
        return
    if on_screen(agent.one(role)):
        assert item["kind"] == "label", "the menu stayed open after a command"
        window.click(*middle(title))
        window.settle()
        assert not on_screen(agent.one(role)), "the menu did not close"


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
        prev = bytes(stride)
        for y in range(self.height):
            start = y * (stride + 1)
            filt = raw[start]
            src = raw[start + 1 : start + 1 + stride]
            if filt == 0:
                row = bytes(src)
            else:
                out = bytearray(stride)
                bpp = self.bpp
                for i in range(stride):
                    a = out[i - bpp] if i >= bpp else 0
                    b = prev[i]
                    c = prev[i - bpp] if i >= bpp else 0
                    if filt == 1:
                        out[i] = (src[i] + a) & 0xFF
                    elif filt == 2:
                        out[i] = (src[i] + b) & 0xFF
                    elif filt == 3:
                        out[i] = (src[i] + ((a + b) >> 1)) & 0xFF
                    elif filt == 4:
                        p = a + b - c
                        pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                        pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                        out[i] = (src[i] + pr) & 0xFF
                    else:
                        raise AssertionError(f"{path}: PNG row filter {filt} is not supported")
                row = bytes(out)
            self.rows.append(row)
            prev = row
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

    def has_glyphs(self, bounds: dict, rgb: tuple[int, int, int]) -> bool:
        """Find solid glyph pixels without scanning the rest of a large slide."""
        found = 0
        for _, _, pixel in self.pixels(bounds, inset=3):
            if pixel == rgb:
                found += 1
                if found >= 12:
                    return True
        return False

    def ink_right_edge(self, bounds: dict, dark: bool = False) -> float:
        """x of the rightmost glyph pixel, allowing for antialiasing, or -1."""
        edge = -1
        for x, _, p in self.pixels(bounds, inset=4):
            if (max(p) <= 130 if dark else min(p) >= 135) and x > edge:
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
        self.slide_px: float | None = None

    @staticmethod
    def scale(el: dict) -> float:
        return el["bounds"]["width"] / el["canvas_bounds"]["width"]

    def px(self, el: dict) -> float:
        style = el.get("style") or {}
        if style.get("font_size"):
            return float(style["font_size"]) * self.scale(el)
        if self.slide_px is not None and el.get("role") in (HEADLINE_ROLE, BODY_ROLE):
            return self.slide_px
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
        if el["role"] == TITLE_ROLE:
            self.window.click(*middle(el))
            self.window.settle()
            el = self.headline()
        self.window.click(self.metrics.boundary_x(el, prefix), self.metrics.mid_y(el))

    def expect_painted(self, image: Image, el: dict, text: str) -> None:
        """The field's glyphs end where the painter would end this exact text."""
        if el["role"] == TITLE_ROLE:
            assert_thumbnail_title(self.agent, image, el, text)
            return
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"], dark=True)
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

    # 1, continued: the same on a resized responsive window (1x chrome, no letterboxing).
    def canvas_clicks(self) -> None:
        before = self.headline()
        self.window.control("resize 940x700")
        after = self.headline()
        scale = self.metrics.scale(after)
        assert abs(scale - 1.0) < 1e-3, f"chrome should stay 1x without canvas letterboxing: {after}"
        slide = self.agent.one(SLIDE_ROLE)["bounds"]
        assert slide["width"] < 940 - 160 and slide["y"] >= HOST_MENU_BAR + 40 + 24, (before, after, slide)
        self.metrics.slide_px = max(12.0, 24.0 * slide["width"] / 824.89)
        self.click_boundary(after, "Next ")
        self.window.text("ten ")
        self.expect_title("canvas-first-click", "Next ten two big steps", 3)
        self.click_boundary(self.headline(), "Next ten")
        self.window.text(",")
        self.expect_title("canvas-second-click", "Next ten, two big steps", 4)
        print(f"[1] canvas: two clicks in the headline on resized 940x700 window (1x chrome, no letterboxing), origin x {after['bounds']['x']:.2f}")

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
        for view in (self.headline,):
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
            for colour in (PREEDIT_BG, FOCUS_BORDER, SELECTION_BG):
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
        # The caret is text-coloured since Dagda v0.3.5 and may sit just past
        # the last glyph; the bytes above already prove the text is restored.
        assert abs(restored.ink_right_edge(headline["bounds"], dark=True) - original.ink_right_edge(headline["bounds"], dark=True)) <= 4, (restored.ink_right_edge(headline["bounds"], dark=True), original.ink_right_edge(headline["bounds"], dark=True))
        print(f"[5] one commit at revision {r + 1}; the agent's commit at {r} was stale; one undo restored the title at {r + 2}")

    def conflicting_rename(self) -> None:
        for view in (self.headline,):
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
        self.window.click(*middle(row))
        image = self.window.screenshot("click-thumbnail-while-composing")
        assert image.count(headline["bounds"], PREEDIT_BG) == 0 and self.agent.status() == status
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
        if el["role"] == TITLE_ROLE:
            self.window.click(*middle(el))
            self.window.settle()
            el = self.headline()
        self.window.click(self.metrics.boundary_x(el, prefix), self.metrics.mid_y(el))

    def painted(self, image: Image, el: dict, text: str) -> None:
        if el["role"] == TITLE_ROLE:
            assert_thumbnail_title(self.agent, image, el, text)
            return
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"], dark=True)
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


FOUR_SLIDES = Path(__file__).resolve().parent.parent / "fixtures" / "four-slides-v1.vdeck"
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
        if el["role"] == TITLE_ROLE:
            assert_thumbnail_title(self.agent, image, el, text)
            return
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        if want > el["bounds"]["x"] + el["bounds"]["width"]:
            return  # wider than its field; the host does not clip, so there is no edge to find inside it
        got = image.ink_right_edge(el["bounds"], dark=True)
        assert abs(got - want) <= 4, f"{el['role']} does not paint {text!r}: ink ends at {got}, want {want:.1f} ({image.path})"

    def expect(self, name: str, selected: int, texts: dict[int, str], revisions: dict[int, int], depth: int) -> Image:
        """Four rows in presentation order, each title discoverable once under
        its own ID with one advertised edit; the headline shows the selected
        title under an ID no title uses; client, rows and pixels agree."""
        rows = self.agent.elements(TITLE_ROLE)
        assert [el["id"] for el in rows] == self.titles, f"rows are not the document's four, in order: {rows}"
        tops = [el["bounds"]["y"] for el in rows]
        assert tops == sorted(tops) and len(set(tops)) == 4, f"rows are not laid out top to bottom: {tops}"
        status = self.agent.one(POSITION_ROLE)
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
        self.window.click(*middle(row))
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
        w.click(*middle(row))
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
        self.state("move-up-once", [6, 4, 8, 2], deck_revision + 1, texts, ones, 1)
        self.available(up=True, down=True)
        self.click_middle(up)
        self.state("move-up-twice", [6, 8, 4, 2], deck_revision + 2, texts, ones, 2)
        self.available(up=True, down=True)
        assert [(el["id"], el["bounds"]) for el in self.controls()] == [(up["id"], up["bounds"]), (down["id"], down["bounds"])], "a control changed its ID or place"
        print(f"[move] slide 7 selected and moved up twice: titles top to bottom [6, 8, 4, 2] (slides [5, 7, 3, 1]); its headline is the same element {self.headline_id}; every title keeps its ID and revision 1; undo depth 2; deck revision {deck_revision} -> {deck_revision + 2}, one per move; Move Down at the last position was a label and a click and an invoke on it changed nothing")

        # Down once.
        self.click_middle(down)
        self.state("move-down", [6, 4, 8, 2], deck_revision + 3, texts, ones, 3)

        # An ordinary caret in the selected headline, then a move from a separate client.
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, "Fourth"), self.metrics.mid_y(headline))
        before = w.screenshot("four-slides-move-caret")
        box = headline["bounds"]
        assert before.count(box, FOCUS_BORDER) > 50 and before.count(box, PREEDIT_BG) == 0, f"the headline is not focused without a preedit ({before.path})"
        code, reply = agent.call("invoke", str(up["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        after = self.state("move-by-client", [6, 8, 4, 2], deck_revision + 4, texts, ones, 4)
        assert agent.one(HEADLINE_ROLE) == headline, (agent.one(HEADLINE_ROLE), headline)
        assert list(after.pixels(box)) == list(before.pixels(box)), f"the focused headline changed when the slide moved ({before.path} -> {after.path})"
        w.text("!")
        edited = {**texts, 8: "Fourth! slide"}
        image = self.state("move-then-typed", [6, 8, 4, 2], deck_revision + 5, edited, {**ones, 8: 2}, 5)
        assert image.count(box, FOCUS_BORDER) > 50, f"the headline lost the keyboard ({image.path})"
        print(f"[move] Move Down once, then with a caret after 'Fourth' in the headline a separate dagda-client invoked Move Up: order [6, 8, 4, 2], the headline pixel-identical with its caret; the next character typed landed there on title 8 ({edited[8]!r}, revision 2, one undo entry); titles 6, 4 and 2 still at revision 1")

        # To the top, where Move Up stops being a button.
        self.click_middle(up)
        self.state("move-to-top", [8, 6, 4, 2], deck_revision + 6, edited, {**ones, 8: 2}, 6)
        self.available(up=False, down=True)
        self.click_middle(up)
        time.sleep(0.2)
        code, reply = agent.call("invoke", str(up["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        self.state("move-up-at-the-top", [8, 6, 4, 2], deck_revision + 6, edited, {**ones, 8: 2}, 6)
        print(f"[move] at the first position Move Up is a label: a click and an invoke changed nothing (deck revision still {deck_revision + 6})")


SAVE_ROLE, SAVE_STATUS_ROLE = "deck.save", "deck.save_status"


def _v10_skip_bg(raw: bytes, p: int) -> int:
    kind = raw[p]
    p += 1
    if kind == 1:
        return p + 8
    if kind == 2:
        return p + 41
    assert kind == 0, kind
    return p


def _v10_skip_hf(raw: bytes, p: int) -> int:
    p += 2
    dlen, = struct.unpack_from("<H", raw, p)
    p += 2 + dlen
    flen, = struct.unpack_from("<H", raw, p)
    return p + 2 + flen


def _v10_skip_body_props(raw: bytes, p: int) -> int:
    flags = raw[p]
    p += 1
    return p + 16 if (flags & 4) else p


def _v10_skip_para_style(raw: bytes, p: int) -> int:
    mask = raw[p]
    p += 1
    if mask & 1:
        p += 1
    if mask & 2:
        bk = raw[p]
        p += 1
        if bk == 2:
            p += 4
    if mask & 4:
        p += 1
    if mask & 8:
        p += 4
    if mask & 16:
        p += 4
    if mask & 32:
        p += 2
    if mask & 64:
        p += 4
    return p


def _v10_skip_formatting(raw: bytes, p: int) -> int:
    runs, paras = struct.unpack_from("<II", raw, p)
    p += 8 + runs * 24
    for _ in range(paras):
        p += 4
        p = _v10_skip_para_style(raw, p)
    return p


def _v10_skip_ext(raw: bytes, p: int) -> int:
    blen, = struct.unpack_from("<I", raw, p)
    return p + 4 + blen


def _v10_sections(raw: bytes) -> dict[bytes, bytes]:
    sections: dict[bytes, bytes] = {}
    at, end = 16, len(raw) - 4
    while at < end:
        tag = raw[at:at + 4]
        length, = struct.unpack_from("<I", raw, at + 4)
        sections[tag] = raw[at + 8:at + 8 + length]
        at += 8 + length
    assert at == end and b"MSTR" in sections and b"SLDS" in sections
    return sections


def _v10_first_slide_objects(raw: bytes) -> list[tuple[int, int, int, tuple[int, int, int, int] | None]]:
    """(object tag, kind, flags, explicit rect or None) for each object on
    the first slide, back to front."""
    slds = _v10_sections(raw)[b"SLDS"]
    _slide, _layout_id, sflags = struct.unpack_from("<QQB", slds, 0)
    p = _v10_skip_bg(slds, 17)
    if sflags & 4:
        p = _v10_skip_hf(slds, p)
    _notes_id, nlen = struct.unpack_from("<QI", slds, p)
    p += 12 + nlen
    if sflags & 8:
        p = _v10_skip_formatting(slds, p)
    obj_count, = struct.unpack_from("<H", slds, p)
    p += 2
    objects = []
    for _ in range(obj_count):
        tag = slds[p]
        p += 1
        if tag == 0:
            _oid, pkind, pflags, _pidx = struct.unpack_from("<QBBI", slds, p)
            p += 14
            rect = None
            if pflags & 2:
                rect = struct.unpack_from("<4i", slds, p)
                p += 16
            p = _v10_skip_body_props(slds, p)
            if pflags & 8:
                p += 32
            tlen, = struct.unpack_from("<I", slds, p)
            p += 4 + tlen
            if pflags & 4:
                p = _v10_skip_formatting(slds, p)
            if pflags & 16:
                p = _v10_skip_ext(slds, p)
            objects.append((tag, pkind, pflags, rect))
        elif tag == 1:
            _oid, skind, shflags, _le = struct.unpack_from("<QBBB", slds, p)
            rect = struct.unpack_from("<4i", slds, p + 11)
            p += 51 + (32 if skind == 3 else 0)
            if shflags & 2:
                p = _v10_skip_body_props(slds, p + 2)
                tlen, = struct.unpack_from("<I", slds, p)
                p += 4 + tlen
                if shflags & 4:
                    p = _v10_skip_formatting(slds, p)
            if shflags & 8:
                p = _v10_skip_ext(slds, p)
            objects.append((tag, skind, shflags, rect))
        elif tag == 2:
            _oid, tbflags = struct.unpack_from("<QB", slds, p)
            rect = struct.unpack_from("<4i", slds, p + 9)
            p = _v10_skip_body_props(slds, p + 27)
            tlen, = struct.unpack_from("<I", slds, p)
            p += 4 + tlen
            if tbflags & 2:
                p = _v10_skip_formatting(slds, p)
            if tbflags & 4:
                p = _v10_skip_ext(slds, p)
            objects.append((tag, 0, tbflags, rect))
    return objects


def _v10_first_body_rect(raw: bytes) -> tuple[int, int, int, int]:
    for tag, kind, _flags, rect in _v10_first_slide_objects(raw):
        if tag == 0 and kind in (1, 2) and rect is not None:
            return rect
    raise AssertionError("no explicit body rect found in v10 slide 0")


def read_document_fields(path: Path) -> tuple[int, list[tuple[int, int, str, int, str]]]:
    """The format version, and (slide ID, title ID, title, body ID, body) in
    file order, checksum verified. A version 1 document has no bodies:
    its body IDs are 0 and its body texts empty."""
    raw = path.read_bytes()
    assert raw[:8] == b"VISIDECK" and zlib.crc32(raw[:-4]) == struct.unpack("<I", raw[-4:])[0], "not a valid document"
    version, count = struct.unpack_from("<II", raw, 8)
    if version == 10:
        sections = _v10_sections(raw)
        slds = sections[b"SLDS"]
        p, slides = 0, []
        for _ in range(count):
            slide, _layout_id, sflags = struct.unpack_from("<QQB", slds, p)
            p += 17
            p = _v10_skip_bg(slds, p)
            if sflags & 4:
                p = _v10_skip_hf(slds, p)
            notes_id, nlen = struct.unpack_from("<QI", slds, p)
            assert notes_id
            p += 12 + nlen
            if sflags & 8:
                p = _v10_skip_formatting(slds, p)
            obj_count, = struct.unpack_from("<H", slds, p)
            p += 2
            title, title_text, body, body_text = 0, "", 0, ""
            for _ in range(obj_count):
                tag = slds[p]
                p += 1
                if tag == 0:
                    oid, pkind, pflags, pidx = struct.unpack_from("<QBBI", slds, p)
                    p += 14
                    if pflags & 2:
                        p += 16
                    p = _v10_skip_body_props(slds, p)
                    if pflags & 8:
                        p += 32
                    tlen, = struct.unpack_from("<I", slds, p)
                    p += 4
                    text = slds[p:p + tlen].decode("utf-8")
                    p += tlen
                    if pflags & 4:
                        p = _v10_skip_formatting(slds, p)
                    if pflags & 16:
                        p = _v10_skip_ext(slds, p)
                    if pkind == 0 and (title == 0 or pidx == 0):
                        title, title_text = oid, text
                    elif pkind in (1, 2) and (body == 0 or pidx == 1):
                        body, body_text = oid, text
                elif tag == 1:
                    _oid, skind, shflags, _le = struct.unpack_from("<QBBB", slds, p)
                    p += 51
                    if skind == 3:
                        p += 32
                    if shflags & 2:
                        p += 2
                        p = _v10_skip_body_props(slds, p)
                        tlen, = struct.unpack_from("<I", slds, p)
                        p += 4 + tlen
                        if shflags & 4:
                            p = _v10_skip_formatting(slds, p)
                    if shflags & 8:
                        p = _v10_skip_ext(slds, p)
                elif tag == 2:
                    _oid, tbflags = struct.unpack_from("<QB", slds, p)
                    p += 27
                    p = _v10_skip_body_props(slds, p)
                    tlen, = struct.unpack_from("<I", slds, p)
                    p += 4 + tlen
                    if tbflags & 2:
                        p = _v10_skip_formatting(slds, p)
                    if tbflags & 4:
                        p = _v10_skip_ext(slds, p)
                else:
                    raise AssertionError(f"unknown v10 object tag {tag}")
            if sflags & 16:
                p = _v10_skip_ext(slds, p)
            slides.append((slide, title, title_text, body, body_text))
        assert p == len(slds)
        return version, slides
    assert version in (1, 2, 3, 4, 5, 6, 7, 8, 9), version
    at, slides = 16, []
    for _ in range(count):
        slide, title, size = struct.unpack_from("<QQI", raw, at)
        at += 20
        text = raw[at:at + size].decode("utf-8")
        at += size
        body, body_text = 0, ""
        if version >= 2:
            body, size = struct.unpack_from("<QI", raw, at)
            at += 12
            body_text = raw[at:at + size].decode("utf-8")
            at += size
        if version >= 3:
            notes_id, size = struct.unpack_from("<QI", raw, at + 32)
            assert notes_id
            at += 44 + size
        if version >= 5:
            at += 1  # Reset layout
        if version >= 4:
            shapes, = struct.unpack_from("<I", raw, at)
            at += 4 + (shapes & 0x3fffffff) * 74
            if shapes >> 31:
                assert version >= 7
                for _ in range(3):
                    runs, aligns = struct.unpack_from("<II", raw, at)
                    at += 8 + runs * (16 if version >= 9 else 9) + aligns * 5
            if shapes & (1 << 30):
                assert version >= 8
                at += 4 + struct.unpack_from("<I", raw, at)[0]
        slides.append((slide, title, text, body, body_text))
    asset_end = len(raw) - 4 - int(version >= 6)
    if version >= 9 and raw[-5] & 128:
        asset_end -= 4 + struct.unpack_from("<I", raw, asset_end - 4)[0]
    while version >= 4 and at < asset_end:
        size, = struct.unpack_from("<I", raw, at + 32)
        at += 36 + size
    assert at == asset_end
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
        """The status bar paints this plain left-aligned text without a box."""
        el = self.agent.one(SAVE_STATUS_ROLE)
        assert el["text"] == text, (el["text"], text)
        assert (el.get("style") or {}).get("box") == "none", el
        box = el["bounds"]
        width = self.metrics.width(el, text)
        assert width < box["width"], f"{text!r} is wider than its line"
        want = self.metrics.text_x(el) + width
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
        w.click(*middle(row))
        self.headline_id = agent.one(HEADLINE_ROLE)["id"]
        self.click_middle(agent.one(MOVE_UP_ROLE))
        self.state("save-moved", [6, 4, 8, 2], 2, texts, ones, 1)
        headline = agent.one(HEADLINE_ROLE)
        w.click(self.metrics.boundary_x(headline, "Fourth"), self.metrics.mid_y(headline))
        w.key("ctrl+a")
        w.text(self.RENAMED)
        texts[8] = self.RENAMED
        revisions = {**ones, 8: 2}
        self.state("save-renamed", [6, 4, 8, 2], 3, texts, revisions, 2)
        assert path.read_bytes() == original, "the file changed before Save"

        # Save.
        self.click_save()
        deadline = time.monotonic() + 5
        while self.save_line() != "Saved":
            assert time.monotonic() < deadline, f"the window never said it saved: {self.save_line()!r}"
            time.sleep(0.01)
        image = self.state("save-saved", [6, 4, 8, 2], 3, texts, revisions, 2)
        self.shown(image, "Saved")
        assert read_document(path) == [(5, 6, texts[6]), (3, 4, texts[4]), (7, 8, self.RENAMED), (1, 2, texts[2])], read_document(path)
        assert sorted(p.name for p in path.parent.iterdir()) == sorted([path.name, neighbour.name]), f"something was left beside the document: {list(path.parent.iterdir())}"
        assert neighbour.read_text() == "not the window's"
        assert stat.S_IMODE(path.stat().st_mode) == 0o660, f"the saved document is {stat.S_IMODE(path.stat().st_mode):o}, not 660"
        neighbour.unlink()
        # Still an ordinary session: the rename can be undone, which takes "Saved" down.
        w.key("ctrl+z")
        self.state("save-undone-after", [6, 4, 8, 2], 4, {**texts, 8: "Fourth slide"}, {**ones, 8: 3}, 1)
        assert self.save_line() == "Unsaved changes"
        print(f"[save] slide 7 moved up, title 8 renamed to {self.RENAMED!r}, one click on Save: the line under the slide reads 'Saved'; slide 7 still selected under the same headline element, deck revision 3, title revisions and undo depth 2 unchanged; the file beside the document untouched and nothing new left there; under umask 0077 the 0660 document is still 0660. Ctrl+Z afterwards still undid the rename in the window, not in the file")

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
        w.click(*middle(row))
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


SIX_SLIDES = Path(__file__).resolve().parent.parent / "fixtures" / "six-slides-v2.vdeck"

# What six-slides-v2.vdeck holds, as tests/fixtures/README.md states it:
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
            assert_thumbnail_title(self.agent, image, el, el["text"])

    def edit(self, path: Path) -> None:
        w, agent = self.window, self.agent
        assert read_document_fields(path) == (2, SIX), "the fixture is not what it is stated to hold"
        self.shows("opened", SIX, SIX[0][2])
        deck_revision, depth = agent.status()
        revisions = {title: agent.revision(title) for _, title, _, _, _ in SIX}

        # Select the sixth slide from its row.
        row = agent.title(10)
        assert row == agent.elements(TITLE_ROLE)[5], "title 10 is not the sixth row"
        w.click(*middle(row))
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
        # one history entry each, with each title revision preserved.
        assert agent.one(HEADLINE_ROLE)["id"] == headline["id"]
        assert agent.status() == (deck_revision + 4, depth + 4), agent.status()
        assert {title: agent.revision(title) for title in revisions} == revisions
        assert (agent.one(MOVE_UP_ROLE), agent.one(MOVE_DOWN_ROLE)) == ({**up}, {**down, "kind": "button", "actions": ["activate"]}), "a move control changed place or ID"

        self.click_middle(agent.one(SAVE_ROLE))
        deadline = time.monotonic() + 5
        while agent.one(SAVE_STATUS_ROLE)["text"] != "Saved":
            assert time.monotonic() < deadline, agent.one(SAVE_STATUS_ROLE)
            time.sleep(0.01)
        assert read_document_fields(path) == (10, self.MOVED), read_document_fields(path)
        assert sorted(p.name for p in path.parent.iterdir()) == [path.name]
        print("[six slides] opened the six-slide project update: six rows on screen in the stated order; the sixth slide (9, 'Next steps') selected from its row and moved with three clicks on Move Up and one on Move Down to fourth place; Save wrote slides [1, 11, 3, 9, 5, 7] with every slide, title and body ID, title and body as stated")

    def reopened(self, path: Path) -> None:
        on_disk = path.read_bytes()
        self.shows("reopened", self.MOVED, self.MOVED[0][2])
        assert self.agent.status()[1] == 0
        assert read_document_fields(path) == (10, self.MOVED) and path.read_bytes() == on_disk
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
        assert self.save_line() == "Unsaved changes" and read_document(dest)[0][2] == text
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

    def shortcut_keeps_the_caret(self, c: Path) -> None:
        """The caret at ab|cd in the headline. Ctrl+Shift+S asks for Save As
        with the keyboard still in the field: dismissed, then X typed reads
        abXcd. Answered with c, it writes c, and Y typed reads abXYcd."""
        w, agent, metrics = self.window, self.agent, self.metrics
        headline = agent.one(HEADLINE_ROLE)
        w.click(metrics.boundary_x(headline, headline["text"]), metrics.mid_y(headline))
        w.key("ctrl+a")
        w.text("abcd")
        w.settle()
        headline = agent.one(HEADLINE_ROLE)
        w.click(metrics.boundary_x(headline, "ab"), metrics.mid_y(headline))
        w.settle()
        status = agent.status()

        self.choose(None)
        w.key("ctrl+shift+s")
        w.settle()
        w.settle()  # the cancel is delivered on a later frame
        assert not c.exists() and agent.status() == status
        w.text("X")
        w.settle()
        text = agent.one(HEADLINE_ROLE)["text"]
        assert text == "abXcd", f"caret at ab|cd, Ctrl+Shift+S dismissed, X: the headline reads {text!r}, want 'abXcd'"

        self.choose(c)
        w.key("ctrl+shift+s")
        deadline = time.monotonic() + 5
        while not c.exists():
            assert time.monotonic() < deadline, "Ctrl+Shift+S did not reach Save As"
            time.sleep(0.01)
        assert any(text == "abXcd" for _, _, text in read_document(c)), read_document(c)
        w.text("Y")
        w.settle()
        text = agent.one(HEADLINE_ROLE)["text"]
        assert text == "abXYcd", f"after Ctrl+Shift+S saved, Y: the headline reads {text!r}, want 'abXYcd'"
        print(f"[save as] Ctrl+Shift+S with the caret at ab|cd: dismissed, X made 'abXcd'; answered with {c.name!r}, it wrote the deck and Y made 'abXYcd'. Focus stayed in the headline both times")

    def from_a_to_b(self, a: Path, b: Path, missing: Path) -> None:
        """Open A, Save As B, edit, Save; then a cancel and a failed Save As."""
        w, agent = self.window, self.agent
        a_bytes = a.read_bytes()
        texts = {title: text for _, title, text in FOUR}
        assert self.save_kind() == "button"
        row = agent.title(8)
        w.click(*middle(row))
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
        assert self.save_line() == "Unsaved changes" and self.deck() == before and agent.status() == status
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
        pipe = b.parent / "pipe.vdeck"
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
        if el["role"] == TITLE_ROLE:
            assert_thumbnail_title(self.agent, image, el, text)
            return
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"], dark=True)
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

        # Select the second slide, select "steps" in its headline and compose over it.
        row_b = agent.title(b)
        w.click(*middle(row_b))
        # The sheet is the selected slide’s document object and stays stable through an add.
        view_ids = {role: agent.one(role)["id"] for role in (POSITION_ROLE, SLIDE_ROLE)}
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
        # The deck: one structural change, one undo entry, the new title at the new deck revision.
        assert agent.status() == (deck_revision + 1, undo_depth + 1), agent.status()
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
        assert after.count(box, PREEDIT_BG) > 50 and after.count(box, FOCUS_BORDER) > 50
        self.painted(after, headline, "Next sute")
        for row in rows:
            for colour in (PREEDIT_BG, FOCUS_BORDER, SELECTION_BG):
                assert after.count(row["bounds"], colour) == 0, f"row {row['id']} shows editing state ({after.path})"
        print(f"[{self.name}] slide added while composing: row for title {new} appeared; headline element {headline['id']} kept its ID, focus, preedit over the selection and every pixel; deck revision {deck_revision} -> {deck_revision + 1}, undo depth {undo_depth + 1}")

        # Finish the composition, once.
        w.key("enter")
        w.text("stages")
        self.agree("composition-finished", b, "Next stages", rev[b] + 1)
        assert agent.status() == (deck_revision + 2, undo_depth + 2), agent.status()
        assert (agent.revision(a), agent.revision(new)) == (rev[a], new_revision)
        print(f"[{self.name}] composition finished once: title {b} 'Next stages' at revision {rev[b] + 1}, one undo entry; titles {a} and {new} untouched")

        # Select the new row and type in its headline.
        row_new = agent.title(new)
        w.click(*middle(row_new))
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
CAPACITY = 200
PAGE_SIZE = 12


def rects_overlap(a, b):
    return (max(a["x"], b["x"]) < min(a["x"]+a["width"], b["x"]+b["width"]) and
            max(a["y"], b["y"]) < min(a["y"]+a["height"], b["y"]+b["height"]))


def outline_fits(agent: Agent) -> None:
    """Every slide has a row that is wholly on screen, the rows run top to
    bottom without touching, the last ends above the status line, and
    the menu bar and whatever the toolbar shows are wholly on screen
    above the outline. Every command is in the frame exactly once."""
    rows = agent.elements(TITLE_ROLE)
    status = agent.one(POSITION_ROLE)
    for el in rows:
        assert el["visible_canvas_bounds"] == el["canvas_bounds"], f"a row is partly off screen: {el}"
    for i, row in enumerate(rows):
        assert all(not rects_overlap(row["bounds"], other["bounds"]) for other in rows[:i]), row
    assert rows[-1]["bounds"]["y"] + rows[-1]["bounds"]["height"] <= status["bounds"]["y"], "the outline runs into the status line"
    # The mark in the margin is beside the row of the slide on the canvas.
    mark = agent.one("outline.selected")
    beside = [el for el in rows if el["bounds"] == mark["bounds"]]
    assert len(beside) == 1 and beside[0]["text"] == agent.one(HEADLINE_ROLE)["text"], (mark, beside)
    assert mark["kind"] == "frame", mark
    top = rows[0]["bounds"]["y"]
    titles = agent.elements(MENU_TITLE_ROLE)
    assert [el["text"] for el in titles] == ["File", "Edit", "View", "Slide", "Insert", "Design", "Format", "Arrange", "Help"], titles
    for title in titles:
        assert on_screen(title) and title["bounds"]["y"] + title["bounds"]["height"] <= HOST_MENU_BAR, title
    for role in COMMAND_MENUS:
        assert len(agent.elements(role)) == 1, role
    for role in TOOLBAR_ROLES.values():
        for control in agent.any(role):
            assert control["visible_canvas_bounds"] == control["canvas_bounds"], f"a control is partly off screen: {control}"
            assert control["bounds"]["y"] >= HOST_MENU_BAR, f"a control is under the menu bar: {control}"
            assert control["bounds"]["y"] + control["bounds"]["height"] <= top, f"a control overlaps the outline: {control}"


class AddButton:
    """The Add Slide button, from two slides to four.

    The window gets mouse clicks, Ctrl+A, text and Ctrl+Z through
    --control-stdin. Everything is read by a separate dagda-client and
    in the pixels.
    """

    def __init__(self, window: Window, agent: Agent, metrics: Metrics) -> None:
        self.window, self.agent, self.metrics = window, agent, metrics

    def painted(self, image: Image, el: dict, text: str) -> None:
        if el["role"] == TITLE_ROLE:
            assert_thumbnail_title(self.agent, image, el, text)
            return
        want = self.metrics.text_x(el) + self.metrics.width(el, text)
        got = image.ink_right_edge(el["bounds"], dark=True)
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
        assert agent.status() == (deck_revision + 1, 1), agent.status()
        image = self.agree("third-slide", new, UNTITLED, revision)
        headline = agent.one(HEADLINE_ROLE)
        assert headline["id"] not in (2, 4, 6, button["id"]), headline
        assert agent.one(ADD_ROLE) == button, (agent.one(ADD_ROLE), button)
        for row in agent.elements(TITLE_ROLE):
            self.painted(image, row, row["text"])
        print(f"[add button] one click: third row for title {new} {UNTITLED!r} at revision {revision}; its slide is selected and its headline (element {headline['id']}) is on the canvas; deck revision {deck_revision + 1}, one undo entry")

        # Rename it in its headline, then undo once.
        w.click(self.metrics.boundary_x(headline, UNTITLED), self.metrics.mid_y(headline))
        w.key("ctrl+a")
        w.text("Roadmap")
        self.agree("renamed", new, "Roadmap", revision + 1)
        assert agent.status() == (deck_revision + 2, 2), agent.status()
        w.key("ctrl+z")
        self.agree("rename-undone", new, UNTITLED, revision + 2)
        assert agent.status() == (deck_revision + 3, 1), agent.status()
        assert [(i, t) for i, t, _ in self.titles()] == [(2, start[0][1]), (4, start[1][1]), (new, UNTITLED)]
        # Undo the add itself and redo it with the same title ID.
        w.key("ctrl+z")
        time.sleep(0.2)
        assert agent.status() == (deck_revision + 4, 0) and len(agent.elements(TITLE_ROLE)) == 2
        w.key("ctrl+shift+z")
        w.settle()
        assert agent.status() == (deck_revision + 5, 1) and agent.title(new)["text"] == UNTITLED
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        assert (agent.revision(2), agent.revision(4)) == (0, 0)
        print(f"[add button] typed 'Roadmap' over the new title (revision {revision + 1}, one undo entry); one Ctrl+Z put back {UNTITLED!r} at revision {revision + 2} and the slide stayed; a second Ctrl+Z removed the slide and redo restored it")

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
        assert agent.status() == (before_revision + 1, before_depth + 1)
        assert agent.one(HEADLINE_ROLE) == headline
        w.text("X")
        self.agree("driver-kept-caret", new, "abXcd", before_add[2][2] + 1)
        assert self.titles()[3] == rows[3]
        assert agent.status() == (before_revision + 2, before_depth + 2)
        still = agent.one(ADD_ROLE)
        assert still == button, (still, button)
        print(f"[add button] a separate dagda-client's invoke added the fourth slide (title {fourth}), preserving the caret at ab|cd; the control is still a button in the same place")

        # Fill the first outline page. Each click adds
        # one row, selects it, and leaves every earlier row where it was.
        for count in range(5, PAGE_SIZE + 1):
            earlier = agent.elements(TITLE_ROLE)
            self.click_middle(agent.one(ADD_ROLE))
            self.wait_rows(count)
            rows = agent.elements(TITLE_ROLE)
            assert [(r["id"], r["text"]) for r in rows[:-1]] == [(r["id"], r["text"]) for r in earlier]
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
        w.click(*middle(rows[0]))
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == rows[0]["text"]
        w.click(*middle(last))
        w.settle()
        w.click(*middle(agent.one(HEADLINE_ROLE)))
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
        print(f"[add button] the deck holds {PAGE_SIZE} slides, every row inside the window above the status line; the twelfth row was selected, renamed 'Twelfth' and moved up twice with the Move Up button: titles {moved}")

    def check_full_add(self, button: dict) -> None:
        w, agent = self.window, self.agent
        full = agent.one(ADD_ROLE)
        assert full["id"] == button["id"], full
        assert full["kind"] == "label" and full["text"] == "Add Slide" and full["actions"] == [], full
        toolbar = agent.one(TOOLBAR_ROLES[ADD_ROLE])
        assert (toolbar["kind"], toolbar["text"], toolbar["actions"], toolbar.get("disabled")) == ("button", "Deck is full", [], True), toolbar

        # Full: neither a click nor an invoke changes anything.
        before = (self.titles(), agent.status(), agent.one(HEADLINE_ROLE))
        self.click_middle(full)
        self.click_middle(full)
        time.sleep(0.3)
        code, reply = agent.call("invoke", str(full["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        assert (self.titles(), agent.status(), agent.one(HEADLINE_ROLE)) == before, "activating the full deck's control changed something"
        assert len(agent.elements(TITLE_ROLE)) == (CAPACITY - 1) % PAGE_SIZE + 1
        image = w.screenshot("add-button-full")
        assert image.ink_right_edge(toolbar["bounds"]) > toolbar["bounds"]["x"], f"the full deck's control is not painted ({image.path})"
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
        w.click(*middle(row))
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
        assert agent.status() == (deck_revision + 1, undo_depth + 1), agent.status()
        # The person is where they were: same slide, same element, same pixels.
        assert agent.one(HEADLINE_ROLE) == headline, (agent.one(HEADLINE_ROLE), headline)
        box = headline["bounds"]
        assert list(after.pixels(box)) == list(before.pixels(box)), f"the composing headline changed ({before.path} -> {after.path})"
        assert after.count(box, PREEDIT_BG) > 50 and after.count(box, FOCUS_BORDER) > 50
        self.painted(after, agent.title(6), UNTITLED)
        # Finish. Enter is the input method's; the text is what it commits.
        w.key("enter")
        w.text("stages")
        self.agree("agent-add-composition-finished", 4, "Next stages", 1)
        time.sleep(0.2)
        assert self.titles() == [(2, "Quarterly results", 0), (4, "Next stages", 1), (6, UNTITLED, deck_revision + 1)], self.titles()
        assert agent.status() == (deck_revision + 2, undo_depth + 2), agent.status()
        print(f"[composing, agent adds] a separate dagda-client invoked Add Slide: one slide (title 6 {UNTITLED!r}); the person stayed on their slide, headline element {headline['id']} pixel-identical with focus and preedit over the selection; the composition then landed once on title 4 ('Next stages', revision 1, one undo entry) and title 6 still reads {UNTITLED!r}")

    def person_clicks(self) -> None:
        w, agent = self.window, self.agent
        headline, _, (deck_revision, undo_depth) = self.compose("person-add")
        button = agent.one(ADD_ROLE)
        self.click_middle(button)
        self.wait_rows(3)
        want = [(2, "Quarterly results", 0), (4, "Next steps", 0), (6, UNTITLED, deck_revision + 1)]
        assert self.titles() == want, self.titles()
        assert agent.status() == (deck_revision + 1, undo_depth + 1), agent.status()
        # The creator is on the new slide. The old headline is gone from the canvas.
        new_headline = agent.one(HEADLINE_ROLE)
        assert new_headline["text"] == UNTITLED and new_headline["id"] != headline["id"], new_headline
        image = w.screenshot("person-add-slide-added")
        box = new_headline["bounds"]
        self.painted(image, new_headline, UNTITLED)
        for colour in (PREEDIT_BG, SELECTION_BG, FOCUS_BORDER):
            assert image.count(box, colour) == 0, f"the new headline shows editing state ({image.path})"
        # The input method's commit arrives after the click. It has nowhere to land.
        w.text("stages")
        time.sleep(0.3)
        assert self.titles() == want, f"the old composition's text landed somewhere: {self.titles()}"
        assert agent.status() == (deck_revision + 1, undo_depth + 1), agent.status()
        assert agent.one(HEADLINE_ROLE)["text"] == UNTITLED
        # Back on the original slide: the committed title, no preedit, and the add in history.
        row = agent.title(4)
        w.click(*middle(row))
        back = agent.one(HEADLINE_ROLE)
        assert back["id"] == headline["id"] and back["text"] == "Next steps", back
        image = w.screenshot("person-add-back-on-original")
        self.painted(image, back, "Next steps")
        assert image.count(back["bounds"], PREEDIT_BG) == 0, f"the old preedit is still painted ({image.path})"
        print(f"[composing, person clicks] one click on Add Slide: one slide (title 6 {UNTITLED!r}), selected, its headline without focus or preedit; the host dropped the old preedit when the press landed outside the field; a late commit of 'stages' changed no title, revision or undo depth; title 4 still reads 'Next steps' at revision 0")

    def keyboard(self, key: str) -> None:
        w, agent = self.window, self.agent
        deck_revision, undo_depth = agent.status()
        # Traverse backward through status Notes, status Zoom, and toolbar Present group to Add Slide group.
        assert [(agent.one(role)["kind"], bool(agent.one(role).get("disabled"))) for role in TOOLBAR_ROLES.values()] == [
            ("button", True), ("button", True), ("button", False), ("button", False)
        ]
        w.key("shift+tab", 4)
        w.key(key)
        self.wait_rows(3)
        assert self.titles() == [(2, "Quarterly results", 0), (4, "Next steps", 0), (6, UNTITLED, deck_revision + 1)], self.titles()
        assert agent.status() == (deck_revision + 1, undo_depth + 1), agent.status()
        assert agent.one(HEADLINE_ROLE)["text"] == UNTITLED
        # Clicking a row still selects its slide.
        row = agent.title(2)
        w.click(*middle(row))
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"
        assert self.titles()[2] == (6, UNTITLED, deck_revision + 1) and agent.status() == (deck_revision + 1, undo_depth + 1)
        print(f"[keyboard] Shift+Tab to the button and one {key}: one slide (title 6 {UNTITLED!r}), selected; clicking a row afterwards selects that row's slide as before")


DUPLICATE_ROLE = "deck.duplicate_slide"
DELETE_ROLE = "deck.delete_slide"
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
        return next(i for i, el in enumerate(self.agent.elements(TITLE_ROLE)) if el["bounds"] == mark["bounds"])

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
        assert agent.status() == (deck_revision + 1, depth + 1), agent.status()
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
        print(f"[duplicate] one click on Duplicate with slide {source_slide} selected: seven rows, the copy (title {copy_title}, body {copy_body}) third, right after its source, selected, its title {title_text!r} and its two-line body byte for byte the source's; deck revision {deck_revision} -> {deck_revision + 1}, undo depth {depth + 1}, no other field's revision moved")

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
        assert agent.status() == (deck_revision + 1, depth + 1), agent.status()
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
        assert agent.status() == (deck_revision + 2, depth + 2), agent.status()
        outline_fits(agent)
        print(f"[duplicate] a separate dagda-client invoked Duplicate while the person was composing in slide {slide}'s headline: the copy (title {driver_title}) is right after it with the committed title {text!r}; the person stayed on slide {slide}, headline element {headline['id']} pixel-identical with focus and preedit, body element unchanged; the composition then finished once as {self.COMPOSED!r} in the original only")

        self.click_middle(agent.one("deck.save"))
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Saved":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        assert read_document_fields(path) == (10, self.saved()), read_document_fields(path)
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

        # Fill the first page with the visible Duplicate control.
        self.select(saved[2][1])
        for count in range(len(saved) + 1, PAGE_SIZE + 1):
            self.click_middle(agent.one(DUPLICATE_ROLE))
            self.wait_rows(count)
            assert self.marked_row() == count - 6, self.marked_row()
            outline_fits(agent)
        rows = self.rows()
        assert [r[1] for r in rows[2:7]] == [self.COPY_TITLE.encode()] * 5, rows
        assert sorted(r[0] for r in rows[3:7]) == [18, 20, 22, 24], rows
    def check_full_duplicate(self, path: Path) -> None:
        w, agent = self.window, self.agent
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
        assert image.count(item["bounds"], DISABLED_TEXT) > 10, f"the full deck's Duplicate is not painted as unavailable ({image.path})"
        w.click(*middle(title))
        w.settle()
        assert not on_screen(agent.one(DUPLICATE_ROLE)), "the Slide menu did not close"
        print(f"[duplicate] at {CAPACITY} the control is a label with no action: two clicks and an invoke (Unsupported_Action) changed nothing")


class CompactMenu(Duplicate):
    """The Compact layout on a copy of the six-slide project update, in
    the normal executable: the host's menu bar (File, Edit, View, Slide)
    by mouse and keyboard, the toolbar, Show and Hide Toolbar, and the
    menu on each outline row, with the caret and an input method's
    composition where the person left them.

    The window gets mouse clicks, right clicks, keys, text and preedit
    through --control-stdin. Some activations are a separate
    dagda-client's invoke. Everything is read by that client and in the
    pixels.
    """

    def row_popup(self) -> list[dict]:
        """The open row menu's items, top to bottom, or none."""
        return [el for el in open_items(self.agent) if el["role"] in ROW_ROLES]

    def closed(self) -> bool:
        return open_items(self.agent) == []

    def order(self) -> list[int]:
        return [el["id"] for el in self.agent.elements(TITLE_ROLE)]

    def right_click_row(self, title: int) -> dict:
        """A right click on a row, a little way into it. Returns the row."""
        row = self.agent.title(title)
        box = row["bounds"]
        self.window.right_click(box["x"] + 40, box["y"] + box["height"] / 2)
        self.window.settle()
        return row

    def body(self) -> str:
        return self.agent.one(BODY_ROLE)["text"]

    def caret_in_body(self, text: str, before: int) -> None:
        """Make the slide on the canvas's body read text, with the caret
        after its first `before` characters."""
        w = self.window
        body = self.agent.one(BODY_ROLE)
        w.click(body["bounds"]["x"] + 8, body["bounds"]["y"] + 12)
        w.key("ctrl+a")
        w.text(text)
        w.key("ctrl+a")
        w.key("left")
        w.key("right", before)
        w.settle()
        assert self.body() == text, self.body()

    def expect_popup(self, row: dict, kinds: tuple[str, ...]) -> list[dict]:
        """The row's menu is open beside it, inside the window, with the
        items enabled or disabled as specified by kinds."""
        items = self.row_popup()
        assert [(el["role"], el["text"]) for el in items] == list(zip(ROW_ROLES, ROW_TEXTS)), items
        assert tuple(el["kind"] for el in items) == kinds, [(el["text"], el["kind"]) for el in items]
        for el in items:
            box = el["bounds"]
            assert box["x"] >= 0 and box["y"] >= 0 and box["x"] + box["width"] <= WINDOW_W and box["y"] + box["height"] <= WINDOW_H, el
        top = items[0]["bounds"]["y"]
        assert top <= row["bounds"]["y"] + row["bounds"]["height"] + 8, (row, items[0])
        assert open_items(self.agent) == items, "another menu is open as well"
        return items

    def run(self, path: Path, capture_dir: Path) -> None:
        w, agent = self.window, self.agent

        # Closed: the host's menu bar, a toolbar of three, and nothing else.
        outline_fits(agent)
        assert self.closed()
        titles = agent.elements(MENU_TITLE_ROLE)
        toolbar = [agent.one(role) for role in TOOLBAR_ROLES.values()]
        assert [(el["kind"], el["text"], bool(el.get("disabled"))) for el in toolbar] == [
            ("button", "Undo", True), ("button", "Redo", True), ("button", "Add Slide", False), ("button", "Present", False)
        ], toolbar
        for role in COMMAND_MENUS:
            (item,) = agent.elements(role)
            assert not on_screen(item), item
        buttons = [el for el in agent.elements() if el["kind"] == "button" and not el.get("disabled") and el["visible_canvas_bounds"] is not None and el["role"] != "thumbnail.number"]
        assert sorted(el["role"] for el in buttons) == sorted(["toolbar.add_slide", "toolbar.layout", "toolbar.present", "split.rail", STATUS_NOTES_ROLE, "status.zoom"]), buttons
        image = w.screenshot("compact-closed")
        for el in titles + toolbar:
            assert image.ink_right_edge(el["bounds"]) > el["bounds"]["x"] + 4 or el["kind"] == "label" or el.get("disabled"), f"{el['text']!r} is not painted ({image.path})"
        for el in titles:
            assert image.ink_right_edge(el["bounds"]) > el["bounds"]["x"] + 4, f"menu title {el['text']!r} is not painted ({image.path})"
        print("[compact] closed: the host's menu bar over a grouped toolbar of Undo, Redo, Add Slide (+ Layout) and primary Present; every command is listed once by its role with its menu closed; no Save on toolbar and no duplicate Present in status bar")

        # From the first title, reverse traversal reaches the toolbar without
        # entering the body, where Tab and Shift+Tab now change indentation.
        deck_revision, depth = agent.status()
        w.click(*middle(agent.elements("thumbnail.number")[0]))
        w.key("shift+tab", 4)
        w.key("enter")
        self.wait_rows(7)
        assert agent.status() == (deck_revision + 1, depth + 1) and agent.one(HEADLINE_ROLE)["text"] == UNTITLED
        print("[compact] keyboard: four Shift+Tabs reached Add Slide's toolbar group and Enter added a slide; the menus and their items are not Tab stops")

        # The Slide menu by mouse, with Risks selected.
        self.select(12)
        deck_revision, depth = agent.status()
        title = open_menu(w, agent, "Slide")
        items = open_items(agent)
        assert [(el["text"], el["kind"], el["role"]) for el in items] == [
            ("Add Slide", "button", ADD_ROLE),
            ("Duplicate", "button", DUPLICATE_ROLE),
            ("Move Up", "button", MOVE_UP_ROLE),
            ("Move Down", "button", MOVE_DOWN_ROLE),
            ("Delete Slide", "button", DELETE_ROLE),
            ("Layout", "button", "slide.layout"),
            ("Reset Slide", "button", "slide.reset"),
            ("Hide Slide", "button", "slide.hide"),
        ], items
        below = title["bounds"]["y"] + title["bounds"]["height"]
        for el in items:
            assert el["bounds"]["x"] >= title["bounds"]["x"] - 2 and el["bounds"]["y"] >= below, (title, el)
            below = el["bounds"]["y"] + el["bounds"]["height"]
        assert any(r["bounds"]["y"] < below for r in agent.elements(TITLE_ROLE)), "the menu does not reach over the outline"
        image = w.screenshot("compact-slide-menu")
        for el in items:
            if el["kind"] == "label":
                assert image.count(el["bounds"], DISABLED_TEXT) > 10, f"{el['text']!r} is not painted unavailable ({image.path})"
            else:
                assert image.ink_right_edge(el["bounds"]) > el["bounds"]["x"] + 8, f"{el['text']!r} is not painted ({image.path})"
        shutil.copyfile(image.path, capture_dir / "slide-menu-open.png")
        assert agent.status() == (deck_revision, depth)
        w.click(*middle(items[1]))
        w.settle()
        self.wait_rows(8)
        assert self.closed(), "the menu stayed open after Duplicate"
        assert agent.status() == (deck_revision + 1, depth + 1)
        rows = self.order()
        source = rows.index(12)
        copy = rows[source + 1]
        assert agent.title(copy)["text"] == "Risks" and self.marked_row() == source + 1, (rows, self.marked_row())
        print(f"[compact] one click on Slide opened Add Slide, Duplicate, Move Up and Move Down under the title, over the toolbar and outline; one click on Duplicate put the copy (title {copy}) right after Risks and selected it; deck revision {deck_revision} -> {deck_revision + 1}")

        # The keyboard: F10, Right and Left, Escape, Alt+letter, Enter.
        # A is Progress. The caret is left at ab|cd in its body.
        a_title = 4
        self.select(a_title)
        self.caret_in_body("abcd", 2)
        deck_revision, depth = agent.status()
        w.key("f10")
        w.settle()
        assert [el["role"] for el in open_items(agent)] == ["file.new", "file.open", "deck.save", "deck.save_as", "file.export", "file.recent"], open_items(agent)
        w.key("right", 3)
        w.settle()
        assert [el["role"] for el in open_items(agent)] == [ADD_ROLE, DUPLICATE_ROLE, MOVE_UP_ROLE, MOVE_DOWN_ROLE, DELETE_ROLE, "slide.layout", "slide.reset", "slide.hide"]
        w.key("left", 2)
        w.settle()
        assert [el["role"] for el in open_items(agent)] == [UNDO_ROLE, "deck.redo", "edit.cut", "edit.copy", "edit.paste", "edit.paste_plain", "shape.delete", "object.duplicate", "edit.select", "edit.find", "edit.replace", "edit.review_agents"]
        w.key("escape")
        w.settle()
        assert self.closed()
        w.text("X")
        w.settle()
        assert self.body() == "abXcd", f"typing after Escape: {self.body()!r}"
        print("[compact] keyboard: with the caret at ab|cd in Progress's body, F10 opened File, Right three times opened Slide, Left twice opened Edit, Escape closed it, and X made the body 'abXcd'")

        row_y = agent.elements(TITLE_ROLE)[0]["canvas_bounds"]["y"]
        w.key("alt+v")
        w.settle()
        toggle, notes_item, sel_pane_item, layers_item, comments_item, zoom_in, zoom_out, zoom_fit, present, first, use_presenter, audience, sorter, master, ruler, snap, grid, appearance = open_items(agent)
        assert (ruler["role"], ruler["text"]) == ("view.ruler", "Ruler"), ruler
        assert (snap["role"], snap["text"], bool(snap.get("submenu"))) == ("view.snap", "Snap While Dragging", True), snap
        assert (appearance["role"], appearance["text"], bool(appearance.get("submenu"))) == ("view.appearance", "Appearance", True), appearance
        assert (master["role"], master["text"]) == ("view.slide_master", "Slide Master"), master
        assert (audience["role"], audience["text"], bool(audience.get("submenu"))) == ("view.audience_display", "Audience Display", True), audience
        assert (use_presenter["role"], use_presenter["text"]) == ("view.use_presenter_view", "Use Presenter View"), use_presenter
        assert (grid["role"], grid["text"], bool(grid.get("submenu"))) == ("view.grid_guides", "Grid and Guides", True), grid
        assert (zoom_in["role"], zoom_in["text"]) == ("view.zoom_in", "Zoom In"), zoom_in
        assert (zoom_out["role"], zoom_out["text"]) == ("view.zoom_out", "Zoom Out"), zoom_out
        assert (zoom_fit["role"], zoom_fit["text"]) == ("view.zoom_fit", "Fit Slide"), zoom_fit
        assert (first["role"], first["text"]) == ("view.present_first", "Present from First Slide")
        assert (toggle["role"], toggle["text"], toggle["kind"]) == (TOGGLE_TOOLBAR_ROLE, "Hide Toolbar", "button"), toggle
        assert (notes_item["role"], notes_item["text"], notes_item["kind"]) == (TOGGLE_NOTES_ROLE, "Notes", "button"), notes_item
        assert (sel_pane_item["role"], sel_pane_item["text"], sel_pane_item["kind"]) == ("view.toggle_selection_pane", "Selection Pane", "button"), sel_pane_item
        assert (layers_item["role"], layers_item["text"], layers_item["kind"]) == ("view.layers", "Layers", "button"), layers_item
        assert (comments_item["role"], comments_item["text"]) == ("view.comments", "Comments…"), comments_item
        assert (present["role"], present["text"]) == (PRESENT_ROLE, "Present"), present
        w.key("enter")
        w.settle()
        assert self.closed() and not any(agent.any(role) for role in TOOLBAR_ROLES.values()), "the toolbar is still there"
        lifted = agent.elements(TITLE_ROLE)[0]["canvas_bounds"]["y"]
        assert lifted < row_y, "the outline did not move up into the toolbar's room"
        outline_fits(agent)
        w.screenshot("compact-toolbar-hidden")
        # Enter ran the item and gave the keyboard back to the body.
        w.text("Y")
        w.settle()
        assert self.body() == "abXYcd", self.body()
        w.key("f10")
        w.key("left", len(titles) - 2)
        w.settle()
        toggle, *_ = open_items(agent)
        assert toggle["text"] == "Show Toolbar", toggle
        w.key("enter")
        w.settle()
        assert [el["text"] for el in (agent.one(role) for role in TOOLBAR_ROLES.values())] == ["Undo", "Redo", "Add Slide", "Present"]
        assert agent.elements(TITLE_ROLE)[0]["canvas_bounds"]["y"] == row_y
        assert agent.status() == (deck_revision + 2, depth + 2), agent.status()
        print(f"[compact] keyboard: Alt+V opened View on Hide Toolbar and Enter hid the toolbar (the outline moved up {row_y - lifted:g}); Y then went into the body; F10, Left to View and Enter on Show Toolbar put it back. Body 'abXYcd', two edits, no other change")

        # A row's menu over B while A's body has the caret.
        b_title = 6
        a_headline, a_body_id, _ = self.on_slide()
        before_b = agent.title(b_title)
        deck_revision, depth = agent.status()
        row = self.right_click_row(b_title)
        items = self.expect_popup(row, ("button", "button", "label", "button", "button", "button", "button", "button", "button", "button", "button", "button"))
        assert self.on_slide()[:2] == (a_headline, a_body_id) and agent.one(HEADLINE_ROLE)["text"] == "Progress", "the right click changed the slide on the canvas"
        image = w.screenshot("compact-row-menu")
        for el in items:
            if el["kind"] == "label":
                assert image.count(el["bounds"], DISABLED_TEXT) > 10, f"{el['text']!r} is not painted unavailable ({image.path})"
            else:
                assert image.ink_right_edge(el["bounds"]) > el["bounds"]["x"] + 8, f"{el['text']!r} is not painted ({image.path})"
        shutil.copyfile(image.path, capture_dir / "row-menu-open.png")
        w.key("escape")
        w.settle()
        assert self.closed()
        w.text("Z")
        w.settle()
        assert self.body() == "abXYZcd" and agent.title(b_title) == before_b, (self.body(), agent.title(b_title))
        assert agent.status() == (deck_revision + 1, depth + 1)
        print("[compact] row menu: a right click on Schedule's row opened Duplicate Slide, Move Up and Move Down beside it; Progress stayed on the canvas; Escape closed it and Z went into Progress's body at the caret ('abXYZcd'); Schedule is unchanged")

        # Input method, first ordering: preedit, open B's menu, Escape,
        # then the final text.
        deck_revision, depth = agent.status()
        w.preedit("é")
        self.right_click_row(b_title)
        assert self.row_popup(), "the row menu did not open over a composition"
        w.key("escape")
        w.settle()
        assert self.closed() and agent.status() == (deck_revision, depth), "dismissing the menu ended the composition"
        w.text("é")
        w.settle()
        assert self.body() == "abXYZécd", self.body()
        assert agent.status() == (deck_revision + 1, depth + 1), agent.status()
        # Second ordering: the final text arrives while B's menu is open.
        w.preedit("ü")
        self.right_click_row(b_title)
        assert self.row_popup()
        w.text("ü")
        w.settle()
        assert self.body() == "abXYZéücd", self.body()
        assert agent.status() == (deck_revision + 2, depth + 2), agent.status()
        assert self.row_popup(), "the composition's commit closed the menu"
        w.key("escape")
        w.text("|")
        w.settle()
        assert self.body() == "abXYZéü|cd" and agent.title(b_title) == before_b, (self.body(), agent.title(b_title))
        assert agent.status() == (deck_revision + 3, depth + 3), agent.status()
        print("[compact] input method: a preedit in Progress's body survived a right click on Schedule and Escape, and its final text committed once to the body; a second preedit's final text, arriving while Schedule's menu was open, committed once to the body and left the menu open; after Escape the caret was after it ('abXYZéü|cd'). One revision per commit")

        # Move B with its own menu, from the keyboard: Down through the
        # enabled items (skipping disabled Paste) to Move Down, then Enter.
        # Local activation selects B first and moves it one place down.
        order = self.order()
        deck_revision, depth = agent.status()
        self.right_click_row(b_title)
        w.key("down", 10)
        w.key("enter")
        w.settle()
        i = order.index(b_title)
        want = order[:i] + [order[i + 1], b_title] + order[i + 2:]
        assert self.order() == want, (self.order(), want)
        assert self.closed() and agent.status() == (deck_revision + 1, depth + 1)
        assert agent.one(HEADLINE_ROLE)["text"] == "Schedule"
        # Return selection to Progress and verify typing still lands in its body.
        self.select(a_title)
        self.caret_in_body("abXYZéü|!cd", 9)
        print("[compact] row menu by keyboard: Down ten times and Enter selected Schedule and moved it one place down, one deck revision")

        # Someone else reorders the deck while B's menu is open: Move Up
        # still acts on B, where it is when chosen, selecting B first.
        deck_revision, depth = agent.status()
        self.right_click_row(b_title)
        assert self.row_popup()
        code, reply = agent.call("invoke", str(agent.one(MOVE_UP_ROLE)["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        w.settle()
        assert self.row_popup(), "a driver's move closed the person's menu"
        order = self.order()
        up = [el for el in self.row_popup() if el["role"] == "outline.move_up"][0]
        w.click(*middle(up))
        w.settle()
        i = order.index(b_title)
        want = order[: i - 1] + [b_title, order[i - 1]] + order[i + 1 :]
        assert self.order() == want, (self.order(), want)
        assert agent.status() == (deck_revision + 2, depth + 2) and agent.one(HEADLINE_ROLE)["text"] == "Schedule"
        self.select(a_title)
        a_headline, a_body_id, _ = self.on_slide()
        print("[compact] a driver moved Progress up while Schedule's menu was open; the menu stayed open, and its Move Up then selected and moved Schedule from where it was by then")

        # A driver duplicates A while B's menu is open: one copy of A,
        # right after A; A stays selected; B's menu stays B's.
        deck_revision, depth = agent.status()
        count = len(self.order())
        self.right_click_row(b_title)
        popup = self.row_popup()
        assert popup
        code, reply = agent.call("invoke", str(agent.one(DUPLICATE_ROLE)["id"]), "activate")
        assert code == 0 and reply["ok"] is True, reply
        self.wait_rows(count + 1)
        time.sleep(0.2)
        order = self.order()
        assert len(order) == count + 1, order
        a_at = order.index(a_title)
        a_copy = order[a_at + 1]
        assert agent.title(a_copy)["text"] == "Progress", agent.title(a_copy)
        assert [agent.title(t)["text"] for t in order].count("Progress") == 2, "not exactly one copy of Progress"
        assert agent.status() == (deck_revision + 1, depth + 1), agent.status()
        assert agent.one(HEADLINE_ROLE)["text"] == "Progress" and self.on_slide()[1] == a_body_id
        assert self.row_popup() == popup, "a driver's activation moved or closed the person's menu"
        # The menu is still Schedule's: its Duplicate Slide copies Schedule.
        dup_item = next(el for el in popup if el["role"] == "outline.duplicate_slide")
        w.click(*middle(dup_item))
        w.settle()
        self.wait_rows(count + 2)
        order = self.order()
        b_copy = order[order.index(b_title) + 1]
        assert agent.title(b_copy)["text"] == "Schedule" and agent.one(HEADLINE_ROLE)["text"] == "Schedule", (agent.title(b_copy), agent.one(HEADLINE_ROLE))
        assert self.marked_row() == order.index(b_copy)
        assert self.on_slide()[2] == SIX[3][4].encode(), self.on_slide()
        assert agent.status() == (deck_revision + 2, depth + 2)
        print(f"[compact] a separate dagda-client invoked Duplicate while Schedule's menu was open: one copy of Progress (title {a_copy}) right after it, Progress still selected and on the canvas, one deck revision, the menu still open where it was; its Duplicate Slide then copied Schedule (title {b_copy}) right after it and selected the copy, with Schedule's body")

        # Shift+F10 on the focused first row, arrows past the disabled Move
        # Up, Escape, and the caret where it was.
        first = self.order()[0]
        row = agent.title(first)
        text = row["text"]
        # Tab backwards from the headline through the enabled page controls
        # and the numbered thumbnails to focus the first slide number.
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.key("shift+tab", len(self.order()))
        w.key("shift+f10")
        w.settle()
        items = open_items(agent)
        assert [el["text"] for el in items] == list(ROW_TEXTS), items
        assert [el["kind"] for el in items] == [
            "button", "button", "label", "button", "button", "button",
            "button", "button", "button", "label", "button", "button",
        ], [el["kind"] for el in items]
        deck_revision, depth = agent.status()
        w.key("down")
        w.key("up")
        w.key("escape")
        w.settle()
        assert self.closed() and agent.status() == (deck_revision, depth)
        w.text("!")
        w.settle()
        assert agent.title(first)["text"] == text, "typing on a focused thumbnail edited the slide"
        print("[compact] Shift+F10 on the focused first row opened its menu beside it, Paste and Move Up unavailable; Escape closed it and typing left the title alone")

        # The last row: Move Down is unavailable, and the menu opens inside
        # the window however near the bottom it is.
        last = self.order()[-1]
        row = agent.title(last)
        w.right_click(row["bounds"]["x"] + 40, row["bounds"]["y"] + row["bounds"]["height"] - 2)
        w.settle()
        self.expect_popup(row, ("button", "button", "label", "button", "button", "button", "button", "button", "button", "button", "label", "button"))
        w.key("escape")

    def check_capacity(self, path: Path) -> None:
        # Open a 199-slide document and add the 200th through the toolbar.
        w, agent = self.window, self.agent
        button = agent.one(ADD_ROLE)
        click_command(w, agent, button)
        w.settle()
        assert self.order()[-1] == 2 * CAPACITY
        assert self.marked_row() == (CAPACITY - 1) % PAGE_SIZE
        self.check_full_add(button)
        self.check_full_duplicate(path)
        assert agent.one(TOOLBAR_ROLES[ADD_ROLE])["text"] == "Deck is full"
        row = self.right_click_row(self.order()[3])
        items = self.expect_popup(
            row,
            ("button", "button", "label", "label", "label", "button", "button", "button", "button", "button", "button", "button"),
        )
        dup = next(el for el in items if el["role"] == "outline.duplicate_slide")
        before = (self.order(), agent.status(), agent.one(HEADLINE_ROLE))
        w.click(*middle(dup))
        w.key("enter")
        w.settle()
        code, reply = agent.call("invoke", str(dup["id"]), "activate")
        assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply
        assert (self.order(), agent.status(), agent.one(HEADLINE_ROLE)) == before, "an unavailable Duplicate Slide changed something"
        assert self.row_popup(), "a click on an unavailable item closed the menu"
        image = w.screenshot("compact-row-menu-full")
        assert image.count(dup["bounds"], DISABLED_TEXT) > 10, f"Duplicate Slide is not drawn unavailable ({image.path})"
        w.key("escape")
        w.settle()
        assert self.closed()
        print(f"[compact] the last row's menu opened inside the window with Move Down unavailable; at {CAPACITY} slides Duplicate Slide is drawn unavailable, and a click, Enter and a driver's invoke (Unsupported_Action) changed nothing")


def check_fifty_slides(window: Window, agent: Agent) -> None:
    def page(first: int, last: int, selected: int) -> None:
        rows = agent.elements(TITLE_ROLE)
        assert [el["id"] for el in rows] == list(range(2 * first, 2 * last + 1, 2))
        assert agent.one(HEADLINE_ROLE)["text"] == f"Slide {selected}"
        mark = agent.one("outline.selected")
        assert mark["bounds"]["y"] == agent.title(2 * selected)["bounds"]["y"]
        assert agent.one("outline.page_up")["kind"] == ("label" if first == 1 else "button")
        assert agent.one("outline.page_down")["kind"] == ("label" if last == 50 else "button")
        assert len(agent.elements("outline.delete_slide")) == len(rows)
        outline_fits(agent)

    def turn(direction: str) -> None:
        window.click(*middle(agent.one(f"outline.page_{direction}")))
        window.settle()

    status = agent.status()
    page(1, 12, 1)
    assert agent.revision(100) == 1  # Off-page titles remain advertised.
    turn("up")
    page(1, 12, 1)
    for first in (13, 25, 37, 49):
        turn("down")
        page(first, min(50, first + 11), first)
    turn("down")
    page(49, 50, 49)
    # The row's menu follows its actual slide across a page boundary.
    window.right_click(*middle(agent.title(98)))
    window.settle()
    move_up = next(item for item in open_items(agent) if item["role"] == "outline.move_up")
    window.click(*middle(move_up))
    window.settle()
    assert agent.elements(TITLE_ROLE)[-1]["id"] == 98
    assert agent.one("outline.selected")["bounds"]["y"] == agent.title(98)["bounds"]["y"]
    click_command(window, agent, agent.one(MOVE_DOWN_ROLE))
    page(49, 50, 49)
    window.click(*middle(agent.title(100)))
    for first in (37, 25, 13, 1):
        turn("up")
        page(first, first + 11, first + 1)
    assert agent.status() == (status[0] + 2, status[1] + 2)

    # A new local slide takes the selection straight to the last page.
    click_command(window, agent, agent.one(ADD_ROLE))
    assert [el["id"] for el in agent.elements(TITLE_ROLE)] == [98, 100, 102]
    click_command(window, agent, agent.one(DELETE_ROLE))
    page(49, 50, 50)
    window.key("ctrl+z")
    window.settle()
    assert agent.one("outline.selected")["bounds"]["y"] == agent.title(102)["bounds"]["y"]
    print("[paging] traversed all 50 slides in both directions; selection followed moves, add, delete and undo")


def check_delete(window: Window, agent: Agent, metrics: Metrics) -> None:
    def rows():
        return [el["id"] for el in agent.elements(TITLE_ROLE)]

    def selected():
        mark = agent.one("outline.selected")["bounds"]
        return next(el["id"] for el in agent.elements(TITLE_ROLE) if el["bounds"] == mark)

    # A, B, C. Delete B, then C at the end. Both undo operations
    # restore and select the original slide.
    click_command(window, agent, agent.one(ADD_ROLE))
    window.click(*middle(agent.title(4)))
    for remaining, selection in (([2, 6], 6), ([2], 2)):
        click_command(window, agent, agent.one(DELETE_ROLE))
        assert rows() == remaining and selected() == selection
    before = agent.status()
    assert agent.one(DELETE_ROLE)["kind"] == "label"
    click_command(window, agent, agent.one(DELETE_ROLE))
    window.right_click(*middle(agent.title(2)))
    window.settle()
    item = next(el for el in open_items(agent) if el["role"] == "outline.delete_slide")
    assert item["kind"] == "label" and not item["actions"]
    window.click(*middle(item))
    window.key("escape")
    window.settle()
    assert rows() == [2] and agent.status() == before
    for restored, selection in (([2, 6], 6), ([2, 4, 6], 4)):
        window.key("ctrl+z")
        window.settle()
        assert rows() == restored and selected() == selection

    # Replaying the deletes selects first the successor, then the predecessor.
    for remaining, selection in (([2, 6], 6), ([2], 2)):
        window.key("ctrl+shift+z")
        window.settle()
        assert rows() == remaining and selected() == selection
    for _ in range(2):
        window.key("ctrl+z")
        window.settle()
    assert rows() == [2, 4, 6] and selected() == 4

    # Delete A from its own menu while the caret sits inside B's headline.
    headline = agent.one(HEADLINE_ROLE)
    window.click(metrics.boundary_x(headline, "Next"), metrics.mid_y(headline))
    window.text("X")
    window.right_click(*middle(agent.title(2)))
    window.settle()
    item = next(el for el in open_items(agent) if el["role"] == "outline.delete_slide")
    window.click(*middle(item))
    window.settle()
    assert rows() == [4, 6] and selected() == 4
    assert agent.one(HEADLINE_ROLE)["id"] == headline["id"]
    window.text("Y")
    window.settle()
    assert agent.title(4)["text"] == "NextXY steps"
    for _ in range(2):
        window.key("ctrl+z")
        window.settle()
    assert rows() == [2, 4, 6] and selected() == 2
    assert agent.title(4)["text"] == "NextX steps"
    print("[delete] both menus respected the last slide; delete and undo selected the expected slides and preserved the other headline’s caret")


def menu_keeps_the_caret(window: Window, agent: Agent, metrics: Metrics) -> None:
    """The caret at ab|cd, a menu opened and dismissed with Escape, then X
    typed: the same field reads abXcd. Once with the File menu, once with
    a row's menu."""
    row = agent.title(2)
    window.click(metrics.boundary_x(row, row["text"]), metrics.mid_y(row))
    headline = agent.one(HEADLINE_ROLE)
    window.click(metrics.boundary_x(headline, headline["text"]), metrics.mid_y(headline))
    window.key("ctrl+a")
    window.text("abcd")
    headline = agent.one(HEADLINE_ROLE)
    window.click(metrics.boundary_x(headline, "ab"), metrics.mid_y(headline))
    open_menu(window, agent, "File")
    assert [el["role"] for el in open_items(agent)] == ["file.new", "file.open", "deck.save", "deck.save_as", "file.export"], open_items(agent)
    window.key("down")
    window.key("escape")
    window.settle()
    assert open_items(agent) == [], "Escape did not close the File menu"
    window.text("X")
    window.settle()
    text = agent.title(2)["text"]
    assert text == "abXcd", f"caret at ab|cd, File opened by a click, Down, Escape, X: the field reads {text!r}, want 'abXcd'"
    # Restart at ab|cd on A. Sample the left edge of B's outline, outside
    # its inspected bounds and clear of the popup anchored inside the row.
    window.key("ctrl+a")
    window.text("abcd")
    headline = agent.one(HEADLINE_ROLE)
    window.click(metrics.boundary_x(headline, "ab"), metrics.mid_y(headline))
    window.settle()
    other = agent.title(4)
    old = other["bounds"]

    def edge_pixels(image: Image, box: dict) -> int:
        strip = {"x": box["x"] - 2, "y": box["y"] + 4, "width": 2, "height": box["height"] - 8}
        return image.count(strip, CONTEXT_OUTLINE)

    def corner_pixels(image: Image, box: dict) -> int:
        # Context outline is square (hits the exact outer corner x-2, y-2);
        # the selected thumbnail frame has corner_radius=4 so (x-2, y-2) is background.
        corner = {"x": box["x"] - 2, "y": box["y"] - 2, "width": 1, "height": 1}
        return image.count(corner, CONTEXT_OUTLINE)

    def assert_a_selected() -> None:
        assert agent.one("outline.selected")["bounds"]["y"] == agent.title(2)["bounds"]["y"]
        assert agent.one(HEADLINE_ROLE)["id"] == headline["id"]

    assert_a_selected()
    assert edge_pixels(window.screenshot("row-outline-before"), old) == 0
    window.right_click(old["x"] + 40, metrics.mid_y(other))
    window.settle()
    items = open_items(agent)
    assert [el["role"] for el in items] == list(ROW_ROLES), items
    assert_a_selected()
    opened_img = window.screenshot("row-outline-open")
    opened = edge_pixels(opened_img, agent.title(4)["bounds"])
    assert opened >= old["height"] - 8 and corner_pixels(opened_img, old) > 0, (opened, corner_pixels(opened_img, old))

    # A driver invokes B's own Move Up without dismissing the local popup.
    move_up = next(el for el in items if el["role"] == "outline.move_up")
    code, reply = agent.call("invoke", str(move_up["id"]), "activate")
    assert code == 0 and reply["ok"], reply
    window.settle()
    assert [el["id"] for el in open_items(agent)] == [el["id"] for el in items]
    assert_a_selected()
    new = agent.title(4)["bounds"]
    assert new["y"] + new["height"] <= old["y"], (old, new)
    assert agent.title(2)["bounds"] == old
    moved = window.screenshot("row-outline-moved")
    at_new, at_old = edge_pixels(moved, new), corner_pixels(moved, old)
    assert at_new >= new["height"] - 8 and corner_pixels(moved, new) > 0 and at_old == 0, (at_new, corner_pixels(moved, new), at_old)

    window.key("escape")
    window.settle()
    assert open_items(agent) == []
    assert_a_selected()
    dismissed = window.screenshot("row-outline-dismissed")
    assert edge_pixels(dismissed, agent.title(4)["bounds"]) == 0 and corner_pixels(dismissed, old) == 0
    window.text("X")
    window.settle()
    assert agent.title(2)["text"] == "abXcd" and agent.title(4)["text"] == other["text"]
    assert_a_selected()
    print(f"[menu caret] B's outline moved from y={old['y']} to {new['y']}; "
          f"edge pixels before/open: 0/{opened}, moved new/old: {at_new}/{at_old}, dismissed: 0; "
          f"A selected, X produced abXcd, B still {other['text']!r}")


PRESENT_TOOLBAR_ROLE = "toolbar.present"
PRESENT_TITLE_ROLE = "present.title"
PRESENT_BODY_ROLE = "present.body"
PRESENT_END_ROLE = "present.end"
PRESENT_CONTROL_ROLES = ("present.previous", "present.position", "present.next", "present.exit")

LABEL_BORDER = (56, 65, 84)
LABEL_FILL = (31, 36, 47)
CANVAS_BG = (26, 31, 42)
PRESENT_END_GREY = (164, 170, 182)


def border_pixel_count(image: Image, bounds: dict, colour: tuple[int, int, int], tolerance: int = 4) -> int:
    x0 = max(0, math.floor(bounds["x"]))
    y0 = max(0, math.floor(bounds["y"]))
    x1 = min(image.width, math.ceil(bounds["x"] + bounds["width"]))
    y1 = min(image.height, math.ceil(bounds["y"] + bounds["height"]))
    count = 0
    for y in range(y0, y1):
        row = image.rows[y]
        on_h_edge = (y - y0) < 2 or (y1 - 1 - y) < 2
        for x in range(x0, x1):
            if not on_h_edge and (x - x0) >= 2 and (x1 - 1 - x) >= 2:
                continue
            i = x * image.bpp
            p = (row[i], row[i + 1], row[i + 2])
            if close(p, colour, tolerance=tolerance):
                count += 1
    return count


def wait_for_cursor(w: Window, want: str, timeout: float = 3.0) -> dict[str, str]:
    deadline = time.monotonic() + timeout
    info: dict[str, str] = {}
    while time.monotonic() < deadline:
        info = window_info_fields(w.control_reply("window-info"))
        if info.get("cursor") == want:
            return info
        time.sleep(0.02)
    raise AssertionError(f"expected cursor={want!r}, last window-info={info}")


def check_present_end_screen_pixels(image: Image, end_el: dict, end_bg: dict) -> None:
    """Verify the end screen has a pure black (#000000) .Rectangle backdrop
    with no slide-box or border pixels and centred grey text."""
    assert end_bg["kind"] == "rectangle", end_bg
    style = end_el.get("style") or {}
    assert style.get("box") == "none", end_el
    assert style.get("align") == "center", end_el
    assert style.get("valign") == "middle", end_el
    eb = end_el["bounds"]
    bg = end_bg["bounds"]
    ex0, ey0 = math.floor(eb["x"]), math.floor(eb["y"])
    ex1, ey1 = math.ceil(eb["x"] + eb["width"]), math.ceil(eb["y"] + eb["height"])
    bx0, by0 = math.ceil(bg["x"]) + 1, math.ceil(bg["y"]) + 1
    bx1, by1 = math.floor(bg["x"] + bg["width"]) - 1, math.floor(bg["y"] + bg["height"]) - 1

    assert border_pixel_count(image, eb, LABEL_BORDER, tolerance=2) == 0, f"end screen label has border pixels ({image.path})"
    border_px = 0
    sheet_fill_px = 0
    non_black_canvas = 0
    black_canvas = 0
    grey_xs: list[int] = []
    for y in range(image.height):
        row = image.rows[y]
        in_end_y = ey0 <= y < ey1
        in_bg_y = by0 <= y < by1
        for x in range(image.width):
            i = x * image.bpp
            p = (row[i], row[i + 1], row[i + 2])
            if in_end_y and ex0 <= x < ex1:
                if close(p, PRESENT_END_GREY, tolerance=16):
                    grey_xs.append(x)
            else:
                if close(p, LABEL_BORDER, tolerance=2):
                    border_px += 1
                if close(p, LABEL_FILL, tolerance=2):
                    sheet_fill_px += 1
                if in_bg_y and bx0 <= x < bx1:
                    if p == (0, 0, 0):
                        black_canvas += 1
                    else:
                        non_black_canvas += 1
    assert border_px == 0, f"end screen must not draw border pixels: got {border_px} ({image.path})"
    assert sheet_fill_px == 0, f"end screen must not draw a slide sheet box: got {sheet_fill_px} ({image.path})"
    assert black_canvas > 1000 and non_black_canvas == 0, (
        f"end screen must be pure black (0,0,0) across the slide canvas: black={black_canvas}, non_black={non_black_canvas} ({image.path})"
    )
    assert len(grey_xs) > 20, f"end screen missing grey text pixels ({image.path})"
    ink_mid = (min(grey_xs) + max(grey_xs)) / 2.0
    box_mid = eb["x"] + eb["width"] / 2.0
    assert abs(ink_mid - box_mid) <= 8.0, f"end screen text not centred: ink_mid={ink_mid:.1f} box_mid={box_mid:.1f} ({image.path})"


def window_info_fields(reply: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    for token in reply.split():
        if "=" in token:
            k, v = token.split("=", 1)
            fields[k] = v
    return fields


def present_controls(agent, frame=None):
    """The whole auto-hiding bar as observed in a single frame."""
    controls = {e["role"]: e for e in (agent.elements() if frame is None else frame) if e["role"] in PRESENT_CONTROL_ROLES}
    assert not controls or set(controls) == set(PRESENT_CONTROL_ROLES), controls
    return controls


class PresentMode(Duplicate):
    """Present mode on a copy of the six-slide project update, in the
    normal executable: started from the toolbar and from View, moved
    through with Previous and Next by mouse and keyboard, ended via the
    end-of-show screen, Exit and Escape.

    The window gets clicks, moves, keys, text and a preedit through
    --control-stdin, and a driver's invoke from a separate dagda-client.
    What each slide shows is read by that client and in the pixels.
    """

    def place(self) -> str:
        return self.agent.one("present.position")["text"]

    def reveal_controls(self):
        self.window.control("move 400.00 300.00")
        return await_state(lambda: present_controls(self.agent), "Present controls after pointer motion", 3)

    def click(self, name: str) -> None:
        controls = self.reveal_controls()
        self.window.click(*middle(controls[f"present.{name}"]))
        self.window.settle()

    def shown(self) -> tuple[str, str]:
        """The presented title and body, as a driver reads them."""
        body = self.agent.one(PRESENT_BODY_ROLE)
        assert body["kind"] == "label" and not body["actions"], body
        return self.agent.one(PRESENT_TITLE_ROLE)["text"], body["text"]

    def expect_slide(self, slides: list[tuple[str, str]], at: int, name: str, controls: bool | None = None) -> Image:
        """The presentation is on slide at (from zero): its title and body,
        read by the client and painted, the slide filling the 16:9 canvas,
        controls hidden or uniform in one text size, and nothing of the editor."""
        agent = self.agent
        frame = agent.elements()
        roles = {e["role"]: e for e in frame}
        title, body = roles[PRESENT_TITLE_ROLE], roles[PRESENT_BODY_ROLE]
        assert body["kind"] == "label" and not body["actions"], body
        assert (title["text"], body["text"]) == slides[at], (title, body, slides[at])
        assert PRESENT_END_ROLE not in roles
        for role in (TITLE_ROLE, HEADLINE_ROLE, BODY_ROLE, NOTES_ROLE, NOTES_PLACEHOLDER_ROLE, STATUS_ROLE, POSITION_ROLE, SAVE_STATUS_ROLE, STATUS_NOTES_ROLE, *TOOLBAR_ROLES.values()):
            assert role not in roles, f"the editor's {role} is on screen while presenting"
        bar = present_controls(agent, frame)
        vis = bool(bar)
        if controls is not None:
            assert vis == controls, (vis, controls)
        if vis:
            assert bar["present.position"]["text"] == f"{at + 1} of {len(slides)}", bar
            kinds = tuple(bar[r]["kind"] for r in PRESENT_CONTROL_ROLES)
            assert kinds == ("button", "button", "button", "button"), kinds
        image = self.window.screenshot(f"present-{name}")
        assert (title.get("style") or {}).get("box") == "none", title
        assert border_pixel_count(image, title["bounds"], LABEL_BORDER) == 0, f"border pixels around title ({image.path})"
        assert image.has_glyphs(title["bounds"], (23, 28, 41)), f"the title is not painted ({image.path})"
        assert (body.get("style") or {}).get("box") == "none", body
        assert (title.get("style") or {}).get("font_size", 0) > (body.get("style") or {}).get("font_size", 0), (title, body)
        assert border_pixel_count(image, body["bounds"], LABEL_BORDER) == 0, f"border pixels around body ({image.path})"
        assert image.has_glyphs(body["bounds"], (46, 54, 69)), image.path
        assert not agent.any(MENU_TITLE_ROLE) and not open_items(agent)
        sheet = agent.one("present.slide")["bounds"]
        assert abs(sheet["width"] / sheet["height"] - 16.0 / 9.0) < 0.02, sheet
        info = window_info_fields(self.window.control_reply("window-info"))
        win_w, win_h = (int(v) for v in info["win"].split("x"))
        assert sheet["x"] >= -0.5 and sheet["y"] >= -0.5, sheet
        assert abs(sheet["width"] - win_w) <= 2.0 or abs(sheet["height"] - win_h) <= 2.0, (sheet, win_w, win_h)
        return image

    def run(self, path: Path, capture_dir: Path) -> None:
        w, agent = self.window, self.agent
        assert read_document_fields(path) == (2, SIX), "the fixture is not what it is stated to hold"

        # Slide 3, Progress, selected, with an edit in its body so that
        # there is history to keep, and a composition left open in its
        # headline when Present is clicked.
        self.select(SIX[2][1])
        body = agent.one(BODY_ROLE)
        w.click(body["bounds"]["x"] + 8, body["bounds"]["y"] + 12)
        w.key("end")
        w.text(" ✓")
        w.settle()
        edited = SIX[2][4] + " ✓"
        assert agent.one(BODY_ROLE)["text"] == edited
        slides = [(title, body) for _, _, title, _, body in SIX]
        slides[2] = (slides[2][0], edited)
        status = agent.status()
        assert status[1] > 0, status
        headline = agent.one(HEADLINE_ROLE)
        w.click(*middle(headline))
        w.preedit("zzz")
        w.settle()

        # The toolbar's Present.
        w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
        w.settle()
        entered = w.control_reply("window-info")
        is_fullscreen = "fullscreen=1" in entered
        print(f"[present] fullscreen on entering: {is_fullscreen} ({os.environ.get('SDL_VIDEODRIVER', '(default)')})")
        before_menu_key = self.expect_slide(slides, 2, "start", controls=not is_fullscreen)
        w.key("f10")
        w.key("alt+v")
        w.settle()
        assert not open_items(agent) and not agent.any(MENU_TITLE_ROLE)
        # The title strip itself is no longer painted.
        strip = {"x": 4, "y": 2, "width": 260, "height": HOST_MENU_BAR - 4}
        assert list(w.screenshot("hidden-menu").pixels(strip)) == list(before_menu_key.pixels(strip))

        # Slide 3, Space once: slide 4 (with controls still hidden in fullscreen).
        # Escape: the editor, with slide 4 selected. Revision and undo depth unchanged.
        w.key("space")
        w.settle()
        self.expect_slide(slides, 3, "key-space", controls=not is_fullscreen)
        w.key("escape")
        w.settle()
        assert not agent.any(PRESENT_TITLE_ROLE)
        assert self.marked_row() == 3 and agent.one(HEADLINE_ROLE)["text"] == slides[3][0], (self.marked_row(), agent.one(HEADLINE_ROLE)["text"])
        assert agent.status() == status, (agent.status(), status)
        left = w.control_reply("window-info")
        assert "fullscreen=1" not in left, left
        print("[present] from slide 3, Space showed slide 4 (bar hidden in fullscreen) and Escape returned to the editor with slide 4 (Budget) selected; deck revision and undo depth unchanged; not fullscreen after")

        # Each presentation key from slide 3, with no control visible in fullscreen.
        self.select(SIX[2][1])
        assert agent.one(BODY_ROLE)["text"] == edited
        w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
        w.settle()
        self.expect_slide(slides, 2, "keys", controls=not is_fullscreen)
        for key, at in (("pagedown", 3), ("pageup", 2), ("pageup", 1), ("pagedown", 2),
                        ("end", 5), ("end", 5)):
            w.key(key)
            w.settle()
            assert self.shown() == slides[at], (key, self.shown(), slides[at])
        # Forward past the last slide shows "End of slide show"; Left returns to slide 6.
        w.key("space")
        w.settle()
        assert agent.one(PRESENT_END_ROLE)["text"] == "End of slide show"
        assert not agent.any(PRESENT_TITLE_ROLE) and not agent.any(PRESENT_BODY_ROLE)
        w.key("left")
        w.settle()
        assert self.shown() == slides[5]
        for key, at in (("home", 0), ("pageup", 0), ("space", 1), ("space", 2)):
            w.key(key)
            w.settle()
            assert self.shown() == slides[at], (key, self.shown(), slides[at])
        self.expect_slide(slides, 2, "keys-back", controls=not is_fullscreen)
        print("[present] Page Down, Page Up, Home, End and Space moved through the deck, showed the end screen past slide 6, and kept the bar hidden")

        for key, at in (("right", 3), ("left", 2)):
            w.key(key)
            w.settle()
            self.expect_slide(slides, at, f"key-{key}", controls=not is_fullscreen)
        w.key("escape")
        w.settle()
        assert not agent.any(PRESENT_TITLE_ROLE)
        assert self.marked_row() == 2 and agent.one(HEADLINE_ROLE)["text"] == "Progress"
        assert agent.one(BODY_ROLE)["text"] == edited and agent.status() == status
        w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
        w.settle()
        self.reveal_controls()
        self.expect_slide(slides, 2, "restart", controls=True)

        # Next to the end, end screen, and Previous back to the start, by mouse.
        for at in (3, 4, 5):
            self.click("next")
            self.expect_slide(slides, at, f"next-{at + 1}", controls=True)
        self.click("next")
        assert agent.one(PRESENT_END_ROLE)["text"] == "End of slide show"
        assert self.place() == "End"
        self.click("previous")
        self.expect_slide(slides, 5, "back-from-end", controls=True)
        for at in (4, 3, 2, 1, 0):
            self.click("previous")
            image = self.expect_slide(slides, at, f"previous-{at + 1}", controls=True)
            if at == 1:
                shutil.copyfile(image.path, capture_dir / "present-risks.png")
        self.click("previous")
        self.expect_slide(slides, 0, "previous-stops")
        w.key("left")
        w.settle()
        self.expect_slide(slides, 0, "key-left-stops")
        print("[present] Next by mouse reached slide 6 and the end screen; Previous went back to 1 of 6 and stopped")

        # Keyboard Tab across Previous, Position, Next, then Enter twice -> 2 of 6, 3 of 6.
        self.reveal_controls()
        w.key("tab", 3)
        w.key("enter")
        w.settle()
        assert self.shown() == slides[1] and self.place() == "2 of 6"
        w.key("enter")
        w.settle()
        self.expect_slide(slides, 2, "enter-again")
        print("[present] Tab to Next and Enter twice went to 2 of 6, then 3 of 6")

        # A driver cannot move the person's presentation, and Ctrl+Z
        # undoes nothing while presenting.
        bar = self.reveal_controls()
        code, reply = agent.call("invoke", str(bar["present.next"]["id"]), "activate")
        assert code != 0 and reply["ok"] is False, reply
        w.key("ctrl+z")
        w.settle()
        assert self.place() == "3 of 6", self.place()
        print(f"[present] a driver's invoke of Next was refused ({reply['error']}) and Ctrl+Z undid nothing; still 3 of 6")

        # Through to the last slide, then Exit: the editor on that slide.
        for at in (3, 4, 5):
            self.click("next")
        self.click("exit")
        assert agent.any(PRESENT_TITLE_ROLE) == []
        assert agent.one(HEADLINE_ROLE)["text"] == slides[5][0] and agent.one(BODY_ROLE)["text"] == slides[5][1]
        assert self.marked_row() == 5, self.marked_row()
        assert [el["text"] for el in (agent.one(role) for role in TOOLBAR_ROLES.values())] == ["Undo", "Redo", "Add Slide", "Present"]
        assert agent.status() == status, (agent.status(), status)
        outline_fits(agent)
        w.screenshot("present-exit")
        print("[present] presented through to 6 of 6, then Exit: the editor, with slide 6 selected and on the canvas, the toolbar and outline back; deck revision and undo depth as before")

        # Start from the beginning with a different editor slide selected.
        assert w.screenshot("restored-menu").ink_right_edge(strip) > 0
        open_menu(w, agent, "View")
        item = agent.one("view.present_first")
        assert on_screen(item)
        w.click(*middle(item))
        w.settle()
        self.expect_slide(slides, 0, "view-present-first", controls=not is_fullscreen)
        w.key("escape")
        w.settle()
        assert not agent.any(PRESENT_TITLE_ROLE) and self.marked_row() == 0
        assert agent.status() == status
        assert [el["text"] for el in agent.elements(MENU_TITLE_ROLE)] == ["File", "Edit", "View", "Slide", "Insert", "Design", "Format", "Arrange", "Help"]

        # A different slide was focused before that show. Its caret must
        # not be applied to the first slide that is now on the canvas.
        w.text("Q")
        w.settle()
        assert agent.status() == status

        for role, exit_key in ((HEADLINE_ROLE, True), (BODY_ROLE, False)):
            field = agent.one(role)
            w.click(*middle(field))
            w.key("ctrl+a")
            w.text("abcd")
            w.key("left", 2)
            w.settle()
            if exit_key:
                # The menu starts Present with its text session still live.
                open_menu(w, agent, "View")
                w.click(*middle(agent.one(PRESENT_ROLE)))
            else:
                w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
            w.settle()
            assert agent.any(PRESENT_TITLE_ROLE)
            if exit_key:
                leave = "key escape"
            else:
                bar = self.reveal_controls()
                x, y = middle(bar["present.exit"])
                leave = f"click {x:.2f} {y:.2f}"
            w.batch(leave, "text X")
            w.settle()
            assert agent.one(role)["text"] == "abXcd", (role, agent.one(role))
        print("[present] Escape restored the headline caret and Exit restored the body caret")


def check_present_fullscreen_controls(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Acceptance build uses a 1500ms Present controls timeout: verify controls
    are absent in fullscreen until pointer motion, disappear after timeout,
    keys navigate while hidden, and forward past the last slide shows the end
    screen and then exits without changing deck revision or undo history."""
    doc = tmp / "present-timeout.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    w = Window(binary, sock, capture_dir, doc, driven_clock=True)
    agent = Agent(client, sock)
    try:
        status = agent.status()
        w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
        w.settle()
        info = window_info_fields(w.control_reply("window-info"))
        assert info.get("fullscreen") == "1", info

        # Slide fills the 16:9 canvas with no editor margins.
        sheet = agent.one("present.slide")["bounds"]
        win_w, win_h = (int(v) for v in info["win"].split("x"))
        assert abs(sheet["width"] / sheet["height"] - 16.0 / 9.0) < 0.02, sheet
        assert abs(sheet["width"] - win_w) <= 2.0 or abs(sheet["height"] - win_h) <= 2.0, (sheet, win_w, win_h)

        # Controls and system pointer absent/hidden in full screen before any pointer motion.
        assert not present_controls(agent)
        wait_for_cursor(w, "Hidden")

        # Present title and body have no box or border pixels.
        slide_img = w.screenshot("present-v037-slide")
        title_el = agent.one(PRESENT_TITLE_ROLE)
        body_el = agent.one(PRESENT_BODY_ROLE)
        assert (title_el.get("style") or {}).get("box") == "none", title_el
        assert (body_el.get("style") or {}).get("box") == "none", body_el
        assert border_pixel_count(slide_img, title_el["bounds"], LABEL_BORDER) == 0, slide_img.path
        assert border_pixel_count(slide_img, body_el["bounds"], LABEL_BORDER) == 0, slide_img.path

        # Keys navigate while the bar is hidden (bar stays hidden).
        first_title = title_el["text"]
        w.key("space")
        w.settle()
        second_title = agent.one(PRESENT_TITLE_ROLE)["text"]
        assert second_title != first_title
        assert not present_controls(agent)

        # Pointer move shows all four controls as uniform buttons in a corner and restores cursor.
        w.control("move 100.00 300.00")
        bar = await_state(lambda: present_controls(agent), "controls after pointer motion", 3)
        wait_for_cursor(w, "Default")
        assert all(e["kind"] == "button" for e in bar.values()), bar
        assert bar["present.position"]["text"] == "2 of 4"

        # The bar is visible until the exact deadline on the driven host clock.
        assert agent.call("clock", "+1499")[0] == 0
        assert present_controls(agent)
        assert agent.call("clock", "+1")[0] == 0
        assert not present_controls(agent)
        wait_for_cursor(w, "Hidden")

        # Forward past the last slide shows dark "End of slide show" with centred grey text; one more forward exits.
        w.key("end")
        w.settle()
        assert agent.one(PRESENT_TITLE_ROLE)["text"] == "Fourth slide"
        w.key("right")
        w.settle()
        end_bg = agent.one("present.end_bg")
        end_el = agent.one(PRESENT_END_ROLE)
        assert end_el["text"] == "End of slide show"
        assert not agent.any(PRESENT_TITLE_ROLE) and not agent.any(PRESENT_BODY_ROLE)
        check_present_end_screen_pixels(w.screenshot("present-v037-end"), end_el, end_bg)
        w.key("space")
        w.settle()
        assert not agent.any(PRESENT_END_ROLE) and not agent.any(PRESENT_TITLE_ROLE)
        wait_for_cursor(w, "Default")
        assert agent.one(HEADLINE_ROLE)["text"] == "Fourth slide"
        assert agent.status() == status, (agent.status(), status)
        assert w.quit() == 0
    finally:
        w.close()
    print("[present polish] 16:9 fill, borderless slide text, dark end screen, cursor Hidden/Default timeout, hidden-bar keys, and end screen -> exit passed")


def normal_build_has_no_add_slide_flag(normal: Path, acceptance: Path, tmp: Path) -> None:
    """--test-add-slide exists only in the acceptance executable. The
    normal one refuses it as it refuses any unknown argument, without
    opening a window or a socket, and never looks at the file."""
    flag = b"--test-add-slide"
    assert flag in acceptance.read_bytes(), "the acceptance executable was built without the flag"
    assert flag not in normal.read_bytes(), "the normal executable contains the test flag"
    readout = b"revision %d, undo depth %d"
    assert readout in acceptance.read_bytes() and readout not in normal.read_bytes()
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


def check_normal_status_bar(normal: Path, client: Path, sock: Path, capture: Path) -> None:
    w = Window(normal, sock, capture)
    try:
        agent = Agent(client, sock)
        assert agent.one(POSITION_ROLE)["text"] == "Slide 1 of 2"
        assert not agent.any(STATUS_ROLE)
        assert all("revision" not in el["text"].lower() for el in agent.elements())
        assert w.quit() == 0
    finally:
        w.close()


def check_status_bar(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    chooser = tmp / "status-choice"
    chooser.write_text(str(tmp / "status.vdeck"))
    w = Window(binary, sock, capture, save_as_file=chooser)
    try:
        agent = Agent(client, sock)
        assert agent.one(STATUS_ROLE)["visible_canvas_bounds"] is None
        assert agent.one(POSITION_ROLE)["text"] == "Slide 1 of 2"
        assert agent.one(SAVE_STATUS_ROLE)["text"] == ""
        for _ in range(2):
            w.click(*middle(agent.one("toolbar.add_slide")))
            w.settle()
        w.click(*middle(agent.elements(TITLE_ROLE)[2]))
        w.settle()
        position = agent.one(POSITION_ROLE)
        assert position["text"] == "Slide 3 of 4"
        w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
        w.settle()
        for role in (POSITION_ROLE, SAVE_STATUS_ROLE, STATUS_NOTES_ROLE):
            assert not agent.any(role)
        w.key("escape")
        w.settle()
        assert agent.one(POSITION_ROLE)["text"] == position["text"]
        w.key("ctrl+shift+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"

        w.click(*middle(agent.one(BODY_ROLE)))
        w.text("abcd")
        w.key("left", 2)
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Unsaved changes"
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        state = agent.one(SAVE_STATUS_ROLE)["bounds"]
        notes_btn = agent.one(STATUS_NOTES_ROLE)["bounds"]
        left = state["x"] + state["width"]
        assert left < notes_btn["x"]
        w.click((left + notes_btn["x"]) / 2, state["y"] + state["height"] / 2)
        w.text("X")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "abXcd"

        body = agent.one(BODY_ROLE)
        before = agent.status()
        w.preedit("kana")
        for point in (middle(agent.one(POSITION_ROLE)), middle(agent.one(SAVE_STATUS_ROLE)),
                      ((left + notes_btn["x"]) / 2, state["y"] + state["height"] / 2)):
            w.click(*point)
            w.settle()
            code, reply = agent.rename("commit", body["id"], agent.revision(body["id"]), "interrupt")
            assert code != 0 and reply["error"] == "Busy_Composing", reply
            assert agent.status() == before
        w.text("仮名")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "abX仮名cd"
        assert agent.status() == (before[0] + 1, before[1] + 1)
        assert w.quit() == 0
    finally:
        w.close()


def check_multiline_document(binary: Path, client: Path, sock: Path, capture: Path, path: Path) -> None:
    shutil.copyfile(FOUR_SLIDES, path)
    expected = "Résumé\nSecond line: 日本語"
    body_id = U64_MAX - 3  # fourth slide in the v1 fixture

    def select_title(w, agent, title_id):
        box = agent.title(title_id)["bounds"]
        w.click(box["x"] + 8, box["y"] + box["height"] / 2)
        w.control("window-info")

    w = Window(binary, sock, capture, path)
    try:
        agent = Agent(client, sock)
        select_title(w, agent, 8)
        body = agent.one("slide.body")
        assert (body["id"], body["text"]) == (body_id, "")
        box = body["bounds"]
        w.click(box["x"] + 8, box["y"] + 8)
        # One control write: pending text must keep its bytes and land at the new caret.
        w.batch("text ab", "key left", "key enter", "text X", "text Y")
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
        assert version == 10 and [s[0] for s in records] == [5, 3, 7, 1]
        assert records[2] == (7, 8, "Quatrième", body_id, expected)
        assert w.quit() == 0
    finally:
        w.close()
    w = Window(binary, sock, capture, path)
    try:
        agent = Agent(client, sock)
        select_title(w, agent, 8)
        body = agent.one("slide.body")
        assert (body["id"], body["text"]) == (body_id, expected)
        assert w.quit() == 0
    finally:
        w.close()
    print("[multiline body] queued input, join, normalized paste/undo, preedit and driver conflicts, reorder, Save and fresh reopen passed")


def check_bullet_editing(binary: Path, client: Path, sock: Path, capture: Path) -> None:
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def body_text():
        w.settle()
        return agent.one(BODY_ROLE)["text"]

    def set_body(text):
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        w.text(text)
        assert body_text() == text

    def edit_once(key, expected, probe):
        before = body_text()
        revision, depth = agent.status()
        w.key(key)
        assert body_text() == expected
        assert agent.status() == (revision + 1, depth + 1)
        w.text("X")
        assert body_text() == probe
        w.key("ctrl+z")
        assert body_text() == expected
        w.key("ctrl+z")
        assert body_text() == before
        assert agent.status()[1] == depth

    try:
        set_body("- a")
        edit_once("enter", "- a\n- ", "- a\n- X")
        set_body("  • café")
        w.key("left")
        edit_once("enter", "  • caf\n  • é", "  • caf\n  • Xé")

        set_body("- a")
        w.key("enter")
        edit_once("enter", "- a\n", "- a\nX")

        set_body("  • ")
        edit_once("enter", "", "X")

        set_body("• café")
        depth = agent.status()
        w.key("shift+tab")
        assert body_text() == "• café" and agent.status() == depth
        w.key("left")
        edit_once("tab", "  • café", "  • cafXé")
        set_body("    - café")
        w.key("left")
        edit_once("shift+tab", "  - café", "  - cafXé")

        set_body("- a")
        w.control("clipboard \\n")
        edit_once("ctrl+v", "- a\n", "- a\nX")

        w.control(r"clipboard one\n• two")
        w.key("ctrl+a")
        w.key("ctrl+v")
        w.key("ctrl+a")
        assert agent.one("toolbar.bullets")["toggle"] == "mixed"
        assert agent.one("toolbar.align_left")["toggle"] == "on"
        for role, before, after in (
            ("format.bullets", "one\n• two", "- one\n• two"),
            ("toolbar.increase_indent", "- one\n• two", "  - one\n  • two"),
            ("format.decrease_indent", "  - one\n  • two", "- one\n• two"),
            ("toolbar.bullets", "- one\n• two", "one\ntwo"),
        ):
            w.key("ctrl+a")
            revision, depth = agent.status()
            click_command(w, agent, agent.one(role))
            assert body_text() == after and agent.status() == (revision + 1, depth + 1)
            w.key("ctrl+z")
            assert body_text() == before
            w.key("ctrl+shift+z")
            assert body_text() == after

        # The same directional selection spans both lines after indenting.
        w.control(r"clipboard - one\n• two")
        w.key("ctrl+a")
        w.key("ctrl+v")
        w.key("shift+left", 7)
        w.key("tab")
        assert body_text() == "  - one\n  • two"
        w.text("X")
        assert body_text() == "  - onX"

        title = agent.one(HEADLINE_ROLE)
        w.click(*middle(title))
        w.key("tab")
        w.text("X")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == title["text"]
        image = w.screenshot("title-tab-focus")
        assert image.count(title["bounds"], FOCUS_BORDER) == 0
        assert w.quit() == 0
    finally:
        w.close()


def add_last_bullet(w, agent, body, raw):
    prefix, marker, item = raw.rpartition("- ")
    assert marker and "\n" not in item
    code, reply = agent.rename("commit", body["id"], agent.revision(body["id"]), prefix + item)
    assert code == 0 and reply["ok"], reply
    w.click(*middle(body))
    w.key("ctrl+a")
    w.key("right")
    click_command(w, agent, agent.one("format.bullets"))
    assert agent.one(BODY_ROLE)["text"] == raw
    assert agent.elements("thumbnail.body")[0]["text"] == raw


def check_bullet_presentation(normal: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    path = tmp / "bullet-list.vdeck"
    shutil.copyfile(FOUR_SLIDES, path)
    w = Window(normal, sock, capture, path)
    agent = Agent(client, sock)
    try:
        body = agent.one(BODY_ROLE)
        item = "Width " * 24 + "end"
        raw = "- " + item + "\n  • Nested\n    - Deep"
        add_last_bullet(w, agent, body, raw)
        revision = agent.revision(body["id"])
        click_command(w, agent, agent.one(PRESENT_ROLE))
        label = agent.one(PRESENT_BODY_ROLE)
        lines = label["text"].splitlines()
        assert lines[0].startswith("• Width") and lines[-2:] == ["  • Nested", "    • Deep"], lines
        wrapped = lines[1:-2]
        assert wrapped and all(line.startswith(" ") for line in wrapped), lines
        assert " ".join([lines[0][2:], *(line.lstrip(" ") for line in wrapped)]) == item
        image = w.screenshot("bullets-present")
        # Locate the leading glyph of each painted line. Continuations and
        # deeper list items both start to the right of the first marker.
        bands = []
        last_y = -2
        for x, y, pixel in image.pixels(label["bounds"], inset=4):
            if close(pixel, (46, 54, 69), tolerance=70):
                if y > last_y + 1:
                    bands.append(x)
                bands[-1] = min(bands[-1], x)
                last_y = y
        assert len(bands) == len(lines), (bands, lines)
        assert all(left > bands[0] for left in bands[1:]) and bands[-1] > bands[-2], bands
        w.key("escape")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == raw and agent.revision(body["id"]) == revision
        w.key("ctrl+s")
        w.settle()
        version, records = read_document_fields(path)
        assert version == 10 and next(row[4] for row in records if row[3] == body["id"]) == raw
        assert w.quit() == 0
    finally:
        w.close()
    print("[bullets] both markers, nested levels and painted hanging indents; saved source round-tripped")


# RGB values are intentionally independent of the model and export implementations.
THEME_COLORS = {
    "Office Light": ("FAFBFE", "171C29", "2E3645", "4C98DB"),
    "Office Dark": ("1F242F", "F5F7FC", "D9DFEA", "81B5FF"),
    "Slate": ("344556", "FFFFFF", "E3EBF1", "9BC8CB"),
    "Ocean": ("E4F5FA", "08354C", "154C61", "2087A2"),
    "Sand": ("F8EEDB", "452F1D", "63452F", "C78246"),
}


def check_thumbnails(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    doc = tmp / "thumbnail-panel.vdeck"
    write_document(doc, [(2*i-1, 2*i, f"Slide {i}") for i in range(1, 201)])
    chooser = tmp / "thumbnail-picture-choice"
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, doc, save_as_file=chooser)

    def command(role):
        click_command(w, agent, agent.one(role))

    def backgrounds():
        return agent.elements("thumbnail.background")

    def check_background(name):
        rgb = tuple(bytes.fromhex(THEME_COLORS[name][0]))
        image = w.screenshot("thumbnails-" + name.replace(" ", "-"))
        sheets = backgrounds()
        assert len(sheets) == PAGE_SIZE
        for sheet in sheets:
            b = sheet["bounds"]
            assert abs(b["width"] - b["height"] * 16/9) < 1
            assert image.count(b, rgb) > b["width"] * b["height"] / 2, sheet

    try:
        check_background("Office Light")
        sheets = backgrounds()
        tiles = agent.elements(TITLE_ROLE)
        w.click(*middle(tiles[1]))
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 2"
        assert agent.one("outline.selected")["bounds"] == sheets[1]["bounds"]
        before = agent.status()
        w.text("ignored")
        w.settle()
        assert agent.status() == before and agent.title(tiles[1]["id"])["text"] == "Slide 2"
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.key("ctrl+a")
        w.text("Thumbnail title")
        w.settle()
        assert_thumbnail_title(agent, w.screenshot("thumbnail-typing"), tiles[1], "Thumbnail title")
        command("design.ocean")
        check_background("Ocean")

        command("insert.rectangle")
        mini = agent.one("thumbnail.rectangle")
        accent = tuple(bytes.fromhex(THEME_COLORS["Ocean"][3]))
        assert w.screenshot("thumbnail-shape").count(mini["bounds"], accent) > 10
        x, y = middle(agent.one("shape.rectangle"))
        dx = agent.one(SLIDE_ROLE)["bounds"]["width"] / 8
        w.control(f"down {x} {y}")
        w.control(f"move {x+dx} {y}")
        w.settle()
        moved = agent.one("thumbnail.rectangle")["bounds"]
        assert abs(moved["x"] - mini["bounds"]["x"] - sheets[1]["bounds"]["width"]/8) < 1
        w.control(f"up {x+dx} {y}")
        w.settle()
        assert agent.one("thumbnail.rectangle")["bounds"] == moved
        chooser.write_text(str(Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"))
        command("insert.picture")
        picture = agent.one("thumbnail.picture")
        assert w.screenshot("thumbnail-picture").count(picture["bounds"], (226, 52, 131)) > 0

        command(MOVE_UP_ROLE)
        assert backgrounds()[0]["id"] == sheets[1]["id"]
        assert agent.elements(TITLE_ROLE)[0]["id"] == tiles[1]["id"]
        assert agent.one("thumbnail.rectangle")["id"] == mini["id"]
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.key("right")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 1"
        w.key("end")
        w.settle()
        assert [e["text"] for e in agent.elements("thumbnail.number")] == list(map(str, range(193, 201)))
        assert len(backgrounds()) == 8 and not agent.any("thumbnail.rectangle")
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 200"
        w.key("pageup")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 188"
        w.key("home")
        w.settle()
        assert backgrounds()[0]["id"] == sheets[1]["id"] and agent.one("thumbnail.picture")["id"] == picture["id"]
    finally:
        w.close()
    print("[thumbnails] theme and shape pixels, live title and drag, embedded picture, selection, move and keyboard paging across 200 slides")


def check_slide_history_and_edit_menu(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def order():
        return [el["id"] for el in agent.elements(TITLE_ROLE)]

    try:
        assert all(agent.one("edit." + c)["kind"] == "label" for c in ("cut", "copy", "paste"))
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.key("shift+tab", 2)
        w.key("tab")
        w.key("enter")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == agent.elements(TITLE_ROLE)[1]["text"]
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.key("ctrl+a")
        w.text("Alpha Beta")
        w.key("home")
        w.key("shift+right", 5)
        w.settle()
        command("edit.copy")
        w.key("end")
        w.settle()
        assert agent.one("edit.cut")["kind"] == "label"
        command("edit.paste")
        assert agent.one(HEADLINE_ROLE)["text"] == "Alpha BetaAlpha"
        w.key("shift+left", 5)
        w.settle()
        command("edit.cut")
        assert agent.one(HEADLINE_ROLE)["text"] == "Alpha Beta"
        w.key("ctrl+v")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Alpha BetaAlpha"

        open_menu(w, agent, "Edit")
        menu_image = w.screenshot("undo-shortcut-in-edit-menu")
        undo = agent.one(UNDO_ROLE)["bounds"]
        # The label sits on the left and the registered chord on the right.
        assert menu_image.ink_right_edge(undo) > undo["x"] + undo["width"] * 0.75
        w.key("escape")
        w.settle()

        before, history = order(), agent.status()
        command(DUPLICATE_ROLE)
        added = order()
        assert len(added) == 3 and added[:2] == before
        w.key("ctrl+z")
        w.settle()
        assert order() == before and agent.status()[1] == history[1]
        assert agent.one(HEADLINE_ROLE)["text"] == "Alpha BetaAlpha"
        w.key("ctrl+shift+z")
        w.settle()
        assert order() == added and agent.one("status.position")["text"] == "Slide 3 of 3"
        for sorter in (False, True):
            if sorter:
                command("view.slide_sorter")
            command(MOVE_UP_ROLE)
            w.settle()
            assert order() == [added[0], added[2], added[1]]
            w.key("ctrl+z")
            w.settle()
            assert order() == added and agent.status()[1] == history[1] + 1
            w.key("ctrl+shift+z")
            w.settle()
            assert order() == [added[0], added[2], added[1]]
            command(MOVE_DOWN_ROLE)
            assert order() == added
            # Return history to the same baseline for the other view.
            w.key("ctrl+z", 2)
            w.settle()
    finally:
        w.close()


def check_editor_features(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    document = tmp / "editor-features.vdeck"
    shutil.copyfile(SIX_SLIDES, document)
    w = Window(binary, sock, capture, document)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    try:
        tiles = agent.elements(TITLE_ROLE)
        w.click(*middle(tiles[1]))
        for key, index in (("down", 2), ("up", 1)):
            w.key(key)
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == tiles[index]["text"]
            assert agent.one("outline.selected")["bounds"] == tiles[index]["bounds"]

        assert not agent.one("view.toggle_notes")["checked"]
        assert agent.one(STATUS_NOTES_ROLE)["toggle"] == "off"
        command(STATUS_NOTES_ROLE)
        assert agent.one("view.toggle_notes")["checked"]
        assert agent.one(STATUS_NOTES_ROLE)["toggle"] == "on"
        w.click(*middle(agent.one(NOTES_ROLE)))
        w.text("Theme notes")
        for theme in ("Office Dark", "Sand"):
            command("design." + theme.lower().replace(" ", "_"))
            image = w.screenshot("editor-" + theme.replace(" ", "-"))
            bg, title, body = (tuple(bytes.fromhex(c)) for c in THEME_COLORS[theme][:3])
            for role, ink in ((HEADLINE_ROLE, title), (BODY_ROLE, body), (NOTES_ROLE, body)):
                b = agent.one(role)["bounds"]
                assert image.count(b, bg) > b["width"] * b["height"] / 2, (theme, role)
                assert image.count(b, ink) > 12, (theme, role)
        command(STATUS_NOTES_ROLE)
        assert agent.one(STATUS_NOTES_ROLE)["toggle"] == "off"

        command("insert.rectangle")
        shape = agent.one("shape.rectangle")
        w.click(*middle(shape))
        for key, sign in (("down", 1), ("up", -1)):
            revision, depth = agent.status()
            w.key(key)
            w.settle()
            moved = agent.one("shape.rectangle")["canvas_bounds"]
            assert abs(moved["y"] - shape["canvas_bounds"]["y"] - sign * 9525 * 804 / 12192000) < 0.02
            assert agent.status() == (revision + 1, depth + 1)
            w.key("ctrl+z")
            w.settle()
            assert agent.one("shape.rectangle")["canvas_bounds"] == shape["canvas_bounds"]
            assert agent.status() == (revision + 2, depth)

        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.settle()
        assert not agent.any("box.frame") and not agent.any("box.handle")
        w.click(*middle(shape))
        w.key("delete")
        w.settle()
        assert not agent.any("shape.rectangle")
        w.key("ctrl+z")
        w.settle()
        assert agent.one("shape.rectangle")["id"] == shape["id"]

        for role, name in (("toolbar.undo", "Undo"), ("toolbar.redo", "Redo"),
                           ("toolbar.add_slide", "Add Slide"), ("toolbar.present", "Present")):
            assert agent.one(role)["tooltip"]["text"] == name
        undo_btn = agent.one("toolbar.undo")
        assert undo_btn["tooltip"]["shortcut"] == "Ctrl+Z"
        x, y = middle(undo_btn)
        w.control(f"move {x} {y}")
        deadline = time.monotonic() + 4
        while not (tip := agent.one("toolbar.undo")["tooltip"])["visible"]:
            assert time.monotonic() < deadline, tip
            time.sleep(0.03)
        assert w.screenshot("undo-tooltip").count(tip["bounds"], (44, 50, 64)) > 20
    finally:
        w.close()
    print("[editor] themed fields, notes toggle, thumbnail arrows, nudges, focus clearing, shape deletion and hover tooltip passed")


def check_sorter(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    path = tmp / "sorter-200.vdeck"
    write_document(path, [(2*i-1, 2*i, f"Slide {i}") for i in range(1, 201)])
    w = Window(binary, sock, capture, path)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def position(n, count=200):
        assert agent.one(POSITION_ROLE)["text"] == f"Slide {n} of {count}"

    def ids():
        return [tile["id"] for tile in agent.elements(TITLE_ROLE)]

    def pointer(event, point):
        w.control(f"{event} {point[0]:.3f} {point[1]:.3f}")

    try:
        first_page = ids()
        command("view.slide_sorter")
        assert not agent.any(HEADLINE_ROLE) and ids() == first_page
        assert len(agent.elements("thumbnail.background")) == 12
        a, b, c = (agent.title(i)["bounds"] for i in (2, 4, 10))
        assert a["y"] == b["y"] < c["y"] and a["x"] == c["x"] < b["x"]
        w.click(*middle(agent.title(4)))
        assert not agent.any(HEADLINE_ROLE) and agent.any("sorter.open")
        position(2)
        for key, n in (("down", 6), ("right", 7), ("up", 3), ("left", 2), ("end", 200)):
            w.key(key)
            position(n)
        assert ids() == list(range(386, 401, 2))
        for key, n in (("pageup", 188), ("pagedown", 200), ("home", 1)):
            w.key(key)
            position(n)
        for page in range(1, 17):
            w.key("pagedown")
            assert ids() == list(range(2*(page*12+1), 2*min(200, (page+1)*12)+1, 2))
        w.key("home")
        command("outline.page_down")
        position(13)
        command("outline.page_up")
        assert ids() == first_page
        w.key("tab")  # Dagda routes Enter to a focused button (Dagda #187).
        w.key("enter")
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 1"

        # Double-click a sorter tile to open that slide directly in the editor.
        command("view.slide_sorter")
        assert not agent.any(HEADLINE_ROLE) and agent.any("sorter.open")
        w.double_click(*middle(agent.title(6)))
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 3"
        assert not agent.any("sorter.open")
        position(3)

        command("view.slide_sorter")
        assert not agent.any(HEADLINE_ROLE) and agent.any("sorter.open")
        source = middle(agent.title(2))
        dest = agent.title(10)["bounds"]
        target = dest["x"] + dest["width"]*0.8, dest["y"] + dest["height"]/2
        revision, depth = agent.status()
        for cancel in (True, False):
            pointer("down", source)
            pointer("move", target)
            marker = agent.one("sorter.insertion")
            assert w.screenshot("sorter-drag").count(marker["bounds"], (60, 152, 255)) > 50
            assert ids() == first_page and agent.status() == (revision, depth)
            if cancel:
                w.key("escape")
            pointer("up", target)
            assert not agent.any("sorter.insertion")
            if cancel:
                assert ids() == first_page and agent.status() == (revision, depth)
        moved = first_page[1:5] + [2] + first_page[5:]
        assert ids() == moved and agent.status() == (revision+1, depth+1)
        position(5)
        w.key("ctrl+z")
        assert ids() == first_page and agent.status() == (revision+2, depth)
        position(1)
        w.key("ctrl+shift+z")
        assert ids() == moved
        w.key("delete")
        position(5, 199)
        w.key("ctrl+z")
        position(5)
        assert ids() == moved
        # Page while holding a tile, then drop it on the next page.
        pointer("down", middle(agent.title(2)))
        pointer("move", target)
        w.key("pagedown")
        dest = agent.title(26)["bounds"]
        next_page = dest["x"] + dest["width"]*0.8, dest["y"] + dest["height"]/2
        pointer("move", next_page)
        pointer("up", next_page)
        position(13)
        w.key("ctrl+z")
        position(5)
        assert ids() == moved
        command(MOVE_UP_ROLE)
        position(4)
        command(MOVE_DOWN_ROLE)
        position(5)
        w.key("delete")
        command(DUPLICATE_ROLE)
        position(6)
        command("view.slide_sorter")
        assert agent.any(HEADLINE_ROLE) and not agent.any("sorter.open")
    finally:
        w.close()
    print("[sorter] grid, paging, stable IDs, focused Enter, double-click, insertion marker, drag, cancel, history and slide commands passed")


def check_slide_master(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """View > Slide Master: the rail lists the master and its layouts; the
    master title's font and colour change on every slide and thumbnail; a
    new layout, renamed from its row's menu and given a picture placeholder,
    is there for New Slide; deleting a layout in use keeps the slides'
    content; everything undoes, redoes, saves and reopens."""
    doc = tmp / "slide-master.vdeck"
    write_document(doc, [(1, 2, "Slide 1"), (3, 4, "Slide 2"), (5, 6, "Slide 3")])
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def rows():
        return sorted(agent.any("master.row") + agent.any("master.rename"), key=lambda e: e["bounds"]["y"])

    def row_menu(row, role):
        w.right_click(*middle(row))
        w.settle()
        item = next(e for e in agent.elements(role) if on_screen(e))
        w.click(*middle(item))
        w.settle()

    def choose(control, role, name):
        w.click(*middle(agent.one(control)))
        w.settle()
        option = await_state(lambda: next((el for el in agent.any(role) if el["text"] == name and on_screen(el)), None), name)
        colour = rgb_at_fraction(w.screenshot("master-" + name), option["bounds"], 0.5, 0.5) if role == "appearance.swatch" else None
        w.click(*middle(option))
        w.settle()
        return colour

    def inked(shot, bounds, colour):
        return sum(1 for _, _, p in shot.pixels(bounds) if close(p, colour, 24))

    def tinted(shot, bounds, colour):
        # Pixels at least half way from the label's background to colour,
        # and near the line between them. Dagda's smooth text never fully
        # covers a pixel with a thumbnail label's 8.5 px glyphs, so no pixel
        # reaches colour itself; text of another colour, black included,
        # leaves the line (#123).
        pixels = [p for _, _, p in shot.pixels(bounds)]
        under = collections.Counter(pixels).most_common(1)[0][0]
        span = [c - u for c, u in zip(colour, under)]
        length = sum(d * d for d in span)

        def on_way(p):
            t = sum((a - u) * d for a, u, d in zip(p, under, span)) / length
            off = sum((a - u - t * d) ** 2 for a, u, d in zip(p, under, span)) ** 0.5
            return t >= 0.5 and off <= 24

        return sum(1 for p in pixels if on_way(p))

    def master_title():
        return next(e for e in agent.elements("master.placeholder") if e["text"] == "Click to edit title style")

    try:
        start = agent.status()
        command("view.slide_master")
        assert agent.one("view.slide_master")["text"] == "Close Master View"
        assert not agent.any(HEADLINE_ROLE) and len(rows()) == 8, rows()
        assert rows()[0]["text"].endswith("Master"), rows()
        w.click(*middle(rows()[0]))
        w.settle()
        assert len(agent.elements("master.placeholder")) == 5
        w.click(*middle(master_title()))
        w.settle()
        assert same_box(agent.one("master.frame")["bounds"], master_title()["bounds"]), (agent.one("master.frame"), master_title())
        assert len(agent.elements("master.handle")) == 8
        accent = choose("toolbar.text_color", "appearance.swatch", "Accent")
        choose("toolbar.font_family", "appearance.option", "Liberation Serif")
        assert agent.status()[1] == start[1] + 2
        assert inked(w.screenshot("master-title"), master_title()["bounds"], accent) > 50
        # A drag moves the title placeholder; its frame follows.
        box = master_title()["bounds"]
        x, y = middle(master_title())
        w.batch(f"down {x} {y}", f"move {x + 12} {y + 9}", f"move {x + 24} {y + 18}", f"up {x + 24} {y + 18}")
        w.settle()
        moved = master_title()["bounds"]
        assert abs(moved["x"] - box["x"] - 24) < 1.5 and abs(moved["y"] - box["y"] - 18) < 1.5, (box, moved)
        assert same_box(agent.one("master.frame")["bounds"], moved)
        assert agent.status()[1] == start[1] + 3
        w.key("ctrl+z")
        w.settle()
        assert same_box(master_title()["bounds"], box)

        # Close Master View: every slide and thumbnail has the new title.
        w.click(*middle(agent.one("master.close")))
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 1" and not agent.any("master.row")
        shot = w.screenshot("master-slides")
        assert inked(shot, agent.one(HEADLINE_ROLE)["bounds"], accent) > 50, shot.path
        for tile in agent.elements(TITLE_ROLE):
            label = thumbnail_title(agent, tile)
            assert tinted(shot, label["bounds"], accent) > 3, (label, shot.path)

        # Add a layout from the master's row, rename it, give it a picture
        # placeholder; New Slide offers it.
        command("view.slide_master")
        depth = agent.status()[1]
        row_menu(rows()[0], "master.add_layout")
        assert len(rows()) == 9 and agent.status()[1] == depth + 1, (rows(), agent.status(), depth)
        added = next(r for r in rows() if r["text"].startswith("Custom Layout"))
        row_menu(added, "master.rename_layout")
        field = agent.one("master.rename")
        w.click(*middle(field))
        w.key("ctrl+a")
        w.text("Photo Page")
        w.key("enter")
        w.settle()
        assert any(r["text"] == "Photo Page · unused" for r in rows()), rows()
        placeholders = len(agent.any("master.placeholder"))
        command("insert.placeholder_picture")
        assert len(agent.elements("master.placeholder")) == placeholders + 1
        assert any(e["text"] == "Picture" for e in agent.elements("master.placeholder"))
        assert agent.status()[1] == depth + 3
        # Escape clears the new placeholder's selection, then closes.
        w.key("escape")
        w.settle()
        assert agent.any("master.row") and not agent.any("master.frame")
        w.key("escape")
        w.settle()
        assert not agent.any("master.row")
        w.click(*middle(agent.one("toolbar.layout")))
        w.settle()
        option = next(e for e in agent.elements("toolbar.layout.option") if e["text"] == "Photo Page")
        w.click(*middle(option))
        w.settle()
        assert agent.status()[1] == depth + 4
        assert len(agent.elements("slide.placeholder")) >= 1

        # Delete the layout slide 1 uses: its content stays.
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        command("view.slide_master")
        used = next(r for r in rows() if " · slide 1" in r["text"])
        row_menu(used, "master.delete_layout")
        assert len(rows()) == 8 and agent.status()[1] == depth + 5
        assert not any(r["text"] == used["text"] for r in rows())
        command("view.slide_master")
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 1"

        # Present leaves Slide Master view.
        command("view.slide_master")
        command(PRESENT_ROLE)
        assert agent.any("present.slide") and not agent.any("master.row")
        w.key("escape")
        w.settle()

        # Undo all of it, then redo it.
        done = agent.status()[1]
        while agent.status()[1] > start[1]:
            w.key("ctrl+z")
            w.settle()
        shot = w.screenshot("master-undone")
        assert inked(shot, agent.one(HEADLINE_ROLE)["bounds"], accent) < 10, shot.path
        command("view.slide_master")
        assert len(rows()) == 8 and not any(r["text"].startswith("Photo Page") for r in rows())
        command("view.slide_master")
        while agent.status()[1] < done:
            w.key("ctrl+shift+z")
            w.settle()
        w.key("ctrl+s")
        w.settle()
    finally:
        w.close()

    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    try:
        shot = w.screenshot("master-reopened")
        assert inked(shot, agent.one(HEADLINE_ROLE)["bounds"], accent) > 50, shot.path
        command("view.slide_master")
        assert any(r["text"].startswith("Photo Page") for r in rows()) and len(rows()) == 8, rows()
        w.key("escape")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Slide 1"
    finally:
        w.close()
    print("[slide master] rail, title style on every slide and thumbnail, drag, layouts added/renamed/deleted, picture placeholder in New Slide, present, undo/redo, save and reopen passed")


def check_pptx_template(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Opening a PowerPoint template brings its look: the master's picture
    background and logo, its title and body styles, and its layouts by name.
    A notice says what came across and, under Details, what was
    approximated; it dismisses. A slide added from one of the template's
    layouts takes its styles as it is typed into, in the editor, its
    thumbnail, Present and PDF."""
    source = Path(__file__).resolve().parents[1] / "fixtures/templates/midnight.pptx"
    deck_path = tmp / "midnight.pptx"
    shutil.copyfile(source, deck_path)
    choice = tmp / "template-choice"
    amber = (242, 169, 59)
    mist = (201, 209, 224)
    w = Window(binary, sock, capture, deck_path, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def inked(shot, bounds, colour, tolerance=24):
        return sum(1 for _, _, p in shot.pixels(bounds) if close(p, colour, tolerance))

    try:
        summary = agent.one("import.summary")
        assert summary["text"] == "Imported 1 master and 4 layouts from PowerPoint with 1 difference", summary
        assert not agent.any("import.lines")
        w.click(*middle(agent.one("import.details")))
        w.settle()
        assert agent.one("import.lines")["text"] == '1 gradient fill drawn in its first colour (on layout "Title Slide")'
        assert agent.one("import.details")["text"] == "Hide Details"
        # The notice does not block editing: the title takes a click.
        shot = w.screenshot("template-open")
        headline = agent.one(HEADLINE_ROLE)
        assert headline["text"] == "Quarterly Review"
        assert inked(shot, headline["bounds"], amber) > 50, shot.path
        w.click(*middle(agent.one("import.dismiss")))
        w.settle()
        assert not agent.any("import.notice") and not agent.any("import.summary")

        # The second slide: the master's picture background and logo, and
        # its body style.
        w.click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        shot = w.screenshot("template-content")
        sheet = agent.one("canvas.slide")["bounds"]
        corner = rgb_at_fraction(shot, sheet, 0.02, 0.6)
        assert sum(corner) < 200, (corner, shot.path)
        logo = {"x": sheet["x"] + sheet["width"] * 0.92, "y": sheet["y"] + sheet["height"] * 0.04,
                "width": sheet["width"] * 0.05, "height": sheet["height"] * 0.08}
        assert inked(shot, logo, amber) > 20, shot.path
        assert inked(shot, agent.one(BODY_ROLE)["bounds"], mist, 40) > 50, shot.path

        # The Layout menu lists the template's layouts by name; a slide
        # added from Title and Content takes its styles as it is typed into.
        start = agent.status()
        w.click(*middle(agent.one("toolbar.layout")))
        w.settle()
        names = [e["text"] for e in agent.elements("toolbar.layout.option")]
        assert names[:4] == ["Title Slide", "Title and Content", "Section Header", "Blank"], names
        option = next(e for e in agent.elements("toolbar.layout.option") if e["text"] == "Title and Content")
        w.click(*middle(option))
        w.settle()
        assert agent.status()[1] == start[1] + 1 and len(agent.elements(TITLE_ROLE)) == 5
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.key("ctrl+a")
        w.text("Typed Title")
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        w.text("Typed body")
        w.settle()
        typed = (agent.one(HEADLINE_ROLE)["text"], agent.one(BODY_ROLE)["text"])
        assert typed == ("Typed Title", "Typed body"), typed
        w.key("escape")
        w.settle()
        shot = w.screenshot("template-typed")
        assert inked(shot, agent.one(HEADLINE_ROLE)["bounds"], amber) > 50, shot.path
        assert inked(shot, agent.one(BODY_ROLE)["bounds"], mist, 40) > 30, shot.path
        tile = agent.elements(TITLE_ROLE)[4]
        assert inked(shot, thumbnail_title(agent, tile)["bounds"], amber) > 3, shot.path

        command(PRESENT_ROLE)
        shot = w.screenshot("template-present")
        title = agent.one(PRESENT_TITLE_ROLE)
        assert title["text"] == "Typed Title"
        assert inked(shot, title["bounds"], amber) > 50, shot.path
        w.key("escape")
        w.settle()

        pdf = tmp / "template.pdf"
        choice.write_text(str(pdf))
        command("deck.export_pdf")
        await_state(lambda: pdf.exists() and pdf.stat().st_size > 0, "exported template PDF")
        assert b"Typed Title" in subprocess.check_output(["pdftotext", "-f", "5", "-l", "5", str(pdf), "-"])
        page = tmp / "template-page"
        subprocess.run(["pdftoppm", "-f", "5", "-l", "5", "-r", "24", "-png", "-singlefile", str(pdf), str(page)], check=True)
        image = Image(page.with_suffix(".png"))
        whole = {"x": 0, "y": 0, "width": image.width, "height": image.height}
        assert inked(image, whole, amber, 40) > 10
        assert sum(rgb_at_fraction(image, whole, 0.02, 0.6)) < 200
    finally:
        w.close()
    print("[pptx template] notice with details and dismiss, background, logo, title and body styles, layouts by name, typed slide in editor, thumbnail, Present and PDF passed")


def check_mixed_bidi_body(binary: Path, client: Path, sock: Path, capture: Path) -> None:
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)
    try:
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        w.text("Start مرحبا end")
        w.key("end")
        w.key("shift+left", 3)
        w.key("ctrl+b")
        w.settle()
        assert agent.one("toolbar.bold")["toggle"] == "on"
        revision = agent.status()
        w.preedit("نهاية")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "Start مرحبا end" and agent.status() == revision
        w.text("نهاية")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "Start مرحبا نهاية"
        assert agent.status() == (revision[0]+1, revision[1]+1)
        w.key("ctrl+z")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "Start مرحبا end"
    finally:
        w.close()
    print("[bidi] edited mixed Latin and Arabic text with a styled selection, IME and undo")


def check_text_format(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    choice = tmp / "format-picker"
    pptx = tmp / "formatted.pptx"
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, save_as_file=choice)
    def toggle(name):
        return agent.one("toolbar." + name)["toggle"]

    def menu(role):
        click_command(w, agent, agent.one(role))

    try:
        headline = agent.one(HEADLINE_ROLE)
        w.click(*middle(headline))
        w.key("ctrl+a")
        w.text("Red Blue")
        w.key("home")
        w.key("shift+right", 3)
        revision, depth = agent.status()
        w.key("ctrl+b")
        w.settle()
        assert agent.status() == (revision+1, depth+1) and toggle("bold") == "on"
        w.key("shift+right", 2)
        w.settle()
        assert toggle("bold") == "mixed"
        menu("format.bold")
        assert toggle("bold") == "on"
        w.key("ctrl+z")
        w.settle()
        assert toggle("bold") == "mixed"
        w.key("home")
        w.key("shift+right", 3)
        w.key("ctrl+i")
        w.key("ctrl+u")
        w.key("home")
        # Collapse the selection before measuring the rightmost glyph pixel.
        thumb = agent.elements("thumbnail.title")[0]["bounds"]
        image = w.screenshot("formatted-left")
        left = image.ink_right_edge(headline["bounds"], dark=True)
        thumb_left = image.ink_right_edge(thumb, dark=True)
        menu(PRESENT_ROLE)
        present = agent.one(PRESENT_TITLE_ROLE)["bounds"]
        show_left = w.screenshot("present-formatted-left").ink_right_edge(present, dark=True)
        w.key("escape")
        w.settle()
        assert agent.one("toolbar.align_left")["toggle"] == "on"
        w.click(*middle(agent.one("toolbar.align_center")))
        await_state(lambda: agent.one("toolbar.align_center")["toggle"] == "on", "centered paragraph")
        image = w.screenshot("formatted-center")
        centred = image.ink_right_edge(headline["bounds"], dark=True)
        assert centred > left + headline["bounds"]["width"] / 5, (left, centred, headline)
        assert image.ink_right_edge(thumb, dark=True) > thumb_left + thumb["width"] / 5
        menu(PRESENT_ROLE)
        show_center = w.screenshot("present-formatted-center").ink_right_edge(present, dark=True)
        assert show_center > show_left + present["width"] / 5, (show_left, show_center, present)
        w.key("escape")
        w.settle()
        w.key("home")
        w.key("right", 2)
        w.preedit("候")
        w.text("x")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Rexd Blue"
        pdf = tmp / "formatted.pdf"
        choice.write_text(str(pdf))
        menu("deck.export_pdf")
        # The page stream contains distinct text runs. Inspect the first
        # page after decompression to verify the styled drawing operators.
        if shutil.which("qpdf"):
            plain = subprocess.check_output(["qpdf", "--qdf", "--stream-data=uncompress",
                                             "--object-streams=disable", str(pdf), "-"])
            assert b"0.212 1" in plain and b" w 2 Tr" in plain
        if shutil.which("pdftotext"):
            xml = ET.fromstring(subprocess.check_output(["pdftotext", "-bbox", str(pdf), "-"]))
            word = next(e for e in xml.iter() if e.tag.endswith("}word") and e.text == "Rexd")
            assert float(word.get("xMin")) > 300, word.attrib
        choice.write_text(str(pptx))
        menu("deck.export_pptx")
        with zipfile.ZipFile(pptx) as archive:
            slide = ET.fromstring(archive.read("ppt/slides/slide1.xml"))
        ns = {"a": "http://schemas.openxmlformats.org/drawingml/2006/main"}
        paragraph = slide.find(".//a:p", ns)
        assert paragraph.find("a:pPr", ns).get("algn") == "ctr"
        r = paragraph.find("a:r", ns)
        assert r.find("a:t", ns).text == "Rexd"
        props = r.find("a:rPr", ns)
        assert (props.get("b"), props.get("i"), props.get("u")) == ("1", "1", "sng")
        w.close()
        w = Window(binary, sock, capture, pptx)
        headline = agent.one(HEADLINE_ROLE)
        assert headline["text"] == "Rexd Blue"
        assert w.screenshot("imported-center").ink_right_edge(headline["bounds"], dark=True) > left + headline["bounds"]["width"] / 5
        w.click(*middle(headline))
        w.key("home")
        w.key("shift+right", 4)
        w.settle()
        assert [toggle(name) for name in ("bold", "italic", "underline")] == ["on"] * 3
        w.key("shift+right")
        w.settle()
        assert toggle("bold") == "mixed"

        field = agent.elements(TITLE_ROLE)[0]["id"]
        rev = agent.revision(field)
        args = (str(field), "set_character_style", str(rev), "text", "0,4,bold,off")
        before = agent.status()
        assert agent.call("preview", *args)[0] == 0 and agent.status() == before
        assert agent.call("commit", *args)[0] == 0
        code, stale = agent.call("commit", *args)
        assert code != 0 and "stale" in str(stale).lower()
        w.settle()
        assert toggle("bold") == "off"
        w.key("end")
        w.click(*middle(agent.one("toolbar.bold")))
        w.text("!")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Rexd Blue!" and toggle("bold") == "on"
        # Compare the same uncommitted glyphs at the same caret, toggling
        # just the typing style. Both snapshots must still have a preedit.
        w.key("end")
        w.preedit("WWW")
        bold = w.screenshot("ime-bold-at-caret")
        w.key("escape")
        w.key("ctrl+b")
        w.preedit("WWW")
        plain = w.screenshot("ime-plain-at-caret")
        box = agent.one(HEADLINE_ROLE)["bounds"]
        assert bold.count(box, PREEDIT_BG) > 30 and plain.count(box, PREEDIT_BG) > 30
        assert sum(p != q for (_, _, p), (_, _, q) in zip(bold.pixels(box, 3), plain.pixels(box, 3))) > 20
        assert agent.one(HEADLINE_ROLE)["text"] == "Rexd Blue!"
    finally:
        w.close()
    print("[format] shortcuts, Format menu, mixed selection, centred pixels, IME and PowerPoint reimport passed")


HIGHLIGHT_YELLOW = (255, 255, 0)


def check_paragraph_format(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Numbering, Highlight, Strikethrough, Clear Formatting, Change Case
    and Vertical Alignment, each from the Format menu as one undo step, drawn alike in
    the editor, thumbnail and Present, and through PowerPoint and back."""
    choice = tmp / "paragraph-picker"
    pptx = tmp / "paragraph.pptx"
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, save_as_file=choice)

    def body_text():
        w.settle()
        return agent.one(BODY_ROLE)["text"]

    def one_step(role, after):
        revision, depth = agent.status()
        click_command(w, agent, agent.one(role))
        assert body_text() == after, (role, body_text())
        assert agent.status() == (revision + 1, depth + 1), role

    def present_body():
        click_command(w, agent, agent.one(PRESENT_ROLE))
        label = agent.one(PRESENT_BODY_ROLE)
        image = w.screenshot("paragraph-present")
        w.key("escape")
        w.settle()
        return label, image

    try:
        w.click(*middle(agent.one(BODY_ROLE)))
        w.control(r"clipboard one\n  sub\ntwo")
        w.key("ctrl+a")
        w.key("ctrl+v")
        assert body_text() == "one\n  sub\ntwo"
        w.key("ctrl+a")
        one_step("format.numbering", "1. one\n  a. sub\n2. two")
        w.key("ctrl+a")
        w.settle()
        assert agent.one("toolbar.numbering")["toggle"] == "on"
        assert agent.one("toolbar.bullets")["toggle"] == "off"
        # Return after an item numbers the new one and the rest again,
        # in one step.
        w.key("ctrl+home")
        w.key("end")
        revision, depth = agent.status()
        w.key("enter")
        assert body_text() == "1. one\n2. \n  a. sub\n3. two"
        assert agent.status() == (revision + 1, depth + 1)
        w.text("new")
        assert body_text() == "1. one\n2. new\n  a. sub\n3. two"
        w.key("ctrl+z")
        w.key("ctrl+z")
        assert body_text() == "1. one\n  a. sub\n2. two"
        label, _ = present_body()
        assert label["text"].splitlines()[:3] == ["1. one", "  a. sub", "2. two"], label["text"]

        # Highlight paints the selected text yellow everywhere it is drawn.
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        one_step("format.highlight", "1. one\n  a. sub\n2. two")
        w.settle()
        assert agent.one("toolbar.highlight")["toggle"] == "on"
        w.key("ctrl+home")
        w.key("shift+end")
        w.settle()
        image = w.screenshot("paragraph-highlight")
        assert image.count(agent.one(BODY_ROLE)["bounds"], HIGHLIGHT_YELLOW) > 100
        assert image.count(agent.elements("thumbnail.body")[0]["bounds"], HIGHLIGHT_YELLOW) > 5
        label, shown = present_body()
        assert shown.count(label["bounds"], HIGHLIGHT_YELLOW) > 100

        # Strikethrough is one step too, checked in the Format menu while
        # the selection has it.
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        one_step("format.strikethrough", "1. one\n  a. sub\n2. two")
        w.settle()
        assert agent.one("format.strikethrough")["checked"]

        # Vertical Alignment places the body's text lower in the
        # thumbnail and in Present, given a box with room below the text.
        oid = str(agent.one(BODY_ROLE)["id"])
        code, edits = agent.call("edits", oid)
        assert code == 0, edits
        assert agent.call("commit", oid, "set_rect", str(edits["revision"]), "rect", "727881", "2365612", "10736239", "3882030")[0] == 0
        w.settle()
        before_present = present_body()[0]["bounds"]
        before_thumb = agent.elements("thumbnail.body")[0]["bounds"]
        w.click(*middle(agent.one(BODY_ROLE)))
        revision, depth = agent.status()
        click_command(w, agent, agent.one("format.text_bottom"))
        assert agent.status() == (revision + 1, depth + 1)
        w.settle()
        assert agent.elements("thumbnail.body")[0]["bounds"]["y"] > before_thumb["y"]
        label, _ = present_body()
        assert label["bounds"]["y"] > before_present["y"] + 20, (label["bounds"], before_present)

        choice.write_text(str(pptx))
        click_command(w, agent, agent.one("deck.export_pptx"))
        ns = {"a": "http://schemas.openxmlformats.org/drawingml/2006/main", "p": "http://schemas.openxmlformats.org/presentationml/2006/main"}
        with zipfile.ZipFile(pptx) as archive:
            slide = ET.fromstring(archive.read("ppt/slides/slide1.xml"))
        bodies = [sp for sp in slide.iter("{%s}sp" % ns["p"]) if "one" in "".join(t.text or "" for t in sp.iter("{%s}t" % ns["a"]))]
        assert bodies, "the body was not exported"
        body = bodies[0]
        assert body.find(".//a:bodyPr", ns).get("anchor") == "b"
        nums = [n.get("type") for n in body.iter("{%s}buAutoNum" % ns["a"])]
        assert nums == ["arabicPeriod", "alphaLcPeriod", "arabicPeriod"], nums
        assert body.find(".//a:rPr/a:highlight", ns) is not None
        assert any(r.get("strike") == "sngStrike" for r in body.iter("{%s}rPr" % ns["a"]))

        # Clear Formatting takes the highlight off; Change Case leaves the
        # numbers alone.
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        one_step("format.clear_formatting", "1. one\n  a. sub\n2. two")
        w.settle()
        assert agent.one("toolbar.highlight")["toggle"] == "off"
        assert not agent.one("format.strikethrough")["checked"]
        w.key("ctrl+a")
        one_step("format.uppercase", "1. ONE\n  a. SUB\n2. TWO")
        w.key("ctrl+a")
        one_step("format.sentence_case", "1. One\n  a. Sub\n2. Two")
        w.key("ctrl+z")
        w.key("ctrl+z")
        w.key("ctrl+z")
        assert body_text() == "1. one\n  a. sub\n2. two"
        w.close()

        # The PowerPoint file opens with the same numbers, highlight and
        # placement.
        w = Window(binary, sock, capture, pptx)
        assert body_text() == "1. one\n  a. sub\n2. two"
        assert agent.elements("thumbnail.body")[0]["bounds"]["y"] > before_thumb["y"]
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+a")
        w.settle()
        assert agent.one("toolbar.numbering")["toggle"] == "on"
        # PowerPoint numbers are not text runs, so only the item's text
        # comes back highlighted.
        w.key("ctrl+home")
        w.key("right", 3)
        w.key("shift+end")
        w.settle()
        assert agent.one("toolbar.highlight")["toggle"] == "on", agent.one("toolbar.highlight")
        assert agent.one("format.strikethrough")["checked"]
    finally:
        w.close()
    print("[paragraph] numbering, highlight, strikethrough, clear formatting, change case and vertical alignment; PPTX round trip passed")


def check_themes(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    doc = tmp / "theme-v5.vdeck"
    title, body = b"Deck title", b"Body text"
    geometry = (727881, 909851, 10736239, 1213134, 727881, 2365612, 10736239, 3882030)
    record = (struct.pack("<QQI", 1, 2, len(title)) + title + struct.pack("<QI", 3, len(body)) + body
              + struct.pack("<8iQIBI", *geometry, 4, 0, 0, 0))
    raw = b"VISIDECK" + struct.pack("<II", 5, 1) + record
    doc.write_bytes(raw + struct.pack("<I", zlib.crc32(raw)))
    choice = tmp / "theme-picker"
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, doc, save_as_file=choice)

    def command(role):
        click_command(w, agent, agent.one(role))

    def role(name):
        return "design." + name.lower().replace(" ", "_")

    def check_editor(name):
        assert all(agent.one(role(n))["text"] == n for n in THEME_COLORS)
        current = [n for n in THEME_COLORS if agent.one(role(n))["checked"]]
        assert current == [name], current
        check_background(SLIDE_ROLE, name)

    def check_background(sheet_role, name):
        sheet = agent.one(sheet_role)
        assert sheet["kind"] == "rectangle"
        image = w.screenshot("theme-" + name.replace(" ", "-"))
        bounds = sheet["bounds"]
        x, y = int(bounds["x"] + 8), int(bounds["y"] + 8)
        i = image.bpp * x
        assert image.rows[y][i:i+3] == bytes.fromhex(THEME_COLORS[name][0]), (name, image.path)
        return image

    try:
        check_editor("Office Light")
        for name in ("Office Dark", "Slate", "Ocean", "Sand", "Office Light"):
            revision, depth = agent.status()
            command(role(name))
            assert agent.status() == (revision + 1, depth + 1)
            check_editor(name)
            command(PRESENT_ROLE)
            image = check_background("present.slide", name)
            for text_role, color in zip((PRESENT_TITLE_ROLE, PRESENT_BODY_ROLE), THEME_COLORS[name][1:3]):
                assert image.count(agent.one(text_role)["bounds"], tuple(bytes.fromhex(color))) > 15, (name, text_role)
            w.key("escape")
            w.settle()
        w.key("ctrl+z")
        w.settle()
        check_editor("Sand")
        w.key("ctrl+shift+z")
        w.settle()
        check_editor("Office Light")

        code, reply = agent.call("invoke", str(agent.one(role("Ocean"))["id"]), "activate")
        assert code == 0, reply
        w.settle()
        check_editor("Ocean")
        command("insert.rectangle")
        rect = agent.one("shape.rectangle")
        ocean_accent = tuple(bytes.fromhex(THEME_COLORS["Ocean"][3]))
        assert w.screenshot("new-ocean-rectangle").count(rect["bounds"], ocean_accent) > 100
        command(role("Office Dark"))
        assert w.screenshot("existing-ocean-rectangle").count(rect["bounds"], ocean_accent) > 100
        w.key("ctrl+s")
        w.settle()
        saved = doc.read_bytes()
        assert struct.unpack_from("<I", saved, 8)[0] == 10 and _v10_sections(saved)[b"MSTR"][10] == 1
        assert w.quit() == 0
        w = Window(binary, sock, capture, doc, save_as_file=choice)
        check_editor("Office Dark")
        for ext in ("pdf", "pptx"):
            choice.write_text(str(tmp / ("theme-output." + ext)))
            command("deck.export_" + ext)
        check_theme_exports(tmp)
    finally:
        w.close()
    print("[themes] all five palettes, v5 migration, history, driver, shape defaults, reopen and slide outputs passed")


def check_theme_exports(tmp: Path) -> None:
    expected = THEME_COLORS["Office Dark"][:3]
    with zipfile.ZipFile(tmp / "theme-output.pptx") as ppt:
        root = ET.fromstring(ppt.read("ppt/slides/slide1.xml"))
        ns = {"p": "http://schemas.openxmlformats.org/presentationml/2006/main",
              "a": "http://schemas.openxmlformats.org/drawingml/2006/main"}
        assert root.find(".//p:bg/p:bgPr/a:solidFill/a:srgbClr", ns).get("val") == expected[0]
        runs = {}
        for body in root.findall(".//p:txBody", ns):
            default = body.find("a:lstStyle/a:lvl1pPr/a:defRPr/a:solidFill/a:srgbClr", ns)
            for run in body.findall(".//a:r", ns):
                color = run.find("a:rPr/a:solidFill/a:srgbClr", ns)
                runs[run.findtext("a:t", namespaces=ns)] = (default if color is None else color).get("val")
        assert runs == {"Deck title": expected[1], "Body text": expected[2]}, runs

    if not shutil.which("soffice") or not shutil.which("pdftoppm"):
        print("[themes] skipped LibreOffice pixel checks: soffice and pdftoppm are required")
        return
    # Import each file into LibreOffice, render it back to PDF, then inspect
    # solid glyph interiors and the page background in that rendered output.
    for ext in ("pdf", "pptx"):
        dest = tmp / ("theme-render-" + ext)
        dest.mkdir()
        profile = (dest / "profile").as_uri()
        subprocess.run(["soffice", "-env:UserInstallation=" + profile, "--headless", "--convert-to",
                        "pdf", "--outdir", str(dest), str(tmp / ("theme-output." + ext))],
                       check=True, capture_output=True, timeout=60)
        bitmap = subprocess.check_output(["pdftoppm", "-f", "1", "-l", "1", "-r", "96",
                                         str(dest / "theme-output.pdf")])
        magic, _, scale, pixels = bitmap.split(b"\n", 3)
        assert magic == b"P6" and scale == b"255"
        for color in expected:
            rgb = bytes.fromhex(color)
            assert pixels.count(rgb * 2) >= 8, (ext, color)


def check_placeholder_layouts(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    # The Layout menu lists the deck's layouts. Two Content adds a second
    # body placeholder that edits, moves, undoes, saves, presents and
    # exports like the body.
    doc = tmp / "placeholder-layout.vdeck"
    custom = (600000, 700000, 8000000, 1100000, 1100000, 3000000, 5000000, 1400000)
    record = struct.pack("<QQIQI8iQII", 1, 2, 0, 3, 0, *custom, 4, 0, 0)
    raw = b"VISIDECK" + struct.pack("<II", 4, 1) + record
    doc.write_bytes(raw + struct.pack("<I", zlib.crc32(raw)))
    choice = tmp / "placeholder-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    try:
        command("slide.layout")
        for name in ("title_content", "title_slide", "section_header", "blank", "title_only", "two_content", "comparison"):
            assert on_screen(agent.one("layout." + name)), name
        w.key("escape")
        w.settle()
        assert not agent.any("slide.placeholder")
        rev, depth = agent.status()
        command("slide.layout")
        command("layout.two_content")
        assert agent.one("layout.two_content")["checked"]
        assert agent.status() == (rev + 1, depth + 1)
        right = agent.one("slide.placeholder")
        body = agent.one(BODY_ROLE)
        # The two columns sit side by side.
        assert right["canvas_bounds"]["x"] > body["canvas_bounds"]["x"] + body["canvas_bounds"]["width"] - 1
        assert agent.any("thumbnail.placeholder")

        # Typing into the new placeholder, through the window and a driver.
        w.click(*middle(right))
        w.text("Right column")
        w.settle()
        assert agent.one("slide.placeholder")["text"] == "Right column"
        code, info = agent.call("edits", str(right["id"]))
        assert code == 0, info
        names = [e["name"] for e in info["edits"]]
        for name in ("replace_text", "set_rect", "set_character_style", "set_text_color", "restack"):
            assert name in names, (name, names)
        code, reply = agent.call("commit", str(right["id"]), "set_character_style", str(info["revision"]), "text", "0,5,bold,on")
        assert code == 0, reply
        w.settle()

        # The column has the body's text menu: Bullets makes it a list in
        # one step, and Tab there indents rather than leaving the field.
        before = agent.status()
        w.right_click(*middle(agent.one("slide.placeholder")))
        w.settle()
        items = {e["role"]: e for e in agent.elements() if e["role"].startswith("text.") and on_screen(e)}
        for role in ("text.bullets", "text.increase_indent", "text.decrease_indent"):
            assert role in items, (role, sorted(items))
        w.click(*middle(items["text.bullets"]))
        w.settle()
        assert agent.one("slide.placeholder")["text"] == "- Right column"
        assert agent.status() == (before[0] + 1, before[1] + 1)
        w.click(*middle(agent.one("slide.placeholder")))
        w.settle()
        w.key("home")
        w.key("tab")
        w.settle()
        assert agent.one("slide.placeholder")["text"] == "  - Right column", agent.one("slide.placeholder")
        for _ in range(2):
            w.key("ctrl+z")
            w.settle()
        assert agent.one("slide.placeholder")["text"] == "Right column"

        # Saved, presented and exported with the slide.
        w.key("ctrl+s")
        w.settle()
        assert b"Right column" in doc.read_bytes()
        command(PRESENT_ROLE)
        shown = agent.one("present.placeholder")
        assert shown["text"] == "Right column"
        w.key("escape")
        w.settle()
        pdf = tmp / "placeholder-layout.pdf"
        choice.write_text(str(pdf))
        command("deck.export_pdf")
        assert b"Right column" in subprocess.check_output(["pdftotext", str(pdf), "-"])
        pptx = tmp / "placeholder-layout.pptx"
        choice.write_text(str(pptx))
        command("deck.export_pptx")
        with zipfile.ZipFile(pptx) as ppt:
            slide = ppt.read("ppt/slides/slide1.xml")
            assert b'<p:ph type="body" idx="2"/>' in slide and b">Right<" in slide and b" column<" in slide, slide

        # Back to Title and Content: the column has text, so it stays.
        command("slide.layout")
        command("layout.title_content")
        assert agent.one("slide.placeholder")["text"] == "Right column"
        # Undo returns through each step to the slide as it opened.
        for _ in range(12):
            if agent.status()[1] == depth:
                break
            w.key("ctrl+z")
            w.settle()
        assert agent.status()[1] == depth
        assert not agent.any("slide.placeholder")

        # The toolbar's New Slide picker lists the same layouts; Comparison
        # adds a slide with its three further placeholders, in one step.
        rev, depth = agent.status()
        w.click(*middle(agent.one("toolbar.layout")))
        w.settle()
        options = sorted(agent.elements("toolbar.layout.option"), key=lambda e: e["bounds"]["y"])
        assert [e["text"] for e in options] == ["Title and Content", "Title Slide", "Section Header", "Blank", "Title Only", "Two Content", "Comparison"], options
        w.click(*middle(options[6]))
        w.settle()
        assert agent.status() == (rev + 1, depth + 1)
        assert len(agent.elements("slide.placeholder")) == 3
        assert agent.one("layout.comparison")["checked"]
        w.key("ctrl+z")
        w.settle()
        assert not agent.any("slide.placeholder")

        # A rail row's Layout submenu lists them too and applies one there.
        w.right_click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        w.click(*middle(next(e for e in agent.elements("outline.layout_menu") if on_screen(e))))
        w.settle()
        sub = sorted([e for e in agent.elements() if e["role"].startswith("outline.layout.") and on_screen(e)],
                     key=lambda e: e["bounds"]["y"])
        assert [e["text"] for e in sub] == ["Title and Content", "Title Slide", "Section Header", "Blank", "Title Only", "Two Content", "Comparison"], sub
        assert sub[0]["checked"]
        w.click(*middle(sub[5]))
        w.settle()
        assert agent.one("layout.two_content")["checked"]
        assert len(agent.elements("slide.placeholder")) == 1
        w.key("ctrl+z")
        w.settle()
        assert agent.status()[1] == depth
    finally:
        w.close()


def check_slide_layouts(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    # An independent v4 document with two custom rectangles, empty fields and no shapes.
    doc = tmp / "legacy-layout.vdeck"
    custom = (600000, 700000, 8000000, 1100000, 1100000, 3000000, 5000000, 1400000)
    record = struct.pack("<QQIQI8iQII", 1, 2, 0, 3, 0, *custom, 4, 0, 0)
    raw = b"VISIDECK" + struct.pack("<II", 4, 1) + record
    doc.write_bytes(raw + struct.pack("<I", zlib.crc32(raw)))
    choice = tmp / "layout-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def boxes():
        return [agent.one(role)["canvas_bounds"] for role in (HEADLINE_ROLE, BODY_ROLE)]

    def check_emu(rects):
        sheet = agent.one("canvas.slide")["canvas_bounds"]
        for b, rect in zip(boxes(), (rects[:4], rects[4:])):
            x, y, width, height = rect
            expected = (sheet["x"] + x * sheet["width"] / 12192000,
                        sheet["y"] + y * sheet["height"] / 6858000,
                        width * sheet["width"] / 12192000, height * sheet["height"] / 6858000)
            assert all(abs(b[k] - v) < 0.02 for k, v in zip(("x", "y", "width", "height"), expected)), (b, expected)

    def undo():
        w.key("ctrl+z")
        w.settle()

    try:
        check_emu(custom)
        presets = {
            "title_slide": (1524000, 2000250, 9144000, 1371600, 1524000, 3600450, 9144000, 914400),
            "title_content": (727881, 909851, 10736239, 1213134, 727881, 2365612, 10736239, 3882030),
            "section_header": (727881, 4572000, 10736239, 1143000, 727881, 5829300, 10736239, 685800),
        }
        for name, rects in presets.items():
            rev, depth = agent.status()
            command("slide.layout")
            item = agent.one("layout." + name)
            assert on_screen(item)
            command("layout." + name)
            assert agent.one("layout." + name)["checked"]
            assert sum(agent.one("layout." + key)["checked"] for key in presets) == 1
            check_emu(rects)
            assert agent.status() == (rev + 1, depth + 1)
            undo()
            check_emu(custom)
            assert agent.status() == (rev + 2, depth)
        command("slide.reset")
        check_emu(presets["title_content"])
        b = agent.one(BODY_ROLE)["bounds"]
        x, y = b["x"] + 1, b["y"] + 25
        w.control(f"down {x} {y}")
        w.control(f"move {x+23} {y+17}")
        w.control(f"up {x+23} {y+17}")
        w.settle()
        dragged = boxes()
        assert abs(dragged[1]["x"] - dragged[0]["x"]) > 5
        command("slide.reset")
        check_emu(presets["title_content"])
        undo()
        assert boxes() == dragged

        for role, hint, text in ((HEADLINE_ROLE, "title.placeholder", "Click to add title"),
                                 (BODY_ROLE, "body.placeholder", "Click to add text")):
            field = agent.one(role)
            assert field["text"] == "" and not agent.any(hint)
            assert all(el["text"] != text for el in agent.elements())
            w.click(*middle(field))
            empty = w.screenshot(role + "-hint")
            w.text(" ")
            w.settle()
            blank = w.screenshot(role + "-space")
            pixels = lambda img: [p for _, _, p in img.pixels(field["bounds"], inset=5)]
            assert sum(a != b for a, b in zip(pixels(empty), pixels(blank))) > 50
            undo()
            assert agent.one(role)["text"] == ""
        w.key("ctrl+s")
        w.settle()
        for hint in (b"Click to add title", b"Click to add text"):
            assert hint not in doc.read_bytes()
        pdf = tmp / "empty-layout.pdf"
        choice.write_text(str(pdf))
        command("deck.export_pdf")
        pdf_text = subprocess.check_output(["pdftotext", str(pdf), "-"])
        assert b"Click to add" not in pdf_text
        command(PRESENT_ROLE)
        assert not agent.any("title.placeholder") and not agent.any("body.placeholder")
        w.key("escape")
        w.settle()
        pptx = tmp / "empty-layout.pptx"
        choice.write_text(str(pptx))
        command("deck.export_pptx")
        with zipfile.ZipFile(pptx) as ppt:
            slide = ppt.read("ppt/slides/slide1.xml")
            assert b"Click to add title" not in slide and b"Click to add text" not in slide
        large = tmp / "large-picture.png"
        with large.open("wb") as image:
            image.truncate(25_000_001)
        before = agent.status()
        choice.write_text(str(large))
        command("insert.picture")
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Picture exceeds the 25 MB limit."
        assert not agent.any("shape.picture") and agent.status() == before
    finally:
        w.close()


def check_hide_slides(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Slide > Hide Slide and the rail's context menu hide a slide in one undo
    step; the rail marks it; Present and PDF export skip it; PPTX keeps it
    with show="0"; the flag survives save and reopen; an agent can set it."""
    doc = tmp / "hide-slides.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "hide-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def rows():
        return agent.elements(TITLE_ROLE)

    def select(i):
        w.click(*middle(rows()[i]))
        w.settle()

    def badges():
        return agent.any("thumbnail.hidden")

    try:
        titles = [r["text"] for r in rows()]
        assert len(titles) == 4, titles
        assert not badges() and not agent.one("slide.hide")["checked"]
        select(1)
        before = w.screenshot("hide-before")
        sheet = agent.elements("thumbnail.background")[1]["bounds"]
        rev, depth = agent.status()
        command("slide.hide")
        assert agent.status() == (rev + 1, depth + 1)
        assert agent.one("slide.hide")["checked"]
        marks = badges()
        assert len(marks) == 1 and marks[0]["text"] == "Hidden slide", marks
        assert marks[0]["bounds"] == sheet, (marks[0], sheet)
        after = w.screenshot("hide-after")
        changed = sum(a != b for (_, _, a), (_, _, b) in zip(before.pixels(sheet, inset=2), after.pixels(sheet, inset=2)))
        assert changed > 50, f"the hidden thumbnail is not dimmed ({after.path})"
        assert len(rows()) == 4, "a hidden slide stays in the rail"

        w.key("ctrl+z")
        w.settle()
        assert not badges() and not agent.one("slide.hide")["checked"] and agent.status() == (rev + 2, depth)
        w.key("ctrl+shift+z")
        w.settle()
        assert len(badges()) == 1 and agent.one("slide.hide")["checked"]

        # The rail's context menu hides another slide, checked in its menu.
        w.right_click(*middle(rows()[3]))
        w.settle()
        item = next(e for e in agent.elements("outline.hide_slide") if on_screen(e))
        assert (item["text"], item["kind"]) == ("Hide Slide", "button") and not item.get("checked"), item
        w.click(*middle(item))
        w.settle()
        assert len(badges()) == 2
        w.right_click(*middle(rows()[3]))
        w.settle()
        item = next(e for e in agent.elements("outline.hide_slide") if on_screen(e))
        assert item.get("checked"), item
        w.key("escape")
        w.settle()

        # Present from the first slide skips both hidden slides.
        w.key("f5")
        w.settle()
        shown = [agent.one(PRESENT_TITLE_ROLE)["text"]]
        while True:
            w.key("right")
            w.settle()
            if agent.any(PRESENT_END_ROLE):
                break
            shown.append(agent.one(PRESENT_TITLE_ROLE)["text"])
        assert shown == [titles[0], titles[2]], (shown, titles)
        w.key("escape")
        w.settle()

        # PDF leaves hidden slides out; PPTX marks them.
        pdf = tmp / "hide-slides.pdf"
        choice.write_text(str(pdf))
        command("deck.export_pdf")
        info = subprocess.check_output(["pdfinfo", str(pdf)], text=True)
        assert re.search(r"^Pages:\s+2$", info, re.M), info
        text = subprocess.check_output(["pdftotext", str(pdf), "-"], text=True)
        assert titles[0] in text and titles[1] not in text, text
        pptx = tmp / "hide-slides.pptx"
        choice.write_text(str(pptx))
        command("deck.export_pptx")
        with zipfile.ZipFile(pptx) as ppt:
            marked = [b'show="0"' in ppt.read(f"ppt/slides/slide{i}.xml") for i in range(1, 5)]
        assert marked == [False, True, False, True], marked

        # An agent shows slide 4 again through the advertised edit.
        select(3)
        slide_id = agent.one(SLIDE_ROLE)["id"]
        code, edits = agent.call("edits", str(slide_id))
        assert code == 0 and {"name": "set_hidden", "argument": "text"} in edits["edits"], edits
        code, reply = agent.call("commit", str(slide_id), "set_hidden", str(edits["revision"]), "text", "false")
        assert code == 0, reply
        w.settle()
        assert len(badges()) == 1 and not agent.one("slide.hide")["checked"]

        w.key("ctrl+s")
        w.settle()
    finally:
        w.close()

    # The flag survives save and reopen.
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    try:
        marks = badges()
        assert len(marks) == 1 and marks[0]["bounds"] == agent.elements("thumbnail.background")[1]["bounds"], marks
        select(1)
        assert agent.one("slide.hide")["checked"]
        print("[hide] Hide Slide toggled in one undo step with a check mark and a dimmed rail thumbnail; "
              "Present showed only the shown slides; PDF had 2 pages; PPTX marked slides 2 and 4; reopened hidden")
    finally:
        w.close()


def check_picture_fill(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    quadrants = [(197, 40, 62), (25, 156, 70), (29, 61, 190), (221, 167, 30)]
    probes = [(0.03, 0.25, 0), (0.30, 0.03, 0), (0.97, 0.25, 1),
              (0.03, 0.75, 2), (0.70, 0.97, 3), (0.97, 0.75, 3)]

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    def check_pixels(label, sample):
        for x, y, region in probes:
            actual = sample(x, y)
            assert close(actual, quadrants[region]), (label, x, y, actual, quadrants[region])

    for name, width, height, left, top in (("portrait", 160, 180, 0, 45), ("landscape", 320, 90, 80, 0)):
        root = tmp / ("fill-" + name)
        root.mkdir()
        source = root / "source.png"
        scanlines = bytearray()
        for y in range(height):
            scanlines.append(0)
            for x in range(width):
                i, j = x-left, y-top
                color = (33, 33, 33)
                if 0 <= i < 160 and 0 <= j < 90:
                    color = quadrants[int(i >= 80) + 2*int(j >= 45)]
                scanlines.extend(color)
        source.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) +
                           chunk(b"IDAT", zlib.compress(scanlines)) + chunk(b"IEND", b""))
        doc, chooser = root / "photo.vdeck", root / "choice"
        chooser.write_text(str(source))
        write_document(doc, [(1, 2, "")])
        agent = Agent(client, sock)
        w = Window(binary, sock, capture, doc, save_as_file=chooser)

        def command(role):
            click_command(w, agent, agent.one(role))

        def canvas_pixels(role, baseline=None):
            bounds = agent.one(role)["bounds"]
            shot = w.screenshot(name + "-" + role)
            def sample(x, y):
                row = shot.rows[int(bounds["y"] + y*bounds["height"])]
                i = shot.bpp * int(bounds["x"] + x*bounds["width"])
                return tuple(row[i:i+3])
            check_pixels(role, sample)
            if baseline:
                # The area outside the slide or thumbnail keeps its original pixels.
                for u, v in ((-4, bounds["height"]/2), (bounds["width"]+4, bounds["height"]/2),
                             (bounds["width"]/2, -4), (bounds["width"]/2, bounds["height"]+4)):
                    x, y = round(bounds["x"] + u), round(bounds["y"] + v)
                    if 0 <= x < shot.width and 0 <= y < shot.height:
                        i = x*shot.bpp
                        assert shot.rows[y][i:i+3] == baseline.rows[y][i:i+3], (name, role, x, y)


        try:
            command("slide.layout")
            command("layout.blank")
            background = w.screenshot(name + "-empty-slide")
            command("insert.picture")
            original = agent.one("shape.picture")["bounds"]
            x, y = (round(original[k] + original[d] - 2) for k, d in (("x", "width"), ("y", "height")))
            w.batch(f"down {x} {y}", f"move {x+45} {y+3}", f"up {x+45} {y+3}")
            w.settle()
            resized = agent.one("shape.picture")["bounds"]
            assert resized["width"] > original["width"] + 5, (original, resized)
            assert abs(resized["width"] - resized["height"]*width/height) < 2, resized
            before = agent.status()
            command("picture.fill_slide")
            assert agent.status() == (before[0]+1, before[1]+1)
            w.key("ctrl+z")
            w.settle()
            assert agent.one("shape.picture")["bounds"] == resized
            w.key("ctrl+shift+z")
            w.key("ctrl+s")
            w.settle()
            assert w.quit() == 0
            assert struct.unpack_from("<I", doc.read_bytes(), 8)[0] == 10
            w = Window(binary, sock, capture, doc, save_as_file=chooser)
            canvas_pixels(SLIDE_ROLE, background)
            canvas_pixels("thumbnail.background", background)
            command(PRESENT_TOOLBAR_ROLE)
            canvas_pixels("present.slide")
            w.key("escape")
            w.settle()
            for ext in ("pdf", "pptx"):
                chooser.write_text(str(root / ("photo." + ext)))
                command("deck.export_" + ext)
            assert w.quit() == 0
            w = Window(binary, sock, capture, root / "photo.pptx")
            canvas_pixels(SLIDE_ROLE)
            canvas_pixels("thumbnail.background")
            # Moving the full picture back to the origin reveals the dark
            # source pixels that were outside the slide in the centered view.
            picture = agent.one("shape.picture")["id"]
            full_w, full_h = (12192000, 13716000) if top else (24384000, 6858000)
            code, edits = agent.call("edits", str(picture))
            assert code == 0
            assert agent.call("commit", str(picture), "set_rect", str(edits["revision"]),
                              "rect", "0", "0", str(full_w), str(full_h))[0] == 0
            w.settle()
            shot = w.screenshot(name + "-panned")
            for role in (SLIDE_ROLE, "thumbnail.background"):
                b = agent.one(role)["bounds"]
                x, y = int(b["x"] + b["width"]*0.08), int(b["y"] + b["height"]*0.08)
                assert close(tuple(shot.rows[y][x*shot.bpp:][:3]), (33, 33, 33)), role
            assert w.quit() == 0
        finally:
            w.close()
        with zipfile.ZipFile(root / "photo.pptx") as ppt:
            assert ppt.read("ppt/media/image1.png") == source.read_bytes()
            crop = ET.fromstring(ppt.read("ppt/slides/slide1.xml")).find(".//{*}srcRect")
            assert crop is not None
            assert tuple(int(crop.get(k)) for k in "ltrb") == ((0, 25000, 0, 25000) if top else (25000, 0, 25000, 0))
        render = root / "libreoffice"
        render.mkdir()
        subprocess.run(["soffice", "-env:UserInstallation=" + (render/"profile").as_uri(),
                        "--headless", "--convert-to", "pdf", "--outdir", str(render), str(root/"photo.pptx")],
                       capture_output=True, check=True, timeout=60)
        for pdf in (root / "photo.pdf", render / "photo.pdf"):
            ppm = subprocess.check_output(["pdftoppm", "-singlefile", "-r", "72", str(pdf)])
            magic, size, limit, pixels = ppm.split(b"\n", 3)
            assert magic == b"P6" and limit == b"255"
            pw, ph = map(int, size.split())
            def pdf_pixel(x, y):
                i = 3*(int(y*ph)*pw + int(x*pw))
                return tuple(pixels[i:i+3])
            check_pixels(pdf, pdf_pixel)
    print("[pictures] portrait and landscape crops survive undo, save and reopen in editor, thumbnail, Present, PDF and PPTX")


def check_more_shapes(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Insert > Shapes (#53), in light and dark: the submenu inserts a
    triangle as one undo step, drawn as a triangle; its yellow handle moves
    the apex as one undo step; an agent inserts every other preset; the
    slide, its thumbnail and Present draw each one's outline; a shape takes
    text; .pptx export names each preset."""
    for scheme in ("light", "dark"):
        root = tmp / ("more-shapes-" + scheme)
        root.mkdir()
        doc, choice = root / "shapes.vdeck", root / "choice"
        write_document(doc, [(1, 2, "")])
        agent = Agent(client, sock)
        w = Window(binary, sock, capture, doc, save_as_file=choice)

        def colour_at(shot, b, fx, fy):
            row = shot.rows[int(b["y"] + fy*b["height"])]
            i = shot.bpp * int(b["x"] + fx*b["width"])
            return tuple(row[i:i+3])

        def outlines():
            return [el for el in agent.any("shape.outline") if el["kind"] == "path"]

        try:
            w.control("resize 1600x900")
            w.control(f"appearance scheme={scheme}")
            w.settle()
            click_command(w, agent, agent.one("slide.layout"))
            click_command(w, agent, agent.one("layout.blank"))
            assert agent.one("insert.shapes")["text"] == "Shapes"

            # The submenu, open.
            open_menu(w, agent, "Insert")
            px, py = middle(agent.one("insert.shapes"))
            w.control(f"hover {px:.2f} {py:.2f}")
            w.settle()
            items = sorted((agent.one("insert." + kind) for kind in PRESET_SHAPES), key=lambda el: el["bounds"]["y"])
            assert all(on_screen(el) for el in items), items
            assert [el["text"] for el in items] == ["Rounded Rectangle", "Triangle", "Right Arrow", "Left Arrow", "Up Arrow",
                                                   "Down Arrow", "Chevron", "Star", "Speech Bubble"], items
            w.screenshot(f"shapes-menu-{scheme}")
            w.key("escape")
            w.key("escape")
            w.settle()

            # Insert > Shapes > Triangle: one undo step, drawn as a triangle.
            rev, depth = agent.status()
            click_command(w, agent, agent.one("insert.triangle"))
            assert agent.status() == (rev + 1, depth + 1), agent.status()
            tri = agent.one("shape.rectangle")
            assert len(outlines()) == 1, outlines()
            sheet = agent.one(SLIDE_ROLE)["bounds"]
            shot = w.screenshot(f"triangle-{scheme}")
            paper = colour_at(shot, sheet, 0.02, 0.98)
            b = tri["bounds"]
            assert close(colour_at(shot, b, 0.08, 0.15), paper), "the triangle's top corners are the slide"
            assert not close(colour_at(shot, b, 0.5, 0.8), paper), "the triangle is filled"
            assert any(el["role"] == "thumbnail.rectangle" and el["kind"] == "path" for el in agent.elements()), "the thumbnail draws the triangle"

            # The yellow handle moves the apex left, as one undo step.
            handle = agent.one("shape.adjust_handle")
            hx, hy = middle(handle)
            to = hx - 0.3*b["width"]
            _, depth = agent.status()
            w.batch(f"down {hx:.2f} {hy:.2f}", f"move {to:.2f} {hy:.2f}", f"up {to:.2f} {hy:.2f}")
            w.settle()
            assert agent.status()[1] == depth + 1, agent.status()
            hx2, _ = middle(agent.one("shape.adjust_handle"))
            assert abs(hx2 - to) < 3, (hx2, to)
            shot = w.screenshot(f"triangle-adjusted-{scheme}")
            assert not close(colour_at(shot, b, 0.24, 0.3), paper), "the apex moved left"
            w.key("ctrl+z")
            w.settle()
            assert agent.status()[1] == depth
            w.key("delete")
            w.settle()
            assert not agent.any("shape.outline")

            # An agent inserts every preset, in a three by three grid.
            slide_id = agent.one(SLIDE_ROLE)["id"]
            for i, kind in enumerate(PRESET_SHAPES):
                code, info = agent.call("edits", str(slide_id))
                assert code == 0 and {"name": "insert_shape", "argument": "text"} in info["edits"], info
                x, y = 532000 + (i % 3) * 4064000, 243000 + (i // 3) * 2286000
                code, reply = agent.call("commit", str(slide_id), "insert_shape", str(info["revision"]), "text", f"{kind} {x},{y},3000000,1800000")
                assert code == 0, (kind, reply)
            w.settle()
            assert len(agent.elements("shape.rectangle")) == 9
            assert len(outlines()) == 8, outlines()

            # Any shape takes text.
            star = agent.elements("shape.rectangle")[7]
            w.double_click(*middle(star))
            w.settle()
            w.text("Go")
            w.key("escape")
            w.settle()
            assert [e["text"] for e in agent.any("shape.text")] == ["Go"], agent.any("shape.text")
            w.click(sheet["x"] + 4, sheet["y"] + 4)
            w.settle()
            w.screenshot(f"more-shapes-{scheme}")

            w.key("f5")
            w.settle()
            assert sum(1 for el in agent.elements() if el["kind"] == "path" and on_screen(el)) >= 8
            w.screenshot(f"more-shapes-present-{scheme}")
            w.key("escape")
            w.settle()

            if scheme == "light":
                pptx = root / "shapes.pptx"
                choice.write_text(str(pptx))
                click_command(w, agent, agent.one("deck.export_pptx"))
                with zipfile.ZipFile(pptx) as ppt:
                    xml = ET.fromstring(ppt.read("ppt/slides/slide1.xml"))
                    prst = [g.get("prst") for g in xml.iter("{http://schemas.openxmlformats.org/drawingml/2006/main}prstGeom")]
                    for name in ("roundRect", "triangle", "rightArrow", "leftArrow", "upArrow", "downArrow", "chevron", "star5", "wedgeRoundRectCallout"):
                        assert name in prst, (name, prst)
            assert w.quit() == 0
        finally:
            w.close()
    print("[more shapes] Insert > Shapes inserted a triangle drawn as one, its yellow handle moved the apex in one undo step, an agent inserted every preset, the slide, thumbnail and Present drew each outline, a star took text, and .pptx named every preset, in Light and Dark")


def check_crop_and_size(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Crop and Size and Position (#82), from the Picture Format tab, in
    Light and Dark: crop mode's handles crop the picture, Enter keeps it as
    one undo step, the editor and .pptx show the crop, Reset Picture brings
    the whole image back, and Size and Position sets an exact width with
    the aspect ratio locked, also one undo step."""
    quadrants = [(197, 40, 62), (25, 156, 70), (29, 61, 190), (221, 167, 30)]

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    toolbar = tmp / "crop-ribbon.txt"
    toolbar.write_text("ribbon\n", encoding="utf-8")
    for scheme in ("light", "dark"):
        root = tmp / ("crop-" + scheme)
        root.mkdir()
        source = root / "source.png"
        scanlines = bytearray()
        for y in range(90):
            scanlines.append(0)
            for x in range(160):
                scanlines.extend(quadrants[int(x >= 80) + 2*int(y >= 45)])
        source.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 160, 90, 8, 2, 0, 0, 0)) +
                           chunk(b"IDAT", zlib.compress(scanlines)) + chunk(b"IEND", b""))
        config = root / "config"
        (config / "visideck").mkdir(parents=True)
        (config / "visideck" / "appearance.txt").write_text(scheme + "\n", encoding="utf-8")
        doc, chooser = root / "crop.vdeck", root / "choice"
        chooser.write_text(str(source))
        write_document(doc, [(1, 2, "")])
        agent = Agent(client, sock)
        w = Window(binary, sock, capture, doc, save_as_file=chooser, config_home=config,
                   env={"VISIDECK_TOOLBAR_SETTINGS": str(toolbar)})

        def press(role):
            w.click(*middle(agent.one(role)))
            w.settle()

        def colour_at(shot, b, fx, fy):
            row = shot.rows[int(b["y"] + fy*b["height"])]
            i = shot.bpp * int(b["x"] + fx*b["width"])
            return tuple(row[i:i+3])

        try:
            w.control("resize 1600x900")
            w.settle()
            click_command(w, agent, agent.one("slide.layout"))
            click_command(w, agent, agent.one("layout.blank"))
            click_command(w, agent, agent.one("insert.picture"))
            original = agent.one("shape.picture")["bounds"]
            press("ribbon.tab.picture_format")
            for role in ("ribbon.picture.crop", "ribbon.picture.crop_fill", "ribbon.picture.crop_fit",
                         "ribbon.picture.crop_menu", "ribbon.picture.reset", "ribbon.format.size_position"):
                assert agent.any(role), role

            # Crop mode: eight handles on the frame; drag the right edge in by 30%.
            press("ribbon.picture.crop")
            assert len(agent.elements("crop.handle")) == 8
            frame = agent.one("crop.frame")["bounds"]
            x, y = frame["x"] + frame["width"] - 1, frame["y"] + frame["height"]/2
            to = x - 0.3*frame["width"]
            w.batch(f"down {x:.2f} {y:.2f}", f"move {to:.2f} {y:.2f}", f"up {to:.2f} {y:.2f}")
            w.settle()
            assert len(agent.elements("crop.shade")) == 1, agent.elements("crop.shade")
            w.screenshot(f"crop-mode-{scheme}")
            before = agent.status()
            w.key("enter")
            w.settle()
            assert not agent.any("crop.handle")
            assert agent.status() == (before[0]+1, before[1]+1), (before, agent.status())
            cropped = agent.one("shape.picture")["bounds"]
            assert abs(cropped["width"] - 0.7*original["width"]) < 4, (original, cropped)
            assert abs(cropped["x"] - original["x"]) < 2 and abs(cropped["height"] - original["height"]) < 2
            shot = w.screenshot(f"cropped-{scheme}")
            # The left 70% of the image: red and green above, blue and yellow below.
            for fx, fy, want in ((0.1, 0.25, 0), (0.9, 0.25, 1), (0.1, 0.75, 2), (0.9, 0.75, 3)):
                got = colour_at(shot, cropped, fx, fy)
                assert close(got, quadrants[want]), (scheme, fx, fy, got)

            if scheme == "light":
                pptx = root / "crop.pptx"
                chooser.write_text(str(pptx))
                click_command(w, agent, agent.one("deck.export_pptx"))
                with zipfile.ZipFile(pptx) as ppt:
                    rect = ET.fromstring(ppt.read("ppt/slides/slide1.xml")).find(".//{*}srcRect")
                    assert rect is not None and abs(int(rect.get("r")) - 30000) < 300 and rect.get("l") in (None, "0"), rect.attrib
                    assert ppt.read("ppt/media/image1.png") == source.read_bytes()

            # Reset Picture shows the whole image again.
            press("ribbon.picture.reset")
            assert same_box(agent.one("shape.picture")["bounds"], original, 2), agent.one("shape.picture")

            # Size and Position: 4 inches wide, the height following.
            press("ribbon.format.size_position")
            assert agent.any("size.panel")
            lock = agent.one("size.lock_aspect")
            assert lock.get("toggle") == "on", lock
            press("size.width")
            w.key("ctrl+a")
            w.text("4in")
            w.settle()
            assert agent.one("size.height")["text"] == '2.25"', agent.one("size.height")
            w.screenshot(f"size-dialog-{scheme}")
            before = agent.status()
            press("size.apply")
            assert not agent.any("size.panel")
            assert agent.status() == (before[0]+1, before[1]+1), (before, agent.status())
            sized, sheet = agent.one("shape.picture")["bounds"], agent.one(SLIDE_ROLE)["bounds"]
            assert abs(sized["width"] / sheet["width"] - 4/(12192000/914400)) < 0.004, (sized, sheet)
            assert abs(sized["width"] / sized["height"] - 160/90) < 0.02, sized

            # The picture's context menu has Crop and Size and Position….
            w.right_click(*middle(agent.one("shape.picture")))
            w.settle()
            items = {el["role"]: el for el in agent.elements() if el["role"] in ("object.crop", "object.size_position") and on_screen(el)}
            assert set(items) == {"object.crop", "object.size_position"}, items
            w.key("escape")
            w.settle()
            assert w.quit() == 0
        finally:
            w.close()
    print("[crop] crop mode handles, Enter, Reset Picture, .pptx source rectangle and Size and Position with a locked aspect ratio passed in Light and Dark")


def check_alt_text(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Alt text for pictures (#28), in Light and Dark: the Picture Format
    tab's Alt Text button opens the dialog, typing and OK is one undo step,
    the picture's element (and so its accessible name) and Selection Pane
    row carry the description, a driver reads it and sets it through the
    edit bridge, Mark as decorative clears it, and it survives .pptx export
    and save and reopen."""
    toolbar = tmp / "alt-ribbon.txt"
    toolbar.write_text("ribbon\n", encoding="utf-8")
    source = Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"
    for scheme in ("light", "dark"):
        root = tmp / ("alt-" + scheme)
        root.mkdir()
        config = root / "config"
        (config / "visideck").mkdir(parents=True)
        (config / "visideck" / "appearance.txt").write_text(scheme + "\n", encoding="utf-8")
        doc, chooser = root / "alt.vdeck", root / "choice"
        chooser.write_text(str(source))
        write_document(doc, [(1, 2, "")])
        agent = Agent(client, sock)
        env = {"VISIDECK_TOOLBAR_SETTINGS": str(toolbar)}
        w = Window(binary, sock, capture, doc, save_as_file=chooser, config_home=config, env=env)

        def press(role):
            w.click(*middle(agent.one(role)))
            w.settle()

        try:
            w.control("resize 1600x900")
            w.settle()
            click_command(w, agent, agent.one("slide.layout"))
            click_command(w, agent, agent.one("layout.blank"))
            click_command(w, agent, agent.one("insert.picture"))
            assert agent.one("shape.picture").get("text", "") == ""
            press("ribbon.tab.picture_format")
            assert agent.any("ribbon.picture.alt_text")

            # Type a description and press OK: one undo step.
            press("ribbon.picture.alt_text")
            assert agent.any("alt_text.panel")
            assert agent.one("alt_text.decorative").get("toggle") == "off"
            press("alt_text.description")
            w.text("Quarterly sales, rising")
            w.settle()
            assert agent.one("alt_text.description")["text"] == "Quarterly sales, rising"
            w.screenshot(f"alt-text-dialog-{scheme}")
            before = agent.status()
            press("alt_text.ok")
            assert not agent.any("alt_text.panel")
            assert agent.status() == (before[0]+1, before[1]+1), (before, agent.status())
            pic = agent.one("shape.picture")
            assert pic["text"] == "Quarterly sales, rising", pic

            # The Selection Pane shows its first words.
            click_command(w, agent, agent.one("view.toggle_selection_pane"))
            await_state(lambda: any(r["text"].startswith("Picture 1: Quarterly sales") for r in agent.any("selection_pane.row")),
                        "the picture's row shows its alt text")
            w.screenshot(f"alt-text-pane-{scheme}")
            click_command(w, agent, agent.one("view.toggle_selection_pane"))

            # Undo takes it away, redo puts it back.
            w.key("ctrl+z")
            w.settle()
            assert agent.one("shape.picture").get("text", "") == ""
            w.key("ctrl+shift+z")
            w.settle()
            assert agent.one("shape.picture")["text"] == "Quarterly sales, rising"

            # A driver sees the edits and sets the description in one step.
            code, info = agent.call("edits", str(pic["id"]))
            assert code == 0, info
            names = [e["name"] for e in info["edits"]]
            assert "set_alt_text" in names and "set_decorative" in names, names
            before = agent.status()
            code, reply = agent.call("commit", str(pic["id"]), "set_alt_text", str(info["revision"]), "text", "Sales chart: Q1 to Q4 & beyond")
            assert code == 0, reply
            w.settle()
            assert agent.one("shape.picture")["text"] == "Sales chart: Q1 to Q4 & beyond"
            assert agent.status() == (before[0]+1, before[1]+1), (before, agent.status())

            if scheme == "light":
                pptx = root / "alt.pptx"
                chooser.write_text(str(pptx))
                click_command(w, agent, agent.one("deck.export_pptx"))
                with zipfile.ZipFile(pptx) as ppt:
                    c_nv = ET.fromstring(ppt.read("ppt/slides/slide1.xml")).find(".//{*}pic/{*}nvPicPr/{*}cNvPr")
                    assert c_nv is not None and c_nv.get("descr") == "Sales chart: Q1 to Q4 & beyond", c_nv.attrib

            # The picture's context menu opens the dialog; Mark as decorative clears the description.
            w.right_click(*middle(agent.one("shape.picture")))
            w.settle()
            item = next(el for el in agent.elements("object.alt_text") if on_screen(el))
            assert item["text"] == "Alt Text…", item
            w.click(*middle(item))
            w.settle()
            assert agent.one("alt_text.description")["text"] == "Sales chart: Q1 to Q4 & beyond"
            press("alt_text.decorative")
            assert agent.one("alt_text.decorative").get("toggle") == "on"
            w.screenshot(f"alt-text-decorative-{scheme}")
            press("alt_text.ok")
            assert not agent.any("alt_text.panel")
            assert agent.one("shape.picture").get("text", "") == ""
            w.key("ctrl+z")
            w.settle()

            # Escape changes nothing.
            w.right_click(*middle(agent.one("shape.picture")))
            w.settle()
            w.click(*middle(next(el for el in agent.elements("object.alt_text") if on_screen(el))))
            w.settle()
            before = agent.status()
            w.key("escape")
            w.settle()
            assert not agent.any("alt_text.panel") and agent.status() == before

            # Saved and opened again, the description is there.
            click_command(w, agent, agent.one(SAVE_ROLE))
            assert w.quit() == 0
            w = Window(binary, sock, capture, doc, config_home=config, env=env)
            w.settle()
            assert agent.one("shape.picture")["text"] == "Sales chart: Q1 to Q4 & beyond"
            assert w.quit() == 0
        finally:
            w.close()
    print("[alt text] Alt Text dialog, OK and undo, Selection Pane name, driver edits, decorative, .pptx descr and save and reopen passed in Light and Dark")


def await_state(predicate, description, timeout=6):
    deadline = time.monotonic() + timeout
    while True:
        value = predicate()
        if value:
            return value
        assert time.monotonic() < deadline, description
        time.sleep(0.015)


def check_key_dispatch(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    from unittest.mock import patch

    config = tmp / "keyboard-config"
    keymap = config / "visideck" / "keymap.json"
    keymap.parent.mkdir(parents=True)
    with patch.dict(os.environ, XDG_CONFIG_HOME=str(config), DAGDA_SPELL_PROVIDER="bundled"):
        w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply["ok"], reply
        return reply

    def action(name):
        return next(a for a in raw("actions")["actions"] if a["name"] == name)

    def press(key):
        w.key(key)
        w.settle()

    def position(n, total):
        await_state(lambda: agent.one("status.position")["text"] == f"Slide {n} of {total}", "slide position")

    try:
        position(1, 2)
        assert action("deck.add_slide")["keys"] == "Ctrl+M"
        press("ctrl+m")
        position(3, 3)
        press("ctrl+d")
        position(4, 4)
        for _ in range(8):
            press("ctrl+m")
        position(12, 12)
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        press("ctrl+a")
        w.text("Last slide")
        press("f5")
        await_state(lambda: agent.one("present.title")["text"] == "Quarterly results", "F5 from start")
        # Driver edits must leave the person's running presentation alone.
        agent.call("raw", json.dumps({"op": "perform", "action": "present.black"}))
        assert agent.any("present.title") and not agent.any("present.blank")
        for key, color in (("b", (0, 0, 0)), ("w", (255, 255, 255))):
            press(key)
            blank = agent.one("present.blank")["bounds"]
            frame = w.screenshot("present-blank-" + key)
            x, y = middle({"bounds": blank})
            pixels = list(frame.pixels(dict(x=int(x), y=int(y), width=1, height=1)))
            assert pixels[0][2] == color, pixels
        press("w")
        assert agent.any("present.title")
        press("1")
        press("2")
        press("enter")
        assert agent.one("present.title")["text"] == "Last slide"
        press("escape")
        position(12, 12)
        press("shift+f5")
        assert agent.one("present.title")["text"] == "Last slide"
        press("escape")

        w.click(*middle(agent.one(BODY_ROLE)))
        w.text("Recieve")
        press("ctrl+a")
        for key, role in (("ctrl+e", "center"), ("ctrl+r", "right"), ("ctrl+l", "left")):
            press(key)
            assert agent.one("toolbar.align_" + role)["toggle"] == "on"
        press("ctrl+shift+period")
        assert agent.one("toolbar.point_size")["text"] == "24"
        press("ctrl+shift+comma")
        assert agent.one("toolbar.point_size")["text"] == "22"
        press("home")
        press("shift+f10")
        row = next(el for el in agent.elements("spelling.suggestion") if el["text"] == "Receive")
        w.click(*middle(row))
        await_state(lambda: agent.one(BODY_ROLE)["text"] == "Receive", "spelling correction")
        press("ctrl+z")
        assert agent.one(BODY_ROLE)["text"] == "Recieve"
        assert "spelling" in agent.one(HEADLINE_ROLE)
        click_command(w, agent, agent.one(STATUS_NOTES_ROLE))
        assert "spelling" in agent.one(NOTES_ROLE)

        click_command(w, agent, agent.one("insert.rectangle"))
        shape = lambda: agent.one("shape.rectangle")["canvas_bounds"]
        w.click(*middle(agent.one("shape.rectangle")))
        x0 = shape()["x"]
        depth = agent.status()[1]
        press("right")
        step = shape()["x"] - x0
        assert step > 0 and agent.status()[1] == depth + 1
        press("shift+right")
        assert abs(shape()["x"] - x0 - 11*step) < 0.02 and agent.status()[1] == depth + 2
        press("ctrl+z")
        assert abs(shape()["x"] - x0 - step) < 0.02

        # With the object selected, Ctrl+Enter reaches the app and cycles
        # the title and body frames. Dagda #251 covers text input focus.
        press("ctrl+enter")
        title_frame = agent.one("box.frame")["canvas_bounds"]
        press("ctrl+enter")
        body_frame = agent.one("box.frame")["canvas_bounds"]
        assert title_frame["y"] < body_frame["y"]
        press("ctrl+enter")
        assert same_box(agent.one("box.frame")["canvas_bounds"], title_frame)
        w.click(*middle(agent.one("shape.rectangle")))

        # #251: Dagda reserves Tab for focus traversal. Exercise the same
        # object actions with a live user binding, including backwards.
        keymap.write_text(json.dumps({"bindings": [
            {"keys": "primary-m", "action": None},
            {"keys": "alt-m", "action": "deck.add_slide"},
            {"keys": "alt-j", "action": "object.next"},
            {"keys": "alt-k", "action": "object.previous"},
        ]}))
        await_state(lambda: action("deck.add_slide")["keys"] == "Alt+M", "user keymap reload")
        assert agent.one("toolbar.add_slide")["tooltip"]["shortcut"] == "Alt+M"
        assert all(c["shown"] == "Alt+M" for c in action("deck.add_slide")["controls"])
        original = agent.one("box.frame")["canvas_bounds"]
        press("alt+j")
        assert agent.one("box.frame")["canvas_bounds"] != original
        press("alt+k")
        assert same_box(agent.one("box.frame")["canvas_bounds"], original)
        press("ctrl+m")
        position(12, 12)
        press("alt+m")
        position(13, 13)
        raw("perform", action="deck.duplicate_slide")
        position(13, 14)  # driver edits preserve the person's selection
    finally:
        w.close()
    print("[key dispatch] editor, Present, spelling, named actions and live keymap passed")


def check_font_family_pixels(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    # The two coloured ranges contain identical glyphs. Their painted widths
    # distinguish proportional and monospaced faces even in a thumbnail.
    from unittest.mock import patch

    chooser = tmp / "family-export-path"
    # Dummy and offscreen disable installed-font lookup by default.
    with patch.dict(os.environ, DAGDA_FONT_SYSTEM="1"):
        w = Window(binary, sock, capture, save_as_file=chooser)
    agent = Agent(client, sock)

    def commit(target, operation, value):
        code, info = agent.call("edits", str(target))
        assert code == 0, info
        code, result = agent.call("commit", str(target), operation, str(info["revision"]), "text", value)
        assert code == 0, result

    def widths(pixels):
        left, right = [None, None], [None, None]
        for x, (r, g, b) in pixels:
            # The red spelling underline spans both text runs. Measure glyph ink alone.
            side = 0 if g - max(r, b) > 48 else 1 if b - max(r, g) > 48 else None
            if side is None:
                continue
            left[side] = x if left[side] is None else min(left[side], x)
            right[side] = x if right[side] is None else max(right[side], x)
        assert None not in left, left
        return tuple(r - l + 1 for l, r in zip(left, right))

    def screen(image, role):
        box = agent.elements(role)[0]["bounds"]
        return widths((x, rgb) for x, _, rgb in image.pixels(box))

    def snapshot(name):
        image = w.screenshot("family-editor-" + name)
        result = {"editor": screen(image, BODY_ROLE), "thumbnail": screen(image, "thumbnail.body")}
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        result["Present"] = screen(w.screenshot("family-present-" + name), PRESENT_BODY_ROLE)
        w.key("escape")
        await_state(lambda: agent.any(BODY_ROLE), "editor after family check")
        pdf = tmp / ("family-" + name + ".pdf")
        chooser.write_text(str(pdf))
        click_command(w, agent, agent.one("deck.export_pdf"))
        await_state(lambda: pdf.exists() and pdf.read_bytes().endswith(b"%%EOF\n"), name + " PDF")
        ppm = subprocess.check_output(["pdftoppm", "-f", "1", "-l", "1", "-singlefile", "-r", "72", str(pdf)])
        magic, size, limit, rgb = ppm.split(b"\n", 3)
        assert magic == b"P6" and limit == b"255"
        width = int(size.split()[0])
        result["PDF"] = widths((i // 3 % width, rgb[i:i+3]) for i in range(0, len(rgb), 3))
        return result

    try:
        field = agent.one(BODY_ROLE)["id"]
        slide = agent.one(SLIDE_ROLE)["id"]
        commit(field, EDIT, "i" * 24)
        commit(field, "set_character_size", "0,24,32")
        commit(field, "set_text_color", "0,12,#008000")
        commit(field, "set_text_color", "12,24,#0000FF")
        ui = snapshot("ui")
        commit(slide, "set_default_font", "Liberation Serif")
        serif = snapshot("serif")
        commit(slide, "set_default_font", "Liberation Mono")
        mono = snapshot("mono")
        commit(field, "set_font_family", "0,12,Liberation Serif")
        mixed = snapshot("mixed")
        embedded = subprocess.check_output(["pdffonts", str(tmp / "family-mixed.pdf")], text=True)
        assert "LiberationSerif" in embedded and "LiberationMono" in embedded, embedded
        commit(field, "set_font_family", "0,12,VisiDeck Missing Test Family")
        missing = snapshot("missing")
        for surface in ui:
            narrow, wide = serif[surface], mono[surface]
            assert wide[0] > narrow[0] * 1.3, (surface, narrow, wide)
            for got, want in ((mixed[surface], (narrow[0], wide[1])),
                              (missing[surface], (ui[surface][0], wide[1]))):
                assert all(abs(a-b) <= 1 for a,b in zip(got, want)), (surface, got, want)
    finally:
        w.close()
    print("[font families] editor, thumbnail, Present and PDF pixels distinguish inherited, explicit and missing faces")


LONG_BODY = ("Quarterly results came in ahead of plan across every region, with the strongest growth "
             "in the new markets we opened this spring and steady retention elsewhere in the business.")


def ink_lines(image: Image, box: dict, background: tuple[int, int, int]) -> list[tuple[int, int, int, int]]:
    """The lines of text painted in box: runs of rows with a pixel away
    from the background, as (top, bottom, leftmost ink, rightmost ink)."""
    x0, x1 = max(0, math.floor(box["x"])), min(image.width, math.ceil(box["x"] + box["width"]))
    y0, y1 = max(0, math.floor(box["y"])), min(image.height, math.ceil(box["y"] + box["height"]))
    lines, inside = [], False
    for y in range(y0, y1):
        row = image.rows[y]
        xs = [x for x in range(x0, x1) if not close(row[x * image.bpp:x * image.bpp + 3], background, 40)]
        if not xs:
            inside = False
            continue
        if inside:
            top, _, left, right = lines[-1]
            lines[-1] = (top, y, min(left, xs[0]), max(right, xs[-1]))
        else:
            lines.append((y, y, xs[0], xs[-1]))
            inside = True
    return lines


def check_long_body_wraps(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """A long body paragraph wraps at its box in the editor, its rail
    thumbnail and Present, and a justified one reaches the box's right edge
    on every line but its last (#52)."""
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def commit(target, operation, value):
        code, info = agent.call("edits", str(target))
        assert code == 0, info
        code, result = agent.call("commit", str(target), operation, str(info["revision"]), "text", value)
        assert code == 0, result

    def lines_in(image, role, index=0):
        el = agent.elements(role)[index]
        sheet = agent.elements(SLIDE_ROLE if role == BODY_ROLE else "thumbnail.background" if role.startswith("thumbnail") else "present.slide")[index]["bounds"]
        background = image.rows[math.floor(sheet["y"]) + 3][(math.floor(sheet["x"]) + 3) * image.bpp:][:3]
        return el["bounds"], ink_lines(image, el["bounds"], tuple(background))

    try:
        # The second slide's body is a content placeholder, tall enough
        # for every line; the first slide's subtitle is not.
        w.click(*middle(agent.elements(TITLE_ROLE)[1]))
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Next steps", "the second slide is selected")
        field = agent.one(BODY_ROLE)["id"]
        commit(field, EDIT, LONG_BODY)
        for align in ("left", "justify"):
            commit(field, "set_paragraph_alignment", f"0,0,{align}")
            image = w.screenshot(f"long-body-{align}")
            shown = {"editor": lines_in(image, BODY_ROLE), "thumbnail": lines_in(image, "thumbnail.body", 1)}
            click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
            await_state(lambda: agent.any(PRESENT_BODY_ROLE), "Present shows the body")
            shown["Present"] = lines_in(w.screenshot(f"long-body-{align}-present"), PRESENT_BODY_ROLE)
            w.key("escape")
            await_state(lambda: agent.any(BODY_ROLE), "editor after Present")
            for surface, (box, lines) in shown.items():
                assert len(lines) >= 2, (surface, align, "the long body takes one line", lines)
                right = box["x"] + box["width"]
                assert all(r <= right for _, _, _, r in lines), (surface, align, "a line runs past its box", box, lines)
                assert all(abs(l - lines[0][2]) <= 3 for _, _, l, _ in lines), (surface, align, "lines start at different x", lines)
                if align == "justify":
                    # Every line but the last ends where the longest does: at the text's right edge.
                    edge = max(r for _, _, _, r in lines)
                    assert all(edge - r <= 3 for _, _, _, r in lines[:-1]), (surface, "a justified line ends short", lines)
                    assert edge - lines[-1][3] > 8, (surface, "the justified last line is stretched", lines)
    finally:
        w.close()
    print("[long body] a long body paragraph wraps in the editor, its thumbnail and Present, left aligned and justified; justified lines but the last reach the right edge")


def check_caption_appearance(w, agent, doc, tmp, choice):
    def invoke(element):
        code, result = agent.call("invoke", str(element["id"]), "activate")
        assert code == 0 and result["ok"], result

    def edit(element, op, *arg):
        oid = str(element["id"])
        code, edits = agent.call("edits", oid)
        assert code == 0 and any(e["name"] == op for e in edits["edits"]), edits
        args = (oid, op, str(edits["revision"]), *arg)
        before = agent.status()
        assert agent.call("preview", *args)[0] == 0 and agent.status() == before
        code, result = agent.call("commit", *args)
        assert code == 0, result
        await_state(lambda: agent.status() == (before[0]+1, before[1]+1), op)
        assert agent.call("commit", *args)[1]["error"] == "Stale_Revision"

    credit, caption = agent.elements("slide.text_box")
    edit(caption, "set_rect", "rect", "550000", "400000", "10000000", "1200000")
    edit(credit, "set_character_size", "text", f"0,{len(credit['text'])},14")
    edit(caption, "set_font_family", "text", f"0,{len(caption['text'])},Liberation Serif")
    caption = next(e for e in agent.elements("slide.text_box") if e["id"] == caption["id"])
    w.click(*middle(caption))
    w.key("ctrl+a")
    for role, name in (("appearance.option", "40"), ("appearance.swatch", "White")):
        before = agent.status()
        option = await_state(lambda: next((e for e in agent.any(role) if e["text"] == name and "activate" in e["actions"]), None), name)
        invoke(option)
        await_state(lambda: agent.status() == (before[0]+1, before[1]+1), name)
    invoke(agent.one("insert.rectangle"))
    shape = await_state(lambda: agent.any("shape.rectangle"), "outlined rectangle")[0]
    assert agent.any("toolbar.fill") and agent.any("toolbar.outline") and agent.any("toolbar.front")
    assert not agent.any("toolbar.point_size") and not agent.any("toolbar.fill_slide")
    invoke(agent.one("format.shape_fill"))
    before = agent.status()
    no_fill = await_state(lambda: next((e for e in agent.any("appearance.swatch") if e["text"] == "No Fill"), None), "No Fill swatch")
    invoke(no_fill)
    await_state(lambda: agent.status() == (before[0]+1, before[1]+1), "shape fill undo step")
    invoke(agent.one("appearance.done"))
    edit(shape, "set_outline", "text", "#112233FF")
    before = doc.read_bytes()
    w.key("ctrl+s")
    await_state(lambda: doc.read_bytes() != before and agent.one(SAVE_STATUS_ROLE)["text"] == "Saved", "saved v9 appearance")
    pdf = tmp / "caption-appearance.pdf"
    choice.write_text(str(pdf))
    invoke(agent.one("deck.export_pdf"))
    await_state(lambda: pdf.exists() and pdf.read_bytes().endswith(b"%%EOF\n"), "exported appearance PDF")
    if shutil.which("pdftohtml"):
        xml = subprocess.check_output(["pdftohtml", "-xml", "-zoom", "1", "-stdout", str(pdf)], stderr=subprocess.DEVNULL)
        page = ET.fromstring(xml).find("page")
        faces = {font.get("id"): font for font in page.findall("fontspec")}
        caption_text = next(text for text in page.findall("text") if caption["text"] in "".join(text.itertext()))
        font = faces[caption_text.get("font")]
        assert font.get("color").lower() == "#ffffff" and int(font.get("size")) == 40, font.attrib
    pptx = tmp / "caption-appearance.pptx"
    choice.write_text(str(pptx))
    invoke(agent.one("deck.export_pptx"))
    await_state(lambda: pptx.exists() and zipfile.is_zipfile(pptx), "exported caption")
    ns = {"p": "http://schemas.openxmlformats.org/presentationml/2006/main", "a": "http://schemas.openxmlformats.org/drawingml/2006/main"}
    with zipfile.ZipFile(pptx) as pack:
        root = ET.fromstring(pack.read("ppt/slides/slide1.xml"))
        spans = {r.findtext("a:t", namespaces=ns): r.find("a:rPr", ns) for r in root.findall(".//a:r", ns)}
        props = spans[caption["text"]]
        assert props.get("sz") == "4000" and props.find("a:latin", ns).get("typeface") == "Liberation Serif"
        assert props.find("a:solidFill/a:srgbClr", ns).get("val") == "FFFFFF"
        assert spans[credit["text"]].get("sz") == "1400"
        assert root.find(".//p:spPr[a:noFill]/a:ln/a:solidFill/a:srgbClr", ns).get("val") == "112233"
    if shutil.which("soffice"):
        out = tmp / "caption-lo"
        out.mkdir()
        done = subprocess.run(["soffice", "-env:UserInstallation=" + (tmp/"caption-profile").as_uri(), "--headless", "--convert-to", "pdf", "--outdir", str(out), str(pptx)], capture_output=True, text=True, timeout=45)
        assert done.returncode == 0 and "repair" not in (done.stdout + done.stderr).lower() and (out/"caption-appearance.pdf").is_file(), done


def check_captioned_photo(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    doc = tmp / "captioned-photo.vdeck"
    write_document(doc, [(1, 2, "")])
    choice = tmp / "caption-picture"
    choice.write_text(str(Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"))
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, doc, save_as_file=choice)

    def command(role):
        click_command(w, agent, agent.one(role))

    def stack():
        return [e["id"] for e in agent.elements() if e["role"] in ("shape.picture", "slide.text_box")]

    def key(k):
        w.key(k)
        w.settle()

    try:
        command("slide.layout")
        command("layout.blank")
        assert not agent.any(HEADLINE_ROLE) and not agent.any(BODY_ROLE)
        command("insert.picture")
        picture = agent.one("shape.picture")["id"]
        list_controls = {"toolbar.bullets", "toolbar.increase_indent", "toolbar.decrease_indent"}
        assert list_controls.isdisjoint(e["role"] for e in agent.elements())
        assert agent.any("toolbar.fill_slide") and agent.any("toolbar.back")
        assert not agent.any("toolbar.font_family") and not agent.any("toolbar.fill")
        w.click(*middle(agent.one("toolbar.fill_slide")))
        w.click(*middle(agent.one("toolbar.back")))
        surface = agent.one(SLIDE_ROLE)
        code, capabilities = agent.call("edits", str(surface["id"]))
        assert code == 0 and {"name": "insert_text_box", "argument": "rect"} in capabilities["edits"]
        insertion = (str(surface["id"]), "insert_text_box", str(capabilities["revision"]),
                     "rect", "0", "0", "3000000", "400000")
        before = agent.status()
        assert agent.call("preview", *insertion)[0] == 0 and agent.status() == before
        sheet = surface["bounds"]
        x, y = sheet["x"] + 45, sheet["y"] + 45
        command("insert.text_box")
        w.click(x, y)
        w.settle()
        caption = agent.one("slide.text_box")
        # Align the paragraph inside this narrow caption, then independently move the box.
        w.click(*middle(caption))
        w.text("Caption")
        w.key("ctrl+a")
        w.click(*middle(agent.one("toolbar.align_right")))
        await_state(lambda: agent.one("toolbar.align_right")["toggle"] == "on", "right-aligned caption")
        def box():
            return agent.one("slide.text_box")["bounds"]
        original = box()
        assert original == caption["bounds"]
        for command_role, axis, dimension in (("arrange.center_on_slide", "x", "width"),
                                               ("arrange.middle_on_slide", "y", "height")):
            before = agent.status()
            command(command_role)
            moved = box()
            other = "y" if axis == "x" else "x"
            assert moved[other] == original[other] and moved["width"] == original["width"] and moved["height"] == original["height"]
            assert abs(moved[axis] - (sheet[axis] + (sheet[dimension] - moved[dimension]) / 2)) < 1
            assert agent.status() == (before[0]+1, before[1]+1)
            w.key("ctrl+z")
            await_state(lambda: box() == original, "undo centered object")
            w.key("ctrl+shift+z")
            await_state(lambda: box() == moved, "redo centered object")
            w.key("ctrl+z")
            await_state(lambda: box() == original, "restore caption position")
        w.click(*middle(caption))
        w.key("ctrl+a")
        w.click(*middle(agent.one("toolbar.align_left")))
        w.key("ctrl+a")
        w.key("backspace")
        code, stale = agent.call("commit", *insertion)
        assert code != 0 and stale["error"] == "Stale_Revision"
        w.click(*middle(caption))
        w.text("Mountains at sunset")
        assert agent.any("toolbar.font_family") and agent.any("toolbar.align_left")
        assert not agent.any("toolbar.fill_slide") and not agent.any("toolbar.back")
        w.control("resize 760x600")
        w.key("ctrl+a")
        toolbar = [e for e in agent.elements() if e["role"].startswith("toolbar.")]
        assert list_controls <= {e["role"] for e in toolbar}
        controls = sorted((e["bounds"] for e in toolbar), key=lambda b: (b["y"], b["x"]))
        assert all(0 <= b["x"] < b["x"] + b["width"] <= 760 for b in controls)
        assert all(not rects_overlap(a, b) for i, a in enumerate(controls) for b in controls[i + 1:])
        w.click(*middle(agent.one("toolbar.bold")))
        assert agent.one("toolbar.bold")["toggle"] == "on"
        w.key("f10")
        w.key("right", 6)
        assert on_screen(agent.one("format.bold"))
        w.key("enter")
        assert agent.one("toolbar.bold")["toggle"] == "off"
        w.control("resize 1180x612")
        command("insert.text_box")
        w.batch(f"down {x} {y+90}", f"move {x+140} {y+123}", f"up {x+140} {y+123}")
        w.settle()
        credit = agent.elements("slide.text_box")[-1]
        assert credit["id"] != caption["id"]
        w.click(*middle(credit))
        w.text("Photo by Ada")
        command("format.smaller_text")
        command("format.smaller_text")
        command("object.duplicate")
        duplicate = agent.elements("slide.text_box")[-1]
        assert duplicate["text"] == "Photo by Ada" and duplicate["id"] != credit["id"]
        command("shape.delete")
        assert len(agent.elements("slide.text_box")) == 2
        key("ctrl+z")
        assert agent.elements("slide.text_box")[-1]["id"] == duplicate["id"]
        key("ctrl+z")
        assert len(agent.elements("slide.text_box")) == 2
        w.click(*middle(caption))
        key("end")
        w.text("!")
        assert agent.elements("slide.text_box")[0]["text"] == "Mountains at sunset!"
        # Leave text editing and put the caption in front of the credit through
        # its object context menu (right-clicking its border; right-clicking text
        # interior now enters text editing and opens the text menu).
        w.click(credit["bounds"]["x"] + 2, credit["bounds"]["y"] + 1)
        w.settle()
        w.right_click(caption["bounds"]["x"] + 2, caption["bounds"]["y"] + 1)
        w.settle()
        front_menu = next(e for e in agent.elements("object.bring_to_front_menu") if on_screen(e))
        w.click(*middle(front_menu))
        w.settle()
        item = next(e for e in agent.elements("object.bring_to_front") if on_screen(e))
        w.click(*middle(item))
        w.settle()
        ids = [picture, credit["id"], caption["id"]]
        assert stack() == ids
        key("ctrl+z")
        assert stack() == [picture, caption["id"], credit["id"]]
        key("ctrl+shift+z")
        assert stack() == ids
        tile = next(e for e in agent.elements("thumbnail.text_box") if e["text"].endswith("!"))
        thumb = w.screenshot("caption-thumb")
        pixels = [p for _, _, p in thumb.pixels(tile["bounds"])]
        assert any(max(p) < 145 for p in pixels) and any(close(p,(226,52,131)) for p in pixels)
        command(PRESENT_TOOLBAR_ROLE)
        label = next(e for e in agent.elements("present.text_box") if e["text"].endswith("!"))
        image = w.screenshot("caption-present")
        assert image.count(label["bounds"], (46,54,69)) > 10
        assert image.count(label["bounds"], (226,52,131)) > 10
        key("escape")
        pdf = tmp / "captioned-photo.pdf"
        choice.write_text(str(pdf))
        command("deck.export_pdf")
        if shutil.which("pdftotext"):
            text = subprocess.check_output(["pdftotext", str(pdf), "-"], text=True)
            assert "Mountains at sunset!" in text and "Photo by Ada" in text, text
        key("ctrl+s")
        assert w.quit() == 0
        w = Window(binary, sock, capture, doc)
        assert stack() == ids
        assert [e["text"] for e in agent.elements("slide.text_box")] == ["Photo by Ada", "Mountains at sunset!"]
        assert w.quit() == 0
        w = Window(binary, sock, capture, doc, save_as_file=choice)
        check_caption_appearance(w, agent, doc, tmp, choice)
        assert w.quit() == 0
        w = Window(binary, sock, capture, doc)
        # #206: sample well inside the field, away from the text and its border.
        caption = next(e for e in agent.elements("slide.text_box") if e["text"].endswith("!"))
        bounds = caption["bounds"]
        patch = dict(x=bounds["x"] + bounds["width"] - 18, y=bounds["y"] + 9, width=10, height=10)
        for focused in (False, True):
            if focused:
                w.click(*middle(caption))
            await_state(lambda: w.screenshot(f"caption-transparent-{focused}").count(patch, (226, 52, 131)) >= 90,
                        "photo visible through the editable caption")
        # White ink over the pink photo: pixels at least half way from the
        # pink to white in every channel. Dagda's smooth text (light hinting,
        # subpixel positions) never fully covers a pixel with the stem of a
        # 40 pt caption shrunk to a thumbnail, so pure white is the wrong
        # test there; a dark or missing caption leaves no such pixels.
        pink = (226, 52, 131)
        def whitened(p):
            return all(c >= under + (255 - under) / 2 for c, under in zip(p, pink))
        for role, threshold in (("thumbnail.text_box", 20), ("present.text_box", 25)):
            if role.startswith("present"):
                w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
            def white_caption():
                boxes = [e for e in agent.any(role) if e["text"].endswith("!")]
                if not boxes:
                    return False
                image = w.screenshot(role)
                return sum(1 for _, _, p in image.pixels(boxes[0]["bounds"]) if whitened(p)) >= threshold
            await_state(white_caption, role + " shows white glyphs over the pink photo")
        w.key("escape")
        await_state(lambda: agent.any(SLIDE_ROLE), "editor after Present")
        assert w.quit() == 0
    finally:
        w.close()
    print("[layers] captioned photo retains editable text, stacking order and IDs across undo, redo and reopen; thumbnail and Present paint the caption over the photo")


def check_damaged_picture(binary: Path, good_doc: Path, tmp: Path) -> None:
    # Both the SHA-256 references and the outer CRC agree with the damaged PNG.
    # Only a decoder detects the bad image. Exercise the real render and save paths.
    png = (Path(__file__).resolve().parents[1] / "fixtures/shape-tile.png").read_bytes()
    damaged = png.replace(b"IHDR", b"XHDR", 1)
    body = good_doc.read_bytes()[:-4]
    assert png in body
    body = body.replace(png, damaged).replace(hashlib.sha256(png).digest(), hashlib.sha256(damaged).digest())
    original = body + struct.pack("<I", zlib.crc32(body))
    path = tmp / "damaged-picture.vdeck"
    path.write_bytes(original)
    message = "A picture in this deck is damaged. Remove it or reopen a good copy."
    script = tmp / "damaged-picture.json"
    script.write_text(json.dumps({"steps": [
        {"expect": {"role": "shape.picture", "kind": "rectangle"}},
        {"expect": {"role": "file.message", "text": message}},
        {"key": "primary+s"},
        {"expect": {"role": SAVE_STATUS_ROLE, "text": message}},
    ]}))
    subprocess.run([binary, path, "--script", script], check=True, timeout=20,
                   env={**os.environ, "XDG_STATE_HOME": str(tmp / "damaged-picture-state")})
    assert path.read_bytes() == original


def check_shape_text(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Issue #63: type into an ellipse, end editing with Escape, move the
    ellipse with its text, and undo; Enter on a selected rectangle edits it;
    drivers see the text edits; lines take no text."""
    doc = tmp / "shape-text.vdeck"
    write_document(doc, [(1, 2, "Shape text")])
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, doc)

    def raw(op: str, **fields):
        code, reply = agent.call("raw", json.dumps({"op": op, **fields}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def focused_role() -> str:
        res = raw("focus")
        path = res.get("path") or []
        return path[0]["role"] if res.get("focused") and path else ""

    def await_state(pred, label: str, timeout: float = 3.0) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if pred():
                return
            time.sleep(0.02)
        assert pred(), f"timed out waiting for: {label}"

    try:
        click_command(w, agent, agent.one("insert.ellipse"))
        w.settle()
        ellipse = agent.one("shape.ellipse")
        assert not agent.any("shape.text"), "a shape without text draws none"

        # Double-click opens the ellipse's text; typing goes into it.
        w.double_click(*middle(ellipse))
        await_state(lambda: focused_role() == "shape.text", "ellipse text focused")
        rev, depth = agent.status()
        w.text("Hello")
        await_state(lambda: [e["text"] for e in agent.any("shape.text")] == ["Hello"], "typed into the ellipse")
        assert agent.status()[0] > rev
        label = agent.one("shape.text")
        eb, lb = ellipse["bounds"], label["bounds"]
        assert eb["x"] < lb["x"] and lb["x"] + lb["width"] < eb["x"] + eb["width"], (eb, lb)

        # Escape ends editing and leaves the ellipse selected: arrows nudge it.
        w.key("escape")
        await_state(lambda: focused_role() == "", "Escape ended editing")
        assert agent.one("shape.text")["text"] == "Hello"
        typed = agent.status()

        # Dragging from the text moves the ellipse, and the text with it.
        x, y = middle(agent.one("shape.text"))
        w.control(f"down {x} {y}")
        w.control(f"move {x + 40} {y + 20}")
        w.control(f"up {x + 40} {y + 20}")
        w.settle()
        moved = agent.one("shape.ellipse")["bounds"]
        assert abs(moved["x"] - eb["x"] - 40) < 1 and abs(moved["y"] - eb["y"] - 20) < 1, (moved, eb)
        moved_label = agent.one("shape.text")["bounds"]
        assert abs(moved_label["x"] - lb["x"] - 40) < 1, (moved_label, lb)
        assert agent.status() == (typed[0] + 1, typed[1] + 1)

        # Undo moves both back in one step, then takes the text away.
        w.key("ctrl+z")
        w.settle()
        assert agent.one("shape.ellipse")["bounds"] == eb
        assert agent.one("shape.text")["bounds"]["x"] == lb["x"]
        assert agent.one("shape.text")["text"] == "Hello"
        while agent.any("shape.text") and agent.status()[1] > depth:
            w.key("ctrl+z")
            w.settle()
        assert not agent.any("shape.text")
        w.key("ctrl+shift+z")
        w.settle()
        assert agent.any("shape.text")

        # Drivers see the shape's text edits, with vertical alignment.
        code, info = agent.call("edits", str(ellipse["id"]))
        names = [e["name"] for e in info["edits"]]
        assert code == 0 and "replace_text" in names and "set_text_valign" in names, info
        code, reply = agent.call("commit", str(ellipse["id"]), "replace_text", str(info["revision"]), "text", "Driven")
        assert code == 0, reply
        w.settle()
        assert agent.one("shape.text")["text"] == "Driven"

        # Enter on a selected rectangle starts editing its text; lines take none.
        click_command(w, agent, agent.one("insert.rectangle"))
        w.settle()
        w.key("enter")
        await_state(lambda: focused_role() == "shape.text", "rectangle text focused by Enter")
        w.text("Box")
        await_state(lambda: sorted(e["text"] for e in agent.any("shape.text")) == ["Box", "Driven"], "typed into the rectangle")
        w.key("escape")
        await_state(lambda: focused_role() == "", "Escape ended rectangle editing")
        click_command(w, agent, agent.one("insert.line"))
        w.settle()
        line = agent.one("shape.line")
        code, info = agent.call("edits", str(line["id"]))
        assert code == 0 and "replace_text" not in [e["name"] for e in info["edits"]], info
        assert w.quit() == 0
    finally:
        w.close()
    print("[shape text] type into an ellipse, Escape, move with its text, undo, Enter, driver edits passed")


def check_level_line(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """A level line, 1 EMU tall as the deck stores it, draws at its stroke
    width on the slide, its rail thumbnail and in Present (dagda#320)."""
    doc = tmp / "level-line.vdeck"
    write_document(doc, [(1, 2, "")])
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, doc)

    def ink(shot, role, index=0):
        # The largest change from the empty slide along the line's middle,
        # a few rows either side: a thumbnail's stroke is under a pixel.
        b = agent.elements(role)[index]["bounds"]
        best = 0
        for fx in (0.3, 0.5, 0.7):
            x = int(b["x"] + b["width"] * fx)
            for dy in range(-2, 3):
                y = int(b["y"] + b["height"] * 0.5) + dy
                i = x * shot.bpp
                got, was = shot.rows[y][i:i+3], empty[role].rows[y][i:i+3]
                best = max(best, max(abs(a - c) for a, c in zip(got, was)))
        return best

    try:
        click_command(w, agent, agent.one("slide.layout"))
        click_command(w, agent, agent.one("layout.blank"))
        w.settle()
        empty = {}
        empty[SLIDE_ROLE] = empty["thumbnail.background"] = w.screenshot("level-line-empty")
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        w.settle()
        empty["present.slide"] = w.screenshot("level-line-empty-present")
        w.key("escape")
        w.settle()
        click_command(w, agent, agent.one("insert.line"))
        w.settle()
        line = agent.one("shape.line")
        code, edits = agent.call("edits", str(line["id"]))
        assert code == 0, edits
        code, reply = agent.call("commit", str(line["id"]), "set_rect", str(edits["revision"]),
                                 "rect", "1219200", "3429000", "9753600", "1")
        assert code == 0, reply
        w.settle()
        shot = w.screenshot("level-line")
        assert ink(shot, SLIDE_ROLE) > 100, shot.path
        assert ink(shot, "thumbnail.background") > 30, shot.path
        line = agent.one("shape.line")
        assert line["bounds"]["height"] == 0, line
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        w.settle()
        shown = w.screenshot("level-line-present")
        assert ink(shown, "present.slide") > 100, shown.path
        w.key("escape")
        w.settle()
        assert w.quit() == 0
    finally:
        w.close()
    print("[level line] a 1 EMU tall line draws on the slide, its thumbnail and in Present")


def check_shapes(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    doc = tmp / "shapes.vdeck"
    write_document(doc, [(1, 2, "Shapes")])
    choice = tmp / "picture-choice"
    agent = Agent(client, sock)
    w = Window(binary, sock, capture, doc, save_as_file=choice)

    def command(role):
        click_command(w, agent, agent.one(role))

    def order():
        return [e["id"] for e in agent.elements() if e["role"].startswith("shape.") and e["kind"] in ("rectangle", "ellipse", "line", "image")]

    def edit(shape, name, *arg):
        id_str = str(shape["id"])
        code, info = agent.call("edits", id_str)
        assert code == 0 and any(e["name"] == name for e in info["edits"]), info
        args = (id_str, name, str(info["revision"]), *arg)
        before = agent.status()
        assert agent.call("preview", *args)[0] == 0 and agent.status() == before
        code, reply = agent.call("commit", *args)
        assert code == 0, reply
        code, reply = agent.call("commit", *args)
        assert code != 0 and reply["error"] == "Stale_Revision", reply
        w.settle()

    def insert(kind):
        rev, depth = agent.status()
        command("insert." + kind)
        assert agent.status() == (rev + 1, depth + 1)
        return agent.elements("shape." + kind)[-1]

    def coloured(el, rgb):
        assert w.screenshot("shape-pixels").count(el["bounds"], rgb) > 20, el

    try:
        rect = insert("rectangle")
        assert rect["kind"] == "rectangle"
        edit(rect, "set_fill", "text", "#398951ff")
        coloured(rect, (57, 137, 81))

        # Use the small sheet to catch drag math using a fixed editor width.
        command("view.toggle_notes")
        r = agent.one("shape.rectangle")
        sheet = agent.one("canvas.slide")["bounds"]
        x, y = middle(r)
        dx, dy = sheet["width"] / 8, sheet["height"] / 12
        rev, depth = agent.status()
        w.control(f"down {x} {y}")
        w.control(f"move {x+dx} {y+dy}")
        w.settle()
        moved = agent.one("shape.rectangle")
        assert abs(moved["bounds"]["x"] - r["bounds"]["x"] - dx) < 1
        assert abs(moved["bounds"]["y"] - r["bounds"]["y"] - dy) < 1
        assert agent.status() == (rev, depth)
        w.control(f"up {x+dx} {y+dy}")
        w.settle()
        assert agent.status() == (rev+1, depth+1)
        w.key("ctrl+z")
        w.settle()
        assert agent.one("shape.rectangle")["bounds"] == r["bounds"]
        w.key("ctrl+shift+z")
        w.settle()
        assert agent.one("shape.rectangle")["bounds"] == moved["bounds"]

        b = moved["bounds"]
        x, y = b["x"] + b["width"] - 2, b["y"] + b["height"] - 2
        rev, depth = agent.status()
        w.control(f"down {x} {y}")
        w.control(f"move {x - 10} {y - 8}")
        w.control(f"up {x - 10} {y - 8}")
        w.settle()
        resized = agent.one("shape.rectangle")["bounds"]
        assert abs(resized["width"] - b["width"] + 10) < 1
        assert abs(resized["height"] - b["height"] + 8) < 1
        assert agent.status() == (rev + 1, depth + 1)

        ellipse = insert("ellipse")
        assert ellipse["kind"] == "ellipse"
        edit(ellipse, "set_rect", "rect", "900000", "550000", "2000000", "1000000")
        line = insert("line")
        assert line["kind"] == "line"
        edit(line, "set_line_points", "text", "4000000,800000,1000000,1800000")
        command("shape.send_backward")
        assert order() == [rect["id"], line["id"], ellipse["id"]]
        command("shape.bring_forward")
        assert order() == [rect["id"], ellipse["id"], line["id"]]
        command("shape.delete")
        assert not agent.any("shape.line")
        w.key("ctrl+z")
        w.settle()
        assert agent.one("shape.line")["id"] == line["id"]

        fixtures = Path(__file__).resolve().parents[1] / "fixtures"
        for suffix in ("png", "jpg"):
            source = tmp / ("chosen." + suffix)
            shutil.copyfile(fixtures / ("shape-tile." + suffix), source)
            choice.write_text(str(source))
            picture = insert("picture")
            assert picture["kind"] == "image"
            coloured(picture, (226, 52, 131))
            source.unlink()
        # Save and start another process with the source pictures gone.
        command("view.toggle_notes")
        ids = order()
        before = [(e["id"], e["kind"], e["canvas_bounds"]) for e in agent.elements() if e["id"] in ids]
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert w.quit() == 0
        w = Window(binary, sock, capture, doc, save_as_file=choice)
        ids = order()
        after = [(e["id"], e["kind"], e["canvas_bounds"]) for e in agent.elements() if e["id"] in ids]
        assert after == before, (before, after)
        coloured(agent.elements("shape.picture")[-1], (226, 52, 131))
        command(PRESENT_TOOLBAR_ROLE)
        present_els = agent.elements()
        present_roles = [e["role"] for e in present_els]
        shape_positions = [i for i, e in enumerate(present_els) if e["id"] in ids]
        title_pos = present_roles.index(PRESENT_TITLE_ROLE)
        body_pos = present_roles.index(PRESENT_BODY_ROLE)
        assert shape_positions and title_pos < body_pos < min(shape_positions), (shape_positions, title_pos, body_pos)
        assert [present_els[i]["id"] for i in shape_positions] == ids, (shape_positions, ids)
        coloured(agent.elements("shape.picture")[-1], (226, 52, 131))
        coloured(agent.one("shape.rectangle"), (57, 137, 81))
        w.key("escape")
        assert w.quit() == 0
    finally:
        w.close()
    check_damaged_picture(binary, doc, tmp)
    print("[shapes] inserted all four kinds, dragged with notes showing, edited by driver, restacked, deleted, undid, and reopened embedded PNG/JPEG pictures")


def check_multi_selection(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def frames():
        return len(agent.any("box.frame"))

    def boxes():
        return [agent.one(role)["canvas_bounds"] for role in (HEADLINE_ROLE, BODY_ROLE, "shape.rectangle")]

    def check_step(operation, verify):
        revision, depth = agent.status()
        operation()
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "one group history entry")
        verify()
        w.key("ctrl+z")
        await_state(lambda: agent.status() == (revision + 2, depth), "undo entire group")

    try:
        body_id = agent.one(BODY_ROLE)["id"]
        assert agent.rename("commit", body_id, agent.revision(body_id), "Group body")[0] == 0
        click_command(w, agent, agent.one("insert.rectangle"))
        sheet = agent.one("canvas.slide")["bounds"]
        upper = sheet["x"] + 4, sheet["y"] + 4
        lower = sheet["x"] + sheet["width"] - 4, sheet["y"] + sheet["height"] - 4
        w.click(*upper)
        w.key("ctrl+a")
        await_state(lambda: frames() == 3, "Ctrl+A selected all three objects")
        assert len(agent.elements("box.handle")) == 24
        w.key("escape")
        await_state(lambda: frames() == 0, "Escape cleared all frames")
        title = agent.one(HEADLINE_ROLE)["bounds"]
        body = agent.one(BODY_ROLE)["bounds"]
        # This marquee intersects the body without containing it.
        partial_y = body["y"] + body["height"] / 2
        w.batch(f"down {upper[0]} {upper[1]}", f"move {lower[0]} {partial_y}", f"up {lower[0]} {partial_y}")
        await_state(lambda: 0 < frames() < 3, "partial containment excluded the body")
        selected_bounds = [el["canvas_bounds"] for el in agent.elements("box.frame")]
        assert not box_in(agent.one(BODY_ROLE)["canvas_bounds"], selected_bounds)
        assert box_in(agent.one(HEADLINE_ROLE)["canvas_bounds"], selected_bounds), (agent.one(HEADLINE_ROLE)["canvas_bounds"], selected_bounds)
        w.control(f"down {upper[0]} {upper[1]}")
        w.control(f"move {lower[0]} {lower[1]}")
        await_state(lambda: agent.any("selection.marquee"), "visible marquee")
        w.control(f"up {lower[0]} {lower[1]}")
        await_state(lambda: frames() == 3, "marquee enclosed all three objects")
        before = boxes()

        def moved(dx, dy):
            for old, new in zip(before, boxes()):
                assert abs(new["x"] - old["x"] - dx) < 0.08 and abs(new["y"] - old["y"] - dy) < 0.08, (old, new)

        step = sheet["width"] * 9525 / 12192000
        for key, dx, dy in [("right", step, 0), ("shift+down", 0, 10 * step)]:
            check_step(lambda: w.key(key), lambda: moved(dx, dy))
            assert boxes() == before

        def drag():
            b = agent.one(BODY_ROLE)["bounds"]
            x, y = b["x"] + 1, b["y"] + b["height"] / 3
            # Alt drags freely, without snapping (#91).
            w.control("hold alt")
            w.control(f"down {x} {y}")
            w.control(f"move {x+12} {y+8}")
            w.control(f"up {x+12} {y+8}")
            w.control("release alt")

        check_step(drag, lambda: moved(12, 8))
        assert boxes() == before

        def aligned():
            left = min(b["x"] for b in before)
            assert all(abs(b["x"]-left) < 0.03 for b in boxes())

        check_step(lambda: click_command(w, agent, agent.one("arrange.align_left_edge")), aligned)
        assert boxes() == before
        def distributed():
            ordered = sorted(boxes(), key=lambda b: b["y"])
            gaps = [b["y"] - a["y"] - a["height"] for a, b in zip(ordered, ordered[1:])]
            assert abs(gaps[0] - gaps[1]) < 0.03, gaps

        check_step(lambda: click_command(w, agent, agent.one("arrange.distribute_vertical")), distributed)
        assert boxes() == before

        def choose(control, role, name):
            w.click(*middle(agent.one(control)))
            option = await_state(lambda: next((el for el in agent.any(role)
                                              if el["text"] == name and on_screen(el)), None), name)
            w.click(*middle(option))

        title_id = 2
        for operation in (
            lambda: w.click(*middle(agent.one("toolbar.bold"))),
            lambda: w.click(*middle(agent.one("toolbar.italic"))),
            lambda: choose("toolbar.point_size", "appearance.option", "14"),
            lambda: choose("toolbar.text_color", "appearance.swatch", "White"),
        ):
            revisions = [agent.revision(i) for i in (title_id, body_id)]
            def both_changed():
                assert all(agent.revision(i) > rev for i, rev in zip((title_id, body_id), revisions))
            check_step(operation, both_changed)
        # The advertised edit targets only its explicit object, even in a local group.
        title_rev = agent.revision(title_id)
        assert agent.rename("commit", body_id, agent.revision(body_id), "Only the body")[0] == 0
        assert agent.revision(title_id) == title_rev and frames() == 3
        text = agent.one(HEADLINE_ROLE)["text"]

        def removed():
            assert not agent.any("shape.rectangle")
            assert agent.one(HEADLINE_ROLE)["text"] == ""

        check_step(lambda: w.key("delete"), removed)
        assert boxes() == before and agent.one(HEADLINE_ROLE)["text"] == text
        w.click(*upper)
        w.key("ctrl+a")
        await_state(lambda: frames() == 3, "reselect group")
        w.key("ctrl+c")
        def pasted():
            assert len(agent.elements("shape.rectangle")) == 2
            assert len(agent.elements("slide.text_box")) == 2
        check_step(lambda: w.key("ctrl+v"), pasted)
        assert boxes() == before
        w.click(*upper)
        w.key("ctrl+a")
        check_step(lambda: w.key("ctrl+x"), removed)
        assert boxes() == before

        # Issue #29 / Dagda #259: Shift+click and Ctrl+click toggle objects in
        # and out of the selection, including placeholders and text boxes.
        def focus_info():
            code, reply = agent.call("raw", '{"op":"focus"}')
            assert code == 0 and reply.get("ok"), reply
            path = reply.get("path") or []
            return path[0] if path else None

        def frame_bounds():
            return [el["canvas_bounds"] for el in agent.any("box.frame")]

        # Add an independent text box in the bottom-right corner clear of the
        # rectangle and body click point.
        click_command(w, agent, agent.one("insert.text_box"))
        tb_x = int(sheet["x"] + sheet["width"] * 0.72)
        tb_y = int(sheet["y"] + sheet["height"] * 0.75)
        w.click(tb_x, tb_y)
        w.settle()
        tb_el = agent.one("slide.text_box")
        hl_el = agent.one(HEADLINE_ROLE)
        bd_el = agent.one(BODY_ROLE)
        rc_el = agent.one("shape.rectangle")
        hl_pt = (int(hl_el["bounds"]["x"] + 28), int(hl_el["bounds"]["y"] + hl_el["bounds"]["height"] * 0.5))
        hl_right = (int(hl_el["bounds"]["x"] + hl_el["bounds"]["width"] - 20), hl_pt[1])
        bd_pt = (int(bd_el["bounds"]["x"] + 24), int(bd_el["bounds"]["y"] + 24))
        rc_pt = tuple(int(v) for v in middle(rc_el))
        tb_pt = tuple(int(v) for v in middle(tb_el))

        # Plain click inside title edits text, and Shift+click inside the same
        # active field keeps text focus to extend its text selection.
        w.click(*hl_pt)
        w.settle()
        f0 = focus_info()
        assert f0 and f0["role"] == HEADLINE_ROLE and f0.get("text_field"), f0
        assert frames() == 0
        w.control(f"shift+click {hl_right[0]} {hl_right[1]}")
        w.settle()
        f1 = focus_info()
        assert f1 and f1["role"] == HEADLINE_ROLE and f1.get("text_field"), f1
        assert frames() == 0

        # Ctrl+click inside the title selects it as an object and leaves editing.
        w.control(f"ctrl+click {hl_pt[0]} {hl_pt[1]}")
        await_state(lambda: frames() == 1, "Ctrl+click selected title box")
        f2 = focus_info()
        assert not (f2 and f2.get("text_field")), f2
        assert box_in(agent.one(HEADLINE_ROLE)["canvas_bounds"], frame_bounds())

        # Shift+click body, Ctrl+click rectangle, Shift+click text box build a 4-object selection.
        w.control(f"shift+click {bd_pt[0]} {bd_pt[1]}")
        await_state(lambda: frames() == 2, "Shift+click added body")
        assert not (focus_info() and focus_info().get("text_field"))
        w.control(f"ctrl+click {rc_pt[0]} {rc_pt[1]}")
        await_state(lambda: frames() == 3, "Ctrl+click added rectangle")
        w.control(f"shift+click {tb_pt[0]} {tb_pt[1]}")
        await_state(lambda: frames() == 4, "Shift+click added text box")

        # Ctrl+click body toggles it back out, leaving title, rectangle and text box.
        w.control(f"ctrl+click {bd_pt[0]} {bd_pt[1]}")
        await_state(lambda: frames() == 3, "Ctrl+click removed body")
        fb = frame_bounds()
        assert not box_in(agent.one(BODY_ROLE)["canvas_bounds"], fb)
        assert box_in(agent.one(HEADLINE_ROLE)["canvas_bounds"], fb)
        assert box_in(agent.one("shape.rectangle")["canvas_bounds"], fb)
        assert box_in(agent.one("slide.text_box")["canvas_bounds"], fb)

        # Align Left and Distribute Vertically act on the click-selected trio in one undo step.
        def trio():
            return [agent.one(r)["canvas_bounds"] for r in (HEADLINE_ROLE, "shape.rectangle", "slide.text_box")]

        trio_before = trio()
        def trio_aligned():
            left = min(b["x"] for b in trio_before)
            assert all(abs(b["x"] - left) < 0.03 for b in trio()), trio()
        check_step(lambda: click_command(w, agent, agent.one("arrange.align_left_edge")), trio_aligned)
        assert trio() == trio_before

        def trio_distributed():
            ordered = sorted(trio(), key=lambda b: b["y"])
            gaps = [b["y"] - a["y"] - a["height"] for a, b in zip(ordered, ordered[1:])]
            assert abs(gaps[0] - gaps[1]) < 0.03, gaps
        check_step(lambda: click_command(w, agent, agent.one("arrange.distribute_vertical")), trio_distributed)
        assert trio() == trio_before

        # Toggling the remaining three objects out clears the selection cleanly.
        w.control(f"shift+click {tb_pt[0]} {tb_pt[1]}")
        await_state(lambda: frames() == 2, "Shift+click removed text box")
        w.control(f"ctrl+click {rc_pt[0]} {rc_pt[1]}")
        await_state(lambda: frames() == 1, "Ctrl+click removed rectangle")
        w.control(f"shift+click {hl_pt[0]} {hl_pt[1]}")
        await_state(lambda: frames() == 0, "Shift+click removed title")

        # Plain click inside body still places the caret and edits text.
        w.click(*bd_pt)
        w.settle()
        fb_focus = focus_info()
        assert fb_focus and fb_focus["role"] == BODY_ROLE and fb_focus.get("text_field"), fb_focus
        assert frames() == 0

        # Speaker notes are not a canvas object: Ctrl+click never selects them as a box.
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        await_state(lambda: bool(agent.any(NOTES_ROLE)), "notes pane shown")
        notes_pt = tuple(int(v) for v in middle(agent.one(NOTES_ROLE)))
        w.control(f"ctrl+click {notes_pt[0]} {notes_pt[1]}")
        w.settle()
        assert frames() == 0
    finally:
        w.close()
    print("[multi-select] marquee, Shift/Ctrl-click toggle, frames, group edits, clipboard, targeted agent edits and undo passed")


def check_box_drag(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    doc = tmp / "drag.vdeck"
    write_document(doc, [(1, 2, "Layout")])
    choice = tmp / "drag-export-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def body():
        return agent.one(BODY_ROLE)

    def rect():
        w.settle()
        return body()["canvas_bounds"]

    def point(x, y):
        el = body()
        b, logical = el["bounds"], el["canvas_bounds"]
        scale = b["width"] / logical["width"]
        return b["x"] + x * scale, b["y"] + y * scale

    def pointer(event, p):
        w.control(f"{event} {p[0]:.3f} {p[1]:.3f}")

    def drag(start, dx, dy):
        # Coordinates stay relative to the original box throughout capture.
        a = point(*start)
        b = point(start[0] + dx, start[1] + dy)
        pointer("down", a)
        pointer("move", b)
        pointer("up", b)
        w.settle()

    def close_to(value, expected):
        assert abs(value - expected) < 0.04, (value, expected)

    def pdf_origin(name):
        path = tmp / f"drag-{name}.pdf"
        choice.write_text(str(path))
        click_command(w, agent, agent.one("deck.export_pdf"))
        w.settle()
        xml = ET.fromstring(subprocess.check_output(["pdftotext", "-bbox", str(path), "-"]))
        word, = [el for el in xml.iter() if el.tag.endswith("word") and el.text.startswith("ab")]
        return float(word.attrib["xMin"]), float(word.attrib["yMin"])

    def presented():
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        b = agent.one(PRESENT_BODY_ROLE)["canvas_bounds"]
        sheet = agent.one("present.slide")["canvas_bounds"]
        w.key("escape")
        w.settle()
        return b, sheet

    try:
        code, _ = agent.rename("commit", body()["id"], agent.revision(body()["id"]), "abcd")
        assert code == 0
        w.click(*point(30, 20))
        title = agent.one(HEADLINE_ROLE)["bounds"]
        w.click(title["x"] + 1, title["y"] + title["height"] / 3)
        await_state(lambda: same_box(agent.one("box.frame")["canvas_bounds"], agent.one(HEADLINE_ROLE)["canvas_bounds"]), "title frame selected")
        w.text("X")
        w.settle()
        assert body()["text"] == "abcd", "selecting the title frame left the body editing"
        original = rect()
        before_present, _ = presented()
        before_pdf = pdf_origin("before") if shutil.which("pdftotext") else None
        for where, shape in [((30, 20), "Text"), ((1, 25), "Move"), ((2, 2), "Resize_NW_SE"),
                             ((original["width"] - 2, 2), "Resize_NE_SW"),
                             ((original["width"] / 2, 2), "Resize_NS"),
                             ((2, original["height"] / 2), "Resize_EW")]:
            pointer("move", point(*where))
            wait_for_cursor(w, shape)

        pointer("click", point(1, 25))
        assert same_box(agent.one("box.frame")["canvas_bounds"], original)
        handles = agent.elements("box.handle")
        assert len({e["id"] for e in handles if e["kind"] == "handle"}) == 8
        sheet = agent.one("canvas.slide")["bounds"]
        w.click(sheet["x"] + 10, sheet["y"] + 15)
        w.settle()
        assert not agent.any("box.frame") and not agent.any("box.handle")

        pointer("click", point(1, 25))
        for key, axis, step in (("right", "x", 1), ("shift+left", "x", -10),
                                ("up", "y", -1), ("shift+down", "y", 10)):
            revision, depth = agent.status()
            w.key(key)
            close_to(rect()[axis], original[axis] + step * 9525 * sheet["width"] / 12192000)
            assert agent.status() == (revision + 1, depth + 1)
            w.key("ctrl+z")
            assert rect() == original

        # A captured move updates only the canvas until release.
        start, mid, end = point(1, 25), point(9, 32), point(21, 35)
        revision, depth = agent.status()
        pointer("down", start)
        pointer("move", mid)
        close_to(rect()["x"], original["x"] + 8)
        assert agent.status() == (revision, depth)
        pointer("move", end)
        pointer("up", end)
        moved = rect()
        close_to(moved["x"], original["x"] + 20)
        close_to(moved["y"], original["y"] + 10)
        assert agent.status() == (revision + 1, depth + 1)
        w.key("ctrl+z")
        assert rect() == original
        w.key("ctrl+shift+z")
        assert rect() == moved

        drag((moved["width"] - 2, moved["height"] - 2), -32, -18)
        resized = rect()
        close_to(resized["width"], moved["width"] - 32)
        close_to(resized["height"], moved["height"] - 18)
        assert (resized["x"], resized["y"]) == (moved["x"], moved["y"])
        revision, depth = agent.status()
        start, end = point(1, 25), point(25, 45)
        pointer("down", start)
        pointer("move", end)
        assert rect() != resized
        w.key("escape")
        pointer("up", end)
        assert rect() == resized and agent.status() == (revision, depth)

        w.click(*point(30, 20))
        w.key("end")
        w.key("left", 2)
        drag((1, 25), 5, 4)
        w.text("X")
        w.settle()
        assert body()["text"] == "abXcd"
        w.preedit("kana")
        drag((1, 25), 3, 2)
        code, reply = agent.rename("commit", body()["id"], agent.revision(body()["id"]), "interrupt")
        assert code != 0 and reply["error"] == "Busy_Composing", reply
        w.text("Y")
        w.settle()
        assert body()["text"] == "abXYcd"

        final = rect()
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert w.quit() == 0
        w = Window(binary, sock, capture, doc, save_as_file=choice)
        assert rect() == final and body()["text"] == "abXYcd"
        after, show_sheet = presented()
        for coord, dimension in (("x", "width"), ("y", "height")):
            slide = agent.one("canvas.slide")["canvas_bounds"]
            close_to(after[coord] - before_present[coord],
                     (final[coord] - original[coord]) * show_sheet[dimension] / slide[dimension])
            # Present draws the text area (the box less the editor's text inset) plus the
            # label's own pads, so a resize changes the label by the box's change, scaled.
            close_to(after[dimension] - before_present[dimension],
                     (final[dimension] - original[dimension]) * show_sheet[dimension] / slide[dimension])
        if before_pdf:
            after_pdf = pdf_origin("after")
            slide_after = agent.one("canvas.slide")["canvas_bounds"]
            close_to(after_pdf[0] - before_pdf[0], (final["x"] - original["x"]) * 960 / slide_after["width"])
            close_to(after_pdf[1] - before_pdf[1], (final["y"] - original["y"]) * 540 / slide_after["height"])

        # The body transform in PowerPoint uses the exact saved EMU integers.
        saved_rect = _v10_first_body_rect(doc.read_bytes())
        pptx = tmp / "drag.pptx"
        choice.write_text(str(pptx))
        click_command(w, agent, agent.one("deck.export_pptx"))
        w.settle()
        with zipfile.ZipFile(pptx) as archive:
            page = ET.fromstring(archive.read("ppt/slides/slide1.xml"))
            shape, = [sp for sp in page.findall(".//{*}sp") if sp.findtext(".//{*}t") == "abXYcd"]
            off, ext = shape.find(".//{*}xfrm")
            assert tuple(int(v) for v in (off.get("x"), off.get("y"), ext.get("cx"), ext.get("cy"))) == saved_rect
        assert w.quit() == 0
    finally:
        w.close()
    print("[box drag] cursor shapes, selection, drag history, resize, cancel, nudge, caret, IME, reopen, Present and exports passed")


def check_object_lock(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Arrange > Lock and the object menu's Unlock: a locked body refuses a
    drag, a resize, a nudge and Delete, keeps its text editable, shows a
    lock instead of handles, and stays locked after save and reopen."""
    doc = tmp / "lock.vdeck"
    write_document(doc, [(1, 2, "Locked")])
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)

    def body():
        return agent.one(BODY_ROLE)

    def rect():
        w.settle()
        return body()["canvas_bounds"]

    def point(x, y):
        el = body()
        b, logical = el["bounds"], el["canvas_bounds"]
        scale = b["width"] / logical["width"]
        return b["x"] + x * scale, b["y"] + y * scale

    def pointer(event, p):
        w.control(f"{event} {p[0]:.3f} {p[1]:.3f}")

    def drag(start, dx, dy):
        a = point(*start)
        b = point(start[0] + dx, start[1] + dy)
        pointer("down", a)
        pointer("move", b)
        pointer("up", b)
        w.settle()

    def select_body():
        sheet = agent.one("canvas.slide")["bounds"]
        w.click(sheet["x"] + 10, sheet["y"] + 15)
        pointer("click", point(1, 25))
        await_state(lambda: agent.any("box.frame") and same_box(agent.one("box.frame")["canvas_bounds"], body()["canvas_bounds"]),
                    "body selected by its border")

    def lock_item() -> dict:
        shown = [el for el in agent.elements("object.lock") if on_screen(el)]
        assert len(shown) == 1, shown
        return shown[0]

    def body_flags() -> int:
        flags = [f for tag, kind, f, _r in _v10_first_slide_objects(doc.read_bytes()) if tag == 0 and kind in (1, 2)]
        assert len(flags) == 1, flags
        return flags[0]

    try:
        code, _ = agent.rename("commit", body()["id"], agent.revision(body()["id"]), "Locked body")
        assert code == 0
        select_body()
        lock = agent.one("arrange.lock")
        assert lock["text"] == "Lock" and lock["kind"] == "button", lock
        revision, depth = agent.status()
        click_command(w, agent, lock)
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Lock is one undo step")
        assert agent.one("arrange.lock")["text"] == "Unlock"
        assert agent.any("box.lock") and not agent.any("box.handle"), "a locked object shows a lock, not handles"
        assert same_box(agent.one("box.frame")["canvas_bounds"], body()["canvas_bounds"])
        w.screenshot("lock-indicator")
        for role in ("shape.delete", "arrange.bring_to_front", "arrange.send_to_back", "arrange.center_on_slide"):
            assert agent.one(role)["kind"] == "label", f"{role} is available on a locked object"
        pointer("move", point(1, 25))
        wait_for_cursor(w, "Default")

        # Drag, resize, nudge and Delete leave the locked body where it is.
        original = rect()
        drag((1, 25), 20, 10)
        drag((2, 2), 30, 15)
        w.key("right")
        w.key("shift+down")
        w.key("delete")
        w.settle()
        assert rect() == original, (rect(), original)
        assert body()["text"] == "Locked body"
        assert agent.status() == (revision + 1, depth + 1), "a refused edit was recorded"

        # Its text is still editable.
        w.click(*point(30, 20))
        w.key("end")
        w.text("!")
        w.settle()
        assert body()["text"] == "Locked body!"
        assert rect() == original

        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert body_flags() & 1, "the saved body placeholder is not locked"
        assert w.quit() == 0

        # Reopened, the body is still locked; the object menu unlocks it.
        w = Window(binary, sock, capture, doc)
        agent = Agent(client, sock)
        assert rect() == original and body()["text"] == "Locked body!"
        select_body()
        assert agent.one("arrange.lock")["text"] == "Unlock"
        drag((1, 25), 20, 10)
        assert rect() == original, "a reopened locked body moved"
        revision, depth = agent.status()
        w.right_click(*point(1, 25))
        w.settle()
        item = lock_item()
        assert item["text"] == "Unlock" and item["kind"] == "button", item
        delete = [el for el in agent.elements("object.delete") if on_screen(el)]
        assert len(delete) == 1 and delete[0]["kind"] == "label", delete
        w.click(*middle(item))
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Unlock is one undo step")
        assert agent.one("arrange.lock")["text"] == "Lock"
        assert agent.any("box.handle") and not agent.any("box.lock")
        drag((1, 25), 20, 10)
        assert rect() != original, "an unlocked body did not move"
        w.key("ctrl+z")
        w.key("ctrl+z")
        await_state(lambda: agent.one("arrange.lock")["text"] == "Unlock", "undo relocked the body")
        assert rect() == original
        w.key("ctrl+s")
        w.settle()
        assert body_flags() & 1
        assert w.quit() == 0
    finally:
        w.close()
    print("[object lock] Arrange > Lock, lock indicator, refused drag/resize/nudge/delete, text editing, object menu Unlock, undo, save and reopen passed")


def check_rotate_flip(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Arrange > Rotate's Rotate Right 90°, Rotate Left 90°, Flip
    Horizontally and Flip Vertically: each is one undo step on the selected object, Alt+Left
    turns it back, the selection frame follows the turn, and the turn is
    saved and reopened."""
    doc = tmp / "rotate.vdeck"
    write_document(doc, [(1, 2, "Rotate")])
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    roles = ("arrange.rotate", "arrange.rotate_right", "arrange.rotate_left", "arrange.flip_horizontal", "arrange.flip_vertical")

    def frame():
        w.settle()
        return agent.one("box.frame")["canvas_bounds"]

    def turned(a, b):
        return abs(a["width"] - b["height"]) < 1.5 and abs(a["height"] - b["width"]) < 1.5

    try:
        for role in roles:
            assert agent.one(role)["kind"] == "label", f"{role} is available with nothing selected"
        click_command(w, agent, agent.one("insert.rectangle"))
        w.click(*middle(agent.one("shape.rectangle")))
        w.settle()
        for role in roles:
            assert agent.one(role)["kind"] == "button", f"{role} is not available on a rectangle"
        upright = frame()
        revision, depth = agent.status()
        click_command(w, agent, agent.one("arrange.rotate_right"))
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Rotate Right is one undo step")
        assert agent.any("box.frame"), "the rectangle is still selected"
        assert turned(frame(), upright), (frame(), upright)
        w.screenshot("rotate-right")
        w.key("alt+left")
        await_state(lambda: agent.status() == (revision + 2, depth + 2), "Alt+Left is one undo step")
        assert same_box(frame(), upright), (frame(), upright)
        click_command(w, agent, agent.one("arrange.flip_horizontal"))
        await_state(lambda: agent.status()[1] == depth + 3, "Flip Horizontally is one undo step")
        click_command(w, agent, agent.one("arrange.flip_vertical"))
        await_state(lambda: agent.status()[1] == depth + 4, "Flip Vertically is one undo step")
        assert same_box(frame(), upright), "a flip moved the frame"
        w.key("ctrl+z")
        w.key("ctrl+z")
        await_state(lambda: agent.status()[1] == depth + 2, "undo took the flips back")
        click_command(w, agent, agent.one("arrange.rotate_left"))
        await_state(lambda: agent.status()[1] == depth + 3, "Rotate Left is one undo step")
        assert turned(frame(), upright)
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert w.quit() == 0

        # Reopened, it is still turned.
        w = Window(binary, sock, capture, doc)
        agent = Agent(client, sock)
        w.click(*middle(agent.one("shape.rectangle")))
        assert turned(frame(), upright), "the turn was not saved"
        assert w.quit() == 0
    finally:
        w.close()
    print("[rotate and flip] Arrange > Rotate Right/Left 90° and Flip Horizontally/Vertically, Alt+Left, undo, selection frame, save and reopen passed")


def check_groups(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Arrange > Group and Ungroup (#85): Ctrl+G groups the selection into
    one object with one frame; a drag moves everything in it as one undo
    step; a double-click enters it and Escape steps out; the Selection Pane
    lists the group above its objects, indented; the group survives save
    and reopen, and Ctrl+Shift+G takes it apart."""
    doc = tmp / "groups.vdeck"
    write_document(doc, [(1, 2, "Grouped")])
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)

    def frames():
        w.settle()
        return agent.any("box.frame")

    def boxes():
        return [agent.one(role)["canvas_bounds"] for role in (HEADLINE_ROLE, BODY_ROLE, "shape.rectangle")]

    def select_all():
        sheet = agent.one("canvas.slide")["bounds"]
        w.click(sheet["x"] + 4, sheet["y"] + 4)
        w.key("ctrl+a")

    try:
        click_command(w, agent, agent.one("insert.rectangle"))
        select_all()
        await_state(lambda: len(frames()) == 3, "Ctrl+A selected the title, body and rectangle")
        assert agent.one("arrange.group")["kind"] == "button" and agent.one("arrange.ungroup")["kind"] == "label"
        revision, depth = agent.status()
        w.key("ctrl+g")
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Group is one undo step")
        await_state(lambda: len(frames()) == 1, "a group shows one frame")
        group = agent.one("slide.group")
        objects = boxes()
        left = min(b["x"] for b in objects)
        top = min(b["y"] for b in objects)
        right = max(b["x"] + b["width"] for b in objects)
        bottom = max(b["y"] + b["height"] for b in objects)
        assert same_box(frames()[0]["canvas_bounds"], {"x": left, "y": top, "width": right - left, "height": bottom - top}), (frames(), objects)
        assert agent.one("arrange.ungroup")["kind"] == "button"
        w.screenshot("group-selected")

        # A drag inside the group moves all three objects together.
        before = boxes()
        rect = agent.one("shape.rectangle")["bounds"]
        x, y = rect["x"] + rect["width"] / 2, rect["y"] + rect["height"] / 2
        revision, depth = agent.status()
        w.batch(f"down {x} {y}", f"move {x + 14} {y + 9}", f"up {x + 14} {y + 9}")
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "moving a group is one undo step")
        after = boxes()
        dx, dy = after[2]["x"] - before[2]["x"], after[2]["y"] - before[2]["y"]
        assert dx > 1 and dy > 1, (before, after)
        for old, new in zip(before, after):
            assert abs(new["x"] - old["x"] - dx) < 0.1 and abs(new["y"] - old["y"] - dy) < 0.1, (old, new)

        # A double-click enters the group and selects the rectangle; Escape
        # steps back out to the group.
        rect = agent.one("shape.rectangle")
        w.double_click(*middle(rect))
        await_state(lambda: len(frames()) == 1 and same_box(frames()[0]["canvas_bounds"], agent.one("shape.rectangle")["canvas_bounds"]), "double-click entered the group")
        assert not agent.any("slide.group")
        w.screenshot("group-entered")
        w.key("escape")
        await_state(lambda: len(agent.any("slide.group")) == 1, "Escape stepped out to the group")

        # The Selection Pane lists the group above its objects, indented.
        click_command(w, agent, agent.one("view.toggle_selection_pane"))
        await_state(lambda: len(agent.any("selection_pane.row")) == 4, "a row for the group and each object")
        rows = sorted(agent.elements("selection_pane.row"), key=lambda el: el["bounds"]["y"])
        assert rows[0]["text"] == "Group 1", rows
        assert all(r["bounds"]["x"] > rows[0]["bounds"]["x"] for r in rows[1:]), rows
        w.screenshot("group-selection-pane")
        click_command(w, agent, agent.one("view.toggle_selection_pane"))

        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        moved = boxes()
        assert w.quit() == 0

        # Reopened, the objects are still one group.
        w = Window(binary, sock, capture, doc)
        agent = Agent(client, sock)
        assert all(same_box(a, b) for a, b in zip(boxes(), moved))
        select_all()
        await_state(lambda: len(frames()) == 1 and len(agent.any("slide.group")) == 1, "the reopened group selects as one")
        revision, depth = agent.status()
        w.key("ctrl+shift+g")
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Ungroup is one undo step")
        await_state(lambda: len(frames()) == 3, "Ungroup selects what was in the group")
        assert not agent.any("slide.group")
        w.key("ctrl+z")
        await_state(lambda: agent.status() == (revision + 2, depth), "undo of Ungroup")
        select_all()
        await_state(lambda: len(frames()) == 1 and len(agent.any("slide.group")) == 1, "undo put the group back")
        assert w.quit() == 0
    finally:
        w.close()
    print("[groups] Ctrl+G, one frame, group drag, double-click enter, Escape out, Selection Pane tree, save and reopen, Ctrl+Shift+G, undo passed")


def check_group_menus_and_pane_drag(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Group and Ungroup on the object context menu (#85): Group on an
    object's menu groups the selection; right-clicking the selected group's
    frame, or Shift+F10, opens the object menu for the group, whose Ungroup
    takes it apart. A Selection Pane drag onto a group's row moves an
    object into the group, as one undo step."""
    doc = tmp / "group-menus.vdeck"
    write_document(doc, [(1, 2, "Grouped")])
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)

    def frames():
        w.settle()
        return agent.any("box.frame")

    def menu_items() -> list[dict]:
        return sorted(
            (e for e in agent.elements() if e["role"].startswith("object.") and on_screen(e)),
            key=lambda e: (e["bounds"]["x"], e["bounds"]["y"]),
        )

    def pane_rows():
        w.settle()
        return sorted(agent.elements("selection_pane.row"), key=lambda el: el["bounds"]["y"])

    try:
        click_command(w, agent, agent.one("insert.rectangle"))
        rect = agent.one("shape.rectangle")
        # Shift-click the body too: two objects selected.
        body = agent.one(BODY_ROLE)["bounds"]
        w.control(f"shift+click {int(body['x'] + 24)} {int(body['y'] + 24)}")
        await_state(lambda: len(frames()) == 2, "Shift+click added the body to the selection")

        # The rectangle's menu: Group is on, Ungroup is off.
        w.right_click(*middle(rect))
        w.settle()
        items = menu_items()
        roles = [e["role"] for e in items]
        assert roles[roles.index("object.align_menu") + 1 : roles.index("object.align_menu") + 3] == ["object.group", "object.ungroup"], roles
        by_role = {e["role"]: e for e in items}
        assert by_role["object.group"]["kind"] == "button" and by_role["object.ungroup"]["kind"] == "label", by_role
        w.screenshot("group-object-menu")
        revision, depth = agent.status()
        w.click(*middle(by_role["object.group"]))
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Group from the menu is one undo step")
        await_state(lambda: len(agent.any("slide.group")) == 1 and len(frames()) == 1, "the menu grouped the selection")
        group = agent.one("slide.group")

        # Right-click the group's frame: the object menu for the group.
        g = group["bounds"]
        w.right_click(g["x"] + g["width"] / 2, g["y"] + 1)
        w.settle()
        roles = [e["role"] for e in menu_items()]
        assert roles == [
            "object.cut", "object.copy", "object.paste",
            "object.bring_to_front_menu", "object.send_to_back_menu",
            "object.align_menu", "object.group", "object.ungroup", "object.size_position", "object.lock", "object.delete",
        ], roles
        by_role = {e["role"]: e for e in menu_items()}
        assert by_role["object.group"]["kind"] == "label" and by_role["object.ungroup"]["kind"] == "button", by_role
        w.screenshot("group-frame-context-menu")
        w.key("escape")
        w.settle()
        assert not menu_items()
        # Shift+F10 opens the same menu.
        w.key("shift+f10")
        w.settle()
        assert [e["role"] for e in menu_items()] == roles
        ungroup = next(e for e in menu_items() if e["role"] == "object.ungroup")
        revision, depth = agent.status()
        w.click(*middle(ungroup))
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "Ungroup from the menu is one undo step")
        await_state(lambda: not agent.any("slide.group") and len(frames()) == 2, "Ungroup selected what was in the group")
        w.key("ctrl+z")
        await_state(lambda: agent.status() == (revision + 2, depth), "undo of Ungroup")

        # The Selection Pane: Group 1 over the rectangle and body, then the
        # title. Drag the title onto the group's row: it goes into the group.
        click_command(w, agent, agent.one("view.toggle_selection_pane"))
        await_state(lambda: len(agent.any("selection_pane.row")) == 4, "a row for the group and each object")
        rows = pane_rows()
        assert [r["text"] for r in rows] == ["Group 1", "Rectangle 1", "Body", "Title"], [r["text"] for r in rows]
        indent = rows[1]["bounds"]["x"]
        assert rows[3]["bounds"]["x"] < indent, rows
        tx, ty = middle(rows[3])
        gx, gy = middle(rows[0])
        revision, depth = agent.status()
        w.control(f"down {tx:.2f} {ty:.2f}")
        w.control(f"move {gx:.2f} {gy - 2:.2f}")
        w.control(f"move {gx:.2f} {gy:.2f}")
        w.settle()
        w.screenshot("group-pane-drag-onto-group")
        w.control(f"up {gx:.2f} {gy:.2f}")
        await_state(lambda: agent.status() == (revision + 1, depth + 1), "a pane drag is one undo step")
        rows = pane_rows()
        assert [r["text"] for r in rows] == ["Group 1", "Title", "Rectangle 1", "Body"], [r["text"] for r in rows]
        assert all(abs(r["bounds"]["x"] - indent) < 0.5 for r in rows[1:]), rows
        w.screenshot("group-pane-after-drag-into-group")
        w.key("ctrl+z")
        await_state(lambda: [r["text"] for r in pane_rows()] == ["Group 1", "Rectangle 1", "Body", "Title"], "undo took the title back out")
        w.key("ctrl+shift+z")
        await_state(lambda: [r["text"] for r in pane_rows()] == ["Group 1", "Title", "Rectangle 1", "Body"], "redo put it back in")
        assert w.quit() == 0
    finally:
        w.close()
    print("[group menus] Group and Ungroup on object menus, the group frame's menu, Shift+F10, Selection Pane drag into a group with undo and redo passed")


def check_group_ribbon_icons(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """The ribbon's Group and Ungroup buttons have icons (#85), drawn in
    the chrome's text colour in every appearance: Light, Dark, a dark and
    a light desktop palette, and high contrast."""
    toolbar = tmp / "ribbon-toolbar.txt"
    toolbar.write_text("ribbon\n", encoding="utf-8")
    state = tmp / "group-icons-omarchy"
    looks = (
        ("light", "light", None, {}),
        ("dark", "dark", None, {}),
        ("ethereal", "system", ("ethereal", ETHEREAL_THEME), {}),
        ("flexoki-light", "system", ("flexoki-light", FLEXOKI_LIGHT_THEME), {}),
        ("high-contrast", "dark", None, {"DAGDA_APPEARANCE_CONTRAST": "high"}),
    )
    for generation, (name, appearance, theme, extra) in enumerate(looks, 1):
        config = tmp / f"group-icons-{name}"
        (config / "visideck").mkdir(parents=True, exist_ok=True)
        (config / "visideck" / "appearance.txt").write_text(appearance + "\n", encoding="utf-8")
        env = {"VISIDECK_TOOLBAR_SETTINGS": str(toolbar), **extra}
        if theme is not None:
            write_omarchy_theme(state, theme[0], theme[1], generation)
            env[OMARCHY_STATE_ENV] = str(state)
        w = Window(binary, sock, capture, config_home=config, env=env)
        agent = Agent(client, sock)
        try:
            w.control("resize 1600x900")
            w.settle()
            group, ungroup = agent.one("ribbon.arrange.group"), agent.one("ribbon.arrange.ungroup")
            shot = w.screenshot(f"group-ribbon-icons-{name}")
            for button in (group, ungroup):
                b = button["bounds"]
                # The glyph sits at the button's left; the label to its right.
                icon = {"x": b["x"] + 2, "y": b["y"] + 1, "width": min(22, b["width"] - 4), "height": b["height"] - 2}
                px = [p for _, _, p in shot.pixels(icon)]
                ground = max(set(px), key=px.count)
                ink = sum(1 for p in px if sum(abs(a - c) for a, c in zip(p, ground)) > 120)
                assert ink >= 12, (name, button["role"], ink)
            assert w.quit() == 0
        finally:
            w.close()
    print("[group icons] Group and Ungroup ribbon icons drawn in Light, Dark, two desktop palettes and high contrast passed")


def check_stack_layout(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Arrange > Stack Layout… (#86): the dialog makes a group a column in
    one undo step, its children one under another with equal gaps; a child
    dragged within the stack moves to its nearest place in it, one undo
    step; the column survives save and reopen. Run in Light and Dark."""
    for appearance in ("light", "dark"):
        doc = tmp / f"stack-{appearance}.vdeck"
        write_document(doc, [(1, 2, "Stacked")])
        config = tmp / f"stack-{appearance}"
        (config / "visideck").mkdir(parents=True, exist_ok=True)
        (config / "visideck" / "appearance.txt").write_text(appearance + "\n", encoding="utf-8")
        w = Window(binary, sock, capture, doc, config_home=config)
        agent = Agent(client, sock)

        def frames():
            w.settle()
            return agent.any("box.frame")

        def boxes():
            w.settle()
            return [agent.one(role)["canvas_bounds"] for role in (HEADLINE_ROLE, BODY_ROLE, "shape.rectangle")]

        def one_step(revision: int, depth: int) -> bool:
            now = agent.status()
            return now[0] > revision and now[1] == depth + 1

        def column_ok(bs) -> bool:
            bs = sorted(bs, key=lambda b: b["y"])
            gaps = [b["y"] - (a["y"] + a["height"]) for a, b in zip(bs, bs[1:])]
            return all(g > 1 for g in gaps) and abs(gaps[0] - gaps[1]) < 1.5 and abs(bs[0]["x"] - bs[1]["x"]) < 1 and abs(bs[1]["x"] - bs[2]["x"]) < 1

        try:
            click_command(w, agent, agent.one("insert.rectangle"))
            sheet = agent.one("canvas.slide")["bounds"]
            w.click(sheet["x"] + 4, sheet["y"] + 4)
            w.key("ctrl+a")
            await_state(lambda: len(frames()) == 3, "Ctrl+A selected the title, body and rectangle")
            assert agent.one("arrange.stack_layout")["kind"] == "label", "Stack Layout needs a group"
            w.key("ctrl+g")
            await_state(lambda: len(agent.any("slide.group")) == 1, "grouped")
            assert agent.one("arrange.stack_layout")["kind"] == "button"
            click_command(w, agent, agent.one("arrange.stack_layout"))
            await_state(lambda: len(agent.any("stack.panel")) == 1, "Stack Layout… opened its dialog")
            w.click(*middle(agent.one("stack.direction.column")))
            w.settle()
            w.screenshot(f"stack-dialog-{appearance}")
            revision, depth = agent.status()
            w.click(*middle(agent.one("stack.apply")))
            # The layout that follows advances the revision again, in the same step.
            await_state(lambda: one_step(revision, depth), "Apply is one undo step")
            await_state(lambda: not agent.any("stack.panel"), "Apply closed the dialog")
            await_state(lambda: column_ok(boxes()), "the group is a column with equal gaps")
            w.screenshot(f"stack-column-{appearance}")

            # Double-click the rectangle to enter the group, then drag it
            # above the topmost box: it goes first in the column.
            rect = agent.one("shape.rectangle")
            w.double_click(*middle(rect))
            await_state(lambda: len(frames()) == 1 and not agent.any("slide.group"), "double-click entered the stack")
            top = min(boxes(), key=lambda b: b["y"])
            first = min((agent.one(r) for r in (HEADLINE_ROLE, BODY_ROLE)), key=lambda e: e["bounds"]["y"])["bounds"]
            x, y = middle(agent.one("shape.rectangle"))
            revision, depth = agent.status()
            w.batch(f"down {x} {y}", f"move {x} {first['y'] - 4}", f"up {x} {first['y'] - 4}")
            await_state(lambda: one_step(revision, depth), "a drag within the stack is one undo step")
            await_state(lambda: column_ok(boxes()) and abs(boxes()[2]["y"] - top["y"]) < 1, "the rectangle went first in the column")
            w.screenshot(f"stack-reordered-{appearance}")
            w.key("ctrl+z")
            await_state(lambda: column_ok(boxes()) and boxes()[2]["y"] > top["y"] + 1, "undo put the rectangle back")

            w.key("ctrl+s")
            w.settle()
            assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
            saved = boxes()
            assert w.quit() == 0
            w = Window(binary, sock, capture, doc, config_home=config)
            agent = Agent(client, sock)
            assert all(same_box(a, b) for a, b in zip(boxes(), saved)), (boxes(), saved)
            assert w.quit() == 0
        finally:
            w.close()
    print("[stack layout] Stack Layout… dialog, column with equal gaps, drag to reorder with undo, save and reopen in Light and Dark passed")


def check_box_layout(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    choice = tmp / "layout-choice"
    w = Window(binary, sock, capture, save_as_file=choice)
    agent = Agent(client, sock)

    def export_origin(name):
        pdf = tmp / f"{name}.pdf"
        choice.write_text(str(pdf))
        click_command(w, agent, agent.one("deck.export_pdf"))
        w.settle()
        assert pdf.is_file()
        xml = subprocess.check_output(["pdftotext", "-bbox", str(pdf), "-"])
        word, = [el for el in ET.fromstring(xml).iter() if el.tag.endswith("word") and el.text == "Marker"]
        return float(word.attrib["xMin"]), float(word.attrib["yMin"])

    def present_body():
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        el = agent.one(PRESENT_BODY_ROLE)
        assert el["text"] == "Marker"
        assert w.screenshot("layout-present").count(el["bounds"], (46, 54, 69)) > 8
        w.key("escape")
        w.settle()
        return el["canvas_bounds"]

    def check_move(before, after, sheet_width):
        assert abs(after["x"] - before["x"] - sheet_width / 8) < 0.02, (before, after)
        assert abs(after["y"] - before["y"] - sheet_width * 9 / 160) < 0.02, (before, after)
        assert abs(after["width"] - before["width"] / 2) < 0.02, (before, after)
        assert abs(after["height"] - before["height"] / 2) < 0.02, (before, after)

    try:
        body = agent.one(BODY_ROLE)
        field = body["id"]
        code, _ = agent.rename("commit", field, agent.revision(field), "Marker")
        assert code == 0
        base = str(agent.revision(field))
        initial_present = present_body()
        initial_pdf = export_origin("layout-before") if shutil.which("pdftotext") else None
        # Move 1/8 of the slide right and 1/10 down. Shrink both dimensions.
        args = (str(field), "set_rect", base, "rect", "3048000", "4286250", "4572000", "457200")
        code, reply = agent.call("preview", *args)
        assert code == 0 and reply["ok"] and agent.revision(field) == int(base)
        code, reply = agent.call("commit", *args)
        assert code == 0 and reply["ok"]
        code, reply = agent.call("commit", *args)
        assert code != 0 and reply["error"] == "Stale_Revision", reply
        moved = agent.one(BODY_ROLE)
        check_move(body["canvas_bounds"], moved["canvas_bounds"], agent.one("canvas.slide")["canvas_bounds"]["width"])
        assert w.screenshot("layout-editor").ink_right_edge(moved["bounds"], dark=True) > moved["bounds"]["x"] + 8
        # Present lays the text out in the box less the editor's text inset, plus the
        # label's own pads, so its label changes size by the box's change rather than
        # in proportion, and never gets shorter than one line of text.
        after_present = present_body()
        k = 920 / agent.one("canvas.slide")["canvas_bounds"]["width"]
        assert abs(after_present["x"] - initial_present["x"] - 920 / 8) < 0.02, (initial_present, after_present)
        assert abs(after_present["y"] - initial_present["y"] - 920 * 9 / 160) < 0.02, (initial_present, after_present)
        grew = (moved["canvas_bounds"]["width"] - body["canvas_bounds"]["width"]) * k
        assert abs(after_present["width"] - initial_present["width"] - grew) < 0.05, (initial_present, after_present)
        assert moved["canvas_bounds"]["height"] * k <= after_present["height"] < initial_present["height"], (initial_present, after_present)
        if initial_pdf:
            x, y = export_origin("layout-after")
            assert abs(x - initial_pdf[0] - 120) < 0.1 and abs(y - initial_pdf[1] - 54) < 0.1
        w.key("ctrl+z")
        w.settle()
        assert agent.one(BODY_ROLE)["canvas_bounds"] == body["canvas_bounds"]
        assert agent.one(BODY_ROLE)["text"] == "Marker"
        print("[layout] driver set_rect moved and resized the painted body in the editor and Present; Ctrl+Z restored it")
        assert w.quit() == 0
    finally:
        w.close()


def check_export_pdf(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """File > Export PDF: shared chooser seam, greyed out while presenting,
    failure status, and bullet positions matching Present."""
    doc = tmp / "export-pdf.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "export-choice"
    out_pdf = tmp / "exported.pdf"
    w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
    agent = Agent(client, sock)
    try:
        body = agent.one(BODY_ROLE)
        item = "Width " * 24 + "end"
        raw = "- " + item + "\n  • Nested\n    - Deep"
        add_last_bullet(w, agent, body, raw)
        revision = agent.revision(body["id"])

        exp = agent.one("deck.export_pdf")
        assert (exp["kind"], exp["text"], exp["actions"]) == ("button", "Export PDF", ["activate"]), exp

        # Greyed out while presenting; capture Present's painted bullet positions.
        click_command(w, agent, agent.one(PRESENT_ROLE))
        exp_present = agent.one("deck.export_pdf")
        assert exp_present["kind"] == "label" and exp_present["actions"] == [], exp_present
        label = agent.one(PRESENT_BODY_ROLE)
        present_lines = label["text"].splitlines()
        w.key("escape")
        w.settle()
        exp_after = agent.one("deck.export_pdf")
        assert (exp_after["kind"], exp_after["actions"]) == ("button", ["activate"]), exp_after

        # Cancelled export leaves the dirty state visible.
        choice.unlink(missing_ok=True)
        click_command(w, agent, agent.one("deck.export_pdf"))
        w.settle()
        assert agent.one("deck.save_status")["text"] == "Unsaved changes"
        assert not out_pdf.exists()

        # Failed export (destination is a directory) shows its reason like a failed save.
        choice.write_text(str(tmp), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_pdf"))
        deadline = time.monotonic() + 5
        while not agent.one("deck.save_status")["text"].startswith("Not exported:"):
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)

        # Successful export writes a valid PDF without changing the deck or saved path.
        choice.write_text(str(out_pdf), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_pdf"))
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Exported PDF":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        assert out_pdf.exists() and out_pdf.read_bytes().startswith(b"%PDF-1.4\n")
        assert agent.revision(body["id"]) == revision

        # Compare exported PDF bullet positions with Present when pdftotext is available.
        if shutil.which("pdftotext"):
            res = subprocess.run(["pdftotext", "-bbox", str(out_pdf), "-"], capture_output=True, text=True, check=True)
            root = ET.fromstring(res.stdout)
            pages = [el for el in root.iter() if el.tag.endswith("page")]
            assert len(pages) == 4, len(pages)
            words = [
                (float(el.attrib["yMin"]), float(el.attrib["xMin"]), el.text or "")
                for el in pages[0].iter() if el.tag.endswith("word")
            ]
            visual: list[list[tuple[float, float, str]]] = []
            for y, x, text in sorted(words, key=lambda item: (item[0], item[1])):
                if not visual or abs(y - visual[-1][0][0]) > 4.0:
                    visual.append([(y, x, text)])
                else:
                    visual[-1].append((y, x, text))
            pdf_lines = [(sorted(g, key=lambda item: item[1])[0][1], " ".join(item[2] for item in sorted(g, key=lambda item: item[1]))) for g in visual]
            # Line 0 is the slide title; remaining lines are the bullet body.
            body_pdf = pdf_lines[1:]
            assert body_pdf[0][1].startswith("• Width"), body_pdf
            assert body_pdf[-2][1] == "• Nested" and body_pdf[-1][1] == "• Deep", body_pdf
            x0 = body_pdf[0][0]
            x_nested = body_pdf[-2][0]
            x_deep = body_pdf[-1][0]
            assert all(x > x0 + 4.0 for x, _ in body_pdf[1:]), body_pdf
            assert abs((x_deep - x_nested) - (x_nested - x0)) < 0.5, (x0, x_nested, x_deep)
            assert present_lines[-2:] == ["  • Nested", "    • Deep"]

        assert w.quit() == 0
    finally:
        w.close()
    print("[export pdf] shared chooser, disabled in Present, error status, and bullet positions passed")


def check_export_pptx(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """File > Export PowerPoint: shared chooser seam, greyed out while
    presenting, failure status, deterministic valid ZIP, and bullet levels."""
    doc = tmp / "export-pptx.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "export-pptx-choice"
    out_pptx = tmp / "exported.pptx"
    w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
    agent = Agent(client, sock)
    try:
        body = agent.one(BODY_ROLE)
        raw = "Plain intro\n- First Zoë\n  • Nested café\n    - Deep"
        add_last_bullet(w, agent, body, raw)
        revision = agent.revision(body["id"])

        exp = agent.one("deck.export_pptx")
        assert (exp["kind"], exp["text"], exp["actions"]) == ("button", "Export PowerPoint", ["activate"]), exp

        # Greyed out while presenting.
        click_command(w, agent, agent.one(PRESENT_ROLE))
        exp_present = agent.one("deck.export_pptx")
        assert exp_present["kind"] == "label" and exp_present["actions"] == [], exp_present
        w.key("escape")
        w.settle()
        exp_after = agent.one("deck.export_pptx")
        assert (exp_after["kind"], exp_after["actions"]) == ("button", ["activate"]), exp_after

        # Cancelled chooser writes nothing and keeps dirty status.
        choice.unlink(missing_ok=True)
        click_command(w, agent, agent.one("deck.export_pptx"))
        w.settle()
        assert agent.one("deck.save_status")["text"] == "Unsaved changes"
        assert not out_pptx.exists()

        # Failed export (destination is a directory) shows its reason.
        choice.write_text(str(tmp), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_pptx"))
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Not exported: could not write the PowerPoint file.":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)

        # Successful export writes a valid .pptx without changing the deck.
        choice.write_text(str(out_pptx), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_pptx"))
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Exported PowerPoint":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        assert out_pptx.exists() and agent.revision(body["id"]) == revision
        if shutil.which("unzip"):
            subprocess.run(["unzip", "-t", str(out_pptx)], capture_output=True, text=True, check=True)
        with zipfile.ZipFile(out_pptx, "r") as zf:
            assert zf.testzip() is None
            slide1 = zf.read("ppt/slides/slide1.xml").decode("utf-8")
            assert 'lvl="0"' in slide1 and 'lvl="1"' in slide1 and 'lvl="2"' in slide1, slide1
            assert "First Zoë" in slide1 and "Nested café" in slide1, slide1

        assert w.quit() == 0
    finally:
        w.close()
    print("[export pptx] shared chooser, disabled in Present, error status, and valid PPTX with bullet levels passed")


MASTER_ART = Path(__file__).resolve().parent.parent / "fixtures" / "master-art-v10.vdeck"
ART_GREEN = (20, 160, 40)
ART_RED = (200, 10, 10)
TILE_MAGENTA = (226, 52, 131)


def rgb_at_fraction(img: "Image", bounds: dict, fx: float, fy: float) -> tuple[int, int, int]:
    x = min(img.width - 1, int(bounds["x"] + bounds["width"] * fx))
    y = min(img.height - 1, int(bounds["y"] + bounds["height"] * fy))
    row = img.rows[y]
    i = x * img.bpp
    return (row[i], row[i + 1], row[i + 2])


def export_current_png(w: "Window", agent: "Agent", choice: Path, out: Path) -> "Image":
    choice.write_text(str(out), encoding="utf-8")
    click_command(w, agent, agent.one("deck.export_png"))
    w.click(*middle(agent.one("export_png.confirm")))
    w.settle()
    deadline = time.monotonic() + 5
    while agent.one("deck.save_status")["text"] != "Exported PNG":
        assert time.monotonic() < deadline, agent.one("deck.save_status")
        time.sleep(0.01)
    return Image(out)


def check_slide_backgrounds(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Design > Format Background… sets a theme colour and then a picture
    (filled, then fitted) as the slide's background, each one undo step, and
    the editor, the rail, Present and PNG export all draw it; the picture
    lies exactly on the slide; an agent sets a colour through the advertised
    edit."""
    doc = tmp / "backgrounds.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "backgrounds-choice"
    tile = Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def surfaces(name: str, want, fx: float = 0.03, fy: float = 0.03) -> None:
        """The slide's corner in the editor, its thumbnail, Present and a PNG."""
        shot = w.screenshot(name)
        slide = agent.one(SLIDE_ROLE)["bounds"]
        thumb = agent.elements("thumbnail.background")[0]["bounds"]
        for where, box in (("editor", slide), ("thumbnail", thumb)):
            got = rgb_at_fraction(shot, box, fx, fy)
            assert close(got, want, 10), (where, got, want, shot.path)
        w.key("f5")
        w.settle()
        sheet = agent.one("present.slide")["bounds"]
        shown = w.screenshot(name + "-present")
        got = rgb_at_fraction(shown, sheet, fx, fy)
        assert close(got, want, 10), ("present", got, want, shown.path)
        w.key("escape")
        w.settle()
        png = export_current_png(w, agent, choice, tmp / f"{name}.png")
        got = rgb_at_fraction(png, {"x": 0, "y": 0, "width": png.width, "height": png.height}, fx, fy)
        assert close(got, want, 6), ("png", got, want)

    try:
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        command("design.format_background")
        assert agent.any("background.panel")
        swatch = agent.one("background.swatch.accent2")
        palette = w.screenshot("background-dialog")
        colour = rgb_at_fraction(palette, swatch["bounds"], 0.5, 0.5)
        rev, depth = agent.status()
        w.click(*middle(swatch))
        w.settle()
        assert agent.status() == (rev + 1, depth + 1), "a swatch is one undo step"
        w.click(*middle(agent.one("background.close")))
        w.settle()
        assert not agent.any("background.panel")
        surfaces("background-solid", colour)

        # A picture fills the slide; the clear hit surface keeps the slide's ID.
        choice.write_text(str(tile), encoding="utf-8")
        command("design.format_background")
        assert agent.one("background.fill")["toggle"] == "on"
        w.click(*middle(agent.one("background.picture")))
        w.settle()
        assert agent.status()[1] == depth + 2
        w.click(*middle(agent.one("background.close")))
        w.settle()
        slide = agent.one(SLIDE_ROLE)
        picture = agent.one("slide.background_picture")
        assert same_box(picture["bounds"], slide["bounds"]), (picture, slide)
        assert same_box(agent.one("slide.sheet")["bounds"], slide["bounds"])
        surfaces("background-picture", TILE_MAGENTA)

        # Fit leaves the slide's own colour above and below the 2:1 picture.
        command("design.format_background")
        w.click(*middle(agent.one("background.fit")))
        w.settle()
        assert agent.one("background.fit")["toggle"] == "on"
        w.click(*middle(agent.one("background.close")))
        w.settle()
        shot = w.screenshot("background-fit")
        box = agent.one(SLIDE_ROLE)["bounds"]
        assert close(rgb_at_fraction(shot, box, 0.5, 0.5), TILE_MAGENTA, 10)
        assert not close(rgb_at_fraction(shot, box, 0.5, 0.01), TILE_MAGENTA, 40), shot.path
        fitted = agent.one("slide.background_picture")["bounds"]
        assert same_box({"x": box["x"], "y": fitted["y"], "width": box["width"], "height": fitted["height"]}, fitted), (fitted, box)
        assert fitted["height"] < box["height"] - 4, (fitted, box)

        # Undo goes back through fit, picture and colour.
        for _ in range(3):
            w.key("ctrl+z")
            w.settle()
        assert not agent.any("slide.background_picture")
        assert agent.status()[1] == depth

        # An agent colours the second slide.
        w.click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        slide_id = agent.one(SLIDE_ROLE)["id"]
        code, edits = agent.call("edits", str(slide_id))
        assert code == 0 and {"name": "set_background", "argument": "text"} in edits["edits"], edits
        assert {"name": "apply_background_to_all", "argument": "none"} in edits["edits"], edits
        code, reply = agent.call("commit", str(slide_id), "set_background", str(edits["revision"]), "text", "#1E90FF")
        assert code == 0, reply
        w.settle()
        shot = w.screenshot("background-agent")
        thumb = agent.elements("thumbnail.background")[1]["bounds"]
        assert close(rgb_at_fraction(shot, thumb, 0.04, 0.04), (0x1E, 0x90, 0xFF), 10), shot.path
    finally:
        w.close()


def check_slide_size(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Design > Slide Size (#23): Standard (4:3) makes the editor, the rail,
    the Slide Sorter, Present and PNG export 4:3 in one undo step, survives
    save and reopen, and looks right in light and dark; Undo goes back to
    16:9; an agent changes it through set_slide_size."""
    doc = tmp / "slide-size.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "slide-size-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def ratio(el: dict) -> float:
        b = el["bounds"]
        return b["width"] / b["height"]

    def shaped(want: float) -> None:
        assert abs(ratio(agent.one(SLIDE_ROLE)) - want) < 0.01, agent.one(SLIDE_ROLE)
        for thumb in agent.elements("thumbnail.background"):
            assert abs(ratio(thumb) - want) < 0.03, thumb

    def checked() -> list[str]:
        return [r for r in ("design.slide_size_16_9", "design.slide_size_4_3") if agent.one(r).get("checked")]

    try:
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        shaped(16 / 9)
        assert checked() == ["design.slide_size_16_9"], checked()
        assert agent.one("design.slide_size")["text"] == "Slide Size"
        _, depth = agent.status()
        w.control("appearance scheme=light")
        w.settle()
        # The submenu, open, with Widescreen checked.
        open_menu(w, agent, "Design")
        px, py = middle(agent.one("design.slide_size"))
        w.control(f"hover {px:.2f} {py:.2f}")
        w.settle()
        assert on_screen(agent.one("design.slide_size_4_3"))
        w.screenshot("slide-size-menu-light")
        w.click(*middle(agent.one("design.slide_size_4_3")))
        w.settle()
        assert checked() == ["design.slide_size_4_3"], checked()
        assert agent.status()[1] == depth + 1, "the size change is one undo step"
        shaped(4 / 3)
        w.screenshot("slide-size-4x3-light")

        w.key("f5")
        w.settle()
        sheet = agent.one("present.slide")
        assert abs(ratio(sheet) - 4 / 3) < 0.01, sheet
        w.screenshot("slide-size-4x3-present")
        w.key("escape")
        w.settle()

        command("view.slide_sorter")
        tiles = agent.elements("thumbnail.background")
        assert tiles and all(abs(ratio(t) - 4 / 3) < 0.03 for t in tiles), tiles
        w.screenshot("slide-size-4x3-sorter")
        command("view.slide_sorter")
        w.settle()

        png = export_current_png(w, agent, choice, tmp / "slide-size.png")
        assert (png.width, png.height) == (1920, 1440), (png.width, png.height)

        w.control("appearance scheme=dark")
        w.settle()
        shaped(4 / 3)
        w.screenshot("slide-size-4x3-dark")
        w.control("appearance scheme=light")
        w.settle()

        # Undo goes back to 16:9 in one step; Redo to 4:3 again.
        w.key("ctrl+z")
        w.settle()
        assert agent.status()[1] == depth
        shaped(16 / 9)
        assert checked() == ["design.slide_size_16_9"], checked()
        w.key("ctrl+shift+z")
        w.settle()
        shaped(4 / 3)

        # Saved and opened again, the deck is still 4:3.
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
    finally:
        w.close()

    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    try:
        w.settle()
        shaped(4 / 3)
        assert checked() == ["design.slide_size_4_3"], checked()
        # An agent puts it back to 16:9.
        slide_id = agent.one(SLIDE_ROLE)["id"]
        code, edits = agent.call("edits", str(slide_id))
        assert code == 0 and {"name": "set_slide_size", "argument": "text"} in edits["edits"], edits
        code, reply = agent.call("commit", str(slide_id), "set_slide_size", str(edits["revision"]), "text", "16:9")
        assert code == 0, reply
        w.settle()
        shaped(16 / 9)
        assert checked() == ["design.slide_size_16_9"], checked()
    finally:
        w.close()


def check_custom_slide_size(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Design > Slide Size > Custom Size…: the dialog opens on the deck's
    size in the locale's unit, takes 16:10 in centimetres and in inches,
    refuses a size outside the engine's limits with a message, applies as
    one undo step, and Present and PNG export follow the new shape; light
    and dark."""
    doc = tmp / "custom-size.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "custom-size-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice, env={"LC_ALL": "", "LC_MEASUREMENT": "en_GB.UTF-8"})
    agent = Agent(client, sock)

    def press(role):
        w.click(*middle(agent.one(role)))
        w.settle()

    def ratio(el: dict) -> float:
        b = el["bounds"]
        return b["width"] / b["height"]

    def on(role) -> bool:
        return agent.one(role).get("toggle") == "on"

    def checked() -> list[str]:
        return [r for r in ("design.slide_size_16_9", "design.slide_size_4_3") if agent.one(r).get("checked")]

    def enter(role, text):
        press(role)
        w.key("ctrl+a")
        w.text(text)
        w.settle()

    def open_dialog():
        click_command(w, agent, agent.one("design.slide_size_custom"))
        assert agent.any("slide_size.panel")

    try:
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        w.control("appearance scheme=light")
        w.settle()
        assert agent.one("design.slide_size_custom")["text"] == "Custom Size…"
        _, depth = agent.status()
        # On the Slide Size submenu, after the two presets.
        open_menu(w, agent, "Design")
        px, py = middle(agent.one("design.slide_size"))
        w.control(f"hover {px:.2f} {py:.2f}")
        w.settle()
        assert on_screen(agent.one("design.slide_size_custom"))
        assert agent.one("design.slide_size_custom")["bounds"]["y"] > agent.one("design.slide_size_4_3")["bounds"]["y"]
        w.screenshot("custom-size-menu-light")
        w.key("escape")
        w.key("escape")
        w.settle()

        # It opens on the deck's size, in centimetres for en_GB.
        open_dialog()
        assert agent.one("slide_size.width")["text"] == "33.867", agent.one("slide_size.width")
        assert agent.one("slide_size.height")["text"] == "19.05", agent.one("slide_size.height")
        assert on("slide_size.cm") and not on("slide_size.inches")
        assert on("slide_size.preset_16_9") and on("slide_size.landscape")
        assert agent.one("slide_size.note")["text"] == "Current size: 33.867 × 19.05 cm (16:9)", agent.one("slide_size.note")
        w.screenshot("custom-size-dialog-light")

        # Out of range: refused with a message, nothing changes.
        enter("slide_size.width", "200")
        press("slide_size.ok")
        assert agent.any("slide_size.panel")
        assert agent.one("slide_size.note")["text"] == "Width and height must each be between 2.54 and 142.24 cm.", agent.one("slide_size.note")
        assert agent.status()[1] == depth
        w.screenshot("custom-size-invalid-light")

        # 16:10 in centimetres; Portrait and back to Landscape swap it.
        enter("slide_size.width", "25.4")
        enter("slide_size.height", "15.875")
        assert on("slide_size.preset_16_10"), agent.one("slide_size.preset_16_10")
        press("slide_size.portrait")
        assert agent.one("slide_size.width")["text"] == "15.875" and on("slide_size.portrait")
        press("slide_size.landscape")
        assert agent.one("slide_size.width")["text"] == "25.4" and on("slide_size.landscape")
        press("slide_size.ok")
        assert not agent.any("slide_size.panel")
        assert agent.status()[1] == depth + 1, "the size change is one undo step"
        assert abs(ratio(agent.one(SLIDE_ROLE)) - 1.6) < 0.01, agent.one(SLIDE_ROLE)
        assert checked() == [], checked()
        w.screenshot("custom-size-16x10-light")

        w.key("f5")
        w.settle()
        sheet = agent.one("present.slide")
        assert abs(ratio(sheet) - 1.6) < 0.01, sheet
        w.screenshot("custom-size-16x10-present")
        w.key("escape")
        w.settle()

        png = export_current_png(w, agent, choice, tmp / "custom-size.png")
        assert (png.width, png.height) == (1920, 1200), (png.width, png.height)

        # Dark: it opens on the custom size; Inches shows it in inches.
        w.control("appearance scheme=dark")
        w.settle()
        open_dialog()
        assert agent.one("slide_size.width")["text"] == "25.4"
        assert agent.one("slide_size.note")["text"] == "Current size: 25.4 × 15.875 cm"
        press("slide_size.inches")
        assert agent.one("slide_size.width")["text"] == "10" and agent.one("slide_size.height")["text"] == "6.25"
        assert on("slide_size.inches") and on("slide_size.preset_16_10")
        w.screenshot("custom-size-dialog-dark")
        w.key("escape")
        w.settle()
        assert not agent.any("slide_size.panel") and agent.status()[1] == depth + 1

        # Undo back to 16:9; then 16:10 typed in inches, from the keyboard:
        # the width field has focus, Tab reaches the height.
        w.key("ctrl+z")
        w.settle()
        assert abs(ratio(agent.one(SLIDE_ROLE)) - 16 / 9) < 0.01
        assert agent.status()[1] == depth
        open_dialog()
        assert on("slide_size.inches"), "the unit chosen last is kept"
        assert agent.one("slide_size.width")["text"] == "13.333"
        enter("slide_size.width", "10")
        w.key("tab")
        w.key("ctrl+a")
        w.text("6.25")
        w.settle()
        assert agent.one("slide_size.height")["text"] == "6.25", agent.one("slide_size.height")
        w.screenshot("custom-size-inches-dark")
        # Tab past Inches, Centimetres, Landscape and Portrait to OK.
        w.key("tab", 5)
        w.key("enter")
        w.settle()
        assert not agent.any("slide_size.panel")
        assert agent.status()[1] == depth + 1
        assert abs(ratio(agent.one(SLIDE_ROLE)) - 1.6) < 0.01
        w.screenshot("custom-size-16x10-dark")
        w.control("appearance scheme=light")
        w.settle()
    finally:
        w.close()
    print("[custom slide size] Custom Size… took 16:10 in cm and in inches, refused 200 cm, applied as one undo step, and Present and PNG followed, in Light and Dark")


def check_background_graphics(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """On a deck whose master draws a band and whose layout draws a disc,
    every surface shows them; a click on the art still reaches the slide's
    context menu, which opens Format Background…; Hide Background Graphics
    takes them off one slide; Apply to All gives every slide the slide's
    colour and setting in one undo step, and they survive save and reopen."""
    doc = tmp / "master-art.vdeck"
    shutil.copyfile(MASTER_ART, doc)
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    BAND = (0.5, 0.97)
    DISC = (0.9575, 0.0778)

    def thumbs(shot) -> list[tuple[int, int, int]]:
        return [rgb_at_fraction(shot, t["bounds"], *BAND) for t in agent.elements("thumbnail.background")]

    try:
        shot = w.screenshot("art-before")
        slide = agent.one(SLIDE_ROLE)["bounds"]
        assert close(rgb_at_fraction(shot, slide, *BAND), ART_GREEN, 10), shot.path
        assert close(rgb_at_fraction(shot, slide, *DISC), ART_RED, 10), shot.path
        assert all(close(p, ART_GREEN, 12) for p in thumbs(shot)), thumbs(shot)
        art = agent.elements("slide.background_art")
        assert len(art) == 2, art
        band = next(a for a in art if a["kind"] == "rectangle")
        assert same_box(band["bounds"], {"x": slide["x"], "y": slide["y"] + slide["height"] * 6_400_800 / 6_858_000,
                                         "width": slide["width"], "height": slide["height"] * 457_200 / 6_858_000}), band

        # A right-click on the band is a right-click on the slide.
        w.right_click(slide["x"] + slide["width"] * BAND[0], slide["y"] + slide["height"] * BAND[1])
        w.settle()
        item = next(e for e in agent.elements("canvas.format_background") if on_screen(e))
        assert item["text"] == "Format Background…", item
        w.click(*middle(item))
        w.settle()
        assert agent.any("background.panel")
        assert agent.one("background.hide_graphics")["toggle"] == "off"
        rev, depth = agent.status()
        w.click(*middle(agent.one("background.hide_graphics")))
        w.settle()
        assert agent.one("background.hide_graphics")["toggle"] == "on"
        assert agent.status() == (rev + 1, depth + 1)
        swatch = agent.one("background.swatch.accent4")
        colour = rgb_at_fraction(w.screenshot("art-dialog"), swatch["bounds"], 0.5, 0.5)
        w.click(*middle(swatch))
        w.settle()
        w.click(*middle(agent.one("background.close")))
        w.settle()
        shot = w.screenshot("art-hidden")
        slide = agent.one(SLIDE_ROLE)["bounds"]
        assert close(rgb_at_fraction(shot, slide, *BAND), colour, 10), shot.path
        assert close(rgb_at_fraction(shot, slide, *DISC), colour, 10), shot.path
        assert not agent.any("slide.background_art")
        got = thumbs(shot)
        assert close(got[0], colour, 12) and all(close(p, ART_GREEN, 12) for p in got[1:]), got
        w.key("f5")
        w.settle()
        shown = w.screenshot("art-hidden-present")
        sheet = agent.one("present.slide")["bounds"]
        assert close(rgb_at_fraction(shown, sheet, *BAND), colour, 10), shown.path
        w.key("right")
        w.settle()
        shown = w.screenshot("art-present-second")
        assert close(rgb_at_fraction(shown, agent.one("present.slide")["bounds"], *BAND), ART_GREEN, 10), shown.path
        w.key("escape")
        w.settle()

        # Apply to All, one step; undo; redo; save.
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        command_depth = agent.status()[1]
        click_command(w, agent, agent.one("design.format_background"))
        w.click(*middle(agent.one("background.apply_all")))
        w.settle()
        assert agent.status()[1] == command_depth + 1
        w.click(*middle(agent.one("background.close")))
        w.settle()
        assert all(close(p, colour, 12) for p in thumbs(w.screenshot("art-applied"))), "Apply to All"
        w.key("ctrl+z")
        w.settle()
        got = thumbs(w.screenshot("art-apply-undone"))
        assert close(got[0], colour, 12) and all(close(p, ART_GREEN, 12) for p in got[1:]), got
        w.key("ctrl+shift+z")
        w.settle()
        assert all(close(p, colour, 12) for p in thumbs(w.screenshot("art-apply-redone")))
        w.key("ctrl+s")
        w.settle()
    finally:
        w.close()

    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    try:
        shot = w.screenshot("art-reopened")
        assert all(close(p, colour, 12) for p in thumbs(shot)), thumbs(shot)
        assert not agent.any("slide.background_art")
    finally:
        w.close()

SLIDE_EMU = (12_192_000, 6_858_000)
DATE_RECT = (727_881, 6_350_000, 2_800_000, 350_000)
FOOTER_RECT = (3_800_000, 6_350_000, 4_592_000, 350_000)
NUMBER_RECT = (8_664_120, 6_350_000, 2_800_000, 350_000)


def on_slide(slide: dict, rect: tuple[int, int, int, int]) -> dict:
    """A rectangle in slide EMU, placed on a slide's bounds."""
    sx, sy = slide["width"] / SLIDE_EMU[0], slide["height"] / SLIDE_EMU[1]
    return {"x": slide["x"] + rect[0] * sx, "y": slide["y"] + rect[1] * sy, "width": rect[2] * sx, "height": rect[3] * sy}


def inked(img: "Image", bounds: dict) -> int:
    """Pixels inside bounds well away from the slide's white."""
    return sum(1 for _, _, p in img.pixels(bounds, inset=1) if max(p) < 170)


def long_date(day: datetime.date) -> str:
    return f"{day.strftime('%B')} {day.day}, {day.year}"


def check_header_footer(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Insert > Header & Footer… turns on a footer, the slide number and a
    long date for one slide (Apply, one undo step), and the editor, the
    rail, Present and a PNG export draw them where the master puts them;
    Slide Number… opens the dialog at the number, which Space turns on,
    and Escape closes it changing nothing; Apply to All gives every slide
    numbers in one step, which undo takes back, and they survive save and
    reopen and come out in PDF and PowerPoint; an agent sets a slide's
    footer through the advertised edit."""
    doc = tmp / "header-footer.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "header-footer-choice"
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    def focused_role() -> str:
        code, reply = agent.call("raw", '{"op":"focus"}')
        assert code == 0 and reply.get("ok"), reply
        path = reply.get("path") or []
        return path[0]["role"] if path else ""

    def wait_status(text: str) -> None:
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != text:
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)

    today = long_date(datetime.date.today())
    try:
        assert not agent.any("slide.footer") and not agent.any("thumbnail.slide_number")
        w.click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        for role, text in (("insert.header_footer", "Header & Footer…"), ("insert.date_time", "Date and Time…"), ("insert.slide_number", "Slide Number…")):
            assert agent.one(role)["text"] == text, agent.one(role)

        # Footer text, the slide number and a long date, for this slide.
        command("insert.header_footer")
        assert agent.any("header_footer.panel")
        assert focused_role() == "header_footer.date", focused_role()
        for role in ("header_footer.date", "header_footer.footer", "header_footer.slide_number"):
            assert agent.one(role)["toggle"] == "off", agent.one(role)
        rev, depth = agent.status()
        w.click(*middle(agent.one("header_footer.slide_number")))
        w.settle()
        w.click(*middle(agent.one("header_footer.footer_text")))
        w.settle()
        w.text("Quarterly review")
        w.settle()
        assert agent.one("header_footer.footer_text")["text"] == "Quarterly review"
        assert agent.one("header_footer.footer")["toggle"] == "on"
        w.click(*middle(agent.one("header_footer.format.long")))
        w.settle()
        assert agent.one("header_footer.format.long")["text"] == today
        assert agent.one("header_footer.date")["toggle"] == "on"
        assert agent.status() == (rev, depth), "nothing changes before Apply"
        preview = w.screenshot("header-footer-dialog")
        for role in ("header_footer.preview.date", "header_footer.preview.footer", "header_footer.preview.number"):
            bar = agent.one(role)["bounds"]
            assert not close(rgb_at_fraction(preview, bar, 0.5, 0.5), (255, 255, 255), 20), (role, preview.path)
        w.click(*middle(agent.one("header_footer.apply")))
        w.settle()
        assert not agent.any("header_footer.panel")
        assert agent.status()[1] == depth + 1, "Apply is one undo step"

        slide = agent.one(SLIDE_ROLE)["bounds"]
        footer, number, date = agent.one("slide.footer"), agent.one("slide.number"), agent.one("slide.date")
        assert (footer["text"], number["text"], date["text"]) == ("Quarterly review", "2", today), (footer, number, date)
        for el, rect in ((footer, FOOTER_RECT), (number, NUMBER_RECT), (date, DATE_RECT)):
            assert same_box(el["bounds"], on_slide(slide, rect)), (el, rect)
        shot = w.screenshot("header-footer-editor")
        for el in (footer, number, date):
            assert inked(shot, el["bounds"]) > 3, (el["role"], shot.path)
        # The number sits at the right of its box.
        right = dict(number["bounds"], x=number["bounds"]["x"] + number["bounds"]["width"] / 2, width=number["bounds"]["width"] / 2)
        assert inked(shot, right) == inked(shot, number["bounds"]), shot.path
        # The rail shows them on this slide only.
        numbers = agent.elements("thumbnail.slide_number")
        assert [n["text"] for n in numbers] == ["2"], numbers
        footers = agent.elements("thumbnail.slide_footer")
        assert len(footers) == 1 and footers[0]["text"] == "Quarterly review", footers
        assert inked(shot, footers[0]["bounds"]) > 0, shot.path

        # Present draws them on the second slide.
        w.key("f5")
        w.settle()
        assert not agent.any("present.slide_footer")
        w.key("right")
        w.settle()
        sheet = agent.one("present.slide")["bounds"]
        shown = w.screenshot("header-footer-present")
        present_number = agent.one("present.slide_number")
        assert present_number["text"] == "2"
        assert same_box(present_number["bounds"], on_slide(sheet, NUMBER_RECT)), present_number
        assert inked(shown, agent.one("present.slide_footer")["bounds"]) > 3, shown.path
        w.key("escape")
        w.settle()

        # A PNG of the slide draws them in the same places.
        png = export_current_png(w, agent, choice, tmp / "header-footer.png")
        page = {"x": 0, "y": 0, "width": png.width, "height": png.height}
        assert inked(png, on_slide(page, FOOTER_RECT)) > 10
        assert inked(png, on_slide(page, NUMBER_RECT)) > 3
        assert inked(png, on_slide(page, DATE_RECT)) > 10

        # Slide Number… opens at the number; Escape closes it changing nothing.
        w.click(*middle(agent.elements(TITLE_ROLE)[2]))
        w.settle()
        depth = agent.status()[1]
        command("insert.slide_number")
        assert focused_role() == "header_footer.slide_number", focused_role()
        w.key("space")
        w.settle()
        assert agent.one("header_footer.slide_number")["toggle"] == "on"
        w.key("escape")
        w.settle()
        assert not agent.any("header_footer.panel")
        assert agent.status()[1] == depth
        assert [n["text"] for n in agent.elements("thumbnail.slide_number")] == ["2"]

        # Apply to All from the second slide: one step for every slide.
        w.click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        command("insert.header_footer")
        assert agent.one("header_footer.footer_text")["text"] == "Quarterly review"
        w.click(*middle(agent.one("header_footer.apply_all")))
        w.settle()
        assert agent.status()[1] == depth + 1
        assert [n["text"] for n in agent.elements("thumbnail.slide_number")] == ["1", "2", "3", "4"]
        w.key("ctrl+z")
        w.settle()
        assert [n["text"] for n in agent.elements("thumbnail.slide_number")] == ["2"]
        w.key("ctrl+shift+z")
        w.settle()
        assert [n["text"] for n in agent.elements("thumbnail.slide_number")] == ["1", "2", "3", "4"]

        # An agent gives the third slide its own footer.
        w.click(*middle(agent.elements(TITLE_ROLE)[2]))
        w.settle()
        slide_id = agent.one(SLIDE_ROLE)["id"]
        code, edits = agent.call("edits", str(slide_id))
        assert code == 0 and {"name": "set_header_footer", "argument": "text"} in edits["edits"], edits
        assert {"name": "apply_header_footer_to_all", "argument": "text"} in edits["edits"], edits
        code, reply = agent.call("commit", str(slide_id), "set_header_footer", str(edits["revision"]), "text", "footer=on:Appendix;number=on")
        assert code == 0, reply
        w.settle()
        assert agent.one("slide.footer")["text"] == "Appendix"
        assert not agent.any("slide.date")
        w.key("ctrl+s")
        w.settle()

        # PDF and PowerPoint carry them.
        pdf = tmp / "header-footer.pdf"
        choice.write_text(str(pdf), encoding="utf-8")
        command("deck.export_pdf")
        wait_status("Exported PDF")
        if shutil.which("pdftotext"):
            text = subprocess.check_output(["pdftotext", "-layout", str(pdf), "-"], text=True)
            pages = text.split("\f")
            assert all("Quarterly review" in pages[i] and today in pages[i] for i in (0, 1, 3)), text
            assert "Appendix" in pages[2] and today not in pages[2], text
            for i in range(4):
                assert pages[i].rstrip().endswith(str(i + 1)), (i, pages[i])
        pptx = tmp / "header-footer.pptx"
        choice.write_text(str(pptx), encoding="utf-8")
        command("deck.export_pptx")
        wait_status("Exported PowerPoint")
        with zipfile.ZipFile(pptx) as ppt:
            slides = [ppt.read(f"ppt/slides/slide{i}.xml").decode() for i in range(1, 5)]
            master = ppt.read("ppt/slideMasters/slideMaster1.xml").decode()
        assert '<p:hf hdr="0"><p:extLst>' in master, master
        for i, xml in enumerate(slides):
            assert f'type="slidenum"' in xml and f"<a:t>{i + 1}</a:t></a:fld>" in xml, xml
        assert "<a:t>Appendix</a:t>" in slides[2] and 'type="datetime4"' not in slides[2]
        assert 'type="datetime4"' in slides[0] and "<a:t>Quarterly review</a:t>" in slides[0]
    finally:
        w.close()

    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    try:
        assert [n["text"] for n in agent.elements("thumbnail.slide_number")] == ["1", "2", "3", "4"]
        assert [f["text"] for f in agent.elements("thumbnail.slide_footer")] == ["Quarterly review", "Quarterly review", "Appendix", "Quarterly review"]
        assert agent.one("slide.footer")["text"] == "Quarterly review"
    finally:
        w.close()


def check_comments(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Insert > Comment… with a word of the title selected starts a thread
    on that text in one undo step; the dialog lists it, takes a reply and a
    resolve, Escape closes it, View > Comments… reopens it, and the thread
    is saved with the deck and is there after reopening."""
    doc = tmp / "comments.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)

    def command(role):
        click_command(w, agent, agent.one(role))

    try:
        assert agent.one("insert.comment")["text"] == "Comment…", agent.one("insert.comment")
        assert agent.one("view.comments")["text"] == "Comments…", agent.one("view.comments")
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.key("ctrl+a")
        w.text("Plan for the quarter")
        w.key("home")
        w.key("shift+right", 4)
        w.settle()
        rev, depth = agent.status()
        command("insert.comment")
        assert agent.any("comments.panel")
        target = agent.one("comments.target")["text"]
        assert target.startswith("New comment on ") and target.endswith(": “Plan”"), target
        assert agent.any("comments.empty")
        w.click(*middle(agent.one("comments.input")))
        w.settle()
        w.text("Can we say this in fewer words?")
        w.settle()
        assert agent.status() == (rev, depth), "typing changes nothing"
        w.click(*middle(agent.one("comments.add")))
        w.settle()
        assert agent.status()[1] == depth + 1, "a comment is one undo step"
        rows = agent.elements("comments.thread")
        assert len(rows) == 1 and "fewer words" in rows[0]["text"] and "“Plan”" in rows[0]["text"], rows
        w.click(*middle(agent.one("comments.input")))
        w.settle()
        w.text("Agreed, trimming it.")
        w.settle()
        w.click(*middle(agent.one("comments.reply")))
        w.settle()
        conversation = agent.one("comments.conversation")["text"]
        assert "fewer words" in conversation and "Agreed, trimming it." in conversation, conversation
        w.screenshot("comments-dialog")
        w.click(*middle(agent.one("comments.resolve")))
        w.settle()
        assert agent.one("comments.resolve")["text"] == "Reopen"
        assert "Resolved" in agent.one("comments.thread")["text"]
        w.screenshot("comments-dialog-resolved")
        w.key("escape")
        w.settle()
        assert not agent.any("comments.panel")
        command("view.comments")
        assert agent.any("comments.panel") and len(agent.elements("comments.thread")) == 1
        w.key("escape")
        w.settle()
        w.key("ctrl+s")
        w.settle()
    finally:
        w.close()
    assert b"cmnt" in doc.read_bytes()

    w = Window(binary, sock, capture, doc)
    agent = Agent(client, sock)
    try:
        command("view.comments")
        rows = agent.elements("comments.thread")
        assert len(rows) == 1 and "Resolved" in rows[0]["text"], rows
        assert "Agreed, trimming it." in agent.one("comments.conversation")["text"]
    finally:
        w.close()


def check_layers(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """View > Layers (#77) on a slide with master art, layout art, its own
    background, its placeholders, a locked rectangle, an ellipse, a hidden
    picture and a footer: one card per layer, back to front, each with its
    label and source. Each card shows only its layer. Hovering a card
    outlines its object; clicking one selects it; dragging the ellipse's
    card past the picture's restacks it in one undo step, which undoes and
    redoes; the master art card opens Slide Master view on the master and
    the layout art card on the layout. In light and dark."""
    tile = Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"
    yellow = (250, 236, 170)

    def colour(shot, x, y):
        i = shot.bpp * int(x)
        return tuple(shot.rows[int(y)][i:i + 3])

    for scheme in ("light", "dark"):
        root = tmp / ("layers-" + scheme)
        root.mkdir()
        config = root / "config"
        (config / "visideck").mkdir(parents=True)
        (config / "visideck" / "appearance.txt").write_text(scheme + "\n", encoding="utf-8")
        doc, chooser = root / "layers.vdeck", root / "choice"
        shutil.copyfile(MASTER_ART, doc)
        chooser.write_text(str(tile))
        # Dark runs with reduced motion: the cards are out at once.
        reduced = scheme == "dark"
        w = Window(binary, sock, capture, doc, save_as_file=chooser, config_home=config,
                   env={"DAGDA_REDUCED_MOTION": "1"} if reduced else None)
        agent = Agent(client, sock)

        def revision(oid):
            code, reply = agent.call("edits", str(oid))
            assert code == 0, reply
            return reply["revision"]

        def cards():
            return [el for el in agent.any("layers.card") if on_screen(el)]

        def labels():
            return [el["text"].rsplit(" · ", 1) for el in cards()]

        def card(label):
            return next(el for el in cards() if el["text"].rsplit(" · ", 1)[0] == label)

        def sheets():
            return agent.any("layers.sheet")

        def strip(label):
            """The middle of the part of label's card no card in front covers."""
            c = card(label)
            i = cards().index(c)
            sheet = sheets()[i]["bounds"]
            nxt = sheets()[i + 1]["bounds"] if i + 1 < len(sheets()) else None
            right = nxt["x"] if nxt else sheet["x"] + sheet["width"]
            return sheet, (sheet["x"] + (right - sheet["x"]) / 2)

        def at_rest():
            first = [c["bounds"] for c in cards()]
            time.sleep(0.05)
            return first if first == [c["bounds"] for c in cards()] else None

        def open_layers():
            click_command(w, agent, agent.one("view.layers"))
            if reduced:
                # No animation: the first frame has the cards in place.
                first = [c["bounds"] for c in cards()]
                assert len(first) >= 9 and first == await_state(at_rest, "the cards at rest"), first
            else:
                await_state(lambda: len(cards()) >= 9 and at_rest(), "the cards fanned out")

        try:
            slide = agent.one(SLIDE_ROLE)["id"]
            code, reply = agent.call("commit", str(slide), "set_background", str(revision(slide)), "text", "#FAECAA")
            assert code == 0 and reply["ok"], reply
            code, reply = agent.call("commit", str(slide), "set_header_footer", str(revision(slide)), "text", "footer=on:Layers check")
            assert code == 0 and reply["ok"], reply
            click_command(w, agent, agent.one("insert.rectangle"))
            w.settle()
            click_command(w, agent, agent.one("arrange.lock"))
            w.settle()
            click_command(w, agent, agent.one("insert.ellipse"))
            w.settle()
            click_command(w, agent, agent.one("insert.picture"))
            w.key("escape")
            w.settle()
            picture = agent.one("shape.picture")["id"]
            code, reply = agent.call("commit", str(picture), "set_object_hidden", str(revision(picture)), "text", "true")
            assert code == 0 and reply["ok"], reply
            w.key("escape")
            w.settle()
            assert not agent.any("layers.card"), "closed, the view draws nothing"

            open_layers()
            got = labels()
            layout = next(src for lab, src in got if lab == "Layout art")
            assert layout.startswith("Layout: "), got
            want = [["Slide background", "Slide"], ["Master art", "Master"], ["Layout art", layout], ["Footer", "Header & Footer"]]
            assert got[:4] == want, got
            placeholders = [lab for lab, src in got[4:-3]]
            assert placeholders and all(src.startswith("Placeholder") for lab, src in got[4:-3]), got
            assert got[-3:] == [["Rectangle 1", "Slide"], ["Ellipse 1", "Slide"], ["Picture 1", "Slide"]], got
            ys = [c["bounds"]["y"] for c in cards()]
            assert ys == sorted(ys) and len(set(ys)) == len(ys), "back to front, each card lower than the last"
            assert agent.any("layers.hidden") and agent.any("layers.lock"), "the hidden picture is veiled and the locked rectangle shows a padlock"
            shot = w.screenshot(f"layers-{scheme}")

            # Each card shows only its layer: the master's green band is on
            # the master art card, not on the background's or the layout's,
            # and the picture's card shows no band at all.
            for label, green in (("Slide background", False), ("Master art", True), ("Layout art", False), ("Footer", False)):
                sheet, x = strip(label)
                got_rgb = colour(shot, x, sheet["y"] + sheet["height"] * 0.97)
                assert close(got_rgb, ART_GREEN, 14) == green, (label, got_rgb, shot.path)
            sheet, x = strip("Slide background")
            assert close(colour(shot, x, sheet["y"] + sheet["height"] * 0.5), yellow, 14), colour(shot, x, sheet["y"] + sheet["height"] * 0.5)
            front = sheets()[-1]["bounds"]
            for fx, fy in ((0.03, 0.97), (0.5, 0.97), (0.95, 0.08)):
                rgb = colour(shot, front["x"] + front["width"] * fx, front["y"] + front["height"] * fy)
                assert not close(rgb, ART_GREEN, 14) and not close(rgb, ART_RED, 14) and not close(rgb, yellow, 14), (fx, fy, rgb)

            # Hovering a card outlines its object.
            w.control("hover {:.2f} {:.2f}".format(*middle(card("Ellipse 1"))))
            w.settle()
            footprint = await_state(lambda: agent.any("layers.footprint"), "the hovered card's outline")[0]
            ellipse_sheet = sheets()[cards().index(card("Ellipse 1"))]["bounds"]
            fb = footprint["bounds"]
            assert ellipse_sheet["x"] <= fb["x"] + 4 and fb["x"] + fb["width"] <= ellipse_sheet["x"] + ellipse_sheet["width"] + 4, (fb, ellipse_sheet)
            w.screenshot(f"layers-hover-{scheme}")

            # Dragging the ellipse's card onto the picture's restacks it.
            rev0, depth0 = agent.status()
            a, b = middle(card("Ellipse 1")), middle(card("Picture 1"))
            w.control(f"down {a[0]:.2f} {a[1]:.2f}")
            w.control(f"move {(a[0] + b[0]) / 2:.2f} {(a[1] + b[1]) / 2:.2f}")
            w.control(f"move {b[0]:.2f} {b[1] + 4:.2f}")
            w.settle()
            assert agent.any("layers.drop_marker"), "the drop marker shows where it goes"
            w.control(f"up {b[0]:.2f} {b[1] + 4:.2f}")
            w.settle()
            await_state(lambda: agent.status() == (rev0 + 1, depth0 + 1), "the restack is one undo step")
            await_state(lambda: [l for l, _ in labels()][-2:] == ["Picture 1", "Ellipse 1"], "the ellipse in front")
            w.key("ctrl+z")
            await_state(lambda: [l for l, _ in labels()][-2:] == ["Ellipse 1", "Picture 1"], "undone")
            assert agent.status()[1] == depth0
            w.key("ctrl+shift+z")
            await_state(lambda: [l for l, _ in labels()][-2:] == ["Picture 1", "Ellipse 1"], "redone")

            # A click on a card selects its object and returns to the slide.
            sheet, x = strip("Ellipse 1")
            w.click(x, sheet["y"] + sheet["height"] / 2)
            await_state(lambda: not agent.any("layers.card"), "back on the slide")
            ellipse = agent.one("shape.ellipse")
            await_state(lambda: agent.any("box.frame") and same_box(agent.one("box.frame")["canvas_bounds"], agent.one("shape.ellipse")["canvas_bounds"], 3), "the ellipse selected")

            # The master's card opens Slide Master view on the master, the
            # layout's on the layout.
            open_layers()
            sheet, x = strip("Master art")
            w.click(x, sheet["y"] + sheet["height"] / 2)
            await_state(lambda: agent.any("master.row"), "Slide Master view")
            assert any(a["kind"] == "rectangle" for a in agent.any("master.art")) and not agent.any("master.inherited_art"), "on the master"
            click_command(w, agent, agent.one("view.slide_master"))
            await_state(lambda: not agent.any("master.row"), "back to the slide")
            open_layers()
            sheet, x = strip("Layout art")
            w.click(x, sheet["y"] + sheet["height"] / 2)
            await_state(lambda: agent.any("master.row"), "Slide Master view")
            assert agent.any("master.inherited_art") and any(a["kind"] == "ellipse" for a in agent.any("master.art")), "on the layout"
            click_command(w, agent, agent.one("view.slide_master"))
            await_state(lambda: not agent.any("master.row"), "back to the slide")

            # The keyboard: F4 opens, arrows move, Escape closes.
            w.key("f4")
            await_state(lambda: len(cards()) >= 9, "F4 opens the cards")
            w.key("escape")
            await_state(lambda: not agent.any("layers.card"), "Escape closes them")
        finally:
            w.close()


def check_agent_plan_review(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """An agent proposes a plan through propose_plan: the title's text, a
    move of a picture, the slide's background and a new slide. Nothing in
    the deck changes; chips name each change beside its object (the
    background and the new slide in the review bar above the stage).
    Hovering a chip previews the change on the stage and leaves the deck
    alone. The driver, an agent, cannot accept. By keyboard alone the person
    reaches the chips with F6, accepts two and rejects the rest: one undo
    step, which restores the saved bytes exactly. A plan whose object the
    person edits after it arrives is marked stale. In light and dark."""
    tile = Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"
    navy = (0x0B, 0x1E, 0x3A)

    def colour_at(shot, x, y):
        i = shot.bpp * int(x)
        return tuple(shot.rows[int(y)][i:i + 3])

    for scheme in ("light", "dark"):
        root = tmp / ("plan-" + scheme)
        root.mkdir()
        config = root / "config"
        (config / "visideck").mkdir(parents=True)
        (config / "visideck" / "appearance.txt").write_text(scheme + "\n", encoding="utf-8")
        doc, chooser = root / "plan.vdeck", root / "choice"
        chooser.write_text(str(tile))
        write_document(doc, [(1, 2, "Quarterly plan"), (3, 4, "Backup")])
        w = Window(binary, sock, capture, doc, save_as_file=chooser, config_home=config)
        agent = Agent(client, sock)

        def revision(oid):
            code, reply = agent.call("edits", str(oid))
            assert code == 0, reply
            return reply["revision"]

        def chips():
            return {el["text"]: el for el in agent.any("review.chip")}

        try:
            click_command(w, agent, agent.one("insert.picture"))
            w.key("escape")
            w.settle()
            picture = agent.one("shape.picture")
            w.key("ctrl+s")
            w.settle()
            await_state(lambda: agent.one(SAVE_STATUS_ROLE)["text"] == "Saved", "saved before the plan")
            original = doc.read_bytes()
            rect = next(r for tag, kind, _f, r in _v10_first_slide_objects(original) if tag == 1 and kind == 3)
            x, y, width, height = rect
            slide = agent.one(SLIDE_ROLE)["id"]
            title = 2
            moved_x = x - 1_000_000 if x >= 1_000_000 else x + 1_000_000
            way = "left" if moved_x < x else "right"
            plan = json.dumps({"agent": "Layout helper", "summary": "Tidy the opening slide", "edits": [
                {"object": str(title), "revision": str(revision(title)), "edit": "replace_text", "text": "Plan for the quarter"},
                {"object": str(picture["id"]), "revision": str(revision(picture["id"])), "edit": "set_rect",
                 "rect": {"x": moved_x, "y": y, "width": width, "height": height}},
                {"object": str(slide), "revision": str(revision(slide)), "edit": "set_background", "text": "#0B1E3A"},
                {"object": str(slide), "revision": str(revision(slide)), "edit": "add_slide", "text": "Next steps"},
            ]}, ensure_ascii=False)
            before = agent.status()
            code, reply = agent.call("commit", str(slide), "propose_plan", str(revision(slide)), "text", plan)
            assert code == 0 and reply["ok"], reply
            w.settle()
            assert agent.status() == before, "a pending plan changes nothing"
            header = agent.one("review.header")["text"]
            assert header.startswith("Layout helper proposes 4 changes"), header
            shown = await_state(lambda: chips() if len(chips()) == 4 else None, "four chips")
            want = ["Title → “Plan for the quarter”", f"Move picture {way}", "Background → #0B1E3A", "New slide after 1"]
            assert sorted(shown) == sorted(want), list(shown)
            # Each chip is beside its object; the slide-wide ones are in the bar.
            headline, pic, bar = agent.one(HEADLINE_ROLE)["bounds"], agent.one("shape.picture")["bounds"], agent.one("review.bar")["bounds"]
            def near(chip, box):
                b = chip["bounds"]
                return abs((b["y"] + b["height"]) - box["y"]) <= 8 or abs(b["y"] - (box["y"] + box["height"])) <= 8 or box["y"] <= b["y"] <= box["y"] + box["height"]
            assert near(shown[want[0]], headline), (shown[want[0]], headline)
            assert near(shown[want[1]], pic) and abs(shown[want[1]]["bounds"]["x"] - pic["x"]) <= 8, (shown[want[1]], pic)
            for label in want[2:]:
                b = shown[label]["bounds"]
                assert bar["y"] <= b["y"] and b["y"] + b["height"] <= bar["y"] + bar["height"], (label, b, bar)
            assert agent.one(SLIDE_ROLE)["bounds"]["y"] >= bar["y"] + bar["height"], "the bar covers no part of the slide"
            w.screenshot(f"plan-chips-{scheme}")

            # Hovering the background's chip shows it on the stage; the deck stays.
            sb = agent.one(SLIDE_ROLE)["bounds"]
            corner = (sb["x"] + 6, sb["y"] + sb["height"] - 6)
            assert not close(colour_at(w.screenshot(f"plan-no-preview-{scheme}"), *corner), navy)
            w.control("hover {:.2f} {:.2f}".format(*middle(shown[want[2]])))
            w.settle()
            shot = w.screenshot(f"plan-preview-background-{scheme}")
            assert close(colour_at(shot, *corner), navy), colour_at(shot, *corner)
            w.control("hover {:.2f} {:.2f}".format(*middle(shown[want[0]])))
            w.settle()
            await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Plan for the quarter", "title preview")
            w.screenshot(f"plan-preview-title-{scheme}")
            assert agent.status() == before, "previewing changes nothing"
            w.control("hover 4.00 4.00")
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly plan"
            if scheme == "dark":
                continue

            # Zoomed in, the picture's chip still sits on the picture as drawn.
            click_command(w, agent, agent.one("view.zoom_in"))
            click_command(w, agent, agent.one("view.zoom_in"))
            def drawn(oid):
                code, tree = agent.call("tree")
                assert code == 0, tree
                return next(e for e in tree["elements"] if e["id"] == oid)["drawn"]
            zoomed = drawn(picture["id"])
            chip = chips()[want[1]]["bounds"]
            assert zoomed["width"] > pic["width"] * 1.1, (zoomed, pic)
            assert abs(chip["y"] + chip["height"] + 4 - zoomed["y"]) <= 3 or abs(chip["y"] - zoomed["y"] - zoomed["height"] - 4) <= 3 or zoomed["y"] <= chip["y"], (chip, zoomed)
            assert abs(chip["x"] - zoomed["x"]) <= 6 or chip["x"] > zoomed["x"], (chip, zoomed)
            w.screenshot("plan-chips-zoomed")
            click_command(w, agent, agent.one("view.zoom_fit"))

            # An agent cannot accept its own plan.
            accept = next(el for el in agent.elements("review.accept"))
            agent.call("invoke", str(accept["id"]), "activate")
            w.settle()
            assert agent.status() == before and len(chips()) == 4, "the driver's accept is refused"
            assert "Only a person" in agent.one("review.header")["text"], agent.one("review.header")

            # Keyboard alone: F6 to the chips, accept the title and the
            # picture's move, then Reject All.
            w.key("f6")
            w.key("tab")
            w.key("return")
            w.settle()
            await_state(lambda: len(chips()) == 3, "title accepted")
            w.key("return")
            w.settle()
            await_state(lambda: len(chips()) == 2, "picture accepted")
            assert sorted(chips()) == sorted(want[2:]), list(chips())
            w.key("tab", 6)
            w.key("return")
            w.settle()
            await_state(lambda: not agent.any("review.chip"), "the rest rejected")
            revision_after, depth = agent.status()
            assert depth == before[1] + 1, ("two accepted changes are one undo step", before, depth)
            assert agent.one(HEADLINE_ROLE)["text"] == "Plan for the quarter"
            assert len(agent.elements(TITLE_ROLE)) == 2, "the new slide was rejected"
            moved = agent.one("shape.picture")["bounds"]
            assert (moved["x"] < pic["x"]) == (way == "left"), (moved, pic)
            w.screenshot("plan-accepted")
            w.key("ctrl+z")
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly plan"
            w.key("ctrl+s")
            w.settle()
            await_state(lambda: doc.read_bytes() == original, "one undo restores the saved bytes")

            # A plan made before the person edits the title goes stale.
            stale_plan = json.dumps({"edits": [{"object": str(title), "revision": str(revision(title)), "edit": "replace_text", "text": "Later"}]})
            code, reply = agent.call("commit", str(slide), "propose_plan", str(revision(slide)), "text", stale_plan)
            assert code == 0 and reply["ok"], reply
            w.click(*middle(agent.one(HEADLINE_ROLE)))
            w.key("ctrl+a")
            w.text("Edited by the person")
            w.key("escape")
            w.settle()
            label = await_state(lambda: next((t for t in chips() if t.startswith("Stale · ")), None), "stale chip")
            assert label == "Stale · Title → “Later”", label
            assert next(el for el in agent.elements("review.accept"))["disabled"] is True
            w.screenshot("plan-stale")
            w.click(*middle(next(el for el in agent.elements("review.reject"))))
            w.settle()
            assert not agent.any("review.chip")
        finally:
            w.close()
    print("[plan review] an agent's plan showed as chips on the title and picture and in the review bar, previewed on hover without changing the deck in light and dark; the driver could not accept; F6, Tab and Return accepted two and rejected the rest in one undo step that restored the saved bytes; editing the title made a later plan stale")


def check_export_png(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """File > Export > Current Slide as PNG…: size dialog (1920x1080 default,
    1280x720 and 3840x2160 offered), command palette entry, disabled in Present,
    atomic error handling, empty placeholders drawing nothing, and pixel-level
    agreement with Present for theme, title, bullets, shape, and picture."""
    doc = tmp / "export-png.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "export-png-choice"
    fixture_png = Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"
    out_1080 = tmp / "slide-1080.png"
    out_720 = tmp / "slide-720.png"
    out_2160 = tmp / "slide-2160.png"
    out_empty = tmp / "slide-empty.png"
    w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def rgb_at(img: Image, x: int, y: int) -> tuple[int, int, int]:
        row = img.rows[y]
        i = x * img.bpp
        return (row[i], row[i + 1], row[i + 2])

    def has_non_bg(img: Image, x0: int, y0: int, x1: int, y1: int, bg: tuple[int, int, int], tol: int = 12) -> int:
        count = 0
        for y in range(max(0, y0), min(img.height, y1)):
            row = img.rows[y]
            for x in range(max(0, x0), min(img.width, x1)):
                i = x * img.bpp
                if not close((row[i], row[i + 1], row[i + 2]), bg, tol):
                    count += 1
        return count

    def edit_shape(shape: dict, name: str, *arg: str) -> None:
        id_str = str(shape["id"])
        code, info = agent.call("edits", id_str)
        assert code == 0 and any(e["name"] == name for e in info["edits"]), info
        code, reply = agent.call("commit", id_str, name, str(info["revision"]), *arg)
        assert code == 0, reply
        w.settle()

    try:
        # Build a rich slide: Ocean theme, title, bulleted body, rectangle, and picture.
        click_command(w, agent, agent.one("design.ocean"))
        headline = agent.one(HEADLINE_ROLE)
        w.click(*middle(headline))
        w.key("ctrl+a")
        w.text("Launch Review")
        w.settle()
        body = agent.one(BODY_ROLE)
        add_last_bullet(w, agent, body, "- Revenue up 24%\n  - Cloud leads")
        # Insert a rectangle and an embedded picture, then leave the picture selected
        # in the editor so selection frames/handles are visible on canvas during export.
        click_command(w, agent, agent.one("insert.rectangle"))
        rect_el = agent.one("shape.rectangle")
        edit_shape(rect_el, "set_rect", "rect", "6400000", "2200000", "2800000", "1800000")
        edit_shape(rect_el, "set_fill", "text", "#D4303CFF")
        choice.write_text(str(fixture_png), encoding="utf-8")
        click_command(w, agent, agent.one("insert.picture"))
        pic_el = agent.one("shape.picture")
        edit_shape(pic_el, "set_rect", "rect", "9600000", "4400000", "1800000", "1800000")
        # Confirm editor selection chrome is live while exporting.
        assert agent.any("box.frame"), "expected editor selection frame on selected picture"
        revision = agent.revision(body["id"])

        exp = agent.one("deck.export_png")
        assert (exp["kind"], exp["text"], exp["actions"]) == ("button", "Current Slide as PNG…", ["activate"]), exp

        # Enter Present: Export PNG is disabled; capture Present pixels for comparison.
        click_command(w, agent, agent.one(PRESENT_ROLE))
        exp_present = agent.one("deck.export_png")
        assert exp_present["kind"] == "label" and exp_present["actions"] == [], exp_present
        present_slide = agent.one("present.slide")["bounds"]
        present_pic = agent.one("shape.picture")["bounds"]
        present_img = w.screenshot("export-png-present")
        w.key("escape")
        w.settle()
        exp_after = agent.one("deck.export_png")
        assert (exp_after["kind"], exp_after["actions"]) == ("button", ["activate"]), exp_after

        # Open File > Export > Current Slide as PNG…: size dialog opens at 1920x1080 default.
        click_command(w, agent, agent.one("deck.export_png"))
        assert agent.any("export_png.panel")
        assert agent.one("export_png.size_1080")["toggle"] == "on"
        assert agent.one("export_png.size_720")["toggle"] == "off"
        assert agent.one("export_png.size_2160")["toggle"] == "off"
        # Escape closes the size dialog cleanly.
        w.key("escape")
        w.settle()
        assert not agent.any("export_png.panel")

        # Open via command palette and export at default 1920x1080.
        choice.write_text(str(out_1080), encoding="utf-8")
        w.key("ctrl+shift+p")
        w.settle()
        w.text("Current Slide as PNG")
        w.settle()
        w.key("enter")
        w.settle()
        assert agent.any("export_png.panel"), "command palette did not open PNG export dialog"
        assert agent.one("export_png.size_1080")["toggle"] == "on"
        w.click(*middle(agent.one("export_png.confirm")))
        w.settle()
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Exported PNG":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        assert out_1080.exists() and agent.revision(body["id"]) == revision

        img_1080 = Image(out_1080)
        assert (img_1080.width, img_1080.height) == (1920, 1080), (img_1080.width, img_1080.height)

        # Sample known points in both Present capture and 1920x1080 PNG.
        def sample_present(fx: float, fy: float) -> tuple[int, int, int]:
            px = int(present_slide["x"] + present_slide["width"] * fx)
            py = int(present_slide["y"] + present_slide["height"] * fy)
            return rgb_at(present_img, px, py)

        def sample_export(img: Image, fx: float, fy: float) -> tuple[int, int, int]:
            return rgb_at(img, int(img.width * fx), int(img.height * fy))

        # Theme background corner, rectangle interior, and picture interior match Present.
        bg_present = sample_present(0.015, 0.015)
        bg_export = sample_export(img_1080, 0.015, 0.015)
        assert close(bg_export, bg_present, 3), (bg_export, bg_present)

        rect_fx = (6_400_000 + 1_400_000) / 12_192_000
        rect_fy = (2_200_000 + 900_000) / 6_858_000
        rect_present = sample_present(rect_fx, rect_fy)
        rect_export = sample_export(img_1080, rect_fx, rect_fy)
        assert close(rect_export, (212, 48, 60), 3) and close(rect_export, rect_present, 3), (rect_export, rect_present)

        pic_fx = (present_pic["x"] + present_pic["width"] * 0.25 - present_slide["x"]) / present_slide["width"]
        pic_fy = (present_pic["y"] + present_pic["height"] * 0.25 - present_slide["y"]) / present_slide["height"]
        pic_present = sample_present(pic_fx, pic_fy)
        pic_export = sample_export(img_1080, pic_fx, pic_fy)
        assert not close(pic_export, bg_export, 12) and close(pic_export, pic_present, 6), (pic_export, pic_present, bg_export)

        # Title and bulleted body regions rendered text glyphs matching Present.
        assert has_non_bg(img_1080, 90, 70, 860, 260, bg_export) > 200, "title glyphs missing in PNG"
        assert has_non_bg(img_1080, 90, 300, 860, 620, bg_export) > 200, "body bullet glyphs missing in PNG"

        # No editor chrome (selection handles outside the picture's top-left corner)
        # and no Present corner control bar in the bottom-right margin.
        pic_edge_x = int(img_1080.width * ((present_pic["x"] - present_slide["x"]) / present_slide["width"])) - 6
        pic_edge_y = int(img_1080.height * ((present_pic["y"] - present_slide["y"]) / present_slide["height"])) - 6
        assert close(rgb_at(img_1080, pic_edge_x, pic_edge_y), bg_export, 3), "editor chrome leaked into PNG"
        assert has_non_bg(
            img_1080,
            int(img_1080.width * 0.58),
            int(img_1080.height * 0.93),
            int(img_1080.width * 0.98),
            int(img_1080.height * 0.985),
            bg_export,
            tol=3,
        ) == 0, "Present corner controls leaked into PNG"

        # Export at 1280x720 and 3840x2160.
        for role, path, want_dim in (
            ("export_png.size_720", out_720, (1280, 720)),
            ("export_png.size_2160", out_2160, (3840, 2160)),
        ):
            choice.write_text(str(path), encoding="utf-8")
            click_command(w, agent, agent.one("deck.export_png"))
            w.click(*middle(agent.one(role)))
            w.settle()
            assert agent.one(role)["toggle"] == "on"
            w.click(*middle(agent.one("export_png.confirm")))
            w.settle()
            deadline = time.monotonic() + 10
            while not path.exists() or agent.one("deck.save_status")["text"] != "Exported PNG":
                assert time.monotonic() < deadline, agent.one("deck.save_status")
                time.sleep(0.01)
            exported = Image(path)
            assert (exported.width, exported.height) == want_dim, (exported.width, exported.height, want_dim)
            assert close(sample_export(exported, rect_fx, rect_fy), (212, 48, 60), 3)

        # Editor keeps its text focus, caret, and selection across a cancelled
        # dialog, a successful PNG export, and a failed PNG export.
        def raw_query(op: str) -> dict:
            code, reply = agent.call("raw", json.dumps({"op": op}))
            assert code == 0 and isinstance(reply, dict) and reply.get("ok"), (op, code, reply)
            return reply

        hl_el = agent.one(HEADLINE_ROLE)
        w.click(*middle(hl_el))
        w.key("home")
        for _ in range(6):
            w.key("shift+right")
        w.settle()
        sel_before = raw_query("text-selection")
        assert sel_before["active"] and sel_before["id"] == hl_el["id"], sel_before
        assert (sel_before["anchor"], sel_before["caret"]) == (0, 6), sel_before

        # Escape from the size dialog keeps focus, caret, and selection.
        click_command(w, agent, agent.one("deck.export_png"))
        assert agent.any("export_png.panel")
        w.key("escape")
        w.settle()
        assert not agent.any("export_png.panel")
        sel_esc = raw_query("text-selection")
        assert (sel_esc["active"], sel_esc["id"], sel_esc["anchor"], sel_esc["caret"]) == (True, hl_el["id"], 0, 6), sel_esc

        # Successful export via File > Export > Current Slide as PNG… keeps focus, caret, and selection.
        out_focus_ok = tmp / "slide-focus-ok.png"
        choice.write_text(str(out_focus_ok), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_png"))
        w.click(*middle(agent.one("export_png.size_720")))
        w.settle()
        w.click(*middle(agent.one("export_png.confirm")))
        w.settle()
        deadline = time.monotonic() + 10
        while not out_focus_ok.exists() or agent.one("deck.save_status")["text"] != "Exported PNG":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        sel_ok = raw_query("text-selection")
        assert (sel_ok["active"], sel_ok["id"], sel_ok["anchor"], sel_ok["caret"]) == (True, hl_el["id"], 0, 6), sel_ok
        focus_ok = raw_query("focus").get("path") or []
        assert focus_ok and focus_ok[0]["role"] == HEADLINE_ROLE, focus_ok

        # Cancelled chooser keeps focus, caret, and selection.
        choice.unlink(missing_ok=True)
        click_command(w, agent, agent.one("deck.export_png"))
        w.click(*middle(agent.one("export_png.confirm")))
        w.settle()
        assert agent.one("deck.save_status")["text"] == "Exported PNG"
        sel_cancel = raw_query("text-selection")
        assert (sel_cancel["active"], sel_cancel["id"], sel_cancel["anchor"], sel_cancel["caret"]) == (True, hl_el["id"], 0, 6), sel_cancel

        # Failed destination (directory) reports like PDF/PPTX and still keeps focus, caret, and selection.
        choice.write_text(str(tmp), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_png"))
        w.click(*middle(agent.one("export_png.confirm")))
        w.settle()
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != "Not exported: could not write the PNG file.":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        sel_fail = raw_query("text-selection")
        assert (sel_fail["active"], sel_fail["id"], sel_fail["anchor"], sel_fail["caret"]) == (True, hl_el["id"], 0, 6), sel_fail
        focus_fail = raw_query("focus").get("path") or []
        assert focus_fail and focus_fail[0]["role"] == HEADLINE_ROLE, focus_fail
        # Typing immediately replaces the preserved "Launch" selection.
        w.text("Q4")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Q4 Review", agent.one(HEADLINE_ROLE)
        sel_typed = raw_query("text-selection")
        assert (sel_typed["active"], sel_typed["id"], sel_typed["anchor"], sel_typed["caret"]) == (True, hl_el["id"], 2, 2), sel_typed
        w.key("ctrl+z")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Launch Review", agent.one(HEADLINE_ROLE)

        # Empty slide: empty placeholders draw nothing (pure theme background).
        click_command(w, agent, agent.one(ADD_ROLE))
        hl2 = agent.one(HEADLINE_ROLE)
        w.click(*middle(hl2))
        w.key("ctrl+a")
        w.key("backspace")
        w.settle()
        choice.write_text(str(out_empty), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_png"))
        w.click(*middle(agent.one("export_png.size_720")))
        w.settle()
        w.click(*middle(agent.one("export_png.confirm")))
        w.settle()
        deadline = time.monotonic() + 5
        while not out_empty.exists() or agent.one("deck.save_status")["text"] != "Exported PNG":
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        empty_img = Image(out_empty)
        assert (empty_img.width, empty_img.height) == (1280, 720)
        assert has_non_bg(empty_img, 0, 0, empty_img.width, empty_img.height, bg_export, tol=2) == 0, "empty placeholders drew pixels"

        assert w.quit() == 0
    finally:
        w.close()
    print("[export png] File > Export > Current Slide as PNG, size dialog (720p/1080p/4K), command palette, Present pixel match, empty placeholders, and error handling passed")


STANDARD_PPTX = Path(__file__).resolve().parent.parent / "fixtures" / "standard.pptx"
MIDNIGHT_PPTX = Path(__file__).resolve().parent.parent / "fixtures" / "templates" / "midnight.pptx"

# Title and body inks for the placement check: green and purple, told apart
# from each other, from the spelling underline's red and from the
# selection frame's blue.
PLACEMENT_TITLE_INK = "#127A2E"
PLACEMENT_BODY_INK = "#9A1A9A"


def placement_ink(rgb: tuple[int, int, int], ink: str) -> bool:
    r, g, b = rgb
    if ink == PLACEMENT_TITLE_INK:
        return g - r > 40 and g - b > 30
    return r - g > 50 and b - g > 50


def ink_extent(image: "Image", sheet: dict, ink: str) -> tuple[float, float, float]:
    """The top, left and bottom edges of the text in ink inside sheet, as
    shares of the sheet's height and width. The top and left are found to a
    fraction of a pixel from how much ink their antialiased pixels hold."""
    x0, y0 = math.ceil(sheet["x"]), math.ceil(sheet["y"])
    x1 = math.floor(sheet["x"] + sheet["width"])
    y1 = math.floor(sheet["y"] + sheet["height"])
    top = left = bottom = None
    for y in range(y0, y1):
        row = image.rows[y]
        for x in range(x0, x1):
            i = x * image.bpp
            if placement_ink((row[i], row[i + 1], row[i + 2]), ink):
                if top is None:
                    top = y
                bottom = y + 1
                if left is None or x < left:
                    left = x
                break
    assert top is not None, f"no {ink} text on the slide ({image.path})"
    # How much ink a pixel holds: its place between the paper, sampled at
    # the sheet's corner, and the ink, or none when it is another colour.
    bg = image.rows[y0 + 2][(x0 + 2) * image.bpp:(x0 + 2) * image.bpp + 3]
    want = tuple(int(ink[k:k + 2], 16) for k in (1, 3, 5))
    span = [want[c] - bg[c] for c in range(3)]
    norm = sum(v * v for v in span)

    def cover(x: int, y: int) -> float:
        i = x * image.bpp
        d = [image.rows[y][i + c] - bg[c] for c in range(3)]
        t = sum(d[c] * span[c] for c in range(3)) / norm
        off = sum((d[c] - t * span[c]) ** 2 for c in range(3)) ** 0.5
        return min(max(t, 0.0), 1.0) if off < 40 else 0.0

    # An edge partly across a pixel leaves that pixel partly inked.
    near_x = range(max(x0, left - 1), min(x1, left + int(sheet["width"] * 0.6)))
    row_cover = lambda y: max(cover(x, y) for x in near_x) if y0 <= y < y1 else 0.0
    top_edge = top + 1 - row_cover(top) - row_cover(top - 1)
    near_y = range(top, bottom)
    col_cover = lambda x: max(cover(x, y) for y in near_y) if x0 <= x < x1 else 0.0
    left_edge = left + 1 - col_cover(left) - col_cover(left - 1)
    return ((top_edge - sheet["y"]) / sheet["height"], (left_edge - sheet["x"]) / sheet["width"],
            (bottom - sheet["y"]) / sheet["height"])


def check_text_placement(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """The PNG export, the PDF export and Present put title and body text
    where the editor draws it (#107): at the box stored in the deck, in from
    its top left by the editor's text insets, for a 16:9 deck, a 4:3 deck
    and an imported .pptx. The title and body get a 28-point size and their
    own colour, so every view draws them alike and each can be found.
    Edges must agree within a little over one of the editor's own pixels:
    3 pixels of a 1920-pixel-wide image on a 16:9 deck, where the editor's
    sheet is 825 pixels wide, and 4 on a 4:3 deck, where it is 619 (#118).
    The edges are those of the glyphs, and a font's hinting snaps the tops
    of ascenders and i dots to its cap height at the editor's small size but
    not at Present's or an export's: on a 4:3 deck Present's "k" stands a
    pixel above its "S" where the editor's do not, though their baselines
    agree to a fifth of a pixel. Nothing finer than the editor's pixel can be
    told from its glyphs.
    A title its layout anchors at the bottom ends at the bottom of its box,
    less the same inset, in every export."""
    WIDE = 1920
    TOLERANCE = 3.0
    EDITOR_SHEET_WIDTH = 825

    def commit(agent: "Agent", target: int, edit: str, argument: str) -> None:
        code, edits = agent.call("edits", str(target))
        assert code == 0, edits
        code, reply = agent.call("commit", str(target), edit, str(edits["revision"]), "text", argument)
        assert code == 0, (edit, argument, reply)

    def export(w: "Window", agent: "Agent", choice: Path, out: Path, kind: str) -> None:
        choice.write_text(str(out), encoding="utf-8")
        click_command(w, agent, agent.one("deck.export_" + kind))
        if kind == "png":
            assert agent.one("export_png.size_1080")["toggle"] == "on"
            w.click(*middle(agent.one("export_png.confirm")))
        want = "Exported PNG" if kind == "png" else "Exported PDF"
        await_state(lambda: out.exists() and agent.one("deck.save_status")["text"] == want, f"exported {out.name}")

    def views(w: "Window", agent: "Agent", name: str, choice: Path) -> dict:
        """Each view's image and the slide's rectangle in it."""
        shots = {}
        shots["editor"] = (w.screenshot(f"placement-{name}-editor"), agent.one(SLIDE_ROLE)["bounds"])
        png = tmp / f"placement-{name}.png"
        export(w, agent, choice, png, "png")
        image = Image(png)
        assert image.width == WIDE, image.width
        shots["png"] = (image, {"x": 0, "y": 0, "width": image.width, "height": image.height})
        pdf = tmp / f"placement-{name}.pdf"
        export(w, agent, choice, pdf, "pdf")
        page = tmp / f"placement-{name}-pdf"
        subprocess.run(["pdftoppm", "-f", "1", "-l", "1", "-scale-to-x", str(WIDE), "-scale-to-y", "-1",
                        "-png", "-singlefile", str(pdf), str(page)], check=True)
        image = Image(page.with_suffix(".png"))
        shots["pdf"] = (image, {"x": 0, "y": 0, "width": image.width, "height": image.height})
        click_command(w, agent, agent.one(PRESENT_ROLE))
        shots["present"] = (w.screenshot(f"placement-{name}-present"), agent.one("present.slide")["bounds"])
        w.key("escape")
        w.settle()
        return shots

    cases = (("16x9", SIX_SLIDES, "16:9"), ("4x3", SIX_SLIDES, "4:3"), ("imported", STANDARD_PPTX, None))
    for name, source, size in cases:
        doc = tmp / f"placement-{name}{source.suffix}"
        shutil.copyfile(source, doc)
        choice = tmp / f"placement-{name}-choice"
        w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
        agent = Agent(client, sock)
        try:
            if size is not None:
                commit(agent, agent.one(SLIDE_ROLE)["id"], "set_slide_size", size)
                w.settle()
            title = agent.elements(TITLE_ROLE)[0]
            body = agent.one(BODY_ROLE)
            for target, ink in ((title, PLACEMENT_TITLE_INK), (body, PLACEMENT_BODY_INK)):
                n = len(target["text"].encode("utf-8"))
                assert n > 0, target
                commit(agent, target["id"], "set_character_size", f"0,{n},28")
                commit(agent, target["id"], "set_text_color", f"0,{n},{ink}")
            w.settle()
            shots = views(w, agent, name, choice)
            aspect = shots["png"][1]["height"] / shots["png"][1]["width"]
            # A little over one of the editor's pixels, which grow as its
            # sheet narrows.
            tolerance = TOLERANCE * EDITOR_SHEET_WIDTH / shots["editor"][1]["width"]
            for ink in (PLACEMENT_TITLE_INK, PLACEMENT_BODY_INK):
                image, sheet = shots["editor"]
                want_top, want_left, _ = ink_extent(image, sheet, ink)
                for view in ("png", "pdf", "present"):
                    image, sheet = shots[view]
                    top, left, _ = ink_extent(image, sheet, ink)
                    dy, dx = (top - want_top) * WIDE * aspect, (left - want_left) * WIDE
                    assert abs(dy) <= tolerance and abs(dx) <= tolerance, (
                        f"{name}: {view} draws the {'title' if ink == PLACEMENT_TITLE_INK else 'body'} "
                        f"{dx:+.1f}, {dy:+.1f} px from the editor at {WIDE} px wide ({image.path})")
            assert w.quit() == 0
        finally:
            w.close()

    # Midnight's Title Slide layout anchors the title at the bottom.
    doc = tmp / "placement-bottom.pptx"
    shutil.copyfile(MIDNIGHT_PPTX, doc)
    choice = tmp / "placement-bottom-choice"
    w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
    agent = Agent(client, sock)
    try:
        title = agent.elements(TITLE_ROLE)[0]
        n = len(title["text"].encode("utf-8"))
        commit(agent, title["id"], "set_character_size", f"0,{n},28")
        commit(agent, title["id"], "set_text_color", f"0,{n},{PLACEMENT_TITLE_INK}")
        w.settle()
        sheet, box = agent.one(SLIDE_ROLE)["bounds"], agent.one(HEADLINE_ROLE)["bounds"]
        # The text's foot (its last line's top plus its size) sits 12 of the
        # editor's 464 pixels above the box's bottom.
        want_foot = (box["y"] + box["height"] - sheet["y"]) / sheet["height"] - 12 / 464
        shots = views(w, agent, "bottom", choice)
        feet = {}
        for view in ("png", "pdf", "present"):
            image, sheet = shots[view]
            _, _, foot = ink_extent(image, sheet, PLACEMENT_TITLE_INK)
            feet[view] = foot
            # "Quarterly Review" reaches below its foot only with Q's tail and
            # y's descender: at most a fifth of its 28 points.
            px = 28 / 960 * WIDE
            got = (foot - want_foot) * WIDE * 9 / 16
            assert -TOLERANCE <= got <= px / 5 + TOLERANCE, f"bottom-anchored title in {view} ends {got:+.1f} px from its box's foot ({image.path})"
        spread = (max(feet.values()) - min(feet.values())) * WIDE * 9 / 16
        assert spread <= TOLERANCE, (feet, spread)
        assert w.quit() == 0
    finally:
        w.close()
    print("[text placement] PNG, PDF and Present put title and body text where the editor draws it on 16:9, 4:3 and imported decks, and a bottom-anchored title at its box's foot")


def check_file_lifecycle(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Redo, Ctrl+S, the close guard, New/Open and the positional argument.

    The window is started as `visideck <file>` on a copy of the
    four-slide fixture. Every result is read back through the driver.
    """
    document = tmp / "lifecycle.visideck"  # Keep the legacy path through Ctrl+S.
    shutil.copyfile(FOUR_SLIDES, document)
    answer = tmp / "open-answer"
    window = Window(binary, sock, capture_dir, document, save_as_file=answer, positional=True)
    agent = Agent(client, sock)
    try:
        for role in ("file.new", "file.open", "deck.redo"):
            assert len(agent.any(role)) == 1, (role, agent.any(role))
        titles = agent.elements(TITLE_ROLE)
        title_id = titles[0]["id"]
        revision = agent.revision(title_id)
        code, reply = agent.rename("commit", title_id, revision, "Lifecycle draft")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        # Undo by driver, redo by the Edit menu's Redo command.
        undo = agent.one(UNDO_ROLE)
        code, reply = agent.call("invoke", str(undo["id"]), "activate")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        assert agent.title(title_id)["text"] != "Lifecycle draft"
        redo = agent.one("deck.redo")
        assert redo["kind"] == "button", redo
        code, reply = agent.call("invoke", str(redo["id"]), "activate")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        assert agent.title(title_id)["text"] == "Lifecycle draft"
        # Ctrl+S saves through App.menu_shortcuts.
        window.key("ctrl+s")
        window.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved", agent.one(SAVE_STATUS_ROLE)
        assert read_document_fields(document)[1][0][2] == "Lifecycle draft"
        assert not document.with_suffix(".vdeck").exists()
        # The same scripted chooser supplies cancel and selection to File > Open.
        def invoke(item):
            code, reply = agent.call("invoke", str(item["id"]), "activate")
            assert (code, reply["ok"]) == (0, True), (code, reply)
            window.settle()

        invoke(agent.one("file.open"))
        assert agent.title(title_id)["text"] == "Lifecycle draft"
        answer.write_text(str(SIX_SLIDES))
        invoke(agent.one("file.open"))
        assert len(agent.elements(TITLE_ROLE)) == 6
        recents = agent.any("file.recent")
        assert [item["text"] for item in recents] == [str(SIX_SLIDES), str(document)], recents
        invoke(recents[1])
        assert len(agent.elements(TITLE_ROLE)) == 4
        assert agent.title(title_id)["text"] == "Lifecycle draft"
        # New (clean deck) replaces it with the built-in two slides.
        new = agent.one("file.new")
        code, reply = agent.call("invoke", str(new["id"]), "activate")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        texts = [el["text"] for el in agent.elements(TITLE_ROLE)]
        assert texts == [SLIDE_A, SLIDE_B], texts
        # A dirty deck's close asks; Discard releases the close.
        first = agent.elements(TITLE_ROLE)[0]
        code, reply = agent.rename("commit", first["id"], agent.revision(first["id"]), "Unsaved work")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        window.control("close")
        window.settle()
        assert window.proc.poll() is None, "the close guard kept the window open"
        # Canceling the picker or failing to write keeps the guard and the draft.
        answer.unlink()
        invoke(agent.one("file.prompt_save"))
        assert agent.one("file.prompt") and not agent.any("file.path")
        assert agent.title(first["id"])["text"] == "Unsaved work"
        answer.write_text(str(tmp / "missing-dir" / "deck.vdeck"))
        invoke(agent.one("file.prompt_save"))
        assert agent.one("file.message")["text"] == agent.one(SAVE_STATUS_ROLE)["text"]
        assert "could not create" in agent.one("file.message")["text"]

        # Retry through the New guard. Opening the saved file verifies both the
        # pending action and the bytes written before it ran.
        invoke(agent.one("file.prompt_cancel"))
        assert not agent.any("file.message")
        invoke(agent.one("file.new"))
        saved = tmp / "guarded save.vdeck"
        answer.write_text(str(saved.with_suffix("")))
        invoke(agent.one("file.prompt_save"))
        assert agent.title(2)["text"] == SLIDE_A and saved.is_file()
        answer.write_text(str(saved))
        invoke(agent.one("file.open"))
        assert agent.title(2)["text"] == "Unsaved work"
        code, reply = agent.rename("commit", 2, agent.revision(2), "Discard this edit")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        window.control("close")
        window.settle()
        discard = agent.one("file.prompt_discard")
        code, reply = agent.call("invoke", str(discard["id"]), "activate")
        assert (code, reply["ok"]) == (0, True), (code, reply)
        assert window.proc.wait(timeout=5) == 0
        print("[file lifecycle] positional <file> opened it; Redo reapplied an undo; Ctrl+S saved; Open used the chooser and a recent file reopened; New replaced the deck; a dirty close asked and Discard closed it")
    finally:
        window.close()


def check_crash_recovery(binary: Path, normal: Path, client: Path, capture: Path, tmp: Path) -> None:
    state = tmp / "crash-state"
    recovery = state / "visideck" / "recovery"
    sockets = tmp / "sock"
    first = tmp / "crash-a.vdeck"
    second = tmp / "crash-b.vdeck"
    for document in (first, second):
        shutil.copyfile(SIX_SLIDES, document)
    choice = tmp / "crash-save-choice"
    windows = []

    def launch(name, document=None, chooser=False):
        sock = sockets / f"{name}.sock"
        w = Window(binary if chooser else normal, sock, capture, document,
                   save_as_file=choice if chooser else None, state_home=state)
        windows.append(w)
        return w, Agent(client, sock)

    def type_body(w, agent, value):
        bounds = agent.one(BODY_ROLE)["bounds"]
        w.click(bounds["x"] + 8, bounds["y"] + 12)
        w.key("ctrl+a")
        w.text(value)

    def wait_for_copy(w, document, body):
        # Do not send an SDL event while waiting. The worker must wake an idle window.
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            for path in recovery.glob("*.vdeck"):
                meta = json.loads(Path(f"{path}.json").read_text())
                if meta["pid"] == w.proc.pid and meta["original_path"] == str(document or ""):
                    if read_document_fields(path)[1][0][4] == body:
                        return path
            assert w.proc.poll() is None
            time.sleep(0.025)
        raise AssertionError(f"missing recovery copy for {document} with body {body!r}")

    def invoke(w, agent, role):
        code, reply = agent.call("invoke", str(agent.one(role)["id"]), "activate")
        assert (code, reply["ok"]) == (0, True), reply
        w.settle()

    def crash(w):
        os.kill(w.proc.pid, signal.SIGKILL)
        assert w.proc.wait(timeout=5) == -signal.SIGKILL

    def restore_and_save(name, document, dest, value):
        w, agent = launch(name, document, chooser=document is None)
        invoke(w, agent, "recovery.restore")
        assert agent.one(BODY_ROLE)["text"] == value
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Recovered, not saved yet"
        w.control("close")
        w.settle()
        invoke(w, agent, "file.prompt_cancel")
        choice.write_text(str(dest))
        w.key("ctrl+s")
        w.settle()
        assert read_document_fields(dest)[1][0][4] == value
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert w.quit() == 0

    try:
        a, aa = launch("crash-a", first)
        b, ba = launch("crash-b", second)
        assert not list(recovery.glob("*"))
        type_body(a, aa, "abcd")
        a.key("left", 2)
        type_body(b, ba, "other window")
        acopy = wait_for_copy(a, first, "abcd")
        bcopy = wait_for_copy(b, second, "other window")
        assert acopy != bcopy
        a.text("X")
        assert aa.one(BODY_ROLE)["text"] == "abXcd"
        wait_for_copy(a, first, "abXcd")
        live, la = launch("live-owner", first)
        assert not la.any("recovery.prompt")
        assert live.quit() == 0 and acopy.exists()
        crash(a)
        # Recreate a previous release's recovery pair, retaining its PID, path and mtime.
        legacy_copy = acopy.with_suffix(".visideck")
        acopy.rename(legacy_copy)
        Path(f"{acopy}.json").rename(f"{legacy_copy}.json")
        later, agent = launch("later", first)
        invoke(later, agent, "recovery.later")
        assert later.quit() == 0 and legacy_copy.exists()
        restore_and_save("restore-a", first, first, "abXcd")
        assert set(recovery.iterdir()) == {bcopy, Path(f"{bcopy}.json")}
        b.control("close")
        code, reply = ba.call("invoke", str(ba.one("file.prompt_discard")["id"]), "activate")
        assert (code, reply["ok"]) == (0, True) and b.proc.wait(timeout=5) == 0
        assert not list(recovery.iterdir())

        untitled, ua = launch("crash-untitled")
        type_body(untitled, ua, "untitled work")
        wait_for_copy(untitled, None, "untitled work")
        crash(untitled)
        restore_and_save("restore-untitled", None, tmp / "rescued.vdeck", "untitled work")
        assert not list(recovery.iterdir())
        print("[crash recovery] named and untitled SIGKILL/restart, dirty restore, Ctrl+S, caret, and two independent windows")
    finally:
        for window in windows:
            window.close()


def check_notes_pane(binary: Path, normal: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Speaker-notes pane in the editor:
    - toggle via status bar Notes button and View > Notes, shrinking the slide
      sheet while preserving 16:9, remembering the setting for the session;
    - show "Click to add notes" placeholder when empty, hide when non-empty;
    - type multiline notes, undo and redo, dirty state;
    - hide notes pane in Present and restore it on exit;
    - exported PPTX carries the typed notes (verified with ZIP + LibreOffice);
    - save and reopen keeps the notes;
    - unsaved notes survive SIGKILL and are restored via recovery.
    """
    notes_dir = tmp / "notes-pane"
    notes_dir.mkdir(parents=True, exist_ok=True)
    doc = notes_dir / "notes-deck.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = notes_dir / "export-choice"
    pptx_out = notes_dir / "notes-export.pptx"
    state_home = notes_dir / "state"
    state_home.mkdir(parents=True, exist_ok=True)
    recovery_dir = state_home / "visideck" / "recovery"

    w = Window(binary, sock, capture, doc, save_as_file=choice, state_home=state_home)
    agent = Agent(client, sock)
    try:
        # Hidden by default: full slide sheet, no notes pane or placeholder.
        assert not agent.any(NOTES_ROLE)
        assert not agent.any(NOTES_PLACEHOLDER_ROLE)
        full_slide = agent.one(SLIDE_ROLE)["canvas_bounds"]
        assert abs(full_slide["width"] / full_slide["height"] - 16.0 / 9.0) < 0.01, full_slide
        assert agent.one(STATUS_NOTES_ROLE)["text"] == "Notes"

        # Toggle ON via status bar Notes button.
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        w.settle()
        shrunk = agent.one(SLIDE_ROLE)["canvas_bounds"]
        assert shrunk["width"] < full_slide["width"] and shrunk["height"] < full_slide["height"], (full_slide, shrunk)
        assert abs(shrunk["width"] / shrunk["height"] - 16.0 / 9.0) < 0.01, shrunk
        placeholder = agent.one(NOTES_PLACEHOLDER_ROLE)
        assert placeholder["text"] == "Click to add notes", placeholder
        notes_el = agent.one(NOTES_ROLE)
        assert notes_el["text"] == "", notes_el
        assert notes_el["canvas_bounds"]["y"] >= shrunk["y"] + shrunk["height"]
        # Placeholder pixels are painted when empty.
        img_empty = w.screenshot("notes-empty")
        assert any(min(p) >= 120 for _, _, p in img_empty.pixels(placeholder["bounds"], inset=1)), img_empty.path

        # Toggle OFF then back ON via View > Notes.
        click_command(w, agent, agent.one(TOGGLE_NOTES_ROLE))
        assert not agent.any(NOTES_ROLE) and not agent.any(NOTES_PLACEHOLDER_ROLE)
        assert agent.one(SLIDE_ROLE)["canvas_bounds"] == full_slide
        click_command(w, agent, agent.one(TOGGLE_NOTES_ROLE))
        assert agent.one(NOTES_PLACEHOLDER_ROLE)["text"] == "Click to add notes"
        assert agent.one(NOTES_ROLE)["text"] == ""

        # Type multiline notes: placeholder disappears, dirty state appears.
        notes_box = agent.one(NOTES_ROLE)
        w.click(*middle(notes_box))
        w.text("Cue one: Zoë & café")
        w.key("enter")
        w.text("Cue two")
        w.settle()
        typed = "Cue one: Zoë & café\nCue two"
        assert agent.one(NOTES_ROLE)["text"] == typed, agent.one(NOTES_ROLE)
        assert not agent.any(NOTES_PLACEHOLDER_ROLE)
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Unsaved changes"

        # Undo all the way back to empty -> placeholder returns; Redo puts notes back.
        w.key("ctrl+z")
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == "Cue one: Zoë & café\n"
        w.key("ctrl+z")
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == "Cue one: Zoë & café"
        w.key("ctrl+z")
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == ""
        assert agent.one(NOTES_PLACEHOLDER_ROLE)["text"] == "Click to add notes"

        w.key("ctrl+shift+z")
        w.key("ctrl+shift+z")
        w.key("ctrl+shift+z")
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == typed
        assert not agent.any(NOTES_PLACEHOLDER_ROLE)

        # Switching slides keeps the notes pane open for the session.
        rows = agent.elements(TITLE_ROLE)
        w.click(*middle(rows[1]))
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == ""
        assert agent.one(NOTES_PLACEHOLDER_ROLE)["text"] == "Click to add notes"
        w.click(*middle(rows[0]))
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == typed

        # Present hides the notes pane, placeholder, and status toggle; Escape restores it.
        w.click(*middle(agent.one(PRESENT_TOOLBAR_ROLE)))
        w.settle()
        assert not agent.any(NOTES_ROLE)
        assert not agent.any(NOTES_PLACEHOLDER_ROLE)
        assert not agent.any(STATUS_NOTES_ROLE)
        w.key("escape")
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == typed

        # Style the second note paragraph, leaving the first plain.
        w.click(*middle(agent.one(NOTES_ROLE)))
        w.key("down")
        w.key("end")
        w.key("shift+home")
        for shortcut in ("ctrl+b", "ctrl+i", "ctrl+u"):
            w.key(shortcut)
        click_command(w, agent, agent.one("format.align_right"))

        # Export PowerPoint carries the typed notes.
        choice.write_text(str(pptx_out))
        click_command(w, agent, agent.one("deck.export_pptx"))
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Exported PowerPoint"
        assert pptx_out.is_file()
        with zipfile.ZipFile(pptx_out, "r") as zf:
            names = zf.namelist()
            assert "ppt/notesMasters/notesMaster1.xml" in names, names
            assert "ppt/notesSlides/notesSlide1.xml" in names, names
            notes_xml = zf.read("ppt/notesSlides/notesSlide1.xml").decode("utf-8")
            assert "Cue one: Zoë &amp; café" in notes_xml and "Cue two" in notes_xml, notes_xml
            ns = {"a": "http://schemas.openxmlformats.org/drawingml/2006/main"}
            root = ET.fromstring(notes_xml)
            paragraph = next(p for p in root.findall(".//a:p", ns) if p.findtext("a:r/a:t", namespaces=ns) == "Cue two")
            assert paragraph.find("a:pPr", ns).get("algn") == "r"
            props = paragraph.find("a:r/a:rPr", ns)
            assert (props.get("b"), props.get("i"), props.get("u")) == ("1", "1", "sng")
            for i in range(1, 5):
                assert f"ppt/notesSlides/notesSlide{i}.xml" in names
                assert f"ppt/notesSlides/_rels/notesSlide{i}.xml.rels" in names
        soffice = shutil.which("soffice")
        if soffice:
            lo_dir = notes_dir / "lo-odp"
            lo_profile = notes_dir / "lo-profile"
            lo_dir.mkdir(exist_ok=True)
            lo_profile.mkdir(exist_ok=True)
            lo_env = dict(os.environ)
            lo_env["HOME"] = str(lo_profile)
            subprocess.check_call(
                [soffice, f"-env:UserInstallation=file://{lo_profile}", "--headless", "--norestore",
                 "--convert-to", "odp", "--outdir", str(lo_dir), str(pptx_out)],
                env=lo_env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            odp = lo_dir / (pptx_out.stem + ".odp")
            with zipfile.ZipFile(odp, "r") as zf:
                odp_xml = zf.read("content.xml").decode("utf-8")
            assert "Cue one: Zoë &amp; café" in odp_xml and "Cue two" in odp_xml, odp_xml

        # Save and quit cleanly, then reopen in a fresh window and verify notes persisted.
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert w.quit() == 0
    finally:
        w.close()

    imported = Window(binary, sock, capture, pptx_out, save_as_file=choice)
    try:
        imported.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        assert agent.one(NOTES_ROLE)["text"] == typed
        imported.click(*middle(agent.one(NOTES_ROLE)))
        imported.key("down")
        imported.key("end")
        imported.key("shift+home")
        assert all(agent.one("toolbar." + style)["toggle"] == "on" for style in ("bold", "italic", "underline"))
        reexport = notes_dir / "round-trip.pptx"
        choice.write_text(str(reexport))
        click_command(imported, agent, agent.one("deck.export_pptx"))
        with zipfile.ZipFile(reexport) as zf:
            assert zf.read("ppt/notesSlides/notesSlide1.xml").decode("utf-8") == notes_xml
    finally:
        imported.close()

    # Reopen saved deck, verify notes, type unsaved extra note, wait for recovery copy, SIGKILL.
    w2 = Window(normal, sock, capture, doc, state_home=state_home)
    agent2 = Agent(client, sock)
    extra_note = "Cue one: Zoë & café\nCue two\nAfter crash cue"
    try:
        w2.click(*middle(agent2.one(STATUS_NOTES_ROLE)))
        w2.settle()
        assert agent2.one(NOTES_ROLE)["text"] == typed, agent2.one(NOTES_ROLE)
        assert not agent2.any(NOTES_PLACEHOLDER_ROLE)

        w2.click(*middle(agent2.one(NOTES_ROLE)))
        w2.key("down")
        w2.key("end")
        w2.key("enter")
        w2.text("After crash cue")
        w2.settle()
        assert agent2.one(NOTES_ROLE)["text"] == extra_note

        deadline = time.monotonic() + 6.0
        recovered_ready = False
        while time.monotonic() < deadline:
            copies = [p for p in recovery_dir.glob("*.vdeck") if Path(f"{p}.json").exists()]
            for p in copies:
                if b"After crash cue" in p.read_bytes():
                    recovered_ready = True
                    break
            if recovered_ready:
                break
            w2.settle()
            time.sleep(0.05)
        assert recovered_ready, f"notes recovery copy not written in {recovery_dir}"
        w2.proc.kill()
        w2.proc.wait(timeout=5)
    finally:
        w2.close()
    if sock.exists():
        sock.unlink()

    # Reopen after crash: recovery prompt offered, Restore brings back the unsaved notes.
    w3 = Window(normal, sock, capture, doc, state_home=state_home)
    agent3 = Agent(client, sock)
    try:
        restore = agent3.one("recovery.restore")
        w3.click(*middle(restore))
        w3.settle()
        assert agent3.one(SAVE_STATUS_ROLE)["text"] == "Recovered, not saved yet"
        w3.click(*middle(agent3.one(STATUS_NOTES_ROLE)))
        w3.settle()
        assert agent3.one(NOTES_ROLE)["text"] == extra_note, agent3.one(NOTES_ROLE)
        w3.key("ctrl+s")
        w3.settle()
        assert agent3.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        assert w3.quit() == 0
    finally:
        w3.close()
    print("[notes pane] toggle (status bar + View > Notes), 16:9 shrink, placeholder, typing/undo/redo, Present hide, PPTX export, save/reopen, and crash recovery passed")


def check_word_editing(binary: Path, client: Path, sock: Path, capture: Path) -> None:
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def exercise(role, prefix):
        w.click(*middle(agent.one(role)))
        w.key("ctrl+a")
        words = "one café three"
        w.control("clipboard " + (prefix + words).replace("\n", r"\n"))
        w.key("ctrl+v")

        def expect(text):
            actual = agent.one(role)["text"]
            assert actual == prefix + text, (role, actual, prefix + text)

        expect(words)
        w.key("home")
        w.text("[")
        w.key("end")
        w.text("]")
        expect("[one café three]")
        w.key("ctrl+z", 2)
        expect(words)
        w.key("ctrl+end")
        before = agent.status()
        w.key("ctrl+left")
        w.key("ctrl+backspace")
        expect("one three")
        assert agent.status() == (before[0] + 1, before[1] + 1)
        w.key("home")
        w.key("ctrl+right")
        w.key("ctrl+delete")
        expect("one")
        assert agent.status() == (before[0] + 2, before[1] + 2)
        w.key("ctrl+z")
        expect("one three")
        w.key("ctrl+z")
        expect(words)

    def exercise_paragraphs(role, multiline):
        w.click(*middle(agent.one(role)))
        w.key("ctrl+a")
        if multiline:
            src = "First para\nSecond paragraph here\nThird para"
        else:
            src = "One line title"
        w.control("clipboard " + src.replace("\n", r"\n"))
        w.key("ctrl+v")
        assert agent.one(role)["text"] == src, (role, agent.one(role)["text"])
        if multiline:
            # Caret mid-paragraph in paragraph 2: Ctrl+Shift+Up selects back to paragraph start.
            w.key("ctrl+home")
            w.key("ctrl+down")
            w.key("right", 7)
            w.key("ctrl+shift+up")
            w.text("TWO ")
            assert agent.one(role)["text"] == "First para\nTWO paragraph here\nThird para", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            assert agent.one(role)["text"] == src
            # Caret mid-paragraph in paragraph 2: Ctrl+Down moves to paragraph 3 start.
            w.key("ctrl+home")
            w.key("ctrl+down")
            w.key("right", 7)
            w.key("ctrl+down")
            w.text(">")
            assert agent.one(role)["text"] == "First para\nSecond paragraph here\n>Third para", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            # From paragraph 3 start, Ctrl+Up moves to paragraph 2 start, and Ctrl+Shift+Down selects to paragraph 3 start.
            w.key("ctrl+end")
            w.key("home")
            w.key("ctrl+up")
            w.text("<")
            assert agent.one(role)["text"] == "First para\n<Second paragraph here\nThird para", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            w.key("ctrl+home")
            w.key("ctrl+down")
            w.key("ctrl+shift+down")
            w.text("MID")
            assert agent.one(role)["text"] == "First para\nMIDThird para", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            assert agent.one(role)["text"] == src
        else:
            w.key("home")
            w.key("right", 4)
            w.key("ctrl+shift+up")
            w.text("Two ")
            assert agent.one(role)["text"] == "Two line title", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            w.key("home")
            w.key("ctrl+down")
            w.text("!")
            assert agent.one(role)["text"] == "One line title!", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            w.key("end")
            w.key("ctrl+up")
            w.text("*")
            assert agent.one(role)["text"] == "*One line title", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            w.key("home")
            w.key("ctrl+shift+down")
            w.text("New")
            assert agent.one(role)["text"] == "New", (role, agent.one(role)["text"])
            w.key("ctrl+z")
            assert agent.one(role)["text"] == src

    try:
        exercise(HEADLINE_ROLE, "")
        exercise_paragraphs(HEADLINE_ROLE, False)
        exercise(BODY_ROLE, "First line\n")
        exercise_paragraphs(BODY_ROLE, True)
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        exercise(NOTES_ROLE, "First line\n")
        exercise_paragraphs(NOTES_ROLE, True)
        click_command(w, agent, agent.one("insert.text_box"))
        x, y = middle(agent.one(SLIDE_ROLE))
        w.click(x, y)
        exercise("slide.text_box", "First line\n")
        exercise_paragraphs("slide.text_box", True)
    finally:
        w.close()
    print("[word editing] word movement, deletion, line Home/End, and Ctrl+(Shift+)Up/Down paragraph navigation passed in all four fields")


def check_picture_drop(binary: Path, normal: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    fixtures = Path(__file__).resolve().parents[1] / "fixtures"
    png_path = fixtures / "shape-tile.png"
    jpg_path = fixtures / "shape-tile.jpg"
    save_as_file = tmp / "drop-save-as"
    saved_vdeck = tmp / "dropped-pictures.vdeck"
    bad_file = tmp / "unsupported.txt"
    bad_file.write_text("not a picture\n")
    big_file = tmp / "oversized.png"
    with big_file.open("wb") as fh:
        fh.truncate(25_000_001)

    agent = Agent(client, sock)
    w = Window(binary, sock, capture, save_as_file=save_as_file)

    def wait_until(probe, what: str, timeout: float = 5.0):
        deadline = time.monotonic() + timeout
        last = None
        while True:
            result = probe()
            if result:
                return result
            last = result
            assert time.monotonic() < deadline, f"timed out waiting for {what} (last={last!r})"
            time.sleep(0.01)

    def pictures_count(want: int) -> list[dict] | None:
        pics = agent.any("shape.picture")
        return pics if len(pics) == want else None

    def role_text(role: str, want: str) -> str | None:
        for el in agent.any(role):
            if el["text"] == want:
                return el["text"]
        return None

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    try:
        sheet = agent.one(SLIDE_ROLE)["bounds"]
        # 1. Drop PNG near top-left of slide 0 -> inserted at drop point, clamped inside slide.
        drop_x = sheet["x"] + 24.0
        drop_y = sheet["y"] + 20.0
        w.control(f"drop {drop_x:.2f} {drop_y:.2f} {png_path}")
        pics0 = wait_until(lambda: pictures_count(1), "1 picture on slide 0")
        b0 = pics0[0]["bounds"]
        assert abs(b0["x"] - sheet["x"]) < 2.0 and abs(b0["y"] - sheet["y"]) < 2.0, (b0, sheet)
        assert b0["x"] + b0["width"] <= sheet["x"] + sheet["width"] + 0.5
        assert b0["y"] + b0["height"] <= sheet["y"] + sheet["height"] + 0.5
        assert w.screenshot("drop-slide0-png").count(b0, (226, 52, 131)) > 0

        # 2. Drop JPEG onto slide 1's thumbnail in the outline panel -> centred on slide 1.
        rows = agent.elements(TITLE_ROLE)
        assert len(rows) == 2
        tx, ty = middle(rows[1])
        rev_before_thumb = agent.status()[0]
        w.control(f"drop {tx:.2f} {ty:.2f} {jpg_path}")
        wait_until(lambda: agent.status()[0] == rev_before_thumb + 1, "thumbnail drop revision")
        w.click(*middle(rows[1]))
        pics1 = wait_until(lambda: pictures_count(1), "1 picture on slide 1")
        b1 = pics1[0]["bounds"]
        assert abs((b1["x"] + b1["width"] / 2) - (sheet["x"] + sheet["width"] / 2)) < 2.0, (b1, sheet)
        assert abs((b1["y"] + b1["height"] / 2) - (sheet["y"] + sheet["height"] / 2)) < 2.0, (b1, sheet)

        # 3. Switch to Slide Sorter, select slide 0, drop the SAME PNG into the sorter.
        w.click(*middle(rows[0]))
        w.settle()
        command("view.slide_sorter")
        rev_before_sorter = agent.status()[0]
        w.control(f"drop 10.00 500.00 {png_path}")
        wait_until(lambda: agent.status()[0] == rev_before_sorter + 1, "sorter drop revision")
        command("view.slide_sorter")
        wait_until(lambda: pictures_count(2), "2 pictures on slide 0 after sorter drop")

        # 4. Paste the SAME PNG centred -> 3 pictures on slide 0, Undo/Redo in one step each.
        before_paste = agent.status()
        w.control(f"clipboard-file image/png {png_path}")
        w.key("ctrl+v")
        pics_after_paste = wait_until(lambda: pictures_count(3), "3 pictures on slide 0 after paste")
        assert agent.status() == (before_paste[0] + 1, before_paste[1] + 1)
        pasted_id = pics_after_paste[2]["id"]
        bp = pics_after_paste[2]["bounds"]
        assert abs((bp["y"] + bp["height"] / 2) - (sheet["y"] + sheet["height"] / 2)) < 2.0
        assert abs((bp["x"] + bp["width"] / 2) - (sheet["x"] + sheet["width"] / 2)) < 2.0, (bp, sheet)
        w.key("ctrl+z")
        wait_until(lambda: pictures_count(2), "2 pictures after undo")
        w.key("ctrl+shift+z")
        wait_until(lambda: pictures_count(3), "3 pictures after redo")

        # The menu and shortcut share placement and history. An active text field
        # keeps image-only paste out of the deck.
        w.control(f"clipboard-file image/jpeg {jpg_path}")
        command("edit.paste")
        pasted = wait_until(lambda: pictures_count(4), "JPEG from Edit > Paste")[-1]
        assert pasted["bounds"] == b1  # same JPEG as the centered thumbnail drop
        w.key("ctrl+z")
        wait_until(lambda: pictures_count(3), "one undo removed the pasted JPEG")
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        w.click(*middle(agent.one(NOTES_ROLE)))
        before_text = agent.one(NOTES_ROLE)["text"]
        untouched = agent.status()
        w.key("ctrl+v")
        w.settle()
        assert agent.status() == untouched and agent.one(NOTES_ROLE)["text"] == before_text
        assert len(agent.elements("shape.picture")) == 3

        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))

        # 5. Refuse unsupported file and oversized file with clear messages and no deck change.
        before = agent.status()
        cx, cy = middle(agent.one(SLIDE_ROLE))
        w.control(f"drop {cx:.2f} {cy:.2f} {bad_file}")
        wait_until(lambda: role_text("file.message", "Choose a PNG or JPEG picture."), "unsupported picture message")
        assert agent.status() == before and len(agent.elements("shape.picture")) == 3

        w.control(f"clipboard-file image/png {big_file}")
        w.key("ctrl+v")
        wait_until(lambda: role_text(SAVE_STATUS_ROLE, "Picture exceeds the 25 MB limit."), "oversized clipboard picture")
        assert agent.status() == before and len(agent.elements("shape.picture")) == 3

        w.control(f"drop {cx:.2f} {cy:.2f} {big_file}")
        wait_until(lambda: role_text(SAVE_STATUS_ROLE, "Picture exceeds the 25 MB limit."), "oversized picture message")
        assert agent.status() == before and len(agent.elements("shape.picture")) == 3

        # 6. Save As and verify repeated PNG is stored ONCE in the .vdeck file.
        save_as_file.write_text(str(saved_vdeck))
        command("deck.save_as")
        wait_until(lambda: saved_vdeck.exists() and saved_vdeck.stat().st_size > 0, "saved .vdeck file")
        raw = saved_vdeck.read_bytes()
        assert raw.count(b"\x89PNG\r\n\x1a\n") == 1, f"expected repeated PNG stored once, found {raw.count(b'\\x89PNG\\r\\n\\x1a\\n')}"
        assert raw.count(b"\xff\xd8\xff") == 1, f"expected JPEG stored once, found {raw.count(b'\\xff\\xd8\\xff')}"
    finally:
        w.close()

    # The exported slide paints three instances although two share the same resource.
    export_sock = tmp / "paste-export.sock"
    export_window = Window(binary, export_sock, capture, saved_vdeck, save_as_file=save_as_file)
    exporter = Agent(client, export_sock)
    try:
        for kind in ("pdf", "pptx"):
            path = tmp / f"clipboard-pictures.{kind}"
            save_as_file.write_text(str(path))
            click_command(export_window, exporter, exporter.one("deck.export_" + kind))
            wait_until(lambda: path.exists() and path.stat().st_size > 0, kind + " export")
            if kind == "pptx":
                with zipfile.ZipFile(path) as package:
                    slide = ET.fromstring(package.read("ppt/slides/slide1.xml"))
                    assert len(slide.findall(".//{*}pic")) == 3
                    assert png_path.read_bytes() in [package.read(n) for n in package.namelist() if n.startswith("ppt/media/")]
            elif shutil.which("pdfimages"):
                listing = subprocess.check_output(["pdfimages", "-f", "1", "-l", "1", "-list", str(path)], text=True)
                assert sum(row.split()[2:3] == ["image"] for row in listing.splitlines()) == 3, listing
    finally:
        export_window.close()

    # Reopen in the normal production window and verify the pasted object in Present.
    reopen_sock = tmp / "drop-reopen.sock"
    w2 = Window(normal, reopen_sock, capture, saved_vdeck)
    agent2 = Agent(client, reopen_sock)
    try:
        assert agent2.elements("shape.picture")[-1]["id"] == pasted_id
        assert len(agent2.elements("shape.picture")) == 3
        rows2 = agent2.elements(TITLE_ROLE)
        w2.click(*middle(rows2[1]))
        wait_until(lambda: len(agent2.any("shape.picture")) == 1, "reopened second slide")
        w2.click(*middle(rows2[0]))
        wait_until(lambda: len(agent2.any("shape.picture")) == 3, "reopened first slide")
        click_command(w2, agent2, agent2.one(PRESENT_TOOLBAR_ROLE))
        pasted = next(e for e in agent2.elements("shape.picture") if e["id"] == pasted_id)
        assert w2.screenshot("clipboard-picture-present").count(pasted["bounds"], (226, 52, 131)) > 20
        w2.key("escape")
    finally:
        w2.close()
    print("[picture-drop] slide drop, thumbnail drop, sorter drop, centred paste, undo/redo, refusals, deduped save/reopen passed")


def check_window_design(binary: Path, client: Path, sock: Path, capture: Path) -> None:
    """Responsive window layout, 1x chrome, resizable rail/notes splits,
    toolbar groups & arrow traversal, and Add Slide layout dropdown."""
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)
    try:
        # No Save button on toolbar, no duplicate Present in status bar.
        assert not agent.any("toolbar.save")
        assert not agent.any("status.present")
        assert agent.one("toolbar.present")["bounds"]["x"] > 1000
        assert (agent.one(POSITION_ROLE).get("style") or {}).get("box") == "none"
        assert (agent.one(SAVE_STATUS_ROLE).get("style") or {}).get("box") == "none"

        # Responsive fill with zero letterboxing and >= 24 px slide margin across sizes.
        for width, height in ((1180, 612), (1920, 1080), (2560, 1440)):
            w.control(f"resize {width}x{height}")
            slide = agent.one(SLIDE_ROLE)
            assert abs(slide["bounds"]["width"] / slide["canvas_bounds"]["width"] - 1.0) < 1e-3
            rail_div = agent.one("split.rail")["bounds"]
            bar_bottom = agent.one("toolbar.present")["bounds"]["y"] + agent.one("toolbar.present")["bounds"]["height"]
            status_top = agent.one(POSITION_ROLE)["bounds"]["y"]
            sb = slide["bounds"]
            assert abs(sb["width"] * 9 - sb["height"] * 16) < 0.2, sb
            assert sb["x"] - (rail_div["x"] + rail_div["width"]) >= 23.5, (rail_div, sb)
            assert width - (sb["x"] + sb["width"]) >= 23.5, (width, sb)
            assert sb["y"] - bar_bottom >= 23.5, (bar_bottom, sb)
            assert status_top - (sb["y"] + sb["height"]) >= 23.5, (status_top, sb)

        w.control("resize 1180x612")

        # Built-in Title Slide placeholders share left edges.
        hl = agent.one(HEADLINE_ROLE)["bounds"]
        bd = agent.one(BODY_ROLE)["bounds"]
        assert abs(hl["x"] - bd["x"]) < 0.5, (hl, bd)

        # Drag the thumbnail rail divider wider and verify the rail grows (clamped at 320).
        div = agent.one("split.rail")["bounds"]
        dx, dy = div["x"] + div["width"] / 2, div["y"] + div["height"] / 2
        w.batch(f"down {dx:.1f} {dy:.1f}", f"move {dx + 80:.1f} {dy:.1f}", f"up {dx + 80:.1f} {dy:.1f}")
        w.settle()
        div_after = agent.one("split.rail")["bounds"]
        assert div_after["x"] >= div["x"] + 70, (div, div_after)

        # Open notes and drag the notes divider upward to enlarge it.
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        w.settle()
        notes_before = agent.one(NOTES_ROLE)["bounds"]["height"]
        ndiv = agent.one("split.notes")["bounds"]
        nx, ny = ndiv["x"] + ndiv["width"] / 2, ndiv["y"] + ndiv["height"] / 2
        w.batch(f"down {nx:.1f} {ny:.1f}", f"move {nx:.1f} {ny - 40:.1f}", f"up {nx:.1f} {ny - 40:.1f}")
        w.settle()
        notes_after = agent.one(NOTES_ROLE)["bounds"]["height"]
        assert notes_after >= notes_before + 30, (notes_before, notes_after)

        # Keyboard: Tab reaches toolbar groups in order, Left/Right arrows move inside a group.
        # Add two edits + one undo so both Undo and Redo are enabled in History group.
        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.text("!")
        w.settle()
        w.click(*middle(agent.one("toolbar.add_slide")))
        w.settle()
        w.key("ctrl+z")
        w.settle()

        def focused_role() -> str:
            code, reply = agent.call("raw", '{"op":"focus"}')
            assert code == 0 and reply.get("ok"), reply
            path = reply.get("path") or []
            return path[0]["role"] if path else ""

        w.click(*middle(agent.one(HEADLINE_ROLE)))
        w.settle()
        # Shift+Tab walks backward out of the headline, past thumbnails and status bar,
        # reaching each toolbar Focus_Scope (Present -> Slide -> History).
        seen = []
        for _ in range(12):
            w.key("shift+tab")
            w.settle()
            r = focused_role()
            seen.append(r)
            if r in ("toolbar.undo", "toolbar.redo"):
                break
        assert seen[-1] in ("toolbar.undo", "toolbar.redo"), seen
        if seen[-1] == "toolbar.redo":
            w.key("left")
            w.settle()
            assert focused_role() == "toolbar.undo", focused_role()
        # Right arrow moves within History group to Redo; Tab moves to Slide group.
        w.key("right")
        w.settle()
        assert focused_role() == "toolbar.redo", focused_role()
        w.key("left")
        w.settle()
        assert focused_role() == "toolbar.undo", focused_role()
        w.key("tab")
        w.settle()
        assert focused_role() == "toolbar.add_slide", focused_role()
        w.key("right")
        w.settle()
        assert focused_role() == "toolbar.layout", focused_role()
        w.key("tab")
        w.settle()
        assert focused_role() == "toolbar.present", focused_role()

        assert w.quit() == 0
    finally:
        w.close()
    print("[window design] 1x chrome, >=24px margins across 1180/1920/2560, resizable rail & notes splits, shared left edges, and toolbar focus scopes passed")


def check_modal_dialogs(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    agent = Agent(client, sock)
    dialog_captures = capture / "dialogs"
    dialog_captures.mkdir(exist_ok=True)

    def raw(op, **fields):
        code, reply = agent.call("raw", json.dumps(dict(op=op, **fields)))
        assert code == 0 and reply["ok"], reply
        return reply

    def pixel(image, x, y):
        return next(image.pixels(dict(x=x, y=y, width=1, height=1)))[2]

    for width, height in ((1180, 612), (1920, 1080)):
        for scheme in ("light", "dark"):
            state = tmp / f"dialog-state-{width}-{scheme}"
            recovery = state / "visideck/recovery/untitled-2147483647-dialog.vdeck"
            recovery.parent.mkdir(parents=True)
            shutil.copyfile(SIX_SLIDES, recovery)
            Path(f"{recovery}.json").write_text(json.dumps(dict(original_path="", pid=2147483647, timestamp=time.time_ns())))
            w = Window(binary, sock, dialog_captures, state_home=state)
            try:
                w.control(f"resize {width}x{height}")
                w.control(f"appearance scheme={scheme}")
                w.settle()
                light = scheme == "light"
                # Dagda's controls tokens since its v0.27 theme redesign:
                # surface_raised (panel), accent (primary button) and
                # control (neutral button), in light and dark.
                panel_rgb = (255, 255, 255) if light else (37, 40, 47)
                primary = (35, 95, 228) if light else (50, 106, 232)
                neutral = (255, 255, 255) if light else (49, 52, 59)

                def check(name, panel_role, buttons, primary_role):
                    elements = agent.elements()
                    backdrop = agent.one("dialog.backdrop")
                    panel = agent.one(panel_role)
                    assert backdrop["bounds"] == dict(x=0, y=0, width=width, height=height)
                    roles = {panel_role, *buttons, "dialog.backdrop", "help.dialog_title", "help.dialog_body",
                             "help.about_build_id", "help.shortcut_navigation", "help.shortcut_scroll",
                             "file.prompt", "file.message", "recovery.prompt"}
                    ids = {e["id"] for e in elements if e["role"] in roles}
                    # Hit the centre of every underlying element, including buttons,
                    # text fields and shapes, and probe the four window corners.
                    points = {(0, 0), (width-1, 0), (0, height-1), (width-1, height-1)}
                    for el in elements:
                        if on_screen(el) and el["bounds"]["width"] > 0 and el["bounds"]["height"] > 0:
                            x, y = middle(el)
                            if 0 <= x < width and 0 <= y < height:
                                points.add((int(x), int(y)))
                    for x, y in points:
                        hit = raw("hit-test", x=x, y=y)["id"]
                        assert hit in ids, (name, x, y, hit)
                    modal = raw("focus")["modal"]
                    assert modal == panel["id"], modal
                    # A click on the covered thumbnail leaves the modal active.
                    w.click(20, 100)
                    w.settle()
                    for direction in ("tab", "shift+tab"):
                        visited = set()
                        for _ in range(len(buttons)+1):
                            w.key(direction)
                            w.settle()
                            path = raw("focus")["path"]
                            assert path[-1]["id"] == panel["id"], path
                            visited.add(path[0]["role"])
                        assert visited == set(buttons), (direction, visited)
                    image = w.screenshot(f"{name}-{width}-{scheme}")
                    for el in elements:
                        if el["id"] not in ids or not on_screen(el) or el["kind"] != "label":
                            continue
                        b = el["bounds"]
                        # The host insets glyphs. The whole left strip is bare panel.
                        strip = dict(x=int(b["x"])+3, y=int(b["y"])+3, width=3, height=int(b["height"])-6)
                        assert all(rgb == panel_rgb for _, _, rgb in image.pixels(strip)), (name, el["role"])
                    for role in buttons:
                        b = agent.one(role)["bounds"]
                        fill = primary if role == primary_role else neutral
                        x, y = int(b["x"])+8, int(b["y"]+b["height"]/2)
                        found = pixel(image, x, y)
                        assert found == fill, (name, role, f"{width}x{height}", scheme, (x, y), b, found, fill)
                    return image

                rec = check("recovery", "recovery.panel", ("recovery.restore", "recovery.discard", "recovery.later"), "recovery.restore")
                w.click(*middle(agent.one("recovery.later")))
                w.settle()
                # Compare a bare patch of the rail with the same patch under
                # the scrim. The SDL renderers can differ by one in alpha math.
                editor = w.screenshot(f"editor-{width}-{scheme}")
                old = pixel(editor, 4, 100)
                scrim, alpha = ((15, 23, 42), 110) if light else ((0, 0, 0), 140)
                dimmed = tuple(round((a*(255-alpha)+b*alpha)/255) for a, b in zip(old, scrim))
                assert all(abs(a-b) <= 2 for a, b in zip(pixel(rec, 4, 100), dimmed))
                w.click(*middle(agent.one(BODY_ROLE)))
                w.text("abcd")
                w.key("left", 2)
                for name, cmd, panel, buttons, primary_role, close_role in (
                    ("about", "help.about", "help.dialog_bg", ("help.copy_build_id", "help.close"), "help.close", "help.close"),
                    ("shortcuts", "help.keyboard_shortcuts", "help.dialog_bg", ("help.close",), "help.close", "help.close"),
                    ("unsaved", "file.new", "file.guard_panel", ("file.prompt_save", "file.prompt_discard", "file.prompt_cancel"), "file.prompt_save", "file.prompt_cancel"),
                ):
                    click_command(w, agent, agent.one(cmd))
                    image = check(name, panel, buttons, primary_role)
                    assert pixel(image, 4, 100) == pixel(rec, 4, 100)
                    w.click(*middle(agent.one(close_role)))
                    w.settle()
                    assert raw("focus")["path"][0]["role"] == BODY_ROLE, name
                w.text("X")
                assert agent.one(BODY_ROLE)["text"] == "abXcd"
            finally:
                w.close()
    print("[dialogs] four modal panels, scrims, token colours, hit tests, Tab traps and restored caret at 1180/1920 in light/dark")


def check_plain_text_paste(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def menu(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def toggle(name: str) -> str:
        return agent.one("toolbar." + name)["toggle"]

    try:
        # Unfocused: Edit > Paste as Plain Text is disabled, and even with a
        # PNG on the clipboard Ctrl+Shift+V does nothing and inserts no picture.
        assert agent.one("edit.paste_plain")["kind"] == "label"
        png_path = Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"
        w.control(f"clipboard-file image/png {png_path}")
        # Trigger a frame rebuild so menus_sync observes the new clipboard contents.
        rows = agent.elements(TITLE_ROLE)
        w.click(*middle(rows[1]))
        w.click(*middle(rows[0]))
        w.settle()
        assert agent.one("edit.paste")["kind"] == "button"
        assert agent.one("edit.paste_plain")["kind"] == "label"
        rev_unfocused, depth_unfocused = agent.status()
        w.key("ctrl+shift+v")
        w.settle()
        assert agent.status() == (rev_unfocused, depth_unfocused)
        assert not agent.any("shape.picture")

        # 1. Title: compare Ctrl+Shift+V vs Edit > Paste as Plain Text, and
        #    Ctrl+V vs Edit > Paste, on the exact same selection.
        w.control("clipboard  Plain")
        headline = agent.one(HEADLINE_ROLE)
        w.click(*middle(headline))
        w.key("ctrl+a")
        w.text("Bold")
        w.key("ctrl+a")
        w.key("ctrl+b")
        w.key("ctrl+i")
        w.key("ctrl+u")
        w.settle()
        assert toggle("bold") == "on" and toggle("italic") == "on" and toggle("underline") == "on"
        assert agent.one("edit.paste_plain")["kind"] == "button"

        # Keyboard Ctrl+Shift+V vs Menu Edit > Paste as Plain Text on identical selection.
        results_plain = []
        for via_menu in (False, True):
            w.key("end")
            w.settle()
            rev, depth = agent.status()
            if via_menu:
                menu("edit.paste_plain")
            else:
                w.key("ctrl+shift+v")
                w.settle()
            assert agent.status() == (rev + 1, depth + 1), f"one undo step expected (via_menu={via_menu})"
            text_after = agent.one(HEADLINE_ROLE)["text"]
            w.key("shift+left", 6)
            w.settle()
            pasted_styles = (toggle("bold"), toggle("italic"), toggle("underline"))
            w.key("ctrl+a")
            w.settle()
            whole_bold = toggle("bold")
            results_plain.append((text_after, pasted_styles, whole_bold))
            w.key("ctrl+z")
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == "Bold"
            assert agent.status()[1] == depth
        assert results_plain[0] == results_plain[1] == ("Bold Plain", ("off", "off", "off"), "mixed"), results_plain

        # Keyboard Ctrl+V vs Menu Edit > Paste on identical selection (inherits destination formatting).
        results_ordinary = []
        for via_menu in (False, True):
            w.key("end")
            w.settle()
            rev, depth = agent.status()
            if via_menu:
                menu("edit.paste")
            else:
                w.key("ctrl+v")
                w.settle()
            assert agent.status() == (rev + 1, depth + 1)
            text_after = agent.one(HEADLINE_ROLE)["text"]
            w.key("shift+left", 6)
            w.settle()
            pasted_styles = (toggle("bold"), toggle("italic"), toggle("underline"))
            results_ordinary.append((text_after, pasted_styles))
            w.key("ctrl+z")
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == "Bold"
            assert agent.status()[1] == depth
        assert results_ordinary[0] == results_ordinary[1] == ("Bold Plain", ("on", "on", "on")), results_ordinary

        # 2. Multiline body: Paste as Plain Text keeps line breaks and strips bold in 1 undo step.
        body = agent.one(BODY_ROLE)
        w.click(*middle(body))
        w.key("ctrl+a")
        w.text("Top")
        w.key("ctrl+a")
        w.key("ctrl+b")
        w.key("end")
        w.control(r"clipboard \nLine1\nLine2")
        rev, depth = agent.status()
        w.key("ctrl+shift+v")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "Top\nLine1\nLine2"
        assert agent.status() == (rev + 1, depth + 1)
        w.key("shift+left", 5)
        w.settle()
        assert toggle("bold") == "off"
        w.key("ctrl+z")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "Top"

        # 3. Independent text box: Paste as Plain Text strips bold in 1 undo step.
        menu("insert.text_box")
        slide = agent.one(SLIDE_ROLE)["bounds"]
        w.click(slide["x"] + slide["width"] * 0.25, slide["y"] + slide["height"] * 0.65)
        w.settle()
        tbox = agent.one("slide.text_box")
        w.click(*middle(tbox))
        w.text("Box")
        w.key("ctrl+a")
        w.key("ctrl+b")
        w.key("end")
        w.control("clipboard  note")
        rev, depth = agent.status()
        menu("edit.paste_plain")
        assert agent.one("slide.text_box")["text"] == "Box note"
        assert agent.status() == (rev + 1, depth + 1)
        w.key("shift+left", 5)
        w.settle()
        assert toggle("bold") == "off"

        # 4. Speaker notes: Paste as Plain Text strips bold in 1 undo step.
        menu(TOGGLE_NOTES_ROLE)
        notes = agent.one(NOTES_ROLE)
        w.click(*middle(notes))
        w.text("Cue")
        w.key("ctrl+a")
        w.key("ctrl+b")
        w.key("end")
        w.control("clipboard  plain")
        rev, depth = agent.status()
        w.key("ctrl+shift+v")
        w.settle()
        assert agent.one(NOTES_ROLE)["text"] == "Cue plain"
        assert agent.status() == (rev + 1, depth + 1)
        w.key("shift+left", 6)
        w.settle()
        assert toggle("bold") == "off"

        # 5. Help > Keyboard Shortcuts lists Paste as Plain Text and Ctrl+Shift+V.
        menu("help.keyboard_shortcuts")
        shortcuts_text = "\n".join(el["text"] for el in agent.elements("help.dialog_body"))
        assert "Paste as Plain Text" in shortcuts_text and "Ctrl+Shift+V" in shortcuts_text, shortcuts_text
        w.key("escape")
        w.settle()

        # 6. Action metadata exposes edit.paste_plain bound to Ctrl+Shift+V.
        code, reply = agent.call("raw", '{"op":"actions"}')
        assert code == 0 and reply["ok"] is True, reply
        paste_plain_actions = [a for a in reply["actions"] if a["name"] == "edit.paste_plain"]
        assert len(paste_plain_actions) == 1, paste_plain_actions
        assert paste_plain_actions[0]["keys"], paste_plain_actions[0]
    finally:
        w.close()
    print("[paste] Paste as Plain Text (Ctrl+Shift+V and Edit menu parity across title/body/text box/notes, 1 undo step, unfocused safety, Help shortcuts) passed")


def check_placeholder_frames(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Placeholder frames (#239/#240), host chrome theming (#238), and disabled
    toolbar buttons (#243): verify no hover frame and equal painted thickness on
    all four edges for empty and selected states across 1x, 1.25x, 1.5x and 2x."""
    doc = tmp / "placeholder-frames.vdeck"
    write_document(doc, [(1, 2, "")])
    SLIDE_BG = (250, 251, 254)
    DASH_LIGHT = (164, 171, 182)
    ACCENT_DARK = (47, 107, 224)
    # Dagda's controls tokens since its v0.27 theme redesign: surface (the
    # menu bar) and control (the font dropdown), in light and dark.
    LIGHT_SURFACE = (244, 245, 247)
    DARK_SURFACE = (30, 32, 38)
    LIGHT_CONTROL = (255, 255, 255)
    DARK_CONTROL = (49, 52, 59)

    def edge_thicknesses(image: Image, box: dict, target: tuple[int, int, int], tol: int = 18) -> dict[str, tuple[int, int, set[int]]]:
        """For each of the four sides (top, bottom, left, right), return
        (matching_samples, total_samples, observed_thicknesses_in_px)."""
        x0, y0 = int(round(box["x"])), int(round(box["y"]))
        x1, y1 = int(round(box["x"] + box["width"])) - 1, int(round(box["y"] + box["height"])) - 1
        margin_x = max(14, int(box["width"] * 0.12))
        margin_y = max(10, int(box["height"] * 0.18))
        # Avoid middle handles (width ~8px around midpoint) on selection frames.
        mid_x, mid_y = (x0 + x1) // 2, (y0 + y1) // 2

        def pixel_matches(px: int, py: int) -> bool:
            if px < 0 or px >= image.width or py < 0 or py >= image.height:
                return False
            row = image.rows[py]
            off = px * image.bpp
            return close((row[off], row[off + 1], row[off + 2]), target, tol)

        def measure_span(coords) -> int:
            best, cur = 0, 0
            for px, py in coords:
                if pixel_matches(px, py):
                    cur += 1
                    if cur > best:
                        best = cur
                else:
                    cur = 0
            return best

        horiz_xs = [x for x in range(x0 + margin_x, x1 - margin_x + 1, 2) if abs(x - mid_x) > 8]
        vert_ys = [y for y in range(y0 + margin_y, y1 - margin_y + 1, 2) if abs(y - mid_y) > 8]
        assert len(horiz_xs) >= 12 and len(vert_ys) >= 6, (box, len(horiz_xs), len(vert_ys))

        def summarize(runs: list[int]) -> tuple[int, int, set[int]]:
            nonzero = [t for t in runs if t > 0]
            return len(nonzero), len(runs), set(nonzero)

        return {
            "top": summarize([measure_span((x, y) for y in range(y0 - 3, y0 + 8)) for x in horiz_xs]),
            "bottom": summarize([measure_span((x, y) for y in range(y1 - 7, y1 + 4)) for x in horiz_xs]),
            "left": summarize([measure_span((x, y) for x in range(x0 - 3, x0 + 8)) for y in vert_ys]),
            "right": summarize([measure_span((x, y) for x in range(x1 - 7, x1 + 4)) for y in vert_ys]),
        }

    def assert_equal_thickness(stats: dict[str, tuple[int, int, set[int]]], min_px: int, context: str) -> int:
        all_px: set[int] = set()
        for side, (_, _, widths) in stats.items():
            assert len(widths) == 1, f"{context} {side} has uneven thickness: {stats}"
            all_px |= widths
        assert len(all_px) == 1, f"{context} edges differ in thickness: {stats}"
        thickness = next(iter(all_px))
        assert thickness >= min_px, f"{context} thickness {thickness} < {min_px}: {stats}"
        return thickness

    def edge_non_bg(image: Image, box: dict, bg: tuple[int, int, int] = SLIDE_BG, tol: int = 8) -> dict[str, int]:
        x0, y0 = int(round(box["x"])), int(round(box["y"]))
        x1, y1 = int(round(box["x"] + box["width"])) - 1, int(round(box["y"] + box["height"])) - 1
        margin_x = max(14, int(box["width"] * 0.12))
        margin_y = max(10, int(box["height"] * 0.18))
        def count_band(coords) -> int:
            bad = 0
            for px, py in coords:
                if 0 <= px < image.width and 0 <= py < image.height:
                    row = image.rows[py]
                    off = px * image.bpp
                    p = (row[off], row[off + 1], row[off + 2])
                    if not close(p, bg, tol):
                        bad += 1
            return bad
        return {
            "top": count_band((x, y) for x in range(x0 + margin_x, x1 - margin_x + 1, 2) for y in range(y0 - 1, y0 + 2)),
            "bottom": count_band((x, y) for x in range(x0 + margin_x, x1 - margin_x + 1, 2) for y in range(y1 - 1, y1 + 2)),
            "left": count_band((x, y) for y in range(y0 + margin_y, y1 - margin_y + 1, 2) for x in range(x0 - 1, x0 + 2)),
            "right": count_band((x, y) for y in range(y0 + margin_y, y1 - margin_y + 1, 2) for x in range(x1 - 1, x1 + 2)),
        }

    scales = ((1.0, 1180, 612), (1.25, 1475, 765), (1.5, 1770, 918), (2.0, 2360, 1224))
    filled_doc = tmp / "placeholder-frames-filled.vdeck"
    write_document(filled_doc, [(1, 2, "Filled Title")])

    # 1. Empty placeholders at 1x, 1.25x, 1.5x, 2x: dashed when idle with equal edge
    #    thickness, unchanged on hover (no hover frame), replaced by equal-thickness
    #    solid accent selection frame on all four sides when selected.
    for scale, width, height in scales:
        tag = f"{scale:g}x"
        w = Window(binary, sock, capture, doc, size=f"{width}x{height}")
        agent = Agent(client, sock)
        try:
            if scale == 1.0:
                # #243: disabled toolbar buttons stay buttons with disabled=True and refuse invoke.
                for role in ("toolbar.undo", "toolbar.redo"):
                    el = agent.one(role)
                    assert el["kind"] == "button" and el.get("disabled") is True and el["actions"] == [], el
                    code, reply = agent.call("invoke", str(el["id"]), "activate")
                    assert code == 1 and reply == {"ok": False, "error": "Unsupported_Action"}, reply

            w.control(f"appearance scheme=dark text_scale={scale:g}")
            w.control("move 10 50")
            w.settle()
            hl = agent.one(HEADLINE_ROLE)["bounds"]
            bd = agent.one(BODY_ROLE)["bounds"]

            idle = w.screenshot(f"ph-empty-idle-{tag}")
            for name, box in (("headline", hl), ("body", bd)):
                stats = edge_thicknesses(idle, box, DASH_LIGHT)
                for side, (hits, total, _) in stats.items():
                    ratio = hits / total
                    assert 0.20 <= ratio <= 0.85, f"empty {name} {side} not dashed at {tag}: {stats} ({idle.path})"
                assert_equal_thickness(stats, 1, f"empty {name} idle at {tag} ({idle.path})")

            # Hovering an empty placeholder keeps its dashed frame (no hover frame).
            w.control(f"move {hl['x'] + hl['width'] * 0.5:.1f} {hl['y'] + hl['height'] * 0.5:.1f}")
            w.settle()
            hov = w.screenshot(f"ph-empty-hover-{tag}")
            hstats = edge_thicknesses(hov, hl, DASH_LIGHT)
            for side, (hits, total, _) in hstats.items():
                ratio = hits / total
                assert 0.20 <= ratio <= 0.85, f"empty hover {side} did not stay dashed at {tag}: {hstats} ({hov.path})"
            assert_equal_thickness(hstats, 1, f"empty headline hover at {tag} ({hov.path})")

            # Selection frame (box-select via border click) replaces the dashed frame with
            # equal whole-pixel thickness on all 4 sides.
            w.control("move 10 50")
            w.click(hl["x"] + 1.0, hl["y"] + hl["height"] * 0.5)
            w.settle()
            assert agent.any("box.frame"), f"box.frame missing at {tag}"
            sel = w.screenshot(f"ph-empty-select-{tag}")
            sstats = edge_thicknesses(sel, hl, ACCENT_DARK)
            for side, (hits, total, _) in sstats.items():
                assert hits / total >= 0.90, f"empty select {side} clipped at {tag}: {sstats} ({sel.path})"
            assert_equal_thickness(sstats, 2, f"empty headline select at {tag} ({sel.path})")
            assert w.quit() == 0
        finally:
            w.close()

    # 2. Filled placeholders at 1x, 1.25x, 1.5x, 2x: frameless when idle AND when hovered
    #    (no hover frame), equal-thickness 4-edge selection frame when selected.
    #    Also verify #238 host chrome theming in Light and Dark at 1x.
    for scale, width, height in scales:
        tag = f"{scale:g}x"
        w = Window(binary, sock, capture, filled_doc, size=f"{width}x{height}")
        agent = Agent(client, sock)
        try:
            w.control(f"appearance scheme=dark text_scale={scale:g}")
            w.settle()
            w.click(*middle(agent.one(BODY_ROLE)))
            w.text("Filled Body")
            # Click slide margin so neither field is focused or box-selected.
            slide = agent.one(SLIDE_ROLE)["bounds"]
            w.click(slide["x"] + 6, slide["y"] + 6)
            w.control("move 10 50")
            w.settle()
            assert not agent.any("box.frame")
            hl = agent.one(HEADLINE_ROLE)["bounds"]
            bd = agent.one(BODY_ROLE)["bounds"]

            idle = w.screenshot(f"ph-filled-idle-{tag}")
            for name, box in (("headline", hl), ("body", bd)):
                bad = edge_non_bg(idle, box)
                assert all(v == 0 for v in bad.values()), f"filled {name} has idle frame pixels at {tag}: {bad} ({idle.path})"

            # Hovering a filled placeholder draws NO hover frame.
            w.control(f"move {hl['x'] + hl['width'] * 0.5:.1f} {hl['y'] + hl['height'] * 0.5:.1f}")
            w.settle()
            hov = w.screenshot(f"ph-filled-hover-{tag}")
            hbad = edge_non_bg(hov, hl)
            assert all(v == 0 for v in hbad.values()), f"filled headline drew a hover frame at {tag}: {hbad} ({hov.path})"

            # Selection frame paints all 4 sides cleanly with equal whole-pixel thickness.
            w.control("move 10 50")
            w.click(hl["x"] + 1.0, hl["y"] + hl["height"] * 0.5)
            w.settle()
            assert agent.any("box.frame"), f"filled box.frame missing at {tag}"
            sel = w.screenshot(f"ph-filled-select-{tag}")
            sstats = edge_thicknesses(sel, hl, ACCENT_DARK)
            for side, (hits, total, _) in sstats.items():
                assert hits / total >= 0.90, f"filled select {side} clipped at {tag}: {sstats} ({sel.path})"
            assert_equal_thickness(sstats, 2, f"filled headline select at {tag} ({sel.path})")

            if scale == 1.0:
                # 3. #238 Host chrome theming: menu bar and dropdown triggers follow Light and Dark tokens.
                w.click(*middle(agent.one(HEADLINE_ROLE)))
                w.settle()
                for scheme, want_bar, want_ctrl in (("light", LIGHT_SURFACE, LIGHT_CONTROL), ("dark", DARK_SURFACE, DARK_CONTROL)):
                    w.control(f"appearance scheme={scheme} text_scale=1.0")
                    w.control("move 10 50")
                    w.settle()
                    shot = w.screenshot(f"host-theme-{scheme}")
                    bar_px = shot.count({"x": 900, "y": 4, "width": 80, "height": 16}, want_bar)
                    assert bar_px >= 800, f"menu bar did not follow {scheme} tokens ({bar_px} px, {shot.path})"
                    font_btn = agent.one("toolbar.font_family")["bounds"]
                    ctrl_patch = {"x": font_btn["x"] + 2, "y": font_btn["y"] + 2, "width": 12, "height": 5}
                    assert shot.count(ctrl_patch, want_ctrl) >= 20, f"font dropdown did not follow {scheme} tokens ({shot.path})"
            assert w.quit() == 0
        finally:
            w.close()
    print("[placeholder frames] dashed empty frames, no hover frame, equal 4-edge thickness for empty & selected states at 1x/1.25x/1.5x/2x, host Light/Dark chrome theming, and disabled toolbar buttons passed")


def check_help_menu(binary: Path, normal: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    url_log = tmp / "help-urls.log"
    # Production binary must reject --test-url-log.
    bad_cli = subprocess.run([str(normal), "--test-url-log", str(url_log)], capture_output=True, text=True)
    assert bad_cli.returncode == 2, bad_cli

    agent = Agent(client, sock)
    w = Window(binary, sock, capture, url_log_file=url_log)

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    try:
        # 1. Getting Started and Report a Problem open their exact Linux / issue URLs.
        command("help.getting_started")
        command("help.report_problem")
        urls = [line.strip() for line in url_log.read_text().splitlines() if line.strip()]
        assert urls == [
            "https://github.com/VisiOffice/VisiDeck#using-visideck",
            "https://github.com/VisiOffice/VisiDeck/issues/new",
        ], urls

        # 2. Keyboard Shortcuts opens generated list and closes on Escape.
        command("help.keyboard_shortcuts")
        assert agent.one("help.dialog_title")["text"] == "Keyboard Shortcuts"
        body = agent.one("help.dialog_body")["text"] + agent.one("help.shortcut_navigation")["text"]
        assert "Ctrl+S — Save" in body and "Ctrl+Shift+S — Save As" in body, body
        assert "Nudge selected box left" in body and "Next slide" in body and "Return to editor" in body, body
        w.key("escape")
        w.settle()
        assert not agent.any("help.dialog_title")

        # 3. About VisiDeck shows baked-in version + commit + Dagda version and Copy Build ID copies it.
        command("help.about")
        assert agent.one("help.dialog_title")["text"] == "About VisiDeck"
        build_id = agent.one("help.about_build_id")["text"]
        desc = subprocess.run(["git", "-C", str(Path(__file__).resolve().parents[2]), "describe", "--tags"], capture_output=True, text=True)
        want_version = desc.stdout.strip() if desc.returncode == 0 and desc.stdout.strip() else "0.1.0-alpha"
        assert f"VisiDeck {want_version}" in build_id, (want_version, build_id)
        assert "0.1.0-beta" not in build_id, build_id
        assert "commit " in build_id and "Dagda " in build_id and __import__("re").search(r"format v[0-9]+\)$", build_id), build_id
        assert "commit dev" not in build_id and "commit unknown" not in build_id, build_id
        copy_btn = agent.one("help.copy_build_id")
        assert copy_btn["text"] == "Copy Build ID"
        w.click(*middle(copy_btn))
        w.settle()
        assert agent.one("help.copy_build_id")["text"] == "Copied Build ID"
        close_btn = agent.one("help.close")
        w.click(*middle(close_btn))
        w.settle()
        assert not agent.any("help.dialog_title")
    finally:
        w.close()
    print(f"[help-menu] Getting Started, Report a Problem, generated Keyboard Shortcuts, and About ({build_id}) passed")


def check_dagda_v011_keyboard(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    from unittest.mock import patch

    config = tmp / "v011-keyboard-config"
    keymap = config / "visideck" / "keymap.json"
    keymap.parent.mkdir(parents=True)
    with patch.dict(os.environ, XDG_CONFIG_HOME=str(config)):
        w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def action(name):
        return next(a for a in raw("actions")["actions"] if a["name"] == name)

    def focused_role() -> str:
        path = raw("focus").get("path") or []
        return path[0]["role"] if path else ""

    def position(n, total):
        await_state(lambda: agent.one("status.position")["text"] == f"Slide {n} of {total}", f"slide {n} of {total}")

    try:
        # 1. Command palette: open, search, run a command, Go to slide (:), and shortcut sheet (Ctrl+/).
        position(1, 2)
        w.key("ctrl+shift+p")
        w.settle()
        pal = raw("palette")
        assert pal["surface"] == "commands", pal
        names = {r["action"] for r in pal["rows"] if r["kind"] == "action"}
        for expected in ("deck.add_slide", "edit.paste", "edit.paste_plain", "view.slide_sorter", "dagda.save"):
            assert expected in names, (expected, sorted(names))
        w.text("add sl")
        w.settle()
        pal_add = raw("palette")
        assert pal_add["rows"][0]["action"] == "deck.add_slide", pal_add["rows"][:3]
        w.key("enter")
        w.settle()
        assert raw("palette")["surface"] == "closed"
        position(3, 3)

        # Go to slide search mode by number and by title.
        w.key("ctrl+shift+p")
        w.settle()
        w.text(":1")
        w.settle()
        pal_go = raw("palette")
        assert pal_go["mode"] == ":", pal_go
        assert len(pal_go["rows"]) == 1 and pal_go["rows"][0]["arg"] == "1" and "Quarterly results" in pal_go["rows"][0]["label"], pal_go["rows"]
        w.key("enter")
        w.settle()
        position(1, 3)
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"

        w.key("ctrl+shift+p")
        w.settle()
        w.text(":next")
        w.settle()
        pal_title = raw("palette")
        assert len(pal_title["rows"]) == 1 and pal_title["rows"][0]["arg"] == "2" and "Next steps" in pal_title["rows"][0]["label"], pal_title["rows"]
        w.key("enter")
        w.settle()
        position(2, 3)
        assert agent.one(HEADLINE_ROLE)["text"] == "Next steps"

        # Shortcut sheet (Ctrl+/) opens grouped with live bindings, including Paste as Plain Text.
        w.key("ctrl+slash")
        w.settle()
        sheet = raw("palette")
        assert sheet["surface"] == "keymap", sheet
        groups = {r["label"] for r in sheet["rows"] if r["kind"] == "group"}
        assert {"File", "Edit", "Slide", "Help"} <= groups, groups
        plain_row = next(r for r in sheet["rows"] if r["kind"] == "action" and r["action"] == "edit.paste_plain")
        assert plain_row["keys"] == "Ctrl+Shift+V", plain_row
        w.key("escape")
        w.settle()
        assert raw("palette")["surface"] == "closed"

        # 2. Alt-tap menu mnemonics and toolbar KeyTips.
        insp = raw("inspect")
        titles = {e["text"]: e for e in insp["elements"] if e["role"] == "menu.title"}
        assert titles["File"].get("access_key") == "f", titles["File"]
        assert titles["Edit"].get("access_key") == "e", titles["Edit"]
        assert titles["View"].get("access_key") == "v", titles["View"]
        assert titles["Insert"].get("access_key") == "i", titles["Insert"]
        assert titles["Format"].get("access_key") == "o", titles["Format"]
        assert titles["Help"].get("access_key") == "h", titles["Help"]

        w.key("alt")
        w.settle()
        h1 = raw("hints")
        assert h1["active"] is True, h1
        hint_keys = {h["keys"] for h in h1["hints"]}
        assert {"F", "E", "V", "S", "I", "D", "O", "A", "H", "N", "L", "P", "M"} <= hint_keys, hint_keys
        # Trigger Add Slide via toolbar KeyTip 'N'.
        w.key("n")
        w.settle()
        assert raw("hints")["active"] is False
        position(4, 4)

        # Open Slide menu with Alt+S and delete slide 4 with item mnemonic 'D'.
        w.key("alt+s")
        w.settle()
        h_slide = raw("hints")
        assert h_slide["menu_open"] is True, h_slide
        assert any(h["kind"] == "item" and h["keys"] == "D" for h in h_slide["hints"]), h_slide
        w.key("d")
        w.settle()
        position(3, 3)

        # Go back to slide 1 for canvas Tab cycling and Ctrl+Enter checks.
        w.key("ctrl+shift+p")
        w.settle()
        w.text(":1")
        w.key("enter")
        w.settle()
        position(1, 3)

        # 3. Scoped Tab / Shift+Tab on canvas cycles slide objects in layer order,
        # while Tab inside multiline body keeps indenting bullets.
        click_command(w, agent, agent.one("insert.rectangle"))
        click_command(w, agent, agent.one("insert.text_box"))
        slide_bg = agent.one("canvas.slide")["bounds"]
        w.click(int(slide_bg["x"] + slide_bg["width"] * 0.72), int(slide_bg["y"] + slide_bg["height"] * 0.75))
        w.settle()
        # Click empty slide background to clear selection and focus canvas.
        w.click(int(slide_bg["x"] + 8), int(slide_bg["y"] + 8))
        w.settle()
        seen_frames = []
        for _ in range(4):
            w.key("tab")
            w.settle()
            seen_frames.append(agent.one("box.frame")["canvas_bounds"])
        assert len({(round(b["x"], 1), round(b["y"], 1), round(b["width"], 1), round(b["height"], 1)) for b in seen_frames}) == 4, seen_frames
        # Wrapping Tab returns to the first object; Shift+Tab steps back to the fourth.
        w.key("tab")
        w.settle()
        assert same_box(agent.one("box.frame")["canvas_bounds"], seen_frames[0])
        w.key("shift+tab")
        w.settle()
        assert same_box(agent.one("box.frame")["canvas_bounds"], seen_frames[3])

        # Once focus moves to the toolbar (even while an object stays selected
        # and even after a contextual toolbar button disables itself), Shift+Tab
        # must walk backward through the toolbar to Add Slide instead of cycling
        # canvas objects.
        w.click(*middle(agent.one("shape.rectangle")))
        w.settle()
        rect_frame = agent.one("box.frame")["canvas_bounds"]
        w.click(*middle(agent.one("toolbar.front")))
        w.settle()
        assert agent.one("toolbar.front").get("disabled") is True
        seen_toolbar = []
        for _ in range(8):
            w.key("shift+tab")
            w.settle()
            r = focused_role()
            seen_toolbar.append(r)
            if r == "toolbar.add_slide":
                break
        assert seen_toolbar[-1] == "toolbar.add_slide", seen_toolbar
        assert same_box(agent.one("box.frame")["canvas_bounds"], rect_frame)
        # Walk forward to Present and Shift+Tab back to Add Slide too.
        for _ in range(6):
            w.key("tab")
            w.settle()
            if focused_role() == "toolbar.present":
                break
        assert focused_role() == "toolbar.present", focused_role()
        seen_back = []
        for _ in range(6):
            w.key("shift+tab")
            w.settle()
            r = focused_role()
            seen_back.append(r)
            if r == "toolbar.add_slide":
                break
        assert seen_back[-1] == "toolbar.add_slide", seen_back
        assert same_box(agent.one("box.frame")["canvas_bounds"], rect_frame)

        # Inside multiline body, Tab indents bullets rather than cycling objects.
        w.click(*middle(agent.one(BODY_ROLE)))
        w.text("- item")
        w.key("tab")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "  - item"
        w.key("shift+tab")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "- item"

        # 4. Scoped Ctrl+Enter moves editing focus title -> body -> text box -> title.
        hl = agent.one(HEADLINE_ROLE)["bounds"]
        w.click(int(hl["x"] + 24), int(hl["y"] + hl["height"] * 0.5))
        w.settle()
        assert focused_role() == HEADLINE_ROLE, focused_role()
        w.key("ctrl+enter")
        w.settle()
        assert focused_role() == BODY_ROLE, focused_role()
        w.text(" body")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "- item body"
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"

        w.key("ctrl+enter")
        w.settle()
        assert focused_role() == "slide.text_box", focused_role()
        w.text("notebox")
        w.settle()
        assert agent.one("slide.text_box")["text"] == "notebox"

        # 5. Ctrl+Shift+V (Paste as Plain Text) still works without clashing with Ctrl+Shift+P.
        w.control("clipboard PlainOK")
        w.key("ctrl+enter")
        w.settle()
        assert focused_role() == HEADLINE_ROLE, focused_role()
        w.text("!")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results!"
        w.key("ctrl+shift+v")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results!PlainOK", agent.one(HEADLINE_ROLE)["text"]

        # 6. Context menu shortcut labels (row menu Duplicate Slide shows Ctrl+D and
        # follows user keymap reload, while still duplicating the right-clicked slide).
        row2 = agent.elements(TITLE_ROLE)[1]
        w.right_click(*middle(row2))
        w.settle()
        dup_item = next(e for e in open_items(agent) if e["role"] == "outline.duplicate_slide")
        dup_ctrl = next(c for c in action("deck.duplicate_slide")["controls"] if c["id"] == dup_item["id"])
        assert dup_ctrl["shown"] == "Ctrl+D", dup_ctrl
        w.click(*middle(dup_item))
        w.settle()
        position(3, 4)
        assert agent.one(HEADLINE_ROLE)["text"] == "Next steps"

        keymap.write_text(json.dumps({"bindings": [
            {"keys": "primary-shift-d", "action": "deck.duplicate_slide"},
        ]}))
        await_state(lambda: action("deck.duplicate_slide")["keys"] == "Ctrl+Shift+D", "rebound duplicate shortcut")
        row1 = agent.elements(TITLE_ROLE)[0]
        w.right_click(*middle(row1))
        w.settle()
        dup_item2 = next(e for e in open_items(agent) if e["role"] == "outline.duplicate_slide")
        dup_ctrl2 = next(c for c in action("deck.duplicate_slide")["controls"] if c["id"] == dup_item2["id"])
        assert dup_ctrl2["shown"] == "Ctrl+Shift+D", dup_ctrl2
        w.key("escape")
        w.settle()
        assert w.quit() == 0
    finally:
        w.close()
    print("[dagda v0.11 keyboard] command palette, Go to slide, shortcut sheet, Alt-tap mnemonics & KeyTips, canvas Tab cycling, Ctrl+Enter text focus, Ctrl+Shift+V, and context menu shortcuts passed")


def check_text_box_context_menu(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Issue #43: text box and placeholder right-click menu with submenus, Edit Text, clipboard, and Delete."""
    w = Window(binary, sock, capture)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def actions_map() -> dict[str, dict]:
        return {a["name"]: a for a in raw("actions")["actions"]}

    def focused_role() -> str:
        path = raw("focus").get("path") or []
        return path[0]["role"] if path else ""

    def visible_menu_items() -> list[dict]:
        return sorted(
            (e for e in agent.elements() if e["role"].startswith("object.") and on_screen(e)),
            key=lambda e: (e["bounds"]["x"], e["bounds"]["y"]),
        )

    try:
        slide = agent.one(SLIDE_ROLE)["bounds"]
        x, y = slide["x"] + 90, slide["y"] + 210
        # Insert two independent text boxes so we can test targeting, ordering, clipboard, Edit Text, and Delete.
        command("insert.text_box")
        w.batch(f"down {x} {y}", f"move {x + 180} {y + 60}", f"up {x + 180} {y + 60}")
        w.settle()
        box1 = agent.elements("slide.text_box")[-1]
        w.click(*middle(box1))
        w.text("Hello")
        w.settle()

        command("insert.text_box")
        w.batch(f"down {x + 220} {y}", f"move {x + 400} {y + 60}", f"up {x + 400} {y + 60}")
        w.settle()
        box2 = agent.elements("slide.text_box")[-1]
        w.click(*middle(box2))
        w.text("Second")
        w.settle()

        # Clear text focus, then select box2 by its border (box2 is on top; clipboard is empty).
        w.click(slide["x"] + 20, slide["y"] + 20)
        w.settle()
        b2 = box2["bounds"]
        w.click(b2["x"] + b2["width"] * 0.5, b2["y"] + 1)
        w.settle()
        assert focused_role() == ""
        assert same_box(agent.one("box.frame")["canvas_bounds"], box2["canvas_bounds"])

        # 1. Right-click box2's border: verify exact order, disabled states, submenus, and shortcuts.
        w.right_click(b2["x"] + b2["width"] * 0.5, b2["y"] + 1)
        w.settle()
        items = visible_menu_items()
        assert [e["role"] for e in items] == [
            "object.cut", "object.copy", "object.paste", "object.edit_text",
            "object.bring_to_front_menu", "object.send_to_back_menu",
            "object.align_menu", "object.group", "object.ungroup", "object.fill_menu", "object.outline_menu", "object.size_position", "object.lock", "object.delete",
        ], [e["role"] for e in items]
        by_role = {e["role"]: e for e in items}
        assert by_role["object.cut"]["kind"] == "button"
        assert by_role["object.copy"]["kind"] == "button"
        assert by_role["object.paste"]["kind"] == "label"  # disabled: empty clipboard
        assert by_role["object.edit_text"]["kind"] == "button"
        assert by_role["object.bring_to_front_menu"]["kind"] == "label" and by_role["object.bring_to_front_menu"].get("submenu")
        assert by_role["object.send_to_back_menu"]["kind"] == "button" and by_role["object.send_to_back_menu"].get("submenu")
        assert by_role["object.align_menu"]["kind"] == "button" and by_role["object.align_menu"].get("submenu")
        assert by_role["object.fill_menu"]["kind"] == "label" and by_role["object.fill_menu"].get("submenu")
        assert by_role["object.outline_menu"]["kind"] == "label" and by_role["object.outline_menu"].get("submenu")
        assert by_role["object.delete"]["kind"] == "button"

        # Shortcuts shown on the selected text box's context menu items.
        acts = actions_map()
        for act_name, role, expected_key in (
            ("edit.cut", "object.cut", "Ctrl+X"),
            ("edit.copy", "object.copy", "Ctrl+C"),
            ("edit.paste", "object.paste", "Ctrl+V"),
            ("object.edit_text", "object.edit_text", "F2"),
            ("selection.delete", "object.delete", "Delete"),
        ):
            ctrl = next(c for c in acts[act_name]["controls"] if c["id"] == by_role[role]["id"])
            assert ctrl["shown"] == expected_key, (act_name, ctrl)
        w.key("escape")
        w.settle()

        # 2. With box2 still selected, right-click box1's border and run Align -> Center on Slide (submenu command).
        b1_before = next(e for e in agent.elements("slide.text_box") if e["id"] == box1["id"])
        b1 = b1_before["bounds"]
        w.right_click(b1["x"] + b1["width"] * 0.5, b1["y"] + 1)
        w.settle()
        align_row = next(e for e in visible_menu_items() if e["role"] == "object.align_menu")
        w.click(*middle(align_row))
        w.settle()
        center_item = next(e for e in visible_menu_items() if e["role"] == "object.center_on_slide")
        w.click(*middle(center_item))
        w.settle()
        b1_centered = next(e for e in agent.elements("slide.text_box") if e["id"] == box1["id"])
        assert b1_centered["bounds"]["x"] != b1_before["bounds"]["x"]
        assert abs((b1_centered["bounds"]["x"] + b1_centered["bounds"]["width"] / 2) - (slide["x"] + slide["width"] / 2)) < 2
        # Box1 became selected, and Ctrl+Z undoes Center on Slide in one step.
        assert same_box(agent.one("box.frame")["canvas_bounds"], b1_centered["canvas_bounds"])
        w.key("ctrl+z")
        w.settle()
        b1_undone = next(e for e in agent.elements("slide.text_box") if e["id"] == box1["id"])
        assert abs(b1_undone["bounds"]["x"] - b1_before["bounds"]["x"]) < 1

        # 3. Edit Text via context menu on box1 (while box2 is selected) puts caret at end and keeps box1 selected.
        w.click(b2["x"] + b2["width"] * 0.5, b2["y"] + 1)
        w.settle()
        w.right_click(b1["x"] + b1["width"] * 0.5, b1["y"] + 1)
        w.settle()
        edit_row = next(e for e in visible_menu_items() if e["role"] == "object.edit_text")
        w.click(*middle(edit_row))
        w.settle()
        assert focused_role() == "slide.text_box"
        assert same_box(agent.one("box.frame")["canvas_bounds"], b1_undone["canvas_bounds"])
        w.text(" world")
        w.settle()
        assert next(e for e in agent.elements("slide.text_box") if e["id"] == box1["id"])["text"] == "Hello world"

        # 4. Shift+F10 while border-selected on a placeholder opens its object menu; Cut and Delete are disabled.
        hl = agent.one(HEADLINE_ROLE)["bounds"]
        w.click(hl["x"] + 24, hl["y"] + 1)
        w.settle()
        assert focused_role() == ""
        w.key("shift+f10")
        w.settle()
        ph_items = {e["role"]: e for e in visible_menu_items()}
        assert ph_items["object.cut"]["kind"] == "label"
        assert ph_items["object.delete"]["kind"] == "label"
        assert ph_items["object.copy"]["kind"] == "button"
        assert ph_items["object.edit_text"]["kind"] == "button"
        w.key("escape")
        w.settle()

        # 5. Right-clicking a misspelled word inside a text box opens one combined
        # spelling + text menu (never the object menu).
        w.click(*middle(b1_undone))
        w.text(" teh")
        w.key("space")
        w.settle()
        b1_typo = next(e for e in agent.elements("slide.text_box") if e["id"] == box1["id"])
        w.right_click(b1_typo["bounds"]["x"] + 98, b1_typo["bounds"]["y"] + 12)
        w.settle()
        assert any(e["role"] == "spelling.suggestion" and on_screen(e) for e in agent.elements()), "expected spelling rows on misspelled word"
        assert any(e["role"] == "text.bold" and on_screen(e) for e in agent.elements()), "expected text items merged below spelling rows"
        assert not visible_menu_items()
        w.key("escape")
        w.settle()

        # 6. Leave text editing so right-clicking box1 opens its object menu: Copy -> Paste -> Delete (1 undo step each).
        w.click(b2["x"] + b2["width"] * 0.5, b2["y"] + 1)
        w.settle()
        assert focused_role() == ""
        w.right_click(b1["x"] + 2, b1["y"] + 1)
        w.settle()
        copy_row = next(e for e in visible_menu_items() if e["role"] == "object.copy")
        w.click(*middle(copy_row))
        w.settle()
        w.right_click(b1["x"] + 2, b1["y"] + 1)
        w.settle()
        paste_row = next(e for e in visible_menu_items() if e["role"] == "object.paste")
        assert paste_row["kind"] == "button"
        w.click(*middle(paste_row))
        w.settle()
        assert len(agent.elements("slide.text_box")) == 3
        pasted = agent.elements("slide.text_box")[-1]
        assert pasted["text"] == b1_typo["text"], (pasted["text"], b1_typo["text"])
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements("slide.text_box")) == 2
        w.key("ctrl+shift+z")
        w.settle()
        assert len(agent.elements("slide.text_box")) == 3

        # Delete the pasted text box via its right-click menu while box2 is selected.
        pasted = agent.elements("slide.text_box")[-1]
        w.click(b2["x"] + b2["width"] * 0.5, b2["y"] + 1)
        w.settle()
        pb = pasted["bounds"]
        w.right_click(pb["x"] + 2, pb["y"] + 1)
        w.settle()
        del_row = next(e for e in visible_menu_items() if e["role"] == "object.delete")
        w.click(*middle(del_row))
        w.settle()
        assert len(agent.elements("slide.text_box")) == 2
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements("slide.text_box")) == 3

        # 7. Driver invoke on a submenu command (Send to Back) targets box1 even when another box is selected.
        b1_menu_items = [e for e in agent.elements("object.send_to_back") if e["kind"] == "button"]
        assert b1_menu_items
        code, reply = agent.call("invoke", str(b1_menu_items[0]["id"]), "activate")
        assert code == 0 and reply.get("ok"), (code, reply)
        w.key("ctrl+z")
        w.settle()

        # 8. Rectangle gets the same menu, Edit Text included (it takes text), with Fill ▸ enabled.
        command("insert.rectangle")
        w.settle()
        rect = agent.one("shape.rectangle")
        w.right_click(*middle(rect))
        w.settle()
        rect_items = {e["role"]: e for e in visible_menu_items()}
        assert rect_items["object.edit_text"]["kind"] == "button"
        assert rect_items["object.fill_menu"]["kind"] == "button"
        assert rect_items["object.outline_menu"]["kind"] == "button"
        w.click(*middle(rect_items["object.fill_menu"]))
        w.settle()
        no_fill = next(e for e in visible_menu_items() if e["role"] == "object.fill" and e["text"] == "No Fill")
        w.click(*middle(no_fill))
        w.settle()
        w.key("ctrl+z")
        w.settle()

        assert w.quit() == 0
    finally:
        w.close()
    print("[object menu] text box, placeholder, and shape context menu (submenus, Edit Text, Copy/Paste, Delete, shortcuts, undo) passed")


def check_picture_context_menu(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Issue #44: picture right-click menu with Change Picture, Save as Picture, submenus, Fill Slide, Copy/Paste, and Delete."""
    fixtures = Path(__file__).resolve().parents[1] / "fixtures"
    png_path = fixtures / "shape-tile.png"
    jpg_path = fixtures / "shape-tile.jpg"
    png_bytes = png_path.read_bytes()
    jpg_bytes = jpg_path.read_bytes()

    doc = tmp / "picture-menu.vdeck"
    write_document(doc, [(1, 2, "")])
    choice = tmp / "picture-menu-choice"
    choice.write_text(str(png_path))
    w = Window(binary, sock, capture, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def actions_map() -> dict[str, dict]:
        return {a["name"]: a for a in raw("actions")["actions"]}

    def visible_menu_items() -> list[dict]:
        return sorted(
            (e for e in agent.elements() if e["role"].startswith("object.") and on_screen(e)),
            key=lambda e: (e["bounds"]["x"], e["bounds"]["y"]),
        )

    def set_rect(obj_id: int, x: int, y: int, width: int, height: int) -> None:
        code, edits = agent.call("edits", str(obj_id))
        assert code == 0, edits
        code, res = agent.call("commit", str(obj_id), "set_rect", str(edits["revision"]),
                               "rect", str(x), str(y), str(width), str(height))
        assert code == 0, res
        w.settle()

    try:
        command("slide.layout")
        command("layout.blank")
        command("insert.rectangle")
        rect = agent.one("shape.rectangle")
        rect_id = rect["id"]
        command("insert.picture")
        pic = agent.one("shape.picture")
        pic_id = pic["id"]

        # Place rect top-left and picture lower-right (not centered) so they don't overlap.
        # Picture was inserted second so it is at the top layer.
        set_rect(rect_id, 400_000, 400_000, 1_500_000, 1_000_000)
        set_rect(pic_id, 2_200_000, 1_600_000, 4_000_000, 2_000_000)
        slide = agent.one(SLIDE_ROLE)["bounds"]
        pic = agent.one("shape.picture")
        rect = agent.one("shape.rectangle")

        # Select rect so the picture is NOT selected (picture is at top layer).
        w.click(*middle(rect))
        w.settle()
        assert same_box(agent.one("box.frame")["canvas_bounds"], rect["canvas_bounds"])
        acts = actions_map()
        assert not acts["picture.change"]["enabled"]
        assert not acts["picture.save_as"]["enabled"]

        # 1. Right-click picture while rect is selected: verify exact 10 items, disabled states, submenus.
        w.right_click(*middle(pic))
        w.settle()
        items = visible_menu_items()
        assert [e["role"] for e in items] == [
            "object.cut", "object.copy", "object.paste",
            "object.change_picture", "object.save_as_picture",
            "object.bring_to_front_menu", "object.send_to_back_menu",
            "object.align_menu", "object.group", "object.ungroup", "object.crop", "object.fill_slide", "object.size_position", "object.alt_text", "object.lock", "object.delete",
        ], [e["role"] for e in items]
        by_role = {e["role"]: e for e in items}
        assert by_role["object.cut"]["kind"] == "button"
        assert by_role["object.copy"]["kind"] == "button"
        assert by_role["object.paste"]["kind"] == "label"  # empty object clipboard
        assert by_role["object.change_picture"]["kind"] == "button"
        assert by_role["object.save_as_picture"]["kind"] == "button"
        assert by_role["object.bring_to_front_menu"]["kind"] == "label" and by_role["object.bring_to_front_menu"].get("submenu")
        assert by_role["object.send_to_back_menu"]["kind"] == "button" and by_role["object.send_to_back_menu"].get("submenu")
        assert by_role["object.align_menu"]["kind"] == "button" and by_role["object.align_menu"].get("submenu")
        assert by_role["object.fill_slide"]["kind"] == "button"
        assert by_role["object.delete"]["kind"] == "button"
        w.key("escape")
        w.settle()

        # Select picture: shortcuts shown on context menu items and command palette actions enabled.
        w.click(*middle(pic))
        w.settle()
        acts = actions_map()
        assert acts["picture.change"]["enabled"]
        assert acts["picture.save_as"]["enabled"]
        w.right_click(*middle(pic))
        w.settle()
        by_role = {e["role"]: e for e in visible_menu_items()}
        for act_name, role, expected_key in (
            ("edit.cut", "object.cut", "Ctrl+X"),
            ("edit.copy", "object.copy", "Ctrl+C"),
            ("edit.paste", "object.paste", "Ctrl+V"),
            ("selection.delete", "object.delete", "Delete"),
        ):
            ctrl = next(c for c in acts[act_name]["controls"] if c["id"] == by_role[role]["id"])
            assert ctrl["shown"] == expected_key, (act_name, ctrl)
        w.key("escape")
        w.settle()

        # 2. Submenu command (Align -> Center on Slide) while rect is selected: selects picture and runs in 1 undo step.
        w.click(*middle(rect))
        w.settle()
        pic_before = agent.one("shape.picture")
        status_before = agent.status()
        w.right_click(*middle(pic_before))
        w.settle()
        align_row = next(e for e in visible_menu_items() if e["role"] == "object.align_menu")
        w.click(*middle(align_row))
        w.settle()
        center_item = next(e for e in visible_menu_items() if e["role"] == "object.center_on_slide")
        w.click(*middle(center_item))
        w.settle()
        pic_centered = agent.one("shape.picture")
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        assert same_box(agent.one("box.frame")["canvas_bounds"], pic_centered["canvas_bounds"])
        assert abs((pic_centered["bounds"]["x"] + pic_centered["bounds"]["width"] / 2) - (slide["x"] + slide["width"] / 2)) < 2
        w.key("ctrl+z")
        w.settle()
        assert abs(agent.one("shape.picture")["bounds"]["x"] - pic_before["bounds"]["x"]) < 1

        # Send to Back submenu command via right-click while rect is selected -> moves picture to bottom (Send to Back disabled).
        w.click(*middle(rect))
        w.settle()
        w.right_click(*middle(pic_before))
        w.settle()
        back_row = next(e for e in visible_menu_items() if e["role"] == "object.send_to_back_menu")
        w.click(*middle(back_row))
        w.settle()
        back_item = next(e for e in visible_menu_items() if e["role"] == "object.send_to_back")
        w.click(*middle(back_item))
        w.settle()
        order = [e["id"] for e in agent.elements() if e["role"] in ("shape.picture", "shape.rectangle")]
        assert order == [pic_id, rect_id], order
        w.right_click(*middle(pic_before))
        w.settle()
        by_role = {e["role"]: e for e in visible_menu_items()}
        assert by_role["object.bring_to_front_menu"]["kind"] == "button"
        assert by_role["object.send_to_back_menu"]["kind"] == "label"
        w.key("escape")
        w.settle()
        w.key("ctrl+z")
        w.settle()
        order = [e["id"] for e in agent.elements() if e["role"] in ("shape.picture", "shape.rectangle")]
        assert order == [rect_id, pic_id], order

        # 3. Save as Picture… (PNG) while rect is selected writes exact PNG bytes with .png extension and no deck edit.
        w.click(*middle(rect))
        w.settle()
        out_png_stem = tmp / "saved-picture-png"
        out_png = tmp / "saved-picture-png.png"
        choice.write_text(str(out_png_stem))
        status_before = agent.status()
        w.right_click(*middle(pic_before))
        w.settle()
        save_row = next(e for e in visible_menu_items() if e["role"] == "object.save_as_picture")
        w.click(*middle(save_row))
        await_state(lambda: out_png.exists() and out_png.stat().st_size == len(png_bytes), "saved PNG bytes")
        assert out_png.read_bytes() == png_bytes
        assert agent.status() == status_before

        # 4. Change Picture… rejects non-PNG/JPEG with message and leaves deck unchanged.
        bad_file = tmp / "not-a-picture.txt"
        bad_file.write_text("definitely not an image")
        choice.write_text(str(bad_file))
        w.right_click(*middle(pic_before))
        w.settle()
        change_row = next(e for e in visible_menu_items() if e["role"] == "object.change_picture")
        w.click(*middle(change_row))
        await_state(lambda: any("PNG or JPEG" in (e.get("text") or "") for e in agent.elements()), "invalid picture message")
        assert agent.status() == status_before

        # 5. Change Picture… with JPEG replaces image in place (same ID, fitted in frame, 1 undo step).
        w.click(*middle(rect))
        w.settle()
        choice.write_text(str(jpg_path))
        w.right_click(*middle(pic_before))
        w.settle()
        change_row = next(e for e in visible_menu_items() if e["role"] == "object.change_picture")
        w.click(*middle(change_row))
        await_state(lambda: agent.status() == (status_before[0] + 1, status_before[1] + 1), "change picture committed")
        pic_changed = agent.one("shape.picture")
        assert pic_changed["id"] == pic_id
        # Fitted inside the original frame.
        pb, cb = pic_before["bounds"], pic_changed["bounds"]
        assert cb["x"] >= pb["x"] - 1 and cb["y"] >= pb["y"] - 1
        assert cb["x"] + cb["width"] <= pb["x"] + pb["width"] + 1
        assert cb["y"] + cb["height"] <= pb["y"] + pb["height"] + 1

        # Save as Picture… now writes exact JPEG bytes with .jpg extension.
        out_jpg_stem = tmp / "saved-picture-jpg"
        out_jpg = tmp / "saved-picture-jpg.jpg"
        choice.write_text(str(out_jpg_stem))
        w.right_click(*middle(pic_changed))
        w.settle()
        save_row = next(e for e in visible_menu_items() if e["role"] == "object.save_as_picture")
        w.click(*middle(save_row))
        await_state(lambda: out_jpg.exists() and out_jpg.stat().st_size == len(jpg_bytes), "saved JPEG bytes")
        assert out_jpg.read_bytes() == jpg_bytes

        # Saving the deck drops the replaced PNG's bytes when nothing else uses them.
        w.key("ctrl+s")
        w.settle()
        saved_doc = doc.read_bytes()
        assert jpg_bytes in saved_doc and png_bytes not in saved_doc

        # Ctrl+Z undoes Change Picture in one step, restoring the PNG frame and bytes.
        w.key("ctrl+z")
        w.settle()
        pic_restored = agent.one("shape.picture")
        assert abs(pic_restored["bounds"]["width"] - pb["width"]) < 1
        assert abs(pic_restored["bounds"]["height"] - pb["height"]) < 1
        out_png2 = tmp / "saved-after-undo.png"
        choice.write_text(str(out_png2))
        w.right_click(*middle(pic_restored))
        w.settle()
        w.click(*middle(next(e for e in visible_menu_items() if e["role"] == "object.save_as_picture")))
        await_state(lambda: out_png2.exists() and out_png2.stat().st_size == len(png_bytes), "restored PNG bytes")
        assert out_png2.read_bytes() == png_bytes

        # 6. Fill Slide via picture context menu, undone in 1 step.
        status_before = agent.status()
        w.right_click(*middle(pic_restored))
        w.settle()
        w.click(*middle(next(e for e in visible_menu_items() if e["role"] == "object.fill_slide")))
        w.settle()
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        filled = agent.one("shape.picture")["bounds"]
        assert abs(filled["width"] - slide["width"]) < 2 and abs(filled["height"] - slide["height"]) < 2
        w.key("ctrl+z")
        w.settle()
        assert abs(agent.one("shape.picture")["bounds"]["width"] - pb["width"]) < 1

        # 7. Copy -> Paste -> Delete via picture context menu, each 1 undo step.
        pic_now = agent.one("shape.picture")
        w.right_click(*middle(pic_now))
        w.settle()
        w.click(*middle(next(e for e in visible_menu_items() if e["role"] == "object.copy")))
        w.settle()
        w.right_click(*middle(pic_now))
        w.settle()
        paste_row = next(e for e in visible_menu_items() if e["role"] == "object.paste")
        assert paste_row["kind"] == "button"
        status_before = agent.status()
        w.click(*middle(paste_row))
        w.settle()
        assert len(agent.elements("shape.picture")) == 2
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements("shape.picture")) == 1
        w.key("ctrl+shift+z")
        w.settle()
        assert len(agent.elements("shape.picture")) == 2

        # Delete the pasted picture via right-click while rect is selected.
        pasted = agent.elements("shape.picture")[-1]
        w.click(*middle(rect))
        w.settle()
        status_before = agent.status()
        w.right_click(*middle(pasted))
        w.settle()
        w.click(*middle(next(e for e in visible_menu_items() if e["role"] == "object.delete")))
        w.settle()
        assert len(agent.elements("shape.picture")) == 1
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements("shape.picture")) == 2

        assert w.quit() == 0
    finally:
        w.close()
    print("[picture menu] picture context menu (submenus, Change Picture, Save as Picture, Fill Slide, Copy/Paste, Delete, shortcuts, undo) passed")


def check_slide_context_menu(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    fixtures = Path(__file__).resolve().parent.parent / "fixtures"
    png_path = fixtures / "shape-tile.png"
    choice = tmp / "slide-menu-choice"
    choice.write_text(str(png_path))

    w = Window(binary, sock, capture_dir, save_as_file=choice)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def actions_map() -> dict[str, dict]:
        return {a["name"]: a for a in raw("actions")["actions"]}

    SLIDE_MENU_ROLES = {
        "canvas.paste", "canvas.select_all",
        "canvas.new_slide", "canvas.duplicate_slide", "canvas.delete_slide",
        "canvas.layout_menu", "canvas.reset_slide", "canvas.hide_slide", "canvas.format_background", "canvas.grid_guides_menu", "canvas.present",
    }

    def visible_slide_items() -> list[dict]:
        return sorted(
            (e for e in agent.elements() if e["role"] in SLIDE_MENU_ROLES and on_screen(e)),
            key=lambda e: (e["bounds"]["x"], e["bounds"]["y"]),
        )

    def visible_object_items() -> list[dict]:
        return sorted(
            (e for e in agent.elements() if e["role"].startswith("object.") and on_screen(e)),
            key=lambda e: (e["bounds"]["x"], e["bounds"]["y"]),
        )

    def set_rect(obj_id: int, x: int, y: int, width: int, height: int) -> None:
        code, edits = agent.call("edits", str(obj_id))
        assert code == 0, edits
        code, res = agent.call("commit", str(obj_id), "set_rect", str(edits["revision"]),
                               "rect", str(x), str(y), str(width), str(height))
        assert code == 0, res
        w.settle()

    try:
        # Prepare a Blank slide with a picture placed top-left so lower-right is empty slide space.
        command("slide.layout")
        command("layout.blank")
        command("insert.picture")
        pic = agent.one("shape.picture")
        pic_id = pic["id"]
        set_rect(pic_id, 400_000, 400_000, 2_800_000, 1_800_000)
        slide = agent.one(SLIDE_ROLE)["bounds"]
        pic = agent.one("shape.picture")
        empty_pt = (slide["x"] + slide["width"] * 0.85, slide["y"] + slide["height"] * 0.85)

        # 1. Right-click empty slide space: inspect exact 9 items, labels, enabled states, submenu, shortcuts.
        w.right_click(*empty_pt)
        w.settle()
        items = visible_slide_items()
        assert [e["role"] for e in items] == [
            "canvas.paste", "canvas.select_all",
            "canvas.new_slide", "canvas.duplicate_slide", "canvas.delete_slide",
            "canvas.layout_menu", "canvas.reset_slide", "canvas.hide_slide", "canvas.format_background", "canvas.grid_guides_menu", "canvas.present",
        ], [e["role"] for e in items]
        assert [e["text"] for e in items] == [
            "Paste", "Select All",
            "New Slide", "Duplicate Slide", "Delete Slide",
            "Layout", "Reset Slide", "Hide Slide", "Format Background…", "Grid and Guides", "Present from This Slide",
        ], [e["text"] for e in items]
        by_role = {e["role"]: e for e in items}
        assert by_role["canvas.paste"]["kind"] == "label"  # clipboard empty
        assert by_role["canvas.select_all"]["kind"] == "button"
        assert by_role["canvas.new_slide"]["kind"] == "button"
        assert by_role["canvas.duplicate_slide"]["kind"] == "button"
        assert by_role["canvas.delete_slide"]["kind"] == "button"
        assert by_role["canvas.layout_menu"]["kind"] == "button" and by_role["canvas.layout_menu"].get("submenu")
        assert by_role["canvas.reset_slide"]["kind"] == "button"
        assert by_role["canvas.hide_slide"]["kind"] == "button" and not by_role["canvas.hide_slide"].get("checked")
        assert by_role["canvas.present"]["kind"] == "button"
        acts = actions_map()
        for act_name, role, expected_key in (
            ("edit.paste", "canvas.paste", "Ctrl+V"),
            ("object.select_all", "canvas.select_all", "Ctrl+A"),
            ("deck.add_slide", "canvas.new_slide", "Ctrl+M"),
            ("deck.duplicate_slide", "canvas.duplicate_slide", "Ctrl+D"),
            ("view.present", "canvas.present", "Shift+F5"),
        ):
            ctrl = next(c for c in acts[act_name]["controls"] if c["id"] == by_role[role]["id"])
            assert ctrl["shown"] == expected_key, (act_name, ctrl)
        w.key("escape")
        w.settle()

        # Right-click on the picture still opens the picture menu, never the slide menu.
        w.right_click(*middle(pic))
        w.settle()
        assert any(e["role"] == "object.change_picture" for e in visible_object_items())
        assert not visible_slide_items()
        # Copy the picture via its menu so Paste becomes enabled on the slide menu.
        w.click(*middle(next(e for e in visible_object_items() if e["role"] == "object.copy")))
        w.settle()

        # 2. Paste via empty-slide right-click menu pastes the copied picture in 1 undo step.
        status_before = agent.status()
        w.right_click(*empty_pt)
        w.settle()
        paste_row = next(e for e in visible_slide_items() if e["role"] == "canvas.paste")
        assert paste_row["kind"] == "button"
        w.click(*middle(paste_row))
        w.settle()
        assert len(agent.elements("shape.picture")) == 2
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements("shape.picture")) == 1

        # 3. New Slide inserts after the current slide in 1 undo step.
        orig_titles = [e["id"] for e in agent.elements(TITLE_ROLE)]
        assert len(orig_titles) == 2
        status_before = agent.status()
        w.right_click(*empty_pt)
        w.settle()
        w.click(*middle(next(e for e in visible_slide_items() if e["role"] == "canvas.new_slide")))
        w.settle()
        after_titles = [e["id"] for e in agent.elements(TITLE_ROLE)]
        assert len(after_titles) == 3 and after_titles[0] == orig_titles[0] and after_titles[2] == orig_titles[1]
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert [e["id"] for e in agent.elements(TITLE_ROLE)] == orig_titles

        # 4. Layout ▸ submenu choice from empty-slide menu applies in 1 undo step.
        status_before = agent.status()
        w.right_click(*empty_pt)
        w.settle()
        layout_row = next(e for e in visible_slide_items() if e["role"] == "canvas.layout_menu")
        w.click(*middle(layout_row))
        w.settle()
        sec_item = agent.one("layout.section_header")
        assert on_screen(sec_item)
        w.click(*middle(sec_item))
        w.settle()
        assert agent.one("layout.section_header")["checked"]
        assert agent.any(HEADLINE_ROLE) and agent.any(BODY_ROLE)
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert agent.one("layout.blank")["checked"]

        # 5. Present from This Slide via empty-slide menu on slide 2 starts Present on slide 2 (not slide 1).
        slide1_row, slide2_row = agent.elements(TITLE_ROLE)
        w.click(*middle(slide2_row))
        w.settle()
        slide2_empty = (slide["x"] + slide["width"] * 0.96, slide["y"] + slide["height"] * 0.96)
        w.right_click(*slide2_empty)
        w.settle()
        w.click(*middle(next(e for e in visible_slide_items() if e["role"] == "canvas.present")))
        w.settle()
        assert agent.any("present.slide")
        assert agent.one("present.title")["text"] == "Next steps"
        w.key("escape")
        w.settle()
        assert not agent.any("present.slide")
        w.click(*middle(slide1_row))
        w.settle()

        # 6. Shift+F10 on the canvas (nothing selected) opens the slide menu.
        w.click(*empty_pt)
        w.settle()
        w.key("shift+f10")
        w.settle()
        assert [e["role"] for e in visible_slide_items()] == [
            "canvas.paste", "canvas.select_all",
            "canvas.new_slide", "canvas.duplicate_slide", "canvas.delete_slide",
            "canvas.layout_menu", "canvas.reset_slide", "canvas.hide_slide", "canvas.format_background", "canvas.grid_guides_menu", "canvas.present",
        ]
        w.key("escape")
        w.settle()
        assert not visible_slide_items()

        # 7. Shift+F10 with the picture selected opens the picture's context menu.
        pic_now = agent.one("shape.picture")
        w.click(*middle(pic_now))
        w.settle()
        assert same_box(agent.one("box.frame")["canvas_bounds"], pic_now["canvas_bounds"])
        w.key("shift+f10")
        w.settle()
        assert [e["role"] for e in visible_object_items()] == [
            "object.cut", "object.copy", "object.paste",
            "object.change_picture", "object.save_as_picture",
            "object.bring_to_front_menu", "object.send_to_back_menu",
            "object.align_menu", "object.group", "object.ungroup", "object.crop", "object.fill_slide", "object.size_position", "object.alt_text", "object.lock", "object.delete",
        ]
        assert not visible_slide_items()
        w.key("escape")
        w.settle()
        assert not visible_object_items()

        assert w.quit() == 0
    finally:
        w.close()
    print("[slide menu] empty-slide right-click menu (items, shortcuts, Paste, New Slide, Layout, Present, Shift+F10 canvas & picture) passed")


def check_text_editing_context_menu(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #46: text editing right-click menu (Cut/Copy/Paste/Paste Plain, Select All,
    Bold/Italic/Underline, Bullets/Indent, Font/Size/Text Color submenus, checked states,
    Shift+F10 / Menu key, title/notes item sets, and misspelled-word spelling menu)."""
    w = Window(binary, sock, capture_dir)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def actions_map() -> dict[str, dict]:
        return {a["name"]: a for a in raw("actions")["actions"]}

    def visible_text_items() -> list[dict]:
        return sorted(
            (e for e in agent.elements() if e["role"].startswith("text.") and on_screen(e)),
            key=lambda e: (e["bounds"]["x"], e["bounds"]["y"]),
        )

    def visible_spelling_items() -> list[dict]:
        return [e for e in agent.elements() if e["role"].startswith("spelling.") and on_screen(e)]

    BODY_ROLES = [
        "text.cut", "text.copy", "text.paste", "text.paste_plain", "text.select_all",
        "text.bold", "text.italic", "text.underline",
        "text.bullets", "text.increase_indent", "text.decrease_indent",
        "text.font_menu", "text.size_menu", "text.color_menu",
        "text.link", "text.open_link", "text.remove_link",
    ]
    PLAIN_FIELD_ROLES = [
        "text.cut", "text.copy", "text.paste", "text.paste_plain", "text.select_all",
        "text.bold", "text.italic", "text.underline",
        "text.font_menu", "text.size_menu", "text.color_menu",
        "text.link", "text.open_link", "text.remove_link",
    ]

    try:
        # 1. Focus slide body, type "Hello world", right-click inside body (no selection yet).
        body = agent.one(BODY_ROLE)
        body_pt = (body["bounds"]["x"] + 28, body["bounds"]["y"] + 18)
        w.click(*body_pt)
        w.text("Hello world")
        w.settle()

        w.right_click(*body_pt)
        w.settle()
        items = visible_text_items()
        assert [e["role"] for e in items] == BODY_ROLES, [e["role"] for e in items]
        assert [e["text"] for e in items] == [
            "Cut", "Copy", "Paste", "Paste as Plain Text", "Select All",
            "Bold", "Italic", "Underline",
            "Bullets", "Increase Indent", "Decrease Indent",
            "Font", "Size", "Text Color",
            "Link…", "Open Link", "Remove Link",
        ], [e["text"] for e in items]
        by_role = {e["role"]: e for e in items}
        assert by_role["text.cut"]["kind"] == "label"
        assert by_role["text.copy"]["kind"] == "label"
        assert by_role["text.paste"]["kind"] == "label"
        assert by_role["text.paste_plain"]["kind"] == "label"
        assert by_role["text.select_all"]["kind"] == "button"
        assert by_role["text.bold"]["kind"] == "button" and by_role["text.bold"].get("checked") is False
        assert by_role["text.italic"]["kind"] == "button" and by_role["text.italic"].get("checked") is False
        assert by_role["text.underline"]["kind"] == "button" and by_role["text.underline"].get("checked") is False
        assert by_role["text.bullets"]["kind"] == "button" and by_role["text.bullets"].get("checked") is False
        assert by_role["text.increase_indent"]["kind"] == "button"
        assert by_role["text.decrease_indent"]["kind"] == "label"
        assert by_role["text.font_menu"]["kind"] == "button" and by_role["text.font_menu"].get("submenu")
        assert by_role["text.size_menu"]["kind"] == "button" and by_role["text.size_menu"].get("submenu")
        assert by_role["text.color_menu"]["kind"] == "button" and by_role["text.color_menu"].get("submenu")

        # Verify shortcuts shown on mapped items.
        acts = actions_map()
        for act_name, role, expected_key in (
            ("edit.cut", "text.cut", "Ctrl+X"),
            ("edit.copy", "text.copy", "Ctrl+C"),
            ("edit.paste", "text.paste", "Ctrl+V"),
            ("edit.paste_plain", "text.paste_plain", "Ctrl+Shift+V"),
            ("object.select_all", "text.select_all", "Ctrl+A"),
            ("dagda.bold", "text.bold", "Ctrl+B"),
            ("dagda.italic", "text.italic", "Ctrl+I"),
            ("dagda.underline", "text.underline", "Ctrl+U"),
        ):
            ctrl = next(c for c in acts[act_name]["controls"] if c["id"] == by_role[role]["id"])
            assert ctrl["shown"] == expected_key, (act_name, ctrl)

        # 2. Select All from context menu, then right-click inside selection: selection stays intact.
        w.click(*middle(by_role["text.select_all"]))
        w.settle()
        w.right_click(*body_pt)
        w.settle()
        by_role = {e["role"]: e for e in visible_text_items()}
        assert by_role["text.cut"]["kind"] == "button"
        assert by_role["text.copy"]["kind"] == "button"

        # 3. Bold via context menu: 1 undo step, checked state becomes True, Ctrl+Z reverts.
        status_before = agent.status()
        w.click(*middle(by_role["text.bold"]))
        w.settle()
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        assert agent.one("toolbar.bold")["toggle"] == "on"
        # Shift+F10 with caret/selection in field opens text menu with Bold checked.
        w.key("shift+f10")
        w.settle()
        by_role = {e["role"]: e for e in visible_text_items()}
        assert by_role["text.bold"].get("checked") is True
        assert by_role["text.italic"].get("checked") is False
        w.key("escape")
        w.settle()
        w.key("ctrl+z")
        w.settle()
        assert agent.one("toolbar.bold")["toggle"] == "off"
        w.key("shift+f10")
        w.settle()
        assert next(e for e in visible_text_items() if e["role"] == "text.bold").get("checked") is False
        w.key("escape")
        w.settle()

        # 4. Cut & Paste via context menu (1 undo step each).
        w.key("ctrl+a")
        w.settle()
        status_before = agent.status()
        w.right_click(*body_pt)
        w.settle()
        w.click(*middle(next(e for e in visible_text_items() if e["role"] == "text.cut")))
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == ""
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)

        # Empty body: Select All disabled, Paste & Paste as Plain Text enabled.
        w.right_click(*body_pt)
        w.settle()
        by_role = {e["role"]: e for e in visible_text_items()}
        assert by_role["text.select_all"]["kind"] == "label"
        assert by_role["text.paste"]["kind"] == "button"
        assert by_role["text.paste_plain"]["kind"] == "button"
        status_before = agent.status()
        w.click(*middle(by_role["text.paste"]))
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "Hello world"
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)

        # 5. Bullets, Increase Indent, Decrease Indent via context menu (1 undo step each + checked state).
        status_before = agent.status()
        w.right_click(*body_pt)
        w.settle()
        w.click(*middle(next(e for e in visible_text_items() if e["role"] == "text.bullets")))
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "- Hello world"
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)

        w.right_click(*body_pt)
        w.settle()
        by_role = {e["role"]: e for e in visible_text_items()}
        assert by_role["text.bullets"].get("checked") is True
        w.click(*middle(by_role["text.increase_indent"]))
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "  - Hello world"

        w.right_click(*body_pt)
        w.settle()
        by_role = {e["role"]: e for e in visible_text_items()}
        assert by_role["text.decrease_indent"]["kind"] == "button"
        w.click(*middle(by_role["text.decrease_indent"]))
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "- Hello world"

        # 6. Font ▸ submenu applies to selection in 1 undo step and shows checked mark.
        w.key("ctrl+a")
        w.settle()
        status_before = agent.status()
        w.right_click(*body_pt)
        w.settle()
        font_row = next(e for e in visible_text_items() if e["role"] == "text.font_menu")
        w.click(*middle(font_row))
        w.settle()
        serif_item = next(e for e in visible_text_items() if e["role"] == "text.font" and e["text"] == "Liberation Serif")
        w.click(*middle(serif_item))
        w.settle()
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        assert agent.one("toolbar.font_family")["text"] == "Liberation Serif"
        w.key("ctrl+z")
        w.settle()

        # 7. Single-line title: omits Bullets and Indent (11 items); Shift+F10 and Menu key open it.
        hl = agent.one(HEADLINE_ROLE)["bounds"]
        w.click(hl["x"] + 24, hl["y"] + hl["height"] * 0.5)
        w.settle()
        for open_key in ("shift+f10", "menu"):
            w.key(open_key)
            w.settle()
            title_roles = [e["role"] for e in visible_text_items()]
            assert title_roles == PLAIN_FIELD_ROLES, (open_key, title_roles)
            w.key("escape")
            w.settle()

        # 8. Speaker notes: omits Bullets and Indent (11 items), supports formatting in 1 undo step.
        click_command(w, agent, agent.one(STATUS_NOTES_ROLE))
        notes = agent.one(NOTES_ROLE)
        w.click(*middle(notes))
        w.text("Speaker note")
        w.key("ctrl+a")
        w.settle()
        w.key("shift+f10")
        w.settle()
        notes_items = visible_text_items()
        assert [e["role"] for e in notes_items] == PLAIN_FIELD_ROLES, [e["role"] for e in notes_items]
        status_before = agent.status()
        w.click(*middle(next(e for e in notes_items if e["role"] == "text.bold")))
        w.settle()
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("shift+f10")
        w.settle()
        assert next(e for e in visible_text_items() if e["role"] == "text.bold").get("checked") is True
        w.key("escape")
        w.settle()

        # 9. Misspelled word in focused field (Dagda v0.14 #276): ONE combined
        # menu opens with spelling rows first, then a separator, then VisiDeck's
        # text items. Choosing Bold applies at the click; choosing a suggestion
        # fixes the word in one undo step.
        def visible_combined_rows() -> tuple[list[dict], list[dict]]:
            spell = sorted(visible_spelling_items(), key=lambda e: e["bounds"]["y"])
            text = sorted(visible_text_items(), key=lambda e: e["bounds"]["y"])
            return spell, text

        def expect_combined_menu(expected_text_roles: list[str], expected_fix: str) -> tuple[list[dict], list[dict]]:
            spell, text = visible_combined_rows()
            sroles = [e["role"] for e in spell]
            assert sroles and sroles[-2:] == ["spelling.ignore", "spelling.add"], sroles
            assert any(e["role"] == "spelling.suggestion" and e["text"] == expected_fix for e in spell), spell
            assert [e["role"] for e in text] == expected_text_roles, [e["role"] for e in text]
            # Separator between spelling.add and the first text item.
            add_b, cut_b = spell[-1]["bounds"], text[0]["bounds"]
            assert cut_b["y"] > add_b["y"] + add_b["height"], (add_b, cut_b)
            return spell, text

        def focused_role() -> str:
            path = raw("focus").get("path") or []
            return path[0]["role"] if path else ""

        body = agent.one(BODY_ROLE)
        body_pt = (body["bounds"]["x"] + 28, body["bounds"]["y"] + 18)
        w.click(*body_pt)
        w.key("ctrl+a")
        w.key("backspace")
        w.text("Recieve alpha")
        w.key("home")
        w.key("right")
        w.settle()
        # Shift+F10 opens combined menu below the caret (inside the field, not at its bottom edge).
        w.key("shift+f10")
        w.settle()
        spell, text = expect_combined_menu(BODY_ROLES, "Receive")
        assert spell[0]["bounds"]["y"] < body["bounds"]["y"] + body["bounds"]["height"], (spell[0]["bounds"], body["bounds"])
        w.key("escape")
        w.settle()

        # Right-click moves the caret from end of "Recieve alpha" into "Recieve"
        # and opens the combined menu; choosing Bold applies at the click.
        w.key("end")
        w.settle()
        w.right_click(*body_pt)
        w.settle()
        spell, text = expect_combined_menu(BODY_ROLES, "Receive")
        bold_row = next(e for e in text if e["role"] == "text.bold")
        assert bold_row.get("checked") is False
        w.click(*middle(bold_row))
        w.settle()
        assert agent.one("toolbar.bold")["toggle"] == "on"
        # Typing lands at the clicked caret (inside "Recieve", not at the end "alpha").
        w.text("!")
        w.settle()
        typed_body = agent.one(BODY_ROLE)["text"]
        assert typed_body.endswith(" alpha") and "!" in typed_body.split()[0], typed_body
        w.key("ctrl+z")
        await_state(lambda: agent.one(BODY_ROLE)["text"] == "Recieve alpha", "undo typed char at click")

        # Right-click misspelled word and choose the suggestion: fixes word in 1 undo step.
        status_before = agent.status()
        w.right_click(*body_pt)
        w.settle()
        spell, _ = expect_combined_menu(BODY_ROLES, "Receive")
        fix = next(e for e in spell if e["role"] == "spelling.suggestion" and e["text"] == "Receive")
        w.click(*middle(fix))
        await_state(lambda: agent.one(BODY_ROLE)["text"] == "Receive alpha", "misspelled word corrected")
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)

        # Right-clicking the corrected word opens the text menu alone (no spelling rows)
        # and moves the caret to the click.
        w.key("end")
        w.settle()
        w.right_click(*body_pt)
        w.settle()
        assert [e["role"] for e in visible_text_items()] == BODY_ROLES
        assert not visible_spelling_items()
        w.key("escape")
        w.settle()
        w.text("X")
        w.settle()
        moved_body = agent.one(BODY_ROLE)["text"]
        assert moved_body.endswith(" alpha") and "X" in moved_body.split()[0], moved_body
        w.key("ctrl+z")
        await_state(lambda: agent.one(BODY_ROLE)["text"] == "Receive alpha", "undo caret-move typing")

        # 10. Right-clicking TEXT of an unfocused placeholder (title) or independent text box
        # enters text editing with the caret at the click and shows the text menu (with spelling
        # rows on a misspelled word), NOT the object menu.
        hl_el = agent.one(HEADLINE_ROLE)
        hl_pt = (hl_el["bounds"]["x"] + 28, hl_el["bounds"]["y"] + hl_el["bounds"]["height"] * 0.5)
        w.click(*hl_pt)
        w.key("ctrl+a")
        w.text("Teh title")
        w.settle()
        # Insert an independent text box with a typo, then clear text focus by selecting slide bg.
        slide = agent.one(SLIDE_ROLE)["bounds"]
        click_command(w, agent, agent.one("insert.text_box"))
        bx, by = slide["x"] + 120, slide["y"] + 300
        w.batch(f"down {bx} {by}", f"move {bx + 220} {by + 60}", f"up {bx + 220} {by + 60}")
        w.settle()
        tbox = agent.elements("slide.text_box")[-1]
        w.click(*middle(tbox))
        w.text("Recieve box")
        w.settle()
        # Click slide background to leave text editing completely.
        w.click(slide["x"] + 16, slide["y"] + 16)
        w.settle()
        assert focused_role() == ""

        # Right-click misspelled word in unfocused title -> focuses title and opens combined menu.
        w.right_click(*hl_pt)
        w.settle()
        assert focused_role() == HEADLINE_ROLE
        assert not [e for e in agent.elements() if e["role"].startswith("object.") and on_screen(e)]
        spell, _ = expect_combined_menu(PLAIN_FIELD_ROLES, "The")
        w.click(*middle(next(e for e in spell if e["role"] == "spelling.suggestion" and e["text"] == "The")))
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "The title", "unfocused title spelling fix")

        # Right-click misspelled word in unfocused text box -> focuses text box and opens combined menu.
        tbox = agent.elements("slide.text_box")[-1]
        tbox_typo_pt = (tbox["bounds"]["x"] + 24, tbox["bounds"]["y"] + 14)
        w.right_click(*tbox_typo_pt)
        w.settle()
        assert focused_role() == "slide.text_box"
        assert not [e for e in agent.elements() if e["role"].startswith("object.") and on_screen(e)]
        spell, _ = expect_combined_menu(PLAIN_FIELD_ROLES, "Receive")
        w.click(*middle(next(e for e in spell if e["role"] == "spelling.suggestion" and e["text"] == "Receive")))
        await_state(lambda: agent.elements("slide.text_box")[-1]["text"] == "Receive box", "unfocused text box spelling fix")

        # Leave text editing, border-select that text box, and verify both right-clicking
        # its border and Shift+F10 still open the object menu (not the text menu).
        w.click(slide["x"] + 16, slide["y"] + 16)
        w.settle()
        tb = tbox["bounds"]
        w.click(tb["x"] + tb["width"] * 0.5, tb["y"] + 1)
        w.settle()
        assert focused_role() == ""
        w.right_click(tb["x"] + tb["width"] * 0.5, tb["y"] + 1)
        w.settle()
        assert any(e["role"] == "object.edit_text" and on_screen(e) for e in agent.elements())
        assert not visible_text_items()
        w.key("escape")
        w.settle()
        w.key("shift+f10")
        w.settle()
        assert any(e["role"] == "object.edit_text" and on_screen(e) for e in agent.elements())
        assert not visible_text_items()
        w.key("escape")
        w.settle()

        # 11. Speaker notes: unfocused right-click on misspelled word focuses notes and opens
        # combined spelling + text menu; choosing a suggestion fixes it; right-clicking corrected
        # text opens the text menu alone.
        notes = agent.one(NOTES_ROLE)
        notes_pt = (notes["bounds"]["x"] + 28, notes["bounds"]["y"] + 14)
        w.click(*notes_pt)
        w.key("ctrl+a")
        w.text("Recieve note")
        w.settle()
        # Move focus away to title, then right-click misspelled word in unfocused notes.
        w.click(*hl_pt)
        w.settle()
        assert focused_role() == HEADLINE_ROLE
        w.right_click(*notes_pt)
        w.settle()
        assert focused_role() == NOTES_ROLE
        spell, _ = expect_combined_menu(PLAIN_FIELD_ROLES, "Receive")
        w.click(*middle(next(e for e in spell if e["role"] == "spelling.suggestion" and e["text"] == "Receive")))
        await_state(lambda: agent.one(NOTES_ROLE)["text"] == "Receive note", "unfocused notes spelling fix")

        # 12. IME composition: Shift+F10, Menu, and right-clicking the composing field or another
        # document field open nothing and leave composition intact; after Escape cancels preedit,
        # Shift+F10 opens the text menu again.
        w.click(*hl_pt)
        w.settle()
        w.preedit("ka")
        w.settle()
        w.key("shift+f10")
        w.key("menu")
        w.settle()
        assert not visible_text_items() and not visible_spelling_items()
        w.right_click(*hl_pt)
        w.right_click(*body_pt)
        w.settle()
        assert not visible_text_items() and not visible_spelling_items()
        assert focused_role() == HEADLINE_ROLE
        w.key("escape")
        w.settle()
        w.key("shift+f10")
        w.settle()
        assert [e["role"] for e in visible_text_items()] == PLAIN_FIELD_ROLES
        w.key("escape")
        w.settle()

        assert w.quit() == 0
    finally:
        w.close()
    print("[text menu] text editing right-click menu (Cut/Paste, Select All, Bold checked+undo, Bullets/Indent, Font submenu, Shift+F10/Menu below caret, unfocused title/body/box/notes, merged spelling+text, border object menu, IME) passed")


def check_rail_and_sorter_context_menu(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Issue #47: full slide context menu on rail thumbnails and Slide Sorter tiles,
    whole-slide Cut/Copy/Paste, per-slide Layout submenu, disabled states, shortcuts, and Shift+F10."""
    choice = tmp / "rail-sorter-choice"
    w = Window(binary, sock, capture, save_as_file=choice)
    agent = Agent(client, sock)

    def raw(op, **kwargs):
        code, reply = agent.call("raw", json.dumps({"op": op, **kwargs}))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def actions_map() -> dict[str, dict]:
        return {a["name"]: a for a in raw("actions")["actions"]}

    def visible_row_items() -> list[dict]:
        return sorted(
            [e for e in agent.elements() if e["role"] in ROW_ROLES and on_screen(e)],
            key=lambda e: e["bounds"]["y"],
        )

    def visible_row_layout_items() -> list[dict]:
        roles = {"outline.layout." + name for name in (
            "title_content", "title_slide", "section_header", "blank", "title_only", "two_content", "comparison")}
        return sorted(
            [e for e in agent.elements() if e["role"] in roles and on_screen(e)],
            key=lambda e: e["bounds"]["y"],
        )

    try:
        # Prepare slide 1 with a rectangle and a PNG picture so slide Copy/Paste checks objects and pictures.
        command("insert.rectangle")
        assert agent.any("shape.rectangle")
        choice.write_text(str(Path(__file__).resolve().parents[1] / "fixtures" / "shape-tile.png"))
        command("insert.picture")
        assert agent.any("shape.picture")

        # 1. Rail thumbnail menu: full 12 items, shortcuts shown when rail is focused, and Shift+F10 opens it.
        slide1_row, slide2_row = agent.elements(TITLE_ROLE)
        w.click(*middle(slide1_row))
        w.settle()
        w.key("shift+f10")
        w.settle()
        items = visible_row_items()
        assert [(e["role"], e["text"]) for e in items] == list(zip(ROW_ROLES, ROW_TEXTS)), items
        by_role = {e["role"]: e for e in items}
        assert by_role["outline.cut_slide"]["kind"] == "button"
        assert by_role["outline.copy_slide"]["kind"] == "button"
        assert by_role["outline.paste_slide"]["kind"] == "label"  # empty slide clipboard
        assert by_role["outline.new_slide"]["kind"] == "button"
        assert by_role["outline.duplicate_slide"]["kind"] == "button"
        assert by_role["outline.delete_slide"]["kind"] == "button"
        assert by_role["outline.layout_menu"]["kind"] == "button" and by_role["outline.layout_menu"].get("submenu")
        assert by_role["outline.reset_slide"]["kind"] == "button"
        assert by_role["outline.hide_slide"]["kind"] == "button" and not by_role["outline.hide_slide"].get("checked")
        assert by_role["outline.move_up"]["kind"] == "label"  # first slide
        assert by_role["outline.move_down"]["kind"] == "button"
        assert by_role["outline.present"]["kind"] == "button"
        acts = actions_map()
        for act_name, role, expected_key in (
            ("edit.cut", "outline.cut_slide", "Ctrl+X"),
            ("edit.copy", "outline.copy_slide", "Ctrl+C"),
            ("edit.paste", "outline.paste_slide", "Ctrl+V"),
            ("deck.add_slide", "outline.new_slide", "Ctrl+M"),
            ("deck.duplicate_slide", "outline.duplicate_slide", "Ctrl+D"),
            ("view.present", "outline.present", "Shift+F5"),
        ):
            ctrl = next(c for c in acts[act_name]["controls"] if c["id"] == by_role[role]["id"])
            assert ctrl["shown"] == expected_key, (act_name, ctrl)
        w.key("escape")
        w.settle()
        assert not visible_row_items()

        # 2. Whole-slide Copy on slide 1 (while slide 2 is selected) selects slide 1; Paste on slide 2 inserts at index 2 with rectangle + picture in 1 undo step.
        w.click(*middle(slide2_row))
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Next steps"
        w.right_click(*middle(slide1_row))
        w.settle()
        w.click(*middle(next(e for e in visible_row_items() if e["role"] == "outline.copy_slide")))
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"

        status_before = agent.status()
        slide2_row = agent.elements(TITLE_ROLE)[1]
        w.right_click(*middle(slide2_row))
        w.settle()
        paste_item = next(e for e in visible_row_items() if e["role"] == "outline.paste_slide")
        assert paste_item["kind"] == "button"
        w.click(*middle(paste_item))
        w.settle()
        rows_after = agent.elements(TITLE_ROLE)
        assert len(rows_after) == 3
        assert [r["text"] for r in rows_after] == ["Quarterly results", "Next steps", "Quarterly results"]
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"
        assert agent.any("shape.rectangle") and agent.any("shape.picture")
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements(TITLE_ROLE)) == 2

        # 3. Cut Slide on slide 2 copies and removes it in 1 undo step, leaving a 1-slide deck where Cut, Delete Slide, Move Up and Move Down are disabled.
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        status_before = agent.status()
        w.right_click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        w.click(*middle(next(e for e in visible_row_items() if e["role"] == "outline.cut_slide")))
        w.settle()
        assert len(agent.elements(TITLE_ROLE)) == 1
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)

        w.right_click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        sole = {e["role"]: e for e in visible_row_items()}
        assert sole["outline.cut_slide"]["kind"] == "label"
        assert sole["outline.delete_slide"]["kind"] == "label"
        assert sole["outline.move_up"]["kind"] == "label"
        assert sole["outline.move_down"]["kind"] == "label"
        assert sole["outline.copy_slide"]["kind"] == "button"
        assert sole["outline.paste_slide"]["kind"] == "button"
        w.click(*middle(sole["outline.paste_slide"]))
        w.settle()
        assert [r["text"] for r in agent.elements(TITLE_ROLE)] == ["Quarterly results", "Next steps"]

        # 4. Layout submenu on non-selected slide 2 checks slide 2's layout, selects slide 2, and changes slide 2 in 1 undo step.
        w.click(*middle(agent.elements(TITLE_ROLE)[0]))
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"
        status_before = agent.status()
        w.right_click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        layout_row = next(e for e in visible_row_items() if e["role"] == "outline.layout_menu")
        w.click(*middle(layout_row))
        w.settle()
        sub = visible_row_layout_items()
        # The deck's own layouts, as Slide > Layout lists them.
        assert [e["text"] for e in sub] == ["Title and Content", "Title Slide", "Section Header", "Blank", "Title Only", "Two Content", "Comparison"], sub
        assert sub[0]["checked"] and not sub[1]["checked"], sub  # slide 2 is Title and Content
        w.click(*middle(sub[3]))  # Blank
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Next steps" or not agent.any(HEADLINE_ROLE)
        assert agent.one("layout.blank")["checked"]
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert agent.one("layout.title_content")["checked"]

        # 5. Slide Sorter: same 11-item menu on right-click and Shift+F10, Copy/Paste, Layout, and Present from This Slide.
        command("view.slide_sorter")
        assert agent.any("sorter.open")
        tiles = agent.elements(TITLE_ROLE)
        assert len(tiles) == 2

        # Shift+F10 on selected sorter tile opens the full menu with shortcuts.
        w.click(*middle(tiles[0]))
        w.settle()
        w.key("shift+f10")
        w.settle()
        s_items = visible_row_items()
        assert [(e["role"], e["text"]) for e in s_items] == list(zip(ROW_ROLES, ROW_TEXTS)), s_items
        s_by_role = {e["role"]: e for e in s_items}
        assert s_by_role["outline.move_up"]["kind"] == "label"
        assert s_by_role["outline.move_down"]["kind"] == "button"
        acts = actions_map()
        for act_name, role, expected_key in (
            ("edit.cut", "outline.cut_slide", "Ctrl+X"),
            ("edit.copy", "outline.copy_slide", "Ctrl+C"),
            ("edit.paste", "outline.paste_slide", "Ctrl+V"),
            ("deck.add_slide", "outline.new_slide", "Ctrl+M"),
            ("deck.duplicate_slide", "outline.duplicate_slide", "Ctrl+D"),
            ("view.present", "outline.present", "Shift+F5"),
        ):
            ctrl = next(c for c in acts[act_name]["controls"] if c["id"] == s_by_role[role]["id"])
            assert ctrl["shown"] == expected_key, (act_name, ctrl)
        w.key("escape")
        w.settle()

        # Right-click tile 1 -> Copy, then right-click tile 2 -> Paste inserts after tile 2 in 1 undo step.
        w.right_click(*middle(tiles[0]))
        w.settle()
        w.click(*middle(next(e for e in visible_row_items() if e["role"] == "outline.copy_slide")))
        w.settle()
        status_before = agent.status()
        w.right_click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        w.click(*middle(next(e for e in visible_row_items() if e["role"] == "outline.paste_slide")))
        w.settle()
        assert [t["text"] for t in agent.elements(TITLE_ROLE)] == ["Quarterly results", "Next steps", "Quarterly results"]
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()
        assert len(agent.elements(TITLE_ROLE)) == 2

        # Layout submenu on sorter tile 2 applies Section Header in 1 undo step.
        status_before = agent.status()
        w.right_click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        w.click(*middle(next(e for e in visible_row_items() if e["role"] == "outline.layout_menu")))
        w.settle()
        s_sub = visible_row_layout_items()
        assert [e["text"] for e in s_sub] == ["Title and Content", "Title Slide", "Section Header", "Blank", "Title Only", "Two Content", "Comparison"]
        w.click(*middle(s_sub[2]))  # Section Header
        w.settle()
        assert agent.one("layout.section_header")["checked"]
        assert agent.status() == (status_before[0] + 1, status_before[1] + 1)
        w.key("ctrl+z")
        w.settle()

        # Present from This Slide on sorter tile 2 starts Present on slide 2.
        w.right_click(*middle(agent.elements(TITLE_ROLE)[1]))
        w.settle()
        w.click(*middle(next(e for e in visible_row_items() if e["role"] == "outline.present")))
        w.settle()
        assert agent.any("present.slide")
        assert agent.one("present.title")["text"] == "Next steps"
        w.key("escape")
        w.settle()
        assert not agent.any("present.slide")

        assert w.quit() == 0
    finally:
        w.close()
    print("[rail & sorter menu] rail + sorter 11-item context menus, shortcuts, Shift+F10, Cut/Copy/Paste, Layout, Present, and disabled states passed")


def check_format_painter(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    w = Window(binary, sock, capture_dir)
    agent = Agent(client, sock)

    def toggle(name: str) -> str:
        return agent.one("toolbar." + name)["toggle"]

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def edit_shape(shape: dict, name: str, *arg: str) -> None:
        id_str = str(shape["id"])
        code, info = agent.call("edits", id_str)
        assert code == 0 and any(e["name"] == name for e in info["edits"]), info
        code, reply = agent.call("commit", id_str, name, str(info["revision"]), *arg)
        assert code == 0, reply
        w.settle()

    def perform(action_name: str) -> dict:
        code, reply = agent.call("raw", json.dumps({"op": "perform", "action": action_name}))
        assert code == 0, (action_name, reply)
        w.settle()
        return reply

    def cursor_at(x: float, y: float) -> str:
        w.control(f"hover {x:.1f} {y:.1f}")
        w.settle()
        code, reply = agent.call("raw", '{"op":"cursor"}')
        assert code == 0 and reply.get("ok"), reply
        return reply["shape"]

    try:
        # 1. Availability and keymap bindings: Format Painter starts disabled
        #    with no selection; Ctrl+Alt+C/V copy/paste formatting while
        #    Ctrl+Shift+V remains Paste as Plain Text.
        assert agent.one("edit.format_painter")["kind"] == "label"
        fp_btn = agent.one("toolbar.format_painter")
        assert fp_btn["kind"] == "button" and fp_btn.get("disabled") is True
        code, acts = agent.call("raw", json.dumps({"op": "actions"}))
        assert code == 0, acts
        by_name = {a["name"]: a for a in acts["actions"]}
        assert "edit.format_painter" in by_name
        assert by_name["edit.copy_format"]["keys"] == "Ctrl+Alt+C", by_name["edit.copy_format"]
        assert by_name["edit.paste_format"]["keys"] == "Ctrl+Alt+V", by_name["edit.paste_format"]
        assert by_name["edit.paste_plain"]["keys"] == "Ctrl+Shift+V", by_name["edit.paste_plain"]

        # 2. Text-to-text (single-shot via toolbar button + click a word + undo):
        #    Bold + Italic + Underline + Center + Bullet + Indent from line 1 to a word on line 2.
        body = agent.one(BODY_ROLE)
        w.click(*middle(body))
        w.text("Source item")
        w.key("return")
        w.text("Plain target")
        w.settle()
        # Move to line 1 and select "Source".
        w.key("up")
        w.key("home")
        w.key("shift+right", 6)
        w.key("ctrl+b")
        w.key("ctrl+i")
        w.key("ctrl+u")
        w.key("ctrl+e")
        command("format.bullets")
        command("format.increase_indent")
        w.settle()
        assert agent.one(BODY_ROLE)["text"] == "  - Source item\nPlain target"

        # Select "Source" and click Format Painter once.
        w.key("home")
        w.key("right", 4)
        w.key("shift+right", 6)
        w.settle()
        assert toggle("bold") == "on" and toggle("italic") == "on" and toggle("underline") == "on"
        assert toggle("align_center") == "on" and toggle("bullets") == "on"

        fp_btn = agent.one("toolbar.format_painter")
        assert not fp_btn.get("disabled", False)
        w.click(*middle(fp_btn))
        w.settle()
        assert toggle("format_painter") == "on"
        assert "Format Painter active" in agent.one("deck.save_status")["text"]

        # Armed (single-shot): tool cursor over slide canvas (background, headline, body),
        # normal cursors over toolbar, rail, notes, status bar, and open menus.
        command(TOGGLE_NOTES_ROLE)
        slide_b = agent.one(SLIDE_ROLE)["bounds"]
        slide_bg_pt = (slide_b["x"] + 6, slide_b["y"] + slide_b["height"] - 6)
        assert cursor_at(*slide_bg_pt) == "crosshair"
        assert cursor_at(*middle(agent.one(HEADLINE_ROLE))) == "crosshair"
        assert cursor_at(*middle(agent.one(BODY_ROLE))) == "crosshair"
        assert cursor_at(*middle(agent.one("toolbar.format_painter"))) == "default"
        assert cursor_at(*middle(agent.elements(TITLE_ROLE)[0])) == "default"
        assert cursor_at(*middle(agent.one("deck.save_status"))) == "default"
        assert cursor_at(*middle(agent.one(NOTES_ROLE))) == "text"
        open_menu(w, agent, "Edit")
        assert cursor_at(*slide_bg_pt) == "default"
        w.key("escape")
        w.settle()
        assert toggle("format_painter") == "on"
        assert cursor_at(*slide_bg_pt) == "crosshair"
        command(TOGGLE_NOTES_ROLE)

        # Click on the word "target" on line 2 (interior click, single-shot).
        body = agent.one(BODY_ROLE)
        bb = body["bounds"]
        rev, depth = agent.status()
        # Line 2 is below line 1; "target" sits near the center-right of line 2.
        w.click(bb["x"] + bb["width"] * 0.5, bb["y"] + 46)
        w.settle()
        assert toggle("format_painter") == "off"
        assert "Format Painter" not in agent.one("deck.save_status")["text"]
        assert cursor_at(*slide_bg_pt) == "default"
        assert cursor_at(*middle(agent.one(HEADLINE_ROLE))) == "text"
        assert agent.status() == (rev + 1, depth + 1), agent.status()
        assert agent.one(BODY_ROLE)["text"] == "  - Source item\n  - Plain target"

        # Verify line 2 received center + bullet + indent, and "target" got B/I/U while "Plain" stayed plain.
        w.key("end")
        w.key("shift+left", 6)
        w.settle()
        assert toggle("bold") == "on" and toggle("italic") == "on" and toggle("underline") == "on"
        assert toggle("align_center") == "on" and toggle("bullets") == "on"
        w.key("home")
        w.key("right", 4)
        w.key("shift+right", 5)
        w.settle()
        assert toggle("bold") == "off" and toggle("italic") == "off" and toggle("underline") == "off"

        # One undo reverts character formatting, alignment, and bullet/indent together.
        w.key("ctrl+z")
        w.settle()
        assert agent.status()[1] == depth
        assert agent.one(BODY_ROLE)["text"] == "  - Source item\nPlain target"

        # 2b. Sticky text-to-text drag-select + Escape after painting text:
        #     Copy from "Source" via quick double-click on Format Painter, drag-select
        #     the first part of the headline, verify sticky stays locked, then Escape cancels it.
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+home")
        w.key("right", 4)
        w.key("shift+right", 6)
        w.settle()
        w.double_click(*middle(agent.one("toolbar.format_painter")))
        w.settle()
        assert toggle("format_painter") == "on"
        assert "Format Painter locked" in agent.one("deck.save_status")["text"]
        hb = agent.one(HEADLINE_ROLE)["bounds"]
        y_mid = hb["y"] + hb["height"] * 0.5
        rev, depth = agent.status()
        w.control(f"down {hb['x'] + 10} {y_mid}")
        w.control(f"move {hb['x'] + 90} {y_mid}")
        w.control(f"up {hb['x'] + 90} {y_mid}")
        w.settle()
        assert agent.status() == (rev + 1, depth + 1)
        assert toggle("format_painter") == "on"
        assert "Format Painter locked" in agent.one("deck.save_status")["text"]
        # Escape cancels sticky Format Painter even right after painting text.
        w.key("escape")
        w.settle()
        assert toggle("format_painter") == "off"
        assert "Format Painter" not in agent.one("deck.save_status")["text"]
        # Undo the headline drag-select paint in one step.
        w.key("ctrl+z")
        w.settle()
        assert agent.status()[1] == depth

        # 3. Drag-select text-to-text in title using Format Painter + shortcut pair (Ctrl+Alt+C / Ctrl+Alt+V)
        #    + verify Ctrl+Shift+V (Paste as Plain Text) still works.
        w.click(*middle(agent.one(BODY_ROLE)))
        w.key("ctrl+home")
        w.key("right", 4)
        w.key("shift+right", 6)
        w.settle()
        # Copy Formatting via keyboard shortcut Ctrl+Alt+C.
        w.key("ctrl+alt+c")
        w.settle()
        assert toggle("format_painter") == "off"

        headline = agent.one(HEADLINE_ROLE)
        w.click(*middle(headline))
        w.key("home")
        w.key("shift+right", 9)
        w.settle()
        rev, depth = agent.status()
        w.key("ctrl+alt+v")
        w.settle()
        assert agent.status() == (rev + 1, depth + 1)
        # Title keeps text (no bullets added) and gets Bold + Italic + Underline + Center.
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"
        assert toggle("bold") == "on" and toggle("italic") == "on" and toggle("underline") == "on"
        assert toggle("align_center") == "on"

        # Paste as Plain Text (Ctrl+Shift+V) still pastes unformatted plain text cleanly.
        w.control("clipboard  Plain")
        w.key("end")
        w.settle()
        w.key("ctrl+shift+v")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results Plain"
        w.key("shift+left", 5)
        w.settle()
        assert toggle("bold") == "off" and toggle("italic") == "off" and toggle("underline") == "off"
        w.key("ctrl+z")
        w.key("ctrl+z")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results"

        # 4. Object-to-object + Sticky mode (double-click) + Escape + Undo.
        command("insert.rectangle")
        r1 = agent.elements("shape.rectangle")[-1]
        edit_shape(r1, "set_rect", "rect", "1000000", "3200000", "2200000", "1400000")
        edit_shape(r1, "set_fill", "text", "#e03040ff")
        edit_shape(r1, "set_outline", "text", "#102030ff")
        edit_shape(r1, "set_outline_width", "text", "45000")

        command("insert.rectangle")
        r2 = agent.elements("shape.rectangle")[-1]
        edit_shape(r2, "set_rect", "rect", "4200000", "3200000", "2200000", "1400000")
        edit_shape(r2, "set_fill", "text", "#20a050ff")

        command("insert.ellipse")
        el = agent.elements("shape.ellipse")[-1]
        edit_shape(el, "set_rect", "rect", "7400000", "3200000", "2200000", "1400000")
        edit_shape(el, "set_fill", "text", "#2060c0ff")

        # Refresh bounds and select r1.
        rects = agent.elements("shape.rectangle")
        r1 = next(x for x in rects if x["id"] == r1["id"])
        r2 = next(x for x in rects if x["id"] == r2["id"])
        el = agent.one("shape.ellipse")
        w.click(*middle(r1))
        w.settle()

        # Double-click Format Painter toolbar button -> sticky mode!
        w.double_click(*middle(agent.one("toolbar.format_painter")))
        w.settle()
        assert toggle("format_painter") == "on"
        assert "Format Painter locked" in agent.one("deck.save_status")["text"]
        assert cursor_at(*middle(r2)) == "crosshair"

        # Click r2 -> painted red fill in 1 undo step, stays locked.
        rev, depth = agent.status()
        w.click(*middle(r2))
        w.settle()
        assert agent.status() == (rev + 1, depth + 1)
        assert toggle("format_painter") == "on"
        assert "Format Painter locked" in agent.one("deck.save_status")["text"]
        assert cursor_at(*middle(el)) == "crosshair"
        assert w.screenshot("fp-r2").count(r2["bounds"], (224, 48, 64)) > 30

        # Click ellipse -> painted red fill in 1 undo step, stays locked.
        rev, depth = agent.status()
        w.click(*middle(el))
        w.settle()
        assert agent.status() == (rev + 1, depth + 1)
        assert toggle("format_painter") == "on"
        assert w.screenshot("fp-el").count(el["bounds"], (224, 48, 64)) > 30

        # Escape exits sticky mode and restores normal shape cursor.
        w.key("escape")
        w.settle()
        assert toggle("format_painter") == "off"
        assert "Format Painter" not in agent.one("deck.save_status")["text"]
        assert cursor_at(*middle(r2)) == "move"

        # Undo reverses ellipse, then r2, each in one step.
        w.key("ctrl+z")
        w.settle()
        assert w.screenshot("fp-undo-el").count(el["bounds"], (32, 96, 192)) > 30
        w.key("ctrl+z")
        w.settle()
        assert w.screenshot("fp-undo-r2").count(r2["bounds"], (32, 160, 80)) > 30

        # 5. Driver (.Driver) Copy Formatting / Paste Formatting in one undo step.
        w.click(*middle(r1))
        w.settle()
        perform("edit.copy_format")
        w.click(*middle(r2))
        w.settle()
        rev, depth = agent.status()
        perform("edit.paste_format")
        assert agent.status() == (rev + 1, depth + 1)
        assert w.screenshot("fp-driver-r2").count(r2["bounds"], (224, 48, 64)) > 30
        w.key("ctrl+z")
        w.settle()
        assert agent.status()[1] == depth
        assert w.screenshot("fp-driver-undo").count(r2["bounds"], (32, 160, 80)) > 30

        assert w.quit() == 0
    finally:
        w.close()
    print("[format painter] toolbar toggle, Edit menu, text-to-text, object-to-object, sticky double-click, Escape, Ctrl+Alt+C/V, Ctrl+Shift+V preserved, driver, and single-step undo passed")


def check_zoom_and_fit(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #9: Zoom In, Zoom Out, Fit Slide, Ctrl+wheel around pointer,
    refit on resize/toolbar/notes, scrollbars/panning, click-to-caret and
    object drag at 200% and 50%, right-click menus, and clean/export invariance."""
    doc = tmp / "zoom-test.vdeck"
    shutil.copyfile(FOUR_SLIDES, doc)
    choice = tmp / "zoom-export-choice"
    pptx_fit = tmp / "zoom-fit.pptx"
    pptx_200 = tmp / "zoom-200.pptx"
    pdf_fit = tmp / "zoom-fit.pdf"
    pdf_200 = tmp / "zoom-200.pdf"

    w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def raw(op: str, **fields):
        code, reply = agent.call("raw", json.dumps(dict(op=op, **fields)))
        assert code == 0 and reply.get("ok"), reply
        return reply

    def send_wheel(x: float, y: float, dx: float = 0.0, dy: float = 0.0, modifiers: str = "") -> None:
        fields = dict(kind="wheel", x=x, y=y, dx=dx, dy=dy)
        if modifiers:
            fields["modifiers"] = modifiers
        rep = raw("input", **fields)
        if rep.get("tracked"):
            seq = rep["seq"]
            deadline = time.monotonic() + 3.0
            while raw("about").get("input_done", 0) < seq:
                assert time.monotonic() < deadline, ("wheel input_done", seq)
                time.sleep(0.01)
        w.settle()

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def zoom_text() -> str:
        return agent.one("status.zoom")["text"]

    def zoom_pct() -> int:
        txt = zoom_text()
        assert txt.endswith("%"), txt
        return int(txt[:-1])

    def step_to_pct(target: int) -> None:
        for _ in range(16):
            cur = zoom_pct()
            if cur == target:
                return
            w.key("ctrl+equal" if cur < target else "ctrl+minus")
            w.settle()
        assert zoom_pct() == target, f"could not reach {target}%, at {zoom_text()}"

    def export_to(role: str, out: Path, done_msg: str) -> bytes:
        choice.write_text(str(out), encoding="utf-8")
        command(role)
        deadline = time.monotonic() + 5
        while agent.one("deck.save_status")["text"] != done_msg:
            assert time.monotonic() < deadline, agent.one("deck.save_status")
            time.sleep(0.01)
        return out.read_bytes()

    try:
        # 1. Verify named actions & shortcuts in driver actions table.
        actions = {a["name"]: a for a in raw("actions")["actions"]}
        for name in ("view.zoom_in", "view.zoom_out", "view.zoom_fit"):
            assert name in actions and actions[name]["enabled"], (name, actions.get(name))

        # 2. Export baseline at Fit while document is clean; record revision/undo baseline.
        rev0, depth0 = agent.status()
        assert agent.one("deck.save_status")["text"] == ""
        base_pptx = export_to("deck.export_pptx", pptx_fit, "Exported PowerPoint")
        base_pdf = export_to("deck.export_pdf", pdf_fit, "Exported PDF")
        fit_slide0 = agent.one(SLIDE_ROLE)["bounds"]
        fit_pct0 = zoom_pct()
        assert 60 <= fit_pct0 <= 110, fit_pct0

        # 3. Fit refits on window resize, toolbar hide/show, and notes toggle.
        w.control("resize 1600x900")
        w.settle()
        fit_large = agent.one(SLIDE_ROLE)["bounds"]
        assert fit_large["width"] > fit_slide0["width"] + 100, (fit_large, fit_slide0)
        assert zoom_pct() > fit_pct0, (zoom_pct(), fit_pct0)
        w.control("resize 1180x612")
        w.settle()
        fit_restored = agent.one(SLIDE_ROLE)["bounds"]
        assert abs(fit_restored["width"] - fit_slide0["width"]) < 1.0, (fit_restored, fit_slide0)
        assert zoom_pct() == fit_pct0

        command(TOGGLE_TOOLBAR_ROLE)
        no_tb_slide = agent.one(SLIDE_ROLE)["bounds"]
        assert no_tb_slide["width"] > fit_slide0["width"], (no_tb_slide, fit_slide0)
        command(TOGGLE_TOOLBAR_ROLE)

        command(TOGGLE_NOTES_ROLE)
        with_notes_slide = agent.one(SLIDE_ROLE)["bounds"]
        assert with_notes_slide["width"] < fit_slide0["width"], (with_notes_slide, fit_slide0)
        command(TOGGLE_NOTES_ROLE)
        assert abs(agent.one(SLIDE_ROLE)["bounds"]["width"] - fit_slide0["width"]) < 1.0

        # 4. Zoom via View menu, shortcuts, Ctrl+wheel, command palette, and status readout
        #    without dirtying the document or changing export bytes.
        command("view.zoom_in")
        assert zoom_pct() > fit_pct0
        command("view.zoom_out")
        assert zoom_pct() < 100
        command("view.zoom_fit")
        assert zoom_pct() == fit_pct0

        # Ctrl+wheel over slide zooms around pointer; over rail is ignored.
        rail_pt = middle(agent.elements(TITLE_ROLE)[0])
        w.control(f"zoom-wheel 3 {rail_pt[0]:.1f} {rail_pt[1]:.1f}")
        w.settle()
        assert zoom_pct() == fit_pct0
        slide_b = agent.one(SLIDE_ROLE)["bounds"]
        anchor = (slide_b["x"] + slide_b["width"] * 0.65, slide_b["y"] + slide_b["height"] * 0.35)
        w.control(f"zoom-wheel 4 {anchor[0]:.1f} {anchor[1]:.1f}")
        w.settle()
        assert zoom_pct() > fit_pct0
        w.key("ctrl+0")
        w.settle()
        assert zoom_pct() == fit_pct0

        # Command palette runs Zoom In and Fit Slide.
        w.key("ctrl+shift+p")
        w.text("Zoom In")
        w.key("enter")
        w.settle()
        assert zoom_pct() > fit_pct0
        w.click(*middle(agent.one("status.zoom")))
        w.settle()
        assert zoom_pct() == fit_pct0

        # Zoom to 200% and verify document is still clean and exports are byte-identical.
        step_to_pct(200)
        assert agent.status() == (rev0, depth0), agent.status()
        assert agent.one("deck.save_status")["text"] != "Unsaved changes"
        pptx_at_200 = export_to("deck.export_pptx", pptx_200, "Exported PowerPoint")
        pdf_at_200 = export_to("deck.export_pdf", pdf_200, "Exported PDF")
        assert pptx_at_200 == base_pptx, "zoom changed PPTX export bytes"
        assert pdf_at_200 == base_pdf, "zoom changed PDF export bytes"

        # 5. At 200%: slide is ~1920x1080, scrollbars appear and pan the slide.
        s200 = agent.one(SLIDE_ROLE)["bounds"]
        assert abs(s200["width"] - 1920.0) < 2.0 and abs(s200["height"] - 1080.0) < 2.0, s200
        assert agent.any("zoom.vthumb") and agent.any("zoom.hthumb")
        vthumb = agent.one("zoom.vthumb")["bounds"]
        vx, vy = vthumb["x"] + vthumb["width"] / 2, vthumb["y"] + vthumb["height"] / 2
        y_before_pan = s200["y"]
        w.batch(f"down {vx:.1f} {vy:.1f}", f"move {vx:.1f} {vy + 40:.1f}", f"up {vx:.1f} {vy + 40:.1f}")
        w.settle()
        y_after_pan = agent.one(SLIDE_ROLE)["bounds"]["y"]
        assert y_after_pan < y_before_pan - 20, (y_before_pan, y_after_pan)
        # Pan back up so headline is clearly visible.
        vthumb2 = agent.one("zoom.vthumb")["bounds"]
        vx2, vy2 = vthumb2["x"] + vthumb2["width"] / 2, vthumb2["y"] + vthumb2["height"] / 2
        w.batch(f"down {vx2:.1f} {vy2:.1f}", f"move {vx2:.1f} {vy2 - 80:.1f}", f"up {vx2:.1f} {vy2 - 80:.1f}")
        w.settle()

        # 5b. Wheel panning when zoomed past Fit (plain vertical, Shift horizontal,
        #     two-finger fractional, clamping, Ctrl+wheel zoom, and non-stage isolation).
        #     Center scrollbars first so both axes have pan headroom.
        vt_c = agent.one("zoom.vtrack")["bounds"]
        ht_c = agent.one("zoom.htrack")["bounds"]
        w.click(vt_c["x"] + vt_c["width"] / 2, vt_c["y"] + vt_c["height"] / 2)
        w.click(ht_c["x"] + ht_c["width"] / 2, ht_c["y"] + ht_c["height"] / 2)
        w.settle()
        stage_pt = (ht_c["x"] + ht_c["width"] * 0.5, vt_c["y"] + vt_c["height"] * 0.5)
        s0 = agent.one(SLIDE_ROLE)["bounds"]
        send_wheel(*stage_pt, dy=-2.0)
        s1 = agent.one(SLIDE_ROLE)["bounds"]
        assert s1["y"] < s0["y"] - 40 and abs(s1["x"] - s0["x"]) < 1.0, (s0, s1)
        send_wheel(*stage_pt, dy=-2.0, modifiers="shift")
        s2 = agent.one(SLIDE_ROLE)["bounds"]
        assert s2["x"] < s1["x"] - 40 and abs(s2["y"] - s1["y"]) < 1.0, (s1, s2)
        send_wheel(*stage_pt, dx=-0.5, dy=0.5)
        s3 = agent.one(SLIDE_ROLE)["bounds"]
        assert s3["x"] > s2["x"] + 10 and s3["y"] > s2["y"] + 10, (s2, s3)
        # Clamped like scrollbars on large wheel input.
        send_wheel(*stage_pt, dy=-200.0)
        s_bot = agent.one(SLIDE_ROLE)["bounds"]
        send_wheel(*stage_pt, dy=-10.0)
        assert abs(agent.one(SLIDE_ROLE)["bounds"]["y"] - s_bot["y"]) < 0.5
        # Wheel over rail, notes pane, and Selection Pane must not pan the canvas.
        command(TOGGLE_NOTES_ROLE)
        command("view.toggle_selection_pane")
        s_iso = agent.one(SLIDE_ROLE)["bounds"]
        rail_wpt = middle(agent.elements(TITLE_ROLE)[0])
        notes_wpt = middle(agent.one(NOTES_ROLE))
        sp_wpt = middle(agent.elements("selection_pane.row")[0])
        for pt in (rail_wpt, notes_wpt, sp_wpt):
            send_wheel(*pt, dy=2.0)
            send_wheel(*pt, dy=2.0, modifiers="shift")
        s_iso2 = agent.one(SLIDE_ROLE)["bounds"]
        assert abs(s_iso2["x"] - s_iso["x"]) < 0.5 and abs(s_iso2["y"] - s_iso["y"]) < 0.5, (s_iso, s_iso2)
        command("view.toggle_selection_pane")
        command(TOGGLE_NOTES_ROLE)
        # Primary+wheel still zooms rather than panning.
        pct_before_zoom = zoom_pct()
        send_wheel(*stage_pt, dy=2.0, modifiers="primary")
        assert zoom_pct() > pct_before_zoom, (pct_before_zoom, zoom_pct())
        # At Fit, plain wheel and Shift+wheel do nothing.
        w.key("ctrl+0")
        w.settle()
        s_fit = agent.one(SLIDE_ROLE)["bounds"]
        send_wheel(*middle(agent.one(SLIDE_ROLE)), dy=-2.0)
        send_wheel(*middle(agent.one(SLIDE_ROLE)), dy=-2.0, modifiers="shift")
        s_fit2 = agent.one(SLIDE_ROLE)["bounds"]
        assert abs(s_fit2["x"] - s_fit["x"]) < 0.5 and abs(s_fit2["y"] - s_fit["y"]) < 0.5, (s_fit, s_fit2)
        assert zoom_pct() == fit_pct0

        # Prepare deterministic headline text "WWWWWW" and insert a rectangle for 200% / 50% checks.
        w.key("ctrl+0")
        w.settle()
        hl_fit = agent.one(HEADLINE_ROLE)
        w.click(*middle(hl_fit))
        w.key("ctrl+a")
        w.text("WWWWWW")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "WWWWWW"
        command("insert.rectangle")
        rect_id = agent.one("shape.rectangle")["id"]

        def check_caret_and_drag_at(target_pct: int, marker: str, drag_dx: float, drag_dy: float) -> None:
            step_to_pct(target_pct)
            s = agent.one(SLIDE_ROLE)["bounds"]
            want_w = 960.0 * target_pct / 100.0
            assert abs(s["width"] - want_w) < 2.0, (target_pct, s)
            if target_pct > fit_pct0:
                # Pan top-left so headline is inside visible stage clip.
                if agent.any("zoom.vtrack"):
                    vt = agent.one("zoom.vtrack")["bounds"]
                    w.click(vt["x"] + vt["width"] / 2, vt["y"] + 4)
                if agent.any("zoom.htrack"):
                    ht = agent.one("zoom.htrack")["bounds"]
                    w.click(ht["x"] + 4, ht["y"] + ht["height"] / 2)
                w.settle()
            else:
                assert not agent.any("zoom.vthumb") and not agent.any("zoom.hthumb")

            # Click-to-caret and text selection in headline at target_pct.
            tree_hl = next(e for e in raw("tree")["elements"] if e["role"] == HEADLINE_ROLE)
            drawn = tree_hl["drawn"]
            assert drawn is not None and drawn["width"] > 20 and drawn["height"] > 10, tree_hl
            hl_b = tree_hl["bounds"]
            # Click past the first character and well before the far right of the box.
            text_before = tree_hl["text"]
            char_step = 24.0 * (target_pct / 100.0)
            click_x = min(drawn["x"] + drawn["width"] - 8, max(drawn["x"] + 8, hl_b["x"] + 16 * (target_pct / 100.0) + char_step * 2.2))
            click_y = drawn["y"] + drawn["height"] * 0.5
            w.click(click_x, click_y)
            w.text(marker)
            w.settle()
            text_after = agent.one(HEADLINE_ROLE)["text"]
            assert marker in text_after and text_after != text_before, (target_pct, text_before, text_after)
            pos = text_after.index(marker)
            assert 0 < pos < len(text_before), f"at {target_pct}% caret landed at edge {pos} in {text_after!r}"
            # Text selection: Shift+Left selects the marker we just typed and replaces it.
            w.key("shift+left")
            w.text("Z")
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == text_before[:pos] + "Z" + text_before[pos:], (target_pct, agent.one(HEADLINE_ROLE)["text"])
            w.key("ctrl+z", 2)
            w.settle()
            assert agent.one(HEADLINE_ROLE)["text"] == text_before

            # Center view for object drag (rectangle starts centered on slide).
            if target_pct > fit_pct0:
                if agent.any("zoom.vtrack"):
                    vt = agent.one("zoom.vtrack")["bounds"]
                    w.click(vt["x"] + vt["width"] / 2, vt["y"] + vt["height"] / 2)
                if agent.any("zoom.htrack"):
                    ht = agent.one("zoom.htrack")["bounds"]
                    w.click(ht["x"] + ht["width"] / 2, ht["y"] + ht["height"] / 2)
                w.settle()

            # Object drag at target_pct: drag rectangle and verify both window bounds and canvas_bounds move accurately.
            rect_before = next(e for e in raw("tree")["elements"] if e["id"] == rect_id)
            rb = rect_before["drawn"]
            assert rb is not None and rb["width"] > 10 and rb["height"] > 10, rect_before
            sx0, sy0 = rb["x"] + rb["width"] * 0.5, rb["y"] + rb["height"] * 0.5
            cb_before = rect_before["canvas_bounds"]
            # Alt drags freely, so the move is exactly the pointer's (#91).
            w.control("hold alt")
            w.batch(
                f"down {sx0:.1f} {sy0:.1f}",
                f"move {sx0 + drag_dx:.1f} {sy0 + drag_dy:.1f}",
                f"up {sx0 + drag_dx:.1f} {sy0 + drag_dy:.1f}",
            )
            w.control("release alt")
            w.settle()
            rect_after = next(e for e in raw("tree")["elements"] if e["id"] == rect_id)
            cb_after = rect_after["canvas_bounds"]
            z_scale = agent.one(SLIDE_ROLE)["bounds"]["width"] / agent.one(SLIDE_ROLE)["canvas_bounds"]["width"]
            want_cdx = drag_dx / z_scale
            want_cdy = drag_dy / z_scale
            assert abs((cb_after["x"] - cb_before["x"]) - want_cdx) < 2.0, (target_pct, cb_before, cb_after, want_cdx)
            assert abs((cb_after["y"] - cb_before["y"]) - want_cdy) < 2.0, (target_pct, cb_before, cb_after, want_cdy)
            assert agent.any("box.handle"), f"selection handles missing at {target_pct}%"

            # Nudging the selected rectangle works at target_pct.
            w.key("right")
            w.settle()
            cb_nudged = next(e for e in raw("tree")["elements"] if e["id"] == rect_id)["canvas_bounds"]
            assert cb_nudged["x"] > cb_after["x"], (target_pct, cb_after, cb_nudged)
            w.key("ctrl+z")
            w.settle()

            # Right-click context menu on the rectangle works at target_pct.
            rb2 = rect_after["drawn"]
            w.control(f"right-click {rb2['x'] + rb2['width'] * 0.5:.1f} {rb2['y'] + rb2['height'] * 0.5:.1f}")
            w.settle()
            assert any(e["role"].startswith("object.") and on_screen(e) for e in agent.elements()), f"context menu did not open at {target_pct}%"
            w.key("escape")
            w.settle()

            # Undo drag so rectangle stays centered for next level.
            w.key("ctrl+z")
            w.settle()

            # At 50% and Fit, marquee drag over the full slide selects objects cleanly and empty body keeps its dashed placeholder frame.
            if target_pct <= fit_pct0:
                s_box = agent.one(SLIDE_ROLE)["bounds"]
                w.batch(
                    f"down {s_box['x'] + 2:.1f} {s_box['y'] + 2:.1f}",
                    f"move {s_box['x'] + s_box['width'] - 2:.1f} {s_box['y'] + s_box['height'] - 2:.1f}",
                    f"up {s_box['x'] + s_box['width'] - 2:.1f} {s_box['y'] + s_box['height'] - 2:.1f}",
                )
                w.settle()
                assert len(agent.elements("box.frame")) >= 2, f"marquee selection failed at {target_pct}%"
                w.key("escape")
                w.settle()
            # Dashed placeholder frame for empty body is present on the slide when body is empty and unselected.
            if agent.one(BODY_ROLE)["text"] == "":
                frames = [e for e in raw("tree")["elements"] if e["kind"] == "frame" and e["role"] == ""]
                assert frames and any(f["drawn"] is not None for f in frames), f"dashed placeholder frame missing at {target_pct}%"

        check_caret_and_drag_at(200, "|", 60.0, 40.0)
        check_caret_and_drag_at(50, "!", 30.0, 15.0)

        # 6. Return to Fit via Ctrl+0 and verify click-to-caret and drag still work cleanly.
        w.key("ctrl+0")
        w.settle()
        assert zoom_pct() == fit_pct0
        assert not agent.any("zoom.vthumb") and not agent.any("zoom.hthumb")
        check_caret_and_drag_at(fit_pct0, "*", 40.0, 20.0)

        assert w.quit() == 0
    finally:
        w.close()
    print("[zoom] Zoom In/Out/Fit, Ctrl+wheel, refit on resize/toolbar/notes, scrollbars, click-to-caret and drag at 200%/50%/Fit, context menus, and clean/export invariance passed")


def check_selection_pane(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    w = Window(binary, sock, capture_dir)
    agent = Agent(client, sock)

    def raw(op: str, **fields) -> dict:
        code, reply = agent.call("raw", json.dumps({"op": op, **fields}))
        assert code == 0, (op, code, reply)
        assert isinstance(reply, dict) and reply.get("ok"), (op, reply)
        return reply

    def focused_path() -> list[dict]:
        return raw("focus").get("path") or []

    def focused_role() -> str:
        path = focused_path()
        return path[0]["role"] if path else ""

    def pane_rows() -> list[dict]:
        rows = agent.elements("selection_pane.row")
        rows.sort(key=lambda el: el["bounds"]["y"])
        return rows

    try:
        # 1. Closed by default; View > Selection Pane opens it and refits the slide without overlap.
        assert not agent.any("selection_pane.row")
        assert not agent.one("view.toggle_selection_pane").get("checked")
        closed_slide = agent.one(SLIDE_ROLE)["bounds"]

        click_command(w, agent, agent.one("view.toggle_selection_pane"))
        await_state(lambda: len(agent.elements("selection_pane.row")) == 2, "selection pane opened")
        assert agent.one("view.toggle_selection_pane").get("checked")
        open_slide = agent.one(SLIDE_ROLE)["bounds"]
        pane_div = agent.one("split.selection_pane")["bounds"]
        assert open_slide["width"] < closed_slide["width"], (open_slide, closed_slide)
        assert open_slide["x"] + open_slide["width"] <= pane_div["x"] + 1, (open_slide, pane_div)
        assert [r["text"] for r in pane_rows()] == ["Body", "Title"], pane_rows()

        # 2. Insert Rectangle, Ellipse, and a Text Box; verify front-to-back order & names.
        click_command(w, agent, agent.one("insert.rectangle"))
        await_state(lambda: len(pane_rows()) == 3, "rectangle in selection pane")
        click_command(w, agent, agent.one("insert.ellipse"))
        await_state(lambda: len(pane_rows()) == 4, "ellipse in selection pane")
        click_command(w, agent, agent.one("insert.text_box"))
        await_state(lambda: agent.any("insert.placement"), "placement active")
        slide_box = agent.one(SLIDE_ROLE)["bounds"]
        w.click(slide_box["x"] + slide_box["width"] * 0.25, slide_box["y"] + slide_box["height"] * 0.65)
        await_state(lambda: len(pane_rows()) == 5, "text box in selection pane")
        w.click(*middle(agent.one("slide.text_box")))
        await_state(lambda: focused_role() == "slide.text_box", "text box focused")
        w.text("Caption note")
        await_state(lambda: pane_rows()[0]["text"] == "Text Box 1: Caption note", "text box preview name")
        assert [r["text"] for r in pane_rows()] == [
            "Text Box 1: Caption note",
            "Ellipse 1",
            "Rectangle 1",
            "Body",
            "Title",
        ], [r["text"] for r in pane_rows()]

        # 3. Two-way selection sync: clicking in pane selects on canvas, and clicking on canvas syncs back.
        rect_row = next(r for r in pane_rows() if r["text"] == "Rectangle 1")
        w.click(*middle(rect_row))
        await_state(lambda: len(agent.elements("box.frame")) == 1, "rectangle selected from pane")
        rect_bounds = agent.one("shape.rectangle")["bounds"]
        frame_bounds = agent.one("box.frame")["bounds"]
        assert abs(frame_bounds["x"] - rect_bounds["x"]) < 3 and abs(frame_bounds["y"] - rect_bounds["y"]) < 3, (frame_bounds, rect_bounds)

        # Click Ellipse on canvas: frame moves to Ellipse.
        ell_bounds = agent.one("shape.ellipse")["bounds"]
        w.click(ell_bounds["x"] + ell_bounds["width"] * 0.5, ell_bounds["y"] + ell_bounds["height"] * 0.5)
        await_state(
            lambda: len(agent.elements("box.frame")) == 1
            and abs(agent.one("box.frame")["bounds"]["x"] - ell_bounds["x"]) < 3,
            "ellipse selected on canvas",
        )

        # 4. Tab reachability, arrow navigation, Enter selection, and keyboard multi-select.
        # Reverse Tab from the first thumbnail number avoids slide.body (where Tab indents bullets)
        # and reaches the Selection Pane list scope as one Tab stop.
        w.click(*middle(agent.elements("thumbnail.number")[0]))
        found_pane_focus = False
        for _ in range(15):
            w.key("shift+tab")
            w.settle()
            path = focused_path()
            if path and path[0]["role"] == "selection_pane.row":
                assert any(e.get("scope") and e.get("role") == "selection_pane.list" for e in path), path
                found_pane_focus = True
                break
        assert found_pane_focus, f"Shift+Tab never reached selection_pane.row: {focused_path()}"
        # One forward Tab leaves the entire list scope (proving it is a single Tab stop),
        # and Shift+Tab returns to it.
        w.key("tab")
        w.settle()
        assert focused_role() != "selection_pane.row", focused_path()
        w.key("shift+tab")
        w.settle()
        assert focused_role() == "selection_pane.row", focused_path()

        # Arrow keys move focus through rows inside the vertical .Toolbar scope; Enter selects.
        first_focus_id = focused_path()[0]["id"]
        w.key("down")
        w.settle()
        second_focus_id = focused_path()[0]["id"]
        assert second_focus_id != first_focus_id and focused_role() == "selection_pane.row"
        w.key("enter")
        await_state(lambda: len(agent.elements("box.frame")) == 1, "Enter selected row")

        # Shift+Down extends selection to a second object (multi-select).
        w.key("shift+down")
        await_state(lambda: len(agent.elements("box.frame")) >= 2, "Shift+Down multi-selected")

        # 5. Drag reorder in Selection Pane + 1-step Undo / Redo.
        _, depth_before = agent.status()
        rows_before = pane_rows()
        title_row = rows_before[-1]
        top_row = rows_before[0]
        assert title_row["text"] == "Title"
        tx, ty = middle(title_row)
        dx, dy = top_row["bounds"]["x"] + 20, top_row["bounds"]["y"] + 2
        w.control(f"down {tx:.2f} {ty:.2f}")
        w.control(f"move {dx:.2f} {dy:.2f}")
        await_state(lambda: agent.any("selection_pane.insertion"), "drag insertion marker")
        w.control(f"up {dx:.2f} {dy:.2f}")
        await_state(lambda: pane_rows()[0]["text"] == "Title", "drag reordered Title to front")
        _, depth_after = agent.status()
        assert depth_after == depth_before + 1, (depth_before, depth_after)

        w.key("ctrl+z")
        await_state(lambda: pane_rows()[-1]["text"] == "Title", "undo restored Title to back")
        w.key("ctrl+shift+z")
        await_state(lambda: pane_rows()[0]["text"] == "Title", "redo moved Title back to front")

        # 6. Move Down button & Alt+Up keyboard reorder with 1-step Undo.
        assert agent.one("selection_pane.move_up").get("disabled")
        assert not agent.one("selection_pane.move_down").get("disabled")
        _, depth_before = agent.status()
        w.click(*middle(agent.one("selection_pane.move_down")))
        await_state(lambda: pane_rows()[1]["text"] == "Title", "Move Down button moved Title to row 1")
        assert agent.status()[1] == depth_before + 1

        w.key("alt+up")
        await_state(lambda: pane_rows()[0]["text"] == "Title", "Alt+Up moved Title back to row 0")
        assert agent.status()[1] == depth_before + 2
        w.key("ctrl+z")
        await_state(lambda: pane_rows()[1]["text"] == "Title", "Undo reversed Alt+Up")

        # 7. Slide changes and driver/collaborator edits update the Selection Pane.
        thumbs = agent.elements("thumbnail.number")
        w.click(*middle(thumbs[1]))
        await_state(lambda: [r["text"] for r in pane_rows()] == ["Body", "Title"], "pane followed slide 2")
        w.click(*middle(thumbs[0]))
        await_state(lambda: len(pane_rows()) == 5, "pane followed back to slide 1")
        raw("perform", action="insert.line")
        await_state(lambda: pane_rows()[0]["text"] == "Line 1" and len(pane_rows()) == 6, "pane followed driver insert")

        # 8. Edit > Select > All and Select > Objects (also named actions in Command Palette).
        actions_map = {a["name"]: a for a in raw("actions")["actions"]}
        assert "object.select_all" in actions_map and actions_map["object.select_all"]["enabled"]
        assert "object.select_objects" in actions_map and actions_map["object.select_objects"]["enabled"]

        # Focus headline text field, then run Select > Objects via Edit > Select submenu -> leaves text edit & selects all 6 objects.
        hl = agent.one(HEADLINE_ROLE)["bounds"]
        w.click(hl["x"] + 16, hl["y"] + hl["height"] * 0.5)
        await_state(lambda: focused_role() == HEADLINE_ROLE, "headline text focused")
        open_menu(w, agent, "Edit")
        select_trigger = next(el for el in open_items(agent) if el["role"] == "edit.select")
        sx, sy = middle(select_trigger)
        w.control(f"hover {sx:.2f} {sy:.2f}")
        await_state(lambda: any(el["role"] == "edit.select_objects" and on_screen(el) for el in agent.elements()), "Select submenu opened")
        sel_all_item = agent.one("edit.select_all")
        sel_objs_item = agent.one("edit.select_objects")
        assert sel_all_item["text"] == "All" and sel_objs_item["text"] == "Objects"
        w.click(*middle(sel_objs_item))
        await_state(lambda: len(agent.elements("box.frame")) == 6 and focused_role() == "", "Select Objects left text and selected all 6")

        # Clear selection on slide background, then run Edit > Select > All -> selects all 6 objects.
        sb = agent.one(SLIDE_ROLE)["bounds"]
        w.click(sb["x"] + 6, sb["y"] + sb["height"] - 6)
        await_state(lambda: not agent.any("box.frame"), "selection cleared")
        open_menu(w, agent, "Edit")
        select_trigger = next(el for el in open_items(agent) if el["role"] == "edit.select")
        sx, sy = middle(select_trigger)
        w.control(f"hover {sx:.2f} {sy:.2f}")
        await_state(lambda: on_screen(agent.one("edit.select_all")), "Select submenu reopened")
        w.click(*middle(agent.one("edit.select_all")))
        await_state(lambda: len(agent.elements("box.frame")) == 6, "Select All selected all 6 objects")

        # 9. F6 / Shift+F6 cycle Canvas -> Notes -> Selection Pane (real Dagda focus on
        #    the list scope, remembering its row) -> Rail -> Canvas.
        click_command(w, agent, agent.one(TOGGLE_NOTES_ROLE))
        await_state(lambda: agent.any(NOTES_ROLE), "notes opened")
        sb = agent.one(SLIDE_ROLE)["bounds"]
        w.click(sb["x"] + 6, sb["y"] + sb["height"] - 6)
        await_state(lambda: focused_role() == "", "canvas active")
        w.key("f6")
        await_state(lambda: focused_role() == NOTES_ROLE, "F6 reached Notes")
        w.key("f6")
        await_state(lambda: focused_role() == "selection_pane.row", "F6 gave real Dagda focus to Selection Pane")
        path = focused_path()
        assert any(e.get("scope") and e.get("role") == "selection_pane.list" for e in path), path
        # Home jumps to the first row; Down moves focus inside the vertical .Toolbar scope.
        first_row_id = pane_rows()[0]["id"]
        w.key("home")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == first_row_id, "Home focused first row")
        w.key("down")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == pane_rows()[1]["id"], "Down moved real Dagda focus to row 1")
        remembered_id = focused_path()[0]["id"]
        w.key("enter")
        await_state(lambda: len(agent.elements("box.frame")) == 1, "F6 Selection Pane Down+Enter selected row")
        # Plain Space activates the focused row; Shift+Down extends multi-selection;
        # toggle_select / range_select actions act on the real Dagda-focused row.
        w.key("down")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == pane_rows()[2]["id"], "Down moved to row 2")
        second_row_id = focused_path()[0]["id"]
        w.key("space")
        await_state(lambda: len(agent.elements("box.frame")) == 1, "Space selected focused row")
        w.key("shift+down")
        await_state(lambda: len(agent.elements("box.frame")) == 2 and focused_path()[0]["id"] == pane_rows()[3]["id"], "Shift+Down extended selection and moved focus to row 3")
        w.key("down")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == pane_rows()[4]["id"], "Down moved to row 4")
        raw("perform", action="selection_pane.toggle_select")
        await_state(lambda: len(agent.elements("box.frame")) == 3, "toggle_select added focused row")
        w.key("up")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == pane_rows()[3]["id"], "Up moved back to row 3")
        raw("perform", action="selection_pane.range_select")
        await_state(lambda: len(agent.elements("box.frame")) == 2, "range_select applied to focused row")
        # Alt+Up reorders the focused row in one undo step, then Ctrl+Z restores it.
        names_before_alt = [r["text"] for r in pane_rows()]
        w.key("alt+up")
        await_state(lambda: [r["text"] for r in pane_rows()] != names_before_alt, "Alt+Up reordered focused row")
        w.key("ctrl+z")
        await_state(lambda: [r["text"] for r in pane_rows()] == names_before_alt, "Ctrl+Z restored row order")
        remembered_id = focused_path()[0]["id"]
        # Tab leaves the list in one stop (same model as Tab entry); Shift+Tab returns.
        w.key("tab")
        await_state(lambda: focused_role() != "selection_pane.row", "Tab left Selection Pane list scope")
        w.key("shift+tab")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == remembered_id, "Shift+Tab returned to remembered row")
        # F6 moves to Rail (blurs Selection Pane), Shift+F6 returns to the remembered row!
        w.key("f6")
        await_state(lambda: focused_role() == "", "F6 moved to Rail")
        w.key("shift+f6")
        await_state(lambda: focused_path() and focused_path()[0]["id"] == remembered_id, "Shift+F6 returned to Selection Pane remembered row")
        # Escape returns to Canvas; F6 -> Notes -> F6 -> Selection Pane -> F6 -> Rail -> Down switches slide.
        w.key("escape")
        await_state(lambda: focused_role() == "", "Escape left Selection Pane")
        w.key("f6")
        await_state(lambda: focused_role() == NOTES_ROLE, "F6 reached Notes again")
        w.key("f6")
        await_state(lambda: focused_role() == "selection_pane.row", "F6 reached Selection Pane again")
        w.key("f6")
        await_state(lambda: focused_role() == "", "F6 reached Rail again")
        w.key("down")
        await_state(lambda: [r["text"] for r in pane_rows()] == ["Body", "Title"], "F6 reached Rail and Down switched to slide 2")

        # Closing Selection Pane and Notes restores original slide width.
        click_command(w, agent, agent.one("view.toggle_selection_pane"))
        await_state(lambda: not agent.any("selection_pane.row"), "selection pane closed")
        assert not agent.one("view.toggle_selection_pane").get("checked")
        click_command(w, agent, agent.one(TOGGLE_NOTES_ROLE))
        await_state(lambda: not agent.any(NOTES_ROLE), "notes closed")
        assert abs(agent.one(SLIDE_ROLE)["bounds"]["width"] - closed_slide["width"]) < 2
        print("[selection pane] View toggle, slide refit, layer listing, two-way selection, Tab/F6/arrow/multi-select, drag & Alt+Up/Down reorder with undo, slide/driver sync, and Edit > Select > All/Objects passed")
    finally:
        w.close()


def check_selection_pane_tree(binary: Path, capture: Path, tmp: Path) -> None:
    """Drive real focus, disclosure, search and row lock in both appearances."""
    row = "selection_pane.row"
    lock = "selection_pane.lock"
    search = "selection_pane.search"
    for scheme in ("light", "dark"):
        config = tmp / f"pane-tree-{scheme}"
        settings = config / "visideck"
        settings.mkdir(parents=True)
        (settings / "appearance.txt").write_text(scheme + "\n")
        script = config / "pane.json"
        steps = [
            {"key": "alt+i"}, {"key": "r"}, {"expect": {"role": "shape.rectangle"}},
            {"key": "primary+a"}, {"key": "primary+g"},
            {"key": "alt+v"}, {"key": "e"}, {"expect": {"role": row, "text": "Group 1"}},
            {"click": {"role": row, "text": "Group 1"}}, {"key": "left"},
            {"expect": {"role": row, "text": "Rectangle 1", "missing": True}},
            {"key": "primary+f"}, {"text": "rEcT"},
            {"expect": {"role": search, "text": "rEcT"}},
            {"expect": {"role": row, "text": "Group 1"}},
            {"expect": {"role": row, "text": "Rectangle 1"}},
            {"expect": {"role": row, "text": "Title", "missing": True}},
            {"expect": {"role": "find.query", "missing": True}},
            {"snap": str(capture / f"selection-pane-search-{scheme}.png")},
            {"key": "escape"}, {"expect": {"role": search, "text": ""}},
            {"expect": {"role": row, "text": "Rectangle 1", "missing": True}},
            {"key": "enter"}, {"key": "right"},
            {"expect": {"role": row, "text": "Rectangle 1"}},
            {"key": "right"}, {"key": "primary+shift+l"},
            {"expect": {"role": lock, "text": "Unlock"}},
            {"key": "enter"}, {"expect": {"role": "box.lock"}},
            {"expect": {"role": row, "text": "Rectangle 1",
                        "tooltip": {"text": "Rectangle 1, level 2, locked, visible"}}},
            {"expect": {"role": row, "text": "Group 1",
                        "tooltip": {"text": "Group 1, level 1, expanded, unlocked, visible"}}},
            {"snap": str(capture / f"selection-pane-tree-{scheme}.png")},
            {"click": {"role": lock, "text": "Unlock"}},
            {"expect": {"role": "box.lock", "missing": True}},
            {"key": "primary+z"}, {"expect": {"role": "box.lock"}},
            {"click": {"role": "selection_pane.disclosure"}},
            {"expect": {"role": row, "text": "Rectangle 1", "missing": True}},
            {"key": "escape"}, {"key": "primary+f"}, {"expect": {"role": "find.query"}},
        ]
        script.write_text(json.dumps(steps))
        subprocess.run([binary, "--script", script], check=True, timeout=30,
                       env={**os.environ, "XDG_CONFIG_HOME": str(config),
                            "XDG_STATE_HOME": str(config / "state"), OMARCHY_STATE_ENV: ""})


def check_selection_pane_names(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #55: the Selection Pane renames objects in place (double-click,
    F2; Enter keeps, Escape cancels) and hides and shows them (each row's
    button, Ctrl+Shift+H, Show All / Hide All), one undo step each. A hidden
    object stays listed but is not drawn, clicked, selected by Select All,
    presented or exported to PDF; PPTX keeps its name and hidden="1" and
    reads them back; an agent renames and hides through the edit bridge."""
    doc = tmp / "names.vdeck"
    write_document(doc, [(1, 2, "Names")])
    choice = tmp / "names-choice"
    w = Window(binary, sock, capture_dir, doc, save_as_file=choice)
    agent = Agent(client, sock)

    def raw(op: str, **fields) -> dict:
        code, reply = agent.call("raw", json.dumps({"op": op, **fields}))
        assert code == 0, (op, code, reply)
        assert isinstance(reply, dict) and reply.get("ok"), (op, reply)
        return reply

    def focused_role() -> str:
        path = raw("focus").get("path") or []
        return path[0]["role"] if path else ""

    def pane_rows() -> list[dict]:
        rows = agent.elements("selection_pane.row")
        rows.sort(key=lambda el: el["bounds"]["y"])
        return rows

    def row_texts() -> list[str]:
        return [r["text"] for r in pane_rows()]

    def eye_for(row_text: str) -> dict:
        row = next(r for r in pane_rows() if r["text"] == row_text)
        eyes = [e for e in agent.elements("selection_pane.visibility") if abs(e["bounds"]["y"] - row["bounds"]["y"]) < 2]
        assert len(eyes) == 1, (row, eyes)
        return eyes[0]

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    try:
        command("view.toggle_selection_pane")
        await_state(lambda: len(pane_rows()) == 2, "selection pane opened")
        command("insert.rectangle")
        await_state(lambda: row_texts()[0] == "Rectangle 1", "rectangle listed by its default name")
        command("insert.text_box")
        await_state(lambda: agent.any("insert.placement"), "placement active")
        sheet = agent.one(SLIDE_ROLE)["bounds"]
        w.click(sheet["x"] + sheet["width"] * 0.25, sheet["y"] + sheet["height"] * 0.7)
        await_state(lambda: len(pane_rows()) == 4, "text box listed")
        w.click(*middle(agent.one("slide.text_box")))
        await_state(lambda: focused_role() == "slide.text_box", "text box focused")
        w.text("Secret cue")
        await_state(lambda: row_texts()[0] == "Text Box 1: Secret cue", "text box preview name")
        w.key("escape")
        w.key("escape")
        w.settle()
        rect_bounds = agent.one("shape.rectangle")["bounds"]

        # 1. Double-click renames in place: the row becomes a field holding
        #    the name, all selected; typing replaces it and Enter keeps it.
        rev, depth = agent.status()
        w.double_click(*middle(next(r for r in pane_rows() if r["text"] == "Rectangle 1")))
        await_state(lambda: focused_role() == "selection_pane.rename_field", "double-click started a rename")
        assert agent.one("selection_pane.rename_field")["text"] == "Rectangle 1"
        w.text("Logo")
        w.settle()
        assert agent.status() == (rev, depth), "typing a name records nothing until Enter"
        w.key("enter")
        await_state(lambda: "Logo" in row_texts() and not agent.any("selection_pane.rename_field"), "Enter kept the name")
        assert agent.status()[1] == depth + 1, "a rename is one undo step"
        await_state(lambda: focused_role() == "selection_pane.row", "the renamed row has keyboard focus")

        # 2. F2 renames the focused row; Escape cancels.
        w.key("f2")
        await_state(lambda: focused_role() == "selection_pane.rename_field", "F2 started a rename")
        w.text("Backdrop")
        w.key("escape")
        await_state(lambda: not agent.any("selection_pane.rename_field"), "Escape ended the rename")
        assert "Logo" in row_texts() and "Backdrop" not in row_texts(), row_texts()
        assert agent.status()[1] == depth + 1, "a cancelled rename records nothing"

        # Undo and redo the rename.
        w.key("ctrl+z")
        await_state(lambda: "Rectangle 1" in row_texts(), "undo restored the default name")
        w.key("ctrl+shift+z")
        await_state(lambda: "Logo" in row_texts(), "redo renamed it again")

        # 3. The row's Hide button hides the rectangle in one step: the canvas
        #    and the thumbnail stop drawing it; the row stays, dimmed.
        assert agent.any("thumbnail.rectangle"), "the rectangle is in the thumbnail before it is hidden"
        before = w.screenshot("names-shown")
        eye = eye_for("Logo")
        assert eye["text"] == "Hide", eye
        _, depth = agent.status()
        w.click(*middle(eye))
        await_state(lambda: not agent.any("shape.rectangle"), "hidden rectangle is not drawn")
        assert agent.status()[1] == depth + 1
        assert not agent.any("thumbnail.rectangle"), "hidden rectangle is not in the thumbnail"
        assert "Logo" in row_texts() and eye_for("Logo")["text"] == "Show"
        after = w.screenshot("names-hidden")
        changed = sum(a != b for (_, _, a), (_, _, b) in zip(before.pixels(rect_bounds, inset=2), after.pixels(rect_bounds, inset=2)))
        assert changed > 50, f"the hidden rectangle is still painted ({after.path})"

        # A click where it was does not select it; Select All skips it.
        w.click(rect_bounds["x"] + rect_bounds["width"] / 2, rect_bounds["y"] + rect_bounds["height"] / 2)
        w.settle()
        for frame in agent.any("box.frame"):
            assert not same_box(frame["bounds"], rect_bounds), frame
        sb = agent.one(SLIDE_ROLE)["bounds"]
        w.click(sb["x"] + 6, sb["y"] + sb["height"] - 6)
        w.key("ctrl+a")
        await_state(lambda: len(agent.elements("box.frame")) == 3, "Select All selected the three shown objects")
        # The pane still selects it.
        w.click(*middle(next(r for r in pane_rows() if r["text"] == "Logo")))
        await_state(lambda: len(agent.elements("box.frame")) == 1, "the hidden rectangle selected from the pane")

        # 4. Ctrl+Shift+H hides the selected text box too; Present shows neither.
        w.click(*middle(next(r for r in pane_rows() if r["text"].startswith("Text Box 1"))))
        await_state(lambda: len(agent.elements("box.frame")) == 1, "text box selected")
        w.key("ctrl+shift+h")
        await_state(lambda: not agent.any("slide.text_box"), "Ctrl+Shift+H hid the text box")
        w.key("f5")
        w.settle()
        assert agent.any(PRESENT_TITLE_ROLE)
        assert not agent.any("shape.rectangle") and not agent.any("present.text_box"), "Present drew a hidden object"
        w.key("escape")
        w.settle()

        # 5. PDF leaves hidden objects out; PPTX names them and marks them hidden.
        pdf = tmp / "names.pdf"
        choice.write_text(str(pdf))
        command("deck.export_pdf")
        text = subprocess.check_output(["pdftotext", str(pdf), "-"], text=True)
        assert "Names" in text and "Secret cue" not in text, text
        pptx = tmp / "names.pptx"
        choice.write_text(str(pptx))
        command("deck.export_pptx")
        with zipfile.ZipFile(pptx) as ppt:
            slide_xml = ppt.read("ppt/slides/slide1.xml").decode()
        assert 'name="Logo" hidden="1"' in slide_xml, slide_xml
        assert slide_xml.count('hidden="1"') == 2, slide_xml

        # 6. An agent renames and hides the body through the edit bridge.
        body_id = agent.one(BODY_ROLE)["id"]
        code, edits = agent.call("edits", str(body_id))
        assert code == 0, edits
        for name in ("set_object_name", "set_object_hidden"):
            assert {"name": name, "argument": "text"} in edits["edits"], edits
        _, depth = agent.status()
        code, reply = agent.call("commit", str(body_id), "set_object_name", str(edits["revision"]), "text", "Agenda")
        assert code == 0, reply
        await_state(lambda: "Agenda" in row_texts(), "agent rename listed")
        code, reply = agent.call("commit", str(body_id), "set_object_hidden", str(agent.revision(body_id)), "text", "true")
        assert code == 0, reply
        await_state(lambda: not agent.any(BODY_ROLE), "agent hid the body")
        assert agent.status()[1] == depth + 2, "each agent edit is one undo step"

        # 7. Show All shows all three in one step; Hide All hides all four; undo.
        _, depth = agent.status()
        command("selection_pane.show_all")
        await_state(lambda: agent.any("shape.rectangle") and agent.any("slide.text_box") and agent.any(BODY_ROLE), "Show All showed them")
        assert agent.status()[1] == depth + 1
        assert agent.one("selection_pane.show_all").get("disabled")
        command("selection_pane.hide_all")
        await_state(lambda: not agent.any("shape.rectangle") and not agent.any(HEADLINE_ROLE), "Hide All hid everything")
        assert len(pane_rows()) == 4 and all(eye["text"] == "Show" for eye in agent.elements("selection_pane.visibility"))
        w.key("ctrl+z")
        await_state(lambda: agent.any(HEADLINE_ROLE) and agent.any("shape.rectangle"), "undo of Hide All")
        w.key("ctrl+s")
        w.settle()
    finally:
        w.close()

    # The exported PPTX opens with the name and the hidden flag.
    w = Window(binary, sock, capture_dir, tmp / "names.pptx")
    agent = Agent(client, sock)
    try:
        click_command(w, agent, agent.one("view.toggle_selection_pane"))
        await_state(lambda: "Logo" in [r["text"] for r in agent.elements("selection_pane.row")], "PPTX kept the name")
        assert not agent.any("shape.rectangle"), "PPTX kept the rectangle hidden"
        print("[selection pane names] rename in place (double-click, F2, Enter, Escape, undo), hide/show per row, Ctrl+Shift+H, Show All / Hide All, canvas/Select All/Present/PDF skipping, PPTX names and hidden round trip passed")
    finally:
        w.close()


def check_insert_symbol(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #59: Insert > Symbol… picker by keyboard, search, recents, undo, and persistence."""
    config_home = tmp / "symbol-config"
    config_home.mkdir(parents=True, exist_ok=True)
    w = Window(binary, sock, capture_dir, config_home=config_home)
    try:
        agent = Agent(client, sock)

        def raw(op: str, **fields):
            code, reply = agent.call("raw", json.dumps({"op": op, **fields}))
            assert code == 0 and reply.get("ok"), reply
            return reply

        def focused_role() -> str:
            res = raw("focus")
            return res["path"][0]["role"] if res.get("focused") and res.get("path") else ""

        def await_state(pred, label: str, timeout: float = 3.0) -> None:
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if pred():
                    return
                time.sleep(0.02)
            assert pred(), f"timed out waiting for: {label}"

        # 1. With no caret focused, insert.symbol is disabled.
        actions_map = {a["name"]: a for a in raw("actions")["actions"]}
        assert "insert.symbol" in actions_map and not actions_map["insert.symbol"]["enabled"], actions_map.get("insert.symbol")

        # 2. Focus slide title via Ctrl+Enter -> insert.symbol becomes enabled.
        w.key("ctrl+enter")
        await_state(lambda: focused_role() == HEADLINE_ROLE, "title focused")
        actions_map = {a["name"]: a for a in raw("actions")["actions"]}
        assert actions_map["insert.symbol"]["enabled"], actions_map["insert.symbol"]

        # 3. Open Insert > Symbol… from the command palette, search "arrow",
        # Tab -> Categories -> Grid, move Right to RIGHTWARDS ARROW (U+2192), Enter to insert.
        _, depth_before = agent.status()
        w.key("ctrl+shift+p")
        w.settle()
        w.text("Symbol")
        w.settle()
        w.key("enter")
        await_state(lambda: agent.any("symbol.panel"), "symbol picker opened from palette")
        assert focused_role() == "symbol.search", raw("focus")

        w.text("arrow")
        await_state(lambda: agent.one("symbol.preview_code")["text"] == "U+2190", "search filtered to arrows")
        assert "ARROW" in agent.one("symbol.preview_name")["text"]

        # Tab to Categories toolbar, Tab to Grid, Right to U+2192, Enter inserts.
        w.key("tab")
        await_state(lambda: focused_role() == "symbol.category", "Tab moved to categories")
        w.key("tab")
        await_state(lambda: focused_role() == "symbol.grid", "Tab moved to grid")
        w.key("right")
        await_state(lambda: agent.one("symbol.preview_code")["text"] == "U+2192", "Right arrow selected U+2192")
        assert agent.one("symbol.preview_name")["text"] == "RIGHTWARDS ARROW"
        w.key("enter")
        await_state(lambda: not agent.any("symbol.panel"), "Enter closed picker")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Quarterly results→", "arrow inserted at title caret")
        assert agent.status()[1] == depth_before + 1, "insertion must be one undo step"

        # 4. Single Ctrl+Z undoes the insertion; Ctrl+Shift+Z redoes it.
        w.key("ctrl+z")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Quarterly results", "undo removed inserted symbol")
        w.key("ctrl+shift+z")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Quarterly results→", "redo restored inserted symbol")

        # 5. Reopen via Insert > Symbol… menu: Recently used appears first, and
        #    Escape directly from the focused search field closes the picker without
        #    changing the deck and restores the writer's field and selection.
        #    First select the last character ("→") in the title so we can verify
        #    selection restoration after Escape.
        w.key("end")
        w.key("shift+left")
        w.settle()
        rev_before_esc, _ = agent.status()
        open_menu(w, agent, "Insert")
        sym_item = next(el for el in open_items(agent) if el["role"] == "insert.symbol")
        assert sym_item["text"] == "Symbol…"
        w.click(*middle(sym_item))
        await_state(lambda: agent.any("symbol.panel"), "symbol picker opened from Insert menu")
        assert focused_role() == "symbol.search", raw("focus")
        assert agent.any("symbol.recent_label"), "expected Recently used row"
        assert agent.one("symbol.preview_code")["text"] == "U+2192", "recent symbol selected first"
        w.text("euro")
        await_state(lambda: agent.one("symbol.preview_code")["text"] == "U+20AC", "search filtered to euro")
        # An active IME preedit in the search field keeps first Escape; second Escape closes picker.
        w.preedit("ka")
        w.key("escape")
        w.settle()
        assert agent.any("symbol.panel"), "first Escape cancelled IME preedit without closing picker"
        # Escape directly from the search box closes picker and restores title focus.
        w.key("escape")
        await_state(lambda: not agent.any("symbol.panel"), "Escape from search field closed picker")
        await_state(lambda: focused_role() == HEADLINE_ROLE, "Escape from search field restored title focus")
        assert agent.status()[0] == rev_before_esc
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results→"
        # Verify the writer's selection ("→") was restored: typing replaces it, then undo restores it.
        w.text("!")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Quarterly results!", "restored selection replaced")
        w.key("ctrl+z")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Quarterly results→", "undo restored arrow")

        # Also verify Escape from a non-search button inside the picker still closes cleanly.
        open_menu(w, agent, "Insert")
        sym_item = next(el for el in open_items(agent) if el["role"] == "insert.symbol")
        w.click(*middle(sym_item))
        await_state(lambda: agent.any("symbol.panel"), "symbol picker reopened")
        w.key("tab")
        await_state(lambda: focused_role() == "symbol.category", "Tab moved off search field")
        w.key("escape")
        await_state(lambda: not agent.any("symbol.panel"), "Escape from category closed picker")
        await_state(lambda: focused_role() == HEADLINE_ROLE, "Escape from category restored title focus")
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results→"

        # 6. Insert a symbol outside Liberation Sans (∀) into the slide body directly from Search + Enter.
        w.key("ctrl+enter")
        await_state(lambda: focused_role() == BODY_ROLE, "body focused")
        open_menu(w, agent, "Insert")
        sym_item = next(el for el in open_items(agent) if el["role"] == "insert.symbol")
        w.click(*middle(sym_item))
        await_state(lambda: agent.any("symbol.panel"), "symbol picker reopened for body")
        w.text("for all")
        await_state(lambda: agent.one("symbol.preview_code")["text"] == "U+2200", "search found FOR ALL")
        w.key("enter")
        await_state(lambda: not agent.any("symbol.panel"), "Enter from Search inserted symbol")
        await_state(lambda: agent.one(BODY_ROLE)["text"] == "∀", "body received ∀")
    finally:
        w.close()

    # 7. Restart with the same config dir and verify persisted recent symbols appear first.
    w2 = Window(binary, sock, capture_dir, config_home=config_home)
    try:
        agent2 = Agent(client, sock)
        deadline = time.monotonic() + 3.0
        w2.key("ctrl+enter")
        while time.monotonic() < deadline:
            code, res = agent2.call("raw", '{"op":"focus"}')
            if code == 0 and res.get("focused") and res.get("path") and res["path"][0]["role"] == HEADLINE_ROLE:
                break
            time.sleep(0.02)
        open_menu(w2, agent2, "Insert")
        sym_item = next(el for el in open_items(agent2) if el["role"] == "insert.symbol")
        w2.click(*middle(sym_item))
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and not agent2.any("symbol.panel"):
            time.sleep(0.02)
        assert agent2.any("symbol.panel"), "picker opened after restart"
        assert agent2.any("symbol.recent_label"), "persisted Recently used row shown"
        assert agent2.one("symbol.preview_code")["text"] == "U+2200", "most recent persisted symbol is ∀"
        print("[insert symbol] keyboard search, categories, grid arrows, Enter insert, 1-step undo/redo, Esc close, and persisted recents passed")
    finally:
        w2.close()


def check_escape_ends_text_editing(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #62: Escape ends text editing and frame-selects the box; second Escape
    clears selection; speaker notes returns to canvas; dialogs/menus/palette/IME win first."""
    w = Window(binary, sock, capture_dir)
    try:
        agent = Agent(client, sock)

        def raw(op: str, **fields):
            code, reply = agent.call("raw", json.dumps({"op": op, **fields}))
            assert code == 0 and reply.get("ok"), reply
            return reply

        def focus_info():
            res = raw("focus")
            path = res.get("path") or []
            return path[0] if res.get("focused") and path else None

        def focused_role() -> str:
            info = focus_info()
            return info["role"] if info else ""

        def frames() -> list:
            return agent.any("box.frame")

        def await_state(pred, label: str, timeout: float = 3.0) -> None:
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if pred():
                    return
                time.sleep(0.02)
            assert pred(), f"timed out waiting for: {label}"

        hl_el = agent.one(HEADLINE_ROLE)
        bd_el = agent.one(BODY_ROLE)
        hl_pt = (int(hl_el["bounds"]["x"] + 28), int(hl_el["bounds"]["y"] + hl_el["bounds"]["height"] * 0.5))
        bd_pt = (int(bd_el["bounds"]["x"] + 24), int(bd_el["bounds"]["y"] + 24))

        # 1. Type into title, press Esc -> frame-selected, arrow nudges, text & undo unchanged;
        #    second Esc clears selection without changing undo history.
        w.click(*hl_pt)
        await_state(lambda: focused_role() == HEADLINE_ROLE, "title focused")
        w.key("end")
        w.text("!")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"] == "Quarterly results!", "typed into title")
        status_before = agent.status()
        hl_before = agent.one(HEADLINE_ROLE)["canvas_bounds"]

        w.key("escape")
        await_state(lambda: focused_role() == "" and len(frames()) == 1, "first Esc blurred title and selected box")
        assert len(agent.any("box.handle")) == 8, "expected 8 resize handles"
        assert same_box(agent.one(HEADLINE_ROLE)["canvas_bounds"], frames()[0]["canvas_bounds"])
        assert agent.status() == status_before, f"Esc must not change revision/undo: {agent.status()} vs {status_before}"

        w.key("right")
        await_state(lambda: agent.one(HEADLINE_ROLE)["canvas_bounds"]["x"] > hl_before["x"], "Right arrow nudged title box")
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results!", "arrow key must not change title text"
        w.text("Q")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Quarterly results!", "typing after Esc must not edit title"

        status_before_clear = agent.status()
        w.key("escape")
        await_state(lambda: len(frames()) == 0, "second Esc cleared selection")
        assert agent.status() == status_before_clear, "second Esc must not change revision/undo"

        # 2. Empty body placeholder: click inside -> Esc frame-selects -> arrow nudges -> Esc clears.
        w.click(*bd_pt)
        await_state(lambda: focused_role() == BODY_ROLE, "body placeholder focused")
        bd_before = agent.one(BODY_ROLE)["canvas_bounds"]
        w.key("escape")
        await_state(lambda: focused_role() == "" and len(frames()) == 1, "Esc selected body placeholder")
        assert same_box(agent.one(BODY_ROLE)["canvas_bounds"], frames()[0]["canvas_bounds"])
        w.key("right")
        await_state(lambda: agent.one(BODY_ROLE)["canvas_bounds"]["x"] > bd_before["x"], "arrow nudged body")
        w.key("escape")
        await_state(lambda: len(frames()) == 0, "second Esc deselected body")

        # 3. Independent text box: type -> Esc frame-selects -> Ctrl/Shift+click multi-selects ->
        #    re-enter edit -> Esc -> Delete removes it.
        click_command(w, agent, agent.one("insert.text_box"))
        sheet = agent.one(SLIDE_ROLE)["bounds"]
        tb_x = int(sheet["x"] + sheet["width"] * 0.72)
        tb_y = int(sheet["y"] + sheet["height"] * 0.72)
        w.click(tb_x, tb_y)
        await_state(lambda: agent.any("slide.text_box"), "text box inserted")
        tb_el = agent.one("slide.text_box")
        tb_pt = tuple(int(v) for v in middle(tb_el))
        w.click(*tb_pt)
        await_state(lambda: focused_role() == "slide.text_box", "text box focused")
        w.text("Note")
        await_state(lambda: agent.one("slide.text_box")["text"] == "Note", "typed in text box")
        w.key("escape")
        await_state(lambda: focused_role() == "" and len(frames()) == 1, "Esc selected text box")
        assert same_box(agent.one("slide.text_box")["canvas_bounds"], frames()[0]["canvas_bounds"])

        # Ctrl+click title and Shift+click body still multi-select after Esc.
        hl_now = agent.one(HEADLINE_ROLE)
        bd_now = agent.one(BODY_ROLE)
        hl_now_pt = (int(hl_now["bounds"]["x"] + 28), int(hl_now["bounds"]["y"] + hl_now["bounds"]["height"] * 0.5))
        bd_now_pt = (int(bd_now["bounds"]["x"] + 24), int(bd_now["bounds"]["y"] + 24))
        w.control(f"ctrl+click {hl_now_pt[0]} {hl_now_pt[1]}")
        await_state(lambda: len(frames()) == 2, "Ctrl+click added title after Esc")
        w.control(f"shift+click {bd_now_pt[0]} {bd_now_pt[1]}")
        await_state(lambda: len(frames()) == 3, "Shift+click added body after Esc")

        # Re-enter text box edit, Esc to frame-select it alone, Delete removes it.
        w.click(*tb_pt)
        await_state(lambda: focused_role() == "slide.text_box", "text box refocused")
        w.key("escape")
        await_state(lambda: focused_role() == "" and len(frames()) == 1, "Esc selected text box alone")
        w.key("delete")
        await_state(lambda: not agent.any("slide.text_box"), "Delete removed frame-selected text box")

        # 4. Speaker notes: Esc leaves notes and returns focus to slide canvas with nothing selected.
        click_command(w, agent, agent.one(TOGGLE_NOTES_ROLE))
        await_state(lambda: agent.any(NOTES_ROLE), "notes opened")
        notes_pt = tuple(int(v) for v in middle(agent.one(NOTES_ROLE)))
        w.click(*notes_pt)
        await_state(lambda: focused_role() == NOTES_ROLE, "notes focused")
        w.text("Speak slowly")
        await_state(lambda: agent.one(NOTES_ROLE)["text"] == "Speak slowly", "typed in notes")
        notes_status = agent.status()
        w.key("escape")
        await_state(lambda: focused_role() == "", "Esc left speaker notes")
        assert len(frames()) == 0, "Esc in speaker notes must leave nothing selected"
        assert agent.status() == notes_status, "Esc in notes must not change revision/undo"
        # Canvas has keyboard focus: Tab selects the first visible slide object.
        w.key("tab")
        await_state(lambda: len(frames()) == 1, "Tab after Esc from notes cycled canvas object")
        w.key("escape")
        await_state(lambda: len(frames()) == 0, "Esc cleared canvas selection")
        click_command(w, agent, agent.one(TOGGLE_NOTES_ROLE))
        await_state(lambda: not agent.any(NOTES_ROLE), "notes closed")

        # 5. Higher-priority Escape consumers still win while editing text:
        #    (a) Menu bar, (b) Insert > Symbol dialog (from search field), (c) Command palette, (d) IME preedit.
        hl_now = agent.one(HEADLINE_ROLE)
        hl_now_pt = (int(hl_now["bounds"]["x"] + 28), int(hl_now["bounds"]["y"] + hl_now["bounds"]["height"] * 0.5))
        w.click(*hl_now_pt)
        await_state(lambda: focused_role() == HEADLINE_ROLE, "title refocused for priority checks")
        w.key("end")

        # (a) Open File menu -> Esc closes menu only, caret stays in title.
        open_menu(w, agent, "File")
        assert open_items(agent), "File menu opened"
        w.key("escape")
        await_state(lambda: not open_items(agent), "Esc closed File menu")
        assert focused_role() == HEADLINE_ROLE and len(frames()) == 0
        w.text("A")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"].endswith("!A"), "caret stayed in title after menu Esc")

        # (b) Open Insert > Symbol… -> Esc from search field closes dialog only, caret returns to title.
        open_menu(w, agent, "Insert")
        sym_item = next(el for el in open_items(agent) if el["role"] == "insert.symbol")
        w.click(*middle(sym_item))
        await_state(lambda: agent.any("symbol.panel") and focused_role() == "symbol.search", "symbol picker opened")
        w.key("escape")
        await_state(lambda: not agent.any("symbol.panel") and focused_role() == HEADLINE_ROLE, "Esc from symbol search closed dialog and restored title")
        assert len(frames()) == 0
        w.text("B")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"].endswith("!AB"), "caret stayed in title after dialog Esc")

        # (c) Open Command Palette -> Esc closes palette only, caret stays in title.
        w.key("ctrl+shift+p")
        w.settle()
        w.key("escape")
        await_state(lambda: focused_role() == HEADLINE_ROLE, "Esc closed command palette and kept title focus")
        assert len(frames()) == 0
        w.text("C")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"].endswith("!ABC"), "caret stayed in title after palette Esc")

        # (d) Active IME composition -> first Esc cancels composition only; second Esc ends editing and selects box.
        w.preedit("ka")
        w.settle()
        w.key("escape")
        w.settle()
        assert focused_role() == HEADLINE_ROLE and len(frames()) == 0, "Esc during IME must cancel composition only"
        w.text("D")
        await_state(lambda: agent.one(HEADLINE_ROLE)["text"].endswith("!ABCD"), "caret stayed in title after IME Esc")
        w.key("escape")
        await_state(lambda: focused_role() == "" and len(frames()) == 1, "Esc after IME cancelled ended editing and selected box")

        assert w.quit() == 0
    finally:
        w.close()
    print("[escape] text editing exit -> frame-select -> nudge/Delete/multi-select -> second Esc clear, notes -> canvas, and menu/dialog/palette/IME precedence passed")


def check_find_and_replace(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #31: non-modal Find and Replace bar, in-place selection, match options,
    single-step Replace All undo, command palette / shortcut sheet actions, and
    agent replace_all edit."""
    doc_path = tmp / "find_replace.vdeck"
    write_document(doc_path, [
        (1, 2, "Alpha review alpha"),
        (10, 11, "Second ALPHA slide"),
    ])

    w = Window(binary, sock, capture_dir, doc_path)
    agent = Agent(client, sock)
    try:
        def text_sel() -> dict:
            code, reply = agent.call("raw", '{"op":"text-selection"}')
            assert code == 0 and reply.get("ok"), (code, reply)
            return reply

        # Populate Slide 1 body and speaker notes, then close the notes pane.
        body1 = agent.one(BODY_ROLE)
        code, r = agent.rename("commit", body1["id"], agent.revision(body1["id"]), "Plan alpha and alphabet")
        assert code == 0 and r.get("ok"), (code, r)
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        w.settle()
        notes1 = agent.one(NOTES_ROLE)
        code, ne = agent.call("edits", str(notes1["id"]))
        assert code == 0 and ne.get("ok"), (code, ne)
        code, r = agent.rename("commit", notes1["id"], ne["revision"], "Hidden alpha note")
        assert code == 0 and r.get("ok"), (code, r)
        w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
        w.settle()
        assert not agent.any(NOTES_ROLE)

        # 1. Named actions and shortcut sheet entries exist.
        code, actions_reply = agent.call("raw", '{"op":"actions"}')
        assert code == 0 and actions_reply.get("ok"), (code, actions_reply)
        by_name = {a["name"]: a for a in actions_reply["actions"]}
        for name in ("edit.find", "edit.replace", "edit.find_next", "edit.find_previous"):
            assert name in by_name, (name, sorted(by_name))
            assert by_name[name]["keys"], by_name[name]

        # 2. Focus slide 1 title, select "review" [6, 12), open Find with Ctrl+F.
        title_el = agent.one(HEADLINE_ROLE)
        title_id = title_el["id"]
        code, sel_reply = agent.call("raw", json.dumps({"op": "text-select", "id": title_id, "anchor": 6, "caret": 12}))
        assert code == 0 and sel_reply.get("ok"), (code, sel_reply)
        before = text_sel()
        assert before["active"] and before["id"] == title_id and (before["anchor"], before["caret"]) == (6, 12), before

        w.key("ctrl+f")
        w.settle()
        q_el = agent.one("find.query")
        assert text_sel()["id"] == q_el["id"], text_sel()

        # 3. Type "alpha" -> 6 matches across both slides and notes; Enter selects first match in place.
        # Matches: S1 title (0..5, 13..18), S1 body (5..10, 15..20), S1 notes (7..12), S2 title (7..12) = 6.
        w.text("alpha")
        w.settle()
        assert agent.one("find.status")["text"] == "1 of 6", agent.one("find.status")

        w.key("return")
        w.settle()
        sel1 = text_sel()
        assert sel1["active"] and sel1["id"] == title_id and (sel1["anchor"], sel1["caret"]) == (0, 5), sel1

        # Next match on same slide (second "alpha" in title [13, 18)) via F3, then Shift+F3 backward.
        w.key("f3")
        w.settle()
        sel2 = text_sel()
        assert sel2["active"] and sel2["id"] == title_id and (sel2["anchor"], sel2["caret"]) == (13, 18), sel2
        assert agent.one("find.status")["text"] == "2 of 6", agent.one("find.status")

        w.key("shift+f3")
        w.settle()
        sel_back = text_sel()
        assert sel_back["active"] and sel_back["id"] == title_id and (sel_back["anchor"], sel_back["caret"]) == (5, 0), sel_back

        # 4. Escape closes Find bar and restores the exact saved selection on slide 1.
        w.key("escape")
        w.settle()
        assert not agent.any("find.query"), "Find bar should close on Escape"
        restored = text_sel()
        assert restored["active"] and restored["id"] == title_id and (restored["anchor"], restored["caret"]) == (6, 12), restored

        # 5. Match case & Whole word toggles.
        w.key("ctrl+f")
        w.settle()
        w.click(*middle(agent.one("find.match_case")))
        w.settle()
        # Case-sensitive "alpha": "alpha" in S1 title, "alpha" + "alphabet" in S1 body, "alpha" in S1 notes = 4.
        assert agent.one("find.status")["text"] == "1 of 4", agent.one("find.status")
        w.click(*middle(agent.one("find.whole_word")))
        w.settle()
        # Case-sensitive + whole word excludes "alphabet" -> 3.
        assert agent.one("find.status")["text"] == "1 of 3", agent.one("find.status")
        # Turn both back off.
        w.click(*middle(agent.one("find.match_case")))
        w.click(*middle(agent.one("find.whole_word")))
        w.settle()
        assert agent.one("find.status")["text"] == "1 of 6", agent.one("find.status")

        # Stepping into notes opens the notes pane automatically.
        # Matches on slide 1: 0,1 (title), 2,3 (body), 4 (notes). Step 5 times from unlanded.
        for _ in range(5):
            w.key("f3")
            w.settle()
        assert agent.one("find.status")["text"] == "5 of 6", agent.one("find.status")
        assert agent.any(NOTES_ROLE), "Stepping to a match in notes must open the notes pane"

        # Stepping to match 6 moves to slide 2.
        w.key("f3")
        w.settle()
        assert agent.one("find.status")["text"] == "6 of 6", agent.one("find.status")
        assert agent.one(HEADLINE_ROLE)["text"] == "Second ALPHA slide", agent.one(HEADLINE_ROLE)

        # 6. Open Replace (Ctrl+H), replace all "alpha" -> "beta", verify single-step undo.
        w.key("ctrl+h")
        w.settle()
        repl_el = agent.one("find.replace_input")
        w.click(*middle(repl_el))
        w.settle()
        w.text("beta")
        w.settle()
        rev_before, depth_before = agent.status()
        w.click(*middle(agent.one("find.replace_all")))
        w.settle()
        assert agent.one("find.status")["text"] == "Replaced 6", agent.one("find.status")
        rev_after, depth_after = agent.status()
        assert rev_after == rev_before + 1 and depth_after == depth_before + 1, (rev_before, depth_before, rev_after, depth_after)
        assert agent.one(HEADLINE_ROLE)["text"] == "Second beta slide", agent.one(HEADLINE_ROLE)

        # Undo restores all 6 replacements across both slides in ONE step (Escape returned to Slide 1).
        w.key("escape")
        w.settle()
        w.key("ctrl+z")
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "Alpha review alpha", agent.one(HEADLINE_ROLE)
        assert agent.title(11)["text"] == "Second ALPHA slide", agent.title(11)

        # 7. Agent replace_all edit via edit_bridge commits with one undo step.
        code, edits_reply = agent.call("edits", "1")
        assert code == 0 and edits_reply.get("ok"), (code, edits_reply)
        assert any(e["name"] == "replace_all" for e in edits_reply["edits"]), edits_reply["edits"]
        slide_rev = edits_reply["revision"]
        payload = json.dumps({"find": "alpha", "replace": "gamma", "match_case": False, "whole_word": True})
        code, commit_reply = agent.call("commit", "1", "replace_all", str(slide_rev), "text", payload)
        assert code == 0 and commit_reply.get("ok"), (code, commit_reply)
        w.settle()
        assert agent.one(HEADLINE_ROLE)["text"] == "gamma review gamma", agent.one(HEADLINE_ROLE)
        assert agent.title(11)["text"] == "Second gamma slide", agent.title(11)
        print("[find_replace] Find/Replace bar, same-slide selection/restore, options, notes reveal, single-step Replace All undo, and agent replace_all passed.")
    finally:
        w.close()


def check_grid_and_guides(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #48: the grid and guides are view state over the slide; adding,
    dragging and removing a guide are one undo step each, and guides come
    back when the deck is reopened."""
    doc = tmp / "guides.vdeck"
    write_document(doc, [(1, 2, "Guides"), (10, 11, "Second")])
    w = Window(binary, sock, capture_dir, doc)
    agent = Agent(client, sock)

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def pointer(event, x, y):
        w.control(f"{event} {x:.2f} {y:.2f}")

    def guides():
        return sorted(agent.any("slide.guide"), key=lambda e: e["canvas_bounds"]["width"] > e["canvas_bounds"]["height"])

    try:
        assert not agent.any("slide.guide") and not agent.any("slide.grid_line")
        status = agent.status()

        # View > Grid and Guides > Show Grid shows the grid without changing the deck.
        command("view.show_grid")
        assert len(agent.any("slide.grid_line")) == 26 + 14, len(agent.any("slide.grid_line"))
        assert agent.status() == status
        assert agent.one("view.show_grid")["checked"]

        # Add Vertical Guide puts a guide at the slide centre in one step.
        command("view.add_vertical_guide")
        assert agent.status() == (status[0] + 1, status[1] + 1)
        (guide,) = guides()
        sheet = agent.one(SLIDE_ROLE)
        centre = sheet["canvas_bounds"]["x"] + sheet["canvas_bounds"]["width"] / 2
        assert abs(guide["canvas_bounds"]["x"] - centre) <= 1, (guide, sheet)
        image = w.screenshot("guides-vertical")
        b = guide["bounds"]
        amber = [p for _, _, p in image.pixels({"x": b["x"] - 1, "y": b["y"] + 20, "width": 3, "height": 40}) if p[0] > 180 and p[2] < 90]
        assert amber, f"the guide is not painted ({image.path})"

        # Dragging shows the position and the release moves the guide in one step.
        handle = agent.one("slide.guide_handle")["bounds"]
        sb = sheet["bounds"]
        x0, y0 = handle["x"] + handle["width"] / 2, sb["y"] + sb["height"] / 3
        x1 = sb["x"] + sb["width"] / 4
        pointer("down", x0, y0)
        pointer("move", x1, y0)
        readout = agent.one("slide.guide_position")
        assert readout["text"] == "3.33 in", readout
        assert agent.status() == (status[0] + 1, status[1] + 1)
        pointer("up", x1, y0)
        w.settle()
        assert not agent.any("slide.guide_position")
        assert agent.status() == (status[0] + 2, status[1] + 2)
        (moved,) = guides()
        quarter = sheet["canvas_bounds"]["x"] + sheet["canvas_bounds"]["width"] / 4
        assert abs(moved["canvas_bounds"]["x"] - quarter) <= 1.5, (moved, quarter)

        # A driver adds a horizontal guide through the slide's advertised edit.
        slide_id = sheet["id"]
        code, edits = agent.call("edits", str(slide_id))
        assert code == 0 and {"name": "add_guide", "argument": "text"} in edits["edits"], edits
        code, reply = agent.call("commit", str(slide_id), "add_guide", str(edits["revision"]), "text", "horizontal 1000000")
        assert code == 0 and reply.get("ok"), reply
        w.settle()
        assert len(guides()) == 2 and agent.status() == (status[0] + 3, status[1] + 3)

        # Dragging it off the slide removes it in one step; undo brings it back.
        handles = [h for h in agent.elements("slide.guide_handle") if h["bounds"]["width"] > h["bounds"]["height"]]
        (row,) = handles
        hb = row["bounds"]
        hx, hy = sb["x"] + 30, hb["y"] + hb["height"] / 2
        pointer("down", hx, hy)
        pointer("move", hx, sb["y"] - 40)
        assert agent.one("slide.guide_position")["text"] == "Remove guide"
        pointer("up", hx, sb["y"] - 40)
        w.settle()
        assert len(guides()) == 1 and agent.status() == (status[0] + 4, status[1] + 4)
        w.key("ctrl+z")
        w.settle()
        assert len(guides()) == 2 and agent.status()[1] == status[1] + 3

        # Escape during a drag puts the guide back without a change.
        before = agent.status()
        pointer("down", hx, hy)
        pointer("move", hx, hy + 60)
        assert agent.any("slide.guide_position")
        w.key("escape")
        pointer("up", hx, hy + 60)
        w.settle()
        assert not agent.any("slide.guide_position") and agent.status() == before

        # Hiding guides is view state too; the guides stay in the deck.
        command("view.show_guides")
        assert not agent.any("slide.guide") and agent.status() == before
        command("view.show_guides")
        assert len(guides()) == 2

        # The empty-slide menu offers the same Grid and Guides items.
        empty = (sb["x"] + sb["width"] * 0.9, sb["y"] + sb["height"] * 0.93)
        w.right_click(*empty)
        w.settle()
        row = agent.one("canvas.grid_guides_menu")
        assert on_screen(row) and row.get("submenu"), row
        w.key("escape")
        w.settle()

        # Present draws neither grid nor guides.
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        assert agent.any("present.slide")
        assert not agent.any("slide.guide") and not agent.any("slide.grid_line")
        w.key("escape")
        w.settle()

        # Guides are saved with the deck; the grid's visibility is not.
        w.key("ctrl+s")
        w.settle()
        assert agent.one(SAVE_STATUS_ROLE)["text"] == "Saved"
        saved = [(round(g["canvas_bounds"]["x"]), round(g["canvas_bounds"]["y"])) for g in guides()]
        assert w.quit() == 0
        w = Window(binary, sock, capture_dir, doc)
        assert [(round(g["canvas_bounds"]["x"]), round(g["canvas_bounds"]["y"])) for g in guides()] == saved
        assert not agent.any("slide.grid_line")
        assert w.quit() == 0
    finally:
        w.close()
    print("[grid and guides] grid toggle, add, drag with readout, driver add, drag-off removal, undo, slide menu, Present and reopen passed")


def check_snap_and_ruler(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issues #87 and #91: a dragged rectangle snaps to another's edge, with
    a magenta alignment line and distance readouts while it moves, in one
    undo step; Alt drags freely; View > Ruler shows rulers that make a guide
    when dragged from; the choices are remembered in view.txt."""
    doc = tmp / "snap.vdeck"
    write_document(doc, [(1, 2, "Snapping")])
    settings = tmp / "snap-config" / "visideck" / "view.txt"
    env = {"VISIDECK_VIEW_SETTINGS": str(settings)}
    w = Window(binary, sock, capture_dir, doc, env=env)
    agent = Agent(client, sock)

    def command(role: str) -> None:
        click_command(w, agent, agent.one(role))

    def rects():
        return sorted(agent.elements("shape.rectangle"), key=lambda el: el["id"])

    try:
        w.control("appearance scheme=light")
        w.settle()
        assert agent.one("view.snap_objects").get("checked") and not agent.one("view.snap_grid").get("checked")
        command("insert.rectangle")
        command("insert.rectangle")
        first, second = rects()
        assert same_box(first["bounds"], second["bounds"]), (first, second)

        # With Alt held the second one goes exactly where it is dragged.
        x, y = middle(second)
        w.control("hold alt")
        w.batch(f"down {x} {y}", f"move {x + 90} {y + 40}", f"move {x + 180} {y + 90}")
        assert not agent.any("slide.snap_line"), "Alt drags freely"
        assert len(agent.any("slide.snap_distance_label")) >= 2, "distances still show"
        w.batch(f"up {x + 180} {y + 90}")
        w.control("release alt")
        w.settle()
        first, second = rects()
        assert abs(second["bounds"]["x"] - first["bounds"]["x"] - 180) < 1.5, (first, second)

        # Brought back to 3 px right of the first one's left edge, it snaps
        # onto it, showing the line and the distances while it moves.
        revision, depth = agent.status()
        x, y = middle(second)
        w.batch(f"down {x} {y}", f"move {x - 90} {y}", f"move {x - 177} {y}")
        lines = agent.any("slide.snap_line")
        assert lines, "a magenta line shows the alignment"
        labels = [el["text"] for el in agent.any("slide.snap_distance_label")]
        assert labels and all(t.endswith(" pt") for t in labels), labels
        image = w.screenshot("snap-align-light")
        line = lines[0]["bounds"]
        magenta = [p for _, _, p in image.pixels({"x": line["x"] - 1, "y": line["y"] + line["height"] / 2 - 10, "width": 3, "height": 20}) if p[0] > 180 and p[1] < 90 and p[2] > 80]
        assert magenta, f"the alignment line is not painted ({image.path})"
        w.batch(f"up {x - 177} {y}")
        w.settle()
        first, second = rects()
        assert abs(second["canvas_bounds"]["x"] - first["canvas_bounds"]["x"]) < 0.01, (first, second)
        assert agent.status() == (revision + 1, depth + 1), "one undo step"
        assert not agent.any("slide.snap_line") and not agent.any("slide.snap_distance_label")

        # The same in dark.
        w.control("appearance scheme=dark")
        w.settle()
        x, y = middle(second)
        w.batch(f"down {x} {y}", f"move {x + 40} {y}", f"move {x + 2} {y}")
        assert agent.any("slide.snap_line")
        w.screenshot("snap-align-dark")
        w.batch(f"up {x + 2} {y}")
        w.key("ctrl+z")
        w.settle()

        # View > Ruler shows both rulers, marking the selection.
        command("view.ruler")
        top, left = agent.one("ruler.top"), agent.one("ruler.left")
        assert len(agent.any("ruler.number")) > 10 and len(agent.any("ruler.selection")) == 2
        w.screenshot("ruler-dark")
        w.control("appearance scheme=light")
        w.settle()
        w.screenshot("ruler-light")

        # Dragging from the top ruler onto the slide makes a horizontal guide.
        sheet = agent.one(SLIDE_ROLE)["bounds"]
        revision, depth = agent.status()
        tb = top["bounds"]
        sx, sy = sheet["x"] + sheet["width"] * 0.3, tb["y"] + tb["height"] / 2
        ty = sheet["y"] + sheet["height"] / 2
        w.batch(f"down {sx} {sy}", f"move {sx} {ty - 40}", f"move {sx} {ty}")
        readout = agent.one("ruler.new_guide_position")
        assert readout["text"] == "3.75 in", readout
        w.screenshot("ruler-new-guide")
        w.batch(f"up {sx} {ty}")
        w.settle()
        (guide,) = agent.any("slide.guide")
        assert guide["canvas_bounds"]["width"] > guide["canvas_bounds"]["height"]
        assert agent.status() == (revision + 1, depth + 1)
        # Released off the slide, a drag from the left ruler makes none.
        lb = left["bounds"]
        w.batch(f"down {lb['x'] + lb['width'] / 2} {ty}", f"move {lb['x'] + lb['width'] / 2 + 4} {ty}", f"up {lb['x'] + lb['width'] / 2 + 4} {ty}")
        w.settle()
        assert len(agent.any("slide.guide")) == 1 and agent.status() == (revision + 1, depth + 1)

        # Present draws none of it.
        click_command(w, agent, agent.one(PRESENT_TOOLBAR_ROLE))
        assert agent.any("present.slide")
        assert not agent.any("ruler.top") and not agent.any("slide.snap_line")
        w.key("escape")
        w.settle()

        # The ruler and the targets are the person's, remembered for next time.
        command("view.snap_grid")
        assert settings.read_text().split() == ["ruler", "snap-objects", "snap-slide", "snap-guides", "snap-grid"], settings.read_text()
        assert w.quit() == 0
        w = Window(binary, sock, capture_dir, doc, env=env)
        agent = Agent(client, sock)
        assert agent.any("ruler.top") and agent.one("view.snap_grid").get("checked")
        assert w.quit() == 0
    finally:
        w.close()
    print("[snap and ruler] snap with line and distances, Alt drags freely, one undo step, dark, ruler marks the selection and makes a guide, Present, remembered choices passed")


def check_presenter_view(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #26: Presenter View on run_multi with Dagda's simulated displays.
    The audience window opens full screen on a display other than the
    presenter's (Automatic, or the one chosen in View > Audience Display),
    advancing from either window advances both exactly once, speaker notes
    never reach the audience window's tree or captures (also during and after
    a disconnect), unplugging the audience display falls back to the presenter
    window on the same slide and plugging it back reopens the audience, plus
    the timer, notes sizing, blank/jump/Escape, View > Use Presenter View and
    the single-display P swap."""

    def raw_win(agent: Agent, op: str, window_id: int | None = None, **fields) -> dict:
        payload = {"op": op, **fields}
        if window_id is not None:
            payload["window"] = window_id
        code, reply = agent.call("raw", json.dumps(payload))
        assert code == 0 and reply.get("ok"), (payload, code, reply)
        return reply

    def win_elements(agent: Agent, window_id: int) -> list[dict]:
        return raw_win(agent, "inspect", window_id)["elements"]

    def win_one(agent: Agent, window_id: int, role: str) -> dict:
        matches = [e for e in win_elements(agent, window_id) if e["role"] == role]
        assert len(matches) == 1, (window_id, role, matches)
        return matches[0]

    def win_any(agent: Agent, window_id: int, role: str) -> list[dict]:
        return [e for e in win_elements(agent, window_id) if e["role"] == role]

    def await_windows(agent: Agent, count: int, timeout: float = 4.0) -> dict:
        deadline = time.monotonic() + timeout
        last = None
        while time.monotonic() < deadline:
            last = raw_win(agent, "windows")
            if len(last["windows"]) == count:
                return last
            time.sleep(0.02)
        raise AssertionError(f"expected {count} windows, got {last}")

    def await_pred(pred, label: str, timeout: float = 4.0) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if pred():
                return
            time.sleep(0.02)
        assert pred(), f"timed out waiting for: {label}"

    def sim(agent: Agent, action: str, **fields) -> dict:
        return raw_win(agent, "display-sim", action=action, **fields)

    def window_display(agent: Agent, window_id: int) -> dict:
        return next(win for win in raw_win(agent, "displays")["windows"] if win["id"] == window_id)

    def show_windows(agent: Agent) -> tuple[int, int]:
        wins = await_windows(agent, 3)
        by_title = {win["title"]: win["id"] for win in wins["windows"]}
        assert "VisiDeck — Slide Show" in by_title and "VisiDeck — Presenter View" in by_title, wins
        return by_title["VisiDeck — Slide Show"], by_title["VisiDeck — Presenter View"]

    notes_one = "Opening speaker notes for slide 1"
    notes_two = "Second slide presenter cues"
    notes_three = "Private cue on slide three"
    all_notes = (notes_one, notes_two, notes_three)

    def assert_no_notes(agent: Agent, window_id: int, label: str) -> None:
        """Neither the tree a capture paints nor its elements carry notes or presenter chrome."""
        tree = raw_win(agent, "tree", window_id)["elements"]
        for el in tree:
            assert not el["role"].startswith("presenter.") and el["role"] != NOTES_ROLE, (label, el)
            assert not any(note in (el.get("text") or "") for note in all_notes), (label, el)

    def capture_sheet(agent: Agent, window_id: int) -> str:
        sheet = win_one(agent, window_id, "present.slide")
        return raw_win(agent, "capture", window_id, id=sheet["id"])["data"]

    def open_audience_display_menu(w: Window, agent: Agent) -> list[dict]:
        open_menu(w, agent, "View")
        parent = agent.one("view.audience_display")
        assert on_screen(parent) and parent.get("submenu"), parent
        px, py = middle(parent)
        w.control(f"hover {px:.2f} {py:.2f}")
        w.settle()
        items = [el for el in agent.elements() if el["role"] in ("view.audience_display.automatic", "view.audience_display.display") and on_screen(el)]
        return sorted(items, key=lambda el: el["bounds"]["y"])

    def close_menu(w: Window, agent: Agent) -> None:
        w.key("escape")
        w.settle()
        if any(on_screen(el) for el in agent.any("view.audience_display")):
            w.key("escape")
            w.settle()

    # --- Part 1: one live display, then simulated ones ---
    w = Window(binary, sock, capture_dir, driven_clock=True)
    try:
        agent = Agent(client, sock)

        # Slides: 1 and 2 as shipped, 3 new, 4 a duplicate of 3 made before
        # slide 3 gets its notes, so the two look the same to an audience.
        w.key("ctrl+m")
        w.settle()
        await_pred(lambda: agent.one("status.position")["text"] == "Slide 3 of 3", "3 slides")
        raw_win(agent, "perform", action="deck.duplicate_slide")
        await_pred(lambda: agent.one("status.position")["text"].endswith(" of 4"), "4 slides")
        for number, text in ((1, notes_one), (2, notes_two), (3, notes_three)):
            w.key("ctrl+shift+p")
            w.settle()
            w.text(f":{number}")
            w.settle()
            w.key("enter")
            w.settle()
            await_pred(lambda: agent.one("status.position")["text"] == f"Slide {number} of 4", f"slide {number}")
            if not agent.any(NOTES_ROLE):
                w.click(*middle(agent.one(STATUS_NOTES_ROLE)))
                w.settle()
            w.click(*middle(agent.one(NOTES_ROLE)))
            w.text(text)
            w.settle()
            await_pred(lambda: agent.one(NOTES_ROLE)["text"] == text, f"notes on slide {number}")
        w.key("ctrl+shift+p")
        w.settle()
        w.text(":1")
        w.settle()
        w.key("enter")
        w.settle()

        live = raw_win(agent, "displays")
        assert live["simulated"] is False and len(live["displays"]) == 1, live
        primary = live["displays"][0]
        editor_id = await_windows(agent, 1)["windows"][0]["id"]
        assert window_display(agent, editor_id)["display"] == primary["id"]
        # One display: Use Presenter View is off, and only Automatic and that display are offered.
        assert not agent.one("view.use_presenter_view").get("checked"), agent.one("view.use_presenter_view")
        items = open_audience_display_menu(w, agent)
        assert [el["text"] for el in items] == ["Automatic", f"{primary['name']} (primary)"], items
        assert items[0].get("checked") and not items[1].get("checked"), items
        close_menu(w, agent)

        # A projector appears: Dagda reports it and Use Presenter View turns on.
        sim(agent, "add", id=20, name="Projector", x=primary["bounds"]["width"], y=0, width=1920, height=1080, scale=1.0)
        await_pred(lambda: agent.one("view.use_presenter_view").get("checked") is True, "Use Presenter View on with two displays")
        items = open_audience_display_menu(w, agent)
        assert [el["text"] for el in items] == ["Automatic", f"{primary['name']} (primary)", "Projector"], items
        close_menu(w, agent)
        status_before = agent.status()

        # F5: the audience window fills the projector, the presenter window stays with the editor.
        w.key("f5")
        aud_id, pres_id = show_windows(agent)
        assert raw_win(agent, "windows")["active_window"] == pres_id
        await_pred(lambda: window_display(agent, aud_id) == {"id": aud_id, "display": 20, "fullscreen": True}, "audience full screen on the projector")
        assert window_display(agent, pres_id)["display"] == primary["id"]
        await_pred(lambda: win_one(agent, pres_id, "presenter.audience_display")["text"] == "Audience: Projector", "presenter names the observed audience display")
        assert win_one(agent, aud_id, PRESENT_TITLE_ROLE)["text"] == SLIDE_A
        assert_no_notes(agent, aud_id, "audience on slide 1")

        # The presenter: current and next slide, notes, position, timer, clock and controls.
        assert win_one(agent, pres_id, "presenter.current_title")["text"] == SLIDE_A
        assert win_one(agent, pres_id, "presenter.next_title")["text"] == SLIDE_B
        assert win_one(agent, pres_id, "presenter.notes")["text"] == notes_one
        assert win_one(agent, pres_id, "presenter.position")["text"] == "1 of 4"
        assert win_one(agent, pres_id, "presenter.elapsed")["text"] == "00:00:00"
        assert len(win_one(agent, pres_id, "presenter.clock")["text"]) == 5
        for role in ("presenter.previous", "presenter.next", "presenter.black", "presenter.end_show",
                     "presenter.timer_pause", "presenter.timer_reset", "presenter.notes_smaller", "presenter.notes_larger"):
            win_one(agent, pres_id, role)
        assert not win_any(agent, pres_id, "presenter.swap_view")

        # Driven clock: elapsed time, Pause freezes it, Resume continues, Reset zeroes.
        raw_win(agent, "clock-advance", pres_id, ms=5000)
        await_pred(lambda: win_one(agent, pres_id, "presenter.elapsed")["text"] == "00:00:05", "elapsed 00:00:05")
        w.click(*middle(win_one(agent, pres_id, "presenter.timer_pause")))
        await_pred(lambda: win_one(agent, pres_id, "presenter.timer_pause")["text"] == "Resume", "timer paused")
        raw_win(agent, "clock-advance", pres_id, ms=4000)
        assert win_one(agent, pres_id, "presenter.elapsed")["text"] == "00:00:05"
        w.click(*middle(win_one(agent, pres_id, "presenter.timer_pause")))
        await_pred(lambda: win_one(agent, pres_id, "presenter.timer_pause")["text"] == "Pause", "timer resumed")
        raw_win(agent, "clock-advance", pres_id, ms=2000)
        await_pred(lambda: win_one(agent, pres_id, "presenter.elapsed")["text"] == "00:00:07", "elapsed 00:00:07")
        w.click(*middle(win_one(agent, pres_id, "presenter.timer_reset")))
        await_pred(lambda: win_one(agent, pres_id, "presenter.elapsed")["text"] == "00:00:00", "timer reset")

        # Notes text size A+ / A-.
        size = win_one(agent, pres_id, "presenter.notes")["style"]["font_size"]
        w.click(*middle(win_one(agent, pres_id, "presenter.notes_larger")))
        await_pred(lambda: win_one(agent, pres_id, "presenter.notes")["style"]["font_size"] > size, "notes larger")
        w.click(*middle(win_one(agent, pres_id, "presenter.notes_smaller")))
        await_pred(lambda: win_one(agent, pres_id, "presenter.notes")["style"]["font_size"] == size, "notes back to size")

        # Space in the presenter window: both windows move exactly one slide.
        w.key("space")
        await_pred(lambda: win_one(agent, aud_id, PRESENT_TITLE_ROLE)["text"] == SLIDE_B, "audience on slide 2")
        await_pred(lambda: win_one(agent, pres_id, "presenter.position")["text"] == "2 of 4", "presenter on slide 2")
        assert win_one(agent, pres_id, "presenter.notes")["text"] == notes_two
        assert_no_notes(agent, aud_id, "audience on slide 2")

        # Right in the audience window: both move exactly one slide.
        w.control(f"focus-window {aud_id}")
        w.key("right")
        await_pred(lambda: win_one(agent, pres_id, "presenter.position")["text"] == "3 of 4", "presenter on slide 3")
        assert win_one(agent, pres_id, "presenter.notes")["text"] == notes_three
        assert_no_notes(agent, aud_id, "audience on slide 3")
        # Slide 3 has notes, its duplicate 4 has none: the audience sees the same pixels.
        with_notes = capture_sheet(agent, aud_id)
        w.key("right")
        await_pred(lambda: win_one(agent, pres_id, "presenter.position")["text"] == "4 of 4", "presenter on slide 4")
        assert win_one(agent, pres_id, "presenter.next_end")["text"] == "End of presentation"
        assert capture_sheet(agent, aud_id) == with_notes, "the audience capture of a slide with notes differs from the same slide without"

        # B in the audience window blanks it; the presenter's Black Screen button unblanks.
        w.key("b")
        await_pred(lambda: len(win_any(agent, aud_id, "present.blank")) == 1, "audience blanked")
        await_pred(lambda: "Black" in win_one(agent, pres_id, "presenter.current_label")["text"], "presenter shows blank indicator")
        w.control(f"focus-window {pres_id}")
        w.click(*middle(win_one(agent, pres_id, "presenter.black")))
        await_pred(lambda: len(win_any(agent, aud_id, "present.blank")) == 0, "audience unblanked")

        # 1 Enter in the presenter window jumps both to slide 1.
        w.key("1")
        w.key("enter")
        await_pred(lambda: win_one(agent, aud_id, PRESENT_TITLE_ROLE)["text"] == SLIDE_A, "audience jumped to slide 1")
        await_pred(lambda: win_one(agent, pres_id, "presenter.position")["text"] == "1 of 4", "presenter jumped to slide 1")

        # Escape in the audience window closes both and returns to the editor on slide 1.
        w.control(f"focus-window {aud_id}")
        w.key("escape")
        wins_after = await_windows(agent, 1)
        assert wins_after["windows"][0]["id"] == editor_id and wins_after["active_window"] == editor_id, wins_after
        await_pred(lambda: agent.one(HEADLINE_ROLE)["text"] == SLIDE_A, "editor on slide 1")
        assert agent.status() == status_before

        # --- The projector is unplugged mid-show, then plugged back in ---
        w.key("f5")
        aud_id, pres_id = show_windows(agent)
        w.key("space")
        await_pred(lambda: win_one(agent, pres_id, "presenter.position")["text"] == "2 of 4", "slide 2 before disconnect")
        sim(agent, "remove", id=20)
        wins_rem = await_windows(agent, 2)
        assert {win["id"] for win in wins_rem["windows"]} == {editor_id, pres_id}, wins_rem
        assert wins_rem["active_window"] == pres_id, wins_rem
        await_pred(lambda: win_one(agent, pres_id, "presenter.position")["text"] == "2 of 4", "kept slide 2 after disconnect")
        assert win_one(agent, pres_id, "presenter.swap_view")["text"] == "Audience View"
        assert not win_any(agent, pres_id, "presenter.audience_display")
        # The surviving window switches to the audience view, which shows no notes, and back.
        w.key("p")
        await_pred(lambda: win_one(agent, pres_id, PRESENT_TITLE_ROLE)["text"] == SLIDE_B, "swapped to audience view")
        assert_no_notes(agent, pres_id, "audience view after disconnect")
        w.key("p")
        await_pred(lambda: win_one(agent, pres_id, "presenter.current_title")["text"] == SLIDE_B, "swapped back to presenter view")
        # Plugged back in: the audience window opens on it again, on the same slide.
        sim(agent, "add", id=20, name="Projector", x=primary["bounds"]["width"], y=0, width=1920, height=1080, scale=1.0)
        aud_id = next(win["id"] for win in await_windows(agent, 3)["windows"] if win["title"] == "VisiDeck — Slide Show")
        await_pred(lambda: window_display(agent, aud_id) == {"id": aud_id, "display": 20, "fullscreen": True}, "audience back on the projector")
        assert win_one(agent, aud_id, PRESENT_TITLE_ROLE)["text"] == SLIDE_B
        assert win_one(agent, pres_id, "presenter.position")["text"] == "2 of 4"
        assert_no_notes(agent, aud_id, "audience after reconnect")
        w.control(f"focus-window {pres_id}")
        w.key("escape")
        await_windows(agent, 1)
        await_pred(lambda: agent.one(HEADLINE_ROLE)["text"] == SLIDE_B, "editor on slide 2 after the disconnect show")

        # --- View > Audience Display chooses the display ---
        sim(agent, "add", id=30, name="Side Monitor", x=primary["bounds"]["width"] + 1920, y=0, width=1280, height=720, scale=1.0)
        items = open_audience_display_menu(w, agent)
        assert [el["text"] for el in items] == ["Automatic", f"{primary['name']} (primary)", "Projector", "Side Monitor"], items
        w.click(*middle(items[3]))
        w.settle()
        items = open_audience_display_menu(w, agent)
        assert [bool(el.get("checked")) for el in items] == [False, False, False, True], items
        close_menu(w, agent)
        w.key("f5")
        aud_id, pres_id = show_windows(agent)
        await_pred(lambda: window_display(agent, aud_id) == {"id": aud_id, "display": 30, "fullscreen": True}, "audience full screen on the chosen display")
        assert window_display(agent, pres_id)["display"] == primary["id"]
        await_pred(lambda: win_one(agent, pres_id, "presenter.audience_display")["text"] == "Audience: Side Monitor", "presenter names the chosen display")
        # The chosen display goes while another remains: the audience moves there.
        sim(agent, "remove", id=30)
        await_pred(lambda: window_display(agent, aud_id) == {"id": aud_id, "display": 20, "fullscreen": True}, "audience moved to the projector")
        assert len(raw_win(agent, "windows")["windows"]) == 3
        assert_no_notes(agent, aud_id, "audience after moving")
        w.control(f"focus-window {pres_id}")
        w.key("escape")
        await_windows(agent, 1)

        # Turn off View > Use Presenter View with two displays: Present stays in one window.
        open_menu(w, agent, "View")
        toggle_item = next(el for el in open_items(agent) if el["role"] == "view.use_presenter_view")
        w.click(*middle(toggle_item))
        w.settle()
        w.key("f5")
        await_pred(lambda: len(agent.any(PRESENT_TITLE_ROLE)) == 1, "single-window present when setting off")
        assert len(raw_win(agent, "windows")["windows"]) == 1
        w.key("escape")
        await_pred(lambda: len(agent.any(HEADLINE_ROLE)) == 1, "returned to editor")
        assert w.quit() == 0
    finally:
        w.close()

    # --- Part 2: one display -> audience view by default, P swaps to the presenter view and back ---
    w1 = Window(binary, sock, capture_dir)
    try:
        agent1 = Agent(client, sock)
        w1.key("f5")
        await_pred(lambda: len(agent1.any(PRESENT_TITLE_ROLE)) == 1, "single-display audience view")
        assert len(raw_win(agent1, "windows")["windows"]) == 1
        w1.key("p")
        await_pred(lambda: len(agent1.any("presenter.current_title")) == 1, "swapped to single-display presenter view")
        assert agent1.one("presenter.next_title")["text"] == SLIDE_B
        assert agent1.one("presenter.swap_view")["text"] == "Audience View"
        w1.click(*middle(agent1.one("presenter.swap_view")))
        await_pred(lambda: len(agent1.any(PRESENT_TITLE_ROLE)) == 1, "button swapped back to audience view")
        w1.key("escape")
        await_pred(lambda: len(agent1.any(HEADLINE_ROLE)) == 1, "exited single-display show")
        assert w1.quit() == 0
    finally:
        w1.close()

    print("[presenter view] simulated displays: audience on a chosen or automatic display, both windows advance once, no notes in the audience tree or capture, disconnect fallback and reconnect, timer, notes sizing, blank/jump/Escape, View > Use Presenter View and the single-display P swap passed")


# Two Omarchy themes, as they ship: a dark one and a light one.
ETHEREAL_THEME = """mode = "dark"
accent = "#7d82d9"
selection = "#252e56"
muted = "#6d7db6"
background = "#060B1E"
dark_background = "#040816"
darker_background = "#030610"
lighter_background = "#131a3a"
foreground = "#ffcead"
dark_foreground = "#6d7db6"
red = "#ED5B5A"
"""
FLEXOKI_LIGHT_THEME = """mode = "light"
accent = "#205EA6"
selection = "#CECDC3"
muted = "#B7B5AC"
background = "#FFFCF0"
dark_background = "#f2efe4"
darker_background = "#e5e2d8"
lighter_background = "#E6E4D9"
foreground = "#100F0F"
dark_foreground = "#878580"
red = "#D14D41"
"""


def write_omarchy_theme(state: Path, name: str, colors: str, generation: int) -> None:
    """Switch a fake Omarchy state the way `omarchy theme set` does: the
    palette, the name, then a new generation, each replaced whole."""
    (state / "theme").mkdir(parents=True, exist_ok=True)
    for path, text in ((state / "theme" / "colors.toml", colors), (state / "theme.name", name + "\n"), (state / "theme.generation", f"{generation}\n")):
        pending = path.with_name(path.name + ".new")
        pending.write_text(text, encoding="utf-8")
        pending.replace(path)


def top_pixel(path: Path, x: int, y: int) -> tuple[int, int, int]:
    """One pixel near the top of a PNG, decoding only the rows above it."""
    data = path.read_bytes()
    pos, width, bpp = 8, 0, 3
    inflate = zlib.decompressobj()
    raw = bytearray()
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        kind, chunk = data[pos + 4 : pos + 8], data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            width, _, _, colour = struct.unpack(">IIBB", chunk[:10])
            bpp = 3 if colour == 2 else 4
        elif kind == b"IDAT":
            raw.extend(inflate.decompress(chunk))
            if len(raw) >= (y + 1) * (width * bpp + 1):
                break
    stride = width * bpp
    prev = bytes(stride)
    for row_y in range(y + 1):
        filt, src = raw[row_y * (stride + 1)], raw[row_y * (stride + 1) + 1 : (row_y + 1) * (stride + 1)]
        out = bytearray(stride)
        for i in range(stride):
            a = out[i - bpp] if i >= bpp else 0
            b, c = prev[i], prev[i - bpp] if i >= bpp else 0
            if filt == 0:
                pred = 0
            elif filt == 1:
                pred = a
            elif filt == 2:
                pred = b
            elif filt == 3:
                pred = (a + b) >> 1
            else:
                p0 = a + b - c
                pa, pb, pc = abs(p0 - a), abs(p0 - b), abs(p0 - c)
                pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
            out[i] = (src[i] + pred) & 0xFF
        prev = bytes(out)
    return tuple(prev[x * bpp : x * bpp + 3])


def ink_rows(img: "Image", bounds: dict, inset: int = 3, apart: int = 72) -> int:
    """Rows inside bounds that carry ink: any pixel well apart from the
    colour most of the box is painted (the field's or button's own)."""
    pixels = list(img.pixels(bounds, inset=inset))
    counts: dict = {}
    for _, _, p in pixels:
        counts[p] = counts.get(p, 0) + 1
    bg = max(counts, key=counts.get)
    rows = {y for _, y, p in pixels if max(abs(a - b) for a, b in zip(p, bg)) > apart}
    return (max(rows) - min(rows) + 1) if rows else 0


def check_chrome_field_text(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #99: text typed into chrome text fields is the chrome's control
    text size, not Dagda's 24-point field default. In the Comments dialog's
    field and the Selection Pane's search box, "Hello All" typed (no
    descenders) stands as tall as the "Close" and "Show All" labels beside
    it (no descenders either), within two pixels, in Light and Dark, at a
    1.5 system text scale and in Omarchy's own type size, and so does the
    search box behind a modal dialog, where it is not editable. Header &
    Footer's and Size and Position's fields are shown for the record."""
    state = tmp / "fields-omarchy"
    write_omarchy_theme(state, "ethereal", ETHEREAL_THEME, 1)
    (state / "theme" / "shell.toml").write_text("[font]\nbase-size = 14\n", encoding="utf-8")
    # The larger text scale gets a window with room for its taller dialog.
    runs = (
        ("light", {"DAGDA_APPEARANCE_SCHEME": "light"}, None),
        ("dark", {"DAGDA_APPEARANCE_SCHEME": "dark"}, None),
        ("scale-1.5", {"DAGDA_APPEARANCE_SCHEME": "light", "DAGDA_APPEARANCE_TEXT_SCALE": "1.5"}, "1600x1000"),
        ("omarchy-14", {OMARCHY_STATE_ENV: str(state)}, None),
    )
    typed = "Hello All"

    def same_height(name, field_h, label_h, shot):
        assert label_h > 0 and field_h > 0, (name, field_h, label_h, shot.path)
        assert abs(field_h - label_h) <= 2, f"{name}: typed text {field_h} px tall beside {label_h} px chrome text ({shot.path})"

    for name, env, size in runs:
        doc = tmp / f"fields-{name}.vdeck"
        shutil.copyfile(FOUR_SLIDES, doc)
        w = Window(binary, sock, capture_dir, doc, env=env, size=size)
        agent = Agent(client, sock)
        try:
            # The Comments dialog's field, typed into and left.
            click_command(w, agent, agent.one("view.comments"))
            assert agent.any("comments.panel")
            w.click(*middle(agent.one("comments.input")))
            w.settle()
            w.text(typed)
            w.key("tab")
            w.settle()
            field = agent.one("comments.input")
            assert field["text"] == typed, field
            shot = w.screenshot(f"chrome-field-comments-{name}")
            same_height(f"{name} comments", ink_rows(shot, field["bounds"]), ink_rows(shot, agent.one("comments.close")["bounds"]), shot)
            w.key("escape")
            w.settle()
            assert not agent.any("comments.panel")

            # The Selection Pane's search box.
            click_command(w, agent, agent.one("view.toggle_selection_pane"))
            await_state(lambda: agent.any("selection_pane.search"), "selection pane opened")
            w.click(*middle(agent.one("selection_pane.search")))
            w.settle()
            w.text(typed)
            w.key("tab")
            w.settle()
            search = agent.one("selection_pane.search")
            assert search["text"] == typed, search
            shot = w.screenshot(f"chrome-field-pane-search-{name}")
            same_height(f"{name} pane search", ink_rows(shot, search["bounds"]), ink_rows(shot, agent.one("selection_pane.show_all")["bounds"]), shot)

            if name in ("light", "dark"):
                # Header & Footer's footer field.
                click_command(w, agent, agent.one("insert.header_footer"))
                w.click(*middle(agent.one("header_footer.footer")))
                w.settle()
                w.click(*middle(agent.one("header_footer.footer_text")))
                w.settle()
                w.text(typed)
                w.settle()
                w.screenshot(f"chrome-field-header-footer-{name}")
                w.key("escape")
                w.settle()
                # Size and Position, for a new rectangle.
                click_command(w, agent, agent.one("insert.rectangle"))
                w.right_click(*middle(agent.one("shape.rectangle")))
                w.settle()
                w.click(*middle(next(el for el in agent.elements("object.size_position") if on_screen(el))))
                w.settle()
                assert agent.any("size.panel")
                shot = w.screenshot(f"chrome-field-size-{name}")
                # Behind the dialog the pane's search is a plain label, at the same size.
                # The backdrop dims it, so fainter ink counts.
                same_height(f"{name} pane search under a dialog", ink_rows(shot, agent.one("selection_pane.search")["bounds"], apart=24), ink_rows(shot, agent.one("selection_pane.show_all")["bounds"], apart=24), shot)
                w.key("escape")
                w.settle()
        finally:
            w.close()


def check_review_agent_edits(binary: Path, client: Path, sock: Path, capture: Path, tmp: Path) -> None:
    """Edit > Review Agent Edits (#78's settings.review.agents): unchecked,
    an agent's direct edit lands; the driver, an agent, cannot check it;
    the person checks it, and the agent's next direct edit shows as a chip
    beside the title and leaves the deck alone; unchecked again, the
    agent's edit lands. In light and dark."""
    for scheme in ("light", "dark"):
        root = tmp / ("review-agents-" + scheme)
        root.mkdir()
        config = root / "config"
        (config / "visideck").mkdir(parents=True)
        (config / "visideck" / "appearance.txt").write_text(scheme + "\n", encoding="utf-8")
        doc = root / "review.vdeck"
        write_document(doc, [(1, 2, "Quarterly plan"), (3, 4, "Backup")])
        w = Window(binary, sock, capture, doc, config_home=config)
        agent = Agent(client, sock)
        title = 2

        def toggle():
            return agent.one("edit.review_agents")

        def agent_edit(text):
            code, reply = agent.call("edits", str(title))
            assert code == 0, reply
            code, reply = agent.call("commit", str(title), "replace_text", str(reply["revision"]), "text", text)
            assert code == 0 and reply["ok"], reply
            w.settle()

        try:
            item = toggle()
            assert item["text"] == "Review Agent Edits" and not item.get("checked"), item
            agent_edit("Edited directly")
            assert agent.one(HEADLINE_ROLE)["text"] == "Edited directly"
            assert not agent.any("review.chip")

            # The driver is an agent: it cannot turn review on.
            agent.call("invoke", str(item["id"]), "activate")
            w.settle()
            assert not toggle().get("checked"), "an agent turned on review of its own edits"

            # The person checks it from the Edit menu.
            click_command(w, agent, toggle())
            assert toggle().get("checked"), toggle()
            before = agent.status()
            agent_edit("Proposed instead")
            assert agent.status() == before, "the agent's edit changed the deck"
            assert agent.one(HEADLINE_ROLE)["text"] == "Edited directly"
            chips = await_state(lambda: agent.any("review.chip") or None, "a chip for the agent's edit")
            assert [c["text"] for c in chips] == ["Title → “Proposed instead”"], chips
            w.screenshot(f"review-agent-edits-chip-{scheme}")
            w.key("alt+e")
            w.settle()
            assert on_screen(toggle()) and toggle().get("checked"), toggle()
            w.screenshot(f"review-agent-edits-menu-{scheme}")
            w.key("escape")
            w.settle()

            # Unchecked, the agent edits directly again.
            click_command(w, agent, toggle())
            assert not toggle().get("checked")
            agent_edit("Direct again")
            assert agent.one(HEADLINE_ROLE)["text"] == "Direct again"
        finally:
            w.close()


def check_desktop_appearance(binary: Path, client: Path, sock: Path, capture_dir: Path, tmp: Path) -> None:
    """Issue #65: on Omarchy the chrome and the host's menus take the
    current theme's colours, restyle within a second of a theme switch,
    View > Appearance overrides it and is remembered, and the slide,
    thumbnails and Present never change. The chrome's text and the host's
    menus take the theme's type size (shell.toml); the face itself is fixed
    on these drivers, and the unit tests check that slide text names its
    own."""
    state, config = tmp / "omarchy-state", tmp / "appearance-config"
    write_omarchy_theme(state, "ethereal", ETHEREAL_THEME, 1)
    (state / "theme" / "shell.toml").write_text("[bar]\nbase-size = 30\n\n[font]\nbase-size = 14\n", encoding="utf-8")
    # Dagda's menu rows are 30 points at its own 15-point text.
    menu_row = round(30 * 14 / 15)
    doc = tmp / "appearance.vdeck"
    shutil.copyfile(SIX_SLIDES, doc)
    env = {OMARCHY_STATE_ENV: str(state)}
    rgb = lambda h: tuple(bytes.fromhex(h))
    # Window (background) and pane (bars, rail, menu bar) of each look.
    looks = {
        "ethereal": (rgb("060B1E"), rgb("040816")),
        "flexoki-light": (rgb("FFFCF0"), rgb("F2EFE4")),
        # Dagda's sheet and surface tokens since its v0.27 theme redesign.
        "dark": (rgb("16181C"), rgb("1E2026")),
        "light": (rgb("FFFFFF"), rgb("F4F5F7")),
    }
    w = Window(binary, sock, capture_dir, doc, config_home=config, env=env)
    agent = Agent(client, sock)
    width, height = 1180, 612

    def chrome(name: str, look: str):
        """The window, the rail, the menu bar and an open host menu are the
        look's; returns the screenshot."""
        window_bg, pane = looks[look]
        image = w.screenshot(f"appearance-{name}")
        slide = agent.one(SLIDE_ROLE)["bounds"]
        stage = next(image.pixels(dict(x=slide["x"] - 10, y=slide["y"] + slide["height"] / 2, width=1, height=1)))[2]
        rail = next(image.pixels(dict(x=3, y=slide["y"] + slide["height"] - 6, width=1, height=1)))[2]
        bar = next(image.pixels(dict(x=width - 6, y=6, width=1, height=1)))[2]
        assert (stage, rail, bar) == (window_bg, pane, pane), (name, look, stage, rail, bar, image.path)
        return image

    def slide_pixels(image):
        """The slide and the thumbnails' slides, pixel for pixel."""
        sheets = [agent.one(SLIDE_ROLE)] + agent.elements("thumbnail.background")
        return [list(image.pixels(el["bounds"], inset=2)) for el in sheets]

    def open_view_menu_pixel() -> tuple[int, int, int]:
        w.key("alt+v")
        w.settle()
        # The first item has the keyboard highlight; the second shows the menu.
        item = agent.one(TOGGLE_NOTES_ROLE)
        assert on_screen(item), item
        assert item["bounds"]["height"] == menu_row, f"menu rows are not sized from the theme's type: {item}"
        image = w.screenshot("appearance-view-menu")
        b = item["bounds"]
        pixel = next(image.pixels(dict(x=b["x"] + b["width"] - 6, y=b["y"] + b["height"] - 3, width=1, height=1)))[2]
        w.key("escape")
        w.settle()
        return pixel

    def choose(key: str, role: str) -> None:
        """View > Appearance > item, from the keyboard alone."""
        w.key("alt+v")
        w.settle()
        appearance = agent.one("view.appearance")
        assert on_screen(appearance) and appearance.get("submenu"), appearance
        w.key("a")
        w.settle()
        item = agent.one(role)
        assert on_screen(item), f"Appearance did not open its submenu: {item}"
        w.key(key)
        w.settle()
        assert not on_screen(agent.one(role)), "the menu stayed open"

    def checked() -> list[str]:
        return [r for r in ("view.appearance_system", "view.appearance_light", "view.appearance_dark") if agent.one(r).get("checked")]

    def present_pixels(name: str):
        """Present's window, less its own controls."""
        w.key("f5")
        w.settle()
        assert agent.any("present.slide"), "Present did not start"
        image = w.screenshot(f"appearance-present-{name}")
        controls = [el["bounds"] for el in agent.elements() if el["role"] in ("present.previous", "present.next", "present.exit", "present.position", "present.swap_view") and on_screen(el)]
        inside = lambda x, y: any(b["x"] - 2 <= x <= b["x"] + b["width"] + 2 and b["y"] - 2 <= y <= b["y"] + b["height"] + 2 for b in controls)
        kept = [p for p in image.pixels(dict(x=0, y=0, width=image.width, height=image.height)) if not inside(p[0], p[1])]
        w.key("escape")
        w.settle()
        assert not agent.any("present.slide"), "Escape did not end Present"
        return kept

    try:
        w.control(f"resize {width}x{height}")
        w.settle()
        # Follow System is the default and, on Omarchy, is Ethereal.
        assert checked() == ["view.appearance_system"], checked()
        first = chrome("ethereal", "ethereal")
        slides = slide_pixels(first)
        assert open_view_menu_pixel() == looks["ethereal"][0], "the host menu is not Ethereal's"
        shown = present_pixels("ethereal")

        # Switching the Omarchy theme restyles the chrome within a poll,
        # without a restart, and leaves the slides alone.
        write_omarchy_theme(state, "flexoki-light", FLEXOKI_LIGHT_THEME, 2)
        started = time.monotonic()
        probe = capture_dir / "appearance-probe.png"
        while True:
            w.control(f"screenshot {probe}")
            if top_pixel(probe, width - 6, 6) == looks["flexoki-light"][1]:
                break
            assert time.monotonic() - started < 3, "the chrome did not follow the theme switch"
            time.sleep(0.02)
        restyled = time.monotonic() - started
        assert restyled < 1.5, f"restyled after {restyled:.2f}s"
        light = chrome("flexoki-light", "flexoki-light")
        assert slide_pixels(light) == slides, "a theme switch changed the slide"
        assert open_view_menu_pixel() == looks["flexoki-light"][0], "the host menu is not Flexoki Light's"
        assert present_pixels("flexoki-light") == shown, "a theme switch changed Present"

        # A half-written theme keeps the last palette.
        (state / "theme" / "colors.toml").write_text('mode = "dark"\nbackground = "#06', encoding="utf-8")
        (state / "theme.generation").write_text("3\n", encoding="utf-8")
        time.sleep(2.2)
        chrome("half-written", "flexoki-light")

        # View > Appearance > Dark overrides the desktop and is remembered.
        choose("d", "view.appearance_dark")
        assert checked() == ["view.appearance_dark"], checked()
        dark = chrome("dark", "dark")
        assert slide_pixels(dark) == slides, "Dark changed the slide"
        assert present_pixels("dark") == shown, "Dark changed Present"
        saved = config / "visideck" / "appearance.txt"
        assert saved.read_text(encoding="utf-8") == "dark\n", saved.read_text(encoding="utf-8")
        # A driver may not change it.
        agent.call("invoke", str(agent.one("view.appearance_light")["id"]), "activate")
        w.settle()
        assert checked() == ["view.appearance_dark"], checked()
        assert w.quit() == 0

        # The next launch starts in Dark, whatever the desktop shows.
        write_omarchy_theme(state, "ethereal", ETHEREAL_THEME, 4)
        w = Window(binary, sock, capture_dir, doc, config_home=config, env=env)
        w.control(f"resize {width}x{height}")
        w.settle()
        assert checked() == ["view.appearance_dark"], checked()
        chrome("dark-again", "dark")
        choose("l", "view.appearance_light")
        assert slide_pixels(chrome("light", "light")) == slides, "Light changed the slide"
        choose("f", "view.appearance_system")
        assert checked() == ["view.appearance_system"], checked()
        assert slide_pixels(chrome("follow-again", "ethereal")) == slides
        assert saved.read_text(encoding="utf-8") == "system\n"
        assert w.quit() == 0

        # Without Omarchy, Follow System is the system's light or dark.
        w = Window(binary, sock, capture_dir, doc, config_home=config)
        w.control(f"resize {width}x{height}")
        # The chrome is VisiDeck's own size here, not the theme's, so the
        # slide is laid out afresh: light and dark must still draw it alike.
        plain = None
        for scheme in ("light", "dark"):
            w.control(f"appearance scheme={scheme}")
            w.settle()
            shown_here = slide_pixels(chrome(f"system-{scheme}", scheme))
            assert plain is None or shown_here == plain, "the system's scheme changed the slide"
            plain = shown_here
        assert w.quit() == 0
    finally:
        w.close()
    print(f"[appearance] the chrome and host menus followed a fake Omarchy theme and its type size, restyled {restyled:.2f}s after a switch, kept the last palette over a half-written one, and View > Appearance (keyboard, remembered) overrode it; the slide, thumbnails and Present stayed pixel-identical")


def main() -> int:
    if len(sys.argv) < 5:
        print(__doc__, file=sys.stderr)
        return 2
    binary, normal, client, measure = (Path(p).resolve() for p in sys.argv[1:5])
    os.environ[OMARCHY_STATE_ENV] = ""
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
            document = tmp / f"{name}.vdeck"
            write_document(document, slides)
            window = Window(binary, sock, capture_dir, document)
            HighIds(name, window, Agent(client, sock), Metrics(measure), slides).run()
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        for size in (50, CAPACITY - 1):
            document = tmp / f"deck-{size}.vdeck"
            write_document(document, [(2 * i - 1, 2 * i, f"Slide {i}") for i in range(1, size + 1)])
            window = Window(binary, sock, capture_dir, document)
            agent = Agent(client, sock)
            if size == 50:
                check_fifty_slides(window, agent)
            else:
                CompactMenu(window, agent, Metrics(measure)).check_capacity(document)
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        # A deck that has grown to four slides.
        window = Window(binary, sock, capture_dir, FOUR_SLIDES)
        FourSlides(window, Agent(client, sock), Metrics(measure)).run()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        window = Window(binary, sock, capture_dir, FOUR_SLIDES)
        MoveSlide(window, Agent(client, sock), Metrics(measure)).run()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        # Save, on a copy of the fixture in a directory of its own.
        with tempfile.TemporaryDirectory() as save_dir:
            copy = Path(save_dir) / "copy — café.vdeck"
            shutil.copyfile(FOUR_SLIDES, copy)
            copy.chmod(0o660)
            for step in ("edit", "reopened", "failure"):
                window = Window(binary, sock, capture_dir, copy, umask=0o077)
                saving = SaveDocument(window, Agent(client, sock), Metrics(measure))
                getattr(saving, step)(copy)
                if step != "failure":
                    code = window.quit()
                    window = None
                    assert code == 0 and not sock.exists(), (code, sock.exists())
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        check_multiline_document(binary, client, sock, capture_dir, tmp / "multiline.vdeck")
        with tempfile.TemporaryDirectory() as six_dir:
            copy = Path(six_dir) / "project update.vdeck"
            shutil.copyfile(SIX_SLIDES, copy)
            for step in ("edit", "reopened"):
                window = Window(binary, sock, capture_dir, copy)
                getattr(SixSlides(window, Agent(client, sock), Metrics(measure)), step)(copy)
                code = window.quit()
                window = None
                assert code == 0 and not sock.exists(), (code, sock.exists())
        with tempfile.TemporaryDirectory() as dup_dir:
            copy = Path(dup_dir) / "project update.vdeck"
            shutil.copyfile(SIX_SLIDES, copy)
            for step in ("edit", "reopened"):
                window = Window(binary, sock, capture_dir, copy)
                getattr(Duplicate(window, Agent(client, sock), Metrics(measure)), step)(copy)
                code = window.quit()
                window = None
                assert code == 0 and not sock.exists(), (code, sock.exists())
        with tempfile.TemporaryDirectory() as menu_dir:
            copy = Path(menu_dir) / "project update.vdeck"
            shutil.copyfile(SIX_SLIDES, copy)
            window = Window(binary, sock, capture_dir, copy)
            CompactMenu(window, Agent(client, sock), Metrics(measure)).run(copy, capture_dir)
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        with tempfile.TemporaryDirectory() as present_dir:
            copy = Path(present_dir) / "project update.vdeck"
            shutil.copyfile(SIX_SLIDES, copy)
            window = Window(binary, sock, capture_dir, copy, driven_clock=True)
            PresentMode(window, Agent(client, sock), Metrics(measure)).run(copy, capture_dir)
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        window = Window(binary, sock, capture_dir)
        check_delete(window, Agent(client, sock), Metrics(measure))
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        window = Window(normal, sock, capture_dir)
        menu_keeps_the_caret(window, Agent(client, sock), Metrics(measure))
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
            dest = Path(docs) / "new deck — café.vdeck"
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
            a, b = Path(docs) / "a.vdeck", Path(docs) / "b — café.vdeck"
            shutil.copyfile(FOUR_SLIDES, a)
            window = Window(binary, sock, capture_dir, a, save_as_file=choice)
            saving = SaveAs(window, Agent(client, sock), Metrics(measure), choice)
            saving.from_a_to_b(a, b, Path(docs) / "not-here" / "c.vdeck")
            saving.shortcut_keeps_the_caret(Path(docs) / "c — shortcut.vdeck")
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
        check_normal_status_bar(normal, client, sock, capture_dir)
        window = Window(binary, sock, capture_dir)
        AddButton(window, Agent(client, sock), Metrics(measure)).run()
        code = window.quit()
        window = None
        assert code == 0 and not sock.exists(), (code, sock.exists())
        for case in ("agent_invokes", "person_clicks", "enter", "space"):
            window = Window(binary, sock, capture_dir)
            scenario = ButtonWhileComposing(window, Agent(client, sock), Metrics(measure))
            if case in ("enter", "space"):
                scenario.keyboard(case)
            else:
                getattr(scenario, case)()
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        gaps = tmp / "gaps.vdeck"
        write_document(gaps, GAPS)
        for name, document, expected in (("live-add", None, 6), ("live-add-gap", gaps, 4)):
            window = Window(binary, sock, capture_dir, document, add_file)
            LiveAdd(name, window, Agent(client, sock), Metrics(measure), expected).run()
            code = window.quit()
            window = None
            assert code == 0 and not sock.exists(), (code, sock.exists())
        check_bullet_editing(binary, client, sock, capture_dir)
        check_bullet_presentation(normal, client, sock, capture_dir, tmp)
        check_present_fullscreen_controls(binary, client, sock, capture_dir, tmp)
        check_thumbnails(binary, client, sock, capture_dir, tmp)
        check_slide_history_and_edit_menu(binary, client, sock, capture_dir, tmp)
        check_editor_features(binary, client, sock, capture_dir, tmp)
        check_sorter(binary, client, sock, capture_dir, tmp)
        check_slide_master(binary, client, sock, capture_dir, tmp)
        check_pptx_template(binary, client, sock, capture_dir, tmp)
        check_mixed_bidi_body(binary, client, sock, capture_dir)
        check_text_format(binary, client, sock, capture_dir, tmp)
        check_paragraph_format(binary, client, sock, capture_dir, tmp)
        check_themes(binary, client, sock, capture_dir, tmp)
        check_slide_layouts(binary, client, sock, capture_dir, tmp)
        check_placeholder_layouts(binary, client, sock, capture_dir, tmp)
        check_hide_slides(binary, client, sock, capture_dir, tmp)
        check_slide_backgrounds(binary, client, sock, capture_dir, tmp)
        check_slide_size(binary, client, sock, capture_dir, tmp)
        check_custom_slide_size(binary, client, sock, capture_dir, tmp)
        check_background_graphics(binary, client, sock, capture_dir, tmp)
        check_header_footer(binary, client, sock, capture_dir, tmp)
        check_comments(binary, client, sock, capture_dir, tmp)
        check_agent_plan_review(binary, client, sock, capture_dir, tmp)
        check_layers(binary, client, sock, capture_dir, tmp)
        check_shapes(binary, client, sock, capture_dir, tmp)
        check_level_line(binary, client, sock, capture_dir, tmp)
        check_shape_text(binary, client, sock, capture_dir, tmp)
        check_picture_fill(binary, client, sock, capture_dir, tmp)
        check_crop_and_size(binary, client, sock, capture_dir, tmp)
        check_alt_text(binary, client, sock, capture_dir, tmp)
        check_more_shapes(binary, client, sock, capture_dir, tmp)
        check_key_dispatch(binary, client, sock, capture_dir, tmp)
        check_font_family_pixels(binary, client, sock, capture_dir, tmp)
        check_long_body_wraps(binary, client, sock, capture_dir, tmp)
        check_captioned_photo(binary, client, sock, capture_dir, tmp)
        check_multi_selection(binary, client, sock, capture_dir, tmp)
        check_box_drag(binary, client, sock, capture_dir, tmp)
        check_object_lock(binary, client, sock, capture_dir, tmp)
        check_groups(binary, client, sock, capture_dir, tmp)
        check_rotate_flip(binary, client, sock, capture_dir, tmp)
        check_group_menus_and_pane_drag(binary, client, sock, capture_dir, tmp)
        check_group_ribbon_icons(binary, client, sock, capture_dir, tmp)
        check_stack_layout(binary, client, sock, capture_dir, tmp)
        check_box_layout(binary, client, sock, capture_dir, tmp)
        check_export_pdf(binary, client, sock, capture_dir, tmp)
        check_export_pptx(binary, client, sock, capture_dir, tmp)
        check_export_png(binary, client, sock, capture_dir, tmp)
        check_text_placement(binary, client, sock, capture_dir, tmp)
        check_file_lifecycle(binary, client, sock, capture_dir, tmp)
        check_crash_recovery(binary, normal, client, capture_dir, tmp)
        check_status_bar(binary, client, sock, capture_dir, tmp)
        check_notes_pane(binary, normal, client, sock, capture_dir, tmp)
        check_word_editing(binary, client, sock, capture_dir)
        check_picture_drop(binary, normal, client, sock, capture_dir, tmp)
        check_help_menu(binary, normal, client, sock, capture_dir, tmp)
        check_modal_dialogs(binary, client, sock, capture_dir, tmp)
        check_window_design(binary, client, sock, capture_dir)
        check_plain_text_paste(binary, client, sock, capture_dir, tmp)
        check_placeholder_frames(binary, client, sock, capture_dir, tmp)
        check_dagda_v011_keyboard(binary, client, sock, capture_dir, tmp)
        check_text_box_context_menu(binary, client, sock, capture_dir, tmp)
        check_picture_context_menu(binary, client, sock, capture_dir, tmp)
        check_slide_context_menu(binary, client, sock, capture_dir, tmp)
        check_text_editing_context_menu(binary, client, sock, capture_dir, tmp)
        check_rail_and_sorter_context_menu(binary, client, sock, capture_dir, tmp)
        check_format_painter(binary, client, sock, capture_dir, tmp)
        check_zoom_and_fit(binary, client, sock, capture_dir, tmp)
        check_selection_pane(binary, client, sock, capture_dir, tmp)
        check_selection_pane_names(binary, client, sock, capture_dir, tmp)
        check_selection_pane_tree(binary, capture_dir, tmp)
        check_insert_symbol(binary, client, sock, capture_dir, tmp)
        check_escape_ends_text_editing(binary, client, sock, capture_dir, tmp)
        check_find_and_replace(binary, client, sock, capture_dir, tmp)
        check_grid_and_guides(binary, client, sock, capture_dir, tmp)
        check_snap_and_ruler(binary, client, sock, capture_dir, tmp)
        check_presenter_view(binary, client, sock, capture_dir, tmp)
        check_desktop_appearance(binary, client, sock, capture_dir, tmp)
        check_chrome_field_text(binary, client, sock, capture_dir, tmp)
        check_review_agent_edits(binary, client, sock, capture_dir, tmp)
        print("All window acceptance checks passed.")
        return 0
    finally:
        if window is not None:
            window.close()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
