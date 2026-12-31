package deck

import "dagda:dagda"

// Text inside rectangles and ellipses (#63). The text belongs to its shape:
// it shares the shape's ID and revision, every edit to it is one shape change
// in the undo history, and moving, copying, grouping, reordering or deleting
// the shape carries the text with it.
ROLE_SHAPE_TEXT :: "shape.text"

// Shape text defaults: 18 pt, centred, vertically middle.
SHAPE_TEXT_POINTS :: 18

shape_takes_text :: proc(kind: Shape_Kind) -> bool {
	return kind == .Rectangle || kind == .Ellipse
}

// shape_text_field refreshes the mirrored identity of a shape's text and
// returns it as a Field, or nil for lines and pictures.
shape_text_field :: proc(sh: ^Shape) -> ^Field {
	if sh == nil || !shape_takes_text(sh.kind) { return nil }
	sh.text.info = {id = sh.id, role = ROLE_SHAPE_TEXT}
	sh.text.revision = sh.revision
	sh.text.rect = sh.rect
	return &sh.text.field
}

// text_field_by_id is field_by_id that also finds the text of a rectangle or
// ellipse by the shape's ID. Use it only for text operations: structural
// operations treat shapes as shapes.
text_field_by_id :: proc(d: ^Deck, id: dagda.Object_Id) -> (^Slide, ^Field) {
	if s, f := field_by_id(d, id); f != nil { return s, f }
	if s, sh, _ := find_shape(d, id); sh != nil {
		if f := shape_text_field(sh); f != nil { return s, f }
	}
	return nil, nil
}

// text_snapshot is snapshot for any text, including shape text.
text_snapshot :: proc(d: ^Deck, id: dagda.Object_Id) -> (Title_Snapshot, Error) {
	owner, field := text_field_by_id(d, id)
	if field == nil { return {}, .Unknown_Object }
	return field_snapshot(owner, field), .None
}

is_shape_text :: proc(f: ^Field) -> bool {
	return f != nil && f.info.role == ROLE_SHAPE_TEXT
}

shape_of_text_field :: proc(d: ^Deck, f: ^Field) -> (^Slide, ^Shape, int) {
	if !is_shape_text(f) { return nil, nil, -1 }
	return find_shape(d, f.info.id)
}

// Whether the text record carries anything worth saving.
shape_text_used :: proc(st: Shape_Text) -> bool {
	return len(st.text) > 0 || !format_is_empty(st.format) || st.default_size != 0 || st.body_props != {}
}

// commit_shape_text publishes new text and formatting for a shape as one
// undoable shape change. It takes ownership of storage and format.
commit_shape_text :: proc(d: ^Deck, sh: ^Shape, at: int, storage: []u8, format: Formatting, actor: Actor) -> Commit_Result {
	next := sh^
	next.text.text = storage
	next.text.format = format
	next.has_text = shape_text_used(next.text)
	if !next.has_text {
		next.text = {}
	}
	res := modify_shape(d, {id = sh.id, base_revision = sh.revision}, next, at, actor)
	delete(storage, d.allocator)
	free_format(format)
	return res
}

// Shape text properties other than the text itself: the default point size
// and the vertical alignment. Both are one undoable shape change.
@(private = "file")
shape_text_target :: proc(d: ^Deck, target: dagda.Action_Target) -> (sh: ^Shape, at: int, res: Commit_Result) {
	_, found, i := find_shape(d, target.id)
	if found == nil { return nil, -1, {err = .Unknown_Object} }
	if found.revision != target.base_revision { return nil, -1, {err = .Stale_Revision, revision = found.revision} }
	if !shape_takes_text(found.kind) { return nil, -1, {err = .Invalid_Position, revision = found.revision} }
	return found, i, {revision = found.revision}
}

@(private = "file")
publish_shape_text_props :: proc(d: ^Deck, sh: ^Shape, at: int, text: Shape_Text, actor: Actor) -> Commit_Result {
	next := sh^
	next.text = text
	next.has_text = shape_text_used(text)
	if !next.has_text { next.text = {} }
	return modify_shape(d, {id = sh.id, base_revision = sh.revision}, next, at, actor)
}

set_shape_text_valign :: proc(d: ^Deck, target: dagda.Action_Target, valign: Text_V_Align, actor: Actor, apply := true) -> Commit_Result {
	sh, at, res := shape_text_target(d, target)
	if sh == nil { return res }
	if u8(valign) > u8(Text_V_Align.Bottom) { return {err = .Invalid_Position, revision = sh.revision} }
	if !apply { return res }
	text := sh.text
	text.body_props.valign = valign == .Middle ? .Inherit : valign
	if text.body_props == sh.text.body_props { return res }
	return publish_shape_text_props(d, sh, at, text, actor)
}

set_shape_text_size :: proc(d: ^Deck, target: dagda.Action_Target, points: int, actor: Actor, apply := true) -> Commit_Result {
	sh, at, res := shape_text_target(d, target)
	if sh == nil { return res }
	if points < 1 || points > 400 { return {err = .Invalid_Position, revision = sh.revision} }
	if !apply { return res }
	text := sh.text
	text.default_size = points == SHAPE_TEXT_POINTS ? 0 : u16(points) * 100
	if text.default_size == sh.text.default_size { return res }
	return publish_shape_text_props(d, sh, at, text, actor)
}

// The point size new text in a shape takes.
shape_text_points :: proc(sh: ^Shape) -> u16 {
	if sh == nil || sh.text.default_size == 0 { return SHAPE_TEXT_POINTS }
	return max(u16(1), sh.text.default_size / 100)
}

shape_text_body :: proc(d: ^Deck, s: ^Slide, sh: ^Shape) -> Resolved_Body_Props {
	return resolve_body_props(d, s, sh.text.body_props, is_shape = true)
}

// The box shape text wraps in: the shape less its inset, or for an ellipse the
// largest rectangle it contains less the inset.
shape_text_rect :: proc(d: ^Deck, s: ^Slide, sh: ^Shape, rect: Box_Rect) -> Box_Rect {
	moved := sh^
	moved.rect = rect
	return resolve_shape_text_rect(moved, shape_text_body(d, s, sh))
}

// The colour of shape text whose runs do not set one: it contrasts with the
// fill (Decision 7).
shape_text_color :: proc(d: ^Deck, s: ^Slide, sh: ^Shape) -> dagda.Color {
	return resolve_character(d, s, 0, {}, is_shape = true, shape_fill = sh.fill).color
}

// Paragraph alignment of shape text: centred unless a paragraph says otherwise.
shape_paragraph_align :: proc(f: Formatting, paragraph: int) -> dagda.Label_H_Align {
	ps := paragraph_style_at(f, paragraph)
	if ps.mask & PARA_ALIGN == 0 { return .Center }
	#partial switch ps.align {
	case .Left: return .Left
	case .Right: return .Right
	case .Justify: return .Justify
	}
	return .Center
}

// Explicit alignment of every paragraph of shape text, for renderers whose
// default alignment is centred.
shape_paragraph_aligns :: proc(f: Formatting, out: ^[dynamic]dagda.Text_Paragraph_Align) {
	clear(out)
	for entry in f.paragraphs {
		if entry.style.mask & PARA_ALIGN == 0 { continue }
		append(out, dagda.Text_Paragraph_Align{entry.paragraph, shape_paragraph_align(f, entry.paragraph)})
	}
}
