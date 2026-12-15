package deck

import "core:strconv"
import "core:strings"
import "dagda:dagda"

// Groups (#85). A group gathers objects on one slide (placeholders, shapes,
// text boxes and other groups) into one named thing, such as "three cards"
// or "chart with caption". It is a node in the slide's object tree with a
// stable ID from the object ID space, a name, and children; groups nest.
//
// Storage. The slide's layers stay the flat back-to-front list every
// renderer draws, so a group draws exactly as its children do. On top of it
// the slide keeps its groups (ID, parent group, name) and one link per
// grouped object naming its innermost group. Grouping puts a group's
// objects next to each other in the layers, at the place of its frontmost
// member, so in the tree a group sits where its frontmost object is.
//
// Edits. Grouping, ungrouping, renaming a group and restacking one are each
// one step in the acting author's undo history, recorded as an Object_Group
// with a .Tree item that swaps the slide's group records (and, when the
// stacking changed, its layers) with a copy. Undo is refused when the tree
// has changed since, as for every other object edit.
//
// Acting on a group acts on its objects:
//   - Moving or resizing a group moves or scales every object in it
//     (set_box_rect and group_geometry take a group's ID). Text keeps its
//     size; boxes and shapes scale, pictures keep their proportions.
//   - Deleting a group deletes its objects and the group in one step.
//   - Locking or hiding a group locks or hides every object in it; a group
//     is locked or hidden when all its objects are. Nothing is stored on the
//     group itself, so a reader that does not know groups still draws, hides
//     and locks every object as the editor does. A group with any locked
//     object cannot be moved, resized, restacked or deleted, as one locked
//     object cannot.
//   - Copying a group copies its objects and the group; pasting gives the
//     copies new IDs and the group a new ID.
//   - Comments anchor to objects, never to a group: grouping and ungrouping
//     leave every thread where it was.
//
// A link to an object that is no longer on the slide, or a group with no
// object left in it, is ignored everywhere and dropped on save.

ROLE_GROUP :: "slide.group"
// Every group holds at least one object, so a slide never needs more
// groups than objects.
MAX_SLIDE_GROUPS :: MAX_SLIDE_OBJECTS

Slide_Group :: struct {
	id:       dagda.Object_Id,
	parent:   dagda.Object_Id, // 0: the group lies on the slide itself
	revision: dagda.Revision,
	name:     Name_Text,
	stack:    Stack_Layout, // #86: how it lays out its children (stack.odin)
	frame:    Box_Rect,     // a stack's outer rectangle, padding included
	size:     Stack_Child,  // how it sizes as a child of a stack
}

// Group_Link puts one object (not a group) in its innermost group.
Group_Link :: struct {
	object: dagda.Object_Id,
	group:  dagda.Object_Id,
	size:   Stack_Child, // how the object sizes when its group is a stack
}

// Group_Tree is the payload of a .Tree history item: a slide's groups and
// links, and its layers when the edit restacks objects.
Group_Tree :: struct {
	groups:     [dynamic]Slide_Group,
	links:      [dynamic]Group_Link,
	layers:     [dynamic]dagda.Object_Id,
	has_layers: bool,
}

// Tree_Row is one row of a slide's object tree (slide_tree).
Tree_Row :: struct {
	id:       dagda.Object_Id,
	parent:   dagda.Object_Id, // the group holding it, or 0
	depth:    int,             // 0 for objects and groups on the slide itself
	is_group: bool,
}

Restack_Op :: enum {Forward, Backward, Front, Back}

free_group_tree :: proc(t: Group_Tree) {
	delete(t.groups)
	delete(t.links)
	delete(t.layers)
}

free_slide_groups :: proc(s: ^Slide) {
	delete(s.groups)
	delete(s.group_links)
	s.groups, s.group_links = nil, nil
}

// --- Queries ---

group_by_id :: proc(s: ^Slide, id: dagda.Object_Id) -> ^Slide_Group {
	if s == nil || id == 0 { return nil }
	for &g in s.groups { if g.id == id { return &g } }
	return nil
}

// group_slide finds the slide holding a group.
group_slide :: proc(d: ^Deck, id: dagda.Object_Id) -> (^Slide, ^Slide_Group) {
	if d == nil || id == 0 { return nil, nil }
	for &slide in d.slides {
		if slide.id == 0 { continue }
		if g := group_by_id(&slide, id); g != nil { return &slide, g }
	}
	return nil, nil
}

// group_of is the group directly holding an object or group, or 0 when it
// lies on the slide itself.
group_of :: proc(s: ^Slide, id: dagda.Object_Id) -> dagda.Object_Id {
	if s == nil || id == 0 { return 0 }
	if g := group_by_id(s, id); g != nil {
		return group_by_id(s, g.parent) != nil ? g.parent : 0
	}
	for link in s.group_links {
		if link.object == id { return group_by_id(s, link.group) != nil ? link.group : 0 }
	}
	return 0
}

// group_contains reports whether id is inside group, at any depth.
group_contains :: proc(s: ^Slide, group, id: dagda.Object_Id) -> bool {
	if group == 0 || id == group { return false }
	p := group_of(s, id)
	for _ in 0 ..= len(s.groups) {
		if p == 0 { return false }
		if p == group { return true }
		p = group_of(s, p)
	}
	return false
}

// group_depth is how many groups hold id.
group_depth :: proc(s: ^Slide, id: dagda.Object_Id) -> int {
	n := 0
	p := group_of(s, id)
	for p != 0 && n <= len(s.groups) {
		n += 1
		p = group_of(s, p)
	}
	return n
}

// group_leaves writes the objects inside a group, at any depth, in
// back-to-front order. Objects no longer on the slide are left out.
group_leaves :: proc(s: ^Slide, group: dagda.Object_Id, out: []dagda.Object_Id) -> int {
	n := 0
	for i in 0 ..< layer_count(s) {
		id := layer_id(s, i)
		if n < len(out) && group_contains(s, group, id) {
			out[n] = id
			n += 1
		}
	}
	return n
}

// is_group reports whether id is a group on s with at least one object.
is_group :: proc(s: ^Slide, id: dagda.Object_Id) -> bool {
	if group_by_id(s, id) == nil { return false }
	for i in 0 ..< layer_count(s) {
		if group_contains(s, id, layer_id(s, i)) { return true }
	}
	return false
}

// outermost_group is the outermost group holding id, or id itself when it
// is in no group. A click on the slide selects this.
outermost_group :: proc(s: ^Slide, id: dagda.Object_Id) -> dagda.Object_Id {
	top := id
	p := group_of(s, id)
	for _ in 0 ..= len(s.groups) {
		if p == 0 { break }
		top = p
		p = group_of(s, p)
	}
	return top
}

// child_toward is the direct child of group that is or holds id, or 0 when
// id is not inside group. Entering a group selects this child.
child_toward :: proc(s: ^Slide, group, id: dagda.Object_Id) -> dagda.Object_Id {
	at := id
	for _ in 0 ..= len(s.groups) {
		if at == 0 { return 0 }
		p := group_of(s, at)
		if p == group { return at }
		at = p
	}
	return 0
}

// tree_key places a tree node among its siblings: the layer index of its
// frontmost object, or -1 for a group with none.
@(private = "file")
tree_key :: proc(s: ^Slide, id: dagda.Object_Id) -> int {
	if group_by_id(s, id) == nil { return layer_index(s, id) }
	key := -1
	for i in 0 ..< layer_count(s) {
		if group_contains(s, id, layer_id(s, i)) { key = i }
	}
	return key
}

// group_children writes the direct children of group (0 for the slide
// itself), objects and groups, back to front. Groups with no objects are
// left out.
group_children :: proc(s: ^Slide, group: dagda.Object_Id, out: []dagda.Object_Id) -> int {
	if s == nil { return 0 }
	n := 0
	keys: [MAX_LAYERS + MAX_SLIDE_GROUPS]int
	add :: proc(out: []dagda.Object_Id, keys: []int, n: ^int, id: dagda.Object_Id, key: int) {
		if key < 0 || n^ >= len(out) || n^ >= len(keys) { return }
		j := n^
		for j > 0 && keys[j - 1] > key {
			out[j], keys[j] = out[j - 1], keys[j - 1]
			j -= 1
		}
		out[j], keys[j] = id, key
		n^ += 1
	}
	for i in 0 ..< layer_count(s) {
		id := layer_id(s, i)
		if group_of(s, id) == group { add(out, keys[:], &n, id, i) }
	}
	for g in s.groups {
		if group_of(s, g.id) == group { add(out, keys[:], &n, g.id, tree_key(s, g.id)) }
	}
	return n
}

// slide_tree writes the slide's object tree in pre-order: each group is
// followed by its children. front_first lists front to back, as the
// Selection Pane does; otherwise back to front. Every object in the layers
// appears once, hidden and absent ones included (callers filter them).
slide_tree :: proc(s: ^Slide, out: []Tree_Row, front_first := true) -> int {
	if s == nil { return 0 }
	Frame :: struct {id: dagda.Object_Id, parent: dagda.Object_Id, depth: int}
	stack: [MAX_LAYERS + MAX_SLIDE_GROUPS]Frame
	sp := 0
	push_children :: proc(s: ^Slide, stack: []Frame, sp: ^int, parent: dagda.Object_Id, depth: int, front_first: bool) {
		kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
		n := group_children(s, parent, kids[:])
		// Pushed so the first row to show is popped first.
		for k in 0 ..< n {
			id := front_first ? kids[k] : kids[n - 1 - k]
			if sp^ < len(stack) {
				stack[sp^] = {id, parent, depth}
				sp^ += 1
			}
		}
	}
	push_children(s, stack[:], &sp, 0, 0, front_first)
	n := 0
	for sp > 0 && n < len(out) {
		sp -= 1
		f := stack[sp]
		g := group_by_id(s, f.id) != nil
		out[n] = {id = f.id, parent = f.parent, depth = f.depth, is_group = g}
		n += 1
		if g { push_children(s, stack[:], &sp, f.id, f.depth + 1, front_first) }
	}
	return n
}

// object_rect is an object's rectangle on the slide, or a group's bounds.
object_rect :: proc(d: ^Deck, s: ^Slide, id: dagda.Object_Id) -> (Box_Rect, bool) {
	if group_by_id(s, id) != nil { return group_bounds(d, s, id) }
	if _, f := field_by_id(d, id); f != nil { return f.rect, true }
	if _, sh, _ := find_shape(d, id); sh != nil { return sh.rect, true }
	return {}, false
}

// group_bounds is the smallest rectangle holding every object in a group,
// hidden ones included. A stack's bounds are its frame (#86), which holds
// its padding as well.
group_bounds :: proc(d: ^Deck, s: ^Slide, group: dagda.Object_Id) -> (Box_Rect, bool) {
	if g := group_by_id(s, group); g != nil && g.stack.direction != .None && g.frame.width > 0 && g.frame.height > 0 && is_group(s, group) {
		return g.frame, true
	}
	leaves: [MAX_LAYERS]dagda.Object_Id
	n := group_leaves(s, group, leaves[:])
	x0, y0, x1, y1 := max(i64), max(i64), min(i64), min(i64)
	any := false
	for id in leaves[:n] {
		r: Box_Rect
		if _, f := field_by_id(d, id); f != nil { r = f.rect }
		else if _, sh, _ := find_shape(d, id); sh != nil { r = sh.rect }
		else { continue }
		x0, y0 = min(x0, i64(r.x)), min(y0, i64(r.y))
		x1, y1 = max(x1, i64(r.x) + i64(r.width)), max(y1, i64(r.y) + i64(r.height))
		any = true
	}
	if !any { return {}, false }
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}, true
}

// group_any_locked reports whether any object in a group is locked.
group_any_locked :: proc(s: ^Slide, group: dagda.Object_Id) -> bool {
	leaves: [MAX_LAYERS]dagda.Object_Id
	for id in leaves[:group_leaves(s, group, leaves[:])] {
		if slide_object_locked(s, id) { return true }
	}
	return false
}

// group_locked reports whether a group's objects are all locked.
group_locked :: proc(s: ^Slide, group: dagda.Object_Id) -> bool {
	leaves: [MAX_LAYERS]dagda.Object_Id
	n := group_leaves(s, group, leaves[:])
	for id in leaves[:n] {
		if !slide_object_locked(s, id) { return false }
	}
	return n > 0
}

// group_hidden reports whether a group's objects are all hidden.
group_hidden :: proc(s: ^Slide, group: dagda.Object_Id) -> bool {
	leaves: [MAX_LAYERS]dagda.Object_Id
	n := group_leaves(s, group, leaves[:])
	for id in leaves[:n] {
		if !object_hidden(s, id) { return false }
	}
	return n > 0
}

// group_name is a group's stored name. It borrows the deck's storage until
// the next edit.
group_name :: proc(s: ^Slide, id: dagda.Object_Id) -> string {
	g := group_by_id(s, id)
	if g == nil { return "" }
	return name_string(&g.name)
}

// find_named finds an object or group on a slide by its stored name,
// ignoring case, or by its decimal ID. Groups are looked up first, then
// objects front to back. 0 when there is none.
find_named :: proc(s: ^Slide, name: string) -> dagda.Object_Id {
	if s == nil { return 0 }
	key := strings.trim_space(name)
	if len(key) == 0 { return 0 }
	if n, ok := strconv.parse_u64(key, 10); ok && n != 0 {
		id := dagda.Object_Id(n)
		if is_group(s, id) || layer_index(s, id) >= 0 { return id }
	}
	for &g in s.groups {
		if strings.equal_fold(name_string(&g.name), key) && is_group(s, g.id) { return g.id }
	}
	for i := layer_count(s) - 1; i >= 0; i -= 1 {
		id := layer_id(s, i)
		if strings.equal_fold(object_name(s, id), key) { return id }
	}
	return 0
}

// expand_groups writes ids with every group replaced by its objects,
// keeping each object once.
expand_groups :: proc(s: ^Slide, ids: []dagda.Object_Id, out: []dagda.Object_Id) -> int {
	n := 0
	put :: proc(out: []dagda.Object_Id, n: ^int, id: dagda.Object_Id) {
		for have in out[:n^] { if have == id { return } }
		if n^ < len(out) { out[n^] = id; n^ += 1 }
	}
	for id in ids {
		if group_by_id(s, id) != nil {
			leaves: [MAX_LAYERS]dagda.Object_Id
			for leaf in leaves[:group_leaves(s, id, leaves[:])] { put(out, &n, leaf) }
		} else {
			put(out, &n, id)
		}
	}
	return n
}

// next_group_name is the default name for a new group on s: "Group N",
// one past the highest N its groups use.
next_group_name :: proc(s: ^Slide) -> Name_Text {
	high := 0
	for &g in s.groups {
		text := name_string(&g.name)
		if !strings.has_prefix(text, "Group ") { continue }
		if n, ok := strconv.parse_int(text[len("Group "):], 10); ok && n > high { high = n }
	}
	buf: [40]u8
	copy(buf[:], "Group ")
	digits := strconv.write_int(buf[6:], i64(high + 1), 10)
	name, _ := name_from_string(string(buf[:6 + len(digits)]))
	return name
}

// --- Tree snapshots ---

tree_hash :: proc(s: ^Slide, with_layers: bool) -> u64 {
	h: u64 = 14695981039346656037
	for &g in s.groups {
		h = (h ~ u64(g.id)) * 1099511628211
		h = (h ~ u64(g.parent)) * 1099511628211
		h = (h ~ text_hash(g.name.bytes[:g.name.length])) * 1099511628211
		h = (h ~ stack_hash(g.stack, g.frame, g.size)) * 1099511628211
	}
	for link in s.group_links {
		h = (h ~ u64(link.object)) * 1099511628211
		h = (h ~ u64(link.group)) * 1099511628211
		h = (h ~ u64(transmute(u16)link.size)) * 1099511628211
	}
	if with_layers {
		h = (h ~ 0x5a) * 1099511628211
		for i in 0 ..< layer_count(s) { h = (h ~ u64(layer_id(s, i))) * 1099511628211 }
	}
	return h
}

// clone_tree copies a slide's groups and links, and its layers when asked,
// into storage owned by the deck.
clone_tree :: proc(d: ^Deck, s: ^Slide, with_layers: bool) -> (t: Group_Tree, err: Error) {
	t.groups.allocator, t.links.allocator, t.layers.allocator = d.allocator, d.allocator, d.allocator
	if reserve(&t.groups, len(s.groups) + 1) != nil || reserve(&t.links, len(s.group_links) + MAX_LAYERS) != nil {
		free_group_tree(t)
		return {}, .Alloc_Failed
	}
	append(&t.groups, ..s.groups[:])
	append(&t.links, ..s.group_links[:])
	if with_layers {
		if reserve(&t.layers, layer_count(s)) != nil { free_group_tree(t); return {}, .Alloc_Failed }
		for i in 0 ..< layer_count(s) { append(&t.layers, layer_id(s, i)) }
		t.has_layers = true
	}
	return t, .None
}

@(private = "file")
tree_set_parent :: proc(t: ^Group_Tree, id, parent: dagda.Object_Id) {
	for &g in t.groups {
		if g.id == id { g.parent = parent; return }
	}
	for i := len(t.links) - 1; i >= 0; i -= 1 {
		if t.links[i].object == id { unordered_remove(&t.links, i) }
	}
	if parent != 0 { append(&t.links, Group_Link{object = id, group = parent}) }
}

// commit_tree records one edit replacing a slide's tree with t, which it
// takes over.
commit_tree :: proc(d: ^Deck, s: ^Slide, t: Group_Tree, actor: Actor) -> Commit_Result {
	g := Object_Group{slide = s.id}
	g.items.allocator = d.allocator
	item := Object_Edit{kind = .Tree, tree = t, hash = tree_hash(s, t.has_layers)}
	if _, e := append(&g.items, item); e != nil {
		free_group_tree(t)
		delete(g.items)
		return {err = .Alloc_Failed}
	}
	return commit_group(d, g, actor)
}

// tree_prepare checks a .Tree item still applies.
tree_prepare :: proc(s: ^Slide, item: ^Object_Edit) -> Error {
	if tree_hash(s, item.tree.has_layers) != item.hash { return .Stale_Revision }
	if item.tree.has_layers {
		// A restack never moves a locked object.
		for id, i in item.tree.layers {
			if i < layer_count(s) && layer_id(s, i) == id { continue }
			if slide_object_locked(s, id) && layer_index(s, id) != i { return .Object_Locked }
		}
	}
	return .None
}

// swap_tree installs a .Tree item's tree and keeps the one it replaced.
swap_tree :: proc(d: ^Deck, s: ^Slide, item: ^Object_Edit) {
	t := &item.tree
	if t.has_layers { s.layers, t.layers = t.layers, s.layers }
	s.groups, t.groups = t.groups, s.groups
	s.group_links, t.links = t.links, s.group_links
	// A group whose record or objects changed takes the new revision.
	for &g in s.groups {
		changed := true
		for old in t.groups {
			if old.id != g.id { continue }
			changed = old.parent != g.parent || !name_equal(old.name, g.name) || old.stack != g.stack || old.size != g.size
			if !changed {
				for link in s.group_links {
					if link.group != g.id { continue }
					found := false
					for prior in t.links { if prior == link { found = true; break } }
					if !found { changed = true; break }
				}
				for prior in t.links {
					if prior.group != g.id { continue }
					found := false
					for link in s.group_links { if prior == link { found = true; break } }
					if !found { changed = true; break }
				}
			}
			break
		}
		if changed { g.revision = d.revision }
	}
	item.hash = tree_hash(s, t.has_layers)
	s.layer_revision = d.revision
}

// --- Edits ---

// group_objects puts objects and groups of one slide into a new group as
// one undo step and returns its ID. Every member must lie directly in the
// same group (or on the slide), and there must be at least two. The new
// group takes the members' place in that group and the place of the
// frontmost member in the stacking order; the others move up to it. An
// empty name gives the next "Group N".
group_objects :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id, actor: Actor, name := "", apply := true) -> (dagda.Object_Id, Commit_Result) {
	s := slide_by_id(d, slide)
	if s == nil { return 0, {err = .Unknown_Slide} }
	members: [MAX_LAYERS]dagda.Object_Id
	m := 0
	for id in ids {
		dup := false
		for have in members[:m] { if have == id { dup = true } }
		if dup { continue }
		if !is_group(s, id) && (layer_index(s, id) < 0 || !layer_visible(s, id)) { return 0, {err = .Unknown_Object} }
		if m >= len(members) { return 0, {err = .Invalid_Position} }
		members[m] = id
		m += 1
	}
	if m < 2 { return 0, {err = .Invalid_Position, revision = s.layer_revision} }
	parent := group_of(s, members[0])
	for id in members[1:m] {
		if group_of(s, id) != parent { return 0, {err = .Invalid_Position, revision = s.layer_revision} }
	}
	live := 0
	for g in s.groups { if is_group(s, g.id) { live += 1 } }
	if live >= MAX_SLIDE_GROUPS { return 0, {err = .Deck_Full, revision = s.layer_revision} }
	stored := next_group_name(s)
	if len(name) > 0 {
		clean, ok := clean_object_name(name)
		if !ok { return 0, {err = .Invalid_Text, revision = s.layer_revision} }
		if clean.length > 0 { stored = clean }
	}

	// The members' objects, back to front, close up at the frontmost one.
	leaves: [MAX_LAYERS]dagda.Object_Id
	ln := expand_groups(s, members[:m], leaves[:])
	in_block :: proc(block: []dagda.Object_Id, id: dagda.Object_Id) -> bool {
		for b in block { if b == id { return true } }
		return false
	}
	front := -1
	for i in 0 ..< layer_count(s) { if in_block(leaves[:ln], layer_id(s, i)) { front = i } }
	order: [MAX_LAYERS]dagda.Object_Id
	on := 0
	for i in 0 ..< layer_count(s) {
		id := layer_id(s, i)
		if !in_block(leaves[:ln], id) { order[on] = id; on += 1; continue }
		if i == front {
			for j in 0 ..< layer_count(s) {
				leaf := layer_id(s, j)
				if in_block(leaves[:ln], leaf) { order[on] = leaf; on += 1 }
			}
		}
	}
	restacked := false
	for i in 0 ..< on { if order[i] != layer_id(s, i) { restacked = true; break } }
	if restacked {
		for i in 0 ..< on {
			if order[i] != layer_id(s, i) && slide_object_locked(s, order[i]) {
				return 0, {err = .Object_Locked, revision = s.layer_revision}
			}
		}
	}

	// With apply false, only the checks: nothing changes.
	if !apply { return 0, {revision = s.layer_revision} }
	if !reserve_shape_ids(d, 1) { return 0, {err = .Alloc_Failed} }
	if restacked && !prepare_layers(s, d.allocator, 0) { return 0, {err = .Alloc_Failed} }
	t, err := clone_tree(d, s, restacked)
	if err != .None { return 0, {err = err} }
	if restacked {
		clear(&t.layers)
		append(&t.layers, ..order[:on])
	}
	id := fresh_shape_id(d)
	append(&t.groups, Slide_Group{id = id, parent = parent, name = stored})
	for member in members[:m] { tree_set_parent(&t, member, id) }
	res := commit_tree(d, s, t, actor)
	if res.err != .None { return 0, res }
	d.shape_ids[u64(id)] = true
	d.shape_cursor = u64(id) + 1
	return id, res
}

// ungroup dissolves groups on one slide as one undo step. Each group's
// children move to the group that held it (or to the slide); nothing moves
// on the slide or in the stacking order.
ungroup :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if len(ids) == 0 { return {err = .Unknown_Object} }
	for id in ids { if group_by_id(s, id) == nil { return {err = .Unknown_Object, revision = s.layer_revision} } }
	t, err := clone_tree(d, s, false)
	if err != .None { return {err = err} }
	for id in ids {
		at := -1
		for g, i in t.groups { if g.id == id { at = i; break } }
		if at < 0 { continue }
		parent := t.groups[at].parent
		if parent != 0 {
			exists := false
			for g in t.groups { if g.id == parent { exists = true } }
			if !exists { parent = 0 }
		}
		ordered_remove(&t.groups, at)
		for &g in t.groups { if g.parent == id { g.parent = parent } }
		for i := len(t.links) - 1; i >= 0; i -= 1 {
			if t.links[i].group != id { continue }
			if parent == 0 { ordered_remove(&t.links, i) } else { t.links[i].group = parent }
		}
	}
	return commit_tree(d, s, t, actor)
}

// set_group_name renames a group as one undo step; the target revision is
// the group's.
set_group_name :: proc(d: ^Deck, target: dagda.Action_Target, text: string, actor: Actor, apply := true) -> Commit_Result {
	s, g := group_slide(d, target.id)
	if g == nil { return {err = .Unknown_Object} }
	if g.revision != target.base_revision { return {revision = g.revision, err = .Stale_Revision} }
	name, ok := clean_object_name(text)
	if !ok { return {revision = g.revision, err = .Invalid_Text} }
	if name.length == 0 { name = g.name } // a group keeps a name
	if name_equal(g.name, name) || !apply { return {revision = g.revision} }
	t, err := clone_tree(d, s, false)
	if err != .None { return {err = err} }
	for &other in t.groups { if other.id == g.id { other.name = name } }
	return commit_tree(d, s, t, actor)
}

// scaled_rect maps r, inside the rectangle from, to its place inside to.
scaled_rect :: proc(r, from, to: Box_Rect) -> Box_Rect {
	if from.width == to.width && from.height == to.height {
		return {i32(i64(r.x) + i64(to.x) - i64(from.x)), i32(i64(r.y) + i64(to.y) - i64(from.y)), r.width, r.height}
	}
	mapx :: proc(v: i64, from, to: Box_Rect) -> i64 {
		return i64(to.x) + (v - i64(from.x)) * i64(to.width) / max(i64(from.width), 1)
	}
	mapy :: proc(v: i64, from, to: Box_Rect) -> i64 {
		return i64(to.y) + (v - i64(from.y)) * i64(to.height) / max(i64(from.height), 1)
	}
	x0, x1 := mapx(i64(r.x), from, to), mapx(i64(r.x) + i64(r.width), from, to)
	y0, y1 := mapy(i64(r.y), from, to), mapy(i64(r.y) + i64(r.height), from, to)
	return {i32(x0), i32(y0), i32(max(x1 - x0, 1)), i32(max(y1 - y0, 1))}
}

// group_member_rects writes the targets and new rectangles that move or
// scale a group's objects from its bounds to rect.
group_member_rects :: proc(d: ^Deck, s: ^Slide, group: dagda.Object_Id, rect: Box_Rect, targets: []dagda.Action_Target, rects: []Box_Rect) -> (n: int, err: Error) {
	from, ok := group_bounds(d, s, group)
	if !ok { return 0, .Unknown_Object }
	leaves: [MAX_LAYERS]dagda.Object_Id
	for id in leaves[:group_leaves(s, group, leaves[:])] {
		if n >= len(targets) { return n, .Invalid_Position }
		_, revision := object_revision(d, id)
		r, _ := object_rect(d, s, id)
		targets[n], rects[n] = {id, revision}, scaled_rect(r, from, rect)
		n += 1
	}
	return n, .None
}

// check_group_rect is check_box_rect for a group.
check_group_rect :: proc(d: ^Deck, target: dagda.Action_Target, rect: Box_Rect) -> Commit_Result {
	s, g := group_slide(d, target.id)
	if g == nil || !is_group(s, g.id) { return {err = .Unknown_Object} }
	if g.revision != target.base_revision { return {revision = g.revision, err = .Stale_Revision} }
	sw, sh := slide_dimensions(d)
	if !valid_rect_in(rect, sw, sh) { return {revision = g.revision, err = .Invalid_Position} }
	bounds, _ := group_bounds(d, s, g.id)
	if bounds != rect && group_any_locked(s, g.id) { return {revision = g.revision, err = .Object_Locked} }
	targets: [MAX_LAYERS]dagda.Action_Target
	rects: [MAX_LAYERS]Box_Rect
	n, err := group_member_rects(d, s, g.id, rect, targets[:], rects[:])
	if err != .None { return {revision = g.revision, err = err} }
	for i in 0 ..< n {
		if c := check_box_rect(d, targets[i], rects[i]); c.err != .None { return {revision = g.revision, err = c.err} }
	}
	return {revision = g.revision}
}

// set_group_rect moves or resizes a group to rect in one undo step,
// scaling every object in it.
set_group_rect :: proc(d: ^Deck, target: dagda.Action_Target, rect: Box_Rect, actor: Actor) -> Commit_Result {
	check := check_group_rect(d, target, rect)
	if check.err != .None { return check }
	s, g := group_slide(d, target.id)
	res := group_geometry(d, s.id, []dagda.Action_Target{target}, []Box_Rect{rect}, actor)
	if res.err == .None { res.revision = g.revision }
	return res
}

// group_restack moves an object or group one place forward or backward,
// or to the front or back, among the children of the group holding it (or
// of the slide), as one undo step. A group moves with all its objects and
// a move never enters or leaves a group.
group_restack :: proc(d: ^Deck, slide: Slide_Id, id: dagda.Object_Id, op: Restack_Op, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if !is_group(s, id) && layer_index(s, id) < 0 { return {err = .Unknown_Object} }
	parent := group_of(s, id)
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := group_children(s, parent, kids[:])
	at := -1
	for k, i in kids[:n] { if k == id { at = i } }
	if at < 0 { return {err = .Unknown_Object} }
	to := at
	switch op {
	case .Forward:  to = min(at + 1, n - 1)
	case .Backward: to = max(at - 1, 0)
	case .Front:    to = n - 1
	case .Back:     to = 0
	}
	if to == at { return {revision = s.layer_revision} }
	moving: [MAX_LAYERS]dagda.Object_Id
	for leaf in moving[:expand_groups(s, []dagda.Object_Id{id}, moving[:])] {
		if slide_object_locked(s, leaf) { return {err = .Object_Locked, revision = s.layer_revision} }
	}
	moved := kids[at]
	if to > at { copy(kids[at:to], kids[at + 1:to + 1]) } else { copy(kids[to + 1:at + 1], kids[to:at]) }
	kids[to] = moved
	// The children's objects, in their new order, take the places their
	// objects held.
	order: [MAX_LAYERS]dagda.Object_Id
	on := 0
	for k in kids[:n] {
		block: [MAX_LAYERS]dagda.Object_Id
		bn := expand_groups(s, []dagda.Object_Id{k}, block[:])
		for leaf in block[:bn] { if on < len(order) { order[on] = leaf; on += 1 } }
	}
	if !prepare_layers(s, d.allocator, 0) { return {err = .Alloc_Failed} }
	t, err := clone_tree(d, s, true)
	if err != .None { return {err = err} }
	next := 0
	for &slot in t.layers {
		in_parent := parent == 0 || group_contains(s, parent, slot)
		if !in_parent || next >= on { continue }
		slot = order[next]
		next += 1
	}
	return commit_tree(d, s, t, actor)
}

// group_move moves an object or group to another place in the slide's
// tree as one undo step, as dragging a Selection Pane row does: into
// group parent (0 for the slide itself), at position `at` among parent's
// other children counted back to front (0 puts it behind them all, their
// count in front of them all). Its objects keep their order and take that
// place in the stacking order. A group cannot move into itself or a group
// inside it. A locked object does not move, nor does any object whose
// place in the stacking order the move would shift past a locked one. A
// group the move leaves with no objects goes. With apply false only the
// checks run.
group_move :: proc(d: ^Deck, slide: Slide_Id, id, parent: dagda.Object_Id, place: int, actor: Actor, apply := true) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	moved_is_group := is_group(s, id)
	if !moved_is_group && (layer_index(s, id) < 0 || !layer_visible(s, id)) { return {err = .Unknown_Object} }
	if parent != 0 && (!is_group(s, parent) || parent == id || group_contains(s, id, parent)) {
		return {err = .Invalid_Position, revision = s.layer_revision}
	}
	moving: [MAX_LAYERS]dagda.Object_Id
	mn := expand_groups(s, []dagda.Object_Id{id}, moving[:])
	for leaf in moving[:mn] {
		if slide_object_locked(s, leaf) { return {err = .Object_Locked, revision = s.layer_revision} }
	}
	in_block :: proc(block: []dagda.Object_Id, id: dagda.Object_Id) -> bool {
		for b in block { if b == id { return true } }
		return false
	}

	// The new parent's other children, back to front.
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	kn := 0
	{
		all: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
		for k in all[:group_children(s, parent, all[:])] {
			if k != id { kids[kn] = k; kn += 1 }
		}
	}
	at := clamp(place, 0, kn)

	// The other objects in their order, and the moving ones put in at
	// the place of the child they go behind (or in front of the last).
	rest: [MAX_LAYERS]dagda.Object_Id
	rn := 0
	for i in 0 ..< layer_count(s) {
		leaf := layer_id(s, i)
		if !in_block(moving[:mn], leaf) { rest[rn] = leaf; rn += 1 }
	}
	pos := -1
	if kn > 0 {
		block: [MAX_LAYERS]dagda.Object_Id
		bn := expand_groups(s, []dagda.Object_Id{kids[min(at, kn - 1)]}, block[:])
		for leaf, i in rest[:rn] {
			if !in_block(block[:bn], leaf) { continue }
			if at < kn { pos = i; break }
			pos = i + 1
		}
	}
	if pos < 0 {
		// Nothing else there: the objects stay where they are.
		pos = rn
		for i in 0 ..< layer_count(s) {
			if in_block(moving[:mn], layer_id(s, i)) { pos = i; break }
		}
		pos = min(pos, rn)
	}
	order: [MAX_LAYERS]dagda.Object_Id
	on := 0
	for i in 0 ..= rn {
		if i == pos { for leaf in moving[:mn] { order[on] = leaf; on += 1 } }
		if i < rn { order[on] = rest[i]; on += 1 }
	}
	restacked := false
	for i in 0 ..< on {
		if order[i] == layer_id(s, i) { continue }
		restacked = true
		// A locked object keeps its place in the stacking order.
		if slide_object_locked(s, order[i]) { return {err = .Object_Locked, revision = s.layer_revision} }
	}
	reparented := group_of(s, id) != parent
	if !restacked && !reparented { return {revision = s.layer_revision} }
	if !apply { return {revision = s.layer_revision} }

	if restacked && !prepare_layers(s, d.allocator, 0) { return {err = .Alloc_Failed} }
	t, err := clone_tree(d, s, restacked)
	if err != .None { return {err = err} }
	if restacked {
		clear(&t.layers)
		append(&t.layers, ..order[:on])
	}
	tree_set_parent(&t, id, parent)
	// A group left with no object goes, innermost first.
	for _ in 0 ..= len(t.groups) {
		dropped := false
		for i := len(t.groups) - 1; i >= 0; i -= 1 {
			gid := t.groups[i].id
			used := false
			for link in t.links { if link.group == gid && layer_index(s, link.object) >= 0 { used = true; break } }
			if !used { for other in t.groups { if other.parent == gid { used = true; break } } }
			if !used {
				ordered_remove(&t.groups, i)
				dropped = true
			}
		}
		if !dropped { break }
	}
	return commit_tree(d, s, t, actor)
}

// prune_tree_item builds the .Tree item a delete of ids adds: their links
// go, and so does every group left with no objects.
prune_tree_item :: proc(d: ^Deck, s: ^Slide, removed: []dagda.Object_Id) -> (item: Object_Edit, needed: bool, err: Error) {
	if len(s.groups) == 0 { return }
	t := clone_tree(d, s, false) or_return
	gone :: proc(removed: []dagda.Object_Id, id: dagda.Object_Id) -> bool {
		for r in removed { if r == id { return true } }
		return false
	}
	for i := len(t.links) - 1; i >= 0; i -= 1 {
		if gone(removed, t.links[i].object) { ordered_remove(&t.links, i) }
	}
	// Groups left with no object, innermost first, go too.
	for _ in 0 ..= len(t.groups) {
		dropped := false
		for i := len(t.groups) - 1; i >= 0; i -= 1 {
			gid := t.groups[i].id
			used := false
			for link in t.links { if link.group == gid && layer_index(s, link.object) >= 0 { used = true; break } }
			if !used { for other in t.groups { if other.parent == gid { used = true; break } } }
			if !used {
				ordered_remove(&t.groups, i)
				dropped = true
			}
		}
		if !dropped { break }
	}
	if len(t.groups) == len(s.groups) && len(t.links) == len(s.group_links) {
		free_group_tree(t)
		return {}, false, .None
	}
	return {kind = .Tree, tree = t, hash = tree_hash(s, false)}, true, .None
}

// --- Copies ---

// reserve_slide_groups gives groups and links room for a copy of src's.
reserve_slide_groups :: proc(d: ^Deck, src: ^Slide, groups: ^[dynamic]Slide_Group, links: ^[dynamic]Group_Link) -> bool {
	groups.allocator, links.allocator = d.allocator, d.allocator
	if len(src.groups) == 0 { return true }
	return reserve(groups, len(src.groups)) == nil && reserve(links, len(src.group_links)) == nil && reserve_shape_ids(d, len(src.groups))
}

// copy_slide_groups fills groups and links, reserved by
// reserve_slide_groups, with a copy of src's groups under new IDs. Each
// object ID in old maps to the one at the same place in new; links whose
// object does not map, and groups left with nothing, are left out. Nothing
// here allocates.
copy_slide_groups :: proc(d: ^Deck, src: ^Slide, groups: ^[dynamic]Slide_Group, links: ^[dynamic]Group_Link, old, new: []dagda.Object_Id, revision: dagda.Revision) {
	if len(src.groups) == 0 { return }
	map_object :: proc(old, new: []dagda.Object_Id, id: dagda.Object_Id) -> dagda.Object_Id {
		for o, i in old { if o == id && i < len(new) { return new[i] } }
		return 0
	}
	group_ids: [MAX_SLIDE_GROUPS]dagda.Object_Id
	fresh: [MAX_SLIDE_GROUPS]dagda.Object_Id
	gn := 0
	for &g in src.groups {
		if gn >= MAX_SLIDE_GROUPS || !is_group(src, g.id) { continue }
		id := fresh_shape_id(d)
		d.shape_ids[u64(id)] = true
		d.shape_cursor = u64(id) + 1
		group_ids[gn], fresh[gn] = g.id, id
		gn += 1
	}
	for link in src.group_links {
		object := map_object(old, new, link.object)
		group := map_object(group_ids[:gn], fresh[:gn], link.group)
		if object != 0 && group != 0 && len(links) < cap(links) { append(links, Group_Link{object = object, group = group, size = link.size}) }
	}
	for &g in src.groups {
		id := map_object(group_ids[:gn], fresh[:gn], g.id)
		if id == 0 || len(groups) >= cap(groups) { continue }
		append(groups, Slide_Group{id = id, parent = map_object(group_ids[:gn], fresh[:gn], g.parent), revision = revision, name = g.name, stack = g.stack, frame = g.frame, size = g.size})
	}
}
