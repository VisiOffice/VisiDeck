package main

import "core:fmt"
import "core:os"
import deck "../deck"

// save_document writes the deck to path as a version 1 document.
//
// The whole document is encoded first, written to a temporary file in
// the same directory, flushed to disk, and only then moved over path
// with a rename, which replaces the destination in one step. A reader
// of path sees the old document or the new one, never part of either.
// On any failure the temporary file is removed and path is left as it
// was. The deck is only read.
//
// The temporary file is in the destination's directory because a
// rename is only atomic within one file system. Its name carries the
// process ID, so two windows saving the same document do not write
// into each other's file.
save_document :: proc(doc: ^deck.Deck, path: string) -> Save_Error {
	data, encode_err := deck.save(doc)
	if encode_err != .None {
		return .Encode_Failed
	}
	defer delete(data)

	dir, name := os.split_path(path)
	temp := fmt.aprintf("%s%s.%s.%d.tmp", dir, dir == "" ? "" : "/", name, os.get_pid())
	defer delete(temp)

	// Keep the permissions the document already has.
	perm := os.Permissions_Read_All + {.Write_User}
	if info, stat_err := os.stat(path, context.allocator); stat_err == nil {
		perm = info.mode
		os.file_info_delete(info, context.allocator)
	}

	file, open_err := os.open(temp, {.Write, .Create, .Trunc}, perm)
	if open_err != nil {
		return .Create_Failed
	}
	written := 0
	write_err: os.Error
	for written < len(data) && write_err == nil {
		n: int
		n, write_err = os.write(file, data[written:])
		written += n
		if n == 0 && write_err == nil {
			break
		}
	}
	sync_err := os.sync(file)
	close_err := os.close(file)
	if write_err != nil || written != len(data) || sync_err != nil || close_err != nil {
		os.remove(temp)
		return .Write_Failed
	}
	if os.rename(temp, path) != nil {
		os.remove(temp)
		return .Replace_Failed
	}
	return .None
}
