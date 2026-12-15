package edit_bridge

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import deck "../deck"

// Plans (#78): an agent proposes a set of edits, and the person decides
// change by change which to keep, before anything lands in the deck.
//
// A plan is a list of changes. Each change is one or more advertised edits
// (the same edits agents commit directly: replace_text, set_rect, the
// format, background and shape edits, add_slide, ...), each naming its
// target object and the revision the agent read it at. A change shows as one
// chip on the object it changes, under a short label.
//
// The rules, carried over from VisiWrite's suggestions:
//
//   - One history. Proposing and rejecting do not touch the deck; a pending
//     plan never changes it or what it saves. Accepting applies the kept
//     changes through their ordinary edits, as the reviewer's author with
//     origin Agent (the agent's change), sealed into one batch: one undo
//     step, which restores the deck exactly.
//   - An agent proposes; only a person accepts or rejects. plan_accept, plan_reject and
//     set_agent_mode refuse an actor whose origin is Agent.
//   - A change whose target has been edited (its revision moved) or deleted
//     since the plan was made is stale and is never applied; the rest of the
//     plan still can be. A change to a slide's background, or a new slide
//     after it, is judged by that alone: other edits to the slide leave it
//     fitting.
//   - Plans live in memory for the session. They are not saved in the deck
//     file, and opening another document drops them.

EDIT_ADD_SLIDE :: "add_slide"
EDIT_PROPOSE_PLAN :: "propose_plan"

MAX_PLANS :: 16
MAX_PLAN_CHANGES :: 64
MAX_CHANGE_EDITS :: 8
MAX_PLAN_BYTES :: 1 << 20
MAX_LABEL_BYTES :: 64
MAX_AGENT_NAME_BYTES :: 64
MAX_SUMMARY_BYTES :: 256
DEFAULT_AGENT_NAME :: "Agent"

// Previews load their copy of the deck at revisions far above the live
// deck's, so nothing keyed by an object's revision mistakes one for the other.
PREVIEW_REVISION_BASE :: dagda.Revision(1) << 40

Plan_Id :: distinct u64

// Review_Mode is the session's settings.review.agents: whether an agent's
// direct edit lands (.Edit, the default) or becomes a proposal (.Propose).
Review_Mode :: enum u8 {
	Edit,
	Propose,
}

Change_State :: enum u8 {
	Pending,
	Stale,    // its object moved on or went away; it can only be rejected
	Accepted,
	Rejected,
}

// Where a change shows: on an object, on a slide as a whole (its
// background), as a new slide, or on the deck (a master or layout).
Change_Place :: enum u8 {
	Object,
	Slide,
	New_Slide,
	Deck,
}

// What makes a proposed edit stale.
Change_Aspect :: enum u8 {
	Revision,   // the target's own revision
	Background, // a slide's background and Hide Background Graphics
	Exists,     // only that the slide is there
	Hidden,     // a slide's hidden flag
}

Proposed_Edit :: struct {
	target: dagda.Action_Target,
	edit:   string,              // owned
	arg:    dagda.Edit_Argument, // text owned
	aspect: Change_Aspect,
	seen:   u64,                 // the aspect's fingerprint when proposed
}

Proposed_Change :: struct {
	label:  string,        // owned
	place:  Change_Place,
	slide:  deck.Slide_Id, // the slide it shows on; for a new slide, the one it follows
	object: dagda.Object_Id, // the object its chip is pinned to (.Object)
	state:  Change_State,
	edits:  [dynamic]Proposed_Edit,
}

Plan :: struct {
	id:       Plan_Id,
	agent:    string, // owned
	summary:  string, // owned
	proposer: deck.Actor,
	changes:  [dynamic]Proposed_Change,
	loose:    bool,   // collects an agent's direct edits in Propose mode
	batch:    u64,    // the undo step its accepted changes share
}

// Review holds the session's plans. revision changes whenever a plan or a
// change's state does, so a view can tell when to look again.
Review :: struct {
	plans:     [dynamic]Plan,
	agents:    Review_Mode,
	next_id:   u64,
	revision:  u64,
	allocator: mem.Allocator,
}

Review_Error :: enum u8 {
	None,
	Not_Reviewer,  // an agent may propose but never accept, reject or change the mode
	Unknown_Plan,
	Unknown_Change,
	Invalid_Plan,  // not a plan: bad JSON, a missing field, an empty change
	Too_Many,      // more than MAX_PLANS plans, MAX_PLAN_CHANGES changes or MAX_CHANGE_EDITS edits
	Refused_Edit,  // an edit is not advertised for its target, or fails its checks
	Stale,         // the change no longer fits the deck
	Not_Pending,   // already accepted or rejected
	Apply_Failed,  // an edit failed while accepting; nothing was applied
	Alloc_Failed,
}

// Propose_Outcome says why a plan was refused: which change and edit, and
// what the edit's own checks said.
Propose_Outcome :: struct {
	err:      Review_Error,
	change:   int,
	edit:     int,
	result:   dagda.Edit_Result,
	deck_err: deck.Error,
}

Accept_Outcome :: struct {
	err:     Review_Error,
	applied: int, // changes applied
	batch:   u64, // the history batch they share (deck.Change_Info.batch)
	change:  int, // on Stale or Apply_Failed, the change that did not fit
}

// Inputs borrow their strings; propose copies what it keeps.
Edit_Input :: struct {
	target: dagda.Action_Target,
	edit:   string,
	arg:    dagda.Edit_Argument,
}

Change_Input :: struct {
	label: string, // optional: the agent's own label
	edits: []Edit_Input,
}

Plan_Input :: struct {
	agent:   string,
	summary: string,
	changes: []Change_Input,
}

review_init :: proc(r: ^Review, allocator := context.allocator) {
	r^ = {allocator = allocator}
	r.plans.allocator = allocator
}

review_destroy :: proc(r: ^Review) {
	for &p in r.plans { free_plan(r, &p) }
	delete(r.plans)
	r^ = {}
}

// review_clear drops every plan, as opening another document does. The
// mode stays.
review_clear :: proc(r: ^Review) {
	if len(r.plans) == 0 { return }
	for &p in r.plans { free_plan(r, &p) }
	clear(&r.plans)
	r.revision += 1
}

@(private = "file")
free_plan :: proc(r: ^Review, p: ^Plan) {
	for &c in p.changes { free_change(r, &c) }
	delete(p.changes)
	delete(p.agent, r.allocator)
	delete(p.summary, r.allocator)
	p^ = {}
}

@(private = "file")
free_change :: proc(r: ^Review, c: ^Proposed_Change) {
	for e in c.edits {
		delete(e.edit, r.allocator)
		if e.arg.kind == .Text { delete(e.arg.text, r.allocator) }
	}
	delete(c.edits)
	delete(c.label, r.allocator)
	c^ = {}
}

is_reviewer :: proc(actor: deck.Actor) -> bool {
	return actor.origin == .Human
}

// set_agent_mode sets settings.review.agents for the session. Only a person
// may: an agent cannot let itself edit directly.
set_agent_mode :: proc(r: ^Review, mode: Review_Mode, actor: deck.Actor) -> Review_Error {
	if !is_reviewer(actor) { return .Not_Reviewer }
	if r.agents != mode { r.agents = mode; r.revision += 1 }
	return .None
}

plan_by_id :: proc(r: ^Review, id: Plan_Id) -> ^Plan {
	for &p in r.plans { if p.id == id { return &p } }
	return nil
}

// undecided is whether a change still waits for the person: pending or stale.
undecided :: proc(c: Proposed_Change) -> bool {
	return c.state == .Pending || c.state == .Stale
}

// pending_changes counts the changes across plans that still wait for the person.
pending_changes :: proc(r: ^Review) -> (n: int) {
	for p in r.plans { for c in p.changes { if undecided(c) { n += 1 } } }
	return
}

// --- Tables and revisions ---

// table_size is how many edits advertise_into writes for the whole deck.
table_size :: proc(d: ^deck.Deck) -> int {
	n := (30 + 2*len(OBJECT_META_EDITS) + len(BACKGROUND_EDITS) + len(HEADER_FOOTER_EDITS))*d.count + (1 + len(OBJECT_META_EDITS) + len(SHAPE_EDITS) + len(SHAPE_TEXT_EDITS))*deck.shape_count(d)
	for id in d.order[:d.count] {
		s := deck.slide_by_id(d, id)
		n += 12*deck.live_box_count(s) + PLACEHOLDER_EDIT_COUNT*len(deck.extra_placeholders(s)) + len(GROUP_EDITS)*len(s.groups)
	}
	return n
}

// full_table advertises every slide's edits, whatever a window shows.
// The caller deletes the result with allocator.
full_table :: proc(d: ^deck.Deck, allocator := context.allocator) -> ([]dagda.Advertised_Edit, bool) {
	edits, err := make([]dagda.Advertised_Edit, table_size(d), allocator)
	if err != nil { return nil, false }
	n := advertise_into(d, edits)
	return edits[:n], true
}

// current_revision is the revision a target is edited at now: a slide's
// layer revision, an object's, or its master's.
current_revision :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> (dagda.Revision, bool) {
	if s := deck.slide_by_id(d, deck.Slide_Id(id)); s != nil { return s.layer_revision, true }
	if s, rev := deck.object_revision(d, id); s != nil { return rev, true }
	if rev, ok := deck.master_object_revision(d, u64(id)); ok { return rev, true }
	return 0, false
}

@(private = "file")
aspect_of :: proc(edit: string) -> Change_Aspect {
	switch edit {
	case EDIT_SET_BACKGROUND, EDIT_HIDE_BACKGROUND_GRAPHICS: return .Background
	case EDIT_ADD_SLIDE: return .Exists
	case EDIT_SET_HIDDEN: return .Hidden
	}
	return .Revision
}

@(private = "file")
fingerprint :: proc(d: ^deck.Deck, id: dagda.Object_Id, aspect: Change_Aspect) -> (u64, bool) {
	if aspect == .Revision {
		rev, ok := current_revision(d, id)
		return u64(rev), ok
	}
	s := deck.slide_by_id(d, deck.Slide_Id(id))
	if s == nil { return 0, false }
	switch aspect {
	case .Revision:
	case .Background:
		bg := s.background
		h := hash.fnv64a(mem.ptr_to_bytes(&bg))
		return h ~ u64(s.show_master_shapes), true
	case .Exists:
		return 1, true
	case .Hidden:
		return u64(s.hidden), true
	}
	return 0, false
}

// fits is whether a change can still be applied as proposed: every target
// is there and unchanged since the plan was made.
change_fits :: proc(d: ^deck.Deck, c: Proposed_Change) -> bool {
	for e in c.edits {
		now, ok := fingerprint(d, e.target.id, e.aspect)
		if !ok || now != e.seen { return false }
	}
	return true
}

// refresh marks pending changes that no longer fit as stale. A stale change
// never becomes pending again, even if an undo puts its object back. It
// reports whether anything changed.
plan_refresh :: proc(r: ^Review, d: ^deck.Deck) -> bool {
	changed := false
	for &p in r.plans {
		for &c in p.changes {
			if c.state == .Pending && !change_fits(d, c) {
				c.state = .Stale
				changed = true
			}
		}
	}
	if changed { r.revision += 1 }
	return changed
}

// --- Proposing ---

// propose checks every edit of a plan against what the deck advertises and
// each edit's own checks, then keeps the plan. A plan with any edit that
// fails is refused whole, saying which. Nothing in the deck changes. With
// dry_run it checks and keeps nothing.
plan_propose :: proc(r: ^Review, d: ^deck.Deck, input: Plan_Input, proposer: deck.Actor, dry_run := false) -> (id: Plan_Id, out: Propose_Outcome) {
	if len(input.changes) == 0 { return 0, {err = .Invalid_Plan} }
	if len(input.changes) > MAX_PLAN_CHANGES { return 0, {err = .Too_Many} }
	if !dry_run && len(r.plans) >= MAX_PLANS { return 0, {err = .Too_Many} }
	if !utf8.valid_string(input.agent) || !utf8.valid_string(input.summary) { return 0, {err = .Invalid_Plan} }
	table, ok := full_table(d, context.temp_allocator)
	if !ok { return 0, {err = .Alloc_Failed} }
	for c, ci in input.changes {
		if len(c.edits) == 0 { return 0, {err = .Invalid_Plan, change = ci} }
		if len(c.edits) > MAX_CHANGE_EDITS { return 0, {err = .Too_Many, change = ci} }
		if !utf8.valid_string(c.label) { return 0, {err = .Invalid_Plan, change = ci} }
		for e, ei in c.edits {
			if e.edit == EDIT_PROPOSE_PLAN { return 0, {err = .Refused_Edit, change = ci, edit = ei, result = .Not_Handled} }
			if _, res := dagda.validate_edit(table, e.target.id, e.edit, e.arg); res != .Applied {
				return 0, {err = .Refused_Edit, change = ci, edit = ei, result = res}
			}
			check := check_edit(d, e.target, e.edit, e.arg)
			if check.err != .None {
				return 0, {err = .Refused_Edit, change = ci, edit = ei, result = map_deck_error(check.err), deck_err = check.err}
			}
		}
	}
	if dry_run { return 0, {} }
	plan := Plan{proposer = proposer}
	plan.changes.allocator = r.allocator
	if !add_changes(r, d, &plan, input.changes) {
		free_plan(r, &plan)
		return 0, {err = .Alloc_Failed}
	}
	agent := clip_text(strings.trim_space(input.agent), MAX_AGENT_NAME_BYTES)
	if agent == "" { agent = DEFAULT_AGENT_NAME }
	a_err, s_err: mem.Allocator_Error
	plan.agent, a_err = strings.clone(agent, r.allocator)
	plan.summary, s_err = strings.clone(clip_text(strings.trim_space(input.summary), MAX_SUMMARY_BYTES), r.allocator)
	if a_err != nil || s_err != nil {
		free_plan(r, &plan)
		return 0, {err = .Alloc_Failed}
	}
	r.next_id += 1
	plan.id = Plan_Id(r.next_id)
	if _, e := append(&r.plans, plan); e != nil {
		free_plan(r, &plan)
		return 0, {err = .Alloc_Failed}
	}
	r.revision += 1
	return plan.id, {}
}

@(private = "file")
add_changes :: proc(r: ^Review, d: ^deck.Deck, plan: ^Plan, changes: []Change_Input) -> bool {
	for c in changes {
		pc := Proposed_Change{}
		pc.edits.allocator = r.allocator
		for e in c.edits {
			pe := Proposed_Edit{target = e.target, arg = e.arg, aspect = aspect_of(e.edit)}
			pe.seen, _ = fingerprint(d, e.target.id, pe.aspect)
			err: mem.Allocator_Error
			pe.edit, err = strings.clone(e.edit, r.allocator)
			if err == nil && e.arg.kind == .Text {
				pe.arg.text, err = strings.clone(e.arg.text, r.allocator)
				if err != nil { delete(pe.edit, r.allocator) }
			}
			if err == nil {
				if _, ae := append(&pc.edits, pe); ae != nil {
					err = ae
					delete(pe.edit, r.allocator)
					if pe.arg.kind == .Text { delete(pe.arg.text, r.allocator) }
				}
			}
			if err != nil { free_change(r, &pc); return false }
		}
		place_change(d, &pc)
		buf: [256]u8
		label := clip_text(strings.trim_space(c.label), MAX_LABEL_BYTES)
		if label == "" { label = change_label(d, pc, buf[:]) }
		err: mem.Allocator_Error
		pc.label, err = strings.clone(label, r.allocator)
		if err != nil { free_change(r, &pc); return false }
		if _, ae := append(&plan.changes, pc); ae != nil { free_change(r, &pc); return false }
	}
	return true
}

// place_change finds where a change's chip goes from its first edit.
@(private = "file")
place_change :: proc(d: ^deck.Deck, c: ^Proposed_Change) {
	e := c.edits[0]
	id := e.target.id
	if s := deck.slide_by_id(d, deck.Slide_Id(id)); s != nil {
		c.slide = s.id
		c.place = e.edit == EDIT_ADD_SLIDE ? .New_Slide : .Slide
		return
	}
	if s, _ := deck.object_revision(d, id); s != nil {
		c.slide, c.object, c.place = s.id, id, .Object
		return
	}
	c.place = .Deck
}

// propose_json reads a plan from JSON and proposes it:
//
//   {"agent": "Layout helper", "summary": "Tighten slide 2",
//    "changes": [{"label": "Title → Inter Bold", "edits": [EDIT, ...]}, ...],
//    "edits": [EDIT, ...]}
//
// EDIT is {"object": "<id>", "revision": "<n>", "edit": "<name>"} with the
// edit's argument as "text": "..." or "rect": {"x", "y", "width",
// "height"} (none for an edit without one), and an optional "label". IDs and
// revisions are decimal strings or integers. "changes" groups edits into
// one chip each; every entry of "edits" is a change of its own. agent,
// summary and labels are optional; a change without a label gets one made
// from its edits.
plan_propose_json :: proc(r: ^Review, d: ^deck.Deck, text: string, proposer: deck.Actor, dry_run := false) -> (Plan_Id, Propose_Outcome) {
	if len(text) > MAX_PLAN_BYTES || !utf8.valid_string(text) { return 0, {err = .Invalid_Plan} }
	value, jerr := json.parse_string(text, parse_integers = true, allocator = context.temp_allocator)
	if jerr != .None { return 0, {err = .Invalid_Plan} }
	obj, is_obj := value.(json.Object)
	if !is_obj { return 0, {err = .Invalid_Plan} }
	input: Plan_Input
	ok: bool
	if input.agent, ok = optional_string(obj, "agent"); !ok { return 0, {err = .Invalid_Plan} }
	if input.summary, ok = optional_string(obj, "summary"); !ok { return 0, {err = .Invalid_Plan} }
	changes := make([dynamic]Change_Input, context.temp_allocator)
	if v, has := obj["changes"]; has {
		list, is_list := v.(json.Array)
		if !is_list { return 0, {err = .Invalid_Plan} }
		for item in list {
			c, is_c := item.(json.Object)
			if !is_c { return 0, {err = .Invalid_Plan} }
			ci := Change_Input{}
			if ci.label, ok = optional_string(c, "label"); !ok { return 0, {err = .Invalid_Plan} }
			edits, is_edits := c["edits"].(json.Array)
			if !is_edits { return 0, {err = .Invalid_Plan} }
			out := make([]Edit_Input, len(edits), context.temp_allocator)
			for ev, i in edits {
				if out[i], _, ok = parse_edit(ev); !ok { return 0, {err = .Invalid_Plan, change = len(changes), edit = i} }
			}
			ci.edits = out
			append(&changes, ci)
		}
	}
	if v, has := obj["edits"]; has {
		list, is_list := v.(json.Array)
		if !is_list { return 0, {err = .Invalid_Plan} }
		for ev in list {
			e, label, eok := parse_edit(ev)
			if !eok { return 0, {err = .Invalid_Plan, change = len(changes)} }
			one := make([]Edit_Input, 1, context.temp_allocator)
			one[0] = e
			append(&changes, Change_Input{label = label, edits = one})
		}
	}
	input.changes = changes[:]
	return plan_propose(r, d, input, proposer, dry_run)
}

@(private = "file")
optional_string :: proc(obj: json.Object, key: string) -> (string, bool) {
	v, has := obj[key]
	if !has { return "", true }
	if _, is_null := v.(json.Null); is_null { return "", true }
	s, is_s := v.(json.String)
	return s, is_s
}

@(private = "file")
json_u64 :: proc(v: json.Value) -> (u64, bool) {
	#partial switch x in v {
	case json.Integer:
		return u64(x), x > 0
	case json.String:
		n, ok := strconv.parse_u64_of_base(x, 10)
		return n, ok
	}
	return 0, false
}

@(private = "file")
json_f32 :: proc(v: json.Value) -> (f32, bool) {
	#partial switch x in v {
	case json.Integer: return f32(x), true
	case json.Float:   return f32(x), true
	}
	return 0, false
}

@(private = "file")
parse_edit :: proc(v: json.Value) -> (e: Edit_Input, label: string, ok: bool) {
	obj := v.(json.Object) or_return
	id := json_u64(obj["object"]) or_return
	if id == 0 { return }
	rev := json_u64(obj["revision"]) or_return
	e.target = {id = dagda.Object_Id(id), base_revision = dagda.Revision(rev)}
	e.edit = obj["edit"].(json.String) or_return
	label = optional_string(obj, "label") or_return
	e.arg = {kind = .None}
	if rv, has := obj["rect"]; has {
		r := rv.(json.Object) or_return
		x := json_f32(r["x"]) or_return
		y := json_f32(r["y"]) or_return
		w := json_f32(r["width"]) or_return
		h := json_f32(r["height"]) or_return
		e.arg = {kind = .Rect, rect = {x, y, w, h}}
	} else if tv, has_text := obj["text"]; has_text {
		e.arg = {kind = .Text, text = tv.(json.String) or_return}
	}
	return e, label, true
}

// propose_plan_edit is the propose_plan advertised edit: a plan as JSON,
// committed on any slide at its current revision. The plan does not change
// the deck, so the slide's revision stays as it was.
propose_plan_edit :: proc(r: ^Review, d: ^deck.Deck, _: []dagda.Advertised_Edit, target: dagda.Action_Target, text: string, actor: deck.Actor) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	if s.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = s.layer_revision} }
	if r == nil { return {err = .Unknown_Role, revision = s.layer_revision} }
	_, out := plan_propose_json(r, d, text, actor)
	if out.err != .None { return {err = plan_deck_error(out), revision = s.layer_revision} }
	return {revision = s.layer_revision}
}

check_plan_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, text: string) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	if s.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = s.layer_revision} }
	scratch: Review
	_, out := plan_propose_json(&scratch, d, text, {}, dry_run = true)
	if out.err != .None { return {err = plan_deck_error(out), revision = s.layer_revision} }
	return {revision = s.layer_revision}
}

@(private = "file")
plan_deck_error :: proc(out: Propose_Outcome) -> deck.Error {
	#partial switch out.err {
	case .Alloc_Failed: return .Alloc_Failed
	case .Refused_Edit:
		// The edit's own stale target reads as the plan's.
		if out.result == .Stale_Revision { return .Stale_Revision }
		if out.result == .Unknown_Object { return .Unknown_Object }
	}
	return .Invalid_Position
}

// proposable is whether an agent's direct edit can wait as a proposal in
// Propose mode. propose_plan itself always runs.
proposable :: proc(edit: string) -> bool {
	return edit != EDIT_PROPOSE_PLAN
}

// propose_one keeps an agent's direct edit as a proposal (Propose mode).
// Edits made this way gather in one plan per proposer while it waits. The
// result is Applied: the edit was taken, for the person to decide on; its
// target's revision does not move.
propose_one :: proc(r: ^Review, d: ^deck.Deck, edits: []dagda.Advertised_Edit, target: dagda.Action_Target, edit: string, arg: dagda.Edit_Argument, actor: deck.Actor) -> Commit_Outcome {
	if _, res := dagda.validate_edit(edits, target.id, edit, arg); res != .Applied {
		return {result = res}
	}
	check := check_edit(d, target, edit, arg)
	if check.err != .None {
		return {result = map_deck_error(check.err), current_revision = check.revision, deck_err = check.err, dispatched = true}
	}
	one := [1]Edit_Input{{target = target, edit = edit, arg = arg}}
	change := [1]Change_Input{{edits = one[:]}}
	for &p in r.plans {
		if !p.loose || p.proposer != actor || len(p.changes) >= MAX_PLAN_CHANGES { continue }
		if !add_changes(r, d, &p, change[:]) { return {result = .Alloc_Failed, deck_err = .Alloc_Failed} }
		r.revision += 1
		return {result = .Applied, current_revision = check.revision, dispatched = true}
	}
	id, out := plan_propose(r, d, {changes = change[:]}, actor)
	if out.err != .None {
		return {result = out.err == .Alloc_Failed ? .Alloc_Failed : .Not_Handled, current_revision = check.revision, dispatched = true}
	}
	plan_by_id(r, id).loose = true
	return {result = .Applied, current_revision = check.revision, dispatched = true}
}

// add_slide_edit is the add_slide advertised edit on a slide: a new Title
// and Content slide right after it, its title the argument, in one undo step.
add_slide_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, title: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil { return {err = .Unknown_Object} }
	rev := s.layer_revision
	if rev != target.base_revision { return {err = .Stale_Revision, revision = rev} }
	if !utf8.valid_string(title) { return {err = .Invalid_Text, revision = rev} }
	if d.count >= deck.MAX_SLIDES { return {err = .Deck_Full, revision = rev} }
	if !apply { return {revision = rev} }
	_, err := deck.add_slide(d, title, actor, after = s.id)
	return {err = err, revision = s.layer_revision, changed = err == .None}
}

// --- Deciding ---

@(private = "file")
reviewer_actor :: proc(reviewer: deck.Actor) -> deck.Actor {
	// The person's undo history, marked as the agent's change.
	return {author = reviewer.author, origin = .Agent}
}

// accept applies the chosen changes of a plan (all its pending ones when
// changes is nil) as one undo step of reviewer's. Accepting more of the same
// plan straight after joins that step, so accepting two chips one by one
// and rejecting the rest leaves one undo step, as Accept with both would. A chosen change that is
// stale or already decided refuses the whole accept, changing nothing; with
// nil, stale changes are left for the person to reject. If an edit fails
// while applying, everything applied is taken back, the change is marked
// stale and the result is Apply_Failed.
plan_accept :: proc(r: ^Review, d: ^deck.Deck, plan: Plan_Id, changes: []int, reviewer: deck.Actor) -> (out: Accept_Outcome) {
	if !is_reviewer(reviewer) { return {err = .Not_Reviewer} }
	p := plan_by_id(r, plan)
	if p == nil { return {err = .Unknown_Plan} }
	plan_refresh(r, d)
	chosen := make([dynamic]int, context.temp_allocator)
	if changes == nil {
		for c, i in p.changes { if c.state == .Pending { append(&chosen, i) } }
	} else {
		for i in changes {
			if i < 0 || i >= len(p.changes) { return {err = .Unknown_Change, change = i} }
			#partial switch p.changes[i].state {
			case .Stale: return {err = .Stale, change = i}
			case .Accepted, .Rejected: return {err = .Not_Pending, change = i}
			}
			dup := false
			for j in chosen { if j == i { dup = true } }
			if !dup { append(&chosen, i) }
		}
	}
	if len(chosen) == 0 { return {} }
	// Revisions of what the plan's other changes target, to carry them past
	// this accept: a plan's changes are made to go together.
	Seen :: struct { change, edit: int, rev: u64 }
	before := make([dynamic]Seen, context.temp_allocator)
	for c, ci in p.changes {
		if c.state != .Pending { continue }
		for e, ei in c.edits {
			if e.aspect != .Revision { continue }
			if now, ok := fingerprint(d, e.target.id, .Revision); ok && now == e.seen {
				append(&before, Seen{ci, ei, now})
			}
		}
	}
	actor := reviewer_actor(reviewer)
	mark := deck.batch_mark(d)
	for ci in chosen {
		for e in p.changes[ci].edits {
			table, ok := full_table(d, context.temp_allocator)
			rev, found := current_revision(d, e.target.id)
			res: Commit_Outcome
			if ok && found {
				res = commit_declared(d, table, {id = e.target.id, base_revision = rev}, e.edit, e.arg, actor)
			} else {
				res = {result = ok ? .Unknown_Object : .Alloc_Failed}
			}
			if res.result != .Applied {
				if batch := deck.batch_seal(d, mark, actor.author); batch != 0 {
					deck.undo(d, actor)
					deck.clear_redo(d, actor.author)
				}
				p.changes[ci].state = .Stale
				r.revision += 1
				return {err = .Apply_Failed, change = ci}
			}
		}
	}
	// Changes accepted one after another, with nothing between, stay one step.
	out.batch = deck.batch_seal(d, mark, actor.author, p.batch)
	p.batch = out.batch
	out.applied = len(chosen)
	for ci in chosen { p.changes[ci].state = .Accepted }
	for s in before {
		c := &p.changes[s.change]
		if c.state != .Pending { continue }
		e := &c.edits[s.edit]
		if now, ok := fingerprint(d, e.target.id, .Revision); ok {
			e.seen = now
			e.target.base_revision = dagda.Revision(now)
		}
	}
	r.revision += 1
	plan_refresh(r, d)
	drop_decided(r)
	return
}

// reject decides against the chosen changes (every undecided one when
// changes is nil). The deck does not change.
plan_reject :: proc(r: ^Review, plan: Plan_Id, changes: []int, reviewer: deck.Actor) -> Review_Error {
	if !is_reviewer(reviewer) { return .Not_Reviewer }
	p := plan_by_id(r, plan)
	if p == nil { return .Unknown_Plan }
	if changes == nil {
		for &c in p.changes { if undecided(c) { c.state = .Rejected } }
	} else {
		for i in changes {
			if i < 0 || i >= len(p.changes) { return .Unknown_Change }
			if !undecided(p.changes[i]) { return .Not_Pending }
		}
		for i in changes { p.changes[i].state = .Rejected }
	}
	r.revision += 1
	drop_decided(r)
	return .None
}

// A plan with nothing left to decide goes.
@(private = "file")
drop_decided :: proc(r: ^Review) {
	for i := len(r.plans) - 1; i >= 0; i -= 1 {
		left := false
		for c in r.plans[i].changes { if undecided(c) { left = true; break } }
		if !left {
			free_plan(r, &r.plans[i])
			ordered_remove(&r.plans, i)
		}
	}
}

// --- Preview ---

// preview_change returns a copy of the deck with one change applied, for
// showing it in place. The live deck, its revisions and history do not
// change. The copy's revisions start at PREVIEW_REVISION_BASE. Release it
// with preview_deck_destroy.
preview_change :: proc(d: ^deck.Deck, c: Proposed_Change, allocator := context.allocator) -> (^deck.Deck, Review_Error) {
	if !change_fits(d, c) { return nil, .Stale }
	data, serr := deck.save(d, allocator)
	if serr != .None { return nil, .Apply_Failed }
	defer delete(data, allocator)
	copy_deck, aerr := new(deck.Deck, allocator)
	if aerr != nil { return nil, .Alloc_Failed }
	copy_deck.revision = PREVIEW_REVISION_BASE
	if deck.load(copy_deck, data, allocator, .On_Use) != .None {
		free(copy_deck, allocator)
		return nil, .Apply_Failed
	}
	for e in c.edits {
		table, ok := full_table(copy_deck, context.temp_allocator)
		rev, found := current_revision(copy_deck, e.target.id)
		if !ok || !found || commit_declared(copy_deck, table, {id = e.target.id, base_revision = rev}, e.edit, e.arg, {}).result != .Applied {
			preview_deck_destroy(copy_deck, allocator)
			return nil, .Apply_Failed
		}
	}
	return copy_deck, .None
}

preview_deck_destroy :: proc(p: ^deck.Deck, allocator := context.allocator) {
	if p == nil { return }
	deck.destroy(p)
	free(p, allocator)
}

// --- Labels ---

// clip_text cuts text to at most limit bytes on a character boundary.
clip_text :: proc(text: string, limit: int) -> string {
	if len(text) <= limit { return text }
	return text[:dagda.clamp_grapheme_boundary(text, limit)]
}

// object_noun names what an object is: "Title", "Picture", "Text box".
object_noun :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> string {
	if s, f := deck.field_by_id(d, id); f != nil {
		switch f.info.role {
		case deck.ROLE_TITLE: return "Title"
		case deck.ROLE_NOTES: return "Notes"
		case deck.ROLE_TEXT_BOX: return "Text box"
		}
		if ph := deck.placeholder_of_field(s, f); ph != nil && ph.kind == .Subtitle { return "Subtitle" }
		return f.info.role == deck.ROLE_BODY ? "Body" : "Placeholder"
	}
	if _, sh, _ := deck.find_shape(d, id); sh != nil {
		switch sh.kind {
		case .Picture:   return "Picture"
		case .Rectangle: return "Rectangle"
		case .Ellipse:   return "Ellipse"
		case .Line:      return "Line"
		}
	}
	if _, g := deck.group_slide(d, id); g != nil { return "Group" }
	if deck.slide_by_id(d, deck.Slide_Id(id)) != nil { return "Slide" }
	return "Object"
}

@(private = "file")
lower_first :: proc(s: string, buf: []u8) -> string {
	n := copy(buf, s)
	if n > 0 && buf[0] >= 'A' && buf[0] <= 'Z' { buf[0] += 'a' - 'A' }
	return string(buf[:n])
}

@(private = "file")
object_rect :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> (deck.Box_Rect, bool) {
	if _, f := deck.field_by_id(d, id); f != nil { return f.rect, true }
	if _, sh, _ := deck.find_shape(d, id); sh != nil { return sh.rect, true }
	if s, g := deck.group_slide(d, id); g != nil {
		return deck.group_bounds(d, s, id)
	}
	return {}, false
}

// An edit's label as "Noun → value" (value set) or a phrase of its own.
@(private = "file")
Edit_Label :: struct {
	noun:   string,
	value:  string,
	phrase: string,
}

@(private = "file")
after_range :: proc(arg: string) -> string {
	// Format edits start "start,end,".
	_, _, rest := strings.partition(arg, ",")
	_, _, value := strings.partition(rest, ",")
	return value
}

@(private = "file")
edit_label :: proc(d: ^deck.Deck, e: Proposed_Edit, buf: []u8) -> Edit_Label {
	id := e.target.id
	noun := object_noun(d, id)
	low_buf: [32]u8
	low := lower_first(noun, low_buf[:])
	text := e.arg.text
	switch e.edit {
	case EDIT_REPLACE_TEXT:
		line := text
		if i := strings.index_byte(line, '\n'); i >= 0 { line = line[:i] }
		clipped := clip_text(line, 28)
		more := len(clipped) < len(text) ? "…" : ""
		return {noun = noun, value = fmt.bprintf(buf, "“%s%s”", clipped, more)}
	case EDIT_SET_RECT:
		from, ok := object_rect(d, id)
		to := box_rect(e.arg.rect)
		if !ok { return {phrase = fmt.bprintf(buf, "Move %s", low)} }
		if to.width == from.width && to.height == from.height {
			dx, dy := to.x - from.x, to.y - from.y
			way := abs(dx) >= abs(dy) ? (dx < 0 ? "left" : "right") : (dy < 0 ? "up" : "down")
			return {phrase = fmt.bprintf(buf, "Move %s %s", low, way)}
		}
		if to.x == from.x && to.y == from.y {
			bigger := i64(to.width) * i64(to.height) > i64(from.width) * i64(from.height)
			return {phrase = fmt.bprintf(buf, "%s %s", bigger ? "Enlarge" : "Shrink", low)}
		}
		return {phrase = fmt.bprintf(buf, "Move and resize %s", low)}
	case EDIT_SET_SIZE:
		return {phrase = fmt.bprintf(buf, "Resize %s", low)}
	case FAMILY:
		return {noun = noun, value = fmt.bprintf(buf, "%s", after_range(text))}
	case CHAR_STYLE:
		name, _, state := strings.partition(after_range(text), ",")
		word := name == "bold" ? "Bold" : name == "italic" ? "Italic" : "Underline"
		return {noun = noun, value = fmt.bprintf(buf, "%s%s", state == "off" ? "Not " : "", state == "off" ? name : word)}
	case SIZE:
		v := after_range(text)
		return {noun = noun, value = v == "inherit" ? "default size" : fmt.bprintf(buf, "%s pt", v)}
	case "set_font_size":
		return {noun = noun, value = fmt.bprintf(buf, "%s pt", text)}
	case INK:
		return {noun = fmt.bprintf(buf[128:], "%s text", noun), value = fmt.bprintf(buf, "%s", after_range(text))}
	case PARA_ALIGN:
		v := after_range(text)
		word := v == "center" ? "Centered" : v == "right" ? "Right aligned" : "Left aligned"
		return {noun = noun, value = word}
	case EDIT_SET_BACKGROUND:
		v := strings.trim_space(text)
		if v == "inherit" { v = "layout's" }
		else if strings.has_prefix(v, "scheme ") { v = v[len("scheme "):] }
		else if strings.has_prefix(v, "picture") { v = "picture" }
		return {noun = "Background", value = fmt.bprintf(buf, "%s", v)}
	case EDIT_HIDE_BACKGROUND_GRAPHICS:
		hide := strings.trim_space(text) == "true" || strings.trim_space(text) == "1"
		return {phrase = hide ? "Hide background graphics" : "Show background graphics"}
	case EDIT_APPLY_BACKGROUND_TO_ALL:
		return {phrase = "Background on every slide"}
	case EDIT_ADD_SLIDE:
		at := deck.slide_index(d, deck.Slide_Id(id))
		return {phrase = fmt.bprintf(buf, "New slide after %d", at + 1)}
	case EDIT_SET_HIDDEN:
		return {phrase = text == "true" || text == "1" ? "Hide slide" : "Show slide"}
	case "set_fill":
		return {noun = fmt.bprintf(buf[128:], "%s fill", noun), value = fmt.bprintf(buf, "%s", clip_text(text, 7))}
	case "set_outline":
		return {noun = fmt.bprintf(buf[128:], "%s outline", noun), value = fmt.bprintf(buf, "%s", clip_text(text, 7))}
	case "delete_shape", "delete_text_box", EDIT_DELETE_GROUP:
		return {phrase = fmt.bprintf(buf, "Delete %s", low)}
	case "bring_forward":
		return {phrase = fmt.bprintf(buf, "Bring %s forward", low)}
	case "send_backward":
		return {phrase = fmt.bprintf(buf, "Send %s backward", low)}
	case EDIT_CROP_PICTURE:
		switch text {
		case "fill":  return {phrase = "Crop picture to fill"}
		case "fit":   return {phrase = "Fit picture"}
		case "reset": return {phrase = "Reset picture"}
		}
		return {phrase = fmt.bprintf(buf, "Crop picture to %s", clip_text(text, 12))}
	case EDIT_SET_PICTURE_CROP:
		return {phrase = "Crop picture"}
	case EDIT_SET_ALT_TEXT:
		if text == "" { return {phrase = "Remove alt text"} }
		return {phrase = fmt.bprintf(buf, "Alt text “%s”", clip_text(text, 24))}
	case EDIT_SET_DECORATIVE:
		return {phrase = text == "true" || text == "1" ? "Mark picture decorative" : "Unmark picture decorative"}
	case EDIT_SET_OBJECT_NAME:
		return {phrase = fmt.bprintf(buf, "Rename %s “%s”", low, clip_text(text, 24))}
	case EDIT_SET_OBJECT_HIDDEN:
		return {phrase = fmt.bprintf(buf, "%s %s", text == "true" || text == "1" ? "Hide" : "Show", low)}
	case EDIT_UNGROUP:
		return {phrase = "Ungroup"}
	}
	spaced, _ := strings.replace_all(e.edit, "_", " ", context.temp_allocator)
	return {phrase = fmt.bprintf(buf, "%s: %s", noun, spaced)}
}

// change_label makes a change's chip label from its edits: "Title → Inter
// Bold" for value edits of one object, else the first edit's phrase and how
// many more there are.
change_label :: proc(d: ^deck.Deck, c: Proposed_Change, out: []u8) -> string {
	if len(c.edits) == 0 { return "" }
	bufs: [MAX_CHANGE_EDITS][256]u8
	labels: [MAX_CHANGE_EDITS]Edit_Label
	same := true
	for e, i in c.edits {
		labels[i] = edit_label(d, e, bufs[i][:])
		if labels[i].value == "" || labels[i].noun != labels[0].noun { same = false }
	}
	b := strings.builder_from_bytes(out)
	first := labels[0]
	if same {
		fmt.sbprintf(&b, "%s → ", first.noun)
		for l, i in labels[:len(c.edits)] {
			if i > 0 { strings.write_byte(&b, ' ') }
			strings.write_string(&b, l.value)
		}
	} else {
		if first.value != "" { fmt.sbprintf(&b, "%s → %s", first.noun, first.value) }
		else { strings.write_string(&b, first.phrase) }
		if len(c.edits) > 1 { fmt.sbprintf(&b, " (+%d)", len(c.edits) - 1) }
	}
	return clip_text(strings.to_string(b), MAX_LABEL_BYTES)
}
