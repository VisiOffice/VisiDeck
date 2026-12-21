#+test
package main

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../deck"

// A slide with its placeholders hidden, so the only targets are the
// shapes a test adds, the slide and the guides.
@(private = "file")
snap_start :: proc(t: ^testing.T, f: ^Fixture) -> (s: ^deck.Slide, ok: bool) {
	if !start(t, f) { return nil, false }
	w := &f.window
	s = deck.slide_by_id(&f.doc, w.selected)
	ids: [deck.MAX_LAYERS]dagda.Object_Id
	n := deck.layer_count(s)
	for i in 0 ..< n { ids[i] = deck.layer_id(s, i) }
	if n > 0 { _ = deck.set_hidden(&f.doc, s.id, ids[:n], true, PERSON) }
	window_canvas(w)
	return s, true
}

@(private = "file")
snap_rect_shape :: proc(f: ^Fixture, s: ^deck.Slide, r: deck.Box_Rect) -> dagda.Object_Id {
	id, _ := deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = r, fill = deck.color_from_rgba({90, 120, 200, 255})}, PERSON)
	return id
}

@(private = "file")
snap_shape_rect :: proc(f: ^Fixture, id: dagda.Object_Id) -> deck.Box_Rect {
	_, sh, _ := deck.find_shape(&f.doc, id)
	return sh != nil ? sh.rect : {}
}

// The pointer offset, in the slide's canvas units, that moves by dx, dy EMU.
@(private = "file")
snap_px :: proc(w: ^Window, dx, dy: i64) -> dagda.Point {
	sheet := editor_slide_bounds(w)
	return {f32(f64(dx) * f64(sheet.width) / deck.SLIDE_WIDTH_EMU), f32(f64(dy) * f64(sheet.height) / deck.SLIDE_HEIGHT_EMU)}
}

@(private = "file")
snap_roles :: proc(w: ^Window, role: string) -> (n: int) {
	for el in window_canvas(w).elements { if el.info.role == role { n += 1 } }
	return
}

@(private = "file")
snap_texts :: proc(w: ^Window, role: string, out: []string) -> (n: int) {
	for el in window_canvas(w).elements {
		if el.info.role == role && n < len(out) { out[n] = el.text; n += 1 }
	}
	return
}

@(test)
test_snap_menu_toggles_are_view_state :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.saved_revision = f.doc.revision
	window_canvas(w)
	menus_sync(w)
	testing.expect_value(t, w.snap.targets, deck.DEFAULT_SNAP_TARGETS)
	testing.expect(t, !w.snap.ruler)

	// View lists Ruler and Snap While Dragging before Grid and Guides.
	view := w.menus.bar[int(Menu.View)].items
	at := -1
	for item, i in view { if item.info.role == "view.ruler" { at = i } }
	if testing.expect(t, at >= 0 && at + 2 < len(view)) {
		testing.expect_value(t, view[at].text, "Ruler")
		testing.expect_value(t, view[at + 1].info.role, ROLE_SNAP_MENU)
		testing.expect_value(t, view[at + 1].text, "Snap While Dragging")
		testing.expect_value(t, view[at + 2].info.role, ROLE_GRID_GUIDES_MENU)
	}
	sub := w.menus.objects.submenus[SNAP_SUBMENU_INDEX]
	testing.expect_value(t, sub.item_id, command_id(w, .Snap_Menu)^)
	labels := [4]string{"To Objects", "To Slide Edges and Centre", "To Guides", "To Grid"}
	if testing.expect_value(t, len(sub.items), 4) {
		for item, i in sub.items {
			testing.expect_value(t, item.text, labels[i])
			testing.expect(t, item.enabled && item.info.id != 0)
		}
	}
	for command in ([6]Command{.Ruler, .Snap_Menu, .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid}) {
		testing.expect(t, command_access_key(w, command) != 0)
	}
	testing.expect(t, toolbar_test_checked(w, .Snap_Objects) && toolbar_test_checked(w, .Snap_Slide) && toolbar_test_checked(w, .Snap_Guides))
	testing.expect(t, !toolbar_test_checked(w, .Snap_Grid) && !toolbar_test_checked(w, .Ruler))

	// Toggling never touches the deck, and a driver cannot toggle.
	changed, handled := menu_action(w, command_id(w, .Snap_Grid)^, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, .Grid in w.snap.targets)
	testing.expect(t, !command_run(w, .Snap_Objects, .Driver))
	testing.expect(t, .Objects in w.snap.targets)
	testing.expect(t, command_run(w, .Snap_Objects, .Local))
	testing.expect(t, .Objects not_in w.snap.targets)
	testing.expect(t, command_run(w, .Ruler, .Local))
	testing.expect(t, !command_run(w, .Ruler, .Driver))
	testing.expect(t, w.snap.ruler)
	menus_sync(w)
	testing.expect(t, toolbar_test_checked(w, .Snap_Grid) && toolbar_test_checked(w, .Ruler) && !toolbar_test_checked(w, .Snap_Objects))
	testing.expect(t, !window_is_dirty(w))
	testing.expect_value(t, deck.history_len(&f.doc), 0)
	// Not in Slide Sorter.
	w.sorter.active = true
	testing.expect(t, !command_available(w, .Ruler) && !command_available(w, .Snap_Grid))
	w.sorter.active = false
}

@(test)
test_snap_choices_are_remembered :: proc(t: ^testing.T) {
	dir := "/tmp/visideck_snap_test_settings"
	path := filepath.join({dir, "visideck", "view.txt"}) or_else ""
	defer delete(path)
	defer { _ = os.remove(path); _ = os.remove(filepath.dir(path)); _ = os.remove(dir) }
	_ = os.remove(path)

	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	snap_init(w, path)
	// No file yet: the defaults.
	testing.expect_value(t, w.snap.targets, deck.DEFAULT_SNAP_TARGETS)
	testing.expect(t, !w.snap.ruler)
	testing.expect(t, command_run(w, .Ruler, .Local))
	testing.expect(t, command_run(w, .Snap_Guides, .Local))
	testing.expect(t, command_run(w, .Snap_Grid, .Local))
	saved, err := os.read_entire_file(path, context.allocator)
	testing.expect(t, err == nil)
	defer delete(saved)
	testing.expect_value(t, string(saved), "ruler\nsnap-objects\nsnap-slide\nsnap-grid\n")

	g: Fixture
	if !start(t, &g) { return }
	defer deck.destroy(&g.doc)
	snap_init(&g.window, path)
	testing.expect_value(t, g.window.snap.targets, deck.Snap_Targets{.Objects, .Slide, .Grid})
	testing.expect(t, g.window.snap.ruler)

	// Everything off is remembered as off, not as "no file".
	targets, ruler := snap_parse_settings(snap_format_settings({}, false))
	testing.expect_value(t, targets, deck.Snap_Targets{})
	testing.expect(t, !ruler)
	testing.expect(t, strings.contains(snap_format_settings({}, false), "none"))
	// A headless run keeps none, unless the test seam names a file.
	if _, set := os.lookup_env(VIEW_SETTINGS_ENV, context.temp_allocator); !set {
		testing.expect_value(t, view_settings_for_run("person", true), "")
		testing.expect_value(t, view_settings_for_run("person", false), "person")
	}
}

@(test)
test_dragging_a_shape_snaps_draws_lines_and_measures :: proc(t: ^testing.T) {
	f: Fixture
	s, ok := snap_start(t, &f)
	if !ok { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	a := snap_rect_shape(&f, s, {2_000_000, 1_000_000, 1_000_000, 600_000})
	b := snap_rect_shape(&f, s, {4_500_000, 4_000_000, 800_000, 500_000})
	window_canvas(w)
	limit := i64(snap_threshold(w))
	testing.expect(t, limit > 20_000 && limit < 200_000, "six pixels at fit zoom")
	before := deck.history_len(&f.doc)

	// Drag b so its left edge comes within half the threshold of a's.
	want_dx := i64(2_000_000 - 4_500_000) + limit / 2
	p := snap_px(w, want_dx, 0)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = b, region = .Interior}))
	testing.expect(t, box_pointer(w, {phase = .Move, point = p}))
	testing.expect_value(t, w.box.drag.preview.x, i32(2_000_000))
	testing.expect_value(t, w.snap.drag.result.kind[.X], deck.Snap_Kind.Object)
	// One magenta line, and the distances to the slide's edges (nothing
	// shares b's span across but the slide).
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_LINE), 1)
	texts: [4]string
	n := snap_texts(w, ROLE_SNAP_DISTANCE_LABEL, texts[:])
	testing.expect_value(t, n, 4)
	// Left: 2_000_000 EMU from the slide's edge is 157.48 pt.
	found := false
	for text in texts[:n] { if text == "157.5 pt" { found = true } }
	testing.expect(t, found, "the distance to the left edge in points")
	_ = box_pointer(w, {phase = .Release, point = p})
	testing.expect_value(t, snap_shape_rect(&f, b).x, i32(2_000_000))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	// Nothing is drawn after the drag.
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_LINE), 0)
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_DISTANCE_LABEL), 0)
	_ = a

	// Holding Alt drags freely.
	window_canvas(w)
	start_x := snap_shape_rect(&f, b).x
	p = snap_px(w, limit / 2, 0)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = b, region = .Interior, modifiers = {.Alt}}))
	testing.expect(t, box_pointer(w, {phase = .Move, point = p, modifiers = {.Alt}}))
	testing.expect(t, abs(i64(w.box.drag.preview.x) - i64(start_x) - limit / 2) <= 20)
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_LINE), 0)
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_DISTANCE_LABEL), 4)
	_ = box_pointer(w, {phase = .Cancel})
	testing.expect_value(t, snap_shape_rect(&f, b).x, start_x)
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_DISTANCE_LABEL), 0)
}

@(test)
test_resizing_snaps_the_dragged_edge :: proc(t: ^testing.T) {
	f: Fixture
	s, ok := snap_start(t, &f)
	if !ok { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = snap_rect_shape(&f, s, {2_000_000, 1_000_000, 1_000_000, 600_000})
	b := snap_rect_shape(&f, s, {1_500_000, 4_000_000, 1_000_000, 500_000})
	window_canvas(w)
	limit := i64(snap_threshold(w))
	select_frame(w, b)
	window_canvas(w)
	// The right edge (2_500_000) dragged to just short of a's right (3_000_000).
	p := snap_px(w, 500_000 - limit / 2, 0)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = b, region = .E}))
	testing.expect(t, box_pointer(w, {phase = .Move, point = p}))
	_ = box_pointer(w, {phase = .Release, point = p})
	testing.expect_value(t, snap_shape_rect(&f, b), deck.Box_Rect{1_500_000, 4_000_000, 1_500_000, 500_000})
}

@(test)
test_equal_spacing_among_siblings :: proc(t: ^testing.T) {
	f: Fixture
	s, ok := snap_start(t, &f)
	if !ok { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = snap_rect_shape(&f, s, {1_000_000, 2_000_000, 1_000_000, 1_000_000})
	_ = snap_rect_shape(&f, s, {2_700_000, 2_000_000, 1_000_000, 1_000_000}) // a 700_000 gap
	c := snap_rect_shape(&f, s, {4_500_000, 2_100_000, 900_000, 700_000})
	window_canvas(w)
	limit := i64(snap_threshold(w))
	// 3_700_000 + 700_000 = 4_400_000 makes the same gap; start a little short of it.
	p := snap_px(w, -100_000 + limit / 3, 0)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = c, region = .Interior}))
	testing.expect(t, box_pointer(w, {phase = .Move, point = p}))
	testing.expect_value(t, w.box.drag.preview.x, i32(4_400_000))
	testing.expect_value(t, w.snap.drag.result.kind[.X], deck.Snap_Kind.Equal_Gap)
	testing.expect_value(t, snap_roles(w, ROLE_SNAP_GAP), 2 * SNAP_GAP_PARTS)
	_ = box_pointer(w, {phase = .Release, point = p})
	testing.expect_value(t, snap_shape_rect(&f, c).x, i32(4_400_000))
}

@(test)
test_a_group_and_a_multiple_selection_snap_as_one_box :: proc(t: ^testing.T) {
	f: Fixture
	s, ok := snap_start(t, &f)
	if !ok { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	target := snap_rect_shape(&f, s, {1_000_000, 1_000_000, 1_000_000, 500_000})
	a := snap_rect_shape(&f, s, {5_000_000, 4_000_000, 600_000, 400_000})
	b := snap_rect_shape(&f, s, {5_800_000, 4_200_000, 600_000, 400_000})
	window_canvas(w)
	select_frame(w, a)
	toggle_object_selection(w, b)
	window_canvas(w)
	limit := i64(snap_threshold(w))

	// The multiple selection: its box's left edge (5_000_000) comes to a
	// little right of the target's left edge.
	p := snap_px(w, -4_000_000 + limit / 2, 0)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = b, region = .Interior}))
	testing.expect(t, w.box.multi.moving)
	testing.expect(t, box_pointer(w, {phase = .Move, point = p}))
	testing.expect_value(t, w.box.multi.dx, i64(-4_000_000))
	_ = box_pointer(w, {phase = .Release, point = p})
	testing.expect_value(t, snap_shape_rect(&f, a).x, i32(1_000_000))
	testing.expect_value(t, snap_shape_rect(&f, b).x, i32(1_800_000))

	// Grouped, the same objects are one box, and its own objects are never
	// targets: its right edge (2_400_000) snaps to the target's right edge
	// (2_000_000) rather than to a's own edges.
	window_canvas(w)
	testing.expect(t, command_run(w, .Group, .Local))
	g := w.box.selected
	testing.expect(t, deck.is_group(s, g))
	window_canvas(w)
	sc := snap_scene(w, {g}, {})
	for r in sc.objects {
		testing.expect(t, r != snap_shape_rect(&f, a) && r != snap_shape_rect(&f, b), "a moving group's objects are not targets")
	}
	testing.expect_value(t, len(sc.objects), 1)
	p = snap_px(w, -400_000 + limit / 2, 2_000_000)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = a, region = .Interior}))
	testing.expect_value(t, w.box.selected, g)
	testing.expect(t, box_pointer(w, {phase = .Move, point = p}))
	_ = box_pointer(w, {phase = .Release, point = p})
	r, _ := deck.group_bounds(&f.doc, s, g)
	testing.expect_value(t, i64(r.x) + i64(r.width), i64(2_000_000))
	_ = target
}

@(test)
test_snaps_to_guides_only_while_shown_and_to_the_grid_when_asked :: proc(t: ^testing.T) {
	f: Fixture
	s, ok := snap_start(t, &f)
	if !ok { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	b := snap_rect_shape(&f, s, {4_000_000, 4_000_000, 700_000, 500_000})
	_, _ = deck.add_guide(&f.doc, .Vertical, 2_000_000, PERSON)
	window_canvas(w)
	limit := i64(snap_threshold(w))
	drag :: proc(w: ^Window, id: dagda.Object_Id, p: dagda.Point) -> deck.Box_Rect {
		_ = box_pointer(w, {phase = .Press, has_target = true, target_id = id, region = .Interior})
		_ = box_pointer(w, {phase = .Move, point = p})
		r := w.box.drag.preview
		_ = box_pointer(w, {phase = .Cancel})
		return r
	}
	p := snap_px(w, -2_000_000 + limit / 2, 0)
	testing.expect_value(t, drag(w, b, p).x, i32(2_000_000))
	testing.expect(t, command_run(w, .Show_Guides, .Local)) // hidden
	window_canvas(w)
	testing.expect(t, drag(w, b, p).x != 2_000_000)
	testing.expect(t, command_run(w, .Show_Guides, .Local))

	// The grid: every 457_200 EMU by default; the nearer edge lands on a line.
	testing.expect(t, command_run(w, .Snap_Grid, .Local))
	testing.expect(t, command_run(w, .Snap_Guides, .Local))
	window_canvas(w)
	r := drag(w, b, snap_px(w, 1_234_567, 0))
	testing.expect(t, i64(r.x) % 457_200 == 0 || (i64(r.x) + i64(r.width)) % 457_200 == 0, "an edge on the grid")
	testing.expect_value(t, w.snap.drag.active, false)
}

@(test)
test_ruler_shows_units_and_extent_and_makes_guides :: proc(t: ^testing.T) {
	f: Fixture
	s, ok := snap_start(t, &f)
	if !ok { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect_value(t, snap_roles(w, ROLE_RULER_TOP), 0)
	testing.expect(t, command_run(w, .Ruler, .Local))
	testing.expect_value(t, snap_roles(w, ROLE_RULER_TOP), 1)
	testing.expect_value(t, snap_roles(w, ROLE_RULER_LEFT), 1)
	// Inches by default: 13.33 in across, numbered 1 to 13.
	numbers: [RULER_LABEL_CAP]string
	n := snap_texts(w, ROLE_RULER_NUMBER, numbers[:])
	testing.expect(t, n >= 13 + 7)
	testing.expect_value(t, numbers[0], "1")
	testing.expect(t, snap_roles(w, ROLE_RULER_TICK) > 40)
	testing.expect_value(t, snap_roles(w, ROLE_RULER_EXTENT), 0)
	// A metric grid spacing makes the ruler metric: 33.87 cm across.
	_ = deck.set_grid_spacing(&f.doc, 360_000, PERSON)
	testing.expect_value(t, ruler_unit(w).name, "cm")
	testing.expect(t, snap_texts(w, ROLE_RULER_NUMBER, numbers[:]) >= 16, "numbered in centimetres")
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, ruler_unit(w).name, "in")

	// The selection's extent is marked on both rulers.
	b := snap_rect_shape(&f, s, {3_000_000, 2_000_000, 1_000_000, 1_000_000})
	select_frame(w, b)
	testing.expect_value(t, snap_roles(w, ROLE_RULER_EXTENT), 2)

	// Dragging from the top ruler into the slide makes a horizontal guide.
	window_canvas(w)
	top, _ := ruler_strips(w)
	sheet := editor_slide_bounds(w)
	before := deck.history_len(&f.doc)
	top_id := w.snap.ids[SNAP_ID_RULER + RULER_ID_TOP]
	press := dagda.Point{sheet.x + sheet.width / 2, top.y + RULER_PX / 2}
	changed, handled := ruler_pointer(w, {phase = .Press, has_target = true, target_id = top_id, point = press})
	testing.expect(t, changed && handled)
	half := dagda.Point{press.x, sheet.y + sheet.height / 2}
	_, handled = ruler_pointer(w, {phase = .Move, has_target = true, target_id = top_id, point = half})
	testing.expect(t, handled)
	testing.expect_value(t, snap_roles(w, ROLE_RULER_GUIDE), 1)
	texts: [1]string
	testing.expect_value(t, snap_texts(w, ROLE_RULER_GUIDE_POSITION, texts[:]), 1)
	testing.expect_value(t, texts[0], "3.75 in")
	_, _ = ruler_pointer(w, {phase = .Release, has_target = true, target_id = top_id, point = half})
	if testing.expect_value(t, len(f.doc.guides), 1) {
		testing.expect_value(t, f.doc.guides[0].orientation, deck.Guide_Orientation.Horizontal)
		testing.expect(t, abs(i64(f.doc.guides[0].position) - deck.SLIDE_HEIGHT_EMU / 2) < 20_000)
	}
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	testing.expect_value(t, snap_roles(w, ROLE_RULER_GUIDE), 0)

	// From the left ruler, a vertical one; released off the slide, none.
	_, left := ruler_strips(w)
	left_id := w.snap.ids[SNAP_ID_RULER + RULER_ID_LEFT]
	lp := dagda.Point{left.x + RULER_PX / 2, sheet.y + sheet.height / 2}
	_, handled = ruler_pointer(w, {phase = .Press, has_target = true, target_id = left_id, point = lp})
	testing.expect(t, handled)
	testing.expect_value(t, w.snap.ruler_drag.orientation, deck.Guide_Orientation.Vertical)
	_, _ = ruler_pointer(w, {phase = .Release, has_target = true, target_id = left_id, point = lp})
	testing.expect_value(t, len(f.doc.guides), 1)
	_, _ = ruler_pointer(w, {phase = .Press, has_target = true, target_id = left_id, point = lp})
	quarter := dagda.Point{sheet.x + sheet.width / 4, lp.y}
	_, _ = ruler_pointer(w, {phase = .Move, has_target = true, target_id = left_id, point = quarter})
	_, _ = ruler_pointer(w, {phase = .Release, has_target = true, target_id = left_id, point = quarter})
	if testing.expect_value(t, len(f.doc.guides), 2) {
		testing.expect_value(t, f.doc.guides[1].orientation, deck.Guide_Orientation.Vertical)
	}
	// Escape (a cancelled gesture) makes none.
	_, _ = ruler_pointer(w, {phase = .Press, has_target = true, target_id = left_id, point = lp})
	_, _ = ruler_pointer(w, {phase = .Move, has_target = true, target_id = left_id, point = quarter})
	_, _ = ruler_pointer(w, {phase = .Cancel})
	testing.expect_value(t, len(f.doc.guides), 2)

	// Never in Present.
	w.presenting = true
	testing.expect(t, !ruler_shown(w))
	w.presenting = false
}

@(test)
test_ruler_steps_stay_readable :: proc(t: ^testing.T) {
	inch := Ruler_Unit{emu = 914_400, name = "in", divisions = RULER_INCH_DIVISIONS[:]}
	d, every := ruler_steps(inch, 96)
	testing.expect_value(t, d, 8)
	testing.expect_value(t, every, 1)
	d, every = ruler_steps(inch, 12)
	testing.expect_value(t, d, 2)
	testing.expect_value(t, every, 5)
	cm := Ruler_Unit{emu = 360_000, name = "cm", divisions = RULER_CM_DIVISIONS[:]}
	d, every = ruler_steps(cm, 38)
	testing.expect_value(t, d, 2)
	testing.expect_value(t, every, 1)
	d, _ = ruler_steps(cm, 76)
	testing.expect_value(t, d, 10)
	// The zoom map and its inverse agree.
	m := Ruler_Map{active = true, scale = 2, pan = {13, -7}, c = {400, 300}}
	p := dagda.Point{123, 456}
	q := ruler_from_window(m, ruler_to_window(m, p))
	testing.expect(t, abs(q.x - p.x) < 1e-3 && abs(q.y - p.y) < 1e-3)
}
