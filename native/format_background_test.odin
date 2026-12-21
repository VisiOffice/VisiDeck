#+test
package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

@(private = "file")
TILE :: #load("../tests/fixtures/shape-tile.png", []u8)
@(private = "file")
MAGENTA :: dagda.Color{226, 52, 131, 255}

@(private = "file")
roles_in :: proc(w: ^Window) -> (counts: map[string]int) {
	counts = make(map[string]int, context.temp_allocator)
	for el in window_canvas(w).elements { counts[el.info.role] += 1 }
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
	return buf[:format_background_elements(w, buf)]
}

@(private = "file")
add_master_art :: proc(d: ^deck.Deck) {
	m := &d.masters[0]
	m.art.allocator = d.allocator
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {
		id = dagda.Object_Id(deck.MASTER_ID_START + 900), kind = .Rectangle, rect = {0, 0, 1_219_200, 685_800},
		fill = deck.color_from_rgba({20, 160, 40, 255}), outline = deck.color_transparent(),
	}})
}

// Design > Format Background… opens the dialog for the selected slide;
// each choice in it is one undo step and the slide shows it at once.
@(test)
test_format_background_dialog_sets_each_choice_undoably :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	roles := COMMAND_ROLES
	menus := COMMAND_MENU
	testing.expect_value(t, roles[.Format_Background], ROLE_FORMAT_BACKGROUND)
	testing.expect_value(t, menus[.Format_Background], Menu.Design)
	testing.expect_value(t, command_label(w, .Format_Background), FORMAT_BACKGROUND_LABEL)
	testing.expect(t, command_available(w, .Format_Background))
	testing.expect(t, !dialog_open(w))
	_, handled := menu_action(w, command_id(w, .Format_Background)^, .Local)
	testing.expect(t, handled)
	testing.expect(t, w.format_bg.open && dialog_open(w))
	s := deck.slide_by_id(&f.doc, w.selected)

	els := dialog_elements(w)
	for role in ([?]string{ROLE_BACKGROUND_PANEL, ROLE_BACKGROUND_MORE, ROLE_BACKGROUND_PICTURE_BUTTON, ROLE_BACKGROUND_FILL, ROLE_BACKGROUND_FIT, ROLE_BACKGROUND_HIDE, ROLE_BACKGROUND_RESET, ROLE_BACKGROUND_APPLY_ALL, ROLE_BACKGROUND_CLOSE, "background.swatch.accent1"}) {
		testing.expect(t, index_of(els, role) >= 0, role)
	}
	// Nothing to reset yet; More Colours… opens a full picker.
	testing.expect(t, els[index_of(els, ROLE_BACKGROUND_RESET)].disabled)
	picker := w.appearance.pickers[FB_PICKER]
	testing.expect_value(t, picker.kind, dagda.Color_Picker_Kind.Full)
	testing.expect_value(t, picker.id, fb_id(w, FB_ID_MORE))
	testing.expect_value(t, len(picker.swatches), len(FB_ROLES))

	// A theme swatch keeps its role.
	depth := deck.history_len(&f.doc)
	changed, ok := format_background_action(w, fb_id(w, FB_ID_SWATCH + 4))
	testing.expect(t, changed && ok)
	testing.expect_value(t, s.background, deck.solid_background(deck.color_scheme(.Accent1)))
	testing.expect_value(t, deck.history_len(&f.doc), depth + 1)
	canvas := window_canvas(w)
	testing.expect_value(t, w.shapes.graphics[deck.MAX_SLIDE_SHAPES].fill, deck.resolve_color(&f.doc, s, deck.color_scheme(.Accent1)))
	testing.expect(t, index_of(canvas.elements, ROLE_SLIDE, w.slide_id) >= 0)

	// More Colours…: a custom colour, and a theme swatch from the picker.
	result, taken := format_background_color(w, {picker_id = fb_id(w, FB_ID_MORE), kind = .Commit, color = dagda.Color{10, 20, 30, 255}})
	testing.expect(t, taken && result == .Accepted)
	testing.expect_value(t, s.background, deck.solid_background(deck.color_from_rgba({10, 20, 30, 255})))
	_, taken = format_background_color(w, {picker_id = fb_id(w, FB_ID_MORE), kind = .Commit, color = dagda.Color{1, 1, 1, 255}, swatch_id = fb_id(w, FB_ID_PICKER_SWATCH + 5)})
	testing.expect(t, taken)
	testing.expect_value(t, s.background, deck.solid_background(deck.color_scheme(.Accent2)))
	// Another picker's colour is not the dialog's.
	_, taken = format_background_color(w, {picker_id = 12345, kind = .Commit, color = dagda.Color{1, 1, 1, 255}})
	testing.expect(t, !taken)

	// Fill and Fit choose how the next picture is placed.
	testing.expect_value(t, w.format_bg.fit, deck.Background_Fit.Fill)
	format_background_action(w, fb_id(w, FB_ID_FIT))
	testing.expect_value(t, w.format_bg.fit, deck.Background_Fit.Fit)
	dialog_elements(w)
	testing.expect_value(t, w.notes_toggle[FB_TOGGLE_FIT].state, dagda.Toggle_State.On)
	testing.expect_value(t, w.notes_toggle[FB_TOGGLE_FILL].state, dagda.Toggle_State.Off)
	testing.expect(t, format_background_set(w, deck.picture_background({}, w.format_bg.fit), PERSON, TILE))
	testing.expect_value(t, s.background.fit, deck.Background_Fit.Fit)
	// With a picture, Fill re-places it in one step.
	depth = deck.history_len(&f.doc)
	format_background_action(w, fb_id(w, FB_ID_FILL))
	testing.expect_value(t, s.background.fit, deck.Background_Fit.Fill)
	testing.expect_value(t, deck.history_len(&f.doc), depth + 1)
	// A file that is not a picture changes nothing and says so.
	testing.expect(t, !format_background_set(w, deck.picture_background({}), PERSON, []u8{1, 2, 3, 4}))
	testing.expect_value(t, s.background.fit, deck.Background_Fit.Fill)

	// Hide Background Graphics is a check.
	changed, _ = format_background_action(w, fb_id(w, FB_ID_HIDE))
	testing.expect(t, changed && !s.show_master_shapes)
	dialog_elements(w)
	testing.expect_value(t, w.notes_toggle[FB_TOGGLE_HIDE].state, dagda.Toggle_State.On)
	format_background_action(w, fb_id(w, FB_ID_HIDE))
	testing.expect(t, s.show_master_shapes)

	// Apply to All is one step for the whole deck.
	order, count := deck.slide_order(&f.doc)
	depth = deck.history_len(&f.doc)
	changed, _ = format_background_action(w, fb_id(w, FB_ID_APPLY_ALL))
	testing.expect(t, changed)
	testing.expect_value(t, deck.history_len(&f.doc), depth + 1)
	for id in order[:count] { testing.expect_value(t, deck.slide_by_id(&f.doc, id).background, s.background) }
	testing.expect(t, command_run(w, .Undo, .Local))
	other := deck.slide_by_id(&f.doc, order[1])
	testing.expect_value(t, other.background.kind, deck.Background_Kind.Inherit)

	// Reset Background follows the layout again.
	changed, _ = format_background_action(w, fb_id(w, FB_ID_RESET))
	testing.expect(t, changed)
	testing.expect_value(t, s.background.kind, deck.Background_Kind.Inherit)
	testing.expect(t, dialog_elements(w)[index_of(dialog_elements(w), ROLE_BACKGROUND_RESET)].disabled)
	testing.expect(t, command_run(w, .Undo, .Local))
	testing.expect_value(t, s.background.kind, deck.Background_Kind.Picture)

	// A driver's choice is the agent's.
	format_background_action(w, fb_id(w, FB_ID_SWATCH))
	info, _ := deck.history_at(&f.doc, deck.history_len(&f.doc) - 1)
	testing.expect_value(t, info.actor, PERSON)

	// Escape and Close close it; Present closes it too.
	testing.expect(t, format_background_key(w, .Escape, {}))
	testing.expect(t, !w.format_bg.open && !dialog_open(w))
	testing.expect_value(t, w.appearance.pickers[FB_PICKER].kind, dagda.Color_Picker_Kind.None)
	testing.expect(t, command_run(w, .Format_Background, .Local))
	changed, _ = format_background_action(w, fb_id(w, FB_ID_CLOSE))
	testing.expect(t, changed && !w.format_bg.open)
	testing.expect(t, command_run(w, .Format_Background, .Local))
	testing.expect(t, present_enter(w, w.selected))
	testing.expect(t, !w.format_bg.open)
	testing.expect(t, !command_available(w, .Format_Background))
	testing.expect(t, present_exit(w))
}

// The slide's context menu opens the same dialog.
@(test)
test_format_background_from_slide_context_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	item := w.menus.objects.slide_items[int(Slide_Menu_Action.Format_Background)]
	testing.expect_value(t, item.info.role, "canvas.format_background")
	testing.expect_value(t, item.text, FORMAT_BACKGROUND_LABEL)
	testing.expect_value(t, w.menus.rows[SLIDE_MENU_ROW].target_id, w.slide_id)
	changed, handled := slide_menu_action(w, item.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, w.format_bg.open)
	testing.expect_value(t, w.format_bg.slide, w.selected)
}

// A picture background and master art draw behind the slide in the
// editor, the rail and Present, under a clear surface that keeps the
// slide's ID; a deck without them draws exactly the sheet it did before.
@(test)
test_backdrop_draws_on_every_surface :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	counts := roles_in(w)
	testing.expect_value(t, counts[ROLE_SLIDE_SHEET], 0)
	testing.expect_value(t, counts[ROLE_BACKGROUND_PICTURE], 0)
	testing.expect_value(t, counts["thumbnail.background_picture"], 0)

	s := deck.slide_by_id(&f.doc, w.selected)
	testing.expect(t, deck.set_slide_background(&f.doc, s.id, deck.picture_background({}), PERSON, TILE).changed)
	resolved := frame(t, &f)
	dagda.frame_destroy(&resolved)
	canvas := window_canvas(w)
	sheet := index_of(canvas.elements, ROLE_SLIDE_SHEET)
	picture := index_of(canvas.elements, ROLE_BACKGROUND_PICTURE)
	surface := index_of(canvas.elements, ROLE_SLIDE, w.slide_id)
	testing.expect(t, 0 <= sheet && sheet < picture && picture < surface)
	testing.expect_value(t, canvas.elements[surface].bounds, canvas.elements[sheet].bounds)
	testing.expect_value(t, canvas.elements[picture].bounds, canvas.elements[sheet].bounds)
	testing.expect_value(t, canvas.elements[picture].kind, dagda.Element_Kind.Image)
	// The clear surface has no graphic, so it draws nothing.
	for g in w.shapes.graphics { testing.expect(t, g.id != w.slide_id) }
	// The title and body sit on the picture, not on a filled field.
	testing.expect_value(t, (w.field_colors[0].background.? or_else {1, 1, 1, 1}).a, u8(0))
	// The rail draws the selected slide's picture too.
	testing.expect_value(t, roles_in(w)["thumbnail.background_picture"], 1)

	// Master art on every slide; Hide Background Graphics takes it off one.
	add_master_art(&f.doc)
	_, count := deck.slide_order(&f.doc)
	counts = roles_in(w)
	testing.expect_value(t, counts[ROLE_BACKGROUND_ART], 1)
	testing.expect_value(t, counts["thumbnail.background_art"], count)
	testing.expect(t, deck.set_hide_background_graphics(&f.doc, s.id, true, PERSON).changed)
	counts = roles_in(w)
	testing.expect_value(t, counts[ROLE_BACKGROUND_ART], 0)
	testing.expect_value(t, counts["thumbnail.background_art"], count - 1)

	// Present draws the backdrop on its own sheet.
	testing.expect(t, present_enter(w, s.id))
	counts = roles_in(w)
	testing.expect_value(t, counts["present.background_picture"], 1)
	testing.expect_value(t, counts["present.background_art"], 0)
	// Presenter View draws the current slide's picture and the next
	// slide's art, with IDs unique in the window.
	testing.expect(t, keyboard_action(w, {name = ROLE_PRESENT_SWAP_VIEW, origin = .Local}))
	testing.expect_value(t, w.present.view, Present_View.Presenter)
	counts = roles_in(w)
	testing.expect_value(t, counts["present.background_picture"], 1)
	testing.expect_value(t, counts["present.background_art"], 1)
	presenter, unique := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	testing.expect(t, unique)
	dagda.frame_destroy(&presenter)
	testing.expect(t, present_exit(w))

	// A solid colour of the slide's own needs no backdrop elements.
	testing.expect(t, deck.set_hide_background_graphics(&f.doc, s.id, false, PERSON).changed)
	f.doc.masters[0].art[0].kind = .Text_Box
	testing.expect(t, deck.set_slide_background(&f.doc, s.id, deck.solid_background(deck.color_from_rgba({9, 8, 7, 255})), PERSON).changed)
	clear(&f.doc.masters[0].art)
	counts = roles_in(w)
	testing.expect_value(t, counts[ROLE_SLIDE_SHEET], 0)
	// Graphic holds a surface since Dagda v0.17, so it is compared in print.
	testing.expect_value(t, fmt.tprint(w.shapes.graphics[deck.MAX_SLIDE_SHAPES]), fmt.tprint(sdlhost.Graphic{id = w.slide_id, fill = {9, 8, 7, 255}}))
	testing.expect_value(t, w.field_colors[0].background.? or_else {}, sdl.Color{9, 8, 7, 255})
}

// A PNG export shows the slide's colour, its picture filling or fitting
// the slide, and the master's art unless the slide hides it.
@(test)
test_backdrop_in_png_export :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Backdrop", "Other"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	id := order[0]
	render :: proc(t: ^testing.T, d: ^deck.Deck, id: deck.Slide_Id) -> ^image.Image {
		data, err := export_slide_png_bytes(d, id, {640, 360})
		defer delete(data)
		testing.expect_value(t, err, nil)
		img, _ := png.load_from_bytes(data, {.alpha_add_if_missing})
		return img
	}
	at :: proc(img: ^image.Image, x, y: int) -> dagda.Color {
		p := img.pixels[(y * img.width + x) * 4:]
		return {p[0], p[1], p[2], 255}
	}
	near :: proc(a, b: dagda.Color) -> bool {
		return abs(int(a.r) - int(b.r)) <= 3 && abs(int(a.g) - int(b.g)) <= 3 && abs(int(a.b) - int(b.b)) <= 3
	}
	teal := dagda.Color{0, 128, 128, 255}
	testing.expect(t, deck.set_slide_background(&d, id, deck.solid_background(deck.color_from_rgba(teal)), PERSON).changed)
	img := render(t, &d, id)
	testing.expect(t, near(at(img, 4, 350), teal))
	png.destroy(img)

	// Fill covers the slide; Fit leaves bands of the background colour.
	testing.expect(t, deck.set_slide_background(&d, id, deck.picture_background({}, .Fill), PERSON, TILE).changed)
	img = render(t, &d, id)
	testing.expect(t, near(at(img, 2, 2), MAGENTA))
	testing.expect(t, near(at(img, 320, 350), MAGENTA))
	png.destroy(img)
	testing.expect(t, deck.set_slide_background(&d, id, deck.picture_background(deck.picture_hash(TILE), .Fit), PERSON).changed)
	img = render(t, &d, id)
	testing.expect(t, near(at(img, 320, 2), deck.palette(d.theme).background))
	testing.expect(t, near(at(img, 320, 180), MAGENTA))
	png.destroy(img)

	add_master_art(&d)
	img = render(t, &d, id)
	testing.expect(t, near(at(img, 10, 10), {20, 160, 40, 255}))
	png.destroy(img)
	testing.expect(t, deck.set_hide_background_graphics(&d, id, true, PERSON).changed)
	img = render(t, &d, id)
	testing.expect(t, !near(at(img, 10, 10), {20, 160, 40, 255}))
	png.destroy(img)
	// Another slide still shows the master's art on the theme colour.
	img = render(t, &d, order[1])
	testing.expect(t, near(at(img, 10, 10), {20, 160, 40, 255}))
	testing.expect(t, near(at(img, 320, 350), deck.palette(d.theme).background))
	png.destroy(img)
}
