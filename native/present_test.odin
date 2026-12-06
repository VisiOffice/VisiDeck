package main

import "core:math"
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
	viewport := w.presenting ? PRESENT_CANVAS_SIZE : WINDOW_SIZE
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
		case deck.ROLE_TITLE, ROLE_HEADLINE, ROLE_POSITION, ROLE_SAVE_STATUS, ROLE_STATUS_PRESENT, ROLE_STATUS_NOTES, deck.ROLE_NOTES, ROLE_NOTES_PLACEHOLDER:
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
				el.bounds.y >= MENU_BAR_HEIGHT && el.bounds.y + el.bounds.height <= WINDOW_SIZE.height,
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
