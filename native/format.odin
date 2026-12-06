package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Format_View :: struct {
	ids: [6]dagda.Object_Id,
	selection: sdlhost.Text_Selection,
	typing: Maybe(u8),
	typing_entry: [1]sdlhost.Typing_Style_Entry,
	pending: deck.Text_Splice,
	pending_id: dagda.Object_Id,
	styled: [3 + 2 * OUTLINE_PAGE_SIZE]dagda.Styled_Text_Entry,
}

styled_entry :: proc(id: dagda.Object_Id, f: deck.Formatting) -> dagda.Styled_Text_Entry {
	return {id = id, spans = f.runs[:], paragraph_aligns = f.aligns[:]}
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
	if bits, ok := w.format.typing.?; ok && lo == hi { return bits & bit != 0 ? .On : .Off }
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
			bits := w.format.typing.? or_else deck.style_at(f.format, max(0, lo - 1))
			w.format.typing = bits ~ op.bit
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
