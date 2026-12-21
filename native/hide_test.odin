#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// hidden_badges counts the thumbnail veils that mark hidden slides in the
// window's current frame.
hidden_badges :: proc(t: ^testing.T, w: ^Window) -> (count: int) {
	canvas := window_canvas(w)
	for el in canvas.elements {
		if el.info.role == ROLE_THUMBNAIL_HIDDEN {
			testing.expect_value(t, el.text, HIDDEN_SLIDE_TEXT)
			count += 1
		}
	}
	return
}

// Slide > Hide Slide toggles the selected slide in one undo step, its check
// mark follows the flag, and the rail marks the slide.
@(test)
test_hide_slide_command_toggles_checks_and_undoes :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	testing.expect(t, command_available(w, .Hide_Slide))
	testing.expect_value(t, command_label(w, .Hide_Slide), HIDE_SLIDE_LABEL)
	checked, ok := find_menu_check(w, w.slide_layout.hide_id)
	testing.expect(t, ok && !checked)
	testing.expect_value(t, hidden_badges(t, w), 0)

	before := deck.history_len(&f.doc)
	changed, handled := menu_action(w, command_id(w, .Hide_Slide)^, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, slide_is_hidden(w, w.selected))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	window_canvas(w)
	checked, ok = find_menu_check(w, w.slide_layout.hide_id)
	testing.expect(t, ok && checked)
	testing.expect_value(t, hidden_badges(t, w), 1)
	// The slide stays in the deck and in the rail.
	testing.expect_value(t, deck.slide_count(&f.doc), 2)

	testing.expect(t, command_run(w, .Undo, .Local))
	testing.expect(t, !slide_is_hidden(w, w.selected))
	testing.expect(t, command_run(w, .Redo, .Local))
	testing.expect(t, slide_is_hidden(w, w.selected))
	// The same command shows it again.
	testing.expect(t, command_run(w, .Hide_Slide, .Local))
	testing.expect(t, !slide_is_hidden(w, w.selected))
	testing.expect_value(t, hidden_badges(t, w), 0)

	// A driver hides through the same command, as the agent.
	testing.expect(t, command_run(w, .Hide_Slide, .Driver))
	info, _ := deck.history_at(&f.doc, deck.history_len(&f.doc) - 1)
	testing.expect_value(t, info.actor, AGENT)

	// Not while presenting.
	testing.expect(t, present_enter(w, w.selected))
	testing.expect(t, !command_available(w, .Hide_Slide))
	testing.expect(t, present_exit(w))
}

// The rail's and the sorter's context menus hide the slide they belong to,
// whichever slide is selected, and the slide context menu hides the
// selected one.
@(test)
test_hide_slide_from_context_menus :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	order, _ := deck.slide_order(&f.doc)
	testing.expect_value(t, w.selected, order[0])

	row := w.menus.rows[1].items[int(Slide_Command.Hide)]
	testing.expect_value(t, row.info.role, "outline.hide_slide")
	testing.expect_value(t, row.text, HIDE_SLIDE_LABEL)
	testing.expect(t, row.enabled)
	thumb := w.menus.rows[1 + OUTLINE_PAGE_SIZE].items[int(Slide_Command.Hide)]
	testing.expect_value(t, thumb.info.role, "thumbnail.hide_slide")

	changed, handled := menu_action(w, thumb.info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect(t, slide_is_hidden(w, order[1]))
	testing.expect(t, !slide_is_hidden(w, order[0]))
	// A driver's row command leaves the selection alone.
	testing.expect_value(t, w.selected, order[0])
	window_canvas(w)
	checked, ok := find_menu_check(w, w.menus.rows[1].items[int(Slide_Command.Hide)].info.id)
	testing.expect(t, ok && checked)
	checked, ok = find_menu_check(w, w.menus.rows[1 + OUTLINE_PAGE_SIZE].items[int(Slide_Command.Hide)].info.id)
	testing.expect(t, ok && checked)
	checked, ok = find_menu_check(w, w.menus.rows[0].items[int(Slide_Command.Hide)].info.id)
	testing.expect(t, ok && !checked)

	// The slide context menu acts on the selected slide.
	sm, has_sm := find_object_menu(w, w.slide_id)
	testing.expect(t, has_sm)
	item := sm.items[int(Slide_Menu_Action.Hide_Slide)]
	testing.expect_value(t, item.info.role, "canvas.hide_slide")
	changed, handled = menu_action(w, item.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, slide_is_hidden(w, order[0]))
	window_canvas(w)
	checked, ok = find_menu_check(w, item.info.id)
	testing.expect(t, ok && checked)
	testing.expect_value(t, hidden_badges(t, w), 2)

	// The sorter shows the same mark.
	testing.expect(t, command_run(w, .Slide_Sorter, .Local))
	testing.expect_value(t, hidden_badges(t, w), 2)
}

// Present skips hidden slides on Next, Previous, Home and End and from the
// first slide; presenting from a hidden slide still shows it, and a deck
// with every slide hidden goes straight to the end screen.
@(test)
test_present_skips_hidden_slides :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	for title in ([3]string{"Third", "Fourth", "Fifth"}) {
		_, err := deck.add_slide(&f.doc, title, PERSON)
		testing.expect_value(t, err, deck.Error.None)
	}
	order, _ := deck.slide_order(&f.doc)
	// Hide the first, third and last: shown are 2 and 4.
	for i in ([3]int{0, 2, 4}) {
		testing.expect(t, deck.set_slide_hidden(&f.doc, order[i], true, PERSON).changed)
	}
	window_canvas(w)

	testing.expect(t, command_run(w, .Present_First, .Local))
	testing.expect_value(t, w.present.slide, order[1])
	testing.expect(t, !present_control_available(w, .Previous))
	testing.expect(t, present_key(w, .Right, {}, false))
	testing.expect_value(t, w.present.slide, order[3])
	testing.expect(t, present_control_available(w, .Previous))
	testing.expect(t, present_key(w, .Right, {}, false))
	testing.expect(t, w.present.at_end)
	testing.expect(t, present_key(w, .Left, {}, false))
	testing.expect_value(t, w.present.slide, order[3])
	testing.expect(t, present_key(w, .Home, {}, false))
	testing.expect_value(t, w.present.slide, order[1])
	testing.expect(t, !present_key(w, .Left, {}, false))
	testing.expect(t, present_key(w, .End, {}, false))
	testing.expect_value(t, w.present.slide, order[3])
	// The position still counts every slide.
	testing.expect_value(t, presented(t, w).position, "4 of 5")
	testing.expect(t, present_exit(w))

	// Presenting from a hidden slide shows it, then moves on to shown ones.
	w.selected = order[2]
	testing.expect(t, command_run(w, .Present, .Local))
	testing.expect_value(t, w.present.slide, order[2])
	testing.expect(t, present_key(w, .Right, {}, false))
	testing.expect_value(t, w.present.slide, order[3])
	testing.expect(t, present_exit(w))

	// Every slide hidden: Present from First Slide is over at once.
	testing.expect(t, deck.set_slide_hidden(&f.doc, order[1], true, PERSON).changed)
	testing.expect(t, deck.set_slide_hidden(&f.doc, order[3], true, PERSON).changed)
	testing.expect(t, command_run(w, .Present_First, .Local))
	testing.expect(t, w.present.at_end)
	testing.expect_value(t, presented(t, w).end, END_OF_SHOW_LABEL)
	testing.expect(t, !present_control_available(w, .Previous))
	testing.expect(t, !present_key(w, .Home, {}, false))
	testing.expect(t, present_key(w, .Right, {}, false))
	testing.expect(t, !w.presenting)
}

// Hiding is an advertised edit an agent can make on the selected slide.
@(test)
test_hide_slide_driver_edit :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	s := deck.slide_by_id(&f.doc, w.selected)
	target := dagda.Action_Target{id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	arg := dagda.Edit_Argument{kind = .Text, text = "true"}
	testing.expect_value(t, window_validate_edit(w, target, "set_hidden", arg), dagda.Edit_Result.Applied)
	testing.expect_value(t, window_validate_edit(w, target, "set_hidden", {kind = .Text, text = "sometimes"}) == .Applied, false)
	testing.expect(t, !s.hidden, "validation changes nothing")
}
