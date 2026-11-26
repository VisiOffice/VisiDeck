package main

import "core:fmt"
import "core:os"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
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

// slides and titles are the deck's order as it was when the window
// opened: the first count entries, the rest zero.
Harness :: struct {
	doc:    deck.Deck,
	app:    App,
	count:  int,
	slides: [deck.MAX_SLIDES]deck.Slide_Id,
	titles: [deck.MAX_SLIDES]dagda.Object_Id,
	shots:  int,
}

start :: proc(t: ^testing.T, h: ^Harness, titles := [deck.SLIDE_COUNT]string{FIRST, SECOND}) -> bool {
	testing.expect_value(t, deck.init(&h.doc, titles), deck.Error.None)
	return open_window(t, h)
}

// start_document opens the window on a saved document.
start_document :: proc(t: ^testing.T, h: ^Harness, document: []u8) -> bool {
	if !testing.expect_value(t, deck.load(&h.doc, document), deck.Codec_Error.None) {
		return false
	}
	return open_window(t, h)
}

open_window :: proc(t: ^testing.T, h: ^Harness) -> bool {
	if !testing.expect(t, app_init(&h.app, &h.doc, 1180, 540), "the window did not open") {
		deck.destroy(&h.doc)
		return false
	}
	h.slides, h.count = deck.slide_order(&h.doc)
	for slide, i in h.slides[:h.count] {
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

// click_after_text presses the left button just right of a title's
// last glyph as one view shows it, which is where a person clicks to
// carry on typing at the end.
click_after_text :: proc(t: ^testing.T, h: ^Harness, view: View_Id, id: dagda.Object_Id) {
	element, found := view_element(&h.app, view, id)
	if !testing.expect(t, found, "the view does not show that title") {
		return
	}
	click_x(t, h, view, id, min(caret_x(t, h, view, id, len(element.text)) + 8, element.bounds.x + element.bounds.width - 1))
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
	click_after_text(t, &h, .Outline, b)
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
	click_after_text(t, &h, .Canvas, b)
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
	click_after_text(t, &h, .Outline, a)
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
	click_after_text(t, &h, .Canvas, a)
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
	click_after_text(t, &h, .Canvas, a)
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

// --- Click to place the caret ---

// caret_x is where a view draws the caret for a byte offset into a
// title, in window coordinates, measured the way the painter does.
caret_x :: proc(t: ^testing.T, h: ^Harness, view: View_Id, id: dagda.Object_Id, offset: int) -> f32 {
	layout, found := title_layout(&h.app, view, id)
	testing.expect(t, found, "the view does not show that title")
	return layout.text_x + sdlhost.font_measure_width(&h.app.font, layout.before[:offset], layout.px)
}

// click_x presses the left button at a window x on a title's row or box.
click_x :: proc(t: ^testing.T, h: ^Harness, view: View_Id, id: dagda.Object_Id, x: f32) {
	element, found := view_element(&h.app, view, id)
	if !testing.expect(t, found, "the view does not show that title") {
		return
	}
	testing.expect(t, x >= element.bounds.x && x < element.bounds.x + element.bounds.width, "the click would miss the title")
	ev: sdl.Event
	ev.type = .MOUSE_BUTTON_DOWN
	ev.button.windowID = sdl.GetWindowID(h.app.window)
	ev.button.button = sdl.BUTTON_LEFT
	ev.button.down = true
	ev.button.clicks = 1
	ev.button.x = x
	ev.button.y = element.bounds.y + element.bounds.height * 0.5
	push(t, &ev)
	pump(t, h)
}

// click_between clicks part of the way from the caret position at
// one byte offset to the caret position at another: 0 is exactly on
// the first, 1 exactly on the second.
click_between :: proc(t: ^testing.T, h: ^Harness, view: View_Id, id: dagda.Object_Id, from, to: int, part: f32) {
	x0 := caret_x(t, h, view, id, from)
	x1 := caret_x(t, h, view, id, to)
	click_x(t, h, view, id, x0 + (x1 - x0) * part)
}

expect_caret :: proc(t: ^testing.T, h: ^Harness, offset: int, loc := #caller_location) {
	testing.expect_value(t, h.app.session.caret, offset, loc)
	testing.expect_value(t, h.app.session.anchor, offset, loc)
}

@(test)
test_click_places_caret_in_outline_title :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]

	// Slide A is selected and nothing is focused. One click between
	// "Next" and " steps" in slide B's outline title selects B, focuses
	// the outline and puts the caret there.
	click_between(t, &h, .Outline, b, len("Nex"), len("Next"), 0.9)
	testing.expect_value(t, h.app.selected, h.slides[1])
	testing.expect_value(t, h.app.focus, View_Id.Outline)
	expect_caret(t, &h, len("Next"))
	type(t, &h, " three")
	expect_title(t, &h, b, "Next three steps", 1)
	expect_canvas(t, &h, b, "Next three steps")
	expect_caret(t, &h, len("Next three"))

	// A second click in the same, already focused title moves the
	// caret, and typing follows it. A click nearer the left edge of a
	// character lands before it.
	click_between(t, &h, .Outline, b, len("Next three "), len("Next three s"), 0.2)
	testing.expect_value(t, h.app.focus, View_Id.Outline)
	expect_caret(t, &h, len("Next three "))
	type(t, &h, "small ")
	expect_title(t, &h, b, "Next three small steps", 2)
	expect_canvas(t, &h, b, "Next three small steps")

	// Left of the first glyph and right of the last give the two ends.
	row, _ := view_element(&h.app, .Outline, b)
	click_x(t, &h, .Outline, b, row.bounds.x + 2)
	expect_caret(t, &h, 0)
	click_x(t, &h, .Outline, b, row.bounds.x + row.bounds.width - 2)
	expect_caret(t, &h, len("Next three small steps"))
	type(t, &h, "!")
	expect_title(t, &h, b, "Next three small steps!", 3)
	expect_canvas(t, &h, b, "Next three small steps!")

	// Placing a caret never changes the deck, and slide A was not touched.
	testing.expect_value(t, deck.history_len(&h.doc), 3)
	expect_title(t, &h, a, FIRST, 0)
	capture(t, &h, "caret-outline")
}

@(test)
test_click_places_caret_on_resized_canvas :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]
	click_after_text(t, &h, .Outline, b)
	scale_before := h.app.canvas.frame.transform.scale

	// Resize so the canvas is letterboxed at a different scale.
	testing.expect(t, sdl.SetWindowSize(h.app.window, 940, 700))
	_ = sdl.SyncWindow(h.app.window)
	resized: sdl.Event
	resized.type = .WINDOW_RESIZED
	resized.window.windowID = sdl.GetWindowID(h.app.window)
	push(t, &resized)
	pump(t, &h)
	transform := h.app.canvas.frame.transform
	testing.expect_value(t, h.app.canvas.size, dagda.Size{width = 640, height = 700})
	testing.expect(t, transform.scale != scale_before && transform.scale < 1, "the canvas did not rescale")
	testing.expect(t, transform.offset.y > 0, "the canvas is not letterboxed")
	testing.expect_value(t, h.app.canvas.origin.x, OUTLINE_WIDTH)

	// The headline is drawn inside the canvas pane, to the right of
	// the outline, at the scaled size.
	layout, _ := title_layout(&h.app, .Canvas, b)
	testing.expect_value(t, layout.px, HEADLINE_TEXT_PX * transform.scale)
	testing.expect_value(t, layout.text_x, OUTLINE_WIDTH + transform.offset.x + (HEADLINE_BOUNDS.x + HEADLINE_TEXT_INSET) * transform.scale)

	// First focus of the canvas, by a click between "Next" and " steps".
	target := caret_x(t, &h, .Canvas, b, len("Next"))
	testing.expect(t, target > OUTLINE_WIDTH)
	click_x(t, &h, .Canvas, b, target + 1)
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	expect_caret(t, &h, len("Next"))
	type(t, &h, " two")
	expect_title(t, &h, b, "Next two steps", 1)
	expect_canvas(t, &h, b, "Next two steps")

	// The same x without the pane's offset is a different place: it
	// falls in the outline, not on the canvas headline.
	testing.expect(t, pane_contains(&h.app.outline, {x = target - OUTLINE_WIDTH, y = layout.box.y + 1}))

	// A second click in the focused headline, most of the way across
	// the "w", lands after it.
	click_between(t, &h, .Canvas, b, len("Next t"), len("Next tw"), 0.8)
	expect_caret(t, &h, len("Next tw"))
	type(t, &h, "enty-tw")
	expect_title(t, &h, b, "Next twenty-two steps", 2)
	expect_canvas(t, &h, b, "Next twenty-two steps")

	// Both ends, from inside the headline box.
	click_x(t, &h, .Canvas, b, layout.box.x + 1)
	expect_caret(t, &h, 0)
	click_x(t, &h, .Canvas, b, layout.box.x + layout.box.width - 1)
	expect_caret(t, &h, len("Next twenty-two steps"))

	expect_title(t, &h, a, FIRST, 0)
	capture(t, &h, "caret-canvas-resized")
}

@(test)
test_click_cannot_split_a_combining_sequence :: proc(t: ^testing.T) {
	// "e" followed by U+0301 COMBINING ACUTE ACCENT is one character
	// to a person and three bytes to the deck.
	ACCENTED :: "Cafe\u0301 menu"
	h: Harness
	if !start(t, &h, {FIRST, ACCENTED}) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]
	before_e := len("Caf")
	after_accent := len("Cafe\u0301")
	testing.expect_value(t, after_accent - before_e, 3)

	// Sweep clicks across the "é" in both views, half a pixel at a
	// time. No click may leave the caret inside the sequence.
	for view in ([]View_Id{.Outline, .Canvas}) {
		from := caret_x(t, &h, view, b, before_e) - 3
		to := caret_x(t, &h, view, b, after_accent) + 3
		for x := from; x <= to; x += 0.5 {
			click_x(t, &h, view, b, x)
			offset := h.app.session.caret
			testing.expect_value(t, h.app.session.anchor, offset)
			testing.expect(t, offset == len("Ca") || offset == before_e || offset == after_accent || offset == len(ACCENTED) - len("menu"), "the caret left the grapheme boundaries around the accent")
		}
	}
	expect_title(t, &h, b, ACCENTED, 0)

	// Through the event queue: a click on the left part of the "é"
	// goes before it, a click on the right part goes after the accent.
	click_between(t, &h, .Canvas, b, before_e, after_accent, 0.3)
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	expect_caret(t, &h, before_e)
	click_between(t, &h, .Canvas, b, before_e, after_accent, 0.7)
	expect_caret(t, &h, after_accent)
	type(t, &h, "s")
	expect_title(t, &h, b, "Cafe\u0301s menu", 1)
	expect_canvas(t, &h, b, "Cafe\u0301s menu")

	// The same in the outline, typing before the whole character.
	click_between(t, &h, .Outline, b, before_e, after_accent, 0.3)
	testing.expect_value(t, h.app.focus, View_Id.Outline)
	expect_caret(t, &h, before_e)
	type(t, &h, "f")
	expect_title(t, &h, b, "Caffe\u0301s menu", 2)
	expect_canvas(t, &h, b, "Caffe\u0301s menu")

	// Slide A's text and revision are untouched.
	expect_title(t, &h, a, FIRST, 0)
	testing.expect_value(t, deck.history_len(&h.doc), 2)
	capture(t, &h, "caret-combining")
}

@(test)
test_click_during_composition :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]
	click_between(t, &h, .Canvas, a, len("Quarterly"), len("Quarterly "), 0.1)
	expect_caret(t, &h, len("Quarterly"))
	compose(t, &h, "é", 1, 0)
	testing.expect(t, dagda.is_composing(&h.app.session))

	// A click elsewhere in the title being composed changes nothing:
	// the composition, the caret under it and the focus all stay.
	headline, _ := view_element(&h.app, .Canvas, a)
	click_x(t, &h, .Canvas, a, headline.bounds.x + 2)
	testing.expect(t, dagda.is_composing(&h.app.session))
	testing.expect_value(t, h.app.session.preedit, "é")
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	expect_caret(t, &h, len("Quarterly"))
	// Committing it lands where the composition began, not at the click.
	type(t, &h, "é")
	expect_title(t, &h, a, "Quarterlyé results", 1)

	// A click that moves focus to another view cancels the
	// composition, as before, and then places the caret.
	compose(t, &h, "x", 1, 0)
	click_between(t, &h, .Outline, a, len("Q"), len("Qu"), 0.1)
	testing.expect(t, !dagda.is_composing(&h.app.session))
	testing.expect_value(t, h.app.focus, View_Id.Outline)
	expect_caret(t, &h, len("Q"))
	expect_title(t, &h, a, "Quarterlyé results", 1)

	// So does a click that selects another slide.
	compose(t, &h, "y", 1, 0)
	click_between(t, &h, .Outline, b, len("Next"), len("Next "), 0.9)
	testing.expect(t, !dagda.is_composing(&h.app.session))
	testing.expect_value(t, h.app.selected, h.slides[1])
	expect_caret(t, &h, len("Next "))
	expect_title(t, &h, a, "Quarterlyé results", 1)
	expect_title(t, &h, b, SECOND, 0)
	testing.expect_value(t, deck.history_len(&h.doc), 1)
}

count_event :: proc(user_data: rawptr, event: deck.Event) {
	(^int)(user_data)^ += 1
}

@(test)
test_caret_clicks_leave_the_deck_alone :: proc(t: ^testing.T) {
	h: Harness
	if !start(t, &h) {
		return
	}
	defer stop(&h)
	a, b := h.titles[0], h.titles[1]
	events := 0
	testing.expect(t, deck.add_observer(&h.doc, count_event, &events))
	defer deck.remove_observer(&h.doc, count_event, &events)

	// First focus, a repeated click, another slide, the other view.
	click_between(t, &h, .Outline, a, len("Quart"), len("Quarte"), 0.2)
	expect_caret(t, &h, len("Quart"))
	click_between(t, &h, .Outline, a, len("Quarterly r"), len("Quarterly re"), 0.8)
	expect_caret(t, &h, len("Quarterly re"))
	click_between(t, &h, .Outline, b, len("N"), len("Ne"), 0.2)
	expect_caret(t, &h, len("N"))
	click_between(t, &h, .Canvas, b, len("Next st"), len("Next ste"), 0.8)
	expect_caret(t, &h, len("Next ste"))
	click_after_text(t, &h, .Canvas, b)
	expect_caret(t, &h, len(SECOND))

	testing.expect_value(t, events, 0)
	testing.expect_value(t, h.doc.revision, dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&h.doc), 0)
	expect_title(t, &h, a, FIRST, 0)
	expect_title(t, &h, b, SECOND, 0)
}

// The document tests/add_slide_scenario saves: slides 5, 3, 1, 7 with
// titles 6, 4, 2, 8.
FOUR_SLIDES := #load("../tests/fixtures/four-slides-v1.visideck")

// A deck that has grown to four slides: the outline has a row for each,
// the fourth can be selected, and typing in its headline changes that
// slide's title and no other.
@(test)
test_four_slide_deck_edits_the_fourth_headline :: proc(t: ^testing.T) {
	h: Harness
	if !start_document(t, &h, FOUR_SLIDES) {
		return
	}
	defer stop(&h)
	testing.expect_value(t, h.count, 4)
	testing.expect_value(t, h.slides, [deck.MAX_SLIDES]deck.Slide_Id{5, 3, 1, 7})
	testing.expect_value(t, h.titles, [deck.MAX_SLIDES]dagda.Object_Id{6, 4, 2, 8})
	texts := [4]string{"Troisième — café", "Renamed with a target from before the adds", "Quarterly results", "Fourth slide"}
	// A loaded deck's titles all start at the revision the load made.
	loaded := committed(t, &h, 8).revision

	// One outline row per slide, in order, each below the one before,
	// and the first slide on the canvas.
	testing.expect_value(t, len(h.app.outline.frame.elements), 4)
	testing.expect_value(t, h.app.outline_count, 4)
	below := f32(-1)
	for id, i in h.titles[:h.count] {
		testing.expect_value(t, h.app.outline.frame.elements[i].info.id, id)
		row, found := view_element(&h.app, .Outline, id)
		testing.expect(t, found)
		testing.expect(t, row.bounds.y > below, "outline rows overlap or are out of order")
		testing.expect(t, row.bounds.y + row.bounds.height <= 540, "an outline row is off the window")
		below = row.bounds.y
		expect_title(t, &h, id, texts[i], loaded)
	}
	testing.expect_value(t, h.app.selected, deck.Slide_Id(5))
	expect_canvas(t, &h, 6, texts[0])
	capture(t, &h, "four-slides-opened")

	// Select the fourth row.
	click_after_text(t, &h, .Outline, 8)
	testing.expect_value(t, h.app.selected, deck.Slide_Id(7))
	testing.expect_value(t, h.app.focus, View_Id.Outline)
	expect_canvas(t, &h, 8, "Fourth slide")

	// Edit its headline.
	click_after_text(t, &h, .Canvas, 8)
	testing.expect_value(t, h.app.focus, View_Id.Canvas)
	type(t, &h, ", edited")
	expect_title(t, &h, 8, "Fourth slide, edited", loaded + 1)
	expect_canvas(t, &h, 8, "Fourth slide, edited")
	capture(t, &h, "four-slides-fourth-edited")

	// Title 8 changed. The other three hold what they held.
	for id, i in h.titles[:3] {
		expect_title(t, &h, id, texts[i], loaded)
	}
	testing.expect_value(t, deck.history_len(&h.doc), 1)
	change, _ := deck.history_at(&h.doc, 0)
	testing.expect_value(t, change.object, dagda.Object_Id(8))

	// The harness kept the order as it was when the window opened; a
	// reorder now does not reach into that copy, and the outline, which
	// takes a new copy each layout, follows it.
	testing.expect_value(t, deck.move_slide(&h.doc, 7, 0, REMOTE), deck.Error.None)
	pump(t, &h)
	testing.expect_value(t, h.slides, [deck.MAX_SLIDES]deck.Slide_Id{5, 3, 1, 7})
	testing.expect_value(t, h.app.outline.frame.elements[0].info.id, dagda.Object_Id(8))
	testing.expect_value(t, len(h.app.outline.frame.elements), 4)
	expect_canvas(t, &h, 8, "Fourth slide, edited")
}
