package deck

import "core:fmt"
import "core:unicode/utf8"
import "dagda:dagda"

// Headers and footers (#39). The deck keeps one default (deck.footer, saved
// as HDRF) and a slide may override it (slide.footer with
// has_footer_override). Insert > Header & Footer's Apply gives one slide
// its own settings; Apply to All makes the settings the deck's default and
// drops every slide's override, in one undo step. "Don't show on title
// slide" lives only on the deck default (docs/format-v10.md §1.4, §2.3).
//
// What a slide shows is resolve_header_footer (resolve.odin); where and how
// it shows is header_footer_items below, which every renderer reads.

// Header_Footer_Entry is one slide's override before or after a change.
// The change owns stash, the state that is not live: undo and redo swap it
// with the slide's own, so replaying allocates nothing. expected is the
// hash of the live state the swap expects to find.
Header_Footer_Entry :: struct {
	slide:     Slide_Id,
	stash:     Header_Footer,
	stash_has: bool,
	expected:  u64,
}

// Header_Footer_Change owns its entries and stashes;
// free_header_footer_change releases them.
Header_Footer_Change :: struct {
	entries:       [dynamic]Header_Footer_Entry,
	deck_changed:  bool,
	deck_stash:    Header_Footer,
	deck_expected: u64,
}

free_header_footer_change :: proc(c: Header_Footer_Change, alloc := context.allocator) {
	for e in c.entries { free_header_footer(e.stash, alloc) }
	delete(c.entries)
	if c.deck_changed { free_header_footer(c.deck_stash, alloc) }
}

@(private = "file")
override_hash :: proc(has: bool, hf: Header_Footer) -> u64 {
	return has ? header_footer_hash(hf) : 0
}

// header_footer_text_ok reports whether text can be a date or footer: at
// most MAX_FOOTER_BYTES of UTF-8 on one line.
header_footer_text_ok :: proc(text: string) -> bool {
	if len(text) > MAX_FOOTER_BYTES { return false }
	if !utf8.valid_string(text) { return false }
	for r in text {
		if r < 0x20 || r == 0x7F { return false }
	}
	return true
}

// slide_header_footer is what Insert > Header & Footer shows for a slide:
// the slide's own settings when it has them, else the deck's, with "Don't
// show on title slide" always the deck's. Its strings point into the deck.
slide_header_footer :: proc(d: ^Deck, id: Slide_Id) -> (hf: Header_Footer, own: bool, err: Error) {
	s := slide_by_id(d, id)
	if s == nil { return {}, false, .Unknown_Slide }
	if !s.has_footer_override { return d.footer, false, .None }
	hf = s.footer
	hf.flags = (hf.flags & ~FOOTER_DONT_SHOW_ON_TITLE) | (d.footer.flags & FOOTER_DONT_SHOW_ON_TITLE)
	return hf, true, .None
}

@(private = "file")
check_settings :: proc(hf: Header_Footer) -> bool {
	return valid_header_footer(hf) && header_footer_text_ok(string(hf.date_text)) && header_footer_text_ok(string(hf.footer_text))
}

// set_slide_header_footer gives one slide its own header and footer (the
// dialog's Apply), in one undo step. When settings asks for "Don't show on
// title slide" and the slide uses a Title Slide layout, the slide shows
// none of the three; the flag itself stays the deck's. With apply false it
// only checks the change. Settings the slide already has change nothing.
set_slide_header_footer :: proc(d: ^Deck, id: Slide_Id, settings: Header_Footer, actor: Actor, apply := true) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil { return {err = .Unknown_Slide} }
	if !check_settings(settings) { return {err = .Invalid_Position, revision = s.layer_revision} }
	next := settings
	next.flags &~= FOOTER_DONT_SHOW_ON_TITLE
	if settings.flags & FOOTER_DONT_SHOW_ON_TITLE != 0 {
		if _, l := slide_master_layout(d, s); l != nil && l.kind == .Title_Slide {
			next.flags &~= FOOTER_SHOW_DATE | FOOTER_SHOW_FOOTER | FOOTER_SHOW_SLIDE_NUMBER
		}
	}
	if !apply || (s.has_footer_override && header_footer_equal(s.footer, next)) {
		return {revision = s.layer_revision}
	}
	change := Header_Footer_Change{}
	change.entries.allocator = d.allocator
	if reserve(&change.entries, 1) != nil { return {err = .Alloc_Failed} }
	stash, e := clone_header_footer(next, d.allocator)
	if e != .None {
		free_header_footer_change(change, d.allocator)
		return {err = e}
	}
	append(&change.entries, Header_Footer_Entry{slide = id, stash = stash, stash_has = true, expected = override_hash(s.has_footer_override, s.footer)})
	return commit_header_footer(d, &change, actor, id)
}

// reset_slide_header_footer drops a slide's own header and footer, so it
// follows the deck's again, in one undo step.
reset_slide_header_footer :: proc(d: ^Deck, id: Slide_Id, actor: Actor, apply := true) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil { return {err = .Unknown_Slide} }
	if !apply || !s.has_footer_override { return {revision = s.layer_revision} }
	change := Header_Footer_Change{}
	change.entries.allocator = d.allocator
	if reserve(&change.entries, 1) != nil { return {err = .Alloc_Failed} }
	append(&change.entries, Header_Footer_Entry{slide = id, expected = override_hash(true, s.footer)})
	return commit_header_footer(d, &change, actor, id)
}

// apply_header_footer_to_all makes settings the deck's header and footer
// (the dialog's Apply to All) and drops every slide's own, in one undo
// step. from names the slide the request came from; every slide's revision
// moves, since every slide may now draw differently. When the deck already
// has these settings and no slide has its own, it changes nothing.
apply_header_footer_to_all :: proc(d: ^Deck, from: Slide_Id, settings: Header_Footer, actor: Actor, apply := true) -> Commit_Result {
	src := slide_by_id(d, from)
	if src == nil { return {err = .Unknown_Slide} }
	if !check_settings(settings) { return {err = .Invalid_Position, revision = src.layer_revision} }
	overrides := 0
	for id in d.order[:d.count] {
		if slide_by_id(d, id).has_footer_override { overrides += 1 }
	}
	same := header_footer_equal(d.footer, settings)
	if !apply || (same && overrides == 0) {
		return {revision = src.layer_revision}
	}
	change := Header_Footer_Change{}
	change.entries.allocator = d.allocator
	if reserve(&change.entries, overrides) != nil { return {err = .Alloc_Failed} }
	if !same {
		stash, e := clone_header_footer(settings, d.allocator)
		if e != .None {
			free_header_footer_change(change, d.allocator)
			return {err = e}
		}
		change.deck_changed = true
		change.deck_stash = stash
		change.deck_expected = header_footer_hash(d.footer)
	}
	for id in d.order[:d.count] {
		s := slide_by_id(d, id)
		if !s.has_footer_override { continue }
		append(&change.entries, Header_Footer_Entry{slide = id, expected = override_hash(true, s.footer)})
	}
	return commit_header_footer(d, &change, actor, from)
}

@(private = "file")
commit_header_footer :: proc(d: ^Deck, change: ^Header_Footer_Change, actor: Actor, first: Slide_Id) -> Commit_Result {
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) {
		free_header_footer_change(change^, d.allocator)
		return {err = .Alloc_Failed}
	}
	clear_redo(d, actor.author)
	record_header_footer(d, change, actor, .Commit, first)
	return {revision = d.revision, changed = true}
}

// swap_header_footer puts each stash live and the live state in the stash.
@(private = "file")
swap_header_footer :: proc(d: ^Deck, change: ^Header_Footer_Change) {
	for &e in change.entries {
		s := slide_by_id(d, e.slide)
		live, live_has := s.footer, s.has_footer_override
		s.footer, s.has_footer_override = e.stash, e.stash_has
		e.stash, e.stash_has = live_has ? live : {}, live_has
		if !live_has { free_header_footer(live, d.allocator) }
		e.expected = override_hash(s.has_footer_override, s.footer)
	}
	if change.deck_changed {
		d.footer, change.deck_stash = change.deck_stash, d.footer
		change.deck_expected = header_footer_hash(d.footer)
	}
}

@(private = "file")
record_header_footer :: proc(d: ^Deck, change: ^Header_Footer_Change, actor: Actor, kind: Change_Kind, first: Slide_Id) {
	swap_header_footer(d, change)
	d.revision += 1
	// A new deck default can change every slide; a slide's own change
	// only that slide.
	if change.deck_changed {
		for id in d.order[:d.count] { slide_by_id(d, id).layer_revision = d.revision }
	} else {
		for e in change.entries { slide_by_id(d, e.slide).layer_revision = d.revision }
	}
	if kind == .Undo {
		append(&d.redo, Redo_Entry{kind = .Header_Footer, actor = actor, object = dagda.Object_Id(first), header_footer = change^})
	} else {
		append(&d.history, Change{
			kind            = .Header_Footer,
			actor           = actor,
			object          = dagda.Object_Id(first),
			header_footer   = change^,
			before_revision = d.revision - 1,
			after_revision  = d.revision,
		})
	}
	notify(d, {kind = kind, actor = actor, slide = first, deck_revision = d.revision})
}

// replay_header_footer undoes or redoes a header and footer change. It is
// refused when a slide it names is gone or any setting it touched has
// changed since.
replay_header_footer :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	change := undoing ? &d.history[index].header_footer : &d.redo[index].header_footer
	id := undoing ? d.history[index].object : d.redo[index].object
	for e in change.entries {
		s := slide_by_id(d, e.slide)
		if s == nil || override_hash(s.has_footer_override, s.footer) != e.expected {
			return {err = undoing ? .Undo_Conflict : .Redo_Conflict, object = id, revision = d.revision}
		}
	}
	if change.deck_changed && header_footer_hash(d.footer) != change.deck_expected {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, object = id, revision = d.revision}
	}
	moved := change^
	if undoing {
		ordered_remove(&d.history, index)
	} else {
		if reserve(&d.history, len(d.history) + 1) != nil {
			return {err = .Alloc_Failed}
		}
		ordered_remove(&d.redo, index)
	}
	record_header_footer(d, &moved, actor, undoing ? .Undo : .Redo, Slide_Id(id))
	return {object = id, revision = d.revision}
}

// --- Rendering ---

// Calendar_Date is a day as the person's clock shows it; an auto-updating
// date shows the day it is drawn.
Calendar_Date :: struct {
	year, month, day: int,
}

MONTH_NAMES :: [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}

// format_date writes date in a Date_Format into buf and returns it.
format_date :: proc(buf: []u8, date: Calendar_Date, format: Date_Format) -> string {
	months := MONTH_NAMES
	month := months[clamp(date.month, 1, 12) - 1]
	switch format {
	case .ISO:        return fmt.bprintf(buf, "%04d-%02d-%02d", date.year, date.month, date.day)
	case .Long:       return fmt.bprintf(buf, "%s %d, %d", month, date.day, date.year)
	case .Short_US:   return fmt.bprintf(buf, "%d/%d/%d", date.month, date.day, date.year)
	case .Short_EU:   return fmt.bprintf(buf, "%02d/%02d/%d", date.day, date.month, date.year)
	case .Month_Year: return fmt.bprintf(buf, "%s %d", month, date.year)
	}
	return ""
}

// Header_Footer_Item is one of a slide's date, footer and slide number as
// it is drawn: in the rectangle of its layout's placeholder of that kind
// (or the master's), in that placeholder's style, defaulting to 12 pt in a
// softened text colour, left, centred and right aligned.
Header_Footer_Item :: struct {
	kind:   Placeholder_Type,
	rect:   Box_Rect,
	text:   string,
	family: string,
	family_index: u8, // into deck.fonts, 0 for the default
	size:   u16, // hundredths of a point
	color:  dagda.Color,
	align:  Paragraph_Align,
}

// Header_Footer_Items holds what a slide draws, bottom-left first. Item
// text points into the deck or into this struct's buffers: keep it in
// place while the items are drawn.
Header_Footer_Items :: struct {
	items:  [3]Header_Footer_Item,
	count:  int,
	date:   [48]u8,
	number: [12]u8,
}

HEADER_FOOTER_POINTS :: u16(1200)

// header_footer_items fills out with what slide s draws for its date,
// footer and slide number. An item that is off, or whose text is empty,
// draws nothing. today is the date an auto-updating date shows.
header_footer_items :: proc(d: ^Deck, s: ^Slide, today: Calendar_Date, out: ^Header_Footer_Items) {
	out.count = 0
	if d == nil || s == nil { return }
	hf := resolve_header_footer(d, s)
	if !hf.show_date && !hf.show_footer && !hf.show_slide_number { return }
	m, l := slide_master_layout(d, s)
	add :: proc(d: ^Deck, s: ^Slide, m: ^Master, l: ^Layout, out: ^Header_Footer_Items, kind: Placeholder_Type, text: string) {
		if len(text) == 0 { return }
		item := Header_Footer_Item{kind = kind, rect = layout_placeholder_rect(m, l, kind, 0), text = text}
		paragraph: Paragraph_Style
		character: Character
		lph := match_layout_placeholder(l, kind, 0)
		mph := match_master_placeholder(m, kind)
		for levels in ([2]^Text_Style_List{lph != nil ? &lph.levels : nil, mph != nil ? &mph.levels : nil}) {
			if levels == nil { continue }
			src := levels[0]
			if paragraph.mask & PARA_ALIGN == 0 && src.paragraph.mask & PARA_ALIGN != 0 { paragraph = src.paragraph }
			if character.size == 0 { character.size = src.character.size }
			if character.ink == 0 { character.ink = src.character.ink }
			if character.family == 0 { character.family = src.character.family }
		}
		item.align = paragraph.mask & PARA_ALIGN != 0 ? paragraph.align : (kind == .Date ? .Left : kind == .Footer ? .Center : .Right)
		item.size = character.size != 0 ? character.size : HEADER_FOOTER_POINTS
		item.family, item.family_index = resolve_font_family(d, m, character.family != 0 ? character.family : FONT_SCHEME_MINOR)
		if character.ink != 0 {
			item.color = resolve_ink_in(m, l, character.ink)
		} else {
			// Text 1 a quarter of the way to the background, as footers are
			// usually set a little softer than the slide's text.
			tx := resolve_scheme_color(m, l, .Tx1)
			bg := resolve_background(d, s).color
			mix :: proc(a, b: u8) -> u8 { return u8((int(a) * 3 + int(b) + 2) / 4) }
			item.color = {mix(tx.r, bg.r), mix(tx.g, bg.g), mix(tx.b, bg.b), 255}
		}
		out.items[out.count] = item
		out.count += 1
	}
	if hf.show_date {
		text := hf.date_auto ? format_date(out.date[:], today, hf.date_format) : hf.date_text
		add(d, s, m, l, out, .Date, text)
	}
	if hf.show_footer {
		add(d, s, m, l, out, .Footer, hf.footer_text)
	}
	if hf.show_slide_number && hf.slide_number > 0 {
		add(d, s, m, l, out, .Slide_Number, fmt.bprintf(out.number[:], "%d", hf.slide_number))
	}
}

// slide_has_header_footer reports whether slide s draws any of its date,
// footer and slide number, without formatting them.
slide_has_header_footer :: proc(d: ^Deck, s: ^Slide) -> bool {
	if d == nil || s == nil { return false }
	if !s.has_footer_override && d.footer.flags & (FOOTER_SHOW_DATE | FOOTER_SHOW_FOOTER | FOOTER_SHOW_SLIDE_NUMBER) == 0 { return false }
	hf := resolve_header_footer(d, s)
	return hf.show_slide_number || (hf.show_footer && len(hf.footer_text) > 0) || (hf.show_date && (hf.date_auto || len(hf.date_text) > 0))
}

// deck_uses_header_footer reports whether the deck has any header or
// footer setting at all: a default or a slide's own.
deck_uses_header_footer :: proc(d: ^Deck) -> bool {
	if d == nil { return false }
	if !header_footer_is_empty(d.footer) { return true }
	for id in d.order[:d.count] {
		if s := slide_by_id(d, id); s != nil && s.has_footer_override { return true }
	}
	return false
}
