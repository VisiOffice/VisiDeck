#+test
package main

import "core:strings"
import "core:testing"
import "core:time"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
LAYERS_TILE :: #load("../tests/fixtures/shape-tile.png", []u8)

@(private = "file")
Layers_Slide :: struct {
	slide:   deck.Slide_Id,
	rect:    dagda.Object_Id, // locked
	ellipse: dagda.Object_Id,
	picture: dagda.Object_Id, // hidden
	master:  u64,
	layout:  u64,
	layout_name: string,
}

// layers_slide gives the selected slide master art, layout art, its own
// background, a footer, a locked rectangle, an ellipse and a hidden
// picture, as #77's checks ask.
@(private = "file")
layers_slide :: proc(t: ^testing.T, f: ^Fixture) -> (ls: Layers_Slide) {
	d := &f.doc
	w := &f.window
	s := deck.slide_by_id(d, w.selected)
	m, l := deck.slide_master_layout(d, s)
	ls.slide, ls.master, ls.layout = s.id, u64(m.id), u64(l.id)
	ls.layout_name = deck.name_string(&l.name)
	m.art.allocator = d.allocator
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {
		id = dagda.Object_Id(deck.MASTER_ID_START + 900), kind = .Rectangle, rect = {0, 0, 12_192_000, 600_000},
		fill = deck.color_from_rgba({20, 160, 40, 255}), outline = deck.color_transparent(),
	}})
	l.art.allocator = d.allocator
	append(&l.art, deck.Art_Object{kind = .Shape, shape = {
		id = dagda.Object_Id(deck.MASTER_ID_START + 901), kind = .Ellipse, rect = {10_000_000, 5_000_000, 1_500_000, 1_500_000},
		fill = deck.color_from_rgba({200, 30, 30, 255}), outline = deck.color_transparent(),
	}})
	testing.expect(t, deck.set_slide_background(d, s.id, deck.solid_background(deck.color_from_rgba({250, 240, 200, 255})), PERSON).changed)
	footer := "Quarterly review"
	testing.expect(t, deck.set_slide_header_footer(d, s.id, {flags = deck.FOOTER_SHOW_FOOTER, footer_text = transmute([]u8)footer}, PERSON).changed)
	err: deck.Error
	ls.rect, err = deck.insert_shape(d, s.id, {kind = .Rectangle, rect = {1_000_000, 2_000_000, 2_000_000, 1_000_000}, fill = deck.color_from_rgba({30, 60, 200, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	ls.ellipse, err = deck.insert_shape(d, s.id, {kind = .Ellipse, rect = {4_000_000, 2_000_000, 2_000_000, 1_000_000}, fill = deck.color_from_rgba({30, 160, 160, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	ls.picture, err = deck.insert_shape(d, s.id, {kind = .Picture, rect = {7_000_000, 2_000_000, 2_000_000, 2_000_000}}, PERSON, LAYERS_TILE)
	testing.expect_value(t, err, deck.Error.None)
	_, rev := deck.object_revision(d, ls.rect)
	testing.expect(t, deck.set_object_locked(d, {id = ls.rect, base_revision = rev}, true, PERSON).changed)
	_, rev = deck.object_revision(d, ls.picture)
	testing.expect(t, deck.set_object_hidden(d, {id = ls.picture, base_revision = rev}, true, PERSON).changed)
	return
}

@(private = "file")
layers_tabs :: proc(canvas: dagda.Canvas) -> (tabs: [dynamic]dagda.Canvas_Element) {
	tabs = make([dynamic]dagda.Canvas_Element, context.temp_allocator)
	for el in canvas.elements {
		if el.info.role == ROLE_LAYERS_CARD { append(&tabs, el) }
	}
	return
}

@(private = "file")
has_role :: proc(canvas: dagda.Canvas, role: string) -> bool {
	for el in canvas.elements { if el.info.role == role { return true } }
	return false
}

@(private = "file")
has_id :: proc(canvas: dagda.Canvas, id: dagda.Object_Id) -> bool {
	for el in canvas.elements { if el.info.id == id { return true } }
	return false
}

@(private = "file")
a11y_name :: proc(w: ^Window, id: dagda.Object_Id) -> string {
	for node in w.chrome.a11y_nodes[:w.chrome.a11y_used] { if node.id == id { return node.name } }
	return ""
}

@(private = "file")
card_index :: proc(w: ^Window, label: string) -> int {
	for i in 0 ..< w.layers.count { if layers_card_label(w, i) == label { return i } }
	return -1
}

@(private = "file")
click_card :: proc(w: ^Window, k: int) -> bool {
	hit := w.layers.storage.ids[k][1]
	at := layers_sheet(w, k)
	p := dagda.Point{at.x + 10, at.y + 10}
	_ = window_pointer(w, {phase = .Press, has_target = true, target_id = hit, point = p})
	return window_pointer(w, {phase = .Release, has_target = true, target_id = hit, point = p})
}

// View > Layers lists one card per layer, back to front, each with what it
// is and where it comes from; hidden ones are veiled and locked ones show
// a padlock, and the screen reader hears both.
@(test)
test_layers_cards_label_source_and_order :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	ls := layers_slide(t, &f)
	closed := window_canvas(w)
	testing.expect(t, !has_role(closed, ROLE_LAYERS_CARD))
	testing.expect(t, !has_id(closed, ls.picture), "a hidden picture is not drawn on the slide")

	testing.expect(t, command_available(w, .Layers))
	testing.expect(t, command_run(w, .Layers, .Local))
	testing.expect(t, w.layers.open)
	canvas := window_canvas(w)
	tabs := layers_tabs(canvas)
	layout := strings.concatenate({"Layout: ", ls.layout_name}, context.temp_allocator)
	placeholder := strings.concatenate({"Placeholder, Layout: ", ls.layout_name}, context.temp_allocator)
	want := [?][2]string{
		{"Slide background", "Slide"},
		{"Master art", "Master"},
		{"Layout art", layout},
		{"Footer", "Header & Footer"},
		{"Title", placeholder},
		{"Body", placeholder},
		{"Rectangle 1", "Slide"},
		{"Ellipse 1", "Slide"},
		{"Picture 1", "Slide"},
	}
	if !testing.expect_value(t, len(tabs), len(want)) { return }
	for pair, i in want {
		testing.expect_value(t, layers_card_label(w, i), pair[0])
		testing.expect_value(t, layers_card_source(w, i), pair[1])
		testing.expect_value(t, tabs[i].text, strings.concatenate({pair[0], " · ", pair[1]}, context.temp_allocator))
	}
	// Back to front: each tab is lower and further right than the last.
	for i in 1 ..< len(tabs) {
		testing.expect(t, tabs[i].bounds.y > tabs[i - 1].bounds.y && tabs[i].bounds.x >= tabs[i - 1].bounds.x)
	}
	rect, pic := card_index(w, "Rectangle 1"), card_index(w, "Picture 1")
	testing.expect_value(t, a11y_name(w, tabs[rect].info.id), "Rectangle 1, from Slide, locked")
	testing.expect_value(t, a11y_name(w, tabs[pic].info.id), "Picture 1, from Slide, hidden")
	testing.expect_value(t, a11y_name(w, tabs[1].info.id), "Master art, from Master")
	// The hidden picture is drawn on its card, under a veil; the locked
	// rectangle's tab has a padlock.
	testing.expect(t, has_id(canvas, ls.picture))
	testing.expect(t, has_id(canvas, w.layers.storage.ids[pic][2]))
	testing.expect(t, has_id(canvas, w.layers.storage.ids[rect][5]))
	testing.expect(t, !has_id(canvas, w.layers.storage.ids[rect][2]))
	// Each card holds only its layer: the master's band sits on the master
	// art card's sheet, the picture on its own.
	sheet_of :: proc(w: ^Window, k: int) -> dagda.Rect { return layers_sheet(w, k) }
	inside :: proc(r, sheet: dagda.Rect) -> bool {
		return r.x >= sheet.x - 0.5 && r.y >= sheet.y - 0.5 && r.x + r.width <= sheet.x + sheet.width + 0.5 && r.y + r.height <= sheet.y + sheet.height + 0.5
	}
	for el in canvas.elements {
		switch {
		case el.info.role == ROLE_BACKGROUND_ART && el.kind == .Rectangle: testing.expect(t, inside(el.bounds, sheet_of(w, 1)))
		case el.info.role == ROLE_BACKGROUND_ART && el.kind == .Ellipse:   testing.expect(t, inside(el.bounds, sheet_of(w, 2)))
		case el.info.id == ls.picture:                                     testing.expect(t, inside(el.bounds, sheet_of(w, pic)))
		case el.info.id == ls.ellipse:                                     testing.expect(t, inside(el.bounds, sheet_of(w, card_index(w, "Ellipse 1"))))
		}
	}
	resolved, unique := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	testing.expect(t, unique, "element IDs must be unique with the layers open")
	dagda.frame_destroy(&resolved)

	// The menu shows it checked; toggling again puts the slide back.
	testing.expect(t, command_run(w, .Layers, .Local))
	testing.expect(t, !w.layers.open)
	testing.expect(t, !has_role(window_canvas(w), ROLE_LAYERS_CARD))
	// The driver cannot open the person's view.
	testing.expect(t, !command_run(w, .Layers, .Driver))
	testing.expect(t, !w.layers.open)
}

// A top-level group is one card named for the group; its nested groups
// and objects move with it.
@(test)
test_layers_group_is_one_card :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	ids: [3]dagda.Object_Id
	for &id, i in ids {
		id, _ = deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {i32(1_000_000 + 2_500_000 * i), 2_000_000, 2_000_000, 1_000_000}}, PERSON)
	}
	inner, res := deck.group_objects(&f.doc, s.id, ids[:2], PERSON, "Pair")
	testing.expect_value(t, res.err, deck.Error.None)
	outer, res2 := deck.group_objects(&f.doc, s.id, {inner, ids[2]}, PERSON, "Diagram")
	testing.expect_value(t, res2.err, deck.Error.None)
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	k := card_index(w, "Diagram")
	testing.expect(t, k >= 0)
	testing.expect_value(t, layers_card_source(w, k), "Group of 3")
	testing.expect_value(t, card_index(w, "Pair"), -1)
	testing.expect_value(t, card_index(w, "Rectangle 1"), -1)
	// Clicking it selects the group.
	testing.expect(t, click_card(w, k))
	testing.expect(t, !w.layers.open)
	testing.expect_value(t, w.box.selected, outer)
}

// Clicking a card selects its object and returns to the slide.
@(test)
test_layers_click_selects :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	ls := layers_slide(t, &f)
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect(t, click_card(w, card_index(w, "Ellipse 1")))
	testing.expect(t, !w.layers.open)
	testing.expect_value(t, w.box.selected, ls.ellipse)
	// Its tab, from the keyboard, does the same.
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	k := card_index(w, "Picture 1")
	testing.expect(t, window_action(w, w.layers.storage.ids[k][3], .Activate))
	testing.expect_value(t, w.box.selected, ls.picture)
}

// Dragging an object's card along the cascade restacks it in one undo
// step; a locked object stays put and says why.
@(test)
test_layers_drag_reorders_in_one_step :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	ls := layers_slide(t, &f)
	s := deck.slide_by_id(&f.doc, ls.slide)
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	before := deck.history_len(&f.doc)
	order_before := deck.layer_index(s, ls.ellipse)
	from, to := card_index(w, "Ellipse 1"), card_index(w, "Picture 1")
	tab := w.layers.storage.ids[from][3]
	start_at := layers_sheet(w, from)
	end_at := layers_sheet(w, to)
	p0 := dagda.Point{start_at.x + 20, start_at.y - w.layers.tab_h / 2}
	p1 := dagda.Point{end_at.x + 20, end_at.y - w.layers.tab_h / 2}
	_ = window_pointer(w, {phase = .Press, has_target = true, target_id = tab, point = p0})
	testing.expect(t, window_pointer(w, {phase = .Move, has_target = true, target_id = tab, point = p1}))
	testing.expect(t, w.layers.press.dragging)
	testing.expect_value(t, w.layers.press.drop, to)
	testing.expect(t, has_id(window_canvas(w), w.layers.marker_id))
	testing.expect(t, window_pointer(w, {phase = .Release, has_target = true, target_id = tab, point = p1}))
	// The host's own activation of the pressed tab is not a second click.
	_, _ = layers_action(w, tab)
	testing.expect(t, w.layers.open)
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	testing.expect(t, deck.layer_index(s, ls.ellipse) > deck.layer_index(s, ls.picture))
	window_canvas(w)
	testing.expect_value(t, layers_card_label(w, to), "Ellipse 1")

	testing.expect_value(t, deck.undo(&f.doc, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_index(s, ls.ellipse), order_before)
	testing.expect_value(t, deck.redo(&f.doc, PERSON).err, deck.Error.None)
	testing.expect(t, deck.layer_index(s, ls.ellipse) > deck.layer_index(s, ls.picture))

	// Undo from the window leaves the cards out, to show what it did.
	testing.expect(t, command_run(w, .Undo, .Local))
	testing.expect(t, w.layers.open)
	testing.expect_value(t, deck.layer_index(s, ls.ellipse), order_before)

	// The locked rectangle does not move.
	window_canvas(w)
	rect := card_index(w, "Rectangle 1")
	h := deck.history_len(&f.doc)
	testing.expect(t, layers_move(w, rect, rect + 2))
	testing.expect_value(t, deck.history_len(&f.doc), h)
	testing.expect_value(t, string(w.file.message_buf[:w.file.message_len]), LAYERS_LOCKED_MESSAGE)
}

// A master or layout card opens Slide Master view on that master or
// layout.
@(test)
test_layers_master_card_opens_slide_master :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	ls := layers_slide(t, &f)
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect(t, click_card(w, card_index(w, "Master art")))
	testing.expect(t, !w.layers.open)
	testing.expect(t, w.master_view.active)
	testing.expect_value(t, w.master_view.owner, ls.master)
	testing.expect(t, !command_available(w, .Layers))
	testing.expect(t, master_view_close(w))

	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect(t, click_card(w, card_index(w, "Layout art")))
	testing.expect(t, w.master_view.active)
	testing.expect_value(t, w.master_view.owner, ls.layout)
	testing.expect(t, master_view_close(w))

	// The slide's own background opens Format Background; the footer,
	// Header & Footer.
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect(t, click_card(w, card_index(w, "Slide background")))
	testing.expect(t, w.format_bg.open)
}

// Arrows move between cards, Enter picks one and Escape closes; keys do
// not reach the objects behind the cards.
@(test)
test_layers_keyboard :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	ls := layers_slide(t, &f)
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	last := w.layers.count - 1
	testing.expect_value(t, w.layers.focus, last)
	testing.expect_value(t, w.chrome.scopes[LAYERS_SCOPE_INDEX].kind, dagda.Focus_Scope_Kind.Modal)
	testing.expect(t, len(w.chrome.scopes[LAYERS_SCOPE_INDEX].members) >= 2 * w.layers.count)
	testing.expect(t, navigation_key(w, .Up, {}, false, .Local))
	testing.expect_value(t, w.layers.focus, last - 1)
	testing.expect(t, navigation_key(w, .Home, {}, false, .Local))
	testing.expect_value(t, w.layers.focus, 0)
	testing.expect(t, navigation_key(w, .Delete, {}, false, .Local))
	testing.expect(t, w.layers.open)
	testing.expect(t, navigation_key(w, .End, {}, false, .Local))
	testing.expect(t, navigation_key(w, .Left, {}, false, .Local))
	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	testing.expect(t, !w.layers.open)
	testing.expect_value(t, w.box.selected, ls.ellipse)
	testing.expect(t, command_run(w, .Layers, .Local))
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.layers.open)
}

@(private = "file")
key_up :: proc() -> bool { return false }

// F4 held is a peek: letting go closes the view. A tap leaves it open, and
// F4 again closes it. Key repeats do nothing.
@(test)
test_layers_peek_key :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layers.key_held = key_up
	testing.expect(t, keyboard_action(w, {name = ROLE_VIEW_LAYERS, source = .Key, origin = .Local}))
	testing.expect(t, w.layers.open && w.layers.peek)
	testing.expect(t, keyboard_action(w, {name = ROLE_VIEW_LAYERS, source = .Key, origin = .Local, repeat = true}))
	testing.expect(t, w.layers.open)
	// Let go at once: a tap.
	testing.expect(t, !layers_update(w, w.layers.peek_ms + 50))
	testing.expect(t, w.layers.open && !w.layers.peek)
	testing.expect(t, keyboard_action(w, {name = ROLE_VIEW_LAYERS, source = .Key, origin = .Local}))
	testing.expect(t, !w.layers.open)
	// Held, then let go: a peek.
	testing.expect(t, keyboard_action(w, {name = ROLE_VIEW_LAYERS, source = .Key, origin = .Local}))
	testing.expect(t, w.layers.open)
	_ = layers_update(w, w.layers.peek_ms + LAYERS_PEEK_HOLD_MS + 20)
	testing.expect(t, !w.layers.open)
}

// The cards fan out from the middle of the cascade; the view costs nothing
// but its flag when closed.
@(test)
test_layers_spread_and_closed_cost :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = layers_slide(t, &f)
	window_canvas(w)
	full := w.chrome.slide_rect
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect(t, w.chrome.slide_rect.width < full.width)
	testing.expect_value(t, w.layers.spread, f32(1))
	// Halfway through opening the cards are halfway out.
	v := &w.layers
	v.duration, v.start_ms = 1000, 0
	testing.expect(t, layers_progress(w, 0) == 0)
	mid := layers_progress(w, 500)
	testing.expect(t, mid > 0.5 && mid < 1)
	v.spread = 0
	a, b := layers_sheet(w, 0), layers_sheet(w, v.count - 1)
	testing.expect_value(t, a, b)
	v.duration = 0
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect_value(t, w.chrome.slide_rect, full)
	testing.expect_value(t, w.chrome.scopes[LAYERS_SCOPE_INDEX].id, dagda.Object_Id(0))
}

// A slide full of objects opens with one card each, unique IDs, and stays
// quick to build.
@(test)
test_layers_full_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	added := 0
	for i in 0 ..< deck.MAX_SLIDE_SHAPES {
		kind := i % 3 == 0 ? deck.Shape_Kind.Picture : deck.Shape_Kind.Rectangle
		rect := deck.Box_Rect{i32(200_000 + (i % 20) * 550_000), i32(300_000 + (i / 20) * 600_000), 500_000, 500_000}
		if _, err := deck.insert_shape(&f.doc, s.id, {kind = kind, rect = rect}, PERSON, kind == .Picture ? LAYERS_TILE : nil); err != .None { break }
		added += 1
	}
	testing.expect(t, added > 100)
	testing.expect(t, command_run(w, .Layers, .Local))
	window_canvas(w)
	testing.expect(t, w.layers.count >= added + 2)
	resolved, unique := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	testing.expect(t, unique)
	dagda.frame_destroy(&resolved)
	tabs := layers_tabs(window_canvas(w))
	testing.expect_value(t, len(tabs), w.layers.count)
	// Keyboard focus at the far end scrolls it into view.
	testing.expect(t, navigation_key(w, .Home, {}, false, .Local))
	window_canvas(w)
	first := layers_sheet(w, 0)
	testing.expect(t, first.y - w.layers.tab_h >= w.chrome.stage_rect.y)
	runs := 20
	t0 := time.tick_now()
	for _ in 0 ..< runs { window_canvas(w) }
	per := time.duration_milliseconds(time.tick_since(t0)) / f64(runs)
	testing.expectf(t, per < 16, "a frame with %d cards took %.2f ms to build", w.layers.count, per)
}
