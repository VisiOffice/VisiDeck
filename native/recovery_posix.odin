#+build !windows
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

// What recovery_action compares to tell that the offered copy is still the
// file that was read when the prompt opened.
Recovery_File_Id :: posix.stat_t

recovery_directory :: proc() -> string {
	base, _ := os.lookup_env("XDG_STATE_HOME", context.allocator)
	defer delete(base)
	if filepath.is_abs(base) {
		return fmt.aprintf("%s/visideck/recovery", base)
	}
	home, err := os.user_home_dir(context.allocator)
	defer delete(home)
	if err != nil || home == "" {
		return ""
	}
	return fmt.aprintf("%s/.local/state/visideck/recovery", home)
}

recovery_alive :: proc(pid: i32) -> bool {
	return pid > 0 && (posix.kill(posix.pid_t(pid), posix.Signal(0)) == .OK || posix.errno() != .ESRCH)
}

// recovery_open_locked opens path and takes an exclusive lock on it, or
// returns nil when it cannot be opened or another process holds the lock.
recovery_open_locked :: proc(path: string) -> ^os.File {
	f := os.open(path) or_else nil
	if f == nil {
		return nil
	}
	if linux.flock(linux.Fd(os.fd(f)), {.EX, .NB}) != nil {
		os.close(f)
		return nil
	}
	return f
}

recovery_file_id :: proc(f: ^os.File) -> (id: Recovery_File_Id, ok: bool) {
	ok = posix.fstat(posix.FD(os.fd(f)), &id) == .OK
	return
}

// recovery_path_is says whether path still names the file id was taken
// from, unchanged: not replaced, renamed over, or modified since.
recovery_path_is :: proc(path: string, id: Recovery_File_Id) -> bool {
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	now: posix.stat_t
	return posix.lstat(cpath, &now) == .OK && now.st_dev == id.st_dev &&
	       now.st_ino == id.st_ino && now.st_ctim == id.st_ctim && now.st_size == id.st_size
}
