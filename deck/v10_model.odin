package deck

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

MIN_MASTERS :: 1
MAX_MASTERS :: 8
MIN_MASTER_LAYOUTS :: 1
MAX_MASTER_LAYOUTS :: 32
MAX_PLACEHOLDERS :: 16
MAX_ART_OBJECTS :: 64
MAX_SLIDE_OBJECTS :: 200
MAX_GUIDES :: 32
MAX_TEXT_LEVELS :: 9
MAX_NAME_BYTES :: 96
MAX_FOOTER_BYTES :: 256

MASTER_ID_START :: u64(1) << 44
ROLE_PLACEHOLDER :: "slide.placeholder"

MIN_SLIDE_DIM_EMU :: i32(914_400)     // 1 inch
MAX_SLIDE_DIM_EMU :: i32(51_206_400)  // 56 inches
MIN_GRID_SPACING_EMU :: i32(12_700)
MAX_GRID_SPACING_EMU :: i32(1_905_000)

FONT_SCHEME_MAJOR :: u8(254)
FONT_SCHEME_MINOR :: u8(255)
THEME_HINT_CUSTOM :: u8(255)

STRIKETHROUGH :: u8(8)
CHAR_BITS_ALL :: BOLD | ITALIC | UNDERLINE | STRIKETHROUGH
MAX_CHAR_SPACING :: i16(10000)
MIN_CHAR_SPACING :: i16(-10000)

INK_SCHEME :: u32(2 << 24)

PARA_ALIGN :: u8(1 << 0)
PARA_BULLET :: u8(1 << 1)
PARA_LEVEL :: u8(1 << 2)
PARA_MARGIN_LEFT :: u8(1 << 3)
PARA_INDENT :: u8(1 << 4)
PARA_LINE_SPACING :: u8(1 << 5)
PARA_SPACE :: u8(1 << 6)
PARA_MASK_ALL :: u8(0x7F)

FOOTER_SHOW_DATE :: u8(1 << 0)
FOOTER_DATE_AUTO :: u8(1 << 1)
FOOTER_SHOW_FOOTER :: u8(1 << 2)
FOOTER_SHOW_SLIDE_NUMBER :: u8(1 << 3)
FOOTER_DONT_SHOW_ON_TITLE :: u8(1 << 4)
FOOTER_FLAGS_ALL :: u8(0x1F)

// Non-critical Ext_Block sub-tags for #55 object name and visibility.
EXT_SUBTAG_OBJECT_NAME :: u8(0x01)
EXT_SUBTAG_OBJECT_HIDDEN :: u8(0x02)
// Non-critical Ext_Block sub-tag of a slide record for its groups (#85).
EXT_SUBTAG_SLIDE_GROUPS :: u8(0x03)
// Non-critical Ext_Block sub-tag of a picture Shape for its crop (#82).
EXT_SUBTAG_PICTURE_CROP :: u8(0x05)

DEFAULT_TEXT_INSETS :: [4]i32{91_440, 45_720, 91_440, 45_720}
DEFAULT_DATE_RECT :: Box_Rect{727_881, 6_350_000, 2_800_000, 350_000}
DEFAULT_FOOTER_RECT :: Box_Rect{3_800_000, 6_350_000, 4_592_000, 350_000}
DEFAULT_SLIDE_NUMBER_RECT :: Box_Rect{8_664_120, 6_350_000, 2_800_000, 350_000}

Master_Id :: distinct u64
Layout_Id :: distinct u64

Name_Text :: struct {
	bytes:  [MAX_NAME_BYTES]u8,
	length: u8,
}

Scheme_Slot :: enum u8 {
	Dk1       = 0,
	Lt1       = 1,
	Dk2       = 2,
	Lt2       = 3,
	Accent1   = 4,
	Accent2   = 5,
	Accent3   = 6,
	Accent4   = 7,
	Accent5   = 8,
	Accent6   = 9,
	Hlink     = 10,
	Fol_Hlink = 11,
}

Color_Role :: enum u8 {
	Bg1       = 0,
	Tx1       = 1,
	Bg2       = 2,
	Tx2       = 3,
	Accent1   = 4,
	Accent2   = 5,
	Accent3   = 6,
	Accent4   = 7,
	Accent5   = 8,
	Accent6   = 9,
	Hlink     = 10,
	Fol_Hlink = 11,
}

Color_Kind :: enum u8 {
	Inherit     = 0,
	Transparent = 1,
	Direct      = 2,
	Scheme      = 3,
}

Color_Value :: struct {
	kind: Color_Kind,
	role: Color_Role,
	tint: i16,
	rgba: dagda.Color,
}

Background_Kind :: enum u8 {
	Inherit = 0,
	Solid   = 1,
	Picture = 2,
}

Background_Fit :: enum u8 {
	Fill = 0,
	Fit  = 1,
}

Background :: struct {
	kind:  Background_Kind,
	color: Color_Value,
	fit:   Background_Fit,
	image: Image_Hash,
}

Placeholder_Type :: enum u8 {
	Title        = 0,
	Body         = 1,
	Subtitle     = 2,
	Object       = 3,
	Picture      = 4,
	Date         = 5,
	Footer       = 6,
	Slide_Number = 7,
}

Layout_Kind :: enum u8 {
	Title_and_Content    = 0,
	Title_Slide          = 1,
	Section_Header       = 2,
	Blank                = 3,
	Two_Content          = 4,
	Comparison           = 5,
	Title_Only           = 6,
	Picture_With_Caption = 7,
	Custom               = 255,
}

Paragraph_Align :: enum u8 {
	Inherit = 0,
	Left    = 1,
	Center  = 2,
	Right   = 3,
	Justify = 4,
}

Bullet_Kind :: enum u8 {
	Inherit     = 0,
	None        = 1,
	Char        = 2,
	Arabic      = 3,
	Alpha_Lower = 4,
	Alpha_Upper = 5,
	Roman_Lower = 6,
	Roman_Upper = 7,
}

Paragraph_Style :: struct {
	mask:         u8,
	align:        Paragraph_Align,
	bullet_kind:  Bullet_Kind,
	bullet_char:  rune,
	level:        u8,
	margin_left:  i32,
	indent:       i32,
	line_spacing: u16,
	space_before: u16,
	space_after:  u16,
}

Paragraph_Entry :: struct {
	paragraph: int,
	style:     Paragraph_Style,
}

Text_V_Align :: enum u8 {
	Inherit = 0,
	Top     = 1,
	Middle  = 2,
	Bottom  = 3,
}

Text_Body_Props :: struct {
	valign:     Text_V_Align,
	has_insets: bool,
	insets:     [4]i32,
}

Text_Level_Style :: struct {
	paragraph: Paragraph_Style,
	character: Character,
}

Text_Style_List :: [MAX_TEXT_LEVELS]Text_Level_Style

// The text and its formatting live in an embedded Field so the text editing
// procedures (commit, formatting, find) can address shape text by the shape's
// ID. Its info, revision and rect mirror the owning shape and are refreshed
// by shape_text_field; only text and format are stored.
Shape_Text :: struct {
	using field:  Field,
	default_size: u16,
	body_props:   Text_Body_Props,
}

Date_Format :: enum u8 {
	ISO        = 0,
	Long       = 1,
	Short_US   = 2,
	Short_EU   = 3,
	Month_Year = 4,
}

Header_Footer :: struct {
	flags:       u8,
	date_format: Date_Format,
	date_text:   []u8,
	footer_text: []u8,
}

Guide_Orientation :: enum u8 {
	Vertical   = 0,
	Horizontal = 1,
}

Guide :: struct {
	orientation: Guide_Orientation,
	position:    i32,
}

Art_Kind :: enum u8 {
	Shape    = 1,
	Text_Box = 2,
}

Art_Object :: struct {
	kind:  Art_Kind,
	shape: Shape,
	box:   Text_Box,
}

Master_Placeholder :: struct {
	id:          dagda.Object_Id,
	revision:    dagda.Revision,
	kind:        Placeholder_Type,
	index:       u32,
	locked:      bool,
	has_prompt:  bool,
	rect:        Box_Rect,
	body_props:  Text_Body_Props,
	levels:      Text_Style_List,
	prompt_text: []u8,
	unknown_ext: []u8,
}

Layout_Placeholder :: struct {
	id:          dagda.Object_Id,
	revision:    dagda.Revision,
	kind:        Placeholder_Type,
	index:       u32,
	locked:      bool,
	has_rect:    bool,
	rect:        Box_Rect,
	body_props:  Text_Body_Props,
	levels:      Text_Style_List,
	unknown_ext: []u8,
}

Slide_Placeholder :: struct {
	field:        Field,
	present:      bool, // false only for an absent primary title or body stand-in
	kind:         Placeholder_Type,
	index:        u32,
	has_rect:     bool,
	body_props:   Text_Body_Props,
	locked:       bool,
	has_image:    bool,
	image:        Image_Hash,
	name:         Name_Text,
	hidden:       bool,
	unknown_ext:  []u8,
}

Placeholder_Meta :: struct {
	present:    bool,
	kind:       Placeholder_Type,
	index:      u32,
	has_rect:   bool,
	body_props: Text_Body_Props,
	locked:     bool,
	hidden:     bool,
}

Unknown_Section :: struct {
	tag:     [4]u8,
	payload: []u8,
}

Layout :: struct {
	id:                     Layout_Id,
	revision:               dagda.Revision,
	name:                   Name_Text,
	kind:                   Layout_Kind,
	show_master_shapes:     bool,
	has_color_map_override: bool,
	color_map_override:     [12]Scheme_Slot,
	background:             Background,
	placeholders:           [dynamic]Layout_Placeholder,
	art:                    [dynamic]Art_Object,
	unknown_ext:            []u8,
}

Master :: struct {
	id:           Master_Id,
	revision:     dagda.Revision,
	name:         Name_Text,
	theme_hint:   u8,
	colors:       [12]dagda.Color,
	color_map:    [12]Scheme_Slot,
	major_font:   u8,
	minor_font:   u8,
	background:   Background,
	title_style:  Text_Style_List,
	body_style:   Text_Style_List,
	other_style:  Text_Style_List,
	placeholders: [dynamic]Master_Placeholder,
	art:          [dynamic]Art_Object,
	layouts:      [dynamic]Layout,
	unknown_ext:  []u8,
}

// --- Name helpers ---

valid_short_text :: proc(s: string) -> bool {
	if len(s) > MAX_NAME_BYTES || !utf8.valid_string(s) {
		return false
	}
	for c in s {
		if c < 0x20 || c == 0x7F || c == 0xFFFE || c == 0xFFFF {
			return false
		}
	}
	return true
}

name_from_string :: proc(s: string) -> (out: Name_Text, ok: bool) {
	if !valid_short_text(s) {
		return {}, false
	}
	out.length = u8(copy(out.bytes[:], transmute([]u8)s))
	return out, true
}

name_string :: proc(n: ^Name_Text) -> string {
	return string(n.bytes[:n.length])
}

name_equal :: proc(a, b: Name_Text) -> bool {
	if a.length != b.length {
		return false
	}
	la, lb := a, b
	return string(la.bytes[:la.length]) == string(lb.bytes[:lb.length])
}

// --- Color & Ink helpers ---

color_from_rgba :: proc(c: dagda.Color) -> Color_Value {
	if c.a == 0 {
		return {kind = .Transparent}
	}
	return {kind = .Direct, rgba = c}
}

color_scheme :: proc(role: Color_Role, tint: i16 = 0, alpha: u8 = 255) -> Color_Value {
	return {kind = .Scheme, role = role, tint = tint, rgba = {0, 0, 0, alpha}}
}

color_transparent :: proc() -> Color_Value {
	return {kind = .Transparent}
}

color_inherit :: proc() -> Color_Value {
	return {kind = .Inherit}
}

ink_scheme :: proc(role: Color_Role, tint: i16 = 0) -> u32 {
	return INK_SCHEME | (u32(u16(tint)) << 8) | u32(u8(role))
}

valid_ink :: proc(ink: u32) -> bool {
	if ink == 0 {
		return true
	}
	tag := ink >> 24
	if tag == 1 {
		return true
	}
	if tag == 2 {
		role := u8(ink & 0xFF)
		tint := i16(u16((ink >> 8) & 0xFFFF))
		return role <= u8(Color_Role.Fol_Hlink) && tint >= -10000 && tint <= 10000
	}
	return false
}

valid_color_value :: proc(cv: Color_Value, allow_inherit := true) -> bool {
	switch cv.kind {
	case .Inherit:
		return allow_inherit && cv.role == .Bg1 && cv.tint == 0 && cv.rgba == {}
	case .Transparent:
		return cv.role == .Bg1 && cv.tint == 0 && cv.rgba == {}
	case .Direct:
		return cv.role == .Bg1 && cv.tint == 0
	case .Scheme:
		return u8(cv.role) <= u8(Color_Role.Fol_Hlink) && cv.tint >= -10000 && cv.tint <= 10000 &&
		       cv.rgba.r == 0 && cv.rgba.g == 0 && cv.rgba.b == 0
	}
	return false
}

valid_background :: proc(bg: Background, allow_inherit := true) -> bool {
	switch bg.kind {
	case .Inherit:
		return allow_inherit && bg.color == {} && bg.fit == .Fill && bg.image == {}
	case .Solid:
		return valid_color_value(bg.color, allow_inherit = false) && bg.fit == .Fill && bg.image == {}
	case .Picture:
		return u8(bg.fit) <= u8(Background_Fit.Fit) && valid_color_value(bg.color, allow_inherit = false) && bg.image != {}
	}
	return false
}

valid_body_props :: proc(bp: Text_Body_Props) -> bool {
	if u8(bp.valign) > u8(Text_V_Align.Bottom) {
		return false
	}
	if bp.has_insets {
		for v in bp.insets {
			if v < 0 {
				return false
			}
		}
	}
	return true
}

valid_paragraph_style :: proc(ps: Paragraph_Style, require_non_empty := false) -> bool {
	if ps.mask & ~PARA_MASK_ALL != 0 {
		return false
	}
	if require_non_empty && ps.mask == 0 {
		return false
	}
	if ps.mask & PARA_ALIGN != 0 {
		if ps.align < .Left || ps.align > .Justify {
			return false
		}
	}
	if ps.mask & PARA_BULLET != 0 {
		if ps.bullet_kind < .None || ps.bullet_kind > .Roman_Upper {
			return false
		}
		if ps.bullet_kind == .Char {
			if ps.bullet_char == 0 || !utf8.valid_rune(ps.bullet_char) {
				return false
			}
		}
	}
	if ps.mask & PARA_LEVEL != 0 {
		if ps.level >= MAX_TEXT_LEVELS {
			return false
		}
	}
	if ps.mask & PARA_MARGIN_LEFT != 0 {
		if ps.margin_left < 0 {
			return false
		}
	}
	if ps.mask & PARA_LINE_SPACING != 0 {
		if ps.line_spacing < 500 || ps.line_spacing > 10000 {
			return false
		}
	}
	if ps.mask & PARA_SPACE != 0 {
		if ps.space_before > 40000 || ps.space_after > 40000 {
			return false
		}
	}
	return true
}

valid_text_style_list :: proc(list: Text_Style_List, families: u8) -> bool {
	for lvl in list {
		if lvl.paragraph.mask != 0 && !valid_paragraph_style(lvl.paragraph, true) {
			return false
		}
		if lvl.character != {} && !valid_character(lvl.character, families) {
			return false
		}
	}
	return true
}

valid_layout_kind :: proc(kind: Layout_Kind) -> bool {
	return u8(kind) <= u8(Layout_Kind.Picture_With_Caption) || kind == .Custom
}

valid_theme_hint :: proc(hint: u8) -> bool {
	return hint <= u8(Theme.Sand) || hint == THEME_HINT_CUSTOM
}

valid_header_footer :: proc(hf: Header_Footer, is_slide_override := false) -> bool {
	if hf.flags & ~FOOTER_FLAGS_ALL != 0 {
		return false
	}
	if is_slide_override && (hf.flags & FOOTER_DONT_SHOW_ON_TITLE != 0) {
		return false
	}
	if u8(hf.date_format) > u8(Date_Format.Month_Year) {
		return false
	}
	if len(hf.date_text) > MAX_FOOTER_BYTES || !utf8.valid_string(string(hf.date_text)) {
		return false
	}
	if len(hf.footer_text) > MAX_FOOTER_BYTES || !utf8.valid_string(string(hf.footer_text)) {
		return false
	}
	return true
}

header_footer_is_empty :: proc(hf: Header_Footer) -> bool {
	return hf.flags == 0 && hf.date_format == .ISO && len(hf.date_text) == 0 && len(hf.footer_text) == 0
}

valid_slide_dimensions :: proc(w, h: i32) -> bool {
	return w >= MIN_SLIDE_DIM_EMU && w <= MAX_SLIDE_DIM_EMU &&
	       h >= MIN_SLIDE_DIM_EMU && h <= MAX_SLIDE_DIM_EMU
}

valid_rect_in :: proc(rect: Box_Rect, slide_w, slide_h: i32) -> bool {
	return rect.width > 0 && rect.height > 0 &&
	       rect.x < slide_w && rect.y < slide_h &&
	       i64(rect.x) + i64(rect.width) > 0 && i64(rect.y) + i64(rect.height) > 0
}

slide_dimensions :: proc(d: ^Deck) -> (w, h: i32) {
	if d == nil {
		return SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU
	}
	w = d.slide_width != 0 ? d.slide_width : SLIDE_WIDTH_EMU
	h = d.slide_height != 0 ? d.slide_height : SLIDE_HEIGHT_EMU
	return
}

valid_rect_for_deck :: proc(d: ^Deck, rect: Box_Rect) -> bool {
	w, h := slide_dimensions(d)
	return valid_rect_in(rect, w, h)
}

// Clamp a rectangle so it intersects the target slide [0, slide_w) x [0, slide_h).
// Rectangles that already intersect the slide are returned unchanged.
clamp_rect_to_slide :: proc(rect: Box_Rect, slide_w, slide_h: i32) -> Box_Rect {
	r := rect
	if r.width <= 0 { r.width = 1 }
	if r.height <= 0 { r.height = 1 }
	if valid_rect_in(r, slide_w, slide_h) {
		return r
	}
	if r.x >= slide_w {
		r.x = max(0, slide_w - r.width)
	} else if i64(r.x) + i64(r.width) <= 0 {
		r.x = 0
	}
	if r.y >= slide_h {
		r.y = max(0, slide_h - r.height)
	} else if i64(r.y) + i64(r.height) <= 0 {
		r.y = 0
	}
	return r
}

valid_guide :: proc(g: Guide, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU) -> bool {
	if g.orientation == .Vertical {
		return g.position >= 0 && g.position <= slide_w
	}
	if g.orientation == .Horizontal {
		return g.position >= 0 && g.position <= slide_h
	}
	return false
}

valid_grid_spacing :: proc(spacing: i32) -> bool {
	return spacing == 0 || (spacing >= MIN_GRID_SPACING_EMU && spacing <= MAX_GRID_SPACING_EMU)
}

// --- Ownership / Clone / Equality / Hash helpers ---

free_header_footer :: proc(hf: Header_Footer, alloc: mem.Allocator) {
	delete(hf.date_text, alloc)
	delete(hf.footer_text, alloc)
}

clone_header_footer :: proc(hf: Header_Footer, alloc: mem.Allocator) -> (out: Header_Footer, err: Error) {
	out.flags = hf.flags
	out.date_format = hf.date_format
	if len(hf.date_text) > 0 {
		out.date_text = clone_text(string(hf.date_text), alloc) or_return
	}
	if len(hf.footer_text) > 0 {
		ft, fe := clone_text(string(hf.footer_text), alloc)
		if fe != .None {
			delete(out.date_text, alloc)
			return {}, fe
		}
		out.footer_text = ft
	}
	return out, .None
}

header_footer_equal :: proc(a, b: Header_Footer) -> bool {
	return a.flags == b.flags && a.date_format == b.date_format &&
	       string(a.date_text) == string(b.date_text) &&
	       string(a.footer_text) == string(b.footer_text)
}

header_footer_hash :: proc(hf: Header_Footer) -> u64 {
	h: u64 = 14695981039346656037
	h = (h ~ u64(hf.flags)) * 1099511628211
	h = (h ~ u64(hf.date_format)) * 1099511628211
	h = (h ~ text_hash(hf.date_text)) * 1099511628211
	h = (h ~ text_hash(hf.footer_text)) * 1099511628211
	return h
}

free_shape_text :: proc(st: Shape_Text, alloc: mem.Allocator) {
	delete(st.text, alloc)
	free_format(st.format)
}

clone_shape_text :: proc(st: Shape_Text, alloc: mem.Allocator) -> (out: Shape_Text, err: Error) {
	out.default_size = st.default_size
	out.body_props = st.body_props
	if len(st.text) > 0 {
		out.text = clone_text(string(st.text), alloc) or_return
	}
	f, fe := clone_format(st.format, alloc)
	if fe != .None {
		delete(out.text, alloc)
		return {}, fe
	}
	out.format = f
	return out, .None
}

shape_text_equal :: proc(a, b: Shape_Text) -> bool {
	return a.default_size == b.default_size &&
	       a.body_props == b.body_props &&
	       string(a.text) == string(b.text) &&
	       format_equal(a.format, b.format)
}

shape_text_hash :: proc(st: Shape_Text) -> u64 {
	h: u64 = 14695981039346656037
	h = (h ~ u64(st.default_size)) * 1099511628211
	h = (h ~ body_props_hash(st.body_props)) * 1099511628211
	f := Field{text = st.text, format = st.format}
	h = (h ~ field_hash(&f)) * 1099511628211
	return h
}

body_props_hash :: proc(bp: Text_Body_Props) -> u64 {
	h: u64 = 14695981039346656037
	h = (h ~ u64(bp.valign)) * 1099511628211
	h = (h ~ u64(bp.has_insets ? 1 : 0)) * 1099511628211
	if bp.has_insets {
		for v in bp.insets {
			h = (h ~ u64(u32(v))) * 1099511628211
		}
	}
	return h
}

clone_bytes :: proc(src: []u8, alloc: mem.Allocator) -> (out: []u8, err: Error) {
	if len(src) == 0 { return nil, .None }
	buf, aerr := make([]u8, len(src), alloc)
	if aerr != nil { return nil, .Alloc_Failed }
	copy(buf, src)
	return buf, .None
}

free_unknown_sections :: proc(secs: ^[dynamic]Unknown_Section, alloc: mem.Allocator) {
	for s in secs^ {
		delete(s.payload, alloc)
	}
	delete(secs^)
	secs^ = nil
}

free_shape :: proc(sh: Shape, alloc: mem.Allocator) {
	if sh.has_text {
		free_shape_text(sh.text, alloc)
	}
	delete(sh.unknown_ext, alloc)
	delete(sh.alt_text, alloc)
}

clone_shape :: proc(sh: Shape, alloc: mem.Allocator) -> (out: Shape, err: Error) {
	out = sh
	out.text = {}
	out.unknown_ext = nil
	out.alt_text = nil
	if sh.has_text {
		out.text = clone_shape_text(sh.text, alloc) or_return
	}
	ext, eerr := clone_bytes(sh.unknown_ext, alloc)
	if eerr != .None {
		if out.has_text { free_shape_text(out.text, alloc) }
		return {}, eerr
	}
	out.unknown_ext = ext
	out.alt_text = nil
	alt, alerr := clone_bytes(sh.alt_text, alloc)
	if alerr != .None {
		free_shape(out, alloc)
		return {}, alerr
	}
	out.alt_text = alt
	return out, .None
}

shape_equal :: proc(a, b: Shape, ignore_revision := false) -> bool {
	if a.id != b.id || (!ignore_revision && a.revision != b.revision) || a.kind != b.kind ||
	   a.rect != b.rect || a.fill != b.fill || a.outline != b.outline ||
	   a.outline_width != b.outline_width || a.corner_radius != b.corner_radius ||
	   a.line_ends != b.line_ends || a.image != b.image || a.crop != b.crop || a.transform != b.transform ||
	   a.decorative != b.decorative || string(a.alt_text) != string(b.alt_text) ||
	   a.geometry != b.geometry || a.adjust != b.adjust ||
	   a.locked != b.locked || a.hidden != b.hidden || !name_equal(a.name, b.name) ||
	   string(a.unknown_ext) != string(b.unknown_ext) ||
	   a.has_text != b.has_text {
		return false
	}
	if a.has_text {
		return shape_text_equal(a.text, b.text)
	}
	return true
}

free_slide_placeholder :: proc(ph: Slide_Placeholder, alloc: mem.Allocator) {
	delete(ph.field.text, alloc)
	free_format(ph.field.format)
	delete(ph.unknown_ext, alloc)
}

clone_slide_placeholder :: proc(ph: Slide_Placeholder, alloc: mem.Allocator) -> (out: Slide_Placeholder, err: Error) {
	out = ph
	out.field.text = nil
	out.field.format = {}
	out.unknown_ext = nil
	if len(ph.field.text) > 0 {
		out.field.text = clone_text(string(ph.field.text), alloc) or_return
	}
	f, fe := clone_format(ph.field.format, alloc)
	if fe != .None {
		delete(out.field.text, alloc)
		return {}, fe
	}
	out.field.format = f
	ext, eerr := clone_bytes(ph.unknown_ext, alloc)
	if eerr != .None {
		free_format(out.field.format)
		delete(out.field.text, alloc)
		return {}, eerr
	}
	out.unknown_ext = ext
	return out, .None
}

free_art_object :: proc(art: Art_Object, alloc: mem.Allocator) {
	switch art.kind {
	case .Shape:
		free_shape(art.shape, alloc)
	case .Text_Box:
		free_text_box(art.box, alloc)
	}
}

free_master_placeholder :: proc(ph: Master_Placeholder, alloc: mem.Allocator) {
	delete(ph.prompt_text, alloc)
	delete(ph.unknown_ext, alloc)
}

free_layout :: proc(l: Layout, alloc: mem.Allocator) {
	for ph in l.placeholders {
		delete(ph.unknown_ext, alloc)
	}
	delete(l.placeholders)
	for art in l.art {
		free_art_object(art, alloc)
	}
	delete(l.art)
	delete(l.unknown_ext, alloc)
}

free_master :: proc(m: Master, alloc: mem.Allocator) {
	for ph in m.placeholders {
		free_master_placeholder(ph, alloc)
	}
	delete(m.placeholders)
	for art in m.art {
		free_art_object(art, alloc)
	}
	delete(m.art)
	for l in m.layouts {
		free_layout(l, alloc)
	}
	delete(m.layouts)
	delete(m.unknown_ext, alloc)
}

free_masters :: proc(masters: ^[dynamic]Master, alloc: mem.Allocator) {
	for m in masters^ {
		free_master(m, alloc)
	}
	delete(masters^)
	masters^ = nil
}

// --- Built-in Theme Schemes & Synthesized Default Master / Layouts ---

IDENTITY_COLOR_MAP :: [12]Scheme_Slot{
	.Lt1, .Dk1, .Lt2, .Dk2,
	.Accent1, .Accent2, .Accent3, .Accent4, .Accent5, .Accent6,
	.Hlink, .Fol_Hlink,
}

DARK_COLOR_MAP :: [12]Scheme_Slot{
	.Dk1, .Lt1, .Dk2, .Lt2,
	.Accent1, .Accent2, .Accent3, .Accent4, .Accent5, .Accent6,
	.Hlink, .Fol_Hlink,
}

theme_name :: proc(theme: Theme) -> string {
	switch theme {
	case .Office_Light: return "Office Light"
	case .Office_Dark:  return "Office Dark"
	case .Slate:        return "Slate"
	case .Ocean:        return "Ocean"
	case .Sand:         return "Sand"
	}
	return "Office Light"
}

theme_is_dark :: proc(theme: Theme) -> bool {
	return theme == .Office_Dark || theme == .Slate
}

theme_color_map :: proc(theme: Theme) -> [12]Scheme_Slot {
	return theme_is_dark(theme) ? DARK_COLOR_MAP : IDENTITY_COLOR_MAP
}

theme_colors :: proc(theme: Theme) -> [12]dagda.Color {
	rgb :: proc(hex: u32) -> dagda.Color {
		return {u8(hex >> 16), u8(hex >> 8), u8(hex), 255}
	}
	p := palette(theme)
	if theme_is_dark(theme) {
		return {
			p.background, // Dk1 (mapped from Bg1)
			p.title,      // Lt1 (mapped from Tx1)
			rgb(0x283240),// Dk2 (mapped from Bg2)
			p.body,       // Lt2 (mapped from Tx2)
			p.accent,     // Accent1
			p.outline,    // Accent2
			p.line,       // Accent3
			rgb(0x70ad47),// Accent4
			rgb(0xed7d31),// Accent5
			rgb(0xffc000),// Accent6
			rgb(0x5b9bd5),// Hlink
			rgb(0xa5a5a5),// Fol_Hlink
		}
	}
	return {
		p.title,      // Dk1 (mapped from Tx1)
		p.background, // Lt1 (mapped from Bg1)
		p.body,       // Dk2 (mapped from Tx2)
		rgb(0xe7e6e6),// Lt2 (mapped from Bg2)
		p.accent,     // Accent1
		p.outline,    // Accent2
		p.line,       // Accent3
		rgb(0x70ad47),// Accent4
		rgb(0xed7d31),// Accent5
		rgb(0xffc000),// Accent6
		rgb(0x0563c1),// Hlink
		rgb(0x954f72),// Fol_Hlink
	}
}

sync_master_theme :: proc(m: ^Master, theme: Theme) {
	m.theme_hint = u8(theme)
	m.name, _ = name_from_string(theme_name(theme))
	m.colors = theme_colors(theme)
	m.color_map = theme_color_map(theme)
}

preset_to_layout_kind :: proc(layout: Slide_Layout) -> Layout_Kind {
	switch layout {
	case .Title_and_Content: return .Title_and_Content
	case .Title_Slide:       return .Title_Slide
	case .Section_Header:    return .Section_Header
	case .Blank:             return .Blank
	}
	return .Title_and_Content
}

layout_kind_to_preset :: proc(kind: Layout_Kind) -> Slide_Layout {
	#partial switch kind {
	case .Title_and_Content: return .Title_and_Content
	case .Title_Slide:       return .Title_Slide
	case .Section_Header:    return .Section_Header
	case .Blank:             return .Blank
	}
	return .Title_and_Content
}

is_primary_body_kind :: proc(kind: Placeholder_Type) -> bool {
	return kind == .Body || kind == .Subtitle || kind == .Object
}

// slide_placeholder_count is how many placeholders the slide shows and
// saves: every one but an absent, empty primary title or body.
slide_placeholder_count :: proc(s: ^Slide) -> int {
	if s == nil { return 0 }
	n := 0
	for &ph, k in s.placeholders {
		if placeholder_shown(&ph, k) { n += 1 }
	}
	return n
}

// placeholder_shown reports whether the placeholder at slot k is on the
// slide: always for one after the primary title and body, which are shown
// when present or once they hold text.
placeholder_shown :: proc(ph: ^Slide_Placeholder, k: int) -> bool {
	return k >= FIRST_EXTRA_SLOT || ph.present || len(ph.field.text) > 0
}

// placeholder_key_taken reports whether a placeholder of the slide other
// than the one at slot except, and one that is shown, has (kind, index).
placeholder_key_taken :: proc(s: ^Slide, kind: Placeholder_Type, index: u32, except := -1) -> bool {
	if s == nil { return false }
	for &ph, k in s.placeholders {
		if k == except || !placeholder_shown(&ph, k) { continue }
		if ph.kind == kind && ph.index == index { return true }
	}
	return false
}

// unique_placeholder_key is (want_kind, want_index) when no other shown
// placeholder of the slide has that key, else want_kind with the lowest
// free index above want_index.
unique_placeholder_key :: proc(s: ^Slide, except: int, want_kind: Placeholder_Type, want_index: u32) -> (kind: Placeholder_Type, index: u32) {
	index = want_index
	for placeholder_key_taken(s, want_kind, index, except) {
		index += 1
	}
	return want_kind, index
}

// Allocate the next free ID starting at cursor^, skipping any ID present in used.
next_master_id :: proc(cursor: ^u64, used: ^map[u64]bool) -> u64 {
	id := max(MASTER_ID_START, cursor^)
	for id == 0 || (used != nil && used^[id]) {
		id += 1
	}
	if used != nil {
		used^[id] = true
	}
	cursor^ = id + 1
	return id
}

// Synthesize the canonical single Master and four built-in Layouts matching
// legacy Theme and Slide_Layout 0..3. Used by init and v1-v9 migration.
build_default_master :: proc(
	theme: Theme,
	default_font: u8,
	revision: dagda.Revision,
	used: ^map[u64]bool,
	alloc: mem.Allocator,
	extended := false,
) -> (m: Master, err: Error) {
	cursor := MASTER_ID_START
	m.id = Master_Id(next_master_id(&cursor, used))
	m.revision = revision
	sync_master_theme(&m, theme)
	m.major_font = default_font
	m.minor_font = default_font
	m.background = {
		kind  = .Solid,
		color = color_scheme(.Bg1),
	}
	m.title_style[0].character = {
		family = FONT_SCHEME_MAJOR,
		size   = 3600,
		ink    = ink_scheme(.Tx1),
	}
	for i in 0 ..< MAX_TEXT_LEVELS {
		m.body_style[i].character = {
			family = FONT_SCHEME_MINOR,
			size   = 2200,
			ink    = ink_scheme(.Tx2),
		}
		m.other_style[i].character = {
			family = FONT_SCHEME_MINOR,
			size   = 2200,
			ink    = ink_scheme(.Tx2),
		}
	}

	m.placeholders.allocator = alloc
	m.art.allocator = alloc
	m.layouts.allocator = alloc

	ok := true
	defer if !ok {
		free_master(m, alloc)
		m = {}
	}

	if reserve(&m.placeholders, 5) != nil || reserve(&m.layouts, extended ? 4 + len(EXTENDED_LAYOUTS) : 4) != nil {
		ok = false
		return {}, .Alloc_Failed
	}

	Master_PH_Spec :: struct {
		kind:  Placeholder_Type,
		index: u32,
		rect:  Box_Rect,
	}
	master_phs := [5]Master_PH_Spec{
		{.Title, 0, DEFAULT_TITLE_RECT},
		{.Body, 1, DEFAULT_BODY_RECT},
		{.Date, 10, DEFAULT_DATE_RECT},
		{.Footer, 11, DEFAULT_FOOTER_RECT},
		{.Slide_Number, 12, DEFAULT_SLIDE_NUMBER_RECT},
	}
	for spec in master_phs {
		append(&m.placeholders, Master_Placeholder{
			id       = dagda.Object_Id(next_master_id(&cursor, used)),
			revision = revision,
			kind     = spec.kind,
			index    = spec.index,
			rect     = spec.rect,
		})
	}

	// Layout 0: Title and Content
	{
		l := Layout{
			id                 = Layout_Id(next_master_id(&cursor, used)),
			revision           = revision,
			kind               = .Title_and_Content,
			show_master_shapes = true,
			background         = {kind = .Inherit},
		}
		l.name, _ = name_from_string("Title and Content")
		l.placeholders.allocator = alloc
		l.art.allocator = alloc
		if reserve(&l.placeholders, 5) != nil {
			ok = false
			return {}, .Alloc_Failed
		}
		for spec in master_phs {
			append(&l.placeholders, Layout_Placeholder{
				id       = dagda.Object_Id(next_master_id(&cursor, used)),
				revision = revision,
				kind     = spec.kind,
				index    = spec.index,
				has_rect = false,
			})
		}
		append(&m.layouts, l)
	}

	// Layout 1: Title Slide
	{
		place := layout_placement(.Title_Slide)
		l := Layout{
			id                 = Layout_Id(next_master_id(&cursor, used)),
			revision           = revision,
			kind               = .Title_Slide,
			show_master_shapes = true,
			background         = {kind = .Inherit},
		}
		l.name, _ = name_from_string("Title Slide")
		l.placeholders.allocator = alloc
		l.art.allocator = alloc
		if reserve(&l.placeholders, 2) != nil {
			ok = false
			return {}, .Alloc_Failed
		}
		append(&l.placeholders, Layout_Placeholder{
			id       = dagda.Object_Id(next_master_id(&cursor, used)),
			revision = revision,
			kind     = .Title,
			index    = 0,
			has_rect = true,
			rect     = place.title,
		})
		append(&l.placeholders, Layout_Placeholder{
			id       = dagda.Object_Id(next_master_id(&cursor, used)),
			revision = revision,
			kind     = .Subtitle,
			index    = 1,
			has_rect = true,
			rect     = place.body,
		})
		append(&m.layouts, l)
	}

	// Layout 2: Section Header
	{
		place := layout_placement(.Section_Header)
		l := Layout{
			id                 = Layout_Id(next_master_id(&cursor, used)),
			revision           = revision,
			kind               = .Section_Header,
			show_master_shapes = true,
			background         = {kind = .Inherit},
		}
		l.name, _ = name_from_string("Section Header")
		l.placeholders.allocator = alloc
		l.art.allocator = alloc
		if reserve(&l.placeholders, 2) != nil {
			ok = false
			return {}, .Alloc_Failed
		}
		append(&l.placeholders, Layout_Placeholder{
			id       = dagda.Object_Id(next_master_id(&cursor, used)),
			revision = revision,
			kind     = .Title,
			index    = 0,
			has_rect = true,
			rect     = place.title,
		})
		append(&l.placeholders, Layout_Placeholder{
			id       = dagda.Object_Id(next_master_id(&cursor, used)),
			revision = revision,
			kind     = .Body,
			index    = 1,
			has_rect = true,
			rect     = place.body,
		})
		append(&m.layouts, l)
	}

	// Layout 3: Blank
	{
		l := Layout{
			id                 = Layout_Id(next_master_id(&cursor, used)),
			revision           = revision,
			kind               = .Blank,
			show_master_shapes = true,
			background         = {kind = .Inherit},
		}
		l.name, _ = name_from_string("Blank")
		l.placeholders.allocator = alloc
		l.art.allocator = alloc
		append(&m.layouts, l)
	}

	if extended {
		for spec in EXTENDED_LAYOUTS {
			l := Layout{
				id                 = Layout_Id(next_master_id(&cursor, used)),
				revision           = revision,
				kind               = spec.kind,
				show_master_shapes = true,
				background         = {kind = .Inherit},
			}
			l.name, _ = name_from_string(spec.name)
			l.placeholders.allocator = alloc
			l.art.allocator = alloc
			if reserve(&l.placeholders, 1 + len(spec.content) + 3) != nil {
				ok = false
				return {}, .Alloc_Failed
			}
			append(&l.placeholders, Layout_Placeholder{id = dagda.Object_Id(next_master_id(&cursor, used)), revision = revision, kind = .Title, index = 0})
			for c in spec.content {
				if c.rect.width == 0 { break }
				append(&l.placeholders, Layout_Placeholder{
					id = dagda.Object_Id(next_master_id(&cursor, used)), revision = revision,
					kind = c.kind, index = c.index, has_rect = true, rect = c.rect,
				})
			}
			for mph in master_phs[2:] {
				append(&l.placeholders, Layout_Placeholder{id = dagda.Object_Id(next_master_id(&cursor, used)), revision = revision, kind = mph.kind, index = mph.index})
			}
			append(&m.layouts, l)
		}
	}

	return m, .None
}

Layout_Content_Spec :: struct {
	kind:  Placeholder_Type,
	index: u32,
	rect:  Box_Rect,
}

Layout_Spec :: struct {
	kind:    Layout_Kind,
	name:    string,
	content: [4]Layout_Content_Spec,
}

// Two columns share the default body's band, with a 0.33-inch gap.
@(private = "file") COLUMN_WIDTH :: i32(5_215_719)
@(private = "file") RIGHT_COLUMN_X :: i32(6_248_401)
@(private = "file") HEADING_HEIGHT :: i32(609_600)
@(private = "file") COMPARISON_BODY_Y :: i32(3_051_412)

// Layouts a new deck has besides the four every deck has had. Each keeps
// the master's title and its date, footer and slide-number placeholders.
EXTENDED_LAYOUTS :: [3]Layout_Spec{
	{kind = .Title_Only, name = "Title Only"},
	{kind = .Two_Content, name = "Two Content", content = {
		{.Body, 1, {727_881, 2_365_612, COLUMN_WIDTH, 3_882_030}},
		{.Body, 2, {RIGHT_COLUMN_X, 2_365_612, COLUMN_WIDTH, 3_882_030}},
		{}, {},
	}},
	{kind = .Comparison, name = "Comparison", content = {
		{.Body, 1, {727_881, 2_365_612, COLUMN_WIDTH, HEADING_HEIGHT}},
		{.Object, 2, {727_881, COMPARISON_BODY_Y, COLUMN_WIDTH, 3_196_230}},
		{.Body, 3, {RIGHT_COLUMN_X, 2_365_612, COLUMN_WIDTH, HEADING_HEIGHT}},
		{.Object, 4, {RIGHT_COLUMN_X, COMPARISON_BODY_Y, COLUMN_WIDTH, 3_196_230}},
	}},
}

layout_id_for_preset :: proc(d: ^Deck, preset: Slide_Layout) -> Layout_Id {
	want := preset_to_layout_kind(preset)
	for &m in d.masters {
		for &l in m.layouts {
			if l.kind == want {
				return l.id
			}
		}
	}
	if len(d.masters) > 0 && len(d.masters[0].layouts) > 0 {
		return d.masters[0].layouts[0].id
	}
	return 0
}

master_has_id :: proc(m: ^Master, id: u64) -> bool {
	if u64(m.id) == id {
		return true
	}
	for ph in m.placeholders {
		if u64(ph.id) == id {
			return true
		}
	}
	for art in m.art {
		if art.kind == .Shape && u64(art.shape.id) == id {
			return true
		}
		if art.kind == .Text_Box && u64(art.box.field.info.id) == id {
			return true
		}
	}
	for l in m.layouts {
		if u64(l.id) == id {
			return true
		}
		for ph in l.placeholders {
			if u64(ph.id) == id {
				return true
			}
		}
		for art in l.art {
			if art.kind == .Shape && u64(art.shape.id) == id {
				return true
			}
			if art.kind == .Text_Box && u64(art.box.field.info.id) == id {
				return true
			}
		}
	}
	return false
}
