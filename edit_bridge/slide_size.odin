package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// set_slide_size changes the deck's slide size, as Design > Slide Size
// does (#23). Like set_default_font it belongs to the deck, so it is
// offered on every slide; the target is a slide ID at its layer revision.
// The argument is "16:9", "4:3" or "<width> <height>" in whole EMU (each
// 1 to 56 inches). Every slide, master and guide adapts by the rules in
// deck/slide_size.odin, and the change is one undo step.
EDIT_SET_SLIDE_SIZE :: "set_slide_size"

@(private = "file")
parse_emu :: proc(s: string) -> (i32, bool) {
	read: int
	n, ok := strconv.parse_int(s, 10, &read)
	if !ok || read != len(s) || len(s) == 0 || i64(i32(n)) != i64(n) { return 0, false }
	return i32(n), true
}

// parse_slide_size reads set_slide_size's argument.
parse_slide_size :: proc(arg: string) -> (size: [2]i32, ok: bool) {
	text := strings.trim_space(arg)
	switch text {
	case "16:9":
		w, h := deck.preset_dimensions(.Wide)
		return {w, h}, true
	case "4:3":
		w, h := deck.preset_dimensions(.Standard)
		return {w, h}, true
	}
	a, sep, b := strings.partition(text, " ")
	w, ok_w := parse_emu(a)
	h, ok_h := parse_emu(strings.trim_space(b))
	if sep == "" || !ok_w || !ok_h { return }
	return {w, h}, true
}

slide_size_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	if s.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = s.layer_revision} }
	size, ok := parse_slide_size(arg)
	if !ok { return {err = .Invalid_Position, revision = s.layer_revision} }
	res := deck.set_slide_size(d, size.x, size.y, actor, apply)
	// The slide's revision is the one a driver retries against.
	res.revision = s.layer_revision
	return res
}
