package deck

import "dagda:dagda"

// Vertical alignment places a text block at the top, middle or bottom of
// its placeholder, text box or shape. Each stores its own choice in its
// body properties; .Inherit takes the layout's and master's, or the
// default (top for text, middle for shapes).

// stored_text_valign finds the stored vertical alignment of a slide object
// that holds text. shape is set for a rectangle or ellipse.
stored_text_valign :: proc(s: ^Slide, id: dagda.Object_Id) -> (stored: ^Text_V_Align, shape: ^Shape) {
	if s == nil || id == 0 { return nil, nil }
	if ph := placeholder_by_id(s, id); ph != nil && ph.kind != .Picture { return &ph.body_props.valign, nil }
	for &b in s.boxes { if b.live && b.field.info.id == id { return &b.body_props.valign, nil } }
	for &sh in s.shapes { if sh.id == id && shape_takes_text(sh.kind) { return &sh.text.body_props.valign, &sh } }
	return nil, nil
}

// text_valign resolves where a slide object's text sits.
text_valign :: proc(d: ^Deck, s: ^Slide, id: dagda.Object_Id) -> (valign: Text_V_Align, ok: bool) {
	stored, _ := stored_text_valign(s, id)
	if stored == nil { return .Top, false }
	return inherited_text_valign(d, s, id, stored^), true
}

// inherited_text_valign is where the object's text would sit with own as
// its stored choice.
@(private = "file")
inherited_text_valign :: proc(d: ^Deck, s: ^Slide, id: dagda.Object_Id, own: Text_V_Align) -> Text_V_Align {
	if ph := placeholder_by_id(s, id); ph != nil {
		props := ph.body_props
		props.valign = own
		return resolve_body_props(d, s, props, true, ph.kind, ph.index).valign
	}
	_, sh := stored_text_valign(s, id)
	return resolve_body_props(d, s, {valign = own}, is_shape = sh != nil).valign
}

// set_text_valign places the text of the given objects on one slide as a
// single undo step. An object whose text already sits there is left out;
// a choice that matches what it would inherit is stored as .Inherit.
set_text_valign :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id, valign: Text_V_Align, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if len(ids) == 0 { return {err = .Unknown_Object} }
	if valign == .Inherit || u8(valign) > u8(Text_V_Align.Bottom) { return {err = .Invalid_Position} }
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	for id in ids {
		stored, _ := stored_text_valign(s, id)
		if stored == nil || layer_index(s, id) < 0 { free_group(d, g); return {err = .Unknown_Object} }
		want := valign
		if inherited_text_valign(d, s, id, .Inherit) == valign { want = .Inherit }
		if want == stored^ { continue }
		if _, e := append(&g.items, Object_Edit{id = id, kind = .Valign, valign = want}); e != nil {
			free_group(d, g)
			return {err = .Alloc_Failed}
		}
	}
	return commit_group(d, g, actor)
}

// explicit_text_valign is where an object's text sits when the object, its
// layout or its master chooses; ok is false when none does, and a view keeps
// its own default (Present centres a one-line title, for example).
explicit_text_valign :: proc(d: ^Deck, s: ^Slide, id: dagda.Object_Id) -> (valign: Text_V_Align, ok: bool) {
	stored, _ := stored_text_valign(s, id)
	if stored == nil { return .Top, false }
	if stored^ != .Inherit { return stored^, true }
	if ph := placeholder_by_id(s, id); ph != nil {
		m, l := slide_master_layout(d, s)
		if lph := match_layout_placeholder(l, ph.kind, ph.index); lph != nil && lph.body_props.valign != .Inherit { return lph.body_props.valign, true }
		if mph := match_master_placeholder(m, ph.kind, for_text = true); mph != nil && mph.body_props.valign != .Inherit { return mph.body_props.valign, true }
	}
	return .Top, false
}
