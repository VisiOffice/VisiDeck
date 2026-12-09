#+test
package main

import "core:strings"
import "core:testing"
import deck "../deck"
import "dagda:dagda"

CONTENT_TEST_FACE :: "Content Test Sans"

// content_test_pin has slides name CONTENT_TEST_FACE, as they do while
// the host draws in the desktop's font, with two families fontconfig is
// not asked about: one installed, one not.
content_test_pin :: proc() {
	content_font_stop()
	cf := &content_font
	cf.following = true
	cf.pinned = true
	cf.family_len = copy(cf.family[:], CONTENT_TEST_FACE)
	for name, i in ([2]string{"Installed Serif", "Missing Grotesk"}) {
		k := &cf.known[i]
		k.name_len = copy(k.name[:], name)
		k.installed = i == 0
	}
	cf.known_used = 2
}

content_test_family :: proc(families: []dagda.Text_Family_Entry, id: dagda.Object_Id) -> string {
	for entry in families {
		if entry.id == id && entry.family != "" { return entry.family }
	}
	return ""
}

// content_test_slide_text is every label of slide text in canvas: the
// slide's, thumbnails', Present's and the Slide Master view's.
content_test_slide_text :: proc(el: dagda.Canvas_Element) -> bool {
	if el.kind != .Label || el.text == "" { return false }
	role := el.info.role
	for prefix in ([?]string{"slide.", "thumbnail.", "present.", "shape.", "background.", "footer.", "master."}) {
		if strings.has_prefix(role, prefix) { return true }
	}
	return false
}

// While the host draws in the desktop's font, every label of slide text
// names a family: the deck's when it is installed, else the face slides
// had. The chrome's labels name none, so they take the desktop's font.
@(test)
test_content_font_names_a_face_for_all_slide_text :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	defer content_font_stop()
	w := &f.window
	content_test_deck(t, w)
	content_test_pin()

	check :: proc(t: ^testing.T, w: ^Window, canvas: dagda.Canvas, families: []dagda.Text_Family_Entry, want: string, place: string) -> int {
		seen := 0
		for el in canvas.elements {
			family := content_test_family(families, el.info.id)
			if content_test_slide_text(el) {
				// Art text has never taken the deck's font: it stays in the slide face.
				expected := strings.has_suffix(el.info.role, "background_text") ? CONTENT_TEST_FACE : want
				testing.expectf(t, family == expected, "%s: %q (%q) is drawn in %q, not %q", place, el.info.role, el.text, family, expected)
				seen += 1
			} else if el.kind == .Label && (el.info.id == w.status_id || el.info.role == "deck.save_status") {
				testing.expectf(t, family == "", "%s: the chrome label %q names %q", place, el.info.role, family)
			}
		}
		return seen
	}
	editor :: proc(t: ^testing.T, w: ^Window, want: string) {
		canvas := window_canvas(w)
		// Title, body, box, shape, art and footer, on the slide and its thumbnail.
		testing.expectf(t, check(t, w, canvas, w.text_families, want, "editor") >= 12, "the editor shows slide text")
	}
	editor(t, w, CONTENT_TEST_FACE)

	// A family the deck names is kept when it is installed.
	testing.expect(t, deck.set_default_font(w.doc, "Installed Serif", PERSON).changed)
	editor(t, w, "Installed Serif")
	// One that is not installed is drawn in the slide face, as it was
	// before the host followed the desktop.
	testing.expect(t, deck.set_default_font(w.doc, "Missing Grotesk", PERSON).changed)
	editor(t, w, CONTENT_TEST_FACE)

	// Present and Presenter View.
	w.presenting = true
	w.present.slide = w.selected
	canvas := window_canvas(w)
	testing.expect(t, check(t, w, canvas, w.text_families, CONTENT_TEST_FACE, "Present") >= 6)
	w.present.view = .Presenter
	canvas = window_canvas(w)
	testing.expect(t, check(t, w, canvas, w.text_families, CONTENT_TEST_FACE, "Presenter View") >= 1)
	w.present.view = .Audience
	w.presenting = false

	// The Slide Master view's text boxes, art text and prompts.
	testing.expect(t, master_view_open(w))
	canvas = window_canvas(w)
	testing.expect(t, check(t, w, canvas, w.text_families, CONTENT_TEST_FACE, "Slide Master") >= 1)
	_ = master_view_toggle(w)

	// Without the desktop's font the slides name what they always did.
	content_font_stop()
	canvas = window_canvas(w)
	for el in canvas.elements {
		if content_test_slide_text(el) {
			testing.expect_value(t, content_test_family(w.text_families, el.info.id), "Missing Grotesk" if el.info.role != "slide.background_text" && el.info.role != "thumbnail.background_text" else "")
		}
	}
}

// The chrome's sizes are Omarchy's while the host follows the desktop's
// font, and the host is asked to follow it and size its menus to match.
@(test)
test_content_font_chrome_sizes_follow_omarchy :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.control_px, CONTROL_FONT_BASE)
	app := window_app(w)
	testing.expect(t, !app.follow_desktop_font)
	testing.expect_value(t, app.chrome_font.size, 0)

	w.desktop.follow_font = true
	w.desktop.body_px, w.desktop.small_px = 12, 11
	defer w.desktop.follow_font = false
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.control_px, 12)
	testing.expect_value(t, w.chrome.small_px, 11)
	app = window_app(w)
	testing.expect(t, app.follow_desktop_font)
	testing.expect_value(t, app.chrome_font.size, 12)
}

@(test)
test_omarchy_font_sizes_follow_the_shell :: proc(t: ^testing.T) {
	body, small, ok := omarchy_parse_font_sizes("")
	testing.expect(t, !ok)
	testing.expect_value(t, body, 12)
	testing.expect_value(t, small, 11)
	body, small, ok = omarchy_parse_font_sizes("[bar]\nbase-size = 30\n[font]\n# base\nbase-size = 14 # px\n# body = 9\n[popups]\nbody = 40\n")
	testing.expect(t, ok)
	testing.expect_value(t, body, 14)
	testing.expect_value(t, small, 13)
	body, small, ok = omarchy_parse_font_sizes("[font]\nbase-size = 12\nbody = 13\nbody-small = 10\n")
	testing.expect_value(t, body, 13)
	testing.expect_value(t, small, 10)
	body, small, ok = omarchy_parse_font_sizes("[font]\nbase-size = \"big\"\nbody = 0\n")
	testing.expect(t, !ok)
	testing.expect_value(t, body, 12)
}

// content_test_deck gives the selected slide text of every kind: title,
// body, a text box, shape text, the master's art text and a footer.
content_test_deck :: proc(t: ^testing.T, w: ^Window) {
	s := deck.slide_by_id(w.doc, w.selected)
	testing.expect(t, deck.commit(w.doc, deck.target_of(deck.field_snapshot(s, deck.title_field(s))), "Title words", PERSON).changed)
	testing.expect(t, deck.commit(w.doc, deck.target_of(deck.field_snapshot(s, deck.body_field(s))), "Body words", PERSON).changed)
	box_id, berr := deck.insert_text_box(w.doc, s.id, {1_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	bsnap, _ := deck.snapshot(w.doc, box_id)
	testing.expect(t, deck.commit(w.doc, deck.target_of(bsnap), "Box words", PERSON).changed)
	shape_id, serr := deck.insert_shape(w.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, serr, deck.Error.None)
	_, sh, _ := deck.find_shape(w.doc, shape_id)
	testing.expect(t, deck.commit(w.doc, {shape_id, sh.revision}, "Shape words", PERSON).changed)
	m := &w.doc.masters[0]
	m.art.allocator = w.doc.allocator
	art := deck.Shape{
		id = dagda.Object_Id(deck.MASTER_ID_START + 902), kind = .Rectangle, rect = {6_000_000, 100_000, 3_000_000, 600_000},
		fill = deck.color_from_rgba({20, 160, 40, 255}), outline = deck.color_transparent(), has_text = true,
	}
	art.text.text = transmute([]u8)strings.clone("Art words", w.doc.allocator)
	append(&m.art, deck.Art_Object{kind = .Shape, shape = art})
	testing.expect(t, deck.apply_header_footer_to_all(w.doc, s.id, deck.Header_Footer{flags = deck.FOOTER_SHOW_FOOTER, footer_text = transmute([]u8)string("Footer words")}, PERSON).changed)
}
