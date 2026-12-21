#+test
package main

import "core:image"
import "core:image/png"
import "core:testing"
import "dagda:dagda"
import deck "../deck"
import exporter "../export"

@(private = "file")
TODAY :: deck.Calendar_Date{2026, 12, 8}

@(private = "file")
elements_with :: proc(w: ^Window, role: string) -> (found: [dynamic]dagda.Canvas_Element) {
	found = make([dynamic]dagda.Canvas_Element, context.temp_allocator)
	for el in window_canvas(w).elements { if el.info.role == role { append(&found, el) } }
	return
}

@(private = "file")
index_of :: proc(elements: []dagda.Canvas_Element, role: string, id: dagda.Object_Id = 0) -> int {
	for el, i in elements {
		if el.info.role == role && (id == 0 || el.info.id == id) { return i }
	}
	return -1
}

@(private = "file")
dialog_elements :: proc(w: ^Window) -> []dagda.Canvas_Element {
	window_canvas(w)
	buf := make([]dagda.Canvas_Element, 64, context.temp_allocator)
	return buf[:header_footer_elements(w, buf)]
}

@(private = "file")
settings :: proc(flags: u8, footer := "", date := "", format := deck.Date_Format.ISO) -> deck.Header_Footer {
	return {flags = flags, date_format = format, date_text = transmute([]u8)date, footer_text = transmute([]u8)footer}
}

// Insert > Header & Footer…, Date and Time… and Slide Number… open the
// dialog for the selected slide; its choices take effect on Apply (this
// slide) or Apply to All (every slide), each one undo step, and Cancel or
// Escape close it changing nothing.
@(test)
test_header_footer_dialog :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	roles := COMMAND_ROLES
	menus := COMMAND_MENU
	want_roles := [3]string{ROLE_HEADER_FOOTER_MENU, ROLE_DATE_TIME_MENU, ROLE_SLIDE_NUMBER_MENU}
	want_labels := [3]string{HEADER_FOOTER_LABEL, DATE_TIME_LABEL, SLIDE_NUMBER_LABEL}
	for command, i in ([3]Command{.Header_Footer, .Date_Time, .Slide_Number}) {
		testing.expect_value(t, menus[command], Menu.Insert)
		testing.expect_value(t, roles[command], want_roles[i])
		testing.expect_value(t, command_label(w, command), want_labels[i])
		testing.expect(t, command_available(w, command))
		testing.expect(t, command_id(w, command)^ != 0)
	}
	testing.expect(t, !dialog_open(w))

	// Slide Number… opens the dialog at the slide number.
	_, handled := menu_action(w, command_id(w, .Slide_Number)^, .Local)
	testing.expect(t, handled)
	testing.expect(t, w.hf.open && dialog_open(w))
	testing.expect_value(t, w.hf.slide, w.selected)
	els := dialog_elements(w)
	for role in ([?]string{ROLE_HF_PANEL, ROLE_HF_DATE, ROLE_HF_AUTO, ROLE_HF_FIXED, ROLE_HF_DATE_TEXT, ROLE_HF_NUMBER, ROLE_HF_FOOTER, ROLE_HF_FOOTER_TEXT, ROLE_HF_NOT_ON_TITLE, ROLE_HF_PREVIEW, ROLE_HF_APPLY, ROLE_HF_APPLY_ALL, ROLE_HF_CANCEL, "header_footer.format.long", "header_footer.preview.number"}) {
		testing.expect(t, index_of(els, role) >= 0, role)
	}
	scope := w.chrome.scopes[len(w.chrome.scope_ids)]
	testing.expect_value(t, scope.initial, hf_id(w, HF_ID_NUMBER))
	testing.expect_value(t, scope.kind, dagda.Focus_Scope_Kind.Modal)
	// The two fields are editable while the dialog is open.
	window_canvas(w)
	testing.expect_value(t, w.editable[len(w.editable) - HF_FIELD_SLOTS_FROM_END], hf_id(w, HF_ID_DATE_TEXT))
	testing.expect_value(t, w.editable[len(w.editable) - HF_FIELD_SLOTS_FROM_END + 1], hf_id(w, HF_ID_FOOTER_TEXT))
	// Each format button shows today's date in that format.
	buf: [32]u8
	long := els[index_of(els, "header_footer.format.long")]
	testing.expect_value(t, long.text, deck.format_date(buf[:], exporter.local_today(), .Long))

	// Everything starts off; the preview shows nothing on.
	els = dialog_elements(w)
	testing.expect_value(t, w.notes_toggle[HF_TOGGLE_NUMBER].state, dagda.Toggle_State.Off)
	testing.expect_value(t, w.notes_toggle[HF_TOGGLE_AUTO].state, dagda.Toggle_State.On)
	preview_number := els[index_of(els, "header_footer.preview.number")].info.id
	graphic_fill :: proc(w: ^Window, id: dagda.Object_Id) -> dagda.Color {
		for g in w.shapes.graphics { if g.id == id { return g.fill } }
		return {}
	}
	testing.expect_value(t, graphic_fill(w, preview_number).a, u8(0))

	// Turn on the number, a footer typed in its field, and a long date.
	changed, ok := header_footer_action(w, hf_id(w, HF_ID_NUMBER))
	testing.expect(t, changed && ok)
	accepted, taken := header_footer_commit(w, hf_id(w, HF_ID_FOOTER_TEXT), "Quarterly review")
	testing.expect(t, accepted && taken)
	accepted, taken = header_footer_commit(w, hf_id(w, HF_ID_FOOTER_TEXT), "two\nlines")
	testing.expect(t, taken && !accepted)
	header_footer_action(w, hf_id(w, HF_ID_FORMAT + int(deck.Date_Format.Long)))
	els = dialog_elements(w)
	testing.expect_value(t, w.notes_toggle[HF_TOGGLE_NUMBER].state, dagda.Toggle_State.On)
	testing.expect_value(t, w.notes_toggle[HF_TOGGLE_FOOTER].state, dagda.Toggle_State.On)
	testing.expect_value(t, w.notes_toggle[HF_TOGGLE_DATE].state, dagda.Toggle_State.On)
	testing.expect_value(t, w.notes_toggle[HF_TOGGLE_FORMAT + int(deck.Date_Format.Long)].state, dagda.Toggle_State.On)
	testing.expect_value(t, els[index_of(els, ROLE_HF_FOOTER_TEXT)].text, "Quarterly review")
	testing.expect_value(t, graphic_fill(w, preview_number), w.chrome.tokens.accent)
	// Nothing has changed in the deck yet.
	testing.expect_value(t, deck.history_len(&f.doc), 0)

	// Apply: this slide only, one step, and the dialog closes.
	s := deck.slide_by_id(&f.doc, w.selected)
	changed, _ = header_footer_action(w, hf_id(w, HF_ID_APPLY))
	testing.expect(t, changed)
	testing.expect(t, !w.hf.open && !dialog_open(w))
	testing.expect_value(t, deck.history_len(&f.doc), 1)
	testing.expect(t, s.has_footer_override)
	testing.expect_value(t, s.footer.flags, deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO | deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER)
	testing.expect_value(t, s.footer.date_format, deck.Date_Format.Long)
	info, _ := deck.history_at(&f.doc, 0)
	testing.expect_value(t, info.actor, PERSON)

	// Reopening shows the slide's settings; a fixed date, then Apply to All.
	testing.expect(t, command_run(w, .Header_Footer, .Local))
	testing.expect(t, w.hf.flags & deck.FOOTER_SHOW_FOOTER != 0)
	testing.expect_value(t, string(w.hf.footer_buf[:w.hf.footer_len]), "Quarterly review")
	accepted, _ = header_footer_commit(w, hf_id(w, HF_ID_DATE_TEXT), "Board meeting")
	testing.expect(t, accepted && !w.hf.auto)
	header_footer_action(w, hf_id(w, HF_ID_NOT_ON_TITLE))
	changed, _ = header_footer_action(w, hf_id(w, HF_ID_APPLY_ALL))
	testing.expect(t, changed && !w.hf.open)
	testing.expect_value(t, deck.history_len(&f.doc), 2)
	testing.expect(t, !s.has_footer_override)
	testing.expect_value(t, string(f.doc.footer.date_text), "Board meeting")
	testing.expect(t, f.doc.footer.flags & deck.FOOTER_DONT_SHOW_ON_TITLE != 0)
	testing.expect(t, command_run(w, .Undo, .Local))
	testing.expect(t, s.has_footer_override)
	testing.expect(t, deck.header_footer_is_empty(f.doc.footer))

	// Cancel and Escape change nothing; Present closes the dialog.
	testing.expect(t, command_run(w, .Date_Time, .Local))
	testing.expect_value(t, w.hf.focus, Header_Footer_Focus.Date)
	header_footer_action(w, hf_id(w, HF_ID_NUMBER))
	changed, _ = header_footer_action(w, hf_id(w, HF_ID_CANCEL))
	testing.expect(t, changed && !w.hf.open)
	testing.expect(t, command_run(w, .Header_Footer, .Local))
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.hf.open)
	testing.expect_value(t, deck.history_len(&f.doc), 1)
	testing.expect(t, command_run(w, .Header_Footer, .Local))
	testing.expect(t, present_enter(w, w.selected))
	testing.expect(t, !w.hf.open)
	testing.expect(t, !command_available(w, .Header_Footer))
	testing.expect(t, present_exit(w))
	// The fields go back to the slide's tables once it closes.
	window_canvas(w)
	testing.expect(t, w.editable[len(w.editable) - HF_FIELD_SLOTS_FROM_END] != hf_id(w, HF_ID_DATE_TEXT))
}

// The date, footer and slide number draw in the editor (under a clear
// surface that keeps the slide's ID), on every thumbnail, in Present and
// both of Presenter View's slides; a deck without them draws none.
@(test)
test_header_footer_draws_on_every_surface :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	for role in ([?]string{ROLE_SLIDE_FOOTER, ROLE_SLIDE_NUMBER, ROLE_SLIDE_DATE, ROLE_SLIDE_SHEET, "thumbnail.slide_footer", "thumbnail.slide_number"}) {
		testing.expect_value(t, len(elements_with(w, role)), 0)
	}
	for _ in 0 ..< 2 {
		_, err := deck.add_slide(&f.doc, "More", PERSON)
		testing.expect_value(t, err, deck.Error.None)
	}
	order, count := deck.slide_order(&f.doc)
	// The first slide is a title slide, the second hidden: numbers still count it.
	testing.expect(t, deck.set_slide_hidden(&f.doc, order[1], true, PERSON).changed)
	all := settings(deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_SHOW_DATE | deck.FOOTER_DONT_SHOW_ON_TITLE, "Quarterly review", "Board meeting")
	testing.expect(t, deck.apply_header_footer_to_all(&f.doc, order[0], all, PERSON).changed)

	// The title slide shows none; select the next one.
	testing.expect_value(t, len(elements_with(w, ROLE_SLIDE_FOOTER)), 0)
	w.selected = order[1]
	canvas := window_canvas(w)
	footer := index_of(canvas.elements, ROLE_SLIDE_FOOTER)
	number := index_of(canvas.elements, ROLE_SLIDE_NUMBER)
	date := index_of(canvas.elements, ROLE_SLIDE_DATE)
	sheet := index_of(canvas.elements, ROLE_SLIDE_SHEET)
	surface := index_of(canvas.elements, ROLE_SLIDE, w.slide_id)
	testing.expect(t, 0 <= sheet && sheet < date && date < footer && footer < number && number < surface)
	testing.expect_value(t, canvas.elements[footer].text, "Quarterly review")
	testing.expect_value(t, canvas.elements[number].text, "2")
	testing.expect_value(t, canvas.elements[date].text, "Board meeting")
	testing.expect_value(t, canvas.elements[footer].kind, dagda.Element_Kind.Label)
	slide := editor_slide_bounds(w)
	testing.expect_value(t, canvas.elements[number].bounds, deck.slide_bounds(deck.DEFAULT_SLIDE_NUMBER_RECT, slide, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}))
	testing.expect_value(t, canvas.elements[footer].bounds, deck.slide_bounds(deck.DEFAULT_FOOTER_RECT, slide, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}))
	// Right-aligned number, centred footer, in a small size.
	for style in w.label_styles {
		if style.id == canvas.elements[number].info.id {
			testing.expect_value(t, style.style.align.? or_else .Left, dagda.Label_H_Align.Right)
			testing.expect(t, (style.style.font_size.? or_else 99) < 20)
		}
		if style.id == canvas.elements[footer].info.id {
			testing.expect_value(t, style.style.align.? or_else .Left, dagda.Label_H_Align.Center)
		}
	}
	// The rail shows them on every slide but the title slide.
	testing.expect_value(t, len(elements_with(w, "thumbnail.slide_footer")), count - 1)
	numbers := elements_with(w, "thumbnail.slide_number")
	testing.expect_value(t, len(numbers), count - 1)
	if len(numbers) > 0 { testing.expect_value(t, numbers[len(numbers) - 1].text, "4") }
	resolved, unique := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	testing.expect(t, unique)
	dagda.frame_destroy(&resolved)

	// An auto date shows today's date.
	auto := settings(deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO, format = .ISO)
	testing.expect(t, deck.set_slide_header_footer(&f.doc, order[1], auto, PERSON).changed)
	dates := elements_with(w, ROLE_SLIDE_DATE)
	testing.expect_value(t, len(dates), 1)
	buf: [32]u8
	testing.expect_value(t, dates[0].text, deck.format_date(buf[:], exporter.local_today(), .ISO))
	testing.expect_value(t, len(elements_with(w, ROLE_SLIDE_NUMBER)), 0)

	// Present and Presenter View draw them on their own sheets.
	testing.expect(t, present_enter(w, order[2]))
	testing.expect_value(t, len(elements_with(w, "present.slide_footer")), 1)
	presented := elements_with(w, "present.slide_number")
	testing.expect_value(t, len(presented), 1)
	if len(presented) == 1 { testing.expect_value(t, presented[0].text, "3") }
	testing.expect(t, keyboard_action(w, {name = ROLE_PRESENT_SWAP_VIEW, origin = .Local}))
	testing.expect_value(t, w.present.view, Present_View.Presenter)
	presented = elements_with(w, "present.slide_number")
	testing.expect_value(t, len(presented), 2)
	if len(presented) == 2 {
		testing.expect_value(t, presented[0].text, "3")
		testing.expect_value(t, presented[1].text, "4")
	}
	presenter, ok := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok)
	dagda.frame_destroy(&presenter)
	testing.expect(t, present_exit(w))

	// Undo takes them all away again.
	testing.expect(t, command_run(w, .Undo, .Local))
	testing.expect(t, command_run(w, .Undo, .Local))
	testing.expect_value(t, len(elements_with(w, "thumbnail.slide_footer")), 0)
	testing.expect_value(t, len(elements_with(w, ROLE_SLIDE_SHEET)), 0)
}

// A PNG export draws the footer and slide number in their places, and a
// slide without them is exactly what it was.
@(test)
test_header_footer_in_png_export :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Footer", "Other"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	id := order[1]
	render :: proc(t: ^testing.T, d: ^deck.Deck, id: deck.Slide_Id) -> ^image.Image {
		data, err := export_slide_png_bytes(d, id, {640, 360}, today = TODAY)
		defer delete(data)
		testing.expect_value(t, err, nil)
		img, _ := png.load_from_bytes(data, {.alpha_add_if_missing})
		return img
	}
	// Pixels that differ from the background inside a slide rectangle.
	inked :: proc(img: ^image.Image, r: deck.Box_Rect) -> int {
		box := deck.slide_bounds(r, {0, 0, f32(img.width), f32(img.height)}, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
		bg := img.pixels[:4]
		n := 0
		for y in int(box.y) ..< int(box.y + box.height) {
			for x in int(box.x) ..< int(box.x + box.width) {
				p := img.pixels[(y * img.width + x) * 4:]
				if abs(int(p[0]) - int(bg[0])) + abs(int(p[1]) - int(bg[1])) + abs(int(p[2]) - int(bg[2])) > 60 { n += 1 }
			}
		}
		return n
	}
	before := render(t, &d, id)
	defer png.destroy(before)
	testing.expect_value(t, inked(before, deck.DEFAULT_FOOTER_RECT), 0)
	testing.expect_value(t, inked(before, deck.DEFAULT_SLIDE_NUMBER_RECT), 0)

	testing.expect(t, deck.apply_header_footer_to_all(&d, id, settings(deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER, "Quarterly review"), PERSON).changed)
	after := render(t, &d, id)
	defer png.destroy(after)
	testing.expect(t, inked(after, deck.DEFAULT_FOOTER_RECT) > 20)
	testing.expect(t, inked(after, deck.DEFAULT_SLIDE_NUMBER_RECT) > 5)
	testing.expect_value(t, inked(after, deck.DEFAULT_DATE_RECT), 0)
	// The number sits at the right of its box.
	right := deck.DEFAULT_SLIDE_NUMBER_RECT
	right.x += right.width / 2
	right.width /= 2
	testing.expect_value(t, inked(after, right), inked(after, deck.DEFAULT_SLIDE_NUMBER_RECT))

	// Back to none: the same pixels as before.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	again := render(t, &d, id)
	defer png.destroy(again)
	testing.expect(t, string(again.pixels[:]) == string(before.pixels[:]))
}
