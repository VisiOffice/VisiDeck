// Reviewing an agent's plan (#78) on the desktop.
//
// An agent proposes a plan through the advertised propose_plan edit (see
// edit_bridge/plan.odin). Its changes show as chips: a change to an object
// on the slide in view is pinned beside that object, above it when there is
// room, else below, else just inside its top edge, so it does not sit on
// the object's text; a change to the slide as a whole (its background, a new
// slide after it) or to another slide is listed in the review bar above the
// stage. The bar names the agent and holds Accept All and Reject All.
//
// Each chip is three buttons: the change's label, Accept (✓) and Reject
// (×). Hovering or focusing any of them previews the change in place: the
// stage draws a copy of the deck with that change made, and the deck itself
// is untouched. Activating the label pins the preview (and shows the slide
// the change is on). A stale change, whose object was edited or deleted
// since the plan came, says so, and its Accept is disabled.
//
// Chips are drawn in the chrome's opaque colours, so they read the same
// over any slide, and they are chrome elements: they stay their size and
// follow their object through zoom, scroll and resize.
//
// Keyboard: F6 reaches the review bar; Tab moves through the chips and
// their buttons, Enter or Space activates one. Every button has an
// accessible name that says the change. An agent may propose but never
// accept or reject: activating Accept or Reject as an agent (through the
// driver's invoke) is refused. Keys and clicks are the person's.
package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import bridge "../edit_bridge"

REVIEW_CHIPS :: 12
REVIEW_LABEL_BYTES :: 112
REVIEW_NAME_BYTES :: 160
REVIEW_ID_FIXED :: 7
REVIEW_VIEW_ID_COUNT :: REVIEW_ID_FIXED + 3 * REVIEW_CHIPS + 1 // + Edit > Review Agent Edits
REVIEW_ELEMENT_COUNT :: REVIEW_ID_FIXED - 1 + 3 * REVIEW_CHIPS
REVIEW_BUTTONS :: 2 + 3 * REVIEW_CHIPS
REVIEW_A11Y :: 3 + 3 * REVIEW_CHIPS
REVIEW_SCOPE_INDEX :: RIBBON_SCOPE_BASE + RIBBON_SCOPES

ROLE_REVIEW_BAR :: "review.bar"
ROLE_REVIEW_HEADER :: "review.header"
ROLE_REVIEW_MORE :: "review.more"
ROLE_REVIEW_ACCEPT_ALL :: "review.accept_all"
ROLE_REVIEW_REJECT_ALL :: "review.reject_all"
ROLE_REVIEW_CHIP :: "review.chip"
ROLE_REVIEW_ACCEPT :: "review.accept"
ROLE_REVIEW_REJECT :: "review.reject"
ROLE_REVIEW_SCOPE :: "review.scope"

ACCEPT_ALL_LABEL :: "Accept All"
REJECT_ALL_LABEL :: "Reject All"

// A change, by plan and index: what a slot shows, what is previewed.
Review_Key :: struct {
	plan:   bridge.Plan_Id,
	change: int,
}

Review_Slot :: struct {
	key:       Review_Key,
	on_object: bool, // pinned to its object, else in the bar
}

Review_View :: struct {
	store: bridge.Review,
	// The fixed IDs: the bar, its border, header, "more" label, Accept All,
	// Reject All and the focus scope; then each slot's label, Accept and Reject.
	bar_id, border_id, header_id, more_id, accept_all_id, reject_all_id, scope_id: dagda.Object_Id,
	chip_ids, accept_ids, reject_ids: [REVIEW_CHIPS]dagda.Object_Id,
	agents_command: dagda.Object_Id, // Edit > Review Agent Edits (review_agents.odin)
	slots:      [REVIEW_CHIPS]Review_Slot,
	slot_count: int,
	hidden:     int, // undecided changes beyond REVIEW_CHIPS
	texts:      [REVIEW_CHIPS][REVIEW_LABEL_BYTES]u8,
	text_lens:  [REVIEW_CHIPS]int,
	names:      [3 * REVIEW_CHIPS][REVIEW_NAME_BYTES]u8,
	header:     [256]u8,
	header_len: int,
	more:       [32]u8,
	more_len:   int,
	message:    [128]u8,
	message_len: int,
	message_plan: bridge.Plan_Id, // the plan the message is about
	members:    [REVIEW_BUTTONS]dagda.Object_Id,
	// What the person points at, has focused, or pinned.
	hovered, focused, pinned: Maybe(Review_Key),
	focused_id: dagda.Object_Id, // the chip button with keyboard focus
	// The copy of the deck the stage shows while previewing, and the key and
	// revisions it was made for. Retired copies stay alive two more frames:
	// the host may still read the frame that borrowed their text.
	preview:     ^deck.Deck,
	preview_key: Review_Key,
	preview_doc: dagda.Revision,
	preview_rev: u64,
	retired:     [2]^deck.Deck,
	// Set while window_canvas draws the preview (review_swap_in).
	swapped_doc: ^deck.Deck,
	swapped_selected: deck.Slide_Id,
	swapped:     bool,
}

review_init :: proc(w: ^Window) {
	bridge.review_init(&w.review.store)
}

review_view_ids :: proc(w: ^Window, out: []^dagda.Object_Id) -> (n: int) {
	r := &w.review
	for id in ([REVIEW_ID_FIXED]^dagda.Object_Id{&r.bar_id, &r.border_id, &r.header_id, &r.more_id, &r.accept_all_id, &r.reject_all_id, &r.scope_id}) {
		out[n] = id
		n += 1
	}
	for i in 0 ..< REVIEW_CHIPS {
		out[n], out[n + 1], out[n + 2] = &r.chip_ids[i], &r.accept_ids[i], &r.reject_ids[i]
		n += 3
	}
	out[n] = &r.agents_command
	n += 1
	return
}

// review_reset drops every plan and preview, as opening or starting another
// document does.
review_reset :: proc(w: ^Window) {
	r := &w.review
	bridge.review_clear(&r.store)
	r.hovered, r.focused, r.pinned, r.focused_id = nil, nil, nil, 0
	r.message_len = 0
	review_retire(w)
}

@(private = "file")
review_retire :: proc(w: ^Window) {
	r := &w.review
	if r.preview == nil { return }
	bridge.preview_deck_destroy(r.retired[1])
	r.retired[1] = r.retired[0]
	r.retired[0] = r.preview
	r.preview = nil
}

// The plan under review: the oldest with anything left to decide.
review_plan :: proc(w: ^Window) -> ^bridge.Plan {
	for &p in w.review.store.plans {
		for c in p.changes { if bridge.undecided(c) { return &p } }
	}
	return nil
}

@(private = "file")
review_change :: proc(w: ^Window, key: Review_Key) -> ^bridge.Proposed_Change {
	p := bridge.plan_by_id(&w.review.store, key.plan)
	if p == nil || key.change < 0 || key.change >= len(p.changes) { return nil }
	c := &p.changes[key.change]
	return bridge.undecided(c^) ? c : nil
}

review_active :: proc(w: ^Window) -> bool {
	return !w.presenting && !w.sorter.active && !w.master_view.active && review_plan(w) != nil
}

// Whether a change shows beside its object rather than in the bar.
@(private = "file")
review_on_object :: proc(w: ^Window, c: ^bridge.Proposed_Change) -> bool {
	if c.place != .Object || c.slide != w.selected { return false }
	snap, ok := box_snapshot(w, c.object)
	return ok && snap.slide == w.selected
}

// review_bar_height is the room the bar takes above the stage: a row for
// the header and its buttons, and one for changes not on an object in view.
review_bar_height :: proc(w: ^Window) -> f32 {
	if !review_active(w) { return 0 }
	p := review_plan(w)
	rows := 1
	for &c in p.changes {
		if bridge.undecided(c) && !review_on_object(w, &c) { rows = 2; break }
	}
	return f32(rows) * (w.chrome.button_h + 8) + 4
}

// review_zoom_rect maps a rectangle in canvas coordinates through the
// stage's zoom, as the host draws the slide.
review_zoom_rect :: proc(w: ^Window, r: dagda.Rect) -> dagda.Rect {
	z := w.zoom.canvas_zoom
	if !(z.scale > 0) { return r }
	cx := z.region.x + z.region.width * 0.5
	cy := z.region.y + z.region.height * 0.5
	return {cx + z.scale * (r.x - cx - z.pan.x), cy + z.scale * (r.y - cy - z.pan.y), r.width * z.scale, r.height * z.scale}
}

// --- Preview ---

// The change to preview: the focused chip's, else the pinned one, else the
// hovered one.
@(private = "file")
review_preview_key :: proc(w: ^Window) -> (Review_Key, bool) {
	r := &w.review
	for k in ([3]Maybe(Review_Key){r.focused, r.pinned, r.hovered}) {
		if key, ok := k.?; ok && review_change(w, key) != nil { return key, true }
	}
	return {}, false
}

// Nothing previews while the person is in the middle of something on the slide.
@(private = "file")
review_preview_allowed :: proc(w: ^Window) -> bool {
	b := &w.box
	return !w.presenting && !w.sorter.active && !w.master_view.active && !dialog_open(w) &&
	       b.drag.target.id == 0 && !b.multi.moving && !b.multi.marquee && !w.crop.active &&
	       w.shape_text.editing == 0 && !w.format.selection.active && !w.placement.active
}

// review_frame runs before the frame is described: it marks stale changes
// and makes or drops the preview copy.
review_frame :: proc(w: ^Window) {
	r := &w.review
	bridge.plan_refresh(&r.store, w.doc)
	if key, ok := r.pinned.?; ok && review_change(w, key) == nil { r.pinned = nil }
	key, want := review_preview_key(w)
	want = want && review_preview_allowed(w)
	if want && r.preview != nil && r.preview_key == key && r.preview_doc == w.doc.revision && r.preview_rev == r.store.revision {
		return
	}
	review_retire(w)
	if !want { return }
	c := review_change(w, key)
	if c == nil || c.state != .Pending { return }
	copy_deck, err := bridge.preview_change(w.doc, c^)
	if err != .None { return }
	r.preview, r.preview_key, r.preview_doc, r.preview_rev = copy_deck, key, w.doc.revision, r.store.revision
}

// review_previewing is whether the stage shows the preview copy this frame.
review_previewing :: proc(w: ^Window) -> bool {
	return w.review.preview != nil && review_preview_allowed(w)
}

// review_swap_in points the window at the preview copy for drawing the
// slide, showing the slide the change is on (or the new slide). Call
// review_swap_out after the slide's elements.
review_swap_in :: proc(w: ^Window) -> bool {
	r := &w.review
	if !review_previewing(w) { return false }
	c := review_change(w, r.preview_key)
	if c == nil { return false }
	show := c.slide
	if c.place == .New_Slide {
		for id in r.preview.order[:r.preview.count] {
			if deck.slide_by_id(w.doc, id) == nil { show = id; break }
		}
	}
	if deck.slide_by_id(r.preview, show) == nil { return false }
	r.swapped_doc, r.swapped_selected, r.swapped = w.doc, w.selected, true
	w.doc, w.selected = r.preview, show
	return true
}

review_swap_out :: proc(w: ^Window) {
	r := &w.review
	if !r.swapped { return }
	w.doc, w.selected = r.swapped_doc, r.swapped_selected
	r.swapped = false
}

// --- Elements ---

@(private = "file")
review_slot_of :: proc(w: ^Window, id: dagda.Object_Id) -> (slot: int, part: int, ok: bool) {
	r := &w.review
	if id == 0 { return }
	for i in 0 ..< r.slot_count {
		if r.chip_ids[i] == id { return i, 0, true }
		if r.accept_ids[i] == id { return i, 1, true }
		if r.reject_ids[i] == id { return i, 2, true }
	}
	return
}

review_owns :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	r := &w.review
	if id == 0 { return false }
	if _, _, ok := review_slot_of(w, id); ok { return true }
	return id == r.accept_all_id || id == r.reject_all_id || id == r.bar_id || id == r.header_id
}

@(private = "file")
review_chip_style :: proc(w: ^Window, stale, active: bool) -> dagda.Button_Style {
	t := w.chrome.tokens
	style := dagda.Button_Style{
		fill          = t.surface,
		hover         = t.control_hover,
		pressed       = t.control_pressed,
		border        = stale ? t.border : t.accent,
		text          = stale ? chrome_muted_text(w) : t.text,
		corner_radius = chrome_control_radius(w),
		font_size     = w.chrome.small_px,
		align         = .Left,
		inset         = 8,
	}
	if active {
		style.fill, style.hover, style.text, style.border = t.selection, t.selection, t.selection_text, t.accent
	}
	return style
}

@(private = "file")
review_accept_style :: proc(w: ^Window) -> dagda.Button_Style {
	s := chrome_primary_button_style(w)
	s.font_size = w.chrome.small_px
	return s
}

@(private = "file")
review_reject_style :: proc(w: ^Window) -> dagda.Button_Style {
	t := w.chrome.tokens
	return {
		fill = t.surface, hover = t.control_hover, pressed = t.control_pressed, border = t.border, text = t.text,
		corner_radius = chrome_control_radius(w), font_size = w.chrome.small_px,
		disabled_fill = t.surface_sunken, disabled_text = w.chrome.text_disabled,
	}
}

// One chip: its label button, then Accept and Reject. Returns the room it took.
@(private = "file")
review_chip_width :: proc(w: ^Window, text: string) -> (label_w, icon_w: f32) {
	px := w.chrome.small_px
	icon_w = max(f32(26), w.chrome.button_h - 2)
	label_w = min(f32(280), math.ceil(chrome_measure_text(w, text, px)) + 18)
	return
}

@(private = "file")
review_emit_chip :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, i: int, at: dagda.Rect, label_w, icon_w: f32, c: ^bridge.Proposed_Change) {
	r := &w.review
	text := string(r.texts[i][:r.text_lens[i]])
	stale := c.state == .Stale
	active := false
	if key, ok := review_preview_key(w); ok && key == r.slots[i].key { active = true }
	x := at.x
	out[n^] = {info = {id = r.chip_ids[i], role = ROLE_REVIEW_CHIP}, kind = .Button, text = text, bounds = {x, at.y, label_w, at.height}}
	n^ += 1
	chrome_add_button_style(w, r.chip_ids[i], review_chip_style(w, stale, active))
	x += label_w + 2
	out[n^] = {info = {id = r.accept_ids[i], role = ROLE_REVIEW_ACCEPT}, kind = .Button, text = "✓", bounds = {x, at.y, icon_w, at.height}, disabled = stale}
	n^ += 1
	chrome_add_button_style(w, r.accept_ids[i], review_accept_style(w))
	x += icon_w + 2
	out[n^] = {info = {id = r.reject_ids[i], role = ROLE_REVIEW_REJECT}, kind = .Button, text = "×", bounds = {x, at.y, icon_w, at.height}}
	n^ += 1
	chrome_add_button_style(w, r.reject_ids[i], review_reject_style(w))

	label := c.label
	names := [3]string{
		stale ? "Stale proposed change, no longer applies: %s" : "Proposed change: %s",
		"Accept change: %s",
		"Reject change: %s",
	}
	ids := [3]dagda.Object_Id{r.chip_ids[i], r.accept_ids[i], r.reject_ids[i]}
	for part in 0 ..< 3 {
		buf := r.names[3 * i + part][:]
		name := fmt.bprintf(buf, names[part], label)
		chrome_add_a11y(w, {id = ids[part], role = .Button, name = name})
	}
}

// review_elements appends the bar and the chips. They are chrome: the caller
// keeps them out of the stage's zoom.
review_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	r := &w.review
	r.slot_count, r.hidden = 0, 0
	w.chrome.scopes[REVIEW_SCOPE_INDEX] = {}
	if !review_active(w) || dialog_open(w) { return 0 }
	bar := w.chrome.review_rect
	if bar.height <= 0 || bar.width < 120 { return 0 }
	p := review_plan(w)
	c := &w.chrome
	t := c.tokens
	bh := c.button_h
	gap, pad := f32(6), f32(10)

	chrome_add_graphic(w, {id = r.bar_id, fill = t.surface})
	out[n] = {info = {id = r.bar_id, role = ROLE_REVIEW_BAR}, kind = .Rectangle, bounds = bar}
	n += 1
	chrome_add_graphic(w, {id = r.border_id, fill = chrome_divider_color(w)})
	out[n] = {info = {id = r.border_id}, kind = .Rectangle, bounds = {bar.x, bar.y + bar.height - 1, bar.width, 1}}
	n += 1

	// The slots, in the plan's order.
	undecided, stale := 0, 0
	for &ch, ci in p.changes {
		if !bridge.undecided(ch) { continue }
		undecided += 1
		if ch.state == .Stale { stale += 1 }
		if r.slot_count == REVIEW_CHIPS { r.hidden += 1; continue }
		i := r.slot_count
		r.slots[i] = {key = {p.id, ci}, on_object = review_on_object(w, &ch)}
		prefix := ""
		where_buf: [24]u8
		if !r.slots[i].on_object && ch.place != .New_Slide && ch.slide != w.selected {
			if index, _, found := slide_position(w, ch.slide); found {
				prefix = fmt.bprintf(where_buf[:], "Slide %d: ", index + 1)
			}
		}
		r.text_lens[i] = len(fmt.bprintf(r.texts[i][:], "%s%s%s", ch.state == .Stale ? "Stale · " : "", prefix, ch.label))
		r.slot_count += 1
	}

	// Row one: who proposes what; Accept All and Reject All at its end.
	if r.message_plan != p.id { r.message_len = 0 }
	row_y := bar.y + 4
	agent := p.agent != "" ? p.agent : bridge.DEFAULT_AGENT_NAME
	plural := undecided == 1 ? "" : "s"
	h := fmt.bprintf(r.header[:], "%s proposes %d change%s", agent, undecided, plural)
	if stale > 0 { h = fmt.bprintf(r.header[:], "%s (%d stale)", h, stale) }
	if p.summary != "" { h = fmt.bprintf(r.header[:], "%s: %s", h, bridge.clip_text(p.summary, 96)) }
	if r.message_len > 0 { h = fmt.bprintf(r.header[:], "%s — %s", h, string(r.message[:r.message_len])) }
	r.header_len = len(h)

	px := c.control_px
	all_w := math.ceil(chrome_measure_text(w, ACCEPT_ALL_LABEL, px)) + 24
	rej_w := math.ceil(chrome_measure_text(w, REJECT_ALL_LABEL, px)) + 24
	rej_rect := dagda.Rect{bar.x + bar.width - pad - rej_w, row_y, rej_w, bh}
	all_rect := dagda.Rect{rej_rect.x - gap - all_w, row_y, all_w, bh}
	right := all_rect.x - gap

	header := string(r.header[:r.header_len])
	hx := bar.x + pad
	out[n] = {info = {id = r.header_id, role = ROLE_REVIEW_HEADER}, kind = .Label, text = header, bounds = {hx, row_y, max(40, right - hx), bh}}
	n += 1
	chrome_add_label_style(w, r.header_id, {box = .None, color = t.text, font_size = dialog_font_size(w, header, max(40, right - hx), px), align = .Left, valign = .Middle})
	chrome_add_a11y(w, {id = r.header_id, role = .Heading, name = header, level = 2})

	// Where each chip goes: in row two of the bar, or beside its object in
	// the zoomed stage, clear of the chips placed before it.
	at: [REVIEW_CHIPS]dagda.Rect
	widths: [REVIEW_CHIPS][2]f32
	x := bar.x + pad
	y2 := row_y + bh + 8
	limit := bar.x + bar.width - pad
	stage := c.stage_rect
	placed: [REVIEW_CHIPS]dagda.Rect
	placed_n := 0
	for i in 0 ..< r.slot_count {
		ch := review_change(w, r.slots[i].key)
		lw, iw := review_chip_width(w, string(r.texts[i][:r.text_lens[i]]))
		widths[i] = {lw, iw}
		cw := lw + 2 * iw + 4
		if !r.slots[i].on_object {
			if x + cw > limit && x > bar.x + pad {
				r.hidden += 1
				r.slots[i].key.change = -1 // not shown
				continue
			}
			at[i] = {x, y2, cw, bh}
			x += cw + gap
			continue
		}
		snap, _ := box_snapshot(w, ch.object)
		a := review_zoom_rect(w, box_bounds(w, snap))
		rect := dagda.Rect{a.x, a.y - bh - 4, cw, bh}
		if rect.y < stage.y + 2 { rect.y = a.y + a.height + 4 }
		if rect.y + bh > stage.y + stage.height - 2 { rect.y = a.y + 4 }
		rect.x = clamp(rect.x, stage.x + 4, max(stage.x + 4, stage.x + stage.width - cw - 4))
		rect.y = clamp(rect.y, stage.y + 2, max(stage.y + 2, stage.y + stage.height - bh - 2))
		for _ in 0 ..< 8 {
			hit := false
			for q in placed[:placed_n] {
				if rect.x < q.x + q.width && q.x < rect.x + rect.width && rect.y < q.y + q.height && q.y < rect.y + rect.height {
					hit = true
					break
				}
			}
			if !hit { break }
			rect.y += bh + 4
		}
		placed[placed_n] = rect
		placed_n += 1
		at[i] = rect
	}
	if r.hidden > 0 {
		r.more_len = len(fmt.bprintf(r.more[:], "+%d more", r.hidden))
		more := string(r.more[:r.more_len])
		mw := math.ceil(chrome_measure_text(w, more, c.small_px)) + 12
		my := bar.height > bh + 16 ? y2 : row_y
		out[n] = {info = {id = r.more_id, role = ROLE_REVIEW_MORE}, kind = .Label, text = more, bounds = {min(x, limit - mw), my, mw, bh}}
		n += 1
		chrome_add_label_style(w, r.more_id, {box = .None, color = chrome_muted_text(w), font_size = c.small_px, align = .Left, valign = .Middle})
	}

	// The chips in the plan's order, then Accept All and Reject All: the
	// order Tab takes.
	for i in 0 ..< r.slot_count {
		if r.slots[i].key.change < 0 { continue }
		review_emit_chip(w, out, &n, i, at[i], widths[i][0], widths[i][1], review_change(w, r.slots[i].key))
	}
	pending := undecided - stale
	out[n] = {info = {id = r.accept_all_id, role = ROLE_REVIEW_ACCEPT_ALL}, kind = .Button, text = ACCEPT_ALL_LABEL, bounds = all_rect, disabled = pending == 0}
	n += 1
	chrome_add_button_style(w, r.accept_all_id, chrome_primary_button_style(w))
	chrome_add_a11y(w, {id = r.accept_all_id, role = .Button, name = "Accept all proposed changes that still apply"})
	out[n] = {info = {id = r.reject_all_id, role = ROLE_REVIEW_REJECT_ALL}, kind = .Button, text = REJECT_ALL_LABEL, bounds = rej_rect}
	n += 1
	chrome_add_button_style(w, r.reject_all_id, chrome_dropdown_button_style(w))
	chrome_add_a11y(w, {id = r.reject_all_id, role = .Button, name = "Reject all proposed changes"})

	// Focus stays on a slot's button when its change is decided and the next
	// change takes the slot; the preview follows.
	if r.focused_id != 0 {
		r.focused = nil
		if slot, _, ok := review_slot_of(w, r.focused_id); ok && r.slots[slot].key.change >= 0 { r.focused = r.slots[slot].key }
	}

	// One focus group: the chips, then Accept All and Reject All.
	m := 0
	for i in 0 ..< r.slot_count {
		if r.slots[i].key.change < 0 { continue }
		r.members[m], r.members[m + 1], r.members[m + 2] = r.chip_ids[i], r.accept_ids[i], r.reject_ids[i]
		m += 3
	}
	r.members[m], r.members[m + 1] = r.accept_all_id, r.reject_all_id
	m += 2
	w.chrome.scopes[REVIEW_SCOPE_INDEX] = {id = r.scope_id, role = ROLE_REVIEW_SCOPE, kind = .Group, members = r.members[:m]}
	return
}

// --- Input ---

@(private = "file")
review_say :: proc(w: ^Window, text: string) {
	r := &w.review
	r.message_len = copy(r.message[:], text)
	if p := review_plan(w); p != nil { r.message_plan = p.id }
}

@(private = "file")
review_accept_message :: proc(w: ^Window, res: bridge.Accept_Outcome) {
	#partial switch res.err {
	case .None:         review_say(w, res.applied == 1 ? "Accepted 1 change" : fmt.tprintf("Accepted %d changes", res.applied))
	case .Not_Reviewer: review_say(w, "Only a person can accept an agent's changes")
	case .Stale:        review_say(w, "Not applied: what it changes was edited since")
	case .Apply_Failed: review_say(w, "Not applied: the change no longer fits the deck")
	case:               review_say(w, "Not applied")
	}
}

// review_action handles a press or an activation of the bar and chips.
review_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed, handled: bool) {
	r := &w.review
	if !review_active(w) || id == 0 { return false, false }
	actor := action_actor(origin)
	p := review_plan(w)
	if id == r.accept_all_id {
		review_accept_message(w, bridge.plan_accept(&r.store, w.doc, p.id, nil, actor))
		return true, true
	}
	if id == r.reject_all_id {
		if bridge.plan_reject(&r.store, p.id, nil, actor) != .None {
			review_say(w, "Only a person can reject an agent's changes")
			return true, true
		}
		review_say(w, "Rejected the plan")
		return true, true
	}
	slot, part, ok := review_slot_of(w, id)
	if !ok { return false, false }
	key := r.slots[slot].key
	c := review_change(w, key)
	if c == nil { return false, true }
	switch part {
	case 0:
		// The label pins its preview and shows the slide it is on.
		if pinned, has := r.pinned.?; has && pinned == key { r.pinned = nil } else { r.pinned = key }
		if c.place != .New_Slide && c.slide != w.selected && deck.slide_by_id(w.doc, c.slide) != nil {
			w.selected = c.slide
		}
		return true, true
	case 1:
		res := bridge.plan_accept(&r.store, w.doc, key.plan, []int{key.change}, actor)
		review_accept_message(w, res)
		return true, true
	case 2:
		if bridge.plan_reject(&r.store, key.plan, []int{key.change}, actor) != .None {
			review_say(w, "Only a person can reject an agent's changes")
		} else {
			review_say(w, "Rejected 1 change")
		}
		return true, true
	}
	return false, true
}

// review_hover tracks the chip under the pointer; true when the preview
// should follow.
review_hover :: proc(w: ^Window, target: dagda.Object_Id) -> bool {
	r := &w.review
	next: Maybe(Review_Key)
	if slot, _, ok := review_slot_of(w, target); ok && r.slots[slot].key.change >= 0 { next = r.slots[slot].key }
	if next == r.hovered { return false }
	r.hovered = next
	return true
}

// review_focus_change follows keyboard focus into and out of the chips.
review_focus_change :: proc(w: ^Window, change: sdlhost.Focus_Change) -> bool {
	r := &w.review
	if change.is_scope { return false }
	slot, _, ok := review_slot_of(w, change.id)
	if change.entered { r.focused_id = ok ? change.id : 0 } else if change.id == r.focused_id { r.focused_id = 0 }
	if change.entered {
		next: Maybe(Review_Key)
		if ok && r.slots[slot].key.change >= 0 { next = r.slots[slot].key }
		if next == r.focused { return false }
		r.focused = next
		return true
	}
	if ok && r.focused != nil {
		r.focused = nil
		return true
	}
	return false
}

review_has_focus :: proc(w: ^Window) -> bool {
	return w.review.focused != nil
}

// review_focus_first moves keyboard focus to the first chip (F6).
review_focus_first :: proc(w: ^Window) -> bool {
	r := &w.review
	for i in 0 ..< r.slot_count {
		if r.slots[i].key.change >= 0 { return sdlhost.request_focus(r.chip_ids[i]) }
	}
	return r.accept_all_id != 0 && sdlhost.request_focus(r.accept_all_id)
}

// review_destroy releases the plans and every preview copy.
review_destroy :: proc(w: ^Window) {
	r := &w.review
	review_retire(w)
	bridge.preview_deck_destroy(r.retired[0])
	bridge.preview_deck_destroy(r.retired[1])
	r.retired = {}
	bridge.review_destroy(&r.store)
}
