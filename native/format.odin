package main

import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Format_View :: struct {
	ids: [9]dagda.Object_Id,
	selection: sdlhost.Text_Selection,
	typing: Maybe(deck.Character),
	typing_entry: [1]sdlhost.Typing_Style_Entry,
	pending: deck.Text_Splice,
	pending_id: dagda.Object_Id,
	pending_family: Maybe(string),
	pending_runs: ^[dynamic]deck.Run,
	paste_buf: ^strings.Builder,
	paste_plain: bool,
	styled: []dagda.Styled_Text_Entry,
	families: []sdlhost.Text_Family_Entry,
	// The IDs in styled, for App.wrap_text_targets (sync_wrap_targets).
	wraps: []dagda.Object_Id,
}

// sync_wrap_targets lists every label that has a styled-text entry in
// wraps, the table an App or render_png reads as wrap_text_targets, and
// clears the rest of it. Those labels are slide text (title, body, notes,
// text boxes, placeholders, shape text and master art), and slide text wraps
// at its box as it does in the PDF and .pptx exports; Dagda wraps only the
// labels listed. A canvas builder calls it when it has filled styled.
sync_wrap_targets :: proc(styled: []dagda.Styled_Text_Entry, wraps: []dagda.Object_Id) {
	n := 0
	for entry in styled {
		if entry.id == 0 || n >= len(wraps) { continue }
		wraps[n] = entry.id
		n += 1
	}
	for &id in wraps[n:] { id = 0 }
}

canvas_character :: proc(c:deck.Character, scale:f32, fonts:^deck.Font_Table, link_color := LINK_DEFAULT_COLOR) -> dagda.Text_Style {
	s := deck.run_style(c.bits)
	link_style(&s, c, link_color)
	if c.family != 0 { s.font_family = content_family(deck.font_name(fonts, c.family)) }
	if c.size != 0 { s.font_size = f32(c.size)*scale/100 }
	if c.ink != 0 { s.color = deck.ink_color(c.ink,{}) }
	if c.highlight != 0 {
		if bg := deck.ink_color(c.highlight, {}); bg.a != 0 { s.background = bg }
	}
	return s
}

// append_look_span adds the master's emphasis for a placeholder under the
// slide's own runs. An unedited master adds nothing.
append_look_span :: proc(spans: ^[dynamic]dagda.Text_Style_Span, look: ^deck.Placeholder_Look, length: int) {
	if look == nil || length <= 0 || deck.look_bits(look^) == 0 { return }
	st := deck.run_style(deck.look_bits(look^))
	append(spans, dagda.Text_Style_Span{0, length, st})
}

// look_family is the font a placeholder's text is drawn in: the master's
// pick, else the deck's default font, as content_family draws it.
look_family :: proc(doc: ^deck.Deck, look: ^deck.Placeholder_Look) -> string {
	if look != nil && look.family != "" { return content_family(look.family) }
	return content_family(deck.font_name(&doc.fonts, doc.fonts.default_family))
}

// set_styled_into projects deck formatting into an arbitrary window's styled
// text tables (used by both the editor and multi-window Present views).
set_styled_into :: proc(
	doc: ^deck.Deck,
	styled: []dagda.Styled_Text_Entry,
	families: []sdlhost.Text_Family_Entry,
	span_storage: [][dynamic]dagda.Text_Style_Span,
	slot: int,
	id: dagda.Object_Id,
	f: deck.Formatting,
	scale: f32,
	override_size: f32 = 0,
	length: int = 0,
	keep_run_sizes := true,
	look: ^deck.Placeholder_Look = nil,
) {
	if slot < 0 || slot >= len(styled) || slot >= len(families) || slot >= len(span_storage) {
		return
	}
	spans := &span_storage[slot]
	clear(spans)
	if override_size > 0 && length > 0 {
		append(spans, dagda.Text_Style_Span{0, length, {font_size = override_size}})
	}
	append_look_span(spans, look, length)
	ink := format_link_color(doc, f)
	for run in f.runs {
		st := canvas_character(run.style, scale, &doc.fonts, ink)
		if !keep_run_sizes {
			st.font_size = nil
		}
		append(spans, dagda.Text_Style_Span{run.start, run.end, st})
	}
	families[slot] = {id = id, family = look_family(doc, look)}
	styled[slot] = {id = id, spans = spans[:], paragraph_aligns = f.aligns[:]}
}

// Each slot owns its projected spans for as long as the host borrows this frame.
set_styled :: proc(w:^Window, slot:int, id:dagda.Object_Id, f:deck.Formatting, scale:f32, size:f32=0, length:int=0, look: ^deck.Placeholder_Look = nil) {
	spans := &w.span_storage[slot]
	clear(spans)
	if size>0 && length>0 { append(spans,dagda.Text_Style_Span{0,length,{font_size=size}}) }
	append_look_span(spans, look, length)
	ink := format_link_color(w.doc, f, w.selected)
	for run in f.runs {
		append(spans,dagda.Text_Style_Span{run.start,run.end,canvas_character(run.style,scale,&w.doc.fonts,ink)})
	}
	preview:=w.appearance.preview
	if preview.id!=0 && preview.property==.Text && preview.start<preview.end {
		if preview.id==id || (slot==0 && !w.presenting && preview.id==deck.title_field(deck.slide_by_id(w.doc,w.selected)).info.id) || preview.id~w.thumbs.mask==id {
			append(spans,dagda.Text_Style_Span{preview.start,preview.end,{color=preview.color}})
		}
	}
	if w.find.open {
		find_append_highlights(w, id, spans)
	}
	w.format.families[slot] = {id=id, family=look_family(w.doc, look)}
	w.format.styled[slot] = {id=id,spans=spans[:],paragraph_aligns=f.aligns[:]}
}

format_selection :: proc(w: ^Window) -> (field: ^deck.Field, lo, hi: int) {
	s := w.format.selection
	if !s.active { return }
	snap, ok := field_snapshot(w, s.id)
	if !ok || snap.slide != w.selected { return }
	_, field = deck.text_field_by_id(w.doc, snap.object.id)
	lo = dagda.clamp_grapheme_boundary(snap.text, min(s.anchor, s.caret))
	hi = dagda.clamp_grapheme_boundary(snap.text, max(s.anchor, s.caret))
	return
}

format_button_state :: proc(w: ^Window, bit: u8) -> dagda.Toggle_State {
	if w.box.multi.count > 1 {
		state: Maybe(dagda.Toggle_State)
		for id in selected_objects(w) {
			_, field := deck.text_field_by_id(w.doc, id)
			if field == nil || len(field.text) == 0 { continue }
			v := deck.range_state(field.format, 0, len(field.text), bit)
			if known, ok := state.?; ok && known != v { return .Mixed }
			state = v
		}
		return state.? or_else .Off
	}
	f, lo, hi := appearance_selection(w)
	if f == nil { return .Off }
	if bits, ok := w.format.typing.?; ok && lo == hi { return bits.bits & bit != 0 ? .On : .Off }
	return deck.range_state(f.format, lo, hi, bit)
}

paragraph_alignment :: proc(command: Command) -> dagda.Label_H_Align {
	values := [3]dagda.Label_H_Align{.Left, .Center, .Right}
	return values[int(command)-int(Command.Align_Left)]
}

alignment_state :: proc(w: ^Window, command: Command) -> dagda.Toggle_State {
	field, lo, hi := appearance_selection(w)
	if field == nil { return .Off }
	text := string(field.text)
	first := deck.paragraph_at(text, lo)
	last := deck.paragraph_at(text, max(lo, hi-1))
	matches := 0
	for i in first ..= last {
		align := deck.is_shape_text(field) ? deck.shape_paragraph_align(field.format, i) : deck.alignment_at(field.format, i)
		if align == paragraph_alignment(command) { matches += 1 }
	}
	if matches == 0 { return .Off }
	return matches == last-first+1 ? .On : .Mixed
}

format_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	f, lo, hi := appearance_selection(w)
	if f == nil { return false }
	op := deck.Format_Edit{start = lo, end = hi}
	// Bold, Italic, Underline and Strikethrough are the style bits in order.
	if command <= .Strikethrough {
		op.bit = 1 << uint(int(command) - int(Command.Bold))
		op.enabled = format_button_state(w, op.bit) != .On
		if actor == PERSON && w.box.multi.count > 1 { return deck.group_format(w.doc, w.selected, selected_objects(w), op, actor).changed }
		if lo == hi {
			bits := w.format.typing.? or_else deck.character_at(f.format, max(0, lo - 1))
			bits.bits ~= op.bit
			w.format.typing = bits
			return true
		}
	} else {
		op.align = paragraph_alignment(command)
	}
	return deck.edit_format(w.doc, {id = f.info.id, base_revision = f.revision}, op, actor).changed
}

format_before_commit :: proc(data: rawptr, p: sdlhost.Text_Edit_Proposal) -> sdlhost.Text_Edit_Decision {
	w := (^Window)(data)
	if w.symbol.open && p.field_id == symbol_id(w, SYMBOL_ID_SEARCH) {
		w.symbol.submit_on_commit = p.source == .Return
		return {kind = .Accept}
	}
	if w.find.open && (p.field_id == find_id(w, FIND_ID_QUERY) || p.field_id == find_id(w, FIND_ID_REPLACE_INPUT)) {
		return {kind = .Accept}
	}
	w.format.pending_id = p.field_id
	w.format.pending = {start = p.range_start, end = p.range_end, style = w.format.typing}
	w.format.pending_family = w.appearance.pending_family
	if w.format.pending_runs != nil { clear(w.format.pending_runs) }
	if p.source == .Spelling {
		w.format.pending_family = nil
		// A correction inherits the corrected word, even if a different
		// typing style was pending at the caret.
		if snap, ok := field_snapshot(w, p.field_id); ok {
			_, f := deck.text_field_by_id(w.doc, snap.object.id)
			w.format.pending.style = deck.character_at(f.format, p.range_start)
		}
	} else if p.source == .Paste {
		return paste_before_commit(w, p)
	}
	return body_before_commit(data, p)
}

// Format > Highlight marks text with a highlighter colour, or takes the
// highlight off when the whole selection already has one.
HIGHLIGHT_COLOR :: dagda.Color{255, 255, 0, 255}

highlight_button_state :: proc(w: ^Window) -> dagda.Toggle_State {
	if w.box.multi.count > 1 {
		state: Maybe(dagda.Toggle_State)
		for id in selected_objects(w) {
			_, field := deck.text_field_by_id(w.doc, id)
			if field == nil || len(field.text) == 0 { continue }
			v, _ := deck.highlight_state(field.format, 0, len(field.text))
			if known, ok := state.?; ok && known != v { return .Mixed }
			state = v
		}
		return state.? or_else .Off
	}
	f, lo, hi := appearance_selection(w)
	if f == nil { return .Off }
	if c, ok := w.format.typing.?; ok && lo == hi { return c.highlight != 0 ? .On : .Off }
	state, _ := deck.highlight_state(f.format, lo, hi)
	return state
}

highlight_command :: proc(w: ^Window, actor: deck.Actor) -> bool {
	f, lo, hi := appearance_selection(w)
	if f == nil { return false }
	value := deck.Character{}
	if highlight_button_state(w) != .On { value.highlight = deck.ink_value(HIGHLIGHT_COLOR) }
	if actor == PERSON && w.box.multi.count > 1 {
		return deck.group_format(w.doc, w.selected, selected_objects(w), {property = .Highlight, value = value}, actor).changed
	}
	if lo == hi {
		c := caret_character(w, f, lo)
		c.highlight = value.highlight
		w.format.typing = c
		return true
	}
	return deck.edit_format(w.doc, {f.info.id, f.revision}, {start = lo, end = hi, property = .Highlight, value = value}, actor).changed
}

// Format > Clear Formatting returns the selected characters to the field's
// defaults and drops their paragraphs' own alignment. At a caret it clears
// the caret's paragraph and the style the next typed text takes.
clear_formatting_command :: proc(w: ^Window, actor: deck.Actor) -> bool {
	f, lo, hi := appearance_selection(w)
	if f == nil { return false }
	if actor == PERSON && w.box.multi.count > 1 {
		return deck.group_format(w.doc, w.selected, selected_objects(w), {property = .Clear}, actor).changed
	}
	typing := false
	if lo == hi && w.format.typing != nil {
		w.format.typing = deck.Character{}
		w.appearance.pending_family = nil
		typing = true
	}
	return deck.edit_format(w.doc, {f.info.id, f.revision}, {start = lo, end = hi, property = .Clear}, actor).changed || typing
}

// Change Case applies to selected text, or to the whole text of a selected
// box; a caret alone has nothing to change.
change_case_available :: proc(w: ^Window) -> bool {
	if w.file.prompt != .None || w.box.multi.count > 1 { return false }
	f, lo, hi := appearance_selection(w)
	return f != nil && lo < hi
}

change_case_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	if !change_case_available(w) { return false }
	f, lo, hi := appearance_selection(w)
	mode := deck.Text_Case(int(command) - int(Command.Sentence_Case))
	return deck.change_case(w.doc, {f.info.id, f.revision}, lo, hi, mode, actor).changed
}
