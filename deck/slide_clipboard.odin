package deck

import "dagda:dagda"

// Serialize one slide as a self-contained format v9 VisiDeck document carrying
// its text, formatting, font table, layout, notes, objects, layers, and
// referenced pictures.
copy_slide :: proc(d: ^Deck, slide: Slide_Id, allocator := context.allocator) -> ([]u8, Codec_Error) {
	s := slide_by_id(d, slide)
	if s == nil { return nil, .Corrupt }
	fragment := new(Deck)
	defer free(fragment)
	fragment.count = 1
	fragment.order[0] = slide
	fragment.theme = d.theme
	fragment.fonts = d.fonts
	fragment.pictures = d.pictures
	fragment.slides[0] = s^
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
// `after` (or at the end when `after == 0`), allocating fresh IDs, remapping
// explicit font families, copying any missing picture assets, and recording one
// undoable slide insertion.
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
	remap_runs :: proc(src_fonts, dst_fonts: ^Font_Table, f: ^Formatting) -> bool {
		for &run in f.runs {
			name := font_name(src_fonts, run.style.family)
			family, ok := intern_font(dst_fonts, name)
			if !ok { return false }
			run.style.family = family
		}
		return true
	}

	formats: [3]Formatting
	for field, i in ([3]Field{from.title, from.body, from.notes}) {
		f, fe := clone_format(field.format, d.allocator)
		if fe != .None || !remap_runs(&src.fonts, &table, &f) {
			if fe == .None { free_format(f) }
			for prior in formats[:i] { free_format(prior) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, fe != .None ? fe : .Invalid_Text
		}
		formats[i] = f
	}

	shapes: [dynamic]Shape
	if len(from.shapes) != 0 {
		shapes.allocator = d.allocator
		if !reserve_shape_ids(d, len(from.shapes)) || reserve(&shapes, len(from.shapes)) != nil {
			for f in formats { free_format(f) }
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
	}

	extras := Slide{}
	if len(from.layers) > 0 {
		extras.layers.allocator, extras.boxes.allocator = d.allocator, d.allocator
		box_count := len(from.layers) - 2 - len(from.shapes)
		ok := reserve_shape_ids(d, len(from.shapes) + box_count) &&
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
			if !remap_runs(&src.fonts, &table, &cloned.field.format) {
				free_format(cloned.field.format)
				delete(cloned.field.text, d.allocator)
				ok = false
				fail_err = .Invalid_Text
				break
			}
			append(&extras.boxes, cloned)
		}
		if !ok {
			free_text_boxes(&extras, d.allocator)
			for f in formats { free_format(f) }
			delete(shapes)
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, fail_err
		}
	}

	// Copy any image assets not already held by the destination deck.
	d.pictures.allocator = d.allocator
	pic_count := len(d.pictures)
	if len(src.pictures) > 0 {
		if reserve(&d.pictures, pic_count + len(src.pictures)) != nil {
			free_text_boxes(&extras, d.allocator)
			for f in formats { free_format(f) }
			delete(shapes)
			delete(title, d.allocator)
			delete(body, d.allocator)
			delete(notes, d.allocator)
			return {}, .Alloc_Failed
		}
		for pic in src.pictures {
			if picture_by_hash(d, pic.hash) != nil { continue }
			bytes, perr := make([]u8, len(pic.bytes), d.allocator)
			if perr != nil {
				for extra in d.pictures[pic_count:] { delete(extra.bytes, d.allocator) }
				resize(&d.pictures, pic_count)
				free_text_boxes(&extras, d.allocator)
				for f in formats { free_format(f) }
				delete(shapes)
				delete(title, d.allocator)
				delete(body, d.allocator)
				delete(notes, d.allocator)
				return {}, .Alloc_Failed
			}
			copy(bytes, pic.bytes)
			append(&d.pictures, Picture{hash = pic.hash, bytes = bytes, validation = pic.validation})
		}
	}

	// Nothing below can fail.
	d.fonts = table
	slide_id, title_id, body_id, note_id := fresh_ids(d)
	d.revision += 1
	slide := free_slide_slot(d)
	slide^ = {
		id             = Slide_Id(slide_id),
		layer_revision = d.revision,
		layout         = from.layout,
		title          = {info = {id = dagda.Object_Id(title_id), role = ROLE_TITLE}, revision = d.revision, format = formats[0], text = title, rect = from.title.rect},
		body           = {info = {id = dagda.Object_Id(body_id), role = ROLE_BODY}, revision = d.revision, format = formats[1], text = body, rect = from.body.rect},
		notes          = {info = {id = dagda.Object_Id(note_id), role = ROLE_NOTES}, revision = d.revision, format = formats[2], text = notes},
	}
	slide.shapes = shapes
	for original in from.shapes {
		next := original
		next.id = fresh_shape_id(d)
		d.shape_ids[u64(next.id)] = true
		d.shape_cursor = u64(next.id) + 1
		next.revision = d.revision
		append(&slide.shapes, next)
	}
	slide.boxes, slide.layers = extras.boxes, extras.layers
	for &b in slide.boxes {
		id := fresh_shape_id(d)
		d.shape_ids[u64(id)] = true
		d.shape_cursor = u64(id) + 1
		b.field.info.id, b.field.revision = id, d.revision
	}
	for id in from.layers {
		next: dagda.Object_Id
		switch id {
		case from.title.info.id: next = slide.title.info.id
		case from.body.info.id:  next = slide.body.info.id
		case:
			for sh, j in from.shapes {
				if sh.id == id { next = slide.shapes[j].id; break }
			}
			if next == 0 {
				j := 0
				for b in from.boxes {
					if !b.live { continue }
					if b.field.info.id == id { next = slide.boxes[j].field.info.id; break }
					j += 1
				}
			}
		}
		append(&slide.layers, next)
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
