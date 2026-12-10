// Desktop appearance (#65): the chrome around the slides follows the
// desktop's colour theme and interface font.
//
// View > Appearance chooses Follow System (the default), Light or Dark,
// and the choice is kept in ~/.config/visideck/appearance.txt. Follow
// System on Omarchy uses the current Omarchy theme
// (~/.local/state/omarchy/current/theme/colors.toml) and font; elsewhere
// it follows the light/dark mode and accent Dagda reports.
//
// Only the chrome changes: the window, toolbar, rail, panes, dialogs and
// the host's menus and pickers (through App.palette). Slides, thumbnails'
// slide pictures, Present, Presenter View and exports keep the deck's own
// theme.
//
// The palette. A watcher here reads Omarchy's files and hands the host
// thread a Desktop_Palette; desktop_palette is the one place the chrome
// asks for it. Dagda v0.17 reports Omarchy's palette too (dagda#308), but
// VisiDeck keeps its own reader: Dagda's palette has no darker_background
// (VisiDeck's fields), lifts short text straight to black or white where
// VisiDeck makes the least change that reaches 4.5:1, does not lift
// borders, the accent or the focus ring to 3:1, misses an edit of
// colors.toml that does not bump theme.generation, and on a headless run
// reads a theme only from DAGDA_OMARCHY_STATE_HOME, a whole state root.
//
// The font. While VisiDeck follows Omarchy the host follows the desktop's
// interface font (App.follow_desktop_font, dagda#307), so every button,
// menu, field, tooltip and label of the chrome is drawn in it, at
// Omarchy's own type sizes (theme/shell.toml), and the host reloads it when
// the desktop changes it. Slide text keeps its face (content_font.odin).
package main

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "dagda:dagda"
import "dagda:dagda/controls"
import "dagda:dagda/sdlhost"
import aw "../atomic_write"

Appearance_Choice :: enum u8 {
	Follow_System,
	Light,
	Dark,
}

// The words appearance.txt holds.
APPEARANCE_CHOICE_WORDS :: [Appearance_Choice]string {
	.Follow_System = "system",
	.Light         = "light",
	.Dark          = "dark",
}

// The test seam for Omarchy's state: the directory that holds
// theme.name, theme.generation and theme/colors.toml. Set to a directory
// to follow a fake theme there; set but empty to ignore Omarchy.
OMARCHY_STATE_ENV :: "VISIDECK_OMARCHY_STATE"

// The watcher looks at the state at most this often.
DESKTOP_POLL :: time.Second

DESKTOP_FAMILY_MAX :: 128
DESKTOP_PATH_MAX :: 1024

// Omarchy's shell sets its body text at the theme's [font] base-size,
// 12 pixels unless a theme says otherwise, and small text at 0.917 of it.
OMARCHY_FONT_BASE :: 12
OMARCHY_SMALL_SCALE :: 0.917

// Desktop_Palette is the desktop's theme in VisiDeck's semantic terms,
// whatever it came from. omarchy_palette builds one; desktop_palette_raise
// lifts its text to 4.5:1 and its borders, accent and focus to 3:1.
Desktop_Palette :: struct {
	dark:           bool,
	window:         dagda.Color, // behind the slide
	pane:           dagda.Color, // toolbar, rail, notes, status bar, menu bar
	raised:         dagda.Color, // dialogs, menus and popups
	sunken:         dagda.Color, // fields
	hover:          dagda.Color,
	control:        dagda.Color, // a neutral button face
	border:         dagda.Color,
	border_strong:  dagda.Color,
	text:           dagda.Color,
	text_dim:       dagda.Color,
	accent:         dagda.Color,
	accent_text:    dagda.Color, // text on accent
	selection:      dagda.Color,
	selection_text: dagda.Color,
	focus:          dagda.Color,
	danger:         dagda.Color,
	danger_text:    dagda.Color,
	// A command that is not available: the text, faded toward the pane
	// (DISABLED_FADE) and kept at 4.5:1 like dim text, so it reads as off
	// rather than as a second colour, whatever the theme's muted colour is.
	text_disabled:  dagda.Color,
}

TEXT_CONTRAST :: 4.5
BORDER_CONTRAST :: 3.0
// How far disabled text fades from the text toward the pane before it is
// lifted back to TEXT_CONTRAST.
DISABLED_FADE :: 0.5

// --- Colour arithmetic ---

desktop_channel :: proc(v: u8) -> f64 {
	c := f64(v) / 255
	return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4)
}

// desktop_luminance is WCAG relative luminance.
desktop_luminance :: proc(c: dagda.Color) -> f64 {
	return 0.2126 * desktop_channel(c.r) + 0.7152 * desktop_channel(c.g) + 0.0722 * desktop_channel(c.b)
}

// desktop_contrast is the WCAG contrast ratio of two opaque colours.
desktop_contrast :: proc(a, b: dagda.Color) -> f64 {
	la, lb := desktop_luminance(a), desktop_luminance(b)
	return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

desktop_min_contrast :: proc(fg: dagda.Color, bgs: []dagda.Color) -> f64 {
	worst := f64(21)
	for bg in bgs { worst = min(worst, desktop_contrast(fg, bg)) }
	return worst
}

// desktop_mix is a + (b - a) * t, opaque.
desktop_mix :: proc(a, b: dagda.Color, t: f32) -> dagda.Color {
	k := clamp(t, 0, 1)
	m :: proc(x, y: u8, k: f32) -> u8 { return u8(math.round(f32(x) + (f32(y) - f32(x)) * k)) }
	return {m(a.r, b.r, k), m(a.g, b.g, k), m(a.b, b.b, k), 255}
}

DESKTOP_WHITE :: dagda.Color{255, 255, 255, 255}
DESKTOP_BLACK :: dagda.Color{0, 0, 0, 255}

// desktop_raise returns fg, or the least change of it toward white
// (lighten) or black that reaches target against every one of bgs. When
// that direction cannot reach it, the other is tried, and failing both
// the better extreme is returned.
desktop_raise :: proc(fg: dagda.Color, bgs: []dagda.Color, target: f64, lighten: bool) -> dagda.Color {
	if desktop_min_contrast(fg, bgs) >= target { return fg }
	ends := [2]dagda.Color{lighten ? DESKTOP_WHITE : DESKTOP_BLACK, lighten ? DESKTOP_BLACK : DESKTOP_WHITE}
	for end in ends {
		for step in 1 ..= 40 {
			c := desktop_mix(fg, end, f32(step) / 40)
			if desktop_min_contrast(c, bgs) >= target { return c }
		}
	}
	return desktop_min_contrast(ends[0], bgs) >= desktop_min_contrast(ends[1], bgs) ? ends[0] : ends[1]
}

// desktop_on picks black or white text, whichever reads better on bg.
desktop_on :: proc(bg: dagda.Color) -> dagda.Color {
	return desktop_contrast(DESKTOP_WHITE, bg) >= desktop_contrast(DESKTOP_BLACK, bg) ? DESKTOP_WHITE : DESKTOP_BLACK
}

// desktop_palette_raise keeps every colour a theme chose that already
// reads, and lifts the rest: text and dim text to 4.5:1 on every surface
// they sit on, borders, the accent and the focus ring to 3:1 on the
// window and panes.
desktop_palette_raise :: proc(p: Desktop_Palette) -> Desktop_Palette {
	out := p
	light := p.dark
	surfaces := [?]dagda.Color{p.window, p.pane, p.raised, p.sunken, p.hover, p.control}
	panes := [?]dagda.Color{p.window, p.pane, p.raised}
	out.text = desktop_raise(p.text, surfaces[:], TEXT_CONTRAST, light)
	out.text_dim = desktop_raise(p.text_dim, panes[:], TEXT_CONTRAST, light)
	// Disabled text sits on the panes, on a disabled field's face, and as
	// placeholder or muted label text on filled controls.
	off := [?]dagda.Color{p.window, p.pane, p.raised, p.sunken, p.control}
	out.text_disabled = desktop_raise(desktop_mix(out.text, p.pane, DISABLED_FADE), off[:], TEXT_CONTRAST, light)
	sel := [1]dagda.Color{p.selection}
	out.selection_text = desktop_raise(p.selection_text, sel[:], TEXT_CONTRAST, light)
	out.border = desktop_raise(p.border, panes[:], BORDER_CONTRAST, light)
	out.border_strong = desktop_raise(p.border_strong, panes[:], BORDER_CONTRAST, light)
	if desktop_min_contrast(out.border_strong, panes[:]) < desktop_min_contrast(out.border, panes[:]) {
		out.border_strong = out.border
	}
	out.accent = desktop_raise(p.accent, panes[:], BORDER_CONTRAST, light)
	out.focus = desktop_raise(p.focus, panes[:], BORDER_CONTRAST, light)
	out.danger = desktop_raise(p.danger, panes[:], TEXT_CONTRAST, light)
	on_accent := [1]dagda.Color{out.accent}
	out.accent_text = desktop_raise(desktop_on(out.accent), on_accent[:], TEXT_CONTRAST, light)
	out.danger_text = desktop_on(out.danger)
	return out
}

// desktop_tokens fills dagda/controls tokens from a palette: the sizes
// are the built-in ones, every colour is the palette's.
desktop_tokens :: proc(p: Desktop_Palette, scale: f32, high_contrast: bool) -> controls.Tokens {
	t := controls.tokens(p.dark ? .Dark : .Light, scale, false)
	toward := p.dark ? DESKTOP_WHITE : DESKTOP_BLACK
	t.sheet = p.window
	t.surface = p.pane
	t.surface_raised = p.raised
	t.surface_sunken = p.sunken
	t.border = p.border
	t.border_strong = p.border_strong
	t.text = p.text
	t.text_muted = p.text_dim
	t.text_on_accent = p.accent_text
	t.accent = p.accent
	t.accent_hover = desktop_mix(p.accent, toward, 0.12)
	t.accent_pressed = desktop_mix(p.accent, toward, 0.24)
	t.control = p.control
	t.control_hover = desktop_mix(p.control, p.text, 0.08)
	t.control_pressed = desktop_mix(p.control, p.text, 0.14)
	t.selection = p.selection
	t.selection_text = p.selection_text
	t.hover = p.hover
	t.danger = p.danger
	t.danger_text = p.danger_text
	t.focus = p.focus
	if high_contrast {
		t.high_contrast = true
		t.border = t.border_strong
		t.text_muted = t.text
	}
	return t
}

// desktop_tokens_with_accent is the built-in tokens with the system's
// accent colour, kept at 3:1 on the window and panes.
desktop_tokens_with_accent :: proc(base: controls.Tokens, accent: dagda.Color) -> controls.Tokens {
	t := base
	dark := t.scheme == .Dark
	panes := [?]dagda.Color{t.sheet, t.surface, t.surface_raised}
	a := accent
	a.a = 255
	a = desktop_raise(a, panes[:], BORDER_CONTRAST, dark)
	toward := dark ? DESKTOP_WHITE : DESKTOP_BLACK
	t.accent = a
	t.accent_hover = desktop_mix(a, toward, 0.12)
	t.accent_pressed = desktop_mix(a, toward, 0.24)
	t.focus = a
	on := [1]dagda.Color{a}
	t.text_on_accent = desktop_raise(desktop_on(a), on[:], TEXT_CONTRAST, dark)
	return t
}

// --- Omarchy ---

Omarchy_Key :: enum u8 {
	Accent,
	Selection,
	Muted,
	Background,
	Dark_Background,
	Darker_Background,
	Lighter_Background,
	Foreground,
	Dark_Foreground,
	Red,
	Blue,
}

OMARCHY_KEY_NAMES :: [Omarchy_Key]string {
	.Accent             = "accent",
	.Selection          = "selection",
	.Muted              = "muted",
	.Background         = "background",
	.Dark_Background    = "dark_background",
	.Darker_Background  = "darker_background",
	.Lighter_Background = "lighter_background",
	.Foreground         = "foreground",
	.Dark_Foreground    = "dark_foreground",
	.Red                = "red",
	.Blue               = "blue",
}

// Omarchy_Colors is what colors.toml said. A key it did not give, or
// gave as something other than a colour, is nil.
Omarchy_Colors :: struct {
	dark:   Maybe(bool), // mode = "dark" or "light"
	colors: [Omarchy_Key]Maybe(dagda.Color),
}

// omarchy_parse_hex reads "#rrggbb" or "#rrggbbaa" (alpha ignored).
omarchy_parse_hex :: proc(s: string) -> (c: dagda.Color, ok: bool) {
	t := s
	if strings.has_prefix(t, "#") { t = t[1:] }
	if len(t) != 6 && len(t) != 8 { return }
	digit :: proc(ch: u8) -> (u8, bool) {
		switch ch {
		case '0' ..= '9': return ch - '0', true
		case 'a' ..= 'f': return ch - 'a' + 10, true
		case 'A' ..= 'F': return ch - 'A' + 10, true
		}
		return 0, false
	}
	v: [3]u8
	for i in 0 ..< 3 {
		hi, ok_hi := digit(t[2 * i])
		lo, ok_lo := digit(t[2 * i + 1])
		if !ok_hi || !ok_lo { return }
		v[i] = hi << 4 | lo
	}
	for i in 6 ..< len(t) {
		if _, ok_d := digit(t[i]); !ok_d { return }
	}
	return {v[0], v[1], v[2], 255}, true
}

// omarchy_toml_value reads the value after "key =": a quoted string
// (is_string) or a bare value, either followed only by a comment. An
// unterminated string, which is what a half-written file ends with, is
// not valid.
omarchy_toml_value :: proc(raw: string) -> (value: string, is_string: bool, valid: bool) {
	s := strings.trim_space(raw)
	if len(s) == 0 { return "", false, false }
	if s[0] == '"' || s[0] == '\'' {
		quote := s[0]
		i := 1
		for i < len(s) && s[i] != quote {
			if quote == '"' && s[i] == '\\' { i += 1 }
			i += 1
		}
		if i >= len(s) { return "", false, false }
		after := strings.trim_space(s[i + 1:])
		if len(after) > 0 && after[0] != '#' { return "", false, false }
		return s[1:i], true, true
	}
	if hash := strings.index_byte(s, '#'); hash >= 0 { s = strings.trim_space(s[:hash]) }
	if len(s) == 0 || strings.index_any(s, "\"'=") >= 0 { return "", false, false }
	return s, false, true
}

// omarchy_parse_colors reads colors.toml. ok means the file is whole and
// gives at least background and foreground: every line is blank, a
// comment, a table header or key = value. Other keys and tables are
// ignored, and a known key whose value is not a colour counts as missing.
omarchy_parse_colors :: proc(text: string) -> (out: Omarchy_Colors, ok: bool) {
	names := OMARCHY_KEY_NAMES
	rest := text
	for len(rest) > 0 {
		line := rest
		if nl := strings.index_byte(rest, '\n'); nl >= 0 {
			line, rest = rest[:nl], rest[nl + 1:]
		} else {
			rest = ""
		}
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' { continue }
		if s[0] == '[' {
			if !strings.has_suffix(s, "]") { return {}, false }
			continue
		}
		eq := strings.index_byte(s, '=')
		if eq <= 0 { return {}, false }
		key := strings.trim_space(s[:eq])
		value, is_string, valid := omarchy_toml_value(s[eq + 1:])
		if !valid { return {}, false }
		if !is_string { continue }
		if key == "mode" {
			switch strings.to_lower(value, context.temp_allocator) {
			case "dark":  out.dark = true
			case "light": out.dark = false
			}
			continue
		}
		for name, k in names {
			if key != name { continue }
			if color, is_color := omarchy_parse_hex(value); is_color { out.colors[k] = color }
		}
	}
	_, has_bg := out.colors[.Background].?
	_, has_fg := out.colors[.Foreground].?
	return out, has_bg && has_fg
}

// omarchy_palette maps Omarchy's colours onto the chrome the way Strata
// does (docs/themes.md, "Omarchy Quattro"): the window is background,
// panes and bars dark_background, hover lighter_background, borders
// muted, selection selection, accent accent. A missing colour is derived
// from background and foreground. The result is raised to the contrast
// floors.
omarchy_palette :: proc(c: Omarchy_Colors) -> Desktop_Palette {
	bg := c.colors[.Background].? or_else DESKTOP_WHITE
	fg := c.colors[.Foreground].? or_else DESKTOP_BLACK
	dark := c.dark.? or_else (desktop_luminance(bg) < desktop_luminance(fg))
	deep := dark ? DESKTOP_BLACK : fg
	p: Desktop_Palette
	p.dark = dark
	p.window = bg
	p.pane = c.colors[.Dark_Background].? or_else desktop_mix(bg, deep, dark ? 0.25 : 0.04)
	p.sunken = c.colors[.Darker_Background].? or_else desktop_mix(bg, deep, dark ? 0.45 : 0.08)
	p.hover = c.colors[.Lighter_Background].? or_else desktop_mix(bg, fg, 0.08)
	p.raised = bg
	// Fields, dropdowns and neutral dialog buttons sit on the lighter
	// surface, as Strata's controls do, so they read as filled rather than
	// blending into the pane.
	p.control = p.hover
	p.text = fg
	p.text_dim = c.colors[.Dark_Foreground].? or_else desktop_mix(fg, bg, 0.4)
	p.accent = c.colors[.Accent].? or_else (c.colors[.Blue].? or_else fg)
	p.selection = c.colors[.Selection].? or_else desktop_mix(bg, p.accent, 0.3)
	p.selection_text = fg
	p.border = c.colors[.Muted].? or_else desktop_mix(bg, fg, 0.35)
	p.border_strong = desktop_mix(p.border, fg, 0.35)
	p.focus = p.accent
	p.danger = c.colors[.Red].? or_else (dark ? dagda.Color{239, 83, 80, 255} : dagda.Color{198, 40, 40, 255})
	return desktop_palette_raise(p)
}

// omarchy_state_dir is where Omarchy keeps the current theme, or "" when
// Omarchy is not to be followed: OMARCHY_STATE_ENV when set, otherwise
// ~/.local/state/omarchy/current in a windowed run. A headless run
// (--snap, --tree) ignores the desktop unless the variable names a
// state, so its pictures stay the same on every machine.
omarchy_state_dir :: proc(headless: bool, allocator := context.allocator) -> string {
	if dir, set := os.lookup_env(OMARCHY_STATE_ENV, allocator); set {
		return dir
	}
	if headless { return "" }
	home, has_home := os.lookup_env("HOME", context.temp_allocator)
	if !has_home || home == "" { return "" }
	return filepath.join({home, ".local", "state", "omarchy", "current"}, allocator) or_else ""
}

// omarchy_read reads the current theme's palette. present is false when
// the state directory is gone (Omarchy is not there); ok is false when
// colors.toml is missing, invalid or half-written, and the caller keeps
// the palette it had.
omarchy_read :: proc(dir: string) -> (p: Desktop_Palette, present: bool, ok: bool) {
	if dir == "" || !os.is_dir(dir) { return {}, false, false }
	path := filepath.join({dir, "theme", "colors.toml"}, context.temp_allocator) or_else ""
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil { return {}, true, false }
	defer delete(bytes)
	colors, valid := omarchy_parse_colors(string(bytes))
	if !valid { return {}, true, false }
	return omarchy_palette(colors), true, true
}

// --- The interface font's sizes ---

// omarchy_parse_font_sizes reads the [font] table of Omarchy's
// shell.toml: body and small text in pixels, as the shell computes them
// (base-size, then the body and body-small overrides). ok is false when
// the table gives nothing, and the sizes are Omarchy's defaults.
omarchy_parse_font_sizes :: proc(text: string) -> (body, small: f32, ok: bool) {
	base, body_px, small_px := -1, -1, -1
	in_font := false
	rest := text
	for len(rest) > 0 {
		line := rest
		if nl := strings.index_byte(rest, '\n'); nl >= 0 {
			line, rest = rest[:nl], rest[nl + 1:]
		} else {
			rest = ""
		}
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' { continue }
		if s[0] == '[' {
			in_font = strings.trim_space(strings.trim(s, "[]")) == "font"
			continue
		}
		if !in_font { continue }
		eq := strings.index_byte(s, '=')
		if eq <= 0 { continue }
		key := strings.trim_space(s[:eq])
		value, is_string, valid := omarchy_toml_value(s[eq + 1:])
		if !valid || is_string { continue }
		n, number := strconv.parse_int(value, 10)
		if !number || n < 1 || n > 96 { continue }
		switch key {
		case "base-size":  base = n
		case "body":       body_px = n
		case "body-small": small_px = n
		}
	}
	ok = base > 0 || body_px > 0 || small_px > 0
	if base < 1 { base = OMARCHY_FONT_BASE }
	if body_px < 1 { body_px = max(1, int(math.round(f32(base)))) }
	if small_px < 1 { small_px = max(1, int(math.round(f32(base) * OMARCHY_SMALL_SCALE))) }
	return f32(body_px), f32(small_px), ok
}

// omarchy_font_sizes reads the current theme's sizes, or Omarchy's
// defaults when it has no shell.toml.
omarchy_font_sizes :: proc(dir: string) -> (body, small: f32) {
	path := filepath.join({dir, "theme", "shell.toml"}, context.temp_allocator) or_else ""
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		body, small, _ = omarchy_parse_font_sizes("")
		return
	}
	defer delete(bytes)
	body, small, _ = omarchy_parse_font_sizes(string(bytes))
	return
}

// --- The watcher ---

File_Stamp :: struct {
	exists: bool,
	size:   i64,
	mtime:  i64,
	inode:  u128,
}

Desktop_Stamp :: struct {
	generation, colors, dir: File_Stamp,
}

desktop_file_stamp :: proc(path: string) -> File_Stamp {
	info, err := os.stat(path, context.allocator)
	if err != nil { return {} }
	defer os.file_info_delete(info, context.allocator)
	return {exists = true, size = info.size, mtime = time.time_to_unix_nano(info.modification_time), inode = info.inode}
}

// desktop_stamp is three stats: the generation Omarchy bumps on every
// switch, colors.toml (an edit in place does not bump the generation),
// and the state directory itself.
desktop_stamp :: proc(dir: string) -> Desktop_Stamp {
	gen := filepath.join({dir, "theme.generation"}, context.allocator) or_else ""
	defer delete(gen)
	colors := filepath.join({dir, "theme", "colors.toml"}, context.allocator) or_else ""
	defer delete(colors)
	return {generation = desktop_file_stamp(gen), colors = desktop_file_stamp(colors), dir = desktop_file_stamp(dir)}
}

// What the watcher hands the host thread.
Desktop_Snapshot :: struct {
	present: bool, // the state directory exists
	palette: Maybe(Desktop_Palette),
}

Desktop_Watch :: struct {
	mutex:    sync.Mutex,
	cond:     sync.Cond,
	stopping: bool,
	worker:   ^thread.Thread,
	handle:   sdlhost.Rebuild_Handle,
	dir:      string,
	stamp:    Desktop_Stamp,
	// Written by the watcher under mutex; ready says the host has not
	// taken it yet, and is all the host reads on a frame with no change.
	next:      Desktop_Snapshot,
	published: bool,
	ready:     bool,
}

desktop_worker :: proc(watch: ^Desktop_Watch) {
	first := true
	for {
		sync.mutex_lock(&watch.mutex)
		if !first && !watch.stopping {
			_ = sync.cond_wait_with_timeout(&watch.cond, &watch.mutex, DESKTOP_POLL)
		}
		stopping := watch.stopping
		sync.mutex_unlock(&watch.mutex)
		if stopping { return }
		stamp := desktop_stamp(watch.dir)
		if !first && stamp == watch.stamp { continue }
		watch.stamp = stamp
		first = false
		snap: Desktop_Snapshot
		palette, present, ok := omarchy_read(watch.dir)
		snap.present = present
		if ok { snap.palette = palette }
		free_all(context.temp_allocator)
		sync.mutex_lock(&watch.mutex)
		// A half-written theme keeps what the host has.
		if !ok && present {
			snap.palette = watch.next.palette
		}
		// Omarchy rewrites several files for one switch: only a change in
		// what the chrome would show is news.
		news := !watch.published || !desktop_snapshot_same(&snap, &watch.next)
		if news {
			watch.next = snap
			watch.published = true
			sync.atomic_store(&watch.ready, true)
		}
		handle := watch.handle
		sync.mutex_unlock(&watch.mutex)
		if news && handle.id != 0 { _ = sdlhost.request_rebuild(handle) }
	}
}

desktop_snapshot_same :: proc(a, b: ^Desktop_Snapshot) -> bool {
	pa, has_a := a.palette.?
	pb, has_b := b.palette.?
	return a.present == b.present && has_a == has_b && (!has_a || pa == pb)
}

// --- The window's side ---

Desktop_State :: struct {
	choice:        Appearance_Choice,
	settings_path: string, // appearance.txt; "" keeps the choice for the session
	menu_ids:      [4]dagda.Object_Id, // Appearance, Follow System, Light, Dark
	watch:         ^Desktop_Watch,
	palette:       Maybe(Desktop_Palette), // the desktop's, while Omarchy is followed
	revision:      int, // counts the palettes taken from the watcher
	// The host follows the desktop's interface font (App.follow_desktop_font)
	// for the whole run: set at start in a windowed run on Omarchy.
	follow_font:   bool,
	// The chrome's text sizes in pixels while it does (Omarchy's body and
	// small text), else 0 for VisiDeck's own.
	body_px:       f32,
	small_px:      f32,
}

desktop_settings_file :: proc() -> string {
	dir, err := os.user_config_dir(context.allocator)
	if err != nil { return "" }
	defer delete(dir)
	return filepath.join({dir, "visideck", "appearance.txt"}) or_else ""
}

desktop_parse_choice :: proc(text: string) -> Appearance_Choice {
	words := APPEARANCE_CHOICE_WORDS
	word := strings.trim_space(text)
	for w, choice in words {
		if word == w { return choice }
	}
	return .Follow_System
}

desktop_load_choice :: proc(path: string) -> Appearance_Choice {
	if path == "" { return .Follow_System }
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil { return .Follow_System }
	defer delete(bytes)
	return desktop_parse_choice(string(bytes))
}

desktop_save_choice :: proc(path: string, choice: Appearance_Choice) -> bool {
	if path == "" { return false }
	if dir := filepath.dir(path); len(dir) > 0 && dir != "." {
		_ = os.make_directory_all(dir)
	}
	words := APPEARANCE_CHOICE_WORDS
	line := strings.concatenate({words[choice], "\n"}, context.temp_allocator)
	exists, perm, inspect_err := aw.inspect(path)
	if inspect_err != .None { return false }
	return aw.write_bytes(path, transmute([]u8)line, exists, perm) == .None
}

// desktop_init reads the saved choice and, when Omarchy is to be
// followed, its current palette, so the first frame is already themed.
// The font and later changes come from the watcher desktop_start runs.
desktop_init :: proc(w: ^Window, settings_path: string, headless: bool) {
	d := &w.desktop
	d.settings_path = settings_path
	d.choice = desktop_load_choice(settings_path)
	dir := omarchy_state_dir(headless)
	if dir == "" || !os.is_dir(dir) {
		delete(dir)
		chrome_refresh_tokens(w)
		return
	}
	watch := new(Desktop_Watch)
	watch.dir = dir
	if p, _, ok := omarchy_read(dir); ok {
		d.palette = p
		watch.next.palette = p
	}
	d.watch = watch
	// The host loads its face once, at start, so the font and its sizes
	// hold for the run whatever View > Appearance picks; without a face
	// for the slides the host does not follow the desktop at all.
	if !headless && content_font_start() {
		d.follow_font = true
		d.body_px, d.small_px = omarchy_font_sizes(dir)
	}
	chrome_refresh_tokens(w)
}

// desktop_start runs the watcher once the window can be asked to rebuild.
desktop_start :: proc(w: ^Window, handle: sdlhost.Rebuild_Handle) {
	watch := w.desktop.watch
	if watch == nil || watch.worker != nil { return }
	watch.handle = handle
	watch.worker = thread.create_and_start_with_poly_data(watch, desktop_worker)
}

desktop_destroy :: proc(w: ^Window) {
	d := &w.desktop
	if watch := d.watch; watch != nil {
		if watch.worker != nil {
			sync.mutex_lock(&watch.mutex)
			watch.stopping = true
			sync.cond_signal(&watch.cond)
			sync.mutex_unlock(&watch.mutex)
			thread.join(watch.worker)
			thread.destroy(watch.worker)
		}
		delete(watch.dir)
		free(watch)
		d.watch = nil
	}
	if d.follow_font { content_font_stop() }
	d.follow_font = false
}

// desktop_take is called on every frame: one atomic load unless the
// watcher has something new.
desktop_take :: proc(w: ^Window) -> bool {
	d := &w.desktop
	watch := d.watch
	if watch == nil || !sync.atomic_load(&watch.ready) { return false }
	sync.mutex_lock(&watch.mutex)
	snap := watch.next
	watch.ready = false
	sync.mutex_unlock(&watch.mutex)
	desktop_apply(w, &snap)
	return true
}

desktop_apply :: proc(w: ^Window, snap: ^Desktop_Snapshot) {
	d := &w.desktop
	d.revision += 1
	if !snap.present {
		// Omarchy has gone: back to the system's light/dark and accent.
		d.palette = nil
	} else if p, ok := snap.palette.?; ok {
		d.palette = p
	}
}

// desktop_palette is the seam: the desktop palette the chrome follows,
// if any. Today it is Omarchy's, read by the watcher; once Dagda reports
// a desktop palette (dagda#308) it comes from app instead.
desktop_palette :: proc(w: ^Window, app: dagda.System_Appearance) -> (Desktop_Palette, bool) {
	_ = app
	if w.desktop.choice != .Follow_System { return {}, false }
	return w.desktop.palette.?
}

// desktop_chrome_tokens is the chrome's tokens for the choice: Light and
// Dark are VisiDeck's own; Follow System is the desktop palette when
// there is one, else the system's light/dark with its accent.
desktop_chrome_tokens :: proc(w: ^Window, app: dagda.System_Appearance, scale: f32, high_contrast: bool) -> controls.Tokens {
	switch w.desktop.choice {
	case .Light: return controls.tokens(.Light, scale, high_contrast)
	case .Dark:  return controls.tokens(.Dark, scale, high_contrast)
	case .Follow_System:
	}
	if p, ok := desktop_palette(w, app); ok {
		return desktop_tokens(p, scale, high_contrast)
	}
	t := controls.tokens(controls.scheme_for(app), scale, high_contrast)
	if app.has_accent { t = desktop_tokens_with_accent(t, app.accent) }
	return t
}

// desktop_disabled_text is the text of what is not available: the desktop
// palette's faded text while following one, else the tokens' muted text,
// as VisiDeck's own Light and Dark and High Contrast always had.
desktop_disabled_text :: proc(w: ^Window, app: dagda.System_Appearance, t: controls.Tokens) -> dagda.Color {
	if p, ok := desktop_palette(w, app); ok && !t.high_contrast { return p.text_disabled }
	return t.text_muted
}

// desktop_omarchy_look reports whether the chrome is following an Omarchy
// desktop palette (and not high contrast), where controls take Strata's
// quiet hierarchy, filled fields and tighter radius while VisiDeck's own
// Light, Dark and High Contrast keep their look.
desktop_omarchy_look :: proc(w: ^Window, app: dagda.System_Appearance, high_contrast: bool) -> bool {
	if high_contrast { return false }
	_, ok := desktop_palette(w, app)
	return ok
}

// desktop_chrome_font is what the host draws its menus, tooltips, lists
// and command palette with: Omarchy's body size while following the
// desktop's font, else the host's own.
desktop_chrome_font :: proc(w: ^Window) -> sdlhost.Chrome_Font {
	if !w.desktop.follow_font { return {} }
	return {size = w.desktop.body_px}
}

// desktop_choose sets and saves the choice, and restyles at once.
desktop_choose :: proc(w: ^Window, choice: Appearance_Choice) -> bool {
	if w.desktop.choice == choice { return false }
	w.desktop.choice = choice
	_ = desktop_save_choice(w.desktop.settings_path, choice)
	chrome_refresh_tokens(w)
	return true
}

APPEARANCE_COMMANDS :: [3]Command{.Appearance_System, .Appearance_Light, .Appearance_Dark}

desktop_command_choice :: proc(command: Command) -> Appearance_Choice {
	return Appearance_Choice(int(command) - int(Command.Appearance_System))
}

// desktop_menu_sync lists View's items, ending with Appearance, gives
// Appearance its submenu and marks the current choice in it.
desktop_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	n := copy(w.menus.view_items[:], w.menus.bar_items[int(Command.Toggle_Toolbar):int(Command.Grid_Guides) + 1])
	w.menus.view_items[n] = w.menus.bar_items[int(Command.Appearance_Menu)]
	for command, i in APPEARANCE_COMMANDS {
		checks[i] = {id = command_id(w, command)^, checked = w.desktop.choice == desktop_command_choice(command)}
	}
	if objs := w.menus.objects; objs != nil {
		objs.submenus[APPEARANCE_SUBMENU_INDEX] = {
			item_id = command_id(w, .Appearance_Menu)^,
			items   = w.menus.bar_items[int(Command.Appearance_System):int(Command.Appearance_Dark) + 1],
		}
	}
}
