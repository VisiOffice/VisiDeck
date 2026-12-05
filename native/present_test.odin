package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// Presented is what the presentation shows, read from the window's frame
// the way the host gets it.
Presented :: struct {
	editor:   bool,
	title:    string,
	body:     string,
	position: string,
	previous: dagda.Element_Kind,
	next:     dagda.Element_Kind,
	exit:     dagda.Element_Kind,
}

presented :: proc(t: ^testing.T, w: ^Window, loc := #caller_location) -> (p: Presented) {
	canvas := window_canvas(w)
	resolved, ok := dagda.resolve_canvas(canvas, WINDOW_SIZE)
	testing.expect(t, ok, "element IDs must be unique within the window", loc = loc)
	dagda.frame_destroy(&resolved)
	body_count := 0
	for el in canvas.elements {
		switch el.info.role {
		case deck.ROLE_TITLE, ROLE_HEADLINE, ROLE_STATUS:
			p.editor = true
		case ROLE_PRESENT_TITLE:
			p.title = el.text
		case ROLE_PRESENT_BODY:
			body_count += 1
			testing.expect_value(t, el.kind, dagda.Element_Kind.Label)
			p.body = el.text
		case ROLE_PRESENT_POSITION:
			p.position = el.text
		case ROLE_PRESENT_PREVIOUS:
			p.previous = el.kind
		case ROLE_PRESENT_NEXT:
			p.next = el.kind
		case ROLE_PRESENT_EXIT:
			p.exit = el.kind
		}
		for id in w.toolbar_ids {
			if el.info.id == id {
				p.editor = true
			}
		}
		testing.expectf(t, el.bounds.y >= MENU_BAR_HEIGHT && el.bounds.y + el.bounds.height <= WINDOW_SIZE.height, "%v is outside the content area", el.info, loc = loc)
	}
	if w.presenting {
		testing.expect_value(t, body_count, 1)
	}
	return
}

LONG_BODY :: "one\ntwo\n\nfour\nfive\nsix\nseven\neight\n"

// six_slides makes the window's deck six slides, each with a title and a
// body, and returns them in order.
six_slides :: proc(t: ^testing.T, f: ^Fixture) -> (order: [deck.MAX_SLIDES]deck.Slide_Id) {
	titles := [4]string{"Third", "Fourth", "Fifth", "Sixth"}
	for title in titles {
		_, err := window_add_slide(&f.window, title)
		testing.expect_value(t, err, deck.Error.None)
	}
	bodies := [6]string{"one", "two\nlines", "three", "four", LONG_BODY, "six"}
	count: int
	order, count = deck.slide_order(&f.doc)
	testing.expect_value(t, count, 6)
	for slide, i in order[:count] {
		body, _ := deck.find_body(&f.doc, slide)
		res := deck.commit(&f.doc, deck.target_of(body), bodies[i], PERSON)
		testing.expect_value(t, res.err, deck.Error.None)
	}
	return
}

// Present starts on the selected slide, keeps its own place, stops at
// the ends, and Exit is back in the editor on the slide that was
// selected. None of it touches the deck's revision or undo history.
@(test)
test_present_keeps_its_place_apart_from_the_selection :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[2]
	revision, depth := f.doc.revision, deck.history_len(&f.doc)
	testing.expect(t, depth > 0)
	unchanged :: proc(t: ^testing.T, f: ^Fixture, revision: dagda.Revision, depth: int, loc := #caller_location) {
		testing.expect_value(t, f.doc.revision, revision, loc = loc)
		testing.expect_value(t, deck.history_len(&f.doc), depth, loc = loc)
	}

	// The toolbar's Present button.
	testing.expect(t, presented(t, w).editor)
	changed, handled := menu_action(w, w.toolbar_ids[TOOLBAR_PRESENT], .Local)
	testing.expect(t, changed && handled && w.presenting)
	p := presented(t, w)
	testing.expect(t, !p.editor)
	testing.expect_value(t, p, Presented{title = "Third", body = "three", position = "3 of 6", previous = .Button, next = .Button, exit = .Button})
	unchanged(t, &f, revision, depth)

	// While presenting, the menus are hidden, and nothing
	// else can be done to the deck from them or with Ctrl+Z.
	for command in Command {
		item := w.menus.bar_items[int(command)]
		testing.expect(t, !item.enabled)
	}
	testing.expect(t, window_app(w).menus_hidden^)
	for slot in 0 ..< deck.MAX_SLIDES {
		for item in w.menus.row_items[slot] {
			testing.expect(t, !item.enabled)
		}
	}
	testing.expect(t, !window_undo(w))
	unchanged(t, &f, revision, depth)

	// Next to the last slide, where Next stops.
	want := [6]Presented {
		{title = FIRST, body = "one", position = "1 of 6", previous = .Label, next = .Button, exit = .Button},
		{title = SECOND, body = "two\nlines", position = "2 of 6", previous = .Button, next = .Button, exit = .Button},
		{title = "Third", body = "three", position = "3 of 6", previous = .Button, next = .Button, exit = .Button},
		{title = "Fourth", body = "four", position = "4 of 6", previous = .Button, next = .Button, exit = .Button},
		{title = "Fifth", body = LONG_BODY, position = "5 of 6", previous = .Button, next = .Button, exit = .Button},
		{title = "Sixth", body = "six", position = "6 of 6", previous = .Button, next = .Label, exit = .Button},
	}
	controls := w.present.control_ids
	for i in 3 ..< 6 {
		changed, handled = menu_action(w, controls[.Next], .Local)
		testing.expect(t, changed && handled)
		testing.expect_value(t, presented(t, w), want[i])
		testing.expect_value(t, w.selected, order[2])
	}
	changed, handled = menu_action(w, controls[.Next], .Local)
	testing.expect(t, !changed && handled)
	testing.expect_value(t, activate(w, controls[.Next]), dagda.Invoke_Result.Unsupported_Action)
	testing.expect_value(t, presented(t, w), want[5])

	// A driver cannot move the person's presentation.
	changed, handled = menu_action(w, controls[.Previous], .Driver)
	testing.expect(t, !changed && handled)
	changed, _ = menu_action(w, w.present_id, .Driver)
	testing.expect(t, !changed && w.presenting)
	testing.expect_value(t, presented(t, w), want[5])
	unchanged(t, &f, revision, depth)

	// Exit: the editor, on the slide that was selected.
	changed, handled = menu_action(w, controls[.Exit], .Local)
	testing.expect(t, changed && handled && !w.presenting)
	testing.expect_value(t, w.selected, order[2])
	p = presented(t, w)
	testing.expect(t, p.editor && p.title == "")
	title, _ := deck.find_title(&f.doc, order[2], deck.ROLE_TITLE)
	expect_text(t, &f, headline_id(w, title.object.id), "Third")
	testing.expect_value(t, w.menus.bar_items[int(Command.Present)].text, PRESENT_LABEL)
	unchanged(t, &f, revision, depth)

	// View > Present starts on the selected slide again, not where the
	// last presentation ended. Previous stops at the first slide, and
	// Exit ends it.
	changed, _ = menu_action(w, w.present_id, .Local)
	testing.expect(t, changed && w.presenting)
	testing.expect_value(t, presented(t, w), want[2])
	for i in 0 ..< 2 {
		changed, _ = menu_action(w, controls[.Previous], .Local)
		testing.expect(t, changed)
		testing.expect_value(t, presented(t, w), want[1 - i])
	}
	changed, _ = menu_action(w, controls[.Previous], .Local)
	testing.expect(t, !changed)
	testing.expect_value(t, presented(t, w), want[0])
	changed, _ = menu_action(w, controls[.Exit], .Local)
	testing.expect(t, changed && !w.presenting)
	testing.expect_value(t, w.selected, order[2])
	unchanged(t, &f, revision, depth)
}

// The presented slide is a slide, not a place: if a driver moves it, the
// presentation stays on it.
@(test)
test_present_follows_its_slide_when_the_order_changes :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[1]
	menu_action(w, w.present_id, .Local)
	testing.expect(t, window_move(w, order[1], +1, AGENT))
	p := presented(t, w)
	testing.expect_value(t, p.title, SECOND)
	testing.expect_value(t, p.position, "3 of 6")
}
