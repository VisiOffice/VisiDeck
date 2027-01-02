package deck

import "core:crypto/sha2"
import "core:image"
import "core:mem"
import _ "core:image/png"
import _ "core:image/jpeg"
import "dagda:dagda"

// The native host borrows fixed-capacity edit and graphics tables.
MAX_PICTURE_BYTES :: 25_000_000
MAX_SLIDE_SHAPES :: MAX_SLIDE_OBJECTS // per slide; the editor displays one slide at a time
Shape_Kind :: enum u8 {Rectangle, Ellipse, Line, Picture}
SHAPE_ROLES :: [Shape_Kind]string{.Rectangle = "shape.rectangle", .Ellipse = "shape.ellipse", .Line = "shape.line", .Picture = "shape.picture"}
Image_Hash :: [32]u8
Picture_Validation :: enum { Verified, Pending, Invalid }
// Encoded picture bytes are immutable. Only the deck's owning thread takes
// and releases references, including a writer's reference after joining it.
Picture_Owners :: struct {
	count: int,
	allocator: mem.Allocator,
}
Picture :: struct {
	owners: ^Picture_Owners,
	validation: Picture_Validation,
	hash: Image_Hash,
	bytes: []u8,
}
Shape :: struct {
	id: dagda.Object_Id,
	revision: dagda.Revision,
	kind: Shape_Kind,
	rect: Box_Rect,
	fill, outline: Color_Value,
	outline_width, corner_radius: i32, // EMU
	// Each endpoint lies on a corner of the bounding rectangle. Bits 0/1
	// select right/bottom for the start, bits 2/3 for the end. A horizontal
	// or vertical segment can use the same edge for both endpoints.
	line_ends: u8,
	image: Image_Hash,
	// A picture's crop (#82): which part of its image the frame (rect)
	// shows, as insets from the image's edges. Zero for every other kind.
	crop: Picture_Crop,
	// A picture's alt text (#28), or decorative for one screen readers
	// pass over; empty and false for every other kind.
	alt_text: []u8,
	decorative: bool,
	// A preset outline for a .Rectangle (#53, shape_geometry.odin) and its
	// adjust values. None and all zero for every other shape.
	geometry: Shape_Geometry,
	adjust: [MAX_SHAPE_ADJUST]i32,
	// Rotation and flip about the rectangle's centre (transform.odin). A
	// line's flips are in its line_ends, so a line's are always false.
	transform: Object_Transform,
	locked: bool,
	name: Name_Text,
	hidden: bool,
	has_text: bool,
	text: Shape_Text,
	unknown_ext: []u8,
}

// Positions are in the slide's back-to-front order. -1 means absent.
Shape_Change :: struct {
	slide: Slide_Id,
	before, after: Shape,
	from, to: int,
	layer_prev, layer_next: dagda.Object_Id,
	previous, next: dagda.Object_Id, // anchors for a removed shape
}

picture_hash :: proc(bytes: []u8) -> (sum: Image_Hash) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, bytes)
	sha2.final(&ctx, sum[:])
	return
}

picture_format_ok :: proc(bytes: []u8) -> bool {
	kind := image.which_bytes(bytes)
	return kind == .PNG || kind == .JPEG
}

retain_picture :: proc(pic: ^Picture, allocator: mem.Allocator) -> (Picture, Codec_Error) {
	if pic.owners == nil {
		pic.owners = new(Picture_Owners, allocator) or_else nil
		if pic.owners == nil { return {}, .Alloc_Failed }
		pic.owners^ = {count=1, allocator=allocator}
	}
	pic.owners.count += 1
	return pic^, .None
}

release_picture :: proc(pic: Picture, allocator: mem.Allocator) {
	if owners := pic.owners; owners != nil {
		owners.count -= 1
		if owners.count != 0 { return }
		delete(pic.bytes, owners.allocator)
		free(owners, owners.allocator)
	} else {
		delete(pic.bytes, allocator)
	}
}

verify_picture :: proc(pic: ^Picture) -> bool {
	if pic.validation == .Pending {
		_, _, ok := picture_dimensions(pic.bytes)
		pic.validation = ok ? .Verified : .Invalid
	}
	return pic.validation == .Verified
}

picture_dimensions :: proc(bytes: []u8) -> (width, height: int, ok: bool) {
	if !picture_format_ok(bytes) {
		return
	}
	img, err := image.load_from_bytes(bytes)
	defer image.destroy(img)
	if err != nil || img == nil || img.width <= 0 || img.height <= 0 {
		return
	}
	return img.width, img.height, true
}

picture_by_hash :: proc(d: ^Deck, hash: Image_Hash) -> ^Picture {
	for &asset in d.pictures {
		if asset.hash == hash {
			return &asset
		}
	}
	return nil
}

shape_count :: proc(d: ^Deck) -> (n: int) {
	for &slide in d.slides {
		n += len(slide.shapes)
	}
	return
}

find_shape :: proc(d: ^Deck, id: dagda.Object_Id) -> (slide: ^Slide, shape: ^Shape, index: int) {
	if !d.shape_ids[u64(id)] {
		return nil, nil, -1
	}
	for &s in d.slides {
		for &sh, i in s.shapes {
			if sh.id == id {
				return &s, &sh, i
			}
		}
	}
	return nil, nil, -1
}

reserve_shape_ids :: proc(d: ^Deck, extra: int) -> bool {
	if d.shape_ids == nil {
		ids, err := make(map[u64]bool, extra, d.allocator)
		if err != nil {
			return false
		}
		d.shape_ids = ids
		return true
	}
	return reserve(&d.shape_ids, len(d.shape_ids)+extra) == nil
}

fresh_shape_id :: proc(d: ^Deck) -> dagda.Object_Id {
	ids := ids_in_use(d)
	id := max(u64(1)<<48, d.shape_cursor)
	for ids_has(&ids, id) {
		id += 1
	}
	return dagda.Object_Id(id)
}

normalize_shape_colors :: proc(s: Shape) -> Shape {
	out := s
	if out.fill.kind == .Inherit || (out.fill.kind == .Direct && out.fill.rgba.a == 0) {
		out.fill = color_transparent()
	}
	if out.outline.kind == .Inherit || (out.outline.kind == .Direct && out.outline.rgba.a == 0) {
		out.outline = color_transparent()
	}
	return out
}

valid_shape :: proc(s: Shape, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU, allow_inherit_zero := true) -> bool {
	if u8(s.kind) > u8(Shape_Kind.Picture) || !valid_rect_in(s.rect, slide_w, slide_h) || s.outline_width < 0 || s.corner_radius < 0 {
		return false
	}
	if s.kind == .Line {
		if s.line_ends >= 16 { return false }
	} else {
		if s.line_ends != 0 { return false }
	}
	if (s.kind == .Picture) != (s.image != Image_Hash{}) {
		return false
	}
	if s.crop != {} && (s.kind != .Picture || !valid_picture_crop(s.rect, s.crop)) {
		return false
	}
	if !valid_transform(s.transform) || (s.kind == .Line && (s.transform.flip_h || s.transform.flip_v)) {
		return false
	}
	if !valid_picture_alt(s) || !valid_shape_geometry(s) {
		return false
	}
	if !valid_color_value(s.fill, allow_inherit = allow_inherit_zero) || !valid_color_value(s.outline, allow_inherit = allow_inherit_zero) {
		return false
	}
	if s.has_text {
		if (s.kind != .Rectangle && s.kind != .Ellipse) || s.text.default_size > 40000 || !valid_body_props(s.text.body_props) {
			return false
		}
	}
	return true
}

free_shape_change :: proc(op: Shape_Change, alloc: mem.Allocator) {
	free_shape(op.before, alloc)
	free_shape(op.after, alloc)
}

insert_shape :: proc(d: ^Deck, slide: Slide_Id, shape: Shape, actor: Actor, bytes: []u8 = nil, fit_picture := false) -> (id: dagda.Object_Id, err: Error) {
	s := slide_by_id(d, slide)
	if s == nil {
		return 0, .Unknown_Slide
	}
	if slide_object_count(s) >= MAX_SLIDE_OBJECTS || layer_count(s) >= MAX_LAYERS {
		return 0, .Deck_Full
	}
	sw, sh_h := slide_dimensions(d)
	next := normalize_shape_colors(shape)
	if !valid_rect_in(next.rect, sw, sh_h) {
		return 0, .Invalid_Position
	}
	if next.kind == .Picture && len(bytes) > 0 {
		if len(bytes) > MAX_PICTURE_BYTES {
			return 0, .Picture_Too_Large
		}
		next.image = picture_hash(bytes)
		if fit_picture || picture_by_hash(d, next.image) == nil {
			width, height, ok := picture_dimensions(bytes)
			if !ok {
				return 0, .Invalid_Position
			}
			if fit_picture {
				scale := min(f64(next.rect.width)/f64(width), f64(next.rect.height)/f64(height))
				next.rect.width = max(1, i32(f64(width)*scale))
				next.rect.height = max(1, i32(f64(height)*scale))
			}
		}
	}
	if !valid_shape(next, sw, sh_h, allow_inherit_zero = false) {
		return 0, .Invalid_Position
	}
	add_asset := next.kind == .Picture && picture_by_hash(d, next.image) == nil
	if add_asset && len(bytes) == 0 {
		return 0, .Unknown_Object
	}
	// Prepare all storage before publishing the object or its undo entry.
	s.shapes.allocator = d.allocator
	d.pictures.allocator = d.allocator
	if !reserve_shape_ids(d, 1) || reserve(&s.shapes, len(s.shapes)+1) != nil || reserve(&d.history, len(d.history)+1) != nil || !reserve_undo_entry(d) {
		return 0, .Alloc_Failed
	}
	live_next, live_err := clone_shape(next, d.allocator)
	if live_err != .None { return 0, live_err }
	hist_next, hist_err := clone_shape(next, d.allocator)
	if hist_err != .None { free_shape(live_next, d.allocator); return 0, hist_err }
	image_bytes: []u8
	if add_asset {
		if reserve(&d.pictures, len(d.pictures)+1) != nil {
			free_shape(live_next, d.allocator); free_shape(hist_next, d.allocator)
			return 0, .Alloc_Failed
		}
		data, e := make([]u8, len(bytes), d.allocator)
		if e != nil {
			free_shape(live_next, d.allocator); free_shape(hist_next, d.allocator)
			return 0, .Alloc_Failed
		}
		copy(data, bytes)
		image_bytes = data
	}
	if !prepare_layers(s, d.allocator, 1) {
		delete(image_bytes, d.allocator)
		free_shape(live_next, d.allocator); free_shape(hist_next, d.allocator)
		return 0, .Alloc_Failed
	}
	if add_asset { append(&d.pictures, Picture{hash=next.image, bytes=image_bytes}) }
	new_id := fresh_shape_id(d)
	live_next.id, hist_next.id = new_id, new_id
	d.shape_ids[u64(new_id)] = true
	d.shape_cursor = u64(new_id) + 1
	change := Shape_Change{slide = slide, after = hist_next, from = -1, to = len(s.shapes)}
	apply_shape_change(d, s, change, live_next, actor, .Commit)
	return new_id, .None
}

// Apply a validated change. Caller reserves both destination arrays first.
// Ownership: live_after (when op.to >= 0) moves into s.shapes; record.before/after
// are owned by the history/redo entry; removed slide shape (if op.from >= 0) is freed.
apply_shape_change :: proc(d: ^Deck, s: ^Slide, op: Shape_Change, live_after: Shape, actor: Actor, kind: Change_Kind) {
	d.revision += 1
	if op.from != op.to { s.layer_revision = d.revision }
	record := op
	if op.from >= 0 && op.to < 0 {
		if op.from > 0 {
			record.previous = s.shapes[op.from-1].id
		}
		if op.from+1 < len(s.shapes) {
			record.next = s.shapes[op.from+1].id
		}
	}
	if len(s.layers)>0 {
		id := op.to >= 0 ? live_after.id : op.before.id
		from := layer_index(s, id)
		to := from
		if op.to<0 {
			record.layer_prev = from>0 ? s.layers[from-1] : 0
			record.layer_next = from+1<len(s.layers) ? s.layers[from+1] : 0
			to = -1
		} else if from<0 {
			to = layer_index(s, op.layer_next)
			if to<0 {
				prev := layer_index(s, op.layer_prev)
				to = prev >= 0 ? prev+1 : len(s.layers)
			}
		} else if op.from != op.to { to = layer_index(s, s.shapes[op.to].id) }
		put_layer(s, id, from, to)
	}
	next := live_after
	next.revision = d.revision
	if op.from >= 0 {
		free_shape(s.shapes[op.from], d.allocator)
		ordered_remove(&s.shapes, op.from)
	}
	if op.to >= 0 {
		append(&s.shapes, next)
		copy(s.shapes[op.to+1:], s.shapes[op.to:len(s.shapes)-1])
		s.shapes[op.to] = next
	}
	id := op.to >= 0 ? next.id : op.before.id
	if kind == .Undo {
		append(&d.redo, Redo_Entry{kind = .Shape_Edit, object = id, actor = actor, shape = reverse_shape_change(record)})
	} else {
		append(&d.history, Change{kind = .Shape_Edit, object = id, actor = actor, shape = record,
			before_revision = op.before.revision, after_revision = d.revision})
		if kind == .Commit {
			clear_redo(d, actor.author)
		}
	}
	notify(d, {kind = kind, deck_revision = d.revision, actor = actor, slide = s.id, shape = id})
}

reverse_shape_change :: proc(op: Shape_Change) -> Shape_Change {
	return {op.slide, op.after, op.before, op.to, op.from, op.layer_prev, op.layer_next, op.previous, op.next}
}

// The lock itself changes only through set_locked. A locked shape keeps its
// position, geometry and presence.
modify_shape :: proc(d: ^Deck, target: dagda.Action_Target, after: Shape, to: int, actor: Actor) -> Commit_Result {
	s, sh, i := find_shape(d, target.id)
	if sh == nil {
		return {err = .Unknown_Object}
	}
	if sh.revision != target.base_revision {
		return {err = .Stale_Revision, revision = sh.revision}
	}
	sw, sh_h := slide_dimensions(d)
	norm := to >= 0 ? normalize_shape_colors(after) : Shape{}
	norm.locked = to >= 0 && sh.locked
	if sh.locked && (to != i || norm.rect != sh.rect) {
		return {err = .Object_Locked, revision = sh.revision}
	}
	if to < -1 || to >= len(s.shapes) || (to >= 0 && (!valid_shape(norm, sw, sh_h, allow_inherit_zero = false) || norm.id != sh.id || norm.kind != sh.kind ||
	   norm.image != sh.image)) { return {err = .Invalid_Position, revision = sh.revision} }
	if to == i && shape_equal(norm, sh^, ignore_revision = true) {
		return {revision = sh.revision}
	}
	if reserve(&d.history, len(d.history)+1) != nil || !reserve_undo_entry(d) {
		return {err = .Alloc_Failed}
	}
	if to < 0 && !prepare_layers(s, d.allocator, 0) { return {err = .Alloc_Failed} }
	hist_before, berr := clone_shape(sh^, d.allocator)
	if berr != .None { return {err = berr} }
	live_after, hist_after: Shape
	if to >= 0 {
		aerr: Error
		live_after, aerr = clone_shape(norm, d.allocator)
		if aerr != .None { free_shape(hist_before, d.allocator); return {err = aerr} }
		hist_after, aerr = clone_shape(norm, d.allocator)
		if aerr != .None { free_shape(hist_before, d.allocator); free_shape(live_after, d.allocator); return {err = aerr} }
	}
	apply_shape_change(d, s, {slide = s.id, before = hist_before, after = hist_after, from = i, to = to}, live_after, actor, .Commit)
	return {revision = d.revision, changed = true}
}

// Edits to another shape do not block an undo. A restack also checks the
// expected position, so it cannot overwrite a subsequent change of order.
replay_shape :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	op := undoing ? reverse_shape_change(d.history[index].shape) : d.redo[index].shape
	id := op.from >= 0 ? op.before.id : op.after.id
	s := slide_by_id(d, op.slide)
	_, sh, current := find_shape(d, id)
	bad := Undo_Result{object = id, err = undoing ? .Undo_Conflict : .Redo_Conflict}
	if s == nil || (op.from >= 0) != (sh != nil) {
		return bad
	}
	if sh != nil {
		if !shape_equal(op.before, sh^, ignore_revision = true) {
			return bad
		}
		// Replacing a locked picture keeps its frame, so its undo may reframe it.
		if sh.locked && (op.to != op.from || (op.after.rect != sh.rect && op.after.image == sh.image)) {
			return bad
		}
		if op.to == op.from {
			op.to = current
		}
		else if op.to >= 0 && current != op.from {
			return bad
		}
		op.from = current
	} else {
		if slide_object_count(s) >= MAX_SLIDE_OBJECTS || layer_count(s) >= MAX_LAYERS {
			return bad
		}
		op.to = min(op.to, len(s.shapes))
		for sibling, i in s.shapes {
			if sibling.id == op.next {
				op.to = i
				break
			}
			if sibling.id == op.previous {
				op.to = i + 1
			}
		}
		if reserve(&s.shapes, len(s.shapes)+1) != nil || (len(s.layers)>0 && reserve(&s.layers, len(s.layers)+1) != nil) {
			return {err = .Alloc_Failed}
		}
	}
	if op.to >= len(s.shapes) && op.from >= 0 {
		return bad
	}
	if !undoing && reserve(&d.history, len(d.history)+1) != nil {
		return {err = .Alloc_Failed}
	}
	live_after: Shape
	if op.to >= 0 {
		cerr: Error
		live_after, cerr = clone_shape(op.after, d.allocator)
		if cerr != .None { return {err = cerr} }
	}
	if undoing { ordered_remove(&d.history, index) } else { ordered_remove(&d.redo, index) }
	apply_shape_change(d, s, op, live_after, actor, undoing ? .Undo : .Redo)
	return {object = id, revision = d.revision}
}

// A line's endpoints are given in slide EMU. The one-EMU envelope on
// a constant axis keeps horizontal and vertical lines selectable.
line_between :: proc(shape: Shape, x1, y1, x2, y2: i32, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU) -> (Shape, bool) {
	width := max(i64(1), abs(i64(x2)-i64(x1)))
	height := max(i64(1), abs(i64(y2)-i64(y1)))
	if width > i64(max(i32)) || height > i64(max(i32)) {
		return {}, false
	}
	next := shape
	next.rect = {min(x1, x2), min(y1, y2), i32(width), i32(height)}
	next.line_ends = u8(x1>x2) | (u8(y1>y2)<<1) | (u8(x2>x1)<<2) | (u8(y2>y1)<<3)
	return next, valid_rect_in(next.rect, slide_w, slide_h)
}

// Remove a selected object by ID. A restack destination is always a live
// ordinal, even when an out-of-range request comes from a driver.
delete_shape :: proc(d: ^Deck, target: dagda.Action_Target, actor: Actor) -> Commit_Result {
	return modify_shape(d, target, {}, -1, actor)
}

restack_shape :: proc(d: ^Deck, target: dagda.Action_Target, to: int, actor: Actor) -> Commit_Result {
	_, sh, _ := find_shape(d, target.id)
	if sh == nil {
		return {err = .Unknown_Object}
	}
	if to < 0 {
		return {err = .Invalid_Position, revision = sh.revision}
	}
	return modify_shape(d, target, sh^, to, actor)
}
