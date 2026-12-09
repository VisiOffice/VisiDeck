package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(private = "file")
ALICE :: deck.Actor{author = 1, origin = .Human}
@(private = "file")
BOB :: deck.Actor{author = 2, origin = .Agent}

@(private = "file")
PNG :: #load("../fixtures/shape-tile.png", []u8)
@(private = "file")
JPEG :: #load("../fixtures/shape-tile.jpg", []u8)

@(private = "file")
three_slides :: proc(t: ^testing.T, d: ^deck.Deck) -> (order: [deck.MAX_SLIDES]deck.Slide_Id, ok: bool) {
	if !testing.expect_value(t, deck.init(d, {"One", "Two"}), deck.Error.None) {
		return
	}
	_, err := deck.add_slide(d, "Three", ALICE)
	testing.expect_value(t, err, deck.Error.None)
	deck.clear_history(d)
	order, _ = deck.slide_order(d)
	return order, true
}

@(private = "file")
add_master_art :: proc(d: ^deck.Deck, l: ^deck.Layout) -> dagda.Object_Id {
	m := &d.masters[0]
	id := dagda.Object_Id(deck.MASTER_ID_START + 900)
	m.art.allocator = d.allocator
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {
		id = id, kind = .Rectangle, rect = {0, 0, 1_000_000, 500_000},
		fill = deck.color_scheme(.Accent1), outline = deck.color_transparent(),
	}})
	l.art.allocator = d.allocator
	append(&l.art, deck.Art_Object{kind = .Shape, shape = {
		id = id + 1, kind = .Ellipse, rect = {2_000_000, 0, 500_000, 500_000},
		fill = deck.color_from_rgba({200, 10, 10, 255}), outline = deck.color_transparent(),
	}})
	return id
}

@(test)
test_background_resolution_follows_slide_layout_master :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := three_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, order[0])
	m, l := deck.slide_master_layout(&d, s)

	// A new slide follows its layout, which follows the master's theme colour.
	bg, show, err := deck.slide_background(&d, order[0])
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, bg.kind, deck.Background_Kind.Inherit)
	testing.expect(t, show)
	res := deck.resolve_background(&d, s)
	testing.expect_value(t, res.kind, deck.Background_Kind.Solid)
	testing.expect_value(t, res.color, deck.palette(d.theme).background)
	testing.expect(t, !deck.slide_has_backdrop(&d, s))

	// The layout's background overrides the master's, the slide's the layout's.
	l.background = deck.solid_background(deck.color_from_rgba({1, 2, 3, 255}))
	testing.expect_value(t, deck.resolve_background(&d, s).color, dagda.Color{1, 2, 3, 255})
	testing.expect(t, deck.set_slide_background(&d, order[0], deck.solid_background(deck.color_scheme(.Accent1)), ALICE).changed)
	testing.expect_value(t, deck.resolve_background(&d, s).color, m.colors[u8(deck.Scheme_Slot.Accent1)])
	// Another slide on the same layout still has the layout's.
	for id in order[1:3] {
		other := deck.slide_by_id(&d, id)
		if other.layout_id == s.layout_id {
			testing.expect_value(t, deck.resolve_background(&d, other).color, dagda.Color{1, 2, 3, 255})
		}
	}
	l.background = {kind = .Inherit}

	// Art: master art under layout art, hidden by the layout or the slide.
	add_master_art(&d, l)
	art := deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art), 1)
	testing.expect_value(t, len(art.layout_art), 1)
	testing.expect(t, deck.slide_has_backdrop(&d, s))
	l.show_master_shapes = false
	art = deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art), 0)
	testing.expect_value(t, len(art.layout_art), 1)
	l.show_master_shapes = true
	testing.expect(t, deck.set_hide_background_graphics(&d, order[0], true, ALICE).changed)
	art = deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art) + len(art.layout_art), 0)
	// The deck's other slides keep the master's graphics.
	art = deck.resolve_art(&d, deck.slide_by_id(&d, order[1]))
	testing.expect_value(t, len(art.master_art), 1)
}

@(test)
test_set_slide_background_undo_redo_and_conflicts :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := three_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)

	bad := deck.set_slide_background(&d, deck.Slide_Id(999999), deck.solid_background(deck.color_scheme(.Accent2)), ALICE)
	testing.expect_value(t, bad.err, deck.Error.Unknown_Slide)
	invalid := deck.set_slide_background(&d, order[0], {kind = .Solid, color = deck.color_inherit()}, ALICE)
	testing.expect_value(t, invalid.err, deck.Error.Invalid_Position)
	unknown := deck.set_slide_background(&d, order[0], deck.picture_background({0 = 1, 1 = 2, 2 = 3}), ALICE)
	testing.expect_value(t, unknown.err, deck.Error.Unknown_Object)
	testing.expect_value(t, deck.history_len(&d), 0)

	events: [dynamic]deck.Event
	defer delete(events)
	obs :: proc(data: rawptr, ev: deck.Event) { append((^[dynamic]deck.Event)(data), ev) }
	testing.expect(t, deck.add_observer(&d, obs, &events))

	red := deck.solid_background(deck.color_from_rgba({220, 30, 30, 255}))
	rev := d.revision
	res := deck.set_slide_background(&d, order[1], red, ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, d.revision, rev + 1)
	testing.expect_value(t, deck.history_len(&d), 1)
	testing.expect_value(t, len(events), 1)
	testing.expect_value(t, events[0].slide, order[1])
	testing.expect_value(t, deck.slide_by_id(&d, order[1]).layer_revision, d.revision)

	// The same background again changes nothing.
	again := deck.set_slide_background(&d, order[1], red, ALICE)
	testing.expect(t, !again.changed)
	testing.expect_value(t, deck.history_len(&d), 1)

	// Undo and redo, one step each.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	bg, _, _ := deck.slide_background(&d, order[1])
	testing.expect_value(t, bg.kind, deck.Background_Kind.Inherit)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	bg, _, _ = deck.slide_background(&d, order[1])
	testing.expect_value(t, bg, red)

	// Reset Background returns to the layout's, undoably.
	testing.expect(t, deck.set_slide_background(&d, order[1], {kind = .Inherit}, ALICE).changed)
	bg, _, _ = deck.slide_background(&d, order[1])
	testing.expect_value(t, bg.kind, deck.Background_Kind.Inherit)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	bg, _, _ = deck.slide_background(&d, order[1])
	testing.expect_value(t, bg, red)

	// Bob's later change blocks Alice's undo until he undoes it.
	blue := deck.solid_background(deck.color_scheme(.Accent1))
	testing.expect(t, deck.set_slide_background(&d, order[1], blue, BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	bg, _, _ = deck.slide_background(&d, order[1])
	testing.expect_value(t, bg.kind, deck.Background_Kind.Inherit)

	// Hide Background Graphics is its own undo step.
	testing.expect(t, deck.set_hide_background_graphics(&d, order[2], true, ALICE).changed)
	_, show, _ := deck.slide_background(&d, order[2])
	testing.expect(t, !show)
	testing.expect(t, !deck.set_hide_background_graphics(&d, order[2], true, ALICE).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	_, show, _ = deck.slide_background(&d, order[2])
	testing.expect(t, show)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	_, show, _ = deck.slide_background(&d, order[2])
	testing.expect(t, !show)

	// A check (apply = false) changes nothing.
	rev = d.revision
	check := deck.set_slide_background(&d, order[0], blue, ALICE, apply = false)
	testing.expect_value(t, check.err, deck.Error.None)
	testing.expect_value(t, d.revision, rev)
	bg, _, _ = deck.slide_background(&d, order[0])
	testing.expect_value(t, bg.kind, deck.Background_Kind.Inherit)
}

@(test)
test_picture_background_keeps_its_asset_and_round_trips :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := three_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)

	pictures := len(d.pictures)
	res := deck.set_slide_background(&d, order[0], deck.picture_background({}, .Fit), ALICE, PNG)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, len(d.pictures), pictures + 1)
	bg, _, _ := deck.slide_background(&d, order[0])
	testing.expect_value(t, bg.kind, deck.Background_Kind.Picture)
	testing.expect_value(t, bg.fit, deck.Background_Fit.Fit)
	testing.expect_value(t, bg.image, deck.picture_hash(PNG))
	s := deck.slide_by_id(&d, order[0])
	testing.expect(t, deck.slide_has_backdrop(&d, s))
	pic, rect, placed := deck.resolved_background_picture(&d, s)
	testing.expect(t, placed && pic != nil)
	w, h, _ := deck.picture_dimensions(PNG)
	want, _ := deck.background_picture_rect(.Fit, w, h)
	testing.expect_value(t, rect, want)

	// The same asset again by hash, filling, on the next slide: no new asset.
	res = deck.set_slide_background(&d, order[1], deck.picture_background(deck.picture_hash(PNG)), ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, len(d.pictures), pictures + 1)

	// Too large or not a picture.
	testing.expect_value(t, deck.set_slide_background(&d, order[2], deck.picture_background({}), ALICE, []u8{1, 2, 3}).err, deck.Error.Invalid_Position)

	// Undo the first, start another edit: redo is gone but slide 2 still uses the asset.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, deck.set_slide_background(&d, order[2], deck.picture_background({}), ALICE, JPEG).changed)
	testing.expect(t, deck.picture_by_hash(&d, deck.picture_hash(JPEG)) != nil)
	// The undone PNG background was only in redo, which the new edit dropped.
	testing.expect(t, deck.picture_by_hash(&d, deck.picture_hash(PNG)) == nil)

	// The JPEG background survives save and reopen, with its fit and colour.
	saved, serr := deck.save(&d)
	if !testing.expect_value(t, serr, deck.Codec_Error.None) { return }
	defer delete(saved)
	reopened: deck.Deck
	if !testing.expect_value(t, deck.load(&reopened, saved), deck.Codec_Error.None) { return }
	defer deck.destroy(&reopened)
	rbg, rshow, _ := deck.slide_background(&reopened, order[2])
	sbg, _, _ := deck.slide_background(&d, order[2])
	testing.expect_value(t, rbg, sbg)
	testing.expect(t, rshow)
	testing.expect(t, deck.picture_by_hash(&reopened, deck.picture_hash(JPEG)) != nil)
	// Undoing that edit keeps the asset for redo.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, deck.picture_by_hash(&d, deck.picture_hash(JPEG)) != nil)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
}

@(test)
test_apply_background_to_all_is_one_step :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := three_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)

	green := deck.solid_background(deck.color_from_rgba({10, 200, 10, 255}))
	blue := deck.solid_background(deck.color_scheme(.Accent1, 2000))
	testing.expect(t, deck.set_slide_background(&d, order[2], blue, ALICE).changed)
	testing.expect(t, deck.set_slide_background(&d, order[0], green, ALICE).changed)
	testing.expect(t, deck.set_hide_background_graphics(&d, order[0], true, ALICE).changed)
	depth := deck.history_len(&d)

	res := deck.apply_background_to_all(&d, order[0], ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(&d), depth + 1)
	for id in order[:3] {
		bg, show, _ := deck.slide_background(&d, id)
		testing.expect_value(t, bg, green)
		testing.expect(t, !show)
	}
	// Everything already matches: nothing to do.
	testing.expect(t, !deck.apply_background_to_all(&d, order[1], ALICE).changed)
	testing.expect_value(t, deck.history_len(&d), depth + 1)

	// One undo puts every slide back as it was.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	bg, show, _ := deck.slide_background(&d, order[1])
	testing.expect_value(t, bg.kind, deck.Background_Kind.Inherit)
	testing.expect(t, show)
	bg, _, _ = deck.slide_background(&d, order[2])
	testing.expect_value(t, bg, blue)
	bg, show, _ = deck.slide_background(&d, order[0])
	testing.expect_value(t, bg, green)
	testing.expect(t, !show)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	bg, _, _ = deck.slide_background(&d, order[2])
	testing.expect_value(t, bg, green)

	// A later change to one slide blocks undoing Apply to All.
	testing.expect(t, deck.set_slide_background(&d, order[1], blue, BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)

	// Saved and reopened, each slide keeps its own background.
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	saved, serr := deck.save(&d)
	if !testing.expect_value(t, serr, deck.Codec_Error.None) { return }
	defer delete(saved)
	reopened: deck.Deck
	if !testing.expect_value(t, deck.load(&reopened, saved), deck.Codec_Error.None) { return }
	defer deck.destroy(&reopened)
	for id in order[:3] {
		rbg, rshow, _ := deck.slide_background(&reopened, id)
		testing.expect_value(t, rbg, green)
		testing.expect(t, !rshow)
	}
}

@(test)
test_reset_slide_keeps_background_and_duplicate_copies_it :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := three_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)

	plum := deck.solid_background(deck.color_from_rgba({120, 40, 120, 255}))
	testing.expect(t, deck.set_slide_background(&d, order[0], plum, ALICE).changed)
	testing.expect(t, deck.set_hide_background_graphics(&d, order[0], true, ALICE).changed)
	// Reset Slide shows the master's graphics again but keeps the background.
	testing.expect_value(t, deck.reset_slide(&d, order[0], ALICE).err, deck.Error.None)
	bg, show, _ := deck.slide_background(&d, order[0])
	testing.expect_value(t, bg, plum)
	testing.expect(t, show)

	copy, err := deck.duplicate_slide(&d, order[0], ALICE)
	testing.expect_value(t, err, deck.Error.None)
	cbg, _, _ := deck.slide_background(&d, copy.slide)
	testing.expect_value(t, cbg, plum)
}

@(test)
test_picture_header_sizes_and_placement :: proc(t: ^testing.T) {
	for bytes in ([2][]u8{PNG, JPEG}) {
		w, h, ok := deck.picture_size_from_header(bytes)
		dw, dh, dok := deck.picture_dimensions(bytes)
		testing.expect(t, ok && dok)
		testing.expect_value(t, w, dw)
		testing.expect_value(t, h, dh)
	}
	_, _, bad := deck.picture_size_from_header([]u8{0x89, 'P', 'N', 'G'})
	testing.expect(t, !bad)

	// A square picture fills a 16:9 slide by its width and fits by its height.
	fill, _ := deck.background_picture_rect(.Fill, 100, 100)
	testing.expect_value(t, fill, deck.Box_Rect{0, (deck.SLIDE_HEIGHT_EMU - deck.SLIDE_WIDTH_EMU) / 2, deck.SLIDE_WIDTH_EMU, deck.SLIDE_WIDTH_EMU})
	fit, _ := deck.background_picture_rect(.Fit, 100, 100)
	testing.expect_value(t, fit, deck.Box_Rect{(deck.SLIDE_WIDTH_EMU - deck.SLIDE_HEIGHT_EMU) / 2, 0, deck.SLIDE_HEIGHT_EMU, deck.SLIDE_HEIGHT_EMU})
}

// The committed master-art fixture (written by tests/master_art_fixture)
// opens with its band on the master and its disc on the first slide's
// layout, and every slide following them.
@(test)
test_master_art_fixture_opens :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.load(&d, #load("../fixtures/master-art-v10.vdeck", []u8)), deck.Codec_Error.None) { return }
	defer deck.destroy(&d)
	order, count := deck.slide_order(&d)
	testing.expect_value(t, count, 3)
	first := deck.slide_by_id(&d, order[0])
	art := deck.resolve_art(&d, first)
	testing.expect_value(t, len(art.master_art), 1)
	testing.expect_value(t, len(art.layout_art), 1)
	testing.expect_value(t, art.master_art[0].shape.rect, deck.Box_Rect{0, 6_400_800, 12_192_000, 457_200})
	for id in order[:count] {
		s := deck.slide_by_id(&d, id)
		testing.expect_value(t, s.background.kind, deck.Background_Kind.Inherit)
		testing.expect(t, s.show_master_shapes)
		testing.expect(t, deck.slide_has_backdrop(&d, s))
	}
}
