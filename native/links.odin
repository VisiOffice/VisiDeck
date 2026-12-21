package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Hyperlinks (#24). Insert > Link… (Ctrl+K, or Link… on the text context
// menu) opens a dialog for the URL of the selected text, or of the link
// around the caret; OK links it in one undo step, Remove Link (also on the
// Insert and context menus) clears it. Linked text is underlined in the
// theme's hyperlink colour. In Present a click on a link, or Enter on it
// after Tab, opens it, but only http, https and mailto links ever open:
// any other scheme (file:, javascript:, a program's own scheme) is kept in
// the deck and shows a message instead.

LINK_ID_PANEL :: 0
LINK_ID_TITLE :: 1
LINK_ID_TEXT :: 2
LINK_ID_LABEL :: 3
LINK_ID_FIELD :: 4
LINK_ID_NOTE :: 5
LINK_ID_REMOVE :: 6
LINK_ID_OK :: 7
LINK_ID_CANCEL :: 8
LINK_VIEW_ID_COUNT :: LINK_ID_CANCEL + 1

// The field borrows the slot the Alt Text dialog does: no two of those
// dialogs are open together.
LINK_FIELD_SLOT_FROM_END :: ALT_FIELD_SLOT_FROM_END

// Clickable links on one presented slide; more than this on a slide are
// drawn but do not open.
PRESENT_LINK_CAP :: 64

LINK_MENU_LABEL :: "Link…"
REMOVE_LINK_MENU_LABEL :: "Remove Link"
ROLE_LINK_MENU :: "insert.link"
ROLE_REMOVE_LINK_MENU :: "insert.remove_link"
ROLE_LINK_PANEL :: "link.panel"
ROLE_LINK_FIELD :: "link.url"
ROLE_LINK_NOTE :: "link.note"
ROLE_LINK_REMOVE :: "link.remove"
ROLE_LINK_OK :: "link.ok"
ROLE_LINK_CANCEL :: "link.cancel"
ROLE_PRESENT_LINK :: "present.link"
LINK_BLOCKED_MESSAGE :: "Only http, https and mailto links open"

Link_Dialog :: struct {
	view_ids: [LINK_VIEW_ID_COUNT]dagda.Object_Id,
	open:     bool,
	// The text the link goes on, as it was when the dialog opened.
	field:    dagda.Object_Id,
	revision: dagda.Revision,
	lo, hi:   int,
	// The text it shows ("Link to: …") and the URL as typed.
	shown:    [64]u8,
	shown_len: int,
	buf:      [deck.MAX_LINK_URL_BYTES]u8,
	len:      int,
	had_link: bool,
	invalid:  bool,
}

// Present_Links are the links of the slide being presented, for one
// window: Dagda's table, borrowed by its App, and each link's URL. Rows
// past used are cleared, so Dagda skips them.
Present_Links :: struct {
	table: [PRESENT_LINK_CAP]dagda.Text_Link,
	urls:  [PRESENT_LINK_CAP]string,
	used:  int,
}

Window_Links :: struct {
	dialog:     Link_Dialog,
	// Action IDs for presented links, shared by every presenting window.
	action_ids: [PRESENT_LINK_CAP]dagda.Object_Id,
	present:    Present_Links,
	// The colour of the slide's links, set while its text is projected.
	color:      dagda.Color,
}

link_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.links.dialog.view_ids[slot]
}

// link_selection is the text Insert > Link acts on: the selection, or the
// link around a caret, in a slide's text (speaker notes take no links).
link_selection :: proc(w: ^Window) -> (f: ^deck.Field, lo, hi: int, ok: bool) {
	if w.file.prompt != .None || w.presenting || w.sorter.active || w.choosing != .None || dialog_open(w) { return }
	f, lo, hi = format_selection(w)
	if f == nil || f.info.role == deck.ROLE_NOTES { return nil, 0, 0, false }
	if lo == hi {
		span, found := deck.link_at(f.format, lo)
		if !found { return f, lo, hi, false }
		lo, hi = span.start, span.end
	}
	return f, lo, hi, true
}

link_available :: proc(w: ^Window) -> bool {
	_, _, _, ok := link_selection(w)
	return ok
}

remove_link_available :: proc(w: ^Window) -> bool {
	f, lo, hi, ok := link_selection(w)
	if !ok { return false }
	_, found := deck.link_in_range(f.format, lo, hi)
	return found
}

// link_under_caret is the link Open Link follows.
link_under_caret :: proc(w: ^Window) -> string {
	f, lo, hi, ok := link_selection(w)
	if !ok { return "" }
	span, found := deck.link_at(f.format, lo)
	if !found || span.end < hi { return "" }
	return span.url
}

link_open_dialog :: proc(w: ^Window) -> bool {
	f, lo, hi, ok := link_selection(w)
	if !ok { return false }
	d := &w.links.dialog
	d.open, d.field, d.revision, d.lo, d.hi, d.invalid = true, f.info.id, f.revision, lo, hi, false
	span, found := deck.link_at(f.format, lo)
	_, d.had_link = deck.link_in_range(f.format, lo, hi)
	d.len = 0
	if found && span.start <= lo && span.end >= hi { d.len = copy(d.buf[:], span.url) }
	shown := string(f.text[lo:hi])
	d.shown_len = len(clip_label(shown, d.shown[:]))
	return true
}

link_close :: proc(w: ^Window) -> bool {
	if !w.links.dialog.open { return false }
	w.links.dialog.open = false
	return true
}

link_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.links.dialog.open || mods != {} { return false }
	#partial switch key {
	case .Escape: return link_close(w)
	case .Enter: return link_apply(w, "")
	}
	return false
}

link_commit :: proc(w: ^Window, id: dagda.Object_Id, text: string) -> (accepted, handled: bool) {
	d := &w.links.dialog
	if !d.open || id == 0 || id != link_id(w, LINK_ID_FIELD) { return false, false }
	if len(text) > len(d.buf) { return false, true }
	d.len = copy(d.buf[:], text)
	d.invalid = false
	return true, true
}

// link_apply links the dialog's text to what was typed, or with remove
// set clears its links. A link that would not open is still kept.
link_apply :: proc(w: ^Window, override: string, remove := false) -> bool {
	d := &w.links.dialog
	if !d.open { return false }
	url := ""
	if !remove {
		url = deck.normalize_link_input(override != "" ? override : string(d.buf[:d.len]), context.temp_allocator)
		if url == "" && !d.had_link { return link_close(w) }
	}
	actor := action_actor(sdlhost.current_action_origin())
	res := deck.set_link(w.doc, {d.field, d.revision}, d.lo, d.hi, url, actor)
	if res.err != .None {
		d.invalid = true
		return true
	}
	link_close(w)
	return true
}

// link_remove_command is Insert > Remove Link: the selection's links, or
// the one around the caret, go in one undo step.
link_remove_command :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	f, lo, hi, ok := link_selection(w)
	if !ok { return false }
	return deck.set_link(w.doc, {f.info.id, f.revision}, lo, hi, "", action_actor(origin)).changed
}

link_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed, handled: bool) {
	d := &w.links.dialog
	if !d.open || id == 0 { return false, false }
	switch id {
	case link_id(w, LINK_ID_OK):     return link_apply(w, ""), true
	case link_id(w, LINK_ID_REMOVE): return link_apply(w, "", true), true
	case link_id(w, LINK_ID_CANCEL): return link_close(w), true
	}
	return false, false
}

link_sync :: proc(w: ^Window) {
	if !w.links.dialog.open || w.presenting { return }
	w.editable[len(w.editable) - LINK_FIELD_SLOT_FROM_END] = link_id(w, LINK_ID_FIELD)
}

link_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.links.dialog
	if !d.open { return 0 }
	if _, f := deck.text_field_by_id(w.doc, d.field); w.presenting || f == nil || f.revision != d.revision {
		link_close(w)
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(28), w.chrome.button_h)
	fh := chrome_field_h(w)
	px := w.chrome.control_px
	title_h := max(f32(32), chrome_line_h(w, px * 1.25) + 8)
	label_h := max(f32(24), chrome_line_h(w, px) + 4)
	note_h := 28 + 2.4 * px * 0.9
	gap, pad := f32(10), f32(20)
	panel_h := 2 * pad + title_h + 12 + label_h + gap + label_h + 4 + fh + gap + note_h + gap + bh
	panel := dialog_bounds(w, 520, panel_h)
	dialog_surface(w, out, {id = link_id(w, LINK_ID_PANEL), role = ROLE_LINK_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad
	dialog_element(out, &n, link_id(w, LINK_ID_TITLE), "link.title", .Label, d.had_link ? "Edit Link" : "Insert Link", {x, y, width, title_h})
	dialog_label(w, out[n - 1], px * 1.25)
	row := y + title_h + 12

	shown := fmt.tprintf("Text: %s", string(d.shown[:d.shown_len]))
	dialog_element(out, &n, link_id(w, LINK_ID_TEXT), "link.text", .Label, shown, {x, row, width, label_h})
	dialog_label(w, out[n - 1], px, muted = true)
	row += label_h + gap

	dialog_element(out, &n, link_id(w, LINK_ID_LABEL), "link.label", .Label, "Address", {x, row, width, label_h})
	dialog_label(w, out[n - 1], px)
	row += label_h + 4

	fid := link_id(w, LINK_ID_FIELD)
	dialog_element(out, &n, fid, ROLE_LINK_FIELD, .Label, string(d.buf[:d.len]), {x, row, width, fh})
	chrome_add_a11y(w, {id = fid, role = .Text_Field, name = "Link address"})
	chrome_field_label(w, fid)
	ph := chrome_muted_text(w)
	w.placeholders[len(w.placeholders) - LINK_FIELD_SLOT_FROM_END] = {id = fid, text = "https://example.com or name@example.com", color = {ph.r, ph.g, ph.b, ph.a}}
	w.field_colors[len(w.field_colors) - LINK_FIELD_SLOT_FROM_END] = {
		id         = fid,
		text       = {t.text.r, t.text.g, t.text.b, t.text.a},
		background = {t.control.r, t.control.g, t.control.b, t.control.a},
		border     = {t.border.r, t.border.g, t.border.b, t.border.a},
	}
	row += fh + gap

	note := "Linked text opens in a browser or mail app when presented.\nOnly http, https and mailto links open."
	if d.invalid { note = "This address can't be used as a link.\nCheck for spaces, or shorten it." }
	dialog_element(out, &n, link_id(w, LINK_ID_NOTE), ROLE_LINK_NOTE, .Label, note, {x, row, width, note_h})
	dialog_label(w, out[n - 1], px * 0.9, muted = !d.invalid, valign = .Top)

	btn_y := panel.y + panel.height - pad - bh
	ok_w, cancel_w, remove_w := f32(100), f32(100), f32(140)
	if d.had_link {
		dialog_element(out, &n, link_id(w, LINK_ID_REMOVE), ROLE_LINK_REMOVE, .Button, REMOVE_LINK_MENU_LABEL, {x, btn_y, remove_w, bh})
		dialog_button(w, out[n - 1], false)
	}
	dialog_element(out, &n, link_id(w, LINK_ID_OK), ROLE_LINK_OK, .Button, "OK", {x + width - ok_w - cancel_w - gap, btn_y, ok_w, bh})
	dialog_button(w, out[n - 1], true)
	dialog_element(out, &n, link_id(w, LINK_ID_CANCEL), ROLE_LINK_CANCEL, .Button, "Cancel", {x + width - cancel_w, btn_y, cancel_w, bh})
	dialog_button(w, out[n - 1], false)

	dialog_scope(w, out[:n], fid)
	return n
}

LINK_DEFAULT_COLOR :: dagda.Color{5, 99, 193, 255}

// format_link_color is the colour f's links are drawn in on slide (the
// deck's first master when there is none), worked out only when f has a
// link.
format_link_color :: proc(doc: ^deck.Deck, f: deck.Formatting, slide: deck.Slide_Id = 0) -> dagda.Color {
	for run in f.runs {
		if run.style.link == "" { continue }
		c := deck.link_color(doc, slide != 0 ? deck.slide_by_id(doc, slide) : nil)
		return c.a != 0 ? c : LINK_DEFAULT_COLOR
	}
	return LINK_DEFAULT_COLOR
}

// link_style draws linked text: underlined, in the slide's hyperlink
// colour unless the run has a colour of its own.
link_style :: proc(s: ^dagda.Text_Style, c: deck.Character, color: dagda.Color) {
	if c.link == "" { return }
	s.underline = true
	if c.ink == 0 && color.a != 0 { s.color = color }
}

// present_links_reset clears a window's presented links before its slide
// is laid out.
present_links_reset :: proc(p: ^Present_Links) {
	if p == nil { return }
	for &row in p.table[:p.used] { row = {} }
	for &url in p.urls[:p.used] { url = "" }
	p.used = 0
}

// present_links_add makes each link in a presented label's formatting a
// Dagda text link. Text that is not on the label (a bullet's changes) is
// left to Dagda to skip.
present_links_add :: proc(w: ^Window, p: ^Present_Links, id: dagda.Object_Id, f: deck.Formatting) {
	if p == nil || w == nil { return }
	spans := make([dynamic]deck.Link_Span, context.temp_allocator)
	deck.text_links(f, &spans)
	for span in spans {
		if p.used >= len(p.table) { return }
		action := w.links.action_ids[p.used]
		if action == 0 { return }
		p.table[p.used] = {id = id, start = span.start, end = span.end, action_id = action, role = ROLE_PRESENT_LINK, kind = .Link, hover_style = {background = {128, 128, 128, 48}}}
		p.urls[p.used] = span.url
		p.used += 1
	}
}

// present_link_action follows a presented link: an allowed scheme goes to
// the browser or mail app, any other only says why it did not open. A
// driver's activation opens nothing.
present_link_action :: proc(w: ^Window, p: ^Present_Links, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed, handled: bool) {
	if p == nil || id == 0 { return false, false }
	for row, i in p.table[:p.used] {
		if row.action_id != id { continue }
		if origin == .Driver { return false, true }
		return link_follow(w, p.urls[i]), true
	}
	return false, false
}

// link_follow opens url if its scheme is one VisiDeck opens.
link_follow :: proc(w: ^Window, url: string) -> bool {
	if !deck.link_opens(url) {
		file_set_message(w, LINK_BLOCKED_MESSAGE)
		return true
	}
	if w.help.open_url != nil {
		w.help.open_url(url)
		return true
	}
	if !sdlhost.open_url(url) {
		buf: [160]u8
		file_set_message(w, fmt.bprintf(buf[:], "Could not open link: %s", url))
	}
	return true
}

// link_open_under_caret is the text menu's Open Link.
link_open_under_caret :: proc(w: ^Window) -> bool {
	url := link_under_caret(w)
	if url == "" { return false }
	return link_follow(w, url)
}

