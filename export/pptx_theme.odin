package export

import "core:encoding/xml"
import "core:math"
import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Themes, colours, fills, lines and text styles read from a PowerPoint
// template. Each reader takes the colour context of the master or layout
// it is in, so a scheme colour resolves through that part's colour map.

// The theme's twelve colours in deck.Scheme_Slot order, and its heading
// (major) and body (minor) Latin fonts.
Pptx_Theme :: struct {
	doc:    ^xml.Document,
	name:   string,
	colors: [12]dagda.Color,
	major:  string,
	minor:  string,
	// fmtScheme lists, as element IDs in doc, for fillRef, lnRef and bgRef.
	fills:    [dynamic]xml.Element_ID,
	lines:    [dynamic]xml.Element_ID,
	bg_fills: [dynamic]xml.Element_ID,
}

// How colours in one master or layout resolve: the master's theme colours,
// the colour map in force, the font indices +mj-lt and +mn-lt stand for,
// and the placeholder colour (phClr) inside a theme style.
Pptx_Colors :: struct {
	colors: [12]dagda.Color,
	cmap:   [12]deck.Scheme_Slot,
	major:  u8,
	minor:  u8,
	ph:     deck.Color_Value,
	has_ph: bool,
}

PPTX_SLOT_NAMES :: [12]string{"dk1", "lt1", "dk2", "lt2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"}
PPTX_ROLE_NAMES :: [12]string{"bg1", "tx1", "bg2", "tx2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"}

pptx_theme_destroy :: proc(t: ^Pptx_Theme) {
	delete(t.fills)
	delete(t.lines)
	delete(t.bg_fills)
	if t.doc != nil { xml.destroy(t.doc) }
	t^ = {}
}

@(private = "file")
hex_color :: proc(token: string) -> (dagda.Color, bool) {
	if len(token) != 6 { return {}, false }
	n, ok := strconv.parse_uint(token, 16)
	if !ok { return {}, false }
	return {u8(n >> 16), u8(n >> 8), u8(n), 255}, true
}

// pptx_parse_theme reads a theme part's colour scheme, font scheme and
// format scheme. The theme keeps doc and frees it in pptx_theme_destroy.
pptx_parse_theme :: proc(doc: ^xml.Document) -> (t: Pptx_Theme) {
	t.doc = doc
	t.colors = deck.theme_colors(.Office_Light)
	if doc == nil || len(doc.elements) == 0 { return }
	t.name = xml_attr(doc, 0, "name")
	elements, ok := xml_child(doc, 0, "themeElements")
	if !ok { return }
	if scheme, found := xml_child(doc, elements, "clrScheme"); found {
		for name, slot in PPTX_SLOT_NAMES {
			holder, has := xml_child(doc, scheme, name)
			if !has { continue }
			if el, is_color := color_element(doc, holder); is_color {
				if c, valid := base_rgb(doc, el, nil); valid { t.colors[slot] = c }
			}
		}
	}
	if fonts, found := xml_child(doc, elements, "fontScheme"); found {
		for which in 0 ..< 2 {
			font, has := xml_child(doc, fonts, which == 0 ? "majorFont" : "minorFont")
			if !has { continue }
			latin, has_latin := xml_child(doc, font, "latin")
			if !has_latin { continue }
			if which == 0 { t.major = xml_attr(doc, latin, "typeface") } else { t.minor = xml_attr(doc, latin, "typeface") }
		}
	}
	if format, found := xml_child(doc, elements, "fmtScheme"); found {
		lists := [3]string{"fillStyleLst", "lnStyleLst", "bgFillStyleLst"}
		outs := [3]^[dynamic]xml.Element_ID{&t.fills, &t.lines, &t.bg_fills}
		for name, i in lists {
			list, has := xml_child(doc, format, name)
			if !has { continue }
			for v in doc.elements[list].value {
				if id, is_el := v.(xml.Element_ID); is_el { append(outs[i], id) }
			}
		}
	}
	return
}

// pptx_color_map reads a p:clrMap (or a:overrideClrMapping): for each of
// bg1 .. folHlink, the theme slot it shows.
pptx_color_map :: proc(doc: ^xml.Document, el: xml.Element_ID) -> (cmap: [12]deck.Scheme_Slot) {
	cmap = deck.IDENTITY_COLOR_MAP
	slots := PPTX_SLOT_NAMES
	for role_name, role in PPTX_ROLE_NAMES {
		val := xml_attr(doc, el, role_name)
		for slot_name, slot in slots {
			if slot_name == val { cmap[role] = deck.Scheme_Slot(slot) }
		}
	}
	return
}

@(private = "file")
COLOR_NAMES :: [6]string{"srgbClr", "schemeClr", "sysClr", "prstClr", "scrgbClr", "hslClr"}

// color_element finds the colour choice inside a fill or a colour holder.
color_element :: proc(doc: ^xml.Document, parent: xml.Element_ID) -> (xml.Element_ID, bool) {
	for v in doc.elements[parent].value {
		id, ok := v.(xml.Element_ID)
		if !ok { continue }
		name := xml_name(doc.elements[id].ident)
		for c in COLOR_NAMES { if c == name { return id, true } }
	}
	return 0, false
}

@(private = "file")
linear_to_srgb :: proc(v: f64) -> u8 {
	c := clamp(v, 0, 1)
	s := c <= 0.0031308 ? c * 12.92 : 1.055 * math.pow(c, 1 / 2.4) - 0.055
	return u8(clamp(int(math.round(s * 255)), 0, 255))
}

@(private = "file")
hsl_to_rgb :: proc(h, s, l: f64) -> dagda.Color {
	if s <= 0 {
		v := u8(clamp(int(math.round(l * 255)), 0, 255))
		return {v, v, v, 255}
	}
	q := l < 0.5 ? l * (1 + s) : l + s - l * s
	p := 2 * l - q
	hue :: proc(p, q, t: f64) -> f64 {
		t := t
		if t < 0 { t += 1 }
		if t > 1 { t -= 1 }
		if t < 1.0 / 6 { return p + (q - p) * 6 * t }
		if t < 0.5 { return q }
		if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
		return p
	}
	to :: proc(v: f64) -> u8 { return u8(clamp(int(math.round(v * 255)), 0, 255)) }
	return {to(hue(p, q, h + 1.0 / 3)), to(hue(p, q, h)), to(hue(p, q, h - 1.0 / 3)), 255}
}

@(private = "file")
rgb_to_hsl :: proc(c: dagda.Color) -> (h, s, l: f64) {
	r, g, b := f64(c.r) / 255, f64(c.g) / 255, f64(c.b) / 255
	hi, lo := max(r, g, b), min(r, g, b)
	l = (hi + lo) / 2
	if hi == lo { return 0, 0, l }
	d := hi - lo
	s = l > 0.5 ? d / (2 - hi - lo) : d / (hi + lo)
	switch hi {
	case r: h = (g - b) / d + (g < b ? 6 : 0)
	case g: h = (b - r) / d + 2
	case: h = (r - g) / d + 4
	}
	return h / 6, s, l
}

@(private = "file")
PRESET_COLORS :: [?]struct { name: string, rgb: u32 }{
	{"black", 0x000000}, {"white", 0xFFFFFF}, {"red", 0xFF0000}, {"green", 0x008000}, {"blue", 0x0000FF},
	{"yellow", 0xFFFF00}, {"gray", 0x808080}, {"grey", 0x808080}, {"orange", 0xFFA500}, {"purple", 0x800080},
	{"navy", 0x000080}, {"silver", 0xC0C0C0}, {"darkGray", 0xA9A9A9}, {"lightGray", 0xD3D3D3}, {"maroon", 0x800000},
	{"teal", 0x008080}, {"cyan", 0x00FFFF}, {"magenta", 0xFF00FF}, {"lime", 0x00FF00}, {"olive", 0x808000},
}

// base_rgb is a colour element's colour before its modifiers. A scheme
// colour needs cc; without one it fails.
@(private = "file")
base_rgb :: proc(doc: ^xml.Document, el: xml.Element_ID, cc: ^Pptx_Colors) -> (dagda.Color, bool) {
	pct :: proc(doc: ^xml.Document, el: xml.Element_ID, key: string) -> f64 {
		v, _ := strconv.parse_int(xml_attr(doc, el, key))
		return f64(v) / 100000
	}
	switch xml_name(doc.elements[el].ident) {
	case "srgbClr":
		return hex_color(xml_attr(doc, el, "val"))
	case "sysClr":
		if c, ok := hex_color(xml_attr(doc, el, "lastClr")); ok { return c, true }
		v := xml_attr(doc, el, "val")
		return v == "window" || v == "btnHighlight" || v == "highlightText" ? dagda.Color{255, 255, 255, 255} : dagda.Color{0, 0, 0, 255}, true
	case "prstClr":
		v := xml_attr(doc, el, "val")
		for p in PRESET_COLORS {
			if p.name == v { return {u8(p.rgb >> 16), u8(p.rgb >> 8), u8(p.rgb), 255}, true }
		}
		return {0, 0, 0, 255}, true
	case "scrgbClr":
		return {linear_to_srgb(pct(doc, el, "r")), linear_to_srgb(pct(doc, el, "g")), linear_to_srgb(pct(doc, el, "b")), 255}, true
	case "hslClr":
		hue, _ := strconv.parse_int(xml_attr(doc, el, "hue"))
		return hsl_to_rgb(f64(hue) / 21_600_000, pct(doc, el, "sat"), pct(doc, el, "lum")), true
	case "schemeClr":
		if cc == nil { return {}, false }
		cv, _ := scheme_value(xml_attr(doc, el, "val"), cc)
		return resolve_cv(cv, cc), true
	}
	return {}, false
}

// resolve_cv is the colour cv shows in cc.
@(private = "file")
resolve_cv :: proc(cv: deck.Color_Value, cc: ^Pptx_Colors) -> dagda.Color {
	switch cv.kind {
	case .Inherit, .Transparent: return {}
	case .Direct: return cv.rgba
	case .Scheme:
		c := deck.apply_tint(cc.colors[u8(cc.cmap[u8(cv.role)])], cv.tint)
		c.a = cv.rgba.a
		return c
	}
	return {}
}

// scheme_value turns a schemeClr name into a deck colour: bg1 .. folHlink
// are roles; dk1, lt1, dk2 and lt2 name theme slots, which become the role
// the colour map shows them through, or the slot's colour when none does.
@(private = "file")
scheme_value :: proc(val: string, cc: ^Pptx_Colors) -> (deck.Color_Value, bool) {
	if val == "phClr" {
		if cc.has_ph { return cc.ph, true }
		return deck.color_scheme(.Tx1), true
	}
	for name, role in PPTX_ROLE_NAMES {
		if name == val { return deck.color_scheme(deck.Color_Role(role)), true }
	}
	for name, slot in PPTX_SLOT_NAMES {
		if name != val { continue }
		for s, role in cc.cmap {
			if int(s) == slot { return deck.color_scheme(deck.Color_Role(role)), true }
		}
		return deck.color_from_rgba(cc.colors[slot]), true
	}
	return deck.color_scheme(.Tx1), false
}

// pptx_color reads one colour element with its modifiers. A scheme colour
// stays a scheme colour, lightened or darkened by the tint closest to its
// luminance, tint and shade modifiers; any other colour is resolved. Other
// modifiers are approximated and noted.
pptx_color :: proc(doc: ^xml.Document, el: xml.Element_ID, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> (cv: deck.Color_Value, ok: bool) {
	alpha := 255
	lum_mod, lum_off := 100000, 0
	tint_v, shade_v := 100000, 100000
	odd := false
	for v in doc.elements[el].value {
		m, is_el := v.(xml.Element_ID)
		if !is_el { continue }
		n, _ := strconv.parse_int(xml_attr(doc, m, "val"))
		switch xml_name(doc.elements[m].ident) {
		case "alpha": alpha = clamp((n * 255 + 50000) / 100000, 0, 255)
		case "lumMod": lum_mod = n
		case "lumOff": lum_off = n
		case "tint": tint_v = clamp(n, 0, 100000)
		case "shade": shade_v = clamp(n, 0, 100000)
		case: odd = true
		}
	}
	if odd { import_report_add(report, .Color_Adjustment, place) }
	if xml_name(doc.elements[el].ident) == "schemeClr" {
		base, known := scheme_value(xml_attr(doc, el, "val"), cc)
		if !known { import_report_add(report, .Color_Adjustment, place) }
		if base.kind == .Scheme {
			tint := 0
			if lum_off > 0 {
				tint = lum_off / 10
			} else if lum_mod < 100000 {
				tint = -(100000 - lum_mod) / 10
			}
			tint += (100000 - tint_v) / 10
			tint -= (100000 - shade_v) / 10
			base.tint = i16(clamp(int(base.tint) + tint, -10000, 10000))
			base.rgba.a = u8(min(alpha, int(base.rgba.a)))
			return base, true
		}
		if base.kind == .Transparent { return base, true }
		// A slot no role shows: modify its colour directly below.
		c := base.rgba
		c = modify_rgb(c, lum_mod, lum_off, tint_v, shade_v)
		c.a = u8(alpha)
		return deck.color_from_rgba(c), true
	}
	c, valid := base_rgb(doc, el, cc)
	if !valid { return {}, false }
	c = modify_rgb(c, lum_mod, lum_off, tint_v, shade_v)
	c.a = u8(alpha)
	return deck.color_from_rgba(c), true
}

@(private = "file")
modify_rgb :: proc(c: dagda.Color, lum_mod, lum_off, tint_v, shade_v: int) -> dagda.Color {
	out := c
	if lum_mod != 100000 || lum_off != 0 {
		h, s, l := rgb_to_hsl(out)
		l = clamp(l * f64(lum_mod) / 100000 + f64(lum_off) / 100000, 0, 1)
		out = hsl_to_rgb(h, s, l)
	}
	if tint_v != 100000 { out = deck.apply_tint(out, i16((100000 - tint_v) / 10)) }
	if shade_v != 100000 { out = deck.apply_tint(out, -i16((100000 - shade_v) / 10)) }
	out.a = c.a
	return out
}
// pptx_resolve is the colour cv shows in cc.
pptx_resolve :: proc(cv: deck.Color_Value, cc: ^Pptx_Colors) -> dagda.Color {
	return resolve_cv(cv, cc)
}

// pptx_color_in reads the colour choice inside parent (a solidFill, a
// gradient stop, a fillRef and so on).
pptx_color_in :: proc(doc: ^xml.Document, parent: xml.Element_ID, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> (deck.Color_Value, bool) {
	el, found := color_element(doc, parent)
	if !found { return {}, false }
	return pptx_color(doc, el, cc, report, place)
}

// The ink a run or style colour becomes: a scheme colour stays one, so a
// master's text styles follow the theme; anything else is its RGB.
pptx_ink :: proc(cv: deck.Color_Value, cc: ^Pptx_Colors) -> u32 {
	if cv.kind == .Scheme { return deck.ink_scheme(cv.role, cv.tint) }
	if cv.kind == .Direct { return deck.ink_value(cv.rgba) }
	return 0
}

Pptx_Fill :: struct {
	color: deck.Color_Value, // Transparent when there is no fill
	found: bool,             // the element said something about the fill
	blip:  xml.Element_ID,   // a picture fill's blipFill, when has_blip
	has_blip: bool,
	tiled: bool,
}

// pptx_fill reads the fill among parent's children (spPr, bgPr, ln, a
// theme style list entry). Gradients become the average of their stops
// and patterns their foreground colour, each noted in the report.
pptx_fill :: proc(doc: ^xml.Document, parent: xml.Element_ID, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> (f: Pptx_Fill) {
	f.color = deck.color_transparent()
	for v in doc.elements[parent].value {
		el, is_el := v.(xml.Element_ID)
		if !is_el { continue }
		switch xml_name(doc.elements[el].ident) {
		case "noFill":
			f.found = true
			return
		case "solidFill":
			f.found = true
			if cv, ok := pptx_color_in(doc, el, cc, report, place); ok { f.color = cv }
			return
		case "gradFill":
			f.found = true
			f.color = gradient_average(doc, el, cc, report, place)
			import_report_add(report, .Gradient_Fill, place)
			return
		case "pattFill":
			f.found = true
			if fg, has := xml_child(doc, el, "fgClr"); has {
				if cv, ok := pptx_color_in(doc, fg, cc, report, place); ok { f.color = cv }
			}
			import_report_add(report, .Pattern_Fill, place)
			return
		case "blipFill":
			f.found, f.blip, f.has_blip = true, el, true
			_, f.tiled = xml_child(doc, el, "tile")
			return
		case "grpFill":
			f.found = true
			return
		}
	}
	return
}

// The average of a gradient's stops, in RGB. A gradient whose stops are
// all one scheme colour keeps that colour.
@(private = "file")
gradient_average :: proc(doc: ^xml.Document, grad: xml.Element_ID, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> deck.Color_Value {
	list, has := xml_child(doc, grad, "gsLst")
	if !has { return deck.color_transparent() }
	sum: [4]int
	n := 0
	first: deck.Color_Value
	same := true
	for v in doc.elements[list].value {
		gs, is_el := v.(xml.Element_ID)
		if !is_el || xml_name(doc.elements[gs].ident) != "gs" { continue }
		cv, ok := pptx_color_in(doc, gs, cc, report, place)
		if !ok { continue }
		if n == 0 { first = cv } else if cv != first { same = false }
		c := resolve_cv(cv, cc)
		sum += {int(c.r), int(c.g), int(c.b), int(c.a)}
		n += 1
	}
	if n == 0 { return deck.color_transparent() }
	if same { return first }
	return deck.color_from_rgba({u8(sum[0] / n), u8(sum[1] / n), u8(sum[2] / n), u8(sum[3] / n)})
}

// pptx_theme_fill is entry idx of a theme's fill style list (1-based;
// 1001 and up for background fills) drawn in colour ph.
pptx_theme_fill :: proc(theme: ^Pptx_Theme, idx: int, ph: deck.Color_Value, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> Pptx_Fill {
	if theme == nil || theme.doc == nil || idx <= 0 { return {color = deck.color_transparent(), found = idx == 0} }
	list := idx >= 1001 ? theme.bg_fills[:] : theme.fills[:]
	at := idx >= 1001 ? idx - 1001 : idx - 1
	if at < 0 || at >= len(list) {
		return {color = ph, found = true}
	}
	inner := cc^
	inner.ph, inner.has_ph = ph, true
	// The list entry is itself the fill element; read it through its parent
	// by wrapping: look at the entry directly.
	el := list[at]
	doc := theme.doc
	switch xml_name(doc.elements[el].ident) {
	case "solidFill":
		cv, ok := pptx_color_in(doc, el, &inner, report, place)
		return {color = ok ? cv : ph, found = true}
	case "gradFill":
		import_report_add(report, .Gradient_Fill, place)
		return {color = gradient_average(doc, el, &inner, report, place), found = true}
	case "pattFill":
		import_report_add(report, .Pattern_Fill, place)
		if fg, has := xml_child(doc, el, "fgClr"); has {
			if cv, ok := pptx_color_in(doc, fg, &inner, report, place); ok { return {color = cv, found = true} }
		}
		return {color = ph, found = true}
	case "noFill":
		return {color = deck.color_transparent(), found = true}
	}
	return {color = ph, found = true}
}

// pptx_theme_line_width is the width of entry idx (1-based) of a theme's
// line style list, 9525 EMU (0.75 pt) when it has none.
pptx_theme_line_width :: proc(theme: ^Pptx_Theme, idx: int) -> i32 {
	if theme == nil || theme.doc == nil || idx <= 0 || idx > len(theme.lines) { return 9525 }
	w, ok := strconv.parse_int(xml_attr(theme.doc, theme.lines[idx - 1], "w"))
	return ok && w >= 0 && w <= int(max(i32)) ? i32(w) : 9525
}

// --- Text styles ---

@(private = "file")
attr_on :: proc(v: string) -> bool { return v == "1" || v == "true" || v == "on" }

// pptx_font_index is the deck font a typeface names: +mj-lt and +mn-lt are
// the master's heading and body fonts; any other is interned in the deck's
// table. A full table leaves the default font, noted in the report.
pptx_font_index :: proc(fonts: ^deck.Font_Table, typeface: string, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> u8 {
	if strings.has_prefix(typeface, "+mj") { return cc != nil && cc.major != 0 ? cc.major : deck.FONT_SCHEME_MAJOR }
	if strings.has_prefix(typeface, "+mn") { return cc != nil && cc.minor != 0 ? cc.minor : deck.FONT_SCHEME_MINOR }
	id, ok := deck.intern_font(fonts, typeface)
	if !ok {
		import_report_add(report, .Too_Many_Fonts, place)
		return 0
	}
	return id
}

// pptx_character reads run properties (rPr, defRPr, endParaRPr): each
// attribute present is an explicit setting, an absent one inherits.
pptx_character :: proc(doc: ^xml.Document, pr: xml.Element_ID, fonts: ^deck.Font_Table, cc: ^Pptx_Colors, report: ^Import_Report, place: string, theme_fonts := false) -> (c: deck.Character) {
	set :: proc(c: ^deck.Character, bit: u8, on: bool) {
		c.bits_mask |= bit
		if on { c.bits |= bit } else { c.bits &~= bit }
	}
	if v := xml_attr(doc, pr, "b"); v != "" { set(&c, deck.BOLD, attr_on(v)) }
	if v := xml_attr(doc, pr, "i"); v != "" { set(&c, deck.ITALIC, attr_on(v)) }
	if v := xml_attr(doc, pr, "u"); v != "" { set(&c, deck.UNDERLINE, v != "none") }
	if v := xml_attr(doc, pr, "strike"); v != "" { set(&c, deck.STRIKETHROUGH, v != "noStrike") }
	if v := xml_attr(doc, pr, "sz"); v != "" {
		if n, ok := strconv.parse_int(v); ok && n > 0 { c.size = u16(clamp(n, 1, 40000)) }
	}
	if v := xml_attr(doc, pr, "spc"); v != "" {
		if n, ok := strconv.parse_int(v); ok { c.char_spacing = i16(clamp(n, -10000, 10000)) }
	}
	if fill := pptx_fill(doc, pr, cc, report, place); fill.found && fill.color.kind != .Transparent {
		c.ink = pptx_ink(fill.color, cc)
	}
	if hl, has := xml_child(doc, pr, "highlight"); has {
		if cv, ok := pptx_color_in(doc, hl, cc, report, place); ok {
			c.highlight = cv.kind == .Scheme ? deck.ink_scheme(cv.role, cv.tint) : deck.ink_value(resolve_cv(cv, cc))
		}
	}
	if latin, has := xml_child(doc, pr, "latin"); has {
		typeface := xml_attr(doc, latin, "typeface")
		if typeface != "" {
			if theme_fonts && strings.has_prefix(typeface, "+mj") {
				c.family = deck.FONT_SCHEME_MAJOR
			} else if theme_fonts && strings.has_prefix(typeface, "+mn") {
				c.family = deck.FONT_SCHEME_MINOR
			} else {
				c.family = pptx_font_index(fonts, typeface, cc, report, place)
			}
		}
	}
	return
}

// pptx_paragraph reads one level's paragraph properties (lvlNpPr or pPr).
// size is the level's font size, for spacing given in lines.
pptx_paragraph :: proc(doc: ^xml.Document, pr: xml.Element_ID, size: u16, report: ^Import_Report, place: string) -> (p: deck.Paragraph_Style) {
	switch xml_attr(doc, pr, "algn") {
	case "l": p.mask |= deck.PARA_ALIGN; p.align = .Left
	case "ctr": p.mask |= deck.PARA_ALIGN; p.align = .Center
	case "r": p.mask |= deck.PARA_ALIGN; p.align = .Right
	case "just", "justLow", "dist", "thaiDist": p.mask |= deck.PARA_ALIGN; p.align = .Justify
	}
	if n, ok := strconv.parse_int(xml_attr(doc, pr, "marL")); ok && n >= 0 && n <= int(max(i32)) {
		p.mask |= deck.PARA_MARGIN_LEFT
		p.margin_left = i32(n)
	}
	if n, ok := strconv.parse_int(xml_attr(doc, pr, "indent")); ok && n >= int(min(i32)) && n <= int(max(i32)) {
		p.mask |= deck.PARA_INDENT
		p.indent = i32(n)
	}
	pt := int(size != 0 ? size : 1800)
	if ln, has := xml_child(doc, pr, "lnSpc"); has {
		if pc, is_pct := xml_child(doc, ln, "spcPct"); is_pct {
			if n, ok := strconv.parse_int(xml_attr(doc, pc, "val")); ok {
				p.mask |= deck.PARA_LINE_SPACING
				p.line_spacing = u16(clamp(n / 100, 500, 10000))
			}
		} else if pts, is_pts := xml_child(doc, ln, "spcPts"); is_pts {
			// Exact spacing: the multiple of a line of this size closest to it.
			if n, ok := strconv.parse_int(xml_attr(doc, pts, "val")); ok {
				p.mask |= deck.PARA_LINE_SPACING
				p.line_spacing = u16(clamp(n * 1000 / (pt * 12 / 10), 500, 10000))
			}
		}
	}
	space :: proc(doc: ^xml.Document, holder: xml.Element_ID, pt: int) -> (u16, bool) {
		if pts, has := xml_child(doc, holder, "spcPts"); has {
			if n, ok := strconv.parse_int(xml_attr(doc, pts, "val")); ok { return u16(clamp(n, 0, 40000)), true }
		}
		if pc, has := xml_child(doc, holder, "spcPct"); has {
			if n, ok := strconv.parse_int(xml_attr(doc, pc, "val")); ok { return u16(clamp(n * pt * 12 / 10 / 100000, 0, 40000)), true }
		}
		return 0, false
	}
	before, after: u16
	has_space := false
	if holder, has := xml_child(doc, pr, "spcBef"); has { if v, ok := space(doc, holder, pt); ok { before, has_space = v, true } }
	if holder, has := xml_child(doc, pr, "spcAft"); has { if v, ok := space(doc, holder, pt); ok { after, has_space = v, true } }
	if has_space {
		p.mask |= deck.PARA_SPACE
		p.space_before, p.space_after = before, after
	}
	for v in doc.elements[pr].value {
		el, is_el := v.(xml.Element_ID)
		if !is_el { continue }
		switch xml_name(doc.elements[el].ident) {
		case "buNone":
			p.mask |= deck.PARA_BULLET
			p.bullet_kind = .None
		case "buChar":
			ch := xml_attr(doc, el, "char")
			r := '•'
			for c in ch { r = c; break }
			if r < 0x20 { r = '•' }
			p.mask |= deck.PARA_BULLET
			p.bullet_kind, p.bullet_char = .Char, r
		case "buAutoNum":
			p.mask |= deck.PARA_BULLET
			scheme := xml_attr(doc, el, "type")
			switch {
			case strings.has_prefix(scheme, "alphaLc"): p.bullet_kind = .Alpha_Lower
			case strings.has_prefix(scheme, "alphaUc"): p.bullet_kind = .Alpha_Upper
			case strings.has_prefix(scheme, "romanLc"): p.bullet_kind = .Roman_Lower
			case strings.has_prefix(scheme, "romanUc"): p.bullet_kind = .Roman_Upper
			case: p.bullet_kind = .Arabic
			}
		case "buBlip":
			p.mask |= deck.PARA_BULLET
			p.bullet_kind, p.bullet_char = .Char, '•'
		}
	}
	return
}

// pptx_style_list reads a list style (lstStyle, titleStyle, bodyStyle,
// otherStyle): levels 1 to 9.
pptx_style_list :: proc(doc: ^xml.Document, list: xml.Element_ID, fonts: ^deck.Font_Table, cc: ^Pptx_Colors, report: ^Import_Report, place: string) -> (out: deck.Text_Style_List) {
	LEVEL_NAMES :: [9]string{"lvl1pPr", "lvl2pPr", "lvl3pPr", "lvl4pPr", "lvl5pPr", "lvl6pPr", "lvl7pPr", "lvl8pPr", "lvl9pPr"}
	for name, i in LEVEL_NAMES {
		pr, has := xml_child(doc, list, name)
		if !has { continue }
		if def, has_def := xml_child(doc, pr, "defRPr"); has_def {
			out[i].character = pptx_character(doc, def, fonts, cc, report, place, theme_fonts = true)
		}
		out[i].paragraph = pptx_paragraph(doc, pr, out[i].character.size, report, place)
	}
	return
}

// merge_level is over with whatever it leaves unset taken from under.
merge_level :: proc(over, under: deck.Text_Level_Style) -> (out: deck.Text_Level_Style) {
	out = over
	missing := under.paragraph.mask & ~over.paragraph.mask
	p := &out.paragraph
	u := under.paragraph
	if missing & deck.PARA_ALIGN != 0 { p.align = u.align }
	if missing & deck.PARA_BULLET != 0 { p.bullet_kind, p.bullet_char = u.bullet_kind, u.bullet_char }
	if missing & deck.PARA_LEVEL != 0 { p.level = u.level }
	if missing & deck.PARA_MARGIN_LEFT != 0 { p.margin_left = u.margin_left }
	if missing & deck.PARA_INDENT != 0 { p.indent = u.indent }
	if missing & deck.PARA_LINE_SPACING != 0 { p.line_spacing = u.line_spacing }
	if missing & deck.PARA_SPACE != 0 { p.space_before, p.space_after = u.space_before, u.space_after }
	p.mask |= u.mask
	c := &out.character
	uc := under.character
	take := uc.bits_mask & ~c.bits_mask
	c.bits |= uc.bits & take
	c.bits_mask |= take
	if c.family == 0 { c.family = uc.family }
	if c.size == 0 { c.size = uc.size }
	if c.ink == 0 { c.ink = uc.ink }
	if c.highlight == 0 { c.highlight = uc.highlight }
	if c.char_spacing == 0 { c.char_spacing = uc.char_spacing }
	return
}

merge_lists :: proc(over, under: deck.Text_Style_List) -> (out: deck.Text_Style_List) {
	for i in 0 ..< deck.MAX_TEXT_LEVELS { out[i] = merge_level(over[i], under[i]) }
	return
}

// pptx_body_props reads a bodyPr's anchor and insets.
pptx_body_props :: proc(doc: ^xml.Document, pr: xml.Element_ID) -> (bp: deck.Text_Body_Props) {
	switch xml_attr(doc, pr, "anchor") {
	case "t": bp.valign = .Top
	case "ctr": bp.valign = .Middle
	case "b": bp.valign = .Bottom
	}
	insets := deck.DEFAULT_TEXT_INSETS
	any := false
	for name, i in ([4]string{"lIns", "tIns", "rIns", "bIns"}) {
		token := xml_attr(doc, pr, name)
		if token == "" { continue }
		v, valid := strconv.parse_int(token)
		if valid && v >= 0 && v <= int(max(i32)) { insets[i] = i32(v); any = true }
	}
	if any { bp.has_insets, bp.insets = true, insets }
	return
}
