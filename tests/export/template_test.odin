package export_test

import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// The three templates tests/fixtures/templates/make_templates.py writes.
@(private = "file")
MIDNIGHT :: #load("../fixtures/templates/midnight.pptx", []u8)
@(private = "file")
DAYLIGHT :: #load("../fixtures/templates/daylight.pptx", []u8)
@(private = "file")
DUO :: #load("../fixtures/templates/duo.pptx", []u8)

@(private = "file")
open_template :: proc(t: ^testing.T, bytes: []u8, d: ^deck.Deck, report: ^exporter.Import_Report) -> bool {
	if !testing.expect(t, exporter.import_pptx_report(d, bytes, report), "template imports") { return false }
	return testing.expect(t, report.template, "the file's template is used")
}

@(private = "file")
nth :: proc(d: ^deck.Deck, i: int) -> ^deck.Slide {
	return deck.slide_by_id(d, d.order[i])
}

@(private = "file")
layout_named :: proc(m: ^deck.Master, name: string) -> ^deck.Layout {
	for &l in m.layouts { if deck.name_string(&l.name) == name { return &l } }
	return nil
}

@(private = "file")
rgb :: proc(hex: u32) -> dagda.Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), 255}
}

@(private = "file")
level_char :: proc(d: ^deck.Deck, s: ^deck.Slide, kind: deck.Placeholder_Type, index: u32, level: u8 = 0) -> deck.Resolved_Character {
	return deck.resolve_character(d, s, level, {}, is_placeholder = true, ph_kind = kind, ph_index = index)
}

@(private = "file")
field_text :: proc(f: ^deck.Field) -> string { return string(f.text) }

@(private = "file")
placeholder :: proc(s: ^deck.Slide, kind: deck.Placeholder_Type, index: u32) -> ^deck.Slide_Placeholder {
	for &p in s.placeholders { if p.present && p.kind == kind && p.index == index { return &p } }
	return nil
}

// The theme's colour scheme, colour map and fonts become the master's,
// with its background picture, title and body text styles and art.
@(test)
midnight_master_theme_and_styles :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	if !open_template(t, MIDNIGHT, &d, &report) { return }
	testing.expect_value(t, len(d.masters), 1)
	testing.expect_value(t, report.masters, 1)
	testing.expect_value(t, report.layouts, 4)
	m := &d.masters[0]
	testing.expect_value(t, deck.name_string(&m.name), "Midnight")
	testing.expect_value(t, m.colors[deck.Scheme_Slot.Dk1], rgb(0x141824))
	testing.expect_value(t, m.colors[deck.Scheme_Slot.Accent1], rgb(0xF2A93B))
	// bg1 shows dk1: a dark theme.
	testing.expect_value(t, m.color_map[deck.Color_Role.Bg1], deck.Scheme_Slot.Dk1)
	testing.expect_value(t, m.color_map[deck.Color_Role.Tx1], deck.Scheme_Slot.Lt1)
	testing.expect_value(t, deck.font_name(&d.fonts, m.major_font), "Liberation Sans")
	testing.expect_value(t, m.background.kind, deck.Background_Kind.Picture)
	testing.expect(t, deck.picture_by_hash(&d, m.background.image) != nil, "background picture kept")
	// Logo picture and accent rule.
	testing.expect_value(t, len(m.art), 2)
	if len(m.art) == 2 {
		testing.expect_value(t, m.art[0].shape.kind, deck.Shape_Kind.Picture)
		testing.expect_value(t, m.art[0].shape.rect, deck.Box_Rect{11_201_400, 228_600, 685_800, 685_800})
		testing.expect_value(t, m.art[1].shape.kind, deck.Shape_Kind.Line)
	}
	// Title style: accent1, 40 pt bold, the major font.
	testing.expect_value(t, m.title_style[0].character.size, 4000)
	// Body levels 1 to 3: 24, 20, 18 pt with a bullet.
	testing.expect_value(t, m.body_style[0].character.size, 2400)
	testing.expect_value(t, m.body_style[1].character.size, 2000)
	testing.expect_value(t, m.body_style[2].character.size, 1800)
	testing.expect(t, m.body_style[1].paragraph.mask & deck.PARA_BULLET != 0, "body level 2 has a bullet")
	names := [?]string{"Title Slide", "Title and Content", "Section Header", "Blank"}
	kinds := [?]deck.Layout_Kind{.Title_Slide, .Title_and_Content, .Section_Header, .Blank}
	testing.expect_value(t, len(m.layouts), 4)
	for name, i in names {
		if i >= len(m.layouts) { break }
		testing.expect_value(t, deck.name_string(&m.layouts[i].name), name)
		testing.expect_value(t, m.layouts[i].kind, kinds[i])
	}
	// The import notes the gradient band.
	testing.expect_value(t, exporter.import_report_count(&report), 1)
	testing.expect_value(t, report.notes[.Gradient_Fill].count, 1)
}

// Slides take their layout, and their placeholders their look from the
// layout and master: size and colour by level, place when the slide has
// none of its own.
@(test)
midnight_slides_inherit :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	if !open_template(t, MIDNIGHT, &d, &report) { return }
	testing.expect_value(t, d.count, 4)
	m := &d.masters[0]
	s1 := nth(&d, 0)
	_, l1 := deck.slide_master_layout(&d, s1)
	testing.expect(t, l1 != nil && deck.name_string(&l1.name) == "Title Slide", "slide 1 on Title Slide")
	testing.expect_value(t, field_text(&s1.placeholders[deck.TITLE_SLOT].field), "Quarterly Review")
	title := level_char(&d, s1, .Title, 0)
	testing.expect_value(t, title.size, 5400)
	testing.expect_value(t, title.color, rgb(0xF2A93B))
	testing.expect(t, title.bold, "title bold from the master")
	// Title Slide hides the master's art and draws its own band.
	art := deck.resolve_art(&d, s1)
	testing.expect_value(t, len(art.master_art), 0)
	testing.expect_value(t, len(art.layout_art), 1)
	bg := deck.resolve_background(&d, s1)
	testing.expect_value(t, bg.kind, deck.Background_Kind.Picture)

	s2 := nth(&d, 1)
	testing.expect_value(t, len(deck.resolve_art(&d, s2).master_art), 2)
	body := placeholder(s2, .Object, 1)
	if !testing.expect(t, body != nil, "content placeholder filled") { return }
	testing.expect(t, strings.contains(field_text(&body.field), "• Revenue up 12%"), "bullet written")
	testing.expect(t, strings.contains(field_text(&body.field), "\n  • Strong in the north"), "level 2 bullet indented")
	testing.expect_value(t, body.has_rect, false)
	b1 := level_char(&d, s2, .Object, 1, 0)
	testing.expect_value(t, b1.size, 2400)
	testing.expect_value(t, b1.color, rgb(0xC9D1E0))
	testing.expect_value(t, level_char(&d, s2, .Object, 1, 1).size, 2000)
	// Section Header has a background of its own: bg2, which shows dk2.
	s3 := nth(&d, 2)
	bg3 := deck.resolve_background(&d, s3)
	testing.expect_value(t, bg3.kind, deck.Background_Kind.Solid)
	testing.expect_value(t, bg3.color, rgb(0x232A3B))
	// A title with a place of its own keeps it; the rest inherit.
	s4 := nth(&d, 3)
	p4 := &s4.placeholders[deck.TITLE_SLOT]
	testing.expect_value(t, p4.has_rect, true)
	testing.expect_value(t, p4.field.rect, deck.Box_Rect{1_066_800, 304_800, 6_096_000, 914_400})
	testing.expect_value(t, s2.placeholders[deck.TITLE_SLOT].has_rect, false)
	_ = m
}

// Heading and body fonts come from the font scheme; a layout's title in
// white over its title bar; a pattern strip is noted; a custom layout
// keeps its name and its idx-matched placeholder.
@(test)
daylight_fonts_title_bar_and_custom_layout :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	if !open_template(t, DAYLIGHT, &d, &report) { return }
	m := &d.masters[0]
	testing.expect_value(t, deck.font_name(&d.fonts, m.major_font), "Liberation Serif")
	testing.expect_value(t, deck.font_name(&d.fonts, m.minor_font), "Liberation Sans")
	testing.expect_value(t, d.fonts.default_family, m.minor_font)
	testing.expect_value(t, len(m.art), 1)
	if len(m.art) == 1 {
		testing.expect_value(t, m.art[0].kind, deck.Art_Kind.Text_Box)
		testing.expect_value(t, field_text(&m.art[0].box.field), "DAYLIGHT")
	}
	s2 := nth(&d, 1)
	title := level_char(&d, s2, .Title, 0)
	testing.expect_value(t, title.color, rgb(0xFFFFFF))
	testing.expect_value(t, title.family_index, m.major_font)
	testing.expect_value(t, title.size, 3600)
	// The editor, thumbnails, Present and PDF draw it in the heading font,
	// and the body in the deck's default font, which is the body font.
	testing.expect_value(t, deck.slide_title_look(&d, s2).family, "Liberation Serif")
	testing.expect_value(t, deck.slide_body_look(&d, s2).family, "")
	for r in deck.title_field(s2).format.runs { testing.expect_value(t, r.style.family, 0) }
	testing.expect_value(t, len(deck.resolve_art(&d, s2).layout_art), 1)
	testing.expect_value(t, deck.resolve_background(&d, s2).color, rgb(0xFFFFFF))
	// Two Content: two placeholders by idx.
	s3 := nth(&d, 2)
	testing.expect(t, placeholder(s3, .Object, 1) != nil && placeholder(s3, .Object, 2) != nil, "both columns")
	testing.expect_value(t, report.notes[.Pattern_Fill].count, 1)
	quote := layout_named(m, "Quote")
	if !testing.expect(t, quote != nil, "Quote layout") { return }
	testing.expect_value(t, quote.kind, deck.Layout_Kind.Custom)
	s4 := nth(&d, 3)
	_, l4 := deck.slide_master_layout(&d, s4)
	testing.expect(t, l4 == quote, "slide 4 on Quote")
	p := placeholder(s4, .Body, 13)
	if !testing.expect(t, p != nil, "quote text in body 13") { return }
	testing.expect_value(t, field_text(&p.field), "Light is the first of painters.")
	q := level_char(&d, s4, .Body, 13)
	testing.expect_value(t, q.italic, true)
	testing.expect_value(t, q.size, 3200)
	testing.expect_value(t, q.family_index, m.major_font)
}

// Two masters, each with its own theme and layouts; slides on each; a
// group on the second taken apart into its shapes, placed by the group's
// child transform, and its shadow noted.
@(test)
duo_two_masters :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	if !open_template(t, DUO, &d, &report) { return }
	if !testing.expect_value(t, len(d.masters), 2) { return }
	testing.expect_value(t, deck.name_string(&d.masters[1].name), "Duo Dark")
	testing.expect_value(t, deck.name_string(&d.masters[1].layouts[0].name), "Dark Title")
	m2, _ := deck.slide_master_layout(&d, nth(&d, 2))
	testing.expect(t, m2 == &d.masters[1], "slide 3 on the second master")
	m1, _ := deck.slide_master_layout(&d, nth(&d, 1))
	testing.expect(t, m1 == &d.masters[0], "slide 2 on the first master")
	art := d.masters[1].art[:]
	testing.expect_value(t, len(art), 2)
	if len(art) == 2 {
		testing.expect_value(t, art[0].shape.rect, deck.Box_Rect{10_668_000, 5_486_400, 1_066_800, 914_400})
		testing.expect_value(t, art[1].shape.rect, deck.Box_Rect{10_934_700, 5_715_000, 533_400, 457_200})
		testing.expect_value(t, art[1].shape.kind, deck.Shape_Kind.Ellipse)
	}
	testing.expect_value(t, report.notes[.Group].count, 1)
	testing.expect_value(t, report.notes[.Effect].count, 1)
	testing.expect_value(t, deck.resolve_background(&d, nth(&d, 3)).color, rgb(0x0B0F19))
	testing.expect_value(t, level_char(&d, nth(&d, 3), .Title, 0).color, rgb(0x22D3EE))
	testing.expect_value(t, level_char(&d, nth(&d, 1), .Title, 0).color, rgb(0x2563EB))
}

// A deck VisiDeck exported itself comes back on the built-in masters and
// layouts, with nothing to report.
@(test)
own_export_keeps_built_in_template :: proc(t: ^testing.T) {
	src: deck.Deck
	testing.expect_value(t, deck.init(&src, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&src)
	data, err := exporter.export_pptx_bytes(&src)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	testing.expect(t, exporter.import_pptx_report(&d, data, &report), "imports")
	testing.expect_value(t, report.template, false)
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	testing.expect_value(t, len(d.masters), len(src.masters))
	testing.expect_value(t, len(d.masters[0].layouts), len(src.masters[0].layouts))
	// And an imported template survives VisiDeck's own round trip: export
	// to PPTX of masters is later work, but the slides' text comes back.
	tpl: deck.Deck
	defer deck.destroy(&tpl)
	if !testing.expect(t, exporter.import_pptx(&tpl, MIDNIGHT), "template imports") { return }
	again, again_err := exporter.export_pptx_bytes(&tpl)
	defer delete(again)
	if !testing.expect_value(t, again_err, exporter.Error.None) { return }
	back: deck.Deck
	defer deck.destroy(&back)
	testing.expect(t, exporter.import_pptx(&back, again), "and imports again")
	testing.expect_value(t, back.count, tpl.count)
	testing.expect_value(t, field_text(&nth(&back, 1).placeholders[deck.TITLE_SLOT].field), "Highlights")
}

// Report lines: counted, singular or plural, with the first place.
@(test)
report_lines :: proc(t: ^testing.T) {
	r: exporter.Import_Report
	exporter.import_report_add(&r, .Gradient_Fill, "on layout \"Title Slide\"")
	exporter.import_report_add(&r, .Gradient_Fill, "on slide 3")
	exporter.import_report_add(&r, .Effect, "on slide 2")
	exporter.import_report_add(nil, .Effect, "ignored")
	buf: [256]u8
	testing.expect_value(t, exporter.import_report_count(&r), 2)
	testing.expect_value(t, exporter.import_report_line(&r, .Gradient_Fill, buf[:]), "2 gradient fills drawn in one colour (first on layout \"Title Slide\")")
	testing.expect_value(t, exporter.import_report_line(&r, .Effect, buf[:]), "1 shadow, glow or other effect left off (on slide 2)")
	testing.expect_value(t, exporter.import_report_summary(&r, buf[:]), "Imported from PowerPoint with 2 differences")
}
