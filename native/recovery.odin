package main

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:sys/posix"
import "core:thread"
import "core:time"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import bridge "../edit_bridge"

RECOVERY_DELAY :: 2 * time.Second
RECOVERY_WRITE_ERROR :: "Could not write the recovery copy."

Recovery_Metadata :: struct {
	original_path: string,
	pid:           i32,
	timestamp:     i64, // Unix nanoseconds
}

Recovery :: struct {
	dir:         string, // borrowed for the window's lifetime
	session:     i64,
	owned:       string, // published by this window
	offer:       string,
	offer_lock:  ^os.File,
	corrupt:     bool,
	restored:    bool,

	// Only the deadline and wake-up state are shared with the worker.
	mutex:       sync.Mutex,
	cond:        sync.Cond,
	deadline:    time.Tick,
	pending:     bool,
	notified:    bool,
	stopping:    bool,
	worker:      ^thread.Thread,
	handle:      sdlhost.Rebuild_Handle,
}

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

recovery_absolute :: proc(path: string) -> string {
	if path == "" {
		return ""
	}
	if filepath.is_abs(path) {
		return filepath.clean(path) or_else ""
	}
	cwd := os.getwd(context.allocator) or_else ""
	defer delete(cwd)
	if cwd == "" {
		return ""
	}
	return filepath.join({cwd, path}) or_else ""
}

recovery_prefix :: proc(original: string) -> string {
	if original == "" {
		return strings.clone("untitled-")
	}
	return fmt.aprintf("%016x-", hash.fnv64a(transmute([]u8)original))
}

recovery_watch :: proc(w: ^Window) {
	if w.recovery != nil {
		ok := deck.add_observer(w.doc, recovery_changed, w.recovery)
		assert(ok)
	}
}

recovery_init :: proc(r: ^Recovery, w: ^Window, dir: string) {
	r.dir = dir
	r.session = time.time_to_unix_nano(time.now())
	w.recovery = r
	recovery_watch(w)
	recovery_offer(w)
}

recovery_start :: proc(w: ^Window, handle: sdlhost.Rebuild_Handle) {
	if r := w.recovery; r != nil && r.worker == nil {
		r.handle = handle
		r.worker = thread.create_and_start_with_poly_data(r, recovery_worker)
	}
}

recovery_changed :: proc(user_data: rawptr, _: deck.Event) {
	recovery_schedule((^Recovery)(user_data), RECOVERY_DELAY)
}

recovery_schedule :: proc(r: ^Recovery, delay: time.Duration) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	r.deadline = time.tick_add(time.tick_now(), delay)
	r.pending, r.notified = true, false
	sync.cond_signal(&r.cond)
}

recovery_worker :: proc(r: ^Recovery) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	for !r.stopping {
		if !r.pending || r.notified {
			sync.cond_wait(&r.cond, &r.mutex)
			continue
		}
		delay := time.tick_diff(time.tick_now(), r.deadline)
		if delay > 0 {
			sync.cond_wait_with_timeout(&r.cond, &r.mutex, delay)
			continue
		}
		r.notified = true
		sync.mutex_unlock(&r.mutex)
		sdlhost.request_rebuild(r.handle)
		sync.mutex_lock(&r.mutex)
	}
}

recovery_release_offer :: proc(r: ^Recovery) {
	if r.offer_lock != nil {
		os.close(r.offer_lock)
		r.offer_lock = nil
	}
	delete(r.offer)
	r.offer = ""
	r.corrupt = false
}

recovery_destroy :: proc(w: ^Window) {
	r := w.recovery
	deck.remove_observer(w.doc, recovery_changed, r)
	if r.worker != nil {
		sync.mutex_lock(&r.mutex)
		r.stopping = true
		sync.cond_signal(&r.cond)
		sync.mutex_unlock(&r.mutex)
		thread.join(r.worker)
		thread.destroy(r.worker)
	}
	recovery_release_offer(r)
	delete(r.owned)
	w.recovery = nil
}

recovery_remove :: proc(path: string) -> bool {
	meta := fmt.aprintf("%s.json", path)
	defer delete(meta)
	for name in ([2]string{path, meta}) {
		err := os.remove(name)
		if err != nil && err != os.General_Error.Not_Exist {
			return false
		}
	}
	return true
}

recovery_clear :: proc(w: ^Window) {
	r := w.recovery
	if r == nil {
		return
	}
	sync.mutex_lock(&r.mutex)
	r.restored = false
	r.pending, r.notified = false, false
	sync.cond_signal(&r.cond)
	sync.mutex_unlock(&r.mutex)
	if file_message(w) == RECOVERY_WRITE_ERROR {
		file_set_message(w, "")
	}
	if r.owned != "" {
		if !recovery_remove(r.owned) {
			file_set_message(w, "Could not remove the recovery copy.")
		}
		delete(r.owned)
		r.owned = ""
	}
}

recovery_publish :: proc(w: ^Window, data: []u8) -> bool {
	r := w.recovery
	if r.dir == "" {
		return false
	}
	dir_err := os.mkdir_all(r.dir, {.Read_User, .Write_User, .Execute_User})
	if dir_err != nil && dir_err != os.General_Error.Exist {
		return false
	}
	original := recovery_absolute(w.path)
	defer delete(original)
	if w.path != "" && original == "" {
		return false
	}
	prefix := recovery_prefix(original)
	defer delete(prefix)
	// The session suffix also isolates concurrent editors of the same file.
	path := fmt.aprintf("%s/%s%d-%d%s", r.dir, prefix, os.get_pid(), r.session, DOCUMENT_EXTENSION)
	defer delete(path)
	meta := fmt.aprintf("%s.json", path)
	defer delete(meta)
	metadata := Recovery_Metadata{original, i32(os.get_pid()), time.time_to_unix_nano(time.now())}
	encoded, err := json.marshal(metadata)
	defer delete(encoded)
	if err != nil || save_atomic_bytes(meta, encoded, true, SAVE_TEMP_PERMISSIONS) != .None {
		return false
	}
	// The rename publishing the document is last. A reader always has the
	// identity before it sees a copy and uses the copy's mtime for freshness.
	if save_atomic_bytes(path, data, true, SAVE_TEMP_PERMISSIONS) != .None {
		if r.owned == "" {
			os.remove(meta)
		}
		return false
	}
	if r.owned == "" {
		r.owned = strings.clone(path)
	}
	return true
}

recovery_flush :: proc(w: ^Window) {
	recovery_flush_due(w, time.tick_now())
}

recovery_flush_due :: proc(w: ^Window, now: time.Tick) {
	r := w.recovery
	if r == nil {
		return
	}
	sync.mutex_lock(&r.mutex)
	due := r.pending && time.tick_diff(r.deadline, now) >= 0
	if due {
		r.pending = false
	}
	sync.mutex_unlock(&r.mutex)
	if due {
		data, err := deck.save(w.doc)
		defer delete(data)
		if err != .None || !recovery_publish(w, data) {
			file_set_message(w, RECOVERY_WRITE_ERROR)
			recovery_schedule(r, 30 * time.Second)
		} else if file_message(w) == RECOVERY_WRITE_ERROR {
			file_set_message(w, "")
		}
	}
}

recovery_alive :: proc(pid: i32) -> bool {
	return pid > 0 && (posix.kill(posix.pid_t(pid), posix.Signal(0)) == .OK || posix.errno() != .ESRCH)
}

// Lock the candidate before inspecting its owner. The lock spans the prompt,
// so two restarts cannot claim or discard the same orphan. Live writers use
// their own session names and never modify an orphan in place.
recovery_candidate :: proc(entry: os.File_Info, prefix, original: string) -> (lock: ^os.File, corrupt: bool) {
	f := os.open(entry.fullpath) or_else nil
	if f == nil {
		return nil, false
	}
	defer if lock == nil {
		os.close(f)
	}
	if linux.flock(linux.Fd(os.fd(f)), {.EX, .NB}) != nil {
		return nil, false
	}
	side := fmt.aprintf("%s.json", entry.fullpath)
	defer delete(side)
	data, err := os.read_entire_file(side, context.allocator)
	defer delete(data)
	meta: Recovery_Metadata
	defer delete(meta.original_path)
	if err == nil && json.unmarshal(data, &meta) == nil && meta.pid > 0 && meta.timestamp > 0 {
		if meta.original_path == original && !recovery_alive(meta.pid) {
			return f, false
		}
		return nil, false
	}
	// A damaged sidecar can still be discarded if the PID recorded in the
	// filename is dead. Never restore bytes with unverifiable provenance.
	suffix := entry.name[len(prefix):]
	dash := strings.index_byte(suffix, '-')
	if dash > 0 {
		pid, ok := strconv.parse_int(suffix[:dash], 10)
		if ok && 0 < pid && pid <= int(max(i32)) && !recovery_alive(i32(pid)) {
			return f, true
		}
	}
	return nil, false
}

recovery_offer :: proc(w: ^Window) {
	r := w.recovery
	if r == nil || r.dir == "" {
		return
	}
	original := recovery_absolute(w.path)
	defer delete(original)
	file_time: i64
	if w.path != "" {
		info, err := os.stat(w.path, context.allocator)
		if err != nil || original == "" {
			return
		}
		file_time = time.time_to_unix_nano(info.modification_time)
		os.file_info_delete(info, context.allocator)
	}
	prefix := recovery_prefix(original)
	defer delete(prefix)
	entries, err := os.read_directory_by_path(r.dir, -1, context.allocator)
	defer os.file_info_slice_delete(entries, context.allocator)
	if err != nil {
		return
	}
	newest: i64
	for entry in entries {
		if entry.type != .Regular || !strings.has_prefix(entry.name, prefix) || !has_document_extension(entry.name) {
			continue
		}
		lock, corrupt := recovery_candidate(entry, prefix, original)
		if lock == nil {
			continue
		}
		stamp := time.time_to_unix_nano(entry.modification_time)
		if original != "" && stamp <= file_time {
			recovery_remove(entry.fullpath)
		} else if r.offer == "" || stamp > newest {
			recovery_release_offer(r)
			r.offer = strings.clone(entry.fullpath)
			r.offer_lock = lock
			r.corrupt = corrupt
			newest = stamp
			continue
		}
		os.close(lock)
	}
	if r.offer == "" {
		return
	}
	if !r.corrupt {
		bytes, read_err := os.read_entire_file(r.offer, context.allocator)
		defer delete(bytes)
		_, _, decode_err := deck.parse(bytes)
		r.corrupt = read_err != nil || decode_err != .None
	}
	w.file.prompt = .Recovery
}

recovery_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	question := w.recovery.corrupt ? "The recovery copy is corrupt and cannot be restored." : "Restore unsaved changes from the recovery copy?"
	file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_LABEL), "recovery.prompt", .Label, question, PROMPT_LABEL_BOUNDS)
	if !w.recovery.corrupt {
		file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_SAVE), "recovery.restore", .Button, "Restore", PROMPT_SAVE_BOUNDS)
		file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_CANCEL), "recovery.later", .Button, "Decide Later", PROMPT_CANCEL_BOUNDS)
	}
	file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_DISCARD), "recovery.discard", .Button, "Discard", PROMPT_DISCARD_BOUNDS)
	return n
}

recovery_action :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	r := w.recovery
	remove := false
	switch id {
	case file_id(w, FILE_ID_PROMPT_SAVE):
		if r.corrupt {
			return false
		}
		data, err := os.read_entire_file(r.offer, context.allocator)
		defer delete(data)
		_, _, invalid := deck.parse(data)
		if err != nil || invalid != .None {
			r.corrupt = true
			return true
		}
		// Publish under our PID before releasing the dead session's copy.
		if !recovery_publish(w, data) {
			file_set_message(w, "Could not claim the recovery copy.")
			return true
		}
		if bridge.open(&w.bridge, data) != .None {
			recovery_clear(w)
			file_set_message(w, "Could not load the recovery copy.")
			return true
		}
		r.restored = true
		w.count = 0
		window_sync(w)
		remove = true
	case file_id(w, FILE_ID_PROMPT_DISCARD):
		remove = true
	case file_id(w, FILE_ID_PROMPT_CANCEL):
		if r.corrupt {
			return false
		}
	case:
		return false
	}
	file_set_message(w, "")
	if remove && !recovery_remove(r.offer) {
		file_set_message(w, "Could not remove the old recovery copy.")
	}
	recovery_release_offer(r)
	w.file.prompt = .None
	return true
}

// A restored untitled deck routes Save through the same picker as Save As.
recovery_needs_save_as :: proc(w: ^Window) -> bool {
	return w.recovery != nil && w.recovery.restored && w.path == "" && window_can_save_as(w)
}
