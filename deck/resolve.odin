package deck

import "core:math"
import "dagda:dagda"

Resolved_Background :: struct {
	kind:  Background_Kind, // always .Solid or .Picture
	color: dagda.Color,
	fit:   Background_Fit,
	image: Image_Hash,
}

Resolved_Art :: struct {
	master_art: []Art_Object,
	layout_art: []Art_Object,
}

Resolved_Body_Props :: struct {
	valign: Text_V_Align, // always .Top, .Middle, or .Bottom
	insets: [4]i32,       // left, top, right, bottom EMU
}

Resolved_Paragraph_Style :: struct {
	align:        Paragraph_Align, // always .Left, .Center, .Right, or .Justify
	bullet_kind:  Bullet_Kind,     // always .None, .Char, or numbered
	bullet_char:  rune,
	level:        u8,
	margin_left:  i32,
	indent:       i32,
	line_spacing: u16,
	space_before: u16,
	space_after:  u16,
}

Resolved_Character :: struct {
	bold:          bool,
	italic:        bool,
	underline:     bool,
	strikethrough: bool,
	family:        string,
	family_index:  u8,
	size:          u16,
	color:         dagda.Color,
	has_highlight: bool,
	highlight:     dagda.Color,
	char_spacing:  i16,
}

Resolved_Header_Footer :: struct {
	show_date:         bool,
	date_auto:         bool,
	show_footer:       bool,
	show_slide_number: bool,
	date_format:       Date_Format,
	date_text:         string,
	footer_text:       string,
	slide_number:      int,
}

find_layout :: proc(d: ^Deck, id: Layout_Id) -> (master: ^Master, layout: ^Layout) {
	if d == nil || id == 0 {
		return nil, nil
	}
	for &m in d.masters {
		for &l in m.layouts {
			if l.id == id {
				return &m, &l
			}
		}
	}
	return nil, nil
}

slide_master_layout :: proc(d: ^Deck, s: ^Slide) -> (master: ^Master, layout: ^Layout) {
	if d == nil {
		return nil, nil
	}
	if s != nil {
		master, layout = find_layout(d, s.layout_id)
		if master != nil && layout != nil {
			return master, layout
		}
	}
	if len(d.masters) > 0 {
		master = &d.masters[0]
		if len(master.layouts) > 0 {
			layout = &master.layouts[0]
		}
	}
	return master, layout
}

resolve_color_map :: proc(m: ^Master, l: ^Layout) -> [12]Scheme_Slot {
	if l != nil && l.has_color_map_override {
		return l.color_map_override
	}
	if m != nil {
		return m.color_map
	}
	return IDENTITY_COLOR_MAP
}

apply_tint :: proc(base: dagda.Color, tint: i16) -> dagda.Color {
	if tint == 0 {
		return base
	}
	ch :: proc(v: u8, tint: i16) -> u8 {
		fv := f64(v)
		out: f64
		if tint < 0 {
			out = fv * (1.0 + f64(tint) / 10000.0)
		} else {
			out = fv + (255.0 - fv) * (f64(tint) / 10000.0)
		}
		return u8(clamp(int(math.round(out)), 0, 255))
	}
	return {ch(base.r, tint), ch(base.g, tint), ch(base.b, tint), base.a}
}

resolve_scheme_color :: proc(m: ^Master, l: ^Layout, role: Color_Role, tint: i16 = 0, alpha: u8 = 255) -> dagda.Color {
	cmap := resolve_color_map(m, l)
	slot := cmap[u8(role)]
	base := m != nil ? m.colors[u8(slot)] : theme_colors(.Office_Light)[u8(slot)]
	tinted := apply_tint(base, tint)
	tinted.a = alpha
	return tinted
}

resolve_color_in :: proc(m: ^Master, l: ^Layout, cv: Color_Value, fallback := dagda.Color{}) -> dagda.Color {
	switch cv.kind {
	case .Inherit:
		return fallback
	case .Transparent:
		return {}
	case .Direct:
		return cv.rgba
	case .Scheme:
		return resolve_scheme_color(m, l, cv.role, cv.tint, cv.rgba.a)
	}
	return fallback
}

resolve_color :: proc(d: ^Deck, s: ^Slide, cv: Color_Value, fallback := dagda.Color{}) -> dagda.Color {
	switch cv.kind {
	case .Inherit:
		return fallback
	case .Transparent:
		return {}
	case .Direct:
		return cv.rgba
	case .Scheme:
		m, l := slide_master_layout(d, s)
		return resolve_scheme_color(m, l, cv.role, cv.tint, cv.rgba.a)
	}
	return fallback
}

resolve_ink_in :: proc(m: ^Master, l: ^Layout, ink: u32, fallback := dagda.Color{}) -> dagda.Color {
	if ink == 0 {
		return fallback
	}
	tag := ink >> 24
	if tag == 1 {
		return {u8(ink >> 16), u8(ink >> 8), u8(ink), 255}
	}
	if tag == 2 {
		role := Color_Role(ink & 0xFF)
		tint := i16(u16((ink >> 8) & 0xFFFF))
		return resolve_scheme_color(m, l, role, tint, 255)
	}
	return fallback
}

resolve_background :: proc(d: ^Deck, s: ^Slide) -> Resolved_Background {
	m, l := slide_master_layout(d, s)
	return resolve_background_in(m, l, s != nil ? s.background : {kind = .Inherit})
}

// resolve_background_in resolves a slide background over layout l (nil for
// the master's own) of master m.
resolve_background_in :: proc(m: ^Master, l: ^Layout, own: Background) -> Resolved_Background {
	bg := Background{kind = .Inherit}
	if own.kind != .Inherit {
		bg = own
	} else if l != nil && l.background.kind != .Inherit {
		bg = l.background
	} else if m != nil && m.background.kind != .Inherit {
		bg = m.background
	}
	if bg.kind == .Inherit {
		return {
			kind  = .Solid,
			color = resolve_scheme_color(m, l, .Bg1),
		}
	}
	return {
		kind  = bg.kind,
		color = resolve_color_in(m, l, bg.color, resolve_scheme_color(m, l, .Bg1)),
		fit   = bg.fit,
		image = bg.image,
	}
}

resolve_art :: proc(d: ^Deck, s: ^Slide) -> Resolved_Art {
	if s != nil && !s.show_master_shapes {
		return {}
	}
	m, l := slide_master_layout(d, s)
	out: Resolved_Art
	if l != nil {
		out.layout_art = l.art[:]
		if m != nil && l.show_master_shapes {
			out.master_art = m.art[:]
		}
	} else if m != nil {
		out.master_art = m.art[:]
	}
	return out
}

match_layout_placeholder :: proc(l: ^Layout, kind: Placeholder_Type, index: u32) -> ^Layout_Placeholder {
	if l == nil {
		return nil
	}
	// 1. Exact (kind, index).
	for &ph in l.placeholders {
		if ph.kind == kind && ph.index == index {
			return &ph
		}
	}
	// 2. Unique index (when index != 0).
	if index != 0 {
		match: ^Layout_Placeholder
		count := 0
		for &ph in l.placeholders {
			if ph.index == index {
				match = &ph
				count += 1
			}
		}
		if count == 1 {
			return match
		}
	}
	// 3. First matching kind.
	for &ph in l.placeholders {
		if ph.kind == kind {
			return &ph
		}
	}
	return nil
}

match_master_placeholder :: proc(m: ^Master, kind: Placeholder_Type, for_text := false) -> ^Master_Placeholder {
	if m == nil {
		return nil
	}
	for &ph in m.placeholders {
		if ph.kind == kind {
			return &ph
		}
	}
	if for_text && (kind == .Object || kind == .Subtitle || kind == .Picture) {
		for &ph in m.placeholders {
			if ph.kind == .Body {
				return &ph
			}
		}
	}
	return nil
}

default_placeholder_rect :: proc(kind: Placeholder_Type) -> Box_Rect {
	switch kind {
	case .Title:
		return DEFAULT_TITLE_RECT
	case .Body, .Object, .Picture:
		return DEFAULT_BODY_RECT
	case .Subtitle:
		return layout_placement(.Title_Slide).body
	case .Date:
		return DEFAULT_DATE_RECT
	case .Footer:
		return DEFAULT_FOOTER_RECT
	case .Slide_Number:
		return DEFAULT_SLIDE_NUMBER_RECT
	}
	return DEFAULT_BODY_RECT
}

resolve_placeholder_rect :: proc(
	d: ^Deck,
	s: ^Slide,
	kind: Placeholder_Type,
	index: u32,
	has_rect: bool,
	rect: Box_Rect,
) -> Box_Rect {
	if has_rect {
		return rect
	}
	m, l := slide_master_layout(d, s)
	return layout_placeholder_rect(m, l, kind, index)
}

// layout_placeholder_rect is where a layout, or failing that its master,
// puts a placeholder of this kind and index.
layout_placeholder_rect :: proc(m: ^Master, l: ^Layout, kind: Placeholder_Type, index: u32) -> Box_Rect {
	if lph := match_layout_placeholder(l, kind, index); lph != nil && lph.has_rect {
		return lph.rect
	}
	if mph := match_master_placeholder(m, kind, for_text = false); mph != nil {
		return mph.rect
	}
	return default_placeholder_rect(kind)
}

// resolve_slide_placeholder_rect is a slide placeholder's rectangle: its
// own when it has one, else its layout's.
resolve_slide_placeholder_rect :: proc(d: ^Deck, s: ^Slide, ph: ^Slide_Placeholder) -> Box_Rect {
	return resolve_placeholder_rect(d, s, ph.kind, ph.index, ph.has_rect, ph.field.rect)
}

resolve_body_props :: proc(
	d: ^Deck,
	s: ^Slide,
	obj_props: Text_Body_Props,
	is_placeholder := false,
	ph_kind := Placeholder_Type.Body,
	ph_index: u32 = 0,
	is_shape := false,
) -> Resolved_Body_Props {
	valign := obj_props.valign
	has_insets := obj_props.has_insets
	insets := obj_props.insets

	if is_placeholder && (valign == .Inherit || !has_insets) {
		m, l := slide_master_layout(d, s)
		if lph := match_layout_placeholder(l, ph_kind, ph_index); lph != nil {
			if valign == .Inherit && lph.body_props.valign != .Inherit {
				valign = lph.body_props.valign
			}
			if !has_insets && lph.body_props.has_insets {
				has_insets = true
				insets = lph.body_props.insets
			}
		}
		if mph := match_master_placeholder(m, ph_kind, for_text = true); mph != nil {
			if valign == .Inherit && mph.body_props.valign != .Inherit {
				valign = mph.body_props.valign
			}
			if !has_insets && mph.body_props.has_insets {
				has_insets = true
				insets = mph.body_props.insets
			}
		}
	}

	if valign == .Inherit {
		valign = is_shape ? .Middle : .Top
	}
	if !has_insets {
		insets = DEFAULT_TEXT_INSETS
	}
	return {valign = valign, insets = insets}
}

@(private = "file")
master_style_bucket :: proc(m: ^Master, is_placeholder: bool, ph_kind: Placeholder_Type) -> ^Text_Style_List {
	if m == nil {
		return nil
	}
	if is_placeholder {
		#partial switch ph_kind {
		case .Title:
			return &m.title_style
		case .Body, .Subtitle, .Object:
			return &m.body_style
		}
	}
	return &m.other_style
}

resolve_paragraph_style :: proc(
	d: ^Deck,
	s: ^Slide,
	level: u8,
	override: Paragraph_Style,
	is_placeholder := false,
	ph_kind := Placeholder_Type.Body,
	ph_index: u32 = 0,
	is_shape := false,
) -> Resolved_Paragraph_Style {
	lvl := int(min(level, u8(MAX_TEXT_LEVELS - 1)))
	m, l := slide_master_layout(d, s)

	sources: [4]Paragraph_Style
	n := 0
	sources[n] = override; n += 1
	if is_placeholder {
		if lph := match_layout_placeholder(l, ph_kind, ph_index); lph != nil {
			sources[n] = lph.levels[lvl].paragraph; n += 1
		}
		if mph := match_master_placeholder(m, ph_kind, for_text = true); mph != nil {
			sources[n] = mph.levels[lvl].paragraph; n += 1
		}
	}
	if bucket := master_style_bucket(m, is_placeholder, ph_kind); bucket != nil {
		sources[n] = bucket[lvl].paragraph; n += 1
	}

	out := Resolved_Paragraph_Style{
		align        = is_shape ? .Center : .Left,
		bullet_kind  = .None,
		level        = u8(lvl),
		line_spacing = 1000,
	}
	seen: u8 = 0
	for src in sources[:n] {
		missing := src.mask & ~seen
		if missing == 0 {
			continue
		}
		if missing & PARA_ALIGN != 0 {
			out.align = src.align
			seen |= PARA_ALIGN
		}
		if missing & PARA_BULLET != 0 {
			out.bullet_kind = src.bullet_kind
			out.bullet_char = src.bullet_char
			seen |= PARA_BULLET
		}
		if missing & PARA_LEVEL != 0 {
			out.level = src.level
			seen |= PARA_LEVEL
		}
		if missing & PARA_MARGIN_LEFT != 0 {
			out.margin_left = src.margin_left
			seen |= PARA_MARGIN_LEFT
		}
		if missing & PARA_INDENT != 0 {
			out.indent = src.indent
			seen |= PARA_INDENT
		}
		if missing & PARA_LINE_SPACING != 0 {
			out.line_spacing = src.line_spacing
			seen |= PARA_LINE_SPACING
		}
		if missing & PARA_SPACE != 0 {
			out.space_before = src.space_before
			out.space_after = src.space_after
			seen |= PARA_SPACE
		}
	}
	return out
}

resolve_font_family :: proc(d: ^Deck, m: ^Master, family: u8) -> (name: string, index: u8) {
	if d == nil {
		return "", 0
	}
	idx := family
	switch family {
	case FONT_SCHEME_MAJOR:
		idx = m != nil && m.major_font != 0 ? m.major_font : d.fonts.default_family
	case FONT_SCHEME_MINOR:
		idx = m != nil && m.minor_font != 0 ? m.minor_font : d.fonts.default_family
	case 0:
		idx = d.fonts.default_family
	}
	return font_name(&d.fonts, idx), idx
}

// Decision 7: default text colour inside filled shapes contrasts with the fill
// (Lt1 on dark or accent fills, Tx1 on light or transparent fills).
@(private = "file")
color_luminance :: proc(c: dagda.Color) -> f64 {
	return (0.2126 * f64(c.r) + 0.7152 * f64(c.g) + 0.0722 * f64(c.b)) / 255.0
}

@(private = "file")
shape_contrast_color :: proc(m: ^Master, l: ^Layout, fill: Color_Value) -> dagda.Color {
	rgba := resolve_color_in(m, l, fill)
	if rgba.a == 0 {
		return resolve_scheme_color(m, l, .Tx1)
	}
	lum := color_luminance(rgba)
	is_accent := fill.kind == .Scheme && fill.role >= .Accent1 && fill.role <= .Accent6
	if lum < 0.5 || (is_accent && lum < 0.6) {
		if m != nil {
			return m.colors[u8(Scheme_Slot.Lt1)]
		}
		return theme_colors(.Office_Light)[u8(Scheme_Slot.Lt1)]
	}
	tx1 := resolve_scheme_color(m, l, .Tx1)
	if color_luminance(tx1) >= 0.5 {
		if m != nil {
			return m.colors[u8(Scheme_Slot.Dk1)]
		}
		return theme_colors(.Office_Light)[u8(Scheme_Slot.Dk1)]
	}
	return tx1
}

resolve_character :: proc(
	d: ^Deck,
	s: ^Slide,
	level: u8,
	run: Character,
	is_placeholder := false,
	ph_kind := Placeholder_Type.Body,
	ph_index: u32 = 0,
	default_size: u16 = 0,
	is_shape := false,
	shape_fill := Color_Value{},
) -> Resolved_Character {
	m, l := slide_master_layout(d, s)
	return resolve_character_in(d, m, l, level, run, is_placeholder, ph_kind, ph_index, default_size, is_shape, shape_fill)
}

// resolve_character_in is resolve_character over layout l (nil for the
// master's own text) of master m.
resolve_character_in :: proc(
	d: ^Deck,
	m: ^Master,
	l: ^Layout,
	level: u8,
	run: Character,
	is_placeholder := false,
	ph_kind := Placeholder_Type.Body,
	ph_index: u32 = 0,
	default_size: u16 = 0,
	is_shape := false,
	shape_fill := Color_Value{},
) -> Resolved_Character {
	lvl := int(min(level, u8(MAX_TEXT_LEVELS - 1)))

	sources: [4]Character
	n := 0
	r := run
	if r.size == 0 && default_size != 0 {
		r.size = default_size
	}
	sources[n] = r; n += 1
	if is_placeholder {
		if lph := match_layout_placeholder(l, ph_kind, ph_index); lph != nil {
			sources[n] = lph.levels[lvl].character; n += 1
		}
		if mph := match_master_placeholder(m, ph_kind, for_text = true); mph != nil {
			sources[n] = mph.levels[lvl].character; n += 1
		}
	}
	if bucket := master_style_bucket(m, is_placeholder, ph_kind); bucket != nil {
		sources[n] = bucket[lvl].character; n += 1
	}

	bits: u8 = 0
	bits_seen: u8 = 0
	family: u8 = 0
	size: u16 = 0
	ink: u32 = 0
	highlight: u32 = 0
	char_spacing: i16 = 0

	for src, idx in sources[:n] {
		mask := src.bits_mask | src.bits
		new_bits := mask & ~bits_seen
		if new_bits != 0 {
			bits |= src.bits & new_bits
			bits_seen |= new_bits
		}
		if family == 0 && src.family != 0 {
			family = src.family
		}
		if size == 0 && src.size != 0 {
			size = src.size
		}
		if ink == 0 && src.ink != 0 && (!is_shape || idx == 0) {
			ink = src.ink
		}
		if highlight == 0 && src.highlight != 0 {
			highlight = src.highlight
		}
		if char_spacing == 0 && src.char_spacing != 0 {
			char_spacing = src.char_spacing
		}
	}

	if family == 0 {
		family = (is_placeholder && ph_kind == .Title) ? FONT_SCHEME_MAJOR : FONT_SCHEME_MINOR
	}
	if size == 0 {
		if is_placeholder && ph_kind == .Title {
			size = 3600
		} else if is_shape {
			size = 1800
		} else {
			size = 2200
		}
	}

	fam_name, fam_idx := resolve_font_family(d, m, family)
	color: dagda.Color
	if ink != 0 {
		color = resolve_ink_in(m, l, ink)
	} else if is_shape {
		color = shape_contrast_color(m, l, shape_fill)
	} else {
		color = resolve_scheme_color(m, l, .Tx1)
	}

	has_hl := highlight != 0
	hl_color := has_hl ? resolve_ink_in(m, l, highlight) : dagda.Color{}

	return {
		bold          = (bits & BOLD) != 0,
		italic        = (bits & ITALIC) != 0,
		underline     = (bits & UNDERLINE) != 0,
		strikethrough = (bits & STRIKETHROUGH) != 0,
		family        = fam_name,
		family_index  = fam_idx,
		size          = size,
		color         = color,
		has_highlight = has_hl,
		highlight     = hl_color,
		char_spacing  = char_spacing,
	}
}

resolve_header_footer :: proc(d: ^Deck, s: ^Slide) -> Resolved_Header_Footer {
	num := 0
	if d != nil && s != nil {
		idx := slide_index(d, s.id)
		if idx >= 0 {
			num = idx + 1
		}
	}
	if s != nil && s.has_footer_override {
		f := s.footer
		return {
			show_date         = (f.flags & FOOTER_SHOW_DATE) != 0,
			date_auto         = (f.flags & FOOTER_DATE_AUTO) != 0,
			show_footer       = (f.flags & FOOTER_SHOW_FOOTER) != 0,
			show_slide_number = (f.flags & FOOTER_SHOW_SLIDE_NUMBER) != 0,
			date_format       = f.date_format,
			date_text         = string(f.date_text),
			footer_text       = string(f.footer_text),
			slide_number      = num,
		}
	}
	if d == nil {
		return {slide_number = num}
	}
	f := d.footer
	if (f.flags & FOOTER_DONT_SHOW_ON_TITLE) != 0 {
		_, l := slide_master_layout(d, s)
		if l != nil && l.kind == .Title_Slide {
			return {
				date_format  = f.date_format,
				date_text    = string(f.date_text),
				footer_text  = string(f.footer_text),
				slide_number = num,
			}
		}
	}
	return {
		show_date         = (f.flags & FOOTER_SHOW_DATE) != 0,
		date_auto         = (f.flags & FOOTER_DATE_AUTO) != 0,
		show_footer       = (f.flags & FOOTER_SHOW_FOOTER) != 0,
		show_slide_number = (f.flags & FOOTER_SHOW_SLIDE_NUMBER) != 0,
		date_format       = f.date_format,
		date_text         = string(f.date_text),
		footer_text       = string(f.footer_text),
		slide_number      = num,
	}
}

// Compute the text-wrapping box inside a Rectangle or Ellipse shape.
resolve_shape_text_rect :: proc(sh: Shape, body_props: Resolved_Body_Props) -> Box_Rect {
	base := sh.rect
	if sh.kind == .Ellipse {
		inv_sqrt2 :: 0.7071067811865475
		iw := max(i32(1), i32(math.round(f64(sh.rect.width) * inv_sqrt2)))
		ih := max(i32(1), i32(math.round(f64(sh.rect.height) * inv_sqrt2)))
		base = {
			x      = sh.rect.x + (sh.rect.width - iw) / 2,
			y      = sh.rect.y + (sh.rect.height - ih) / 2,
			width  = iw,
			height = ih,
		}
	} else if is_preset(sh) {
		x0, y0, x1, y1 := preset_text_box(sh)
		base = {
			x      = sh.rect.x + i32(math.round(x0)),
			y      = sh.rect.y + i32(math.round(y0)),
			width  = max(i32(1), i32(math.round(x1 - x0))),
			height = max(i32(1), i32(math.round(y1 - y0))),
		}
	}
	left, top, right, bottom := body_props.insets[0], body_props.insets[1], body_props.insets[2], body_props.insets[3]
	w := max(i32(1), base.width - left - right)
	h := max(i32(1), base.height - top - bottom)
	x := base.x + min(left, max(i32(0), base.width - w))
	y := base.y + min(top, max(i32(0), base.height - h))
	return {x = x, y = y, width = w, height = h}
}
