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
two_slides :: proc(t: ^testing.T, d: ^deck.Deck) -> (order: [deck.MAX_SLIDES]deck.Slide_Id, ok: bool) {
	if !testing.expect_value(t, deck.init(d, {"One", "Two"}), deck.Error.None) { return }
	deck.clear_history(d)
	order, _ = deck.slide_order(d)
	return order, true
}

@(private = "file")
master_id :: proc(d: ^deck.Deck) -> u64 { return u64(d.masters[0].id) }

@(private = "file")
layout_count :: proc(d: ^deck.Deck) -> int { return len(d.masters[0].layouts) }

@(private = "file")
find_layout_named :: proc(d: ^deck.Deck, name: string) -> deck.Layout_Id {
	for &l in d.masters[0].layouts {
		if deck.name_string(&l.name) == name { return l.id }
	}
	return 0
}

@(private = "file")
master_bytes_equal :: proc(a, b: ^deck.Master) -> bool {
	return deck.masters_same(a, b, context.allocator)
}

@(test)
test_add_layout_is_one_step_in_the_master_band :: proc(t: ^testing.T) {
	d: deck.Deck
	_, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	before := layout_count(&d)
	id, res := deck.add_layout(&d, master_id(&d), "Agenda", ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect(t, u64(id) >= deck.MASTER_ID_START && u64(id) < 1 << 48)
	testing.expect_value(t, layout_count(&d), before + 1)
	_, l := deck.find_layout(&d, id)
	if !testing.expect(t, l != nil) { return }
	testing.expect_value(t, deck.name_string(&l.name), "Agenda")
	testing.expect_value(t, l.kind, deck.Layout_Kind.Custom)
	testing.expect_value(t, len(l.placeholders), 4)
	testing.expect_value(t, d.masters[0].layouts[before].id, id)
	// Every new ID is fresh.
	seen := make(map[u64]bool)
	defer delete(seen)
	seen[u64(id)] = true
	for ph in l.placeholders {
		testing.expect(t, !seen[u64(ph.id)])
		seen[u64(ph.id)] = true
		testing.expect(t, u64(ph.id) >= deck.MASTER_ID_START)
	}

	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, layout_count(&d), before)
	_, gone := deck.find_layout(&d, id)
	testing.expect(t, gone == nil)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, layout_count(&d), before + 1)
	_, back := deck.find_layout(&d, id)
	testing.expect(t, back != nil)

	// Bad names and full masters are refused with nothing changed.
	_, bad := deck.add_layout(&d, master_id(&d), "", ALICE)
	testing.expect_value(t, bad.err, deck.Error.Invalid_Text)
	_, ctl := deck.add_layout(&d, master_id(&d), "a\x01b", ALICE)
	testing.expect_value(t, ctl.err, deck.Error.Invalid_Text)
	for layout_count(&d) < deck.MAX_MASTER_LAYOUTS {
		_, r := deck.add_layout(&d, u64(id), "More", ALICE)
		if !testing.expect_value(t, r.err, deck.Error.None) { return }
	}
	_, full := deck.add_layout(&d, master_id(&d), "Too many", ALICE)
	testing.expect_value(t, full.err, deck.Error.Deck_Full)
	_, dup := deck.duplicate_layout(&d, id, ALICE)
	testing.expect_value(t, dup.err, deck.Error.Deck_Full)
}

@(test)
test_duplicate_rename_and_move_layout :: proc(t: ^testing.T) {
	d: deck.Deck
	_, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	title := find_layout_named(&d, "Title Slide")
	copy_id, res := deck.duplicate_layout(&d, title, ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	m := &d.masters[0]
	testing.expect_value(t, m.layouts[2].id, copy_id)
	testing.expect_value(t, deck.name_string(&m.layouts[2].name), "Title Slide Copy")
	testing.expect_value(t, len(m.layouts[2].placeholders), len(m.layouts[1].placeholders))
	for ph, i in m.layouts[2].placeholders {
		testing.expect(t, ph.id != m.layouts[1].placeholders[i].id)
		testing.expect_value(t, ph.rect, m.layouts[1].placeholders[i].rect)
	}

	testing.expect(t, deck.rename_layout(&d, copy_id, "Cover", ALICE).changed)
	testing.expect_value(t, deck.name_string(&d.masters[0].layouts[2].name), "Cover")
	// The same name again changes nothing and adds no step.
	steps := deck.history_len(&d)
	testing.expect(t, !deck.rename_layout(&d, copy_id, "Cover", ALICE).changed)
	testing.expect_value(t, deck.history_len(&d), steps)
	testing.expect_value(t, deck.rename_layout(&d, copy_id, "", ALICE).err, deck.Error.Invalid_Text)

	testing.expect(t, deck.move_layout(&d, copy_id, 0, ALICE).changed)
	testing.expect_value(t, d.masters[0].layouts[0].id, copy_id)
	testing.expect_value(t, deck.move_layout(&d, copy_id, 99, ALICE).err, deck.Error.Invalid_Position)

	// Undo walks back move, rename and duplicate.
	for _ in 0 ..< 3 { testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None) }
	_, l := deck.find_layout(&d, copy_id)
	testing.expect(t, l == nil)
	testing.expect_value(t, deck.name_string(&d.masters[0].layouts[1].name), "Title Slide")
}

@(test)
test_delete_layout_moves_its_slides_and_undo_brings_them_back :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	two := find_layout_named(&d, "Two Content")
	if !testing.expect(t, two != 0) { return }
	added, err := deck.add_slide_layout(&d, "Columns", ALICE, two)
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	// Fill the second column so the slide has content only that layout places.
	extra := &s.placeholders[deck.FIRST_EXTRA_SLOT]
	target := dagda.Action_Target{id = extra.field.info.id, base_revision = extra.field.revision}
	testing.expect(t, deck.commit(&d, target, "right column", ALICE).changed)
	before_master := d.masters[0].revision
	mark := deck.history_len(&d)

	// The last layout of a master cannot go.
	res := deck.delete_layout(&d, two, ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	s = deck.slide_by_id(&d, added.slide)
	_, gone := deck.find_layout(&d, two)
	testing.expect(t, gone == nil)
	// The nearest layout is the one before it, Title Only.
	testing.expect_value(t, s.layout_id, find_layout_named(&d, "Title Only"))
	kept := false
	for &ph in s.placeholders {
		if string(ph.field.text) == "right column" { kept = true }
	}
	testing.expect(t, kept)
	testing.expect(t, d.masters[0].revision != before_master)

	// One undo puts the layout and the slide back.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	s = deck.slide_by_id(&d, added.slide)
	testing.expect_value(t, s.layout_id, two)
	_, back := deck.find_layout(&d, two)
	testing.expect(t, back != nil)
	testing.expect_value(t, d.masters[0].revision, before_master)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.slide_by_id(&d, added.slide).layout_id, find_layout_named(&d, "Title Only"))
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)

	// A chosen replacement.
	blank := find_layout_named(&d, "Blank")
	testing.expect(t, deck.delete_layout(&d, two, ALICE, blank).changed)
	testing.expect_value(t, deck.slide_by_id(&d, added.slide).layout_id, blank)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.delete_layout(&d, two, ALICE, two).err, deck.Error.Invalid_Position)

	// A master keeps one layout.
	for layout_count(&d) > 1 {
		l := d.masters[0].layouts[layout_count(&d) - 1].id
		if !testing.expect_value(t, deck.delete_layout(&d, l, ALICE).err, deck.Error.None) { return }
	}
	testing.expect_value(t, deck.delete_layout(&d, d.masters[0].layouts[0].id, ALICE).err, deck.Error.Last_Layout)
	for &sid in order[:2] {
		testing.expect_value(t, deck.slide_by_id(&d, sid).layout_id, d.masters[0].layouts[0].id)
	}
	// Undo every layout edit: every layout and slide is back.
	for deck.history_len(&d) > mark {
		if !testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None) { return }
	}
	testing.expect_value(t, deck.slide_by_id(&d, added.slide).layout_id, two)
	testing.expect_value(t, deck.slide_by_id(&d, order[1]).layout_id, find_layout_named(&d, "Title and Content"))
	testing.expect_value(t, deck.slide_by_id(&d, order[0]).layout_id, find_layout_named(&d, "Title Slide"))
}

@(test)
test_undo_refuses_to_take_away_a_layout_in_use :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	id, _ := deck.add_layout(&d, master_id(&d), "Agenda", ALICE)
	// Bob puts a slide on the new layout; Alice's undo would leave it without one.
	testing.expect(t, deck.apply_layout_id(&d, order[1], id, BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	// Bob's undone switch cannot come back to a layout that is gone.
	testing.expect_value(t, deck.redo(&d, BOB).err, deck.Error.Redo_Conflict)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.slide_by_id(&d, order[1]).layout_id, id)
}

@(test)
test_master_edit_conflicts_with_a_later_edit :: proc(t: ^testing.T) {
	d: deck.Deck
	_, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	id, _ := deck.add_layout(&d, master_id(&d), "Agenda", ALICE)
	testing.expect(t, deck.rename_layout(&d, id, "Plan", BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
}

@(test)
test_placeholders_on_layouts_and_masters :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	id, _ := deck.add_layout(&d, master_id(&d), "Photo", ALICE)
	rect := deck.Box_Rect{1_000_000, 2_000_000, 4_000_000, 3_000_000}
	ph, res := deck.insert_placeholder(&d, u64(id), .Picture, rect, ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	_, l := deck.find_layout(&d, id)
	last := l.placeholders[len(l.placeholders) - 1]
	testing.expect_value(t, last.id, ph)
	testing.expect_value(t, last.kind, deck.Placeholder_Type.Picture)
	testing.expect_value(t, last.index, u32(1))
	testing.expect(t, last.has_rect)
	testing.expect_value(t, last.rect, rect)
	// A second picture takes the next free index.
	ph2, _ := deck.insert_placeholder(&d, u64(id), .Picture, {}, ALICE)
	_, l = deck.find_layout(&d, id)
	testing.expect_value(t, l.placeholders[len(l.placeholders) - 1].index, u32(2))
	testing.expect_value(t, l.placeholders[len(l.placeholders) - 1].rect, deck.default_placeholder_rect(.Picture))
	testing.expect(t, deck.delete_master_object(&d, ph2, ALICE).changed)

	// New Slide on the layout gets the picture placeholder, where it is.
	added, err := deck.add_slide_layout(&d, "Pic", ALICE, id)
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	found := false
	for &sph in s.placeholders {
		if sph.kind == .Picture {
			found = true
			testing.expect_value(t, deck.resolve_slide_placeholder_rect(&d, s, &sph), rect)
		}
	}
	testing.expect(t, found)

	// Moving the layout placeholder moves it on the slide that inherits it.
	moved := deck.Box_Rect{2_000_000, 2_000_000, 4_000_000, 3_000_000}
	testing.expect(t, deck.set_master_object_rect(&d, ph, moved, ALICE).changed)
	s = deck.slide_by_id(&d, added.slide)
	for &sph in s.placeholders {
		if sph.kind == .Picture { testing.expect_value(t, sph.field.rect, moved) }
	}
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	s = deck.slide_by_id(&d, added.slide)
	for &sph in s.placeholders {
		if sph.kind == .Picture { testing.expect_value(t, sph.field.rect, rect) }
	}

	// The master's title moves every inheriting slide title.
	title_ph: dagda.Object_Id
	for mph in d.masters[0].placeholders { if mph.kind == .Title { title_ph = mph.id } }
	new_title := deck.Box_Rect{500_000, 300_000, 9_000_000, 900_000}
	testing.expect(t, deck.set_master_object_rect(&d, title_ph, new_title, ALICE).changed)
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&d, order[1])).rect, new_title)
	// The title slide's layout places its own title.
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&d, order[0])).rect, deck.layout_placement(.Title_Slide).title)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&d, order[1])).rect, deck.DEFAULT_TITLE_RECT)

	// A master holds one placeholder of a kind; invalid rects are refused.
	_, again := deck.insert_placeholder(&d, master_id(&d), .Title, {}, ALICE)
	testing.expect_value(t, again.err, deck.Error.Invalid_Position)
	_, off := deck.insert_placeholder(&d, u64(id), .Body, {99_000_000, 0, 10, 10}, ALICE)
	testing.expect_value(t, off.err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_master_object_rect(&d, ph, {0, 0, 0, 10}, ALICE).err, deck.Error.Invalid_Position)

	// At most MAX_PLACEHOLDERS on a layout.
	for {
		_, r := deck.insert_placeholder(&d, u64(id), .Body, {}, ALICE)
		if r.err != .None {
			testing.expect_value(t, r.err, deck.Error.Deck_Full)
			break
		}
	}
	_, l = deck.find_layout(&d, id)
	testing.expect_value(t, len(l.placeholders), deck.MAX_PLACEHOLDERS)
}

@(test)
test_master_text_style_reaches_every_slide :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	title_ph: dagda.Object_Id
	for mph in d.masters[0].placeholders { if mph.kind == .Title { title_ph = mph.id } }
	red := deck.ink_value({200, 20, 30, 255})
	edit := deck.Text_Style_Edit{family = "DejaVu Serif", size = u16(4400), ink = red, bold = true}
	res := deck.set_text_style(&d, title_ph, 0, edit, ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	for sid in order[:2] {
		s := deck.slide_by_id(&d, sid)
		rc := deck.resolve_character(&d, s, 0, {}, is_placeholder = true, ph_kind = .Title)
		testing.expect_value(t, rc.family, "DejaVu Serif")
		testing.expect_value(t, rc.size, u16(4400))
		testing.expect_value(t, rc.color, dagda.Color{200, 20, 30, 255})
		testing.expect(t, rc.bold)
		// The body is untouched.
		body := deck.resolve_character(&d, s, 0, {}, is_placeholder = true, ph_kind = .Body)
		testing.expect_value(t, body.size, u16(2200))
	}
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	s := deck.slide_by_id(&d, order[0])
	rc := deck.resolve_character(&d, s, 0, {}, is_placeholder = true, ph_kind = .Title)
	testing.expect_value(t, rc.size, u16(3600))
	testing.expect(t, !rc.bold)

	// Strikethrough, like bold, is part of the placeholder's look.
	testing.expect(t, deck.set_text_style(&d, title_ph, 0, {strikethrough = true}, ALICE).changed)
	look := deck.slide_title_look(&d, s)
	testing.expect(t, look.strikethrough)
	testing.expect_value(t, deck.look_bits(look), deck.STRIKETHROUGH)
	testing.expect(t, deck.resolve_character(&d, s, 0, {}, is_placeholder = true, ph_kind = .Title).strikethrough)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, !deck.slide_title_look(&d, s).strikethrough)

	// Every level at once, and bad values.
	testing.expect(t, deck.set_text_style(&d, title_ph, -1, {size = u16(1000)}, ALICE).changed)
	for lvl in d.masters[0].title_style { testing.expect_value(t, lvl.character.size, u16(1000)) }
	testing.expect_value(t, deck.set_text_style(&d, title_ph, 9, {size = u16(1000)}, ALICE).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_text_style(&d, title_ph, 0, {size = u16(50000)}, ALICE).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_text_style(&d, title_ph, 0, {ink = 0x7700_0000}, ALICE).err, deck.Error.Invalid_Position)

	// A layout placeholder's own level overrides the master for its slides.
	tc := find_layout_named(&d, "Title Slide")
	_, l := deck.find_layout(&d, tc)
	sub := l.placeholders[1].id
	testing.expect(t, deck.set_text_style(&d, sub, 0, {ink = deck.ink_scheme(.Accent1)}, ALICE).changed)
	added, _ := deck.add_slide_layout(&d, "Cover", ALICE, tc)
	cs := deck.slide_by_id(&d, added.slide)
	got := deck.resolve_character(&d, cs, 0, {}, is_placeholder = true, ph_kind = .Subtitle, ph_index = 1)
	testing.expect_value(t, got.color, deck.resolve_scheme_color(&d.masters[0], l, .Accent1))
}

@(test)
test_apply_master_theme_and_background :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	testing.expect(t, deck.apply_master_theme(&d, master_id(&d), .Ocean, ALICE).changed)
	testing.expect_value(t, d.theme, deck.Theme.Ocean)
	testing.expect_value(t, d.masters[0].theme_hint, u8(deck.Theme.Ocean))
	s := deck.slide_by_id(&d, order[1])
	testing.expect_value(t, deck.resolve_background(&d, s).color, deck.palette(.Ocean).background)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, d.theme, deck.Theme.Office_Light)
	testing.expect_value(t, deck.apply_master_theme(&d, master_id(&d), deck.Theme(9), ALICE).err, deck.Error.Invalid_Theme)

	// A set_theme after a master edit makes that edit's undo conflict.
	testing.expect(t, deck.apply_master_theme(&d, master_id(&d), .Sand, ALICE).changed)
	testing.expect(t, deck.set_theme(&d, .Slate, BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)

	// Backgrounds: a layout may inherit, a master may not.
	tl := find_layout_named(&d, "Title and Content")
	green := deck.solid_background(deck.color_from_rgba({10, 200, 10, 255}))
	testing.expect(t, deck.set_master_background(&d, u64(tl), green, ALICE).changed)
	testing.expect_value(t, deck.resolve_background(&d, s).color, dagda.Color{10, 200, 10, 255})
	testing.expect(t, deck.set_master_background(&d, u64(tl), {kind = .Inherit}, ALICE).changed)
	testing.expect_value(t, deck.set_master_background(&d, master_id(&d), {kind = .Inherit}, ALICE).err, deck.Error.Invalid_Position)
	testing.expect(t, deck.set_master_background(&d, master_id(&d), deck.picture_background({}), ALICE, PNG).changed)
	testing.expect_value(t, deck.resolve_background(&d, s).kind, deck.Background_Kind.Picture)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	// Redo still has the picture.
	testing.expect(t, deck.picture_by_hash(&d, deck.picture_hash(PNG)) != nil)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
}

@(test)
test_master_art_insert_edit_and_limits :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	shape := deck.Art_Object{kind = .Shape, shape = {kind = .Rectangle, rect = {0, 0, 1_000_000, 500_000}, fill = deck.color_scheme(.Accent1), outline = deck.color_transparent()}}
	sid, res := deck.insert_art(&d, master_id(&d), shape, ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	s := deck.slide_by_id(&d, order[1])
	art := deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art), 1)
	testing.expect(t, deck.set_art_text(&d, sid, "Confidential", ALICE).changed)
	_, a := deck.art_object(&d, sid)
	testing.expect(t, a.shape.has_text)
	testing.expect_value(t, string(a.shape.text.text), "Confidential")
	testing.expect(t, deck.set_art_colors(&d, sid, deck.color_from_rgba({1, 2, 3, 255}), {}, ALICE).changed)
	_, a = deck.art_object(&d, sid)
	testing.expect_value(t, a.shape.fill.rgba, dagda.Color{1, 2, 3, 255})
	testing.expect(t, deck.set_master_object_rect(&d, sid, {100, 100, 200_000, 200_000}, ALICE).changed)

	tl := find_layout_named(&d, "Title and Content")
	box := deck.Art_Object{kind = .Text_Box, box = {field = {rect = {0, 6_000_000, 3_000_000, 400_000}}, default_size = 1200}}
	bid, bres := deck.insert_art(&d, u64(tl), box, ALICE)
	testing.expect_value(t, bres.err, deck.Error.None)
	testing.expect(t, deck.set_art_text(&d, bid, "Company", ALICE).changed)
	_, b := deck.art_object(&d, bid)
	testing.expect_value(t, string(b.box.field.text), "Company")
	testing.expect_value(t, b.box.field.info.role, deck.ROLE_TEXT_BOX)

	pic := deck.Art_Object{kind = .Shape, shape = {kind = .Picture, rect = {0, 0, 500_000, 500_000}}}
	pid, pres := deck.insert_art(&d, u64(tl), pic, ALICE, PNG)
	testing.expect_value(t, pres.err, deck.Error.None)
	testing.expect(t, deck.picture_by_hash(&d, deck.picture_hash(PNG)) != nil)
	testing.expect_value(t, len(deck.resolve_art(&d, s).layout_art), 2)

	// Text only goes in text boxes, rectangles and ellipses.
	testing.expect_value(t, deck.set_art_text(&d, pid, "no", ALICE).err, deck.Error.Invalid_Position)

	// Delete the picture, undo, then a new edit drops the redo: the picture
	// is still kept by history.
	testing.expect(t, deck.delete_master_object(&d, pid, ALICE).changed)
	testing.expect(t, deck.picture_by_hash(&d, deck.picture_hash(PNG)) != nil)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, len(deck.resolve_art(&d, s).layout_art), 2)

	// At most MAX_ART_OBJECTS on a master.
	for {
		_, r := deck.insert_art(&d, master_id(&d), shape, ALICE)
		if r.err != .None {
			testing.expect_value(t, r.err, deck.Error.Deck_Full)
			break
		}
	}
	testing.expect_value(t, len(d.masters[0].art), deck.MAX_ART_OBJECTS)
}

@(test)
test_master_edits_survive_save_and_reopen :: proc(t: ^testing.T) {
	d: deck.Deck
	_, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	id, _ := deck.add_layout(&d, master_id(&d), "Photo", ALICE)
	deck.insert_placeholder(&d, u64(id), .Picture, {1_000_000, 1_000_000, 3_000_000, 3_000_000}, ALICE)
	title_ph: dagda.Object_Id
	for mph in d.masters[0].placeholders { if mph.kind == .Title { title_ph = mph.id } }
	deck.set_text_style(&d, title_ph, 0, {family = "DejaVu Serif", ink = deck.ink_value({200, 0, 0, 255})}, ALICE)
	art := deck.Art_Object{kind = .Text_Box, box = {field = {rect = {0, 6_000_000, 3_000_000, 400_000}}, default_size = 1200}}
	bid, _ := deck.insert_art(&d, master_id(&d), art, ALICE)
	deck.set_art_text(&d, bid, "Footer art", ALICE)
	deck.add_slide_layout(&d, "On photo", ALICE, id)

	saved, serr := deck.save(&d)
	if !testing.expect_value(t, serr, deck.Codec_Error.None) { return }
	defer delete(saved)
	reopened: deck.Deck
	if !testing.expect_value(t, deck.load(&reopened, saved), deck.Codec_Error.None) { return }
	defer deck.destroy(&reopened)
	testing.expect(t, master_bytes_equal(&d.masters[0], &reopened.masters[0]))
	again, _ := deck.save(&reopened)
	defer delete(again)
	testing.expect(t, string(again) == string(saved))
}

@(test)
test_restored_slide_whose_layout_was_deleted_takes_another :: proc(t: ^testing.T) {
	d: deck.Deck
	_, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	two := find_layout_named(&d, "Two Content")
	added, _ := deck.add_slide_layout(&d, "Columns", ALICE, two)
	testing.expect_value(t, deck.delete_slide(&d, added.slide, ALICE), deck.Error.None)
	testing.expect(t, deck.delete_layout(&d, two, BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	if !testing.expect(t, s != nil) { return }
	_, l := deck.find_layout(&d, s.layout_id)
	testing.expect(t, l != nil)
	// Bob's delete still undoes: the restored slide is on another layout.
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
}

@(test)
test_unedited_master_looks_like_the_theme :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	for theme in deck.Theme {
		testing.expect(t, deck.set_theme(&d, theme, ALICE).err == .None)
		for sid in order[:2] {
			s := deck.slide_by_id(&d, sid)
			title, body := deck.slide_title_look(&d, s), deck.slide_body_look(&d, s)
			testing.expect_value(t, title, deck.Placeholder_Look{color = deck.palette(theme).title, scale = 1})
			testing.expect_value(t, body, deck.Placeholder_Look{color = deck.palette(theme).body, scale = 1})
		}
	}
	// A new default font is still no master font.
	testing.expect(t, deck.set_default_font(&d, "DejaVu Serif", ALICE).changed)
	testing.expect_value(t, deck.slide_title_look(&d, deck.slide_by_id(&d, order[0])).family, "")

	// The master's title style shows on every slide's look.
	title_ph: dagda.Object_Id
	for mph in d.masters[0].placeholders { if mph.kind == .Title { title_ph = mph.id } }
	testing.expect(t, deck.set_text_style(&d, title_ph, 0, {family = "Liberation Mono", size = u16(7200), ink = deck.ink_value({1, 2, 3, 255}), italic = true}, ALICE).changed)
	for sid in order[:2] {
		look := deck.slide_title_look(&d, deck.slide_by_id(&d, sid))
		testing.expect_value(t, look, deck.Placeholder_Look{color = {1, 2, 3, 255}, family = "Liberation Mono", scale = 2, italic = true})
	}
}

// A slide added on a new layout and then undone does not block undoing the
// layout for the same author, whose redo brings the layout back first;
// another author's undone slide still does.
@(test)
test_undo_add_layout_after_its_slide_is_undone :: proc(t: ^testing.T) {
	d: deck.Deck
	_, ok := two_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	before := layout_count(&d)
	id, res := deck.add_layout(&d, master_id(&d), "Photo Page", ALICE)
	testing.expect_value(t, res.err, deck.Error.None)
	added, err := deck.add_slide_layout(&d, "Photo", ALICE, id)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, layout_count(&d), before)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	if !testing.expect(t, s != nil) { return }
	testing.expect_value(t, s.layout_id, id)

	// Bob's slide on Alice's layout, undone by Bob: Alice's undo of the
	// layout would strand it.
	_, err = deck.add_slide_layout(&d, "Agent photo", BOB, id)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None) // Alice's slide
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
}
