package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Format_View :: struct {
	ids: [6]dagda.Object_Id,
	selection: sdlhost.Text_Selection,
	typing: Maybe(deck.Character),
	typing_entry: [1]sdlhost.Typing_Style_Entry,
	pending: deck.Text_Splice,
	pending_id: dagda.Object_Id,
	styled: []dagda.Styled_Text_Entry,
}

canvas_character :: proc(c:deck.Character, scale:f32) -> dagda.Text_Style {
	s := deck.run_style(c.bits)
	if c.size != 0 { s.font_size = f32(c.size)*scale/100 }
	if c.ink != 0 { s.color = deck.ink_color(c.ink,{}) }
	return s
}

// Each slot owns its projected spans for as long as the host borrows this frame.
set_styled :: proc(w:^Window, slot:int, id:dagda.Object_Id, f:deck.Formatting, scale:f32, size:f32=0, length:int=0) {
	spans := &w.span_storage[slot]
	clear(spans)
	if size>0 && length>0 { append(spans,dagda.Text_Style_Span{0,length,{font_size=size}}) }
	for run in f.runs {
		append(spans,dagda.Text_Style_Span{run.start,run.end,canvas_character(run.style,scale)})
	}
	preview:=w.appearance.preview
	if preview.id!=0 && preview.property==.Text && preview.start<preview.end {
		if preview.id==id || (slot==0 && !w.presenting && preview.id==deck.slide_by_id(w.doc,w.selected).title.info.id) || preview.id~w.thumbs.mask==id {
			append(spans,dagda.Text_Style_Span{preview.start,preview.end,{color=preview.color}})
		}
	}
	w.format.styled[slot] = {id=id,spans=spans[:],paragraph_aligns=f.aligns[:]}
}

format_selection :: proc(w: ^Window) -> (field: ^deck.Field, lo, hi: int) {
	s := w.format.selection
	if !s.active { return }
	snap, ok := field_snapshot(w, s.id)
	if !ok || snap.slide != w.selected { return }
	_, field = deck.field_by_id(w.doc, snap.object.id)
	lo = dagda.clamp_grapheme_boundary(snap.text, min(s.anchor, s.caret))
	hi = dagda.clamp_grapheme_boundary(snap.text, max(s.anchor, s.caret))
	return
}

format_button_state :: proc(w: ^Window, bit: u8) -> dagda.Toggle_State {
	f, lo, hi := format_selection(w)
	if f == nil { return .Off }
	if bits, ok := w.format.typing.?; ok && lo == hi { return bits.bits & bit != 0 ? .On : .Off }
	return deck.range_state(f.format, lo, hi, bit)
}

format_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	f, lo, hi := format_selection(w)
	if f == nil { return false }
	op := deck.Format_Edit{start = lo, end = hi}
	if command <= .Underline {
		op.bit = 1 << uint(int(command) - int(Command.Bold))
		op.enabled = format_button_state(w, op.bit) != .On
		if lo == hi {
			bits := w.format.typing.? or_else deck.character_at(f.format, max(0, lo - 1))
			bits.bits ~= op.bit
			w.format.typing = bits
			return true
		}
	} else {
		align := [3]dagda.Label_H_Align{.Left, .Center, .Right}
		op.align = align[int(command) - int(Command.Align_Left)]
	}
	return deck.edit_format(w.doc, {id = f.info.id, base_revision = f.revision}, op, actor).changed
}

format_before_commit :: proc(data: rawptr, p: sdlhost.Text_Edit_Proposal) -> sdlhost.Text_Edit_Decision {
	w := (^Window)(data)
	w.format.pending_id = p.field_id
	w.format.pending = {p.range_start, p.range_end, w.format.typing}
	return body_before_commit(data, p)
}
