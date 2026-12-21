#+build windows
package atomic_write

import "core:os"

// inspect checks path by metadata only, refusing directories, devices and
// anything else that is not an ordinary file. Windows has no POSIX mode
// bits: the permissions are the ones core:os derives from the file's
// read-only attribute, so a read-only destination stays read-only.
inspect :: proc(path: string) -> (exists: bool, perm: os.Permissions, err: Error) {
	if path == "" {
		return false, {}, .Inspect_Failed
	}
	info, stat_err := os.stat(path, context.allocator)
	if stat_err != nil {
		if stat_err == os.General_Error.Not_Exist {
			return false, {}, .None
		}
		return false, {}, .Inspect_Failed
	}
	defer os.file_info_delete(info, context.allocator)
	if info.type != .Regular {
		return true, {}, .Not_A_File
	}
	return true, info.mode, .None
}
