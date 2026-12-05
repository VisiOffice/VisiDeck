package main

import "core:strings"
import "core:testing"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(test)
test_bullet_paragraph_markers_and_levels :: proc(t: ^testing.T) {
	levels := [5]int{0, 1, 2, 1, 0}
	contents := [5]string{"todo", "café", "", "x", ""}
	for input, i in ([5]string{"- todo", "  • café", "    - ", "   • x", "• "}) {
		level, at, ok := bullet_prefix(input)
		testing.expect(t, ok)
		testing.expect_value(t, level, levels[i])
		testing.expect_value(t, input[at:], contents[i])
	}
	for input in ([5]string{"ordinary - text", "-x", "•x", "   ", "\t- x"}) {
		_, _, ok := bullet_prefix(input)
		testing.expect(t, !ok)
	}
}

@(test)
test_bullet_display_wraps_at_graphemes_and_leaves_document_plain :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	layout := &w.present.bullets
	defer bullet_layout_destroy(layout)
	body, _ := deck.find_body(w.doc, w.selected)
	source := "Ordinary\r\n- First\n  • Nested\n    - Deep"
	testing.expect(t, window_commit(w, body.object.id, source))
	testing.expect(t, present_enter(w, w.selected))
	testing.expect_value(t, presented(t, w).body, "Ordinary\r\n• First\n  • Nested\n    • Deep")
	testing.expect_value(t, bullet_label(layout, "- single", 400), "• single\n")

	word := "cafe\u0301"
	width := sdlhost.font_measure_width(&layout.font, "• cafe\u0301", 24) + 32
	display := bullet_label(layout, "- cafe\u0301cafe\u0301", width)
	first, newline, second := strings.partition(display, "\n")
	testing.expect_value(t, newline, "\n")
	testing.expect_value(t, first, "• cafe\u0301")
	testing.expect(t, strings.has_prefix(second, " "))
	testing.expect_value(t, strings.trim_space(second), word)
	testing.expect_value(t, bullet_label(layout, "literal\ntext", width), "literal\ntext")
	body, _ = deck.find_body(w.doc, w.selected)
	testing.expect_value(t, body.text, source)
}
