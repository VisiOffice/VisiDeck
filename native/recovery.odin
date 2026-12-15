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
import aw "../atomic_write"

RECOVERY_DELAY :: 2 * time.Second
RECOVERY_WRITE_ERROR :: "Could not write the recovery copy."

Recovery_Metadata :: struct {
	original_path: string,
	pid:           i32,
	timestamp:     i64, // Unix nanoseconds
}

// The writer owns its slide records and retains immutable image bytes. Only
// cancellation, completion and the final renames need its mutex.
Recovery_Write :: struct {
	dir, original, path: string,
	snapshot: deck.Staged_Save,
	handle: sdlhost.Rebuild_Handle,
	mutex: sync.Mutex,
	cancelled, done, ok: bool,
}

Recovery :: struct {
	dir:         string, // borrowed for the window's lifetime
	session:     i64,
	owned:       string, // published by this window
	offer:       string,
	offer_lock:  ^os.File,
	prepared:    deck.Prepared_Document,
	offer_stat:  posix.stat_t,
	corrupt:     bool,
	restored:    bool,

	write:       Recovery_Write,
	writer:      ^thread.Thread,

	// The debounce worker shares only deadline and wake-up state.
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

recovery_init :: proc(r: ^Recovery, w: ^Window, dir: string, offer := true) {
	r.dir = dir
	r.session = time.time_to_unix_nano(time.now())
	w.recovery = r
	recovery_watch(w)
	if offer { recovery_offer(w) }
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
	delete(r.prepared.data)
	r.prepared = {}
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
	if r.writer != nil {
		thread.join(r.writer)
		recovery_release_write(r)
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
	if file_message(w) == RECOVERY_WRITE_ERROR || file_message(w) == CORRUPT_PICTURE_MESSAGE {
		file_set_message(w, "")
	}
	if r.writer != nil {
		sync.mutex_lock(&r.write.mutex)
		r.write.cancelled = true
		sync.mutex_unlock(&r.write.mutex)
	}
	if r.owned != "" {
		if !recovery_remove(r.owned) {
			file_set_message(w, "Could not remove the recovery copy.")
		}
		delete(r.owned)
		r.owned = ""
	}
}

recovery_write_target :: proc(w: ^Window) -> (job: Recovery_Write, ok: bool) {
	r := w.recovery
	if r.dir == "" { return }
	job.original = recovery_absolute(w.path)
	if w.path != "" && job.original == "" { return }
	prefix := recovery_prefix(job.original)
	defer delete(prefix)
	job.dir, job.handle = r.dir, r.handle
	job.path = fmt.aprintf("%s/%s%d-%d%s", r.dir, prefix, os.get_pid(), r.session, DOCUMENT_EXTENSION)
	return job, true
}

recovery_publish :: proc(job: ^Recovery_Write, data: []u8) -> bool {
	dir_err := os.mkdir_all(job.dir, {.Read_User, .Write_User, .Execute_User})
	if dir_err != nil && dir_err != os.General_Error.Exist { return false }
	meta := fmt.aprintf("%s.json", job.path)
	defer delete(meta)
	metadata := Recovery_Metadata{job.original, i32(os.get_pid()), time.time_to_unix_nano(time.now())}
	encoded, err := json.marshal(metadata)
	defer delete(encoded)
	if err != nil { return false }

	// Stage and fsync both files without holding a lock used by the UI.
	side, side_err := aw.stage_bytes(meta, encoded, true, SAVE_TEMP_PERMISSIONS)
	if side_err != .None { return false }
	defer delete(side)
	side_staged := true
	defer if side_staged { os.remove(side) }
	doc, doc_err := aw.stage_bytes(job.path, data, true, SAVE_TEMP_PERMISSIONS)
	if doc_err != .None { return false }
	defer delete(doc)
	doc_staged := true
	defer if doc_staged { os.remove(doc) }

	// Save, Discard or New can cancel while staging. Once the document
	// rename succeeds, its metadata is already visible to crash recovery.
	sync.mutex_lock(&job.mutex)
	defer sync.mutex_unlock(&job.mutex)
	if job.cancelled || os.rename(side, meta) != nil { return false }
	side_staged = false
	if os.rename(doc, job.path) != nil {
		if !os.exists(job.path) { os.remove(meta) }
		return false
	}
	doc_staged = false
	return true
}

recovery_write_worker :: proc(job: ^Recovery_Write) {
	ok := deck.finish_staged_save(&job.snapshot) == .None && recovery_publish(job, job.snapshot.data)
	sync.mutex_lock(&job.mutex)
	job.done, job.ok = true, ok
	sync.mutex_unlock(&job.mutex)
	if job.handle.id != 0 { sdlhost.request_rebuild(job.handle) }
}

// Called on the window thread after joining.
recovery_release_write :: proc(r: ^Recovery) {
	thread.destroy(r.writer)
	deck.release_staged_save(&r.write.snapshot)
	delete(r.write.original)
	delete(r.write.path)
	r.writer, r.write = nil, {}
}

recovery_write_failed :: proc(w: ^Window) {
	file_set_message(w, RECOVERY_WRITE_ERROR)
	// Preserve the earlier debounce for an edit made during the write.
	if !w.recovery.pending { recovery_schedule(w.recovery, 30 * time.Second) }
}

recovery_flush :: proc(w: ^Window) {
	recovery_flush_due(w, time.tick_now())
}

recovery_flush_due :: proc(w: ^Window, now: time.Tick) {
	r := w.recovery
	if r == nil {
		return
	}
	if r.writer != nil {
		sync.mutex_lock(&r.write.mutex)
		done, ok, cancelled := r.write.done, r.write.ok, r.write.cancelled
		sync.mutex_unlock(&r.write.mutex)
		if !done { return }
		thread.join(r.writer)
		corrupt := false
		if !cancelled {
			results: map[deck.Image_Hash]deck.Picture_Validation
			defer delete(results)
			for entry in r.write.snapshot.pictures {
				if !entry.was_pending || entry.picture.validation == .Pending { continue }
				results[entry.picture.hash] = entry.picture.validation
				if entry.picture.validation == .Invalid { corrupt = true }
			}
			if len(results) > 0 {
				for &live in w.doc.pictures {
					if result, found := results[live.hash]; found && live.validation == .Pending {
						live.validation = result
					}
				}
			}
		}
		recovery_release_write(r)
		if !cancelled {
			if !ok {
				recovery_write_failed(w)
				if corrupt { file_set_message(w, CORRUPT_PICTURE_MESSAGE) }
			} else if file_message(w) == RECOVERY_WRITE_ERROR || file_message(w) == CORRUPT_PICTURE_MESSAGE {
				file_set_message(w, "")
			}
		}
	}
	sync.mutex_lock(&r.mutex)
	due := r.pending && time.tick_diff(r.deadline, now) >= 0
	if due {
		r.pending = false
	}
	sync.mutex_unlock(&r.mutex)
	if !due { return }
	job, valid := recovery_write_target(w)
	if !valid { recovery_write_failed(w); return }
	snapshot, err := deck.stage_save(w.doc)
	if err != .None {
		delete(job.original)
		delete(job.path)
		recovery_write_failed(w)
		if err == .Corrupt { file_set_message(w, CORRUPT_PICTURE_MESSAGE) }
		return
	}
	job.snapshot = snapshot
	r.write = job
	r.writer = thread.create_and_start_with_poly_data(&r.write, recovery_write_worker)
	if r.writer == nil {
		delete(job.original)
		delete(job.path)
		deck.release_staged_save(&snapshot)
		r.write = {}
		recovery_write_failed(w)
		return
	}
	if r.owned == "" { r.owned = strings.clone(job.path) }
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
	if !r.corrupt && r.prepared.data == nil {
		stat_ok := posix.fstat(posix.FD(os.fd(r.offer_lock)), &r.offer_stat) == .OK
		bytes, read_err := os.read_entire_file(r.offer_lock, context.allocator)
		err: deck.Codec_Error
		if stat_ok && read_err == nil { r.prepared, err = deck.prepare_load(bytes) }
		r.corrupt = !stat_ok || read_err != nil || err != .None
		if r.corrupt { delete(bytes) }
	}
	w.file.prompt = .Recovery
}

recovery_action :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	r := w.recovery
	remove := false
	switch id {
	case file_id(w, FILE_ID_PROMPT_SAVE):
		if r.corrupt {
			return false
		}
		// A non-cooperating writer may have changed or replaced the file
		// while the prompt was open. Show the new offer before claiming it.
		path := strings.clone_to_cstring(r.offer)
		defer delete(path)
		now: posix.stat_t
		if posix.lstat(path, &now) != .OK || now.st_dev != r.offer_stat.st_dev ||
		   now.st_ino != r.offer_stat.st_ino || now.st_ctim != r.offer_stat.st_ctim || now.st_size != r.offer_stat.st_size {
			recovery_release_offer(r)
			w.file.prompt = .None
			recovery_offer(w)
			return true
		}
		// Publish under our PID before releasing the dead session's copy.
		job, valid := recovery_write_target(w)
		defer delete(job.original)
		defer delete(job.path)
		if !valid || !recovery_publish(&job, r.prepared.data) {
			file_set_message(w, "Could not claim the recovery copy.")
			return true
		}
		if r.owned == "" { r.owned = strings.clone(job.path) }
		if deck.load_prepared(w.doc, &r.prepared) != .None {
			recovery_clear(w)
			file_set_message(w, "Could not load the recovery copy.")
			return true
		}
		r.restored = true
		review_reset(w)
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
