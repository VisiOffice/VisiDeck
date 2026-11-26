package main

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
	order := deck.slide_order(&f.doc)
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
	headline, shown := dagda.find(resolved, headline_id(f.a.object.id))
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
	_, headline_known := window_revision_of(&f.window, headline_id(f.b.object.id))
	testing.expect(t, title_known)
	testing.expect(t, !headline_known, "a headline is a view of a title, not a second document object")

	// The host may edit every row and every headline, and nothing else.
	for id in app.editable_text_targets {
		_, maps := title_of(&f.window, id)
		testing.expect(t, maps)
	}
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, STATUS_ELEMENT_ID))
	testing.expect(t, !sdlhost.text_edit_is_target(app.text_edit, app.editable_text_targets, SLIDE_ELEMENT_ID))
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
	expect_text(t, &f, headline_id(f.b.object.id), "Next three steps")

	testing.expect(t, window_commit(&f.window, headline_id(f.b.object.id), "Next three small steps"))
	expect_text(t, &f, f.b.object.id, "Next three small steps")
	expect_text(t, &f, headline_id(f.b.object.id), "Next three small steps")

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
	testing.expect(t, !window_commit(&f.window, STATUS_ELEMENT_ID, "x"))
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
	testing.expect(t, !press(&f, headline_id(f.a.object.id)))
	testing.expect(t, !press(&f, SLIDE_ELEMENT_ID))
	testing.expect(t, !window_pointer(&f.window, {phase = .Press}))
	testing.expect(t, !window_pointer(&f.window, {phase = .Release, has_target = true, target_id = f.b.object.id}))

	testing.expect(t, press(&f, f.b.object.id))
	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)
	_, old_shown := dagda.find(resolved, headline_id(f.a.object.id))
	headline, shown := dagda.find(resolved, headline_id(f.b.object.id))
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
	testing.expect(t, window_commit(&f.window, headline_id(f.a.object.id), "Results"))
	testing.expect(t, window_field_undo(&f.window, f.a.object.id))
	expect_text(t, &f, f.a.object.id, FIRST)
	expect_text(t, &f, headline_id(f.a.object.id), FIRST)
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
	testing.expect_value(t, rename(&source, headline_id(id), 2, "Other"), dagda.Edit_Result.Unknown_Object)
	expect_text(t, &f, id, "Agent plan")
	last, _ := deck.history_at(&f.doc, deck.history_len(&f.doc) - 1)
	testing.expect_value(t, last.actor, AGENT)

	// The agent wrote for the desktop author, so the desk's undo takes it back.
	testing.expect(t, window_undo(&f.window))
	expect_text(t, &f, id, "Next steps, typed")
}
