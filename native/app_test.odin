package main

import "core:fmt"
import "core:os"
import "core:testing"
import "dagda:dagda"
import deck "../deck"
import sdl "vendor:sdl3"

// These tests open a real SDL window and drive it the way a person
// does: each step pushes events onto SDL's own queue with
// SDL_PushEvent and lets app_pump, the procedure the main loop runs,
// take them off again. They need a video driver; scripts/native.sh
// uses SDL's offscreen driver unless told otherwise.

FIRST :: "Quarterly results"
SECOND :: "Next steps"

REMOTE :: deck.Actor{author = deck.Author_Id(2), origin = .Human}

Harness :: struct {
	doc:    deck.Deck,
	app:    App,
	slides: [deck.SLIDE_COUNT]deck.Slide_Id,
	titles: [deck.SLIDE_COUNT]dagda.Object_Id,
	shots:  int,
}

start :: proc(t: ^testing.T, h: ^Harness) -> bool {
	testing.expect_value(t, deck.init(&h.doc, {FIRST, SECOND}), deck.Error.None)
	if !testing.expect(t, app_init(&h.app, &h.doc, 1180, 540), "the window did not open") {
		deck.destroy(&h.doc)
		return false
	}
	h.slides = deck.slide_order(&h.doc)
	for slide, i in h.slides {
		snap, _ := deck.find_title(&h.doc, slide, deck.ROLE_TITLE)
		h.titles[i] = snap.object.id
	}
	pump(t, h)
	return true
}

stop :: proc(h: ^Harness) {
	app_destroy(&h.app)
	deck.destroy(&h.doc)
}

pump :: proc(t: ^testing.T, h: ^Harness) {
	testing.expect(t, app_pump(&h.app), "the window asked to close")
}

// capture saves the painted window when VISIDECK_CAPTURE_DIR is set.
capture :: proc(t: ^testing.T, h: ^Harness, name: string) {
	dir, found := os.lookup_env("VISIDECK_CAPTURE_DIR", context.temp_allocator)
	if !found || len(dir) == 0 {
		return
	}
	h.shots += 1
	path := fmt.tprintf("%s/%02d-%s.png", dir, h.shots, name)
	testing.expect(t, app_render(&h.app, path), "screenshot failed")
}

push :: proc(t: ^testing.T, ev: ^sdl.Event) {
	testing.expect(t, sdl.PushEvent(ev), "SDL_PushEvent failed")
}

// click presses the left button in the middle of a title as one view shows it.
click :: proc(t: ^testing.T, h: ^Harness, view: View_Id, id: dagda.Object_Id) {
	element, found := view_element(&h.app, view, id)
	if !testing.expect(t, found, "the view does not show that title") {
		return
	}
	ev: sdl.Event
	ev.type = .MOUSE_BUTTON_DOWN
	ev.button.windowID = sdl.GetWindowID(h.app.window)
	ev.button.button = sdl.BUTTON_LEFT
	ev.button.down = true
	ev.button.clicks = 1
	ev.button.x = element.bounds.x + element.bounds.width * 0.5
	ev.button.y = element.bounds.y + element.bounds.height * 0.5
	push(t, &ev)
	pump(t, h)
}

type :: proc(t: ^testing.T, h: ^Harness, text: cstring) {
	ev: sdl.Event
	ev.type = .TEXT_INPUT
	ev.text.windowID = sdl.GetWindowID(h.app.window)
	ev.text.text = text
	push(t, &ev)
	pump(t, h)
}

compose :: proc(t: ^testing.T, h: ^Harness, text: cstring, start, length: i32) {
	ev: sdl.Event
	ev.type = .TEXT_EDITING
	ev.edit.windowID = sdl.GetWindowID(h.app.window)
	ev.edit.text = text
	ev.edit.start = start
	ev.edit.length = length
	push(t, &ev)
	pump(t, h)
}

key :: proc(t: ^testing.T, h: ^Harness, code: sdl.Keycode, mod: sdl.Keymod = {}) {
	ev: sdl.Event
	ev.type = .KEY_DOWN
	ev.key.windowID = sdl.GetWindowID(h.app.window)
	ev.key.key = code
	ev.key.mod = mod
	ev.key.down = true
	push(t, &ev)
	ev.type = .KEY_UP
	ev.key.down = false
	push(t, &ev)
	pump(t, h)
}

// shown is the committed text a view hands to the painter for a title.
shown :: proc(t: ^testing.T, h: ^Harness, view: View_Id, id: dagda.Object_Id) -> string {
	layout, found := title_layout(&h.app, view, id)
	testing.expect(t, found, "the view does not show that title")
	testing.expect_value(t, layout.preedit, "")
	testing.expect_value(t, layout.after, "")
	return layout.before
}

committed :: proc(t: ^testing.T, h: ^Harness, id: dagda.Object_Id) -> deck.Title_Snapshot {
	snap, err := deck.snapshot(&h.doc, id)
	testing.expect_value(t, err, deck.Error.None)
	return snap
}

// expect_title checks the deck's committed text and revision for a
// title and that the outline shows exactly that text.
expect_title :: proc(t: ^testing.T, h: ^Harness, id: dagda.Object_Id, text: string, revision: dagda.Revision, loc := #caller_location) {
	snap := committed(t, h, id)
	testing.expect_value(t, snap.text, text, loc)
	testing.expect_value(t, snap.revision, revision, loc)
	testing.expect_value(t, shown(t, h, .Outline, id), text, loc)
}

// expect_canvas checks which title the canvas shows and with what text.
expect_canvas :: proc(t: ^testing.T, h: ^Harness, id: dagda.Object_Id, text: string, loc := #caller_location) {
	testing.expect_value(t, len(h.app.canvas.frame.elements), 1, loc)
	testing.expect_value(t, h.app.canvas.frame.elements[0].info.id, id, loc)
	testing.expect_value(t, shown(t, h, .Canvas, id), text, loc)
}

@(test)
test_edit_one_title_from_outline_and_canvas :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]

	// The window opens on slide A with nothing focused.
	testing.expect_value(t, h.app.selected, h.slides[0])
	testing.expect_value(t, h.app.focus, View_Id.None)
	expect_title(t, &h, a, FIRST, 0)
	expect_title(t, &h, b, SECOND, 0)
	expect_canvas(t, &h, a, FIRST)
	capture(t, &h, "opened")

	// Select slide B from the outline. Both views now resolve to the
	// deck's ID and role for B's title.
	click(t, &h, .Outline, b)
	testing.expect_value(t, h.app.selected, h.slides[1])
	testing.expect_value(t, h.app.focus, View_Id.Outline)
	expect_canvas(t, &h, b, SECOND)
	found, find_err := deck.find_title(&h.doc, h.slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	outline_b, in_outline := view_element(&h.app, .Outline, found.object.id)
	canvas_b, on_canvas := view_element(&h.app, .Canvas, found.object.id)
	testing.expect(t, in_outline && on_canvas)
	testing.expect_value(t, outline_b.info, found.object)
	testing.expect_value(t, canvas_b.info, found.object)
	testing.expect_value(t, outline_b.info.role, deck.ROLE_TITLE)
	_, a_on_canvas := view_element(&h.app, .Canvas, a)
	testing.expect(t, !a_on_canvas, "the canvas still shows slide A's title")

	// Edit B from the outline: the canvas shows the committed text.
	type(t, &h, " for Q4")
	expect_title(t, &h, b, "Next steps for Q4", 1)
	expect_canvas(t, &h, b, "Next steps for Q4")
	testing.expect_value(t, h.app.session.caret, len("Next steps for Q4"))
	capture(t, &h, "edited-from-outline")

	// Edit B from the canvas: the outline shows the committed text.
	click(t, &h, .Canvas, b)
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	testing.expect_value(t, h.app.selected, h.slides[1])
	key(t, &h, sdl.K_BACKSPACE)
	expect_title(t, &h, b, "Next steps for Q", 2)
	expect_canvas(t, &h, b, "Next steps for Q")
	type(t, &h, "1")
	expect_title(t, &h, b, "Next steps for Q1", 3)
	expect_canvas(t, &h, b, "Next steps for Q1")
	capture(t, &h, "edited-from-canvas")

	// Undo one edit with the keyboard. The deck restores the text and
	// both views follow it.
	key(t, &h, sdl.K_Z, sdl.KMOD_LCTRL)
	expect_title(t, &h, b, "Next steps for Q", 4)
	expect_canvas(t, &h, b, "Next steps for Q")
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	capture(t, &h, "after-undo")

	// Slide A was never touched.
	click(t, &h, .Outline, a)
	testing.expect_value(t, h.app.selected, h.slides[0])
	expect_title(t, &h, a, FIRST, 0)
	expect_canvas(t, &h, a, FIRST)
	expect_title(t, &h, b, "Next steps for Q", 4)
	// The window made every change as the desktop author, by hand.
	testing.expect_value(t, deck.history_len(&h.doc), 2)
	for i in 0 ..< deck.history_len(&h.doc) {
		change, _ := deck.history_at(&h.doc, i)
		testing.expect_value(t, change.actor, deck.Actor{author = DESKTOP_AUTHOR, origin = .Human})
		testing.expect_value(t, change.object, b)
	}
	capture(t, &h, "back-on-slide-a")
}

@(test)
test_caret_selection_and_composition_stay_in_the_view :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a := h.titles[0]
	click(t, &h, .Canvas, a)
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	testing.expect_value(t, h.app.session.caret, len(FIRST))

	// Moving the caret and selecting change nothing in the deck.
	for _ in 0 ..< len("results") {
		key(t, &h, sdl.K_LEFT, sdl.KMOD_LSHIFT)
	}
	start_sel, end_sel := dagda.selection_bounds(&h.app.session)
	testing.expect_value(t, start_sel, len("Quarterly "))
	testing.expect_value(t, end_sel, len(FIRST))
	expect_title(t, &h, a, FIRST, 0)
	testing.expect_value(t, h.doc.revision, dagda.Revision(0))

	// A composition replaces the selection on screen only.
	compose(t, &h, "résumé", 6, 0)
	testing.expect(t, dagda.is_composing(&h.app.session))
	layout, _ := title_layout(&h.app, .Canvas, a)
	testing.expect_value(t, layout.before, "Quarterly ")
	testing.expect_value(t, layout.preedit, "résumé")
	testing.expect_value(t, layout.after, "")
	testing.expect(t, layout.caret_x > layout.preedit_x)
	// The outline is not being edited, so it keeps showing committed text.
	testing.expect_value(t, shown(t, &h, .Outline, a), FIRST)
	testing.expect_value(t, committed(t, &h, a).text, FIRST)
	testing.expect_value(t, h.doc.revision, dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&h.doc), 0)
	capture(t, &h, "composing")

	// Keys that would edit committed text are ignored while composing.
	key(t, &h, sdl.K_BACKSPACE)
	key(t, &h, sdl.K_Z, sdl.KMOD_LCTRL)
	testing.expect_value(t, committed(t, &h, a).text, FIRST)

	// Escape discards the composition and keeps the selection and focus.
	key(t, &h, sdl.K_ESCAPE)
	testing.expect(t, !dagda.is_composing(&h.app.session))
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	testing.expect(t, dagda.has_selection(&h.app.session))
	expect_title(t, &h, a, FIRST, 0)
	expect_canvas(t, &h, a, FIRST)

	// Committing a composition is one deck commit over the selection.
	compose(t, &h, "résumé", 6, 0)
	type(t, &h, "résumé")
	testing.expect(t, !dagda.is_composing(&h.app.session))
	expect_title(t, &h, a, "Quarterly résumé", 1)
	expect_canvas(t, &h, a, "Quarterly résumé")
	testing.expect_value(t, deck.history_len(&h.doc), 1)
	testing.expect_value(t, h.app.session.caret, len("Quarterly résumé"))

	// Home, then Delete removes one whole character from the front.
	key(t, &h, sdl.K_HOME)
	key(t, &h, sdl.K_DELETE)
	expect_title(t, &h, a, "uarterly résumé", 2)
	testing.expect_value(t, h.app.session.caret, 0)
	// With nothing focused, typing goes nowhere.
	key(t, &h, sdl.K_ESCAPE)
	testing.expect_value(t, h.app.focus, View_Id.None)
	type(t, &h, "ignored")
	expect_title(t, &h, a, "uarterly résumé", 2)
}

@(test)
test_views_follow_changes_made_elsewhere :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]
	click(t, &h, .Canvas, a)
	type(t, &h, "!")
	expect_title(t, &h, a, "Quarterly results!", 1)

	// Another participant shortens the title under the caret and
	// renames the other slide. Nothing here went through the window.
	res := deck.commit(&h.doc, deck.target_of(committed(t, &h, a)), "Q3", REMOTE)
	testing.expect_value(t, res.err, deck.Error.None)
	res = deck.commit(&h.doc, deck.target_of(committed(t, &h, b)), "Roadmap", REMOTE)
	testing.expect_value(t, res.err, deck.Error.None)
	pump(t, &h)
	expect_title(t, &h, a, "Q3", 2)
	expect_canvas(t, &h, a, "Q3")
	expect_title(t, &h, b, "Roadmap", 1)
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	testing.expect_value(t, h.app.session.caret, len("Q3"))

	// The person's undo would overwrite that change, so the deck
	// refuses it and the views keep the other participant's text.
	key(t, &h, sdl.K_Z, sdl.KMOD_LCTRL)
	expect_title(t, &h, a, "Q3", 2)
	expect_canvas(t, &h, a, "Q3")

	// Typing carries on against the new revision.
	type(t, &h, " results")
	expect_title(t, &h, a, "Q3 results", 3)
	expect_canvas(t, &h, a, "Q3 results")

	// Reordering the slides reorders the outline and nothing else.
	testing.expect_value(t, deck.move_slide(&h.doc, h.slides[1], 0, REMOTE), deck.Error.None)
	pump(t, &h)
	testing.expect_value(t, h.app.outline.frame.elements[0].info.id, b)
	testing.expect_value(t, h.app.outline.frame.elements[1].info.id, a)
	testing.expect_value(t, h.app.selected, h.slides[0])
	expect_canvas(t, &h, a, "Q3 results")
}
