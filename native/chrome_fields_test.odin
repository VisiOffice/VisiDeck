#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
field_size :: proc(w: ^Window, id: dagda.Object_Id) -> (f32, bool) {
	for s in w.field_styles {
		if s.id == id && id != 0 { return s.font_size.? }
	}
	return 0, false
}

// Chrome text fields (#99) are drawn at the chrome's control text size, at
// Omarchy's type sizes and VisiDeck's own; slide text keeps its sizes.
@(test)
test_chrome_fields_take_the_control_text_size :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer chrome_test_unfollow(w)
	window_canvas(w)
	// No chrome field open: nothing is sized, so slide fields keep theirs.
	for s in w.field_styles { testing.expect_value(t, s.id, dagda.Object_Id(0)) }

	_, handled := menu_action(w, command_id(w, .Insert_Comment)^, .Local)
	testing.expect(t, handled && w.comments.open)
	for body in ([?]f32{0, 11, 14}) {
		if body > 0 {
			chrome_test_face(w, CHROME_TEST_SANS, body, body - 1)
		} else {
			chrome_test_unfollow(w)
			chrome_refresh_tokens(w)
		}
		window_canvas(w)
		buf: [64]dagda.Canvas_Element
		_ = comments_elements(w, buf[:])
		want := body > 0 ? body : CONTROL_FONT_BASE
		testing.expect_value(t, w.chrome.control_px, want)
		px, ok := field_size(w, cm_id(w, CM_ID_INPUT))
		testing.expect(t, ok)
		testing.expect_value(t, px, want)
		style, styled := chrome_test_label_style(w, cm_id(w, CM_ID_INPUT))
		testing.expect(t, styled && (style.font_size.? or_else 0) == want)
		testing.expect_value(t, chrome_field_px(w), want)
		for id in w.editable[:len(w.editable) - CHROME_FIELD_SLOTS] {
			_, slide_sized := field_size(w, id)
			testing.expect(t, !slide_sized)
		}
	}
}
