package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Guides and the grid belong to the deck, so their edits are offered on
// every slide and act on the same guides from any of them. The target is a
// slide ID at its layer revision, as for set_default_font. Positions and
// spacing are whole EMU; guides are numbered from 0 in deck.guides.
//
//   add_guide         "vertical" or "horizontal", optionally followed by a
//                     space and a position (default: the slide centre)
//   move_guide        "<index> <position>"
//   remove_guide      "<index>"
//   set_grid_spacing  "<spacing>", 0 for the default
GUIDE_EDITS :: [?]string{"add_guide", "move_guide", "remove_guide", "set_grid_spacing"}

is_guide_edit :: proc(name: string) -> bool {
	for candidate in GUIDE_EDITS { if name == candidate { return true } }
	return false
}

@(private="file")
parse_whole :: proc(s: string) -> (i32, bool) {
	read: int
	n, ok := strconv.parse_int(s, 10, &read)
	if !ok || read != len(s) || len(s) == 0 || i64(i32(n)) != i64(n) { return 0, false }
	return i32(n), true
}

guide_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	rev := s.layer_revision
	if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
	bad := deck.Commit_Result{err = .Invalid_Position, revision = rev}
	res: deck.Commit_Result
	switch edit {
	case "add_guide":
		word, sep, rest := strings.partition(strings.trim_space(arg), " ")
		orientation: deck.Guide_Orientation
		switch word {
		case "vertical": orientation = .Vertical
		case "horizontal": orientation = .Horizontal
		case: return bad
		}
		position := deck.guide_extent(d, orientation) / 2
		if sep != "" {
			p, ok := parse_whole(strings.trim_space(rest))
			if !ok { return bad }
			position = p
		}
		_, res = deck.add_guide(d, orientation, position, actor, apply)
	case "move_guide":
		a, sep, b := strings.partition(strings.trim_space(arg), " ")
		index, ok1 := parse_whole(a)
		position, ok2 := parse_whole(strings.trim_space(b))
		if sep == "" || !ok1 || !ok2 { return bad }
		res = deck.move_guide(d, int(index), position, actor, apply)
	case "remove_guide":
		index, ok := parse_whole(strings.trim_space(arg))
		if !ok { return bad }
		res = deck.remove_guide(d, int(index), actor, apply)
	case "set_grid_spacing":
		spacing, ok := parse_whole(strings.trim_space(arg))
		if !ok { return bad }
		res = deck.set_grid_spacing(d, spacing, actor, apply)
	case:
		return {err = .Unknown_Role, revision = rev}
	}
	// The slide's revision is the one a driver retries against.
	res.revision = s.layer_revision
	return res
}
