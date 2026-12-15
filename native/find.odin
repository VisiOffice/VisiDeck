// Non-modal Find and Replace bar docked at the top of the editor stage.
//
// Searches every slide's title, body, live independent text boxes (in slide
// order then layer order) and speaker notes, caching matches until the query,
// options or document revision change. Visible matches on the current slide
// are highlighted via Dagda Text_Style.background (current match distinct),
// stepping selects each match in place via sdlhost.request_text_selection,
// and closing restores the writer's saved slide, field, selection and scroll.
package main

import "core:fmt"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

FIND_QUERY_MAX :: 256
FIND_REPLACE_MAX :: 256
FIND_SCOPE_INDEX :: 7

FIND_ID_MENU_FIND :: 0
FIND_ID_MENU_REPLACE :: 1
FIND_ID_BG :: 2
FIND_ID_BORDER :: 3
FIND_ID_SCOPE :: 4
FIND_ID_QUERY :: 5
FIND_ID_STATUS :: 6
FIND_ID_PREV :: 7
FIND_ID_NEXT :: 8
FIND_ID_CASE :: 9
FIND_ID_WORD :: 10
FIND_ID_CLOSE :: 11
FIND_ID_REPLACE_INPUT :: 12
FIND_ID_REPLACE_BTN :: 13
FIND_ID_REPLACE_ALL_BTN :: 14
FIND_VIEW_ID_COUNT :: 15

ROLE_FIND_MENU :: "edit.find"
ROLE_REPLACE_MENU :: "edit.replace"
ROLE_FIND_SCOPE :: "find.bar"
ROLE_FIND_QUERY :: "find.query"
ROLE_FIND_STATUS :: "find.status"
ROLE_FIND_PREV :: "find.previous"
ROLE_FIND_NEXT :: "find.next"
ROLE_FIND_CASE :: "find.match_case"
ROLE_FIND_WORD :: "find.whole_word"
ROLE_FIND_CLOSE :: "find.close"
ROLE_FIND_REPLACE_INPUT :: "find.replace_input"
ROLE_FIND_REPLACE_BTN :: "find.replace"
ROLE_FIND_REPLACE_ALL_BTN :: "find.replace_all"

// High-contrast highlight palette (WCAG AA > 8:1 on both colours, readable
// over both light and dark slide themes and chrome).
FIND_MATCH_BG :: dagda.Color{255, 226, 92, 255}
FIND_CURRENT_BG :: dagda.Color{255, 150, 50, 255}
FIND_MATCH_INK :: dagda.Color{20, 20, 20, 255}

FIND_TOOLTIP_BASE :: len(TOOLBAR_COMMANDS) + len(Appearance) + 5
FIND_TOGGLE_CASE_SLOT :: 9
FIND_TOGGLE_WORD_SLOT :: 10
// Compact toolbar toggles past Format Painter's (8); 11 is PNG export's.
TOOLBAR_TOGGLE_HIGHLIGHT :: 12
TOOLBAR_TOGGLE_NUMBERING :: 13

Find_Storage :: struct {
	view_ids:      [FIND_VIEW_ID_COUNT]dagda.Object_Id,
	scope_members: [9]dagda.Object_Id,
	matches:       [dynamic]deck.Find_Match,
	status_buf:    [64]u8,
}

Find_State :: struct {
	storage:          ^Find_Storage,
	open:             bool,
	replace_mode:     bool,
	match_case:       bool,
	whole_word:       bool,
	query_buf:        [FIND_QUERY_MAX]u8,
	query_len:        int,
	replace_buf:      [FIND_REPLACE_MAX]u8,
	replace_len:      int,

	// Cached search results: recomputed only when query, options or deck revision change.
	cache_valid:      bool,
	cache_revision:   dagda.Revision,
	cache_query_buf:  [FIND_QUERY_MAX]u8,
	cache_query_len:  int,
	cache_match_case: bool,
	cache_whole_word: bool,

	// Current match index in storage.matches (-1 when none), plus whether a
	// match has been explicitly stepped to / selected in place yet.
	current:          int,
	landed:           bool,
	notice_buf:       [64]u8,
	notice_len:       int,

	// Focus saved when Find opens from closed state, restored on Escape / Close.
	saved_text:        sdlhost.Text_Focus_Snapshot,
	has_saved_text:    bool,
	saved_focus_id:    dagda.Object_Id,
	saved_slide:       deck.Slide_Id,
	saved_notes_shown: bool,
	opened_notes:      bool,
}

find_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.find.storage != nil ? w.find.storage.view_ids[slot] : 0
}

find_query :: proc(w: ^Window) -> string {
	return string(w.find.query_buf[:w.find.query_len])
}

find_replace_text :: proc(w: ^Window) -> string {
	return string(w.find.replace_buf[:w.find.replace_len])
}

find_notice :: proc(w: ^Window) -> string {
	return string(w.find.notice_buf[:w.find.notice_len])
}

find_matches_slice :: proc(w: ^Window) -> []deck.Find_Match {
	if w.find.storage == nil { return nil }
	return w.find.storage.matches[:]
}

find_is_composing :: proc(w: ^Window) -> bool {
	comp := sdlhost.current_composition()
	if !comp.active { return false }
	return comp.field_id == find_id(w, FIND_ID_QUERY) || comp.field_id == find_id(w, FIND_ID_REPLACE_INPUT)
}

find_is_bar_control :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 || w.find.storage == nil { return false }
	for vid, slot in w.find.storage.view_ids {
		if slot >= FIND_ID_BG && vid == id {
			return true
		}
	}
	return false
}

find_keep_focus_target :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if !w.find.open || id == 0 { return false }
	return id == find_id(w, FIND_ID_BG) ||
	       id == find_id(w, FIND_ID_BORDER) ||
	       id == find_id(w, FIND_ID_STATUS) ||
	       id == find_id(w, FIND_ID_CASE) ||
	       id == find_id(w, FIND_ID_WORD)
}

// Recompute matches only when the query, options or document revision changed.
// Never searches while an IME composition is active in the find/replace inputs.
find_ensure_matches :: proc(w: ^Window) {
	if w.find.storage == nil || find_is_composing(w) {
		return
	}
	q := find_query(w)
	cached_q := string(w.find.cache_query_buf[:w.find.cache_query_len])
	if w.find.cache_valid &&
	   w.find.cache_revision == w.doc.revision &&
	   w.find.cache_match_case == w.find.match_case &&
	   w.find.cache_whole_word == w.find.whole_word &&
	   q == cached_q {
		return
	}
	opts := deck.Find_Options{match_case = w.find.match_case, whole_word = w.find.whole_word}
	count := deck.find_matches(w.doc, q, opts, &w.find.storage.matches)
	w.find.cache_valid = true
	w.find.cache_revision = w.doc.revision
	w.find.cache_query_len = copy(w.find.cache_query_buf[:], q)
	w.find.cache_match_case = w.find.match_case
	w.find.cache_whole_word = w.find.whole_word

	if count == 0 {
		w.find.current = -1
		w.find.landed = false
	} else if w.find.current < 0 || w.find.current >= count {
		w.find.current = find_first_on_slide(w, w.selected)
	}
}

find_first_on_slide :: proc(w: ^Window, slide: deck.Slide_Id) -> int {
	matches := find_matches_slice(w)
	if len(matches) == 0 { return -1 }
	for m, i in matches {
		if m.slide == slide {
			return i
		}
	}
	return 0
}

find_open :: proc(w: ^Window, replace_mode: bool, origin: sdlhost.Action_Origin) -> bool {
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	if !w.find.open {
		w.find.saved_text, w.find.has_saved_text = sdlhost.save_text_focus()
		w.find.saved_focus_id = 0
		if !w.find.has_saved_text {
			if path, focused := sdlhost.current_focus_path(); focused && path.count > 0 && !path.entries[0].is_scope {
				w.find.saved_focus_id = path.entries[0].id
			}
		}
		w.find.saved_slide = w.selected
		w.find.saved_notes_shown = w.notes_shown
		w.find.opened_notes = false
		w.find.open = true
		w.find.replace_mode = replace_mode
		w.find.landed = false
		w.find.notice_len = 0
		w.find.cache_valid = false
	} else if replace_mode {
		w.find.replace_mode = true
	}
	w.keyboard.canvas_active = false
	w.thumbs.navigating = false
	find_ensure_matches(w)
	window_sync(w)
	if replace_mode && w.find.query_len > 0 {
		rid := find_id(w, FIND_ID_REPLACE_INPUT)
		if !(w.find.replace_len > 0 && sdlhost.request_text_selection(rid, 0, w.find.replace_len)) {
			_ = sdlhost.request_text_focus(rid)
		}
	} else {
		qid := find_id(w, FIND_ID_QUERY)
		if !(w.find.query_len > 0 && sdlhost.request_text_selection(qid, 0, w.find.query_len)) {
			_ = sdlhost.request_text_focus(qid)
		}
	}
	return true
}

find_close :: proc(w: ^Window) -> bool {
	if !w.find.open {
		return false
	}
	w.find.open = false
	w.find.landed = false
	w.find.notice_len = 0

	if w.find.has_saved_text {
		if w.find.saved_slide != 0 && deck.slide_by_id(w.doc, w.find.saved_slide) != nil {
			w.selected = w.find.saved_slide
		}
		saved_is_notes := false
		if s := deck.slide_by_id(w.doc, w.selected); s != nil && w.find.saved_text.id == s.notes.info.id {
			saved_is_notes = true
		}
		if saved_is_notes {
			w.notes_shown = true
		} else if w.find.opened_notes && !w.find.saved_notes_shown {
			w.notes_shown = false
		}
		window_sync(w)
		if !sdlhost.restore_text_snapshot(w.find.saved_text) {
			_ = sdlhost.request_text_focus(w.find.saved_text.id)
		}
	} else if w.find.saved_focus_id != 0 {
		if w.find.saved_slide != 0 && deck.slide_by_id(w.doc, w.find.saved_slide) != nil {
			w.selected = w.find.saved_slide
		}
		if w.find.opened_notes && !w.find.saved_notes_shown {
			w.notes_shown = false
		}
		window_sync(w)
		_ = sdlhost.request_focus(w.find.saved_focus_id)
	} else {
		if w.find.opened_notes && !w.find.saved_notes_shown {
			w.notes_shown = false
		}
		_ = sdlhost.blur_text_focus()
	}

	w.find.has_saved_text = false
	w.find.saved_focus_id = 0
	w.find.opened_notes = false
	return true
}

find_reset :: proc(w: ^Window) {
	w.find.open = false
	w.find.landed = false
	w.find.cache_valid = false
	w.find.current = -1
	w.find.notice_len = 0
	w.find.has_saved_text = false
	w.find.saved_focus_id = 0
	w.find.opened_notes = false
	if w.find.storage != nil {
		clear(&w.find.storage.matches)
	}
}

find_set_query :: proc(w: ^Window, text: string) -> bool {
	if !utf8.valid_string(text) || strings.contains_rune(text, '\n') || len(text) > FIND_QUERY_MAX {
		return false
	}
	w.find.query_len = copy(w.find.query_buf[:], text)
	w.find.notice_len = 0
	w.find.landed = false
	w.find.cache_valid = false
	w.find.current = -1
	find_ensure_matches(w)
	return true
}

find_set_replace :: proc(w: ^Window, text: string) -> bool {
	if !utf8.valid_string(text) || strings.contains_rune(text, '\n') || len(text) > FIND_REPLACE_MAX {
		return false
	}
	w.find.replace_len = copy(w.find.replace_buf[:], text)
	w.find.notice_len = 0
	return true
}

find_toggle_match_case :: proc(w: ^Window) -> bool {
	w.find.match_case = !w.find.match_case
	w.find.notice_len = 0
	w.find.landed = false
	w.find.cache_valid = false
	w.find.current = -1
	find_ensure_matches(w)
	return true
}

find_toggle_whole_word :: proc(w: ^Window) -> bool {
	w.find.whole_word = !w.find.whole_word
	w.find.notice_len = 0
	w.find.landed = false
	w.find.cache_valid = false
	w.find.current = -1
	find_ensure_matches(w)
	return true
}

find_view_id_for_match :: proc(w: ^Window, m: deck.Find_Match) -> dagda.Object_Id {
	s := deck.slide_by_id(w.doc, m.slide)
	if s == nil { return 0 }
	if m.field == deck.title_field(s).info.id {
		return headline_id(w, deck.title_field(s).info.id)
	}
	if _, sh, _ := deck.find_shape(w.doc, m.field); sh != nil {
		return shape_text_view_id(w, m.field)
	}
	return m.field
}

find_select_current :: proc(w: ^Window, backward := false) -> bool {
	matches := find_matches_slice(w)
	if w.find.current < 0 || w.find.current >= len(matches) {
		return false
	}
	m := matches[w.find.current]
	w.selected = m.slide
	w.box.selected, w.box.drag = 0, {}
	w.box.multi.count, w.box.multi.moving = 0, false
	w.box.ending_edit = 0
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
	if m.is_notes && !w.notes_shown {
		w.notes_shown = true
		w.find.opened_notes = true
	}
	// A match in a shape opens that shape's text for editing.
	if _, sh, _ := deck.find_shape(w.doc, m.field); sh != nil {
		w.box.selected = sh.id
		_ = shape_text_begin(w, sh.id)
	}
	window_sync(w)
	view_id := find_view_id_for_match(w, m)
	if view_id != 0 {
		anchor := backward ? m.end : m.start
		caret := backward ? m.start : m.end
		if !sdlhost.request_text_selection(view_id, anchor, caret) {
			_ = sdlhost.request_text_focus(view_id)
		}
	}
	w.find.landed = true
	return true
}

find_step :: proc(w: ^Window, delta: int) -> bool {
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	if find_is_composing(w) || w.find.query_len == 0 {
		return false
	}
	find_ensure_matches(w)
	matches := find_matches_slice(w)
	w.find.notice_len = 0
	if len(matches) == 0 {
		return true
	}
	if !w.find.landed {
		if delta > 0 {
			if w.find.current < 0 || w.find.current >= len(matches) {
				w.find.current = find_first_on_slide(w, w.selected)
			}
		} else {
			if w.find.current <= 0 || w.find.current >= len(matches) {
				w.find.current = len(matches) - 1
			} else {
				w.find.current -= 1
			}
		}
	} else {
		w.find.current = (w.find.current + delta + len(matches)) % len(matches)
	}
	return find_select_current(w, delta < 0)
}

@(private = "file")
find_field_rank :: proc(d: ^deck.Deck, slide: deck.Slide_Id, field: dagda.Object_Id) -> (slide_idx: int, layer_idx: int) {
	slide_idx = deck.slide_index(d, slide)
	if slide_idx < 0 { return -1, -1 }
	s := deck.slide_by_id(d, slide)
	if s == nil { return -1, -1 }
	if field == s.notes.info.id {
		return slide_idx, deck.layer_count(s)
	}
	return slide_idx, deck.layer_index(s, field)
}

@(private = "file")
find_next_after :: proc(w: ^Window, slide: deck.Slide_Id, field: dagda.Object_Id, after_byte: int) -> int {
	matches := find_matches_slice(w)
	if len(matches) == 0 { return -1 }
	s_rank, f_rank := find_field_rank(w.doc, slide, field)
	for m, i in matches {
		ms, mf := find_field_rank(w.doc, m.slide, m.field)
		if ms > s_rank || (ms == s_rank && mf > f_rank) || (ms == s_rank && mf == f_rank && m.start >= after_byte) {
			return i
		}
	}
	return 0
}

find_replace_current :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	if !w.find.open || find_is_composing(w) || w.find.query_len == 0 {
		return false
	}
	find_ensure_matches(w)
	matches := find_matches_slice(w)
	if len(matches) == 0 {
		return true
	}
	idx := clamp(w.find.current, 0, len(matches) - 1)
	m := matches[idx]
	repl := find_replace_text(w)
	res := deck.replace_match(w.doc, m, repl, action_actor(origin))
	if res.err != .None {
		return false
	}
	w.find.notice_len = 0
	w.find.cache_valid = false
	find_ensure_matches(w)
	next_matches := find_matches_slice(w)
	if len(next_matches) == 0 {
		w.find.current = -1
		w.find.landed = false
		return true
	}
	w.find.current = find_next_after(w, m.slide, m.field, m.start + len(repl))
	_ = find_select_current(w, false)
	return true
}

find_replace_all :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	if !w.find.open || find_is_composing(w) || w.find.query_len == 0 {
		return false
	}
	opts := deck.Find_Options{match_case = w.find.match_case, whole_word = w.find.whole_word}
	replaced, res := deck.replace_all(w.doc, find_query(w), find_replace_text(w), opts, action_actor(origin))
	if res.err != .None {
		return false
	}
	w.find.cache_valid = false
	find_ensure_matches(w)
	w.find.landed = false
	if replaced == 0 {
		w.find.notice_len = copy(w.find.notice_buf[:], "No matches")
	} else {
		msg := fmt.bprintf(w.find.notice_buf[:], "Replaced %d", replaced)
		w.find.notice_len = len(msg)
	}
	return true
}

find_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if !w.find.open || id == 0 {
		return false, false
	}
	switch id {
	case find_id(w, FIND_ID_PREV):
		return find_step(w, -1), true
	case find_id(w, FIND_ID_NEXT):
		return find_step(w, +1), true
	case find_id(w, FIND_ID_CASE):
		return find_toggle_match_case(w), true
	case find_id(w, FIND_ID_WORD):
		return find_toggle_whole_word(w), true
	case find_id(w, FIND_ID_CLOSE):
		return find_close(w), true
	case find_id(w, FIND_ID_REPLACE_BTN):
		return find_replace_current(w, origin), true
	case find_id(w, FIND_ID_REPLACE_ALL_BTN):
		return find_replace_all(w, origin), true
	}
	return false, false
}

// Map a visible editor element ID on the selected slide back to its document
// field ID. Returns false for thumbnails, Present labels, and other slides so
// highlights only paint in visible editor fields.
find_editor_doc_id :: proc(w: ^Window, view_id: dagda.Object_Id) -> (dagda.Object_Id, bool) {
	if view_id == 0 { return 0, false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return 0, false }
	if view_id == headline_id(w, deck.title_field(s).info.id) {
		return deck.title_field(s).info.id, true
	}
	if view_id == deck.body_field(s).info.id {
		return deck.body_field(s).info.id, true
	}
	if view_id == s.notes.info.id {
		return s.notes.info.id, w.notes_shown
	}
	if deck.is_free_text(s, view_id) {
		return view_id, true
	}
	if owner, sh := shape_text_view_owner(w, view_id); sh != nil && owner == s {
		return sh.id, true
	}
	return 0, false
}

// Append highlight spans for every match in a visible editor field on the
// selected slide. No-op when the Find bar is closed.
find_append_highlights :: proc(w: ^Window, view_id: dagda.Object_Id, spans: ^[dynamic]dagda.Text_Style_Span) {
	if !w.find.open || w.presenting || w.sorter.active {
		return
	}
	matches := find_matches_slice(w)
	if len(matches) == 0 {
		return
	}
	doc_id, ok := find_editor_doc_id(w, view_id)
	if !ok {
		return
	}
	for m, i in matches {
		if m.slide != w.selected || m.field != doc_id {
			continue
		}
		bg := i == w.find.current ? FIND_CURRENT_BG : FIND_MATCH_BG
		append(spans, dagda.Text_Style_Span{
			start = m.start,
			end   = m.end,
			style = {background = bg, color = FIND_MATCH_INK},
		})
	}
}

find_status_text :: proc(w: ^Window) -> string {
	if w.find.storage == nil { return "" }
	if w.find.notice_len > 0 {
		return find_notice(w)
	}
	if w.find.query_len == 0 {
		return ""
	}
	matches := find_matches_slice(w)
	if len(matches) == 0 {
		return "No matches"
	}
	cur := clamp(w.find.current, 0, len(matches) - 1)
	return fmt.bprintf(w.find.storage.status_buf[:], "%d of %d", cur + 1, len(matches))
}

find_bar_height :: proc(w: ^Window) -> f32 {
	if !w.find.open || w.presenting || w.sorter.active {
		return 0
	}
	fh := chrome_field_h(w)
	row_h := max(f32(34), fh + 6)
	rows := w.find.replace_mode ? f32(2) : f32(1)
	return rows * row_h + 10
}

find_bar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	for i in 0 ..< 5 {
		w.tooltips[FIND_TOOLTIP_BASE + i] = {}
	}
	if !w.find.open || w.presenting || w.sorter.active || w.find.storage == nil {
		return 0
	}
	find_ensure_matches(w)
	bar := w.chrome.find_rect
	if bar.width <= 32 || bar.height <= 16 {
		return 0
	}

	c := &w.chrome
	t := c.tokens
	px := c.control_px
	spx := c.small_px
	bh := c.button_h
	fh := chrome_field_h(w)
	row_h := max(f32(34), fh + 6)
	pad_x := f32(10)
	gap := f32(6)

	// Bar background and bottom divider.
	bg_id := find_id(w, FIND_ID_BG)
	border_id := find_id(w, FIND_ID_BORDER)
	chrome_add_graphic(w, {id = bg_id, fill = t.surface})
	out[n] = {info = {id = bg_id}, kind = .Rectangle, bounds = bar}
	n += 1
	chrome_add_graphic(w, {id = border_id, fill = chrome_divider_color(w)})
	out[n] = {info = {id = border_id}, kind = .Rectangle, bounds = {bar.x, bar.y + bar.height - 1, bar.width, 1}}
	n += 1

	matches := find_matches_slice(w)
	has_matches := len(matches) > 0
	status := find_status_text(w)

	// Measure Row 1 controls so nothing clips even at narrow widths.
	prev_w := max(bh, math.ceil(chrome_measure_text(w, "Prev", px)) + 16)
	next_w := max(bh, math.ceil(chrome_measure_text(w, "Next", px)) + 16)
	case_w := max(bh, math.ceil(chrome_measure_text(w, "Aa", px)) + 14)
	word_w := max(bh, math.ceil(chrome_measure_text(w, "Word", px)) + 16)
	close_w := max(bh, math.ceil(chrome_measure_text(w, "×", px)) + 14)
	status_sample := len(status) > 0 ? status : "No matches"
	status_w := len(status) > 0 ? math.ceil(chrome_measure_text(w, status_sample, spx)) + 16 : f32(0)

	controls_w := prev_w + next_w + case_w + word_w + close_w + 5 * gap + (status_w > 0 ? status_w + gap : 0)
	avail_w := max(f32(60), bar.width - 2 * pad_x)
	input_w := clamp(avail_w - controls_w, f32(80), f32(320))
	if input_w + controls_w > avail_w {
		// Shrink buttons proportionally on very narrow widths so text never overflows.
		scale := max(f32(0.45), (avail_w - 64) / max(1, controls_w))
		prev_w = math.floor(prev_w * scale)
		next_w = math.floor(next_w * scale)
		case_w = math.floor(case_w * scale)
		word_w = math.floor(word_w * scale)
		close_w = math.floor(close_w * scale)
		status_w = math.floor(status_w * scale)
		controls_w = prev_w + next_w + case_w + word_w + close_w + 5 * gap + (status_w > 0 ? status_w + gap : 0)
		input_w = max(f32(48), avail_w - controls_w)
	}

	row1_y := bar.y + 5 + math.floor((row_h - bh) * 0.5)
	row1_fy := bar.y + 5 + math.floor((row_h - fh) * 0.5)
	x := bar.x + pad_x

	// Search input.
	qid := find_id(w, FIND_ID_QUERY)
	out[n] = {
		info   = {id = qid, role = ROLE_FIND_QUERY},
		kind   = .Label,
		text   = find_query(w),
		bounds = {x, row1_fy, input_w, fh},
	}
	chrome_add_a11y(w, {id = qid, role = .Text_Field, name = "Find"})
	chrome_field_label(w, qid)
	n += 1
	x += input_w + gap

	// Match count / status label.
	if status_w > 0 {
		sid := find_id(w, FIND_ID_STATUS)
		out[n] = {
			info   = {id = sid, role = ROLE_FIND_STATUS},
			kind   = .Label,
			text   = status,
			bounds = {x, row1_y, status_w, bh},
		}
		st_px := dialog_font_size(w, status, status_w, spx)
		chrome_add_label_style(w, sid, {
			box       = .None,
			color     = chrome_muted_text(w),
			font_size = st_px,
			align     = .Left,
			valign    = .Middle,
		})
		n += 1
		x += status_w + gap
	}

	emit_btn :: proc(
		w: ^Window,
		out: []dagda.Canvas_Element,
		n: ^int,
		id: dagda.Object_Id,
		role, label, a11y_name: string,
		bounds: dagda.Rect,
		enabled: bool,
		active: bool,
		px: f32,
	) {
		out[n^] = {
			info     = {id = id, role = role},
			kind     = .Button,
			text     = label,
			bounds   = bounds,
			disabled = !enabled,
		}
		style := chrome_ghost_button_style(w, active, dialog_font_size(w, label, bounds.width, px))
		chrome_add_button_style(w, id, style)
		chrome_add_a11y(w, {id = id, role = .Button, name = a11y_name})
		n^ += 1
	}

	prev_id := find_id(w, FIND_ID_PREV)
	next_id := find_id(w, FIND_ID_NEXT)
	case_id := find_id(w, FIND_ID_CASE)
	word_id := find_id(w, FIND_ID_WORD)
	close_id := find_id(w, FIND_ID_CLOSE)

	emit_btn(w, out, &n, prev_id, ROLE_FIND_PREV, "Prev", "Previous match", {x, row1_y, prev_w, bh}, has_matches, false, px)
	x += prev_w + gap
	emit_btn(w, out, &n, next_id, ROLE_FIND_NEXT, "Next", "Next match", {x, row1_y, next_w, bh}, has_matches, false, px)
	x += next_w + gap
	emit_btn(w, out, &n, case_id, ROLE_FIND_CASE, "Aa", "Match case", {x, row1_y, case_w, bh}, true, w.find.match_case, px)
	x += case_w + gap
	emit_btn(w, out, &n, word_id, ROLE_FIND_WORD, "Word", "Whole word", {x, row1_y, word_w, bh}, true, w.find.whole_word, px)
	x += word_w + gap
	close_x := max(x, bar.x + bar.width - pad_x - close_w)
	emit_btn(w, out, &n, close_id, ROLE_FIND_CLOSE, "×", "Close Find", {close_x, row1_y, close_w, bh}, true, false, px)

	w.notes_toggle[FIND_TOGGLE_CASE_SLOT] = {id = case_id, state = w.find.match_case ? .On : .Off}
	w.notes_toggle[FIND_TOGGLE_WORD_SLOT] = {id = word_id, state = w.find.whole_word ? .On : .Off}
	w.tooltips[FIND_TOOLTIP_BASE + 0] = {id = prev_id, text = "Previous Match"}
	w.tooltips[FIND_TOOLTIP_BASE + 1] = {id = next_id, text = "Next Match"}
	w.tooltips[FIND_TOOLTIP_BASE + 2] = {id = case_id, text = "Match Case"}
	w.tooltips[FIND_TOOLTIP_BASE + 3] = {id = word_id, text = "Whole Word"}
	w.tooltips[FIND_TOOLTIP_BASE + 4] = {id = close_id, text = "Close Find"}

	members := &w.find.storage.scope_members
	mc := 0
	members[mc] = qid; mc += 1

	// Row 2: Replace input, Replace, Replace All (when in Replace mode).
	if w.find.replace_mode {
		row2_y := bar.y + 5 + row_h + math.floor((row_h - bh) * 0.5)
		row2_fy := bar.y + 5 + row_h + math.floor((row_h - fh) * 0.5)
		rx := bar.x + pad_x
		repl_w := max(bh, math.ceil(chrome_measure_text(w, "Replace", px)) + 18)
		rall_w := max(bh, math.ceil(chrome_measure_text(w, "Replace All", px)) + 18)
		r_input_w := min(input_w, max(f32(60), avail_w - repl_w - rall_w - 2 * gap))
		if r_input_w + repl_w + rall_w + 2 * gap > avail_w {
			scale := max(f32(0.45), (avail_w - 64) / max(1, repl_w + rall_w + 2 * gap))
			repl_w = math.floor(repl_w * scale)
			rall_w = math.floor(rall_w * scale)
			r_input_w = max(f32(48), avail_w - repl_w - rall_w - 2 * gap)
		}

		rid := find_id(w, FIND_ID_REPLACE_INPUT)
		rbtn := find_id(w, FIND_ID_REPLACE_BTN)
		rall := find_id(w, FIND_ID_REPLACE_ALL_BTN)

		out[n] = {
			info   = {id = rid, role = ROLE_FIND_REPLACE_INPUT},
			kind   = .Label,
			text   = find_replace_text(w),
			bounds = {rx, row2_fy, r_input_w, fh},
		}
		chrome_add_a11y(w, {id = rid, role = .Text_Field, name = "Replace with"})
		chrome_field_label(w, rid)
		n += 1
		rx += r_input_w + gap

		emit_btn(w, out, &n, rbtn, ROLE_FIND_REPLACE_BTN, "Replace", "Replace", {rx, row2_y, repl_w, bh}, has_matches, false, px)
		rx += repl_w + gap
		emit_btn(w, out, &n, rall, ROLE_FIND_REPLACE_ALL_BTN, "Replace All", "Replace All", {rx, row2_y, rall_w, bh}, has_matches, false, px)

		members[mc] = rid; mc += 1
		members[mc] = rbtn; mc += 1
		members[mc] = rall; mc += 1
	}

	members[mc] = prev_id; mc += 1
	members[mc] = next_id; mc += 1
	members[mc] = case_id; mc += 1
	members[mc] = word_id; mc += 1
	members[mc] = close_id; mc += 1

	w.chrome.scopes[FIND_SCOPE_INDEX] = {
		id      = find_id(w, FIND_ID_SCOPE),
		role    = ROLE_FIND_SCOPE,
		kind    = .Group,
		members = members[:mc],
	}

	return n
}
