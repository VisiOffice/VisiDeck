package main

import "core:math"
import "dagda:dagda"
import deck "../deck"

// Drawing turned and flipped objects (deck/transform.odin). Every view that
// draws slides gives a turned object's element a rotation in its
// Shape_Paths table, which its host borrows as App.rotations; Dagda turns
// the element about its centre, and hit-tests it turned too. A flip is
// drawn by the element itself: a preset's outline is mirrored (and turned)
// in its path, a picture's pixels are mirrored (picture_clip.odin), a line's
// flips are its line_ends, and a plain rectangle or ellipse looks the same
// mirrored. Text turns with its object and is never mirrored; a vertical
// flip turns it upside down.

// turn_element records that element id turns by deg degrees clockwise.
// Past the table's end it is drawn upright.
turn_element :: proc(p: ^Shape_Paths, id: dagda.Object_Id, deg: f64) {
	if p == nil || deg == 0 || p.rotations_used >= len(p.rotations) { return }
	p.rotations[p.rotations_used] = {id = id, angle_degrees = f32(deg)}
	p.rotations_used += 1
}

// turned_bounds places an element drawn for an object whose box is whole
// (canvas units), as the object's transform t places it: its centre goes
// where t takes it, and it turns by deg about that centre. A flip moves an
// off-centre element (a shape's text area) to the other side.
turned_bounds :: proc(p: ^Shape_Paths, id: dagda.Object_Id, t: deck.Object_Transform, whole, bounds: dagda.Rect, deg: f64) -> dagda.Rect {
	if !deck.transformed(t) { return bounds }
	out := bounds
	mx, my := f64(whole.x) + f64(whole.width) / 2, f64(whole.y) + f64(whole.height) / 2
	dx, dy := f64(bounds.x) + f64(bounds.width) / 2 - mx, f64(bounds.y) + f64(bounds.height) / 2 - my
	if t.flip_h { dx = -dx }
	if t.flip_v { dy = -dy }
	rad := deck.rotation_degrees(t) * math.PI / 180
	cs, sn := math.cos(rad), math.sin(rad)
	cx, cy := mx + dx * cs - dy * sn, my + dx * sn + dy * cs
	out.x, out.y = f32(cx - f64(bounds.width) / 2), f32(cy - f64(bounds.height) / 2)
	turn_element(p, id, deg)
	return out
}

// turn_shape places and turns a shape's own element. A preset's path is
// already turned (shape_path).
turn_shape :: proc(p: ^Shape_Paths, id: dagda.Object_Id, sh: deck.Shape, whole, bounds: dagda.Rect, kind: dagda.Element_Kind) -> dagda.Rect {
	if kind == .Path { return bounds }
	return turned_bounds(p, id, sh.transform, whole, bounds, deck.rotation_degrees(sh.transform))
}

// turn_text places and turns the text of an object.
turn_text :: proc(p: ^Shape_Paths, id: dagda.Object_Id, t: deck.Object_Transform, whole, bounds: dagda.Rect) -> dagda.Rect {
	return turned_bounds(p, id, t, whole, bounds, deck.text_rotation(t))
}

// picture_flip is the mirroring a picture's pixels take: bit 0 across,
// bit 1 up and down.
picture_flip :: proc(sh: deck.Shape) -> u8 {
	return (sh.transform.flip_h ? 1 : 0) | (sh.transform.flip_v ? 2 : 0)
}

// Arrange > Rotate's Rotate Right 90°, Rotate Left 90°, Flip Horizontally and Flip
// Vertically act on the selection, or the object being edited, as Lock
// does, in one undo step. A group turns or flips as a whole.

transform_op :: proc(command: Command) -> deck.Transform_Op {
	#partial switch command {
	case .Rotate_Left: return .Rotate_Left
	case .Flip_Horizontal: return .Flip_Horizontal
	case .Flip_Vertical: return .Flip_Vertical
	}
	return .Rotate_Right
}

transform_command_label :: proc(command: Command) -> string {
	#partial switch command {
	case .Rotate_Menu: return "Rotate"
	case .Rotate_Left: return "Rotate Left 90°"
	case .Flip_Horizontal: return "Flip Horizontally"
	case .Flip_Vertical: return "Flip Vertically"
	}
	return "Rotate Right 90°"
}

transform_command_available :: proc(w: ^Window, command: Command) -> bool {
	ids := lock_targets(w, PERSON)
	if w.file.prompt != .None || w.choosing != .None || w.sorter.active || w.presenting || len(ids) == 0 { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	for id in ids {
		f, ok := box_snapshot(w, id)
		if !ok || f.slide != w.selected || !deck.can_transform(w.doc, id) || object_locked(w, id) { return false }
	}
	return true
}

transform_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	if !transform_command_available(w, command) { return false }
	ids := lock_targets(w, actor)
	targets: [deck.MAX_LAYERS]dagda.Action_Target
	n := 0
	for id in ids {
		f, ok := box_snapshot(w, id)
		if !ok || n >= len(targets) { return false }
		targets[n] = deck.target_of(f)
		n += 1
	}
	return deck.transform_objects(w.doc, w.selected, targets[:n], transform_op(command), actor).changed
}
