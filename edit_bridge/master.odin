package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Slide Master edits (#40). Every target is a master, a layout, or a master
// or layout placeholder or art object, at its master's revision
// (deck.master_object_revision); every commit is one undo step.
//
// On a master or a layout:
//   add_layout          the new layout's name; on a layout it goes right after it
//   insert_placeholder  "<kind> [x y w h]": title, body, subtitle, content,
//                       picture, date, footer or slide_number, at the kind's
//                       default place or the EMU rectangle given
//   insert_art          "rectangle|ellipse|line x y w h", a preset shape
//                       named as insert_shape names it ("star x y w h"),
//                       "text_box x y w h [text]" or "picture <sha256>
//                       x y w h" of a picture the deck holds
//   apply_theme         office_light, office_dark, slate, ocean or sand
//   set_background      as on a slide (a master cannot inherit)
//   set_text_style      on a master: "bucket=title|body|other; level=1..9|all;
//                       font=<name>; size=<points>; color=<#RRGGBB|scheme
//                       <role> [tint]|inherit>;
//                       bold|italic|underline|strikethrough=true|false"
// On a layout:
//   rename_layout, duplicate_layout (no argument), delete_layout ("" for the
//   nearest layout or the decimal ID of the layout its slides move to),
//   move_layout (0-based position), set_show_master_shapes ("true"/"false")
// On a master or layout placeholder:
//   set_rect, delete (no argument), set_text_style (as above, without bucket:
//   a master placeholder edits its kind's master style)
// On an art object:
//   set_rect, delete, set_text (text boxes, rectangles and ellipses),
//   set_fill and set_outline (shapes; a colour as for set_text_style, or none)

EDIT_ADD_LAYOUT :: "add_layout"
EDIT_INSERT_PLACEHOLDER :: "insert_placeholder"
EDIT_INSERT_ART :: "insert_art"
EDIT_APPLY_THEME :: "apply_theme"
EDIT_SET_TEXT_STYLE :: "set_text_style"
EDIT_RENAME_LAYOUT :: "rename_layout"
EDIT_DUPLICATE_LAYOUT :: "duplicate_layout"
EDIT_DELETE_LAYOUT :: "delete_layout"
EDIT_MOVE_LAYOUT :: "move_layout"
EDIT_SHOW_MASTER_SHAPES :: "set_show_master_shapes"
EDIT_DELETE :: "delete"
EDIT_SET_TEXT :: "set_text"
EDIT_SET_FILL :: "set_fill"
EDIT_SET_OUTLINE :: "set_outline"

OWNER_EDITS :: [?]Shape_Edit{
	{EDIT_ADD_LAYOUT, .Text},
	{EDIT_INSERT_PLACEHOLDER, .Text},
	{EDIT_INSERT_ART, .Text},
	{EDIT_APPLY_THEME, .Text},
	{EDIT_SET_BACKGROUND, .Text},
}
LAYOUT_EDITS :: [?]Shape_Edit{
	{EDIT_RENAME_LAYOUT, .Text},
	{EDIT_DUPLICATE_LAYOUT, .None},
	{EDIT_DELETE_LAYOUT, .Text},
	{EDIT_MOVE_LAYOUT, .Text},
	{EDIT_SHOW_MASTER_SHAPES, .Text},
}
MASTER_PLACEHOLDER_EDITS :: [?]Shape_Edit{
	{EDIT_SET_RECT, .Rect},
	{EDIT_DELETE, .None},
	{EDIT_SET_TEXT_STYLE, .Text},
}
ART_EDITS :: [?]Shape_Edit{
	{EDIT_SET_RECT, .Rect},
	{EDIT_DELETE, .None},
	{EDIT_SET_TEXT, .Text},
	{EDIT_SET_FILL, .Text},
	{EDIT_SET_OUTLINE, .Text},
}

// MASTER_VIEW_EDITS is the most advertise_master writes: one master and
// all its layouts, and the placeholders and art of one of them.
MASTER_VIEW_EDITS :: len(OWNER_EDITS) + 1 + deck.MAX_MASTER_LAYOUTS * (len(OWNER_EDITS) + len(LAYOUT_EDITS)) +
	deck.MAX_PLACEHOLDERS * len(MASTER_PLACEHOLDER_EDITS) + deck.MAX_ART_OBJECTS * len(ART_EDITS)

// is_master_target reports whether id is a master, layout, or master or
// layout placeholder or art object.
is_master_target :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> bool {
	return deck.locate_master_object(d, u64(id)).kind != .None
}

// advertise_master writes the edits of the master at index m and its
// layouts, and those of the placeholders and art of owner (the master or
// one of its layouts; 0 for none), into edits. It returns how many.
advertise_master :: proc(d: ^deck.Deck, edits: []dagda.Advertised_Edit, m: int, owner: u64 = 0) -> int {
	if m < 0 || m >= len(d.masters) { return 0 }
	n := 0
	add :: proc(edits: []dagda.Advertised_Edit, n: ^int, id: dagda.Object_Id, op: Shape_Edit) {
		if n^ >= len(edits) { return }
		edits[n^] = {object_id = id, edit = op.name, argument = op.argument}
		n^ += 1
	}
	master := &d.masters[m]
	for op in OWNER_EDITS { add(edits, &n, dagda.Object_Id(master.id), op) }
	add(edits, &n, dagda.Object_Id(master.id), {EDIT_SET_TEXT_STYLE, .Text})
	for &l in master.layouts {
		for op in OWNER_EDITS { add(edits, &n, dagda.Object_Id(l.id), op) }
		for op in LAYOUT_EDITS { add(edits, &n, dagda.Object_Id(l.id), op) }
	}
	return n + advertise_master_objects(d, edits[n:], owner)
}

// advertise_master_objects writes the edits of the placeholders and art of
// owner, a master or layout, into edits. It returns how many.
advertise_master_objects :: proc(d: ^deck.Deck, edits: []dagda.Advertised_Edit, owner: u64) -> int {
	n := 0
	add :: proc(edits: []dagda.Advertised_Edit, n: ^int, id: dagda.Object_Id, op: Shape_Edit) {
		if n^ >= len(edits) { return }
		edits[n^] = {object_id = id, edit = op.name, argument = op.argument}
		n^ += 1
	}
	obj := deck.locate_master_object(d, owner)
	if obj.kind != .Master && obj.kind != .Layout { return 0 }
	master := &d.masters[obj.master]
	phs: []deck.Master_Placeholder
	lphs: []deck.Layout_Placeholder
	art: []deck.Art_Object
	if obj.kind == .Master {
		phs, art = master.placeholders[:], master.art[:]
	} else {
		lphs, art = master.layouts[obj.layout].placeholders[:], master.layouts[obj.layout].art[:]
	}
	for ph in phs { for op in MASTER_PLACEHOLDER_EDITS { add(edits, &n, ph.id, op) } }
	for ph in lphs { for op in MASTER_PLACEHOLDER_EDITS { add(edits, &n, ph.id, op) } }
	for &a in art {
		id := deck.art_object_id(&a)
		for op in ART_EDITS {
			if a.kind == .Shape && op.name == EDIT_SET_TEXT && !deck.shape_takes_text(a.shape.kind) { continue }
			if a.kind == .Text_Box && (op.name == EDIT_SET_FILL || op.name == EDIT_SET_OUTLINE) { continue }
			add(edits, &n, id, op)
		}
	}
	return n
}

PLACEHOLDER_KIND_NAMES :: [deck.Placeholder_Type]string{
	.Title = "title", .Body = "body", .Subtitle = "subtitle", .Object = "content",
	.Picture = "picture", .Date = "date", .Footer = "footer", .Slide_Number = "slide_number",
}

THEME_NAMES :: [deck.Theme]string{
	.Office_Light = "office_light", .Office_Dark = "office_dark", .Slate = "slate", .Ocean = "ocean", .Sand = "sand",
}

@(private = "file")
parse_i32 :: proc(s: string) -> (i32, bool) {
	read: int
	v, ok := strconv.parse_i64(s, 10, &read)
	if !ok || read != len(s) || v < i64(min(i32)) || v > i64(max(i32)) { return 0, false }
	return i32(v), true
}

@(private = "file")
parse_rect_fields :: proc(f: []string) -> (r: deck.Box_Rect, ok: bool) {
	if len(f) != 4 { return }
	r.x = parse_i32(f[0]) or_return
	r.y = parse_i32(f[1]) or_return
	r.width = parse_i32(f[2]) or_return
	r.height = parse_i32(f[3]) or_return
	return r, true
}

// parse_color reads "#RRGGBB", "scheme <role> [tint]", "none" (transparent)
// or "inherit".
parse_color :: proc(text: string) -> (cv: deck.Color_Value, ok: bool) {
	t := strings.trim_space(text)
	switch t {
	case "inherit": return deck.color_inherit(), true
	case "none": return deck.color_transparent(), true
	}
	bg := parse_background(t) or_return
	if bg.kind != .Solid { return {}, false }
	return bg.color, true
}

@(private = "file")
color_ink :: proc(cv: deck.Color_Value) -> (u32, bool) {
	switch cv.kind {
	case .Inherit: return 0, true
	case .Direct: return deck.ink_value(cv.rgba), true
	case .Scheme: return deck.ink_scheme(cv.role, cv.tint), true
	case .Transparent: return 0, false
	}
	return 0, false
}

// parse_text_style reads set_text_style's argument: its bucket (for a
// master), level (-1 for all) and the edit.
parse_text_style :: proc(arg: string) -> (bucket: deck.Placeholder_Type, level: int, edit: deck.Text_Style_Edit, ok: bool) {
	bucket = .Title
	any := false
	for part in strings.split(arg, ";", context.temp_allocator) {
		p := strings.trim_space(part)
		if p == "" { continue }
		eq := strings.index_byte(p, '=')
		if eq < 0 { return }
		key, value := strings.trim_space(p[:eq]), strings.trim_space(p[eq + 1:])
		flag :: proc(v: string) -> (bool, bool) {
			switch v {
			case "true", "1": return true, true
			case "false", "0": return false, true
			}
			return false, false
		}
		switch key {
		case "bucket":
			switch value {
			case "title": bucket = .Title
			case "body": bucket = .Body
			case "other": bucket = .Date
			case: return
			}
		case "level":
			if value == "all" { level = -1; continue }
			read: int
			lv, lok := strconv.parse_int(value, 10, &read)
			if !lok || read != len(value) || lv < 1 || lv > deck.MAX_TEXT_LEVELS { return }
			level = lv - 1
		case "font":
			edit.family = value
			any = true
		case "size":
			if value == "inherit" { edit.size = u16(0); any = true; continue }
			v, vok := strconv.parse_f64(value)
			if !vok || v < 1 || v > 400 { return }
			edit.size = u16(v * 100 + 0.5)
			any = true
		case "color":
			cv := parse_color(value) or_return
			edit.ink = color_ink(cv) or_return
			any = true
		case "bold", "italic", "underline", "strikethrough":
			v := flag(value) or_return
			switch key {
			case "bold": edit.bold = v
			case "italic": edit.italic = v
			case "underline": edit.underline = v
			case: edit.strikethrough = v
			}
			any = true
		case:
			return
		}
	}
	return bucket, level, edit, any
}

@(private = "file")
parse_art :: proc(arg: string) -> (art: deck.Art_Object, text: string, ok: bool) {
	f := strings.fields(arg, context.temp_allocator)
	if len(f) < 1 { return }
	switch f[0] {
	case "rectangle", "ellipse", "line":
		if len(f) != 5 { return }
		rect := parse_rect_fields(f[1:5]) or_return
		kind: deck.Shape_Kind = f[0] == "rectangle" ? .Rectangle : f[0] == "ellipse" ? .Ellipse : .Line
		art = {kind = .Shape, shape = {kind = kind, rect = rect, fill = kind == .Line ? deck.color_transparent() : deck.color_scheme(.Accent1),
			outline = deck.color_scheme(.Accent2), outline_width = 12_700, line_ends = kind == .Line ? 12 : 0}}
		return art, "", true
	case "text_box":
		if len(f) < 5 { return }
		rect := parse_rect_fields(f[1:5]) or_return
		art = {kind = .Text_Box, box = {field = {rect = rect}, default_size = 1800}}
		// The text is everything after the rectangle, as written.
		rest := strings.trim_space(arg)
		for _ in 0 ..< 5 {
			cut := strings.index_any(rest, " \t")
			if cut < 0 { rest = ""; break }
			rest = strings.trim_left_space(rest[cut:])
		}
		return art, rest, true
	case "picture":
		if len(f) != 6 || len(f[1]) != 64 { return }
		bg := parse_background(strings.concatenate({"picture fill ", f[1]}, context.temp_allocator)) or_return
		rect := parse_rect_fields(f[2:6]) or_return
		art = {kind = .Shape, shape = {kind = .Picture, rect = rect, image = bg.image, fill = deck.color_transparent(), outline = deck.color_transparent()}}
		return art, "", true
	case:
		// The preset shapes (#53), named as insert_shape names them.
		tokens := deck.SHAPE_GEOMETRY_TOKENS
		for token, g in tokens {
			if g == .None || token != f[0] { continue }
			if len(f) != 5 { return }
			rect := parse_rect_fields(f[1:5]) or_return
			art = {kind = .Shape, shape = deck.with_geometry({kind = .Rectangle, rect = rect, fill = deck.color_scheme(.Accent1),
				outline = deck.color_scheme(.Accent2), outline_width = 12_700}, g)}
			return art, "", true
		}
	}
	return
}

// master_edit checks or (with apply) makes one Slide Master edit.
master_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	obj := deck.locate_master_object(d, u64(target.id))
	if obj.kind == .None { return {err = .Unknown_Object} }
	rev := d.masters[obj.master].revision
	if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
	bad := deck.Commit_Result{err = .Invalid_Position, revision = rev}
	id := u64(target.id)
	owner := obj.kind == .Master || obj.kind == .Layout
	res: deck.Commit_Result
	switch edit {
	case EDIT_ADD_LAYOUT:
		if !owner { return {err = .Unknown_Role, revision = rev} }
		after := obj.kind == .Layout ? deck.Layout_Id(id) : 0
		_, res = deck.add_layout(d, id, strings.trim_space(arg), actor, after, apply)
	case EDIT_INSERT_PLACEHOLDER:
		if !owner { return {err = .Unknown_Role, revision = rev} }
		f := strings.fields(arg, context.temp_allocator)
		if len(f) != 1 && len(f) != 5 { return bad }
		kind: Maybe(deck.Placeholder_Type)
		for name, k in PLACEHOLDER_KIND_NAMES { if name == f[0] { kind = k } }
		k, known := kind.?
		if !known { return bad }
		rect: deck.Box_Rect
		if len(f) == 5 {
			r, rok := parse_rect_fields(f[1:5])
			if !rok { return bad }
			rect = r
		}
		_, res = deck.insert_placeholder(d, id, k, rect, actor, apply)
	case EDIT_INSERT_ART:
		if !owner { return {err = .Unknown_Role, revision = rev} }
		art, text, ok := parse_art(arg)
		if !ok { return bad }
		if art.kind == .Text_Box && len(text) > 0 {
			stored, terr := deck.clone_text(text, context.temp_allocator)
			if terr != .None { return {err = terr, revision = rev} }
			art.box.field.text = stored
		}
		_, res = deck.insert_art(d, id, art, actor, apply = apply)
	case EDIT_APPLY_THEME:
		if !owner { return {err = .Unknown_Role, revision = rev} }
		theme: Maybe(deck.Theme)
		for name, th in THEME_NAMES { if name == strings.trim_space(arg) { theme = th } }
		th, known := theme.?
		if !known { return bad }
		res = deck.apply_master_theme(d, id, th, actor, apply)
	case EDIT_SET_BACKGROUND:
		if !owner { return {err = .Unknown_Role, revision = rev} }
		bg, ok := parse_background(arg)
		if !ok { return bad }
		res = deck.set_master_background(d, id, bg, actor, apply = apply)
	case EDIT_SET_TEXT_STYLE:
		bucket, level, style, ok := parse_text_style(arg)
		if !ok { return bad }
		if obj.kind != .Master && obj.kind != .Placeholder { return {err = .Unknown_Role, revision = rev} }
		res = deck.set_text_style(d, target.id, level, style, actor, apply, bucket)
	case EDIT_RENAME_LAYOUT:
		if obj.kind != .Layout { return {err = .Unknown_Role, revision = rev} }
		res = deck.rename_layout(d, deck.Layout_Id(id), strings.trim_space(arg), actor, apply)
	case EDIT_DUPLICATE_LAYOUT:
		if obj.kind != .Layout { return {err = .Unknown_Role, revision = rev} }
		_, res = deck.duplicate_layout(d, deck.Layout_Id(id), actor, apply)
	case EDIT_DELETE_LAYOUT:
		if obj.kind != .Layout { return {err = .Unknown_Role, revision = rev} }
		to: u64
		if t := strings.trim_space(arg); t != "" {
			read: int
			v, ok := strconv.parse_u64(t, 10, &read)
			if !ok || read != len(t) { return bad }
			to = v
		}
		res = deck.delete_layout(d, deck.Layout_Id(id), actor, deck.Layout_Id(to), apply)
	case EDIT_MOVE_LAYOUT:
		if obj.kind != .Layout { return {err = .Unknown_Role, revision = rev} }
		t := strings.trim_space(arg)
		read: int
		v, ok := strconv.parse_int(t, 10, &read)
		if !ok || read != len(t) { return bad }
		res = deck.move_layout(d, deck.Layout_Id(id), v, actor, apply)
	case EDIT_SHOW_MASTER_SHAPES:
		if obj.kind != .Layout { return {err = .Unknown_Role, revision = rev} }
		show: bool
		switch strings.trim_space(arg) {
		case "true", "1": show = true
		case "false", "0": show = false
		case: return bad
		}
		res = deck.set_layout_show_master_shapes(d, deck.Layout_Id(id), show, actor, apply)
	case EDIT_DELETE:
		if owner { return {err = .Unknown_Role, revision = rev} }
		res = deck.delete_master_object(d, target.id, actor, apply)
	case EDIT_SET_TEXT:
		if obj.kind != .Art { return {err = .Unknown_Role, revision = rev} }
		res = deck.set_art_text(d, target.id, arg, actor, apply)
	case EDIT_SET_FILL, EDIT_SET_OUTLINE:
		if obj.kind != .Art { return {err = .Unknown_Role, revision = rev} }
		cv, ok := parse_color(arg)
		if !ok { return bad }
		fill, outline := deck.color_inherit(), deck.color_inherit()
		if edit == EDIT_SET_FILL { fill = cv } else { outline = cv }
		res = deck.set_art_colors(d, target.id, fill, outline, actor, apply)
	case:
		return {err = .Unknown_Role, revision = rev}
	}
	if res.err == .Unknown_Object && edit != EDIT_DELETE { res.err = .Invalid_Position }
	if res.revision == 0 && res.err == .None { res.revision = d.masters[obj.master].revision }
	return res
}

// master_rect_edit is set_rect on a master or layout placeholder or art object.
master_rect_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, rect: dagda.Rect, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	obj := deck.locate_master_object(d, u64(target.id))
	if obj.kind == .None { return {err = .Unknown_Object} }
	rev := d.masters[obj.master].revision
	if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
	r := box_rect(rect)
	if r == {} { return {err = .Invalid_Position, revision = rev} }
	return deck.set_master_object_rect(d, target.id, r, actor, apply)
}

// master_edits is the Slide Master edit table for the master at index m,
// with the placeholders and art of owner (0 for none). It borrows the
// bridge's table until the next call.
master_edits :: proc(b: ^Bridge, m: int, owner: u64 = 0) -> []dagda.Advertised_Edit {
	n := advertise_master(b.d, b.master_table[:], m, owner)
	return b.master_table[:n]
}

// commit_master_edit commits one advertised Slide Master edit (see
// master_edits) as actor.
commit_master_edit :: proc(b: ^Bridge, m: int, owner: u64, target: dagda.Action_Target, edit: string, arg: dagda.Edit_Argument, actor: deck.Actor) -> Commit_Outcome {
	return commit_declared(b.d, master_edits(b, m, owner), target, edit, arg, actor)
}
