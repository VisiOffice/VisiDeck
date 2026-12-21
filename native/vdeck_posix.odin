#+build !windows
package main

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sys/posix"

// vdeck's POSIX side: the SIGALRM time limit, and reading and writing
// through file descriptors. vdeck_windows.odin has the same procedures.

// The wall-clock limit is SIGALRM.
@(private = "file")
vdeck_timeout_buf: [96]u8

@(private = "file")
vdeck_timeout_line: string

@(private = "file")
vdeck_on_alarm :: proc "c" (_: posix.Signal) {
	posix.write(2, raw_data(vdeck_timeout_line), c.size_t(len(vdeck_timeout_line)))
	posix._exit(VDECK_EXIT_LIMIT)
}

vdeck_start_timer :: proc(seconds: int) {
	vdeck_timeout_line = vdeck_timeout_message(vdeck_timeout_buf[:], seconds)
	posix.signal(.SIGALRM, vdeck_on_alarm)
	posix.alarm(c.uint(seconds))
}

// vdeck_exit_limit prints line and ends the process with exit status 3
// at once, with no formatting or allocation.
vdeck_exit_limit :: proc(line: string) -> ! {
	posix.write(2, raw_data(line), c.size_t(len(line)))
	posix._exit(VDECK_EXIT_LIMIT)
}

// vdeck_read reads all of fd, refusing more than cap bytes. It stops at
// cap + 1, so a huge or endless stream costs no more than the cap.
@(private = "file")
vdeck_read_fd :: proc(fd: posix.FD, cap: int) -> (data: []u8, over: bool, ok: bool) {
	buf := make([dynamic]u8, 0, min(cap + 1, 1 << 20))
	chunk: [64 * 1024]u8
	for {
		n := posix.read(fd, &chunk[0], len(chunk))
		if n < 0 {
			if posix.errno() == .EINTR { continue }
			delete(buf)
			return nil, false, false
		}
		if n == 0 { break }
		if len(buf) + int(n) > cap {
			delete(buf)
			return nil, true, true
		}
		append(&buf, ..chunk[:n])
	}
	return buf[:], false, true
}

vdeck_read_input :: proc(o: ^Vdeck_Options) -> (data: []u8, failure: Vdeck_Failure) {
	cap := o.max_input_mib * runtime.Megabyte
	name := vdeck_input_name(o.input)
	over, ok: bool
	if o.input == "-" {
		data, over, ok = vdeck_read_fd(0, cap)
	} else {
		cpath := strings.clone_to_cstring(o.input, context.temp_allocator)
		fd := posix.open(cpath, {})
		if fd < 0 {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot open: %s", name, posix.strerror(posix.errno()))
		}
		defer posix.close(fd)
		st: posix.stat_t
		if posix.fstat(fd, &st) != .OK {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot read: %s", name, posix.strerror(posix.errno()))
		}
		if posix.S_ISDIR(st.st_mode) {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: is a directory", name)
		}
		// A regular file says its size up front: refuse it before reading.
		if posix.S_ISREG(st.st_mode) && i64(st.st_size) > i64(cap) {
			return nil, vdeck_fail(VDECK_EXIT_LIMIT, "%s: the file is larger than the input limit of %d MiB (--max-input)", name, o.max_input_mib)
		}
		data, over, ok = vdeck_read_fd(fd, cap)
	}
	if !ok {
		return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot read: %s", name, posix.strerror(posix.errno()))
	}
	if over {
		return nil, vdeck_fail(VDECK_EXIT_LIMIT, "%s: the input is larger than the input limit of %d MiB (--max-input)", name, o.max_input_mib)
	}
	return data, {}
}

@(private = "file")
vdeck_write_fd :: proc(fd: posix.FD, data: []u8) -> bool {
	rest := data
	for len(rest) > 0 {
		n := posix.write(fd, raw_data(rest), c.size_t(len(rest)))
		if n < 0 {
			if posix.errno() == .EINTR { continue }
			return false
		}
		rest = rest[n:]
	}
	return true
}

vdeck_write_stdout :: proc(data: []u8) -> bool {
	return vdeck_write_fd(1, data)
}

vdeck_os_error :: proc() -> string {
	return string(posix.strerror(posix.errno()))
}

vdeck_stdout_is_terminal :: proc() -> bool {
	return bool(posix.isatty(1))
}
