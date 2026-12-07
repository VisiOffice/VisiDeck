package deck

import "dagda:dagda"

// A private clipboard MIME payload has one byte identifying selected
// placeholders, followed by an ordinary, validated one-slide document.
copy_objects :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id) -> ([]u8, Codec_Error) {
	s := slide_by_id(d, slide)
	if s == nil || len(ids) == 0 { return nil, .Corrupt }
	fragment := new(Deck)
	defer free(fragment)
	fragment.count, fragment.order[0] = 1, slide
	fragment.theme, fragment.fonts, fragment.pictures = d.theme, d.fonts, d.pictures
	dst := &fragment.slides[0]
	dst.id, dst.layout = s.id, .Blank
	dst.title, dst.body, dst.notes = s.title, s.body, s.notes
	dst.notes.text, dst.notes.format = nil, {}
	flags: u8
	defer delete(dst.layers)
	defer delete(dst.boxes)
	defer delete(dst.shapes)
	for i in 0..<layer_count(s) {
		id := layer_id(s, i)
		keep := false
		for selected in ids { if selected == id { keep = true; break } }
		if id == s.title.info.id || id == s.body.info.id {
			if keep { flags |= id == s.title.info.id ? 1 : 2 }
		} else if !keep { continue }
		else if b := text_box(s, id); b != nil { if _, err := append(&dst.boxes, b^); err != nil { return nil, .Alloc_Failed } }
		else {
			_, sh, _ := find_shape(d, id)
			if _, err := append(&dst.shapes, sh^); err != nil { return nil, .Alloc_Failed }
		}
		if _, err := append(&dst.layers, id); err != nil { return nil, .Alloc_Failed }
	}
	if flags & 1 == 0 { dst.title.text, dst.title.format = nil, {} }
	if flags & 2 == 0 { dst.body.text, dst.body.format = nil, {} }
	n, err := saved_size(fragment)
	if err != .None { return nil, err }
	data, e := make([]u8, n + 1)
	if e != nil { return nil, .Alloc_Failed }
	data[0] = flags
	if _, err := save_into(fragment, data[1:]); err != .None { delete(data); return nil, err }
	return data, .None
}

paste_objects :: proc(d: ^Deck, slide: Slide_Id, data: []u8, actor: Actor, inserted: []dagda.Object_Id) -> (int, Error) {
	if len(data) < 2 || data[0] > 3 { return 0, .Invalid_Position }
	src := new(Deck)
	defer free(src)
	if load(src, data[1:]) != .None { return 0, .Invalid_Position }
	defer destroy(src)
	if src.count != 1 { return 0, .Invalid_Position }
	source := slide_by_id(src, src.order[0])
	dest := slide_by_id(d, slide)
	if dest == nil { return 0, .Unknown_Slide }
	n := layer_count(source) - 2 + int(data[0] & 1) + int((data[0] >> 1) & 1)
	if n == 0 || n > len(inserted) || n + layer_count(dest) > MAX_LAYERS { return 0, .Deck_Full }
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	handed_off := false
	defer { if !handed_off { free_group(d, g) } }
	if reserve(&g.items, n) != nil || !reserve_shape_ids(d, n) { return 0, .Alloc_Failed }
	table := d.fonts
	occupied := ids_in_use(d)
	id := u64(fresh_shape_id(d))
	shapes := len(dest.shapes)
	dx, dy := i64(95_250), i64(95_250)
	for i in 0..<layer_count(source) {
		old := layer_id(source, i)
		if old == source.title.info.id && data[0] & 1 == 0 || old == source.body.info.id && data[0] & 2 == 0 { continue }
		for ids_has(&occupied, id) { id += 1 }
		item := Object_Edit{id = dagda.Object_Id(id), kind = .Presence, insert = true, position = layer_count(dest) + len(g.items)}
		id += 1
		if len(g.items) > 0 { item.previous = g.items[len(g.items) - 1].id }
		_, f := field_by_id(src, old)
		r: ^Box_Rect
		if f != nil {
			b := Text_Box{field = f^, live = true, default_points = old == source.title.info.id ? 36 : 22}
			if original := text_box(source, old); original != nil { b.default_points = original.default_points }
			copy_box, err := clone_box(&b, d.allocator)
			if err != .None { return 0, err }
			item.box, item.is_box = copy_box, true
			item.box.field.info = {id = item.id, role = ROLE_TEXT_BOX}
			for &run in item.box.field.format.runs {
				name := font_name(&src.fonts, run.style.family)
				family, ok := intern_font(&table, name)
				if !ok { free_format(item.box.field.format); delete(item.box.field.text, d.allocator); return 0, .Invalid_Text }
				run.style.family = family
			}
			item.hash = field_hash(&item.box.field)
			r = &item.box.field.rect
		} else {
			_, sh, _ := find_shape(src, old)
			item.shape = sh^
			item.shape.id, item.shape_position = item.id, shapes
			shapes += 1
			r = &item.shape.rect
		}
		dx = min(dx, SLIDE_WIDTH_EMU - 1 - i64(r.x))
		dy = min(dy, SLIDE_HEIGHT_EMU - 1 - i64(r.y))
		append(&g.items, item)
	}
	for &item, i in g.items {
		r := item.is_box ? &item.box.field.rect : &item.shape.rect
		r.x, r.y = i32(i64(r.x) + dx), i32(i64(r.y) + dy)
		item.expected_rect = r^
		inserted[i] = item.id
	}
	// Transfer only new images. The loaded fragment still owns its other bytes.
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
		append(&d.pictures, Picture{hash=pic.hash, bytes=bytes, validation=pic.validation})
	}
	for item in g.items { d.shape_ids[u64(item.id)] = true }
	d.fonts, d.shape_cursor = table, id
	handed_off = true
	publish_group(d, g, actor)
	return n, .None
}
