// Insert PNG and JPEG pictures from files and the clipboard.
package main

import "core:os"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

PICTURE_DROP_STAGGER_EMU :: i32(152_400)

// picture_fit_rect computes an aspect-ratio-preserving EMU rectangle for a
// valid PNG or JPEG payload. Centered inserts place it in the middle of the
// slide; drops centre it on (drop_x, drop_y) and clamp it inside the slide.
picture_fit_rect :: proc(bytes: []u8, centered: bool, drop_x, drop_y: i32, size := [2]i32{deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}) -> (deck.Box_Rect, bool) {
	w_px, h_px, ok := deck.picture_dimensions(bytes)
	if !ok || w_px <= 0 || h_px <= 0 {
		return {}, false
	}
	base := default_shape(.Picture).rect
	scale := min(f64(base.width) / f64(w_px), f64(base.height) / f64(h_px))
	rw := clamp(i32(f64(w_px) * scale), 1, size.x)
	rh := clamp(i32(f64(h_px) * scale), 1, size.y)
	rx, ry: i32
	if centered {
		rx = (size.x - rw) / 2
		ry = (size.y - rh) / 2
	} else {
		rx = clamp(drop_x - rw / 2, 0, size.x - rw)
		ry = clamp(drop_y - rh / 2, 0, size.y - rh)
	}
	return {x = rx, y = ry, width = rw, height = rh}, true
}

// insert_picture_bytes validates and inserts a PNG/JPEG payload onto slide in
// one undo step, reusing an existing asset when its SHA-256 hash matches.
// Returns true when the deck changed; on refusal sets a clear message and
// leaves the deck untouched.
insert_picture_bytes :: proc(
	w: ^Window,
	slide: deck.Slide_Id,
	bytes: []u8,
	centered: bool,
	drop_x, drop_y: i32,
	actor := PERSON,
) -> (changed: bool, reported: bool) {
	if len(bytes) > deck.MAX_PICTURE_BYTES {
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		file_set_message(w, "")
		return false, true
	}
	if !deck.picture_format_ok(bytes) {
		w.shapes.picture_too_large = false
		file_set_message(w, "Choose a PNG or JPEG picture.")
		return false, true
	}
	rect, dim_ok := picture_fit_rect(bytes, centered, drop_x, drop_y, deck.slide_size_of(w.doc))
	if !dim_ok {
		w.shapes.picture_too_large = false
		file_set_message(w, "Choose a PNG or JPEG picture.")
		return false, true
	}
	sh := default_shape(.Picture, w.doc.theme)
	sh.rect = rect
	if !shape_insert(w, slide, sh, actor, bytes) {
		w.shapes.picture_too_large = false
		file_set_message(w, "Could not insert the picture on its slide.")
		return false, true
	}
	w.shapes.picture_too_large = false
	file_set_message(w, "")
	return true, true
}

read_picture_file :: proc(w: ^Window, path: string) -> (bytes: []u8, ok: bool) {
	f, err := os.open(path)
	if err != nil {
		w.shapes.picture_too_large = false
		file_set_message(w, "Could not read the picture.")
		return nil, false
	}
	defer os.close(f)
	size, size_err := os.file_size(f)
	if size_err != nil || size < 0 {
		w.shapes.picture_too_large = false
		file_set_message(w, "Could not read the picture.")
		return nil, false
	}
	if size > deck.MAX_PICTURE_BYTES {
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		file_set_message(w, "")
		return nil, false
	}
	data := make([]u8, int(size))
	if n, read_err := os.read_at(f, data, 0); n != len(data) || read_err != nil {
		delete(data)
		w.shapes.picture_too_large = false
		file_set_message(w, "Could not read the picture.")
		return nil, false
	}
	return data, true
}

// insert_picture_file reads a file from disk, refusing unreadable, oversized
// (> MAX_PICTURE_BYTES) or non-PNG/JPEG files without changing the deck.
insert_picture_file :: proc(
	w: ^Window,
	slide: deck.Slide_Id,
	path: string,
	centered: bool,
	drop_x, drop_y: i32,
	actor := PERSON,
) -> (changed: bool, reported: bool) {
	bytes, ok := read_picture_file(w, path)
	if !ok {
		return false, true
	}
	defer delete(bytes)
	return insert_picture_bytes(w, slide, bytes, centered, drop_x, drop_y, actor)
}

// replace_picture_bytes validates and replaces an existing picture in place
// as one undo step, keeping its frame (aspect-fitted) and layer order.
replace_picture_bytes :: proc(
	w: ^Window,
	target_id: dagda.Object_Id,
	bytes: []u8,
	actor := PERSON,
) -> (changed: bool, reported: bool) {
	if len(bytes) > deck.MAX_PICTURE_BYTES {
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		file_set_message(w, "")
		return false, true
	}
	if !deck.picture_format_ok(bytes) {
		w.shapes.picture_too_large = false
		file_set_message(w, "Choose a PNG or JPEG picture.")
		return false, true
	}
	s, sh, _ := deck.find_shape(w.doc, target_id)
	if s == nil || sh == nil || sh.kind != .Picture {
		w.shapes.picture_too_large = false
		file_set_message(w, "Could not replace the picture.")
		return false, true
	}
	res := deck.replace_picture(w.doc, {id = target_id, base_revision = sh.revision}, bytes, actor)
	if res.err == .Picture_Too_Large {
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		file_set_message(w, "")
		return false, true
	}
	if res.err == .Invalid_Position {
		w.shapes.picture_too_large = false
		file_set_message(w, "Choose a PNG or JPEG picture.")
		return false, true
	}
	if res.err != .None {
		w.shapes.picture_too_large = false
		file_set_message(w, "Could not replace the picture.")
		return false, true
	}
	w.shapes.picture_too_large = false
	file_set_message(w, "")
	if s.id == w.selected && (actor == PERSON || w.box.multi.count <= 1) {
		w.thumbs.navigating = false
		select_frame(w, target_id)
	}
	return res.changed, true
}

// replace_picture_file reads a replacement PNG/JPEG from disk and updates the
// target picture in place in one undo step.
replace_picture_file :: proc(
	w: ^Window,
	target_id: dagda.Object_Id,
	path: string,
	actor := PERSON,
) -> (changed: bool, reported: bool) {
	bytes, ok := read_picture_file(w, path)
	if !ok {
		return false, true
	}
	defer delete(bytes)
	return replace_picture_bytes(w, target_id, bytes, actor)
}

// save_picture_file writes the picture's stored bytes verbatim to path
// (adding the matching extension when needed) without re-encoding or editing
// the deck.
save_picture_file :: proc(w: ^Window, target_id: dagda.Object_Id, path: string) -> Save_Error {
	_, sh, _ := deck.find_shape(w.doc, target_id)
	if sh == nil || sh.kind != .Picture {
		file_set_message(w, "Could not save the picture.")
		return .Write_Failed
	}
	pic := deck.picture_by_hash(w.doc, sh.image)
	if pic == nil || len(pic.bytes) == 0 {
		file_set_message(w, "Could not save the picture.")
		return .Write_Failed
	}
	ext := deck.picture_extension(pic.bytes)
	if ext == "" {
		file_set_message(w, "Could not save the picture.")
		return .Invalid_Picture
	}
	dest := save_picture_destination(path, ext)
	exists, perm, inspect_err := save_inspect(dest)
	if inspect_err != .None {
		file_set_message(w, save_error_message(inspect_err))
		return inspect_err
	}
	err := save_atomic_bytes(dest, pic.bytes, exists, perm)
	if err != .None {
		file_set_message(w, save_error_message(err))
		return err
	}
	file_set_message(w, "")
	return .None
}

// Dagda routes the Paste shortcut here when a text editor did not consume it.
clipboard_picture_type :: proc(w: ^Window, ignore_text_focus := false) -> string {
	if w.presenting || dialog_open(w) || w.choosing != .None || w.selected == 0 ||
	   (!ignore_text_focus && sdlhost.current_text_command_state().has_field) {
		return ""
	}
	for mime in ([2]string{sdlhost.MIME_IMAGE_PNG, sdlhost.MIME_IMAGE_JPEG}) {
		if sdlhost.has_clipboard_data(mime) { return mime }
	}
	return ""
}

paste_clipboard_picture :: proc(w: ^Window, actor: deck.Actor, ignore_text_focus := false) -> bool {
	mime := clipboard_picture_type(w, ignore_text_focus)
	if mime == "" { return false }
	bytes, ok := sdlhost.clipboard_data(mime)
	if !ok {
		file_set_message(w, "Could not read the clipboard picture.")
		return true
	}
	defer delete(bytes)
	return picture_paste_bytes(w, bytes, actor)
}

window_paste :: proc(data: rawptr) -> bool {
	w := (^Window)(data)
	if slide_command_available(w, w.selected, .Paste) { return paste_slide_after(w, w.selected, .Local) }
	if !w.sorter.active && object_clipboard_has_data(w) { return paste_selection(w) }
	return paste_clipboard_picture(w, PERSON)
}

// picture_paste_bytes inserts a PNG/JPEG image payload centred on the active
// slide (normal view or slide sorter) in one undo step.
picture_paste_bytes :: proc(w: ^Window, bytes: []u8, actor := PERSON) -> bool {
	if w.presenting || dialog_open(w) || w.choosing != .None || w.selected == 0 {
		return false
	}
	_, reported := insert_picture_bytes(w, w.selected, bytes, true, 0, 0, actor)
	return reported
}

// drop_thumbnail_slide finds a visible outline or sorter thumbnail slide under
// ev.target_id or ev.point.
drop_thumbnail_slide :: proc(w: ^Window, ev: sdlhost.File_Drop_Event) -> (deck.Slide_Id, bool) {
	order, count := deck.slide_order(w.doc)
	_, first, end := outline_page(w)
	if ev.has_target {
		if s, f := deck.field_by_id(w.doc, ev.target_id); f != nil && f == deck.title_field(s) {
			return s.id, true
		}
		unmasked := ev.target_id ~ w.thumbs.mask
		if s, f := deck.field_by_id(w.doc, unmasked); f != nil && f == &s.notes {
			return s.id, true
		}
		if s := deck.slide_by_id(w.doc, deck.Slide_Id(unmasked)); s != nil {
			return s.id, true
		}
	}
	page_count := end - first
	for id, slot in order[first:end] {
		r: dagda.Rect
		if w.sorter.active {
			r = sorter_tile(w, slot)
		} else {
			if !w.chrome.rail_shown { break }
			r = thumbnail_bounds(w, slot, page_count, count)
		}
		hit := dagda.Rect{x = r.x - 48, y = r.y, width = r.width + 48, height = r.height}
		if dagda.contains(hit, ev.point) {
			return id, true
		}
	}
	return 0, false
}

// picture_drop_target maps a file-drop event to the destination slide and
// placement (drop point on the editor slide sheet, or centred on a thumbnail
// or in the Slide Sorter).
picture_drop_target :: proc(w: ^Window, ev: sdlhost.File_Drop_Event) -> (slide: deck.Slide_Id, centered: bool, drop_x, drop_y: i32, ok: bool) {
	if !ev.in_canvas || w.presenting || dialog_open(w) || w.choosing != .None {
		return 0, false, 0, 0, false
	}
	if w.sorter.active {
		if target, hit := drop_thumbnail_slide(w, ev); hit {
			return target, true, 0, 0, true
		}
		if w.selected != 0 {
			return w.selected, true, 0, 0, true
		}
		return 0, false, 0, 0, false
	}
	if target, hit := drop_thumbnail_slide(w, ev); hit {
		return target, true, 0, 0, true
	}
	sheet := editor_slide_bounds(w)
	if dagda.contains(sheet, ev.point) && w.selected != 0 {
		sw, sh_h := deck.slide_dimensions(w.doc)
		ex := i32(f64(ev.point.x - sheet.x) * f64(sw) / f64(sheet.width))
		ey := i32(f64(ev.point.y - sheet.y) * f64(sh_h) / f64(sheet.height))
		return w.selected, false, ex, ey, true
	}
	return 0, false, 0, 0, false
}

// window_file_drop handles Dagda sdlhost.App.on_file_drop events.
window_file_drop :: proc(user_data: rawptr, ev: sdlhost.File_Drop_Event) -> bool {
	w := (^Window)(user_data)
	if len(ev.paths) == 0 {
		return false
	}
	slide, centered, drop_x, drop_y, ok := picture_drop_target(w, ev)
	if !ok {
		return false
	}
	rebuild := false
	inserted := 0
	for path in ev.paths {
		offset := i32(inserted) * PICTURE_DROP_STAGGER_EMU
		ch, rep := insert_picture_file(w, slide, path, centered, drop_x + offset, drop_y + offset, PERSON)
		if ch {
			inserted += 1
		}
		if rep {
			rebuild = true
		}
	}
	return rebuild
}
