#+test
package main

import "core:math"
import "core:strings"
import "core:testing"
import "dagda:dagda/sdlhost"
import deck "../deck"
import exporter "../export"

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

// PDF export draws - and • body lines with the same levels, markers, and
// indents (in spaces, including hanging indents on wrapped continuations)
// as Present (native/bullets.odin).
@(test)
test_bullet_pdf_matches_present_levels_and_indents :: proc(t: ^testing.T) {
	layout: Bullet_Layout
	defer bullet_layout_destroy(&layout)

	long_item := strings.repeat("Width ", 24)
	defer delete(long_item)
	source := strings.concatenate({"Ordinary\r\n- First\n  • Nested\n    - Deep\n- ", long_item, "end"})
	defer delete(source)

	present_text := bullet_label(&layout, source, PRESENT_BODY.width)
	present_lines := strings.split_lines(present_text)
	defer delete(present_lines)

	// Scale the PDF wrap width proportionally to font size so line breaks match
	// Present's 24pt body width, allowing a direct line-by-line position comparison.
	scaled_w := (PRESENT_BODY.width - 32) * (exporter.BODY_FONT_PT / f32(24))
	pdf_lines, space_pt, err := exporter.layout_body(source, max_w = scaled_w)
	if !testing.expect_value(t, err, exporter.Error.None) {
		return
	}
	defer delete(pdf_lines)

	if !testing.expect_value(t, len(pdf_lines), len(present_lines)) {
		return
	}
	for pl, i in present_lines {
		lead := 0
		for lead < len(pl) && pl[lead] == ' ' {
			lead += 1
		}
		rest := pl[lead:]
		present_bullet := strings.has_prefix(rest, "• ")
		if present_bullet {
			rest = rest[len("• "):]
		}
		pdf_l := pdf_lines[i]
		testing.expect_value(t, pdf_l.is_bullet, present_bullet)
		testing.expect_value(t, pdf_l.indent, lead)
		testing.expect_value(t, pdf_l.text, rest)
		testing.expect(t, math.abs((pdf_l.x - exporter.MARGIN_X) / space_pt - f32(lead)) < 0.01)
	}
}
