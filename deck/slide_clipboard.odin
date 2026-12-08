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

	title := clone_text(string(from.title.text), d.allocator) or_return
	body, body_err := clone_text(string(from.body.text), d.allocator)
	if body_err != .None {
		delete(title, d.allocator)
		return {}, body_err
	}
	notes, notes_err := clone_text(string(from.notes.text), d.allocator)
	if notes_err != .None {
		delete(title, d.allocator)
		delete(body, d.allocator)
		return {}, notes_err
	}

	table := d.fonts
	formats: [3]Formatting
	for field, i in ([3]Field{from.title, from.body, from.notes}) {
		f, fe := clone_format(field.format, d.allocator)
		if fe != .None || !remap_format_fonts(&src.fonts, &table, &f) {
			if fe == .None { free_format(f) }
			for prior in formats[:i] { free_format(prior) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, fe != .None ? fe : .Invalid_Text
		}
		formats[i] = f
	}

	cloned_footer: Header_Footer
	if from.has_footer_override {
		ferr: Error
		cloned_footer, ferr = clone_header_footer(from.footer, d.allocator)
		if ferr != .None {
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, ferr
		}
	}

	shapes: [dynamic]Shape
	if len(from.shapes) != 0 {
		shapes.allocator = d.allocator
		if !reserve_shape_ids(d, len(from.shapes)) || reserve(&shapes, len(from.shapes)) != nil {
			free_header_footer(cloned_footer, d.allocator)
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
		for original in from.shapes {
			cloned_sh, sh_err := clone_shape(original, d.allocator)
			if sh_err != .None || (cloned_sh.has_text && !remap_format_fonts(&src.fonts, &table, &cloned_sh.text.format)) {
				if sh_err == .None { free_shape(cloned_sh, d.allocator) }
				for prior in shapes { free_shape(prior, d.allocator) }
				delete(shapes)
				free_header_footer(cloned_footer, d.allocator)
				for f in formats { free_format(f) }
				delete(title, d.allocator)
				delete(body, d.allocator)
				delete(notes, d.allocator)
				return {}, sh_err != .None ? sh_err : .Invalid_Text
			}
			append(&shapes, cloned_sh)
		}
	}

	extra_phs: [dynamic]Slide_Placeholder
	if len(from.extra_placeholders) > 0 {
		extra_phs.allocator = d.allocator
		if !reserve_shape_ids(d, len(from.shapes) + len(from.extra_placeholders)) || reserve(&extra_phs, len(from.extra_placeholders)) != nil {
			for prior in shapes { free_shape(prior, d.allocator) }
			delete(shapes)
			free_header_footer(cloned_footer, d.allocator)
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
		for ph in from.extra_placeholders {
			cph, ph_err := clone_slide_placeholder(ph, d.allocator)
			if ph_err != .None || !remap_format_fonts(&src.fonts, &table, &cph.field.format) {
				if ph_err == .None { free_slide_placeholder(cph, d.allocator) }
				for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
				delete(extra_phs)
				for prior in shapes { free_shape(prior, d.allocator) }
				delete(shapes)
				free_header_footer(cloned_footer, d.allocator)
				for f in formats { free_format(f) }
				delete(title, d.allocator)
				delete(body, d.allocator)
				delete(notes, d.allocator)
				return {}, ph_err != .None ? ph_err : .Invalid_Text
			}
			append(&extra_phs, cph)
		}
	}

	extras := Slide{}
	if len(from.layers) > 0 {
		extras.layers.allocator, extras.boxes.allocator = d.allocator, d.allocator
		box_count := live_box_count(from)
		ok := reserve_shape_ids(d, len(from.shapes) + box_count + len(from.extra_placeholders)) &&
		      reserve(&extras.layers, len(from.layers)) == nil &&
		      reserve(&extras.boxes, box_count) == nil
		fail_err := Error.Alloc_Failed
		for &b in from.boxes {
			if !ok || !b.live { continue }
			cloned, ce := clone_box(&b, d.allocator)
			if ce != .None {
				ok = false
				fail_err = ce
				break
			}
			if !remap_format_fonts(&src.fonts, &table, &cloned.field.format) {
				free_text_box(cloned, d.allocator)
				ok = false
				fail_err = .Invalid_Text
				break
			}
			append(&extras.boxes, cloned)
		}
		if !ok {
			free_text_boxes(&extras, d.allocator)
			for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
			delete(extra_phs)
			for prior in shapes { free_shape(prior, d.allocator) }
			delete(shapes)
			free_header_footer(cloned_footer, d.allocator)
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, fail_err
		}
	}

	// Copy any image assets referenced by the pasted slide not already held by the destination deck.
	needed_pics, np_err := make(map[Image_Hash]bool, len(src.pictures))
	if np_err != nil {
		free_text_boxes(&extras, d.allocator)
		for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
		delete(extra_phs)
		for prior in shapes { free_shape(prior, d.allocator) }
		delete(shapes)
		free_header_footer(cloned_footer, d.allocator)
		for f in formats { free_format(f) }
		delete(title, d.allocator)
		delete(body, d.allocator)
		delete(notes, d.allocator)
		return {}, .Alloc_Failed
	}
	defer delete(needed_pics)
	collect_slide_pictures(from, &needed_pics)

	d.pictures.allocator = d.allocator
	pic_count := len(d.pictures)
	if len(needed_pics) > 0 {
		if reserve(&d.pictures, pic_count + len(needed_pics)) != nil {
			free_text_boxes(&extras, d.allocator)
			for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
			delete(extra_phs)
			for prior in shapes { free_shape(prior, d.allocator) }
			delete(shapes)
			free_header_footer(cloned_footer, d.allocator)
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
		for pic in src.pictures {
			if !needed_pics[pic.hash] || picture_by_hash(d, pic.hash) != nil { continue }
			bytes, perr := make([]u8, len(pic.bytes), d.allocator)
			if perr != nil {
				for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
				resize(&d.pictures, pic_count)
				free_text_boxes(&extras, d.allocator)
				for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
				delete(extra_phs)
				for prior in shapes { free_shape(prior, d.allocator) }
				delete(shapes)
				free_header_footer(cloned_footer, d.allocator)
				for f in formats { free_format(f) }
				delete(title, d.allocator)
				delete(body, d.allocator)
				delete(notes, d.allocator)
				return {}, .Alloc_Failed
			}
			copy(bytes, pic.bytes)
			append(&d.pictures, Picture{hash = pic.hash, bytes = bytes, validation = pic.validation})
		}
	}

	title_name: []u8
	body_name: []u8
	if len(from.title_name) > 0 {
		tn, terr := clone_text(string(from.title_name), d.allocator)
		if terr != .None {
			for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
			resize(&d.pictures, pic_count)
			free_text_boxes(&extras, d.allocator)
			for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
			delete(extra_phs)
			for prior in shapes { free_shape(prior, d.allocator) }
			delete(shapes)
			free_header_footer(cloned_footer, d.allocator)
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
		title_name = tn
	}
	if len(from.body_name) > 0 {
		bn, berr := clone_text(string(from.body_name), d.allocator)
		if berr != .None {
			delete(title_name, d.allocator)
			for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
			resize(&d.pictures, pic_count)
			free_text_boxes(&extras, d.allocator)
			for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
			delete(extra_phs)
			for prior in shapes { free_shape(prior, d.allocator) }
			delete(shapes)
			free_header_footer(cloned_footer, d.allocator)
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
		body_name = bn
	}

	slide_ext, slide_ext_err := clone_bytes(from.unknown_ext, d.allocator)
	title_ext, title_ext_err := clone_bytes(from.title_ext, d.allocator)
	body_ext, body_ext_err := clone_bytes(from.body_ext, d.allocator)
	if slide_ext_err != .None || title_ext_err != .None || body_ext_err != .None {
		delete(slide_ext, d.allocator)
		delete(title_ext, d.allocator)
		delete(body_ext, d.allocator)
		delete(title_name, d.allocator)
		delete(body_name, d.allocator)
		for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
		resize(&d.pictures, pic_count)
		free_text_boxes(&extras, d.allocator)
		for prior in extra_phs { free_slide_placeholder(prior, d.allocator) }
		delete(extra_phs)
		for prior in shapes { free_shape(prior, d.allocator) }
		delete(shapes)
		free_header_footer(cloned_footer, d.allocator)
		for f in formats { free_format(f) }
		delete(title, d.allocator)
		delete(body, d.allocator)
		delete(notes, d.allocator)
		return {}, .Alloc_Failed
	}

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
		title_meta          = from.title_meta,
		body_meta           = from.body_meta,
		title_name          = title_name,
		body_name           = body_name,
		unknown_ext         = slide_ext,
		title_ext           = title_ext,
		body_ext            = body_ext,
		extra_placeholders  = extra_phs,
		title               = {info = {id = dagda.Object_Id(title_id), role = ROLE_TITLE}, revision = d.revision, format = formats[0], text = title, rect = from.title.rect},
		body                = {info = {id = dagda.Object_Id(body_id), role = ROLE_BODY}, revision = d.revision, format = formats[1], text = body, rect = from.body.rect},
		notes               = {info = {id = dagda.Object_Id(note_id), role = ROLE_NOTES}, revision = d.revision, format = formats[2], text = notes},
	}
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
	if !slide.title_meta.has_rect {
		slide.title.rect = resolve_placeholder_rect(d, slide, slide.title_meta.kind, slide.title_meta.index, false, slide.title.rect)
	}
	slide.title.rect = clamp_rect_to_slide(slide.title.rect, sw, sh_h)
	if !slide.body_meta.has_rect {
		slide.body.rect = resolve_placeholder_rect(d, slide, slide.body_meta.kind, slide.body_meta.index, false, slide.body.rect)
	}
	slide.body.rect = clamp_rect_to_slide(slide.body.rect, sw, sh_h)
	for &ph in slide.extra_placeholders {
		id := fresh_shape_id(d)
		d.shape_ids[u64(id)] = true
		d.shape_cursor = u64(id) + 1
		ph.field.info.id, ph.field.revision = id, d.revision
		if !ph.has_rect {
			ph.field.rect = resolve_placeholder_rect(d, slide, ph.kind, ph.index, false, ph.field.rect)
		}
		ph.field.rect = clamp_rect_to_slide(ph.field.rect, sw, sh_h)
	}
	remap_id :: proc(from, to: ^Slide, id: dagda.Object_Id) -> dagda.Object_Id {
		if id == 0 { return 0 }
		if id == from.title.info.id { return to.title.info.id }
		if id == from.body.info.id { return to.body.info.id }
		for sh, j in from.shapes { if sh.id == id { return to.shapes[j].id } }
		j := 0
		for b in from.boxes {
			if !b.live { continue }
			if b.field.info.id == id { return to.boxes[j].field.info.id }
			j += 1
		}
		for ph, k in from.extra_placeholders {
			if ph.field.info.id == id { return to.extra_placeholders[k].field.info.id }
		}
		return 0
	}
	for &ph in slide.extra_placeholders {
		ph.layer_anchor = remap_id(from, slide, ph.layer_anchor)
	}
	for id in from.layers {
		append(&slide.layers, remap_id(from, slide, id))
	}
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
