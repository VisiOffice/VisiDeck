package main

import "core:fmt"
import "core:os"
import deck "../deck"

// How many temporary names a save tries before giving up. Each is
// created exclusively, so a name something else already holds is
// skipped, never opened.
SAVE_TEMP_ATTEMPTS :: 16

// save_temp_name is the temporary file a save of path tries on the
// given attempt: beside path, hidden, and carrying the process ID so
// two windows saving the same document do not want the same name.
save_temp_name :: proc(path: string, attempt: int, allocator := context.allocator) -> string {
	dir, name := os.split_path(path)
	return fmt.aprintf("%s%s.%s.%d.%d.tmp", dir, dir == "" ? "" : "/", name, os.get_pid(), attempt, allocator = allocator)
}

// save_document writes the deck to path as a version 1 document.
//
//  1. The whole document is encoded in memory.
//  2. A new temporary file is created beside path, exclusively: if
//     the name exists, whatever holds it is left alone and the next
//     name is tried.
//  3. The document is written in full.
//  4. The destination's permission bits are applied to the open
//     temporary file, so the result has them whatever the umask. A
//     document that does not exist yet gets what the umask allows.
//  5. The file is flushed to disk and closed, and both are checked.
//  6. The temporary file is renamed over path, which replaces the
//     destination in one step.
//
// A reader of path sees the old document or the new one, never part
// of either. A failure at any step before the rename leaves path
// exactly as it was, and removes the temporary file this call
// created and nothing else. The deck is only read.
//
// The temporary file is in the destination's directory because a
// rename is only atomic within one file system.
save_document :: proc(doc: ^deck.Deck, path: string) -> Save_Error {
	data, encode_err := deck.save(doc)
	if encode_err != .None {
		return .Encode_Failed
	}
	defer delete(data)

	file: ^os.File
	temp: string
	for attempt in 0 ..< SAVE_TEMP_ATTEMPTS {
		name := save_temp_name(path, attempt)
		created, open_err := os.open(name, {.Write, .Create, .Excl}, os.Permissions_Read_All + {.Write_User})
		if open_err == nil {
			file, temp = created, name
			break
		}
		delete(name)
		if open_err != os.General_Error.Exist {
			return .Create_Failed
		}
	}
	if file == nil {
		return .Create_Failed
	}
	defer delete(temp)
	// From here the temporary file is ours to remove.

	ok := true
	written := 0
	for ok && written < len(data) {
		n, write_err := os.write(file, data[written:])
		written += n
		ok = write_err == nil && n > 0
	}
	if ok {
		if info, stat_err := os.stat(path, context.allocator); stat_err == nil {
			ok = os.fchmod(file, info.mode) == nil
			os.file_info_delete(info, context.allocator)
		}
	}
	ok = ok && os.sync(file) == nil
	// Closed whatever happened, and a failed close is a failed save.
	ok = os.close(file) == nil && ok
	if !ok {
		os.remove(temp)
		return .Write_Failed
	}
	if os.rename(temp, path) != nil {
		os.remove(temp)
		return .Replace_Failed
	}
	return .None
}
