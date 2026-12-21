package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

Shape_Edit :: struct {name: string, argument: dagda.Edit_Argument_Kind}
SHAPE_EDITS :: [?]Shape_Edit{
	{"restack", .Text}, {"delete_shape", .None}, {"bring_forward", .None}, {"send_backward", .None},
	{"set_fill", .Text}, {"set_outline", .Text}, {"set_outline_width", .Text},
	{"set_corner_radius", .Text}, {"set_line_points", .Text},
	{EDIT_SET_SIZE, .Text}, {EDIT_CROP_PICTURE, .Text}, {EDIT_SET_PICTURE_CROP, .Text},
	{EDIT_SET_ALT_TEXT, .Text}, {EDIT_SET_DECORATIVE, .Text}, {EDIT_SET_SHAPE_ADJUST, .Text},
}

// Rectangles and ellipses also take the text edits of a text box. Their text
// shares the shape's ID and revision.
VALIGN :: "set_text_valign"
SHAPE_TEXT_EDITS :: [?]Shape_Edit{
	{EDIT_REPLACE_TEXT, .Text}, {CHAR_STYLE, .Text}, {PARA_ALIGN, .Text}, {FAMILY, .Text},
	{SIZE, .Text}, {INK, .Text}, {"set_font_size", .Text}, {VALIGN, .Text},
	{EDIT_SET_LINK, .Text},
}

shape_supports :: proc(kind: deck.Shape_Kind, edit: string) -> bool {
	switch edit {
	case "set_fill": return kind == .Rectangle || kind == .Ellipse
	case "set_outline", "set_outline_width": return kind != .Picture
	case "set_corner_radius", EDIT_SET_SHAPE_ADJUST: return kind == .Rectangle
	case "set_line_points": return kind == .Line
	case EDIT_CROP_PICTURE, EDIT_SET_PICTURE_CROP, EDIT_SET_ALT_TEXT, EDIT_SET_DECORATIVE: return kind == .Picture
	case: return true
	}
}

shape_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	if is_guide_edit(edit) { return guide_edit(d, target, edit, arg, actor, apply) }
	if is_background_edit(edit) { return background_edit(d, target, edit, arg, actor, apply) }
	if is_header_footer_edit(edit) { return header_footer_edit(d, target, edit, arg, actor, apply) }
	if is_crop_edit(edit) { return crop_edit(d, target, edit, arg, actor, apply) }
	if is_alt_edit(edit) { return alt_edit(d, target, edit, arg, actor, apply) }
	if edit == EDIT_SET_SLIDE_SIZE { return slide_size_edit(d, target, arg, actor, apply) }
	if edit == EDIT_INSERT_SHAPE { return insert_shape_edit(d, target, arg, actor, apply) }
	if edit == EDIT_SET_SHAPE_ADJUST { return set_shape_adjust_edit(d, target, arg, actor, apply) }
	switch edit {
	case "set_default_font":
		s:=deck.slide_by_id(d,deck.Slide_Id(target.id))
		if s==nil { return {err=.Unknown_Object} }
		if s.layer_revision!=target.base_revision { return {err=.Stale_Revision,revision=s.layer_revision} }
		if !apply {
			table:=d.fonts
			_,ok:=deck.intern_font(&table,arg)
			return {err=ok ? .None : .Invalid_Text,revision=s.layer_revision}
		}
		return deck.set_default_font(d,arg,actor)
	case EDIT_SET_HIDDEN:
		s := deck.slide_by_id(d, deck.Slide_Id(target.id))
		if s == nil { return {err = .Unknown_Object} }
		if s.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = s.layer_revision} }
		hidden: bool
		switch arg {
		case "true", "1":  hidden = true
		case "false", "0": hidden = false
		case: return {err = .Invalid_Position, revision = s.layer_revision}
		}
		if !apply { return {revision = s.layer_revision} }
		return deck.set_slide_hidden(d, s.id, hidden, actor)
	case EDIT_SET_OBJECT_NAME:
		return deck.set_object_name(d, target, arg, actor, apply)
	case EDIT_SET_OBJECT_HIDDEN:
		hidden: bool
		switch arg {
		case "true", "1":  hidden = true
		case "false", "0": hidden = false
		case:
			_, rev := deck.object_revision(d, target.id)
			return {err = .Invalid_Position, revision = rev}
		}
		return deck.set_object_hidden(d, target, hidden, actor, apply)
	case "set_font_size":
		read: int
		size, ok := strconv.parse_int(arg, 10, &read)
		if !ok || read != len(arg) { return {err = .Invalid_Position} }
		if _, sh, _ := deck.find_shape(d, target.id); sh != nil {
			return deck.set_shape_text_size(d, target, size, actor, apply)
		}
		return deck.set_box_size(d, target, size, actor, apply)
	case VALIGN:
		valign: deck.Text_V_Align
		switch arg {
		case "top":    valign = .Top
		case "middle": valign = .Middle
		case "bottom": valign = .Bottom
		case:
			_, sh, _ := deck.find_shape(d, target.id)
			return {err = sh == nil ? .Unknown_Object : .Invalid_Position, revision = sh != nil ? sh.revision : 0}
		}
		return deck.set_shape_text_valign(d, target, valign, actor, apply)
	case "restack","delete_text_box","bring_forward","send_backward":
		s, rev := deck.object_revision(d, target.id)
		if s == nil { return {err = .Unknown_Object} }
		if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
		// On a slide with groups a step moves past a whole group (#85).
		if len(s.groups) > 0 && (edit == "bring_forward" || edit == "send_backward") {
			if !apply { return {err = deck.slide_object_locked(s, target.id) ? .Object_Locked : .None, revision = rev} }
			return deck.group_restack(d, s.id, target.id, edit == "bring_forward" ? .Forward : .Backward, actor)
		}
		at := deck.layer_index(s, target.id)
		switch edit {
		case "delete_text_box": at = -1
		case "bring_forward": at += 1
		case "send_backward": at -= 1
		case "restack":
			read: int
			n, ok := strconv.parse_int(arg, 10, &read)
			if !ok || n<0 || read != len(arg) { return {err = .Invalid_Position, revision = rev} }
			at = n
		}
		if at<0 && edit != "delete_text_box" { return {err = .Invalid_Position, revision = rev} }
		return deck.change_layer(d, target, at, actor, apply)
	}
	_, sh, i := deck.find_shape(d, target.id)
	if sh == nil {
		return {err = .Unknown_Object}
	}
	if sh.revision != target.base_revision {
		return {err = .Stale_Revision, revision = sh.revision}
	}
	next, to := sh^, i
	bad := deck.Commit_Result{err = .Invalid_Position, revision = sh.revision}
	if !shape_supports(sh.kind, edit) {
		return bad
	}
	switch edit {
	case "delete_shape": to = -1
	case "set_fill", "set_outline":
		if len(arg) != 9 || arg[0] != '#' {
			return bad
		}
		for c in arg[1:] {
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
				return bad
			}
		}
		n, ok := strconv.parse_uint(arg[1:], 16)
		if !ok {
			return bad
		}
		color := deck.color_from_rgba(dagda.Color{u8(n>>24), u8(n>>16), u8(n>>8), u8(n)})
		if edit == "set_fill" { next.fill = color } else { next.outline = color }
	case "set_outline_width", "set_corner_radius":
		read: int
		n, ok := strconv.parse_int(arg, 10, &read)
		if !ok || read != len(arg) || n < 0 || i64(n) > i64(max(i32)) {
			return bad
		}
		if edit == "set_outline_width" { next.outline_width = i32(n) } else { next.corner_radius = i32(n) }
	case "set_line_points":
		points: [4]i32
		rest := arg
		for &v, j in points {
			token, sep, tail := strings.partition(rest, ",")
			if (j < 3) != (sep != "") {
				return bad
			}
			token = strings.trim_space(token)
			read: int
			n, ok := strconv.parse_int(token, 10, &read)
			if !ok || read != len(token) || i64(i32(n)) != i64(n) {
				return bad
			}
			v, rest = i32(n), tail
		}
		sw, sh_h := deck.slide_dimensions(d)
		candidate, ok := deck.line_between(next, points[0], points[1], points[2], points[3], sw, sh_h)
		if !ok {
			return bad
		}
		next = candidate
	case: return {err = .Unknown_Role}
	}
	if apply {
		return deck.modify_shape(d, target, next, to, actor)
	}
	return {revision = sh.revision}
}

// Insertions target the slide sheet. Its revision tracks stack changes.
insert_box_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, r: dagda.Rect, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	slide := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if slide == nil { return {err = .Unknown_Object} }
	if slide.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = slide.layer_revision} }
	rect := box_rect(r)
	if !deck.valid_rect_for_deck(d, rect) { return {err = .Invalid_Position, revision = slide.layer_revision} }
	if deck.slide_object_count(slide) >= deck.MAX_SLIDE_OBJECTS || deck.layer_count(slide) >= deck.MAX_LAYERS { return {err = .Deck_Full, revision = slide.layer_revision} }
	if !apply { return {revision = slide.layer_revision} }
	_, err := deck.insert_text_box(d, slide.id, rect, actor)
	return {err = err, revision = slide.layer_revision, changed = err == .None}
}
