package main

import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

PAINTER_STICKY_WINDOW_MS :: i64(500)
PAINTER_BORDER_BAND :: f32(4)
PAINTER_CURSOR :: sdlhost.Pointer_Shape.Crosshair

Painter_Mode :: enum {
	Off,
	Once,
	Sticky,
}

Painter_Source_Kind :: enum {
	Text,
	Object,
}

Format_Sample :: struct {
	valid:             bool,
	source_kind:       Painter_Source_Kind,
	has_text:          bool,
	char_style:        deck.Character,
	family_buf:        [96]u8,
	family_len:        u8,
	effective_color:   dagda.Color,
	default_points:    u16,
	has_paragraph:     bool,
	align:             dagda.Label_H_Align,
	has_list:          bool,
	bulleted:          bool,
	indent_level:      int,
	has_fill:          bool,
	fill:              dagda.Color,
	has_outline:       bool,
	outline:           dagda.Color,
	outline_width:     i32,
	has_corner_radius: bool,
	corner_radius:     i32,
}

Format_Painter :: struct {
	mode:               Painter_Mode,
	sample:             Format_Sample,
	activated_ms:       i64,
	has_activated_ms:   bool,
	double_click_armed: bool,
	consumed_press:     bool,
	text_drag:          bool,
	text_target:        dagda.Object_Id,
	drag_last:          dagda.Point,
	pending_apply:      bool,
	blur_restore:       bool,
	clear_ending_next:  bool,
	menu_id:            dagda.Object_Id,
	// Optional monotonic millisecond clock for deterministic unit tests.
	clock:              proc() -> i64,
}

painter_now_ms :: proc(w: ^Window) -> i64 {
	if w.painter.clock != nil {
		return w.painter.clock()
	}
	return i64(time.tick_now()._nsec / 1_000_000)
}

painter_cancel :: proc(w: ^Window) {
	p := &w.painter
	p.mode = .Off
	p.double_click_armed = false
	p.consumed_press = false
	p.text_drag = false
	p.text_target = 0
	p.pending_apply = false
}

painter_reset :: proc(w: ^Window) {
	menu_id := w.painter.menu_id
	clock := w.painter.clock
	w.painter = {menu_id = menu_id, clock = clock}
}

painter_toggle_state :: proc(w: ^Window) -> dagda.Toggle_State {
	return w.painter.mode != .Off ? .On : .Off
}

// Report whether ev hovers an element on the slide canvas while Format Painter
// is armed. Dagda v0.15.0 exposes system tool cursors (no custom cursor images),
// so the slide canvas shows PAINTER_CURSOR while chrome, rail, notes, Selection
// Pane, menus, and split dividers keep their normal cursors.
painter_on_slide_canvas :: proc(w: ^Window, ev: sdlhost.Hover_Event) -> bool {
	if w.painter.mode == .Off || w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	if !ev.has_target {
		return false
	}
	id := ev.target_id
	if id == w.slide_id || id == w.chrome.slide_border_id ||
	   id == w.chrome.placeholder_frame_ids[0] || id == w.chrome.placeholder_frame_ids[1] {
		return true
	}
	if owner, sh, _ := deck.find_shape(w.doc, id); sh != nil && owner.id == w.selected {
		return true
	}
	if snap, ok := field_snapshot(w, id); ok && snap.slide == w.selected && !is_title(w, id) && snap.object.role != deck.ROLE_NOTES {
		return true
	}
	if _, _, is_border := border_owner(w, id); is_border {
		return true
	}
	for dec in w.box.decorations[:BOX_DECORATIONS] {
		if dec.id == id {
			return true
		}
	}
	if w.box.multi.count > 1 {
		extra := min((w.box.multi.count - 1) * BOX_DECORATIONS, len(w.box.extra_ids) - 1)
		for eid in w.box.extra_ids[:extra] {
			if eid == id {
				return true
			}
		}
	}
	return false
}

painter_sample_family :: proc(s: ^Format_Sample) -> string {
	return string(s.family_buf[:s.family_len])
}

painter_sample_set_family :: proc(s: ^Format_Sample, name: string) {
	n := copy(s.family_buf[:], name)
	s.family_len = u8(n)
}

painter_is_word_rune :: proc(r: rune) -> bool {
	return unicode.is_letter(r) || unicode.is_number(r) || r == '_'
}

// Find the UTF-8 byte bounds of the word under or immediately adjacent to at.
painter_word_bounds :: proc(text: string, at: int) -> (lo, hi: int, ok: bool) {
	if len(text) == 0 {
		return 0, 0, false
	}
	pos := dagda.clamp_grapheme_boundary(text, clamp(at, 0, len(text)))
	seed := -1
	if pos < len(text) {
		r, _ := utf8.decode_rune_in_string(text[pos:])
		if painter_is_word_rune(r) {
			seed = pos
		}
	}
	if seed < 0 && pos > 0 {
		r, sz := utf8.decode_last_rune_in_string(text[:pos])
		if painter_is_word_rune(r) {
			seed = pos - sz
		}
	}
	if seed < 0 {
		return pos, pos, false
	}
	lo = seed
	for lo > 0 {
		r, sz := utf8.decode_last_rune_in_string(text[:lo])
		if !painter_is_word_rune(r) {
			break
		}
		lo -= sz
	}
	hi = seed
	for hi < len(text) {
		r, sz := utf8.decode_rune_in_string(text[hi:])
		if !painter_is_word_rune(r) {
			break
		}
		hi += sz
	}
	lo = dagda.clamp_grapheme_boundary(text, lo)
	hi = dagda.clamp_grapheme_boundary(text, hi)
	return lo, hi, lo < hi
}

painter_sample_applies_to_field :: proc(s: ^Format_Sample) -> bool {
	if !s.valid {
		return false
	}
	if s.has_text {
		return true
	}
	return (s.has_fill && s.fill.a > 0) || (s.has_outline && s.outline.a > 0)
}

painter_sample_applies_to_shape :: proc(s: ^Format_Sample, kind: deck.Shape_Kind) -> bool {
	if !s.valid || kind == .Picture {
		return false
	}
	if s.has_text {
		return true
	}
	if kind == .Line {
		return s.has_outline
	}
	return s.has_fill || s.has_outline
}

// Return the focused text selection unless a different slide object is border-selected.
painter_text_selection :: proc(w: ^Window) -> (f: ^deck.Field, lo, hi: int) {
	f, lo, hi = format_selection(w)
	if f != nil && w.box.selected != 0 && f.info.id != w.box.selected {
		return nil, 0, 0
	}
	return
}

painter_can_copy :: proc(w: ^Window) -> bool {
	if w.presenting || w.sorter.active || w.file.prompt != .None || w.choosing != .None {
		return false
	}
	if f, _, _ := painter_text_selection(w); f != nil {
		return true
	}
	for id in selected_objects(w) {
		if _, f := deck.field_by_id(w.doc, id); f != nil {
			return true
		}
		if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && sh.kind != .Picture {
			return true
		}
	}
	return false
}

painter_can_activate :: proc(w: ^Window) -> bool {
	if w.presenting || w.sorter.active || w.file.prompt != .None || w.choosing != .None {
		return false
	}
	return w.painter.mode != .Off || painter_can_copy(w)
}

painter_can_paste :: proc(w: ^Window) -> bool {
	if w.presenting || w.sorter.active || w.file.prompt != .None || w.choosing != .None || !w.painter.sample.valid {
		return false
	}
	if f, _, _ := painter_text_selection(w); f != nil {
		return painter_sample_applies_to_field(&w.painter.sample)
	}
	for id in selected_objects(w) {
		if _, f := deck.field_by_id(w.doc, id); f != nil && painter_sample_applies_to_field(&w.painter.sample) {
			return true
		}
		if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && painter_sample_applies_to_shape(&w.painter.sample, sh.kind) {
			return true
		}
	}
	return false
}

painter_sample_from_field :: proc(w: ^Window, f: ^deck.Field, lo, hi: int, from_object: bool) -> Format_Sample {
	text := string(f.text)
	sample := Format_Sample{
		valid         = true,
		source_kind   = from_object ? .Object : .Text,
		has_text      = true,
		has_paragraph = true,
	}
	line_start := dagda.line_start_offset(text, lo)
	line_end := dagda.line_end_offset(text, lo)
	line := text[line_start:line_end]
	level, content_at, is_bullet := bullet_prefix(line)
	takes_list := field_takes_bullets(w, f)
	if takes_list {
		spaces := 0
		for spaces < len(line) && line[spaces] == ' ' {
			spaces += 1
		}
		sample.has_list = true
		sample.bulleted = is_bullet
		sample.indent_level = is_bullet ? level : spaces / 2
	}

	c: deck.Character
	if !from_object && lo == hi && w.format.typing != nil {
		c = w.format.typing.?
		if fam, ok := w.appearance.pending_family.?; ok {
			painter_sample_set_family(&sample, fam)
		} else if c.family != 0 {
			painter_sample_set_family(&sample, deck.font_name(&w.doc.fonts, c.family))
		}
	} else if len(text) > 0 {
		at := 0
		if from_object {
			at = (takes_list && is_bullet && line_start + content_at < line_end) ? line_start + content_at : 0
		} else if lo < hi {
			at = (takes_list && is_bullet && lo < line_start + content_at && line_start + content_at < hi) ? line_start + content_at : lo
		} else {
			if lo < len(text) && lo > 0 &&
			   (text[lo - 1] == ' ' || text[lo - 1] == '\n' || text[lo - 1] == '\t') &&
			   text[lo] != ' ' && text[lo] != '\n' && text[lo] != '\t' {
				at = lo
			} else {
				at = max(0, lo - 1)
			}
		}
		c = deck.character_at(f.format, min(at, len(text) - 1))
		if c.family != 0 {
			painter_sample_set_family(&sample, deck.font_name(&w.doc.fonts, c.family))
		}
	}
	c.family = 0
	sample.char_style = c

	pal := deck.palette(w.doc.theme)
	base := f.info.role == deck.ROLE_TITLE ? pal.title : pal.body
	sample.effective_color = deck.ink_color(c.ink, base)
	sample.align = deck.alignment_at(f.format, deck.paragraph_at(text, lo))
	if s := deck.slide_by_id(w.doc, w.selected); s != nil {
		if box := deck.text_box(s, f.info.id); box != nil {
			sample.default_points = deck.box_points(box)
		} else if t, ok := deck.free_text(w.doc, s, f.info.id); ok {
			sample.default_points = max(u16(1), t.default_size / 100)
		}
	}
	return sample
}

painter_sample_from_shape :: proc(d: ^deck.Deck, s: ^deck.Slide, sh: ^deck.Shape) -> Format_Sample {
	if sh == nil || sh.kind == .Picture {
		return {}
	}
	sample := Format_Sample{
		valid         = true,
		source_kind   = .Object,
		has_outline   = true,
		outline       = deck.resolve_color(d, s, sh.outline),
		outline_width = sh.outline_width,
	}
	if sh.kind != .Line {
		sample.has_fill = true
		sample.fill = deck.resolve_color(d, s, sh.fill)
	}
	if sh.kind == .Rectangle {
		sample.has_corner_radius = true
		sample.corner_radius = sh.corner_radius
	}
	return sample
}

// Copy formatting from the current text selection or selected slide object into
// w.painter.sample without changing pointer mode.
painter_copy :: proc(w: ^Window) -> bool {
	if !painter_can_copy(w) {
		return false
	}
	if f, lo, hi := painter_text_selection(w); f != nil {
		w.painter.sample = painter_sample_from_field(w, f, lo, hi, false)
		return w.painter.sample.valid
	}
	for id in selected_objects(w) {
		if _, f := deck.field_by_id(w.doc, id); f != nil {
			w.painter.sample = painter_sample_from_field(w, f, 0, len(f.text), true)
			return w.painter.sample.valid
		}
		if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && sh.kind != .Picture {
			w.painter.sample = painter_sample_from_shape(w.doc, deck.slide_by_id(w.doc, w.selected), sh)
			return w.painter.sample.valid
		}
	}
	return false
}

painter_blur_focused_text :: proc(w: ^Window, field_id: dagda.Object_Id) {
	if field_id == 0 {
		return
	}
	w.box.ending_edit = field_id
	w.painter.blur_restore = true
}

// Toggle or lock Format Painter (toolbar button, Edit menu, or command palette).
// Single activation enters Once; a second quick activation (or double-click)
// upgrades Once to Sticky; a later activation or activating while Sticky turns it off.
painter_activate :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	if !painter_can_activate(w) {
		return false
	}
	p := &w.painter
	now := painter_now_ms(w)
	switch p.mode {
	case .Off:
		if !painter_copy(w) {
			return false
		}
		w.placement.active, w.placement.down = false, false
		p.mode = .Once
		p.activated_ms = now
		p.has_activated_ms = true
		p.double_click_armed = false
		if w.format.selection.active {
			painter_blur_focused_text(w, w.format.selection.id)
		}
		return true
	case .Once:
		quick := p.double_click_armed || (p.has_activated_ms && now - p.activated_ms <= PAINTER_STICKY_WINDOW_MS)
		p.double_click_armed = false
		if quick {
			p.mode = .Sticky
			return true
		}
		painter_cancel(w)
		return true
	case .Sticky:
		painter_cancel(w)
		return true
	}
	return false
}

painter_shape_color_for_text :: proc(s: ^Format_Sample) -> (color: dagda.Color, ok: bool) {
	if s.has_fill && s.fill.a > 0 {
		return s.fill, true
	}
	if s.has_outline && s.outline.a > 0 {
		return s.outline, true
	}
	return {}, false
}

painter_build_field_op :: proc(sample: ^Format_Sample, f: ^deck.Field, lo, hi: int, target_box: ^deck.Text_Box, from_object: bool, takes_list: bool) -> (op: deck.Format_Paint, family: string, ok: bool) {
	if !sample.valid {
		return {}, "", false
	}
	if sample.has_text {
		style := sample.char_style
		if style.size == 0 && sample.default_points != 0 {
			if target_box != nil {
				if deck.box_points(target_box) != sample.default_points {
					style.size = sample.default_points * 100
				}
			} else if sample.default_points != 22 {
				style.size = sample.default_points * 100
			}
		}
		op = deck.Format_Paint{
			start        = lo,
			end          = hi,
			apply_char   = lo < hi,
			char_style   = style,
			apply_align  = sample.has_paragraph,
			align        = sample.align,
			apply_list   = sample.has_list && takes_list,
			bulleted     = sample.bulleted,
			indent_level = sample.indent_level,
		}
		return op, painter_sample_family(sample), true
	}
	color, has_color := painter_shape_color_for_text(sample)
	if !has_color {
		return {}, "", false
	}
	if lo == hi {
		return {}, "", true
	}
	op = deck.Format_Paint{
		start      = lo,
		end        = hi,
		apply_char = true,
		char_style = {ink = deck.ink_value(color)},
		ink_only   = true,
	}
	return op, "", true
}

painter_build_shape_after :: proc(w: ^Window, sample: ^Format_Sample, sh: ^deck.Shape) -> (after: deck.Shape, ok: bool) {
	if !sample.valid || sh == nil || sh.kind == .Picture {
		return {}, false
	}
	after = sh^
	if sample.has_text {
		if sh.kind == .Line {
			after.outline = deck.color_from_rgba(sample.effective_color)
			if after.outline_width == 0 {
				after.outline_width = default_shape(.Line, w.doc.theme).outline_width
			}
		} else {
			after.fill = deck.color_from_rgba(sample.effective_color)
		}
		return after, true
	}
	applied := false
	if sample.has_fill && sh.kind != .Line {
		after.fill = deck.color_from_rgba(sample.fill)
		applied = true
	}
	if sample.has_outline {
		after.outline = deck.color_from_rgba(sample.outline)
		after.outline_width = sample.outline_width
		applied = true
	}
	if sample.has_corner_radius && sh.kind == .Rectangle {
		after.corner_radius = sample.corner_radius
	}
	return after, applied
}

painter_apply_to_field :: proc(w: ^Window, f: ^deck.Field, lo, hi: int, actor: deck.Actor, from_object: bool) -> (changed: bool, applicable: bool) {
	sample := &w.painter.sample
	if !painter_sample_applies_to_field(sample) {
		return false, false
	}
	s := deck.slide_by_id(w.doc, w.selected)
	target_box := s != nil ? deck.text_box(s, f.info.id) : nil

	if from_object && len(f.text) == 0 && target_box != nil && sample.has_text {
		want_pts := sample.char_style.size != 0 ? max(u16(1), sample.char_style.size / 100) : sample.default_points
		if want_pts != 0 && want_pts != deck.box_points(target_box) {
			return deck.set_box_size(w.doc, {f.info.id, f.revision}, int(want_pts), actor).changed, true
		}
	}

	eff_lo, eff_hi := lo, hi
	if !from_object && eff_lo == eff_hi {
		wlo, whi, found := painter_word_bounds(string(f.text), eff_lo)
		if found {
			eff_lo, eff_hi = wlo, whi
		} else {
			// Caret not on a word: update pending typing style and still apply
			// paragraph formatting to the caret's paragraph.
			if sample.has_text {
				w.format.typing = sample.char_style
				w.appearance.pending_family = painter_sample_family(sample)
			} else if color, has_col := painter_shape_color_for_text(sample); has_col {
				c := caret_character(w, f, eff_lo)
				c.ink = deck.ink_value(color)
				w.format.typing = c
			}
		}
	}

	op, family, ok := painter_build_field_op(sample, f, eff_lo, eff_hi, target_box, from_object, field_takes_bullets(w, f))
	if !ok {
		return false, false
	}
	res := deck.paint_format(w.doc, {f.info.id, f.revision}, op, actor, family)
	return res.changed, true
}

painter_apply_to_object :: proc(w: ^Window, id: dagda.Object_Id, actor: deck.Actor) -> (changed: bool, applicable: bool) {
	sample := &w.painter.sample
	if _, sh, pos := deck.find_shape(w.doc, id); sh != nil {
		after, ok := painter_build_shape_after(w, sample, sh)
		if !ok {
			return false, false
		}
		res := deck.modify_shape(w.doc, {sh.id, sh.revision}, after, pos, actor)
		return res.changed, true
	}
	if _, f := deck.field_by_id(w.doc, id); f != nil {
		return painter_apply_to_field(w, f, 0, len(f.text), actor, true)
	}
	return false, false
}

// Paste Formatting (Ctrl+Alt+V / edit.paste_format) applies w.painter.sample to
// the current text selection or selected slide object(s) in one undo step.
painter_paste :: proc(w: ^Window, actor: deck.Actor) -> bool {
	if !painter_can_paste(w) {
		return false
	}
	if f, lo, hi := painter_text_selection(w); f != nil {
		changed, _ := painter_apply_to_field(w, f, lo, hi, actor, false)
		return changed
	}
	ids := selected_objects(w)
	if len(ids) == 0 {
		return false
	}
	if len(ids) == 1 {
		changed, _ := painter_apply_to_object(w, ids[0], actor)
		return changed
	}
	s := deck.slide_by_id(w.doc, w.selected)
	items: [deck.MAX_LAYERS]deck.Group_Paint_Item
	count := 0
	for id in ids {
		if count >= len(items) {
			break
		}
		if _, sh, _ := deck.find_shape(w.doc, id); sh != nil {
			if after, ok := painter_build_shape_after(w, &w.painter.sample, sh); ok {
				items[count] = {id = id, is_shape = true, shape_after = after}
				count += 1
			}
		} else if _, f := deck.field_by_id(w.doc, id); f != nil {
			tbox := s != nil ? deck.text_box(s, id) : nil
			if op, family, ok := painter_build_field_op(&w.painter.sample, f, 0, len(f.text), tbox, true, field_takes_bullets(w, f)); ok {
				items[count] = {id = id, is_shape = false, field_op = op, family_name = family}
				count += 1
			}
		}
	}
	if count == 0 {
		return false
	}
	return deck.group_paint(w.doc, w.selected, items[:count], actor).changed
}

// Complete a text click or drag-select while Format Painter is active.
painter_apply_text_selection :: proc(w: ^Window, actor: deck.Actor) -> bool {
	if w.painter.mode == .Off || !w.painter.sample.valid {
		return false
	}
	f, lo, hi := format_selection(w)
	if f == nil {
		return false
	}
	sel_id := w.format.selection.id
	changed, applicable := painter_apply_to_field(w, f, lo, hi, actor, false)
	if applicable {
		if w.painter.mode == .Once {
			painter_cancel(w)
		} else if w.painter.mode == .Sticky {
			// Leave text focus after each sticky application so Escape cancels
			// sticky mode instead of being consumed by the text editor.
			painter_blur_focused_text(w, sel_id)
		}
		return true
	}
	return changed
}

painter_flush_pending :: proc(w: ^Window) -> bool {
	if !w.painter.pending_apply {
		return false
	}
	w.painter.pending_apply = false
	return painter_apply_text_selection(w, PERSON)
}

painter_point_on_border :: proc(r: dagda.Rect, p: dagda.Point) -> bool {
	if r.width <= 0 || r.height <= 0 {
		return false
	}
	band := min(PAINTER_BORDER_BAND, min(r.width, r.height) * 0.25)
	return p.x < r.x + band || p.y < r.y + band || p.x >= r.x + r.width - band || p.y >= r.y + r.height - band
}

// Handle canvas pointer gestures while Format Painter is active.
painter_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> (changed: bool, handled: bool) {
	p := &w.painter
	// Record double-click on the Format Painter toolbar button even during the
	// transition from Once -> Sticky.
	fp_idx := toolbar_cmd_index(.Format_Painter)
	if fp_idx >= 0 && ev.has_target && ev.target_id == w.toolbar_ids[fp_idx] {
		if ev.phase == .Press && sdlhost.current_pointer_clicks() >= 2 {
			p.double_click_armed = true
		}
		return false, false
	}
	if p.mode == .Off {
		return false, false
	}
	switch ev.phase {
	case .Press:
		p.consumed_press = false
		p.text_drag = false
		p.pending_apply = false
		if !ev.has_target {
			return false, false
		}
		if ev.target_id == w.slide_id {
			p.consumed_press = true
			return false, true
		}
		// Graphic shape on the selected slide.
		if owner, sh, _ := deck.find_shape(w.doc, ev.target_id); sh != nil && owner.id == w.selected {
			p.consumed_press = true
			_, applicable := painter_apply_to_object(w, sh.id, PERSON)
			select_frame(w, sh.id, true)
			if applicable && p.mode == .Once {
				painter_cancel(w)
			}
			return true, true
		}
		// Canvas text object (headline, body, text box, or notes). Exclude rail
		// thumbnails (is_title) so clicking a thumbnail switches slides cleanly.
		if snap, ok := field_snapshot(w, ev.target_id); ok && snap.slide == w.selected && !is_title(w, ev.target_id) {
			on_border := snap.object.role != deck.ROLE_NOTES && painter_point_on_border(box_bounds(w, snap), ev.point)
			if on_border {
				p.consumed_press = true
				_, applicable := painter_apply_to_object(w, snap.object.id, PERSON)
				select_frame(w, snap.object.id, true)
				painter_blur_focused_text(w, ev.target_id)
				if applicable && p.mode == .Once {
					painter_cancel(w)
				}
				return true, true
			}
			// Interior press: let Dagda place caret / drag-select, then apply on Release.
			p.text_drag = true
			p.text_target = ev.target_id
			p.drag_last = ev.point
			return false, true
		}
		return false, false
	case .Move:
		if p.consumed_press {
			return false, true
		}
		if p.text_drag {
			p.drag_last = ev.point
			return false, true
		}
		return false, false
	case .Release:
		if p.consumed_press {
			p.consumed_press = false
			return false, true
		}
		if p.text_drag {
			p.text_drag = false
			if ev.point == p.drag_last {
				return painter_apply_text_selection(w, PERSON), true
			}
			p.pending_apply = true
			if w.rebuild_handle.event_type != 0 {
				sdlhost.request_rebuild(w.rebuild_handle)
			}
			return false, true
		}
		return false, false
	case .Cancel:
		if p.consumed_press || p.text_drag || p.pending_apply {
			p.consumed_press = false
			p.text_drag = false
			p.pending_apply = false
			return false, true
		}
		return false, false
	}
	return false, false
}
