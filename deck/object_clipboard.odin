package deck

import "dagda:dagda"

@(private = "file")
remap_object_fonts :: proc(src_fonts, dst_fonts: ^Font_Table, f: ^Formatting) -> bool {
	for &run in f.runs {
		if run.style.family == 0 || run.style.family == FONT_SCHEME_MAJOR || run.style.family == FONT_SCHEME_MINOR {
			continue
		}
		name := font_name(src_fonts, run.style.family)
		family, ok := intern_font(dst_fonts, name)
		if !ok { return false }
		run.style.family = family
	}
	return true
}

// Serialize selected objects as a self-contained one-slide format v10 document
// (Blank layout) holding only the selected objects in z-order. Selected
// placeholders serialize as Text_Box with resolved rect/size (or Shape.Picture
// for populated picture placeholders), shapes keep Shape_Text, and ASET carries
// referenced images.
copy_objects :: proc(d: ^Deck, slide: Slide_Id, ids_in: []dagda.Object_Id) -> ([]u8, Codec_Error) {
	s := slide_by_id(d, slide)
	if s == nil || len(ids_in) == 0 { return nil, .Corrupt }
	// A selected group copies its objects, and the group with them.
	expanded: [MAX_LAYERS]dagda.Object_Id
	ids := expanded[:expand_groups(s, ids_in, expanded[:])]
	if len(ids) == 0 { return nil, .Corrupt }

	fragment := new(Deck)
	defer free(fragment)
	fragment.count, fragment.order[0] = 1, slide
	fragment.theme, fragment.fonts, fragment.pictures = d.theme, d.fonts, d.pictures
	fragment.slide_width = d.slide_width != 0 ? d.slide_width : SLIDE_WIDTH_EMU
	fragment.slide_height = d.slide_height != 0 ? d.slide_height : SLIDE_HEIGHT_EMU

	// Build a minimal master with a single Blank layout whose IDs do not collide
	// with the slide, notes, or any selected object.
	used_ids, uerr := make(map[u64]bool, len(ids) + 4)
	if uerr != nil { return nil, .Alloc_Failed }
	defer delete(used_ids)
	used_ids[u64(s.id)] = true
	used_ids[u64(s.notes.info.id)] = true
	for id in ids { used_ids[u64(id)] = true }
	for g in s.groups { used_ids[u64(g.id)] = true }

	src_m, _ := slide_master_layout(d, s)
	cursor := MASTER_ID_START
	frag_master: Master
	if src_m != nil {
		frag_master.name = src_m.name
		frag_master.theme_hint = src_m.theme_hint
		frag_master.colors = src_m.colors
		frag_master.color_map = src_m.color_map
		frag_master.major_font = src_m.major_font
		frag_master.minor_font = src_m.minor_font
		frag_master.background = src_m.background.kind == .Solid ? src_m.background : Background{kind = .Solid, color = color_scheme(.Bg1)}
		frag_master.title_style = src_m.title_style
		frag_master.body_style = src_m.body_style
		frag_master.other_style = src_m.other_style
	} else {
		sync_master_theme(&frag_master, d.theme)
		frag_master.background = {kind = .Solid, color = color_scheme(.Bg1)}
	}
	frag_master.id = Master_Id(next_master_id(&cursor, &used_ids))
	blank_layout := Layout{
		id                 = Layout_Id(next_master_id(&cursor, &used_ids)),
		kind               = .Blank,
		show_master_shapes = true,
		background         = {kind = .Inherit},
	}
	blank_layout.name, _ = name_from_string("Blank")
	if _, err := append(&frag_master.layouts, blank_layout); err != nil { return nil, .Alloc_Failed }
	defer delete(frag_master.layouts)
	if _, err := append(&fragment.masters, frag_master); err != nil { return nil, .Alloc_Failed }
	defer delete(fragment.masters)

	dst := &fragment.slides[0]
	dst.id = s.id
	dst.layout = .Blank
	dst.layout_id = blank_layout.id
	dst.show_master_shapes = true
	dst.background = {kind = .Inherit}
	list, list_ok := new_placeholders(context.allocator)
	if !list_ok { return nil, .Alloc_Failed }
	dst.placeholders = list
	defer delete(dst.placeholders)
	set_placeholder_meta(title_ph(dst), {present = false, kind = .Title, index = 0, has_rect = true})
	set_placeholder_meta(body_ph(dst), {present = false, kind = .Body, index = 1, has_rect = true})
	dst.notes = {info = s.notes.info}
	// Dummy non-colliding IDs for omitted title/body so layer helpers stay consistent.
	title_field(dst).info = {id = dagda.Object_Id(next_master_id(&cursor, &used_ids)), role = ROLE_TITLE}
	body_field(dst).info = {id = dagda.Object_Id(next_master_id(&cursor, &used_ids)), role = ROLE_BODY}

	defer delete(dst.layers)
	defer delete(dst.boxes)
	defer delete(dst.shapes)

	is_selected :: proc(ids: []dagda.Object_Id, id: dagda.Object_Id) -> bool {
		for sel in ids {
			if sel == id { return true }
		}
		return false
	}

	objs: [MAX_LAYERS]Wire_Obj
	wire_count := slide_wire_objects(s, &objs)
	for obj in objs[:wire_count] {
		id := obj.id
		if !is_selected(ids, id) { continue }
		switch obj.kind {
		case .Title, .Body, .Extra_PH:
			ph := &s.placeholders[obj.index]
			rect := resolve_placeholder_rect(d, s, ph.kind, ph.index, ph.has_rect, ph.field.rect)
			if ph.kind == .Picture && ph.has_image {
				sh := Shape{
					id      = id,
					kind    = .Picture,
					rect    = rect,
					fill    = color_transparent(),
					outline = color_transparent(),
					image   = ph.image,
					locked  = ph.locked,
					name        = ph.name,
					hidden      = ph.hidden,
					unknown_ext = ph.unknown_ext,
				}
				if _, err := append(&dst.shapes, sh); err != nil { return nil, .Alloc_Failed }
			} else {
				rc := resolve_character(d, s, 0, {}, is_placeholder = true, ph_kind = ph.kind, ph_index = ph.index)
				tb := Text_Box{
					field        = ph.field,
					live         = true,
					default_size = rc.size != 0 ? rc.size : (ph.kind == .Title ? 3600 : 2200),
					body_props   = ph.body_props,
					locked       = ph.locked,
					name         = ph.name,
					hidden       = ph.hidden,
					unknown_ext  = ph.unknown_ext,
				}
				tb.field.rect = rect
				tb.field.info.role = ROLE_TEXT_BOX
				if _, err := append(&dst.boxes, tb); err != nil { return nil, .Alloc_Failed }
			}
		case .Shape:
			if _, err := append(&dst.shapes, s.shapes[obj.index]); err != nil { return nil, .Alloc_Failed }
		case .Box:
			if _, err := append(&dst.boxes, s.boxes[obj.index]); err != nil { return nil, .Alloc_Failed }
		}
		if _, err := append(&dst.layers, id); err != nil { return nil, .Alloc_Failed }
	}
	if len(dst.layers) == 0 { return nil, .Corrupt }
	// The groups every one of whose objects is copied come along.
	defer free_slide_groups(dst)
	copied :: proc(s: ^Slide, ids: []dagda.Object_Id, g: dagda.Object_Id) -> bool {
		leaves: [MAX_LAYERS]dagda.Object_Id
		n := group_leaves(s, g, leaves[:])
		for leaf in leaves[:n] {
			found := false
			for id in ids { if id == leaf { found = true; break } }
			if !found { return false }
		}
		return n > 0
	}
	kept_above :: proc(s: ^Slide, ids: []dagda.Object_Id, id: dagda.Object_Id) -> dagda.Object_Id {
		p := group_of(s, id)
		for _ in 0 ..= len(s.groups) {
			if p == 0 || copied(s, ids, p) { return p }
			p = group_of(s, p)
		}
		return 0
	}
	for g in s.groups {
		if !copied(s, ids, g.id) { continue }
		if _, err := append(&dst.groups, Slide_Group{id = g.id, parent = kept_above(s, ids, g.id), name = g.name, stack = g.stack, frame = g.frame, size = g.size}); err != nil { return nil, .Alloc_Failed }
	}
	if len(dst.groups) > 0 {
		for id in dst.layers {
			if p := kept_above(s, ids, id); p != 0 {
				if _, err := append(&dst.group_links, Group_Link{object = id, group = p, size = stack_child_size(s, id)}); err != nil { return nil, .Alloc_Failed }
			}
		}
	}
	return save(fragment, context.allocator)
}

paste_objects :: proc(d: ^Deck, slide: Slide_Id, data: []u8, actor: Actor, inserted: []dagda.Object_Id) -> (int, Error) {
	if len(data) < FORMAT_HEADER_SIZE { return 0, .Invalid_Position }
	src := new(Deck)
	defer free(src)
	if load(src, data) != .None { return 0, .Invalid_Position }
	defer destroy(src)
	if src.count != 1 { return 0, .Invalid_Position }
	source := slide_by_id(src, src.order[0])
	dest := slide_by_id(d, slide)
	if dest == nil { return 0, .Unknown_Slide }

	n := len(source.shapes) + live_box_count(source)
	if n == 0 || n > len(inserted) || slide_object_count(dest) + n > MAX_SLIDE_OBJECTS || n + layer_count(dest) > MAX_LAYERS {
		return 0, .Deck_Full
	}

	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	handed_off := false
	defer { if !handed_off { free_group(d, g) } }
	if reserve(&g.items, n) != nil || !reserve_shape_ids(d, n) { return 0, .Alloc_Failed }

	table := d.fonts
	occupied := ids_in_use(d)
	id := u64(fresh_shape_id(d))
	shapes := len(dest.shapes)
	slide_w := d.slide_width != 0 ? d.slide_width : SLIDE_WIDTH_EMU
	slide_h := d.slide_height != 0 ? d.slide_height : SLIDE_HEIGHT_EMU
	dx, dy := i64(95_250), i64(95_250)

	for i in 0 ..< layer_count(source) {
		old := layer_id(source, i)
		if old == title_field(source).info.id || old == body_field(source).info.id { continue }
		b := text_box(source, old)
		_, sh, _ := find_shape(src, old)
		if (b == nil || !b.live) && sh == nil { continue }

		for ids_has(&occupied, id) { id += 1 }
		item := Object_Edit{id = dagda.Object_Id(id), kind = .Presence, insert = true, position = layer_count(dest) + len(g.items)}
		id += 1
		if len(g.items) > 0 { item.previous = g.items[len(g.items) - 1].id }

		r: ^Box_Rect
		if b != nil && b.live {
			copy_box, err := clone_box(b, d.allocator)
			if err != .None { return 0, err }
			copy_box.locked = false
			copy_box.field.info = {id = item.id, role = ROLE_TEXT_BOX}
			if !remap_object_fonts(&src.fonts, &table, &copy_box.field.format) {
				free_text_box(copy_box, d.allocator)
				return 0, .Invalid_Text
			}
			remap_format_links(d, &copy_box.field.format)
			item.box, item.is_box = copy_box, true
			item.hash = field_hash(&item.box.field)
			r = &item.box.field.rect
		} else {
			cloned_sh, err := clone_shape(sh^, d.allocator)
			if err != .None { return 0, err }
			cloned_sh.locked = false
			cloned_sh.id = item.id
			if cloned_sh.has_text && !remap_object_fonts(&src.fonts, &table, &cloned_sh.text.format) {
				free_shape(cloned_sh, d.allocator)
				return 0, .Invalid_Text
			}
			if cloned_sh.has_text { remap_format_links(d, &cloned_sh.text.format) }
			item.shape = cloned_sh
			item.shape_position = shapes
			shapes += 1
			r = &item.shape.rect
		}
		dx = min(dx, i64(slide_w) - 1 - i64(r.x))
		dy = min(dy, i64(slide_h) - 1 - i64(r.y))
		append(&g.items, item)
	}
	if len(g.items) != n { return 0, .Invalid_Position }
	// Pasted groups take new IDs and land on the slide itself.
	new_groups := 0
	if len(source.groups) > 0 {
		old_ids, new_ids: [MAX_LAYERS]dagda.Object_Id
		k := 0
		for i in 0 ..< layer_count(source) {
			old := layer_id(source, i)
			if old == title_field(source).info.id || old == body_field(source).info.id { continue }
			if k < len(g.items) { old_ids[k], new_ids[k] = old, g.items[k].id; k += 1 }
		}
		if !reserve_shape_ids(d, n + len(source.groups)) { return 0, .Alloc_Failed }
		t, terr := clone_tree(d, dest, false)
		if terr != .None { return 0, terr }
		if reserve(&t.groups, len(dest.groups) + len(source.groups)) != nil { free_group_tree(t); return 0, .Alloc_Failed }
		group_old, group_new: [MAX_SLIDE_GROUPS]dagda.Object_Id
		for sg in source.groups {
			if new_groups >= MAX_SLIDE_GROUPS || !is_group(source, sg.id) { continue }
			for ids_has(&occupied, id) { id += 1 }
			group_old[new_groups], group_new[new_groups] = sg.id, dagda.Object_Id(id)
			new_groups += 1
			id += 1
		}
		find :: proc(old, new: []dagda.Object_Id, id: dagda.Object_Id) -> dagda.Object_Id {
			for o, i in old { if o == id { return new[i] } }
			return 0
		}
		for sg in source.groups {
			gid := find(group_old[:new_groups], group_new[:new_groups], sg.id)
			if gid == 0 { continue }
			append(&t.groups, Slide_Group{id = gid, parent = find(group_old[:new_groups], group_new[:new_groups], sg.parent), name = sg.name, stack = sg.stack, frame = sg.frame, size = sg.size})
		}
		for link in source.group_links {
			object := find(old_ids[:k], new_ids[:k], link.object)
			group := find(group_old[:new_groups], group_new[:new_groups], link.group)
			if object != 0 && group != 0 { append(&t.links, Group_Link{object = object, group = group, size = link.size}) }
		}
		if _, e := append(&g.items, Object_Edit{kind = .Tree, tree = t, hash = tree_hash(dest, false)}); e != nil { free_group_tree(t); return 0, .Alloc_Failed }
		for i in 0 ..< new_groups { d.shape_ids[u64(group_new[i])] = true }
	}
	for &item, i in g.items {
		if item.kind == .Tree { continue }
		r := item.is_box ? &item.box.field.rect : &item.shape.rect
		r.x, r.y = i32(i64(r.x) + dx), i32(i64(r.y) + dy)
		r^ = clamp_rect_to_slide(r^, slide_w, slide_h)
		item.expected_rect = r^
		inserted[i] = item.id
	}

	// Transfer only new images referenced by pasted shapes.
	d.pictures.allocator = d.allocator
	if reserve(&d.pictures, len(d.pictures) + len(src.pictures)) != nil || !reserve_insert(d) { return 0, .Alloc_Failed }
	if e := group_prepare(d, g); e != .None { return 0, e }
	pic_count := len(d.pictures)
	for pic in src.pictures {
		if picture_by_hash(d, pic.hash) != nil { continue }
		bytes, err := make([]u8, len(pic.bytes), d.allocator)
		if err != nil {
			for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
			resize(&d.pictures, pic_count)
			return 0, .Alloc_Failed
		}
		copy(bytes, pic.bytes)
		append(&d.pictures, Picture{hash = pic.hash, bytes = bytes, validation = pic.validation})
	}
	for item in g.items { if item.id != 0 { d.shape_ids[u64(item.id)] = true } }
	d.fonts, d.shape_cursor = table, id
	handed_off = true
	publish_group(d, g, actor)
	return n, .None
}
