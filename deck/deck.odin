// Package deck is VisiDeck's headless document model: an in-memory
// deck of slides with title and body boxes and plain-text speaker notes. Canvas, outline and driver
// front ends are meant to call this one model; none of them lives
// here, and the package depends only on Dagda's core identity types.
//
// Size. A deck holds between MIN_SLIDES and MAX_SLIDES slides. init
// makes one of SLIDE_COUNT slides, add_slide appends one at a time,
// duplicate_slide inserts a copy after its source, and delete_slide
// removes any slide while at least one other remains.
//
// Fields. Titles, bodies and speaker notes have distinct roles. The body is free text of any number of lines,
// separated by "\n", and may be empty. Each field is its own object:
// its own ID, its own revision, its own entries in the undo history.
// Everything that reads or changes text (snapshot, target_of, preview,
// commit, undo) works on a field by its ID, whichever kind it is. The
// types are named for the title, which came first: a Title_Snapshot of
// a body is that body's snapshot, and its object.role says which it is.
//
// Identity. Every slide and field gets an ID when it is created
// and keeps it for the deck's lifetime. Reordering slides changes their
// order and nothing else, and adding a slide changes no existing ID.
// Slide and title IDs grow from the bottom, body IDs from the top, and
// notes IDs descend from the midpoint. All four share one ID space.
//
// Revisions. Each field carries its own revision, advanced by every
// real change to that field (commit or undo). A dagda.Action_Target
// names a field and the revision the caller last saw, so a proposal
// goes stale only when that same field changes: editing a slide's body
// does not stale a target for its title. The deck also carries
// one revision advanced by every change of any kind, which gives
// observers a total order.
//
// History. Every real commit records who made it. Undo is per author:
// it reverts that author's most recent change, to a title or a body,
// and refuses when that field has since been changed by anything else. An agent acting for
// an author passes that author's ID with Origin.Agent, so it shares
// the author's undo history while staying distinguishable.
//
// Deletes share the author's undo stack with text edits. Adding,
// duplicating and reordering slides leave that stack unchanged.
//
// Text ownership. The deck owns all committed text and all history
// text. Input strings are copied before a call returns and may be
// reused or freed immediately. Returned text is borrowed unless the
// type says otherwise (see Title_Snapshot and Preview).
//
// Threading. A deck is not synchronised. Call it from one thread.
package deck

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

// SLIDE_COUNT is how many slides init creates. MIN_SLIDES and MAX_SLIDES
// bound how many a deck can hold, in memory and in a saved document.
//
// MAX_SLIDES bounds in-memory storage. The format has a u32 count;
// readers with a smaller limit return Unsupported_Slide_Count.
//
// Arrays this package returns by value (slide_order, the upcoming ID
// lists, parse) are MAX_SLIDES long; only the first count entries mean
// anything.
SLIDE_COUNT :: 2
MIN_SLIDES :: 1
MAX_SLIDES :: 200
MAX_OBSERVERS :: 4

// Semantic role of a slide's title, as reported in dagda.Object_Info.
ROLE_TITLE :: "slide.title"
// Semantic role of a slide's body.
ROLE_BODY :: "slide.body"

// Semantic role of a slide's speaker notes.
ROLE_NOTES :: "slide.notes"
NOTES_ID_START :: u64(1) << 63

MAX_IDS :: 4 * MAX_SLIDES

Slide_Id :: distinct u64

// Author_Id says whose work a change is: the person or participant
// whose undo history it belongs to.
Author_Id :: distinct u64

// Origin says how a change was produced. It is independent of the
// author: a local agent renaming a title for the desktop author is
// that author's change with Origin.Agent.
Origin :: enum {
	Human,
	Agent,
}

Actor :: struct {
	author: Author_Id,
	origin: Origin,
}

Error :: enum {
	None,
	Unknown_Slide,
	Unknown_Role,
	Unknown_Object,
	Stale_Revision,
	Invalid_Text,
	Invalid_Position,
	Invalid_Theme,
	Nothing_To_Undo,
	Undo_Conflict,
	Nothing_To_Redo,
	Redo_Conflict,
	Alloc_Failed,
	// The deck already holds MAX_SLIDES slides.
	Deck_Full,
	Picture_Too_Large,
	Last_Slide,
	// The object is locked against moving, resizing, restacking and deleting.
	Object_Locked,
	// The layout is its master's only one; a master keeps at least one.
	Last_Layout,
	// No comment thread or message has this ID.
	Unknown_Comment,
	// Only a message's author may edit or delete it.
	Not_Comment_Author,
	// A comment needs some text.
	Empty_Comment,
	// A comment is longer than MAX_COMMENT_TEXT_LEN bytes.
	Comment_Too_Long,
	// A comment's author ID or name is not valid (see valid_comment_person).
	Invalid_Author,
}

// Text and revision belong to the field. Only title and body have a box.
Title :: struct {
	format: Formatting,
	info:     dagda.Object_Info,
	revision: dagda.Revision,
	text:     []u8,
	rect:     Box_Rect,
}

Field :: Title

Slide :: struct {
	layer_revision:      dagda.Revision,
	layers:              [dynamic]dagda.Object_Id, // back to front; nil uses the legacy order
	boxes:               [dynamic]Text_Box,
	layout:              Slide_Layout,
	layout_id:           Layout_Id,
	hidden:              bool,
	show_master_shapes:  bool,
	background:          Background,
	has_footer_override: bool,
	footer:              Header_Footer,
	unknown_ext:         []u8,
	// The slide's placeholders keyed by (kind, index). A live slide always
	// holds at least two entries: TITLE_SLOT is its primary title and
	// BODY_SLOT its primary body (body, subtitle or object). Either may be
	// absent (present = false) on a layout without it, such as Blank; it
	// then keeps its ID as a stand-in so the slide's identity and rail row
	// stay put, and is neither drawn nor saved. Further placeholders, such
	// as the second column of Two Content, follow and are always present.
	placeholders:        [dynamic]Slide_Placeholder,
	shapes:              [dynamic]Shape,
	// The slide's groups and which group holds each grouped object (#85);
	// see groups.odin. Empty on a slide with no groups.
	groups:              [dynamic]Slide_Group,
	group_links:         [dynamic]Group_Link,
	id:                  Slide_Id,
	notes:               Field,
}

TITLE_SLOT :: 0
BODY_SLOT :: 1
FIRST_EXTRA_SLOT :: 2

// title_field and body_field are the slide's primary title and body fields.
title_field :: proc{title_field_p, title_field_v}
body_field :: proc{body_field_p, body_field_v}
// title_ph and body_ph are the same entries with their placeholder data.
title_ph :: proc{title_ph_p, title_ph_v}
body_ph :: proc{body_ph_p, body_ph_v}

title_field_p :: #force_inline proc(s: ^Slide) -> ^Field { return &s.placeholders[TITLE_SLOT].field }
title_field_v :: #force_inline proc(s: Slide) -> ^Field { return &s.placeholders[TITLE_SLOT].field }
body_field_p :: #force_inline proc(s: ^Slide) -> ^Field { return &s.placeholders[BODY_SLOT].field }
body_field_v :: #force_inline proc(s: Slide) -> ^Field { return &s.placeholders[BODY_SLOT].field }
title_ph_p :: #force_inline proc(s: ^Slide) -> ^Slide_Placeholder { return &s.placeholders[TITLE_SLOT] }
title_ph_v :: #force_inline proc(s: Slide) -> ^Slide_Placeholder { return &s.placeholders[TITLE_SLOT] }
body_ph_p :: #force_inline proc(s: ^Slide) -> ^Slide_Placeholder { return &s.placeholders[BODY_SLOT] }
body_ph_v :: #force_inline proc(s: Slide) -> ^Slide_Placeholder { return &s.placeholders[BODY_SLOT] }

// extra_placeholders are the slide's placeholders after its primary title and body.
extra_placeholders :: proc{extra_placeholders_p, extra_placeholders_v}
extra_placeholders_p :: proc(s: ^Slide) -> []Slide_Placeholder {
	return len(s.placeholders) > FIRST_EXTRA_SLOT ? s.placeholders[FIRST_EXTRA_SLOT:] : nil
}
extra_placeholders_v :: proc(s: Slide) -> []Slide_Placeholder {
	return len(s.placeholders) > FIRST_EXTRA_SLOT ? s.placeholders[FIRST_EXTRA_SLOT:] : nil
}

placeholder_meta :: proc(ph: ^Slide_Placeholder) -> Placeholder_Meta {
	return {present = ph.present, kind = ph.kind, index = ph.index, has_rect = ph.has_rect, body_props = ph.body_props, locked = ph.locked, hidden = ph.hidden}
}

set_placeholder_meta :: proc(ph: ^Slide_Placeholder, m: Placeholder_Meta) {
	ph.present, ph.kind, ph.index, ph.has_rect = m.present, m.kind, m.index, m.has_rect
	ph.body_props, ph.locked, ph.hidden = m.body_props, m.locked, m.hidden
}

// placeholder_of_field is the slide placeholder that owns field, or nil
// when field is not one of the slide's placeholders.
placeholder_of_field :: proc(s: ^Slide, field: ^Field) -> ^Slide_Placeholder {
	if s == nil || field == nil { return nil }
	for &ph in s.placeholders {
		if &ph.field == field { return &ph }
	}
	return nil
}

// placeholder_slot is the index in s.placeholders of the placeholder with
// this field ID, or -1.
placeholder_slot :: proc(s: ^Slide, id: dagda.Object_Id) -> int {
	if s == nil || id == 0 { return -1 }
	for ph, k in s.placeholders {
		if ph.field.info.id == id { return k }
	}
	return -1
}

// placeholder_by_id is the slide placeholder with this field ID, or nil.
placeholder_by_id :: proc(s: ^Slide, id: dagda.Object_Id) -> ^Slide_Placeholder {
	if s == nil || id == 0 { return nil }
	for &ph in s.placeholders {
		if ph.field.info.id == id { return &ph }
	}
	return nil
}

// free_placeholders releases every placeholder's text, formatting and
// extension bytes and the list itself.
free_placeholders :: proc(s: ^Slide, alloc: mem.Allocator) {
	for ph in s.placeholders { free_slide_placeholder(ph, alloc) }
	delete(s.placeholders)
	s.placeholders = nil
}

// free_slide_contents releases everything a slide owns. The slide is
// left with dangling storage; callers reset or discard it.
free_slide_contents :: proc(s: ^Slide, alloc: mem.Allocator) {
	free_text_boxes(s, alloc)
	for sh in s.shapes { free_shape(sh, alloc) }
	delete(s.shapes)
	free_placeholders(s, alloc)
	free_slide_groups(s)
	free_header_footer(s.footer, alloc)
	free_format(s.notes.format)
	delete(s.notes.text, alloc)
	delete(s.unknown_ext, alloc)
}

// new_placeholders makes the two primary entries of a slide's list.
new_placeholders :: proc(alloc: mem.Allocator, extra := 0) -> (list: [dynamic]Slide_Placeholder, ok: bool) {
	list.allocator = alloc
	if reserve(&list, FIRST_EXTRA_SLOT + extra) != nil { return nil, false }
	append(&list, Slide_Placeholder{field = {info = {role = ROLE_TITLE}}, kind = .Title, index = 0})
	append(&list, Slide_Placeholder{field = {info = {role = ROLE_BODY}}, kind = .Body, index = 1})
	return list, true
}

// A removed slide owns its fields while its delete is undoable.
Deleted_Slide :: struct {
	slide: Slide,
	index: int,
	previous, next: Slide_Id,
}

// One undoable change. A delete names its slide in object and records
// deck revisions. A commit names its field and records field revisions.
// A commit owns the field's prior text in before.
Change :: struct {
	group: Object_Group,
	layer: Layer_Change,
	point_sizes: [2]u16,
	inserted: Slide_State,
	move: Slide_Move,
	format: Formatting,
	layout: Layout_Change,
	slide_hidden: Slide_Hidden_Change,
	background: Background_Change,
	header_footer: Header_Footer_Change,
	theme: Theme_Change,
	font: [2]u8,
	shape: Shape_Change,
	guide: Guide_Change,
	master: Master_Change,
	comment: Comment_Change,
	slide_size: Slide_Size_Change,
	reflows: [dynamic]Object_Group, // stack layouts the change brought about (stack.odin)
	batch:           u64, // non-zero: one undo step with the author's other entries of this batch (batch.odin)
	kind:            Change_Kind,
	actor:           Actor,
	object:          dagda.Object_Id,
	before_revision: dagda.Revision,
	after_revision:  dagda.Revision,
	before:          []u8,
	geometry:        bool,
	before_rect:     Box_Rect,
	before_meta:     Placeholder_Meta,
}

// One undone change that redo can reapply. text is the field's text
// from before the undo, owned by the deck until the change is redone,
// superseded by a new commit of the same author, or the deck is
// destroyed. expected_revision is the field's revision right after
// the undo: redo applies only while the field is still there.
Redo_Entry :: struct {
	group: Object_Group,
	layer: Layer_Change,
	point_sizes: [2]u16,
	move: Slide_Move,
	format: Formatting,
	layout: Layout_Change,
	slide_hidden: Slide_Hidden_Change,
	background: Background_Change,
	header_footer: Header_Footer_Change,
	theme: Theme_Change,
	font: [2]u8,
	expected_slide: Slide_State,
	shape: Shape_Change,
	guide: Guide_Change,
	master: Master_Change,
	comment: Comment_Change,
	slide_size: Slide_Size_Change,
	batch:             u64, // as Change.batch
	kind:              Change_Kind,
	geometry:          bool,
	rect, expected_rect: Box_Rect,
	meta, expected_meta: Placeholder_Meta,
	actor:             Actor,
	object:            dagda.Object_Id,
	expected_revision: dagda.Revision,
	before_revision:   dagda.Revision,
	after_revision:    dagda.Revision,
	expected_text_len: int,
	expected_hash:     u64,
	text:              []u8,
}

// text_hash identifies the text an undo left behind, so redo can
// recognise that state again after its revision has been renumbered
// by a later undo or redo of the same field.
text_hash :: proc(text: []u8) -> u64 {
	h: u64 = 14695981039346656037
	for b in text {
		h = (h ~ u64(b)) * 1099511628211
	}
	return h
}

// Change_Info describes one history entry without exposing its text.
Change_Info :: struct {
	batch:           u64, // non-zero for a change undone with others as one step (batch.odin)
	kind:            Change_Kind,
	actor:           Actor,
	object:          dagda.Object_Id,
	before_revision: dagda.Revision,
	after_revision:  dagda.Revision,
}

Change_Kind :: enum {
	Commit,
	Undo,
	Redo,
	Reorder,
	Add_Slide,
	Duplicate_Slide,
	Delete_Slide,
	Shape_Edit,
	Layer_Edit, Box_Size,
	Layout,
	Slide_Hidden,
	Background,
	Header_Footer,
	Theme, Default_Font, Group,
	Guides,
	Master,
	Comment,
	Slide_Size,
}

// Borrowed view of one committed field, a title or a body; object.role
// says which. text points into the deck: it stays valid until the next
// successful commit or undo of that field, slide deletion, load or destroy. Copy it to keep
// it longer. Reordering slides, adding a slide and changes to other
// fields, the same slide's other field included, do not invalidate it.
Title_Snapshot :: struct {
	slide:    Slide_Id,
	object:   dagda.Object_Info,
	revision: dagda.Revision,
	text:     string,
	rect:     Box_Rect,
}

Field_Snapshot :: Title_Snapshot

// One change, delivered to observers after it has been applied.
// actor is who made the change (for an undo, who asked for it).
// title is the changed field after the change, a title or a body as
// title.object.role says, with the same borrowing rule as
// Title_Snapshot; it is zero for a reorder, which reports the moved
// slide in slide instead. For an added slide, slide is the new slide
// and title is its title; its body is empty and is found with
// find_body. For a duplicated slide, slide is the copy and title is the
// copy's title; its body, a copy of the original's, is found with
// find_body, and the original is the slide before it in slide_order.
// A delete reports the removed slide ID with a zero title. Undo of a
// delete reports the restored slide and a snapshot of its title.
Event :: struct {
	kind:          Change_Kind,
	deck_revision: dagda.Revision,
	actor:         Actor,
	slide:         Slide_Id,
	title:         Title_Snapshot,
	shape:         dagda.Object_Id,
}

// Observers are called synchronously, in registration order, exactly
// once per applied change. An observer must not call back into the
// deck to change it (commit, undo, move_slide, add_slide,
// duplicate_slide, delete_slide, add_observer, remove_observer, destroy).
Observer :: #type proc(user_data: rawptr, event: Event)

Observer_Slot :: struct {
	callback:  Observer,
	user_data: rawptr,
}

// Storage is owned by the deck from init until destroy. The first
// count entries of order are in use. A zero slide ID marks a free
// storage slot. Each live slide stays in its slot until removed.
Deck :: struct {
	theme:        Theme,
	masters:      [dynamic]Master,
	footer:       Header_Footer,
	guides:           [dynamic]Guide,
	comments:         Comments,
	grid_spacing:     i32,
	slide_width:      i32,
	slide_height:     i32,
	unknown_sections: [dynamic]Unknown_Section,
	fonts:        Font_Table,
	links:        Link_Pool, // the URLs text links open (links.odin)
	pictures:     [dynamic]Picture,
	shape_cursor: u64,
	shape_ids:    map[u64]bool, // reserved for the lifetime of this document
	retired_ids:  map[u64]bool, // slide and field IDs retained after undoing an insertion
	allocator:    mem.Allocator,
	revision:     dagda.Revision,
	count:        int,
	slides:       [MAX_SLIDES]Slide,
	order:        [MAX_SLIDES]Slide_Id,
	history:      [dynamic]Change,
	deleted:      [dynamic]Deleted_Slide,
	redo:         [dynamic]Redo_Entry,
	observers:    [MAX_OBSERVERS]Observer_Slot,
	batch_cursor: u64, // the last batch ID handed out (batch.odin)
	batch_fonts:  [dynamic]Batch_Fonts, // families batches added (batch.odin)
}

// An owned copy of proposed text for one title. It shares no storage
// with the deck or with the caller's input, and nothing in the deck
// refers to it: release it with preview_destroy when done. text is
// valid until then, whatever happens to the deck in between.
Preview :: struct {
	target:    dagda.Action_Target,
	text:      string,
	storage:   []u8,
	allocator: mem.Allocator,
}

// revision is the title's current revision after the call. On
// Stale_Revision that is the revision to inspect and retry against.
// It is zero when the object is unknown. changed is false for a
// rejected commit and for a commit of the text already there.
Commit_Result :: struct {
	err:      Error,
	revision: dagda.Revision,
	changed:  bool,
}

// For text undo, object names the field and revision is its current
// revision (zero if deleted). For delete undo, they name the slide
// and the deck revision. Both are zero on Nothing_To_Undo.
Undo_Result :: struct {
	restored_slide: Slide_Id, // populated when replay brings a slide back
	err:      Error,
	object:   dagda.Object_Id,
	revision: dagda.Revision,
}

Redo_Result :: Undo_Result

clone_text :: proc(text: string, allocator: mem.Allocator) -> ([]u8, Error) {
	if !utf8.valid_string(text) {
		return nil, .Invalid_Text
	}
	storage, err := make([]u8, len(text), allocator)
	if err != nil {
		return nil, .Alloc_Failed
	}
	copy(storage, text)
	return storage, .None
}

// init builds a deck of SLIDE_COUNT slides in the given order, each
// with a title holding a copy of the matching string and an empty
// body. Slide, title and body IDs are assigned here and never change:
// slides 1 and 3, titles 2 and 4, and the two highest IDs there are
// for the bodies. On failure nothing
// stays allocated and the deck is left zeroed.
init :: proc(deck: ^Deck, titles: [SLIDE_COUNT]string, allocator := context.allocator) -> Error {
	deck^ = {}
	texts: [SLIDE_COUNT][]u8
	for text, i in titles {
		storage, err := clone_text(text, allocator)
		if err != .None {
			for j in 0 ..< i {
				delete(texts[j], allocator)
			}
			return err
		}
		texts[i] = storage
	}
	master, master_err := build_default_master(.Office_Light, 0, 0, nil, allocator, extended = true)
	if master_err != .None {
		for j in 0 ..< SLIDE_COUNT {
			delete(texts[j], allocator)
		}
		return master_err
	}
	masters := make([dynamic]Master, 0, 1, allocator)
	if reserve(&masters, 1) != nil {
		free_master(master, allocator)
		delete(masters)
		for j in 0 ..< SLIDE_COUNT {
			delete(texts[j], allocator)
		}
		return .Alloc_Failed
	}
	append(&masters, master)
	lists: [SLIDE_COUNT][dynamic]Slide_Placeholder
	for i in 0 ..< SLIDE_COUNT {
		list, ok := new_placeholders(allocator)
		if !ok {
			for j in 0 ..< i { delete(lists[j]) }
			free_masters(&masters, allocator)
			for j in 0 ..< SLIDE_COUNT { delete(texts[j], allocator) }
			return .Alloc_Failed
		}
		lists[i] = list
	}

	deck.allocator = allocator
	deck.masters = masters
	deck.guides.allocator = allocator
	deck.slide_width = SLIDE_WIDTH_EMU
	deck.slide_height = SLIDE_HEIGHT_EMU
	deck.history = make([dynamic]Change, 0, 0, allocator)
	deck.deleted.allocator = allocator
	deck.redo = make([dynamic]Redo_Entry, 0, 0, allocator)
	next_id: u64 = 1
	for i in 0 ..< SLIDE_COUNT {
		slide := &deck.slides[i]
		slide.id = Slide_Id(next_id)
		slide.placeholders = lists[i]
		title_field(slide).info = {id = dagda.Object_Id(next_id + 1), role = ROLE_TITLE}
		title_field(slide).text = texts[i]
		slide.layout = i == 0 ? .Title_Slide : .Title_and_Content
		slide.layout_id = layout_id_for_preset(deck, slide.layout)
		slide.show_master_shapes = true
		slide.background = {kind = .Inherit}
		set_placeholder_meta(title_ph(slide), {present = true, kind = .Title, index = 0, has_rect = false})
		set_placeholder_meta(body_ph(slide), {present = true, kind = slide.layout == .Title_Slide ? .Subtitle : .Body, index = 1, has_rect = false})
		placement := layout_placement(slide.layout)
		title_field(slide).rect, body_field(slide).rect = placement.title, placement.body
		slide.notes.info = {id = dagda.Object_Id(NOTES_ID_START - u64(i)), role = ROLE_NOTES}
		body_field(slide).info = {id = dagda.Object_Id(max(u64) - u64(i)), role = ROLE_BODY}
		deck.order[i] = slide.id
		next_id += 2
	}
	deck.count = SLIDE_COUNT
	return .None
}

clear_history :: proc(deck: ^Deck) {
	for change in deck.history {
		free_group(deck, change.group)
		free_reflows(deck, change.reflows)
		free_shape_change(change.shape, deck.allocator)
		free_layout_change(change.layout, deck.allocator)
		free_background_change(change.background)
		free_header_footer_change(change.header_footer, deck.allocator)
		free_master_change(change.master, deck.allocator)
		free_comment_change(change.comment, deck.allocator)
		free_format(change.format)
		delete(change.before, deck.allocator)
	}
	for removed in deck.deleted {
		free_removed_slide(deck, removed.slide)
	}
	clear(&deck.history)
	clear(&deck.deleted)
}

destroy :: proc(deck: ^Deck) {
	for asset in deck.pictures { release_picture(asset, deck.allocator) }
	delete(deck.pictures)
	free_masters(&deck.masters, deck.allocator)
	free_header_footer(deck.footer, deck.allocator)
	delete(deck.guides)
	free_comments(&deck.comments, deck.allocator)
	free_unknown_sections(&deck.unknown_sections, deck.allocator)
	delete(deck.shape_ids)
	delete(deck.retired_ids)
	for &slide in deck.slides {
		free_slide_contents(&slide, deck.allocator)
	}
	clear_history(deck)
	delete(deck.deleted)
	delete(deck.history)
	for entry in deck.redo {
		free_group(deck, entry.group)
		free_shape_change(entry.shape, deck.allocator)
		free_layout_change(entry.layout, deck.allocator)
		free_background_change(entry.background)
		free_header_footer_change(entry.header_footer, deck.allocator)
		free_master_change(entry.master, deck.allocator)
		free_comment_change(entry.comment, deck.allocator)
		free_format(entry.format)
		delete(entry.text, deck.allocator)
	}
	delete(deck.redo)
	free_batch_fonts(deck)
	free_link_pool(&deck.links)
	deck^ = {}
}

// Callers have already checked capacity.
free_slide_slot :: proc(deck: ^Deck) -> ^Slide {
	for &slide in deck.slides {
		if slide.id == 0 {
			return &slide
		}
	}
	unreachable()
}

slide_by_id :: proc(deck: ^Deck, id: Slide_Id) -> ^Slide {
	for &slide in deck.slides {
		if id != 0 && slide.id == id {
			return &slide
		}
	}
	return nil
}

slide_by_title :: proc(deck: ^Deck, id: dagda.Object_Id) -> ^Slide {
	for &slide in deck.slides {
		if id != 0 && slide.id != 0 && title_field(&slide).info.id == id {
			return &slide
		}
	}
	return nil
}

// field_by_id finds the title or body with this ID and the slide that
// owns it. Both are nil when no field has it.
field_by_id :: proc(deck: ^Deck, id: dagda.Object_Id) -> (^Slide, ^Field) {
	if id == 0 { return nil, nil }
	for &slide in deck.slides {
		if slide.id == 0 { continue }
		if title_field(&slide).info.id == id {
			return &slide, title_field(&slide)
		}
		if body_field(&slide).info.id == id {
			return &slide, body_field(&slide)
		}
		if deck.shape_ids[u64(id)] {
			if box := text_box(&slide, id); box != nil && box.live { return &slide, &box.field }
			for &ph in extra_placeholders(&slide) {
				if ph.field.info.id == id { return &slide, &ph.field }
			}
		}
		if slide.notes.info.id == id {
			return &slide, &slide.notes
		}
	}
	return nil, nil
}

field_snapshot :: proc(slide: ^Slide, field: ^Field) -> Title_Snapshot {
	return {slide = slide.id, object = field.info, revision = field.revision, text = string(field.text), rect = field.rect}
}

snapshot_of :: proc(slide: ^Slide) -> Title_Snapshot {
	return field_snapshot(slide, title_field(slide))
}

notify :: proc(deck: ^Deck, event_in: Event) {
	event := event_in
	stack_reflow(deck, &event)
	if len(deck.comments.threads) > 0 { carry_comment_anchors(deck) }
	for slot in deck.observers {
		if slot.callback != nil {
			slot.callback(slot.user_data, event)
		}
	}
}

// add_observer registers a callback and reports false when all
// MAX_OBSERVERS slots are taken or the callback is nil.
add_observer :: proc(deck: ^Deck, callback: Observer, user_data: rawptr = nil) -> bool {
	if callback == nil {
		return false
	}
	for &slot in deck.observers {
		if slot.callback == nil {
			slot = {callback = callback, user_data = user_data}
			return true
		}
	}
	return false
}

// remove_observer removes the first registration matching both the
// callback and its user_data, keeping the order of the rest.
remove_observer :: proc(deck: ^Deck, callback: Observer, user_data: rawptr = nil) -> bool {
	for i in 0 ..< MAX_OBSERVERS {
		slot := deck.observers[i]
		if slot.callback != callback || slot.user_data != user_data {
			continue
		}
		for j in i ..< MAX_OBSERVERS - 1 {
			deck.observers[j] = deck.observers[j + 1]
		}
		deck.observers[MAX_OBSERVERS - 1] = {}
		return true
	}
	return false
}

// slide_count is how many slides the deck holds.
slide_count :: proc(deck: ^Deck) -> int {
	return deck.count
}

// slide_order returns the slide IDs in presentation order, by value:
// the first count entries of order are the deck's slides and the rest
// are zero. Being a copy, it is the order as it was when taken, whatever
// is moved or added afterwards.
slide_order :: proc(deck: ^Deck) -> (order: [MAX_SLIDES]Slide_Id, count: int) {
	return deck.order, deck.count
}

// id_in_use reports whether a slide, a title or a body has this ID.
// The three share one space.
id_in_use :: proc(deck: ^Deck, id: u64) -> bool {
	for &m in deck.masters {
		if master_has_id(&m, id) { return true }
	}
	for slide in deck.slides {
		if slide.id == 0 {
			continue
		}
		for sh in slide.shapes {
			if u64(sh.id) == id { return true }
		}
		for ph in extra_placeholders(slide) {
			if u64(ph.field.info.id) == id { return true }
		}
		if u64(slide.id) == id || u64(title_field(slide).info.id) == id || u64(body_field(slide).info.id) == id || u64(slide.notes.info.id) == id {
			return true
		}
	}
	return false
}

// Ids is every ID a deck uses, apart by kind: slide and title IDs,
// which new slides and titles are numbered after, and body IDs.
Ids :: struct {
	retired:     map[u64]bool,
	shapes:      map[u64]bool,
	masters:     []Master,
	structural:  [2 * MAX_SLIDES]u64,
	n:           int,
	bodies:      [MAX_SLIDES]u64,
	body_count:  int,
	deleted:     []Deleted_Slide, // IDs reserved for undo
	notes:       [MAX_SLIDES]u64,
	note_count:  int,
	note_cursor: u64,
	body_cursor: u64, // highest candidate left during a growth forecast
	gap_cursor:  u64, // lowest candidate left when filling structural gaps
}

ids_in_use :: proc(deck: ^Deck) -> (ids: Ids) {
	ids.shapes = deck.shape_ids
	ids.retired = deck.retired_ids
	ids.masters = deck.masters[:]
	ids.deleted = deck.deleted[:]
	for slide in deck.slides {
		if slide.id == 0 {
			continue
		}
		ids.structural[ids.n] = u64(slide.id)
		ids.structural[ids.n + 1] = u64(title_field(slide).info.id)
		ids.n += 2
		ids.notes[ids.note_count] = u64(slide.notes.info.id)
		ids.note_count += 1
		ids.bodies[ids.body_count] = u64(body_field(slide).info.id)
		ids.body_count += 1
	}
	return
}

ids_has :: proc(ids: ^Ids, id: u64) -> bool {
	if ids.shapes[id] || ids.retired[id] { return true }
	for &m in ids.masters {
		if master_has_id(&m, id) { return true }
	}
	for removed in ids.deleted {
		slide := removed.slide
		if id == u64(slide.id) || id == u64(title_field(slide).info.id) || id == u64(body_field(slide).info.id) || id == u64(slide.notes.info.id) {
			return true
		}
		for ph in extra_placeholders(slide) {
			if u64(ph.field.info.id) == id { return true }
		}
	}
	for other in ids.structural[:ids.n] {
		if other == id {
			return true
		}
	}
	for other in ids.notes[:ids.note_count] {
		if other == id {
			return true
		}
	}
	for other in ids.bodies[:ids.body_count] {
		if other == id {
			return true
		}
	}
	return false
}

// fresh_body_id is the highest ID nothing in ids uses. Bodies are
// numbered from the top of the ID space downward, so that they stay
// out of the way of slide and title IDs. Undo reserves deleted IDs too.
fresh_body_id :: proc(ids: ^Ids) -> u64 {
	id := ids.body_cursor == 0 ? max(u64) : ids.body_cursor
	for ids_has(ids, id) {
		id -= 1
	}
	ids.body_cursor = id
	return id
}

// Keep note IDs away from both historical ID sequences.
allocate_note_id :: proc(ids: ^Ids) -> u64 {
	id := ids.note_cursor == 0 ? NOTES_ID_START : ids.note_cursor
	for ids_has(ids, id) {
		id -= 1
	}
	ids.notes[ids.note_count] = id
	ids.note_count += 1
	ids.note_cursor = id - 1
	return id
}

// fresh_ids_among picks the IDs for one more slide: a slide ID, a title
// ID and a body ID, none of them zero and none in use.
//
// The slide and title IDs are what they were before slides had bodies:
// the two after the highest slide or title ID. A loaded deck can hold
// IDs so high that there are not two free ones after them; then they
// are the two lowest IDs not in use, which fills gaps. The body ID is
// the highest ID not in use; see fresh_body_id.
//
// ids is updated to hold the three, so calling again gives the IDs of
// the slide after that.
fresh_ids_among :: proc(ids: ^Ids) -> (slide: u64, title: u64, body: u64, notes: u64) {
	highest: u64
	for removed in ids.deleted {
		highest = max(highest, u64(removed.slide.id), u64(title_field(removed.slide).info.id))
	}
	for id in ids.structural[:ids.n] {
		highest = max(highest, id)
	}
	if highest <= max(u64) - 2 && !ids_has(ids, highest + 1) && !ids_has(ids, highest + 2) {
		slide, title = highest + 1, highest + 2
	} else {
		found: [2]u64
		n := 0
		for id := max(u64(1), ids.gap_cursor); n < 2; id += 1 {
			if !ids_has(ids, id) {
				found[n] = id
				n += 1
			}
		}
		slide, title = found[0], found[1]
		ids.gap_cursor = title
	}
	ids.structural[ids.n] = slide
	ids.structural[ids.n + 1] = title
	ids.n += 2
	body = fresh_body_id(ids)
	ids.bodies[ids.body_count] = body
	ids.body_count += 1
	notes = allocate_note_id(ids)
	return
}

// reserved_ids includes live IDs, undoable deletions and the exact IDs that
// subsequent adds or duplicates would allocate up to capacity.
reserved_ids :: proc(deck: ^Deck) -> (ids: Ids) {
	if deck.count == 0 {
		return
	}
	ids = ids_in_use(deck)
	for _ in deck.count ..< MAX_SLIDES {
		fresh_ids_among(&ids)
	}
	return
}

// fresh_ids is the slide, title and body ID the next add_slide or
// duplicate_slide gives out.
fresh_ids :: proc(deck: ^Deck) -> (slide: u64, title: u64, body: u64, notes: u64) {
	ids := ids_in_use(deck)
	return fresh_ids_among(&ids)
}

// upcoming_title_ids is the title ID each further add_slide or
// duplicate_slide will give out, in order, until the deck is full: one entry per slide the deck
// still has room for, none when it is full or was never opened. The
// deck is not changed.
//
// A caller that draws its own elements beside the deck's fields, in one
// ID space, uses this and upcoming_body_ids to keep clear of the IDs
// fields will take. Refresh after a delete, restore or load:
// adding a slide removes the first entry and leaves the rest as they
// were.
upcoming_title_ids :: proc(deck: ^Deck) -> (titles: [MAX_SLIDES]dagda.Object_Id, count: int) {
	titles, _, count = upcoming_field_ids(deck)
	return
}

// upcoming_body_ids is the same for bodies: the body ID each further
// add_slide will give out, in order.
upcoming_body_ids :: proc(deck: ^Deck) -> (bodies: [MAX_SLIDES]dagda.Object_Id, count: int) {
	_, bodies, count = upcoming_field_ids(deck)
	return
}

upcoming_field_ids :: proc(deck: ^Deck) -> (titles: [MAX_SLIDES]dagda.Object_Id, bodies: [MAX_SLIDES]dagda.Object_Id, count: int) {
	if deck.count == 0 {
		return
	}
	ids := ids_in_use(deck)
	for deck.count + count < MAX_SLIDES {
		_, title, body, _ := fresh_ids_among(&ids)
		titles[count] = dagda.Object_Id(title)
		bodies[count] = dagda.Object_Id(body)
		count += 1
	}
	return
}

// add_slide appends a slide after the last one (or immediately after `after`
// when non-zero), with a title holding
// a copy of the given text and an empty body, and returns a snapshot of
// that title. The body is found with find_body on the snapshot's slide. The
// snapshot's slide and object.id are the new slide's and title's IDs,
// which they keep for the deck's lifetime, and target_of(snapshot) is
// ready to rename the title.
//
// The insert has its own per-author undo entry and leaves existing field targets valid.
// The new IDs are ones no slide or title of the deck uses; see
// fresh_ids. On an error (Deck_Full at MAX_SLIDES or for a deck that is
// not open, Unknown_Slide, Invalid_Text, Alloc_Failed) nothing has changed and no
// event is emitted.
add_slide :: proc(deck: ^Deck, title: string, actor: Actor, layout: Slide_Layout = .Title_and_Content, after: Slide_Id = 0) -> (added: Title_Snapshot, err: Error) {
	// A zeroed deck has no allocator and room for nothing.
	if deck.count >= MAX_SLIDES || deck.allocator.procedure == nil {
		return {}, .Deck_Full
	}
	return add_slide_layout(deck, title, actor, layout_id_for_preset(deck, layout), after, layout)
}

// add_slide_layout is add_slide for any of the deck's layouts: the new
// slide gets one empty placeholder for each title, body, subtitle, object
// and picture placeholder of the layout, the title holding the given text.
add_slide_layout :: proc(deck: ^Deck, title: string, actor: Actor, layout_id: Layout_Id, after: Slide_Id = 0, preset: Maybe(Slide_Layout) = nil) -> (added: Title_Snapshot, err: Error) {
	if deck.count >= MAX_SLIDES || deck.allocator.procedure == nil {
		return {}, .Deck_Full
	}
	m, l := find_layout(deck, layout_id)
	if l == nil { return {}, .Unknown_Object }
	layout := preset.? or_else layout_kind_to_preset(l.kind)
	at := deck.count
	if after != 0 {
		found := slide_index(deck, after)
		if found < 0 {
			return {}, .Unknown_Slide
		}
		at = found + 1
	}
	// The layout's title and first content placeholder become the primary
	// title and body; every other one becomes a further placeholder.
	title_at, body_at := -1, -1
	extra_n := 0
	for lph, j in l.placeholders {
		if !slide_layout_placeholder(lph.kind) { continue }
		if lph.kind == .Title && title_at < 0 { title_at = j }
		else if is_primary_body_kind(lph.kind) && body_at < 0 { body_at = j }
		else { extra_n += 1 }
	}
	if FIRST_EXTRA_SLOT + extra_n > MAX_PLACEHOLDERS + FIRST_EXTRA_SLOT { return {}, .Deck_Full }
	if !reserve_insert(deck) { return {}, .Alloc_Failed }
	if extra_n > 0 && !reserve_shape_ids(deck, extra_n) { return {}, .Alloc_Failed }
	text := clone_text(title, deck.allocator) or_return
	list, list_ok := new_placeholders(deck.allocator, extra_n)
	layers: [dynamic]dagda.Object_Id
	if list_ok && extra_n > 0 {
		layers.allocator = deck.allocator
		list_ok = reserve(&layers, FIRST_EXTRA_SLOT + extra_n) == nil
	}
	if !list_ok {
		delete(text, deck.allocator)
		delete(list)
		delete(layers)
		return {}, .Alloc_Failed
	}
	// Nothing below can fail.
	slide_id, title_id, body_id, note_id := fresh_ids(deck)
	deck.revision += 1
	sw, sh := slide_dimensions(deck)
	slide := free_slide_slot(deck)
	slide^ = {
		id                 = Slide_Id(slide_id),
		layer_revision     = deck.revision,
		layout             = layout,
		layout_id          = layout_id,
		show_master_shapes = true,
		background         = {kind = .Inherit},
		placeholders       = list,
		layers             = layers,
		notes              = {info = {id = dagda.Object_Id(note_id), role = ROLE_NOTES}, revision = deck.revision},
	}
	// A slot the layout does not fill is an absent stand-in at the default place.
	place := layout_placement(.Blank)
	title_rect := clamp_rect_to_slide(title_at >= 0 ? layout_placeholder_rect(m, l, .Title, l.placeholders[title_at].index) : place.title, sw, sh)
	body_kind := body_at >= 0 ? l.placeholders[body_at].kind : Placeholder_Type.Body
	body_index := body_at >= 0 ? l.placeholders[body_at].index : 1
	body_rect := clamp_rect_to_slide(body_at >= 0 ? layout_placeholder_rect(m, l, body_kind, body_index) : place.body, sw, sh)
	set_placeholder_meta(title_ph(slide), {present = title_at >= 0 || len(text) > 0, kind = .Title, index = title_at >= 0 ? l.placeholders[title_at].index : 0, has_rect = title_at < 0})
	set_placeholder_meta(body_ph(slide), {present = body_at >= 0, kind = body_kind, index = body_index, has_rect = body_at < 0})
	title_field(slide)^ = {info = {id = dagda.Object_Id(title_id), role = ROLE_TITLE}, revision = deck.revision, text = text, rect = title_rect}
	body_field(slide)^ = {info = {id = dagda.Object_Id(body_id), role = ROLE_BODY}, revision = deck.revision, rect = body_rect}
	if extra_n > 0 {
		append(&slide.layers, title_field(slide).info.id, body_field(slide).info.id)
		for lph, j in l.placeholders {
			if !slide_layout_placeholder(lph.kind) || j == title_at || j == body_at { continue }
			nid := fresh_shape_id(deck)
			deck.shape_ids[u64(nid)] = true
			deck.shape_cursor = u64(nid) + 1
			append(&slide.placeholders, Slide_Placeholder{
				field   = {info = {id = nid, role = ROLE_PLACEHOLDER}, revision = deck.revision, rect = clamp_rect_to_slide(layout_placeholder_rect(m, l, lph.kind, lph.index), sw, sh)},
				present = true,
				kind    = lph.kind,
				index   = lph.index,
			})
			append(&slide.layers, nid)
		}
	}
	for i := deck.count; i > at; i -= 1 {
		deck.order[i] = deck.order[i - 1]
	}
	deck.order[at] = slide.id
	deck.count += 1
	record_insert(deck, slide, .Add_Slide, actor)
	added = snapshot_of(slide)
	notify(deck, Event{kind = .Add_Slide, deck_revision = deck.revision, actor = actor, slide = slide.id, title = added})
	return added, .None
}

// duplicate_slide inserts a copy of a slide immediately after it in the
// presentation order and returns a snapshot of the copy's title. The
// copy's body is found with find_body on the snapshot's slide.
//
// The copy holds the source's committed title and body, byte for byte,
// line breaks included, in storage of its own: a later change to either
// slide leaves the other as it was. Text that is only proposed (a
// preview, or whatever a front end holds uncommitted) is not copied.
//
// The copy is a new slide. Its slide, title and body IDs are the ones
// add_slide would have given out next (see fresh_ids), so the upcoming
// ID lists lose their first entry exactly as they do for an add. Nothing
// that existed before is touched: every slide, title and body keeps its
// ID, text and revision, the slides before and after keep their order
// around the copy, and a target, snapshot or preview taken before is
// exactly as valid afterwards.
//
// Like an add, a duplicate is a structural change. It advances the deck
// revision by one and emits one Duplicate_Slide event. Both of the
// copy's fields start at that new deck revision, whatever the source's
// revisions were.
//
// On an error (Deck_Full at MAX_SLIDES or for a deck that is not open,
// which is checked first; Unknown_Slide; Alloc_Failed) nothing has
// changed and no event is emitted.
duplicate_slide :: proc(deck: ^Deck, source: Slide_Id, actor: Actor) -> (copy: Title_Snapshot, err: Error) {
	if deck.count >= MAX_SLIDES || deck.allocator.procedure == nil {
		return {}, .Deck_Full
	}
	if !reserve_insert(deck) { return {}, .Alloc_Failed }
	from := slide_by_id(deck, source)
	if from == nil {
		return {}, .Unknown_Slide
	}
	// Committed text is valid UTF-8, so only allocation can fail here.
	notes := clone_text(string(from.notes.text), deck.allocator) or_return
	notes_format, notes_err := clone_format(from.notes.format, deck.allocator)
	if notes_err != .None {
		delete(notes, deck.allocator)
		return {}, notes_err
	}
	phs: [dynamic]Slide_Placeholder
	phs.allocator = deck.allocator
	shapes: [dynamic]Shape
	shapes.allocator = deck.allocator
	cloned_footer: Header_Footer
	extras := Slide{}
	extras.layers.allocator, extras.boxes.allocator = deck.allocator, deck.allocator
	slide_ext: []u8
	dup_groups: [dynamic]Slide_Group
	dup_links: [dynamic]Group_Link
	ok := false
	defer if !ok {
		delete(dup_groups)
		delete(dup_links)
		delete(slide_ext, deck.allocator)
		free_text_boxes(&extras, deck.allocator)
		free_header_footer(cloned_footer, deck.allocator)
		for prior in shapes { free_shape(prior, deck.allocator) }
		delete(shapes)
		for prior in phs { free_slide_placeholder(prior, deck.allocator) }
		delete(phs)
		free_format(notes_format)
		delete(notes, deck.allocator)
	}
	if !reserve_shape_ids(deck, len(from.shapes) + len(from.boxes) + len(from.placeholders)) ||
	   reserve(&phs, len(from.placeholders)) != nil || reserve(&shapes, len(from.shapes)) != nil {
		return {}, .Alloc_Failed
	}
	for ph in from.placeholders {
		cph := clone_slide_placeholder(ph, deck.allocator) or_return
		append(&phs, cph)
	}
	for original in from.shapes {
		cloned_sh := clone_shape(original, deck.allocator) or_return
		append(&shapes, cloned_sh)
	}
	if from.has_footer_override {
		cloned_footer = clone_header_footer(from.footer, deck.allocator) or_return
	}
	if len(from.layers) > 0 {
		count := live_box_count(from)
		if reserve(&extras.layers, len(from.layers)) != nil || reserve(&extras.boxes, count) != nil {
			return {}, .Alloc_Failed
		}
		for &b in from.boxes {
			if !b.live { continue }
			cloned := clone_box(&b, deck.allocator) or_return
			append(&extras.boxes, cloned)
		}
	}
	slide_ext = clone_bytes(from.unknown_ext, deck.allocator) or_return
	if !reserve_slide_groups(deck, from, &dup_groups, &dup_links) { return {}, .Alloc_Failed }
	ok = true
	// Nothing below can fail.
	slide_id, title_id, body_id, note_id := fresh_ids(deck)
	deck.revision += 1
	slide := free_slide_slot(deck)
	slide^ = {
		id                  = Slide_Id(slide_id),
		layer_revision      = deck.revision,
		layout              = from.layout,
		layout_id           = from.layout_id,
		hidden              = from.hidden,
		show_master_shapes  = from.show_master_shapes,
		background          = from.background,
		has_footer_override = from.has_footer_override,
		footer              = cloned_footer,
		unknown_ext         = slide_ext,
		placeholders        = phs,
		notes               = {info = {id = dagda.Object_Id(note_id), role = ROLE_NOTES}, revision = deck.revision, text = notes, format = notes_format},
	}
	title_field(slide).info.id = dagda.Object_Id(title_id)
	body_field(slide).info.id = dagda.Object_Id(body_id)
	for &ph in slide.placeholders { ph.field.revision = deck.revision }
	slide.shapes = shapes
	for &sh in slide.shapes {
		sh.id = fresh_shape_id(deck)
		deck.shape_ids[u64(sh.id)] = true
		deck.shape_cursor = u64(sh.id) + 1
		sh.revision = deck.revision
	}
	slide.boxes, slide.layers = extras.boxes, extras.layers
	for &b in slide.boxes {
		id := fresh_shape_id(deck)
		deck.shape_ids[u64(id)] = true
		deck.shape_cursor = u64(id)+1
		b.field.info.id, b.field.revision = id, deck.revision
	}
	for &ph in extra_placeholders(slide) {
		id := fresh_shape_id(deck)
		deck.shape_ids[u64(id)] = true
		deck.shape_cursor = u64(id)+1
		ph.field.info.id = id
	}
	remap_slide_id :: proc(from, to: ^Slide, id: dagda.Object_Id) -> dagda.Object_Id {
		if id == 0 { return 0 }
		for ph, k in from.placeholders {
			if ph.field.info.id == id { return to.placeholders[k].field.info.id }
		}
		for sh, j in from.shapes { if sh.id == id { return to.shapes[j].id } }
		j := 0
		for b in from.boxes {
			if !b.live { continue }
			if b.field.info.id == id { return to.boxes[j].field.info.id }
			j += 1
		}
		return 0
	}
	for id in from.layers {
		append(&slide.layers, remap_slide_id(from, slide, id))
	}
	if len(from.groups) > 0 {
		old_ids, new_ids: [MAX_LAYERS]dagda.Object_Id
		n := layer_count(from)
		for i in 0 ..< n { old_ids[i] = layer_id(from, i); new_ids[i] = remap_slide_id(from, slide, old_ids[i]) }
		copy_slide_groups(deck, from, &dup_groups, &dup_links, old_ids[:n], new_ids[:n], deck.revision)
	}
	slide.groups, slide.group_links = dup_groups, dup_links
	at := 0
	for id, i in deck.order[:deck.count] {
		if id == source {
			at = i + 1
			break
		}
	}
	for i := deck.count; i > at; i -= 1 {
		deck.order[i] = deck.order[i - 1]
	}
	deck.order[at] = slide.id
	deck.count += 1
	record_insert(deck, slide, .Duplicate_Slide, actor)
	copy = snapshot_of(slide)
	notify(deck, Event{kind = .Duplicate_Slide, deck_revision = deck.revision, actor = actor, slide = slide.id, title = copy})
	return copy, .None
}

// delete_slide transfers the slide and its fields into the author's
// undo history. Its IDs stay reserved while other slides can be added.
delete_slide :: proc(deck: ^Deck, id: Slide_Id, actor: Actor) -> Error {
	return apply_delete(deck, id, actor, -1)
}

apply_delete :: proc(deck: ^Deck, id: Slide_Id, actor: Actor, redo_index: int) -> Error {
	slide := slide_by_id(deck, id)
	if slide == nil {
		return .Unknown_Slide
	}
	if deck.count == MIN_SLIDES {
		return .Last_Slide
	}
	if redo_index < 0 && !reserve_undo_entry(deck) {
		return .Alloc_Failed
	}
	if reserve(&deck.history, len(deck.history)+1) != nil { return .Alloc_Failed }
	if err := detach_slide(deck, slide); err != .None { return err }
	change := Change{
		kind = .Delete_Slide,
		object = dagda.Object_Id(id),
		actor = actor,
		before_revision = deck.revision-1,
		after_revision = deck.revision,
	}
	append(&deck.history, change)
	kind := Change_Kind.Delete_Slide
	if redo_index >= 0 {
		ordered_remove(&deck.redo, redo_index)
		kind = .Redo
	} else {
		clear_redo(deck, actor.author)
	}
	notify(deck, {kind = kind, deck_revision = deck.revision, actor = actor, slide = id})
	return .None
}

slide_index :: proc(deck: ^Deck, slide: Slide_Id) -> int {
	for id, i in deck.order[:deck.count] {
		if id == slide {
			return i
		}
	}
	return -1
}

// move_slide puts a slide at a zero-based position, shifting the
// slides in between. Field revisions stay valid through a move. Moving
// a slide to where it already is changes nothing and emits no event.
move_slide :: proc(deck: ^Deck, slide: Slide_Id, index: int, actor: Actor, undoable := true) -> Error {
	from := slide_index(deck, slide)
	if from < 0 {
		return .Unknown_Slide
	}
	if index < 0 || index >= deck.count {
		return .Invalid_Position
	}
	if from == index {
		return .None
	}
	if undoable {
		if reserve(&deck.history, len(deck.history)+1) != nil || !reserve_undo_entry(deck) { return .Alloc_Failed }
		step := index > from ? 1 : -1
		move := Slide_Move{before_anchor = deck.order[from+step], after_anchor = deck.order[index], forward = step > 0}
		clear_redo(deck, actor.author)
		append(&deck.history, Change{kind=.Reorder, object=dagda.Object_Id(slide), move=move, actor=actor,
		       before_revision=deck.revision, after_revision=deck.revision+1})
	}
	shift_slide(deck, slide, from, index, actor, .Reorder)
	return .None
}

shift_slide :: proc(deck: ^Deck, slide: Slide_Id, from, index: int, actor: Actor, kind: Change_Kind) {
	step := index > from ? 1 : -1
	for i := from; i != index; i += step {
		deck.order[i] = deck.order[i + step]
	}
	deck.order[index] = slide
	deck.revision += 1
	notify(deck, Event{kind = kind, deck_revision = deck.revision, actor = actor, slide = slide})
}

// find_title discovers a field by the slide that owns it and its
// semantic role, ROLE_TITLE or ROLE_BODY. The returned snapshot borrows
// the deck's text. find_field is the same procedure under the name
// that fits a body.
find_title :: proc(deck: ^Deck, slide: Slide_Id, role: string) -> (Title_Snapshot, Error) {
	owner := slide_by_id(deck, slide)
	if owner == nil {
		return {}, .Unknown_Slide
	}
	objects := [3]dagda.Object_Info{title_field(owner).info, body_field(owner).info, owner.notes.info}
	ids: [1]dagda.Object_Id
	if written, _ := dagda.find_by_role(objects[:], role, ids[:]); written == 0 {
		return {}, .Unknown_Role
	}
	_, field := field_by_id(deck, ids[0])
	return field_snapshot(owner, field), .None
}

find_field :: find_title

find_notes :: proc(deck: ^Deck, slide: Slide_Id) -> (Field_Snapshot, Error) {
	return find_field(deck, slide, ROLE_NOTES)
}

// find_body discovers a slide's body.
find_body :: proc(deck: ^Deck, slide: Slide_Id) -> (Title_Snapshot, Error) {
	return find_title(deck, slide, ROLE_BODY)
}

// snapshot re-reads a field, a title or a body, by an ID discovered
// earlier.
snapshot :: proc(deck: ^Deck, id: dagda.Object_Id) -> (Title_Snapshot, Error) {
	owner, field := field_by_id(deck, id)
	if field == nil {
		return {}, .Unknown_Object
	}
	return field_snapshot(owner, field), .None
}

// target_of turns a snapshot into the target for a proposal based on
// what that snapshot showed.
target_of :: proc(snap: Title_Snapshot) -> dagda.Action_Target {
	return {id = snap.object.id, base_revision = snap.revision}
}

// resolve finds the field a target names, a title or a body, and
// checks the target with dagda.check_target. The field is nil only for
// Unknown_Object.
resolve :: proc(deck: ^Deck, target: dagda.Action_Target) -> (^Title, Error) {
	_, title := text_field_by_id(deck, target.id)
	if title == nil {
		return nil, .Unknown_Object
	}
	switch dagda.check_target(target, title.info, title.revision) {
	case .None:
		return title, .None
	case .Unknown_Object:
		return nil, .Unknown_Object
	case .Stale_Revision:
		return title, .Stale_Revision
	}
	return title, .None
}

// preview checks the target and returns an owned copy of the
// proposed text. The deck, its revisions, its history and its
// observers are not touched, and the deck keeps no record of the
// preview: discarding it is preview_destroy and nothing else.
// revision is the title's current revision, as in Commit_Result.
preview :: proc(deck: ^Deck, target: dagda.Action_Target, new_text: string) -> (p: Preview, revision: dagda.Revision, err: Error) {
	title, check := resolve(deck, target)
	if title == nil {
		return {}, 0, check
	}
	if check != .None {
		return {}, title.revision, check
	}
	storage, clone_err := clone_text(new_text, deck.allocator)
	if clone_err != .None {
		return {}, title.revision, clone_err
	}
	p = Preview{target = target, text = string(storage), storage = storage, allocator = deck.allocator}
	return p, title.revision, .None
}

preview_destroy :: proc(p: ^Preview) {
	delete(p.storage, p.allocator)
	p^ = {}
}

// commit applies a revision-checked replacement of one field's text, a
// title's or a body's, on behalf of actor. Only that field's revision
// advances. A body may hold line breaks ("\n") and may be made empty. A
// rejected commit (unknown object, stale revision, invalid UTF-8,
// failed allocation) leaves text, revisions, history and observers
// untouched. Committing the text already there succeeds without
// advancing a revision, recording history or emitting an event.
commit :: proc(deck: ^Deck, target: dagda.Action_Target, new_text: string, actor: Actor, splice: Maybe(Text_Splice) = nil) -> Commit_Result {
	title, check := resolve(deck, target)
	if title == nil {
		return {err = check}
	}
	if check != .None {
		return {err = check, revision = title.revision}
	}
	if !utf8.valid_string(new_text) {
		return {err = .Invalid_Text, revision = title.revision}
	}
	if h, ok := splice.?; ok {
		if style, has := h.style.?; has && !valid_character(style, deck.fonts.count, require_mask = false) { return {err = .Invalid_Text, revision = title.revision} }
		for r in h.runs {
			if !valid_character(r.style, deck.fonts.count, require_mask = false) { return {err = .Invalid_Text, revision = title.revision} }
		}
	}
	same_text := new_text == string(title.text)
	if same_text && splice == nil { return {revision = title.revision} }
	format, err := splice_format(title, new_text, splice, deck.allocator)
	if err != .None { return {err = err, revision = title.revision} }
	if same_text && format_equal(title.format, format) {
		free_format(format)
		return {revision = title.revision}
	}
	storage, clone_err := clone_text(new_text, deck.allocator)
	if clone_err != .None {
		free_format(format)
		return {err = clone_err, revision = title.revision}
	}
	return commit_field(deck, title, storage, title.rect, false, actor, format)
}

commit_field :: proc(deck: ^Deck, field: ^Field, storage: []u8, rect: Box_Rect, geometry: bool, actor: Actor, format: Formatting = {}) -> Commit_Result {
	if !geometry {
		if _, sh, at := shape_of_text_field(deck, field); sh != nil {
			return commit_shape_text(deck, sh, at, storage, format, actor)
		}
	}
	owner, _ := field_by_id(deck, field.info.id)
	if !geometry && owner != nil && len(storage) > 0 {
		ph := placeholder_of_field(owner, field)
		activating := ph != nil && !ph.present && len(field.text) == 0
		if activating && slide_placeholder_count(owner) >= MAX_PLACEHOLDERS {
			free_format(format)
			delete(storage, deck.allocator)
			return {err = .Deck_Full, revision = field.revision}
		}
	}
	// Make room for the history entry before changing anything, so a
	// failed allocation cannot leave a commit without its undo step.
	if len(deck.history) == cap(deck.history) {
		if reserve(&deck.history, max(8, 2 * cap(deck.history))) != nil {
			free_format(format)
			delete(storage, deck.allocator)
			return {err = .Alloc_Failed, revision = field.revision}
		}
	}
	if !reserve_undo_entry(deck) {
		free_format(format)
		delete(storage, deck.allocator)
		return {err = .Alloc_Failed, revision = field.revision}
	}
	before_meta: Placeholder_Meta
	if owner != nil {
		if ph := placeholder_of_field(owner, field); ph != nil { before_meta = placeholder_meta(ph) }
	}
	clear_redo(deck, actor.author)
	append(
		&deck.history,
		Change {
			actor = actor,
			object = field.info.id,
			before_revision = field.revision,
			after_revision = field.revision + 1,
			format = geometry ? Formatting{} : field.format,
			before = geometry ? nil : field.text,
			before_rect = field.rect, geometry = geometry, before_meta = before_meta,
		},
	)
	if !geometry {
		field.text = storage
		field.format = format
		if owner != nil && len(storage) > 0 {
			if ph := placeholder_of_field(owner, field); ph != nil && !ph.present {
				slot := placeholder_slot(owner, field.info.id)
				ph.kind, ph.index = unique_placeholder_key(owner, slot, ph.kind, ph.index)
				ph.present = true
			}
		}
	} else if owner != nil {
		if ph := placeholder_of_field(owner, field); ph != nil { ph.has_rect = true }
	}
	field.rect = rect
	field.revision += 1
	deck.revision += 1
	notify(deck, Event{kind = .Commit, deck_revision = deck.revision, actor = actor, slide = owner.id, title = field_snapshot(owner, field)})
	return {revision = field.revision, changed = true}
}

// Every entry in either history can eventually move to redo without allocating.
reserve_undo_entry :: proc(deck: ^Deck) -> bool {
	needed := len(deck.history) + len(deck.redo) + 1
	return needed <= cap(deck.redo) || reserve(&deck.redo, max(needed, max(8, 2 * cap(deck.redo)))) == nil
}

// Rebase the last edit to this field after undo has restored its text.
rebase_history :: proc(deck: ^Deck, id: dagda.Object_Id, old_revision, new_revision: dagda.Revision) {
	for &earlier in deck.history {
		if earlier.object == id && earlier.after_revision == old_revision {
			earlier.after_revision = new_revision
		}
	}
}

// clear_redo drops one author's redo entries: a new commit of that
// author supersedes everything they had undone. Other authors' redo
// entries stay; they conflict on revision if the field moved on.
clear_redo :: proc(deck: ^Deck, author: Author_Id) {
	check_images := false
	for i := len(deck.redo) - 1; i >= 0; i -= 1 {
		if deck.redo[i].actor.author == author {
			if is_insert(deck.redo[i].kind) {
				for removed, j in deck.deleted {
					if removed.slide.id == Slide_Id(deck.redo[i].object) {
						free_removed_slide(deck, removed.slide)
						unordered_remove(&deck.deleted, j)
						check_images = true
						break
					}
				}
			}
			// An abandoned insertion can no longer restore its hidden text.
			// Keep its ID reserved; recycle the inventory slot on the next insert.
			if entry := deck.redo[i]; entry.kind == .Layer_Edit && entry.layer.from<0 {
				if b := text_box(slide_by_id(deck, entry.layer.slide), entry.object); b != nil && !b.live {
					free_text_box(b^, deck.allocator)
					b^={}
				}
			}
			check_images = check_images || deck.redo[i].kind == .Shape_Edit
			free_shape_change(deck.redo[i].shape, deck.allocator)
			free_layout_change(deck.redo[i].layout, deck.allocator)
			free_background_change(deck.redo[i].background)
			free_header_footer_change(deck.redo[i].header_footer, deck.allocator)
			free_master_change(deck.redo[i].master, deck.allocator)
			free_comment_change(deck.redo[i].comment, deck.allocator)
			free_group(deck, deck.redo[i].group)
			check_images ||= deck.redo[i].kind == .Group || deck.redo[i].kind == .Background || deck.redo[i].kind == .Master
			free_format(deck.redo[i].format)
			delete(deck.redo[i].text, deck.allocator)
			ordered_remove(&deck.redo, i)
		}
	}
	if check_images { collect_pictures(deck) }
}

undo_delete :: proc(deck: ^Deck, index: int, actor: Actor) -> Undo_Result {
	object := deck.history[index].object
	if deck.count == MAX_SLIDES {
		return {err = .Undo_Conflict, object = object, revision = deck.revision}
	}
	for removed, i in deck.deleted {
		if removed.slide.id != Slide_Id(object) {
			continue
		}
		slide := restore_slide(deck, removed, i)
		ordered_remove(&deck.history, index)
		append(&deck.redo, Redo_Entry{
			kind = .Delete_Slide, actor = actor, object = object, expected_slide = slide_state(slide),
		})
		notify(deck, {kind = .Undo, deck_revision = deck.revision, actor = actor, slide = slide.id, title = snapshot_of(slide)})
		return {object = object, revision = deck.revision, restored_slide = slide.id}
	}
	unreachable()
}

clear_all_redo :: proc(deck: ^Deck) {
	for entry in deck.redo {
		free_group(deck, entry.group)
		free_shape_change(entry.shape, deck.allocator)
		free_layout_change(entry.layout, deck.allocator)
		free_background_change(entry.background)
		free_header_footer_change(entry.header_footer, deck.allocator)
		free_master_change(entry.master, deck.allocator)
		free_comment_change(entry.comment, deck.allocator)
		free_format(entry.format)
		delete(entry.text, deck.allocator)
	}
	clear(&deck.redo)
}

// undo reverts the most recent change still in history that belongs
// to actor.author, whatever its origin. A delete restores the slide
// if there is capacity. A text undo advances the field's revision.
//
// The undo is refused with Undo_Conflict, changing nothing, when the
// field is absent or no longer in the state that change left it in: someone
// else has changed it since, and restoring the old text would
// overwrite their work. The refused change stays in history and
// becomes undoable again if the later change is itself undone.
//
// actor.origin records who asked for the undo in the emitted event.
// undo (stack.odin) puts back the stack layouts the change brought about,
// then calls undo_change.
undo_change :: proc(deck: ^Deck, actor: Actor) -> Undo_Result {
	index := -1
	#reverse for change, i in deck.history {
		if change.actor.author == actor.author {
			index = i
			break
		}
	}
	if index < 0 {
		return {err = .Nothing_To_Undo}
	}
	change := deck.history[index]
	if change.kind == .Group { return replay_group(deck, index, actor, true) }
	if is_insert(change.kind) { return undo_insert(deck, index, actor) }
	if change.kind == .Reorder { return replay_move(deck, index, actor, true) }
	if change.kind == .Default_Font { return replay_font(deck, index, actor, true) }
	if change.kind == .Theme { return replay_theme(deck, index, actor, true) }
	if change.kind == .Guides { return replay_guide(deck, index, actor, true) }
	if change.kind == .Slide_Size { return replay_slide_size(deck, index, actor, true) }
	if change.kind == .Layout { return replay_layout(deck, index, actor, true) }
	if change.kind == .Slide_Hidden { return replay_slide_hidden(deck, index, actor, true) }
	if change.kind == .Background { return replay_background(deck, index, actor, true) }
	if change.kind == .Header_Footer { return replay_header_footer(deck, index, actor, true) }
	if change.kind == .Master { return replay_master(deck, index, actor, true) }
	if change.kind == .Comment { return replay_comment(deck, index, actor, true) }
	if change.kind == .Box_Size { return replay_box_size(deck, index, actor, true) }
	if change.kind == .Layer_Edit { return replay_layer(deck, index, actor, true) }
	if change.kind == .Shape_Edit { return replay_shape(deck, index, actor, true) }
	if change.kind == .Delete_Slide {
		return undo_delete(deck, index, actor)
	}
	owner, title := field_by_id(deck, change.object)
	if title == nil {
		return {err = .Undo_Conflict, object = change.object}
	}
	expected := dagda.Action_Target{id = change.object, base_revision = change.after_revision}
	if dagda.check_target(expected, title.info, title.revision) != .None {
		return {err = .Undo_Conflict, object = change.object, revision = title.revision}
	}
	locked := object_locked(deck, change.object)
	if change.geometry && locked && change.before_rect != title.rect {
		return {err = .Undo_Conflict, object = change.object, revision = title.revision}
	}
	// The text being undone away is redo's to reapply: ownership moves
	// to the redo entry, and commit keeps redo's capacity ahead of
	// history's, so undo still needs no allocation.
	redo_format: Formatting
	redo_text: []u8
	redo_rect := title.rect
	redo_meta: Placeholder_Meta
	if ph := placeholder_of_field(owner, title); ph != nil { redo_meta = placeholder_meta(ph) }
	if change.geometry {
		title.rect = change.before_rect
		if ph := placeholder_of_field(owner, title); ph != nil { set_placeholder_meta(ph, change.before_meta) }
	} else {
		redo_format, title.format = title.format, change.format
		redo_text = title.text
		title.text = change.before
		if ph := placeholder_of_field(owner, title); ph != nil { set_placeholder_meta(ph, change.before_meta) }
	}
	// Locks change only through set_locked, never with text or geometry.
	if ph := placeholder_of_field(owner, title); ph != nil { ph.locked = locked }
	title.revision += 1
	deck.revision += 1
	ordered_remove(&deck.history, index)
	append(
		&deck.redo,
		Redo_Entry {
			actor = actor,
			object = change.object,
			expected_revision = title.revision,
			before_revision = change.before_revision,
			after_revision = change.after_revision,
			expected_text_len = len(title.text),
			expected_hash = field_hash(title),
			geometry = change.geometry, rect = redo_rect, expected_rect = title.rect,
			meta = redo_meta, expected_meta = change.before_meta,
			text = redo_text, format = redo_format,
		},
	)
	// A redo entry waiting on the state this undo's change had
	// overwritten now waits on the restored state instead.
	for &entry in deck.redo {
		if entry.object == change.object && entry.expected_revision == change.before_revision {
			entry.expected_revision = title.revision
		}
	}
	// The title now holds exactly what the preceding change to it
	// produced, under a new revision. Point that change at the new
	// revision so its author can still undo it.
	rebase_history(deck, change.object, change.before_revision, title.revision)
	notify(deck, Event{kind = .Undo, deck_revision = deck.revision, actor = actor, slide = owner.id, title = field_snapshot(owner, title)})
	return {object = change.object, revision = title.revision}
}

// redo_step reapplies the most recent change actor.author undid, and puts
// it back in the undo history so it can be undone again. It is per
// author, like undo: another author's undone changes are never
// reapplied by it. It is refused with Redo_Conflict, changing nothing
// and keeping the entry, when the field is no longer in the state the
// undo left it in. A new commit by the same author drops that
// author's redo entries (see commit), so redo after a fresh edit
// reports Nothing_To_Redo.
//
// actor.origin records who asked for the redo in the emitted event.
redo_step :: proc(deck: ^Deck, actor: Actor) -> Redo_Result {
	index := -1
	#reverse for entry, i in deck.redo {
		if entry.actor.author == actor.author {
			index = i
			break
		}
	}
	if index < 0 {
		return {err = .Nothing_To_Redo}
	}
	entry := deck.redo[index]
	if entry.kind == .Group { return replay_group(deck, index, actor, false) }
	if is_insert(entry.kind) { return redo_insert(deck, index, actor) }
	if entry.kind == .Reorder { return replay_move(deck, index, actor, false) }
	if entry.kind == .Default_Font { return replay_font(deck, index, actor, false) }
	if entry.kind == .Theme { return replay_theme(deck, index, actor, false) }
	if entry.kind == .Guides { return replay_guide(deck, index, actor, false) }
	if entry.kind == .Slide_Size { return replay_slide_size(deck, index, actor, false) }
	if entry.kind == .Layout { return replay_layout(deck, index, actor, false) }
	if entry.kind == .Slide_Hidden { return replay_slide_hidden(deck, index, actor, false) }
	if entry.kind == .Background { return replay_background(deck, index, actor, false) }
	if entry.kind == .Header_Footer { return replay_header_footer(deck, index, actor, false) }
	if entry.kind == .Master { return replay_master(deck, index, actor, false) }
	if entry.kind == .Comment { return replay_comment(deck, index, actor, false) }
	if entry.kind == .Box_Size { return replay_box_size(deck, index, actor, false) }
	if entry.kind == .Layer_Edit { return replay_layer(deck, index, actor, false) }
	if entry.kind == .Shape_Edit { return replay_shape(deck, index, actor, false) }
	if entry.kind == .Delete_Slide {
		id := Slide_Id(entry.object)
		slide := slide_by_id(deck, id)
		if slide == nil || deck.count == MIN_SLIDES || slide_state(slide) != entry.expected_slide {
			return {err = .Redo_Conflict, object = entry.object, revision = deck.revision}
		}
		err := apply_delete(deck, id, actor, index)
		return {err = err, object = entry.object, revision = deck.revision}
	}
	owner, title := field_by_id(deck, entry.object)
	if title == nil {
		return {err = .Redo_Conflict, object = entry.object}
	}
	same_state := title.revision == entry.expected_revision ||
		(title.rect == entry.expected_rect && len(title.text) == entry.expected_text_len && field_hash(title) == entry.expected_hash)
	if !same_state {
		return {err = .Redo_Conflict, object = entry.object, revision = title.revision}
	}
	locked := object_locked(deck, entry.object)
	if entry.geometry && locked && entry.rect != title.rect {
		return {err = .Redo_Conflict, object = entry.object, revision = title.revision}
	}
	if len(deck.history) == cap(deck.history) {
		if reserve(&deck.history, max(8, 2 * cap(deck.history))) != nil {
			return {err = .Alloc_Failed, object = entry.object, revision = title.revision}
		}
	}
	old_format: Formatting
	before: []u8
	before_rect := title.rect
	before_meta: Placeholder_Meta
	if ph := placeholder_of_field(owner, title); ph != nil { before_meta = placeholder_meta(ph) }
	if !entry.geometry && placeholder_of_field(owner, title) != nil && !before_meta.present && entry.meta.present {
		if slide_placeholder_count(owner) >= MAX_PLACEHOLDERS {
			return {err = .Redo_Conflict, object = entry.object, revision = title.revision}
		}
	}
	before_revision := title.revision
	if entry.geometry {
		title.rect = entry.rect
		if ph := placeholder_of_field(owner, title); ph != nil { set_placeholder_meta(ph, entry.meta) }
	} else {
		old_format, title.format = title.format, entry.format
		before = title.text
		title.text = entry.text
		if ph := placeholder_of_field(owner, title); ph != nil { set_placeholder_meta(ph, entry.meta) }
	}
	if ph := placeholder_of_field(owner, title); ph != nil { ph.locked = locked }
	title.revision += 1
	deck.revision += 1
	ordered_remove(&deck.redo, index)
	append(
		&deck.history,
		Change {
			actor = actor,
			object = entry.object,
			before_revision = before_revision,
			after_revision = title.revision,
			format = old_format, before = before, geometry = entry.geometry, before_rect = before_rect, before_meta = before_meta,
		},
	)
	// A redo entry waiting on the state this change originally
	// produced now waits on the state redo just reproduced.
	for &other in deck.redo {
		if other.object == entry.object && other.before_revision == entry.after_revision {
			other.expected_revision = title.revision
		}
	}
	notify(deck, Event{kind = .Redo, deck_revision = deck.revision, actor = actor, slide = owner.id, title = field_snapshot(owner, title)})
	return {object = entry.object, revision = title.revision}
}

// redo_len is the number of undone changes that can still be redone,
// across all authors. redo_depth is one author's share of it.
redo_len :: proc(deck: ^Deck) -> int {
	return len(deck.redo)
}

redo_depth :: proc(deck: ^Deck, author: Author_Id) -> int {
	n := 0
	for entry in deck.redo {
		if entry.actor.author == author {
			n += 1
		}
	}
	return n
}

// history_len is the number of changes that can still be undone,
// across all authors.
history_len :: proc(deck: ^Deck) -> int {
	return len(deck.history)
}

// history_at describes one undoable change, oldest first.
history_at :: proc(deck: ^Deck, index: int) -> (Change_Info, bool) {
	if index < 0 || index >= len(deck.history) {
		return {}, false
	}
	change := deck.history[index]
	return {
			batch = change.batch,
			kind = change.kind,
			actor = change.actor,
			object = change.object,
			before_revision = change.before_revision,
			after_revision = change.after_revision,
		},
		true
}
