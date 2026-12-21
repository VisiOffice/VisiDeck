#+test
package main

import "core:math"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Presented is what the presentation shows, read from the window's frame
// the way the host gets it.
Presented :: struct {
	editor:        bool,
	title:         string,
	body:          string,
	end:           string,
	has_controls:  bool,
	position:      string,
	position_kind: dagda.Element_Kind,
	previous:      dagda.Element_Kind,
	next:          dagda.Element_Kind,
	exit:          dagda.Element_Kind,
}

presented :: proc(t: ^testing.T, w: ^Window, loc := #caller_location) -> (p: Presented) {
	canvas := window_canvas(w)
	viewport := w.presenting ? PRESENT_CANVAS_SIZE : DEFAULT_WINDOW_SIZE
	if w.presenting {
		testing.expect_value(t, canvas.size, PRESENT_CANVAS_SIZE, loc = loc)
	}
	resolved, ok := dagda.resolve_canvas(canvas, viewport)
	testing.expect(t, ok, "element IDs must be unique within the window", loc = loc)
	dagda.frame_destroy(&resolved)
	body_count := 0
	control_count := 0
	for el in canvas.elements {
		switch el.info.role {
		case deck.ROLE_TITLE, ROLE_HEADLINE, ROLE_POSITION, ROLE_SAVE_STATUS, ROLE_STATUS_NOTES, deck.ROLE_NOTES, ROLE_NOTES_PLACEHOLDER:
			p.editor = true
		case ROLE_PRESENT_SLIDE:
			testing.expect_value(t, el.bounds, PRESENT_SHEET, loc = loc)
		case ROLE_PRESENT_TITLE:
			p.title = el.text
		case ROLE_PRESENT_BODY:
			body_count += 1
			testing.expect_value(t, el.kind, dagda.Element_Kind.Label, loc = loc)
			p.body = el.text
		case ROLE_PRESENT_END:
			testing.expect_value(t, el.kind, dagda.Element_Kind.Label, loc = loc)
			p.end = el.text
		case ROLE_PRESENT_POSITION:
			p.position = el.text
			p.position_kind = el.kind
			control_count += 1
		case ROLE_PRESENT_PREVIOUS:
			p.previous = el.kind
			control_count += 1
		case ROLE_PRESENT_NEXT:
			p.next = el.kind
			control_count += 1
		case ROLE_PRESENT_EXIT:
			p.exit = el.kind
			control_count += 1
		}
		for id in w.toolbar_ids {
			if el.info.id == id {
				p.editor = true
			}
		}
		if w.presenting {
			testing.expectf(
				t,
				el.bounds.x >= 0 && el.bounds.y >= 0 &&
				el.bounds.x + el.bounds.width <= PRESENT_CANVAS_SIZE.width &&
				el.bounds.y + el.bounds.height <= PRESENT_CANVAS_SIZE.height,
				"%v is outside the 16:9 presentation canvas",
				el.info,
				loc = loc,
			)
		} else {
			testing.expectf(
				t,
				el.bounds.y >= MENU_BAR_HEIGHT && el.bounds.y + el.bounds.height <= DEFAULT_WINDOW_SIZE.height,
				"%v is outside the content area",
				el.info,
				loc = loc,
			)
		}
	}
	if w.presenting {
		testing.expect_value(t, body_count, w.present.at_end ? 0 : 1, loc = loc)
		testing.expect(t, control_count == 0 || control_count == 4, "all four controls appear or hide together", loc = loc)
		p.has_controls = control_count == 4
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

// Present starts on the selected slide, keeps its own place while it
// runs, shows the corner bar in one text size when windowed, advances to
// the end screen past the last slide, and Exit is back in the editor on
// the slide it ended on. None of it touches the deck's revision or undo history.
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

	// The toolbar's Present button. Without fullscreen, controls stay visible
	// and all four share .Button (one text size).
	testing.expect(t, presented(t, w).editor)
	changed, handled := menu_action(w, w.toolbar_ids[TOOLBAR_PRESENT], .Local)
	testing.expect(t, changed && handled && w.presenting)
	p := presented(t, w)
	testing.expect(t, !p.editor)
	testing.expect_value(
		t,
		p,
		Presented{
			title = "Third",
			body = "three",
			has_controls = true,
			position = "3 of 6",
			position_kind = .Button,
			previous = .Button,
			next = .Button,
			exit = .Button,
		},
	)
	unchanged(t, &f, revision, depth)

	// While presenting, the menus are hidden, and nothing
	// else can be done to the deck from them or with Ctrl+Z.
	for command in Command {
		item := w.menus.bar_items[int(command)]
		testing.expect(t, !item.enabled)
	}
	testing.expect(t, window_app(w).menus_hidden^)
	for row in w.menus.rows {
		for item in row.items {
			testing.expect(t, !item.enabled)
		}
	}
	testing.expect(t, !window_undo(w))
	unchanged(t, &f, revision, depth)

	// Next through to the last slide; clicking Position changes nothing.
	want := [6]Presented {
		{title = FIRST, body = "one", has_controls = true, position = "1 of 6", position_kind = .Button, previous = .Button, next = .Button, exit = .Button},
		{title = SECOND, body = "two\nlines", has_controls = true, position = "2 of 6", position_kind = .Button, previous = .Button, next = .Button, exit = .Button},
		{title = "Third", body = "three", has_controls = true, position = "3 of 6", position_kind = .Button, previous = .Button, next = .Button, exit = .Button},
		{title = "Fourth", body = "four", has_controls = true, position = "4 of 6", position_kind = .Button, previous = .Button, next = .Button, exit = .Button},
		{title = "Fifth", body = LONG_BODY, has_controls = true, position = "5 of 6", position_kind = .Button, previous = .Button, next = .Button, exit = .Button},
		{title = "Sixth", body = "six", has_controls = true, position = "6 of 6", position_kind = .Button, previous = .Button, next = .Button, exit = .Button},
	}
	controls := w.present.control_ids
	changed, handled = menu_action(w, w.present.position_id, .Local)
	testing.expect(t, !changed && handled)
	for i in 3 ..< 6 {
		changed, handled = menu_action(w, controls[.Next], .Local)
		testing.expect(t, changed && handled)
		testing.expect_value(t, presented(t, w), want[i])
		testing.expect_value(t, w.selected, order[2])
	}

	// Next from the last slide shows the end screen; Previous returns to slide 6.
	changed, handled = menu_action(w, controls[.Next], .Local)
	testing.expect(t, changed && handled && w.present.at_end)
	testing.expect_value(
		t,
		presented(t, w),
		Presented{
			end = END_OF_SHOW_LABEL,
			has_controls = true,
			position = END_POSITION_LABEL,
			position_kind = .Button,
			previous = .Button,
			next = .Button,
			exit = .Button,
		},
	)
	changed, handled = menu_action(w, controls[.Previous], .Local)
	testing.expect(t, changed && handled && !w.present.at_end)
	testing.expect_value(t, presented(t, w), want[5])

	// A driver cannot move the person's presentation.
	changed, handled = menu_action(w, controls[.Previous], .Driver)
	testing.expect(t, !changed && handled)
	changed, _ = menu_action(w, w.present_id, .Driver)
	testing.expect(t, !changed && w.presenting)
	testing.expect_value(t, presented(t, w), want[5])
	unchanged(t, &f, revision, depth)

	// Exit: the editor, on the slide the presentation ended on.
	changed, handled = menu_action(w, controls[.Exit], .Local)
	testing.expect(t, changed && handled && !w.presenting)
	testing.expect_value(t, w.selected, order[5])
	p = presented(t, w)
	testing.expect(t, p.editor && p.title == "")
	title, _ := deck.find_title(&f.doc, order[5], deck.ROLE_TITLE)
	expect_text(t, &f, headline_id(w, title.object.id), "Sixth")
	w.selected = order[2]
	testing.expect_value(t, w.menus.bar_items[int(Command.Present)].text, PRESENT_LABEL)
	unchanged(t, &f, revision, depth)

	// With slide 3 selected in the editor again, View > Present starts
	// there. Previous stops at the first slide, and Exit selects it.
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
	testing.expect_value(t, w.selected, order[0])
	unchanged(t, &f, revision, depth)
}

// The presentation keys: from slide 3 of 6, Space and Page Down go on,
// Page Up goes back, Home and End go to the ends, forward from the last
// slide shows the end screen, back returns to it, and Escape leaves the
// editor on the slide shown. Modified and repeated keys are not taken.
// None of it changes the deck's revision or history.
@(test)
test_present_keys :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[2]
	revision, depth := f.doc.revision, deck.history_len(&f.doc)
	testing.expect(t, !present_key(w, .Space, {}, false))
	testing.expect(t, present_enter(w, order[2]))
	steps := [?]struct {
		key:     sdlhost.Key,
		mods:    sdlhost.Key_Mods,
		repeat:  bool,
		changed: bool,
		at:      int,
		at_end:  bool,
	} {
		{.Space, {}, false, true, 3, false},
		{.PageUp, {}, false, true, 2, false},
		{.PageDown, {}, false, true, 3, false},
		{.Space, {.Shift}, false, false, 3, false},
		{.Right, {}, true, false, 3, false},
		{.End, {}, false, true, 5, false},
		{.End, {}, false, false, 5, false},
		{.Space, {}, false, true, 5, true},
		{.Left, {}, false, true, 5, false},
		{.Home, {}, false, true, 0, false},
		{.PageUp, {}, false, false, 0, false},
		{.End, {}, false, true, 5, false},
		{.Home, {}, false, true, 0, false},
		{.PageDown, {}, false, true, 1, false},
		{.Space, {}, false, true, 2, false},
		{.Space, {}, false, true, 3, false},
	}
	for step, i in steps {
		testing.expectf(t, present_key(w, step.key, step.mods, step.repeat) == step.changed, "step %d", i)
		testing.expectf(t, w.present.slide == order[step.at], "step %d: wanted slide %d", i, step.at + 1)
		testing.expectf(t, w.present.at_end == step.at_end, "step %d: wanted at_end=%v", i, step.at_end)
		testing.expect_value(t, w.selected, order[2])
	}
	testing.expect(t, present_key(w, .Escape, {}, false))
	testing.expect(t, !w.presenting)
	testing.expect_value(t, w.selected, order[3])
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
}

// The Present canvas is 16:9 and the slide sheet fills it completely, so on
// a 16:10 display only thin top and bottom letterbox bands appear.
@(test)
test_present_canvas_is_16_9_and_fills_screen :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, present_enter(w, w.selected))
	testing.expect(t, present_fullscreen(w, true))

	canvas := window_canvas(w)
	testing.expect_value(t, canvas.size, PRESENT_CANVAS_SIZE)
	testing.expect(t, math.abs(canvas.size.width * 9 - canvas.size.height * 16) < 0.01)

	// On a 16:10 display (1920x1200): full width (1920), 60 px bands top and bottom.
	frame_16_10, ok_16_10 := dagda.resolve_canvas(canvas, {width = 1920, height = 1200})
	testing.expect(t, ok_16_10)
	defer dagda.frame_destroy(&frame_16_10)
	sheet, found := dagda.find(frame_16_10, w.present.sheet_id)
	testing.expect(t, found)
	testing.expect(t, math.abs(sheet.bounds.x) < 0.01)
	testing.expect(t, math.abs(sheet.bounds.width - 1920) < 0.01)
	testing.expect(t, math.abs(sheet.bounds.y - 60) < 0.01)
	testing.expect(t, math.abs(sheet.bounds.height - 1080) < 0.01)

	// On a 16:9 display (1920x1080): fills edge to edge.
	frame_16_9, ok_16_9 := dagda.resolve_canvas(canvas, {width = 1920, height = 1080})
	testing.expect(t, ok_16_9)
	defer dagda.frame_destroy(&frame_16_9)
	sheet9, found9 := dagda.find(frame_16_9, w.present.sheet_id)
	testing.expect(t, found9)
	testing.expect(t, math.abs(sheet9.bounds.x) < 0.01 && math.abs(sheet9.bounds.y) < 0.01)
	testing.expect(t, math.abs(sheet9.bounds.width - 1920) < 0.01 && math.abs(sheet9.bounds.height - 1080) < 0.01)
}

@(private = "file", thread_local)
test_clock_ms: i64

@(private = "file")
fake_present_clock :: proc() -> i64 {
	return test_clock_ms
}

// In full screen, controls are absent until a pointer move, stay visible
// while motion continues, disappear after the timeout, and keys navigate
// whether or not the bar is visible.
@(test)
test_present_fullscreen_controls_hide_on_idle_and_keys_still_work :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[1]
	revision, depth := f.doc.revision, deck.history_len(&f.doc)
	test_clock_ms = 1000
	w.present.clock = fake_present_clock

	testing.expect(t, window_app(w).on_hover != nil)
	testing.expect(t, present_enter(w, order[1]))

	// Compositor hasn't granted fullscreen yet (or refused it): bar stays visible.
	testing.expect(t, presented(t, w).has_controls)

	// Entering full screen hides all four controls from the frame.
	testing.expect(t, present_fullscreen(w, true))
	p := presented(t, w)
	testing.expect(t, !p.has_controls)
	testing.expect_value(t, p.title, SECOND)

	// Keys navigate while the bar is hidden without waking it.
	testing.expect(t, present_key(w, .Right, {}, false))
	p = presented(t, w)
	testing.expect(t, !p.has_controls && p.title == "Third")
	testing.expect(t, present_key(w, .Left, {}, false))
	p = presented(t, w)
	testing.expect(t, !p.has_controls && p.title == SECOND)

	// Window leave (zero point, no target) does not wake the bar.
	present_hover(w, {})
	testing.expect(t, !presented(t, w).has_controls)

	// Pointer move reveals all four controls in one text size (.Button).
	present_hover(w, {point = {400, 300}, has_target = true, target_id = w.present.sheet_id})
	p = presented(t, w)
	testing.expect(t, p.has_controls)
	testing.expect_value(t, p.previous, dagda.Element_Kind.Button)
	testing.expect_value(t, p.position_kind, dagda.Element_Kind.Button)
	testing.expect_value(t, p.next, dagda.Element_Kind.Button)
	testing.expect_value(t, p.exit, dagda.Element_Kind.Button)

	// Still visible just before timeout; another move pushes the deadline out.
	test_clock_ms += i64(PRESENT_CONTROLS_TIMEOUT_MS) - 1
	testing.expect(t, presented(t, w).has_controls)
	present_hover(w, {point = {410, 300}, has_target = true, target_id = w.present.sheet_id})
	test_clock_ms += i64(PRESENT_CONTROLS_TIMEOUT_MS) - 1
	testing.expect(t, presented(t, w).has_controls)

	// Once the timeout elapses with no motion, the controls disappear again.
	test_clock_ms += 1
	testing.expect(t, !presented(t, w).has_controls)

	// Losing fullscreen restores the persistent bar in the window.
	testing.expect(t, present_fullscreen(w, false))
	test_clock_ms += 10_000
	testing.expect(t, presented(t, w).has_controls)

	testing.expect(t, present_exit(w))
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
}

// Forward from the last slide shows "End of slide show"; one more forward
// press (or Escape) exits back to the editor on the last slide.
@(test)
test_present_end_of_slide_show_screen :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[5]
	revision, depth := f.doc.revision, deck.history_len(&f.doc)

	// Forward past last slide in full screen -> end screen -> forward exits.
	testing.expect(t, present_enter(w, order[5]))
	testing.expect(t, present_fullscreen(w, true))
	testing.expect(t, present_key(w, .Space, {}, false))
	testing.expect(t, w.presenting && w.present.at_end)
	p := presented(t, w)
	testing.expect_value(t, p.end, END_OF_SHOW_LABEL)
	testing.expect_value(t, p.title, "")
	testing.expect_value(t, p.body, "")
	testing.expect(t, !p.has_controls)

	// Back from end screen returns to slide 6.
	testing.expect(t, present_key(w, .PageUp, {}, false))
	testing.expect(t, w.presenting && !w.present.at_end)
	testing.expect_value(t, presented(t, w).title, "Sixth")

	// Forward -> end screen -> forward exits.
	testing.expect(t, present_key(w, .Right, {}, false))
	testing.expect(t, w.presenting && w.present.at_end)
	testing.expect(t, present_key(w, .PageDown, {}, false))
	testing.expect(t, !w.presenting && !w.present.at_end)
	testing.expect_value(t, w.selected, order[5])

	// Forward -> end screen -> Escape also exits.
	testing.expect(t, present_enter(w, order[5]))
	testing.expect(t, present_key(w, .Right, {}, false))
	testing.expect(t, w.present.at_end)
	testing.expect(t, present_key(w, .Escape, {}, false))
	testing.expect(t, !w.presenting)
	testing.expect_value(t, w.selected, order[5])

	// Deck revision and undo history are untouched throughout.
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
}

// on_fullscreen records the window's state and asks for a rebuild. The
// presentation does not depend on it: losing fullscreen keeps presenting.
@(test)
test_present_survives_losing_fullscreen :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_app(w).on_fullscreen != nil)
	testing.expect(t, present_enter(w, w.selected))
	testing.expect(t, present_fullscreen(w, true))
	testing.expect(t, w.present.fullscreen && w.presenting)
	testing.expect(t, present_fullscreen(w, false))
	testing.expect(t, !w.present.fullscreen && w.presenting)
	testing.expect(t, present_exit(w))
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

// Present styles slide titles and bodies without boxes or borders (title larger
// than body, sized in canvas units) and draws the end screen as centred grey
// plain text with no slide sheet.
@(test)
test_present_label_styles :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[5]

	app := window_app(w)
	testing.expect(t, len(app.label_styles) >= len(w.present.label_styles))

	testing.expect(t, present_enter(w, order[5]))
	_ = window_canvas(w)

	title_entry := app.label_styles[0]
	body_entry := app.label_styles[1]
	testing.expect_value(t, title_entry.id, w.present.title_id)
	testing.expect_value(t, body_entry.id, w.present.body_id)
	testing.expect_value(t, title_entry.style.box, Maybe(dagda.Label_Box)(.None))
	testing.expect_value(t, body_entry.style.box, Maybe(dagda.Label_Box)(.None))
	title_size, has_title_size := dagda.label_style_font_size(title_entry.style)
	body_size, has_body_size := dagda.label_style_font_size(body_entry.style)
	testing.expect(t, has_title_size && has_body_size)
	testing.expect(t, title_size > body_size)
	testing.expect_value(t, title_size, PRESENT_TITLE_FONT_SIZE)
	testing.expect_value(t, body_size, PRESENT_BODY_FONT_SIZE)
	testing.expect_value(t, title_entry.style.align, Maybe(dagda.Label_H_Align)(.Left))
	testing.expect_value(t, body_entry.style.align, Maybe(dagda.Label_H_Align)(.Left))
	testing.expect_value(t, body_entry.style.valign, Maybe(dagda.Label_V_Align)(.Top))

	// Step forward to the end screen: centred grey plain text, no slide sheet.
	testing.expect(t, present_step(w, 1))
	canvas := window_canvas(w)
	for el in canvas.elements {
		testing.expect(t, el.info.role != ROLE_PRESENT_SLIDE)
	}
	end_entry := app.label_styles[0]
	testing.expect_value(t, end_entry.id, w.present.title_id)
	testing.expect_value(t, end_entry.style.box, Maybe(dagda.Label_Box)(.None))
	testing.expect_value(t, end_entry.style.color, Maybe(dagda.Color)(PRESENT_END_COLOR))
	testing.expect_value(t, end_entry.style.align, Maybe(dagda.Label_H_Align)(.Center))
	testing.expect_value(t, end_entry.style.valign, Maybe(dagda.Label_V_Align)(.Middle))
	testing.expect_value(t, app.label_styles[1].id, dagda.Object_Id(0))

	testing.expect(t, present_exit(w))
	testing.expect_value(t, app.label_styles[0].id, dagda.Object_Id(0))
	testing.expect_value(t, app.label_styles[1].id, dagda.Object_Id(0))
}

// In full-screen Present, pointer_shape hides the pointer whenever the corner
// controls bar is hidden, shows it on pointer motion, hides it again after the
// timeout, and restores it when leaving full screen or Present.
@(test)
test_present_idle_pointer_shape :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	test_clock_ms = 5000
	w.present.clock = fake_present_clock

	app := window_app(w)
	testing.expect(t, app.pointer_shape != nil)
	ev := sdlhost.Hover_Event{point = {400, 300}, has_target = true, target_id = w.present.sheet_id}

	// Editor mode keeps Auto.
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Auto)

	// Windowed Present (fullscreen not granted yet) keeps Auto.
	testing.expect(t, present_enter(w, w.selected))
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Auto)

	// Fullscreen Present hides controls and pointer on entry.
	testing.expect(t, present_fullscreen(w, true))
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Hidden)

	// Pointer motion reveals controls and restores Auto.
	present_hover(w, ev)
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Auto)

	// Still visible just before timeout, then Hidden once timeout expires.
	test_clock_ms += i64(PRESENT_CONTROLS_TIMEOUT_MS) - 1
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Auto)
	test_clock_ms += 1
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Hidden)

	// Losing fullscreen restores Auto.
	testing.expect(t, present_fullscreen(w, false))
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Auto)

	// Re-entering fullscreen hides again, and exiting Present restores Auto.
	testing.expect(t, present_fullscreen(w, true))
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Hidden)
	testing.expect(t, present_exit(w))
	testing.expect_value(t, app.pointer_shape(w, ev), sdlhost.Pointer_Shape.Auto)
}

// Present draws a slide's shapes and pictures in back-to-front order behind
// and around the text, and draws the end-of-show screen over a pure black
// full-screen .Rectangle.
@(test)
test_present_shapes_order_and_black_end_screen :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 2)

	rect_id, rerr := deck.insert_shape(&f.doc, order[0], default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	ell_id, eerr := deck.insert_shape(&f.doc, order[0], default_shape(.Ellipse), PERSON)
	testing.expect_value(t, eerr, deck.Error.None)
	line_id, lerr := deck.insert_shape(&f.doc, order[0], default_shape(.Line), PERSON)
	testing.expect_value(t, lerr, deck.Error.None)

	testing.expect(t, present_enter(w, order[0]))
	canvas := window_canvas(w)

	sheet_idx, rect_idx, ell_idx, line_idx, title_idx, body_idx := -1, -1, -1, -1, -1, -1
	for el, i in canvas.elements {
		if el.info.role == ROLE_PRESENT_SLIDE { sheet_idx = i }
		if el.info.id == rect_id { rect_idx = i }
		if el.info.id == ell_id { ell_idx = i }
		if el.info.id == line_id { line_idx = i }
		if el.info.role == ROLE_PRESENT_TITLE { title_idx = i }
		if el.info.role == ROLE_PRESENT_BODY { body_idx = i }
	}
	testing.expect(t, sheet_idx >= 0 && rect_idx > sheet_idx)
	testing.expect(t, ell_idx > rect_idx && line_idx > ell_idx)
	testing.expect(t, sheet_idx < title_idx && title_idx < body_idx && body_idx < rect_idx)

	// Step to the end screen: full-screen pure black .Rectangle behind centred grey text.
	testing.expect(t, present_jump(w, true))
	testing.expect(t, present_step(w, 1))
	end_canvas := window_canvas(w)
	bg_idx, end_idx := -1, -1
	for el, i in end_canvas.elements {
		if el.info.role == ROLE_PRESENT_END_BG {
			bg_idx = i
			testing.expect_value(t, el.kind, dagda.Element_Kind.Rectangle)
			testing.expect_value(t, el.bounds, PRESENT_SHEET)
		}
		if el.info.role == ROLE_PRESENT_END {
			end_idx = i
		}
	}
	testing.expect(t, bg_idx >= 0 && end_idx > bg_idx)
	testing.expect_value(t, w.shapes.graphics[0].id, w.present.sheet_id)
	testing.expect_value(t, w.shapes.graphics[0].fill, dagda.Color{0, 0, 0, 255})
}

@(thread_local)
presenter_test_now_ms: i64
@(thread_local)
presenter_test_hour: int
@(thread_local)
presenter_test_minute: int

presenter_test_clock :: proc() -> i64 { return presenter_test_now_ms }
// presenter_test_set_displays gives the show n displays, the first primary.
presenter_test_set_displays :: proc(w: ^Window, n: int) {
	infos := [3]sdlhost.Display_Info{{id = 1, name = "Built-in", primary = true}, {id = 2, name = "Projector"}, {id = 3, name = "Monitor"}}
	present_set_displays(w, infos[:n])
}
presenter_test_wall_clock :: proc() -> (int, int, bool) { return presenter_test_hour, presenter_test_minute, true }

presenter_find_role :: proc(canvas: dagda.Canvas, role: string) -> (el: dagda.Canvas_Element, found: bool) {
	for e in canvas.elements {
		if e.info.role == role {
			return e, true
		}
	}
	return {}, false
}

// One show across two windows: advancing, going back, number+Enter jumps,
// B/W blank, and Escape work identically from either window once, the
// audience window never shows notes or presenter controls, and exiting
// returns the editor to the final slide without touching the deck.
@(test)
test_presenter_two_window_shared_show_state :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window

	order := six_slides(t, &f)
	// Add speaker notes to slides 1 and 2.
	for i in 0 ..< 2 {
		notes, nerr := deck.find_notes(&f.doc, order[i])
		testing.expect_value(t, nerr, deck.Error.None)
		text := i == 0 ? "Welcome note on slide one" : "Second slide talking points\nLine two"
		res := deck.commit(&f.doc, deck.target_of(notes), text, PERSON)
		testing.expect_value(t, res.err, deck.Error.None)
	}

	presenter_test_now_ms = 10_000
	presenter_test_set_displays(w, 2)
	presenter_test_hour = 14
	presenter_test_minute = 35
	w.present.clock = presenter_test_clock
	w.present.wall_clock_fn = presenter_test_wall_clock

	// With two displays, "Use Presenter View" defaults on and is checked in View menu.
	testing.expect(t, present_use_presenter_view(w))
	_ = window_canvas(w)
	found_check := false
	for chk in w.menus.checks {
		if chk.id == w.use_presenter_view_id {
			found_check = true
			testing.expect(t, chk.checked.? or_else false)
		}
	}
	testing.expect(t, found_check)

	rev, depth := f.doc.revision, deck.history_len(&f.doc)
	testing.expect(t, present_enter(w, order[0]))
	testing.expect(t, w.presenting && w.present.two_window && w.present.show_windows)

	// Build both dedicated audience and presenter canvases over the shared Presentation.
	aud := new(Audience_Window_State)
	defer audience_window_destroy(aud)
	aud.window = w
	_ = audience_window_app(aud)

	pres := new(Presenter_Window_State)
	defer presenter_window_destroy(pres)
	pres.window = w
	pres.viewport = PRESENTER_DEFAULT_SIZE
	_ = presenter_window_app(pres)

	check_sync :: proc(t: ^testing.T, aud: ^Audience_Window_State, pres: ^Presenter_Window_State, want_title, want_next, want_pos: string, loc := #caller_location) {
		ac := audience_window_canvas(aud)
		ares, aok := dagda.resolve_canvas(ac, PRESENT_CANVAS_SIZE)
		testing.expect(t, aok, "audience canvas IDs must be unique", loc = loc)
		dagda.frame_destroy(&ares)
		// Audience window must NEVER show notes or presenter controls.
		for el in ac.elements {
			testing.expect(t, !strings.has_prefix(el.info.role, "presenter."), "audience must not show presenter elements", loc = loc)
			testing.expect(t, el.info.role != deck.ROLE_NOTES, "audience must not show notes", loc = loc)
		}
		at, has_at := presenter_find_role(ac, ROLE_PRESENT_TITLE)
		testing.expect(t, has_at && at.text == want_title, "audience slide title mismatch", loc = loc)

		pc := presenter_window_canvas(pres)
		pres_res, pok := dagda.resolve_canvas(pc, PRESENTER_DEFAULT_SIZE)
		testing.expect(t, pok, "presenter canvas IDs must be unique", loc = loc)
		dagda.frame_destroy(&pres_res)
		pt, has_pt := presenter_find_role(pc, ROLE_PRESENTER_CURRENT_TITLE)
		testing.expect(t, has_pt && pt.text == want_title, "presenter current title mismatch", loc = loc)
		pos, has_pos := presenter_find_role(pc, ROLE_PRESENTER_POSITION)
		testing.expect(t, has_pos && pos.text == want_pos, "presenter position mismatch", loc = loc)
		if want_next != "" {
			nt, has_nt := presenter_find_role(pc, ROLE_PRESENTER_NEXT_TITLE)
			testing.expect(t, has_nt && nt.text == want_next, "presenter next title mismatch", loc = loc)
		} else {
			ne, has_ne := presenter_find_role(pc, ROLE_PRESENTER_NEXT_END)
			testing.expect(t, has_ne && ne.text == END_OF_PRESENTATION_LABEL, "presenter end-of-presentation label missing", loc = loc)
		}
	}

	check_sync(t, aud, pres, FIRST, SECOND, "1 of 6")
	pc := presenter_window_canvas(pres)
	notes_el, has_notes := presenter_find_role(pc, ROLE_PRESENTER_NOTES)
	testing.expect(t, has_notes && notes_el.text == "Welcome note on slide one")
	clk_el, has_clk := presenter_find_role(pc, ROLE_PRESENTER_CLOCK)
	testing.expect(t, has_clk && clk_el.text == "14:35")
	// Swap action is disabled while two windows are open.
	testing.expect(t, !present_handle_action(w, {name = ROLE_PRESENT_SWAP_VIEW, origin = .Local}))

	// Advance from presenter window -> both windows advance ONCE to slide 2.
	testing.expect(t, presenter_window_on_action(pres, {name = "navigate.advance", origin = .Local}))
	check_sync(t, aud, pres, SECOND, "Third", "2 of 6")
	pc = presenter_window_canvas(pres)
	notes_el, has_notes = presenter_find_role(pc, ROLE_PRESENTER_NOTES)
	testing.expect(t, has_notes && notes_el.text == "Second slide talking points\nLine two")

	// Advance from audience window -> both windows advance ONCE to slide 3.
	testing.expect(t, audience_window_on_action(aud, {name = "navigate.right", origin = .Local}))
	check_sync(t, aud, pres, "Third", "Fourth", "3 of 6")

	// Go back from audience window -> slide 2.
	testing.expect(t, audience_window_on_action(aud, {name = "navigate.left", origin = .Local}))
	check_sync(t, aud, pres, SECOND, "Third", "2 of 6")

	// Number + Enter jump from presenter window (type 6, Enter -> slide 6, next shows "End of presentation").
	testing.expect(t, presenter_window_on_action(pres, {name = "present.digit", arg = "6", origin = .Local}))
	testing.expect(t, presenter_window_on_action(pres, {name = "navigate.confirm", origin = .Local}))
	check_sync(t, aud, pres, "Sixth", "", "6 of 6")

	// B toggles black screen from audience window; audience shows only present.blank, presenter shows indicator.
	testing.expect(t, audience_window_on_action(aud, {name = "present.black", origin = .Local}))
	testing.expect_value(t, w.present.blank, Blank_Screen.Black)
	ac := audience_window_canvas(aud)
	_, has_blank := presenter_find_role(ac, "present.blank")
	testing.expect(t, has_blank && len(ac.elements) == 1)
	pc = presenter_window_canvas(pres)
	cur_lbl, has_lbl := presenter_find_role(pc, ROLE_PRESENTER_CURRENT_LABEL)
	testing.expect(t, has_lbl && strings.contains(cur_lbl.text, "Black"))

	// Pressing Black Screen button in presenter window unblanks.
	black_btn_id := presenter_ctrl_id(w.present.presenter_ids[:], .Black)
	testing.expect(t, presenter_window_action(pres, black_btn_id, .Activate))
	testing.expect_value(t, w.present.blank, Blank_Screen.None)

	// W toggles white screen and back.
	testing.expect(t, presenter_window_on_action(pres, {name = "present.white", origin = .Local}))
	testing.expect_value(t, w.present.blank, Blank_Screen.White)
	testing.expect(t, audience_window_on_action(aud, {name = "present.white", origin = .Local}))
	testing.expect_value(t, w.present.blank, Blank_Screen.None)

	// Step past slide 6 -> "End of slide show" in both; next slide still says "End of presentation".
	testing.expect(t, presenter_window_on_action(pres, {name = "navigate.advance", origin = .Local}))
	testing.expect(t, w.present.at_end)
	ac = audience_window_canvas(aud)
	ae, has_ae := presenter_find_role(ac, ROLE_PRESENT_END)
	testing.expect(t, has_ae && ae.text == END_OF_SHOW_LABEL)
	pc = presenter_window_canvas(pres)
	pe, has_pe := presenter_find_role(pc, ROLE_PRESENTER_CURRENT_END)
	testing.expect(t, has_pe && pe.text == END_OF_SHOW_LABEL)
	ne, has_ne := presenter_find_role(pc, ROLE_PRESENTER_NEXT_END)
	testing.expect(t, has_ne && ne.text == END_OF_PRESENTATION_LABEL)

	// Driver activations cannot advance, blank, or exit.
	testing.expect(t, !audience_window_on_action(aud, {name = "navigate.cancel", origin = .Driver}))
	testing.expect(t, !presenter_window_on_action(pres, {name = "navigate.left", origin = .Driver}))
	testing.expect(t, w.presenting)

	// Esc from audience window ends show and selects slide 6 in the editor; deck untouched.
	testing.expect(t, audience_window_on_action(aud, {name = "navigate.cancel", origin = .Local}))
	testing.expect(t, !w.presenting && !w.present.two_window)
	testing.expect_value(t, w.selected, order[5])
	testing.expect_value(t, f.doc.revision, rev)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
}

// Elapsed timer starts at 00:00:00, ticks at most once a second, supports
// Pause/Resume and Reset, and notes A-/A+ clamp between 12 and 40 pt.
@(test)
test_presenter_timer_pause_reset_and_notes_size :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window

	presenter_test_now_ms = 5_000
	presenter_test_set_displays(w, 1)
	presenter_test_hour = 9
	presenter_test_minute = 42
	w.present.clock = presenter_test_clock
	w.present.wall_clock_fn = presenter_test_wall_clock

	order, _ := deck.slide_order(&f.doc)
	testing.expect(t, present_enter(w, order[0]))
	buf: [32]u8
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:00:00")
	// Initial tick records sec=0, min=9:42.
	testing.expect(t, present_tick_check(w))
	// Sub-second advance does not trigger a redraw.
	presenter_test_now_ms += 400
	testing.expect(t, !present_tick_check(w))
	// Crossing 1s triggers redraw once.
	presenter_test_now_ms += 600
	testing.expect(t, present_tick_check(w))
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:00:01")
	testing.expect(t, !present_tick_check(w))

	// Advance 65s -> 00:01:06, then Pause freezes time.
	presenter_test_now_ms += 65_000
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:01:06")
	testing.expect(t, present_timer_toggle_pause(w))
	testing.expect(t, w.present.timer_paused)
	presenter_test_now_ms += 30_000
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:01:06")
	// While paused, ticking returns false unless wall-clock minute changes.
	_ = present_tick_check(w)
	testing.expect(t, !present_tick_check(w))
	presenter_test_minute = 43
	testing.expect(t, present_tick_check(w))

	// Resume continues from 00:01:06.
	testing.expect(t, present_timer_toggle_pause(w))
	testing.expect(t, !w.present.timer_paused)
	presenter_test_now_ms += 4_000
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:01:10")

	// Reset zeroes elapsed and keeps running; reset while paused stays at 00:00:00.
	testing.expect(t, present_timer_reset(w))
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:00:00")
	presenter_test_now_ms += 2_000
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:00:02")
	testing.expect(t, present_timer_toggle_pause(w))
	testing.expect(t, present_timer_reset(w))
	presenter_test_now_ms += 10_000
	testing.expect_value(t, present_format_elapsed(present_elapsed_ms(w), buf[:]), "00:00:00")

	// Notes A-/A+ clamp cleanly at [12, 40].
	testing.expect_value(t, present_notes_font_px(w), PRESENTER_NOTES_DEFAULT_PX)
	testing.expect(t, present_notes_larger(w))
	testing.expect_value(t, present_notes_font_px(w), PRESENTER_NOTES_DEFAULT_PX + PRESENTER_NOTES_STEP_PX)
	for _ in 0 ..< 30 { _ = present_notes_larger(w) }
	testing.expect_value(t, present_notes_font_px(w), PRESENTER_NOTES_MAX_PX)
	testing.expect(t, !present_notes_larger(w))
	for _ in 0 ..< 30 { _ = present_notes_smaller(w) }
	testing.expect_value(t, present_notes_font_px(w), PRESENTER_NOTES_MIN_PX)
	testing.expect(t, !present_notes_smaller(w))

	testing.expect(t, present_exit(w))
	testing.expect_value(t, present_elapsed_ms(w), i64(0))
}

// Single display: Present defaults to audience view, P / present.swap_view
// swaps between audience and presenter views in-window, and View > Use
// Presenter View can disable two-window mode even when two displays are present.
@(test)
test_presenter_single_display_swap_and_setting :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window

	presenter_test_now_ms = 1_000
	presenter_test_set_displays(w, 1)
	presenter_test_hour = 10
	presenter_test_minute = 15
	w.present.clock = presenter_test_clock
	w.present.wall_clock_fn = presenter_test_wall_clock

	// On one display, Use Presenter View defaults off.
	testing.expect(t, !present_use_presenter_view(w))
	order, _ := deck.slide_order(&f.doc)
	testing.expect(t, present_enter(w, order[0]))
	testing.expect(t, w.presenting && !w.present.show_windows && !w.present.two_window)
	testing.expect_value(t, w.present.view, Present_View.Audience)

	// Audience canvas initially.
	c1 := window_canvas(w)
	_, has_aud_title := presenter_find_role(c1, ROLE_PRESENT_TITLE)
	testing.expect(t, has_aud_title)

	// Swap to Presenter View via P (present.swap_view).
	testing.expect(t, keyboard_action(w, {name = ROLE_PRESENT_SWAP_VIEW, origin = .Local}))
	testing.expect_value(t, w.present.view, Present_View.Presenter)
	c2 := window_canvas(w)
	res2, ok2 := dagda.resolve_canvas(c2, DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok2, "single-window presenter canvas IDs must be unique")
	dagda.frame_destroy(&res2)
	_, has_pres_title := presenter_find_role(c2, ROLE_PRESENTER_CURRENT_TITLE)
	swap_btn, has_swap_btn := presenter_find_role(c2, ROLE_PRESENTER_SWAP_VIEW)
	testing.expect(t, has_pres_title && has_swap_btn && swap_btn.text == "Audience View")

	// Clicking Audience View button swaps back to Audience View.
	changed, handled := menu_action(w, swap_btn.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.present.view, Present_View.Audience)
	testing.expect(t, present_exit(w))

	// With two displays connected, turning off "Use Presenter View" keeps Present single-window.
	presenter_test_set_displays(w, 2)
	testing.expect(t, present_use_presenter_view(w))
	// Driver cannot toggle the setting.
	testing.expect(t, !command_run(w, .Use_Presenter_View, .Driver))
	testing.expect(t, present_use_presenter_view(w))
	// Local toggle turns it off.
	testing.expect(t, command_run(w, .Use_Presenter_View, .Local))
	testing.expect(t, !present_use_presenter_view(w))
	testing.expect(t, present_enter(w, order[0]))
	testing.expect(t, w.presenting && !w.present.show_windows && !w.present.two_window)
	testing.expect_value(t, w.present.view, Present_View.Audience)
	testing.expect(t, present_exit(w))
}

// Display disconnect during a two-window show keeps the show running in the
// remaining window without losing slide position, elapsed time or blank state,
// and enables single-display view swapping.
@(test)
test_presenter_display_disconnect_fallback :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window

	order := six_slides(t, &f)
	presenter_test_now_ms = 2_000
	presenter_test_set_displays(w, 2)
	presenter_test_hour = 16
	presenter_test_minute = 5
	w.present.clock = presenter_test_clock
	w.present.wall_clock_fn = presenter_test_wall_clock

	testing.expect(t, present_enter(w, order[0]))
	testing.expect(t, present_step(w, 1)) // slide 2
	testing.expect(t, present_step(w, 1)) // slide 3
	presenter_test_now_ms += 12_000
	testing.expect(t, present_toggle_blank(w, .Black))
	testing.expect(t, w.presenting && w.present.two_window)

	// The second display goes: Dagda reports it removed.
	presenter_test_set_displays(w, 1)
	present_on_display_changed(w, nil, {kind = .Removed, display = 2})
	testing.expect(t, w.presenting && !w.present.two_window)
	testing.expect_value(t, w.present.slide, order[2])
	testing.expect_value(t, w.present.blank, Blank_Screen.Black)
	testing.expect_value(t, present_elapsed_ms(w), i64(12_000))
	testing.expect_value(t, w.present.view, Present_View.Presenter)

	// Swap to audience view now works on the remaining single-display show.
	testing.expect(t, present_swap_view(w))
	testing.expect_value(t, w.present.view, Present_View.Audience)
	testing.expect(t, present_step(w, 1)) // slide 4
	testing.expect_value(t, w.present.slide, order[3])

	// Shortcut sheet documents P.
	sbuf: [3072]u8
	sheet := help_format_shortcuts(w, sbuf[:])
	testing.expect(t, strings.contains(sheet, "Switch Presenter / Audience View"))

	testing.expect(t, present_exit(w))
	testing.expect_value(t, w.selected, order[3])
}

// The audience gets the chosen display when it is connected, otherwise the
// first display other than the presenter's that is not primary; the
// presenter moves off a display the audience was given. One display is not
// enough for two windows.
@(test)
test_present_show_displays :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window

	presenter_test_set_displays(w, 1)
	_, _, ok := present_show_displays(w, 1)
	testing.expect(t, !ok)

	presenter_test_set_displays(w, 3)
	audience, presenter, ok2 := present_show_displays(w, 1)
	testing.expect(t, ok2)
	testing.expect_value(t, audience, sdlhost.Display_Id(2))
	testing.expect_value(t, presenter, sdlhost.Display_Id(1))
	// The editor on the projector: the audience takes the other display
	// that is not primary.
	audience, presenter, _ = present_show_displays(w, 2)
	testing.expect_value(t, audience, sdlhost.Display_Id(3))
	testing.expect_value(t, presenter, sdlhost.Display_Id(2))

	w.present.displays.chosen = 3
	audience, presenter, _ = present_show_displays(w, 1)
	testing.expect_value(t, audience, sdlhost.Display_Id(3))
	testing.expect_value(t, presenter, sdlhost.Display_Id(1))
	// Chosen the editor's display: the presenter goes elsewhere.
	w.present.displays.chosen = 1
	audience, presenter, _ = present_show_displays(w, 1)
	testing.expect_value(t, audience, sdlhost.Display_Id(1))
	testing.expect_value(t, presenter, sdlhost.Display_Id(2))
	// A chosen display that is gone falls back to Automatic.
	w.present.displays.chosen = 99
	audience, _, _ = present_show_displays(w, 1)
	testing.expect_value(t, audience, sdlhost.Display_Id(2))
}

// View > Audience Display lists Automatic and every display, checks the
// choice, and only a person can change it.
@(test)
test_audience_display_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window
	presenter_test_set_displays(w, 3)
	_ = window_canvas(w)

	ds := &w.present.displays
	sub := w.menus.objects.submenus[AUDIENCE_SUBMENU_INDEX]
	testing.expect_value(t, sub.item_id, w.audience_display_id)
	testing.expect_value(t, len(sub.items), 4)
	if len(sub.items) == 4 {
		testing.expect_value(t, sub.items[0].text, AUDIENCE_DISPLAY_AUTO_LABEL)
		testing.expect_value(t, sub.items[1].text, "Built-in (primary)")
		testing.expect_value(t, sub.items[2].text, "Projector")
		testing.expect_value(t, sub.items[3].text, "Monitor")
	}
	checked :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
		for chk in w.menus.checks {
			if chk.id == id { return chk.checked.? or_else false }
		}
		return false
	}
	testing.expect(t, checked(w, ds.item_ids[0]))

	changed, handled := menu_action(w, ds.item_ids[3], .Driver)
	testing.expect(t, handled && !changed)
	testing.expect_value(t, ds.chosen, sdlhost.Display_Id(0))
	changed, handled = menu_action(w, ds.item_ids[3], .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, ds.chosen, sdlhost.Display_Id(3))
	_ = window_canvas(w)
	testing.expect(t, !checked(w, ds.item_ids[0]))
	testing.expect(t, checked(w, ds.item_ids[3]))
	changed, handled = menu_action(w, ds.item_ids[0], .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, ds.chosen, sdlhost.Display_Id(0))
}

// Presenter View's next slide skips hidden slides as Next does, the
// position counts every slide as Present's does, and both slides draw
// their shapes' text.
@(test)
test_presenter_view_hidden_slides_and_shape_text :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window
	order := six_slides(t, &f)
	testing.expect(t, deck.set_slide_hidden(&f.doc, order[1], true, PERSON).changed)

	// A rectangle with text on the third slide, the first one Next shows.
	w.selected = order[2]
	_ = window_canvas(w)
	testing.expect(t, shape_command(w, .Rectangle, PERSON))
	id := w.box.selected
	_, sh, _ := deck.find_shape(w.doc, id)
	testing.expect(t, deck.commit(w.doc, {id, sh.revision}, "Quarter", PERSON).changed)

	presenter_test_set_displays(w, 1)
	w.present.use_presenter_pref = true
	testing.expect(t, present_enter(w, order[0]))
	testing.expect_value(t, w.present.view, Present_View.Presenter)
	c := window_canvas(w)
	next, has_next := presenter_find_role(c, ROLE_PRESENTER_NEXT_TITLE)
	testing.expect(t, has_next && next.text == "Third")
	pos, has_pos := presenter_find_role(c, ROLE_PRESENTER_POSITION)
	testing.expect(t, has_pos && pos.text == "1 of 6")
	next_text, has_next_text := presenter_find_role(c, ROLE_PRESENTER_NEXT_SHAPE_TEXT)
	testing.expect(t, has_next_text && next_text.text == "Quarter")
	res, ok := dagda.resolve_canvas(c, DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok, "presenter canvas IDs must be unique")
	dagda.frame_destroy(&res)

	testing.expect(t, present_step(w, 1))
	testing.expect_value(t, w.present.slide, order[2])
	c = window_canvas(w)
	pos, has_pos = presenter_find_role(c, ROLE_PRESENTER_POSITION)
	testing.expect(t, has_pos && pos.text == "3 of 6")
	cur_text, has_cur_text := presenter_find_role(c, ROLE_PRESENTER_CURRENT_SHAPE_TEXT)
	testing.expect(t, has_cur_text && cur_text.text == "Quarter")
	// The shape's text stays inside the current slide's sheet.
	sheet, has_sheet := presenter_find_role(c, ROLE_PRESENTER_CURRENT_SLIDE)
	testing.expect(t, has_sheet)
	testing.expect(t, cur_text.bounds.x >= sheet.bounds.x && cur_text.bounds.x + cur_text.bounds.width <= sheet.bounds.x + sheet.bounds.width + 0.01)
	testing.expect(t, present_exit(w))
}

// A display going during a two-window show with others left keeps the
// show in two windows; with one left it falls back to one window on the
// same slide.
@(test)
test_present_display_events :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window
	order := six_slides(t, &f)
	presenter_test_set_displays(w, 3)
	testing.expect(t, present_enter(w, order[0]))
	testing.expect(t, present_step(w, 1))
	testing.expect(t, w.present.two_window)

	presenter_test_set_displays(w, 2)
	present_on_display_changed(w, nil, {kind = .Removed, display = 3})
	testing.expect(t, w.presenting && w.present.two_window)

	presenter_test_set_displays(w, 1)
	present_on_display_changed(w, nil, {kind = .Removed, display = 2})
	testing.expect(t, w.presenting && w.present.show_windows && !w.present.two_window)
	testing.expect_value(t, w.present.slide, order[1])
	testing.expect_value(t, w.present.view, Present_View.Presenter)
	testing.expect(t, present_exit(w))
	testing.expect_value(t, w.selected, order[1])
}

// Further placeholders (Two Content's right column) show in Presenter
// View's current and next slides, inside their sheets, as Present draws them.
@(test)
test_presenter_view_draws_extra_placeholders :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer present_destroy(&f.window)
	w := &f.window
	order := six_slides(t, &f)
	w.selected = order[1]
	_ = window_canvas(w)
	id, ok := layout_choice(w, "layout.two_content")
	testing.expect(t, ok)
	testing.expect(t, layout_action(w, id, PERSON))
	s := deck.slide_by_id(&f.doc, order[1])
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	if len(deck.extra_placeholders(s)) != 1 { return }
	ph := deck.extra_placeholders(s)[0].field
	testing.expect(t, deck.commit(&f.doc, {ph.info.id, ph.revision}, "Right column", PERSON).changed)

	presenter_test_set_displays(w, 1)
	w.present.use_presenter_pref = true
	testing.expect(t, present_enter(w, order[0]))
	c := window_canvas(w)
	next_ph, has_next := presenter_find_role(c, ROLE_PRESENTER_NEXT_PLACEHOLDER)
	testing.expect(t, has_next && next_ph.text == "Right column")
	next_sheet, _ := presenter_find_role(c, ROLE_PRESENTER_NEXT_SLIDE)
	testing.expect(t, next_ph.bounds.x >= next_sheet.bounds.x && next_ph.bounds.x + next_ph.bounds.width <= next_sheet.bounds.x + next_sheet.bounds.width + 0.01)
	res, resolved := dagda.resolve_canvas(c, DEFAULT_WINDOW_SIZE)
	testing.expect(t, resolved, "presenter canvas IDs must be unique")
	dagda.frame_destroy(&res)

	testing.expect(t, present_step(w, 1))
	c = window_canvas(w)
	cur_ph, has_cur := presenter_find_role(c, ROLE_PRESENTER_CURRENT_PLACEHOLDER)
	testing.expect(t, has_cur && cur_ph.text == "Right column")
	// The audience view draws it under Present's own role.
	testing.expect(t, present_swap_view(w))
	c = window_canvas(w)
	aud_ph, has_aud := presenter_find_role(c, "present.placeholder")
	testing.expect(t, has_aud && aud_ph.text == "Right column")
	testing.expect(t, present_exit(w))
}
