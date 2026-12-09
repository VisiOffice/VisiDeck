package edit_bridge

import "core:strings"
import "dagda:dagda"
import deck "../deck"

// A slide's header and footer edits (Insert > Header & Footer). The target
// is the slide ID at its layer revision, as for set_background; each
// commit is one undo step.
//
//   set_header_footer           this slide's own settings (the dialog's
//                               Apply), or "inherit" to follow the deck's
//   apply_header_footer_to_all  the deck's settings for every slide (the
//                               dialog's Apply to All); slides' own go
//
// Settings are items separated by newlines, or by ";" when there is no
// newline; an item left out is off:
//
//   date=auto:<iso|long|short_us|short_eu|month_year>   updates by itself
//   date=fixed:<text>                                    always this text
//   date=off
//   footer=on:<text>, footer=off
//   number=on, number=off                               the slide number
//   title=hide, title=show                              Don't show on
//                                                        title slide
//
// For example "date=auto:long;footer=on:Quarterly review;number=on".
EDIT_SET_HEADER_FOOTER :: "set_header_footer"
EDIT_APPLY_HEADER_FOOTER_TO_ALL :: "apply_header_footer_to_all"

HEADER_FOOTER_EDITS :: [?]Shape_Edit{
	{EDIT_SET_HEADER_FOOTER, .Text},
	{EDIT_APPLY_HEADER_FOOTER_TO_ALL, .Text},
}

DATE_FORMAT_NAMES :: [deck.Date_Format]string{
	.ISO = "iso", .Long = "long", .Short_US = "short_us", .Short_EU = "short_eu", .Month_Year = "month_year",
}

is_header_footer_edit :: proc(name: string) -> bool {
	for candidate in HEADER_FOOTER_EDITS { if name == candidate.name { return true } }
	return false
}

// parse_header_footer reads a settings argument. Its texts point into arg.
parse_header_footer :: proc(arg: string) -> (hf: deck.Header_Footer, ok: bool) {
	sep := strings.contains_rune(arg, '\n') ? "\n" : ";"
	seen: [4]bool
	rest := arg
	for item in strings.split_iterator(&rest, sep) {
		line := strings.trim_space(item)
		if line == "" { continue }
		key, eq, value := strings.partition(line, "=")
		if eq == "" { return {}, false }
		key = strings.trim_space(key)
		value = strings.trim_left_space(value)
		slot := -1
		switch key {
		case "date":
			slot = 0
			mode, colon, text := strings.partition(value, ":")
			switch strings.trim_space(mode) {
			case "off":
				if colon != "" { return {}, false }
			case "auto":
				hf.flags |= deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO
				name := strings.trim_space(text)
				if colon == "" { name = "iso" }
				found := false
				for candidate, format in DATE_FORMAT_NAMES {
					if candidate == name { hf.date_format, found = format, true }
				}
				if !found { return {}, false }
			case "fixed":
				if colon == "" { return {}, false }
				hf.flags |= deck.FOOTER_SHOW_DATE
				hf.date_text = transmute([]u8)text
			case: return {}, false
			}
		case "footer":
			slot = 1
			mode, colon, text := strings.partition(value, ":")
			switch strings.trim_space(mode) {
			case "off":
				if colon != "" { return {}, false }
			case "on":
				hf.flags |= deck.FOOTER_SHOW_FOOTER
				hf.footer_text = transmute([]u8)text
			case: return {}, false
			}
		case "number":
			slot = 2
			switch strings.trim_space(value) {
			case "on":  hf.flags |= deck.FOOTER_SHOW_SLIDE_NUMBER
			case "off":
			case: return {}, false
			}
		case "title":
			slot = 3
			switch strings.trim_space(value) {
			case "hide": hf.flags |= deck.FOOTER_DONT_SHOW_ON_TITLE
			case "show":
			case: return {}, false
			}
		case:
			return {}, false
		}
		if seen[slot] { return {}, false }
		seen[slot] = true
	}
	return hf, true
}

header_footer_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	rev := s.layer_revision
	if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
	res: deck.Commit_Result
	switch edit {
	case EDIT_SET_HEADER_FOOTER:
		if strings.trim_space(arg) == "inherit" {
			res = deck.reset_slide_header_footer(d, s.id, actor, apply)
			break
		}
		hf, ok := parse_header_footer(arg)
		if !ok { return {err = .Invalid_Position, revision = rev} }
		res = deck.set_slide_header_footer(d, s.id, hf, actor, apply)
	case EDIT_APPLY_HEADER_FOOTER_TO_ALL:
		hf, ok := parse_header_footer(arg)
		if !ok { return {err = .Invalid_Position, revision = rev} }
		res = deck.apply_header_footer_to_all(d, s.id, hf, actor, apply)
	case:
		return {err = .Unknown_Role, revision = rev}
	}
	res.revision = s.layer_revision
	return res
}
