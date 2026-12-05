package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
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

// save_inspect looks at what is at path without opening it. It asks
// the file system for the entry's metadata and nothing else, so it
// returns at once whatever is there: opening a named pipe that has no
// writer would wait for one, for ever.
//
// A destination that is not there is fine (exists = false). One that
// is an ordinary file is fine, and its permission bits come back. A
// link is followed to what it names. Anything else is refused:
// Not_A_File for a pipe, a directory, a device or a socket, and
// Inspect_Failed if the file system would not say.
save_inspect :: proc(path: string) -> (exists: bool, perm: os.Permissions, err: Save_Error) {
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK {
		if posix.errno() == .ENOENT {
			return false, {}, .None
		}
		return false, {}, .Inspect_Failed
	}
	if !posix.S_ISREG(st.st_mode) {
		return true, {}, .Not_A_File
	}
	bits := u32(transmute(posix._mode_t)st.st_mode) & 0o777
	return true, transmute(os.Permissions)bits, .None
}

// save_document writes the deck to path using the document codec.
//
//  1. The destination is inspected, by metadata only (save_inspect).
//     It must be an ordinary file or not be there. Anything else stops
//     the save before a file is created.
//  2. The whole document is encoded in memory.
//  3. A new temporary file is created beside path, exclusively and
//     readable by the owner alone (save_create_temp).
//  4. The document is written in full.
//  5. If the destination existed, its permission bits are applied to
//     the open temporary file, so the result has them whatever the
//     umask. If it did not, the new document stays private to the
//     owner.
//  6. The file is flushed to disk and closed, and both are checked.
//  7. The temporary file is renamed over path, which replaces the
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
	exists, perm, inspect_err := save_inspect(path)
	if inspect_err != .None {
		return inspect_err
	}

	data, encode_err := deck.save(doc)
	if encode_err != .None {
		return .Encode_Failed
	}
	defer delete(data)
	return save_atomic_bytes(path, data, exists, perm)
}

save_atomic_bytes :: proc(path: string, data: []u8, set_mode: bool, perm: os.Permissions) -> Save_Error {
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
	if failed == .None && set_mode && os.fchmod(file, perm) != nil {
		failed = .Write_Failed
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
