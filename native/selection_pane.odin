// Selection pane in the editor: an optional collapsible, resizable right-hand
// panel listing every object on the current slide in layer order (top of
// list = front). Clicking selects on the canvas, Ctrl/Shift-click
// multi-selects, dragging or Move Up/Down / Alt+Up/Down reorders in one undo
// step via deck.change_layer, and canvas/undo/collaborator changes stay in sync.
//
// Each row shows the object's stored name (format v10), else a default from
// object_display_name. Double-click or F2 renames in place (Enter keeps,
// Escape cancels); the row's Hide/Show button, Ctrl+Shift+H and Show All /
// Hide All change visibility. Every rename and hide is one undo step. A
// hidden object stays listed, dimmed, and can be selected here, but is not
// drawn or hit on the canvas and is left out of Present and exports.
package main

import "core:fmt"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

SELECTION_PANE_LABEL :: "Selection Pane"
SELECTION_PANE_TITLE :: "Selection"

SELECTION_PANE_DEFAULT_WIDTH :: f32(300)
SELECTION_PANE_MIN_WIDTH :: f32(180)
SELECTION_PANE_MAX_WIDTH :: f32(360)
SELECTION_PANE_ROW_GAP :: f32(2)
SELECTION_PANE_PAD :: f32(8)

ROLE_TOGGLE_SELECTION_PANE :: "view.toggle_selection_pane"
ROLE_SPLIT_SELECTION_PANE :: "split.selection_pane"
ROLE_SELECTION_PANE_TITLE :: "selection_pane.title"
ROLE_SELECTION_PANE_UP :: "selection_pane.move_up"
ROLE_SELECTION_PANE_DOWN :: "selection_pane.move_down"
ROLE_SELECTION_PANE_CLOSE :: "selection_pane.close"
ROLE_SELECTION_PANE_ROW :: "selection_pane.row"
ROLE_SELECTION_PANE_EMPTY :: "selection_pane.empty"
ROLE_SELECTION_PANE_INSERTION :: "selection_pane.insertion"
ROLE_SELECTION_PANE_LIST :: "selection_pane.list"
ROLE_SELECTION_PANE_SCROLL :: "selection_pane.scroll"
ROLE_SELECTION_PANE_VISIBILITY :: "selection_pane.visibility"
ROLE_SELECTION_PANE_SHOW_ALL :: "selection_pane.show_all"
ROLE_SELECTION_PANE_HIDE_ALL :: "selection_pane.hide_all"
ROLE_SELECTION_PANE_RENAME :: "selection_pane.rename_field"

SELECTION_PANE_HIDE_LABEL :: "Hide"
SELECTION_PANE_SHOW_LABEL :: "Show"
// The rename field takes this slot, counted from the end, in w.editable and
// w.field_colors (the Header & Footer dialog's two come right after it).
SELECTION_PANE_RENAME_SLOT_FROM_END :: HF_FIELD_SLOTS_FROM_END + 1
// Room for a stored name plus a default name's text preview.
SELECTION_PANE_LABEL_BYTES :: deck.MAX_NAME_BYTES + 48

ROLE_SELECT_MENU :: "edit.select"
ROLE_SELECT_ALL :: "edit.select_all"
ROLE_SELECT_OBJECTS :: "edit.select_objects"

SELECTION_PANE_ID_COUNT :: 20

Editor_Region :: enum {
	Canvas,
	Notes,
	Selection_Pane,
	Rail,
	Review, // an agent's plan (review.odin)
}

Selection_Pane_Drag :: struct {
	object:   dagda.Object_Id,
	slide:    deck.Slide_Id,
	revision: dagda.Revision,
	press:    dagda.Point,
	moving:   bool,
	gap:      int, // insertion index in display order (0..row_count), -1 outside
	into:     dagda.Object_Id, // on a slide with groups: the group row it would drop into
	marker:   dagda.Rect,
	mods:     sdlhost.Key_Mods,
}

Selection_Pane_Storage :: struct {
	row_objects: [SELECTION_PANE_ROWS]dagda.Object_Id,
	row_ids:     [SELECTION_PANE_ROWS]dagda.Object_Id,
	row_labels:  [SELECTION_PANE_ROWS][SELECTION_PANE_LABEL_BYTES]u8,
	// Names copied before fitting the visible labels.
	eye_names:   [SELECTION_PANE_ROWS][SELECTION_PANE_LABEL_BYTES + 8]u8,
	row_names:   [SELECTION_PANE_ROWS][SELECTION_PANE_LABEL_BYTES + 64]u8,
	lock_names:  [SELECTION_PANE_ROWS][SELECTION_PANE_LABEL_BYTES + 8]u8,
	disclosure_names: [deck.MAX_SLIDE_GROUPS][SELECTION_PANE_LABEL_BYTES + 12]u8,
	previous_selection: [deck.MAX_LAYERS]dagda.Object_Id,
	previous_count: int,
	collapsed:   map[dagda.Object_Id]bool, // Group IDs are unique across slides.
	tab_order:   [SELECTION_PANE_ROW_CONTROLS]dagda.Tab_Index,
	// Each row and all its controls scroll together.
	child_ids:   [SELECTION_PANE_ROW_CONTROLS + SELECTION_PANE_ROWS]dagda.Object_Id,
	// Accessible names of canvas objects. The host keeps a node's name past
	// the frame, so it cannot borrow the deck's storage.
	a11y_names:  [deck.MAX_LAYERS][SELECTION_PANE_LABEL_BYTES]u8,
}

Selection_Pane :: struct {
	open:             bool, // session-only open/closed state
	cursor:           dagda.Object_Id,
	anchor:           dagda.Object_Id,
	mask:             dagda.Object_Id, // XOR namespace for stable row button IDs
	eye_mask:         dagda.Object_Id, // XOR namespace for the rows' Hide/Show buttons
	lock_mask, disclosure_mask: dagda.Object_Id,
	search_id: dagda.Object_Id,
	query: [SELECTION_PANE_LABEL_BYTES]u8,
	query_len: int,
	mask_valid:       bool,            // mask was checked against the live IDs while open
	blur_id:          dagda.Object_Id, // one-frame blur when leaving pane to canvas/rail
	host_focused_id:  dagda.Object_Id, // tracked via window_focus_change (safe inside builders)
	skip_activate_id: dagda.Object_Id, // avoid double-handling after pointer release
	drag:             Selection_Pane_Drag,
	test_mods:        Maybe(sdlhost.Key_Mods), // optional modifier override for headless unit tests
	// In-place rename: the object, and the typed draft committed on Enter.
	renaming:         dagda.Object_Id,
	rename_slide:     deck.Slide_Id,
	rename_buf:       [deck.MAX_NAME_BYTES]u8,
	rename_len:       int,
	rename_focus:     bool, // ask for the field's focus from the next frame's builder
	rename_select:    bool, // select the whole name once the field has focus
	a11y_names_used:  int,
	tab_used:         int,

	// Allocated view IDs (assigned in sync_view_ids).
	toggle_id:       dagda.Object_Id,
	select_menu_id:  dagda.Object_Id,
	select_items:    [2]sdlhost.Menu_Item, // Edit > Select > All, Objects
	bg_id:           dagda.Object_Id,
	divider_id:      dagda.Object_Id,
	divider_line_id: dagda.Object_Id,
	header_line_id:  dagda.Object_Id,
	title_id:        dagda.Object_Id,
	up_btn_id:       dagda.Object_Id,
	down_btn_id:     dagda.Object_Id,
	close_btn_id:    dagda.Object_Id,
	empty_id:        dagda.Object_Id,
	insertion_id:    dagda.Object_Id,
	list_scope_id:   dagda.Object_Id,
	scroll_id:       dagda.Object_Id,
	show_all_id:     dagda.Object_Id,
	hide_all_id:     dagda.Object_Id,
	rename_id:       dagda.Object_Id,

	// Per-frame row state (backed by Canvas_Storage so Window stays compact).
	storage:   ^Selection_Pane_Storage,
	row_count: int,
	list_rect: dagda.Rect,
	row_step:  f32,
}

selection_pane_view_ids :: proc(w: ^Window, out: []^dagda.Object_Id) -> (n: int) {
	sp := &w.selection_pane
	add :: proc(out: []^dagda.Object_Id, n: ^int, id: ^dagda.Object_Id) {
		out[n^] = id
		n^ += 1
	}
	add(out, &n, &sp.toggle_id)
	add(out, &n, &sp.select_menu_id)
	add(out, &n, &sp.select_items[0].info.id)
	add(out, &n, &sp.select_items[1].info.id)
	add(out, &n, &sp.bg_id)
	add(out, &n, &sp.divider_id)
	add(out, &n, &sp.divider_line_id)
	add(out, &n, &sp.header_line_id)
	add(out, &n, &sp.title_id)
	add(out, &n, &sp.up_btn_id)
	add(out, &n, &sp.down_btn_id)
	add(out, &n, &sp.close_btn_id)
	add(out, &n, &sp.empty_id)
	add(out, &n, &sp.insertion_id)
	add(out, &n, &sp.list_scope_id)
	add(out, &n, &sp.scroll_id)
	add(out, &n, &sp.show_all_id)
	add(out, &n, &sp.hide_all_id)
	add(out, &n, &sp.rename_id)
	add(out, &n, &sp.search_id)
	return
}

// Choose an XOR mask disjoint from every live/reserved/view ID and from every
// thumbnail and shape-text XOR ID, so each object keeps a stable row button ID
// across reordering, typing, undo/redo, and collaborator edits.
selection_pane_namespace :: proc(w: ^Window, occupied: map[dagda.Object_Id]bool) {
	sp := &w.selection_pane
	masks := [?]^dagda.Object_Id{&sp.mask, &sp.eye_mask, &sp.lock_mask, &sp.disclosure_mask}
	used := [3 + len(masks)]dagda.Object_Id{1 = w.thumbs.mask, 2 = w.shape_text.mask}
	for slot, i in masks {
		candidate := slot^
		for {
			free := true
			for other in used[:3+i] {
				cross := other ~ candidate
				for id in occupied {
					if occupied[id ~ cross] { free = false; break }
				}
				if !free { break }
			}
			if free { break }
			candidate += 0x517c_c1b7_2722_0a95
		}
		slot^ = candidate
		used[3+i] = candidate
	}
}

// Extract a short, single-line preview of the first few words of a text box.
object_text_preview :: proc(text: string, buf: []u8) -> string {
	trimmed := strings.trim_space(text)
	if len(trimmed) == 0 || len(buf) < 4 {
		return ""
	}
	max_plain := len(buf) - 3 // room for UTF-8 ellipsis "…" (3 bytes)
	n := 0
	words := 0
	in_space := false
	truncated := false
	for r in trimmed {
		if r == '\n' || r == '\r' || r == '\t' || r == ' ' {
			if n > 0 && !in_space {
				words += 1
				if words >= 3 {
					truncated = true
					break
				}
				in_space = true
			}
			continue
		}
		if in_space {
			if n + 1 > max_plain {
				truncated = true
				break
			}
			buf[n] = ' '
			n += 1
			in_space = false
		}
		encoded, w := utf8.encode_rune(r)
		if n + w > max_plain {
			// Prefer breaking on a word boundary when at least one word fits.
			last_sp := n
			for last_sp > 0 && buf[last_sp - 1] != ' ' {
				last_sp -= 1
			}
			if last_sp > 0 {
				n = last_sp - 1
			}
			truncated = true
			break
		}
		copy(buf[n:], encoded[:w])
		n += w
	}
	for n > 0 && buf[n - 1] == ' ' {
		n -= 1
	}
	if n == 0 {
		return ""
	}
	if truncated {
		copy(buf[n:], "…")
		n += 3
	}
	return string(buf[:n])
}

// object_display_name returns the user-facing and accessible name of object id
// on slide s. This is the single naming seam where v10 stored object names
// will plug in ahead of the derived fallback name.
//
// Shape and text-box ordinals follow storage order (s.shapes / s.boxes), which
// does not change when layers are reordered, so names stay stable across drags.
object_display_name :: proc(s: ^deck.Slide, id: dagda.Object_Id, buf: []u8, preview := true) -> string {
	if s == nil || id == 0 {
		return ""
	}
	if name := deck.object_name(s, id); name != "" {
		return string(buf[:copy(buf, name)])
	}
	if id == deck.title_field(s).info.id {
		return "Title"
	}
	if id == deck.body_field(s).info.id {
		return "Body"
	}
	if k := deck.placeholder_slot(s, id); k >= deck.FIRST_EXTRA_SLOT {
		ph := &s.placeholders[k]
		kind_names := [deck.Placeholder_Type]string{
			.Title = "Title", .Body = "Body", .Subtitle = "Subtitle", .Object = "Content",
			.Picture = "Picture Placeholder", .Date = "Date", .Footer = "Footer", .Slide_Number = "Slide Number",
		}
		preview_buf: [24]u8
		text := preview ? object_text_preview(string(ph.field.text), preview_buf[:]) : ""
		if len(text) > 0 {
			return fmt.bprintf(buf, "%s %d: %s", kind_names[ph.kind], ph.index, text)
		}
		return fmt.bprintf(buf, "%s %d", kind_names[ph.kind], ph.index)
	}
	box_ord := 0
	for &b in s.boxes {
		if !b.live { continue }
		box_ord += 1
		if b.field.info.id == id {
			preview_buf: [24]u8
			text := preview ? object_text_preview(string(b.field.text), preview_buf[:]) : ""
			if len(text) > 0 {
				return fmt.bprintf(buf, "Text Box %d: %s", box_ord, text)
			}
			return fmt.bprintf(buf, "Text Box %d", box_ord)
		}
	}
	// Rectangles are counted by their outline (#53): "Triangle 2".
	shape_ord: [deck.Shape_Kind]int
	geometry_ord: [deck.Shape_Geometry]int
	for sh in s.shapes {
		ord := sh.kind == .Rectangle ? &geometry_ord[sh.geometry] : &shape_ord[sh.kind]
		ord^ += 1
		if sh.id == id {
			kind_names := [deck.Shape_Kind]string{
				.Rectangle = "Rectangle",
				.Ellipse   = "Ellipse",
				.Line      = "Line",
				.Picture   = "Picture",
			}
			// A picture's alt text shows after its name, as a text box's
			// first words do (#28).
			if sh.kind == .Picture && preview {
				preview_buf: [24]u8
				if alt := object_text_preview(deck.picture_alt_text(sh), preview_buf[:]); alt != "" {
					return fmt.bprintf(buf, "Picture %d: %s", ord^, alt)
				}
				if sh.decorative { return fmt.bprintf(buf, "Picture %d (decorative)", ord^) }
			}
			name := sh.kind == .Rectangle ? deck.shape_display_name(sh) : kind_names[sh.kind]
			return fmt.bprintf(buf, "%s %d", name, ord^)
		}
	}
	return ""
}

// A row for each object, and for each group (#85) above what it holds.
SELECTION_PANE_ROWS :: deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS
SELECTION_PANE_INDENT :: f32(14)

// Collect visible objects on slide s in Selection Pane display order (index 0 =
// front-most layer, index count-1 = back-most layer). On a slide with groups
// each group comes before its children, front to back within it.
selection_pane_visible_objects :: proc(s: ^deck.Slide, out: []dagda.Object_Id) -> (n: int) {
	if s == nil {
		return 0
	}
	if len(s.groups) > 0 {
		rows: [SELECTION_PANE_ROWS]deck.Tree_Row
		for row in rows[:deck.slide_tree(s, rows[:])] {
			if row.is_group ? !deck.is_group(s, row.id) : !deck.layer_visible(s, row.id) { continue }
			if n < len(out) {
				out[n] = row.id
				n += 1
			}
		}
		return n
	}
	total := deck.layer_count(s)
	for i := total - 1; i >= 0; i -= 1 {
		id := deck.layer_id(s, i)
		if !deck.layer_visible(s, id) { continue }
		if n < len(out) {
			out[n] = id
			n += 1
		}
	}
	return n
}

selection_pane_row_index :: proc(ids: []dagda.Object_Id, target: dagda.Object_Id) -> int {
	if target == 0 { return -1 }
	for id, i in ids {
		if id == target { return i }
	}
	return -1
}

// Map a Selection Pane row button ID back to its slide object ID.
selection_pane_object_of_row :: proc(w: ^Window, row_id: dagda.Object_Id) -> (dagda.Object_Id, bool) {
	sp := &w.selection_pane
	if row_id == 0 || sp.mask == 0 || !sp.open {
		return 0, false
	}
	obj_id := row_id ~ sp.mask
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || !pane_object_ok(s, obj_id) {
		return 0, false
	}
	return obj_id, true
}

selection_pane_focused_row_object :: proc(w: ^Window) -> (dagda.Object_Id, bool) {
	if path, focused := sdlhost.current_focus_path(); focused && path.count > 0 {
		return selection_pane_object_of_row(w, path.entries[0].id)
	}
	return selection_pane_object_of_row(w, w.selection_pane.host_focused_id)
}

selection_pane_is_control_id :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 || !w.selection_pane.open {
		return false
	}
	sp := &w.selection_pane
	if id == sp.search_id || id == sp.rename_id || id == sp.up_btn_id || id == sp.down_btn_id || id == sp.close_btn_id || id == sp.show_all_id || id == sp.hide_all_id {
		return true
	}
	for mask in ([3]dagda.Object_Id{sp.eye_mask, sp.lock_mask, sp.disclosure_mask}) {
		if _, ok := selection_pane_control_object(w, id, mask); ok { return true }
	}
	_, is_row := selection_pane_object_of_row(w, id)
	return is_row
}

selection_pane_has_host_focus :: proc(w: ^Window) -> bool {
	if !w.selection_pane.open {
		return false
	}
	if path, focused := sdlhost.current_focus_path(); focused && path.count > 0 {
		fid := path.entries[0].id
		if selection_pane_is_control_id(w, fid) {
			return true
		}
		for e in path.entries[:path.count] {
			if e.is_scope && e.id == w.selection_pane.list_scope_id {
				return true
			}
		}
		return false
	}
	return selection_pane_is_control_id(w, w.selection_pane.host_focused_id)
}

selection_pane_has_focus :: proc(w: ^Window) -> bool {
	if !w.selection_pane.open || w.presenting || w.sorter.active {
		return false
	}
	return selection_pane_has_host_focus(w)
}

// Clear host focus if it currently sits on a Selection Pane control so arrow
// keys and canvas Tab cycling work cleanly after leaving the pane.
selection_pane_blur_host_focus :: proc(w: ^Window) {
	if !selection_pane_has_host_focus(w) {
		return
	}
	if path, focused := sdlhost.current_focus_path(); focused && path.count > 0 {
		w.selection_pane.blur_id = path.entries[0].id
	} else if w.selection_pane.host_focused_id != 0 {
		w.selection_pane.blur_id = w.selection_pane.host_focused_id
	}
	w.selection_pane.host_focused_id = 0
}

// Return the object the Selection Pane's Move Up / Move Down buttons and
// Alt+Up / Alt+Down keys act on.
selection_pane_active_object :: proc(w: ^Window) -> dagda.Object_Id {
	if !w.selection_pane.open || w.presenting || w.sorter.active {
		return 0
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		return 0
	}
	if obj, ok := selection_pane_focused_row_object(w); ok {
		return obj
	}
	if id := active_box(w); id != 0 && (window_is_group(w, id) || pane_object_ok(s, id)) {
		return id
	}
	return 0
}

selection_pane_can_reorder :: proc(w: ^Window, step: int) -> bool {
	if !w.selection_pane.open || w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		return false
	}
	obj := selection_pane_active_object(w)
	if obj == 0 || object_locked(w, obj) {
		return false
	}
	vis: [SELECTION_PANE_ROWS]dagda.Object_Id
	n := selection_pane_visible_objects(s, vis[:])
	idx := selection_pane_row_index(vis[:n], obj)
	if idx < 0 {
		return false
	}
	target := idx + step
	return target >= 0 && target < n
}

// Reorder obj by step (-1 = move up toward front, +1 = move down toward back)
// in display order. One undo step via deck.change_layer.
selection_pane_reorder_step :: proc(w: ^Window, step: int, actor: deck.Actor) -> bool {
	if !selection_pane_can_reorder(w, step) {
		return false
	}
	s := deck.slide_by_id(w.doc, w.selected)
	obj := selection_pane_active_object(w)
	vis: [SELECTION_PANE_ROWS]dagda.Object_Id
	n := selection_pane_visible_objects(s, vis[:])
	idx := selection_pane_row_index(vis[:n], obj)
	to_row := idx + step
	if idx < 0 || to_row < 0 || to_row >= n {
		return false
	}
	res: deck.Commit_Result
	if len(s.groups) > 0 {
		// Within its group, past whole groups.
		res = deck.group_restack(w.doc, s.id, obj, step < 0 ? .Forward : .Backward, actor)
	} else {
		to_layer := deck.layer_index(s, vis[to_row])
		_, rev := deck.object_revision(w.doc, obj)
		res = deck.change_layer(w.doc, {id = obj, base_revision = rev}, to_layer, actor)
	}
	if !res.changed {
		return false
	}
	w.selection_pane.cursor = obj
	if actor == PERSON && !object_selected(w, obj) {
		selection_pane_select_object(w, obj, {})
	}
	visible_count := selection_pane_project(w, s, vis[:])
	selection_pane_scroll_to_row(w, selection_pane_row_index(vis[:visible_count], obj))
	return true
}

selection_pane_scroll_to_row :: proc(w: ^Window, row_idx: int) {
	sp := &w.selection_pane
	if row_idx < 0 || sp.scroll_id == 0 || sp.row_step <= 0 {
		return
	}
	y := f32(row_idx) * sp.row_step
	_ = sdlhost.scroll_into_view(sp.scroll_id, {0, y, max(1, sp.list_rect.width), sp.row_step})
}

selection_pane_click_mods :: proc(w: ^Window) -> sdlhost.Key_Mods {
	if override, ok := w.selection_pane.test_mods.?; ok {
		return override
	}
	mods: sdlhost.Key_Mods
	if sdl.WasInit({.VIDEO}) != {} {
		m := sdl.GetModState()
		if (m & sdl.KMOD_SHIFT) != {} { mods += {.Shift} }
		if (m & sdl.KMOD_CTRL)  != {} { mods += {.Ctrl} }
		if (m & sdl.KMOD_ALT)   != {} { mods += {.Alt} }
		if (m & sdl.KMOD_GUI)   != {} { mods += {.GUI} }
	}
	return mods
}

// Select obj from the Selection Pane, honouring plain click, Ctrl/Cmd-click
// (toggle in multi-selection), and Shift-click (contiguous range from anchor).
selection_pane_select_object :: proc(w: ^Window, obj: dagda.Object_Id, mods: sdlhost.Key_Mods) -> bool {
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || obj == 0 || !pane_object_ok(s, obj) {
		return false
	}
	sp := &w.selection_pane
	m := &w.box.multi
	select_in_tree(w, obj)
	w.thumbs.navigating = false

	when ODIN_OS == .Darwin {
		ctrl := .GUI in mods || .Ctrl in mods
	} else {
		ctrl := .Ctrl in mods
	}
	shift := .Shift in mods

	// Leave any active text-editing session on the slide so the canvas selection
	// frame reflects the chosen object(s).
	if w.format.selection.active {
		if active := active_box(w); active != 0 && w.box.selected == 0 && (ctrl || shift) {
			w.box.selected = active
			m.ids[0] = active
			m.count = 1
		}
		w.box.ending_edit = w.format.selection.id
	}

	if shift {
		vis: [SELECTION_PANE_ROWS]dagda.Object_Id
		n := selection_pane_project(w, s, vis[:])
		target_idx := selection_pane_row_index(vis[:n], obj)
		if target_idx < 0 { return false }
		anchor := sp.anchor
		anchor_idx := selection_pane_row_index(vis[:n], anchor)
		if anchor_idx < 0 {
			anchor = active_box(w)
			anchor_idx = selection_pane_row_index(vis[:n], anchor)
		}
		if anchor_idx < 0 {
			anchor = obj
			anchor_idx = target_idx
		}
		lo, hi := min(anchor_idx, target_idx), max(anchor_idx, target_idx)
		m.count = 0
		m.moving = false
		w.box.drag = {}
		// A selected group already represents all its descendants on the canvas.
		selected_group: dagda.Object_Id
		for i in lo ..= hi {
			if deck.group_contains(s, selected_group, vis[i]) { continue }
			selected_group = deck.is_group(s, vis[i]) ? vis[i] : 0
			m.ids[m.count] = vis[i]
			m.count += 1
		}
		w.box.selected = m.count > 0 ? m.ids[0] : 0
		sp.anchor = anchor
		sp.cursor = obj
		return true
	}

	if ctrl {
		// When a parent and a child overlap, the newly clicked row wins.
		existing := selected_objects(w)
		if !object_selected(w, obj) && len(s.groups) > 0 {
			m.count = 0
			for id in existing {
				if deck.group_contains(s, obj, id) || deck.group_contains(s, id, obj) { continue }
				m.ids[m.count] = id
				m.count += 1
			}
			w.box.selected = m.count > 0 ? m.ids[0] : 0
		}
		toggle_object_selection(w, obj)
		w.keyboard.canvas_active = false
		sp.anchor = obj
		sp.cursor = obj
		return true
	}

	// Plain single selection.
	select_frame(w, obj, true)
	w.keyboard.canvas_active = false
	sp.anchor = obj
	sp.cursor = obj
	return true
}

selection_pane_drop :: proc(w: ^Window, p: dagda.Point) -> (gap: int, marker: dagda.Rect) {
	sp := &w.selection_pane
	vp := sp.list_rect
	if sp.row_count == 0 || vp.width <= 0 || vp.height <= 0 || sp.row_step <= 0 {
		return -1, {}
	}
	if p.x < vp.x - 16 || p.x > vp.x + vp.width + 16 || p.y < vp.y - 16 || p.y > vp.y + vp.height + 16 {
		return -1, {}
	}
	off, _ := sdlhost.scroll_offset_of(sp.scroll_id)
	content_y := p.y - vp.y + off.y
	gap = clamp(int(math.floor(content_y / sp.row_step + 0.5)), 0, sp.row_count)
	marker_y := vp.y + f32(gap) * sp.row_step - off.y - 1
	marker_y = clamp(marker_y, vp.y, vp.y + vp.height - 2)
	pad := SELECTION_PANE_PAD
	return gap, {vp.x + pad, marker_y, max(16, vp.width - 2 * pad), 2}
}

// On a slide with groups a drop lands in the tree (#85). Over the middle of
// a group row it goes into that group, in front of its children; between
// two rows it goes in front of the row below, in that row's group, so a
// drop between a group's children joins the group and one below a group's
// last child leaves it; below the last row it goes to the back of the
// slide. The marker is indented to the depth it would land at.
selection_pane_tree_drop :: proc(w: ^Window, s: ^deck.Slide, dragged: dagda.Object_Id, p: dagda.Point) -> (gap: int, into: dagda.Object_Id, marker: dagda.Rect) {
	gap, marker = selection_pane_drop(w, p)
	if gap < 0 { return -1, 0, {} }
	sp := &w.selection_pane
	vis: [SELECTION_PANE_ROWS]dagda.Object_Id
	n := selection_pane_project(w, s, vis[:])
	off, _ := sdlhost.scroll_offset_of(sp.scroll_id)
	vp := sp.list_rect
	at := (p.y - vp.y + off.y) / sp.row_step
	row := int(math.floor(at))
	frac := at - f32(row)
	pad := SELECTION_PANE_PAD
	if row >= 0 && row < n && frac >= 0.25 && frac <= 0.75 {
		target := vis[row]
		if deck.is_group(s, target) && target != dragged && !deck.group_contains(s, dragged, target) {
			y := vp.y + f32(row) * sp.row_step - off.y
			return gap, target, {vp.x + pad, y, max(16, vp.width - 2 * pad), sp.row_step - SELECTION_PANE_ROW_GAP}
		}
	}
	depth := gap < n ? deck.group_depth(s, vis[gap]) : 0
	indent := min(f32(depth) * SELECTION_PANE_INDENT, marker.width / 2)
	marker.x += indent
	marker.width -= indent
	return gap, 0, marker
}

// selection_pane_tree_target is where a drop at gap (or into a group row)
// puts dragged: the group it goes into (0 for the slide) and its place
// among that group's other children, back to front. ok is false when the
// drop would not move it.
selection_pane_tree_target :: proc(w: ^Window, s: ^deck.Slide, dragged: dagda.Object_Id, gap: int, into: dagda.Object_Id) -> (parent: dagda.Object_Id, place: int, ok: bool) {
	kids: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	others :: proc(kids: []dagda.Object_Id, dragged: dagda.Object_Id) -> (n: int) {
		for k in kids { if k != dragged { n += 1 } }
		return
	}
	if into != 0 {
		return into, others(kids[:deck.group_children(s, into, kids[:])], dragged), true
	}
	vis: [SELECTION_PANE_ROWS]dagda.Object_Id
	n := selection_pane_project(w, s, vis[:])
	if gap < 0 || gap > n { return 0, 0, false }
	if gap == n { return 0, 0, true }
	ref := vis[gap]
	if ref == dragged || deck.group_contains(s, dragged, ref) { return 0, 0, false }
	parent = deck.group_of(s, ref)
	kn := deck.group_children(s, parent, kids[:])
	for k in kids[:kn] {
		if k == dragged { continue }
		place += 1
		if k == ref { return parent, place, true }
	}
	return 0, 0, false
}

selection_pane_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	sp := &w.selection_pane
	d := &sp.drag
	if !sp.open || w.presenting || w.sorter.active {
		if d.object != 0 { d^ = {} }
		return false
	}
	switch ev.phase {
	case .Press:
		sp.skip_activate_id = 0
		// A press inside the rename field goes to the field, before this.
		renamed := sp.renaming != 0 && selection_pane_finish_rename(w, true)
		if !ev.has_target {
			return renamed
		}
		if obj, ok := selection_pane_object_of_row(w, ev.target_id); ok {
			if sdlhost.current_pointer_clicks() >= 2 && ev.modifiers == {} {
				d^ = {}
				return selection_pane_start_rename(w, obj)
			}
			sp.cursor = obj
			d^ = {
				object   = obj,
				slide    = w.selected,
				revision = w.doc.revision,
				press    = ev.point,
				gap      = -1,
				mods     = selection_pane_click_mods(w),
			}
			return true
		}
		return renamed
	case .Cancel:
		if d.object == 0 { return false }
		d^ = {}
		return true
	case .Move, .Release:
		if d.object == 0 { return false }
		prev := d^
		dx, dy := ev.point.x - d.press.x, ev.point.y - d.press.y
		d.moving = d.moving || dx * dx + dy * dy >= 16
		if d.moving {
			if s := deck.slide_by_id(w.doc, w.selected); s != nil && len(s.groups) > 0 {
				d.gap, d.into, d.marker = selection_pane_tree_drop(w, s, d.object, ev.point)
			} else {
				d.gap, d.marker = selection_pane_drop(w, ev.point)
				d.into = 0
			}
		}
		if ev.phase == .Move {
			return d.moving != prev.moving || d.gap != prev.gap || d.into != prev.into || d.marker != prev.marker
		}
		drag := d^
		d^ = {}
		if drag.slide != w.selected || drag.revision != w.doc.revision {
			return prev.moving
		}
		if drag.moving {
			if drag.gap < 0 { return true }
			s := deck.slide_by_id(w.doc, w.selected)
			if s == nil { return true }
			vis: [SELECTION_PANE_ROWS]dagda.Object_Id
			n := selection_pane_project(w, s, vis[:])
			if len(s.groups) > 0 {
				// On a slide with groups the row moves in the tree (#85).
				parent, place, ok := selection_pane_tree_target(w, s, drag.object, drag.gap, drag.into)
				if !ok { return true }
				res := deck.group_move(w.doc, s.id, drag.object, parent, place, PERSON)
				if res.err == .Object_Locked {
					file_set_message(w, "A locked object would change places in the stacking order. Unlock it to move this object.")
				}
				if res.changed {
					if parent != 0 { delete_key(&sp.storage.collapsed, parent) }
					selection_pane_select_object(w, drag.object, {})
					selection_pane_scroll_to_row(w, selection_pane_row_index(vis[:selection_pane_project(w, s, vis[:])], drag.object))
				}
				return true
			}
			from_row := selection_pane_row_index(vis[:n], drag.object)
			if from_row < 0 || drag.gap == from_row || drag.gap == from_row + 1 {
				return true
			}
			to_row := drag.gap - int(from_row < drag.gap)
			if to_row < 0 || to_row >= n {
				return true
			}
			to_layer := deck.layer_index(s, vis[to_row])
			_, rev := deck.object_revision(w.doc, drag.object)
			if deck.change_layer(w.doc, {id = drag.object, base_revision = rev}, to_layer, PERSON).changed {
				selection_pane_select_object(w, drag.object, {})
				selection_pane_scroll_to_row(w, to_row)
			}
			return true
		}
		// Click without drag: select with captured modifiers (plain, Ctrl, or Shift).
		if ev.point == drag.press {
			sp.skip_activate_id = drag.object ~ sp.mask
		}
		return selection_pane_select_object(w, drag.object, drag.mods)
	}
	return false
}

selection_pane_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	sp := &w.selection_pane
	if !sp.open || w.presenting || w.sorter.active || id == 0 {
		return false, false
	}
	if id == sp.close_btn_id {
		if origin == .Driver { return false, true }
		selection_pane_blur_host_focus(w)
		sp.open = false
		sp.drag = {}
		return true, true
	}
	if id == sp.up_btn_id {
		return selection_pane_reorder_step(w, -1, action_actor(origin)), true
	}
	if id == sp.down_btn_id {
		return selection_pane_reorder_step(w, +1, action_actor(origin)), true
	}
	if id == sp.show_all_id || id == sp.hide_all_id {
		return selection_pane_set_all(w, id == sp.hide_all_id, action_actor(origin)), true
	}
	if obj, ok := selection_pane_control_object(w, id, sp.lock_mask); ok {
		return lock_run(w, []dagda.Object_Id{obj}, action_actor(origin)), true
	}
	if obj, ok := selection_pane_control_object(w, id, sp.disclosure_mask); ok {
		return selection_pane_disclose(w, obj), true
	}
	if obj, ok := selection_pane_control_object(w, id, sp.eye_mask); ok {
		s := deck.slide_by_id(w.doc, w.selected)
		ids := [1]dagda.Object_Id{obj}
		sp.cursor = obj
		return selection_pane_set_hidden(w, ids[:], !deck.object_hidden(s, obj), action_actor(origin)), true
	}
	if obj, ok := selection_pane_object_of_row(w, id); ok {
		if sp.skip_activate_id == id {
			sp.skip_activate_id = 0
			return false, true
		}
		mods := origin == .Local ? selection_pane_click_mods(w) : sdlhost.Key_Mods{}
		return selection_pane_select_object(w, obj, mods), true
	}
	return false, false
}

// Keyboard handling inside the Selection Pane for Escape (return to canvas)
// and Shift+Up/Down range selection; plain Up/Down/Home/End/Enter/Space are
// handled natively by Dagda's vertical .Toolbar focus scope.
selection_pane_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	sp := &w.selection_pane
	if !selection_pane_has_focus(w) {
		return false
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		return false
	}
	vis: [SELECTION_PANE_ROWS]dagda.Object_Id
	n := selection_pane_project(w, s, vis[:])

	if key == .Escape && mods == {} && sp.renaming != 0 {
		return selection_pane_finish_rename(w, false) || true
	}
	if key == .Escape && mods == {} && sp.query_len > 0 {
		sp.query_len = 0
		if focused, ok := selection_pane_focused_row_object(w); ok {
			// Clearing a search can fold the focused hit back into its group.
			target := focused
			for parent := deck.group_of(s, focused); parent != 0; parent = deck.group_of(s, parent) {
				if sp.storage.collapsed[parent] { target = parent }
			}
			if target != focused { _ = sdlhost.request_focus(target ~ sp.mask) }
		}
		return true
	}
	if key == .Escape && mods == {} {
		if sp.host_focused_id == sp.search_id { _ = sdlhost.blur_text_focus() }
		selection_pane_blur_host_focus(w)
		w.keyboard.canvas_active = true
		return true
	}
	if sp.host_focused_id == sp.search_id {
		if mods == {} && key == .Enter {
			if n > 0 { _ = sdlhost.request_focus(vis[0] ~ sp.mask) }
			return true
		}
		return false
	}
	if n == 0 { return false }

	cur_obj := selection_pane_active_object(w)
	cur_idx := selection_pane_row_index(vis[:n], cur_obj)
	if cur_idx < 0 {
		cur_idx = 0
		cur_obj = vis[0]
	}

	if focused, ok := selection_pane_focused_row_object(w); ok && mods == {} && (key == .Left || key == .Right) {
		return selection_pane_tree_arrow(w, s, focused, key, vis[:n])
	}
	if mods == {.Shift} && (key == .Up || key == .Down) {
		next_idx := clamp(cur_idx + (key == .Up ? -1 : 1), 0, n - 1)
		if sp.anchor == 0 || selection_pane_row_index(vis[:n], sp.anchor) < 0 {
			sp.anchor = cur_obj
		}
		selection_pane_select_object(w, vis[next_idx], {.Shift})
		selection_pane_scroll_to_row(w, next_idx)
		_ = sdlhost.request_focus(vis[next_idx] ~ sp.mask)
		return true
	}
	return false
}

// Keyboard Ctrl+Space (toggle) and Shift+Space (range) in the Selection Pane.
selection_pane_multi_select_key :: proc(w: ^Window, range_select: bool) -> bool {
	if !selection_pane_has_focus(w) {
		return false
	}
	obj := selection_pane_active_object(w)
	if obj == 0 {
		return false
	}
	mods := range_select ? sdlhost.Key_Mods{.Shift} : sdlhost.Key_Mods{.Ctrl}
	return selection_pane_select_object(w, obj, mods)
}

// Report which top-level editor region currently holds keyboard focus.
current_editor_region :: proc(w: ^Window) -> Editor_Region {
	if review_has_focus(w) {
		return .Review
	}
	if selection_pane_has_focus(w) {
		return .Selection_Pane
	}
	if w.format.selection.active {
		if snap, ok := field_snapshot(w, w.format.selection.id); ok && snap.object.role == deck.ROLE_NOTES {
			return .Notes
		}
	}
	if w.thumbs.navigating {
		return .Rail
	}
	if _, ok := focused_thumbnail_slide(w); ok {
		return .Rail
	}
	return .Canvas
}

// F6 / Shift+F6: cycle keyboard focus between open editor regions
// (Slide Canvas -> Speaker Notes -> Selection Pane -> Slide Rail).
cycle_editor_region :: proc(w: ^Window, step: int) -> bool {
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	regions: [5]Editor_Region
	count := 0
	regions[count] = .Canvas
	count += 1
	if review_active(w) && w.review.slot_count > 0 {
		regions[count] = .Review
		count += 1
	}
	if w.notes_shown {
		regions[count] = .Notes
		count += 1
	}
	if w.selection_pane.open && w.chrome.selection_pane_shown {
		regions[count] = .Selection_Pane
		count += 1
	}
	if w.chrome.rail_shown {
		regions[count] = .Rail
		count += 1
	}
	if count <= 1 {
		return false
	}
	cur := current_editor_region(w)
	idx := 0
	for r, i in regions[:count] {
		if r == cur {
			idx = i
			break
		}
	}
	next := regions[(idx + step + count) % count]

	// Leave current region cleanly. Regions that transfer real Dagda focus
	// (.Notes and .Selection_Pane) let request_text_focus / request_focus move
	// focus directly without an intermediate blur rebuild.
	if next != .Notes && next != .Selection_Pane {
		selection_pane_blur_host_focus(w)
		if w.format.selection.active && !sdlhost.blur_text_focus() {
			w.box.ending_edit = w.format.selection.id
		}
	}
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false

	switch next {
	case .Canvas:
		w.keyboard.canvas_active = true
		return true
	case .Notes:
		if notes, err := deck.find_notes(w.doc, w.selected); err == .None {
			w.box.ending_edit = 0
			_ = sdlhost.request_text_focus(notes.object.id)
		}
		return true
	case .Selection_Pane:
		sp := &w.selection_pane
		w.box.ending_edit = 0
		s := deck.slide_by_id(w.doc, w.selected)
		vis: [SELECTION_PANE_ROWS]dagda.Object_Id
		n := selection_pane_project(w, s, vis[:])
		target := n > 0 ? sp.list_scope_id : sp.close_btn_id
		if target != 0 {
			_ = sdlhost.request_focus(target)
		}
		return true
	case .Rail:
		w.thumbs.navigating = true
		return true
	case .Review:
		_ = review_focus_first(w)
		return true
	}
	return false
}

// Shorten text with an ellipsis when it would overflow max_w logical pixels.
selection_pane_fit_text :: proc(w: ^Window, text: string, px, max_w: f32, buf: []u8) -> string {
	if len(text) == 0 || max_w <= 8 {
		return text
	}
	// Fast path: skip font measurement when the conservative estimate already fits.
	if f32(len(text)) * px * 0.65 <= max_w {
		return text
	}
	if chrome_measure_text(w, text, px) <= max_w {
		return text
	}
	// Trim runes until text + "…" fits.
	end := len(text)
	for end > 0 {
		_, size := utf8.decode_last_rune(text[:end])
		if size <= 0 { break }
		end -= size
		if end + 3 > len(buf) { continue }
		copy(buf[:end], text[:end])
		copy(buf[end:end + 3], "…")
		candidate := string(buf[:end + 3])
		if chrome_measure_text(w, candidate, px) <= max_w {
			return candidate
		}
	}
	return "…"
}

// Sync Edit > Select ▸ All and Select ▸ Objects submenu items.
select_menu_sync :: proc(w: ^Window) {
	sp := &w.selection_pane
	s := deck.slide_by_id(w.doc, w.selected)
	can_select_objects := !w.presenting && !w.sorter.active && w.file.prompt == .None && w.choosing == .None && slide_has_visible_objects(s)
	text_state := sdlhost.current_text_command_state()
	can_select_all := can_select_objects
	if text_state.has_field && !w.presenting && !w.sorter.active && w.file.prompt == .None && w.choosing == .None {
		can_select_all = !text_state.composing && text_state.has_text
	}
	object_menu_set_item(&sp.select_items[0], ROLE_SELECT_ALL, "All", can_select_all)
	object_menu_set_item(&sp.select_items[1], ROLE_SELECT_OBJECTS, "Objects", can_select_objects)
	if w.menus.objects != nil {
		w.menus.objects.submenus[SELECT_SUBMENU_INDEX] = {
			item_id = sp.select_menu_id,
			items   = sp.select_items[:],
		}
	}
}

// Emit Selection Pane header, Move Up/Down/Close buttons, scrollable object
// rows in layer order (front first), vertical focus scope, and drag marker.
selection_pane_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	sp := &w.selection_pane
	for &tip in w.tooltips[SELECTION_PANE_ROW_TOOLTIP_BASE:][:sp.row_count] { tip = {} }
	sp.row_count = 0
	sp.list_rect = {}
	if sp.storage != nil {
		for &entry in sp.storage.tab_order[:sp.tab_used] { entry = {} }
	}
	sp.tab_used = 0
	tip_base := len(TOOLBAR_COMMANDS) + len(Appearance) + 2 // +0 layout split button, +1 zoom readout
	w.tooltips[tip_base + 0] = {}
	w.tooltips[tip_base + 1] = {}
	w.tooltips[tip_base + 2] = {}
	if !sp.open || !w.chrome.selection_pane_shown || w.presenting || w.sorter.active || sp.storage == nil {
		sp.drag = {}
		sp.blur_id = 0
		return 0
	}
	pane := w.chrome.selection_pane_rect
	if pane.width <= 32 || pane.height <= 48 {
		return 0
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		return 0
	}
	if sp.drag.object != 0 && (sp.drag.slide != w.selected || sp.drag.revision != w.doc.revision || dialog_open(w)) {
		sp.drag = {}
	}

	c := &w.chrome
	t := c.tokens
	pad := SELECTION_PANE_PAD
	px := c.small_px
	btn_h := max(f32(24), math.ceil(c.small_line.height) + 8)
	// Header bar: single row at normal scale, or 2-row stack when large text
	// scale leaves too little horizontal room for title + 3 action buttons.
	icon_w := max(btn_h, math.ceil(px) + 14)
	btn_gap := f32(2)
	buttons_total_w := 3 * icon_w + 2 * btn_gap
	title_px := c.control_px
	title_need := math.ceil(chrome_measure_text(w, SELECTION_PANE_TITLE, title_px)) + 36
	stacked_header := pane.width - 2 * pad < title_need + buttons_total_w + 4

	title_rect: dagda.Rect
	up_x, down_x, close_x, btn_y, header_h: f32
	if stacked_header {
		row_h := max(f32(28), math.ceil(title_px) + 8)
		header_h = row_h + btn_h + 10
		avail_w := max(f32(24), pane.width - 2 * pad)
		title_px = dialog_font_size(w, SELECTION_PANE_TITLE, avail_w, title_px)
		title_rect = {pane.x + pad, pane.y + 2, avail_w, row_h}
		btn_y = pane.y + row_h + 4
		icon_w = min(icon_w, max(f32(20), (avail_w - 2 * btn_gap) / 3))
		up_x = pane.x + pad
		down_x = up_x + icon_w + btn_gap
		close_x = pane.x + pane.width - pad - icon_w
	} else {
		header_h = max(f32(34), btn_h + 10)
		btn_y = pane.y + (header_h - btn_h) * 0.5
		close_x = pane.x + pane.width - pad - icon_w
		down_x = close_x - btn_gap - icon_w
		up_x = down_x - btn_gap - icon_w
		title_w := max(f32(24), up_x - (pane.x + pad) - 4)
		title_rect = {pane.x + pad, pane.y, title_w, header_h}
	}

	out[n] = {
		info   = {id = sp.title_id, role = ROLE_SELECTION_PANE_TITLE},
		kind   = .Label,
		text   = SELECTION_PANE_TITLE,
		bounds = title_rect,
	}
	chrome_add_label_style(w, sp.title_id, {
		box       = .None,
		color     = t.text,
		font_size = title_px,
		align     = .Left,
		valign    = .Middle,
	})
	n += 1

	can_up := selection_pane_can_reorder(w, -1)
	can_down := selection_pane_can_reorder(w, +1)

	emit_header_btn :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role, glyph, a11y_name: string, r: dagda.Rect, enabled: bool, blur_id: dagda.Object_Id, px: f32) {
		blurring := blur_id != 0 && blur_id == id
		out[n^] = {
			info     = {id = id, role = role},
			kind     = blurring ? .Label : .Button,
			text     = glyph,
			bounds   = r,
			disabled = !blurring && !enabled,
		}
		if blurring {
			chrome_add_label_style(w, id, chrome_disabled_label_style(w, px))
		} else {
			chrome_add_button_style(w, id, chrome_ghost_button_style(w, false, px))
		}
		chrome_add_a11y(w, {id = id, role = .Button, name = a11y_name})
		n^ += 1
	}

	emit_header_btn(w, out, &n, sp.up_btn_id, ROLE_SELECTION_PANE_UP, "↑", "Move Up", {up_x, btn_y, icon_w, btn_h}, can_up, sp.blur_id, px)
	emit_header_btn(w, out, &n, sp.down_btn_id, ROLE_SELECTION_PANE_DOWN, "↓", "Move Down", {down_x, btn_y, icon_w, btn_h}, can_down, sp.blur_id, px)
	emit_header_btn(w, out, &n, sp.close_btn_id, ROLE_SELECTION_PANE_CLOSE, "×", "Close Selection Pane", {close_x, btn_y, icon_w, btn_h}, !dialog_open(w), sp.blur_id, px)
	w.tooltips[tip_base + 0] = {id = sp.up_btn_id, text = "Move Up"}
	w.tooltips[tip_base + 1] = {id = sp.down_btn_id, text = "Move Down"}
	w.tooltips[tip_base + 2] = {id = sp.close_btn_id, text = "Close Selection Pane"}

	search_h := chrome_field_h(w)
	selection_pane_search_field(w, &out[n], {pane.x + pad, pane.y + header_h, pane.width - 2 * pad, search_h})
	n += 1
	header_h += search_h + 2

	// Show All / Hide All, under the search field.
	bar_y := pane.y + header_h + 2
	all_w := min(max(f32(48), math.ceil(chrome_measure_text(w, "Show All", px)) + 20), max(f32(40), (pane.width - 2 * pad - btn_gap) / 2))
	for all, i in ([2]struct{id: dagda.Object_Id, role, label: string, hidden: bool}{
		{sp.show_all_id, ROLE_SELECTION_PANE_SHOW_ALL, "Show All", false},
		{sp.hide_all_id, ROLE_SELECTION_PANE_HIDE_ALL, "Hide All", true},
	}) {
		blurring := sp.blur_id != 0 && sp.blur_id == all.id
		out[n] = {
			info     = {id = all.id, role = all.role},
			kind     = blurring ? .Label : .Button,
			text     = all.label,
			bounds   = {pane.x + pad + f32(i) * (all_w + btn_gap), bar_y, all_w, btn_h},
			disabled = !blurring && !selection_pane_can_set_all(w, all.hidden),
		}
		if blurring {
			chrome_add_label_style(w, all.id, chrome_disabled_label_style(w, px))
		} else {
			chrome_add_button_style(w, all.id, chrome_ghost_button_style(w, false, px))
		}
		n += 1
	}
	header_h += btn_h + 4

	// Header bottom border.
	chrome_add_graphic(w, {id = sp.header_line_id, fill = t.border})
	out[n] = {info = {id = sp.header_line_id}, kind = .Rectangle, bounds = {pane.x, pane.y + header_h - 1, pane.width, 1}}
	n += 1

	list_rect := dagda.Rect{
		x      = pane.x,
		y      = pane.y + header_h + 2,
		width  = pane.width,
		height = max(f32(16), pane.height - header_h - 4),
	}
	sp.list_rect = list_rect

	st_rows := sp.storage
	reveal := selection_pane_follow_selection(w, s)
	count := selection_pane_project(w, s, st_rows.row_objects[:])
	sp.row_count = count

	// Keep cursor and anchor valid across slide changes, deletions, and undo.
	if sp.cursor != 0 && selection_pane_row_index(st_rows.row_objects[:count], sp.cursor) < 0 {
		sp.cursor = count > 0 ? st_rows.row_objects[0] : 0
	}
	if sp.anchor != 0 && selection_pane_row_index(st_rows.row_objects[:count], sp.anchor) < 0 {
		sp.anchor = 0
	}
	// A rename ends without a change when its row goes (slide change, undo,
	// a collaborator's delete).
	if sp.renaming != 0 && (sp.rename_slide != w.selected || selection_pane_row_index(st_rows.row_objects[:count], sp.renaming) < 0 || dialog_open(w)) {
		sp.renaming, sp.rename_slide, sp.rename_len = 0, 0, 0
	}

	if count == 0 {
		out[n] = {
			info   = {id = sp.empty_id, role = ROLE_SELECTION_PANE_EMPTY},
			kind   = .Label,
			text   = sp.query_len > 0 ? "No matching objects" : "No objects",
			bounds = {list_rect.x + pad, list_rect.y + pad, max(16, list_rect.width - 2 * pad), btn_h},
		}
		chrome_add_label_style(w, sp.empty_id, chrome_disabled_label_style(w, px, .Left))
		n += 1
		return n
	}

	row_h := max(f32(26), math.ceil(chrome_line(w, px).height) + 8)
	row_step := row_h + SELECTION_PANE_ROW_GAP
	sp.row_step = row_step
	if reveal != 0 { selection_pane_scroll_to_row(w, selection_pane_row_index(st_rows.row_objects[:count], reveal)) }
	content_h := f32(count) * row_step
	needs_vbar := content_h > list_rect.height
	eye_w := max(f32(40), math.ceil(chrome_measure_text(w, SELECTION_PANE_SHOW_LABEL, px)) + 14)
	full_w := max(f32(32), list_rect.width - 2 * pad - (needs_vbar ? 14 : 0))
	lock_w := min(math.ceil(chrome_measure_text(w, UNLOCK_LABEL, px)) + 12, full_w * 0.3)
	eye_w = min(eye_w, full_w * 0.25)
	row_w := full_w - eye_w - lock_w - 4
	disclosure_w := len(s.groups) > 0 ? min(row_h, row_w * 0.22) : 0
	group_count := 0
	children := 0

	editing_box := w.box.selected == 0 ? active_box(w) : 0
	initial_row_id := dagda.Object_Id(0)

	for i in 0 ..< count {
		obj_id := st_rows.row_objects[i]
		row_id := obj_id ~ sp.mask
		st_rows.row_ids[i] = row_id
		// A group's objects sit indented under it.
		depth := deck.group_depth(s, obj_id)
		indent := min(f32(depth) * SELECTION_PANE_INDENT, row_w / 2)

		text_x := pad + indent + disclosure_w
		name_w := row_w - indent - disclosure_w
		raw_name := object_display_name(s, obj_id, st_rows.row_labels[i][:])
		hidden := deck.object_hidden(s, obj_id)
		// Accessible names first: fitting may shorten the label in place.
		eye_label := hidden ? SELECTION_PANE_SHOW_LABEL : SELECTION_PANE_HIDE_LABEL
		eye_name := fmt.bprintf(st_rows.eye_names[i][:], "%s %s", eye_label, raw_name)
		fit_buf: [SELECTION_PANE_LABEL_BYTES]u8
		ids := []dagda.Object_Id{obj_id}
		lock_text := lock_label(w, ids)
		lock_name := fmt.bprintf(st_rows.lock_names[i][:], "%s %s", lock_text, raw_name)
		group := deck.is_group(s, obj_id)
		closed := group && sp.query_len == 0 && st_rows.collapsed[obj_id]
		expansion := group ? (closed ? ", collapsed" : ", expanded") : ""
		row_name := fmt.bprintf(st_rows.row_names[i][:], "%s, level %d%s, %s, %s", raw_name, depth + 1, expansion,
			lock_text == UNLOCK_LABEL ? "locked" : "unlocked", hidden ? "hidden" : "visible")
		y := f32(i) * row_step
		selection_pane_row_button(w, &out[n], obj_id ~ sp.lock_mask, ROLE_SELECTION_PANE_LOCK, lock_text, lock_name, {pad + row_w + 2, y, lock_w, row_h}, px, lock_text == UNLOCK_LABEL)
		st_rows.child_ids[children] = obj_id ~ sp.lock_mask
		children += 1
		n += 1
		if group {
			verb := closed ? "Expand" : "Collapse"
			name := fmt.bprintf(st_rows.disclosure_names[group_count][:], "%s %s", verb, raw_name)
			group_count += 1
			selection_pane_row_button(w, &out[n], obj_id ~ sp.disclosure_mask, ROLE_SELECTION_PANE_DISCLOSURE, closed ? "►" : "▼", name, {pad + indent, y, disclosure_w, row_h}, px, false)
			out[n].disabled = sp.query_len != 0
			st_rows.child_ids[children] = obj_id ~ sp.disclosure_mask
			children += 1
			n += 1
		}
		shown_name := selection_pane_fit_text(w, raw_name, px, max(1, name_w - 20), fit_buf[:])
		if shown_name != raw_name {
			copied := copy(st_rows.row_labels[i][:], shown_name)
			shown_name = string(st_rows.row_labels[i][:copied])
		}

		is_selected := object_selected(w, obj_id) || (editing_box != 0 && editing_box == obj_id)
		if initial_row_id == 0 && (is_selected || sp.cursor == obj_id) {
			initial_row_id = row_id
		}

		// The Hide/Show button sits at the row's right edge, out of Tab order.
		eye_id := obj_id ~ sp.eye_mask
		selection_pane_row_button(w, &out[n], eye_id, ROLE_SELECTION_PANE_VISIBILITY, eye_label, eye_name,
			{pad + row_w + lock_w + 4, y, eye_w, row_h}, px, hidden)
		st_rows.child_ids[children] = eye_id
		children += 1
		n += 1

		if sp.renaming == obj_id {
			// The row becomes a text field holding the draft name.
			out[n] = {
				info   = {id = sp.rename_id, role = ROLE_SELECTION_PANE_RENAME},
				kind   = .Label,
				text   = string(sp.rename_buf[:sp.rename_len]),
				bounds = {text_x, f32(i) * row_step, name_w, row_h},
			}
			chrome_add_label_style(w, sp.rename_id, {box = .None, color = t.text, font_size = px, align = .Left, valign = .Middle, inset = 10})
			w.field_colors[len(w.field_colors) - SELECTION_PANE_RENAME_SLOT_FROM_END] = {
				id         = sp.rename_id,
				text       = {t.text.r, t.text.g, t.text.b, t.text.a},
				background = {t.control.r, t.control.g, t.control.b, t.control.a},
				border     = {t.accent.r, t.accent.g, t.accent.b, t.accent.a},
			}
			chrome_add_a11y(w, {id = sp.rename_id, role = .Text_Field, name = "Object name"})
			if sp.rename_focus {
				// A builder cannot select text in a field the last frame did
				// not have; selection_pane_rename_selected selects the name
				// once the field has focus.
				sp.rename_focus = false
				_ = sdlhost.request_text_focus(sp.rename_id)
			}
			st_rows.child_ids[children] = sp.rename_id
			children += 1
			n += 1
			continue
		}

		blurring := sp.blur_id != 0 && sp.blur_id == row_id
		out[n] = {
			info   = {id = row_id, role = ROLE_SELECTION_PANE_ROW},
			kind   = blurring ? .Label : .Button,
			text   = shown_name,
			bounds = {text_x, f32(i) * row_step, name_w, row_h},
		}
		// A hidden object's row is dimmed and says so to assistive technology.
		dim := hidden && !is_selected
		if blurring {
			chrome_add_label_style(w, row_id, {
				box       = .None,
				color     = is_selected ? t.selection_text : (dim ? t.text_muted : t.text),
				font_size = px,
				align     = .Left,
				valign    = .Middle,
			})
		} else {
			st := chrome_ghost_button_style(w, is_selected, px)
			st.align = .Left
			st.inset = 10
			st.corner_radius = 4
			if dim { st.text = t.text_muted }
			if sp.drag.moving && sp.drag.object == obj_id {
				st.fill = t.control_pressed
				st.border = t.border_strong
			}
			// The group row a drag would drop into.
			if sp.drag.moving && sp.drag.into == obj_id {
				st.fill = t.control_pressed
				st.border = t.accent
			}
			chrome_add_button_style(w, row_id, st)
		}
		chrome_add_a11y(w, {id = row_id, role = .Button, name = row_name})
		w.tooltips[SELECTION_PANE_ROW_TOOLTIP_BASE + i] = {id = row_id, text = row_name}
		st_rows.child_ids[children] = row_id
		children += 1
		n += 1
	}

	if initial_row_id == 0 {
		initial_row_id = st_rows.row_ids[0]
	}

	// Register scrollable list container (slot 1; slot 0 belongs to Help Shortcuts).
	c.scroll_containers[1] = {
		id           = sp.scroll_id,
		role         = ROLE_SELECTION_PANE_SCROLL,
		viewport     = list_rect,
		content_size = {list_rect.width, content_h},
		child_ids    = st_rows.child_ids[:children],
	}

	// Register vertical .Toolbar focus scope so Tab lands on the list as one
	// stop and Up/Down/Home/End move keyboard focus through its rows natively.
	if !dialog_open(w) {
		c.scopes[SELECTION_PANE_SCOPE_INDEX] = {
			id          = sp.list_scope_id,
			role        = ROLE_SELECTION_PANE_LIST,
			kind        = .Toolbar,
			axis        = .Vertical,
			members     = st_rows.row_ids[:count],
			initial     = initial_row_id,
			has_initial = true,
		}
	}

	// Drag-reorder insertion bar (drawn in canvas coordinates over the list).
	if sp.drag.moving && sp.drag.gap >= 0 && sp.drag.into == 0 {
		chrome_add_graphic(w, {id = sp.insertion_id, fill = t.accent})
		out[n] = {
			info   = {id = sp.insertion_id, role = ROLE_SELECTION_PANE_INSERTION},
			kind   = .Rectangle,
			bounds = sp.drag.marker,
		}
		n += 1
	}
	return n
}

// --- Names and visibility (#55) ---

// Decode a per-row control ID in its own view namespace.
selection_pane_control_object :: proc(w: ^Window, id, mask: dagda.Object_Id) -> (dagda.Object_Id, bool) {
	sp := &w.selection_pane
	if id == 0 || mask == 0 || !sp.open { return 0, false }
	obj := id ~ mask
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || !pane_object_ok(s, obj) { return 0, false }
	return obj, true
}

// The objects Ctrl+Shift+H acts on: the focused row while the pane has
// focus, else the selection (or the object whose text is being edited).
selection_pane_hide_targets :: proc(w: ^Window, out: []dagda.Object_Id) -> []dagda.Object_Id {
	if !w.selection_pane.open || w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None { return nil }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || len(out) == 0 { return nil }
	if selection_pane_has_focus(w) {
		if obj, ok := selection_pane_focused_row_object(w); ok {
			out[0] = obj
			return out[:1]
		}
	}
	n := 0
	for id in selected_objects(w) {
		if n < len(out) && pane_object_ok(s, id) { out[n] = id; n += 1 }
	}
	if n == 0 {
		if id := active_box(w); id != 0 && pane_object_ok(s, id) { out[0] = id; n = 1 }
	}
	return out[:n]
}

// selection_pane_set_hidden hides or shows ids in one undo step. Text being
// edited in an object that is hidden stops being edited.
selection_pane_set_hidden :: proc(w: ^Window, ids: []dagda.Object_Id, hidden: bool, actor: deck.Actor) -> bool {
	if len(ids) == 0 { return false }
	if !deck.set_hidden(w.doc, w.selected, ids, hidden, actor).changed { return false }
	if hidden && w.format.selection.active {
		editing := active_box(w)
		for id in ids { if id == editing { w.box.ending_edit = w.format.selection.id } }
	}
	return true
}

// Ctrl+Shift+H: hide the targets, or show them when every one is hidden.
selection_pane_toggle_hidden :: proc(w: ^Window, actor: deck.Actor) -> bool {
	buf: [deck.MAX_LAYERS]dagda.Object_Id
	ids := selection_pane_hide_targets(w, buf[:])
	if len(ids) == 0 { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	hide := false
	for id in ids { if !deck.object_hidden(s, id) { hide = true } }
	return selection_pane_set_hidden(w, ids, hide, actor)
}

selection_pane_can_toggle_hidden :: proc(w: ^Window) -> bool {
	buf: [1]dagda.Object_Id
	return len(selection_pane_hide_targets(w, buf[:])) > 0
}

// Show All / Hide All: whether any listed object would change.
selection_pane_can_set_all :: proc(w: ^Window, hidden: bool) -> bool {
	if !w.selection_pane.open || w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	for i in 0 ..< deck.layer_count(s) {
		id := deck.layer_id(s, i)
		if deck.layer_visible(s, id) && deck.object_hidden(s, id) != hidden { return true }
	}
	return false
}

selection_pane_set_all :: proc(w: ^Window, hidden: bool, actor: deck.Actor) -> bool {
	if !selection_pane_can_set_all(w, hidden) { return false }
	if !deck.set_all_hidden(w.doc, w.selected, hidden, actor).changed { return false }
	if hidden && w.format.selection.active {
		if snap, ok := field_snapshot(w, w.format.selection.id); ok && snap.object.role != deck.ROLE_NOTES {
			w.box.ending_edit = w.format.selection.id
		}
	}
	return true
}

// The row a rename starts from: the focused row in the pane, else the only
// selected object (or the object whose text is being edited).
selection_pane_rename_target :: proc(w: ^Window) -> dagda.Object_Id {
	if !w.selection_pane.open || !w.chrome.selection_pane_shown || w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None { return 0 }
	if obj, ok := selection_pane_focused_row_object(w); ok && selection_pane_has_focus(w) { return obj }
	return 0
}

// selection_pane_start_rename turns obj's row into a text field holding its
// name, all of it selected. Renaming is typing: a person's action.
selection_pane_start_rename :: proc(w: ^Window, obj: dagda.Object_Id) -> bool {
	sp := &w.selection_pane
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || obj == 0 || !pane_object_ok(s, obj) || sp.rename_id == 0 { return false }
	if sp.renaming != 0 && sp.renaming != obj { selection_pane_finish_rename(w, true) }
	if w.format.selection.active { w.box.ending_edit = w.format.selection.id }
	label: [SELECTION_PANE_LABEL_BYTES]u8
	name := object_display_name(s, obj, label[:], preview = false)
	sp.renaming, sp.rename_slide = obj, s.id
	sp.rename_len = copy(sp.rename_buf[:], name)
	sp.cursor = obj
	// The field exists from the next frame; the builder asks for its focus,
	// as a pointer handler cannot.
	sp.rename_focus, sp.rename_select = true, true
	window_sync(w)
	return true
}

// selection_pane_rename_draft takes the host's proposed text for the rename
// field. A line break or a name too long to store is refused.
selection_pane_rename_draft :: proc(w: ^Window, text: string) -> bool {
	sp := &w.selection_pane
	if sp.renaming == 0 || !utf8.valid_string(text) || strings.contains_any(text, "\r\n") || len(text) > len(sp.rename_buf) { return false }
	sp.rename_len = copy(sp.rename_buf[:], text)
	return true
}

// selection_pane_finish_rename ends a rename: keep stores the draft as the
// object's name in one undo step (an empty draft, or the default name of an
// unnamed object, stores nothing), and the row gets keyboard focus back.
selection_pane_finish_rename :: proc(w: ^Window, keep: bool) -> bool {
	sp := &w.selection_pane
	obj, slide := sp.renaming, sp.rename_slide
	if obj == 0 { return false }
	sp.renaming, sp.rename_slide, sp.rename_focus, sp.rename_select = 0, 0, false, false
	changed := false
	if keep {
		if s := deck.slide_by_id(w.doc, slide); s != nil && (deck.layer_index(s, obj) >= 0 || deck.is_group(s, obj)) {
			draft := strings.trim_space(string(sp.rename_buf[:sp.rename_len]))
			label: [SELECTION_PANE_LABEL_BYTES]u8
			stored := deck.object_name(s, obj) != ""
			default_name := stored ? "" : object_display_name(s, obj, label[:], preview = false)
			if draft != "" && draft != default_name {
				_, rev := deck.object_revision(w.doc, obj)
				changed = deck.set_object_name(w.doc, {obj, rev}, draft, PERSON).changed
			}
		}
	}
	sp.rename_len = 0
	// The row comes back on the next frame; until then the list scope stands
	// for it, and gives focus back to the row it last had: this one.
	if slide == w.selected && sp.open && !sdlhost.request_focus(obj ~ sp.mask) {
		_ = sdlhost.request_focus(sp.list_scope_id)
	}
	return changed || keep
}

// object_a11y_name is a canvas object's accessible name: its stored name,
// else fallback. With an empty fallback an unnamed object gets the
// Selection Pane's default name. The string lives in window storage.
object_a11y_name :: proc(w: ^Window, s: ^deck.Slide, id: dagda.Object_Id, fallback: string) -> string {
	sp := &w.selection_pane
	name := deck.object_name(s, id)
	if (name == "" && fallback != "") || sp.storage == nil || sp.a11y_names_used >= len(sp.storage.a11y_names) { return fallback }
	buf := sp.storage.a11y_names[sp.a11y_names_used][:]
	sp.a11y_names_used += 1
	return name != "" ? string(buf[:copy(buf, name)]) : object_display_name(s, id, buf, preview = false)
}

// Register the pane’s editable fields when the editor is showing them.
selection_pane_sync_fields :: proc(w: ^Window) {
	sp := &w.selection_pane
	if !sp.open || w.presenting || w.sorter.active || w.master_view.active || dialog_open(w) { return }
	w.editable[len(w.editable) - SELECTION_PANE_SEARCH_SLOT_FROM_END] = sp.search_id
	if sp.renaming == 0 || sp.rename_id == 0 { return }
	w.editable[len(w.editable) - SELECTION_PANE_RENAME_SLOT_FROM_END] = sp.rename_id
}

// selection_pane_rename_selected selects the whole name when the rename field
// first takes text focus, so typing replaces it. Called from the text
// selection observer, where Dagda accepts a text command.
selection_pane_rename_selected :: proc(w: ^Window, selection: sdlhost.Text_Selection) -> bool {
	sp := &w.selection_pane
	if !sp.rename_select || !selection.active || selection.id != sp.rename_id {
		return false
	}
	sp.rename_select = false
	return sp.rename_len > 0 && sdlhost.invoke_text_command(.Select_All)
}
