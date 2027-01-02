package deck

import "dagda:dagda"

// Payloads move between the document and history. Geometry and text changes
// check only the properties they replace. A removal checks the whole object.
Object_Edit :: struct {
	id: dagda.Object_Id,
	kind: enum {Geometry, Format, Clear, Presence, Paint, Shape, Lock, Valign, Name, Hidden, Tree, Transform},
	rect, expected_rect: Box_Rect,
	has_rect: bool,
	format: Formatting,
	text: []u8,
	hash: u64,
	shape, expected_shape: Shape,
	box: Text_Box,
	is_box, insert: bool,
	locked: bool, // .Lock: the state the next swap installs
	valign: Text_V_Align, // .Valign: the stored value the next swap installs
	name: Name_Text, // .Name: the name the next swap installs
	hidden: bool, // .Hidden: the state the next swap installs
	tree: Group_Tree, // .Tree: the slide's groups (and layers) the next swap installs
	// .Transform: a text box's transform and rect the next swap installs,
	// and the ones it expects (transform.odin).
	transform, expected_transform: Object_Transform,
	position, shape_position: int,
	previous, next: dagda.Object_Id,
	shape_previous, shape_next: dagda.Object_Id,
	prior_revision: dagda.Revision,
}
// adapt marks a slide size change's geometry (slide_size.odin): it moves
// locked objects too, as the slide they are locked to changes shape.
Object_Group :: struct {slide: Slide_Id, items: [dynamic]Object_Edit, adapt: bool}

free_group :: proc(d: ^Deck, group: Object_Group) {
	for item in group.items {
		free_format(item.format)
		delete(item.text, d.allocator)
		free_text_box(item.box, d.allocator)
		free_shape(item.shape, d.allocator)
		free_shape(item.expected_shape, d.allocator)
		free_group_tree(item.tree)
	}
	delete(group.items)
}

group_geometry :: proc(d: ^Deck, slide: Slide_Id, targets_in: []dagda.Action_Target, rects_in: []Box_Rect, actor: Actor) -> Commit_Result {
	if len(targets_in) != len(rects_in) { return {err = .Invalid_Position} }
	// A group's target moves or scales every object in it.
	targets, rects := targets_in, rects_in
	expanded_targets: [MAX_LAYERS]dagda.Action_Target
	expanded_rects: [MAX_LAYERS]Box_Rect
	if s := slide_by_id(d, slide); s != nil && len(s.groups) > 0 {
		n := 0
		for t, i in targets_in {
			if group_by_id(s, t.id) == nil {
				if n >= MAX_LAYERS { return {err = .Invalid_Position} }
				expanded_targets[n], expanded_rects[n] = t, rects_in[i]
				n += 1
				continue
			}
			if check := check_group_rect(d, t, rects_in[i]); check.err != .None { return check }
			k, err := group_member_rects(d, s, t.id, rects_in[i], expanded_targets[n:], expanded_rects[n:])
			if err != .None { return {err = err} }
			n += k
		}
		targets, rects = expanded_targets[:n], expanded_rects[:n]
	}
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	for t, i in targets {
		check := check_box_rect(d, t, rects[i])
		if check.err != .None { free_group(d, g); return check }
		owner, _ := object_revision(d, t.id)
		if owner == nil || owner.id != slide { free_group(d, g); return {err = .Unknown_Object} }
		item := Object_Edit{id = t.id, rect = rects[i], has_rect = true}
		if _, f := field_by_id(d, t.id); f != nil { item.expected_rect = f.rect }
		else { _, sh, _ := find_shape(d, t.id); item.expected_rect = sh.rect }
		if item.rect == item.expected_rect { continue }
		if _, e := append(&g.items, item); e != nil { free_group(d, g); return {err = .Alloc_Failed} }
	}
	// A stack moved or resized takes its frame along (#86).
	if s := slide_by_id(d, slide); s != nil && len(s.groups) > 0 {
		frames, needed, err := stack_frame_item(d, s, targets_in, rects_in)
		if err != .None { free_group(d, g); return {err = err} }
		if needed {
			if _, e := append(&g.items, frames); e != nil { free_group_tree(frames.tree); free_group(d, g); return {err = .Alloc_Failed} }
		}
	}
	return commit_group(d, g, actor)
}

group_format :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id, op: Format_Edit, actor: Actor) -> Commit_Result {
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	if !valid_character(op.value, d.fonts.count, require_mask = false) { return {err = .Invalid_Position} }
	for id in ids {
		owner, f := text_field_by_id(d, id)
		if f == nil { continue }
		if owner.id != slide { free_group(d, g); return {err = .Unknown_Object} }
		edit := op
		edit.start, edit.end = 0, len(f.text)
		format, changed, err := updated_format(d, f, edit)
		if err != .None { free_group(d, g); return {err = err} }
		if !changed { continue }
		if _, e := append(&g.items, Object_Edit{id = id, kind = .Format, hash = field_hash(f), format = format}); e != nil {
			free_format(format); free_group(d, g); return {err = .Alloc_Failed}
		}
	}
	return commit_group(d, g, actor)
}

group_delete :: proc(d: ^Deck, slide: Slide_Id, ids_in: []dagda.Object_Id, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	// Deleting a group deletes its objects; the group goes with them.
	ids := ids_in
	expanded: [MAX_LAYERS]dagda.Object_Id
	if len(s.groups) > 0 { ids = expanded[:expand_groups(s, ids_in, expanded[:])] }
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	// Store stacking order so adjacent deleted objects can be reinserted in order.
	for i in 0..<layer_count(s) {
		id := layer_id(s, i)
		selected := false
		for target in ids { if target == id { selected = true; break } }
		if !selected { continue }
		if object_locked(d, id) { free_group(d, g); return {err = .Object_Locked} }
		item := Object_Edit{id = id, kind = .Presence, position = i}
		if i > 0 { item.previous = layer_id(s, i - 1) }
		if i + 1 < layer_count(s) { item.next = layer_id(s, i + 1) }
		_, f := field_by_id(d, id)
		if f != nil {
			item.hash, item.expected_rect = field_hash(f), f.rect
			if b := text_box(s, id); b != nil { item.is_box = true; item.box.default_size = b.default_size }
			else {
				if len(f.text) == 0 { continue }
				item.kind = .Clear
			}
		} else {
			_, sh, position := find_shape(d, id)
			cloned_sh, cerr := clone_shape(sh^, d.allocator)
			if cerr != .None { free_group(d, g); return {err = cerr} }
			item.shape, item.shape_position = cloned_sh, position
			if position > 0 { item.shape_previous = s.shapes[position - 1].id }
			if position + 1 < len(s.shapes) { item.shape_next = s.shapes[position + 1].id }
		}
		if _, e := append(&g.items, item); e != nil { free_shape(item.shape, d.allocator); free_group(d, g); return {err = .Alloc_Failed} }
	}
	if len(s.groups) > 0 && len(g.items) > 0 {
		removed: [MAX_LAYERS]dagda.Object_Id
		rn := 0
		for item in g.items { if item.kind == .Presence { removed[rn] = item.id; rn += 1 } }
		prune, needed, err := prune_tree_item(d, s, removed[:rn])
		if err != .None { free_group(d, g); return {err = err} }
		if needed {
			if _, e := append(&g.items, prune); e != nil { free_group_tree(prune.tree); free_group(d, g); return {err = .Alloc_Failed} }
		}
	}
	return commit_group(d, g, actor)
}

group_prepare :: proc(d: ^Deck, g: Object_Group) -> Error {
	if g.slide == 0 {
		for item, i in g.items {
			for earlier in g.items[:i] { if earlier.id == item.id { return .Invalid_Position } }
			if item.kind != .Paint { return .Invalid_Position }
			owner, f := text_field_by_id(d, item.id)
			if owner == nil || f == nil { return .Unknown_Object }
			if field_hash(f) != item.hash { return .Stale_Revision }
		}
		return .None
	}
	s := slide_by_id(d, g.slide)
	if s == nil { return .Unknown_Slide }
	add, shapes, boxes := 0, 0, 0
	structural := false
	for &item, i in g.items {
		if item.kind == .Tree {
			if err := tree_prepare(s, &item); err != .None { return err }
			continue
		}
		for earlier in g.items[: i] { if earlier.id == item.id { return .Invalid_Position } }
		at := layer_index(s, item.id)
		if item.kind == .Presence {
			structural = true
			if item.insert {
				if at >= 0 { return .Stale_Revision }
				add += 1
				if item.is_box { boxes += 1 } else { shapes += 1 }
				continue
			}
		}
		if at < 0 { return .Unknown_Object }
		_, f := field_by_id(d, item.id)
		_, sh, _ := find_shape(d, item.id)
		switch item.kind {
		case .Geometry:
			if (f != nil ? f.rect : sh.rect) != item.expected_rect { return .Stale_Revision }
			if object_locked(d, item.id) && !g.adapt { return .Object_Locked }
		case .Lock:
			_, flag := lock_flag(d, item.id)
			if flag == nil { return .Unknown_Object }
			if flag^ == item.locked { return .Stale_Revision }
		case .Valign:
			stored, _ := stored_text_valign(s, item.id)
			if stored == nil { return .Unknown_Object }
			if stored^ == item.valign { return .Stale_Revision }
		case .Name:
			name, _ := object_meta(s, item.id)
			if name == nil { return .Unknown_Object }
			if name_equal(name^, item.name) { return .Stale_Revision }
		case .Hidden:
			_, flag := object_meta(s, item.id)
			if flag == nil { return .Unknown_Object }
			if flag^ == item.hidden { return .Stale_Revision }
		case .Tree:
		case .Transform:
			b := text_box(s, item.id)
			if b == nil || !b.live { return .Unknown_Object }
			if b.transform != item.expected_transform || b.field.rect != item.expected_rect { return .Stale_Revision }
			if b.locked { return .Object_Locked }
		case .Format, .Clear, .Paint:
			if f == nil && sh != nil { f = shape_text_field(sh) }
			if f == nil || field_hash(f) != item.hash { return .Stale_Revision }
			if item.kind == .Paint && len(item.text) > 0 {
				ph := placeholder_of_field(s, f)
				activating := ph != nil && !ph.present && len(f.text) == 0
				if activating && slide_placeholder_count(s) >= MAX_PLACEHOLDERS { return .Deck_Full }
			}
		case .Shape:
			if sh == nil { return .Unknown_Object }
			if !shape_equal(item.expected_shape, sh^, ignore_revision = true) { return .Stale_Revision }
		case .Presence:
			if object_locked(d, item.id) { return .Object_Locked }
			if item.is_box {
				b := text_box(s, item.id)
				if b == nil || b.default_size != item.box.default_size || b.field.rect != item.expected_rect || field_hash(&b.field) != item.hash { return .Stale_Revision }
			} else {
				if sh == nil { return .Unknown_Object }
				if !shape_equal(item.shape, sh^, ignore_revision = true) { return .Stale_Revision }
			}
		}
	}
	if !structural { return .None }
	if slide_object_count(s) + shapes + boxes > MAX_SLIDE_OBJECTS || layer_count(s) + add > MAX_LAYERS { return .Deck_Full }
	s.shapes.allocator, s.boxes.allocator = d.allocator, d.allocator
	if reserve(&s.shapes, len(s.shapes) + shapes) != nil || reserve(&s.boxes, len(s.boxes) + boxes) != nil || !prepare_layers(s, d.allocator, add) { return .Alloc_Failed }
	return .None
}

swap_group :: proc(d: ^Deck, g: Object_Group, kind: Change_Kind) {
	s := slide_by_id(d, g.slide)
	d.revision += 1
	for &item in g.items {
		if item.kind == .Tree {
			swap_tree(d, s, &item)
			continue
		}
		_, f := field_by_id(d, item.id)
		_, sh, shape_at := find_shape(d, item.id)
		rect: ^Box_Rect
		revision: ^dagda.Revision
		if f != nil { rect, revision = &f.rect, &f.revision }
		else if sh != nil { rect, revision = &sh.rect, &sh.revision }
		if revision != nil {
			prior := revision^
			if kind != .Commit {
				rebase_history(d, item.id, item.prior_revision, d.revision)
				rebase_history(d, item.id, prior, d.revision)
			}
			item.prior_revision = prior
			revision^ = d.revision
		}
		switch item.kind {
		case .Geometry:
			rect^, item.rect = item.rect, rect^
			item.expected_rect = rect^
			if ph := placeholder_by_id(s, item.id); ph != nil { ph.has_rect, item.has_rect = item.has_rect, ph.has_rect }
		case .Format, .Clear, .Paint:
			tf := f
			if tf == nil {
				// Shape text keeps its record once it has one (see shape_text_used).
				tf = shape_text_field(sh)
				sh.has_text = true
			}
			tf.format, item.format = item.format, tf.format
			if item.kind == .Clear || item.kind == .Paint { tf.text, item.text = item.text, tf.text }
			item.hash = field_hash(tf)
		case .Lock:
			_, flag := lock_flag(d, item.id)
			flag^, item.locked = item.locked, flag^
		case .Valign:
			stored, shape := stored_text_valign(s, item.id)
			stored^, item.valign = item.valign, stored^
			if shape != nil { shape.has_text = shape_text_used(shape.text) }
		case .Name:
			name, _ := object_meta(s, item.id)
			name^, item.name = item.name, name^
		case .Hidden:
			_, flag := object_meta(s, item.id)
			flag^, item.hidden = item.hidden, flag^
		case .Tree:
		case .Transform:
			b := text_box(s, item.id)
			b.transform, item.transform = item.transform, b.transform
			b.field.rect, item.rect = item.rect, b.field.rect
			item.expected_transform, item.expected_rect = b.transform, b.field.rect
		case .Shape:
			next_sh := item.shape
			next_sh.revision = sh.revision
			item.shape = sh^
			sh^ = next_sh
			free_shape(item.expected_shape, d.allocator)
			item.expected_shape, _ = clone_shape(sh^, d.allocator)
		case .Presence:
			if item.insert {
				at := layer_index(s, item.previous)
				if at >= 0 { at += 1 } else { at = layer_index(s, item.next); if at < 0 { at = min(item.position, len(s.layers)) } }
				put_layer(s, item.id, -1, at)
				if item.is_box {
					rebase_history(d, item.id, item.prior_revision, d.revision)
					item.box.field.revision = d.revision
					append(&s.boxes, item.box)
					item.box = Text_Box{default_size = item.box.default_size}
				} else {
					live_sh := item.shape
					live_sh.revision = d.revision
					item.shape, _ = clone_shape(live_sh, d.allocator)
					at_shape := min(item.shape_position, len(s.shapes))
					for other, index in s.shapes {
						if other.id == item.shape_previous { at_shape = index + 1; break }
						if other.id == item.shape_next { at_shape = index; break }
					}
					append(&s.shapes, live_sh)
					copy(s.shapes[at_shape + 1:], s.shapes[at_shape: len(s.shapes) - 1])
					s.shapes[at_shape] = live_sh
				}
			} else {
				put_layer(s, item.id, layer_index(s, item.id), -1)
				if item.is_box {
					for b, i in s.boxes { if b.field.info.id == item.id { item.box = b; ordered_remove(&s.boxes, i); break } }
				} else {
					free_shape(item.shape, d.allocator)
					item.shape = s.shapes[shape_at]
					ordered_remove(&s.shapes, shape_at)
				}
			}
			item.insert = !item.insert
			s.layer_revision = d.revision
		}
	}
}

commit_group :: proc(d: ^Deck, g: Object_Group, actor: Actor) -> Commit_Result {
	if len(g.items) == 0 { free_group(d, g); return {revision = d.revision} }
	if !reserve_insert(d) { free_group(d, g); return {err = .Alloc_Failed} }
	if err := group_prepare(d, g); err != .None { free_group(d, g); return {err = err} }
	publish_group(d, g, actor)
	return {changed = true, revision = d.revision}
}

publish_group :: proc(d: ^Deck, g: Object_Group, actor: Actor) {
	swap_group(d, g, .Commit)
	append(&d.history, Change{kind = .Group, object = dagda.Object_Id(g.slide), group = g, actor = actor})
	clear_redo(d, actor.author)
	notify(d, {kind = .Commit, slide = g.slide, actor = actor, deck_revision = d.revision})
}

replay_group :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	g := undoing ? d.history[index].group : d.redo[index].group
	if err := group_prepare(d, g); err != .None { return {err = err == .Alloc_Failed ? err : undoing ? .Undo_Conflict : .Redo_Conflict} }
	kind := undoing ? Change_Kind.Undo : Change_Kind.Redo
	if !undoing && reserve(&d.history, len(d.history) + 1) != nil { return {err = .Alloc_Failed} }
	swap_group(d, g, kind)
	id := dagda.Object_Id(g.slide)
	if undoing {
		ordered_remove(&d.history, index)
		append(&d.redo, Redo_Entry{kind = .Group, actor = actor, object = id, group = g})
	} else {
		ordered_remove(&d.redo, index)
		append(&d.history, Change{kind = .Group, actor = actor, object = id, group = g})
	}
	notify(d, {kind = kind, slide = g.slide, actor = actor, deck_revision = d.revision})
	return {object = id, revision = d.revision}
}
