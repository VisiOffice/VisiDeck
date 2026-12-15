package main

import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

ROLE_SELECTION_PANE_SEARCH :: "selection_pane.search"
ROLE_SELECTION_PANE_LOCK :: "selection_pane.lock"
ROLE_SELECTION_PANE_DISCLOSURE :: "selection_pane.disclosure"
SELECTION_PANE_SEARCH_SLOT_FROM_END :: SELECTION_PANE_RENAME_SLOT_FROM_END + 1
SELECTION_PANE_ROW_TOOLTIP_BASE :: RIBBON_TOOLTIP_BASE + RIBBON_TOOLTIPS
SELECTION_PANE_ROW_CONTROLS :: 2 * SELECTION_PANE_ROWS + deck.MAX_SLIDE_GROUPS

selection_pane_reset_tree :: proc(w: ^Window) {
	sp := &w.selection_pane
	if sp.storage != nil {
		clear(&sp.storage.collapsed)
		sp.storage.previous_count = 0
	}
	sp.query_len, sp.cursor, sp.anchor = 0, 0, 0
}

selection_pane_query :: proc(w: ^Window, text: string) -> bool {
	sp := &w.selection_pane
	if len(text) > len(sp.query) || !utf8.valid_string(text) || strings.contains_any(text, "\r\n") { return false }
	sp.query_len = copy(sp.query[:], text)
	sp.drag = {}
	return true
}

// Compare equal-length runs of Unicode characters. Case-equivalent characters
// can occupy different numbers of UTF-8 bytes.
selection_pane_matches :: proc(name, query: string) -> bool {
	end := 0
	for _ in query {
		if end == len(name) { return false }
		_, width := utf8.decode_rune_in_string(name[end:])
		end += width
	}
	for _, start in name {
		if strings.equal_fold(name[start:end], query) { return true }
		if end == len(name) { break }
		_, width := utf8.decode_rune_in_string(name[end:])
		end += width
	}
	return false
}

// The tree is in preorder. A search includes the path to each hit, even
// through a closed group. Clearing the search restores the stored folds.
selection_pane_project :: proc(w: ^Window, s: ^deck.Slide, out: []dagda.Object_Id) -> int {
	n := selection_pane_visible_objects(s, out)
	sp := &w.selection_pane
	if n == 0 || sp.storage == nil { return n }
	if sp.query_len == 0 && len(sp.storage.collapsed) == 0 { return n }

	query := string(sp.query[:sp.query_len])
	path: [deck.MAX_SLIDE_GROUPS]int
	keep: [SELECTION_PANE_ROWS]bool
	folded_depth := -1
	count := 0
	for id, i in out[:n] {
		depth := deck.group_depth(s, id)
		if len(query) == 0 {
			if folded_depth >= 0 && depth > folded_depth { continue }
			folded_depth = sp.storage.collapsed[id] ? depth : -1
			out[count] = id
			count += 1
			continue
		}
		if deck.is_group(s, id) { path[depth] = i }
		buf: [SELECTION_PANE_LABEL_BYTES]u8
		if selection_pane_matches(object_display_name(s, id, buf[:]), query) {
			keep[i] = true
			for ancestor in path[:depth] { keep[ancestor] = true }
		}
	}
	if len(query) > 0 {
		for id, i in out[:n] {
			if keep[i] { out[count] = id; count += 1 }
		}
	}
	return count
}

selection_pane_disclose :: proc(w: ^Window, group: dagda.Object_Id) -> bool {
	sp := &w.selection_pane
	if sp.query_len != 0 || !window_is_group(w, group) { return false }
	if sp.storage.collapsed[group] {
		delete_key(&sp.storage.collapsed, group)
	} else {
		sp.storage.collapsed[group] = true
	}
	_ = sdlhost.request_focus(group ~ sp.mask)
	return true
}

selection_pane_tree_arrow :: proc(w: ^Window, s: ^deck.Slide, obj: dagda.Object_Id, key: sdlhost.Key, rows: []dagda.Object_Id) -> bool {
	sp := &w.selection_pane
	group := deck.is_group(s, obj)
	left := key == .Left
	if group && sp.query_len == 0 && left != sp.storage.collapsed[obj] {
		return selection_pane_disclose(w, obj)
	}
	target := deck.group_of(s, obj)
	if !left {
		i := selection_pane_row_index(rows, obj) + 1
		if !group || i >= len(rows) || deck.group_of(s, rows[i]) != obj { return true }
		target = rows[i]
	}
	if target != 0 { _ = sdlhost.request_focus(target ~ sp.mask) }
	return true
}

selection_pane_search_field :: proc(w: ^Window, el: ^dagda.Canvas_Element, bounds: dagda.Rect) {
	sp := &w.selection_pane
	t := w.chrome.tokens
	id := sp.search_id
	el^ = {info = {id = id, role = ROLE_SELECTION_PANE_SEARCH}, kind = .Label, bounds = bounds, text = string(sp.query[:sp.query_len])}
	chrome_add_a11y(w, {id = id, role = .Text_Field, name = "Search objects"})
	chrome_field_label(w, id)
	ph := chrome_muted_text(w)
	w.placeholders[len(w.placeholders) - SELECTION_PANE_RENAME_SLOT_FROM_END] = {id = id, text = "Search objects…", color = {ph.r, ph.g, ph.b, ph.a}}
	border := sp.host_focused_id == id ? t.accent : t.border
	w.field_colors[len(w.field_colors) - SELECTION_PANE_SEARCH_SLOT_FROM_END] = {
		id = id, text = {t.text.r, t.text.g, t.text.b, t.text.a},
		background = {t.control.r, t.control.g, t.control.b, t.control.a},
		border = {border.r, border.g, border.b, border.a},
	}
}

selection_pane_row_button :: proc(w: ^Window, el: ^dagda.Canvas_Element, id: dagda.Object_Id, role, label, name: string, bounds: dagda.Rect, px: f32, active: bool) {
	sp := &w.selection_pane
	el^ = {info = {id = id, role = role}, kind = sp.blur_id == id ? .Label : .Button, bounds = bounds, text = label}
	style := chrome_ghost_button_style(w, false, px)
	style.corner_radius = 4
	style.inset = 0
	if active { style.text = w.chrome.tokens.accent }
	chrome_add_button_style(w, id, style)
	_ = chrome_add_optional_a11y(w, {id = id, role = .Button, name = name})
	sp.storage.tab_order[sp.tab_used] = {id = id, index = -1}
	sp.tab_used += 1
}

// Reveal newly selected canvas objects through closed groups. Remember the
// selection so rebuilding the frame cannot undo a user's subsequent collapse.
selection_pane_follow_selection :: proc(w: ^Window, s: ^deck.Slide) -> dagda.Object_Id {
	st := w.selection_pane.storage
	ids := selected_objects(w)
	editing := active_box(w)
	if len(ids) == 0 && editing != 0 { ids = []dagda.Object_Id{editing} }
	reveal: dagda.Object_Id
	if w.keyboard.canvas_active || w.format.selection.active {
		for id in ids {
			if selection_pane_row_index(st.previous_selection[:st.previous_count], id) >= 0 { continue }
			if !pane_object_ok(s, id) { continue }
			for parent := deck.group_of(s, id); parent != 0; parent = deck.group_of(s, parent) {
				delete_key(&st.collapsed, parent)
			}
			reveal = id
		}
	}
	if reveal != 0 {
		w.selection_pane.anchor = reveal
		w.selection_pane.cursor = reveal
	}
	st.previous_count = copy(st.previous_selection[:], ids)
	return reveal
}
