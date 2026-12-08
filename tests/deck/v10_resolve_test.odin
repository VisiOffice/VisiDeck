package deck_test

import "core:math"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
test_v10_resolve_color_map_and_tint :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)

	m := &d.masters[0]
	l := &m.layouts[0]
	s := &d.slides[0]
	s.layout_id = l.id

	// Default Office Light maps Bg1 -> Lt1 (background), Tx1 -> Dk1 (title).
	p := deck.palette(.Office_Light)
	testing.expect_value(t, deck.resolve_scheme_color(m, l, .Bg1), p.background)
	testing.expect_value(t, deck.resolve_scheme_color(m, l, .Tx1), p.title)
	testing.expect_value(t, deck.resolve_scheme_color(m, l, .Tx2), p.body)
	testing.expect_value(t, deck.resolve_scheme_color(m, l, .Accent1), p.accent)

	// Layout color_map_override swaps Bg1 -> Dk1, Tx1 -> Lt1.
	l.has_color_map_override = true
	l.color_map_override = deck.DARK_COLOR_MAP
	testing.expect_value(t, deck.resolve_scheme_color(m, l, .Bg1), p.title)
	testing.expect_value(t, deck.resolve_scheme_color(m, l, .Tx1), p.background)
	testing.expect_value(t, deck.resolve_color(&d, s, deck.color_scheme(.Bg1, 0, 128)), dagda.Color{p.title.r, p.title.g, p.title.b, 128})

	// Tint: -5000 darkens halfway to black, +5000 lightens halfway to white.
	mid := dagda.Color{100, 200, 50, 255}
	dark := deck.apply_tint(mid, -5000)
	testing.expect_value(t, dark, dagda.Color{50, 100, 25, 255})
	light := deck.apply_tint(mid, 5000)
	testing.expect_value(t, light, dagda.Color{178, 228, 153, 255})
	testing.expect_value(t, deck.apply_tint(mid, -10000), dagda.Color{0, 0, 0, 255})
	testing.expect_value(t, deck.apply_tint(mid, 10000), dagda.Color{255, 255, 255, 255})

	// Direct / Transparent / Inherit Color_Value resolution.
	fb := dagda.Color{1, 2, 3, 255}
	testing.expect_value(t, deck.resolve_color(&d, s, deck.color_inherit(), fb), fb)
	testing.expect_value(t, deck.resolve_color(&d, s, deck.color_transparent(), fb), dagda.Color{})
	direct := dagda.Color{10, 20, 30, 200}
	testing.expect_value(t, deck.resolve_color(&d, s, deck.color_from_rgba(direct), fb), direct)
}

@(test)
test_v10_resolve_background_and_art_inheritance :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)

	m := &d.masters[0]
	l := &m.layouts[0]
	s := &d.slides[0]
	s.layout_id = l.id

	// Slide Inherit -> Layout Inherit -> Master Solid(Scheme(Bg1)).
	bg := deck.resolve_background(&d, s)
	testing.expect_value(t, bg.kind, deck.Background_Kind.Solid)
	testing.expect_value(t, bg.color, deck.palette(.Office_Light).background)

	// Layout overrides background with Solid Direct color.
	layout_col := dagda.Color{11, 22, 33, 255}
	l.background = {kind = .Solid, color = deck.color_from_rgba(layout_col)}
	bg = deck.resolve_background(&d, s)
	testing.expect_value(t, bg.kind, deck.Background_Kind.Solid)
	testing.expect_value(t, bg.color, layout_col)

	// Slide overrides layout background with Picture background.
	img := deck.Image_Hash{0 = 1, 1 = 2, 2 = 3}
	letterbox := dagda.Color{44, 55, 66, 255}
	s.background = {kind = .Picture, fit = .Fit, color = deck.color_from_rgba(letterbox), image = img}
	bg = deck.resolve_background(&d, s)
	testing.expect_value(t, bg.kind, deck.Background_Kind.Picture)
	testing.expect_value(t, bg.fit, deck.Background_Fit.Fit)
	testing.expect_value(t, bg.color, letterbox)
	testing.expect_value(t, bg.image, img)

	// Background art visibility flags.
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {id = 9001, kind = .Rectangle, rect = {10, 10, 100, 100}}})
	append(&l.art, deck.Art_Object{kind = .Shape, shape = {id = 9002, kind = .Ellipse, rect = {20, 20, 100, 100}}})

	s.show_master_shapes = true
	l.show_master_shapes = true
	art := deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art), 1)
	testing.expect_value(t, len(art.layout_art), 1)

	// Layout hides master art; layout art still draws.
	l.show_master_shapes = false
	art = deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art), 0)
	testing.expect_value(t, len(art.layout_art), 1)

	// Slide hides background graphics; neither master nor layout art draws.
	l.show_master_shapes = true
	s.show_master_shapes = false
	art = deck.resolve_art(&d, s)
	testing.expect_value(t, len(art.master_art), 0)
	testing.expect_value(t, len(art.layout_art), 0)
}

@(test)
test_v10_resolve_placeholder_matching_and_rect :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)

	m := &d.masters[0]
	l := &m.layouts[0]
	s := &d.slides[0]
	s.layout_id = l.id

	// Add two Object placeholders with indices 2 and 3 to layout 0.
	r2 := deck.Box_Rect{100_000, 200_000, 3_000_000, 2_000_000}
	r3 := deck.Box_Rect{4_000_000, 200_000, 3_000_000, 2_000_000}
	append(&l.placeholders, deck.Layout_Placeholder{id = 9100, kind = .Object, index = 2, has_rect = true, rect = r2})
	append(&l.placeholders, deck.Layout_Placeholder{id = 9101, kind = .Object, index = 3, has_rect = true, rect = r3})

	// 1. Exact (kind, index) match.
	testing.expect_value(t, deck.resolve_placeholder_rect(&d, s, .Object, 3, false, {}), r3)
	// 2. Unique index (when index != 0), even if kind differs (Body with index 2 matches Object index 2).
	testing.expect_value(t, deck.resolve_placeholder_rect(&d, s, .Body, 2, false, {}), r2)
	// 3. First matching kind when index does not match (Object index 99 -> r2).
	testing.expect_value(t, deck.resolve_placeholder_rect(&d, s, .Object, 99, false, {}), r2)
	// 4. Layout has_rect == false falls through to Master placeholder rect (Title (0)).
	testing.expect_value(t, deck.resolve_placeholder_rect(&d, s, .Title, 0, false, {}), deck.DEFAULT_TITLE_RECT)
	// 5. Explicit slide override wins over everything.
	override := deck.Box_Rect{50_000, 60_000, 500_000, 400_000}
	testing.expect_value(t, deck.resolve_placeholder_rect(&d, s, .Object, 3, true, override), override)
}

@(test)
test_v10_resolve_body_props_paragraph_and_character_chain :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)

	fam_major, ok1 := deck.intern_font(&d.fonts, "Georgia")
	fam_minor, ok2 := deck.intern_font(&d.fonts, "Liberation Sans")
	fam_run, ok3 := deck.intern_font(&d.fonts, "DejaVu Sans Mono")
	testing.expect(t, ok1 && ok2 && ok3)

	m := &d.masters[0]
	m.major_font = fam_major
	m.minor_font = fam_minor
	l := &m.layouts[0]
	s := &d.slides[0]
	s.layout_id = l.id

	// Configure inheritance chain on Body placeholder level 1:
	// Master body_style[1]: bold=on, italic=on, size=2000, ink=Tx2, align=Left, line_spacing=1200, space_after=600
	m.body_style[1] = {
		paragraph = {
			mask         = deck.PARA_ALIGN | deck.PARA_LINE_SPACING | deck.PARA_SPACE,
			align        = .Left,
			line_spacing = 1200,
			space_before = 100,
			space_after  = 600,
		},
		character = {
			bits         = deck.BOLD | deck.ITALIC,
			bits_mask    = deck.BOLD | deck.ITALIC,
			family       = deck.FONT_SCHEME_MINOR,
			size         = 2000,
			ink          = deck.ink_scheme(.Tx2),
			char_spacing = 50,
		},
	}
	// Master Body placeholder: sets insets and bullet char, overrides size=2400.
	m.placeholders[1].body_props = {valign = .Middle, has_insets = true, insets = {10, 20, 30, 40}}
	m.placeholders[1].levels[1] = {
		paragraph = {
			mask        = deck.PARA_BULLET | deck.PARA_MARGIN_LEFT,
			bullet_kind = .Char,
			bullet_char = '•',
			margin_left = 457_200,
		},
		character = {
			size = 2400,
		},
	}
	// Layout Body placeholder: overrides valign=Bottom, align=Right, underline=on, highlight=Accent1.
	l.placeholders[1].body_props = {valign = .Bottom}
	l.placeholders[1].levels[1] = {
		paragraph = {
			mask  = deck.PARA_ALIGN,
			align = .Right,
		},
		character = {
			bits      = deck.UNDERLINE,
			bits_mask = deck.UNDERLINE,
			highlight = deck.ink_scheme(.Accent1),
		},
	}

	// Body props: slide has no valign/insets -> valign from layout (.Bottom), insets from master.
	bp := deck.resolve_body_props(&d, s, {}, is_placeholder = true, ph_kind = .Body, ph_index = 1)
	testing.expect_value(t, bp.valign, deck.Text_V_Align.Bottom)
	testing.expect_value(t, bp.insets, [4]i32{10, 20, 30, 40})

	// Shape body props default to Middle + DEFAULT_TEXT_INSETS.
	sbp := deck.resolve_body_props(&d, s, {}, is_placeholder = false, is_shape = true)
	testing.expect_value(t, sbp.valign, deck.Text_V_Align.Middle)
	testing.expect_value(t, sbp.insets, deck.DEFAULT_TEXT_INSETS)

	// Paragraph style merges slide -> layout -> master ph -> master body_style.
	ps := deck.resolve_paragraph_style(
		&d, s, 1,
		{mask = deck.PARA_INDENT, indent = -228_600},
		is_placeholder = true, ph_kind = .Body, ph_index = 1,
	)
	testing.expect_value(t, ps.align, deck.Paragraph_Align.Right)
	testing.expect_value(t, ps.bullet_kind, deck.Bullet_Kind.Char)
	testing.expect_value(t, ps.bullet_char, rune('•'))
	testing.expect_value(t, ps.margin_left, i32(457_200))
	testing.expect_value(t, ps.indent, i32(-228_600))
	testing.expect_value(t, ps.line_spacing, u16(1200))
	testing.expect_value(t, ps.space_before, u16(100))
	testing.expect_value(t, ps.space_after, u16(600))

	// Character style: run explicitly clears BOLD (bits=0, bits_mask=BOLD), sets STRIKETHROUGH and explicit family.
	rc := deck.resolve_character(
		&d, s, 1,
		{
			bits      = deck.STRIKETHROUGH,
			bits_mask = deck.BOLD | deck.STRIKETHROUGH,
			family    = fam_run,
		},
		is_placeholder = true, ph_kind = .Body, ph_index = 1,
	)
	testing.expect(t, !rc.bold, "explicit bits_mask clear must override master bold")
	testing.expect(t, rc.italic, "italic inherited from master body_style")
	testing.expect(t, rc.underline, "underline inherited from layout placeholder")
	testing.expect(t, rc.strikethrough, "strikethrough set by run")
	testing.expect_value(t, rc.family, "DejaVu Sans Mono")
	testing.expect_value(t, rc.family_index, fam_run)
	testing.expect_value(t, rc.size, u16(2400))
	testing.expect_value(t, rc.color, deck.palette(.Office_Light).body)
	testing.expect(t, rc.has_highlight)
	testing.expect_value(t, rc.highlight, deck.palette(.Office_Light).accent)
	testing.expect_value(t, rc.char_spacing, i16(50))

	// Title placeholder resolves FONT_SCHEME_MAJOR to Georgia.
	tc := deck.resolve_character(&d, s, 0, {}, is_placeholder = true, ph_kind = .Title, ph_index = 0)
	testing.expect_value(t, tc.family, "Georgia")
	testing.expect_value(t, tc.family_index, fam_major)
	testing.expect_value(t, tc.size, u16(3600))
	testing.expect_value(t, tc.color, deck.palette(.Office_Light).title)
}

@(test)
test_v10_resolve_shape_contrast_and_text_rect :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)

	s := &d.slides[0]
	p_light := deck.palette(.Office_Light)

	// Decision 7 on Office Light:
	// - Dark fill -> Lt1 (light)
	c_dark := deck.resolve_character(&d, s, 0, {}, is_shape = true, shape_fill = deck.color_from_rgba({20, 20, 20, 255}))
	testing.expect_value(t, c_dark.color, p_light.background)
	// - Scheme Accent1 fill -> Lt1 (light)
	c_acc := deck.resolve_character(&d, s, 0, {}, is_shape = true, shape_fill = deck.color_scheme(.Accent1))
	testing.expect_value(t, c_acc.color, p_light.background)
	// - Light fill -> Tx1 (dark)
	c_light := deck.resolve_character(&d, s, 0, {}, is_shape = true, shape_fill = deck.color_from_rgba({240, 240, 240, 255}))
	testing.expect_value(t, c_light.color, p_light.title)
	// - Transparent fill -> Tx1 (dark on light theme)
	c_trans := deck.resolve_character(&d, s, 0, {}, is_shape = true, shape_fill = deck.color_transparent())
	testing.expect_value(t, c_trans.color, p_light.title)
	// - Explicit ink always wins
	red := dagda.Color{220, 10, 10, 255}
	c_exp := deck.resolve_character(&d, s, 0, {ink = deck.ink_value(red)}, is_shape = true, shape_fill = deck.color_from_rgba({20, 20, 20, 255}))
	testing.expect_value(t, c_exp.color, red)

	// Switch to Office Dark: transparent uses Tx1 (light), light fill uses Dk1 (dark).
	deck.set_theme(&d, .Office_Dark, PERSON)
	p_dark := deck.palette(.Office_Dark)
	cd_trans := deck.resolve_character(&d, s, 0, {}, is_shape = true, shape_fill = deck.color_transparent())
	testing.expect_value(t, cd_trans.color, p_dark.title)
	cd_light := deck.resolve_character(&d, s, 0, {}, is_shape = true, shape_fill = deck.color_from_rgba({245, 245, 245, 255}))
	testing.expect_value(t, cd_light.color, p_dark.background)

	// Shape text wrapping rect: Rectangle vs Ellipse inscribed box.
	bp := deck.Resolved_Body_Props{valign = .Middle, insets = {100, 50, 100, 50}}
	rect_sh := deck.Shape{kind = .Rectangle, rect = {1000, 2000, 4000, 2000}}
	testing.expect_value(t, deck.resolve_shape_text_rect(rect_sh, bp), deck.Box_Rect{1100, 2050, 3800, 1900})

	ell_sh := deck.Shape{kind = .Ellipse, rect = {1000, 2000, 4000, 2000}}
	er := deck.resolve_shape_text_rect(ell_sh, bp)
	want_w := i32(math.round(4000.0 / math.SQRT_TWO)) - 200
	want_h := i32(math.round(2000.0 / math.SQRT_TWO)) - 100
	testing.expect_value(t, er.width, want_w)
	testing.expect_value(t, er.height, want_h)
}

@(test)
test_v10_resolve_header_footer_and_slide_numbers :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Cover", "Content"}), deck.Error.None)
	defer deck.destroy(&d)

	// Add a 3rd slide; mark slide 2 hidden to verify Decision 2 (hidden slides still count).
	_, aerr := deck.add_slide(&d, "Third", PERSON)
	testing.expect_value(t, aerr, deck.Error.None)
	order, count := deck.slide_order(&d)
	testing.expect_value(t, count, 3)

	s0 := deck.slide_by_id(&d, order[0])
	s1 := deck.slide_by_id(&d, order[1])
	s2 := deck.slide_by_id(&d, order[2])
	s1.hidden = true

	// Deck footer with DONT_SHOW_ON_TITLE.
	ft, _ := deck.clone_text("Acme Corp", d.allocator)
	dt, _ := deck.clone_text("2026-12-08", d.allocator)
	d.footer = {
		flags       = deck.FOOTER_SHOW_DATE | deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_DONT_SHOW_ON_TITLE,
		date_format = .ISO,
		date_text   = dt,
		footer_text = ft,
	}

	// Slide 0 is Title Slide -> suppressed by DONT_SHOW_ON_TITLE.
	r0 := deck.resolve_header_footer(&d, s0)
	testing.expect(t, !r0.show_date && !r0.show_footer && !r0.show_slide_number)
	testing.expect_value(t, r0.slide_number, 1)

	// Slide 1 (hidden) is Title and Content -> active, slide_number == 2.
	r1 := deck.resolve_header_footer(&d, s1)
	testing.expect(t, r1.show_date && r1.show_footer && r1.show_slide_number)
	testing.expect_value(t, r1.footer_text, "Acme Corp")
	testing.expect_value(t, r1.slide_number, 2)

	// Slide 2 is 3rd in order -> slide_number == 3 even though slide 1 is hidden.
	r2 := deck.resolve_header_footer(&d, s2)
	testing.expect_value(t, r2.slide_number, 3)

	// Explicit slide override on Title Slide bypasses deck DONT_SHOW_ON_TITLE.
	s0_ft, _ := deck.clone_text("Custom Cover Footer", d.allocator)
	s0.has_footer_override = true
	s0.footer = {flags = deck.FOOTER_SHOW_FOOTER, footer_text = s0_ft}
	r0_ovr := deck.resolve_header_footer(&d, s0)
	testing.expect(t, !r0_ovr.show_date && r0_ovr.show_footer && !r0_ovr.show_slide_number)
	testing.expect_value(t, r0_ovr.footer_text, "Custom Cover Footer")
}
