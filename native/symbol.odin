// Insert > Symbol… modal picker: curated Unicode symbol table, search by
// Unicode name or code point, category filtering, persistent recently used
// symbols, keyboard grid navigation, and single-undo insertion at the caret.
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import aw "../atomic_write"
import deck "../deck"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"

SYMBOL_RECENT_MAX :: 20
SYMBOL_QUERY_MAX :: 96
SYMBOL_MAX_COLS :: 10
SYMBOL_MAX_VISIBLE_ROWS :: 8
SYMBOL_GRID_CELLS_MAX :: SYMBOL_MAX_COLS * SYMBOL_MAX_VISIBLE_ROWS
SYMBOL_DIALOG_ELEMENTS :: 160

SYMBOL_ID_MENU :: 0
SYMBOL_ID_PANEL :: 1
SYMBOL_ID_TITLE :: 2
SYMBOL_ID_SEARCH :: 3
SYMBOL_ID_CAT_SCOPE :: 4
SYMBOL_ID_CAT_0 :: 5
SYMBOL_ID_RECENT_LABEL :: SYMBOL_ID_CAT_0 + len(Symbol_Category)
SYMBOL_ID_GRID_LABEL :: SYMBOL_ID_RECENT_LABEL + 1
SYMBOL_ID_GRID :: SYMBOL_ID_GRID_LABEL + 1
SYMBOL_ID_SCROLL_UP :: SYMBOL_ID_GRID + 1
SYMBOL_ID_SCROLL_DOWN :: SYMBOL_ID_SCROLL_UP + 1
SYMBOL_ID_PREVIEW_GLYPH :: SYMBOL_ID_SCROLL_DOWN + 1
SYMBOL_ID_PREVIEW_NAME :: SYMBOL_ID_PREVIEW_GLYPH + 1
SYMBOL_ID_PREVIEW_CODE :: SYMBOL_ID_PREVIEW_NAME + 1
SYMBOL_ID_INSERT :: SYMBOL_ID_PREVIEW_CODE + 1
SYMBOL_ID_CANCEL :: SYMBOL_ID_INSERT + 1
SYMBOL_ID_CELL_BG :: SYMBOL_ID_CANCEL + 1
SYMBOL_ID_RECENT_CELL_0 :: SYMBOL_ID_CELL_BG + 1
SYMBOL_ID_GRID_CELL_0 :: SYMBOL_ID_RECENT_CELL_0 + SYMBOL_RECENT_MAX
SYMBOL_VIEW_ID_COUNT :: SYMBOL_ID_GRID_CELL_0 + SYMBOL_GRID_CELLS_MAX

ROLE_SYMBOL_MENU :: "insert.symbol"
ROLE_SYMBOL_PANEL :: "symbol.panel"
ROLE_SYMBOL_TITLE :: "symbol.title"
ROLE_SYMBOL_SEARCH :: "symbol.search"
ROLE_SYMBOL_CATEGORIES :: "symbol.categories"
ROLE_SYMBOL_CATEGORY :: "symbol.category"
ROLE_SYMBOL_RECENT_LABEL :: "symbol.recent_label"
ROLE_SYMBOL_RECENT_CELL :: "symbol.recent_cell"
ROLE_SYMBOL_GRID_LABEL :: "symbol.grid_label"
ROLE_SYMBOL_GRID :: "symbol.grid"
ROLE_SYMBOL_CELL :: "symbol.cell"
ROLE_SYMBOL_PREVIEW_GLYPH :: "symbol.preview_glyph"
ROLE_SYMBOL_PREVIEW_NAME :: "symbol.preview_name"
ROLE_SYMBOL_PREVIEW_CODE :: "symbol.preview_code"
ROLE_SYMBOL_INSERT :: "symbol.insert"
ROLE_SYMBOL_CANCEL :: "symbol.cancel"

SYMBOL_DOUBLE_CLICK_MS :: u64(500)
SYMBOL_CATEGORY_SCOPE_INDEX :: 6

Symbol_Storage :: struct {
	view_ids:          [SYMBOL_VIEW_ID_COUNT]dagda.Object_Id,
	filtered:          [len(SYMBOL_TABLE)]int,
	cat_members:       [len(Symbol_Category)]dagda.Object_Id,
	grid_header_buf:   [64]u8,
	code_buf:          [24]u8,
	preview_glyph_buf: [8]u8,
	recent_glyph_buf:  [SYMBOL_RECENT_MAX][8]u8,
	grid_a11y_buf:     [128]u8,
}

Symbol_State :: struct {
	storage:           ^Symbol_Storage,
	open:              bool,
	target_field_id:   dagda.Object_Id,
	target_doc_id:     dagda.Object_Id,
	target_slide:      deck.Slide_Id,
	target_lo:         int,
	target_hi:         int,
	target_typing:     Maybe(deck.Character),
	target_family_buf: [64]u8,
	target_family_len: int,
	has_target_family: bool,

	query_buf:         [SYMBOL_QUERY_MAX]u8,
	query_len:         int,
	submit_on_commit:  bool,
	category:          Symbol_Category,
	filtered_count:    int,

	recent:            [SYMBOL_RECENT_MAX]rune,
	recent_count:      int,
	recent_loaded:     bool,
	recent_path:       string,

	in_recent:         bool,
	cursor:            int,
	scroll_row:        int,

	last_cols:         int,
	last_vis_rows:     int,
	last_recent_show:  int,
	last_cell_w:       f32,
	last_cell_h:       f32,
	recent_rect:       dagda.Rect,
	grid_rect:         dagda.Rect,
	scroll_up_rect:    dagda.Rect,
	scroll_down_rect:  dagda.Rect,
	has_scroll_up:     bool,
	has_scroll_down:   bool,

	last_click_rune:   rune,
	last_click_at:     time.Tick,
	has_last_click:    bool,
}

symbol_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.symbol.storage != nil ? w.symbol.storage.view_ids[slot] : 0
}

user_recent_symbols_file :: proc() -> string {
	dir, err := os.user_config_dir(context.allocator)
	if err != nil { return "" }
	defer delete(dir)
	return filepath.join({dir, "visideck", "recent_symbols.txt"}) or_else ""
}

symbol_lookup :: proc(ch: rune) -> (Symbol_Entry, bool) {
	table := SYMBOL_TABLE
	for entry in table {
		if entry.ch == ch {
			return entry, true
		}
	}
	return {}, false
}

symbol_format_glyph :: proc(ch: rune, buf: []u8) -> string {
	encoded, n := utf8.encode_rune(ch)
	if n <= 0 || n > len(buf) { return "" }
	copy(buf[:n], encoded[:n])
	return string(buf[:n])
}

symbol_display_name :: proc(ch: rune) -> string {
	if entry, ok := symbol_lookup(ch); ok {
		return entry.name
	}
	return "UNICODE CHARACTER"
}

symbol_query :: proc(w: ^Window) -> string {
	return string(w.symbol.query_buf[:w.symbol.query_len])
}

symbol_has_caret :: proc(w: ^Window) -> bool {
	if w.presenting || w.sorter.active || w.file.prompt != .None || w.help.dialog != .None || w.choosing != .None {
		return false
	}
	field, _, _ := format_selection(w)
	return field != nil
}

// Parse persisted recent code points (one hex value per line, optional U+ prefix).
symbol_parse_recent :: proc(text: string, out: []rune) -> (count: int) {
	rest := text
	for len(rest) > 0 && count < len(out) {
		line := rest
		if nl := strings.index_byte(rest, '\n'); nl >= 0 {
			line = rest[:nl]
			rest = rest[nl + 1:]
		} else {
			rest = ""
		}
		tok := strings.trim_space(line)
		if len(tok) == 0 { continue }
		if strings.has_prefix(tok, "U+") || strings.has_prefix(tok, "u+") {
			tok = tok[2:]
		} else if strings.has_prefix(tok, "0x") || strings.has_prefix(tok, "0X") {
			tok = tok[2:]
		}
		v, ok := strconv.parse_u64_of_base(tok, 16)
		if !ok || v == 0 || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) {
			continue
		}
		ch := rune(v)
		dup := false
		for existing in out[:count] {
			if existing == ch {
				dup = true
				break
			}
		}
		if dup { continue }
		out[count] = ch
		count += 1
	}
	return count
}

symbol_format_recent :: proc(recent: []rune, buf: []u8) -> string {
	b := strings.builder_from_bytes(buf)
	for ch in recent {
		fmt.sbprintf(&b, "U+%04X\n", u32(ch))
	}
	return strings.to_string(b)
}

symbol_load_recent :: proc(w: ^Window) {
	if w.symbol.recent_loaded { return }
	w.symbol.recent_loaded = true
	if w.symbol.recent_path == "" { return }
	bytes, err := os.read_entire_file(w.symbol.recent_path, context.allocator)
	if err != nil { return }
	defer delete(bytes)
	w.symbol.recent_count = symbol_parse_recent(string(bytes), w.symbol.recent[:])
}

symbol_save_recent :: proc(w: ^Window) {
	if w.symbol.recent_path == "" { return }
	dir := filepath.dir(w.symbol.recent_path)
	if len(dir) > 0 && dir != "." {
		_ = os.make_directory_all(dir)
	}
	buf: [SYMBOL_RECENT_MAX * 16]u8
	content := symbol_format_recent(w.symbol.recent[:w.symbol.recent_count], buf[:])
	exists, perm, inspect_err := aw.inspect(w.symbol.recent_path)
	if inspect_err != .None { return }
	_ = aw.write_bytes(w.symbol.recent_path, transmute([]u8)content, exists, perm)
}

symbol_record_recent :: proc(w: ^Window, ch: rune) {
	if ch == 0 { return }
	s := &w.symbol
	at := -1
	for i in 0 ..< s.recent_count {
		if s.recent[i] == ch {
			at = i
			break
		}
	}
	if at < 0 {
		if s.recent_count < SYMBOL_RECENT_MAX {
			s.recent_count += 1
		}
		at = s.recent_count - 1
	}
	for i := at; i > 0; i -= 1 {
		s.recent[i] = s.recent[i - 1]
	}
	s.recent[0] = ch
	symbol_save_recent(w)
}

symbol_matches_query :: proc(entry: Symbol_Entry, query: string) -> bool {
	q := strings.trim_space(query)
	if len(q) == 0 { return true }
	code_buf: [16]u8
	code_str := fmt.bprintf(code_buf[:], "U+%04X", u32(entry.ch))
	cat_labels := SYMBOL_CATEGORY_LABELS
	cat_name := cat_labels[entry.category]

	rest := q
	for len(rest) > 0 {
		for len(rest) > 0 && (rest[0] == ' ' || rest[0] == '\t') {
			rest = rest[1:]
		}
		if len(rest) == 0 { break }
		end := 0
		for end < len(rest) && rest[end] != ' ' && rest[end] != '\t' {
			end += 1
		}
		tok := rest[:end]
		rest = rest[end:]

		matched := contains_ascii_fold(entry.name, tok) ||
		           contains_ascii_fold(code_str, tok) ||
		           contains_ascii_fold(cat_name, tok) ||
		           strings.contains(entry.glyph, tok)
		if !matched {
			return false
		}
	}
	return true
}

symbol_search :: proc(category: Symbol_Category, query: string, out: []int) -> (count: int) {
	table := SYMBOL_TABLE
	for entry, i in table {
		if category != .All && entry.category != category {
			continue
		}
		if !symbol_matches_query(entry, query) {
			continue
		}
		if count < len(out) {
			out[count] = i
			count += 1
		}
	}
	return count
}

symbol_recent_visible_count :: proc(w: ^Window) -> int {
	s := &w.symbol
	if s.query_len > 0 || s.category != .All || s.recent_count == 0 {
		return 0
	}
	return s.recent_count
}

symbol_selected_rune :: proc(w: ^Window) -> (ch: rune, ok: bool) {
	s := &w.symbol
	recent_n := symbol_recent_visible_count(w)
	if s.in_recent {
		if s.cursor >= 0 && s.cursor < recent_n {
			return s.recent[s.cursor], true
		}
		return 0, false
	}
	if s.cursor >= 0 && s.cursor < s.filtered_count && s.storage != nil {
		table := SYMBOL_TABLE
		return table[s.storage.filtered[s.cursor]].ch, true
	}
	return 0, false
}

symbol_ensure_cursor_visible :: proc(w: ^Window) {
	s := &w.symbol
	cols := s.last_cols > 0 ? s.last_cols : SYMBOL_MAX_COLS
	vis_rows := s.last_vis_rows > 0 ? s.last_vis_rows : SYMBOL_MAX_VISIBLE_ROWS
	if s.in_recent || s.filtered_count == 0 {
		s.scroll_row = 0
		return
	}
	total_rows := (s.filtered_count + cols - 1) / cols
	max_scroll := max(0, total_rows - vis_rows)
	row := s.cursor / cols
	if row < s.scroll_row {
		s.scroll_row = row
	} else if row >= s.scroll_row + vis_rows {
		s.scroll_row = row - vis_rows + 1
	}
	s.scroll_row = clamp(s.scroll_row, 0, max_scroll)
}

symbol_refilter :: proc(w: ^Window) {
	s := &w.symbol
	if s.storage == nil { s.filtered_count = 0; return }
	s.filtered_count = symbol_search(s.category, symbol_query(w), s.storage.filtered[:])
	s.scroll_row = 0
	recent_n := symbol_recent_visible_count(w)
	if recent_n > 0 {
		s.in_recent = true
		s.cursor = 0
	} else {
		s.in_recent = false
		s.cursor = 0
	}
}

symbol_set_query :: proc(w: ^Window, query: string) {
	s := &w.symbol
	// Strip any newlines so the search box always stays single-line.
	n := 0
	for i := 0; i < len(query) && n < len(s.query_buf); i += 1 {
		b := query[i]
		if b == '\n' || b == '\r' { continue }
		s.query_buf[n] = b
		n += 1
	}
	// Avoid cutting in the middle of a UTF-8 sequence.
	s.query_len = len(utf8_prefix(string(s.query_buf[:n]), n))
	symbol_refilter(w)
}

symbol_set_category :: proc(w: ^Window, cat: Symbol_Category) {
	w.symbol.category = cat
	symbol_refilter(w)
}

symbol_open :: proc(w: ^Window) -> bool {
	if !symbol_has_caret(w) { return false }
	field, lo, hi := format_selection(w)
	if field == nil { return false }
	symbol_load_recent(w)

	s := &w.symbol
	s.open = true
	s.target_field_id = w.format.selection.id
	s.target_doc_id = field.info.id
	s.target_slide = w.selected
	s.target_lo = lo
	s.target_hi = hi
	s.target_typing = w.format.typing
	s.has_target_family = false
	s.target_family_len = 0
	if fam, ok := w.appearance.pending_family.?; ok {
		s.has_target_family = true
		s.target_family_len = copy(s.target_family_buf[:], fam)
	}
	s.query_len = 0
	s.submit_on_commit = false
	s.category = .All
	s.has_last_click = false
	symbol_refilter(w)
	return true
}

symbol_close :: proc(w: ^Window) {
	w.symbol.open = false
	w.symbol.submit_on_commit = false
	w.symbol.has_last_click = false
}

// Insert ch into the field that had focus when the picker opened, replacing any
// selection and inheriting the caret's formatting, as one undo step.
symbol_insert_rune :: proc(w: ^Window, ch: rune, actor: deck.Actor) -> bool {
	s := &w.symbol
	if !s.open || ch == 0 { return false }
	snap, err := deck.snapshot(w.doc, s.target_doc_id)
	if err != .None || snap.slide != s.target_slide {
		symbol_close(w)
		return true
	}
	lo := dagda.clamp_grapheme_boundary(snap.text, clamp(s.target_lo, 0, len(snap.text)))
	hi := dagda.clamp_grapheme_boundary(snap.text, clamp(s.target_hi, lo, len(snap.text)))

	glyph_buf: [8]u8
	glyph := symbol_format_glyph(ch, glyph_buf[:])
	if len(glyph) == 0 {
		symbol_close(w)
		return true
	}

	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(snap.text) + len(glyph), context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, snap.text[:lo])
	strings.write_string(&b, glyph)
	strings.write_string(&b, snap.text[hi:])
	new_text := strings.to_string(b)

	splice := deck.Text_Splice{start = lo, end = hi, style = s.target_typing}
	previous_fonts := w.doc.fonts
	if s.has_target_family {
		fam_name := string(s.target_family_buf[:s.target_family_len])
		style := splice.style.? or_else deck.Character{}
		id, accepted := deck.intern_font(&w.doc.fonts, fam_name)
		if !accepted {
			symbol_close(w)
			return true
		}
		style.family = id
		splice.style = style
	}
	res := deck.commit(w.doc, deck.target_of(snap), new_text, actor, splice)
	if !res.changed {
		w.doc.fonts = previous_fonts
		symbol_close(w)
		return true
	}
	w.format.typing = nil
	w.appearance.pending_family = nil
	symbol_record_recent(w, ch)
	symbol_close(w)
	return true
}

symbol_insert_selected :: proc(w: ^Window, actor: deck.Actor) -> bool {
	ch, ok := symbol_selected_rune(w)
	if !ok { return false }
	return symbol_insert_rune(w, ch, actor)
}

symbol_grid_has_focus :: proc(w: ^Window) -> bool {
	if !w.symbol.open { return false }
	path, focused := sdlhost.current_focus_path()
	if !focused { return true } // headless unit tests without a host
	return path.count > 0 && path.entries[0].id == symbol_id(w, SYMBOL_ID_GRID)
}

symbol_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods, origin: sdlhost.Action_Origin = .Local) -> bool {
	s := &w.symbol
	if !s.open { return false }
	if key == .Escape && mods == {} {
		symbol_close(w)
		return true
	}
	if mods != {} || !symbol_grid_has_focus(w) {
		return false
	}
	cols := s.last_cols > 0 ? s.last_cols : SYMBOL_MAX_COLS
	vis_rows := s.last_vis_rows > 0 ? s.last_vis_rows : SYMBOL_MAX_VISIBLE_ROWS
	recent_n := symbol_recent_visible_count(w)
	if recent_n == 0 && s.filtered_count == 0 {
		return false
	}

	#partial switch key {
	case .Enter, .Space:
		return symbol_insert_selected(w, action_actor(origin))
	case .Left:
		if s.in_recent {
			if s.cursor > 0 { s.cursor -= 1 }
		} else if s.cursor > 0 {
			s.cursor -= 1
		} else if recent_n > 0 {
			s.in_recent = true
			s.cursor = recent_n - 1
		}
		symbol_ensure_cursor_visible(w)
		return true
	case .Right:
		if s.in_recent {
			if s.cursor + 1 < recent_n {
				s.cursor += 1
			} else if s.filtered_count > 0 {
				s.in_recent = false
				s.cursor = 0
			}
		} else if s.cursor + 1 < s.filtered_count {
			s.cursor += 1
		}
		symbol_ensure_cursor_visible(w)
		return true
	case .Down:
		if s.in_recent {
			col := s.cursor % cols
			if s.cursor + cols < recent_n {
				s.cursor += cols
			} else if s.filtered_count > 0 {
				s.in_recent = false
				s.cursor = min(col, s.filtered_count - 1)
			}
		} else if s.filtered_count > 0 {
			if s.cursor + cols < s.filtered_count {
				s.cursor += cols
			} else {
				s.cursor = s.filtered_count - 1
			}
		}
		symbol_ensure_cursor_visible(w)
		return true
	case .Up:
		if s.in_recent {
			if s.cursor >= cols {
				s.cursor -= cols
			}
		} else {
			col := s.cursor % cols
			if s.cursor >= cols {
				s.cursor -= cols
			} else if recent_n > 0 {
				last_row_start := ((recent_n - 1) / cols) * cols
				s.in_recent = true
				s.cursor = min(last_row_start + col, recent_n - 1)
			}
		}
		symbol_ensure_cursor_visible(w)
		return true
	case .Home:
		if recent_n > 0 {
			s.in_recent = true
			s.cursor = 0
		} else {
			s.in_recent = false
			s.cursor = 0
		}
		symbol_ensure_cursor_visible(w)
		return true
	case .End:
		if s.filtered_count > 0 {
			s.in_recent = false
			s.cursor = s.filtered_count - 1
		} else if recent_n > 0 {
			s.in_recent = true
			s.cursor = recent_n - 1
		}
		symbol_ensure_cursor_visible(w)
		return true
	case .PageDown:
		if s.filtered_count > 0 {
			step := vis_rows * cols
			if s.in_recent {
				s.in_recent = false
				s.cursor = min(s.cursor % cols, s.filtered_count - 1)
			} else {
				s.cursor = min(s.cursor + step, s.filtered_count - 1)
			}
			symbol_ensure_cursor_visible(w)
		}
		return true
	case .PageUp:
		step := vis_rows * cols
		if !s.in_recent {
			if s.cursor >= step {
				s.cursor -= step
			} else if recent_n > 0 {
				s.in_recent = true
				s.cursor = 0
			} else {
				s.cursor = 0
			}
			symbol_ensure_cursor_visible(w)
		}
		return true
	}
	return false
}

symbol_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if !w.symbol.open || id == 0 {
		return false, false
	}
	if id == symbol_id(w, SYMBOL_ID_CANCEL) {
		symbol_close(w)
		return true, true
	}
	if id == symbol_id(w, SYMBOL_ID_INSERT) || id == symbol_id(w, SYMBOL_ID_GRID) {
		return symbol_insert_selected(w, action_actor(origin)), true
	}
	for cat in Symbol_Category {
		if id == symbol_id(w, SYMBOL_ID_CAT_0 + int(cat)) {
			symbol_set_category(w, cat)
			return true, true
		}
	}
	return false, false
}

symbol_point_in :: proc(r: dagda.Rect, pt: dagda.Point) -> bool {
	return r.width > 0 && r.height > 0 &&
	       pt.x >= r.x && pt.x < r.x + r.width &&
	       pt.y >= r.y && pt.y < r.y + r.height
}

symbol_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	s := &w.symbol
	if !s.open || ev.phase != .Press {
		return false
	}
	if s.has_scroll_up && symbol_point_in(s.scroll_up_rect, ev.point) {
		if s.scroll_row > 0 { s.scroll_row -= 1 }
		return true
	}
	if s.has_scroll_down && symbol_point_in(s.scroll_down_rect, ev.point) {
		cols := max(1, s.last_cols)
		vis_rows := max(1, s.last_vis_rows)
		total_rows := (s.filtered_count + cols - 1) / cols
		max_scroll := max(0, total_rows - vis_rows)
		if s.scroll_row < max_scroll { s.scroll_row += 1 }
		return true
	}
	cols := max(1, s.last_cols)
	cw := s.last_cell_w
	ch_h := s.last_cell_h
	if cw <= 0 || ch_h <= 0 { return false }

	hit_recent := false
	hit_idx := -1
	if s.last_recent_show > 0 && symbol_point_in(s.recent_rect, ev.point) {
		col := clamp(int((ev.point.x - s.recent_rect.x) / cw), 0, cols - 1)
		row := max(0, int((ev.point.y - s.recent_rect.y) / ch_h))
		idx := row * cols + col
		if idx >= 0 && idx < s.last_recent_show {
			hit_recent = true
			hit_idx = idx
		}
	} else if s.filtered_count > 0 && symbol_point_in(s.grid_rect, ev.point) {
		col := clamp(int((ev.point.x - s.grid_rect.x) / cw), 0, cols - 1)
		row := clamp(int((ev.point.y - s.grid_rect.y) / ch_h), 0, max(0, s.last_vis_rows - 1))
		idx := (s.scroll_row + row) * cols + col
		if idx >= 0 && idx < s.filtered_count {
			hit_recent = false
			hit_idx = idx
		}
	}
	if hit_idx < 0 { return false }

	table := SYMBOL_TABLE
	clicked_rune := hit_recent ? s.recent[hit_idx] : table[s.storage.filtered[hit_idx]].ch
	now := time.tick_now()
	double_click := s.has_last_click && s.last_click_rune == clicked_rune &&
	                s.in_recent == hit_recent && s.cursor == hit_idx &&
	                u64(time.duration_milliseconds(time.tick_diff(s.last_click_at, now))) <= SYMBOL_DOUBLE_CLICK_MS
	s.in_recent = hit_recent
	s.cursor = hit_idx
	s.last_click_rune = clicked_rune
	s.last_click_at = now
	s.has_last_click = true
	if double_click {
		return symbol_insert_rune(w, clicked_rune, PERSON)
	}
	return true
}

symbol_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	s := &w.symbol
	if !s.open || w.presenting || s.storage == nil {
		return 0
	}
	st := s.storage
	t := w.chrome.tokens
	panel := dialog_bounds(w, min(f32(680), w.viewport.width - 32), min(f32(540), w.viewport.height - 32))
	panel_id := symbol_id(w, SYMBOL_ID_PANEL)
	dialog_surface(w, out, {id = panel_id, role = ROLE_SYMBOL_PANEL}, panel)
	n = 2

	pad := clamp(f32(16), 8, panel.width * 0.04)
	x := panel.x + pad
	y := panel.y + pad
	cw := max(f32(120), panel.width - 2 * pad)
	compact := cw < 420

	// 1. Dialog title.
	title_h := clamp(max(math.ceil(w.chrome.control_px * 1.4), chrome_line_h(w, w.chrome.control_px * 1.25) + 8), 24, 48)
	title_id := symbol_id(w, SYMBOL_ID_TITLE)
	dialog_element(out, &n, title_id, ROLE_SYMBOL_TITLE, .Label, "Insert Symbol", {x, y, cw, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)
	y += title_h + 6

	// 2. Search input field.
	search_h := clamp(chrome_field_h(w), 28, 48)
	search_id := symbol_id(w, SYMBOL_ID_SEARCH)
	dialog_element(out, &n, search_id, ROLE_SYMBOL_SEARCH, .Label, symbol_query(w), {x, y, cw, search_h})
	chrome_add_a11y(w, {id = search_id, role = .Text_Field, name = "Search symbols by name"})
	chrome_field_label(w, search_id)
	y += search_h + 8

	// 3. Category filter buttons (auto-wrapping flow rows, nested Toolbar scope).
	cat_labels := SYMBOL_CATEGORY_LABELS
	cat_px := min(w.chrome.small_px, max(f32(12), panel.height * 0.036))
	cat_h := clamp(max(math.ceil(cat_px) + 12, chrome_line_h(w, cat_px) + 8), 24, 38)
	cat_gap := f32(4)
	cx := x
	cy := y
	for cat in Symbol_Category {
		lbl := cat_labels[cat]
		measured := math.ceil(chrome_measure_text(w, lbl, cat_px))
		bw := min(cw, max(f32(42), measured + 18))
		if cx > x && cx + bw > x + cw + 0.5 {
			cx = x
			cy += cat_h + cat_gap
		}
		cid := symbol_id(w, SYMBOL_ID_CAT_0 + int(cat))
		st.cat_members[int(cat)] = cid
		dialog_element(out, &n, cid, ROLE_SYMBOL_CATEGORY, .Button, lbl, {cx, cy, bw, cat_h})
		fit_px := measured > 0 ? min(cat_px, cat_px * max(1, bw - 12) / measured) : cat_px
		style := chrome_ghost_button_style(w, s.category == cat, fit_px)
		if s.category != cat {
			style.border = t.border
		}
		chrome_add_button_style(w, cid, style)
		chrome_add_a11y(w, {id = cid, role = .Button, name = lbl})
		cx += bw + cat_gap
	}
	y = cy + cat_h + 8

	// 4. Reserve footer space (selected symbol preview + Insert / Cancel buttons).
	bh := clamp(max(f32(32), w.chrome.button_h), 30, 44)
	info_h := clamp(math.ceil(w.chrome.small_px * 2.3) + 8, 36, 56)
	footer_h := compact ? (info_h + bh + 10) : max(bh, info_h)
	footer_y := panel.y + panel.height - pad - footer_h
	body_h := max(f32(60), footer_y - y - 8)

	// 5. Grid geometry: adaptive columns and visible rows.
	base_cell := clamp(math.ceil(w.chrome.control_px * 2.4), 34, 58)
	cols := clamp(int(math.floor(cw / base_cell)), 4, SYMBOL_MAX_COLS)
	cell_w := cw / f32(cols)

	recent_avail := symbol_recent_visible_count(w)
	recent_show := min(recent_avail, cols)
	if recent_avail > cols && body_h >= 240 {
		recent_show = min(recent_avail, cols * 2)
	}
	recent_rows := recent_show > 0 ? (recent_show + cols - 1) / cols : 0
	header_h := clamp(max(math.ceil(w.chrome.small_px) + 6, chrome_line_h(w, w.chrome.small_px) + 6), 18, 32)

	// Fit recent section + main grid cleanly inside body_h.
	overhead := header_h + (recent_rows > 0 ? header_h + 8 : 0)
	avail_cells_h := max(f32(32), body_h - overhead)
	cell_h := clamp(base_cell, 28, min(f32(46), avail_cells_h / f32(max(1, recent_rows + 1))))
	recent_block_h := f32(recent_rows) * cell_h
	grid_avail_h := max(cell_h, avail_cells_h - recent_block_h)
	vis_rows := clamp(int(math.floor(grid_avail_h / cell_h)), 1, SYMBOL_MAX_VISIBLE_ROWS)

	s.last_cols = cols
	s.last_vis_rows = vis_rows
	s.last_recent_show = recent_show
	s.last_cell_w = cell_w
	s.last_cell_h = cell_h
	if s.in_recent && s.cursor >= recent_show {
		if recent_show > 0 {
			s.cursor = recent_show - 1
		} else {
			s.in_recent = false
			s.cursor = 0
		}
	}
	symbol_ensure_cursor_visible(w)

	// 6. Focusable Grid container button (covers recent + main grid area).
	grid_box := dagda.Rect{x, y, cw, max(f32(32), footer_y - y - 8)}
	grid_id := symbol_id(w, SYMBOL_ID_GRID)
	dialog_element(out, &n, grid_id, ROLE_SYMBOL_GRID, .Button, "", grid_box)
	grid_btn_style := dagda.Button_Style{
		fill          = t.surface,
		hover         = t.surface,
		pressed       = t.surface,
		border        = t.border,
		text          = t.text,
		corner_radius = t.radius,
	}
	chrome_add_button_style(w, grid_id, grid_btn_style)
	sel_ch, has_sel := symbol_selected_rune(w)
	grid_a11y := has_sel ? fmt.bprintf(st.grid_a11y_buf[:], "Symbol grid, selected %s", symbol_display_name(sel_ch)) : "Symbol grid"
	chrome_add_a11y(w, {id = grid_id, role = .Button, name = grid_a11y})

	// Compute cell rectangles and draw the single selection highlight behind cell labels.
	gy := y + 2
	s.recent_rect = {}
	if recent_show > 0 {
		rl_id := symbol_id(w, SYMBOL_ID_RECENT_LABEL)
		dialog_element(out, &n, rl_id, ROLE_SYMBOL_RECENT_LABEL, .Label, "Recently used", {x + 4, gy, cw - 8, header_h})
		dialog_label(w, out[n - 1], min(w.chrome.small_px, header_h - 4), true)
		gy += header_h
		s.recent_rect = {x, gy, cw, f32(recent_rows) * cell_h}
		gy += s.recent_rect.height + 4
	}

	// Main grid header + optional scroll arrows.
	total_rows := s.filtered_count > 0 ? (s.filtered_count + cols - 1) / cols : 0
	s.has_scroll_up = s.scroll_row > 0
	s.has_scroll_down = s.scroll_row + vis_rows < total_rows
	header_text: string
	if s.filtered_count == 0 {
		header_text = "No matching symbols"
	} else if s.query_len > 0 {
		header_text = fmt.bprintf(st.grid_header_buf[:], "Matches (%d)", s.filtered_count)
	} else {
		header_text = fmt.bprintf(st.grid_header_buf[:], "%s (%d)", cat_labels[s.category], s.filtered_count)
	}
	arrow_w := f32(24)
	scroll_reserve := (s.has_scroll_up || s.has_scroll_down) ? (arrow_w * 2 + 8) : f32(0)
	gl_id := symbol_id(w, SYMBOL_ID_GRID_LABEL)
	dialog_element(out, &n, gl_id, ROLE_SYMBOL_GRID_LABEL, .Label, header_text, {x + 4, gy, max(f32(40), cw - 8 - scroll_reserve), header_h})
	dialog_label(w, out[n - 1], min(w.chrome.small_px, header_h - 4), true)
	s.scroll_up_rect = {}
	s.scroll_down_rect = {}
	if s.has_scroll_up {
		s.scroll_up_rect = {x + cw - arrow_w * 2 - 4, gy, arrow_w, header_h}
		up_id := symbol_id(w, SYMBOL_ID_SCROLL_UP)
		dialog_element(out, &n, up_id, "symbol.scroll_up", .Label, "▲", s.scroll_up_rect)
		chrome_add_label_style(w, up_id, {box = .None, color = t.text_muted, font_size = min(f32(12), header_h - 4), align = .Center, valign = .Middle})
	}
	if s.has_scroll_down {
		s.scroll_down_rect = {x + cw - arrow_w - 2, gy, arrow_w, header_h}
		dn_id := symbol_id(w, SYMBOL_ID_SCROLL_DOWN)
		dialog_element(out, &n, dn_id, "symbol.scroll_down", .Label, "▼", s.scroll_down_rect)
		chrome_add_label_style(w, dn_id, {box = .None, color = t.text_muted, font_size = min(f32(12), header_h - 4), align = .Center, valign = .Middle})
	}
	gy += header_h
	s.grid_rect = {x, gy, cw, f32(vis_rows) * cell_h}

	// Highlight rectangle behind the currently selected symbol cell.
	if has_sel {
		hl_rect: dagda.Rect
		has_hl := false
		if s.in_recent && s.cursor < recent_show {
			r := s.cursor / cols
			c := s.cursor % cols
			hl_rect = {s.recent_rect.x + f32(c) * cell_w + 2, s.recent_rect.y + f32(r) * cell_h + 2, cell_w - 4, cell_h - 4}
			has_hl = true
		} else if !s.in_recent && s.cursor < s.filtered_count {
			r := s.cursor / cols - s.scroll_row
			c := s.cursor % cols
			if r >= 0 && r < vis_rows {
				hl_rect = {s.grid_rect.x + f32(c) * cell_w + 2, s.grid_rect.y + f32(r) * cell_h + 2, cell_w - 4, cell_h - 4}
				has_hl = true
			}
		}
		if has_hl {
			bg_id := symbol_id(w, SYMBOL_ID_CELL_BG)
			dialog_element(out, &n, bg_id, "symbol.selection", .Rectangle, "", hl_rect)
			chrome_add_graphic(w, {id = bg_id, fill = t.selection, stroke = t.accent, stroke_width = 1.5, corner_radius = t.radius})
		}
	}

	// Draw visible Recent symbol cells.
	glyph_px := clamp(min(cell_w - 8, cell_h - 6) * 0.62, 11, 28)
	for i in 0 ..< recent_show {
		r := i / cols
		c := i % cols
		rect := dagda.Rect{s.recent_rect.x + f32(c) * cell_w, s.recent_rect.y + f32(r) * cell_h, cell_w, cell_h}
		cid := symbol_id(w, SYMBOL_ID_RECENT_CELL_0 + i)
		glyph := symbol_format_glyph(s.recent[i], st.recent_glyph_buf[i][:])
		dialog_element(out, &n, cid, ROLE_SYMBOL_RECENT_CELL, .Label, glyph, rect)
		chrome_add_label_style(w, cid, {box = .None, color = t.text, font_size = glyph_px, align = .Center, valign = .Middle}, slide_font = true)
	}

	// Draw visible Main Grid symbol cells.
	table := SYMBOL_TABLE
	start_idx := s.scroll_row * cols
	max_cells := min(vis_rows * cols, SYMBOL_GRID_CELLS_MAX)
	for i in 0 ..< max_cells {
		idx := start_idx + i
		if idx >= s.filtered_count { break }
		r := i / cols
		c := i % cols
		rect := dagda.Rect{s.grid_rect.x + f32(c) * cell_w, s.grid_rect.y + f32(r) * cell_h, cell_w, cell_h}
		cid := symbol_id(w, SYMBOL_ID_GRID_CELL_0 + i)
		entry := table[st.filtered[idx]]
		dialog_element(out, &n, cid, ROLE_SYMBOL_CELL, .Label, entry.glyph, rect)
		chrome_add_label_style(w, cid, {box = .None, color = t.text, font_size = glyph_px, align = .Center, valign = .Middle}, slide_font = true)
	}

	// 7. Footer: selected symbol preview + Unicode name + code point + Insert / Cancel.
	bw := min(f32(96), (cw - 8) * (compact ? 0.48 : 0.22))
	btn_y := compact ? (footer_y + info_h + 10) : (footer_y + (footer_h - bh) * 0.5)
	info_w := compact ? cw : max(f32(60), cw - 2 * bw - 16)

	if has_sel {
		pg_w := clamp(info_h, 30, 46)
		pg_id := symbol_id(w, SYMBOL_ID_PREVIEW_GLYPH)
		pg_text := symbol_format_glyph(sel_ch, st.preview_glyph_buf[:])
		dialog_element(out, &n, pg_id, ROLE_SYMBOL_PREVIEW_GLYPH, .Label, pg_text, {x, footer_y, pg_w, info_h})
		chrome_add_label_style(w, pg_id, {box = .None, color = t.text, font_size = clamp(info_h * 0.58, 12, 28), align = .Center, valign = .Middle}, slide_font = true)

		text_x := x + pg_w + 6
		text_w := max(f32(40), info_w - pg_w - 6)
		name_h := math.floor(info_h * 0.55)
		code_h := max(f32(14), info_h - name_h)

		pn_id := symbol_id(w, SYMBOL_ID_PREVIEW_NAME)
		dialog_element(out, &n, pn_id, ROLE_SYMBOL_PREVIEW_NAME, .Label, symbol_display_name(sel_ch), {text_x, footer_y, text_w, name_h})
		dialog_label(w, out[n - 1], min(w.chrome.control_px, max(f32(10), name_h - 4)))

		pc_id := symbol_id(w, SYMBOL_ID_PREVIEW_CODE)
		code_text := fmt.bprintf(st.code_buf[:], "U+%04X", u32(sel_ch))
		dialog_element(out, &n, pc_id, ROLE_SYMBOL_PREVIEW_CODE, .Label, code_text, {text_x, footer_y + name_h, text_w, code_h})
		dialog_label(w, out[n - 1], min(w.chrome.small_px, max(f32(10), code_h - 4)), true)
	}

	insert_id := symbol_id(w, SYMBOL_ID_INSERT)
	cancel_id := symbol_id(w, SYMBOL_ID_CANCEL)
	cancel_x := x + cw - bw
	insert_x := cancel_x - bw - 8
	insert_kind: dagda.Element_Kind = has_sel ? .Button : .Label
	dialog_element(out, &n, insert_id, ROLE_SYMBOL_INSERT, insert_kind, "Insert", {insert_x, btn_y, bw, bh})
	if has_sel {
		dialog_button(w, out[n - 1], true)
		chrome_add_a11y(w, {id = insert_id, role = .Button, name = "Insert symbol"})
	} else {
		chrome_add_label_style(w, insert_id, chrome_disabled_label_style(w))
	}
	dialog_element(out, &n, cancel_id, ROLE_SYMBOL_CANCEL, .Button, "Cancel", {cancel_x, btn_y, bw, bh})
	dialog_button(w, out[n - 1], false)
	chrome_add_a11y(w, {id = cancel_id, role = .Button, name = "Cancel"})

	// 8. Modal focus scope + nested Category Toolbar scope.
	// Tab stops: Search -> Categories (1 stop, Left/Right) -> Grid (arrows, Enter) -> Insert -> Cancel.
	// Passive dialog labels/cells stay inside the modal scope so clicks on cells
	// and scroll arrows are not blocked by the modal trap.
	cat_scope_id := symbol_id(w, SYMBOL_ID_CAT_SCOPE)
	w.chrome.scopes[SYMBOL_CATEGORY_SCOPE_INDEX] = {
		id      = cat_scope_id,
		role    = ROLE_SYMBOL_CATEGORIES,
		kind    = .Toolbar,
		axis    = .Horizontal,
		members = st.cat_members[:],
	}
	is_cat_id :: proc(st: ^Symbol_Storage, id: dagda.Object_Id) -> bool {
		for cid in st.cat_members {
			if cid == id { return true }
		}
		return false
	}
	m := 0
	added_cats := false
	for el in out[2:n] {
		if is_cat_id(st, el.info.id) {
			if !added_cats {
				w.chrome.dialog_members[m] = cat_scope_id
				m += 1
				added_cats = true
			}
			continue
		}
		if el.info.id == panel_id { continue }
		if m < len(w.chrome.dialog_members) {
			w.chrome.dialog_members[m] = el.info.id
			m += 1
		}
	}
	w.chrome.scopes[len(w.chrome.scope_ids)] = {
		id          = panel_id,
		role        = ROLE_SYMBOL_PANEL,
		kind        = .Modal,
		members     = w.chrome.dialog_members[:m],
		initial     = search_id,
		has_initial = true,
	}
	return n
}
