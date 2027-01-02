#+test
package main

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/driver"
import "dagda:dagda/sdlhost"
import deck "../deck"
import bridge "../edit_bridge"
import exporter "../export"

FIRST :: "Quarterly results"
SECOND :: "Next steps"

Fixture :: struct {
	doc:    deck.Deck,
	window: Window,
	a, b:   deck.Title_Snapshot,
	chooser_calls: int,
	chooser_start_path: string,
}

test_canvas_storage :: proc(t: ^testing.T) -> ^Canvas_Storage {
	storage := new(Canvas_Storage)
	testing.cleanup(t, proc(data: rawptr) {s := (^Canvas_Storage)(data); release_picture_views(&s.picture_views); for spans in s.box_spans { delete(spans) }; for aligns in s.shape_aligns { delete(aligns) }; delete(s.find.matches); delete(s.selection_pane.collapsed); delete(s.paste_runs); strings.builder_destroy(&s.paste_buf); free(s)}, storage)
	return storage
}

start :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	if !testing.expect_value(t, deck.init(&f.doc, {FIRST, SECOND}), deck.Error.None) {
		return false
	}
	if !testing.expect(t, window_init(&f.window, &f.doc, test_canvas_storage(t))) {
		return false
	}
	order, _ := deck.slide_order(&f.doc)
	f.a, _ = deck.find_title(&f.doc, order[0], deck.ROLE_TITLE)
	f.b, _ = deck.find_title(&f.doc, order[1], deck.ROLE_TITLE)
	return true
}

// frame resolves the window the way the host does after every change.
frame :: proc(t: ^testing.T, f: ^Fixture) -> dagda.Frame {
	resolved, ok := dagda.resolve_canvas(window_canvas(&f.window), DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok, "element IDs must be unique within the window")
	return resolved
}

expect_text :: proc(t: ^testing.T, f: ^Fixture, id: dagda.Object_Id, want: string, loc := #caller_location) {
	resolved := frame(t, f)
	defer dagda.frame_destroy(&resolved)
	el, found := dagda.find(resolved, id)
	testing.expect(t, found, "element is not in the window", loc = loc)
	testing.expect_value(t, el.text, want, loc = loc)
}

// Both title edits are discoverable, including on off-page slides.
offered :: proc(app: sdlhost.App) -> (titles: [deck.MAX_SLIDES]dagda.Object_Id, count: int) {
	for edit in app.edits.edits {
		if edit.edit != bridge.EDIT_SET_RECT || edit.object_id == app.multiline_text_targets[0] {
			continue
		}
		out: [2]dagda.Advertised_Edit
		written, total := dagda.edits_for(app.edits.edits, edit.object_id, out[:])
		if written != 2 || total < 7 || total > 11 || out[0].edit != bridge.EDIT_REPLACE_TEXT || out[1].argument != .Rect {
			return {}, -1
		}
		titles[count] = edit.object_id
		count += 1
	}
	return
}

// editable_count is how many different fields the host may edit.
editable_count :: proc(app: sdlhost.App) -> (count: int) {
	for id, i in app.editable_text_targets {
		again := false
		for other in app.editable_text_targets[:i] {
			again ||= other == id
		}
		if !again {
			count += 1
		}
	}
	return
}

press :: proc(f: ^Fixture, id: dagda.Object_Id) -> bool {
	return window_pointer(&f.window, {phase = .Press, has_target = true, target_id = id})
}

@(test)
test_one_document_target_per_title :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)

	// Discovery by the deck's role finds each title exactly once, under
	// the deck's own ID.
	query := dagda.query_by_role(resolved, deck.ROLE_TITLE)
	found: [deck.SLIDE_COUNT + 1]dagda.Object_Id
	n := 0
	for el in dagda.next_match(&query) {
		found[n] = el.info.id
		n += 1
	}
	testing.expect_value(t, n, deck.SLIDE_COUNT)
	testing.expect_value(t, found[0], f.a.object.id)
	testing.expect_value(t, found[1], f.b.object.id)

	// The headline shows the selected title under a different ID and role.
	headline, shown := dagda.find(resolved, headline_id(&f.window, f.a.object.id))
	testing.expect(t, shown)
	testing.expect_value(t, headline.info.role, ROLE_HEADLINE)
	testing.expect_value(t, headline.text, FIRST)
	testing.expect(t, headline.info.id != f.a.object.id)

	// Both document roles can be edited. Only the body is multiline.
	app := window_app(&f.window)
	_, offered_count := offered(app)
	testing.expect_value(t, offered_count, deck.SLIDE_COUNT)
	body, _ := deck.find_body(&f.doc, f.window.selected)
	testing.expect_value(t, app.multiline_text_targets[0], body.object.id)
	testing.expect(t, sdlhost.text_edit_is_multiline(app.text_edit, app.editable_text_targets, app.multiline_text_targets, body.object.id))
	testing.expect(t, !sdlhost.text_edit_is_multiline(app.text_edit, app.editable_text_targets, app.multiline_text_targets, f.a.object.id))
	for edit in app.edits.edits {
		if edit.object_id == 0 {
			continue
		}
		if edit.edit == "insert_text_box" || edit.edit == bridge.EDIT_INSERT_SHAPE || edit.edit == "set_default_font" || edit.edit == bridge.EDIT_SET_SLIDE_SIZE || edit.edit == bridge.EDIT_ADD_SLIDE || edit.edit == bridge.EDIT_PROPOSE_PLAN || edit.edit == bridge.EDIT_REPLACE_ALL || edit.edit == bridge.EDIT_SET_HIDDEN || edit.edit == bridge.EDIT_GROUP_OBJECTS || bridge.is_guide_edit(edit.edit) || bridge.is_background_edit(edit.edit) || bridge.is_header_footer_edit(edit.edit) {
			testing.expect_value(t, edit.object_id, dagda.Object_Id(f.window.selected))
			testing.expect_value(t, edit.object_id, f.window.slide_id)
			continue
		}
		field, err := deck.snapshot(&f.doc, edit.object_id)
		testing.expect_value(t, err, deck.Error.None)
		if field.object.role == deck.ROLE_NOTES {
			testing.expect(t, edit.edit == bridge.EDIT_REPLACE_TEXT || bridge.is_format_edit(edit.edit))
		} else {
			testing.expect(t, edit.object_id == f.a.object.id || edit.object_id == f.b.object.id || edit.object_id == body.object.id)
		}
	}
	_, title_known := window_revision_of(&f.window, f.b.object.id)
	_, headline_known := window_revision_of(&f.window, headline_id(&f.window, f.b.object.id))
	testing.expect(t, title_known)
	testing.expect(t, !headline_known, "a headline is a view of a title, not a second document object")

	// Every host-editable field maps back to a document field.
	for id in app.editable_text_targets {
		_, maps := field_snapshot(&f.window, id)
		testing.expect(t, maps)
	}
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, f.window.status_id))
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, f.window.slide_id))
}

@(test)
test_both_fields_commit_to_one_title :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	testing.expect(t, press(&f, f.b.object.id))

	testing.expect(t, window_commit(&f.window, f.b.object.id, "Next three steps"))
	expect_text(t, &f, f.b.object.id, "Next three steps")
	expect_text(t, &f, headline_id(&f.window, f.b.object.id), "Next three steps")

	testing.expect(t, window_commit(&f.window, headline_id(&f.window, f.b.object.id), "Next three small steps"))
	expect_text(t, &f, f.b.object.id, "Next three small steps")
	expect_text(t, &f, headline_id(&f.window, f.b.object.id), "Next three small steps")

	now, _ := deck.snapshot(&f.doc, f.b.object.id)
	testing.expect_value(t, now.revision, dagda.Revision(2))
	testing.expect_value(t, deck.history_len(&f.doc), 2)
	for i in 0 ..< 2 {
		change, _ := deck.history_at(&f.doc, i)
		testing.expect_value(t, change.object, f.b.object.id)
		testing.expect_value(t, change.actor, PERSON)
	}

	// Slide A is untouched.
	other, _ := deck.snapshot(&f.doc, f.a.object.id)
	testing.expect_value(t, other.text, FIRST)
	testing.expect_value(t, other.revision, dagda.Revision(0))

	// Nothing is recorded for the same text, or for a field that is not a title.
	testing.expect(t, !window_commit(&f.window, f.b.object.id, "Next three small steps"))
	testing.expect(t, !window_commit(&f.window, f.window.status_id, "x"))
	testing.expect(t, !window_commit(&f.window, f.b.object.id, "\xff"))
	testing.expect_value(t, deck.history_len(&f.doc), 2)
}

@(test)
test_pressing_a_row_selects_its_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)

	testing.expect(t, !press(&f, f.a.object.id), "slide A is already selected")
	testing.expect(t, !press(&f, headline_id(&f.window, f.a.object.id)))
	testing.expect(t, press(&f, f.window.slide_id), "the slide starts a marquee")
	testing.expect(t, window_pointer(&f.window, {phase = .Release, has_target = true, target_id = f.window.slide_id}))
	testing.expect(t, !window_pointer(&f.window, {phase = .Press}))
	testing.expect(t, !window_pointer(&f.window, {phase = .Release, has_target = true, target_id = f.b.object.id}))

	testing.expect(t, press(&f, f.b.object.id))
	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)
	_, old_shown := dagda.find(resolved, headline_id(&f.window, f.a.object.id))
	headline, shown := dagda.find(resolved, headline_id(&f.window, f.b.object.id))
	testing.expect(t, !old_shown)
	testing.expect(t, shown)
	testing.expect_value(t, headline.text, SECOND)
	testing.expect_value(t, f.doc.revision, dagda.Revision(0))
}

@(test)
test_undo_is_the_decks :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)

	testing.expect(t, !window_undo(&f.window), "nothing to undo yet")
	testing.expect(t, window_commit(&f.window, headline_id(&f.window, f.a.object.id), "Results"))
	testing.expect(t, window_field_undo(&f.window, f.a.object.id))
	expect_text(t, &f, f.a.object.id, FIRST)
	expect_text(t, &f, headline_id(&f.window, f.a.object.id), FIRST)
	now, _ := deck.snapshot(&f.doc, f.a.object.id)
	testing.expect_value(t, now.revision, dagda.Revision(2))
	testing.expect_value(t, deck.history_len(&f.doc), 0)
}

@(test)
test_agent_edits_are_revision_checked :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	app := window_app(&f.window)
	source := app.edits
	id := f.b.object.id
	rename :: proc(source: ^driver.Edit_Source, id: dagda.Object_Id, rev: dagda.Revision, text: string) -> dagda.Edit_Result {
		target := dagda.Action_Target{id = id, base_revision = rev}
		return dagda.commit_edit(source.edits, target, "replace_text", dagda.argument_text(text), source.handler, source.user_data)
	}

	testing.expect(t, window_commit(&f.window, id, "Next steps, typed"))
	testing.expect_value(t, rename(&source, id, 0, "Agent plan"), dagda.Edit_Result.Stale_Revision)
	rev, _ := source.revision_of(source.user_data, id)
	testing.expect_value(t, rev, dagda.Revision(1))
	expect_text(t, &f, id, "Next steps, typed")

	testing.expect_value(t, rename(&source, id, rev, "Agent plan"), dagda.Edit_Result.Applied)
	testing.expect_value(t, rename(&source, headline_id(&f.window, id), 2, "Other"), dagda.Edit_Result.Unknown_Object)
	expect_text(t, &f, id, "Agent plan")
	last, _ := deck.history_at(&f.doc, deck.history_len(&f.doc) - 1)
	testing.expect_value(t, last.actor, AGENT)

	// The agent wrote for the desktop author, so the desk's undo takes it back.
	testing.expect(t, window_undo(&f.window))
	expect_text(t, &f, id, "Next steps, typed")
}

// --- Documents whose IDs use the whole u64 range ---

Saved_Slide :: struct {
	slide: u64,
	title: u64,
	text:  string,
}

// start_loaded opens a version 1 document, written here by hand, and
// puts the window on it.
start_loaded :: proc(t: ^testing.T, f: ^Fixture, slides: [deck.SLIDE_COUNT]Saved_Slide) -> bool {
	buf: [256]u8
	at := copy(buf[:], deck.FORMAT_MAGIC)
	at = deck.put_u32(buf[:], at, deck.FORMAT_VERSION_1)
	at = deck.put_u32(buf[:], at, deck.SLIDE_COUNT)
	for s in slides {
		at = deck.put_u64(buf[:], at, s.slide)
		at = deck.put_u64(buf[:], at, s.title)
		at = deck.put_u32(buf[:], at, u32(len(s.text)))
		at += copy(buf[at:], s.text)
	}
	at = deck.put_u32(buf[:], at, hash.crc32(buf[:at]))
	if !testing.expect_value(t, deck.load(&f.doc, buf[:at]), deck.Codec_Error.None) {
		return false
	}
	if !testing.expect(t, window_init(&f.window, &f.doc, test_canvas_storage(t))) {
		deck.destroy(&f.doc)
		return false
	}
	order, _ := deck.slide_order(&f.doc)
	f.a, _ = deck.find_title(&f.doc, order[0], deck.ROLE_TITLE)
	f.b, _ = deck.find_title(&f.doc, order[1], deck.ROLE_TITLE)
	return true
}

// expect_fields_map_to_their_titles runs the window's whole contract
// over a loaded document: every frame resolves, each title is one edit
// target, and each title's row and headline edit that title and no
// other.
expect_fields_map_to_their_titles :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	titles := [deck.SLIDE_COUNT]deck.Title_Snapshot{f.a, f.b}
	app := window_app(&f.window)

	// No element shares an ID with a title or with another element.
	taken := [?]dagda.Object_Id {
		f.a.object.id,
		f.b.object.id,
		headline_id(&f.window, f.a.object.id),
		headline_id(&f.window, f.b.object.id),
		f.window.slide_id,
		f.window.status_id,
	}
	for id, i in taken {
		testing.expect(t, id != 0, "an element has no ID", loc = loc)
		for other in taken[:i] {
			testing.expectf(t, id != other, "two elements share the ID %d", u64(id), loc = loc)
		}
	}

	for title, i in titles {
		other := titles[1 - i]
		id := title.object.id
		headline := headline_id(&f.window, id)

		// Select the slide. The first is selected already.
		if f.window.selected != title.slide {
			testing.expectf(t, press(f, id), "pressing the row of title %d did not select its slide", u64(id), loc = loc)
		}
		testing.expect_value(t, f.window.selected, title.slide, loc = loc)

		// The window resolves, with one slide.title element per title
		// and this title's headline under its own ID.
		resolved, ok := dagda.resolve_canvas(window_canvas(&f.window), DEFAULT_WINDOW_SIZE)
		if !testing.expectf(t, ok, "the window does not resolve with title %d selected: element IDs collide", u64(id), loc = loc) {
			return
		}
		query := dagda.query_by_role(resolved, deck.ROLE_TITLE)
		found := 0
		for el in dagda.next_match(&query) {
			testing.expect(t, el.info.id == f.a.object.id || el.info.id == f.b.object.id, loc = loc)
			found += 1
		}
		testing.expect_value(t, found, deck.SLIDE_COUNT, loc = loc)
		shown, has_headline := dagda.find(resolved, headline)
		testing.expect(t, has_headline, loc = loc)
		testing.expect_value(t, shown.info.role, ROLE_HEADLINE, loc = loc)
		dagda.frame_destroy(&resolved)

		// Both fields are the host's to edit, and both reach this title.
		for field in ([]dagda.Object_Id{id, headline}) {
			testing.expect_value(t, sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, field), field == headline, loc = loc)
			mapped, maps := field_snapshot(&f.window, field)
			testing.expect(t, maps, loc = loc)
			testing.expect_value(t, mapped.object.id, id, loc = loc)
		}
		before_other, _ := deck.snapshot(&f.doc, other.object.id)
		testing.expect(t, window_commit(&f.window, id, "Typed in the outline"), loc = loc)
		expect_text(t, f, id, "Typed in the outline", loc = loc)
		expect_text(t, f, headline, "Typed in the outline", loc = loc)
		testing.expect(t, window_commit(&f.window, headline, "Typed on the slide"), loc = loc)
		expect_text(t, f, id, "Typed on the slide", loc = loc)
		expect_text(t, f, headline, "Typed on the slide", loc = loc)
		after_other, _ := deck.snapshot(&f.doc, other.object.id)
		testing.expect_value(t, after_other.text, before_other.text, loc = loc)
		testing.expect_value(t, after_other.revision, before_other.revision, loc = loc)

		// The title is an edit target. Its headline is not.
		_, title_known := window_revision_of(&f.window, id)
		_, headline_known := window_revision_of(&f.window, headline)
		testing.expect(t, title_known, loc = loc)
		testing.expect(t, !headline_known, loc = loc)
	}
	titles_offered, offered_count := offered(app)
	testing.expect_value(t, offered_count, deck.SLIDE_COUNT, loc = loc)
	testing.expect_value(t, titles_offered[0], f.a.object.id, loc = loc)
	testing.expect_value(t, titles_offered[1], f.b.object.id, loc = loc)
}

// Two title IDs exactly 2^32 apart. Adding 2^32 to the lower one to
// name its headline gives the other title's outline row.
@(test)
test_title_ids_two_to_the_32_apart :: proc(t: ^testing.T) {
	LOW :: u64(7)
	f: Fixture
	if !start_loaded(t, &f, {{20, LOW + 1 << 32, "Upper"}, {10, LOW, "Lower"}}) {
		return
	}
	defer deck.destroy(&f.doc)
	testing.expect_value(t, u64(f.a.object.id) - u64(f.b.object.id), u64(1 << 32))
	expect_fields_map_to_their_titles(t, &f)
}

// The largest ID there is, 2^32 above its neighbour, with slide IDs to
// match.
@(test)
test_title_id_max_u64 :: proc(t: ^testing.T) {
	f: Fixture
	if !start_loaded(t, &f, {{max(u64) - 1, max(u64), "Last"}, {1 << 63, max(u64) - 1 << 32, "Before it"}}) {
		return
	}
	defer deck.destroy(&f.doc)
	testing.expect_value(t, u64(f.a.object.id), max(u64))
	expect_fields_map_to_their_titles(t, &f)
}

// Titles that sit on the lowest IDs push the window's own elements up.
@(test)
test_view_ids_avoid_low_title_ids :: proc(t: ^testing.T) {
	f: Fixture
	if !start_loaded(t, &f, {{9, 1, "One"}, {8, 3, "Three"}}) {
		return
	}
	defer deck.destroy(&f.doc)
	testing.expect_value(t, headline_id(&f.window, 2), dagda.Object_Id(0))
	expect_fields_map_to_their_titles(t, &f)
}

// --- Decks of more than two slides ---

FOUR_SLIDES := #load("../tests/fixtures/four-slides-v1.vdeck")

// expect_every_slide runs the window's contract over a loaded document
// of any supported size: a row per slide in presentation order, one
// edit target per title, as many editable fields as the deck needs and
// no more, no shared IDs, and each title's row and headline editing that
// title and no other.
expect_every_slide :: proc(t: ^testing.T, document: []u8, want_titles: []dagda.Object_Id, loc := #caller_location) {
	doc: deck.Deck
	if !testing.expect_value(t, deck.load(&doc, document), deck.Codec_Error.None, loc = loc) {
		return
	}
	defer deck.destroy(&doc)
	w: Window
	if !testing.expect(t, window_init(&w, &doc, test_canvas_storage(t)), loc = loc) {
		return
	}
	count := len(want_titles)
	order, order_count := deck.slide_order(&doc)
	testing.expect_value(t, order_count, count, loc = loc)
	testing.expect_value(t, w.count, count, loc = loc)
	app := window_app(&w)

	// Agent discovery and the host's editable fields follow the count.
	titles_offered, offered_count := offered(app)
	testing.expect_value(t, offered_count, count, loc = loc)
	testing.expect_value(t, editable_count(app), 2, loc = loc)
	for title, i in want_titles {
		testing.expect_value(t, titles_offered[i], title, loc = loc)
	}

	// No element shares an ID with a title or with another element.
	taken: [2 * deck.MAX_SLIDES + 2]dagda.Object_Id
	n := 0
	for title in want_titles {
		taken[n] = title
		taken[n + 1] = headline_id(&w, title)
		n += 2
	}
	taken[n] = w.slide_id
	taken[n + 1] = w.status_id
	n += 2
	for id, i in taken[:n] {
		testing.expect(t, id != 0, "an element has no ID", loc = loc)
		for other in taken[:i] {
			testing.expectf(t, id != other, "two elements share the ID %d", u64(id), loc = loc)
		}
	}
	for id in app.editable_text_targets {
		_, maps := field_snapshot(&w, id)
		testing.expect(t, maps, "an editable field shows no title", loc = loc)
	}

	before: [deck.MAX_SLIDES]deck.Title_Snapshot
	for title, i in want_titles {
		before[i], _ = deck.snapshot(&doc, title)
	}
	for title, i in want_titles {
		headline := headline_id(&w, title)
		if w.selected != order[i] {
			testing.expect(t, window_pointer(&w, {phase = .Press, has_target = true, target_id = title}), loc = loc)
		}
		testing.expect_value(t, w.selected, order[i], loc = loc)

		// The frame resolves with the rows in presentation order, each
		// below the one before and above the status line, and this
		// title's headline under its own ID.
		resolved, ok := dagda.resolve_canvas(window_canvas(&w), DEFAULT_WINDOW_SIZE)
		if !testing.expect(t, ok, "element IDs collide", loc = loc) {
			return
		}
		query := dagda.query_by_role(resolved, deck.ROLE_TITLE)
		found := 0
		below := f32(-1)
		for el in dagda.next_match(&query) {
			if found < count {
				testing.expect_value(t, el.info.id, want_titles[found], loc = loc)
			}
			testing.expect(t, el.bounds.y > below, "outline rows overlap or are out of order", loc = loc)
			below = el.bounds.y + el.bounds.height
			found += 1
		}
		testing.expect_value(t, found, count, loc = loc)
		testing.expect(t, below <= w.chrome.status_rect.y, "the outline runs into the status line", loc = loc)
		shown, has_headline := dagda.find(resolved, headline)
		testing.expect(t, has_headline, loc = loc)
		testing.expect_value(t, shown.info.role, ROLE_HEADLINE, loc = loc)
		testing.expect_value(t, shown.text, before[i].text, loc = loc)
		dagda.frame_destroy(&resolved)

		// Both fields are the host's to edit and reach this title. The
		// title is an edit target; its headline is not.
		for field in ([]dagda.Object_Id{title, headline}) {
			testing.expect_value(t, sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, field), field == headline, loc = loc)
			mapped, maps := field_snapshot(&w, field)
			testing.expect(t, maps, loc = loc)
			testing.expect_value(t, mapped.object.id, title, loc = loc)
		}
		_, title_known := window_revision_of(&w, title)
		_, headline_known := window_revision_of(&w, headline)
		testing.expect(t, title_known, loc = loc)
		testing.expect(t, !headline_known, loc = loc)
	}

	// An edit from the last slide's headline changes that title alone,
	// and one undo puts back exactly what was there.
	last := want_titles[count - 1]
	testing.expect(t, window_commit(&w, headline_id(&w, last), "Typed on the last slide"), loc = loc)
	for title, i in want_titles {
		now, _ := deck.snapshot(&doc, title)
		if title == last {
			testing.expect_value(t, now.text, "Typed on the last slide", loc = loc)
			testing.expect_value(t, now.revision, before[i].revision + 1, loc = loc)
		} else {
			testing.expect_value(t, now.text, before[i].text, loc = loc)
			testing.expect_value(t, now.revision, before[i].revision, loc = loc)
		}
	}
	testing.expect(t, window_undo(&w), loc = loc)
	for title, i in want_titles {
		now, _ := deck.snapshot(&doc, title)
		testing.expect_value(t, now.text, before[i].text, loc = loc)
		testing.expect_value(t, now.revision, before[i].revision + (title == last ? 2 : 0), loc = loc)
	}
}

// document writes a version 1 document of any supported size by hand.
document :: proc(buf: []u8, slides: []Saved_Slide) -> []u8 {
	at := copy(buf, deck.FORMAT_MAGIC)
	at = deck.put_u32(buf, at, deck.FORMAT_VERSION_1)
	at = deck.put_u32(buf, at, u32(len(slides)))
	for s in slides {
		at = deck.put_u64(buf, at, s.slide)
		at = deck.put_u64(buf, at, s.title)
		at = deck.put_u32(buf, at, u32(len(s.text)))
		at += copy(buf[at:], s.text)
	}
	at = deck.put_u32(buf, at, hash.crc32(buf[:at]))
	return buf[:at]
}

@(test)
test_four_slide_fixture_shows_every_slide :: proc(t: ^testing.T) {
	expect_every_slide(t, FOUR_SLIDES, {6, 4, 2, 8})
}

@(test)
test_three_slides :: proc(t: ^testing.T) {
	buf: [256]u8
	expect_every_slide(t, document(buf[:], {{9, 1, "One"}, {8, 3, "Three"}, {7, 5, "Five"}}), {1, 3, 5})
}

// Four titles across the whole ID range: the largest ID there is, two
// exactly 2^32 apart, and the lowest. The window's own elements take the
// lowest IDs the titles leave free, and no arithmetic on a title's ID
// can name another field.
@(test)
test_four_slides_with_high_u64_ids :: proc(t: ^testing.T) {
	MAX :: max(u64)
	buf: [256]u8
	doc := document(buf[:], {{MAX - 1, MAX, "Last"}, {1 << 63, MAX - 1 << 32, "Before it"}, {20, 7 + 1 << 32, "Upper"}, {10, 1, "Lowest"}})
	expect_every_slide(t, doc, {dagda.Object_Id(MAX), dagda.Object_Id(MAX - 1 << 32), 7 + 1 << 32, 1})
}

// --- A slide added while the window is open ---

// Ids is every element ID the window uses, to compare before and after.
Ids :: struct {
	headlines: [deck.MAX_SLIDES]dagda.Object_Id,
	slides: [deck.MAX_SLIDES]deck.Slide_Id,
	status:    dagda.Object_Id,
}

ids_of :: proc(w: ^Window, titles: []dagda.Object_Id) -> (ids: Ids) {
	for title, i in titles {
		ids.headlines[i] = headline_id(w, title)
		snapshot, _ := deck.snapshot(w.doc, title)
		ids.slides[i] = snapshot.slide
	}
	ids.status = w.status_id
	return
}

// expect_resolves describes the window as the host would and checks
// that no two elements share an ID and that the rows are these titles.
expect_resolves :: proc(t: ^testing.T, w: ^Window, titles: []dagda.Object_Id, loc := #caller_location) {
	resolved, ok := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	if !testing.expect(t, ok, "two elements share an ID", loc = loc) {
		return
	}
	defer dagda.frame_destroy(&resolved)
	query := dagda.query_by_role(resolved, deck.ROLE_TITLE)
	n := 0
	for el in dagda.next_match(&query) {
		if n < len(titles) {
			testing.expect_value(t, el.info.id, titles[n], loc = loc)
		}
		n += 1
	}
	testing.expect_value(t, n, len(titles), loc = loc)
}

// The host is handed its lists once. A slide added afterwards must show
// up through those same lists, and nothing the host already knows by ID
// may move.
@(test)
test_slide_added_while_open_is_editable_through_the_hosts_lists :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	a, b := f.a.object.id, f.b.object.id
	// What the host holds from now on.
	app := window_app(&f.window)
	expect_resolves(t, &f.window, {a, b})
	before := ids_of(&f.window, {a, b})

	added, err := window_add_slide(&f.window, "Third slide")
	testing.expect_value(t, err, deck.Error.None)
	c := added.object.id
	// The selection stays put and the add is undoable.
	testing.expect_value(t, f.window.selected, f.a.slide)
	testing.expect_value(t, deck.history_len(&f.doc), 1)

	// The next frame has the row, and every ID from before is the same.
	expect_resolves(t, &f.window, {a, b, c})
	after := ids_of(&f.window, {a, b})
	testing.expect(t, after == before, "an existing field changed its ID")
	headline := headline_id(&f.window, c)
	testing.expect(t, headline != 0 && headline != c)

	// Through the lists the host was given before the add: the new row
	// and headline are editable, and the new title is offered once.
	titles_offered, count := offered(app)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, titles_offered, [deck.MAX_SLIDES]dagda.Object_Id{0 = a, 1 = b, 2 = c})
	testing.expect_value(t, editable_count(app), 2)
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, c))
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, headline))
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, f.window.slide_id))
	revision, known := app.edits.revision_of(app.edits.user_data, c)
	testing.expect(t, known)
	testing.expect_value(t, revision, added.revision)
	_, headline_known := app.edits.revision_of(app.edits.user_data, headline)
	testing.expect(t, !headline_known)

	// Select it, type in its headline, and let an agent rename it.
	testing.expect(t, press(&f, c))
	testing.expect_value(t, f.window.selected, added.slide)
	testing.expect(t, app.text_edit.on_commit(&f.window, headline, "Typed on the new slide"))
	expect_text(t, &f, c, "Typed on the new slide")
	expect_text(t, &f, headline, "Typed on the new slide")
	stale := app.edits.handler(&f.window, {id = c, base_revision = added.revision}, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Too late"))
	testing.expect_value(t, stale, dagda.Edit_Result.Stale_Revision)
	renamed := app.edits.handler(&f.window, {id = c, base_revision = added.revision + 1}, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Renamed by an agent"))
	testing.expect_value(t, renamed, dagda.Edit_Result.Applied)
	expect_text(t, &f, c, "Renamed by an agent")
	expect_text(t, &f, headline, "Renamed by an agent")
	now, _ := deck.snapshot(&f.doc, c)
	testing.expect_value(t, now.revision, added.revision + 2)
	// The first two titles were never touched.
	expect_text(t, &f, a, FIRST)
	expect_text(t, &f, b, SECOND)

	// A fourth, and on until the deck is full. Every one is a row, is
	// editable in its row and its headline, and is offered once.
	fourth, fourth_err := window_add_slide(&f.window, "Fourth slide")
	testing.expect_value(t, fourth_err, deck.Error.None)
	expect_resolves(t, &f.window, {a, b, c, fourth.object.id})
	testing.expect(t, ids_of(&f.window, {a, b}) == before)
	testing.expect_value(t, headline_id(&f.window, c), headline)
	_, count = offered(app)
	testing.expect_value(t, count, 4)
	testing.expect_value(t, editable_count(app), 2)
	rows: [deck.MAX_SLIDES]dagda.Object_Id
	rows[0], rows[1], rows[2], rows[3] = a, b, c, fourth.object.id
	for n in 4 ..< deck.MAX_SLIDES {
		more, more_err := window_add_slide(&f.window, "Another slide")
		testing.expect_value(t, more_err, deck.Error.None)
		rows[n] = more.object.id
		expect_resolves(t, &f.window, rows[:min(n + 1, OUTLINE_PAGE_SIZE)])
		_, count = offered(app)
		testing.expect_value(t, count, n + 1)
		testing.expect_value(t, editable_count(app), 2)
		testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, more.object.id))
		testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, headline_id(&f.window, more.object.id)))
	}
	testing.expect(t, ids_of(&f.window, {a, b}) == before)
	testing.expect_value(t, headline_id(&f.window, c), headline)
	_, full := window_add_slide(&f.window, "One too many")
	testing.expect_value(t, full, deck.Error.Deck_Full)
	expect_resolves(t, &f.window, rows[:OUTLINE_PAGE_SIZE])
}

// Slides 1 and 3 with titles 2 and 4: the deck will give the titles
// still to come the even IDs from 6 up, one for each slide it has room
// for. The lowest IDs no title uses are 1, 3, 5 and 6, which is where
// the two headlines, the slide sheet and the status line used to go, so
// the third slide's title would arrive with the status line's ID. The
// window keeps its own elements off every one of those IDs from the
// start, and no field has to change its ID when the slides come.
@(test)
test_new_title_id_does_not_land_on_a_view_element :: proc(t: ^testing.T) {
	f: Fixture
	if !start_loaded(t, &f, {{1, 2, "First"}, {3, 4, "Second"}}) {
		return
	}
	defer deck.destroy(&f.doc)
	app := window_app(&f.window)
	foreseen, n := deck.upcoming_title_ids(&f.doc)
	testing.expect_value(t, n, deck.MAX_SLIDES - 2)
	for id, i in foreseen[:n] {
		testing.expect_value(t, id, dagda.Object_Id(6 + 2 * i))
	}
	before := ids_of(&f.window, {2, 4})
	expect_reserved_ids_clear(t, &f.window)

	third, _ := window_add_slide(&f.window, "Third")
	testing.expect_value(t, third.object.id, dagda.Object_Id(6))
	expect_resolves(t, &f.window, {2, 4, 6})
	testing.expect(t, ids_of(&f.window, {2, 4}) == before)
	third_headline := headline_id(&f.window, 6)
	expect_reserved_ids_clear(t, &f.window)

	fourth, _ := window_add_slide(&f.window, "Fourth")
	testing.expect_value(t, fourth.object.id, dagda.Object_Id(8))
	expect_resolves(t, &f.window, {2, 4, 6, 8})
	testing.expect(t, ids_of(&f.window, {2, 4}) == before)
	testing.expect_value(t, headline_id(&f.window, 6), third_headline)
	expect_reserved_ids_clear(t, &f.window)

	// Each title's row and headline reach that title and no other.
	for title in ([]dagda.Object_Id{2, 4, 6, 8}) {
		for field in ([]dagda.Object_Id{title, headline_id(&f.window, title)}) {
			testing.expect_value(t, sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, field), field == f.window.editable[0])
			mapped, maps := field_snapshot(&f.window, field)
			testing.expect(t, maps)
			testing.expect_value(t, mapped.object.id, title)
		}
	}
	// 6 and 8 are titles now, and only titles.
	as_title, _ := field_snapshot(&f.window, 6)
	testing.expect_value(t, as_title.slide, third.slide)
}

// The same where the deck holds the highest ID there is, so the new
// IDs come from the gaps at the bottom, where the window's own elements
// would otherwise sit.
@(test)
test_new_title_id_from_a_gap_does_not_land_on_a_view_element :: proc(t: ^testing.T) {
	f: Fixture
	if !start_loaded(t, &f, {{max(u64), 1, "First"}, {2, 5, "Second"}}) {
		return
	}
	defer deck.destroy(&f.doc)
	// Free IDs from the bottom are 3, 4, 6, 7: the adds take 3 and 4,
	// then 6 and 7, so titles 4 and 7 are coming.
	before := ids_of(&f.window, {1, 5})
	expect_reserved_ids_clear(t, &f.window)
	third, _ := window_add_slide(&f.window, "Third")
	fourth, _ := window_add_slide(&f.window, "Fourth")
	testing.expect_value(t, third.object.id, dagda.Object_Id(4))
	testing.expect_value(t, fourth.object.id, dagda.Object_Id(7))
	expect_resolves(t, &f.window, {1, 5, 4, 7})
	testing.expect(t, ids_of(&f.window, {1, 5}) == before)
}

// A document opened over the deck can use any IDs at all, including
// the ones the window's elements have. The window moves its elements
// off them. Nothing of the old document's fields survives an open.
@(test)
test_document_opened_over_the_deck_takes_the_view_ids :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	expect_resolves(t, &f.window, {f.a.object.id, f.b.object.id})
	headline := headline_id(&f.window, f.a.object.id)
	status := f.window.status_id
	sheet := f.window.slide_id

	// Three slides whose titles are the old first headline, the status
	// line and the slide sheet.
	buf: [256]u8
	doc := document(buf[:], {{100, u64(headline), "Was a headline"}, {101, u64(status), "Was the status line"}, {102, u64(sheet), "Was the sheet"}})
	testing.expect_value(t, deck.load(f.window.doc, doc), deck.Codec_Error.None)
	expect_resolves(t, &f.window, {headline, status, sheet})
	testing.expect_value(t, f.window.selected, deck.Slide_Id(100))
	for title in ([]dagda.Object_Id{headline, status, sheet}) {
		view := headline_id(&f.window, title)
		testing.expect(t, view != 0 && view != headline && view != status && view != sheet)
		mapped, maps := field_snapshot(&f.window, view)
		testing.expect(t, maps)
		testing.expect_value(t, mapped.object.id, title)
	}
	app := window_app(&f.window)
	_, count := offered(app)
	testing.expect_value(t, count, 3)
}

// --- The Add Slide button ---

// driver_frame is the frame a driver sees, built the way the host builds
// it: the canvas, then every menu bar item and every row menu item,
// whether or not its menu is open. A closed menu's items have no bounds.
// An item is a button with Activate while it is enabled and a label
// without it otherwise. The caller destroys the frame.
driver_frame :: proc(t: ^testing.T, w: ^Window, loc := #caller_location) -> dagda.Frame {
	app := window_app(w)
	resolved, ok := dagda.resolve_canvas(app.canvas(app.user_data), DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok, "two elements share an ID", loc = loc)
	elements := make([dynamic]dagda.Resolved_Element)
	append(&elements, ..resolved.elements)
	items_start := len(elements)
	item :: proc(out: ^[dynamic]dagda.Resolved_Element, items_start: int, it: sdlhost.Menu_Item, dedup := false) {
		if dedup {
			// Match Dagda's host_sync_driver_frame: multiple Context_Menu targets
			// may share the same items slice (e.g. text fields and border strips).
			for existing in out[items_start:] {
				if existing.info.id == it.info.id {
					return
				}
			}
		}
		append(out, dagda.Resolved_Element {
			info = it.info,
			kind = it.enabled ? .Button : .Label,
			text = it.text,
			actions = it.enabled ? {.Activate} : {},
			window_overlay = true,
		})
	}
	for menu in app.menus {
		for it in menu.items {
			item(&elements, items_start, it)
			for sub in app.submenus {
				if sub.item_id == it.info.id && len(sub.items) > 0 {
					for sit in sub.items {
						item(&elements, items_start, sit)
					}
					break
				}
			}
		}
	}
	for row in app.context_menus {
		for it in row.items {
			item(&elements, items_start, it, true)
		}
	}
	// Every ID the driver sees is one element's.
	for el, i in elements {
		for other in elements[:i] {
			testing.expectf(t, el.info.id != other.info.id, "%v and %v share an ID", el.info, other.info, loc = loc)
		}
	}
	delete(resolved.elements)
	return {elements = elements[:], allocator = context.allocator, transform = resolved.transform, has_canvas = true}
}

// add_control is the Add Slide command as a driver finds it.
add_control :: proc(t: ^testing.T, w: ^Window, loc := #caller_location) -> (kind: dagda.Element_Kind, text: string, actions: dagda.Action_Set) {
	resolved := driver_frame(t, w, loc)
	defer dagda.frame_destroy(&resolved)
	el, found := dagda.find(resolved, w.add_id)
	testing.expect(t, found, "no Add Slide element", loc = loc)
	testing.expect_value(t, el.info.role, ROLE_ADD_SLIDE, loc = loc)
	return el.kind, el.text, el.actions
}

// activate does what the host does for a driver's invoke: it dispatches
// through the frame the driver sees to the app's handler.
activate :: proc(w: ^Window, id: dagda.Object_Id) -> dagda.Invoke_Result {
	app := window_app(w)
	t: testing.T
	resolved := driver_frame(&t, w)
	defer dagda.frame_destroy(&resolved)
	return dagda.invoke(resolved, id, .Activate, app.handle, app.user_data)
}

@(test)
test_add_slide_button_appends_and_stops_when_full :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	a, b := f.a.object.id, f.b.object.id
	kind, text, actions := add_control(t, &f.window)
	testing.expect_value(t, kind, dagda.Element_Kind.Button)
	testing.expect_value(t, text, ADD_SLIDE_LABEL)
	testing.expect(t, .Activate in actions)
	before := ids_of(&f.window, {a, b})
	button := f.window.add_id
	revision := f.doc.revision

	// Nothing else in the window can be activated.
	for id in ([]dagda.Object_Id{a, b, headline_id(&f.window, a), f.window.status_id, f.window.slide_id}) {
		testing.expect_value(t, activate(&f.window, id), dagda.Invoke_Result.Unsupported_Action)
	}
	testing.expect_value(t, deck.slide_count(&f.doc), 2)

	// Direct invocation has no hosted origin. It appends without selecting.
	selected := f.window.selected
	testing.expect_value(t, activate(&f.window, button), dagda.Invoke_Result.Applied)
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, f.window.selected, selected)
	third, _ := deck.find_title(&f.doc, order[2], deck.ROLE_TITLE)
	testing.expect_value(t, third.text, NEW_SLIDE_TITLE)
	testing.expect_value(t, f.doc.revision, revision + 1)
	testing.expect_value(t, deck.history_len(&f.doc), 1)
	expect_resolves(t, &f.window, {a, b, third.object.id})
	expect_text(t, &f, third.object.id, NEW_SLIDE_TITLE)
	testing.expect(t, ids_of(&f.window, {a, b}) == before)
	testing.expect_value(t, f.window.add_id, button)

	// A slide that arrives any other way leaves the selection alone.
	fourth, err := window_add_slide(&f.window, "From someone else")
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, f.window.selected, selected)
	expect_resolves(t, &f.window, {a, b, third.object.id, fourth.object.id})

	// The control stays a button, in the same place under the same ID,
	// for every slide the deck has room for.
	for deck.slide_count(&f.doc) < deck.MAX_SLIDES {
		kind, text, actions = add_control(t, &f.window)
		testing.expect_value(t, kind, dagda.Element_Kind.Button)
		testing.expect_value(t, f.window.add_id, button)
		testing.expect_value(t, activate(&f.window, button), dagda.Invoke_Result.Applied)
	}
	testing.expect(t, ids_of(&f.window, {a, b}) == before)

	// Full: the same element, no longer a button, and nothing changes.
	// The toolbar's button says why.
	kind, text, actions = add_control(t, &f.window)
	testing.expect_value(t, kind, dagda.Element_Kind.Label)
	testing.expect_value(t, text, ADD_SLIDE_LABEL)
	testing.expect(t, .Activate not_in actions)
	toolbar_add := shown(t, &f.window, f.window.toolbar_ids[toolbar_cmd_index(.Add_Slide)])
	testing.expect_value(t, toolbar_add.kind, dagda.Element_Kind.Button)
	testing.expect(t, toolbar_add.disabled)
	testing.expect_value(t, toolbar_add.text, DECK_FULL_LABEL)
	testing.expect_value(t, f.window.add_id, button)
	full := f.doc.revision
	testing.expect_value(t, activate(&f.window, button), dagda.Invoke_Result.Unsupported_Action)
	// Even an activation that reached the handler directly.
	testing.expect(t, !window_action(&f.window, button, .Activate))
	testing.expect_value(t, deck.slide_count(&f.doc), deck.MAX_SLIDES)
	testing.expect_value(t, f.doc.revision, full)
	testing.expect_value(t, f.window.selected, selected)
}

// --- Who an added slide is recorded as ---

last_add: deck.Event
adds_seen: int

note_add :: proc(_: rawptr, event: deck.Event) {
	if event.kind == .Add_Slide {
		last_add = event
		adds_seen += 1
	}
}

// A driver's activation is the desktop author's agent, a local one is
// the person, and both are the same author. The deck's event says so.
@(test)
test_add_slide_is_recorded_as_person_or_agent_of_the_desktop_author :: proc(t: ^testing.T) {
	testing.expect_value(t, action_actor(.Local), PERSON)
	testing.expect_value(t, action_actor(.Driver), AGENT)
	testing.expect_value(t, action_actor(.None), PERSON)
	testing.expect_value(t, PERSON.author, DESKTOP_AUTHOR)
	testing.expect_value(t, AGENT.author, DESKTOP_AUTHOR)
	testing.expect_value(t, PERSON.origin, deck.Origin.Human)
	testing.expect_value(t, AGENT.origin, deck.Origin.Agent)

	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	adds_seen = 0
	testing.expect(t, deck.add_observer(&f.doc, note_add))

	third, _ := window_add_slide(&f.window, "As the agent", action_actor(.Driver))
	testing.expect_value(t, adds_seen, 1)
	testing.expect_value(t, last_add.actor, AGENT)
	testing.expect_value(t, last_add.title.object.id, third.object.id)

	fourth, _ := window_add_slide(&f.window, "As the person", action_actor(.Local))
	testing.expect_value(t, adds_seen, 2)
	testing.expect_value(t, last_add.actor, PERSON)
	testing.expect_value(t, last_add.title.object.id, fourth.object.id)
	// Both activations belong to the desktop author.
	testing.expect_value(t, deck.history_len(&f.doc), 2)
}

// --- Move Up and Move Down ---

// control_kind is what one of the window's controls resolves to: a
// button that can be activated, or a label that cannot.
control_kind :: proc(t: ^testing.T, w: ^Window, id: dagda.Object_Id, role: string, loc := #caller_location) -> dagda.Element_Kind {
	resolved := driver_frame(t, w, loc)
	defer dagda.frame_destroy(&resolved)
	el, found := dagda.find(resolved, id)
	testing.expect(t, found, loc = loc)
	testing.expect_value(t, el.info.role, role, loc = loc)
	testing.expect_value(t, .Activate in el.actions, el.kind == .Button, loc = loc)
	return el.kind
}

moves_seen: int
last_move: deck.Event

note_move :: proc(_: rawptr, event: deck.Event) {
	if event.kind == .Reorder {
		last_move = event
		moves_seen += 1
	}
}

@(test)
test_move_up_and_down_follow_the_selected_slide :: proc(t: ^testing.T) {
	f: Fixture
	buf: [256]u8
	doc := document(buf[:], {{5, 6, "a"}, {3, 4, "b"}, {1, 2, "c"}, {7, 8, "d"}})
	if !testing.expect_value(t, deck.load(&f.doc, doc), deck.Codec_Error.None) {
		return
	}
	defer deck.destroy(&f.doc)
	if !testing.expect(t, window_init(&f.window, &f.doc, test_canvas_storage(t))) {
		return
	}
	w := &f.window
	moves_seen = 0
	testing.expect(t, deck.add_observer(&f.doc, note_move))
	up, down := w.up_id, w.down_id
	ids := ids_of(w, {6, 4, 2, 8})
	revision := f.doc.revision

	// The window opens on the first slide: nowhere to go up.
	testing.expect_value(t, w.selected, deck.Slide_Id(5))
	testing.expect_value(t, control_kind(t, w, up, ROLE_MOVE_UP), dagda.Element_Kind.Label)
	testing.expect_value(t, control_kind(t, w, down, ROLE_MOVE_DOWN), dagda.Element_Kind.Button)
	testing.expect_value(t, activate(w, up), dagda.Invoke_Result.Unsupported_Action)
	testing.expect(t, !window_action(w, up, .Activate))
	testing.expect_value(t, f.doc.revision, revision)

	// Select the last slide: nowhere to go down.
	testing.expect(t, press(&f, 8))
	testing.expect_value(t, w.selected, deck.Slide_Id(7))
	testing.expect_value(t, control_kind(t, w, up, ROLE_MOVE_UP), dagda.Element_Kind.Button)
	testing.expect_value(t, control_kind(t, w, down, ROLE_MOVE_DOWN), dagda.Element_Kind.Label)
	testing.expect_value(t, activate(w, down), dagda.Invoke_Result.Unsupported_Action)
	testing.expect(t, !window_action(w, down, .Activate))
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, moves_seen, 0)

	// Up twice: one deck revision and one event each, the same slide
	// selected, every ID where it was.
	testing.expect_value(t, activate(w, up), dagda.Invoke_Result.Applied)
	expect_resolves(t, w, {6, 4, 8, 2})
	testing.expect_value(t, f.doc.revision, revision + 1)
	testing.expect_value(t, control_kind(t, w, down, ROLE_MOVE_DOWN), dagda.Element_Kind.Button)
	testing.expect_value(t, activate(w, up), dagda.Invoke_Result.Applied)
	expect_resolves(t, w, {6, 8, 4, 2})
	testing.expect_value(t, f.doc.revision, revision + 2)
	testing.expect_value(t, moves_seen, 2)
	testing.expect_value(t, last_move.slide, deck.Slide_Id(7))
	testing.expect_value(t, w.selected, deck.Slide_Id(7))
	testing.expect(t, ids_of(w, {6, 4, 2, 8}) == ids)
	testing.expect_value(t, w.up_id, up)
	testing.expect_value(t, w.down_id, down)
	testing.expect_value(t, deck.history_len(&f.doc), 2)
	for title in ([]dagda.Object_Id{6, 4, 2, 8}) {
		snap, _ := deck.snapshot(&f.doc, title)
		testing.expect_value(t, snap.revision, revision)
	}
	expect_text(t, &f, headline_id(w, 8), "d")

	// Down once, then up to the top, where Move Up stops being a button.
	testing.expect_value(t, activate(w, down), dagda.Invoke_Result.Applied)
	expect_resolves(t, w, {6, 4, 8, 2})
	testing.expect_value(t, activate(w, up), dagda.Invoke_Result.Applied)
	testing.expect_value(t, activate(w, up), dagda.Invoke_Result.Applied)
	expect_resolves(t, w, {8, 6, 4, 2})
	testing.expect_value(t, control_kind(t, w, up, ROLE_MOVE_UP), dagda.Element_Kind.Label)
	testing.expect_value(t, activate(w, up), dagda.Invoke_Result.Unsupported_Action)
	testing.expect_value(t, f.doc.revision, revision + 5)
	testing.expect_value(t, moves_seen, 5)

	// Who a move is recorded as follows where the activation came from.
	testing.expect(t, window_move_selected(w, +1, action_actor(.Driver)))
	testing.expect_value(t, last_move.actor, AGENT)
	testing.expect(t, window_move_selected(w, -1, action_actor(.Local)))
	testing.expect_value(t, last_move.actor, PERSON)
}

// --- A full outline ---

// in_canvas reports whether a rectangle lies wholly inside the window.
in_canvas :: proc(r: dagda.Rect, vp := DEFAULT_WINDOW_SIZE) -> bool {
	return r.x >= 0 && r.y >= 0 && r.x + r.width <= vp.width && r.y + r.height <= vp.height
}

overlap :: proc(a, b: dagda.Rect) -> bool {
	return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}

// At page boundaries and at capacity, the selected row and all controls
// fit in the window. Only the slide sheet overlaps its two fields.
@(test)
test_selected_row_stays_on_screen_and_controls_fit :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	Placed :: struct {
		undo, redo, add_pos, status_pos: dagda.Point,
	}
	placed :: proc(t: ^testing.T, w: ^Window, resolved: dagda.Frame) -> (p: Placed) {
		ids := [4]dagda.Object_Id{w.toolbar_ids[0], w.toolbar_ids[1], w.toolbar_ids[toolbar_cmd_index(.Add_Slide)], w.status_id}
		out := [4]^dagda.Point{&p.undo, &p.redo, &p.add_pos, &p.status_pos}
		for id, i in ids {
			el, found := dagda.find(resolved, id)
			testing.expect(t, found)
			out[i]^ = {el.canvas_bounds.x, el.canvas_bounds.y}
		}
		return
	}
	first: Placed
	for {
		count := deck.slide_count(&f.doc)
		order, _ := deck.slide_order(&f.doc)
		// Select each slide in turn: the mark is beside its row, and the
		// row, like every other, is in the window.
		for slide, position in order[:count] {
			w.selected = slide
			resolved, ok := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
			if !testing.expect(t, ok, "two elements share an ID") {
				return
			}
			defer dagda.frame_destroy(&resolved)
			page_start := position / OUTLINE_PAGE_SIZE * OUTLINE_PAGE_SIZE
			page_count := min(OUTLINE_PAGE_SIZE, count - page_start)
			rows := 0
			for el, i in resolved.elements {
				testing.expectf(t, in_canvas(el.canvas_bounds), "%v is not wholly in the window with %d slides", el.info, count)
				// The host's menu bar is across the top.
				testing.expectf(t, el.canvas_bounds.y >= MENU_BAR_HEIGHT, "%v is under the menu bar", el.info)
				if el.info.role == deck.ROLE_TITLE {
					rows += 1
				}
				if el.info.role == "" { continue }
				for other in resolved.elements[:i] {
					if other.info.role == "" { continue }
					on_sheet := (el.info.role == ROLE_HEADLINE || el.info.role == deck.ROLE_BODY || el.info.role == "body.placeholder" || el.info.role == "title.placeholder") && other.info.role == ROLE_SLIDE
					same_thumb := false
					for slot in 0 ..< page_count {
						tile := thumbnail_bounds(w, slot, page_count, count)
						inside :: proc(r, t: dagda.Rect) -> bool {
							return r.x >= t.x - 0.01 && r.y >= t.y - 0.01 && r.x + r.width <= t.x + t.width + 0.01 && r.y + r.height <= t.y + t.height + 0.01
						}
						if inside(el.canvas_bounds, tile) && inside(other.canvas_bounds, tile) { same_thumb = true; break }
					}
					testing.expectf(t, same_thumb || on_sheet || !overlap(el.canvas_bounds, other.canvas_bounds), "%v lies over %v with %d slides", el.info, other.info, count)
				}
			}
			testing.expect_value(t, rows, page_count)
			title, _ := deck.find_title(&f.doc, slide, deck.ROLE_TITLE)
			row, _ := dagda.find(resolved, title.object.id)
			mark, marked := dagda.find(resolved, w.mark_id)
			testing.expect(t, marked)
			testing.expect_value(t, mark.info.role, ROLE_SELECTED)
			testing.expect_value(t, mark.canvas_bounds.y, row.canvas_bounds.y)
			testing.expect_value(t, mark.canvas_bounds.height, row.canvas_bounds.height)
			testing.expect_value(t, row.canvas_bounds.y, thumbnail_bounds(w, position - page_start, page_count, count).y)
			if count == deck.SLIDE_COUNT && position == 0 {
				first = placed(t, w, resolved)
			}
			testing.expect(t, placed(t, w, resolved) == first, "a control moved as the deck grew")
		}
		if count == deck.MAX_SLIDES {
			break
		}
		// Cover every selection at the page transition, then at capacity.
		until := count < OUTLINE_PAGE_SIZE + 1 ? count + 1 : deck.MAX_SLIDES
		for _ in count ..< until {
			_, err := window_add_slide(w, "Another slide")
			testing.expect_value(t, err, deck.Error.None)
		}
	}

	// The last slide of a full deck moves up with the window's own move,
	// one place at a time, and the mark goes with it.
	order, count := deck.slide_order(&f.doc)
	last := order[count - 1]
	w.selected = last
	testing.expect(t, !window_move_selected(w, +1))
	for want := count - 2; want >= 0; want -= 1 {
		testing.expect(t, window_move_selected(w, -1))
		index, _, found := selected_position(w)
		testing.expect(t, found)
		testing.expect_value(t, index, want)
		testing.expect_value(t, w.selected, last)
	}
	testing.expect(t, !window_move_selected(w, -1))
}

// --- Duplicate ---

BODY_TWO_LINES :: "Revenue — up 12 %\nCosts: flat\n\n次の四半期"

// Duplicates is what one test's observer saw. Each test has its own:
// the runner runs tests side by side.
Duplicates :: struct {
	last: deck.Event,
	seen: int,
}

note_duplicate :: proc(user_data: rawptr, event: deck.Event) {
	if event.kind == .Duplicate_Slide {
		d := (^Duplicates)(user_data)
		d.last = event
		d.seen += 1
	}
}

// field_text is a deck field's committed text.
field_text :: proc(t: ^testing.T, doc: ^deck.Deck, id: dagda.Object_Id, loc := #caller_location) -> string {
	snap, err := deck.snapshot(doc, id)
	testing.expect_value(t, err, deck.Error.None, loc)
	return snap.text
}

// The person's activation: the copy is right after the selected slide,
// holds its title and body, and is selected. One deck revision, nothing
// to undo, and the slide that was selected is untouched.
@(test)
test_duplicate_copies_the_selected_slide_and_selects_the_copy :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	a, b := f.a.object.id, f.b.object.id
	dups: Duplicates
	testing.expect(t, deck.add_observer(&f.doc, note_duplicate, &dups))
	// Type a body into the first slide the way the host would: through
	// the multiline field that shows it.
	window_canvas(w)
	source_body := w.multiline[0]
	testing.expect(t, window_commit(w, source_body, BODY_TWO_LINES))
	testing.expect(t, window_commit(w, headline_id(w, a), "Quarterly — résultats"))
	source := w.selected
	revision := f.doc.revision
	depth := deck.history_len(&f.doc)
	before := ids_of(w, {a, b})
	testing.expect_value(t, control_kind(t, w, w.dup_id, ROLE_DUPLICATE), dagda.Element_Kind.Button)

	testing.expect(t, window_duplicate_selected(w, .Local))
	testing.expect_value(t, f.doc.revision, revision + 1)
	testing.expect_value(t, deck.history_len(&f.doc), depth + 1)
	testing.expect_value(t, dups.seen, 1)
	testing.expect_value(t, dups.last.actor, PERSON)
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, order[0], source)
	testing.expect_value(t, order[2], f.b.slide)
	copy := order[1]
	testing.expect_value(t, w.selected, copy)
	testing.expect_value(t, dups.last.slide, copy)
	copy_title, _ := deck.find_title(&f.doc, copy, deck.ROLE_TITLE)
	copy_body, _ := deck.find_body(&f.doc, copy)
	testing.expect_value(t, copy_title.text, "Quarterly — résultats")
	testing.expect_value(t, copy_body.text, BODY_TWO_LINES)
	testing.expect(t, copy_title.object.id != a && copy_body.object.id != source_body)

	// The window shows the copy: a row after the source's, its headline
	// and its body on the slide, the body the host's multiline field.
	expect_resolves(t, w, {a, copy_title.object.id, b})
	testing.expect(t, ids_of(w, {a, b}) == before)
	testing.expect_value(t, w.multiline[0], copy_body.object.id)
	expect_text(t, &f, copy_title.object.id, "Quarterly — résultats")
	expect_text(t, &f, headline_id(w, copy_title.object.id), "Quarterly — résultats")
	expect_text(t, &f, copy_body.object.id, BODY_TWO_LINES)
	index, _, _ := selected_position(w)
	testing.expect_value(t, index, 1)

	// Typing in the copy's fields changes the copy and not the source.
	testing.expect(t, window_commit(w, headline_id(w, copy_title.object.id), "The copy"))
	testing.expect(t, window_commit(w, copy_body.object.id, BODY_TWO_LINES + "\nand one more line"))
	testing.expect_value(t, field_text(t, &f.doc, a), "Quarterly — résultats")
	testing.expect_value(t, field_text(t, &f.doc, source_body), BODY_TWO_LINES)
	testing.expect_value(t, field_text(t, &f.doc, copy_title.object.id), "The copy")
	// Undo the copy’s edits, then the insertion itself.
	testing.expect(t, window_undo(w))
	testing.expect(t, window_undo(w))
	testing.expect_value(t, field_text(t, &f.doc, copy_title.object.id), "Quarterly — résultats")
	testing.expect_value(t, field_text(t, &f.doc, copy_body.object.id), BODY_TWO_LINES)
	testing.expect(t, window_undo(w))
	testing.expect_value(t, w.selected, source)
	testing.expect_value(t, deck.slide_count(&f.doc), 2)
	testing.expect_value(t, field_text(t, &f.doc, a), "Quarterly — résultats")
	testing.expect(t, window_redo(w))
	testing.expect_value(t, w.selected, copy_title.slide)
	testing.expect_value(t, field_text(t, &f.doc, copy_title.object.id), "Quarterly — résultats")
}

// A driver's activation, and one with no hosted origin: the copy is
// made, as the desktop author's agent for a driver, and the person's
// selection and the fields they are editing are the same elements.
@(test)
test_a_drivers_duplicate_leaves_the_selection_and_its_fields_alone :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	a, b := f.a.object.id, f.b.object.id
	dups: Duplicates
	testing.expect(t, deck.add_observer(&f.doc, note_duplicate, &dups))
	// The person is on the second slide.
	testing.expect(t, press(&f, b))
	window_canvas(w)
	selected := w.selected
	headline := headline_id(w, b)
	body := w.multiline[0]
	testing.expect(t, window_commit(w, body, BODY_TWO_LINES))
	before := ids_of(w, {a, b})
	revision := f.doc.revision

	testing.expect(t, window_duplicate_selected(w, .Driver))
	testing.expect_value(t, dups.last.actor, AGENT)
	testing.expect_value(t, f.doc.revision, revision + 1)
	window_canvas(w)
	testing.expect_value(t, w.selected, selected)
	testing.expect_value(t, headline_id(w, b), headline)
	testing.expect_value(t, w.multiline[0], body)
	testing.expect(t, ids_of(w, {a, b}) == before)
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, order[1], selected)
	copy_body, _ := deck.find_body(&f.doc, order[2])
	testing.expect_value(t, copy_body.text, BODY_TWO_LINES)
	// What the person types next still goes to the slide they are on.
	testing.expect(t, window_commit(w, body, "Typed after the agent's copy"))
	testing.expect_value(t, field_text(t, &f.doc, copy_body.object.id), BODY_TWO_LINES)
	index, _, _ := selected_position(w)
	testing.expect_value(t, index, 1)

	// Dispatched through the resolved frame, with no hosted origin: it
	// duplicates the selected slide and does not select the copy.
	testing.expect_value(t, activate(w, w.dup_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, dups.seen, 2)
	testing.expect_value(t, dups.last.actor, PERSON)
	testing.expect_value(t, w.selected, selected)
	testing.expect_value(t, deck.slide_count(&f.doc), 4)
}

// The control is the same element in the same place for every size of
// deck. In a full deck it is a label, and nothing duplicates.
@(test)
test_duplicate_stops_when_the_deck_is_full :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	control := w.dup_id
	source := w.selected
	for deck.slide_count(&f.doc) < deck.MAX_SLIDES {
		testing.expect_value(t, control_kind(t, w, control, ROLE_DUPLICATE), dagda.Element_Kind.Button)
		testing.expect_value(t, activate(w, control), dagda.Invoke_Result.Applied)
		testing.expect_value(t, w.dup_id, control)
	}
	testing.expect_value(t, control_kind(t, w, control, ROLE_DUPLICATE), dagda.Element_Kind.Label)
	revision := f.doc.revision
	order, _ := deck.slide_order(&f.doc)
	testing.expect_value(t, activate(w, control), dagda.Invoke_Result.Unsupported_Action)
	// Even an activation that reached the handler directly, from either
	// kind of origin.
	testing.expect(t, !window_action(w, control, .Activate))
	testing.expect(t, !window_duplicate_selected(w, .Local))
	testing.expect(t, !window_duplicate_selected(w, .Driver))
	now, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, deck.MAX_SLIDES)
	testing.expect(t, now == order)
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, w.selected, source)
	testing.expect_value(t, deck.history_len(&f.doc), deck.MAX_SLIDES-deck.SLIDE_COUNT)
}

// --- The Compact layout: the host's menu bar, the toolbar, row menus ---

// Shown is one element as a driver sees it, copied out so it can be read
// after the frame is gone.
Shown :: struct {
	found:    bool,
	id:       dagda.Object_Id,
	role:     string,
	kind:     dagda.Element_Kind,
	disabled: bool,
	text:     string,
	bounds:   dagda.Rect,
	// A menu item, which the host draws, rather than a canvas element.
	overlay:  bool,
}

shown :: proc(t: ^testing.T, w: ^Window, id: dagda.Object_Id, loc := #caller_location) -> (s: Shown) {
	resolved := driver_frame(t, w, loc)
	defer dagda.frame_destroy(&resolved)
	el, found := dagda.find(resolved, id)
	if !found {
		return
	}
	testing.expect_value(t, .Activate in el.actions, el.kind == .Button && !el.disabled, loc = loc)
	return {found = true, id = id, role = el.info.role, kind = el.kind, disabled = el.disabled, text = el.text, bounds = el.canvas_bounds, overlay = el.window_overlay}
}

// roles_shown counts the elements a driver sees with a role.
roles_shown :: proc(t: ^testing.T, w: ^Window, role: string) -> (count: int) {
	resolved := driver_frame(t, w)
	defer dagda.frame_destroy(&resolved)
	for el in resolved.elements {
		if el.info.role == role {
			count += 1
		}
	}
	return
}

// row_slot is the row menu that belongs to a slide.
row_slot :: proc(t: ^testing.T, w: ^Window, slide: deck.Slide_Id, loc := #caller_location) -> int {
	window_canvas(w)
	title, _ := deck.find_title(w.doc, slide, deck.ROLE_TITLE)
	for row, slot in w.menus.rows {
		if row.target_id == title.object.id {
			return slot
		}
	}
	testing.expectf(t, false, "slide %v has no row menu", slide, loc = loc)
	return 0
}

row_item :: proc(w: ^Window, slot: int, command: Slide_Command) -> sdlhost.Menu_Item {
	return w.menus.objects.row_items[slot][int(command)]
}

@(test)
test_compact_layout_is_a_host_menu_bar_over_a_short_toolbar :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect_value(t, w.layout, Toolbar_Layout.Compact)
	window_canvas(w)
	app := window_app(w)

	// Four menus, each listing its commands in order under their roles.
	testing.expect_value(t, len(app.menus), 9)
	want := [9][]Command{{.New, .Open, .Save, .Save_As, .Export}, {.Undo, .Redo, .Cut, .Copy, .Paste, .Paste_Plain, .Format_Painter, .Shape_Delete, .Duplicate_Box, .Select, .Find, .Replace, .Review_Agent_Edits}, {.Toggle_Toolbar, .Toggle_Notes, .Toggle_Selection_Pane, .Layers, .View_Comments, .Zoom_In, .Zoom_Out, .Zoom_Fit, .Present, .Present_First, .Use_Presenter_View, .Audience_Display, .Slide_Sorter, .Slide_Master, .Ruler, .Snap_Menu, .Grid_Guides, .Appearance_Menu, .Toolbar_Layout_Menu}, {.Add_Slide, .Duplicate, .Move_Up, .Move_Down, .Delete, .Layout, .Reset, .Hide_Slide}, {.Rectangle, .Ellipse, .Line, .Shapes_Menu, .Picture, .Text_Box, .Symbol, .Header_Footer, .Date_Time, .Slide_Number, .Insert_Placeholder, .Insert_Comment, .Link, .Remove_Link}, {.Office_Light, .Office_Dark, .Slate, .Ocean, .Sand, .Default_Font, .Format_Background, .Slide_Size_Menu}, {.Bold, .Italic, .Underline, .Strikethrough, .Highlight, .Clear_Formatting, .Change_Case, .Align_Left, .Align_Center, .Align_Right, .List_Menu, .Smaller_Text, .Larger_Text, .Font_Family, .Point_Size, .Text_Color, .Shape_Fill, .Shape_Outline, .Text_Valign}, {.Front, .Back, .Forward, .Backward, .Fill_Slide, .Center_On_Slide, .Middle_On_Slide, .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Distribute_Horizontal, .Distribute_Vertical, .Lock, .Group, .Ungroup, .Stack_Layout, .Rotate_Menu, .Crop_Menu, .Size_Position, .Alt_Text}, {.Getting_Started, .Keyboard_Shortcuts, .Report_Problem, .About}}
	titles := [9]string{"File", "Edit", "View", "Slide", "Insert", "Design", "Format", "Arrange", "Help"}
	roles := COMMAND_ROLES
	for menu, i in app.menus {
		testing.expect_value(t, menu.text, titles[i])
		testing.expect_value(t, len(menu.items), len(want[i]))
		for command, k in want[i] {
			item := menu.items[k]
			testing.expect_value(t, item.info.id, command_id(w, command)^)
			testing.expect_value(t, item.info.role, roles[command])
			testing.expect_value(t, item.text, command_menu_text(w, command))
			testing.expect_value(t, item.enabled, command_available(w, command))
		}
	}
	// An untitled deck has nowhere to save and nothing to undo; the first
	// slide is selected, so it cannot move up.
	testing.expect(t, app.menus[0].items[0].enabled)
	testing.expect(t, !app.menus[0].items[2].enabled)
	testing.expect(t, !app.menus[1].items[0].enabled)
	testing.expect(t, !app.menus[1].items[1].enabled)
	testing.expect(t, app.menus[3].items[1].enabled)
	testing.expect(t, !app.menus[3].items[2].enabled)
	testing.expect(t, app.menus[3].items[3].enabled)

	// A driver finds every command's role exactly once, on its menu item.
	for command in Command {
		testing.expect_value(t, roles_shown(t, w, roles[command]), 1)
		item := shown(t, w, command_id(w, command)^)
		testing.expect(t, item.found && item.overlay)
		testing.expect_value(t, item.kind == .Button, command_available(w, command))
	}

	// The toolbar: Undo, Redo, Format Painter, Add Slide (+ Layout dropdown), and right-aligned Present.
	resolved, _ := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	defer dagda.frame_destroy(&resolved)
	toolbar_roles := TOOLBAR_ROLES
	toolbar_bottom := w.chrome.toolbar_rect.y + w.chrome.toolbar_rect.height
	left := f32(0)
	for command, i in TOOLBAR_COMMANDS {
		el, found := dagda.find(resolved, w.toolbar_ids[i])
		if i > TOOLBAR_PRESENT {
			testing.expect(t, !found) // no field or object is selected
			continue
		}
		testing.expect(t, found)
		testing.expect_value(t, el.info.role, toolbar_roles[i])
		testing.expect_value(t, el.kind, dagda.Element_Kind.Button)
		testing.expect_value(t, !el.disabled, command_available(w, command))
		testing.expect(t, el.canvas_bounds.y >= MENU_BAR_HEIGHT && el.canvas_bounds.y + el.canvas_bounds.height <= toolbar_bottom)
		testing.expect(t, el.canvas_bounds.x > left)
		left = el.canvas_bounds.x + el.canvas_bounds.width
	}
	// The toolbar, split dividers, thumbnail numbers and status bar hold the canvas buttons.
	for el in resolved.elements {
		testing.expectf(t, in_canvas(el.canvas_bounds), "%v is off the canvas", el.info)
		if el.kind == .Button {
			on_toolbar := el.info.id == w.chrome.layout_btn_id
			for id in w.toolbar_ids {
				on_toolbar ||= el.info.id == id
			}
			testing.expectf(t, on_toolbar || el.info.role == "thumbnail.number" || el.info.role == ROLE_SPLIT_RAIL || el.info.id == w.status_notes_id || el.info.id == w.zoom.status_id, "%v is a button outside the toolbar, rail and status bar", el.info)
		}
	}
}

// A command is one action with one availability rule, wherever it is
// shown: the toolbar's button and the menu's item do the same thing and
// are available together.
@(test)
test_toolbar_and_menu_share_commands_and_availability :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	a := f.a.object.id
	agree :: proc(t: ^testing.T, w: ^Window, command: Command, loc := #caller_location) -> dagda.Element_Kind {
		item := shown(t, w, command_id(w, command)^, loc)
		for c, i in TOOLBAR_COMMANDS {
			if c == command {
				tb := shown(t, w, w.toolbar_ids[i], loc)
				testing.expect_value(t, tb.kind, dagda.Element_Kind.Button, loc)
				testing.expect_value(t, !tb.disabled, item.kind == .Button, loc)
			}
		}
		testing.expect_value(t, item.kind == .Button, command_available(w, command), loc)
		return item.kind
	}

	// Undo: nothing to undo, then one edit, undone from the toolbar; then
	// another, undone from the Edit menu.
	testing.expect_value(t, agree(t, w, .Undo), dagda.Element_Kind.Label)
	testing.expect_value(t, activate(w, w.toolbar_ids[0]), dagda.Invoke_Result.Unsupported_Action)
	testing.expect_value(t, activate(w, w.undo_id), dagda.Invoke_Result.Unsupported_Action)
	testing.expect(t, window_commit(w, a, "Renamed once"))
	testing.expect_value(t, agree(t, w, .Undo), dagda.Element_Kind.Button)
	testing.expect_value(t, activate(w, w.toolbar_ids[0]), dagda.Invoke_Result.Applied)
	expect_text(t, &f, a, FIRST)
	testing.expect_value(t, agree(t, w, .Redo), dagda.Element_Kind.Button)
	testing.expect_value(t, activate(w, w.toolbar_ids[1]), dagda.Invoke_Result.Applied)
	expect_text(t, &f, a, "Renamed once")
	testing.expect_value(t, activate(w, w.undo_id), dagda.Invoke_Result.Applied)
	expect_text(t, &f, a, FIRST)
	testing.expect(t, window_commit(w, a, "Renamed twice"))
	testing.expect_value(t, activate(w, w.undo_id), dagda.Invoke_Result.Applied)
	expect_text(t, &f, a, FIRST)
	testing.expect_value(t, deck.history_len(&f.doc), 0)
	testing.expect_value(t, agree(t, w, .Undo), dagda.Element_Kind.Label)

	// Add Slide from the Slide menu, then from the toolbar, up to the
	// limit. Both stop there, and so does Duplicate, on the Slide menu and
	// on every row's menu.
	revision := f.doc.revision
	testing.expect(t, window_action(w, w.add_id, .Activate))
	testing.expect_value(t, deck.slide_count(&f.doc), 3)
	testing.expect_value(t, f.doc.revision, revision + 1)
	add_tb := w.toolbar_ids[toolbar_cmd_index(.Add_Slide)]
	for deck.slide_count(&f.doc) < deck.MAX_SLIDES {
		testing.expect_value(t, agree(t, w, .Add_Slide), dagda.Element_Kind.Button)
		testing.expect_value(t, activate(w, add_tb), dagda.Invoke_Result.Applied)
	}
	testing.expect_value(t, agree(t, w, .Add_Slide), dagda.Element_Kind.Label)
	testing.expect_value(t, agree(t, w, .Duplicate), dagda.Element_Kind.Label)
	testing.expect_value(t, shown(t, w, add_tb).text, DECK_FULL_LABEL)
	testing.expect_value(t, shown(t, w, w.add_id).text, ADD_SLIDE_LABEL)
	order, count := deck.slide_order(&f.doc)
	for row in w.menus.rows[:2*OUTLINE_PAGE_SIZE] {
		if row.target_id != 0 {
			testing.expect(t, !row.items[int(Slide_Command.Duplicate)].enabled)
		}
	}
	full := f.doc.revision
	for id in ([3]dagda.Object_Id{w.add_id, add_tb, w.dup_id}) {
		testing.expect_value(t, activate(w, id), dagda.Invoke_Result.Unsupported_Action)
		// Even an activation that reached the handler directly.
		changed, handled := menu_action(w, id, .Driver)
		testing.expect(t, handled && !changed)
	}
	changed, handled := menu_action(w, row_item(w, row_slot(t, w, order[3]), .Duplicate).info.id, .Local)
	testing.expect(t, handled && !changed)
	testing.expect_value(t, deck.slide_count(&f.doc), deck.MAX_SLIDES)
	testing.expect_value(t, f.doc.revision, full)
}

@(test)
test_view_menu_hides_and_shows_the_toolbar :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	a := f.a.object.id
	revision := f.doc.revision
	before_ids, before_n := view_ids(w)
	ids: [VIEW_ID_COUNT]dagda.Object_Id
	for id, i in before_ids[:before_n] {
		ids[i] = id^
	}
	add_tb := w.toolbar_ids[toolbar_cmd_index(.Add_Slide)]
	row, headline, add := shown(t, w, a), shown(t, w, headline_id(w, a)), shown(t, w, add_tb)
	toggle := shown(t, w, w.toggle_toolbar_id)
	testing.expect(t, toggle.found && toggle.overlay)
	testing.expect_value(t, toggle.role, ROLE_TOGGLE_TOOLBAR)
	testing.expect_value(t, toggle.text, HIDE_TOOLBAR_LABEL)

	// A driver does not rearrange the person's window.
	changed, handled := menu_action(w, w.toggle_toolbar_id, .Driver)
	testing.expect(t, handled && !changed && !w.toolbar_hidden)

	changed, handled = menu_action(w, w.toggle_toolbar_id, .Local)
	testing.expect(t, handled && changed && w.toolbar_hidden)
	testing.expect_value(t, shown(t, w, w.toggle_toolbar_id).text, SHOW_TOOLBAR_LABEL)
	// No toolbar: its buttons are gone from the frame, everything below
	// has moved up into the room, and every command is still found by its
	// role and still runs.
	for id in w.toolbar_ids {
		testing.expect(t, !shown(t, w, id).found)
	}
	roles := COMMAND_ROLES
	for command in Command {
		testing.expect_value(t, roles_shown(t, w, roles[command]), 1)
	}
	testing.expect(t, shown(t, w, a).bounds.y < row.bounds.y)
	testing.expect(t, shown(t, w, headline_id(w, a)).bounds.y < headline.bounds.y)
	testing.expect_value(t, activate(w, w.add_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, deck.slide_count(&f.doc), 3)

	// Show it again: everything is where it was, under the IDs it had.
	changed, handled = menu_action(w, w.toggle_toolbar_id, .Local)
	testing.expect(t, handled && changed && !w.toolbar_hidden)
	testing.expect(t, shown(t, w, add_tb).bounds == add.bounds)
	testing.expect(t, shown(t, w, a).bounds == row.bounds)
	after_ids, n := view_ids(w)
	for id, i in after_ids[:n] {
		testing.expect_value(t, id^, ids[i])
	}
	// Hiding and showing is not an edit.
	testing.expect_value(t, f.doc.revision, revision + 1)
	testing.expect_value(t, deck.history_len(&f.doc), 1)
}

// Each outline row has a menu bound to its slide: Duplicate Slide, Move
// Up and Move Down, available by where that slide is.
@(test)
test_each_row_has_a_menu_bound_to_its_slide :: proc(t: ^testing.T) {
	f: Fixture
	buf: [256]u8
	doc := document(buf[:], {{5, 6, "a"}, {3, 4, "b"}, {1, 2, "c"}, {7, 8, "d"}})
	if !testing.expect_value(t, deck.load(&f.doc, doc), deck.Codec_Error.None) {
		return
	}
	defer deck.destroy(&f.doc)
	if !testing.expect(t, window_init(&f.window, &f.doc, test_canvas_storage(t))) {
		return
	}
	w := &f.window
	window_canvas(w)
	app := window_app(w)
	testing.expect_value(t, len(app.context_menus), OBJECT_MENU_ROW_START+OBJECT_MENU_ROW_CAP)
	labels := SLIDE_COMMAND_LABELS
	roles := SLIDE_COMMAND_ROLES
	// One menu per slide, aimed at its row; the rest aim at nothing.
	aimed := 0
	for row in app.context_menus[:OUTLINE_PAGE_SIZE] {
		if row.target_id == 0 {
			for item in row.items {
				testing.expect(t, !item.enabled)
			}
			continue
		}
		aimed += 1
		testing.expect(t, is_title(w, row.target_id))
		testing.expect_value(t, len(row.items), len(Slide_Command))
		for item, k in row.items {
			testing.expect_value(t, item.text, labels[Slide_Command(k)])
			testing.expect_value(t, item.info.role, roles[Slide_Command(k)])
		}
	}
	testing.expect_value(t, aimed, 4)
	// First, middle and last.
	first, middle, last := row_slot(t, w, 5), row_slot(t, w, 3), row_slot(t, w, 7)
	testing.expect_value(t, app.context_menus[first].target_id, dagda.Object_Id(6))
	testing.expect(t, row_item(w, first, .Duplicate).enabled && !row_item(w, first, .Move_Up).enabled && row_item(w, first, .Move_Down).enabled)
	testing.expect(t, row_item(w, middle, .Move_Up).enabled && row_item(w, middle, .Move_Down).enabled)
	testing.expect(t, row_item(w, last, .Move_Up).enabled && !row_item(w, last, .Move_Down).enabled)

	// B's Move Down acts on B, not the selected slide, and the selection
	// and the slide on the canvas stay. One revision.
	revision := f.doc.revision
	selected := w.selected
	headline := headline_id(w, 6)
	down := row_item(w, middle, .Move_Down).info.id
	testing.expect_value(t, activate(w, down), dagda.Invoke_Result.Applied)
	expect_resolves(t, w, {6, 2, 4, 8})
	testing.expect_value(t, f.doc.revision, revision + 1)
	testing.expect_value(t, w.selected, selected)
	testing.expect_value(t, headline_id(w, 6), headline)
	// The menu items keep their IDs in the new slot.
	middle = row_slot(t, w, 3)
	testing.expect_value(t, row_item(w, middle, .Move_Down).info.id, down)
	testing.expect_value(t, app.context_menus[middle].target_id, dagda.Object_Id(4))

	// Someone else reorders the deck: B's items still act on B, wherever
	// it is when one is chosen.
	testing.expect_value(t, deck.move_slide(&f.doc, 3, 3, AGENT), deck.Error.None)
	expect_resolves(t, w, {6, 2, 8, 4})
	middle = row_slot(t, w, 3)
	testing.expect(t, !row_item(w, middle, .Move_Down).enabled)
	testing.expect_value(t, activate(w, down), dagda.Invoke_Result.Unsupported_Action)
	testing.expect_value(t, activate(w, row_item(w, middle, .Move_Up).info.id), dagda.Invoke_Result.Applied)
	expect_resolves(t, w, {6, 2, 4, 8})
	testing.expect_value(t, f.doc.revision, revision + 3)
	testing.expect_value(t, w.selected, selected)
}

// Duplicate Slide on a row's menu copies that row's slide. The person's
// activation selects the copy; a driver's leaves the selection, and the
// person's fields, where they are.
@(test)
test_row_menu_duplicate_follows_add_slides_selection_rules :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	a, b := f.a.object.id, f.b.object.id
	window_canvas(w)
	source, headline, body := w.selected, headline_id(w, a), w.multiline[0]
	before := ids_of(w, {a, b})
	b_slot := row_slot(t, w, f.b.slide)
	duplicate_b := row_item(w, b_slot, .Duplicate).info.id

	// A driver duplicates B: one copy, right after B; nothing of the
	// person's moves.
	revision := f.doc.revision
	changed, handled := menu_action(w, duplicate_b, .Driver)
	testing.expect(t, changed && handled)
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, order[1], f.b.slide)
	testing.expect_value(t, f.doc.revision, revision + 1)
	window_canvas(w)
	testing.expect_value(t, w.selected, source)
	testing.expect_value(t, headline_id(w, a), headline)
	testing.expect_value(t, w.multiline[0], body)
	testing.expect(t, ids_of(w, {a, b}) == before)
	copy, _ := deck.find_title(&f.doc, order[2], deck.ROLE_TITLE)
	expect_text(t, &f, copy.object.id, SECOND)
	// The copy has a menu of its own; B's is still B's.
	testing.expect(t, row_slot(t, w, order[2]) != b_slot)
	testing.expect_value(t, row_slot(t, w, f.b.slide), b_slot)

	// The person duplicates B: the new copy is right after B and selected.
	changed, handled = menu_action(w, duplicate_b, .Local)
	testing.expect(t, changed && handled)
	order, count = deck.slide_order(&f.doc)
	testing.expect_value(t, count, 4)
	testing.expect_value(t, order[1], f.b.slide)
	testing.expect_value(t, w.selected, order[2])
	testing.expect_value(t, f.doc.revision, revision + 2)
}

// The Slide menu's Duplicate acts on the selected slide, for the person
// and for a driver, and only the person's selects the copy.
@(test)
test_duplicate_from_the_slide_menu_keeps_its_selection_rules :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	a, b := f.a.object.id, f.b.object.id
	window_canvas(w)
	source, headline, body := w.selected, headline_id(w, a), w.multiline[0]
	before := ids_of(w, {a, b})

	testing.expect_value(t, activate(w, w.dup_id), dagda.Invoke_Result.Applied)
	window_canvas(w)
	testing.expect_value(t, deck.slide_count(&f.doc), 3)
	testing.expect_value(t, w.selected, source)
	testing.expect_value(t, headline_id(w, a), headline)
	testing.expect_value(t, w.multiline[0], body)
	testing.expect(t, ids_of(w, {a, b}) == before)

	changed, handled := menu_action(w, w.dup_id, .Local)
	testing.expect(t, changed && handled)
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 4)
	testing.expect_value(t, order[0], source)
	testing.expect_value(t, w.selected, order[1])
}

expect_reserved_ids_clear :: proc(t: ^testing.T, w: ^Window, loc := #caller_location) {
	ids := deck.reserved_ids(w.doc)
	check :: proc(t: ^testing.T, id: dagda.Object_Id, ids: ^deck.Ids, loc := #caller_location) {
		testing.expectf(t, id != 0 && !deck.ids_has(ids, u64(id)), "view ID %d is reserved for the deck", id, loc = loc)
	}
	view, n := view_ids(w)
	for id in view[:n] {
		check(t, id^, &ids, loc)
	}
	for field in w.fields[:w.count] {
		check(t, field.headline, &ids, loc)
		for id in field.row_ids {
			check(t, id, &ids, loc)
		}
		// Only the deck's layouts have row items and IDs.
		for id, i in field.row_layout_ids {
			if i >= layout_choice_count(w) { break }
			check(t, id, &ids, loc)
		}
	}
}

@(test)
test_delete_refreshes_view_ids_and_undo_reselects :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	// An ID just outside the old forecast is legal until a deletion
	// makes one more add possible. Recheck it on the next frame.
	w.status_id = 2 * deck.MAX_SLIDES + 2
	expect_reserved_ids_clear(t, w)
	headline := headline_id(w, f.a.object.id)
	testing.expect(t, window_delete(w, f.b.slide, AGENT))
	window_canvas(w)
	expect_reserved_ids_clear(t, w)
	testing.expect_value(t, headline_id(w, f.a.object.id), headline)
	testing.expect_value(t, w.selected, f.a.slide)
	testing.expect(t, window_undo(w))
	window_canvas(w)
	expect_reserved_ids_clear(t, w)
	testing.expect_value(t, w.selected, f.b.slide)
}

// File > Export PDF uses the shared file chooser seam, is greyed out while
// presenting, writes a valid PDF without changing the deck, its saved path,
// dirty state, selection, or revisions, shows "Exported PDF" until the next
// edit, and shows failure reasons the same way Save does.
@(test)
test_export_pdf_from_file_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window

	// Without an exporter and chooser wired, Export PDF is disabled.
	testing.expect(t, !window_can_export_pdf(w))

	dir, dir_ok := scratch(t)
	if !dir_ok {
		return
	}
	defer scratch_done(dir)
	doc_path := fmt.aprintf("%s/deck.vdeck", dir)
	defer delete(doc_path)
	pdf_path := fmt.aprintf("%s/out.pdf", dir)
	defer delete(pdf_path)

	testing.expect(t, window_set_document(w, doc_path, save_document))
	noop_choose :: proc(_: ^Window, _: string) -> bool { return true }
	window_set_chooser(w, noop_choose)
	// Still disabled without an exporter.
	testing.expect(t, !window_can_export_pdf(w))

	window_set_pdf_exporter(w, export_pdf_document)
	window_canvas(w)

	app := window_app(w)
	export_sub := app.submenus[EXPORT_SUBMENU_INDEX]
	testing.expect_value(t, export_sub.item_id, w.export_menu_id)
	testing.expect_value(t, export_sub.items[0].text, EXPORT_PDF_LABEL)
	testing.expect_value(t, export_sub.items[0].info.role, ROLE_EXPORT_PDF)
	testing.expect(t, export_sub.items[0].enabled)

	// While presenting, Export PDF is greyed out and cannot run.
	testing.expect(t, present_enter(w, w.selected))
	window_canvas(w)
	testing.expect(t, !window_can_export_pdf(w))
	testing.expect(t, !command_available(w, .Export_PDF))
	testing.expect(t, !app.submenus[EXPORT_SUBMENU_INDEX].items[0].enabled)
	pres_changed, pres_handled := menu_action(w, w.export_pdf_id, .Local)
	testing.expect(t, !pres_changed && pres_handled)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect(t, present_exit(w))
	window_canvas(w)
	testing.expect(t, app.submenus[EXPORT_SUBMENU_INDEX].items[0].enabled)

	rev_before := f.doc.revision
	sel_before := w.selected

	// Trigger File > Export PDF -> opens shared chooser in .Export_PDF mode.
	changed, handled := menu_action(w, w.export_pdf_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.choosing, Chooser_Mode.Export_PDF)
	testing.expect(t, !os.exists(pdf_path))

	// Cancelling leaves deck, path, and status line untouched.
	window_file_chosen(w, "", false, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, save_status(w), "")

	// Choosing a path exports a valid PDF without changing w.path or revisions.
	changed2, handled2 := menu_action(w, w.export_pdf_id, .Local)
	testing.expect(t, changed2 && handled2)
	testing.expect_value(t, w.choosing, Chooser_Mode.Export_PDF)
	window_file_chosen(w, pdf_path, true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect(t, os.exists(pdf_path))
	testing.expect_value(t, w.path, doc_path)
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, w.selected, sel_before)
	testing.expect_value(t, save_status(w), EXPORTED_PDF_MESSAGE)

	bytes, read_err := os.read_entire_file(pdf_path, context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(bytes)
	testing.expect(t, strings.has_prefix(string(bytes), "%PDF-1.4\n"))
	testing.expect(t, strings.contains(string(bytes), "%%EOF"))

	// An edit clears the "Exported PDF" status line and makes the deck dirty.
	testing.expect(t, window_commit(w, f.a.object.id, "Edited after export"))
	testing.expect_value(t, save_status(w), "Unsaved changes")
	testing.expect(t, window_is_dirty(w))

	// Exporting a dirty deck does not clear its unsaved-changes state.
	changed3, _ := menu_action(w, w.export_pdf_id, .Local)
	testing.expect(t, changed3)
	window_file_chosen(w, pdf_path, true, false)
	testing.expect_value(t, save_status(w), EXPORTED_PDF_MESSAGE)
	testing.expect(t, window_is_dirty(w))
}

// A failed export (chooser failure, path too long, font failure, write failure)
// reports its reason in save_status the same way a failed save does, persists
// across edits until a later save or export succeeds, and leaves the deck and
// its saved path untouched.
@(test)
test_export_pdf_failures_report_reason_like_save :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window

	testing.expect(t, window_set_document(w, "/tmp/orig.vdeck", save_document))

	// 1. Chooser could not be opened (Choose_Proc returns false).
	fail_choose :: proc(_: ^Window, _: string) -> bool { return false }
	window_set_chooser(w, fail_choose)
	window_set_pdf_exporter(w, export_pdf_document)
	changed, handled := menu_action(w, w.export_pdf_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, save_status(w), export_pdf_error_message(.Chooser_Failed))

	// 2. Chooser callback reports failure asynchronously (files == nil).
	noop_choose :: proc(_: ^Window, _: string) -> bool { return true }
	window_set_chooser(w, noop_choose)
	testing.expect(t, window_export_pdf(w))
	window_file_chosen(w, "", false, true)
	testing.expect_value(t, save_status(w), export_pdf_error_message(.Chooser_Failed))

	// 3. Exporter returns a write failure; reason persists across edits.
	fail_write :: proc(_: ^deck.Deck, _: string) -> exporter.Error { return .Write_Failed }
	window_set_pdf_exporter(w, fail_write)
	testing.expect(t, window_export_pdf(w))
	window_file_chosen(w, "/tmp/denied.pdf", true, false)
	testing.expect_value(t, save_status(w), export_pdf_error_message(.Write_Failed))
	testing.expect_value(t, w.path, "/tmp/orig.vdeck")
	testing.expect(t, window_commit(w, f.a.object.id, "Edit after failed export"))
	testing.expect_value(t, save_status(w), export_pdf_error_message(.Write_Failed))

	// 4. Exporter returns a font failure.
	fail_font :: proc(_: ^deck.Deck, _: string) -> exporter.Error { return .No_Font }
	window_set_pdf_exporter(w, fail_font)
	testing.expect(t, window_export_pdf(w))
	window_file_chosen(w, "/tmp/nofont.pdf", true, false)
	testing.expect_value(t, save_status(w), export_pdf_error_message(.No_Font))

	// 5. Chosen path longer than MAX_PATH.
	too_long: [MAX_PATH + 1]u8
	for &b in too_long {
		b = 'a'
	}
	testing.expect(t, window_export_pdf(w))
	window_file_chosen(w, string(too_long[:]), true, false)
	testing.expect_value(t, save_status(w), export_pdf_error_message(.Path_Too_Long))

	// 6. A later successful export replaces the error with "Exported PDF".
	ok_export :: proc(_: ^deck.Deck, _: string) -> exporter.Error { return .None }
	window_set_pdf_exporter(w, ok_export)
	testing.expect(t, window_export_pdf(w))
	window_file_chosen(w, "/tmp/ok.pdf", true, false)
	testing.expect_value(t, save_status(w), EXPORTED_PDF_MESSAGE)
}

// File > Export PowerPoint uses the shared file chooser seam in .Export_PPTX
// mode, is greyed out while presenting, writes a valid .pptx without changing
// the deck, its saved path, dirty state, selection, or revisions, shows
// "Exported PowerPoint" until the next edit, and reports failure reasons like
// Save and Export PDF.
@(test)
test_export_pptx_from_file_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window

	testing.expect(t, !window_can_export_pptx(w))

	dir, dir_ok := scratch(t)
	if !dir_ok {
		return
	}
	defer scratch_done(dir)
	doc_path := fmt.aprintf("%s/deck.vdeck", dir)
	defer delete(doc_path)
	pptx_path := fmt.aprintf("%s/out.pptx", dir)
	defer delete(pptx_path)

	testing.expect(t, window_set_document(w, doc_path, save_document))
	noop_choose :: proc(_: ^Window, _: string) -> bool { return true }
	window_set_chooser(w, noop_choose)
	testing.expect(t, !window_can_export_pptx(w))

	window_set_pptx_exporter(w, export_pptx_document)
	window_canvas(w)

	app := window_app(w)
	export_sub := app.submenus[EXPORT_SUBMENU_INDEX]
	testing.expect_value(t, export_sub.item_id, w.export_menu_id)
	testing.expect_value(t, export_sub.items[1].text, EXPORT_PPTX_LABEL)
	testing.expect_value(t, export_sub.items[1].info.role, ROLE_EXPORT_PPTX)
	testing.expect(t, export_sub.items[1].enabled)

	// Greyed out while presenting.
	testing.expect(t, present_enter(w, w.selected))
	window_canvas(w)
	testing.expect(t, !window_can_export_pptx(w))
	testing.expect(t, !app.submenus[EXPORT_SUBMENU_INDEX].items[1].enabled)
	pres_changed, pres_handled := menu_action(w, w.export_pptx_id, .Local)
	testing.expect(t, !pres_changed && pres_handled)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect(t, present_exit(w))
	window_canvas(w)
	testing.expect(t, app.submenus[EXPORT_SUBMENU_INDEX].items[1].enabled)

	rev_before := f.doc.revision
	sel_before := w.selected

	// Trigger File > Export PowerPoint -> opens chooser in .Export_PPTX mode.
	changed, handled := menu_action(w, w.export_pptx_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.choosing, Chooser_Mode.Export_PPTX)
	testing.expect(t, !os.exists(pptx_path))

	// Cancel leaves status and deck untouched.
	window_file_chosen(w, "", false, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, save_status(w), "")

	// Choosing a path writes a valid .pptx without modifying w.path or revisions.
	changed2, handled2 := menu_action(w, w.export_pptx_id, .Local)
	testing.expect(t, changed2 && handled2)
	testing.expect_value(t, w.choosing, Chooser_Mode.Export_PPTX)
	window_file_chosen(w, pptx_path, true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect(t, os.exists(pptx_path))
	testing.expect_value(t, w.path, doc_path)
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, w.selected, sel_before)
	testing.expect_value(t, save_status(w), EXPORTED_PPTX_MESSAGE)

	bytes, read_err := os.read_entire_file(pptx_path, context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(bytes)
	testing.expect(t, strings.has_prefix(string(bytes), "PK\x03\x04"))
	testing.expect(t, strings.contains(string(bytes), "ppt/slides/slide1.xml"))

	// An edit replaces "Exported PowerPoint" with "Unsaved changes", and
	// exporting a dirty deck preserves dirty state.
	testing.expect(t, window_commit(w, f.a.object.id, "Edited after pptx export"))
	testing.expect_value(t, save_status(w), "Unsaved changes")
	testing.expect(t, window_is_dirty(w))

	// Failure reporting: write failure persists across edits; chooser failure reports reason.
	fail_write :: proc(_: ^deck.Deck, _: string) -> exporter.Error { return .Write_Failed }
	window_set_pptx_exporter(w, fail_write)
	testing.expect(t, window_export_pptx(w))
	window_file_chosen(w, pptx_path, true, false)
	testing.expect_value(t, save_status(w), export_pptx_error_message(.Write_Failed))
	testing.expect(t, window_commit(w, f.a.object.id, "Edit after failed pptx export"))
	testing.expect_value(t, save_status(w), export_pptx_error_message(.Write_Failed))

	testing.expect(t, window_export_pptx(w))
	window_file_chosen(w, "", false, true)
	testing.expect_value(t, save_status(w), export_pptx_error_message(.Chooser_Failed))
}

@(test)
test_status_bar_tracks_selected_position :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	position :: proc(t: ^testing.T, w: ^Window, want: string, loc := #caller_location) {
		item := shown(t, w, w.status_id)
		testing.expect_value(t, item.role, ROLE_POSITION, loc = loc)
		testing.expect_value(t, item.text, want, loc = loc)
	}
	position(t, w, "Slide 1 of 2")
	testing.expect(t, press(&f, f.b.object.id))
	position(t, w, "Slide 2 of 2")
	testing.expect(t, command_run(w, .Add_Slide, .Local))
	position(t, w, "Slide 3 of 3")
	testing.expect(t, command_run(w, .Duplicate, .Local))
	position(t, w, "Slide 4 of 4")
	testing.expect(t, command_run(w, .Move_Up, .Local))
	position(t, w, "Slide 3 of 4")
	testing.expect(t, command_run(w, .Delete, .Local))
	position(t, w, "Slide 3 of 3")
	testing.expect(t, window_undo(w))
	position(t, w, "Slide 3 of 4")
	testing.expect(t, window_redo(w))
	position(t, w, "Slide 3 of 3")
	before := shown(t, w, w.status_id).bounds
	testing.expect(t, command_run(w, .Toggle_Toolbar, .Local))
	testing.expect_value(t, shown(t, w, w.status_id).bounds, before)
}

@(test)
test_status_bar_dirty_after_undo_to_saved_content :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	ok_save :: proc(_: ^deck.Deck, _: string) -> Save_Error { return .None }
	window_set_document(w, "slides.vdeck", ok_save)
	testing.expect_value(t, shown(t, w, w.save_status_id).text, "")
	testing.expect(t, window_commit(w, f.a.object.id, "saved text"))
	testing.expect_value(t, shown(t, w, w.save_status_id).text, "Unsaved changes")
	testing.expect_value(t, window_save(w), Save_Error.None)
	testing.expect_value(t, shown(t, w, w.save_status_id).text, "Saved")
	testing.expect(t, window_commit(w, f.a.object.id, "later text"))
	testing.expect(t, window_undo(w))
	expect_text(t, &f, f.a.object.id, "saved text")
	testing.expect_value(t, shown(t, w, w.save_status_id).text, "Unsaved changes")
}
