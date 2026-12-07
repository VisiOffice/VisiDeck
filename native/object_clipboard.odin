package main

import "core:mem"
import "base:runtime"
import "dagda:dagda"
import sdl "vendor:sdl3"
import deck "../deck"

OBJECT_MIME :: "application/x-visideck-objects"
Clipboard_Objects :: struct { data: []u8, allocator: mem.Allocator }

object_clipboard_read :: proc "c" (userdata: rawptr, mime: cstring, size: ^uint) -> rawptr {
	p := (^Clipboard_Objects)(userdata)
	if string(mime) != OBJECT_MIME { return nil }
	size^ = uint(len(p.data))
	return raw_data(p.data)
}
object_clipboard_cleanup :: proc "c" (userdata: rawptr) {
	context = runtime.default_context()
	p := (^Clipboard_Objects)(userdata)
	delete(p.data, p.allocator)
	free(p, p.allocator)
}

object_clipboard_has_data :: proc(w: ^Window) -> bool {
	if buf, ok := w.test_object_clipboard.?; ok { return len(buf) > 0 }
	return sdl.HasClipboardData(OBJECT_MIME)
}

copy_object_ids :: proc(w: ^Window, ids: []dagda.Object_Id) -> bool {
	data, err := deck.copy_objects(w.doc, w.selected, ids)
	if err != .None { return false }
	if prev, ok := w.test_object_clipboard.?; ok {
		delete(prev)
		w.test_object_clipboard = data
		return true
	}
	p := new(Clipboard_Objects)
	p^ = {data, context.allocator}
	types := [1]cstring{OBJECT_MIME}
	if !sdl.SetClipboardData(object_clipboard_read, object_clipboard_cleanup, p, raw_data(types[:]), 1) {
		object_clipboard_cleanup(p)
		return false
	}
	return true
}

copy_selection :: proc(w: ^Window) -> bool {
	return copy_object_ids(w, selected_objects(w))
}

paste_selection :: proc(w: ^Window, actor := PERSON) -> bool {
	payload: []u8
	sdl_data: rawptr
	if buf, ok := w.test_object_clipboard.?; ok {
		if len(buf) == 0 { return false }
		payload = buf
	} else {
		size: uint
		sdl_data = sdl.GetClipboardData(OBJECT_MIME, &size)
		if sdl_data == nil { return false }
		payload = mem.ptr_to_bytes((^u8)(sdl_data), int(size))
	}
	defer if sdl_data != nil { sdl.free(sdl_data) }
	ids: [deck.MAX_LAYERS]dagda.Object_Id
	n, err := deck.paste_objects(w.doc, w.selected, payload, actor, ids[:])
	if err != .None { return false }
	select_frame(w, ids[0], true)
	w.box.multi.count = n
	copy(w.box.multi.ids[:], ids[: n])
	return true
}
