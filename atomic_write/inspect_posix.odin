#+build !windows
package atomic_write

import "core:os"
import "core:strings"
import "core:sys/posix"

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
