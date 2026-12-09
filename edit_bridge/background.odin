package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// A slide's background edits. The target is the slide ID at its layer
// revision, as for set_hidden; each commit is one undo step.
//
//   set_background                "inherit" (Reset Background: follow the
//                                 layout), "#RRGGBB", "scheme <role>" with an
//                                 optional tint in basis points ("scheme
//                                 accent1 -2500"; roles bg1, tx1, bg2, tx2,
//                                 accent1 to accent6, hlink, folhlink), or
//                                 "picture <fill|fit> <sha256>" naming a
//                                 picture the deck already holds in hex
//   set_hide_background_graphics  "true" or "false"
//   apply_background_to_all       no argument: every slide takes this
//                                 slide's background and Hide Background
//                                 Graphics setting
EDIT_SET_BACKGROUND :: "set_background"
EDIT_HIDE_BACKGROUND_GRAPHICS :: "set_hide_background_graphics"
EDIT_APPLY_BACKGROUND_TO_ALL :: "apply_background_to_all"

BACKGROUND_EDITS :: [?]Shape_Edit{
	{EDIT_SET_BACKGROUND, .Text},
	{EDIT_HIDE_BACKGROUND_GRAPHICS, .Text},
	{EDIT_APPLY_BACKGROUND_TO_ALL, .None},
}

is_background_edit :: proc(name: string) -> bool {
	for candidate in BACKGROUND_EDITS { if name == candidate.name { return true } }
	return false
}

ROLE_NAMES :: [deck.Color_Role]string{
	.Bg1 = "bg1", .Tx1 = "tx1", .Bg2 = "bg2", .Tx2 = "tx2",
	.Accent1 = "accent1", .Accent2 = "accent2", .Accent3 = "accent3",
	.Accent4 = "accent4", .Accent5 = "accent5", .Accent6 = "accent6",
	.Hlink = "hlink", .Fol_Hlink = "folhlink",
}

@(private = "file")
hex_byte :: proc(s: string) -> (u8, bool) {
	v, ok := strconv.parse_uint(s, 16)
	return u8(v), ok && len(s) == 2 && v <= 255
}

// parse_background reads set_background's argument.
parse_background :: proc(arg: string) -> (bg: deck.Background, ok: bool) {
	text := strings.trim_space(arg)
	if text == "inherit" {
		return {kind = .Inherit}, true
	}
	if len(text) == 7 && text[0] == '#' {
		r, rok := hex_byte(text[1:3])
		g, gok := hex_byte(text[3:5])
		b, bok := hex_byte(text[5:7])
		if !rok || !gok || !bok { return }
		return deck.solid_background(deck.color_from_rgba({r, g, b, 255})), true
	}
	fields := strings.fields(text, context.temp_allocator)
	if len(fields) >= 2 && len(fields) <= 3 && fields[0] == "scheme" {
		tint := 0
		if len(fields) == 3 {
			read: int
			tint, ok = strconv.parse_int(fields[2], 10, &read)
			if !ok || read != len(fields[2]) || tint < -10000 || tint > 10000 { return {}, false }
		}
		for name, role in ROLE_NAMES {
			if name == fields[1] {
				return deck.solid_background(deck.color_scheme(role, i16(tint))), true
			}
		}
		return {}, false
	}
	if len(fields) == 3 && fields[0] == "picture" && len(fields[2]) == 64 {
		fit: deck.Background_Fit
		switch fields[1] {
		case "fill": fit = .Fill
		case "fit":  fit = .Fit
		case: return {}, false
		}
		hash: deck.Image_Hash
		for i in 0 ..< 32 {
			hash[i] = hex_byte(fields[2][2 * i:][:2]) or_return
		}
		return deck.picture_background(hash, fit), true
	}
	return {}, false
}

background_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	rev := s.layer_revision
	if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
	res: deck.Commit_Result
	switch edit {
	case EDIT_SET_BACKGROUND:
		bg, ok := parse_background(arg)
		if !ok { return {err = .Invalid_Position, revision = rev} }
		res = deck.set_slide_background(d, s.id, bg, actor, apply = apply)
	case EDIT_HIDE_BACKGROUND_GRAPHICS:
		hide: bool
		switch strings.trim_space(arg) {
		case "true", "1":  hide = true
		case "false", "0": hide = false
		case: return {err = .Invalid_Position, revision = rev}
		}
		res = deck.set_hide_background_graphics(d, s.id, hide, actor, apply)
	case EDIT_APPLY_BACKGROUND_TO_ALL:
		res = deck.apply_background_to_all(d, s.id, actor, apply)
	case:
		return {err = .Unknown_Role, revision = rev}
	}
	// A picture the deck does not hold is a bad argument, not a missing
	// target; the slide's revision is the one a driver retries against.
	if res.err == .Unknown_Object { res.err = .Invalid_Position }
	res.revision = s.layer_revision
	return res
}
