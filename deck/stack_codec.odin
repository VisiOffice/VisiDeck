package deck

// A slide's stacks in format v10 (#86, docs/format-v10.md §2.1): the
// non-critical SLIDE_STACKS sub-tag of the slide record's Ext_Block,
// beside SLIDE_GROUPS. Readers from before stacks keep it verbatim and
// draw every object at its stored rectangle, which is where the stack put
// it. A slide with no stack writes no sub-tag.
//
//   stack_count: u16 (1..MAX_SLIDE_GROUPS), then for each stack:
//     group: u64 (non-zero, a group in SLIDE_GROUPS, once)
//     direction: u8 (1 row, 2 column)
//     align: u8 (0 start, 1 centre, 2 end)
//     flags: u8 (bit 0 hug width, bit 1 hug height)
//     gap: i32, padding: i32 (EMU, 0..slide width)
//     frame: i32 x, y, width, height (EMU, width and height > 0)
//     child_count: u16 (0..MAX_LAYERS + MAX_SLIDE_GROUPS)
//     child_count × { id: u64 (non-zero), width: u8, height: u8 (0 auto,
//                     1 fixed, 2 hug, 3 fill) }: the children not sized auto
//
// Reading is lenient about what an older reader can leave behind: a stack
// for a group the slide no longer has, and a child entry for an object
// that is not directly in that group, are ignored.

import "dagda:dagda"

EXT_SUBTAG_SLIDE_STACKS :: u8(0x04)

@(private = "file")
STACK_FIXED_BYTES :: 8 + 3 + 8 + 16 + 2
@(private = "file")
STACK_CHILD_BYTES :: 10

@(private = "file")
saved_group :: proc(s: ^Slide, objs: []Wire_Obj, id: dagda.Object_Id) -> bool {
	for o in objs { if group_contains(s, id, o.id) { return true } }
	return false
}

@(private = "file")
sized_children :: proc(s: ^Slide, group: dagda.Object_Id, out: []dagda.Object_Id) -> int {
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := 0
	for k in kids[:group_children(s, group, kids[:])] {
		if stack_child_size(s, k) != {} && n < len(out) { out[n] = k; n += 1 }
	}
	return n
}

// slide_stacks_size is the SLIDE_STACKS payload size, 0 when the slide
// writes none.
slide_stacks_size :: proc(s: ^Slide, objs: []Wire_Obj) -> u64 {
	if len(s.groups) == 0 { return 0 }
	size := u64(2)
	count := 0
	for g in s.groups {
		if g.stack.direction == .None || !saved_group(s, objs, g.id) { continue }
		kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
		size += STACK_FIXED_BYTES + STACK_CHILD_BYTES * u64(sized_children(s, g.id, kids[:]))
		count += 1
	}
	return count == 0 ? 0 : size
}

// write_slide_stacks writes the payload sized by slide_stacks_size.
write_slide_stacks :: proc(dst: []u8, at: int, s: ^Slide, objs: []Wire_Obj) -> int {
	count := 0
	for g in s.groups { if g.stack.direction != .None && saved_group(s, objs, g.id) { count += 1 } }
	p := put_u16(dst, at, u16(count))
	for g in s.groups {
		if g.stack.direction == .None || !saved_group(s, objs, g.id) { continue }
		p = put_u64(dst, p, u64(g.id))
		dst[p], dst[p + 1] = u8(g.stack.direction), u8(g.stack.align)
		dst[p + 2] = (g.stack.hug_width ? 1 : 0) | (g.stack.hug_height ? 2 : 0)
		p += 3
		p = put_i32(dst, p, g.stack.gap)
		p = put_i32(dst, p, g.stack.padding)
		p = put_i32(dst, p, g.frame.x)
		p = put_i32(dst, p, g.frame.y)
		p = put_i32(dst, p, g.frame.width)
		p = put_i32(dst, p, g.frame.height)
		kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
		n := sized_children(s, g.id, kids[:])
		p = put_u16(dst, p, u16(n))
		for k in kids[:n] {
			size := stack_child_size(s, k)
			p = put_u64(dst, p, u64(k))
			dst[p], dst[p + 1] = u8(size.width), u8(size.height)
			p += 2
		}
	}
	return p
}

@(private = "file")
read_i32 :: proc(r: ^V10_Reader) -> (i32, Codec_Error) {
	v, err := r_u32(r)
	return transmute(i32)v, err
}

@(private = "file")
Read_Stack :: struct {
	group:    u64,
	stack:    Stack_Layout,
	frame:    Box_Rect,
	children: []u8, // child_count × 10 bytes, borrowed from the payload
}

@(private = "file")
read_stacks_payload :: proc(payload: []u8, out: ^[MAX_SLIDE_GROUPS]Read_Stack) -> (n: int, err: Codec_Error) {
	r := V10_Reader{data = payload}
	count := r_u16(&r) or_return
	if count == 0 { return 0, .Corrupt }
	if int(count) > MAX_SLIDE_GROUPS { return 0, .Document_Too_Large }
	for i in 0 ..< int(count) {
		st := &out[i]
		st.group = r_u64(&r) or_return
		if st.group == 0 { return 0, .Invalid_Id }
		for prior in out[:i] { if prior.group == st.group { return 0, .Corrupt } }
		direction := r_u8(&r) or_return
		align := r_u8(&r) or_return
		flags := r_u8(&r) or_return
		if direction < 1 || direction > 2 || align > 2 || flags & ~u8(3) != 0 { return 0, .Corrupt }
		st.stack = {direction = Stack_Direction(direction), align = Stack_Align(align), hug_width = flags & 1 != 0, hug_height = flags & 2 != 0}
		st.stack.gap = read_i32(&r) or_return
		st.stack.padding = read_i32(&r) or_return
		if !stack_settings_valid(st.stack) { return 0, .Corrupt }
		st.frame.x = read_i32(&r) or_return
		st.frame.y = read_i32(&r) or_return
		st.frame.width = read_i32(&r) or_return
		st.frame.height = read_i32(&r) or_return
		if st.frame.width <= 0 || st.frame.height <= 0 { return 0, .Corrupt }
		kids := r_u16(&r) or_return
		if int(kids) > MAX_LAYERS + MAX_SLIDE_GROUPS { return 0, .Corrupt }
		st.children = r_bytes(&r, STACK_CHILD_BYTES * u64(kids)) or_return
		for k in 0 ..< int(kids) {
			at := STACK_CHILD_BYTES * k
			if get_u64(st.children, at) == 0 { return 0, .Invalid_Id }
			if st.children[at + 8] > u8(Stack_Size.Fill) || st.children[at + 9] > u8(Stack_Size.Fill) { return 0, .Corrupt }
		}
	}
	if r_rem(&r) != 0 { return 0, .Corrupt }
	return int(count), .None
}

// validate_slide_stacks checks a SLIDE_STACKS payload without keeping it.
validate_slide_stacks :: proc(payload: []u8) -> Codec_Error {
	stacks := new([MAX_SLIDE_GROUPS]Read_Stack, context.temp_allocator)
	if stacks == nil { return .Alloc_Failed }
	_, err := read_stacks_payload(payload, stacks)
	return err
}

// load_slide_stacks puts a validated payload's settings on s's groups once
// they are loaded.
load_slide_stacks :: proc(s: ^Slide, payload: []u8) -> Codec_Error {
	stacks := new([MAX_SLIDE_GROUPS]Read_Stack, context.temp_allocator)
	if stacks == nil { return .Alloc_Failed }
	n := read_stacks_payload(payload, stacks) or_return
	for st in stacks[:n] {
		g := group_by_id(s, dagda.Object_Id(st.group))
		if g == nil { continue }
		g.stack, g.frame = st.stack, st.frame
		for k in 0 ..< len(st.children) / STACK_CHILD_BYTES {
			at := STACK_CHILD_BYTES * k
			id := dagda.Object_Id(get_u64(st.children, at))
			size := Stack_Child{Stack_Size(st.children[at + 8]), Stack_Size(st.children[at + 9])}
			if group_of(s, id) != g.id { continue }
			for &other in s.groups { if other.id == id { other.size = size } }
			for &link in s.group_links { if link.object == id { link.size = size } }
		}
	}
	return .None
}
