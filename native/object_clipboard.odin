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

copy_selection :: proc(w: ^Window) -> bool {
	data, err := deck.copy_objects(w.doc, w.selected, selected_objects(w))
	if err != .None { return false }
	p := new(Clipboard_Objects)
	p^ = {data, context.allocator}
	types := [1]cstring{OBJECT_MIME}
	if !sdl.SetClipboardData(object_clipboard_read, object_clipboard_cleanup, p, raw_data(types[:]), 1) {
		object_clipboard_cleanup(p)
		return false
	}
	return true
}

paste_selection :: proc(w: ^Window) -> bool {
	size: uint
	data := sdl.GetClipboardData(OBJECT_MIME, &size)
	if data == nil { return false }
	defer sdl.free(data)
	ids: [deck.MAX_LAYERS]dagda.Object_Id
	n, err := deck.paste_objects(w.doc, w.selected, mem.ptr_to_bytes((^u8)(data), int(size)), PERSON, ids[:])
	if err != .None { return false }
	select_frame(w, ids[0], true)
	w.box.multi.count = n
	copy(w.box.multi.ids[:], ids[: n])
	return true
}
