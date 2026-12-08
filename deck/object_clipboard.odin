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
copy_objects :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id) -> ([]u8, Codec_Error) {
	s := slide_by_id(d, slide)
	if s == nil || len(ids) == 0 { return nil, .Corrupt }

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
	dst.title_meta = {present = false, kind = .Title, index = 0, has_rect = true}
	dst.body_meta = {present = false, kind = .Body, index = 1, has_rect = true}
	dst.notes = {info = s.notes.info}
	// Dummy non-colliding IDs for omitted title/body so layer helpers stay consistent.
	dst.title.info = {id = dagda.Object_Id(next_master_id(&cursor, &used_ids)), role = ROLE_TITLE}
	dst.body.info = {id = dagda.Object_Id(next_master_id(&cursor, &used_ids)), role = ROLE_BODY}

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
		case .Title:
			rc := resolve_character(d, s, 0, {}, is_placeholder = true, ph_kind = s.title_meta.kind, ph_index = s.title_meta.index)
			rect := resolve_placeholder_rect(d, s, s.title_meta.kind, s.title_meta.index, s.title_meta.has_rect, s.title.rect)
			tn, _ := name_from_string(string(s.title_name))
			tb := Text_Box{
				field        = s.title,
				live         = true,
				default_size = rc.size != 0 ? rc.size : 3600,
				body_props   = s.title_meta.body_props,
				locked       = s.title_meta.locked,
				name         = tn,
				hidden       = s.title_meta.hidden,
				unknown_ext  = s.title_ext,
			}
			tb.field.rect = rect
			tb.field.info.role = ROLE_TEXT_BOX
			if _, err := append(&dst.boxes, tb); err != nil { return nil, .Alloc_Failed }
		case .Body:
			rc := resolve_character(d, s, 0, {}, is_placeholder = true, ph_kind = s.body_meta.kind, ph_index = s.body_meta.index)
			rect := resolve_placeholder_rect(d, s, s.body_meta.kind, s.body_meta.index, s.body_meta.has_rect, s.body.rect)
			bn, _ := name_from_string(string(s.body_name))
			tb := Text_Box{
				field        = s.body,
				live         = true,
				default_size = rc.size != 0 ? rc.size : 2200,
				body_props   = s.body_meta.body_props,
				locked       = s.body_meta.locked,
				name         = bn,
				hidden       = s.body_meta.hidden,
				unknown_ext  = s.body_ext,
			}
			tb.field.rect = rect
			tb.field.info.role = ROLE_TEXT_BOX
			if _, err := append(&dst.boxes, tb); err != nil { return nil, .Alloc_Failed }
		case .Extra_PH:
			ph := &s.extra_placeholders[obj.index]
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
					default_size = rc.size != 0 ? rc.size : 2200,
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
		if old == source.title.info.id || old == source.body.info.id { continue }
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
	for &item, i in g.items {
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
	for item in g.items { d.shape_ids[u64(item.id)] = true }
	d.fonts, d.shape_cursor = table, id
	handed_off = true
	publish_group(d, g, actor)
	return n, .None
}
