package deck

// The slide's groups in format v10 (#85, docs/format-v10.md §2.1): the
// non-critical SLIDE_GROUPS sub-tag of the slide record's Ext_Block. Being
// non-critical, readers from before groups keep it verbatim and draw the
// slide's objects as they always did, so no version change is needed. A
// slide with no groups writes no sub-tag, which is what older files hold.
//
//   group_count: u16 (1..MAX_SLIDE_GROUPS), then for each group, parents
//   before their children:
//     id: u64 (non-zero, unique in the payload)
//     parent: u64 (0, or the ID of a group earlier in this payload)
//     name: u8 length (0..96) + UTF-8 bytes (no control characters)
//     member_count: u16 (0..MAX_LAYERS)
//     member_count × u64: the objects directly in this group
//
// Reading is lenient about what an older reader may have left behind when
// it edited the slide and wrote the sub-tag back unchanged: a member that
// is not on the slide, or is already in an earlier group, is ignored; a
// group whose ID another object now uses is dropped and its children go to
// its parent; a group with nothing left in it is dropped.

import "core:unicode/utf8"
import "dagda:dagda"

@(private = "file")
wire_has :: proc(objs: []Wire_Obj, id: dagda.Object_Id) -> bool {
	for o in objs { if o.id == id { return true } }
	return false
}

// saved_groups writes the indices in s.groups of the groups a save writes
// (those holding at least one saved object), parents first.
@(private = "file")
saved_groups :: proc(s: ^Slide, objs: []Wire_Obj, out: []int) -> int {
	live: [MAX_SLIDE_GROUPS]bool
	gn := min(len(s.groups), MAX_SLIDE_GROUPS)
	for i in 0 ..< gn {
		for o in objs {
			if group_contains(s, s.groups[i].id, o.id) { live[i] = true; break }
		}
	}
	n := 0
	done: [MAX_SLIDE_GROUPS]bool
	for _ in 0 ..= gn {
		progress := false
		for i in 0 ..< gn {
			if !live[i] || done[i] || n >= len(out) { continue }
			parent := group_of(s, s.groups[i].id)
			ready := parent == 0
			for j in 0 ..< gn { if done[j] && s.groups[j].id == parent { ready = true } }
			if !ready { continue }
			out[n] = i
			n += 1
			done[i], progress = true, true
		}
		if !progress { break }
	}
	return n
}

// slide_groups_size is the SLIDE_GROUPS payload size, 0 when the slide
// writes none.
slide_groups_size :: proc(s: ^Slide, objs: []Wire_Obj) -> u64 {
	if len(s.groups) == 0 { return 0 }
	order: [MAX_SLIDE_GROUPS]int
	n := saved_groups(s, objs, order[:])
	if n == 0 { return 0 }
	size := u64(2)
	for i in order[:n] {
		g := &s.groups[i]
		size += 8 + 8 + 1 + u64(g.name.length) + 2
		for o in objs { if group_of(s, o.id) == g.id { size += 8 } }
	}
	return size
}

// write_slide_groups writes the payload sized by slide_groups_size.
write_slide_groups :: proc(dst: []u8, at: int, s: ^Slide, objs: []Wire_Obj) -> int {
	order: [MAX_SLIDE_GROUPS]int
	n := saved_groups(s, objs, order[:])
	p := put_u16(dst, at, u16(n))
	for i in order[:n] {
		g := &s.groups[i]
		p = put_u64(dst, p, u64(g.id))
		p = put_u64(dst, p, u64(group_of(s, g.id)))
		dst[p] = g.name.length
		p += 1
		p += copy(dst[p:], g.name.bytes[:g.name.length])
		count := 0
		for o in objs { if group_of(s, o.id) == g.id { count += 1 } }
		p = put_u16(dst, p, u16(count))
		for o in objs { if group_of(s, o.id) == g.id { p = put_u64(dst, p, u64(o.id)) } }
	}
	return p
}

@(private = "file")
Read_Group :: struct {
	id, parent: u64,
	name:       Name_Text,
	members:    []u8, // member_count × u64, borrowed from the payload
}

@(private = "file")
read_groups_payload :: proc(payload: []u8, out: ^[MAX_SLIDE_GROUPS]Read_Group) -> (n: int, err: Codec_Error) {
	r := V10_Reader{data = payload}
	count := r_u16(&r) or_return
	if count == 0 { return 0, .Corrupt }
	if int(count) > MAX_SLIDE_GROUPS { return 0, .Document_Too_Large }
	for i in 0 ..< int(count) {
		g := &out[i]
		g.id = r_u64(&r) or_return
		g.parent = r_u64(&r) or_return
		if g.id == 0 { return 0, .Invalid_Id }
		parent_ok := g.parent == 0
		for prior in out[:i] {
			if prior.id == g.id { return 0, .Corrupt }
			if prior.id == g.parent { parent_ok = true }
		}
		if !parent_ok { return 0, .Corrupt }
		length := r_u8(&r) or_return
		if int(length) > MAX_NAME_BYTES { return 0, .Corrupt }
		raw := r_bytes(&r, u64(length)) or_return
		if !utf8.valid_string(string(raw)) { return 0, .Invalid_Text }
		for c in string(raw) {
			if c < 0x20 || c == 0x7F || c == 0xFFFE || c == 0xFFFF { return 0, .Corrupt }
		}
		g.name.length = length
		copy(g.name.bytes[:], raw)
		members := r_u16(&r) or_return
		if int(members) > MAX_LAYERS { return 0, .Corrupt }
		g.members = r_bytes(&r, 8 * u64(members)) or_return
		for k in 0 ..< int(members) {
			if get_u64(g.members, 8 * k) == 0 { return 0, .Invalid_Id }
		}
	}
	if r_rem(&r) != 0 { return 0, .Corrupt }
	return int(count), .None
}

// validate_slide_groups checks a SLIDE_GROUPS payload without keeping it.
validate_slide_groups :: proc(payload: []u8) -> Codec_Error {
	groups := new([MAX_SLIDE_GROUPS]Read_Group, context.temp_allocator)
	if groups == nil { return .Alloc_Failed }
	_, err := read_groups_payload(payload, groups)
	return err
}

// load_slide_groups builds s's groups from a validated payload once the
// slide's layers are in place. used holds every ID the document uses; the
// groups kept are added to it and to shape_ids.
load_slide_groups :: proc(s: ^Slide, payload: []u8, used: ^map[u64]bool, shape_ids: ^map[u64]bool, revision: dagda.Revision, alloc := context.allocator) -> Codec_Error {
	groups := new([MAX_SLIDE_GROUPS]Read_Group, context.temp_allocator)
	if groups == nil { return .Alloc_Failed }
	n := read_groups_payload(payload, groups) or_return
	keep: [MAX_SLIDE_GROUPS]bool
	for i in 0 ..< n { keep[i] = !used[groups[i].id] }
	// The nearest kept group at or above i, or 0.
	kept_at :: proc(groups: []Read_Group, keep: []bool, i: int) -> u64 {
		at := i
		for _ in 0 ..= len(groups) {
			if at < 0 { return 0 }
			if keep[at] { return groups[at].id }
			parent := groups[at].parent
			at = -1
			for g, j in groups { if g.id == parent && parent != 0 { at = j } }
		}
		return 0
	}
	s.groups.allocator, s.group_links.allocator = alloc, alloc
	if reserve(&s.groups, n) != nil || reserve(&s.group_links, MAX_LAYERS) != nil { return .Alloc_Failed }
	for i in 0 ..< n {
		g := groups[i]
		for k in 0 ..< len(g.members) / 8 {
			object := dagda.Object_Id(get_u64(g.members, 8 * k))
			group := kept_at(groups[:n], keep[:n], i)
			if group == 0 || layer_index(s, object) < 0 || len(s.group_links) >= MAX_LAYERS { continue }
			linked := false
			for link in s.group_links { if link.object == object { linked = true; break } }
			if !linked { append(&s.group_links, Group_Link{object = object, group = dagda.Object_Id(group)}) }
		}
		if !keep[i] { continue }
		parent: u64 = 0
		for j in 0 ..< i { if groups[j].id == g.parent { parent = kept_at(groups[:n], keep[:n], j) } }
		append(&s.groups, Slide_Group{id = dagda.Object_Id(g.id), parent = dagda.Object_Id(parent), revision = revision, name = g.name})
	}
	// Groups left with nothing in them go.
	for i := len(s.groups) - 1; i >= 0; i -= 1 {
		if !is_group(s, s.groups[i].id) { ordered_remove(&s.groups, i) }
	}
	for i := len(s.group_links) - 1; i >= 0; i -= 1 {
		if group_by_id(s, s.group_links[i].group) == nil { ordered_remove(&s.group_links, i) }
	}
	if len(s.groups) == 0 {
		free_slide_groups(s)
		return .None
	}
	if shape_ids^ == nil {
		m, e := make(map[u64]bool, len(s.groups), alloc)
		if e != nil { return .Alloc_Failed }
		shape_ids^ = m
	}
	for g in s.groups {
		used[u64(g.id)] = true
		shape_ids[u64(g.id)] = true
	}
	return .None
}
