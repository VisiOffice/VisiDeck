package deck

import "dagda:dagda"

@(private = "file")
remap_format_fonts :: proc(src_fonts, dst_fonts: ^Font_Table, f: ^Formatting) -> bool {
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

@(private = "file")
match_destination_layout :: proc(d: ^Deck, src: ^Deck, from: ^Slide) -> (Layout_Id, Slide_Layout) {
	// Decision 3: match by layout_id -> (kind, name) -> kind -> Blank.
	if _, l := find_layout(d, from.layout_id); l != nil {
		return l.id, layout_kind_to_preset(l.kind)
	}
	_, src_l := slide_master_layout(src, from)
	if src_l != nil {
		for &m in d.masters {
			for &l in m.layouts {
				if l.kind == src_l.kind && name_equal(l.name, src_l.name) {
					return l.id, layout_kind_to_preset(l.kind)
				}
			}
		}
		for &m in d.masters {
			for &l in m.layouts {
				if l.kind == src_l.kind {
					return l.id, layout_kind_to_preset(l.kind)
				}
			}
		}
	}
	for &m in d.masters {
		for &l in m.layouts {
			if l.kind == .Blank {
				return l.id, .Blank
			}
		}
	}
	if len(d.masters) > 0 && len(d.masters[0].layouts) > 0 {
		l := &d.masters[0].layouts[0]
		return l.id, layout_kind_to_preset(l.kind)
	}
	return 0, from.layout
}

// Serialize one slide as a self-contained format v10 VisiDeck document carrying
// its master + layout, font table, active header/footer, slide data, objects,
// extra placeholders, layers, and referenced pictures.
copy_slide :: proc(d: ^Deck, slide: Slide_Id, allocator := context.allocator) -> ([]u8, Codec_Error) {
	s := slide_by_id(d, slide)
	if s == nil { return nil, .Corrupt }
	m, l := slide_master_layout(d, s)
	if m == nil || l == nil { return nil, .Corrupt }

	fragment := new(Deck)
	defer free(fragment)
	fragment.count = 1
	fragment.order[0] = slide
	fragment.theme = d.theme
	fragment.fonts = d.fonts
	fragment.footer = d.footer
	fragment.slide_width = d.slide_width != 0 ? d.slide_width : SLIDE_WIDTH_EMU
	fragment.slide_height = d.slide_height != 0 ? d.slide_height : SLIDE_HEIGHT_EMU
	fragment.pictures = d.pictures
	fragment.slides[0] = s^
	fragment.slides[0].layout_id = l.id

	frag_master := m^
	frag_master.layouts = nil
	if _, err := append(&frag_master.layouts, l^); err != nil {
		return nil, .Alloc_Failed
	}
	defer delete(frag_master.layouts)

	if _, err := append(&fragment.masters, frag_master); err != nil {
		return nil, .Alloc_Failed
	}
	defer delete(fragment.masters)

	n, err := saved_size(fragment)
	if err != .None { return nil, err }
	data, alloc_err := make([]u8, n, allocator)
	if alloc_err != nil { return nil, .Alloc_Failed }
	if _, serr := save_into(fragment, data); serr != .None {
		delete(data, allocator)
		return nil, serr
	}
	return data, .None
}

// Validate and insert a serialized single-slide document immediately after
// `after` (or at the end when `after == 0`), matching the destination layout,
// allocating fresh IDs, remapping explicit font families, copying any missing
// picture assets, and recording one undoable slide insertion.
paste_slide :: proc(d: ^Deck, after: Slide_Id, data: []u8, actor: Actor) -> (inserted: Title_Snapshot, err: Error) {
	if d.count >= MAX_SLIDES || d.allocator.procedure == nil {
		return {}, .Deck_Full
	}
	at := d.count
	if after != 0 {
		found := slide_index(d, after)
		if found < 0 {
			return {}, .Unknown_Slide
		}
		at = found + 1
	}
	src := new(Deck)
	defer free(src)
	if load(src, data) != .None {
		return {}, .Invalid_Position
	}
	defer destroy(src)
	if src.count != 1 {
		return {}, .Invalid_Position
	}
	from := slide_by_id(src, src.order[0])
	if from == nil {
		return {}, .Invalid_Position
	}
	if !reserve_insert(d) {
		return {}, .Alloc_Failed
	}

	notes := clone_text(string(from.notes.text), d.allocator) or_return
	table := d.fonts
	notes_format, notes_err := clone_format(from.notes.format, d.allocator)
	if notes_err != .None {
		delete(notes, d.allocator)
		return {}, notes_err
	}
	phs: [dynamic]Slide_Placeholder
	phs.allocator = d.allocator
	shapes: [dynamic]Shape
	shapes.allocator = d.allocator
	cloned_footer: Header_Footer
	extras := Slide{}
	extras.layers.allocator, extras.boxes.allocator = d.allocator, d.allocator
	slide_ext: []u8
	paste_groups: [dynamic]Slide_Group
	paste_links: [dynamic]Group_Link
	pic_count := len(d.pictures)
	ok := false
	defer if !ok {
		delete(paste_groups)
		delete(paste_links)
		for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
		resize(&d.pictures, pic_count)
		delete(slide_ext, d.allocator)
		free_text_boxes(&extras, d.allocator)
		free_header_footer(cloned_footer, d.allocator)
		for prior in shapes { free_shape(prior, d.allocator) }
		delete(shapes)
		for prior in phs { free_slide_placeholder(prior, d.allocator) }
		delete(phs)
		free_format(notes_format)
		delete(notes, d.allocator)
	}
	if !remap_format_fonts(&src.fonts, &table, &notes_format) { return {}, .Invalid_Text }
	if !reserve_shape_ids(d, len(from.shapes) + len(from.boxes) + len(from.placeholders)) ||
	   reserve(&phs, len(from.placeholders)) != nil || reserve(&shapes, len(from.shapes)) != nil {
		return {}, .Alloc_Failed
	}
	for ph in from.placeholders {
		cph := clone_slide_placeholder(ph, d.allocator) or_return
		append(&phs, cph)
		if !remap_format_fonts(&src.fonts, &table, &phs[len(phs)-1].field.format) { return {}, .Invalid_Text }
		remap_format_links(d, &phs[len(phs)-1].field.format)
	}
	if from.has_footer_override {
		cloned_footer = clone_header_footer(from.footer, d.allocator) or_return
	}
	for original in from.shapes {
		cloned_sh := clone_shape(original, d.allocator) or_return
		append(&shapes, cloned_sh)
		if cloned_sh.has_text && !remap_format_fonts(&src.fonts, &table, &shapes[len(shapes)-1].text.format) { return {}, .Invalid_Text }
		if cloned_sh.has_text { remap_format_links(d, &shapes[len(shapes)-1].text.format) }
	}
	if len(from.layers) > 0 {
		box_count := live_box_count(from)
		if reserve(&extras.layers, len(from.layers)) != nil || reserve(&extras.boxes, box_count) != nil {
			return {}, .Alloc_Failed
		}
		for &b in from.boxes {
			if !b.live { continue }
			cloned := clone_box(&b, d.allocator) or_return
			append(&extras.boxes, cloned)
			if !remap_format_fonts(&src.fonts, &table, &extras.boxes[len(extras.boxes)-1].field.format) { return {}, .Invalid_Text }
			remap_format_links(d, &extras.boxes[len(extras.boxes)-1].field.format)
		}
	}

	// Copy any image assets referenced by the pasted slide not already held by the destination deck.
	needed_pics, np_err := make(map[Image_Hash]bool, len(src.pictures))
	if np_err != nil { return {}, .Alloc_Failed }
	defer delete(needed_pics)
	collect_slide_pictures(from, &needed_pics)

	d.pictures.allocator = d.allocator
	if len(needed_pics) > 0 {
		if reserve(&d.pictures, pic_count + len(needed_pics)) != nil { return {}, .Alloc_Failed }
		for pic in src.pictures {
			if !needed_pics[pic.hash] || picture_by_hash(d, pic.hash) != nil { continue }
			bytes, perr := make([]u8, len(pic.bytes), d.allocator)
			if perr != nil { return {}, .Alloc_Failed }
			copy(bytes, pic.bytes)
			append(&d.pictures, Picture{hash = pic.hash, bytes = bytes, validation = pic.validation})
		}
	}
	slide_ext = clone_bytes(from.unknown_ext, d.allocator) or_return
	if !reserve_slide_groups(d, from, &paste_groups, &paste_links) { return {}, .Alloc_Failed }
	ok = true

	// Nothing below can fail.
	dest_layout_id, dest_preset := match_destination_layout(d, src, from)
	d.fonts = table
	slide_id, title_id, body_id, note_id := fresh_ids(d)
	d.revision += 1
	slide := free_slide_slot(d)
	slide^ = {
		id                  = Slide_Id(slide_id),
		layer_revision      = d.revision,
		layout              = dest_preset,
		layout_id           = dest_layout_id,
		hidden              = from.hidden,
		show_master_shapes  = from.show_master_shapes,
		background          = from.background,
		has_footer_override = from.has_footer_override,
		footer              = cloned_footer,
		unknown_ext         = slide_ext,
		placeholders        = phs,
		notes               = {info = {id = dagda.Object_Id(note_id), role = ROLE_NOTES}, revision = d.revision, format = notes_format, text = notes},
	}
	title_field(slide).info.id = dagda.Object_Id(title_id)
	body_field(slide).info.id = dagda.Object_Id(body_id)
	sw, sh_h := slide_dimensions(d)
	slide.shapes = shapes
	for &sh in slide.shapes {
		sh.id = fresh_shape_id(d)
		d.shape_ids[u64(sh.id)] = true
		d.shape_cursor = u64(sh.id) + 1
		sh.revision = d.revision
		sh.rect = clamp_rect_to_slide(sh.rect, sw, sh_h)
	}
	slide.boxes, slide.layers = extras.boxes, extras.layers
	for &b in slide.boxes {
		id := fresh_shape_id(d)
		d.shape_ids[u64(id)] = true
		d.shape_cursor = u64(id) + 1
		b.field.info.id, b.field.revision = id, d.revision
		b.field.rect = clamp_rect_to_slide(b.field.rect, sw, sh_h)
	}
	for &ph, k in slide.placeholders {
		if k >= FIRST_EXTRA_SLOT {
			id := fresh_shape_id(d)
			d.shape_ids[u64(id)] = true
			d.shape_cursor = u64(id) + 1
			ph.field.info.id = id
		}
		ph.field.revision = d.revision
		if !ph.has_rect {
			ph.field.rect = resolve_placeholder_rect(d, slide, ph.kind, ph.index, false, ph.field.rect)
		}
		ph.field.rect = clamp_rect_to_slide(ph.field.rect, sw, sh_h)
	}
	remap_id :: proc(from, to: ^Slide, id: dagda.Object_Id) -> dagda.Object_Id {
		if id == 0 { return 0 }
		for ph, k in from.placeholders {
			if ph.field.info.id == id { return to.placeholders[k].field.info.id }
		}
		for sh, j in from.shapes { if sh.id == id { return to.shapes[j].id } }
		j := 0
		for b in from.boxes {
			if !b.live { continue }
			if b.field.info.id == id { return to.boxes[j].field.info.id }
			j += 1
		}
		return 0
	}
	for id in from.layers {
		append(&slide.layers, remap_id(from, slide, id))
	}
	if len(from.groups) > 0 {
		old_ids, new_ids: [MAX_LAYERS]dagda.Object_Id
		n := layer_count(from)
		for i in 0 ..< n { old_ids[i] = layer_id(from, i); new_ids[i] = remap_id(from, slide, old_ids[i]) }
		copy_slide_groups(d, from, &paste_groups, &paste_links, old_ids[:n], new_ids[:n], d.revision)
	}
	slide.groups, slide.group_links = paste_groups, paste_links
	for i := d.count; i > at; i -= 1 {
		d.order[i] = d.order[i - 1]
	}
	d.order[at] = slide.id
	d.count += 1
	record_insert(d, slide, .Duplicate_Slide, actor)
	inserted = snapshot_of(slide)
	notify(d, Event{kind = .Duplicate_Slide, deck_revision = d.revision, actor = actor, slide = slide.id, title = inserted})
	return inserted, .None
}
