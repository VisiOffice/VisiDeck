package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "dagda:dagda"
import "dagda:dagda/controls"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Omarchy's Ethereal theme, as it ships.
ETHEREAL_COLORS :: `mode = "dark"

accent = "#7d82d9"
selection = "#252e56"
muted = "#6d7db6"

background = "#060B1E"
dark_background = "#040816"
darker_background = "#030610"
lighter_background = "#131a3a"

foreground = "#ffcead"
dark_foreground = "#6d7db6"
light_foreground = "#c9b8a6"
bright_foreground = "#ffcead"

red = "#ED5B5A"
blue = "#7d82d9"
`

// Omarchy's Flexoki Light, whose muted borders are under 3:1.
FLEXOKI_LIGHT_COLORS :: `mode = "light"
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
`

rgb_hex :: proc(hex: u32) -> dagda.Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), 255}
}

expect_floors :: proc(t: ^testing.T, p: Desktop_Palette, loc := #caller_location) {
	surfaces := [?]dagda.Color{p.window, p.pane, p.raised, p.sunken, p.hover, p.control}
	panes := [?]dagda.Color{p.window, p.pane, p.raised}
	testing.expect(t, desktop_min_contrast(p.text, surfaces[:]) >= TEXT_CONTRAST, "text under 4.5:1", loc = loc)
	testing.expect(t, desktop_min_contrast(p.text_dim, panes[:]) >= TEXT_CONTRAST, "dim text under 4.5:1", loc = loc)
	testing.expect(t, desktop_contrast(p.selection_text, p.selection) >= TEXT_CONTRAST, "selected text under 4.5:1", loc = loc)
	testing.expect(t, desktop_contrast(p.accent_text, p.accent) >= TEXT_CONTRAST, "text on accent under 4.5:1", loc = loc)
	testing.expect(t, desktop_min_contrast(p.border, panes[:]) >= BORDER_CONTRAST, "border under 3:1", loc = loc)
	testing.expect(t, desktop_min_contrast(p.border_strong, panes[:]) >= BORDER_CONTRAST, "strong border under 3:1", loc = loc)
	testing.expect(t, desktop_min_contrast(p.accent, panes[:]) >= BORDER_CONTRAST, "accent under 3:1", loc = loc)
	testing.expect(t, desktop_min_contrast(p.focus, panes[:]) >= BORDER_CONTRAST, "focus ring under 3:1", loc = loc)
}

@(test)
test_omarchy_colors_parse_a_whole_theme :: proc(t: ^testing.T) {
	c, ok := omarchy_parse_colors(ETHEREAL_COLORS)
	testing.expect(t, ok)
	testing.expect_value(t, c.dark.? or_else false, true)
	testing.expect_value(t, c.colors[.Background].? or_else {}, rgb_hex(0x060B1E))
	testing.expect_value(t, c.colors[.Dark_Background].? or_else {}, rgb_hex(0x040816))
	testing.expect_value(t, c.colors[.Foreground].? or_else {}, rgb_hex(0xFFCEAD))
	testing.expect_value(t, c.colors[.Accent].? or_else {}, rgb_hex(0x7D82D9))
	testing.expect_value(t, c.colors[.Red].? or_else {}, rgb_hex(0xED5B5A))

	// Comments, single quotes, tables and keys VisiDeck does not use are fine.
	other, other_ok := omarchy_parse_colors("# theme\n[extra]\nbackground = '#ffffff' # white\nforeground = \"#000000\"\ncolor8 = \"#123456\"\nopacity = 0.9\n")
	testing.expect(t, other_ok)
	testing.expect_value(t, other.colors[.Background].? or_else {}, DESKTOP_WHITE)
	_, has_mode := other.dark.?
	testing.expect(t, !has_mode)
}

@(test)
test_omarchy_colors_missing_keys_derive_from_background_and_foreground :: proc(t: ^testing.T) {
	c, ok := omarchy_parse_colors("background = \"#1e1e2e\"\nforeground = \"#cdd6f4\"\n")
	testing.expect(t, ok)
	_, has_muted := c.colors[.Muted].?
	testing.expect(t, !has_muted)
	p := omarchy_palette(c)
	// No mode: a background darker than the text is dark.
	testing.expect(t, p.dark)
	testing.expect_value(t, p.window, rgb_hex(0x1E1E2E))
	testing.expect(t, p.pane != p.window && p.hover != p.window && p.border != p.window)
	testing.expect_value(t, p.accent, rgb_hex(0xCDD6F4)) // no accent or blue: the text colour
	expect_floors(t, p)

	// A colour that is not a colour counts as missing.
	bad, bad_ok := omarchy_parse_colors("background = \"#ffffff\"\nforeground = \"#000000\"\naccent = \"blue\"\nmuted = \"#12345\"\n")
	testing.expect(t, bad_ok)
	_, has_accent := bad.colors[.Accent].?
	_, has_bad_muted := bad.colors[.Muted].?
	testing.expect(t, !has_accent && !has_bad_muted)
}

@(test)
test_omarchy_colors_invalid_and_half_written_files_are_refused :: proc(t: ^testing.T) {
	cases := [?]string{
		"",                                             // empty
		"foreground = \"#ffffff\"\n",                   // no background
		"background = \"#000000\"\n",                   // no foreground
		"background = \"#000000\"\nforeground = \"#fff", // cut off inside a value
		"background = \"#000000\"\nforegr",              // cut off inside a key
		"background = #000000\nforeground = \"#ffffff\"\n", // not TOML
		"<html>not a theme</html>\n",
		"[theme\nbackground = \"#000000\"\nforeground = \"#ffffff\"\n",
	}
	for text in cases {
		_, ok := omarchy_parse_colors(text)
		testing.expectf(t, !ok, "accepted %q", text)
	}
	// Cut off at a line end, the file is whole as far as it goes.
	_, ok := omarchy_parse_colors(ETHEREAL_COLORS[:len("mode = \"dark\"\n\naccent = \"#7d82d9\"\nselection = \"#252e56\"\nmuted = \"#6d7db6\"\n\nbackground = \"#060B1E\"\n")])
	testing.expect(t, !ok, "no foreground yet")
}

@(test)
test_omarchy_palette_maps_like_strata_and_raises_contrast :: proc(t: ^testing.T) {
	c, _ := omarchy_parse_colors(ETHEREAL_COLORS)
	p := omarchy_palette(c)
	testing.expect(t, p.dark)
	testing.expect_value(t, p.window, rgb_hex(0x060B1E))
	testing.expect_value(t, p.pane, rgb_hex(0x040816))
	testing.expect_value(t, p.sunken, rgb_hex(0x030610))
	testing.expect_value(t, p.hover, rgb_hex(0x131A3A))
	testing.expect_value(t, p.selection, rgb_hex(0x252E56))
	testing.expect_value(t, p.border, rgb_hex(0x6D7DB6))
	// Ethereal already reads: its colours are kept as they are.
	testing.expect_value(t, p.text, rgb_hex(0xFFCEAD))
	testing.expect_value(t, p.text_dim, rgb_hex(0x6D7DB6))
	testing.expect_value(t, p.accent, rgb_hex(0x7D82D9))
	testing.expect_value(t, p.danger, rgb_hex(0xED5B5A))
	expect_floors(t, p)

	light, _ := omarchy_parse_colors(FLEXOKI_LIGHT_COLORS)
	lp := omarchy_palette(light)
	testing.expect(t, !lp.dark)
	testing.expect_value(t, lp.window, rgb_hex(0xFFFCF0))
	testing.expect_value(t, lp.text, rgb_hex(0x100F0F))
	// Its muted border (about 1.9:1) and dim text (about 3.4:1) are darkened
	// just enough, never lightened.
	testing.expect(t, lp.border != rgb_hex(0xB7B5AC))
	testing.expect(t, desktop_luminance(lp.border) < desktop_luminance(rgb_hex(0xB7B5AC)))
	testing.expect(t, desktop_min_contrast(lp.border, {lp.window, lp.pane, lp.raised}) < BORDER_CONTRAST + 0.5)
	testing.expect(t, desktop_luminance(lp.text_dim) < desktop_luminance(rgb_hex(0x878580)))
	expect_floors(t, lp)

	// A theme that falls short everywhere is raised to the floors.
	poor, _ := omarchy_parse_colors("mode = \"dark\"\nbackground = \"#303030\"\nforeground = \"#5a5a5a\"\naccent = \"#3a3a40\"\nmuted = \"#333333\"\nselection = \"#383838\"\n")
	expect_floors(t, omarchy_palette(poor))

	// The tokens are the palette's colours with the built-in sizes.
	tok := desktop_tokens(p, 1, false)
	builtin := controls.tokens(.Dark, 1, false)
	testing.expect_value(t, tok.sheet, p.window)
	testing.expect_value(t, tok.surface, p.pane)
	testing.expect_value(t, tok.text, p.text)
	testing.expect_value(t, tok.accent, p.accent)
	testing.expect_value(t, tok.focus, p.focus)
	testing.expect_value(t, tok.control_h, builtin.control_h)
	hc := desktop_tokens(p, 1, true)
	testing.expect(t, hc.high_contrast)
	testing.expect_value(t, hc.border, p.border_strong)
	testing.expect_value(t, hc.text_muted, p.text)

	// A system accent that does not read on light chrome is darkened.
	accent := desktop_tokens_with_accent(controls.tokens(.Light, 1, false), {255, 230, 0, 255})
	testing.expect(t, desktop_min_contrast(accent.accent, {accent.sheet, accent.surface, accent.surface_raised}) >= BORDER_CONTRAST)
	testing.expect(t, desktop_contrast(accent.text_on_accent, accent.accent) >= TEXT_CONTRAST)
}

// desktop_test_dir writes a fake Omarchy state directory.
desktop_test_dir :: proc(name, colors: string) -> string {
	dir := strings.concatenate({"/tmp/visideck_desktop_test_", name})
	_ = os.make_directory_all(filepath.join({dir, "theme"}, context.temp_allocator) or_else "")
	desktop_test_write(dir, colors, "1")
	return dir
}

desktop_test_write :: proc(dir, colors, generation: string) {
	_ = os.write_entire_file(filepath.join({dir, "theme", "colors.toml"}, context.temp_allocator) or_else "", transmute([]u8)colors)
	_ = os.write_entire_file(filepath.join({dir, "theme.generation"}, context.temp_allocator) or_else "", transmute([]u8)generation)
}

desktop_test_clear :: proc(dir: string) {
	_ = os.remove(filepath.join({dir, "theme", "colors.toml"}, context.temp_allocator) or_else "")
	_ = os.remove(filepath.join({dir, "theme.generation"}, context.temp_allocator) or_else "")
	_ = os.remove(filepath.join({dir, "theme"}, context.temp_allocator) or_else "")
	_ = os.remove(dir)
}

// desktop_test_wait takes the watcher's next news, or fails after 3 s.
desktop_test_wait :: proc(t: ^testing.T, w: ^Window, loc := #caller_location) -> bool {
	deadline := time.tick_add(time.tick_now(), 3 * time.Second)
	for time.tick_diff(time.tick_now(), deadline) > 0 {
		if desktop_take(w) { return true }
		time.sleep(10 * time.Millisecond)
	}
	testing.expect(t, false, "the watcher did not report", loc = loc)
	return false
}

// desktop_test_quiet reports whether the watcher stays silent for two
// of its polls.
desktop_test_quiet :: proc(w: ^Window) -> bool {
	time.sleep(2 * DESKTOP_POLL + 200 * time.Millisecond)
	return !desktop_take(w)
}

@(test)
test_desktop_watcher_restyles_and_keeps_the_last_valid_palette :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	dir := desktop_test_dir("watch", ETHEREAL_COLORS)
	defer delete(dir)
	defer desktop_test_clear(dir)

	watch := new(Desktop_Watch)
	watch.dir = strings.clone(dir)
	w.desktop.watch = watch
	defer desktop_destroy(w)
	watch.worker = thread.create_and_start_with_poly_data(watch, desktop_worker)

	if !desktop_test_wait(t, w) { return }
	ethereal, has := w.desktop.palette.?
	testing.expect(t, has)
	testing.expect_value(t, ethereal.window, rgb_hex(0x060B1E))
	chrome_refresh_tokens(w)
	testing.expect_value(t, w.chrome.tokens.sheet, rgb_hex(0x060B1E))
	testing.expect_value(t, w.chrome.palette.chrome_surface, Maybe(dagda.Color)(ethereal.raised))

	// A switch rewrites two files and is one change.
	start_at := time.tick_now()
	desktop_test_write(dir, FLEXOKI_LIGHT_COLORS, "2")
	if !desktop_test_wait(t, w) { return }
	testing.expect(t, time.tick_since(start_at) < DESKTOP_POLL + 500 * time.Millisecond, "restyled within a poll")
	light, _ := w.desktop.palette.?
	testing.expect_value(t, light.window, rgb_hex(0xFFFCF0))
	testing.expect(t, !light.dark)
	testing.expect(t, desktop_test_quiet(w), "one switch, one change")

	// Halfway through a rewrite the palette stays as it was, and the
	// finished file is taken.
	desktop_test_write(dir, "mode = \"dark\"\nbackground = \"#06", "3")
	testing.expect(t, desktop_test_quiet(w), "a half-written theme is no change")
	kept, _ := w.desktop.palette.?
	testing.expect_value(t, kept.window, rgb_hex(0xFFFCF0))
	desktop_test_write(dir, ETHEREAL_COLORS, "3")
	if !desktop_test_wait(t, w) { return }
	again, _ := w.desktop.palette.?
	testing.expect_value(t, again.window, rgb_hex(0x060B1E))

	// Omarchy gone: back to the system's light/dark.
	desktop_test_clear(dir)
	if !desktop_test_wait(t, w) { return }
	_, still := w.desktop.palette.?
	testing.expect(t, !still)
	testing.expect_value(t, desktop_interface_family(w), "")
}

@(test)
test_desktop_choice_follows_or_overrides_and_never_touches_the_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	slide_look :: proc(w: ^Window) -> (dagda.Color, sdlhost.Field_Editing_Colors, sdlhost.Field_Editing_Colors) {
		_ = window_canvas(w)
		return w.shapes.graphics[deck.MAX_SLIDE_SHAPES].fill, w.field_colors[0], w.field_colors[1]
	}
	before_fill, before_title, before_body := slide_look(w)

	c, _ := omarchy_parse_colors(ETHEREAL_COLORS)
	w.desktop.palette = omarchy_palette(c)
	family := "DejaVu Sans Mono"
	w.desktop.family_len = copy(w.desktop.family[:], family)
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.tokens.sheet, rgb_hex(0x060B1E))
	testing.expect_value(t, w.chrome.tokens.surface, rgb_hex(0x040816))
	testing.expect_value(t, w.chrome.palette.chrome_bar, Maybe(dagda.Color)(rgb_hex(0x040816)))
	testing.expect_value(t, desktop_interface_family(w), family)
	// The status line is a chrome label: it is drawn in the desktop family.
	found := false
	for entry in w.chrome.families[:w.chrome.families_used] {
		if entry.id == w.status_id { found = entry.family == family }
	}
	testing.expect(t, found, "the status line has the desktop family")
	// The slide's own text keeps the deck's family.
	for entry in w.format.families { testing.expect(t, entry.family != family) }
	fill, title, body := slide_look(w)
	testing.expect_value(t, fill, before_fill)
	testing.expect_value(t, title, before_title)
	testing.expect_value(t, body, before_body)

	w.desktop.choice = .Light
	_ = window_canvas(w)
	testing.expect(t, same_tokens(w.chrome.tokens, controls.tokens(.Light, 1, false)))
	testing.expect_value(t, desktop_interface_family(w), "")
	testing.expect_value(t, w.chrome.families_used, 0)
	fill, title, body = slide_look(w)
	testing.expect_value(t, fill, before_fill)
	testing.expect_value(t, title, before_title)

	w.desktop.choice = .Dark
	_ = window_canvas(w)
	testing.expect(t, same_tokens(w.chrome.tokens, controls.tokens(.Dark, 1, false)))

	// Without a desktop palette, Follow System is the system's light/dark.
	w.desktop.choice = .Follow_System
	w.desktop.palette = nil
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.tokens.scheme, controls.scheme_for(sdlhost.system_appearance()))
}

@(test)
test_view_appearance_menu_checks_and_remembers_the_choice :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	dir := desktop_test_dir("settings", "")
	defer delete(dir)
	defer desktop_test_clear(dir)
	path := filepath.join({dir, "visideck", "appearance.txt"}) or_else ""
	defer delete(path)
	defer { _ = os.remove(path); _ = os.remove(filepath.dir(path)) }
	w.desktop.settings_path = path
	menus_sync(w)

	// View ends with Appearance, which opens Follow System, Light and Dark,
	// then Toolbar Layout.
	view := w.menus.bar[int(Menu.View)].items
	testing.expect_value(t, view[len(view) - 2].info.role, ROLE_APPEARANCE_MENU)
	testing.expect_value(t, view[len(view) - 2].text, "Appearance")
	testing.expect_value(t, view[len(view) - 3].info.role, ROLE_GRID_GUIDES_MENU)
	sub := w.menus.objects.submenus[APPEARANCE_SUBMENU_INDEX]
	testing.expect_value(t, sub.item_id, command_id(w, .Appearance_Menu)^)
	testing.expect_value(t, len(sub.items), 3)
	labels := [3]string{"Follow System", "Light", "Dark"}
	for item, i in sub.items {
		testing.expect_value(t, item.text, labels[i])
		testing.expect(t, item.enabled)
		testing.expect(t, item.info.id != 0)
	}
	checked :: proc(w: ^Window, command: Command) -> bool {
		for chk in w.menus.checks {
			if chk.id == command_id(w, command)^ { return chk.checked.? or_else false }
		}
		return false
	}
	testing.expect(t, checked(w, .Appearance_System) && !checked(w, .Appearance_Light) && !checked(w, .Appearance_Dark))
	// Keyboard reachable: each item has an access key.
	for command in ([4]Command{.Appearance_Menu, .Appearance_System, .Appearance_Light, .Appearance_Dark}) {
		testing.expect(t, command_access_key(w, command) != 0)
	}

	// A driver may not change how the person's window looks.
	changed, handled := menu_action(w, command_id(w, .Appearance_Dark)^, .Driver)
	testing.expect(t, handled && !changed)
	testing.expect_value(t, w.desktop.choice, Appearance_Choice.Follow_System)
	testing.expect(t, !os.exists(path))

	changed, handled = menu_action(w, command_id(w, .Appearance_Light)^, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, w.desktop.choice, Appearance_Choice.Light)
	testing.expect_value(t, w.chrome.tokens.scheme, controls.Scheme.Light)
	menus_sync(w)
	testing.expect(t, !checked(w, .Appearance_System) && checked(w, .Appearance_Light))
	saved, err := os.read_entire_file(path, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, string(saved), "light\n")
	delete(saved)

	// The next launch starts where this one left off.
	f2: Fixture
	if !start(t, &f2) { return }
	defer deck.destroy(&f2.doc)
	desktop_init(&f2.window, path, headless = true)
	defer desktop_destroy(&f2.window)
	testing.expect_value(t, f2.window.desktop.choice, Appearance_Choice.Light)
	testing.expect_value(t, f2.window.chrome.tokens.scheme, controls.Scheme.Light)

	_, _ = menu_action(w, command_id(w, .Appearance_System)^, .Local)
	testing.expect_value(t, desktop_load_choice(path), Appearance_Choice.Follow_System)
	testing.expect_value(t, desktop_parse_choice("dark\n"), Appearance_Choice.Dark)
	testing.expect_value(t, desktop_parse_choice("sepia"), Appearance_Choice.Follow_System)
	testing.expect_value(t, desktop_load_choice(""), Appearance_Choice.Follow_System)
}

// Tokens hold surfaces, whose gradients are slices, so since Dagda v0.17
// two Tokens cannot be compared with ==. Compare their printed form.
same_tokens :: proc(a, b: controls.Tokens) -> bool {
	return fmt.tprint(a) == fmt.tprint(b)
}
