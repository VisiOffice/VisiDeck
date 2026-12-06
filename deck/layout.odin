package deck

import "dagda:dagda"

SLIDE_WIDTH_EMU :: 12_192_000
SLIDE_HEIGHT_EMU :: 6_858_000

// Coordinates start at the top left. The editor's original sheet is
// 804 by 452.25, with equal horizontal and vertical scale.
Box_Rect :: struct {
	x, y, width, height: i32,
}

// (48, 60, 708, 80) in editor sheet pixels.
DEFAULT_TITLE_RECT :: Box_Rect{727_881, 909_851, 10_736_239, 1_213_134}
// (48, 156, 708, 256) in editor sheet pixels.
DEFAULT_BODY_RECT :: Box_Rect{727_881, 2_365_612, 10_736_239, 3_882_030}

valid_rect :: proc(rect: Box_Rect) -> bool {
	return rect.width > 0 && rect.height > 0 &&
	       rect.x < SLIDE_WIDTH_EMU && rect.y < SLIDE_HEIGHT_EMU &&
	       i64(rect.x) + i64(rect.width) > 0 && i64(rect.y) + i64(rect.height) > 0
}

check_box_rect :: proc(deck: ^Deck, box: dagda.Action_Target, rect: Box_Rect) -> Commit_Result {
	_, sh, _ := find_shape(deck, box.id)
	if sh != nil {
		err: Error
		if sh.revision != box.base_revision { err = .Stale_Revision }
		else if !valid_rect(rect) { err = .Invalid_Position }
		return {revision=sh.revision, err=err}
	}
	field, err := resolve(deck, box)
	if field == nil {
		return {err = err}
	}
	if err == .None && (field.info.role == ROLE_NOTES || !valid_rect(rect)) {
		err = .Invalid_Position
	}
	return {revision = field.revision, err = err}
}

set_box_rect :: proc(deck: ^Deck, box: dagda.Action_Target, rect: Box_Rect, actor: Actor) -> Commit_Result {
	check := check_box_rect(deck, box, rect)
	if check.err != .None {
		return check
	}
	if _, sh, i := find_shape(deck, box.id); sh != nil {
		next := sh^
		next.rect = rect
		return modify_shape(deck, box, next, i, actor)
	}
	_, field := field_by_id(deck, box.id)
	if field.rect == rect {
		return check
	}
	return commit_field(deck, field, nil, rect, true, actor)
}

// The editor is the reference layout. Keep the calculation in f64 until
// converting to canvas units so the origin and scale each round only once.
slide_bounds :: proc(rect: Box_Rect, sheet: dagda.Rect) -> dagda.Rect {
	sx := f64(sheet.width) / SLIDE_WIDTH_EMU
	sy := f64(sheet.height) / SLIDE_HEIGHT_EMU
	return {
		x = f32(f64(sheet.x) + f64(rect.x) * sx),
		y = f32(f64(sheet.y) + f64(rect.y) * sy),
		width = f32(f64(rect.width) * sx),
		height = f32(f64(rect.height) * sy),
	}
}

// Map the document box into a view. Each view retains its original text
// insets and line lengths at the default layout. Displacements scale with
// the sheet, and sizes scale in proportion to the stored box.
project_box :: proc(rect, initial: Box_Rect, sheet, initial_bounds: dagda.Rect) -> dagda.Rect {
	return {
		x = initial_bounds.x + f32(i64(rect.x) - i64(initial.x)) * sheet.width / SLIDE_WIDTH_EMU,
		y = initial_bounds.y + f32(i64(rect.y) - i64(initial.y)) * sheet.height / SLIDE_HEIGHT_EMU,
		width = initial_bounds.width * (f32(rect.width) / f32(initial.width)),
		height = initial_bounds.height * (f32(rect.height) / f32(initial.height)),
	}
}
