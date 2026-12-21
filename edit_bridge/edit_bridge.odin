// Package edit_bridge adapts VisiDeck's headless deck model to Dagda's
// advertised-edit discovery, preview, and commit dispatch API without
// duplicating title storage or document policy.
package edit_bridge

import "dagda:dagda"
import deck "../deck"

EDIT_REPLACE_TEXT :: "replace_text"

EDIT_SET_RECT :: "set_rect"
EDIT_SET_HIDDEN :: "set_hidden"
// Every slide object (#55): its name ("" clears it) and "true"/"false".
EDIT_SET_OBJECT_NAME :: "set_object_name"
EDIT_SET_OBJECT_HIDDEN :: "set_object_hidden"
OBJECT_META_EDITS :: [2]string{EDIT_SET_OBJECT_NAME, EDIT_SET_OBJECT_HIDDEN}
// Capacity of the original text-and-box discovery table.
MAX_EDITS :: (33 + 2*len(OBJECT_META_EDITS) + len(BACKGROUND_EDITS) + len(HEADER_FOOTER_EDITS)) * deck.MAX_SLIDES
// Edits advertised for each placeholder after a slide's title and body.
PLACEHOLDER_EDIT_COUNT :: 4 + len(OBJECT_META_EDITS) + len(FORMAT_EDITS)

// Bridge binds one live deck.Deck to its Dagda advertised-edit table.
// It owns no title text or history; every preview and commit validates
// against and delegates directly to deck.
//
// The table follows the deck. advertised_edits, preview and commit each
// rebuild it from the deck's slides as they are at that moment, so a
// slide added to the deck, through add_slide here or deck.add_slide
// directly, is discoverable and editable through the same bridge with
// nothing else to call.
Bridge :: struct {
	d:     ^deck.Deck,
	count: int,
	edits: []dagda.Advertised_Edit,
	owned: [dynamic]dagda.Advertised_Edit,
	fields: [MAX_EDITS]dagda.Advertised_Edit,
	master_table: [MASTER_VIEW_EDITS]dagda.Advertised_Edit,
	// Agents' plans waiting for the person (plan.odin). When set, slides
	// advertise propose_plan, and with review.agents == .Propose an agent's
	// commit becomes a proposal instead of an edit.
	review: ^Review,
}

// Preview_Outcome pairs Dagda's Edit_Result with VisiDeck's current title
// revision and specific deck.Error (e.g. Invalid_Text, which Dagda's enum
// does not represent directly).
Preview_Outcome :: struct {
	result:           dagda.Edit_Result,
	current_revision: dagda.Revision,
	deck_err:         deck.Error,
}

// Commit_Outcome pairs Dagda's Edit_Result with the revision, change
// status, and deck.Error returned by deck.commit, plus whether
// dagda.commit_edit dispatched to the application handler.
Commit_Outcome :: struct {
	result:           dagda.Edit_Result,
	current_revision: dagda.Revision,
	changed:          bool,
	deck_err:         deck.Error,
	dispatched:       bool,
}

Dispatch_Context :: struct {
	d:          ^deck.Deck,
	review:     ^Review, // where propose_plan puts a plan; nil refuses it
	edits:      []dagda.Advertised_Edit,
	actor:      deck.Actor,
	commit_res: deck.Commit_Result,
	dispatched: bool,
}

map_deck_error :: proc(err: deck.Error) -> dagda.Edit_Result {
	switch err {
	case .None:
		return .Applied
	case .Unknown_Object:
		return .Unknown_Object
	case .Stale_Revision:
		return .Stale_Revision
	case .Alloc_Failed:
		return .Alloc_Failed
	case .Invalid_Theme, .Invalid_Text, .Unknown_Slide, .Unknown_Role, .Invalid_Position, .Nothing_To_Undo, .Undo_Conflict, .Nothing_To_Redo, .Redo_Conflict, .Deck_Full, .Picture_Too_Large, .Last_Slide, .Object_Locked, .Last_Layout, .Unknown_Comment, .Not_Comment_Author, .Empty_Comment, .Comment_Too_Long, .Invalid_Author:
		return .Not_Handled
	}
	return .Not_Handled
}

// Preserve presentation order for title/body text discovery. Additional
// capabilities follow: title geometry, body geometry, and speaker notes.
advertise_fields :: proc(d: ^deck.Deck, edits: []dagda.Advertised_Edit, body_on: deck.Slide_Id) -> int {
	order, n := deck.slide_order(d)
	// An optional slide restricts body edits to the visible body in the window.
	boxes := body_on == 0 ? 2 * n : n + 1
	text_at, extra_at := 0, boxes
	for slide_id in order[:n] {
		slide := deck.slide_by_id(d, slide_id)
		for field in ([2]^deck.Field{deck.title_field(slide), deck.body_field(slide)}) {
			if field == deck.body_field(slide) && body_on != 0 && slide_id != body_on {
				continue
			}
			edits[text_at] = {object_id = field.info.id, edit = EDIT_REPLACE_TEXT, argument = .Text}
			text_at += 1
			edits[extra_at] = {object_id = field.info.id, edit = EDIT_SET_RECT, argument = .Rect}
			extra_at += 1
		}
		edits[extra_at] = {object_id = slide.notes.info.id, edit = EDIT_REPLACE_TEXT, argument = .Text}
		extra_at += 1
	}
	for id in order[:n] {
		s := deck.slide_by_id(d,id)
		for f in ([3]^deck.Field{deck.title_field(s),deck.body_field(s),&s.notes}) {
			if f==deck.body_field(s) && body_on!=0 && body_on!=id { continue }
			for name in FORMAT_EDITS {
				edits[extra_at] = {object_id=f.info.id,edit=name,argument=.Text}
				extra_at+=1
			}
		}
	}
	return extra_at
}

// Preserve the fixed-size field discovery API for existing callers.
advertise :: proc(d: ^deck.Deck, body_on: deck.Slide_Id = 0) -> (edits: [MAX_EDITS]dagda.Advertised_Edit, count: int, err: deck.Error) {
	count = advertise_fields(d, edits[:], body_on)
	return
}

// The window passes its host-borrowed table; the headless bridge passes
// storage sized for all slides. Both use the same role and argument rules.
advertise_into :: proc(d: ^deck.Deck, edits: []dagda.Advertised_Edit, body_on: deck.Slide_Id = 0) -> int {
	extra_at := advertise_fields(d, edits, body_on)
	for slide_id in d.order[:d.count] {
		slide := deck.slide_by_id(d, slide_id)
		if body_on == 0 || slide_id == body_on {
			for op in ([12]dagda.Advertised_Edit{
				{object_id=dagda.Object_Id(slide.id),edit=EDIT_ADD_SLIDE,argument=.Text},
				{object_id=dagda.Object_Id(slide.id),edit=EDIT_PROPOSE_PLAN,argument=.Text},
				{object_id=dagda.Object_Id(slide.id),edit="set_default_font",argument=.Text},
				{object_id=dagda.Object_Id(slide.id),edit=EDIT_SET_SLIDE_SIZE,argument=.Text},
				{object_id=dagda.Object_Id(slide.id),edit=EDIT_REPLACE_ALL,argument=.Text},
				{object_id=dagda.Object_Id(slide.id),edit=EDIT_SET_HIDDEN,argument=.Text},
				{object_id = dagda.Object_Id(slide.id), edit = "insert_text_box", argument = .Rect},
				{object_id = dagda.Object_Id(slide.id), edit = EDIT_INSERT_SHAPE, argument = .Text},
				{object_id = deck.title_field(slide).info.id, edit = "restack", argument = .Text},
				{object_id = deck.body_field(slide).info.id, edit = "restack", argument = .Text},
				{object_id = deck.title_field(slide).info.id, edit = EDIT_SET_LINK, argument = .Text},
				{object_id = deck.body_field(slide).info.id, edit = EDIT_SET_LINK, argument = .Text},
			}) { edits[extra_at] = op; extra_at += 1 }
			for id in ([2]dagda.Object_Id{deck.title_field(slide).info.id, deck.body_field(slide).info.id}) {
				for name in OBJECT_META_EDITS {
					edits[extra_at] = {object_id = id, edit = name, argument = .Text}
					extra_at += 1
				}
			}
			edits[extra_at] = {object_id = dagda.Object_Id(slide.id), edit = EDIT_GROUP_OBJECTS, argument = .Text}
			extra_at += 1
			for g in slide.groups {
				if !deck.is_group(slide, g.id) { continue }
				for op in GROUP_EDITS {
					edits[extra_at] = {object_id = g.id, edit = op.name, argument = op.argument}
					extra_at += 1
				}
			}
			for op in BACKGROUND_EDITS {
				edits[extra_at] = {object_id = dagda.Object_Id(slide.id), edit = op.name, argument = op.argument}
				extra_at += 1
			}
			for op in HEADER_FOOTER_EDITS {
				edits[extra_at] = {object_id = dagda.Object_Id(slide.id), edit = op.name, argument = op.argument}
				extra_at += 1
			}
			// The window offers the deck's guide edits on the slide it shows.
			if body_on != 0 {
				for name in GUIDE_EDITS {
					edits[extra_at] = {object_id = dagda.Object_Id(slide.id), edit = name, argument = .Text}
					extra_at += 1
				}
			}
			// Further placeholders edit like the body: text, rectangle,
			// character and paragraph formatting, and stacking order.
			for ph in deck.extra_placeholders(slide) {
				for op in ([4]Shape_Edit{{EDIT_REPLACE_TEXT, .Text}, {EDIT_SET_RECT, .Rect}, {"restack", .Text}, {EDIT_SET_LINK, .Text}}) {
					edits[extra_at] = {object_id = ph.field.info.id, edit = op.name, argument = op.argument}
					extra_at += 1
				}
				for name in FORMAT_EDITS {
					edits[extra_at] = {object_id = ph.field.info.id, edit = name, argument = .Text}
					extra_at += 1
				}
				for name in OBJECT_META_EDITS {
					edits[extra_at] = {object_id = ph.field.info.id, edit = name, argument = .Text}
					extra_at += 1
				}
			}
			for box in slide.boxes {
				if !box.live { continue }
				for op in ([13]Shape_Edit{{EDIT_SET_LINK,.Text},{FAMILY,.Text},{SIZE,.Text},{INK,.Text},{"set_font_size", .Text}, {EDIT_REPLACE_TEXT, .Text}, {EDIT_SET_RECT, .Rect}, {CHAR_STYLE, .Text}, {PARA_ALIGN, .Text}, {"delete_text_box", .None}, {"restack", .Text}, {EDIT_SET_OBJECT_NAME, .Text}, {EDIT_SET_OBJECT_HIDDEN, .Text}}) {
					edits[extra_at] = {object_id = box.field.info.id, edit = op.name, argument = op.argument}
					extra_at += 1
				}
			}
			for sh in slide.shapes {
				edits[extra_at] = {object_id=sh.id, edit=EDIT_SET_RECT, argument=.Rect}
				extra_at += 1
				for name in OBJECT_META_EDITS {
					edits[extra_at] = {object_id = sh.id, edit = name, argument = .Text}
					extra_at += 1
				}
				for op in SHAPE_EDITS {
					if shape_supports(sh.kind, op.name) {
						edits[extra_at] = {object_id=sh.id, edit=op.name, argument=op.argument}
						extra_at += 1
					}
				}
				if deck.shape_takes_text(sh.kind) {
					for op in SHAPE_TEXT_EDITS {
						edits[extra_at] = {object_id=sh.id, edit=op.name, argument=op.argument}
						extra_at += 1
					}
				}
			}
		}
	}
	return extra_at
}

refresh :: proc(b: ^Bridge) -> deck.Error {
	max_edits := (33 + 2*len(OBJECT_META_EDITS) + len(BACKGROUND_EDITS) + len(HEADER_FOOTER_EDITS))*b.d.count + (1 + len(OBJECT_META_EDITS) + len(SHAPE_EDITS) + len(SHAPE_TEXT_EDITS))*deck.shape_count(b.d)
	for id in b.d.order[:b.d.count] {
		s := deck.slide_by_id(b.d, id)
		max_edits += 13*deck.live_box_count(s) + PLACEHOLDER_EDIT_COUNT*len(deck.extra_placeholders(s)) + len(GROUP_EDITS)*len(s.groups)
	}
	if max_edits <= len(b.fields) {
		b.edits = b.fields[:]
	} else {
		if resize(&b.owned, max_edits) != nil { return .Alloc_Failed }
		b.edits = b.owned[:]
	}
	b.count = advertise_into(b.d, b.edits)
	return .None
}

// Text-only decks use the inline table. Larger shape inventories may need
// extra storage; destroy releases it.
destroy :: proc(b: ^Bridge) {
	delete(b.owned)
	b^ = {}
}

// add_slide appends a slide to the bridge's deck with deck.add_slide,
// whose rules these are, and returns the new title's snapshot. The new
// title is advertised from this call on: a slice taken from
// advertised_edits earlier does not grow, so read advertised_edits
// again. Everything advertised before is still advertised, and every
// target taken before is as valid as it was.
add_slide :: proc(b: ^Bridge, title: string, actor: deck.Actor) -> (deck.Title_Snapshot, deck.Error) {
	added, err := deck.add_slide(b.d, title, actor)
	return added, err
}

// duplicate_slide inserts a copy of a slide after it with
// deck.duplicate_slide, whose rules these are, and returns the copy's
// title snapshot. The copy's title and body are advertised from this
// call on, between the source's entries and the next slide's; read
// advertised_edits again, as after add_slide.
duplicate_slide :: proc(b: ^Bridge, source: deck.Slide_Id, actor: deck.Actor) -> (deck.Title_Snapshot, deck.Error) {
	copy, err := deck.duplicate_slide(b.d, source, actor)
	return copy, err
}

// init discovers every slide's title through VisiDeck and advertises
// replace_text (.Text) for each discovered title ID.
init :: proc(b: ^Bridge, d: ^deck.Deck) -> deck.Error {
	b.d = d
	b.owned.allocator = d.allocator
	return refresh(b)
}

// open replaces the document of the bridge's live deck with the
// version 1 document in data, and re-advertises the loaded titles. The
// bridge must have been initialised with init. The deck, the bridge and
// every observer stay where they are: only the document changes.
//
// Validation, replacement, revisions and history are deck.load's. On
// any error nothing has changed: the deck's text, order, IDs,
// revisions and history, and the edits the bridge advertises, are
// exactly as before, and every target and borrowed value stays valid.
//
// On success the caller can discover again at once, through
// advertised_edits and the deck's own discovery. After a successful
// open the caller must refresh:
//
//   - Title and slide IDs. Read advertised_edits and deck.slide_order
//     again. An ID the document does not hold is no longer advertised,
//     and preview and commit answer Unknown_Object for it.
//   - Targets. Every dagda.Action_Target taken before the open is out
//     of date, including one whose title ID the loaded document reuses:
//     preview and commit answer Stale_Revision with the title's current
//     revision. Take a new target from a new snapshot.
//   - Anything shown from the deck: titles, order, revisions and the
//     undo depth, which is zero. Observers get no event for an open.
//
// These borrowed values expire:
//
//   - Text in a deck.Title_Snapshot or deck.Event received before the
//     open. It pointed at storage the open released.
//   - Object IDs copied out of advertised_edits before the open, and
//     slices it returned. A slice views the bridge's own table but
//     keeps the length it was taken with, and the loaded document may
//     hold more slides or fewer. Call advertised_edits again.
//
// These do not: a dagda.Edit_Preview or deck.Preview already returned
// owns its text and is released as before, though its target is now
// out of date; data is only read and can be freed when open returns.
open :: proc(b: ^Bridge, data: []u8) -> deck.Codec_Error {
	deck.load(b.d, data) or_return
	return .None
}

// The returned slice borrows the bridge table until the next refresh.
advertised_edits :: proc(b: ^Bridge) -> []dagda.Advertised_Edit {
	if refresh(b) != .None { return nil }
	return b.edits[:b.count]
}

// preview enforces both Dagda's advertised capability checks and
// VisiDeck's document preview rules (target existence, revision match,
// and UTF-8 validity) without mutating the deck.
//
// Ownership:
// - When outcome.result == .Applied, the returned dagda.Edit_Preview owns
//   copies of the edit name and proposed text allocated with allocator;
//   the caller must release it with dagda.preview_destroy.
// - On any failure (including allocation failure), the returned preview
//   is zeroed and owns no memory; any temporary deck.Preview is released
//   before returning.
preview :: proc(
	b: ^Bridge,
	target: dagda.Action_Target,
	edit: string,
	arg: dagda.Edit_Argument,
	allocator := context.allocator,
) -> (dagda.Edit_Preview, Preview_Outcome) {
	if refresh(b) != .None { return {}, {result=.Alloc_Failed, deck_err=.Alloc_Failed} }
	_, validation := dagda.validate_edit(b.edits[:b.count], target.id, edit, arg)
	if validation != .Applied {
		return {}, {result = validation}
	}
	check := check_edit(b.d, target, edit, arg)
	rev := check.revision
	if check.err != .None {
		return {}, {result = map_deck_error(check.err), current_revision = rev, deck_err = check.err}
	}
	dagda_prev, res := dagda.preview_edit(b.edits[:b.count], target, edit, arg, allocator)
	if res != .Applied {
		return {}, {
			result           = res,
			current_revision = rev,
			deck_err         = res == .Alloc_Failed ? .Alloc_Failed : .None,
		}
	}
	return dagda_prev, {
		result           = .Applied,
		current_revision = rev,
		deck_err         = .None,
	}
}

// check_edit runs an advertised edit's own checks (its target, revision and
// argument) without changing the deck. The caller has already checked the
// edit is advertised for the target with this kind of argument.
check_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit: string, arg: dagda.Edit_Argument) -> deck.Commit_Result {
	if is_master_target(d, target.id) {
		return edit == EDIT_SET_RECT ? master_rect_edit(d, target, arg.rect, {}, false) : master_edit(d, target, edit, arg.text, {}, false)
	} else if edit == "insert_text_box" {
		return insert_box_edit(d, target, arg.rect, {}, false)
	} else if edit == EDIT_REPLACE_ALL {
		return replace_all_edit(d, target, arg.text, {}, false)
	} else if edit == EDIT_ADD_SLIDE {
		return add_slide_edit(d, target, arg.text, {}, false)
	} else if edit == EDIT_PROPOSE_PLAN {
		return check_plan_edit(d, target, arg.text)
	} else if edit == EDIT_SET_RECT {
		return deck.check_box_rect(d, target, box_rect(arg.rect))
	} else if is_group_edit(d, target, edit) {
		return group_edit(d, target, edit, arg.text, {}, false)
	} else if edit == EDIT_SET_LINK {
		return link_edit(d, target, arg.text, {}, false)
	} else if is_format_edit(edit) {
		return format_edit(d, target, edit, arg.text, {}, false)
	} else if edit != EDIT_REPLACE_TEXT {
		return shape_edit(d, target, edit, arg.text, {}, false)
	}
	p, revision, err := deck.preview(d, target, arg.text)
	if err == .None {
		deck.preview_destroy(&p)
	}
	return {revision = revision, err = err}
}

handle_edit :: proc(
	user_data: rawptr,
	target: dagda.Action_Target,
	edit: string,
	arg: dagda.Edit_Argument,
) -> dagda.Edit_Result {
	ctx := (^Dispatch_Context)(user_data)
	ctx.dispatched = true

	if is_master_target(ctx.d, target.id) {
		ctx.commit_res = edit == EDIT_SET_RECT ? master_rect_edit(ctx.d, target, arg.rect, ctx.actor, true) : master_edit(ctx.d, target, edit, arg.text, ctx.actor, true)
	} else if edit == "insert_text_box" {
		ctx.commit_res = insert_box_edit(ctx.d, target, arg.rect, ctx.actor, true)
	} else if edit == EDIT_REPLACE_ALL {
		ctx.commit_res = replace_all_edit(ctx.d, target, arg.text, ctx.actor, true)
	} else if edit == EDIT_ADD_SLIDE {
		ctx.commit_res = add_slide_edit(ctx.d, target, arg.text, ctx.actor, true)
	} else if edit == EDIT_PROPOSE_PLAN {
		ctx.commit_res = propose_plan_edit(ctx.review, ctx.d, ctx.edits, target, arg.text, ctx.actor)
	} else if edit == EDIT_SET_RECT {
		ctx.commit_res = deck.set_box_rect(ctx.d, target, box_rect(arg.rect), ctx.actor)
	} else if is_group_edit(ctx.d, target, edit) {
		ctx.commit_res = group_edit(ctx.d, target, edit, arg.text, ctx.actor, true)
	} else if edit == EDIT_SET_LINK {
		ctx.commit_res = link_edit(ctx.d, target, arg.text, ctx.actor, true)
	} else if is_format_edit(edit) {
		ctx.commit_res = format_edit(ctx.d,target,edit,arg.text,ctx.actor,true)
	} else if edit != EDIT_REPLACE_TEXT {
		ctx.commit_res = shape_edit(ctx.d, target, edit, arg.text, ctx.actor, true)
	} else {
		ctx.commit_res = deck.commit(ctx.d, target, arg.text, ctx.actor)
	}
	return map_deck_error(ctx.commit_res.err)
}

// commit dispatches through dagda.commit_edit so unadvertised edits and
// wrong argument kinds are rejected before handle_edit runs
// (outcome.dispatched == false). When the handler runs, deck.commit
// independently validates the target via dagda.check_target and reports
// the title's current revision back through Commit_Outcome.
commit :: proc(
	b: ^Bridge,
	target: dagda.Action_Target,
	edit: string,
	arg: dagda.Edit_Argument,
	actor: deck.Actor,
) -> Commit_Outcome {
	if refresh(b) != .None { return {result=.Alloc_Failed, deck_err=.Alloc_Failed} }
	if b.review != nil && b.review.agents == .Propose && actor.origin == .Agent && proposable(edit) {
		return propose_one(b.review, b.d, b.edits[:b.count], target, edit, arg, actor)
	}
	return commit_declared(b.d, b.edits[:b.count], target, edit, arg, actor, b.review)
}

commit_declared :: proc(d: ^deck.Deck, edits: []dagda.Advertised_Edit, target: dagda.Action_Target,
                        edit: string, arg: dagda.Edit_Argument, actor: deck.Actor, review: ^Review = nil) -> Commit_Outcome {
	ctx := Dispatch_Context{d=d, actor=actor, review=review, edits=edits}
	result := dagda.commit_edit(edits, target, edit, arg, handle_edit, &ctx)
	return {
		result           = result,
		current_revision = ctx.commit_res.revision,
		changed          = ctx.commit_res.changed,
		deck_err         = ctx.commit_res.err,
		dispatched       = ctx.dispatched,
	}
}

// Dagda carries a rectangle as floats. set_rect takes whole EMU in slide
// coordinates. An unrepresentable component makes the proposal invalid.
box_rect :: proc(r: dagda.Rect) -> deck.Box_Rect {
	for v in ([4]f32{r.x, r.y, r.width, r.height}) {
		if !(f64(v) >= f64(min(i32)) && f64(v) <= f64(max(i32))) || v != f32(i32(v)) {
			return {}
		}
	}
	return {i32(r.x), i32(r.y), i32(r.width), i32(r.height)}
}
