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

// What the temporary file is created with: the owner alone can read
// or write it. Document bytes are only ever written to a file nobody
// else can open, whatever the umask and whatever the destination
// allows. The destination's own bits are applied once the bytes are in.
SAVE_TEMP_PERMISSIONS :: os.Permissions{.Read_User, .Write_User}

// save_create_temp creates the temporary file for a save of path,
// empty, exclusively, with SAVE_TEMP_PERMISSIONS. A name that exists
// is left alone, whatever holds it, and the next is tried. The caller
// owns the file and the name, and removes the file if the save does
// not complete.
save_create_temp :: proc(path: string) -> (file: ^os.File, name: string, ok: bool) {
	for attempt in 0 ..< SAVE_TEMP_ATTEMPTS {
		candidate := save_temp_name(path, attempt)
		created, open_err := os.open(candidate, {.Write, .Create, .Excl}, SAVE_TEMP_PERMISSIONS)
		if open_err == nil {
			return created, candidate, true
		}
		delete(candidate)
		if open_err != os.General_Error.Exist {
			break
		}
	}
	return nil, "", false
}

// save_document writes the deck to path as a version 1 document.
//
//  1. The whole document is encoded in memory.
//  2. A new temporary file is created beside path, exclusively and
//     readable by the owner alone (save_create_temp).
//  3. The document is written in full.
//  4. The destination is looked at. If it exists, its permission bits
//     are applied to the open temporary file, so the result has them
//     whatever the umask. If it does not exist, which means it was
//     removed since it was opened, the new document stays private to
//     the owner. Any other answer stops the save.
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

	file, temp, created := save_create_temp(path)
	if !created {
		return .Create_Failed
	}
	defer delete(temp)
	// From here the temporary file is ours to remove.

	failed := Save_Error.None
	written := 0
	for failed == .None && written < len(data) {
		n, write_err := os.write(file, data[written:])
		written += n
		if write_err != nil || n <= 0 {
			failed = .Write_Failed
		}
	}
	if failed == .None {
		info, stat_err := os.stat(path, context.allocator)
		switch {
		case stat_err == nil:
			if os.fchmod(file, info.mode) != nil {
				failed = .Write_Failed
			}
			os.file_info_delete(info, context.allocator)
		case stat_err == os.General_Error.Not_Exist:
			// Nothing to copy: the file keeps SAVE_TEMP_PERMISSIONS.
		case:
			failed = .Inspect_Failed
		}
	}
	if failed == .None && os.sync(file) != nil {
		failed = .Write_Failed
	}
	// Closed whatever happened, and a failed close is a failed save.
	if os.close(file) != nil && failed == .None {
		failed = .Write_Failed
	}
	if failed != .None {
		os.remove(temp)
		return failed
	}
	if os.rename(temp, path) != nil {
		os.remove(temp)
		return .Replace_Failed
	}
	return .None
}
