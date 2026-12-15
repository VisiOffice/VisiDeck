package deck_test

import "core:hash"
import "core:math"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

// More shapes (#53): preset outlines, their adjustments, and how they save.

@(private = "file")
SIZES :: [?][2]i32{{3_048_000, 1_714_500}, {1_714_500, 1_714_500}, {900_000, 2_700_000}, {6_000_000, 400_000}, {12_700, 9_525}}

@(private = "file")
near :: proc(a, b: f64, tol := 1.0) -> bool { return abs(a - b) <= tol }

@(private = "file")
has_point :: proc(pts: []deck.Shape_Point, x, y: f64, tol := 1.0) -> bool {
	for p in pts { if near(p.x, x, tol) && near(p.y, y, tol) { return true } }
	return false
}

// Twice the signed area: positive for a clockwise outline with y down.
@(private = "file")
area2 :: proc(pts: []deck.Shape_Point) -> (a: f64) {
	for p, i in pts {
		q := pts[(i + 1) % len(pts)]
		a += p.x * q.y - q.x * p.y
	}
	return
}

@(private = "file")
preset :: proc(g: deck.Shape_Geometry, size: [2]i32) -> deck.Shape {
	return deck.with_geometry({kind = .Rectangle, rect = {0, 0, size.x, size.y}}, g)
}

@(test)
preset_outlines_fill_their_box_at_every_size :: proc(t: ^testing.T) {
	counts := [deck.Shape_Geometry]int{.None = 0, .Rounded_Rectangle = 0, .Triangle = 3, .Right_Arrow = 7, .Left_Arrow = 7, .Up_Arrow = 7, .Down_Arrow = 7, .Chevron = 6, .Star = 10, .Callout = 0}
	for size in SIZES {
		w, h := f64(size.x), f64(size.y)
		for g in deck.Shape_Geometry {
			sh := preset(g, size)
			testing.expect(t, deck.valid_shape(sh))
			pts: [deck.MAX_OUTLINE_POINTS]deck.Shape_Point
			n := deck.shape_outline(sh, pts[:])
			if g == .None || g == .Rounded_Rectangle {
				testing.expect_value(t, n, 0)
				continue
			}
			if counts[g] > 0 { testing.expectf(t, n == counts[g], "%v at %v: %d points", g, size, n) }
			testing.expectf(t, area2(pts[:n]) > 0, "%v at %v runs clockwise", g, size)
			x0, y0, x1, y1 := deck.shape_outline_bounds(sh)
			if g == .Callout {
				// The default tail hangs below the bubble.
				testing.expect(t, y1 > h)
				continue
			}
			// Every other preset touches all four sides and stays inside.
			testing.expectf(t, near(x0, 0) && near(y0, 0) && near(x1, w) && near(y1, h), "%v at %v spans %v,%v %v,%v", g, size, x0, y0, x1, y1)
			// The star's .pptx proportions are rounded to five places.
			tol := max(2, 1e-5 * max(w, h))
			minx, miny, maxx, maxy := max(f64), max(f64), min(f64), min(f64)
			for p in pts[:n] {
				minx, miny, maxx, maxy = min(minx, p.x), min(miny, p.y), max(maxx, p.x), max(maxy, p.y)
			}
			testing.expectf(t, near(minx, 0, tol) && near(miny, 0, tol) && near(maxx, w, tol) && near(maxy, h, tol), "%v at %v outline spans its box", g, size)
		}
	}
}

@(test)
preset_vertices_follow_the_pptx_formulas :: proc(t: ^testing.T) {
	for size in SIZES {
		w, h := f64(size.x), f64(size.y)
		ss := min(w, h)
		pts: [deck.MAX_OUTLINE_POINTS]deck.Shape_Point
		// Triangle: apex at the adjust share of the width.
		tri := preset(.Triangle, size)
		n := deck.shape_outline(tri, pts[:])
		testing.expect(t, has_point(pts[:n], w / 2, 0) && has_point(pts[:n], w, h) && has_point(pts[:n], 0, h))
		tri.adjust[0] = 0
		n = deck.shape_outline(tri, pts[:])
		testing.expect(t, has_point(pts[:n], 0, 0))
		// Right arrow: head starts half the shorter side from the tip;
		// the shaft is half the height.
		ra := preset(.Right_Arrow, size)
		n = deck.shape_outline(ra, pts[:])
		testing.expect(t, has_point(pts[:n], w, h / 2))
		testing.expect(t, has_point(pts[:n], w - ss / 2, 0) && has_point(pts[:n], w - ss / 2, h))
		testing.expect(t, has_point(pts[:n], 0, h / 4) && has_point(pts[:n], 0, 3 * h / 4))
		la := preset(.Left_Arrow, size)
		n = deck.shape_outline(la, pts[:])
		testing.expect(t, has_point(pts[:n], 0, h / 2) && has_point(pts[:n], ss / 2, 0) && has_point(pts[:n], w, h / 4))
		ua := preset(.Up_Arrow, size)
		n = deck.shape_outline(ua, pts[:])
		testing.expect(t, has_point(pts[:n], w / 2, 0) && has_point(pts[:n], 0, ss / 2) && has_point(pts[:n], w / 4, h))
		da := preset(.Down_Arrow, size)
		n = deck.shape_outline(da, pts[:])
		testing.expect(t, has_point(pts[:n], w / 2, h) && has_point(pts[:n], w, h - ss / 2) && has_point(pts[:n], 3 * w / 4, 0))
		ch := preset(.Chevron, size)
		n = deck.shape_outline(ch, pts[:])
		testing.expect(t, has_point(pts[:n], w, h / 2) && has_point(pts[:n], ss / 2, h / 2) && has_point(pts[:n], w - ss / 2, 0))
		// Star: a point at the top centre, two on the bottom edge, and
		// inner points nearer the centre than the outer ones.
		st := preset(.Star, size)
		n = deck.shape_outline(st, pts[:])
		testing.expect(t, has_point(pts[:n], w / 2, 0))
		bottom := 0
		for p in pts[:n] { if near(p.y, h, max(2, 1e-5 * h)) { bottom += 1 } }
		testing.expect_value(t, bottom, 2)
		thin := area2(pts[:n])
		fat := st
		fat.adjust[0] = 50000
		n = deck.shape_outline(fat, pts[:])
		testing.expect(t, thin < area2(pts[:n]))
	}
}

@(test)
callout_tail_points_at_its_tip :: proc(t: ^testing.T) {
	for size in SIZES {
		w, h := f64(size.x), f64(size.y)
		sh := preset(.Callout, size)
		pts: [deck.MAX_OUTLINE_POINTS]deck.Shape_Point
		// Each side in turn: the tip is a vertex, and every other vertex
		// lies on or inside the rectangle.
		for tip in ([4][2]i32{{-20833, 62500}, {-20833, -70000}, {80000, 10000}, {-90000, -10000}}) {
			sh.adjust[0], sh.adjust[1] = tip.x, tip.y
			n := deck.shape_outline(sh, pts[:])
			testing.expect(t, n > 8 && n <= deck.MAX_OUTLINE_POINTS)
			tx, ty := w / 2 + w * f64(tip.x) / 100000, h / 2 + h * f64(tip.y) / 100000
			testing.expectf(t, has_point(pts[:n], tx, ty), "tip %v at %v", tip, size)
			outside := 0
			for p in pts[:n] {
				if p.x < -1 || p.y < -1 || p.x > w + 1 || p.y > h + 1 { outside += 1 }
			}
			testing.expect_value(t, outside, 1)
			testing.expect(t, area2(pts[:n]) > 0)
		}
	}
}

@(test)
adjust_handle_round_trips_and_clamps :: proc(t: ^testing.T) {
	for size in SIZES {
		for g in deck.Shape_Geometry {
			sh := preset(g, size)
			p, ok := deck.shape_adjust_handle(sh)
			testing.expect_value(t, ok, g != .None)
			if !ok { continue }
			// Dropping the handle where it is changes nothing that shows.
			back := deck.shape_adjust_to(sh, p)
			q, _ := deck.shape_adjust_handle(back)
			testing.expectf(t, near(p.x, q.x, 2) && near(p.y, q.y, 2), "%v at %v: %v -> %v", g, size, p, q)
			// A handle dragged far away stays within the preset's range.
			far := deck.shape_adjust_to(sh, {-1e9, -1e9})
			testing.expect(t, deck.valid_shape(far))
			far = deck.shape_adjust_to(sh, {1e9, 1e9})
			testing.expect(t, deck.valid_shape(far))
		}
		// The arrow's one handle sets both its head and its shaft.
		ra := preset(.Right_Arrow, size)
		w, h := f64(size.x), f64(size.y)
		moved := deck.shape_adjust_to(ra, {w - min(w, h) / 4, h / 2 - h / 8})
		testing.expect(t, near(f64(moved.adjust[1]), 25000, 2) && near(f64(moved.adjust[0]), 25000, 2))
		rr := preset(.Rounded_Rectangle, size)
		wide := deck.shape_adjust_to(rr, {1e9, 0})
		testing.expect_value(t, wide.corner_radius, i32(math.round(f64(min(size.x, size.y)) / 2)))
	}
	// Plain rectangles, ellipses and lines have no handle.
	for kind in ([3]deck.Shape_Kind{.Rectangle, .Ellipse, .Line}) {
		_, ok := deck.shape_adjust_handle({kind = kind, rect = {0, 0, 100, 100}})
		testing.expect(t, !ok)
	}
}

@(test)
preset_text_wraps_inside_the_shape :: proc(t: ^testing.T) {
	for size in SIZES {
		for g in deck.Shape_Geometry {
			sh := preset(g, size)
			sh.rect.x, sh.rect.y = 500, 700
			r := deck.resolve_shape_text_rect(sh, {})
			testing.expect(t, r.x >= sh.rect.x && r.y >= sh.rect.y && r.x + r.width <= sh.rect.x + sh.rect.width + 1 && r.y + r.height <= sh.rect.y + sh.rect.height + 1)
		}
		st := preset(.Star, size)
		r := deck.resolve_shape_text_rect(st, {})
		testing.expect(t, r.width < st.rect.width && r.height < st.rect.height)
	}
}

@(test)
geometry_validation :: proc(t: ^testing.T) {
	base := deck.Shape{kind = .Rectangle, rect = {0, 0, 1000, 1000}}
	testing.expect(t, deck.valid_shape(deck.with_geometry(base, .Star)))
	bad := deck.with_geometry(base, .Star)
	bad.adjust[1] = 5
	testing.expect(t, !deck.valid_shape(bad))
	bad = deck.with_geometry(base, .Triangle)
	bad.adjust[0] = -1
	testing.expect(t, !deck.valid_shape(bad))
	bad = deck.with_geometry(base, .Right_Arrow)
	bad.adjust[1] = deck.SHAPE_ADJUST_LIMIT + 1
	testing.expect(t, !deck.valid_shape(bad))
	tail := deck.with_geometry(base, .Callout)
	tail.adjust[0], tail.adjust[1] = -300000, -400000
	testing.expect(t, deck.valid_shape(tail))
	oval := deck.with_geometry(base, .Star)
	oval.kind = .Ellipse
	testing.expect(t, !deck.valid_shape(oval))
	testing.expect_value(t, deck.shape_display_name(deck.with_geometry(base, .Callout)), "Speech Bubble")
	testing.expect_value(t, deck.shape_kind_token(deck.with_geometry(base, .Up_Arrow)), "up_arrow")
}

@(test)
preset_shapes_insert_adjust_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	shape := deck.with_geometry({rect = {100, 200, 3_000_000, 1_500_000}, fill = deck.color_from_rgba({200, 40, 40, 255})}, .Right_Arrow)
	id, err := deck.insert_shape(d, slide, shape, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	_, sh, _ := deck.find_shape(d, id)
	testing.expect_value(t, sh.geometry, deck.Shape_Geometry.Right_Arrow)
	start := deck.history_len(d)
	testing.expect(t, deck.set_shape_adjust(d, {id, sh.revision}, {30000, 70000, 0}, PERSON).changed)
	testing.expect_value(t, deck.history_len(d), start + 1)
	testing.expect_value(t, sh.adjust, [3]i32{30000, 70000, 0})
	// A wrong count or a plain rectangle is refused.
	testing.expect_value(t, deck.set_shape_adjust(d, {id, sh.revision}, {1, 2, 3}, PERSON).err, deck.Error.Invalid_Position)
	plain, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {0, 0, 100, 100}}, PERSON)
	_, psh, _ := deck.find_shape(d, plain)
	testing.expect_value(t, deck.set_shape_adjust(d, {plain, psh.revision}, {}, PERSON).err, deck.Error.Invalid_Position)
	// Moving and resizing keep the geometry.
	_, sh, _ = deck.find_shape(d, id)
	testing.expect(t, deck.set_box_rect(d, {id, sh.revision}, {50, 60, 1_000_000, 2_000_000}, PERSON).changed)
	testing.expect_value(t, sh.geometry, deck.Shape_Geometry.Right_Arrow)
	testing.expect_value(t, sh.adjust, [3]i32{30000, 70000, 0})
	// A shape's kind and geometry cannot be changed by modify_shape into
	// something invalid.
	wrong := sh^
	wrong.geometry = deck.Shape_Geometry(42)
	testing.expect_value(t, deck.modify_shape(d, {id, sh.revision}, wrong, 0, PERSON).err, deck.Error.Invalid_Position)
	// Undo walks back the resize, then the adjustment.
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, sh.adjust, [3]i32{50000, 50000, 0})
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, sh.adjust, [3]i32{30000, 70000, 0})
	// A locked preset keeps its geometry.
	_ = deck.set_object_locked(d, {id, sh.revision}, true, PERSON)
	testing.expect_value(t, deck.set_shape_adjust(d, {id, sh.revision}, {1, 1, 0}, PERSON).err, deck.Error.Object_Locked)
	// Duplicating the slide copies the geometry.
	copied, e := deck.duplicate_slide(d, slide, PERSON)
	testing.expect_value(t, e, deck.Error.None)
	cs := deck.slide_by_id(d, copied.slide)
	found := false
	want := [3]i32{30000, 70000, 0}
	for c in cs.shapes { if c.geometry == .Right_Arrow && c.adjust == want { found = true } }
	testing.expect(t, found)
}

@(private = "file")
find_subtag :: proc(data: []u8, tag: u8, preset: u8) -> int {
	counts := deck.SHAPE_ADJUST_COUNTS
	for i in 0 ..< len(data) - 4 {
		if data[i] == tag && data[i + 3] == preset && int(data[i + 1]) | int(data[i + 2]) << 8 == 1 + 4 * counts[deck.Shape_Geometry(preset)] { return i }
	}
	return -1
}

@(test)
preset_shapes_save_and_older_decks_do_not_change :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	_, _ = deck.insert_shape(d, slide, {kind = .Rectangle, rect = {0, 0, 900, 400}, corner_radius = 30}, PERSON)
	_, _ = deck.insert_shape(d, slide, {kind = .Ellipse, rect = {0, 0, 900, 400}}, PERSON)
	plain, _ := deck.save(d)
	defer delete(plain)
	// Reopening and saving a deck with no presets gives the same bytes.
	again: deck.Deck
	testing.expect_value(t, deck.load(&again, plain), deck.Codec_Error.None)
	plain2, _ := deck.save(&again)
	defer delete(plain2)
	deck.destroy(&again)
	testing.expect_value(t, string(plain2), string(plain))

	ids: [len(deck.Shape_Geometry)]dagda.Object_Id
	for g, i in deck.Shape_Geometry {
		sh := deck.with_geometry({rect = {i32(i) * 100_000, 100_000, 800_000, 500_000}}, g)
		if g == .Callout { sh.adjust = {-60000, -90000, 0} }
		if g == .Star { sh.adjust[0] = 30000 }
		id, err := deck.insert_shape(d, slide, sh, PERSON)
		testing.expect_value(t, err, deck.Error.None)
		ids[i] = id
	}
	data, err := deck.save(d)
	defer delete(data)
	testing.expect_value(t, err, deck.Codec_Error.None)
	back: deck.Deck
	defer deck.destroy(&back)
	testing.expect_value(t, deck.load(&back, data), deck.Codec_Error.None)
	for g, i in deck.Shape_Geometry {
		_, a, _ := deck.find_shape(d, ids[i])
		_, b, _ := deck.find_shape(&back, ids[i])
		testing.expect(t, b != nil && deck.shape_equal(a^, b^, ignore_revision = true))
		testing.expect_value(t, b.geometry, g)
		testing.expect(t, len(b.unknown_ext) == 0)
	}
	// The plain rectangle and ellipse are written as before; each preset
	// adds one sub-tag.
	at := find_subtag(data, deck.EXT_SUBTAG_SHAPE_GEOMETRY, u8(deck.Shape_Geometry.Callout))
	testing.expect(t, at >= 0)
	testing.expect_value(t, i32(deck.get_u32(data, at + 4)), i32(-60000))

	// A wrong payload length is corrupt.
	bad := make([]u8, len(data))
	defer delete(bad)
	copy(bad, data)
	bad[at + 1] = 9
	deck.put_u32(bad, len(bad) - 4, hash.crc32(bad[:len(bad) - 4]))
	scratch: deck.Deck
	testing.expect(t, deck.load(&scratch, bad) != .None)
	deck.destroy(&scratch)
	// An adjust value out of range is corrupt.
	copy(bad, data)
	deck.put_u32(bad, find_subtag(data, deck.EXT_SUBTAG_SHAPE_GEOMETRY, u8(deck.Shape_Geometry.Triangle)) + 4, u32(0xFFFF_FFFF))
	deck.put_u32(bad, len(bad) - 4, hash.crc32(bad[:len(bad) - 4]))
	testing.expect_value(t, deck.load(&scratch, bad), deck.Codec_Error.Corrupt)
	deck.destroy(&scratch)
	// A preset this reader does not know is kept as unknown data: the
	// shape opens as a rectangle and saves the same bytes again.
	copy(bad, data)
	bad[at + 3] = 200
	deck.put_u32(bad, len(bad) - 4, hash.crc32(bad[:len(bad) - 4]))
	testing.expect_value(t, deck.load(&scratch, bad), deck.Codec_Error.None)
	_, kept, _ := deck.find_shape(&scratch, ids[int(deck.Shape_Geometry.Callout)])
	testing.expect_value(t, kept.geometry, deck.Shape_Geometry.None)
	testing.expect_value(t, len(kept.unknown_ext), 3 + 13)
	resaved, _ := deck.save(&scratch)
	defer delete(resaved)
	testing.expect_value(t, string(resaved), string(bad))
	deck.destroy(&scratch)
}

// A reader from before presets keeps the sub-tag as unknown data, so the
// shape it saves comes back as the preset.
@(test)
preset_survives_a_reader_without_presets :: proc(t: ^testing.T) {
	sh := deck.with_geometry({rect = {0, 0, 800, 600}}, .Star)
	old := sh
	old.geometry, old.adjust = .None, {}
	old.unknown_ext = []u8{deck.EXT_SUBTAG_SHAPE_GEOMETRY, 5, 0, u8(deck.Shape_Geometry.Star), 0x9A, 0x4A, 0, 0}
	testing.expect(t, deck.valid_shape(old))
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	id, err := deck.insert_shape(&f.d, f.slides[0], old, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	data, _ := deck.save(&f.d)
	defer delete(data)
	back: deck.Deck
	defer deck.destroy(&back)
	testing.expect_value(t, deck.load(&back, data), deck.Codec_Error.None)
	_, b, _ := deck.find_shape(&back, id)
	testing.expect_value(t, b.geometry, deck.Shape_Geometry.Star)
	testing.expect_value(t, b.adjust[0], i32(19098))
	testing.expect_value(t, len(b.unknown_ext), 0)
	_ = math.PI
}
