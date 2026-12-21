#+test
package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

@(private = "file")
mv_button :: proc(down: bool, x, y: f32) -> sdl.Event {
	ev: sdl.Event
	ev.type = down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP
	ev.button.button = sdl.BUTTON_LEFT
	ev.button.down = down
	ev.button.x, ev.button.y = x, y
	ev.button.clicks = 1
	return ev
}

@(private = "file")
mv_motion :: proc(x, y: f32) -> sdl.Event {
	ev: sdl.Event
	ev.type = .MOUSE_MOTION
	ev.motion.x, ev.motion.y = x, y
	return ev
}

@(private = "file")
master_title :: proc(d: ^deck.Deck) -> dagda.Object_Id {
	for ph in d.masters[0].placeholders { if ph.kind == .Title { return ph.id } }
	return 0
}

// Press and release on an element's centre, optionally dragging by (dx, dy).
@(private = "file")
mv_drag :: proc(t: ^testing.T, f: ^Fixture, id: dagda.Object_Id, dx, dy: f32, loc := #caller_location) {
	resolved := frame(t, f)
	defer dagda.frame_destroy(&resolved)
	el, ok := dagda.find(resolved, id)
	if !testing.expect(t, ok, "element not in the frame", loc = loc) { return }
	x, y := el.bounds.x + el.bounds.width / 2, el.bounds.y + el.bounds.height / 2
	p: sdlhost.Pointer_State
	down, move, up := mv_button(true, x, y), mv_motion(x + dx, y + dy), mv_button(false, x + dx, y + dy)
	_ = sdlhost.pointer_handle_event(&p, resolved, &down, window_pointer, &f.window)
	if dx != 0 || dy != 0 { _ = sdlhost.pointer_handle_event(&p, resolved, &move, window_pointer, &f.window) }
	_ = sdlhost.pointer_handle_event(&p, resolved, &up, window_pointer, &f.window)
}

// View > Slide Master opens on the selected slide's layout with the master
// and every layout in the rail; Escape closes it on the same slide.
@(test)
test_slide_master_view_opens_on_the_slides_layout_and_closes_back :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.selected = f.b.slide
	testing.expect(t, command_available(w, .Slide_Master))
	testing.expect_value(t, command_label(w, .Slide_Master), "Slide Master")
	testing.expect(t, !command_available(w, .Insert_Placeholder))
	testing.expect(t, command_run(w, .Slide_Master, .Local))
	testing.expect(t, w.master_view.active)
	testing.expect_value(t, w.master_view.owner, u64(deck.slide_by_id(&f.doc, f.b.slide).layout_id))
	testing.expect_value(t, command_label(w, .Slide_Master), "Close Master View")

	rows, _ := canvas_role_count(w, ROLE_MASTER_ROW)
	testing.expect_value(t, rows, 1 + len(f.doc.masters[0].layouts))
	phs, _ := canvas_role_count(w, ROLE_MASTER_PLACEHOLDER)
	_, l := deck.find_layout(&f.doc, deck.Layout_Id(w.master_view.owner))
	testing.expect_value(t, phs, len(l.placeholders))
	// Slide commands wait for Normal View; Insert > Placeholder is here.
	testing.expect(t, !command_available(w, .Add_Slide))
	testing.expect(t, !command_available(w, .Slide_Sorter))
	testing.expect(t, command_available(w, .Insert_Placeholder))
	testing.expect(t, command_available(w, .Rectangle))
	testing.expect(t, command_available(w, .Undo) == (deck.history_len(&f.doc) > 0))
	resolved := frame(t, &f)
	dagda.frame_destroy(&resolved)

	// Down moves through the rail; Escape closes.
	owner := w.master_view.owner
	testing.expect(t, master_view_key(w, .Down, {}))
	testing.expect(t, w.master_view.owner != owner)
	testing.expect(t, master_view_key(w, .Home, {}))
	testing.expect_value(t, w.master_view.owner, u64(f.doc.masters[0].id))
	testing.expect(t, master_view_key(w, .Escape, {}))
	testing.expect(t, !w.master_view.active)
	testing.expect_value(t, w.selected, f.b.slide)
}

// Changing the master title's font, size and colour in Slide Master view
// shows on every slide and is undone in one step each.
@(test)
test_master_view_title_style_reaches_every_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, master_view_open(w))
	testing.expect(t, master_view_key(w, .Home, {}))
	title := master_title(&f.doc)
	mv_drag(t, &f, title, 0, 0)
	testing.expect_value(t, w.master_view.selected, title)
	testing.expect(t, command_available(w, .Bold))
	testing.expect(t, command_available(w, .Text_Color))
	testing.expect(t, command_run(w, .Bold, .Local))
	testing.expect(t, master_view_apply_color(w, .Text, {200, 30, 30, 255}, PERSON))
	testing.expect(t, master_view_apply_family(w, "DejaVu Serif", PERSON))
	testing.expect(t, command_run(w, .Larger_Text, .Local))
	steps := deck.history_len(&f.doc)
	for slide in ([2]deck.Slide_Id{f.a.slide, f.b.slide}) {
		look := deck.slide_title_look(&f.doc, deck.slide_by_id(&f.doc, slide))
		testing.expect(t, look.bold)
		testing.expect_value(t, look.color, dagda.Color{200, 30, 30, 255})
		testing.expect_value(t, look.family, "DejaVu Serif")
		testing.expect_value(t, look.scale, f32(3800) / 3600)
	}
	// The Normal View title and its thumbnail take the new colour.
	testing.expect(t, master_view_close(w))
	window_canvas(w)
	testing.expect_value(t, w.field_colors[0].text, sdl.Color{200, 30, 30, 255})
	count := 0
	for entry in w.label_styles[THUMB_STYLES_START:THUMB_STYLES_START + 2 * OUTLINE_PAGE_SIZE] {
		if c, ok := entry.style.color.?; ok && entry.id != 0 && c == (dagda.Color{200, 30, 30, 255}) { count += 1 }
	}
	testing.expect_value(t, count, 2)
	for _ in 0 ..< steps { testing.expect(t, undo_for_author(w, PERSON)) }
	look := deck.slide_title_look(&f.doc, deck.slide_by_id(&f.doc, f.a.slide))
	testing.expect_value(t, look, deck.Placeholder_Look{color = deck.palette(f.doc.theme).title, scale = 1})
}

// Strikethrough on the master title strikes every slide's title, drawn
// under the slide's own runs, in one undo step.
@(test)
test_master_view_strikethrough_reaches_every_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, master_view_open(w))
	testing.expect(t, master_view_key(w, .Home, {}))
	title := master_title(&f.doc)
	mv_drag(t, &f, title, 0, 0)
	testing.expect(t, command_available(w, .Strikethrough))
	steps := deck.history_len(&f.doc)
	testing.expect(t, command_run(w, .Strikethrough, .Local))
	testing.expect_value(t, deck.history_len(&f.doc), steps + 1)
	for slide in ([2]deck.Slide_Id{f.a.slide, f.b.slide}) {
		testing.expect(t, deck.slide_title_look(&f.doc, deck.slide_by_id(&f.doc, slide)).strikethrough)
	}
	testing.expect(t, master_view_close(w))
	window_canvas(w)
	// Slot 0 is the slide title as the editor draws it.
	found := false
	for span in w.format.styled[0].spans {
		if span.start == 0 && (span.style.strikethrough.? or_else false) { found = true }
	}
	testing.expect(t, found)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect(t, !deck.slide_title_look(&f.doc, deck.slide_by_id(&f.doc, f.a.slide)).strikethrough)
}

// Dragging a placeholder moves it, as one undo step, on every slide that
// inherits it; Delete removes art; the theme applies to the master.
@(test)
test_master_view_moves_placeholders_and_edits_art :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.selected = f.b.slide
	testing.expect(t, master_view_open(w))
	testing.expect(t, master_view_key(w, .Home, {}))
	title := master_title(&f.doc)
	before, _ := master_object_rect(&f.doc, title)
	steps := deck.history_len(&f.doc)
	mv_drag(t, &f, title, 30, 20)
	after, _ := master_object_rect(&f.doc, title)
	testing.expect(t, after.x > before.x && after.y > before.y)
	testing.expect_value(t, after.width, before.width)
	testing.expect_value(t, deck.history_len(&f.doc), steps + 1)
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&f.doc, f.b.slide)).rect, after)
	// Arrow keys nudge.
	testing.expect(t, master_view_key(w, .Right, {}))
	nudged, _ := master_object_rect(&f.doc, title)
	testing.expect_value(t, nudged.x, after.x + BOX_NUDGE_EMU)

	// A rectangle and a text box, then Delete.
	testing.expect(t, command_run(w, .Rectangle, .Local))
	rect_id := w.master_view.selected
	_, art := deck.art_object(&f.doc, rect_id)
	testing.expect(t, art != nil && art.kind == .Shape)
	testing.expect(t, command_run(w, .Text_Box, .Local))
	box := w.master_view.selected
	window_canvas(w)
	testing.expect_value(t, w.editable[3], box)
	ok, handled := master_view_commit(w, box, "Confidential")
	testing.expect(t, ok && handled)
	_, art = deck.art_object(&f.doc, box)
	testing.expect_value(t, string(art.box.field.text), "Confidential")
	// The text shows behind every slide, and in its thumbnail.
	testing.expect(t, master_view_close(w))
	n, el := canvas_role_count(w, ROLE_BACKGROUND_TEXT)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, el.text, "Confidential")
	thumbs, _ := canvas_role_count(w, "thumbnail.background_text")
	testing.expect_value(t, thumbs, 2)
	testing.expect(t, master_view_open(w))
	testing.expect(t, master_view_key(w, .Home, {}))
	w.master_view.selected = rect_id
	testing.expect(t, master_view_key(w, .Delete, {}))
	_, gone := deck.art_object(&f.doc, rect_id)
	testing.expect(t, gone == nil)

	// A theme goes to the master.
	testing.expect(t, command_run(w, .Ocean, .Local))
	testing.expect_value(t, f.doc.theme, deck.Theme.Ocean)
	// Present leaves Slide Master view first.
	testing.expect(t, command_available(w, .Present))
}

// The rail's context menu adds, renames, duplicates and deletes layouts;
// a deleted layout's slides keep their content on the nearest layout, and
// a layout with a picture placeholder is there for New Slide.
@(test)
test_master_view_rail_menu_manages_layouts :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.selected = f.b.slide
	testing.expect(t, master_view_open(w))
	window_canvas(w)
	in_use := deck.slide_by_id(&f.doc, f.b.slide).layout_id
	row := -1
	for id, i in w.master_view.rows[:w.master_view.row_count] { if id == u64(in_use) { row = i } }
	if !testing.expect(t, row > 0) { return }
	menu := w.menus.rows[row]
	testing.expect_value(t, menu.target_id, dagda.Object_Id(in_use))
	testing.expect_value(t, len(menu.items), len(Master_Row_Command))
	// The master's row cannot be renamed or deleted.
	testing.expect(t, !w.menus.rows[0].items[int(Master_Row_Command.Delete_Layout)].enabled)

	layouts := len(f.doc.masters[0].layouts)
	testing.expect(t, window_action(w, w.master_view.row_items[row][.Add_Layout], .Activate))
	testing.expect_value(t, len(f.doc.masters[0].layouts), layouts + 1)
	added := w.master_view.owner
	// Rename by typing into the row.
	testing.expect(t, master_row_run(w, added, .Rename_Layout, .Local))
	window_canvas(w)
	testing.expect_value(t, w.editable[4], w.master_view.rename)
	ok, handled := master_view_commit(w, w.master_view.rename, "Photo Page")
	testing.expect(t, ok && handled)
	_, l := deck.find_layout(&f.doc, deck.Layout_Id(added))
	testing.expect_value(t, deck.name_string(&l.name), "Photo Page")
	// Insert > Placeholder > Picture on it.
	window_canvas(w)
	pic_item := w.master_view.placeholder_items[3]
	testing.expect(t, window_action(w, pic_item, .Activate))
	_, l = deck.find_layout(&f.doc, deck.Layout_Id(added))
	testing.expect_value(t, l.placeholders[len(l.placeholders) - 1].kind, deck.Placeholder_Type.Picture)
	// New Slide offers it.
	testing.expect(t, master_view_close(w))
	added_slide, err := deck.add_slide_layout(&f.doc, "Photo", PERSON, deck.Layout_Id(added))
	testing.expect_value(t, err, deck.Error.None)
	pictures := 0
	for &ph in deck.slide_by_id(&f.doc, added_slide.slide).placeholders { if ph.kind == .Picture { pictures += 1 } }
	testing.expect_value(t, pictures, 1)

	// Delete the in-use layout from its row: the slide keeps its title.
	testing.expect(t, master_view_open(w))
	window_canvas(w)
	for id, i in w.master_view.rows[:w.master_view.row_count] { if id == u64(in_use) { row = i } }
	testing.expect(t, window_action(w, w.master_view.row_items[row][.Delete_Layout], .Activate))
	s := deck.slide_by_id(&f.doc, f.b.slide)
	testing.expect(t, s.layout_id != in_use)
	testing.expect_value(t, string(deck.title_field(s).text), SECOND)
	// One undo brings the layout back under the slide.
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_by_id(&f.doc, f.b.slide).layout_id, in_use)
	// Undo everything: the master is as it was.
	for deck.history_len(&f.doc) > 0 { if !testing.expect(t, undo_for_author(w, PERSON)) { return } }
	testing.expect_value(t, len(f.doc.masters[0].layouts), layouts)
	window_canvas(w)
	testing.expect(t, w.master_view.active)
}
