// Snapping while dragging (#87, #91): smart guides, distance readouts and
// equal spacing, and View > Snap While Dragging.
//
// The maths is deck/snap.odin's; this file describes the slide around the
// moving object to it and draws what comes back. While an object, a group
// or a multiple selection is moved or resized:
//   - it snaps to what View > Snap While Dragging has switched on: other
//     objects, the slide's edges and centre, guides (while shown) and the
//     grid (whether shown or not), within SNAP_DISTANCE_PX screen pixels;
//   - magenta lines show every edge or centre it lines up with exactly;
//   - readouts give its distance in points to the nearest object on each
//     side, or to the slide's edge;
//   - moving among siblings, it snaps to a gap already between two of them,
//     or to the middle between its neighbours, and the equal gaps are drawn.
// Holding Alt drags freely: nothing snaps and no lines are drawn, though
// the distances still show. A selected group is one box; objects inside a
// group that is being moved are never targets. Keyboard nudges never snap.
//
// Which targets are on, and whether the ruler (ruler.odin) is shown, is the
// person's view: kept in ~/.config/visideck/view.txt beside appearance.txt,
// never in the deck, and a driver cannot change it. Nothing here is drawn
// in Present, thumbnails or exports.
package main

import sdl "vendor:sdl3"

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import aw "../atomic_write"

ROLE_SNAP_MENU :: "view.snap"
ROLE_SNAP_LINE :: "slide.snap_line"
ROLE_SNAP_GAP :: "slide.snap_gap"
ROLE_SNAP_DISTANCE :: "slide.snap_distance"
ROLE_SNAP_DISTANCE_LABEL :: "slide.snap_distance_label"

SNAP_COMMANDS :: [?]Command{.Ruler, .Snap_Menu, .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid}
// Check marks: the ruler and the four targets.
SNAP_CHECK_COUNT :: 5

// Elements: alignment lines, each equal gap with its two end caps, and each
// distance with its caps and label.
SNAP_GAP_PARTS :: 3
SNAP_DISTANCE_PARTS :: 4
SNAP_ELEMENT_COUNT :: deck.MAX_SNAP_LINES + deck.MAX_SNAP_GAPS * SNAP_GAP_PARTS + 4 * SNAP_DISTANCE_PARTS
SNAP_GRAPHIC_COUNT :: deck.MAX_SNAP_LINES + deck.MAX_SNAP_GAPS * SNAP_GAP_PARTS + 4 * (SNAP_DISTANCE_PARTS - 1)
SNAP_LABEL_COUNT :: 4

// Slots in Snap_View.ids.
SNAP_ID_COMMANDS :: 0
SNAP_ID_LINES :: SNAP_ID_COMMANDS + len(SNAP_COMMANDS)
SNAP_ID_GAPS :: SNAP_ID_LINES + deck.MAX_SNAP_LINES
SNAP_ID_DISTANCES :: SNAP_ID_GAPS + deck.MAX_SNAP_GAPS * SNAP_GAP_PARTS
SNAP_ID_RULER :: SNAP_ID_DISTANCES + 4 * SNAP_DISTANCE_PARTS
SNAP_VIEW_ID_COUNT :: SNAP_ID_RULER + RULER_ID_COUNT

// The colour of alignment lines and equal gaps, on any slide.
SNAP_LINE_COLOR :: dagda.Color{226, 32, 120, 255}

// The words view.txt holds, one per setting that is on.
SNAP_TARGET_WORDS :: [deck.Snap_Target]string{.Objects = "snap-objects", .Slide = "snap-slide", .Guides = "snap-guides", .Grid = "snap-grid"}
RULER_WORD :: "ruler"

// The test seam: a view.txt to use in place of the person's, also in a
// headless run. Set but empty to use none.
VIEW_SETTINGS_ENV :: "VISIDECK_VIEW_SETTINGS"

MAX_SNAP_BOXES :: deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS

// What the current drag snapped to, kept for drawing.
Snap_Drag :: struct {
	active:    bool,
	result:    deck.Snap_Result,
	distances: [4]deck.Snap_Distance,
	distance_count: int,
}

Snap_View :: struct {
	targets:       deck.Snap_Targets,
	ruler:         bool,
	settings_path: string, // view.txt; "" keeps the choices for the session
	drag:          Snap_Drag,
	ruler_drag:    Ruler_Drag,
	ids:           [SNAP_VIEW_ID_COUNT]dagda.Object_Id,
	items:         [4]sdlhost.Menu_Item,
	labels:        [4][24]u8,
	ruler_labels:  [RULER_LABEL_CAP][8]u8,
	readout:       [32]u8,
	// The scene's storage, rebuilt on every move.
	objects:  [MAX_SNAP_BOXES]deck.Box_Rect,
	siblings: [MAX_SNAP_BOXES]deck.Box_Rect,
	guides:   [deck.MAX_GUIDES]deck.Guide,
	scene:    deck.Snap_Scene,
}

snap_command_target :: proc(command: Command) -> deck.Snap_Target {
	#partial switch command {
	case .Snap_Slide:  return .Slide
	case .Snap_Guides: return .Guides
	case .Snap_Grid:   return .Grid
	}
	return .Objects
}

snap_command_id :: proc(w: ^Window, command: Command) -> ^dagda.Object_Id {
	commands := SNAP_COMMANDS
	for c, i in commands {
		if c == command { return &w.snap.ids[SNAP_ID_COMMANDS + i] }
	}
	return nil
}

snap_command_label :: proc(command: Command) -> string {
	#partial switch command {
	case .Ruler:        return "Ruler"
	case .Snap_Menu:    return "Snap While Dragging"
	case .Snap_Objects: return "To Objects"
	case .Snap_Slide:   return "To Slide Edges and Centre"
	case .Snap_Guides:  return "To Guides"
	case .Snap_Grid:    return "To Grid"
	}
	return ""
}

snap_command_available :: proc(w: ^Window, command: Command) -> bool {
	return !w.sorter.active && w.file.prompt == .None
}

// snap_command_run toggles the ruler or a target. What the person's view
// shows and does is theirs to change, so a driver cannot.
snap_command_run :: proc(w: ^Window, command: Command, origin: sdlhost.Action_Origin) -> bool {
	if origin == .Driver { return false }
	#partial switch command {
	case .Ruler:
		w.snap.ruler = !w.snap.ruler
		if !w.snap.ruler { w.snap.ruler_drag = {} }
	case .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid:
		w.snap.targets ~= {snap_command_target(command)}
	case:
		return false // Snap While Dragging opens its submenu.
	}
	snap_save(w)
	return true
}

snap_menu_checks :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	checks[0] = {id = command_id(w, .Ruler)^, checked = w.snap.ruler}
	for command, i in ([4]Command{.Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid}) {
		checks[1 + i] = {id = command_id(w, command)^, checked = snap_command_target(command) in w.snap.targets}
	}
}

snap_menu_sync :: proc(w: ^Window) {
	objs := w.menus.objects
	if objs == nil { return }
	objs.submenus[SNAP_SUBMENU_INDEX] = {
		item_id = command_id(w, .Snap_Menu)^,
		items   = w.menus.bar_items[int(Command.Snap_Objects):int(Command.Snap_Grid) + 1],
	}
}

// --- Settings ---

view_settings_file :: proc() -> string {
	dir, err := os.user_config_dir(context.allocator)
	if err != nil { return "" }
	defer delete(dir)
	return filepath.join({dir, "visideck", "view.txt"}) or_else ""
}

// view_settings_for_run is the file a run reads and writes: the test
// seam's when set, none for a headless run, else the person's.
view_settings_for_run :: proc(person: string, headless: bool) -> string {
	if path, set := os.lookup_env(VIEW_SETTINGS_ENV, context.temp_allocator); set {
		return path
	}
	return headless ? "" : person
}

snap_parse_settings :: proc(text: string) -> (targets: deck.Snap_Targets, ruler: bool) {
	words := SNAP_TARGET_WORDS
	rest := text
	for word in strings.fields_iterator(&rest) {
		if word == RULER_WORD { ruler = true }
		for name, target in words {
			if word == name { targets += {target} }
		}
	}
	return
}

snap_format_settings :: proc(targets: deck.Snap_Targets, ruler: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	if ruler { strings.write_string(&b, RULER_WORD); strings.write_byte(&b, '\n') }
	words := SNAP_TARGET_WORDS
	for name, target in words {
		if target in targets { strings.write_string(&b, name); strings.write_byte(&b, '\n') }
	}
	// A file with nothing on must still say so, or the defaults come back.
	if !ruler && targets == {} { strings.write_string(&b, "none\n") }
	return strings.to_string(b)
}

// snap_init reads the saved choices: without a file, the ruler is hidden
// and every target but the grid is on.
snap_init :: proc(w: ^Window, settings_path: string) {
	w.snap.settings_path = settings_path
	w.snap.targets, w.snap.ruler = deck.DEFAULT_SNAP_TARGETS, false
	if settings_path == "" { return }
	bytes, err := os.read_entire_file(settings_path, context.allocator)
	if err != nil { return }
	defer delete(bytes)
	w.snap.targets, w.snap.ruler = snap_parse_settings(string(bytes))
}

snap_save :: proc(w: ^Window) -> bool {
	path := w.snap.settings_path
	if path == "" { return false }
	if dir := filepath.dir(path); len(dir) > 0 && dir != "." {
		_ = os.make_directory_all(dir)
	}
	text := snap_format_settings(w.snap.targets, w.snap.ruler)
	exists, perm, inspect_err := aw.inspect(path)
	if inspect_err != .None { return false }
	return aw.write_bytes(path, transmute([]u8)text, exists, perm) == .None
}

// snap_reset forgets a drag in progress, for a new document.
snap_reset :: proc(w: ^Window) {
	w.snap.drag = {}
	w.snap.ruler_drag = {}
}

// --- The scene ---

// snap_bypassed: Alt held when the drag began, or held now.
snap_bypassed :: proc(mods: sdlhost.Key_Mods) -> bool {
	if .Alt in mods { return true }
	if sdl.WasInit({.VIDEO}) == {} { return false }
	return sdl.GetModState() & sdl.KMOD_ALT != {}
}

// snap_threshold is SNAP_DISTANCE_PX screen pixels in EMU at this zoom.
snap_threshold :: proc(w: ^Window) -> i32 {
	sheet := editor_slide_bounds(w)
	px := f64(sheet.width) * f64(zoom_canvas_scale(w))
	if px <= 0 { return 0 }
	return i32(math.round(f64(deck.SNAP_DISTANCE_PX) * f64(deck.SLIDE_WIDTH_EMU) / px))
}

@(private = "file")
snap_is_moving :: proc(s: ^deck.Slide, moving: []dagda.Object_Id, id: dagda.Object_Id) -> bool {
	for m in moving {
		if m == id { return true }
		// Inside what moves, or a group around it: both change with it.
		if len(s.groups) > 0 && (deck.group_contains(s, m, id) || deck.group_contains(s, id, m)) { return true }
	}
	return false
}

// snap_scene describes the selected slide around the objects in moving:
// every other shown object and group as an alignment target, and those in
// the same group as the first (or on the slide itself) as siblings.
snap_scene :: proc(w: ^Window, moving: []dagda.Object_Id, mods: sdlhost.Key_Mods) -> ^deck.Snap_Scene {
	v := &w.snap
	sc := &v.scene
	sc^ = {
		width = deck.SLIDE_WIDTH_EMU, height = deck.SLIDE_HEIGHT_EMU,
		targets = snap_bypassed(mods) ? {} : v.targets,
		threshold = snap_threshold(w), min_size = i32(BOX_MIN_EMU),
	}
	s := selected_slide(w)
	if s == nil { return sc }
	parent := len(moving) > 0 && len(s.groups) > 0 ? deck.group_of(s, moving[0]) : 0
	rows: [MAX_SNAP_BOXES]deck.Tree_Row
	n_obj, n_sib := 0, 0
	for row in rows[:deck.slide_tree(s, rows[:], false)] {
		shown := row.is_group ? !deck.group_hidden(s, row.id) : deck.layer_shown(s, row.id)
		if !shown || snap_is_moving(s, moving, row.id) { continue }
		r, ok := deck.object_rect(w.doc, s, row.id)
		if !ok { continue }
		if n_obj < len(v.objects) { v.objects[n_obj] = r; n_obj += 1 }
		if row.parent == parent && n_sib < len(v.siblings) { v.siblings[n_sib] = r; n_sib += 1 }
	}
	sc.objects, sc.siblings = v.objects[:n_obj], v.siblings[:n_sib]
	if guides_shown(w) {
		n := 0
		for g in w.doc.guides {
			if n >= len(v.guides) { break }
			// Guides are placed in the deck's slide size; objects in the editor's.
			extent := f64(deck.guide_extent(w.doc, g.orientation))
			full := f64(g.orientation == .Vertical ? deck.SLIDE_WIDTH_EMU : deck.SLIDE_HEIGHT_EMU)
			v.guides[n] = {g.orientation, i32(math.round(f64(g.position) * full / max(extent, 1)))}
			n += 1
		}
		sc.guides = v.guides[:n]
	}
	slide_w := f64(deck.guide_extent(w.doc, .Vertical))
	sc.grid = i32(math.round(f64(deck.grid_spacing_of(w.doc)) * deck.SLIDE_WIDTH_EMU / max(slide_w, 1)))
	return sc
}

snap_sides :: proc(edge: sdlhost.Edge_Region) -> deck.Snap_Sides {
	#partial switch edge {
	case .Border: return deck.SNAP_MOVE
	case .N:  return {.Top}
	case .S:  return {.Bottom}
	case .E:  return {.Right}
	case .W:  return {.Left}
	case .NE: return {.Top, .Right}
	case .NW: return {.Top, .Left}
	case .SE: return {.Bottom, .Right}
	case .SW: return {.Bottom, .Left}
	}
	return {}
}

// snap_settle records what rect, the drag's final place, lines up with and
// how far it is from its neighbours.
snap_settle :: proc(w: ^Window, rect: deck.Box_Rect, sides: deck.Snap_Sides) {
	d := &w.snap.drag
	sc := &w.snap.scene
	d.active = true
	d.result.rect = rect
	deck.snap_annotate(sc, &d.result, sides)
	d.distances, d.distance_count = deck.snap_distances(sc, rect)
}

// snap_box_drag is where one dragged object goes when the pointer has
// moved dx, dy EMU from the press.
snap_box_drag :: proc(w: ^Window, drag: ^Box_Drag, dx, dy: i64, mods: sdlhost.Key_Mods) -> deck.Box_Rect {
	rect := box_offset(drag.original, drag.edge, dx, dy)
	ids := [1]dagda.Object_Id{drag.target.id}
	sc := snap_scene(w, ids[:], mods)
	sides := snap_sides(drag.edge)
	res := deck.snap_rect(sc, rect, sides)
	w.snap.drag.result = res
	// Again through box_offset, so the snap keeps its limits.
	return box_offset(drag.original, drag.edge, dx + i64(res.offset[.X]), dy + i64(res.offset[.Y]))
}

// snap_union is the box around rects.
snap_union :: proc(rects: []deck.Box_Rect) -> deck.Box_Rect {
	if len(rects) == 0 { return {} }
	x0, y0, x1, y1 := max(i64), max(i64), min(i64), min(i64)
	for r in rects {
		x0, y0 = min(x0, i64(r.x)), min(y0, i64(r.y))
		x1, y1 = max(x1, i64(r.x) + i64(r.width)), max(y1, i64(r.y) + i64(r.height))
	}
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
}

// snap_group_move snaps a multiple selection moving by dx, dy as one box,
// and gives back the snapped offset.
snap_group_move :: proc(w: ^Window, dx, dy: i64, mods: sdlhost.Key_Mods) -> (i64, i64) {
	m := &w.box.multi
	ids: [deck.MAX_LAYERS]dagda.Object_Id
	for t, i in m.targets[:m.move_count] { ids[i] = t.id }
	sc := snap_scene(w, ids[:m.move_count], mods)
	box := snap_union(m.original[:m.move_count])
	res := deck.snap_rect(sc, box_offset(box, .Border, dx, dy), deck.SNAP_MOVE)
	w.snap.drag.result = res
	return dx + i64(res.offset[.X]), dy + i64(res.offset[.Y])
}

// snap_group_settle records the multiple selection's final place.
snap_group_settle :: proc(w: ^Window) {
	m := &w.box.multi
	rects: [deck.MAX_LAYERS]deck.Box_Rect
	for r, i in m.original[:m.move_count] { rects[i] = box_offset(r, .Border, m.dx, m.dy) }
	snap_settle(w, snap_union(rects[:m.move_count]), deck.SNAP_MOVE)
}

snap_end :: proc(w: ^Window) {
	w.snap.drag = {}
}

// --- Drawing ---

// snap_points_text is a distance in points: whole points as "36 pt", else
// one decimal.
snap_points_text :: proc(buf: []u8, points: f64) -> string {
	if math.abs(points - math.round(points)) < 0.05 { return fmt.bprintf(buf, "%d pt", int(math.round(points))) }
	return fmt.bprintf(buf, "%.1f pt", points)
}

// snap_elements draws the current drag's alignment lines, equal gaps and
// distances over the slide, in the slide's (zoomed) coordinates.
snap_elements :: proc(w: ^Window, sheet: dagda.Rect, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.snap.drag
	if !d.active || w.presenting || w.sorter.active || len(out) < SNAP_ELEMENT_COUNT { return 0 }
	if w.box.drag.target.id == 0 && !w.box.multi.moving { d^ = {}; return 0 }
	if sheet.width <= 0 || sheet.height <= 0 { return 0 }
	z := max(zoom_canvas_scale(w), 1e-3)
	sx, sy := chrome_device_scale(w)
	px := 1 / max(z * (sx + sy) * 0.5, 1e-3) // one device pixel
	thick := max(px, 1 / z)
	kx := f64(sheet.width) / deck.SLIDE_WIDTH_EMU
	ky := f64(sheet.height) / deck.SLIDE_HEIGHT_EMU
	X :: proc(sheet: dagda.Rect, k: f64, v: i32) -> f32 { return sheet.x + f32(f64(v) * k) }
	Y :: proc(sheet: dagda.Rect, k: f64, v: i32) -> f32 { return sheet.y + f32(f64(v) * k) }
	ids := &w.snap.ids
	line :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role: string, r: dagda.Rect, color: dagda.Color) {
		// A frame paints its outline: as wide as the line, it is solid.
		chrome_add_graphic(w, {id = id, fill = color, stroke = color, stroke_width = min(r.width, r.height)})
		out[n^] = {info = {id = id, role = role}, kind = .Frame, bounds = r}
		n^ += 1
	}

	res := &d.result
	for l, i in res.lines[:res.line_count] {
		r: dagda.Rect
		if l.axis == .X {
			r = {X(sheet, kx, l.at) - thick / 2, Y(sheet, ky, l.from), thick, f32(f64(i64(l.to) - i64(l.from)) * ky)}
		} else {
			r = {X(sheet, kx, l.from), Y(sheet, ky, l.at) - thick / 2, f32(f64(i64(l.to) - i64(l.from)) * kx), thick}
		}
		line(w, out, &n, ids[SNAP_ID_LINES + i], ROLE_SNAP_LINE, r, SNAP_LINE_COLOR)
	}
	cap := 6 / z
	gap_rects :: proc(g: deck.Snap_Gap, sheet: dagda.Rect, kx, ky: f64, thick, cap: f32) -> [3]dagda.Rect {
		if g.axis == .X {
			x0, x1 := sheet.x + f32(f64(g.from) * kx), sheet.x + f32(f64(g.to) * kx)
			y := sheet.y + f32(f64(g.cross) * ky)
			return {{x0, y - thick / 2, x1 - x0, thick}, {x0, y - cap / 2, thick, cap}, {x1 - thick, y - cap / 2, thick, cap}}
		}
		y0, y1 := sheet.y + f32(f64(g.from) * ky), sheet.y + f32(f64(g.to) * ky)
		x := sheet.x + f32(f64(g.cross) * kx)
		return {{x - thick / 2, y0, thick, y1 - y0}, {x - cap / 2, y0, cap, thick}, {x - cap / 2, y1 - thick, cap, thick}}
	}
	for g, i in res.gaps[:res.gap_count] {
		for r, k in gap_rects(g, sheet, kx, ky, 2 * thick, cap) {
			line(w, out, &n, ids[SNAP_ID_GAPS + i * SNAP_GAP_PARTS + k], ROLE_SNAP_GAP, r, SNAP_LINE_COLOR)
		}
	}
	accent := w.chrome.tokens.accent
	font := w.chrome.small_px / z
	for dist, i in d.distances[:d.distance_count] {
		g := dist.gap
		if g.to <= g.from { continue }
		base := SNAP_ID_DISTANCES + i * SNAP_DISTANCE_PARTS
		for r, k in gap_rects(g, sheet, kx, ky, thick, cap) {
			line(w, out, &n, ids[base + k], ROLE_SNAP_DISTANCE, r, accent)
		}
		text := snap_points_text(w.snap.labels[i][:], deck.snap_gap_points(g))
		tw := (f32(math.ceil(chrome_measure_text(w, text, w.chrome.small_px))) + 10) / z
		th := (math.ceil(w.chrome.small_px) + 6) / z
		r := gap_rects(g, sheet, kx, ky, thick, cap)[0]
		cx, cy := r.x + r.width / 2, r.y + r.height / 2
		label := dagda.Rect{cx - tw / 2, cy - th / 2, tw, th}
		// Beside the line, not over it.
		if g.axis == .X { label.y = cy - th - 3 / z } else { label.x = cx + 4 / z }
		id := ids[base + 3]
		out[n] = {info = {id = id, role = ROLE_SNAP_DISTANCE_LABEL}, kind = .Label, text = text, bounds = label}
		chrome_add_label_style(w, id, {box = .Box, font_size = font, align = .Center, valign = .Middle})
		n += 1
	}
	return
}
