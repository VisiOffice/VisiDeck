package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Comments (#90). Insert > Comment… and View > Comments… open one dialog
// for the selected slide. It lists the slide's threads, one row each; the
// selected thread's conversation shows below the list. The text field takes
// a new comment or a reply. Comment starts a thread on what was selected
// when the dialog opened: the selected text, else the selected object, else
// the slide. Reply, Resolve (or Reopen) and Delete act on the selected
// thread. Every change is one undo step made as the person at the desk;
// Close or Escape closes the dialog. Threads whose object or slide was
// deleted are listed after the slide's own, marked as detached.
//
// The person at the desk comments as COMMENT_DESKTOP_ID, under their login
// name. The browser and hosted session pass their own people.

COMMENTS_MAX_ROWS :: 6
COMMENT_DESKTOP_ID :: "desktop"
COMMENTS_ROW_BYTES :: 160
COMMENTS_DETAIL_BYTES :: 2048

CM_ID_PANEL :: 0
CM_ID_TITLE :: 1
CM_ID_TARGET :: 2
CM_ID_EMPTY :: 3
CM_ID_ROW :: 4 // one per shown thread
CM_ID_DETAIL :: CM_ID_ROW + COMMENTS_MAX_ROWS
CM_ID_INPUT :: CM_ID_DETAIL + 1
CM_ID_ADD :: CM_ID_INPUT + 1
CM_ID_REPLY :: CM_ID_ADD + 1
CM_ID_RESOLVE :: CM_ID_REPLY + 1
CM_ID_DELETE :: CM_ID_RESOLVE + 1
CM_ID_CLOSE :: CM_ID_DELETE + 1
COMMENTS_VIEW_ID_COUNT :: CM_ID_CLOSE + 1

ROLE_INSERT_COMMENT :: "insert.comment"
ROLE_VIEW_COMMENTS :: "view.comments"
ROLE_COMMENTS_PANEL :: "comments.panel"
ROLE_COMMENTS_TARGET :: "comments.target"
ROLE_COMMENTS_EMPTY :: "comments.empty"
ROLE_COMMENTS_ROW :: "comments.thread"
ROLE_COMMENTS_DETAIL :: "comments.conversation"
ROLE_COMMENTS_INPUT :: "comments.input"
ROLE_COMMENTS_ADD :: "comments.add"
ROLE_COMMENTS_REPLY :: "comments.reply"
ROLE_COMMENTS_RESOLVE :: "comments.resolve"
ROLE_COMMENTS_DELETE :: "comments.delete"
ROLE_COMMENTS_CLOSE :: "comments.close"
INSERT_COMMENT_LABEL :: "Comment…"
VIEW_COMMENTS_LABEL :: "Comments…"

Comments_Dialog :: struct {
	// Insert > Comment… and View > Comments….
	commands:   [2]dagda.Object_Id,
	view_ids:   [COMMENTS_VIEW_ID_COUNT]dagda.Object_Id,
	open:       bool,
	slide:      deck.Slide_Id,
	anchor:     deck.Comment_Anchor,
	selected:   deck.Comment_Id,
	shown:      [COMMENTS_MAX_ROWS]deck.Comment_Id,
	shown_n:    int,
	input:      [deck.MAX_COMMENT_TEXT_LEN]u8,
	input_len:  int,
	focus_input: bool,
	name:       [64]u8,
	name_len:   int,
	title:      [48]u8,
	title_len:  int,
	target:     [COMMENTS_ROW_BYTES]u8,
	target_len: int,
	rows:       [COMMENTS_MAX_ROWS][COMMENTS_ROW_BYTES]u8,
	row_lens:   [COMMENTS_MAX_ROWS]int,
	detail:     [COMMENTS_DETAIL_BYTES]u8,
	detail_len: int,
}

cm_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.comments.view_ids[slot]
}

// comment_person is the person at the desk.
comment_person :: proc(w: ^Window) -> deck.Comment_Person {
	c := &w.comments
	if c.name_len == 0 {
		name, ok := os.lookup_env("USER", context.temp_allocator)
		if !ok || len(name) == 0 { name = "You" }
		c.name_len = copy(c.name[:], name)
		if !deck.valid_comment_person({id = COMMENT_DESKTOP_ID, name = string(c.name[:c.name_len])}) {
			c.name_len = copy(c.name[:], "You")
		}
	}
	return {id = COMMENT_DESKTOP_ID, name = string(c.name[:c.name_len])}
}

comment_now :: proc() -> i64 {
	return time.time_to_unix_nano(time.now()) / 1_000_000
}

comments_available :: proc(w: ^Window) -> bool {
	return w.file.prompt == .None && w.choosing == .None && !w.presenting && !w.sorter.active && !w.master_view.active &&
	       w.selected != 0 && deck.slide_by_id(w.doc, w.selected) != nil
}

// comment_selection_anchor is what Insert > Comment… comments on: the
// selected text, else the selected object, else the slide.
comment_selection_anchor :: proc(w: ^Window) -> deck.Comment_Anchor {
	if f, lo, hi := format_selection(w); f != nil && lo < hi && f.info.role != deck.ROLE_NOTES {
		return {kind = .Text, slide = w.selected, object = f.info.id, start = lo, end = hi}
	}
	if id := active_box(w); id != 0 {
		if s := deck.slide_by_id(w.doc, w.selected); s != nil && deck.layer_index(s, id) >= 0 {
			return {kind = .Object, slide = w.selected, object = id}
		}
	}
	return {kind = .Slide, slide = w.selected}
}

comments_open :: proc(w: ^Window, for_new: bool) -> bool {
	if !comments_available(w) { return false }
	c := &w.comments
	c.open, c.slide = true, w.selected
	c.anchor = comment_selection_anchor(w)
	c.input_len = 0
	c.focus_input = for_new
	c.selected = 0
	if !for_new {
		ids: [1]deck.Comment_Id
		if deck.comments_on_slide(w.doc, c.slide, ids[:]) > 0 { c.selected = ids[0] }
	}
	return true
}

comments_close :: proc(w: ^Window) -> bool {
	if !w.comments.open { return false }
	w.comments.open = false
	w.comments.slide = 0
	return true
}

comments_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.comments.open { return false }
	if key == .Escape && mods == {} { return comments_close(w) }
	return false
}

// comments_commit takes the host's text for the dialog's field.
comments_commit :: proc(w: ^Window, id: dagda.Object_Id, text: string) -> (accepted, handled: bool) {
	if !w.comments.open || id == 0 || id != cm_id(w, CM_ID_INPUT) { return false, false }
	if len(text) > deck.MAX_COMMENT_TEXT_LEN { return false, true }
	w.comments.input_len = copy(w.comments.input[:], text)
	return true, true
}

comments_input :: proc(w: ^Window) -> string {
	return strings.trim_space(string(w.comments.input[:w.comments.input_len]))
}

comments_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	c := &w.comments
	if !c.open || id == 0 { return false, false }
	for i in 0 ..< c.shown_n {
		if id == cm_id(w, CM_ID_ROW + i) {
			c.selected = c.shown[i]
			return true, true
		}
	}
	actor := action_actor(sdlhost.current_action_origin())
	who := comment_person(w)
	err: deck.Error
	switch id {
	case cm_id(w, CM_ID_ADD):
		text := comments_input(w)
		if len(text) == 0 { return false, true }
		new_id: deck.Comment_Id
		new_id, err = deck.add_comment(w.doc, c.anchor, text, who, comment_now(), actor)
		if err == .Invalid_Position || err == .Unknown_Object {
			// The selection moved on since the dialog opened.
			c.anchor = {kind = .Slide, slide = c.slide}
			new_id, err = deck.add_comment(w.doc, c.anchor, text, who, comment_now(), actor)
		}
		if err == .None {
			c.selected, c.input_len = new_id, 0
			c.anchor = {kind = .Slide, slide = c.slide}
		}
	case cm_id(w, CM_ID_REPLY):
		text := comments_input(w)
		if len(text) == 0 || c.selected == 0 { return false, true }
		_, err = deck.reply_comment(w.doc, c.selected, text, who, comment_now(), actor)
		if err == .None { c.input_len = 0 }
	case cm_id(w, CM_ID_RESOLVE):
		th := deck.comment_thread(w.doc, c.selected)
		if th == nil { return false, true }
		err = th.resolved ? deck.reopen_comment(w.doc, c.selected, actor) : deck.resolve_comment(w.doc, c.selected, who, comment_now(), actor)
	case cm_id(w, CM_ID_DELETE):
		if deck.comment_thread(w.doc, c.selected) == nil { return false, true }
		err = deck.delete_comment_thread(w.doc, c.selected, actor)
		if err == .None { c.selected = 0 }
	case cm_id(w, CM_ID_CLOSE):
		return comments_close(w), true
	case:
		return false, false
	}
	if err != .None {
		file_set_message(w, "Could not change the comment.")
		return false, true
	}
	return true, true
}

// comments_sync puts the dialog's text field in the window's editable
// table while it is open. It shares the Header & Footer dialog's slot: the
// two dialogs are never open together.
comments_sync :: proc(w: ^Window) {
	if !w.comments.open || w.presenting { return }
	w.editable[len(w.editable) - HF_FIELD_SLOTS_FROM_END] = cm_id(w, CM_ID_INPUT)
}

@(private = "file")
anchor_description :: proc(w: ^Window, a: deck.Comment_Anchor, buf: []u8) -> string {
	s := deck.slide_by_id(w.doc, a.slide)
	index, _, _ := slide_position(w, a.slide)
	if a.kind == .Slide || s == nil { return fmt.bprintf(buf, "Slide %d", index + 1) }
	name_buf: [96]u8
	name := object_display_name(s, a.object, name_buf[:], preview = false)
	if a.kind == .Text {
		if _, f := deck.text_field_by_id(w.doc, a.object); f != nil && a.start < a.end && a.end <= len(f.text) {
			quote := string(f.text[a.start:a.end])
			if len(quote) > 40 { quote = string(f.text[a.start:][:dagda.clamp_grapheme_boundary(string(f.text[a.start:]), 40)]) }
			return fmt.bprintf(buf, "%s: “%s”", name, quote)
		}
		return fmt.bprintf(buf, "%s (text deleted)", name)
	}
	return fmt.bprintf(buf, "%s", name)
}

@(private = "file")
one_line :: proc(text: string, limit: int) -> string {
	line := text
	if i := strings.index_byte(line, '\n'); i >= 0 { line = line[:i] }
	if len(line) > limit { line = line[:dagda.clamp_grapheme_boundary(line, limit)] }
	return line
}

@(private = "file")
thread_row_text :: proc(w: ^Window, th: ^deck.Comment_Thread, buf: []u8) -> string {
	first := th.messages[0]
	where_buf: [COMMENTS_ROW_BYTES]u8
	place := deck.comment_attached(w.doc, th) ? anchor_description(w, th.anchor, where_buf[:]) : "Detached"
	state := th.resolved ? " · Resolved" : ""
	replies := len(th.messages) - 1
	shown_buf: [COMMENTS_ROW_BYTES]u8
	shown := deck.comment_display_text(one_line(first.text, COMMENTS_ROW_BYTES), shown_buf[:])
	if replies > 0 {
		return fmt.bprintf(buf, "%s — %s: %s (+%d)%s", one_line(place, 40), first.author.name, one_line(shown, 48), replies, state)
	}
	return fmt.bprintf(buf, "%s — %s: %s%s", one_line(place, 40), first.author.name, one_line(shown, 60), state)
}

@(private = "file")
thread_detail_text :: proc(th: ^deck.Comment_Thread, buf: []u8) -> string {
	b := strings.builder_from_bytes(buf)
	for m, i in th.messages {
		if i > 0 { strings.write_byte(&b, '\n') }
		at := time.unix(0, m.created * 1_000_000)
		y, mon, d := time.date(at)
		hh, mm, _ := time.clock(at)
		shown_buf: [COMMENTS_DETAIL_BYTES]u8
		shown := deck.comment_display_text(m.text, shown_buf[:])
		fmt.sbprintf(&b, "%s, %d-%02d-%02d %02d:%02d UTC%s: %s", m.author.name, y, int(mon), d, hh, mm, m.edited != 0 ? " (edited)" : "", shown)
	}
	if th.resolved { fmt.sbprintf(&b, "\nResolved by %s", th.resolved_by.name) }
	return strings.to_string(b)
}

// Emit the dialog when open. Does no work when closed.
comments_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	c := &w.comments
	if !c.open { return 0 }
	if w.presenting || deck.slide_by_id(w.doc, c.slide) == nil {
		comments_close(w)
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(28), w.chrome.button_h)
	fh := chrome_field_h(w)
	title_h := max(f32(32), chrome_line_h(w, w.chrome.control_px * 1.25) + 8)
	gap, pad := f32(8), f32(20)
	detail_h := f32(132)
	panel_h := 2 * pad + title_h + gap + bh + gap + COMMENTS_MAX_ROWS * (bh + 4) + gap + detail_h + gap + fh + 16 + bh
	panel := dialog_bounds(w, 680, panel_h)
	dialog_surface(w, out, {id = cm_id(w, CM_ID_PANEL), role = ROLE_COMMENTS_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad

	index, _, _ := slide_position(w, c.slide)
	c.title_len = len(fmt.bprintf(c.title[:], "Comments on Slide %d", index + 1))
	dialog_element(out, &n, cm_id(w, CM_ID_TITLE), "comments.title", .Label, string(c.title[:c.title_len]), {x, y, width, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)
	y += title_h + gap

	where_buf: [COMMENTS_ROW_BYTES]u8
	c.target_len = len(fmt.bprintf(c.target[:], "New comment on %s", anchor_description(w, c.anchor, where_buf[:])))
	dialog_element(out, &n, cm_id(w, CM_ID_TARGET), ROLE_COMMENTS_TARGET, .Label, string(c.target[:c.target_len]), {x, y, width, bh})
	dialog_label(w, out[n - 1], w.chrome.control_px, muted = true)
	y += bh + gap

	// The slide's threads, then detached ones.
	c.shown_n = 0
	ids: [COMMENTS_MAX_ROWS]deck.Comment_Id
	on := min(deck.comments_on_slide(w.doc, c.slide, ids[:]), COMMENTS_MAX_ROWS)
	for id in ids[:on] { c.shown[c.shown_n] = id; c.shown_n += 1 }
	if c.shown_n < COMMENTS_MAX_ROWS {
		gone: [COMMENTS_MAX_ROWS]deck.Comment_Id
		k := min(deck.detached_comments(w.doc, gone[:]), COMMENTS_MAX_ROWS - c.shown_n)
		for id in gone[:k] { c.shown[c.shown_n] = id; c.shown_n += 1 }
	}
	if deck.comment_thread(w.doc, c.selected) == nil { c.selected = c.shown_n > 0 ? c.shown[0] : 0 }
	if c.shown_n == 0 {
		dialog_element(out, &n, cm_id(w, CM_ID_EMPTY), ROLE_COMMENTS_EMPTY, .Label, "No comments on this slide yet.", {x, y, width, bh})
		dialog_label(w, out[n - 1], w.chrome.control_px, muted = true)
	}
	for i in 0 ..< c.shown_n {
		th := deck.comment_thread(w.doc, c.shown[i])
		c.row_lens[i] = len(thread_row_text(w, th, c.rows[i][:]))
		id := cm_id(w, CM_ID_ROW + i)
		dialog_element(out, &n, id, ROLE_COMMENTS_ROW, .Button, string(c.rows[i][:c.row_lens[i]]), {x, y + f32(i) * (bh + 4), width, bh})
		dialog_button(w, out[n - 1], false)
		on := c.selected == th.id
		if ch := &w.chrome; ch.button_styles_used > 0 && ch.button_styles[ch.button_styles_used - 1].id == id {
			entry := &ch.button_styles[ch.button_styles_used - 1]
			entry.style.align = .Left
			if on { entry.style.fill, entry.style.border, entry.style.hover, entry.style.text = t.selection, t.accent, t.selection, t.selection_text }
			if th.resolved && !on { entry.style.text = chrome_muted_text(w) }
		}
	}
	y += COMMENTS_MAX_ROWS * (bh + 4) + gap

	detail := ""
	if th := deck.comment_thread(w.doc, c.selected); th != nil {
		c.detail_len = len(thread_detail_text(th, c.detail[:]))
		detail = string(c.detail[:c.detail_len])
	}
	did := cm_id(w, CM_ID_DETAIL)
	dialog_element(out, &n, did, ROLE_COMMENTS_DETAIL, .Label, detail, {x, y, width, detail_h})
	chrome_add_label_style(w, did, {box = .Box, color = t.text, font_size = w.chrome.control_px * 0.95, align = .Left, valign = .Top})
	y += detail_h + gap

	iid := cm_id(w, CM_ID_INPUT)
	dialog_element(out, &n, iid, ROLE_COMMENTS_INPUT, .Label, string(c.input[:c.input_len]), {x, y, width, fh})
	chrome_add_a11y(w, {id = iid, role = .Text_Field, name = "Comment"})
	chrome_field_label(w, iid)
	slot := HF_FIELD_SLOTS_FROM_END
	ph_col := chrome_muted_text(w)
	w.placeholders[len(w.placeholders) - slot] = {id = iid, text = "Type a comment or reply", color = {ph_col.r, ph_col.g, ph_col.b, ph_col.a}}
	w.field_colors[len(w.field_colors) - slot] = {
		id         = iid,
		text       = {t.text.r, t.text.g, t.text.b, t.text.a},
		background = {t.control.r, t.control.g, t.control.b, t.control.a},
		border     = {t.border.r, t.border.g, t.border.b, t.border.a},
	}

	btn_y := panel.y + panel.height - pad - bh
	sel := deck.comment_thread(w.doc, c.selected)
	bw := (width - 4 * gap) / 5
	buttons := [5]struct{slot: int, role, text: string, primary: bool}{
		{CM_ID_ADD, ROLE_COMMENTS_ADD, "Comment", true},
		{CM_ID_REPLY, ROLE_COMMENTS_REPLY, "Reply", false},
		{CM_ID_RESOLVE, ROLE_COMMENTS_RESOLVE, sel != nil && sel.resolved ? "Reopen" : "Resolve", false},
		{CM_ID_DELETE, ROLE_COMMENTS_DELETE, "Delete", false},
		{CM_ID_CLOSE, ROLE_COMMENTS_CLOSE, "Close", false},
	}
	for b, i in buttons {
		dialog_element(out, &n, cm_id(w, b.slot), b.role, .Button, b.text, {x + f32(i) * (bw + gap), btn_y, bw, bh})
		dialog_button(w, out[n - 1], b.primary)
	}

	dialog_scope(w, out[:n], c.focus_input || c.shown_n == 0 ? iid : cm_id(w, CM_ID_ROW))
	return n
}
