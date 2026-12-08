package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// layout_choice finds the Layout menu item with this role.
layout_choice :: proc(w: ^Window, role: string) -> (dagda.Object_Id, bool) {
	for item in w.slide_layout.items[:w.slide_layout.count] {
		if item.info.role == role { return item.info.id, true }
	}
	return 0, false
}

// canvas_role_count counts the current frame's elements with a role.
canvas_role_count :: proc(w: ^Window, role: string) -> (count: int, last: dagda.Canvas_Element) {
	canvas := window_canvas(w)
	for el in canvas.elements {
		if el.info.role == role {
			count += 1
			last = el
		}
	}
	return
}

// The Layout menu lists the deck's own layouts and checks the slide's.
@(test)
test_layout_menu_lists_the_decks_layouts :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	testing.expect_value(t, w.slide_layout.count, len(f.doc.masters[0].layouts))
	testing.expect_value(t, len(w.slide_layout.submenus[0].items), w.slide_layout.count)
	labels := [?]string{"Title and Content", "Title Slide", "Section Header", "Blank", "Title Only", "Two Content", "Comparison"}
	for label, i in labels {
		testing.expect_value(t, w.slide_layout.items[i].text, label)
		testing.expect(t, w.slide_layout.items[i].enabled)
	}
	s := deck.slide_by_id(&f.doc, w.selected)
	for i in 0 ..< w.slide_layout.count {
		checked, ok := find_menu_check(w, w.slide_layout.choices[i])
		testing.expect(t, ok)
		testing.expect_value(t, checked, w.slide_layout.layouts[i] == s.layout_id)
	}
}

// Two Content adds an editable placeholder to the canvas, the thumbnail
// and the editable fields; one undo takes it away again.
@(test)
test_two_content_adds_an_editable_placeholder :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	n, _ := canvas_role_count(w, deck.ROLE_PLACEHOLDER)
	testing.expect_value(t, n, 0)

	id, ok := layout_choice(w, "layout.two_content")
	testing.expect(t, ok)
	testing.expect(t, layout_action(w, id, PERSON))
	window_canvas(w)
	checked, has_check := find_menu_check(w, id)
	testing.expect(t, has_check && checked)
	s := deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	ph_id := deck.extra_placeholders(s)[0].field.info.id

	n2, el := canvas_role_count(w, deck.ROLE_PLACEHOLDER)
	testing.expect_value(t, n2, 1)
	testing.expect_value(t, el.info.id, ph_id)
	thumbs, _ := canvas_role_count(w, "thumbnail.placeholder")
	testing.expect(t, thumbs >= 1)
	editable := false
	for e in w.editable { if e == ph_id { editable = true } }
	testing.expect(t, editable)
	testing.expect(t, object_text_focus_id(w, s, ph_id) == ph_id)
	name_buf: [64]u8
	testing.expect_value(t, object_display_name(s, ph_id, name_buf[:]), "Body 2")

	// The window advertises the body's edits for it.
	has_text, has_rect := false, false
	for e in w.advertised[:w.edit_count] {
		if e.object_id != ph_id { continue }
		has_text ||= e.edit == "replace_text"
		has_rect ||= e.edit == "set_rect"
	}
	testing.expect(t, has_text && has_rect)

	testing.expect(t, command_run(w, .Undo, .Local))
	n3, _ := canvas_role_count(w, deck.ROLE_PLACEHOLDER)
	testing.expect_value(t, n3, 0)
}

// A rail row's Layout submenu lists the same layouts and applies one to
// its own slide; a driver's choice leaves the selection where it is.
@(test)
test_rail_layout_submenu_applies_the_decks_layouts :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	order, _ := deck.slide_order(&f.doc)
	selected := w.selected
	other := order[1] == selected ? order[0] : order[1]
	slot := deck.slide_index(&f.doc, other)
	items := w.menus.objects.row_layout_items[slot][:w.slide_layout.count]
	testing.expect_value(t, len(items), 7)
	testing.expect_value(t, items[5].info.role, "outline.layout.two_content")
	changed, handled := menu_context_action(w, items[5].info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.selected, selected)
	s := deck.slide_by_id(&f.doc, other)
	testing.expect_value(t, s.layout_id, w.slide_layout.layouts[5])
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	window_canvas(w)
	checked, ok := find_menu_check(w, w.menus.objects.row_layout_items[slot][5].info.id)
	testing.expect(t, ok && checked)
}
