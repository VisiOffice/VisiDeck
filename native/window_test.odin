package main

import "core:hash"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/driver"
import "dagda:dagda/sdlhost"
import deck "../deck"

FIRST :: "Quarterly results"
SECOND :: "Next steps"

Fixture :: struct {
	doc:    deck.Deck,
	window: Window,
	a, b:   deck.Title_Snapshot,
}

start :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	if !testing.expect_value(t, deck.init(&f.doc, {FIRST, SECOND}), deck.Error.None) {
		return false
	}
	if !testing.expect(t, window_init(&f.window, &f.doc)) {
		return false
	}
	order, _ := deck.slide_order(&f.doc)
	f.a, _ = deck.find_title(&f.doc, order[0], deck.ROLE_TITLE)
	f.b, _ = deck.find_title(&f.doc, order[1], deck.ROLE_TITLE)
	return true
}

// frame resolves the window the way the host does after every change.
frame :: proc(t: ^testing.T, f: ^Fixture) -> dagda.Frame {
	resolved, ok := dagda.resolve_canvas(window_canvas(&f.window), WINDOW_SIZE)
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

	// Edits are advertised for the titles and for nothing else.
	app := window_app(&f.window)
	testing.expect_value(t, len(app.edits.edits), deck.SLIDE_COUNT)
	for edit in app.edits.edits {
		testing.expect(t, edit.object_id == f.a.object.id || edit.object_id == f.b.object.id)
	}
	_, title_known := window_revision_of(&f.window, f.b.object.id)
	_, headline_known := window_revision_of(&f.window, headline_id(&f.window, f.b.object.id))
	testing.expect(t, title_known)
	testing.expect(t, !headline_known, "a headline is a view of a title, not a second document object")

	// The host may edit every row and every headline, and nothing else.
	for id in app.editable_text_targets {
		_, maps := title_of(&f.window, id)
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
	testing.expect(t, !press(&f, f.window.slide_id))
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
	at = deck.put_u32(buf[:], at, deck.FORMAT_VERSION)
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
	if !testing.expect(t, window_init(&f.window, &f.doc)) {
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
		resolved, ok := dagda.resolve_canvas(window_canvas(&f.window), WINDOW_SIZE)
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
			testing.expect(t, sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, field), loc = loc)
			mapped, maps := title_of(&f.window, field)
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
	testing.expect_value(t, len(app.edits.edits), deck.SLIDE_COUNT, loc = loc)
	testing.expect_value(t, app.edits.edits[0].object_id, f.a.object.id, loc = loc)
	testing.expect_value(t, app.edits.edits[1].object_id, f.b.object.id, loc = loc)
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
	testing.expect_value(t, headline_id(&f.window, 1), dagda.Object_Id(2))
	testing.expect_value(t, headline_id(&f.window, 3), dagda.Object_Id(4))
	testing.expect_value(t, f.window.slide_id, dagda.Object_Id(5))
	testing.expect_value(t, f.window.status_id, dagda.Object_Id(6))
	testing.expect_value(t, headline_id(&f.window, 2), dagda.Object_Id(0))
	expect_fields_map_to_their_titles(t, &f)
}

// --- Decks of more than two slides ---

FOUR_SLIDES := #load("../tests/fixtures/four-slides-v1.visideck")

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
	if !testing.expect(t, window_init(&w, &doc), loc = loc) {
		return
	}
	count := len(want_titles)
	order, order_count := deck.slide_order(&doc)
	testing.expect_value(t, order_count, count, loc = loc)
	testing.expect_value(t, w.count, count, loc = loc)
	app := window_app(&w)

	// Agent discovery and the host's editable fields follow the count.
	testing.expect_value(t, len(app.edits.edits), count, loc = loc)
	testing.expect_value(t, len(app.editable_text_targets), 2 * count, loc = loc)
	for edit, i in app.edits.edits {
		testing.expect_value(t, edit.object_id, want_titles[i], loc = loc)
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
		_, maps := title_of(&w, id)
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
		resolved, ok := dagda.resolve_canvas(window_canvas(&w), WINDOW_SIZE)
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
		testing.expect(t, below <= STATUS_BOUNDS.y, "the outline runs into the status line", loc = loc)
		shown, has_headline := dagda.find(resolved, headline)
		testing.expect(t, has_headline, loc = loc)
		testing.expect_value(t, shown.info.role, ROLE_HEADLINE, loc = loc)
		testing.expect_value(t, shown.text, before[i].text, loc = loc)
		dagda.frame_destroy(&resolved)

		// Both fields are the host's to edit and reach this title. The
		// title is an edit target; its headline is not.
		for field in ([]dagda.Object_Id{title, headline}) {
			testing.expect(t, sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, field), loc = loc)
			mapped, maps := title_of(&w, field)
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
	at = deck.put_u32(buf, at, deck.FORMAT_VERSION)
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
