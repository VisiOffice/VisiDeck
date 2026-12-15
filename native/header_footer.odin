package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import exporter "../export"

// A slide's date, footer and slide number (#39) are drawn as plain labels
// in the rectangles of its layout's (or master's) Date, Footer and
// Slide_Number placeholders, above the backdrop and below the slide's own
// content. They are not objects: they cannot be selected or edited on the
// slide, only through Insert > Header & Footer. Their view IDs are the last
// FOOTER_IDS of each canvas slot's backdrop run (background.odin), so the
// editor's slide, each thumbnail, Present, Presenter View's slides and PNG
// export each have their own.
//
// A slide that shows none of them draws no footer elements, so decks
// without headers and footers draw what they drew before.
FOOTER_IDS :: 3
// Label style slots the editor's slide and each thumbnail use, after the
// layer styles (layers.odin).
FOOTER_STYLES :: FOOTER_IDS * (1 + OUTLINE_PAGE_SIZE)
FOOTER_STYLE_START :: LAYER_STYLES - FOOTER_STYLES

ROLE_SLIDE_DATE :: "slide.date"
ROLE_SLIDE_FOOTER :: "slide.footer"
ROLE_SLIDE_NUMBER :: "slide.number"

Footer_Roles :: struct {
	date, footer, number: string,
}

EDITOR_FOOTER_ROLES :: Footer_Roles{ROLE_SLIDE_DATE, ROLE_SLIDE_FOOTER, ROLE_SLIDE_NUMBER}
THUMBNAIL_FOOTER_ROLES :: Footer_Roles{"thumbnail.slide_date", "thumbnail.slide_footer", "thumbnail.slide_number"}
PRESENT_FOOTER_ROLES :: Footer_Roles{"present.slide_date", "present.slide_footer", "present.slide_number"}

// The date and number a slot shows, kept for the frame that draws them.
Footer_Texts :: [FOOTER_IDS][32]u8

Footer_Target :: struct {
	// FOOTER_IDS label styles and text families, written in order.
	styles:   []dagda.Label_Style_Entry,
	families: []sdlhost.Text_Family_Entry,
	// The first of FOOTER_IDS view IDs.
	base:     dagda.Object_Id,
	clip:     bool,
	roles:    Footer_Roles,
	// The date an auto-updating date shows; zero means today.
	today:    deck.Calendar_Date,
	// Where the date and number text live until the frame is drawn.
	texts:    ^Footer_Texts,
}

// slide_has_underlay reports whether the editor draws anything between a
// slide's colour and its content: a backdrop, or a date, footer or number.
slide_has_underlay :: proc(d: ^deck.Deck, s: ^deck.Slide) -> bool {
	return deck.slide_has_backdrop(d, s) || deck.slide_has_header_footer(d, s)
}

// backdrop_footer_base is the first footer view ID in a backdrop run.
backdrop_footer_base :: proc(run_base: dagda.Object_Id) -> dagda.Object_Id {
	return run_base + BACKDROP_SLOTS + 1
}

// window_footer_base is the first footer view ID of one of the window's
// canvas slots (0 the editor's slide or Present, then the thumbnails).
window_footer_base :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	if w.backdrop_base == 0 || slot < 0 || slot >= BACKDROP_CANVAS_SLOTS { return 0 }
	return backdrop_footer_base(w.backdrop_base + dagda.Object_Id(slot * BACKDROP_IDS))
}

footer_align :: proc(a: deck.Paragraph_Align) -> dagda.Label_H_Align {
	#partial switch a {
	case .Center: return .Center
	case .Right:  return .Right
	}
	return .Left
}

// footer_elements writes slide s's date, footer and slide number on sheet
// and returns how many it wrote: none when the slide shows none of them.
footer_elements :: proc(d: ^deck.Deck, s: ^deck.Slide, sheet: dagda.Rect, t: Footer_Target, out: []dagda.Canvas_Element) -> (n: int) {
	if s == nil || t.base == 0 || t.texts == nil || len(t.styles) < FOOTER_IDS || !deck.slide_has_header_footer(d, s) { return 0 }
	today := t.today
	if today.year == 0 { today = exporter.local_today() }
	items: deck.Header_Footer_Items
	deck.header_footer_items(d, s, today, &items)
	scale := sheet_point_scale(d, sheet)
	for item, i in items.items[:items.count] {
		if n >= len(out) { break }
		id := t.base + dagda.Object_Id(i)
		bounds := deck.slide_bounds(item.rect, sheet, deck.slide_size_of(d))
		if t.clip { bounds = thumbnail_clip(bounds, sheet) }
		role := item.kind == .Date ? t.roles.date : item.kind == .Footer ? t.roles.footer : t.roles.number
		// The footer's text is the deck's; the date's and number's are
		// formatted here and kept in the slot's storage.
		text := item.text
		if item.kind != .Footer { text = string(t.texts[i][:copy(t.texts[i][:], text)]) }
		out[n] = {info = {id = id, role = role}, kind = .Label, text = text, bounds = bounds}
		t.styles[i] = {id = id, style = {
			box       = .None,
			color     = item.color,
			font_size = max(3, f32(item.size) / 100 * scale),
			align     = footer_align(item.align),
			valign    = .Middle,
			inset     = 7.2 * scale,
		}}
		if family := content_family(item.family); i < len(t.families) && family != "" {
			t.families[i] = {id = id, family = family}
		}
		n += 1
	}
	return n
}

// window_footer_target is the editor slide's (slot 0) or a thumbnail's
// footer target in the window's tables.
window_footer_target :: proc(w: ^Window, slot: int, roles: Footer_Roles, clip := false) -> Footer_Target {
	at := FOOTER_STYLE_START + slot * FOOTER_IDS
	if slot < 0 || at + FOOTER_IDS > LAYER_STYLES { return {} }
	return {
		styles   = w.label_styles[at:][:FOOTER_IDS],
		families = w.format.families[at:][:FOOTER_IDS],
		base     = window_footer_base(w, slot),
		clip     = clip,
		roles    = roles,
		texts    = &w.footer_texts[slot],
	}
}
