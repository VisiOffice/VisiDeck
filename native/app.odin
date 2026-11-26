// The Linux native VisiDeck window: an outline of slide titles beside a
// fixed-aspect canvas showing the selected slide's headline.
//
// Ownership. The deck owns every title's committed text, its revision
// and the undo history. This window never keeps a copy: each layout
// borrows the text straight from the deck, and the deck's observer
// triggers a new layout after every change, whoever made it. What the
// window does own is view state only: which slide is selected, which
// view has keyboard focus, and one dagda.Text_Session holding the
// caret, the selection and any temporary IME composition.
//
// Both views show the same object. An outline row and the canvas
// headline for one slide carry the deck's own title ID and role, so a
// caller resolving either view reaches the same title.
package main

import "core:c"
import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

DESKTOP_AUTHOR :: deck.Author_Id(1)

OUTLINE_WIDTH :: f32(300)
OUTLINE_TEXT_PX :: f32(18)
OUTLINE_TEXT_INSET :: f32(40)

CANVAS_SIZE :: dagda.Size{width = 960, height = 540}
HEADLINE_BOUNDS :: dagda.Rect{x = 80, y = 60, width = 800, height = 96}
HEADLINE_TEXT_PX :: f32(48)
HEADLINE_TEXT_INSET :: f32(20)

View_Id :: enum {
	None,
	Outline,
	Canvas,
}

// One view's resolved frame and where it sits in the window. Dagda
// resolves a frame as if its viewport started at the window's top-left
// corner, so element bounds are relative to origin.
Pane :: struct {
	origin: dagda.Point,
	size:   dagda.Size,
	frame:  dagda.Frame,
}

App :: struct {
	doc:                     ^deck.Deck,
	actor:                   deck.Actor,
	// View state.
	selected:                deck.Slide_Id,
	focus:                   View_Id,
	session:                 dagda.Text_Session,
	// Host.
	window:                  ^sdl.Window,
	renderer:                ^sdl.Renderer,
	font:                    sdlhost.Font,
	outline:                 Pane,
	canvas:                  Pane,
	// Room for a row per slide of the largest deck. app_layout fills
	// the first outline_count and the outline is resolved from those.
	outline_elements:        [deck.MAX_SLIDES]dagda.Element,
	outline_count:           int,
	canvas_elements:         [1]dagda.Canvas_Element,
	needs_redraw:            bool,
	needs_clear_composition: bool,
	has_text_input_area:     bool,
	last_text_input_area:    sdl.Rect,
	last_text_input_cursor:  c.int,
	status_buf:              [160]u8,
	status:                  string,
}

app_init :: proc(app: ^App, doc: ^deck.Deck, width, height: c.int) -> bool {
	app^ = {}
	app.doc = doc
	app.actor = {author = DESKTOP_AUTHOR, origin = .Human}
	order, count := deck.slide_order(doc)
	if count == 0 {
		fmt.eprintln("the deck has no slides")
		return false
	}
	app.selected = order[0]

	if !sdlhost.font_init(&app.font) {
		return false
	}
	if !sdl.Init({.VIDEO}) {
		fmt.eprintf("SDL_Init failed: %s\n", sdl.GetError())
		sdlhost.font_destroy(&app.font)
		return false
	}
	if !sdl.CreateWindowAndRenderer("VisiDeck", width, height, {.RESIZABLE}, &app.window, &app.renderer) {
		fmt.eprintf("SDL_CreateWindowAndRenderer failed: %s\n", sdl.GetError())
		sdl.Quit()
		sdlhost.font_destroy(&app.font)
		return false
	}
	dagda.text_session_init(&app.session, selected_title(app).text)
	if !deck.add_observer(doc, app_on_deck_change, app) {
		fmt.eprintln("deck has no free observer slot")
		app_destroy(app)
		return false
	}
	app_set_status(app, "Click a title to edit it")
	if !app_layout(app) {
		app_destroy(app)
		return false
	}
	return true
}

app_destroy :: proc(app: ^App) {
	if app.doc != nil {
		deck.remove_observer(app.doc, app_on_deck_change, app)
	}
	if app.window != nil && sdl.TextInputActive(app.window) {
		_ = sdl.StopTextInput(app.window)
	}
	dagda.frame_destroy(&app.outline.frame)
	dagda.frame_destroy(&app.canvas.frame)
	dagda.text_session_destroy(&app.session)
	// Glyph textures belong to the renderer, so they go first.
	sdlhost.font_destroy_textures(&app.font)
	sdlhost.font_destroy(&app.font)
	if app.renderer != nil {
		sdl.DestroyRenderer(app.renderer)
	}
	if app.window != nil {
		sdl.DestroyWindow(app.window)
	}
	sdl.Quit()
	app^ = {}
}

app_set_status :: proc(app: ^App, format: string, args: ..any) {
	app.status = fmt.bprintf(app.status_buf[:], format, ..args)
	app.needs_redraw = true
}

// selected_title borrows the selected slide's title from the deck. The
// text is valid until that title next changes, so callers read it
// again after any commit or undo instead of holding on to it.
selected_title :: proc(app: ^App) -> deck.Title_Snapshot {
	snap, _ := deck.find_title(app.doc, app.selected, deck.ROLE_TITLE)
	return snap
}

// app_layout rebuilds both views from the deck. Every element borrows
// its text from the deck, so this runs after each deck change, before
// anything reads the frames again.
app_layout :: proc(app: ^App) -> bool {
	w, h: c.int
	sdl.GetWindowSize(app.window, &w, &h)
	outline_width := min(OUTLINE_WIDTH, f32(w))
	app.outline.origin = {}
	app.outline.size = {width = outline_width, height = f32(h)}
	app.canvas.origin = {x = outline_width}
	app.canvas.size = {width = f32(w) - outline_width, height = f32(h)}

	// The order is a copy, taken once per layout: one row per slide the
	// deck holds now, and no row for the unused entries after count.
	order, count := deck.slide_order(app.doc)
	for slide, i in order[:count] {
		snap, _ := deck.find_title(app.doc, slide, deck.ROLE_TITLE)
		app.outline_elements[i] = {info = snap.object, kind = .Button, text = snap.text}
	}
	app.outline_count = count
	selected := selected_title(app)
	app.canvas_elements[0] = {info = selected.object, kind = .Label, text = selected.text, bounds = HEADLINE_BOUNDS}

	dagda.frame_destroy(&app.outline.frame)
	dagda.frame_destroy(&app.canvas.frame)
	outline_ok, canvas_ok: bool
	app.outline.frame, outline_ok = dagda.resolve({elements = app.outline_elements[:app.outline_count]}, app.outline.size)
	app.canvas.frame, canvas_ok = dagda.resolve_canvas({size = CANVAS_SIZE, elements = app.canvas_elements[:]}, app.canvas.size)

	// The committed text may have changed under the caret.
	dagda.text_session_sync(&app.session, selected.text)
	app.needs_redraw = true
	return outline_ok && canvas_ok
}

// The deck calls this after every commit, undo and reorder, including
// ones this window did not make. It only reads the deck.
app_on_deck_change :: proc(user_data: rawptr, event: deck.Event) {
	app := (^App)(user_data)
	app_layout(app)
}

pane_of :: proc(app: ^App, view: View_Id) -> ^Pane {
	return view == .Canvas ? &app.canvas : &app.outline
}

pane_local :: proc(pane: ^Pane, p: dagda.Point) -> dagda.Point {
	return {x = p.x - pane.origin.x, y = p.y - pane.origin.y}
}

pane_contains :: proc(pane: ^Pane, p: dagda.Point) -> bool {
	return dagda.contains({x = pane.origin.x, y = pane.origin.y, width = pane.size.width, height = pane.size.height}, p)
}

// view_element finds a title in one view and returns it with bounds
// in window coordinates.
view_element :: proc(app: ^App, view: View_Id, id: dagda.Object_Id) -> (dagda.Resolved_Element, bool) {
	pane := pane_of(app, view)
	element, found := dagda.find(pane.frame, id)
	if !found {
		return {}, false
	}
	element.bounds.x += pane.origin.x
	element.bounds.y += pane.origin.y
	return element, true
}

caret_to_end :: proc(app: ^App) {
	dagda.move_end(&app.session, selected_title(app).text)
}

cancel_composition :: proc(app: ^App) {
	if dagda.cancel_composition(&app.session) {
		app.needs_clear_composition = true
		app.needs_redraw = true
	}
}

app_focus :: proc(app: ^App, view: View_Id) {
	if app.focus == view {
		return
	}
	cancel_composition(app)
	app.focus = view
	if view != .None {
		caret_to_end(app)
	}
	app.needs_redraw = true
}

app_select :: proc(app: ^App, slide: deck.Slide_Id) -> bool {
	if slide == app.selected {
		return true
	}
	cancel_composition(app)
	app.selected = slide
	ok := app_layout(app)
	caret_to_end(app)
	return ok
}

// Activating an outline row selects its slide and focuses that row,
// with the caret at the end when the row was not already being
// edited. A pointer click then moves the caret to where it landed. This is a dagda.Action_Handler, so a pointer click and an
// invoke by object ID arrive here the same way.
app_activate :: proc(user_data: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	app := (^App)(user_data)
	snap, err := deck.snapshot(app.doc, id)
	if err != .None || action != .Activate {
		return false
	}
	if !app_select(app, snap.slide) {
		return false
	}
	app_focus(app, .Outline)
	return true
}

// place_caret moves the caret to the position nearest a click in the
// selected title as the given view shows it, and clears any selection.
// It changes view state only: the deck is not told.
//
// pointer_x is the click's window x. The painter draws titles straight
// in window coordinates, so the layout's text origin already includes
// the pane's position and its font size already includes the canvas
// scale; the click is compared with them as it arrived.
//
// While an input-method composition is active a click in the title
// being composed does nothing: the preedit stays where it began until
// it is committed or cancelled.
place_caret :: proc(app: ^App, view: View_Id, pointer_x: f32) {
	if dagda.is_composing(&app.session) {
		return
	}
	title := selected_title(app)
	layout, found := title_layout(app, view, title.object.id)
	if !found {
		return
	}
	offset := sdlhost.font_hit_test_caret(&app.font, title.text, layout.px, pointer_x - layout.text_x)
	app.session.caret = offset
	app.session.anchor = offset
	app.needs_redraw = true
}

// A click on a title first settles which slide is selected and which
// view has the keyboard, then puts the caret where the click landed.
// Moving to another view or slide cancels any composition, as it
// always has, before the caret is placed.
app_pointer_down :: proc(app: ^App, p: dagda.Point) {
	if pane_contains(&app.outline, p) {
		// The pane-local point only identifies the row that was hit.
		if dagda.click(app.outline.frame, pane_local(&app.outline, p), app_activate, app) == .Applied {
			place_caret(app, .Outline, p.x)
		} else {
			app_focus(app, .None)
		}
		return
	}
	if _, hit := dagda.hit_test(app.canvas.frame, pane_local(&app.canvas, p)); hit {
		app_focus(app, .Canvas)
		place_caret(app, .Canvas, p.x)
	} else {
		app_focus(app, .None)
	}
}

// commit_edit sends one proposed replacement to the deck as the
// desktop author and, once the deck has accepted it, moves the caret.
// A rejected edit leaves the caret and selection where they were.
commit_edit :: proc(app: ^App, edit: ^dagda.Text_Edit) -> bool {
	defer dagda.edit_destroy(&app.session, edit)
	if edit.err != .None {
		app_set_status(app, "Edit rejected: %v", edit.err)
		return false
	}
	if edit.changed {
		before := selected_title(app)
		res := deck.commit(app.doc, deck.target_of(before), edit.text, app.actor)
		if res.err != .None {
			app_set_status(app, "Edit rejected: %v (title is at revision %d)", res.err, res.revision)
			return false
		}
	}
	now := selected_title(app)
	dagda.apply_edit(&app.session, edit^, now.text)
	app_set_status(app, "slide.title #%d at revision %d", now.object.id, now.revision)
	return true
}

app_text_input :: proc(app: ^App, text: string) {
	if app.focus == .None || len(text) == 0 {
		return
	}
	edit := dagda.insert_text(&app.session, selected_title(app).text, text)
	// The composition ends only once its replacement has been accepted.
	if commit_edit(app, &edit) {
		dagda.begin_composition(&app.session, "", 0, 0)
	}
}

app_text_editing :: proc(app: ^App, text: string, start, length: int) {
	if app.focus == .None {
		return
	}
	// The preedit lives in the session only. The deck is not told.
	if dagda.begin_composition(&app.session, text, start, length) != .None {
		app_set_status(app, "Composition update failed")
	}
	app.needs_redraw = true
}

app_undo :: proc(app: ^App) {
	res := deck.undo(app.doc, app.actor)
	switch res.err {
	case .None:
		if res.object == selected_title(app).object.id {
			caret_to_end(app)
		}
		app_set_status(app, "Undo: slide.title #%d at revision %d", res.object, res.revision)
	case .Nothing_To_Undo:
		app_set_status(app, "Nothing to undo")
	case .Undo_Conflict:
		app_set_status(app, "Undo refused: slide.title #%d was changed by someone else", res.object)
	case .Unknown_Slide, .Unknown_Role, .Unknown_Object, .Stale_Revision, .Invalid_Text, .Invalid_Position, .Alloc_Failed, .Deck_Full:
		app_set_status(app, "Undo failed: %v", res.err)
	}
}

app_key_down :: proc(app: ^App, key: sdl.Keycode, mod: sdl.Keymod) {
	ctrl := (mod & sdl.KMOD_CTRL) != {}
	shift := (mod & sdl.KMOD_SHIFT) != {}
	alt := (mod & sdl.KMOD_ALT) != {}
	composing := dagda.is_composing(&app.session)

	if key == sdl.K_ESCAPE {
		if composing {
			cancel_composition(app)
		} else if dagda.has_selection(&app.session) {
			app.session.anchor = app.session.caret
			app.needs_redraw = true
		} else {
			app_focus(app, .None)
		}
		return
	}
	// While a composition is active the committed text is left alone.
	if composing {
		return
	}
	if ctrl && !alt && !shift && key == sdl.K_Z {
		app_undo(app)
		return
	}
	if app.focus == .None {
		return
	}
	committed := selected_title(app).text
	if ctrl && !alt && key == sdl.K_A {
		dagda.select_all(&app.session, committed)
		app.needs_redraw = true
		return
	}
	switch key {
	case sdl.K_LEFT:
		dagda.move_left(&app.session, committed, shift)
	case sdl.K_RIGHT:
		dagda.move_right(&app.session, committed, shift)
	case sdl.K_HOME:
		dagda.move_home(&app.session, shift)
	case sdl.K_END:
		dagda.move_end(&app.session, committed, shift)
	case sdl.K_BACKSPACE:
		edit := dagda.backspace(&app.session, committed)
		commit_edit(app, &edit)
	case sdl.K_DELETE:
		edit := dagda.delete_forward(&app.session, committed)
		commit_edit(app, &edit)
	case:
		return
	}
	app.needs_redraw = true
}

// app_handle_event applies one SDL event and reports whether the
// window should keep running.
app_handle_event :: proc(app: ^App, ev: ^sdl.Event) -> bool {
	#partial switch ev.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		return false
	case .WINDOW_EXPOSED, .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED:
		return app_layout(app)
	case .MOUSE_BUTTON_DOWN:
		if ev.button.button == sdl.BUTTON_LEFT {
			app_pointer_down(app, {x = ev.button.x, y = ev.button.y})
		}
	case .TEXT_EDITING:
		app_text_editing(app, ev.edit.text != nil ? string(ev.edit.text) : "", int(ev.edit.start), int(ev.edit.length))
	case .TEXT_INPUT:
		app_text_input(app, ev.text.text != nil ? string(ev.text.text) : "")
	case .KEY_DOWN:
		app_key_down(app, ev.key.key, ev.key.mod)
	}
	return true
}

// app_pump drains SDL's event queue through app_handle_event, then
// brings text input and the picture up to date. The main loop and the
// tests both drive the window through this one procedure.
app_pump :: proc(app: ^App) -> bool {
	running := true
	ev: sdl.Event
	for running && sdl.PollEvent(&ev) {
		running = app_handle_event(app, &ev)
	}
	if running {
		app_sync_text_input(app)
		if app.needs_redraw {
			app_render(app)
		}
	}
	return running
}

// app_sync_text_input tells SDL whether a title has the keyboard and
// where its caret is, so an input method can place its candidates.
app_sync_text_input :: proc(app: ^App) {
	if app.needs_clear_composition {
		_ = sdl.ClearComposition(app.window)
		app.needs_clear_composition = false
	}
	if app.focus == .None {
		if sdl.TextInputActive(app.window) {
			_ = sdl.StopTextInput(app.window)
		}
		app.has_text_input_area = false
		return
	}
	started := false
	if !sdl.TextInputActive(app.window) {
		_ = sdl.StartTextInput(app.window)
		started = true
	}
	layout, ok := title_layout(app, app.focus, selected_title(app).object.id)
	if !ok {
		return
	}
	area := sdl.Rect {
		x = c.int(layout.box.x),
		y = c.int(layout.box.y),
		w = c.int(layout.box.width),
		h = c.int(layout.box.height),
	}
	cursor := c.int(layout.caret_x - layout.box.x)
	if started || !app.has_text_input_area || area != app.last_text_input_area || cursor != app.last_text_input_cursor {
		_ = sdl.SetTextInputArea(app.window, &area, cursor)
		app.has_text_input_area = true
		app.last_text_input_area = area
		app.last_text_input_cursor = cursor
	}
}
