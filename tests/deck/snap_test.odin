package deck_test

import "core:testing"
import deck "../../deck"

// A 1000 x 600 slide with a 10 EMU threshold keeps the numbers readable.
@(private = "file")
scene_of :: proc(objects: []deck.Box_Rect, guides: []deck.Guide = nil, targets := deck.DEFAULT_SNAP_TARGETS, grid: i32 = 0) -> deck.Snap_Scene {
	return {width = 1000, height = 600, objects = objects, siblings = objects, guides = guides, grid = grid, targets = targets, threshold = 10, min_size = 20}
}

@(test)
snap_move_lines_up_edges_and_centres_within_reach :: proc(t: ^testing.T) {
	others := [?]deck.Box_Rect{{100, 100, 200, 100}}
	s := scene_of(others[:])
	// Left edge 6 from the other's left edge: snaps across.
	res := deck.snap_rect(&s, {106, 400, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, deck.Box_Rect{100, 400, 50, 50})
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Object)
	testing.expect_value(t, res.offset[.X], i32(-6))
	// The line runs from the other object to the moved one.
	testing.expect_value(t, res.line_count, 1)
	testing.expect_value(t, res.lines[0], deck.Snap_Line{axis = .X, at = 100, from = 100, to = 450})
	// Centre to centre: 200 is the other's middle, 175 + 50/2 = 200 already.
	res = deck.snap_rect(&s, {173, 400, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(175))
	// Out of reach: nothing moves, no lines.
	res = deck.snap_rect(&s, {420, 400, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, deck.Box_Rect{420, 400, 50, 50})
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.None)
	testing.expect_value(t, res.line_count, 0)
}

@(test)
snap_nearest_target_wins_and_ties_prefer_guides :: proc(t: ^testing.T) {
	others := [?]deck.Box_Rect{{100, 100, 200, 100}}
	guides := [?]deck.Guide{{.Vertical, 96}}
	s := scene_of(others[:], guides[:])
	// The guide at 96 is 3 away, the object edge at 100 is 1 away.
	res := deck.snap_rect(&s, {99, 400, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(100))
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Object)
	// Equidistant: the guide wins.
	res = deck.snap_rect(&s, {98, 400, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(96))
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Guide)
	// A guide line spans the whole slide.
	testing.expect_value(t, res.lines[0], deck.Snap_Line{axis = .X, at = 96, from = 0, to = 600})
	// An object beats the slide on a tie: centre 500 vs an object edge at 508.
	others2 := [?]deck.Box_Rect{{508, 100, 100, 100}}
	s2 := scene_of(others2[:])
	res = deck.snap_rect(&s2, {479, 400, 50, 50}, deck.SNAP_MOVE) // centre 504
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Object)
	testing.expect_value(t, res.rect.x, i32(483))
}

@(test)
snap_slide_edges_and_centre :: proc(t: ^testing.T) {
	s := scene_of(nil)
	res := deck.snap_rect(&s, {7, 293, 100, 20}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, deck.Box_Rect{0, 290, 100, 20})
	testing.expect_value(t, res.kind, [deck.Snap_Axis]deck.Snap_Kind{.X = .Slide, .Y = .Slide})
	// The centre line crosses the whole slide.
	found := false
	for l in res.lines[:res.line_count] {
		if l.axis == .Y { testing.expect_value(t, l, deck.Snap_Line{axis = .Y, at = 300, from = 0, to = 1000}); found = true }
	}
	testing.expect(t, found)
	res = deck.snap_rect(&s, {896, 500, 100, 98}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, deck.Box_Rect{900, 502, 100, 98})
}

@(test)
snap_targets_switch_off_one_by_one :: proc(t: ^testing.T) {
	others := [?]deck.Box_Rect{{100, 100, 200, 100}}
	guides := [?]deck.Guide{{.Horizontal, 405}}
	r := deck.Box_Rect{104, 403, 50, 50}
	s := scene_of(others[:], guides[:], {})
	res := deck.snap_rect(&s, r, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, r)
	testing.expect_value(t, res.line_count, 0)
	s.targets = {.Guides}
	res = deck.snap_rect(&s, r, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, deck.Box_Rect{104, 405, 50, 50})
	s.targets = {.Objects}
	res = deck.snap_rect(&s, r, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect, deck.Box_Rect{100, 403, 50, 50})
}

@(test)
snap_grid_is_a_fallback_and_always_lands :: proc(t: ^testing.T) {
	others := [?]deck.Box_Rect{{100, 100, 200, 100}}
	s := scene_of(others[:], nil, {.Objects, .Grid}, 50)
	// No object within reach: the nearer of the two edges goes to the grid.
	// Left 437 -> 450 and right 487 -> 500 are both 13 away: left first.
	res := deck.snap_rect(&s, {437, 412, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Grid)
	testing.expect_value(t, res.rect.x, i32(450))
	// Top 412 -> 400 and bottom 462 -> 450 are both 12 away: top first.
	testing.expect_value(t, res.rect.y, i32(400))
	// An object in reach beats the grid even when the grid is nearer.
	res = deck.snap_rect(&s, {296, 412, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(300))
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Object)
	// Grid lines are not drawn as alignment lines.
	res = deck.snap_rect(&s, {437, 412, 50, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.line_count, 0)
	// Negative positions round to the nearest line too.
	res = deck.snap_rect(&s, {-37, 412, 20, 50}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(-50))
}

@(test)
snap_resize_moves_only_the_dragged_edge :: proc(t: ^testing.T) {
	others := [?]deck.Box_Rect{{100, 100, 200, 100}}
	s := scene_of(others[:])
	// Dragging the right edge to 296: it snaps to 300; the left edge stays.
	res := deck.snap_rect(&s, {150, 300, 146, 50}, {.Right})
	testing.expect_value(t, res.rect, deck.Box_Rect{150, 300, 150, 50})
	testing.expect_value(t, res.offset[.X], i32(4))
	testing.expect_value(t, res.kind[.Y], deck.Snap_Kind.None)
	// The left edge alone: 104 -> 100 grows the box.
	res = deck.snap_rect(&s, {104, 300, 100, 50}, {.Left})
	testing.expect_value(t, res.rect, deck.Box_Rect{100, 300, 104, 50})
	// The centre does not snap on a resize: 175 + 50/2 = 200, the other's middle,
	// but only the right edge (225) is tested; nothing within reach.
	res = deck.snap_rect(&s, {175, 300, 50, 50}, {.Right})
	testing.expect_value(t, res.rect, deck.Box_Rect{175, 300, 50, 50})
	// A snap never shrinks below min_size (20): the left edge 285 -> 300
	// would leave 8, and nothing else is within reach.
	res = deck.snap_rect(&s, {285, 300, 23, 50}, {.Left})
	testing.expect_value(t, res.rect, deck.Box_Rect{285, 300, 23, 50})
	// Bottom edge snaps to the other's bottom (200).
	res = deck.snap_rect(&s, {400, 50, 50, 143}, {.Bottom})
	testing.expect_value(t, res.rect, deck.Box_Rect{400, 50, 50, 150})
	// Corner: both edges.
	res = deck.snap_rect(&s, {400, 50, 86, 143}, {.Right, .Bottom})
	testing.expect_value(t, res.rect, deck.Box_Rect{400, 50, 86, 150})
}

@(test)
snap_equal_spacing_matches_an_existing_gap :: proc(t: ^testing.T) {
	// Two boxes 40 apart in a row; a third dragged to the right of them.
	row := [?]deck.Box_Rect{{100, 100, 100, 100}, {240, 100, 100, 100}}
	s := scene_of(row[:])
	// 383 leaves a 43 gap after the second box; 380 makes it 40.
	res := deck.snap_rect(&s, {383, 120, 100, 60}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(380))
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Equal_Gap)
	// Both equal gaps are shown: the pair's and the new one.
	testing.expect_value(t, res.gap_count, 2)
	testing.expect_value(t, res.gaps[0], deck.Snap_Gap{axis = .X, from = 200, to = 240, cross = 150})
	testing.expect_value(t, res.gaps[1], deck.Snap_Gap{axis = .X, from = 340, to = 380, cross = 150})
	// Before the first box too.
	res = deck.snap_rect(&s, {-37, 120, 100, 60}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(-40))
	testing.expect_value(t, res.gap_count, 2)
}

@(test)
snap_equal_spacing_centres_between_two_neighbours :: proc(t: ^testing.T) {
	row := [?]deck.Box_Rect{{100, 100, 100, 100}, {500, 100, 100, 100}}
	s := scene_of(row[:])
	// Space 200..500 holds a 100 wide box centred at 300..400: gaps of 100.
	// 292 is within reach of 300 (and of no edge or centre: slide centre 500 vs 342).
	res := deck.snap_rect(&s, {292, 110, 100, 80}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(300))
	testing.expect_value(t, res.kind[.X], deck.Snap_Kind.Equal_Gap)
	testing.expect_value(t, res.gap_count, 2)
	testing.expect_value(t, res.gaps[0], deck.Snap_Gap{axis = .X, from = 200, to = 300, cross = 150})
	testing.expect_value(t, res.gaps[1], deck.Snap_Gap{axis = .X, from = 400, to = 500, cross = 150})
}

@(test)
snap_equal_spacing_vertically_and_only_among_a_row :: proc(t: ^testing.T) {
	col := [?]deck.Box_Rect{{100, 50, 100, 60}, {100, 140, 100, 60}} // gap 30
	s := scene_of(col[:])
	res := deck.snap_rect(&s, {120, 233, 60, 60}, deck.SNAP_MOVE) // 233 - 200 = 33
	testing.expect_value(t, res.rect.y, i32(230))
	testing.expect_value(t, res.kind[.Y], deck.Snap_Kind.Equal_Gap)
	// A box that shares no span across has no neighbours: no equal spacing.
	res = deck.snap_rect(&s, {700, 233, 60, 60}, deck.SNAP_MOVE)
	testing.expect(t, res.kind[.Y] != .Equal_Gap)
	testing.expect_value(t, res.gap_count, 0)
	// Resizes never look for equal spacing.
	res = deck.snap_rect(&s, {120, 233, 60, 60}, {.Top})
	testing.expect_value(t, res.gap_count, 0)
}

@(test)
snap_equal_spacing_needs_the_objects_target :: proc(t: ^testing.T) {
	row := [?]deck.Box_Rect{{100, 100, 100, 100}, {240, 100, 100, 100}}
	s := scene_of(row[:], nil, {.Slide})
	res := deck.snap_rect(&s, {383, 120, 100, 60}, deck.SNAP_MOVE)
	testing.expect_value(t, res.rect.x, i32(383))
	testing.expect_value(t, res.gap_count, 0)
}

@(test)
snap_distances_to_neighbours_and_slide_edges :: proc(t: ^testing.T) {
	others := [?]deck.Box_Rect{{100, 100, 100, 100}, {600, 120, 100, 100}, {300, 400, 100, 100}}
	s := scene_of(others[:])
	r := deck.Box_Rect{300, 150, 100, 100}
	out, n := deck.snap_distances(&s, r)
	testing.expect_value(t, n, 4)
	// Left: to the first box, along the middle of what both share (150..200).
	testing.expect_value(t, out[0], deck.Snap_Distance{side = .Left, gap = {axis = .X, from = 200, to = 300, cross = 175}})
	testing.expect_value(t, out[1], deck.Snap_Distance{side = .Right, gap = {axis = .X, from = 400, to = 600, cross = 185}})
	// Up: nothing above shares its span across, so the slide's top edge.
	testing.expect_value(t, out[2], deck.Snap_Distance{side = .Top, gap = {axis = .Y, from = 0, to = 150, cross = 350}, to_slide = true})
	testing.expect_value(t, out[3], deck.Snap_Distance{side = .Bottom, gap = {axis = .Y, from = 250, to = 400, cross = 350}})
	// Past the slide's edge there is nothing to measure on that side.
	out, n = deck.snap_distances(&s, {-20, 520, 50, 100})
	for d in out[:n] { testing.expect(t, d.side != .Left && d.side != .Bottom) }
}

@(test)
snap_points_round_to_a_tenth :: proc(t: ^testing.T) {
	testing.expect_value(t, deck.snap_gap_points({from = 0, to = 12_700 * 36}), 36.0)
	testing.expect_value(t, deck.snap_gap_points({from = 100, to = 100 + 12_700 * 3 / 2}), 1.5)
	testing.expect_value(t, deck.snap_gap_points({from = 0, to = 914_400}), 72.0)
}
