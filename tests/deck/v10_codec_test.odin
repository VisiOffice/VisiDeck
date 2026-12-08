package deck_test

import "core:hash"
import "core:os"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

// Helper: populate a deck exercising every v10 section, record, and Decision 1 reserved field.
@(private = "file")
build_rich_v10_deck :: proc(t: ^testing.T, d: ^deck.Deck) {
	testing.expect_value(t, deck.init(d, {"Cover Title", "Main Slide"}), deck.Error.None)

	// Decision 1: 4:3 custom slide size (triggers SLSZ section).
	d.slide_width = 9_144_000
	d.slide_height = 6_858_000

	// FONT section.
	fam1, ok1 := deck.intern_font(&d.fonts, "Liberation Sans")
	fam2, ok2 := deck.intern_font(&d.fonts, "Liberation Serif")
	testing.expect(t, ok1 && ok2)
	d.fonts.default_family = fam1

	// Embed two pictures in d.pictures so master, layout, slide bg, shape, and picture placeholder can reference them.
	png1 := #load("../fixtures/shape-tile.png", []u8)
	jpg1 := #load("../fixtures/shape-tile.jpg", []u8)
	h_png := deck.picture_hash(png1)
	h_jpg := deck.picture_hash(jpg1)
	p1_copy := make([]u8, len(png1), d.allocator)
	copy(p1_copy, png1)
	p2_copy := make([]u8, len(jpg1), d.allocator)
	copy(p2_copy, jpg1)
	d.pictures.allocator = d.allocator
	append(&d.pictures, deck.Picture{hash = h_png, bytes = p1_copy, validation = .Verified})
	append(&d.pictures, deck.Picture{hash = h_jpg, bytes = p2_copy, validation = .Verified})

	// Master 0 customization: custom theme_hint, fonts, prompt on placeholder, master art (shape + text box),
	// layout with color_map_override, picture background, layout art.
	m := &d.masters[0]
	m.theme_hint = deck.THEME_HINT_CUSTOM
	m.major_font = fam2
	m.minor_font = fam1
	m.placeholders[0].locked = true
	m.placeholders[0].has_prompt = true
	m.placeholders[0].prompt_text, _ = deck.clone_text("Click to add title", d.allocator)
	m.placeholders[0].body_props = {valign = .Middle, has_insets = true, insets = {1000, 2000, 3000, 4000}}
	m.placeholders[0].levels[0] = {
		paragraph = {
			mask         = deck.PARA_ALIGN | deck.PARA_LINE_SPACING | deck.PARA_SPACE,
			align        = .Center,
			line_spacing = 1150,
			space_before = 200,
			space_after  = 300,
		},
		character = {
			bits         = deck.BOLD | deck.STRIKETHROUGH,
			bits_mask    = deck.BOLD | deck.STRIKETHROUGH,
			family       = deck.FONT_SCHEME_MAJOR,
			size         = 4000,
			ink          = deck.ink_scheme(.Tx1, -1000),
			highlight    = deck.ink_scheme(.Accent2, 2000),
			char_spacing = -50,
		},
	}

	// Master art: picture shape + text box.
	art_sh_name, _ := deck.name_from_string("Master Logo")
	append(&m.art, deck.Art_Object{
		kind = .Shape,
		shape = {
			id            = 1 << 45,
			revision      = 1,
			kind          = .Picture,
			rect          = {100_000, 100_000, 500_000, 500_000},
			fill          = deck.color_transparent(),
			outline       = deck.color_transparent(),
			image         = h_png,
			locked        = true,
			name          = art_sh_name,
			hidden        = false,
		},
	})
	art_tb_text, _ := deck.clone_text("Master Watermark", d.allocator)
	append(&m.art, deck.Art_Object{
		kind = .Text_Box,
		box = {
			field = {
				info = {id = (1 << 45) + 1, role = deck.ROLE_TEXT_BOX},
				rect = {200_000, 6_000_000, 2_000_000, 400_000},
				text = art_tb_text,
			},
			live         = true,
			default_size = 1200,
			body_props   = {valign = .Bottom},
			locked       = true,
		},
	})

	// Layout 0: color map override + picture background + layout art shape with text.
	l0 := &m.layouts[0]
	l0.show_master_shapes = false
	l0.has_color_map_override = true
	l0.color_map_override = deck.DARK_COLOR_MAP
	l0.background = {
		kind  = .Picture,
		fit   = .Fit,
		color = deck.color_scheme(.Bg2, 500, 255),
		image = h_jpg,
	}
	lart_txt, _ := deck.clone_text("Badge", d.allocator)
	append(&l0.art, deck.Art_Object{
		kind = .Shape,
		shape = {
			id            = (1 << 45) + 2,
			revision      = 1,
			kind          = .Ellipse,
			rect          = {7_000_000, 100_000, 1_500_000, 800_000},
			fill          = deck.color_scheme(.Accent1),
			outline       = deck.color_from_rgba({0, 0, 0, 255}),
			outline_width = 12_700,
			has_text      = true,
			text = {
				text         = lart_txt,
				default_size = 1400,
				body_props   = {valign = .Middle},
			},
		},
	})

	// Deck HDRF section.
	d.footer = {
		flags       = deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO | deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_DONT_SHOW_ON_TITLE,
		date_format = .Long,
	}
	d.footer.date_text, _ = deck.clone_text("2026-12-08", d.allocator)
	d.footer.footer_text, _ = deck.clone_text("Confidential", d.allocator)

	// Deck gude section (within 4:3 width 9_144_000).
	d.grid_spacing = 228_600
	d.guides.allocator = d.allocator
	append(&d.guides, deck.Guide{orientation = .Vertical, position = 4_572_000})
	append(&d.guides, deck.Guide{orientation = .Horizontal, position = 3_429_000})

	// Slide 1: hidden, custom solid bg, footer override, title/body names & hidden, shape with formatted Shape_Text,
	// Text_Box with body_props & name/hidden, and two extra Slide_Placeholders (Object + Picture with image)
	// interleaved in z-order.
	s1 := &d.slides[1]
	s1.hidden = true
	s1.show_master_shapes = false
	s1.background = {kind = .Solid, color = deck.color_from_rgba({240, 245, 250, 255})}
	s1.has_footer_override = true
	s1.footer = {flags = deck.FOOTER_SHOW_FOOTER, date_format = .Short_EU}
	s1.footer.footer_text, _ = deck.clone_text("Slide 2 Note", d.allocator)
	deck.title_ph(s1).locked = true
	deck.title_ph(s1).hidden = true
	deck.title_ph(s1).body_props = {valign = .Top, has_insets = true, insets = {50, 50, 50, 50}}
	deck.title_ph(s1).name, _ = deck.name_from_string("Custom Headline")
	deck.body_ph(s1).name, _ = deck.name_from_string("Main Copy")

	// Set extended formatting on slide 1 title (highlight, char_spacing, strikethrough, justify, numbered list).
	deck.title_field(s1).format.runs.allocator = d.allocator
	deck.title_field(s1).format.paragraphs.allocator = d.allocator
	deck.title_field(s1).format.aligns.allocator = d.allocator
	append(&deck.title_field(s1).format.runs, deck.Run{
		start = 0,
		end   = 4,
		style = {
			bits         = deck.STRIKETHROUGH,
			bits_mask    = deck.BOLD | deck.STRIKETHROUGH, // explicit clear BOLD, set STRIKETHROUGH
			family       = fam2,
			size         = 3200,
			ink          = deck.ink_scheme(.Accent1, 1500),
			highlight    = deck.ink_value({255, 255, 0, 255}),
			char_spacing = 120,
		},
	})
	append(&deck.title_field(s1).format.paragraphs, deck.Paragraph_Entry{
		paragraph = 0,
		style = {
			mask         = deck.PARA_MASK_ALL,
			align        = .Justify,
			bullet_kind  = .Arabic,
			level        = 2,
			margin_left  = 914_400,
			indent       = -228_600,
			line_spacing = 1500,
			space_before = 400,
			space_after  = 800,
		},
	})

	// Shape with formatted Shape_Text, locked, named, hidden.
	sh_id := deck.fresh_shape_id(d)
	d.shape_ids[u64(sh_id)] = true
	d.shape_cursor = u64(sh_id) + 1
	sh_txt, _ := deck.clone_text("Inside Box", d.allocator)
	sh_fmt: deck.Formatting
	sh_fmt.runs.allocator = d.allocator
	sh_fmt.paragraphs.allocator = d.allocator
	sh_fmt.aligns.allocator = d.allocator
	append(&sh_fmt.runs, deck.Run{start = 0, end = 6, style = {bits = deck.BOLD, bits_mask = deck.BOLD, family = fam1, size = 1800}})
	sh_name, _ := deck.name_from_string("Callout Rect")
	s1.shapes.allocator = d.allocator
	append(&s1.shapes, deck.Shape{
		id            = sh_id,
		revision      = 1,
		kind          = .Rectangle,
		rect          = {500_000, 1_000_000, 3_000_000, 1_500_000},
		fill          = deck.color_scheme(.Accent1, -500, 230),
		outline       = deck.color_from_rgba({10, 20, 30, 255}),
		outline_width = 25_400,
		corner_radius = 100_000,
		locked        = true,
		name          = sh_name,
		hidden        = true,
		has_text      = true,
		text = {
			text         = sh_txt,
			format       = sh_fmt,
			default_size = 1800,
			body_props   = {valign = .Middle, has_insets = true, insets = {100, 100, 100, 100}},
		},
	})

	// Independent Text_Box.
	tb_id := deck.fresh_shape_id(d)
	d.shape_ids[u64(tb_id)] = true
	d.shape_cursor = u64(tb_id) + 1
	tb_txt, _ := deck.clone_text("Floating Note", d.allocator)
	tb_name, _ := deck.name_from_string("Note Box")
	s1.boxes.allocator = d.allocator
	append(&s1.boxes, deck.Text_Box{
		field = {
			info = {id = tb_id, role = deck.ROLE_TEXT_BOX},
			rect = {4_000_000, 4_000_000, 2_500_000, 900_000},
			text = tb_txt,
		},
		live         = true,
		default_size = 1600,
		body_props   = {valign = .Bottom},
		locked       = true,
		name         = tb_name,
		hidden       = false,
	})

	// Explicit layer order: sh_id, title, tb_id, body.
	s1.layers.allocator = d.allocator
	append(&s1.layers, sh_id, deck.title_field(s1).info.id, tb_id, deck.body_field(s1).info.id)

	// Two extra placeholders: one anchored at very back (0), one anchored right after title!
	ph1_id := deck.fresh_shape_id(d)
	d.shape_ids[u64(ph1_id)] = true
	d.shape_cursor = u64(ph1_id) + 1
	ph2_id := deck.fresh_shape_id(d)
	d.shape_ids[u64(ph2_id)] = true
	d.shape_cursor = u64(ph2_id) + 1

	ph1_txt, _ := deck.clone_text("Second column content", d.allocator)
	ph1_name, _ := deck.name_from_string("Right Column")
	ph2_name, _ := deck.name_from_string("Hero Photo")
	append(&s1.placeholders, deck.Slide_Placeholder{
		field = {
			info = {id = ph1_id, role = deck.ROLE_PLACEHOLDER},
			rect = {4_500_000, 2_000_000, 4_000_000, 3_000_000},
			text = ph1_txt,
		},
		kind         = .Object,
		index        = 2,
		has_rect     = true,
		body_props   = {valign = .Top},
		locked       = true,
		name         = ph1_name,
		hidden       = false,
	})
	append(&s1.placeholders, deck.Slide_Placeholder{
		field = {
			info = {id = ph2_id, role = deck.ROLE_PLACEHOLDER},
			rect = {500_000, 3_500_000, 2_000_000, 2_000_000},
		},
		kind         = .Picture,
		index        = 3,
		has_rect     = true,
		has_image    = true,
		image        = h_png,
		name         = ph2_name,
		hidden       = true,
	})
	// The first sits at the back of the slide, the second directly above the title.
	testing.expect(t, deck.prepare_layers(s1, d.allocator, 2))
	inject_at(&s1.layers, 0, ph1_id)
	inject_at(&s1.layers, deck.layer_index(s1, deck.title_field(s1).info.id) + 1, ph2_id)

	// Ensure slide 0 rects fit in 4:3 width 9_144_000 (title/body rects on slide 0 inherit).
	deck.title_ph(d.slides[0]).has_rect = false
	deck.body_ph(d.slides[0]).has_rect = false
	// Adjust master/layout placeholder rects to fit within 4:3 slide width (9_144_000).
	for &mph in m.placeholders {
		if i64(mph.rect.x) + i64(mph.rect.width) > 9_144_000 {
			mph.rect.x = min(mph.rect.x, 500_000)
			mph.rect.width = min(mph.rect.width, 8_000_000)
		}
	}
	for &l in m.layouts {
		for &lph in l.placeholders {
			if lph.has_rect && i64(lph.rect.x) + i64(lph.rect.width) > 9_144_000 {
				lph.rect.x = min(lph.rect.x, 500_000)
				lph.rect.width = min(lph.rect.width, 8_000_000)
			}
		}
	}
}

@(test)
test_v10_full_round_trip_and_byte_identical_resave :: proc(t: ^testing.T) {
	d: deck.Deck
	build_rich_v10_deck(t, &d)
	defer deck.destroy(&d)

	bytes1, err1 := deck.save(&d)
	if !testing.expect_value(t, err1, deck.Codec_Error.None) { return }
	defer delete(bytes1)

	reloaded: deck.Deck
	if !testing.expect_value(t, deck.load(&reloaded, bytes1), deck.Codec_Error.None) { return }
	defer deck.destroy(&reloaded)

	// Verify SLSZ, FONT, HDRF, gude, MSTR, SLDS, ASET round-tripped faithfully.
	testing.expect_value(t, reloaded.slide_width, i32(9_144_000))
	testing.expect_value(t, reloaded.slide_height, i32(6_858_000))
	testing.expect_value(t, reloaded.fonts.count, u8(2))
	testing.expect_value(t, reloaded.fonts.default_family, u8(1))
	testing.expect_value(t, len(reloaded.masters), 1)
	testing.expect_value(t, reloaded.masters[0].theme_hint, deck.THEME_HINT_CUSTOM)
	testing.expect_value(t, string(reloaded.masters[0].placeholders[0].prompt_text), "Click to add title")
	testing.expect_value(t, len(reloaded.masters[0].art), 2)
	testing.expect_value(t, len(reloaded.masters[0].layouts[0].art), 1)
	testing.expect_value(t, string(reloaded.footer.footer_text), "Confidential")
	testing.expect_value(t, reloaded.grid_spacing, i32(228_600))
	testing.expect_value(t, len(reloaded.guides), 2)
	testing.expect_value(t, len(reloaded.pictures), 2)

	rs1 := &reloaded.slides[1]
	testing.expect(t, rs1.hidden)
	testing.expect(t, !rs1.show_master_shapes)
	testing.expect_value(t, rs1.background.kind, deck.Background_Kind.Solid)
	testing.expect(t, rs1.has_footer_override)
	testing.expect_value(t, string(rs1.footer.footer_text), "Slide 2 Note")
	testing.expect(t, deck.title_ph(rs1).locked && deck.title_ph(rs1).hidden)
	testing.expect_value(t, deck.name_string(&deck.title_ph(rs1).name), "Custom Headline")
	testing.expect_value(t, deck.name_string(&deck.body_ph(rs1).name), "Main Copy")
	testing.expect_value(t, len(deck.title_field(rs1).format.runs), 1)
	testing.expect_value(t, deck.title_field(rs1).format.runs[0].style.char_spacing, i16(120))
	testing.expect_value(t, deck.title_field(rs1).format.runs[0].style.highlight, deck.ink_value({255, 255, 0, 255}))
	testing.expect_value(t, len(deck.title_field(rs1).format.paragraphs), 1)
	testing.expect_value(t, deck.title_field(rs1).format.paragraphs[0].style.align, deck.Paragraph_Align.Justify)
	testing.expect_value(t, deck.title_field(rs1).format.paragraphs[0].style.bullet_kind, deck.Bullet_Kind.Arabic)
	testing.expect_value(t, len(rs1.shapes), 1)
	testing.expect(t, rs1.shapes[0].has_text && rs1.shapes[0].locked && rs1.shapes[0].hidden)
	testing.expect_value(t, string(rs1.shapes[0].text.text), "Inside Box")
	testing.expect_value(t, deck.name_string(&rs1.shapes[0].name), "Callout Rect")
	testing.expect_value(t, len(rs1.boxes), 1)
	testing.expect(t, rs1.boxes[0].locked && !rs1.boxes[0].hidden)
	testing.expect_value(t, deck.name_string(&rs1.boxes[0].name), "Note Box")
	testing.expect_value(t, len(deck.extra_placeholders(rs1)), 2)
	testing.expect_value(t, string(deck.extra_placeholders(rs1)[0].field.text), "Second column content")
	testing.expect_value(t, deck.name_string(&deck.extra_placeholders(rs1)[0].name), "Right Column")
	testing.expect(t, deck.extra_placeholders(rs1)[1].has_image && deck.extra_placeholders(rs1)[1].hidden)
	testing.expect_value(t, deck.name_string(&deck.extra_placeholders(rs1)[1].name), "Hero Photo")

	// Saving the unmodified reloaded v10 deck MUST be byte-identical!
	testing.expect(t, deck.VERIFY_V10_SAVE, "write-side v10 reparse check must be enabled in test builds")
	bytes2, err2 := deck.save(&reloaded)
	if !testing.expect_value(t, err2, deck.Codec_Error.None) { return }
	defer delete(bytes2)
	testing.expect_value(t, len(bytes2), len(bytes1))
	testing.expect_value(t, string(bytes2), string(bytes1))

	// stage_save / finish_staged_save must also produce byte-identical output!
	staged, serr := deck.stage_save(&reloaded)
	if !testing.expect_value(t, serr, deck.Codec_Error.None) { return }
	defer deck.release_staged_save(&staged)
	testing.expect_value(t, deck.finish_staged_save(&staged), deck.Codec_Error.None)
	testing.expect_value(t, string(staged.data), string(bytes1))
}

@(test)
test_v10_sections_accepted_in_any_order :: proc(t: ^testing.T) {
	d: deck.Deck
	build_rich_v10_deck(t, &d)
	defer deck.destroy(&d)

	canonical, err := deck.save(&d)
	if !testing.expect_value(t, err, deck.Codec_Error.None) { return }
	defer delete(canonical)

	// Extract all top-level sections and reverse their order, then reseal CRC.
	Sec :: struct { tag: [4]u8, payload: []u8 }
	secs: [dynamic]Sec
	defer delete(secs)
	at := deck.FORMAT_HEADER_SIZE
	end := len(canonical) - deck.FORMAT_CHECKSUM_SIZE
	for at < end {
		tag := [4]u8{canonical[at], canonical[at + 1], canonical[at + 2], canonical[at + 3]}
		n := int(deck.get_u32(canonical, at + 4))
		append(&secs, Sec{tag = tag, payload = canonical[at + 8 : at + 8 + n]})
		at += 8 + n
	}
	testing.expect(t, len(secs) == 7, "rich deck should emit all 7 sections (SLSZ, FONT, MSTR, HDRF, SLDS, gude, ASET)")

	reordered := make([]u8, len(canonical))
	defer delete(reordered)
	copy(reordered[:deck.FORMAT_HEADER_SIZE], canonical[:deck.FORMAT_HEADER_SIZE])
	p := deck.FORMAT_HEADER_SIZE
	for i := len(secs) - 1; i >= 0; i -= 1 {
		s := secs[i]
		p += copy(reordered[p:], s.tag[:])
		p = deck.put_u32(reordered, p, u32(len(s.payload)))
		p += copy(reordered[p:], s.payload)
	}
	deck.put_u32(reordered, p, hash.crc32(reordered[:p]))

	loaded: deck.Deck
	if !testing.expect_value(t, deck.load(&loaded, reordered), deck.Codec_Error.None) { return }
	defer deck.destroy(&loaded)

	// Re-saving writes canonical order and matches canonical byte-for-byte.
	resaved, rerr := deck.save(&loaded)
	if !testing.expect_value(t, rerr, deck.Codec_Error.None) { return }
	defer delete(resaved)
	testing.expect_value(t, string(resaved), string(canonical))
}

@(test)
test_v10_fixtures_migrate_and_resave_byte_identically :: proc(t: ^testing.T) {
	fixtures := [?]string{
		"tests/fixtures/four-slides-v1.vdeck",
		"tests/fixtures/four-slides-v2.vdeck",
		"tests/fixtures/six-slides-v2.vdeck",
		"tests/fixtures/two-slides-body-v2.vdeck",
		"tests/fixtures/text-box-v8.vdeck",
	}
	for path in fixtures {
		raw, rerr := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, rerr == nil, "failed to read fixture %s", path) { continue }
		defer delete(raw)

		d1: deck.Deck
		if !testing.expectf(t, deck.load(&d1, raw) == .None, "failed to load fixture %s", path) { continue }
		defer deck.destroy(&d1)

		// Synthesized master with the seven built-in layouts.
		testing.expect_value(t, len(d1.masters), 1)
		testing.expect_value(t, len(d1.masters[0].layouts), 7)

		v10_bytes, serr := deck.save(&d1)
		if !testing.expect_value(t, serr, deck.Codec_Error.None) { continue }
		defer delete(v10_bytes)
		testing.expect_value(t, deck.get_u32(v10_bytes, 8), u32(deck.FORMAT_VERSION))

		d2: deck.Deck
		if !testing.expect_value(t, deck.load(&d2, v10_bytes), deck.Codec_Error.None) { continue }
		defer deck.destroy(&d2)

		// Verify identical slides, IDs, rects, text, shapes, boxes, and layers.
		o1, c1 := deck.slide_order(&d1)
		o2, c2 := deck.slide_order(&d2)
		testing.expect_value(t, c2, c1)
		for i in 0 ..< c1 {
			testing.expect_value(t, o2[i], o1[i])
			s1 := deck.slide_by_id(&d1, o1[i])
			s2 := deck.slide_by_id(&d2, o2[i])
			testing.expect_value(t, s2.layout, s1.layout)
			testing.expect_value(t, s2.layout_id, s1.layout_id)
			testing.expect_value(t, string(deck.title_field(s2).text), string(deck.title_field(s1).text))
			testing.expect_value(t, string(deck.body_field(s2).text), string(deck.body_field(s1).text))
			testing.expect_value(t, string(s2.notes.text), string(s1.notes.text))
			testing.expect_value(t, deck.title_field(s2).rect, deck.title_field(s1).rect)
			testing.expect_value(t, deck.body_field(s2).rect, deck.body_field(s1).rect)
			testing.expect_value(t, deck.resolve_background(&d2, s2), deck.resolve_background(&d1, s1))
			testing.expect_value(t, len(s2.shapes), len(s1.shapes))
			testing.expect_value(t, len(s2.boxes), len(s1.boxes))
		}

		// Re-saving the unmodified v10 deck is byte-identical.
		v10_again, aerr := deck.save(&d2)
		if !testing.expect_value(t, aerr, deck.Codec_Error.None) { continue }
		defer delete(v10_again)
		testing.expect_value(t, string(v10_again), string(v10_bytes))
	}
}

@(test)
test_v10_duplicate_slide_and_undo_redo_preserve_all_fields :: proc(t: ^testing.T) {
	d: deck.Deck
	build_rich_v10_deck(t, &d)
	defer deck.destroy(&d)

	order, _ := deck.slide_order(&d)
	src_id := order[1]
	src := deck.slide_by_id(&d, src_id)

	dup_snap, derr := deck.duplicate_slide(&d, src_id, PERSON)
	if !testing.expect_value(t, derr, deck.Error.None) { return }
	dup := deck.slide_by_id(&d, dup_snap.slide)
	testing.expect(t, dup != nil && dup.id != src.id)
	testing.expect_value(t, dup.layout_id, src.layout_id)
	testing.expect_value(t, dup.hidden, src.hidden)
	testing.expect_value(t, dup.show_master_shapes, src.show_master_shapes)
	testing.expect_value(t, dup.background, src.background)
	testing.expect_value(t, dup.has_footer_override, src.has_footer_override)
	testing.expect_value(t, string(dup.footer.footer_text), string(src.footer.footer_text))
	testing.expect_value(t, deck.name_string(&deck.title_ph(dup).name), deck.name_string(&deck.title_ph(src).name))
	testing.expect_value(t, deck.name_string(&deck.body_ph(dup).name), deck.name_string(&deck.body_ph(src).name))
	testing.expect_value(t, deck.placeholder_meta(deck.title_ph(dup)), deck.placeholder_meta(deck.title_ph(src)))
	testing.expect_value(t, deck.placeholder_meta(deck.body_ph(dup)), deck.placeholder_meta(deck.body_ph(src)))
	testing.expect_value(t, len(dup.shapes), 1)
	testing.expect(t, dup.shapes[0].id != src.shapes[0].id && dup.shapes[0].has_text)
	testing.expect_value(t, string(dup.shapes[0].text.text), "Inside Box")
	testing.expect_value(t, len(deck.extra_placeholders(dup)), 2)
	testing.expect(t, deck.extra_placeholders(dup)[0].field.info.id != deck.extra_placeholders(src)[0].field.info.id)
	testing.expect_value(t, string(deck.extra_placeholders(dup)[0].field.text), "Second column content")
	testing.expect_value(t, deck.layer_index(dup, deck.extra_placeholders(dup)[0].field.info.id), 0)
	testing.expect_value(t, deck.layer_index(dup, deck.extra_placeholders(dup)[1].field.info.id), deck.layer_index(dup, deck.title_field(dup).info.id) + 1)
	testing.expect(t, deck.extra_placeholders(dup)[1].has_image)

	// Save/reload with duplicated slide works cleanly (no duplicate IDs).
	saved, serr := deck.save(&d)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	delete(saved)

	// Undo & redo duplicate_slide cleanly (no leaks, preserves extra placeholders).
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(&d), 2)
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(&d), 3)
	restored := deck.slide_by_id(&d, dup_snap.slide)
	testing.expect(t, restored != nil && len(deck.extra_placeholders(restored)) == 2)
}

@(test)
test_v10_slide_and_object_clipboard_and_picture_gc :: proc(t: ^testing.T) {
	src: deck.Deck
	build_rich_v10_deck(t, &src)
	defer deck.destroy(&src)

	src_order, _ := deck.slide_order(&src)
	src_slide := deck.slide_by_id(&src, src_order[1])

	// 1. Cross-deck copy_slide / paste_slide:
	// Destination has different layout IDs and no fonts/pictures yet.
	clip_slide, cerr := deck.copy_slide(&src, src_slide.id)
	if !testing.expect_value(t, cerr, deck.Codec_Error.None) { return }
	defer delete(clip_slide)

	dst: deck.Deck
	testing.expect_value(t, deck.init(&dst, {"Dest 1", "Dest 2"}), deck.Error.None)
	defer deck.destroy(&dst)
	dst_order, _ := deck.slide_order(&dst)

	pasted_snap, perr := deck.paste_slide(&dst, dst_order[0], clip_slide, PERSON)
	if !testing.expect_value(t, perr, deck.Error.None) { return }
	pasted := deck.slide_by_id(&dst, pasted_snap.slide)
	testing.expect(t, pasted != nil)
	// Matched destination Title and Content layout by (kind, name).
	testing.expect_value(t, pasted.layout_id, dst.masters[0].layouts[0].id)
	testing.expect(t, pasted.hidden)
	testing.expect(t, !pasted.show_master_shapes)
	testing.expect_value(t, string(pasted.footer.footer_text), "Slide 2 Note")
	testing.expect_value(t, deck.name_string(&deck.title_ph(pasted).name), "Custom Headline")
	testing.expect_value(t, len(deck.extra_placeholders(pasted)), 2)
	testing.expect_value(t, deck.layer_index(pasted, deck.extra_placeholders(pasted)[1].field.info.id), deck.layer_index(pasted, deck.title_field(pasted).info.id) + 1)
	testing.expect(t, pasted.shapes[0].has_text && string(pasted.shapes[0].text.text) == "Inside Box")
	// Picture referenced by Picture extra_placeholder was copied into dst.pictures!
	testing.expect(t, deck.picture_by_hash(&dst, deck.extra_placeholders(pasted)[1].image) != nil)
	// Fonts remapped into dst.fonts!
	testing.expect(t, dst.fonts.count >= 2)

	// Verify dst saves and reloads cleanly.
	dst_saved, dserr := deck.save(&dst)
	testing.expect_value(t, dserr, deck.Codec_Error.None)
	delete(dst_saved)

	// 2. copy_objects / paste_objects: select shape (with Shape_Text & locked=true),
	//    title placeholder, and populated Picture extra placeholder!
	sel_ids := [?]dagda.Object_Id{
		deck.extra_placeholders(src_slide)[0].field.info.id, // Object placeholder -> Text_Box
		src_slide.shapes[0].id,                        // Rectangle with Shape_Text -> Shape
		deck.extra_placeholders(src_slide)[1].field.info.id, // Picture placeholder -> Shape.Picture
	}
	clip_objs, oerr := deck.copy_objects(&src, src_slide.id, sel_ids[:])
	if !testing.expect_value(t, oerr, deck.Codec_Error.None) { return }
	defer delete(clip_objs)

	dst2: deck.Deck
	testing.expect_value(t, deck.init(&dst2, {"Fresh 1", "Fresh 2"}), deck.Error.None)
	defer deck.destroy(&dst2)
	d2_order, _ := deck.slide_order(&dst2)
	inserted: [8]dagda.Object_Id
	n, pa_err := deck.paste_objects(&dst2, d2_order[0], clip_objs, PERSON, inserted[:])
	if !testing.expect_value(t, pa_err, deck.Error.None) { return }
	testing.expect_value(t, n, 3)

	target_slide := deck.slide_by_id(&dst2, d2_order[0])
	// First pasted: Object placeholder became Text_Box with locked=false.
	tb := deck.text_box(target_slide, inserted[0])
	testing.expect(t, tb != nil && !tb.locked && string(tb.field.text) == "Second column content")
	// Second pasted: Rectangle shape kept Shape_Text, locked cleared to false.
	_, sh1, _ := deck.find_shape(&dst2, inserted[1])
	testing.expect(t, sh1 != nil && !sh1.locked && sh1.has_text && string(sh1.text.text) == "Inside Box")
	// Third pasted: Picture placeholder became Shape.Picture with image copied!
	_, sh2, _ := deck.find_shape(&dst2, inserted[2])
	testing.expect(t, sh2 != nil && sh2.kind == .Picture && !sh2.locked)
	testing.expect(t, deck.picture_by_hash(&dst2, sh2.image) != nil)

	// Undo paste_objects cleanly.
	testing.expect_value(t, deck.undo(&dst2, PERSON).err, deck.Error.None)

	// 3. Picture GC: retains pictures referenced by master art, layout bg, and slide placeholder; drops unused.
	// Mutate a dummy extra hash entry in src.pictures and verify collect_pictures removes it while keeping live ones.
	fake_bytes := make([]u8, 4, src.allocator)
	fake_hash := deck.Image_Hash{0 = 9, 1 = 9, 2 = 9}
	append(&src.pictures, deck.Picture{hash = fake_hash, bytes = fake_bytes, validation = .Verified})
	testing.expect_value(t, len(src.pictures), 3)
	deck.collect_pictures(&src)
	testing.expect_value(t, len(src.pictures), 2)
	testing.expect(t, deck.picture_by_hash(&src, fake_hash) == nil)
}

@(test)
test_v10_slide_size_enforced_on_edits_and_pastes :: proc(t: ^testing.T) {
	// Create a 4:3 deck (9,144,000 x 6,858,000) and reload via SLSZ.
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	d.slide_width = 9_144_000
	for &mph in d.masters[0].placeholders {
		mph.rect = deck.clamp_rect_to_slide(mph.rect, d.slide_width, d.slide_height)
	}
	for &l in d.masters[0].layouts {
		for &lph in l.placeholders {
			if lph.has_rect {
				lph.rect = deck.clamp_rect_to_slide(lph.rect, d.slide_width, d.slide_height)
			}
		}
	}
	file, serr := deck.save(&d)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	defer delete(file)

	e: deck.Deck
	testing.expect_value(t, deck.load(&e, file), deck.Codec_Error.None)
	defer deck.destroy(&e)
	testing.expect_value(t, e.slide_width, i32(9_144_000))

	o, _ := deck.slide_order(&e)
	s := deck.slide_by_id(&e, o[1])
	off_slide := deck.Box_Rect{10_000_000, 100_000, 1_000_000, 500_000}

	// Moving title, inserting a shape, or inserting a text box outside 4:3 bounds is rejected.
	move_res := deck.set_box_rect(&e, deck.target_of(deck.field_snapshot(s, deck.title_field(s))), off_slide, PERSON)
	testing.expect_value(t, move_res.err, deck.Error.Invalid_Position)
	testing.expect(t, !move_res.changed)

	_, sh_err := deck.insert_shape(&e, o[1], {kind = .Rectangle, rect = off_slide, fill = deck.color_from_rgba({10, 20, 30, 255})}, PERSON)
	testing.expect_value(t, sh_err, deck.Error.Invalid_Position)

	_, tb_err := deck.insert_text_box(&e, o[1], off_slide, PERSON)
	testing.expect_value(t, tb_err, deck.Error.Invalid_Position)

	// Pasting a slide from a 16:9 deck with objects at x=10,000,000 clamps them into 4:3 bounds.
	wide: deck.Deck
	testing.expect_value(t, deck.init(&wide, {"Wide 1", "Wide 2"}), deck.Error.None)
	defer deck.destroy(&wide)
	wo, _ := deck.slide_order(&wide)
	ws := deck.slide_by_id(&wide, wo[1])
	testing.expect(t, deck.set_box_rect(&wide, deck.target_of(deck.field_snapshot(ws, deck.title_field(ws))), off_slide, PERSON).changed)
	sh_id, is_err := deck.insert_shape(&wide, wo[1], {kind = .Rectangle, rect = {11_000_000, 200_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255})}, PERSON)
	testing.expect_value(t, is_err, deck.Error.None)
	tb_id, itb_err := deck.insert_text_box(&wide, wo[1], {100_000, 200_000, 500_000, 400_000}, PERSON)
	testing.expect_value(t, itb_err, deck.Error.None)

	clip_slide, cs_err := deck.copy_slide(&wide, wo[1])
	testing.expect_value(t, cs_err, deck.Codec_Error.None)
	defer delete(clip_slide)
	pasted_snap, ps_err := deck.paste_slide(&e, o[1], clip_slide, PERSON)
	testing.expect_value(t, ps_err, deck.Error.None)
	ps := deck.slide_by_id(&e, pasted_snap.slide)
	testing.expect(t, deck.valid_rect_for_deck(&e, deck.title_field(ps).rect))
	testing.expect(t, deck.valid_rect_for_deck(&e, ps.shapes[0].rect))
	testing.expect(t, deck.valid_rect_for_deck(&e, ps.boxes[0].field.rect))

	// Pasting widely spaced objects from a 16:9 deck into a 4:3 deck also clamps all rects into bounds.
	sel := [2]dagda.Object_Id{tb_id, sh_id}
	clip_objs, co_err := deck.copy_objects(&wide, wo[1], sel[:])
	testing.expect_value(t, co_err, deck.Codec_Error.None)
	defer delete(clip_objs)
	inserted: [4]dagda.Object_Id
	n_pasted, po_err := deck.paste_objects(&e, o[0], clip_objs, PERSON, inserted[:])
	testing.expect_value(t, po_err, deck.Error.None)
	testing.expect_value(t, n_pasted, 2)

	file2, serr2 := deck.save(&e)
	testing.expect_value(t, serr2, deck.Codec_Error.None)
	defer delete(file2)
	f: deck.Deck
	testing.expect_value(t, deck.load(&f, file2), deck.Codec_Error.None)
	deck.destroy(&f)
}

@(test)
test_v10_layout_switch_keeps_unique_keys_and_stable_main_body :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[0]) // Title Slide: body is Subtitle(1)
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s, deck.body_field(s))), "Keep subtitle", PERSON).changed)

	// Add an extra Body(1) anchored at the very back (written before Subtitle(1) on wire).
	id := deck.fresh_shape_id(&d)
	testing.expect(t, deck.reserve_shape_ids(&d, 1))
	d.shape_ids[u64(id)] = true
	d.shape_cursor = u64(id) + 1
	extra_txt, _ := deck.clone_text("Extra body", d.allocator)
	append(&s.placeholders, deck.Slide_Placeholder{
		field = {info = {id = id, role = deck.ROLE_PLACEHOLDER}, rect = deck.DEFAULT_BODY_RECT, text = extra_txt},
		kind = .Body, index = 1, has_rect = true,
	})

	file, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(file)

	// Reload: Subtitle(1) must remain the primary body and keep its text visible!
	e: deck.Deck
	testing.expect_value(t, deck.load(&e, file), deck.Codec_Error.None)
	defer deck.destroy(&e)
	o2, _ := deck.slide_order(&e)
	s2 := deck.slide_by_id(&e, o2[0])
	testing.expect_value(t, deck.body_ph(s2).kind, deck.Placeholder_Type.Subtitle)
	testing.expect_value(t, string(deck.body_field(s2).text), "Keep subtitle")
	testing.expect_value(t, len(deck.extra_placeholders(s2)), 1)
	testing.expect_value(t, deck.extra_placeholders(s2)[0].kind, deck.Placeholder_Type.Body)
	testing.expect_value(t, string(deck.extra_placeholders(s2)[0].field.text), "Extra body")

	// Switching to Title and Content and saving must keep keys unique and reopen cleanly.
	testing.expect(t, deck.apply_layout(&e, o2[0], .Title_and_Content, PERSON).changed)
	mid_file, mid_err := deck.save(&e)
	testing.expect_value(t, mid_err, deck.Codec_Error.None)
	defer delete(mid_file)
	mid_deck: deck.Deck
	testing.expect_value(t, deck.load(&mid_deck, mid_file), deck.Codec_Error.None)
	deck.destroy(&mid_deck)

	// Switching back to Title Slide must also keep keys unique and preserve Subtitle(1) as main body.
	testing.expect(t, deck.apply_layout(&e, o2[0], .Title_Slide, PERSON).changed)
	file2, err2 := deck.save(&e)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	defer delete(file2)
	f: deck.Deck
	testing.expect_value(t, deck.load(&f, file2), deck.Codec_Error.None)
	defer deck.destroy(&f)
	o3, _ := deck.slide_order(&f)
	s3 := deck.slide_by_id(&f, o3[0])
	testing.expect_value(t, deck.body_ph(s3).kind, deck.Placeholder_Type.Subtitle)
	testing.expect_value(t, string(deck.body_field(s3).text), "Keep subtitle")
}

@(test)
test_v10_object_placeholder_becomes_primary_body :: proc(t: ^testing.T) {
	// Spec 1.5: primary Body/Subtitle/Object keeps ROLE_BODY.
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	// Replace Slide 2's Body(1) with an Object(1) placeholder carrying real text.
	deck.body_ph(s).present = false
	id := deck.fresh_shape_id(&d)
	testing.expect(t, deck.reserve_shape_ids(&d, 1))
	d.shape_ids[u64(id)] = true
	d.shape_cursor = u64(id) + 1
	obj_txt, _ := deck.clone_text("Object body content", d.allocator)
	append(&s.placeholders, deck.Slide_Placeholder{
		field = {info = {id = id, role = deck.ROLE_PLACEHOLDER}, rect = deck.DEFAULT_BODY_RECT, text = obj_txt},
		kind = .Object, index = 1, has_rect = true,
	})

	file, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(file)

	reloaded: deck.Deck
	testing.expect_value(t, deck.load(&reloaded, file), deck.Codec_Error.None)
	defer deck.destroy(&reloaded)
	o2, _ := deck.slide_order(&reloaded)
	s2 := deck.slide_by_id(&reloaded, o2[1])
	testing.expect(t, deck.body_ph(s2).present)
	testing.expect_value(t, deck.body_ph(s2).kind, deck.Placeholder_Type.Object)
	testing.expect_value(t, deck.body_ph(s2).index, u32(1))
	testing.expect_value(t, deck.body_field(s2).info.id, id)
	testing.expect_value(t, deck.body_field(s2).info.role, deck.ROLE_BODY)
	testing.expect_value(t, string(deck.body_field(s2).text), "Object body content")
	testing.expect_value(t, len(deck.extra_placeholders(s2)), 0)

	// Re-save is byte-identical.
	file2, err2 := deck.save(&reloaded)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	defer delete(file2)
	testing.expect_value(t, string(file2), string(file))
}

@(test)
test_v10_max_placeholders_cap_enforced :: proc(t: ^testing.T) {
	// 1. Slide with 16 Object placeholders and no Title loads cleanly (Object(10) becomes primary body,
	//    15 remain in extra_placeholders), refuses activating a 17th placeholder, and stays readable.
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	deck.title_ph(s).present = false
	deck.body_ph(s).present = false
	delete(deck.title_field(s).text, d.allocator)
	deck.title_field(s).text = nil
	for i in 0 ..< deck.MAX_PLACEHOLDERS {
		id := deck.fresh_shape_id(&d)
		testing.expect(t, deck.reserve_shape_ids(&d, 1))
		d.shape_ids[u64(id)] = true
		d.shape_cursor = u64(id) + 1
		// Each holds text, so a layout change has to keep it.
		text, _ := deck.clone_text("Kept", d.allocator)
		append(&s.placeholders, deck.Slide_Placeholder{
			field = {info = {id = id, role = deck.ROLE_PLACEHOLDER}, rect = deck.DEFAULT_BODY_RECT, text = text},
			kind = .Object, index = u32(10 + i), has_rect = true,
		})
	}
	file, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(file)

	e: deck.Deck
	testing.expect_value(t, deck.load(&e, file), deck.Codec_Error.None)
	defer deck.destroy(&e)
	o2, _ := deck.slide_order(&e)
	s2 := deck.slide_by_id(&e, o2[1])
	testing.expect(t, !deck.title_ph(s2).present)
	testing.expect(t, deck.body_ph(s2).present)
	testing.expect_value(t, deck.body_ph(s2).kind, deck.Placeholder_Type.Object)
	testing.expect_value(t, deck.body_ph(s2).index, u32(10))
	testing.expect_value(t, len(deck.extra_placeholders(s2)), deck.MAX_PLACEHOLDERS - 1)
	testing.expect_value(t, deck.slide_placeholder_count(s2), deck.MAX_PLACEHOLDERS)

	// Unmodified re-save is byte-identical.
	resaved, rserr := deck.save(&e)
	testing.expect_value(t, rserr, deck.Codec_Error.None)
	testing.expect_value(t, string(resaved), string(file))
	delete(resaved)

	// Typing into the absent stand-in title must be refused with Deck_Full.
	res := deck.commit(&e, deck.target_of(deck.field_snapshot(s2, deck.title_field(s2))), "Typed title", PERSON)
	testing.expect_value(t, res.err, deck.Error.Deck_Full)
	testing.expect(t, !res.changed)

	// Switching layout to Title and Content (would activate title as 17th) is also refused.
	lres := deck.apply_layout(&e, o2[1], .Title_Slide, PERSON)
	testing.expect_value(t, lres.err, deck.Error.Deck_Full)
	testing.expect(t, !lres.changed)

	// Editing the existing Object(10) primary body still succeeds (stays at 16 placeholders).
	bres := deck.commit(&e, deck.target_of(deck.field_snapshot(s2, deck.body_field(s2))), "Edited object", PERSON)
	testing.expect(t, bres.changed)
	file2, err2 := deck.save(&e)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	defer delete(file2)
	f: deck.Deck
	testing.expect_value(t, deck.load(&f, file2), deck.Codec_Error.None)
	deck.destroy(&f)

	// 2. Slide with 15 non-Title/Body placeholders allows activating 1 stand-in (reaching 16),
	//    refuses the 2nd (would be 17), and undo releases the slot back to 15.
	d15: deck.Deck
	testing.expect_value(t, deck.init(&d15, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d15)
	o15, _ := deck.slide_order(&d15)
	s15 := deck.slide_by_id(&d15, o15[1])
	deck.title_ph(s15).present = false
	deck.body_ph(s15).present = false
	delete(deck.title_field(s15).text, d15.allocator)
	deck.title_field(s15).text = nil
	for i in 0 ..< deck.MAX_PLACEHOLDERS - 1 {
		id := deck.fresh_shape_id(&d15)
		testing.expect(t, deck.reserve_shape_ids(&d15, 1))
		d15.shape_ids[u64(id)] = true
		d15.shape_cursor = u64(id) + 1
		append(&s15.placeholders, deck.Slide_Placeholder{
			field = {info = {id = id, role = deck.ROLE_PLACEHOLDER}, rect = deck.DEFAULT_BODY_RECT},
			kind = .Picture, index = u32(20 + i), has_rect = true,
		})
	}
	// First activation succeeds (15 -> 16).
	testing.expect(t, deck.commit(&d15, deck.target_of(deck.field_snapshot(s15, deck.title_field(s15))), "16th", PERSON).changed)
	testing.expect_value(t, deck.slide_placeholder_count(s15), deck.MAX_PLACEHOLDERS)
	// Second activation refused (would be 17).
	testing.expect_value(t, deck.commit(&d15, deck.target_of(deck.field_snapshot(s15, deck.body_field(s15))), "17th", PERSON).err, deck.Error.Deck_Full)
	// Undo releases the 16th slot back to 15 so body activation succeeds.
	testing.expect_value(t, deck.undo(&d15, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_placeholder_count(s15), deck.MAX_PLACEHOLDERS - 1)
	testing.expect(t, deck.commit(&d15, deck.target_of(deck.field_snapshot(s15, deck.body_field(s15))), "Now 16th", PERSON).changed)
	b15, s15err := deck.save(&d15)
	testing.expect_value(t, s15err, deck.Codec_Error.None)
	defer delete(b15)
	r15: deck.Deck
	testing.expect_value(t, deck.load(&r15, b15), deck.Codec_Error.None)
	deck.destroy(&r15)
}

@(test)
test_v10_unknown_ancillary_sections_and_ext_subtags_preserved :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)

	// Attach unknown non-critical Ext_Block sub-tags (sub_tag=0x33, len=2, payload={0xAB, 0xCD})
	// to Master, Layout, Master_Placeholder, Layout_Placeholder, Slide, Title, Shape, and Text_Box,
	// plus an unknown ancillary section ("xtra") on the deck.
	raw_sub := [?]u8{0x33, 2, 0, 0xAB, 0xCD}
	clone_sub :: proc(src: []u8, alloc: ^deck.Deck) -> []u8 {
		b, _ := deck.clone_bytes(src, alloc.allocator)
		return b
	}
	d.masters[0].unknown_ext = clone_sub(raw_sub[:], &d)
	d.masters[0].placeholders[0].unknown_ext = clone_sub(raw_sub[:], &d)
	d.masters[0].layouts[0].unknown_ext = clone_sub(raw_sub[:], &d)
	d.masters[0].layouts[0].placeholders[0].unknown_ext = clone_sub(raw_sub[:], &d)

	o, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, o[1])
	s.unknown_ext = clone_sub(raw_sub[:], &d)
	deck.title_ph(s).unknown_ext = clone_sub(raw_sub[:], &d)
	deck.body_ph(s).unknown_ext = clone_sub(raw_sub[:], &d)

	sh_id, sh_err := deck.insert_shape(&d, o[1], {kind = .Rectangle, rect = {100_000, 100_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({10, 20, 30, 255})}, PERSON)
	testing.expect_value(t, sh_err, deck.Error.None)
	_, sh, _ := deck.find_shape(&d, sh_id)
	sh.unknown_ext = clone_sub(raw_sub[:], &d)

	tb_id, tb_err := deck.insert_text_box(&d, o[1], {200_000, 700_000, 1_000_000, 500_000}, PERSON)
	testing.expect_value(t, tb_err, deck.Error.None)
	tb := deck.text_box(s, tb_id)
	tb.unknown_ext = clone_sub(raw_sub[:], &d)

	anc_raw := [?]u8{1, 2, 3, 4, 5}
	anc_bytes := clone_sub(anc_raw[:], &d)
	d.unknown_sections.allocator = d.allocator
	append(&d.unknown_sections, deck.Unknown_Section{tag = {'x', 't', 'r', 'a'}, payload = anc_bytes})

	bytes1, err1 := deck.save(&d)
	testing.expect_value(t, err1, deck.Codec_Error.None)
	defer delete(bytes1)

	reloaded: deck.Deck
	testing.expect_value(t, deck.load(&reloaded, bytes1), deck.Codec_Error.None)
	defer deck.destroy(&reloaded)

	// Re-save is byte-identical: every unknown ancillary section and ext sub-tag survived!
	bytes2, err2 := deck.save(&reloaded)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	defer delete(bytes2)
	testing.expect_value(t, string(bytes2), string(bytes1))

	testing.expect_value(t, len(reloaded.unknown_sections), 1)
	testing.expect_value(t, reloaded.unknown_sections[0].tag, [4]u8{'x', 't', 'r', 'a'})
	testing.expect_value(t, string(reloaded.unknown_sections[0].payload), string(anc_raw[:]))
	testing.expect_value(t, string(reloaded.masters[0].unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(reloaded.masters[0].placeholders[0].unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(reloaded.masters[0].layouts[0].unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(reloaded.masters[0].layouts[0].placeholders[0].unknown_ext), string(raw_sub[:]))

	o2, _ := deck.slide_order(&reloaded)
	rs := deck.slide_by_id(&reloaded, o2[1])
	testing.expect_value(t, string(rs.unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(deck.title_ph(rs).unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(deck.body_ph(rs).unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(rs.shapes[0].unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(rs.boxes[0].unknown_ext), string(raw_sub[:]))

	// Duplicate slide & undo/redo cleanly preserve and free unknown_ext without leaking.
	dup_snap, derr := deck.duplicate_slide(&reloaded, o2[1], PERSON)
	testing.expect_value(t, derr, deck.Error.None)
	dup := deck.slide_by_id(&reloaded, dup_snap.slide)
	testing.expect_value(t, string(dup.unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(dup.shapes[0].unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, string(dup.boxes[0].unknown_ext), string(raw_sub[:]))
	testing.expect_value(t, deck.undo(&reloaded, PERSON).err, deck.Error.None)
}
