#+build windows
package main

import "core:os"
import "core:path/filepath"
import win32 "core:sys/windows"

// What recovery_action compares to tell that the offered copy is still the
// file that was read when the prompt opened.
Recovery_File_Id :: struct {
	volume:     u32,
	index:      u64,
	size:       u64,
	last_write: u64,
}

// Recovery copies live in %LOCALAPPDATA%\visideck\recovery, beside the
// settings (core:os puts the config folder in %LOCALAPPDATA% too). They
// belong to this machine, so they stay out of the roaming profile.
recovery_directory :: proc() -> string {
	base, err := os.user_state_dir(context.allocator)
	defer delete(base)
	if err != nil || base == "" {
		return ""
	}
	return filepath.join({base, "visideck", "recovery"}) or_else ""
}

recovery_alive :: proc(pid: i32) -> bool {
	if pid <= 0 {
		return false
	}
	h := win32.OpenProcess(win32.PROCESS_QUERY_LIMITED_INFORMATION, false, win32.DWORD(pid))
	if h == nil {
		// No such process. Any other failure (access denied) means a
		// process holds the ID, so treat it as alive.
		return win32.GetLastError() != win32.ERROR_INVALID_PARAMETER
	}
	defer win32.CloseHandle(h)
	STILL_ACTIVE :: 259
	code: win32.DWORD
	if !win32.GetExitCodeProcess(h, &code) {
		return true
	}
	return code == STILL_ACTIVE
}

// recovery_open_locked opens path for reading and writing while sharing
// only read and delete access. A second process asking for the same access
// gets a sharing violation, which is the exclusive lock the POSIX build
// takes with flock. Sharing delete lets this process remove the copy while
// it still holds it, as unlink does on Linux.
recovery_open_locked :: proc(path: string) -> ^os.File {
	wpath := win32.utf8_to_wstring(path, context.temp_allocator)
	h := win32.CreateFileW(wpath, win32.GENERIC_READ | win32.GENERIC_WRITE,
		win32.FILE_SHARE_READ | win32.FILE_SHARE_DELETE, nil, win32.OPEN_EXISTING,
		win32.FILE_ATTRIBUTE_NORMAL, nil)
	if h == win32.INVALID_HANDLE_VALUE {
		return nil
	}
	f := os.new_file(uintptr(h), path)
	if f == nil {
		win32.CloseHandle(h)
	}
	return f
}

@(private = "file")
recovery_id_of_handle :: proc(h: win32.HANDLE) -> (id: Recovery_File_Id, ok: bool) {
	info: win32.BY_HANDLE_FILE_INFORMATION
	if !win32.GetFileInformationByHandle(h, &info) {
		return {}, false
	}
	id.volume = info.dwVolumeSerialNumber
	id.index = u64(info.nFileIndexHigh) << 32 | u64(info.nFileIndexLow)
	id.size = u64(info.nFileSizeHigh) << 32 | u64(info.nFileSizeLow)
	id.last_write = u64(info.ftLastWriteTime.dwHighDateTime) << 32 | u64(info.ftLastWriteTime.dwLowDateTime)
	return id, true
}

recovery_file_id :: proc(f: ^os.File) -> (id: Recovery_File_Id, ok: bool) {
	return recovery_id_of_handle(win32.HANDLE(os.fd(f)))
}

// recovery_path_is says whether path still names the file id was taken
// from, unchanged: not replaced, renamed over, or modified since. A link
// is examined itself, not followed, as lstat does.
recovery_path_is :: proc(path: string, id: Recovery_File_Id) -> bool {
	wpath := win32.utf8_to_wstring(path, context.temp_allocator)
	h := win32.CreateFileW(wpath, 0, win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE | win32.FILE_SHARE_DELETE,
		nil, win32.OPEN_EXISTING, win32.FILE_FLAG_BACKUP_SEMANTICS | win32.FILE_FLAG_OPEN_REPARSE_POINT, nil)
	if h == win32.INVALID_HANDLE_VALUE {
		return false
	}
	defer win32.CloseHandle(h)
	now, ok := recovery_id_of_handle(h)
	return ok && now == id
}
