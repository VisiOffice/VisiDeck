package export_test

import "core:archive/zip"
import "core:fmt"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

// Exporting a deck's masters and layouts: a template imported from
// PowerPoint, exported and imported again, comes back the same.

@(private = "file")
MIDNIGHT :: #load("../fixtures/templates/midnight.pptx", []u8)
@(private = "file")
DAYLIGHT :: #load("../fixtures/templates/daylight.pptx", []u8)
@(private = "file")
DUO :: #load("../fixtures/templates/duo.pptx", []u8)

// Same compares two decks' templates and slides, ignoring IDs and where
// fonts sit in each deck's table (fonts compare by name).
@(private = "file")
Same :: struct {
	t:      ^testing.T,
	a, b:   ^deck.Deck,
	where_: string,
	ok:     bool,
}

@(private = "file")
check :: proc(s: ^Same, cond: bool, what: string, args: ..any, loc := #caller_location) {
	if cond { return }
	s.ok = false
	testing.expectf(s.t, false, "%s: %s", s.where_, fmt.tprintf(what, ..args), loc = loc)
}

@(private = "file")
family :: proc(d: ^deck.Deck, f: u8) -> string {
	switch f {
	case 0: return ""
	case deck.FONT_SCHEME_MAJOR: return "+major"
	case deck.FONT_SCHEME_MINOR: return "+minor"
	}
	return deck.font_name(&d.fonts, f)
}

@(private = "file")
same_character :: proc(s: ^Same, x, y: deck.Character, what: string) {
	fx, fy := x, y
	fx.family, fy.family = 0, 0
	check(s, fx == fy, "%s character %v != %v", what, x, y)
	check(s, family(s.a, x.family) == family(s.b, y.family), "%s font %q != %q", what, family(s.a, x.family), family(s.b, y.family))
}

@(private = "file")
same_styles :: proc(s: ^Same, x, y: deck.Text_Style_List, what: string) {
	for i in 0 ..< deck.MAX_TEXT_LEVELS {
		level := fmt.tprintf("%s level %d", what, i + 1)
		check(s, x[i].paragraph == y[i].paragraph, "%s paragraph %v != %v", level, x[i].paragraph, y[i].paragraph)
		same_character(s, x[i].character, y[i].character, level)
	}
}

@(private = "file")
same_field :: proc(s: ^Same, x, y: ^deck.Field, what: string) {
	check(s, string(x.text) == string(y.text), "%s text %q != %q", what, string(x.text), string(y.text))
	check(s, len(x.format.runs) == len(y.format.runs), "%s %d runs != %d", what, len(x.format.runs), len(y.format.runs))
	if len(x.format.runs) == len(y.format.runs) {
		for r, i in x.format.runs {
			q := y.format.runs[i]
			check(s, r.start == q.start && r.end == q.end, "%s run %d at %d..%d != %d..%d", what, i, r.start, r.end, q.start, q.end)
			same_character(s, r.style, q.style, fmt.tprintf("%s run %d", what, i))
		}
	}
	check(s, len(x.format.paragraphs) == len(y.format.paragraphs), "%s %d paragraph styles != %d", what, len(x.format.paragraphs), len(y.format.paragraphs))
	if len(x.format.paragraphs) == len(y.format.paragraphs) {
		for p, i in x.format.paragraphs { check(s, p == y.format.paragraphs[i], "%s paragraph %v != %v", what, p, y.format.paragraphs[i]) }
	}
}

// Text box insets: none of its own and all four 0 both set the text at
// the box's edges.
@(private = "file")
box_insets :: proc(bp: deck.Text_Body_Props) -> [4]i32 {
	return bp.has_insets ? bp.insets : {}
}

@(private = "file")
same_art :: proc(s: ^Same, ma, mb: ^deck.Master, la, lb: ^deck.Layout, x, y: []deck.Art_Object, what: string) {
	check(s, len(x) == len(y), "%s %d art objects != %d", what, len(x), len(y))
	if len(x) != len(y) { return }
	for i in 0 ..< len(x) {
		p, q := x[i], y[i]
		at := fmt.tprintf("%s art %d", what, i)
		check(s, p.kind == q.kind, "%s kind %v != %v", at, p.kind, q.kind)
		if p.kind != q.kind { continue }
		switch p.kind {
		case .Shape:
			a, b := p.shape, q.shape
			check(s, a.kind == b.kind && a.rect == b.rect, "%s %v %v != %v %v", at, a.kind, a.rect, b.kind, b.rect)
			check(s, a.fill == b.fill && a.outline == b.outline && a.outline_width == b.outline_width, "%s paint %v %v %d != %v %v %d", at, a.fill, a.outline, a.outline_width, b.fill, b.outline, b.outline_width)
			check(s, a.corner_radius == b.corner_radius && a.line_ends == b.line_ends && a.image == b.image, "%s geometry or picture differs", at)
			check(s, a.has_text == b.has_text, "%s has_text %v != %v", at, a.has_text, b.has_text)
			if a.has_text && b.has_text {
				fa, fb := deck.Field{text = a.text.text, format = a.text.format}, deck.Field{text = b.text.text, format = b.text.format}
				same_field(s, &fa, &fb, at)
				check(s, a.text.default_size == b.text.default_size, "%s text size %d != %d", at, a.text.default_size, b.text.default_size)
				ra := deck.resolve_body_props(s.a, nil, a.text.body_props, is_shape = true)
				rb := deck.resolve_body_props(s.b, nil, b.text.body_props, is_shape = true)
				check(s, ra == rb, "%s text body %v != %v", at, ra, rb)
			}
		case .Text_Box:
			a, b := p.box, q.box
			check(s, a.field.rect == b.field.rect, "%s rect %v != %v", at, a.field.rect, b.field.rect)
			same_field(s, &a.field, &b.field, at)
			ra := deck.resolve_character_in(s.a, ma, la, 0, {}, default_size = a.default_size)
			rb := deck.resolve_character_in(s.b, mb, lb, 0, {}, default_size = b.default_size)
			check(s, ra.size == rb.size && ra.color == rb.color && ra.family == rb.family, "%s look %v != %v", at, ra, rb)
			check(s, a.body_props.valign == b.body_props.valign && box_insets(a.body_props) == box_insets(b.body_props), "%s body %v != %v", at, a.body_props, b.body_props)
		}
	}
}

@(private = "file")
same_template :: proc(s: ^Same) {
	a, b := s.a, s.b
	check(s, len(a.masters) == len(b.masters), "%d masters != %d", len(a.masters), len(b.masters))
	if len(a.masters) != len(b.masters) { return }
	for i in 0 ..< len(a.masters) {
		x, y := &a.masters[i], &b.masters[i]
		s.where_ = fmt.tprintf("master %d", i + 1)
		check(s, deck.name_string(&x.name) == deck.name_string(&y.name), "name %q != %q", deck.name_string(&x.name), deck.name_string(&y.name))
		check(s, x.theme_hint == y.theme_hint, "theme hint %d != %d", x.theme_hint, y.theme_hint)
		check(s, x.colors == y.colors, "colour scheme %v != %v", x.colors, y.colors)
		check(s, x.color_map == y.color_map, "colour map %v != %v", x.color_map, y.color_map)
		check(s, family(a, x.major_font) == family(b, y.major_font), "heading font %q != %q", family(a, x.major_font), family(b, y.major_font))
		check(s, family(a, x.minor_font) == family(b, y.minor_font), "body font %q != %q", family(a, x.minor_font), family(b, y.minor_font))
		check(s, x.background == y.background, "background %v != %v", x.background, y.background)
		same_styles(s, x.title_style, y.title_style, "title style")
		same_styles(s, x.body_style, y.body_style, "body style")
		same_styles(s, x.other_style, y.other_style, "other style")
		check(s, len(x.placeholders) == len(y.placeholders), "%d placeholders != %d", len(x.placeholders), len(y.placeholders))
		if len(x.placeholders) == len(y.placeholders) {
			for &p, k in x.placeholders {
				q := &y.placeholders[k]
				check(s, p.kind == q.kind && p.index == q.index && p.locked == q.locked, "placeholder %d %v/%d != %v/%d", k, p.kind, p.index, q.kind, q.index)
				// A master placeholder's anchor left to the engine is written
				// as the top it is drawn at.
				pb, qb := p.body_props, q.body_props
				if pb.valign == .Inherit { pb.valign = .Top }
				if qb.valign == .Inherit { qb.valign = .Top }
				check(s, p.rect == q.rect && pb == qb, "placeholder %d place %v %v != %v %v", k, p.rect, p.body_props, q.rect, q.body_props)
				same_styles(s, p.levels, q.levels, fmt.tprintf("placeholder %d", k))
			}
		}
		same_art(s, x, y, nil, nil, x.art[:], y.art[:], "master")
		check(s, len(x.layouts) == len(y.layouts), "%d layouts != %d", len(x.layouts), len(y.layouts))
		if len(x.layouts) != len(y.layouts) { continue }
		for j in 0 ..< len(x.layouts) {
			l, k := &x.layouts[j], &y.layouts[j]
			s.where_ = fmt.tprintf("master %d layout %q", i + 1, deck.name_string(&l.name))
			check(s, deck.name_string(&l.name) == deck.name_string(&k.name), "name %q != %q", deck.name_string(&l.name), deck.name_string(&k.name))
			check(s, l.kind == k.kind && l.show_master_shapes == k.show_master_shapes, "kind %v/%v != %v/%v", l.kind, l.show_master_shapes, k.kind, k.show_master_shapes)
			check(s, l.has_color_map_override == k.has_color_map_override && l.color_map_override == k.color_map_override, "colour map override differs")
			check(s, l.background == k.background, "background %v != %v", l.background, k.background)
			check(s, len(l.placeholders) == len(k.placeholders), "%d placeholders != %d", len(l.placeholders), len(k.placeholders))
			if len(l.placeholders) == len(k.placeholders) {
				for &p, n in l.placeholders {
					q := &k.placeholders[n]
					check(s, p.kind == q.kind && p.index == q.index && p.locked == q.locked && p.has_rect == q.has_rect, "placeholder %d %v/%d/%v != %v/%d/%v", n, p.kind, p.index, p.has_rect, q.kind, q.index, q.has_rect)
					check(s, !p.has_rect || p.rect == q.rect, "placeholder %d rect %v != %v", n, p.rect, q.rect)
					check(s, p.body_props == q.body_props, "placeholder %d body %v != %v", n, p.body_props, q.body_props)
					same_styles(s, p.levels, q.levels, fmt.tprintf("placeholder %d", n))
				}
			}
			same_art(s, x, y, l, k, l.art[:], k.art[:], "layout")
		}
	}
}

// layout_at is where a slide's layout sits: its master's and its own index.
@(private = "file")
layout_at :: proc(d: ^deck.Deck, s: ^deck.Slide) -> (int, int) {
	for &m, i in d.masters {
		for &l, j in m.layouts { if l.id == s.layout_id { return i, j } }
	}
	return -1, -1
}

@(private = "file")
same_slides :: proc(s: ^Same) {
	a, b := s.a, s.b
	check(s, a.count == b.count, "%d slides != %d", a.count, b.count)
	if a.count != b.count { return }
	for n in 0 ..< a.count {
		x, y := deck.slide_by_id(a, a.order[n]), deck.slide_by_id(b, b.order[n])
		s.where_ = fmt.tprintf("slide %d", n + 1)
		xm, xl := layout_at(a, x)
		ym, yl := layout_at(b, y)
		check(s, xm == ym && xl == yl, "layout %d/%d != %d/%d", xm, xl, ym, yl)
		check(s, x.hidden == y.hidden && x.show_master_shapes == y.show_master_shapes, "hidden or master shapes differ")
		check(s, x.background == y.background, "background %v != %v", x.background, y.background)
		check(s, deck.slide_placeholder_count(x) == deck.slide_placeholder_count(y), "%d placeholders != %d", deck.slide_placeholder_count(x), deck.slide_placeholder_count(y))
		for &p, k in x.placeholders {
			if !deck.placeholder_shown(&p, k) { continue }
			q: ^deck.Slide_Placeholder
			for &c, i in y.placeholders { if deck.placeholder_shown(&c, i) && c.kind == p.kind && c.index == p.index { q = &c } }
			check(s, q != nil, "no %v %d placeholder", p.kind, p.index)
			if q == nil { continue }
			at := fmt.tprintf("%v %d", p.kind, p.index)
			check(s, p.has_rect == q.has_rect && (!p.has_rect || p.field.rect == q.field.rect), "%s place %v %v != %v %v", at, p.has_rect, p.field.rect, q.has_rect, q.field.rect)
			check(s, p.body_props == q.body_props && p.locked == q.locked, "%s body or lock differs", at)
			same_field(s, &p.field, &q.field, at)
		}
		check(s, len(x.shapes) == len(y.shapes), "%d shapes != %d", len(x.shapes), len(y.shapes))
		check(s, deck.live_box_count(x) == deck.live_box_count(y), "%d text boxes != %d", deck.live_box_count(x), deck.live_box_count(y))
		check(s, string(x.notes.text) == string(y.notes.text), "notes differ")
		check(s, deck.resolve_header_footer(a, x) == deck.resolve_header_footer(b, y), "header and footer differ")
	}
}

@(private = "file")
round_trip :: proc(t: ^testing.T, name: string, bytes: []u8) {
	first: deck.Deck
	defer deck.destroy(&first)
	if !testing.expectf(t, exporter.import_pptx(&first, bytes), "%s imports", name) { return }
	testing.expect(t, !exporter.pptx_template_is_builtin(&first), "an imported template is the deck's own")
	data, err := exporter.export_pptx_bytes(&first, today = {2026, 12, 9})
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	again: deck.Deck
	defer deck.destroy(&again)
	report: exporter.Import_Report
	if !testing.expectf(t, exporter.import_pptx_report(&again, data, &report), "%s exported imports again", name) { return }
	testing.expectf(t, report.template, "%s: the exported template is read as one", name)
	testing.expectf(t, exporter.import_report_count(&report) == 0, "%s: nothing to report, got %d", name, exporter.import_report_count(&report))
	s := Same{t = t, a = &first, b = &again, ok = true}
	same_template(&s)
	same_slides(&s)
	// And again: the second export is the first, byte for byte.
	twice, twice_err := exporter.export_pptx_bytes(&again, today = {2026, 12, 9})
	defer delete(twice)
	testing.expect_value(t, twice_err, exporter.Error.None)
	testing.expectf(t, string(twice) == string(data), "%s: exporting the re-imported deck writes the same file", name)
}

@(test)
midnight_round_trip :: proc(t: ^testing.T) { round_trip(t, "midnight", MIDNIGHT) }

@(test)
daylight_round_trip :: proc(t: ^testing.T) { round_trip(t, "daylight", DAYLIGHT) }

@(test)
duo_round_trip :: proc(t: ^testing.T) { round_trip(t, "duo", DUO) }

// part is the text of one part of a package.
@(private = "file")
part :: proc(t: ^testing.T, pkg: []u8, name: string) -> string {
	z: zip.Reader
	if !testing.expect(t, zip.open(&z, pkg) == nil, "package opens") { return "" }
	defer zip.close(&z)
	entry, e := zip.find(&z, name)
	if !testing.expectf(t, e == nil, "%s is in the package", name) { return "" }
	data := make([dynamic]u8, context.temp_allocator)
	if !testing.expect(t, zip.extract(&z, entry.handle, &data) == nil, "part reads") { return "" }
	return string(data[:])
}

// The sp of a slide's title placeholder.
@(private = "file")
title_sp :: proc(xml_text: string) -> string {
	at := strings.index(xml_text, `<p:ph type="title"/>`)
	if at < 0 { return "" }
	start := strings.last_index(xml_text[:at], "<p:sp>")
	end := strings.index(xml_text[at:], "</p:sp>")
	return xml_text[start:at + end]
}

// A placeholder the slide inherits is written with no place and an empty
// list style; one moved or restyled keeps its own place and run.
@(test)
inherited_placeholders_carry_no_overrides :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if !testing.expect(t, exporter.import_pptx(&d, MIDNIGHT), "imports") { return }
	s3 := deck.slide_by_id(&d, d.order[2])
	title := &s3.placeholders[deck.TITLE_SLOT]
	testing.expect_value(t, title.has_rect, false)
	title.has_rect, title.field.rect = true, {609_600, 457_200, 7_315_200, 1_143_000}
	restyled := deck.Character{bits = deck.ITALIC, bits_mask = deck.ITALIC | deck.BOLD, ink = deck.ink_value({0x11, 0x22, 0x33, 255})}
	testing.expect(t, deck.add_character(&title.field.format, 0, 3, restyled), "restyled")
	data, err := exporter.export_pptx_bytes(&d)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	inherited := title_sp(part(t, data, "ppt/slides/slide2.xml"))
	testing.expect(t, strings.contains(inherited, `<p:spPr/>`), "an inherited title has no place of its own")
	testing.expect(t, strings.contains(inherited, `<a:lstStyle/>`), "nor a list style")
	testing.expect(t, !strings.contains(inherited, `sz=`), "nor a size")
	moved := title_sp(part(t, data, "ppt/slides/slide3.xml"))
	testing.expect(t, strings.contains(moved, `<a:off x="609600" y="457200"/><a:ext cx="7315200" cy="1143000"/>`), "a moved title keeps its place")
	testing.expect(t, strings.contains(moved, `<a:rPr lang="en-US" b="0" i="1"><a:solidFill><a:srgbClr val="112233"/></a:solidFill></a:rPr>`), "and its run its style, bold turned off")
	// Slide 4's title has its own place in the template, kept.
	testing.expect(t, strings.contains(title_sp(part(t, data, "ppt/slides/slide4.xml")), `<a:off x="1066800" y="304800"/>`), "an own place is kept")
	// Each slide names its own layout.
	testing.expect(t, strings.contains(part(t, data, "ppt/slides/_rels/slide1.xml.rels"), `Target="../slideLayouts/slideLayout1.xml"`), "slide 1 on Title Slide")
	testing.expect(t, strings.contains(part(t, data, "ppt/slides/_rels/slide3.xml.rels"), `Target="../slideLayouts/slideLayout3.xml"`), "slide 3 on Section Header")
	back: deck.Deck
	defer deck.destroy(&back)
	if !testing.expect(t, exporter.import_pptx(&back, data), "imports again") { return }
	p := &deck.slide_by_id(&back, back.order[2]).placeholders[deck.TITLE_SLOT]
	testing.expect_value(t, p.has_rect, true)
	testing.expect_value(t, p.field.rect, deck.Box_Rect{609_600, 457_200, 7_315_200, 1_143_000})
	testing.expect_value(t, deck.character_at(p.field.format, 0), restyled)
}

// Hidden slides and headers and footers keep working with a template.
@(test)
template_hidden_slides_and_footers :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if !testing.expect(t, exporter.import_pptx(&d, DAYLIGHT), "imports") { return }
	testing.expect(t, deck.set_slide_hidden(&d, d.order[2], true, {}).changed, "hidden")
	hf := deck.Header_Footer{flags = deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO, date_format = .Long, footer_text = transmute([]u8)string("Board pack")}
	testing.expect(t, deck.apply_header_footer_to_all(&d, d.order[0], hf, {}).err == .None, "footers on")
	data, err := exporter.export_pptx_bytes(&d, today = {2026, 12, 9})
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	testing.expect(t, strings.contains(part(t, data, "ppt/slides/slide3.xml"), `show="0"`), "slide 3 hidden")
	master := part(t, data, "ppt/slideMasters/slideMaster1.xml")
	testing.expect(t, strings.contains(master, `<p:hf hdr="0">`), "the master says which items show")
	testing.expect(t, strings.contains(master, `Board pack`), "and holds the footer")
	testing.expect(t, strings.contains(part(t, data, "ppt/slides/slide2.xml"), `type="slidenum"><a:rPr lang="en-US" sz=`), "slide numbers are fields")
	back: deck.Deck
	defer deck.destroy(&back)
	if !testing.expect(t, exporter.import_pptx(&back, data), "imports again") { return }
	for i in 0 ..< d.count {
		a, b := deck.slide_by_id(&d, d.order[i]), deck.slide_by_id(&back, back.order[i])
		testing.expect_value(t, b.hidden, a.hidden)
		testing.expect_value(t, deck.resolve_header_footer(&back, b), deck.resolve_header_footer(&d, a))
	}
}

// A new deck is on the built-in template, whatever its theme; once its
// master is edited it is its own, and every layout is written.
@(test)
edited_builtin_template_exports_its_layouts :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if !testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None) { return }
	testing.expect(t, exporter.pptx_template_is_builtin(&d), "a new deck")
	testing.expect(t, deck.set_theme(&d, .Ocean, {}).err == .None, "themed")
	testing.expect(t, exporter.pptx_template_is_builtin(&d), "a new deck in another theme")
	layouts := len(d.masters[0].layouts)
	_, res := deck.add_layout(&d, u64(d.masters[0].id), "Agenda", {})
	if !testing.expect_value(t, res.err, deck.Error.None) { return }
	testing.expect(t, !exporter.pptx_template_is_builtin(&d), "an edited master is the deck's own")
	data, err := exporter.export_pptx_bytes(&d)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	testing.expect_value(t, strings.count(part(t, data, "ppt/slideMasters/slideMaster1.xml"), "<p:sldLayoutId "), layouts + 1)
	testing.expect(t, strings.contains(part(t, data, fmt.tprintf("ppt/slideLayouts/slideLayout%d.xml", layouts + 1)), `<p:cSld name="Agenda">`), "the new layout")
	testing.expect(t, strings.contains(part(t, data, "ppt/theme/theme1.xml"), `name="Ocean"`), "the theme is the master's")
	back: deck.Deck
	defer deck.destroy(&back)
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_report(&back, data, &report), "imports again") { return }
	testing.expect(t, report.template, "as a template")
	s := Same{t = t, a = &d, b = &back, ok = true}
	same_slides(&s)
	testing.expect_value(t, len(back.masters[0].layouts), layouts + 1)
	testing.expect_value(t, back.masters[0].colors, d.masters[0].colors)
}
