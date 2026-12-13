package deck

// The `cmnt` section (format v10, docs/format-v10.md §2.3): the deck's
// comment threads. It is ancillary (lower-case tag), so readers from before
// comments keep it verbatim and write it back, and a deck without threads
// writes no section, which is what files from before comments hold.

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

TAG_CMNT :: [4]u8{'c', 'm', 'n', 't'}

CMNT_RESOLVED :: u8(1 << 0)
CMNT_ORPHANED :: u8(1 << 1)

@(private = "file")
person_size :: proc(p: Comment_Person) -> u64 {
	return 3 + u64(len(p.id)) + u64(len(p.name))
}

// comments_section_size is the payload size of the section, and whether a
// save writes one at all.
comments_section_size :: proc(d: ^Deck) -> (size: u64, has: bool, err: Codec_Error) {
	if len(d.comments.threads) == 0 && d.comments.next_id <= 1 { return 0, false, .None }
	if len(d.comments.threads) > MAX_COMMENT_THREADS { return 0, false, .Document_Too_Large }
	size = 12
	for &th in d.comments.threads {
		if len(th.messages) == 0 || len(th.messages) > MAX_COMMENT_MESSAGES { return 0, false, .Corrupt }
		size += 8 + 1 + 1 + 8 + 8 + 4 + 4 + 2
		if th.resolved { size += person_size(th.resolved_by) + 8 }
		for m in th.messages {
			size += 8 + person_size(m.author) + 8 + 8 + 4 + u64(len(m.text))
		}
	}
	if size > u64(max(u32)) { return 0, false, .Document_Too_Large }
	return size, true, .None
}

@(private = "file")
put_person :: proc(dst: []u8, at: int, p: Comment_Person) -> int {
	at := at
	dst[at] = u8(len(p.id))
	at += 1
	at += copy(dst[at:], p.id)
	at = put_u16(dst, at, u16(len(p.name)))
	at += copy(dst[at:], p.name)
	return at
}

// write_comments_section writes the payload sized by comments_section_size.
// A thread whose target is gone is written as orphaned.
write_comments_section :: proc(d: ^Deck, dst: []u8, at: int) -> int {
	at := at
	next := d.comments.next_id
	if next == 0 { next = 1 }
	at = put_u64(dst, at, u64(next))
	at = put_u32(dst, at, u32(len(d.comments.threads)))
	for &th in d.comments.threads {
		at = put_u64(dst, at, u64(th.id))
		flags: u8
		if th.resolved { flags |= CMNT_RESOLVED }
		if !comment_attached(d, &th) { flags |= CMNT_ORPHANED }
		dst[at] = flags
		dst[at + 1] = u8(th.anchor.kind)
		at += 2
		at = put_u64(dst, at, u64(th.anchor.slide))
		at = put_u64(dst, at, u64(th.anchor.object))
		at = put_u32(dst, at, u32(th.anchor.start))
		at = put_u32(dst, at, u32(th.anchor.end))
		if th.resolved {
			at = put_person(dst, at, th.resolved_by)
			at = put_u64(dst, at, u64(th.resolved_at))
		}
		at = put_u16(dst, at, u16(len(th.messages)))
		for m in th.messages {
			at = put_u64(dst, at, u64(m.id))
			at = put_person(dst, at, m.author)
			at = put_u64(dst, at, u64(m.created))
			at = put_u64(dst, at, u64(m.edited))
			at = put_u32(dst, at, u32(len(m.text)))
			at += copy(dst[at:], m.text)
		}
	}
	return at
}

@(private = "file")
read_person :: proc(r: ^V10_Reader, alloc: mem.Allocator, build: bool) -> (p: Comment_Person, err: Codec_Error) {
	idn := r_u8(r) or_return
	id := r_bytes(r, u64(idn)) or_return
	namen := r_u16(r) or_return
	name := r_bytes(r, u64(namen)) or_return
	if !utf8.valid_string(string(name)) { return {}, .Invalid_Text }
	if !valid_comment_person({id = string(id), name = string(name)}, allow_anonymous = true) { return {}, .Corrupt }
	if !build { return {}, .None }
	out, ok := clone_person_bytes(id, name, alloc)
	if !ok { return {}, .Alloc_Failed }
	return out, .None
}

@(private = "file")
clone_person_bytes :: proc(id, name: []u8, alloc: mem.Allocator) -> (p: Comment_Person, ok: bool) {
	idc, e1 := clone_bytes(id, alloc)
	if e1 != .None { return {}, false }
	namec, e2 := clone_bytes(name, alloc)
	if e2 != .None {
		delete(idc, alloc)
		return {}, false
	}
	return {id = string(idc), name = string(namec)}, true
}

// read_comments_section checks a section payload and, with build, returns
// its threads owned by alloc. Anchors are not checked against the deck here:
// settle_loaded_comments does that once the deck is in place.
read_comments_section :: proc(data: []u8, alloc: mem.Allocator, build: bool) -> (out: Comments, err: Codec_Error) {
	r := V10_Reader{data = data}
	out.threads.allocator = alloc
	defer if err != .None { free_comments(&out, alloc) }
	next := Comment_Id(r_u64(&r) or_return)
	count := r_u32(&r) or_return
	if next == 0 { return {}, .Corrupt }
	if count > MAX_COMMENT_THREADS { return {}, .Document_Too_Large }
	if build && count > 0 && reserve(&out.threads, int(count)) != nil { return {}, .Alloc_Failed }
	seen_ids, merr := make(map[Comment_Id]bool, 16)
	if merr != nil { return {}, .Alloc_Failed }
	defer delete(seen_ids)
	last: Comment_Id
	for _ in 0 ..< count {
		th: Comment_Thread
		th.messages.allocator = alloc
		ok := false
		defer if !ok && build { free_comment_thread(&th, alloc) }
		th.id = Comment_Id(r_u64(&r) or_return)
		if th.id == 0 || th.id <= last || th.id >= next { return {}, .Corrupt }
		last = th.id
		seen_ids[th.id] = true
		flags := r_u8(&r) or_return
		if flags & ~(CMNT_RESOLVED | CMNT_ORPHANED) != 0 { return {}, .Corrupt }
		kind := r_u8(&r) or_return
		if kind > u8(Comment_Anchor_Kind.Text) { return {}, .Corrupt }
		th.anchor.kind = Comment_Anchor_Kind(kind)
		th.anchor.slide = Slide_Id(r_u64(&r) or_return)
		th.anchor.object = dagda.Object_Id(r_u64(&r) or_return)
		start := r_u32(&r) or_return
		end := r_u32(&r) or_return
		th.anchor.start, th.anchor.end = int(start), int(end)
		if th.anchor.slide == 0 || (th.anchor.kind == .Slide) != (th.anchor.object == 0) { return {}, .Corrupt }
		if (th.anchor.kind != .Text && (start != 0 || end != 0)) || start > end { return {}, .Corrupt }
		th.resolved = flags & CMNT_RESOLVED != 0
		th.orphaned = flags & CMNT_ORPHANED != 0
		if th.resolved {
			th.resolved_by = read_person(&r, alloc, build) or_return
			th.resolved_at = i64(r_u64(&r) or_return)
		}
		mcount := r_u16(&r) or_return
		if mcount == 0 { return {}, .Corrupt }
		if int(mcount) > MAX_COMMENT_MESSAGES { return {}, .Document_Too_Large }
		if build && reserve(&th.messages, int(mcount)) != nil { return {}, .Alloc_Failed }
		for _ in 0 ..< int(mcount) {
			m: Comment_Message
			m.id = Comment_Id(r_u64(&r) or_return)
			if m.id == 0 || m.id >= next || seen_ids[m.id] { return {}, .Corrupt }
			seen_ids[m.id] = true
			m.author = read_person(&r, alloc, build) or_return
			m.created = i64(r_u64(&r) or_return)
			m.edited = i64(r_u64(&r) or_return)
			tlen := r_u32(&r) or_return
			text, terr := r_bytes(&r, u64(tlen))
			if terr != .None {
				if build { free_person(m.author, alloc) }
				return {}, terr
			}
			if cerr := check_comment_text(string(text)); cerr != .None {
				if build { free_person(m.author, alloc) }
				return {}, cerr == .Invalid_Text ? .Invalid_Text : .Corrupt
			}
			if build {
				tc, e := clone_bytes(text, alloc)
				if e != .None {
					free_person(m.author, alloc)
					return {}, .Alloc_Failed
				}
				m.text = string(tc)
				append(&th.messages, m)
			}
		}
		ok = true
		if build { append(&out.threads, th) }
	}
	if r_rem(&r) != 0 { return {}, .Corrupt }
	out.next_id = next
	return out, .None
}

@(private = "file")
free_person :: proc(p: Comment_Person, alloc: mem.Allocator) {
	delete(p.id, alloc)
	delete(p.name, alloc)
}
