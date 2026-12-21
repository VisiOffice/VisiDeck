#+build windows
package main

import "base:runtime"
import "core:io"
import "core:os"
import win32 "core:sys/windows"

// vdeck's Windows side, the counterpart of vdeck_posix.odin: the time
// limit, and reading and writing through core:os files.

@(private = "file")
vdeck_timeout_buf: [96]u8

@(private = "file")
vdeck_timeout_line: string

@(private = "file")
vdeck_timeout_ms: win32.DWORD

// The time limit is a thread that sleeps for the whole limit and then ends
// the process, as SIGALRM does on POSIX. It is a bare system thread, so it
// allocates nothing and is never counted against --max-memory.
@(private = "file")
vdeck_timer_thread :: proc "system" (_: rawptr) -> win32.DWORD {
	win32.Sleep(vdeck_timeout_ms)
	vdeck_exit_limit(vdeck_timeout_line)
}

vdeck_start_timer :: proc(seconds: int) {
	vdeck_timeout_line = vdeck_timeout_message(vdeck_timeout_buf[:], seconds)
	vdeck_timeout_ms = win32.DWORD(min(seconds, int(max(win32.DWORD) / 1000) - 1) * 1000)
	h := win32.CreateThread(nil, 0, vdeck_timer_thread, nil, 0, nil)
	if h != nil {
		win32.CloseHandle(h)
	}
}

// vdeck_exit_limit prints line and ends the process with exit status 3
// at once, with no formatting or allocation.
vdeck_exit_limit :: proc "contextless" (line: string) -> ! {
	written: win32.DWORD
	win32.WriteFile(win32.GetStdHandle(win32.STD_ERROR_HANDLE), raw_data(line), win32.DWORD(len(line)), &written, nil)
	win32.ExitProcess(VDECK_EXIT_LIMIT)
}

// vdeck_read reads all of f, refusing more than cap bytes. It stops at
// cap + 1, so a huge or endless stream costs no more than the cap.
@(private = "file")
vdeck_read_file :: proc(f: ^os.File, cap: int) -> (data: []u8, over: bool, err: os.Error) {
	buf := make([dynamic]u8, 0, min(cap + 1, 1 << 20))
	chunk: [64 * 1024]u8
	for {
		n, read_err := os.read(f, chunk[:])
		if n > 0 {
			if len(buf) + n > cap {
				delete(buf)
				return nil, true, nil
			}
			append(&buf, ..chunk[:n])
		}
		if read_err == io.Error.EOF { break }
		if read_err != nil {
			delete(buf)
			return nil, false, read_err
		}
		if n == 0 { break }
	}
	return buf[:], false, nil
}

vdeck_read_input :: proc(o: ^Vdeck_Options) -> (data: []u8, failure: Vdeck_Failure) {
	cap := o.max_input_mib * runtime.Megabyte
	name := vdeck_input_name(o.input)
	over: bool
	read_err: os.Error
	if o.input == "-" {
		data, over, read_err = vdeck_read_file(os.stdin, cap)
	} else {
		info, stat_err := os.stat(o.input, context.temp_allocator)
		if stat_err != nil {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot open: %s", name, os.error_string(stat_err))
		}
		if info.type == .Directory {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: is a directory", name)
		}
		// A regular file says its size up front: refuse it before reading.
		if info.type == .Regular && info.size > i64(cap) {
			return nil, vdeck_fail(VDECK_EXIT_LIMIT, "%s: the file is larger than the input limit of %d MiB (--max-input)", name, o.max_input_mib)
		}
		f, open_err := os.open(o.input)
		if open_err != nil {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot open: %s", name, os.error_string(open_err))
		}
		defer os.close(f)
		data, over, read_err = vdeck_read_file(f, cap)
	}
	if read_err != nil {
		return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot read: %s", name, os.error_string(read_err))
	}
	if over {
		return nil, vdeck_fail(VDECK_EXIT_LIMIT, "%s: the input is larger than the input limit of %d MiB (--max-input)", name, o.max_input_mib)
	}
	return data, {}
}

@(private = "file")
vdeck_stdout_error: os.Error

vdeck_write_stdout :: proc(data: []u8) -> bool {
	rest := data
	for len(rest) > 0 {
		n, err := os.write(os.stdout, rest)
		if err != nil || n <= 0 {
			vdeck_stdout_error = err
			return false
		}
		rest = rest[n:]
	}
	return true
}

vdeck_os_error :: proc() -> string {
	return os.error_string(vdeck_stdout_error)
}

vdeck_stdout_is_terminal :: proc() -> bool {
	mode: win32.DWORD
	return bool(win32.GetConsoleMode(win32.GetStdHandle(win32.STD_OUTPUT_HANDLE), &mode))
}
