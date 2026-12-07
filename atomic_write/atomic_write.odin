// Atomic file writing: inspect destination metadata without opening it,
// write to an exclusive owner-only temporary file beside the destination,
// preserve existing permission bits, flush and close, and rename into place.
package atomic_write

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// How many temporary names an atomic write tries before giving up. Each is
// created exclusively, so a name something else already holds is skipped,
// never opened.
TEMP_ATTEMPTS :: 16

// Temporary files are created readable and writable by the owner alone.
// Existing destination permission bits are applied once the bytes are written.
TEMP_PERMISSIONS :: os.Permissions{.Read_User, .Write_User}

Error :: enum {
	None,
	// The destination could not be inspected by stat.
	Inspect_Failed,
	// The destination exists and is not an ordinary file (pipe, directory, device, etc.).
	Not_A_File,
	// A temporary file beside the destination could not be created.
	Create_Failed,
	// Writing, chmod, fsync, or closing the temporary file failed.
	Write_Failed,
	// Renaming the temporary file over the destination failed.
	Replace_Failed,
}

// temp_name builds the hidden temporary filename tried on attempt beside path,
// carrying the process ID so two windows writing the same path do not collide.
temp_name :: proc(path: string, attempt: int, allocator := context.allocator) -> string {
	dir, name := os.split_path(path)
	return fmt.aprintf("%s%s.%s.%d.%d.tmp", dir, dir == "" ? "" : "/", name, os.get_pid(), attempt, allocator = allocator)
}

// create_temp creates an empty temporary file beside path, exclusively and
// owner-only. The caller owns the file and name and removes it on failure.
create_temp :: proc(path: string) -> (file: ^os.File, name: string, ok: bool) {
	for attempt in 0 ..< TEMP_ATTEMPTS {
		candidate := temp_name(path, attempt)
		created, open_err := os.open(candidate, {.Write, .Create, .Excl}, TEMP_PERMISSIONS)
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

// inspect checks path by metadata only (stat), refusing pipes, directories,
// devices and sockets without ever opening them.
inspect :: proc(path: string) -> (exists: bool, perm: os.Permissions, err: Error) {
	if path == "" {
		return false, {}, .Inspect_Failed
	}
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

// write_bytes writes data to an exclusive temporary file beside path, applies
// perm when set_mode is true, syncs and closes it, and renames it over path.
// On any failure before rename, path is untouched and the temporary file is removed.
write_bytes :: proc(path: string, data: []u8, set_mode: bool, perm: os.Permissions) -> Error {
	temp, err := stage_bytes(path, data, set_mode, perm)
	if err != .None { return err }
	defer delete(temp)
	if os.rename(temp, path) != nil {
		os.remove(temp)
		return .Replace_Failed
	}
	return .None
}

// Write and sync a sibling temporary file without publishing it. The caller
// owns the returned name and must rename or remove the file.
stage_bytes :: proc(path: string, data: []u8, set_mode: bool, perm: os.Permissions) -> (string, Error) {
	file, temp, created := create_temp(path)
	if !created {
		return "", .Create_Failed
	}

	failed := Error.None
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
	// Closed whatever happened, and a failed close is a failed write.
	if os.close(file) != nil && failed == .None {
		failed = .Write_Failed
	}
	if failed != .None {
		_ = os.remove(temp)
		delete(temp)
		return "", failed
	}
	return temp, .None
}
