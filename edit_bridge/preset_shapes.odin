package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Shapes an agent can insert (#53), as Insert > Shapes does. insert_shape
// is offered on every slide; the target is the slide at its layer
// revision. The argument is a shape name, optionally followed by its
// rectangle "x,y,width,height" in EMU:
//
//   rectangle, rounded_rectangle, ellipse, triangle, right_arrow,
//   left_arrow, up_arrow, down_arrow, chevron, star, callout
//
// Without a rectangle the shape goes where the menu puts it. The shape
// takes the theme's colours and the preset's default adjustment, and is
// one undo step. set_shape_adjust gives a preset shape new adjust values,
// "a" or "a,b" or "a,b,c" as many as the preset has, in the .pptx units
// (1/100000), also one undo step.
EDIT_INSERT_SHAPE :: "insert_shape"
EDIT_SET_SHAPE_ADJUST :: "set_shape_adjust"

@(private = "file")
parse_i32_list :: proc(text: string, out: []i32) -> (n: int, ok: bool) {
	rest := strings.trim_space(text)
	if rest == "" { return 0, false }
	for {
		token, sep, tail := strings.partition(rest, ",")
		token = strings.trim_space(token)
		read: int
		v, good := strconv.parse_int(token, 10, &read)
		if !good || read != len(token) || len(token) == 0 || i64(i32(v)) != i64(v) || n >= len(out) { return 0, false }
		out[n] = i32(v)
		n += 1
		if sep == "" { return n, true }
		rest = tail
	}
}

// parse_insert_shape reads insert_shape's argument: the kind, geometry and
// rectangle (has_rect false when none was given).
parse_insert_shape :: proc(arg: string) -> (kind: deck.Shape_Kind, geometry: deck.Shape_Geometry, rect: deck.Box_Rect, has_rect, ok: bool) {
	text := strings.trim_space(arg)
	name, _, tail := strings.partition(text, " ")
	tokens := deck.SHAPE_GEOMETRY_TOKENS
	found := false
	if name == "ellipse" {
		kind, found = .Ellipse, true
	} else {
		for token, g in tokens {
			if token == name { kind, geometry, found = .Rectangle, g, true }
		}
	}
	if !found { return }
	if strings.trim_space(tail) == "" { return kind, geometry, {}, false, true }
	v: [4]i32
	n, good := parse_i32_list(tail, v[:])
	if !good || n != 4 { return }
	return kind, geometry, {v[0], v[1], v[2], v[3]}, true, true
}

insert_shape_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	slide := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if slide == nil { return {err = .Unknown_Object} }
	if slide.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = slide.layer_revision} }
	kind, geometry, rect, has_rect, ok := parse_insert_shape(arg)
	if !ok { return {err = .Invalid_Position, revision = slide.layer_revision} }
	size := deck.slide_size_of(d)
	sh := deck.default_new_shape(d.theme, kind, geometry, size)
	if has_rect { sh = deck.with_geometry(deck.Shape{kind = kind, rect = rect, fill = sh.fill, outline = sh.outline, outline_width = sh.outline_width}, geometry) }
	if kind == .Ellipse { sh.kind, sh.geometry, sh.adjust, sh.corner_radius = .Ellipse, .None, {}, 0 }
	if !deck.valid_rect_for_deck(d, sh.rect) { return {err = .Invalid_Position, revision = slide.layer_revision} }
	if deck.slide_object_count(slide) >= deck.MAX_SLIDE_OBJECTS || deck.layer_count(slide) >= deck.MAX_LAYERS { return {err = .Deck_Full, revision = slide.layer_revision} }
	if !apply { return {revision = slide.layer_revision} }
	_, err := deck.insert_shape(d, slide.id, sh, actor)
	return {err = err, revision = slide.layer_revision, changed = err == .None}
}

set_shape_adjust_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	_, sh, _ := deck.find_shape(d, target.id)
	if sh == nil { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	counts := deck.SHAPE_ADJUST_COUNTS
	v: [deck.MAX_SHAPE_ADJUST]i32
	n, ok := parse_i32_list(arg, v[:])
	if !ok || !deck.is_preset(sh^) || n != counts[sh.geometry] { return {err = .Invalid_Position, revision = sh.revision} }
	return deck.set_shape_adjust(d, target, v, actor, apply)
}
