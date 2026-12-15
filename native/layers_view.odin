package main

import "core:fmt"
import "core:math"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"
import exporter "../export"

// View > Layers (#77) pulls the current slide apart into a cascade of
// cards, back to front: the background, the master's art, the layout's art,
// the header and footer items, then the slide's own objects in stacking
// order. Each card is labelled with what it is and where it comes from.
//
// The cards are not drawn separately. While the view is open the editor's
// slide is laid out at card size (w.chrome.slide_rect), the slide's
// elements are built as usual, and layers_arrange sorts them by card and
// moves each card's elements to its place in the cascade. So every card
// shows exactly its layer, drawn as the slide draws it, and a closed view
// costs one test of w.layers.open.
//
// A top-level group is one card, named for the group, since it moves and
// selects as one; nested groups move with it. A hidden object (or a group
// whose objects are all hidden) is drawn on its card under a veil; a
// locked one shows a padlock on its tab.
//
// F4 opens the view. Held past LAYERS_PEEK_HOLD_MS it is a peek, and
// letting go closes it; a tap leaves it open until F4 or Escape.

LAYERS_CARD_CAP :: 6 + deck.MAX_LAYERS // background, two art cards, three footer items, objects
LAYERS_CARD_IDS :: 6 // sheet, hit area, veil, tab, padlock shackle and body
LAYERS_FIXED_IDS :: 4 // command, scope, footprint, drop marker
LAYERS_VIEW_ID_COUNT :: LAYERS_FIXED_IDS + LAYERS_CARD_IDS * LAYERS_CARD_CAP
LAYERS_ELEMENT_COUNT :: 2 + LAYERS_CARD_IDS * LAYERS_CARD_CAP
LAYERS_GRAPHICS :: 2 + 4 * LAYERS_CARD_CAP
LAYERS_BUTTONS :: LAYERS_CARD_CAP
LAYERS_A11Y :: LAYERS_CARD_CAP
LAYERS_SCOPE_INDEX :: REVIEW_SCOPE_INDEX + 1
LAYERS_TEXT_BYTES :: 128
// The slide's own elements a card can hold: the background run, the
// objects, their text labels and border strips.
LAYERS_SCRATCH :: BACKDROP_IDS + 4 * deck.MAX_LAYERS + 8
LAYERS_ANIMATION_MS :: 180
LAYERS_PEEK_HOLD_MS :: 300
LAYERS_FRAME_MS :: 16
LAYERS_MIN_CARD_H :: f32(110)
LAYERS_MARGIN :: f32(20)

LAYERS_LABEL :: "Layers"
ROLE_VIEW_LAYERS :: "view.layers"
ROLE_LAYERS_CARD :: "layers.card"
ROLE_LAYERS_SHEET :: "layers.sheet"
ROLE_LAYERS_HIT :: "layers.hit"
ROLE_LAYERS_VEIL :: "layers.hidden"
ROLE_LAYERS_LOCK :: "layers.lock"
ROLE_LAYERS_LOCK_SHACKLE :: "layers.lock_shackle"
ROLE_LAYERS_SCOPE :: "layers.scope"
ROLE_LAYERS_FOOTPRINT :: "layers.footprint"
ROLE_LAYERS_MARKER :: "layers.drop_marker"
LAYERS_LOCKED_MESSAGE :: "A locked object would change places in the stacking order. Unlock it to move this object."

Layer_Card_Kind :: enum u8 {
	Background,
	Master_Art,
	Layout_Art,
	Footer,
	Object,
	Group,
}

Layer_Card :: struct {
	kind:    Layer_Card_Kind,
	// The object or group for Object and Group, the item index for Footer.
	id:      dagda.Object_Id,
	// The master or layout Slide Master view opens on, 0 for the slide.
	owner:   u64,
	hidden:  bool,
	locked:  bool, // every object on the card is locked
	blocked: bool, // some object on the card is locked, so it cannot move
	label, source, tab, name: string, // borrow Layers_Storage
}

// Layers_Storage is the view's per-card text and scratch space; it lives
// in Canvas_Storage, out of the Window.
Layers_Storage :: struct {
	cards:   [LAYERS_CARD_CAP]Layer_Card,
	ids:     [LAYERS_CARD_CAP][LAYERS_CARD_IDS]dagda.Object_Id,
	labels:  [LAYERS_CARD_CAP][LAYERS_TEXT_BYTES]u8,
	sources: [LAYERS_CARD_CAP][LAYERS_TEXT_BYTES]u8,
	tabs:    [LAYERS_CARD_CAP][2 * LAYERS_TEXT_BYTES + 8]u8,
	names:   [LAYERS_CARD_CAP][2 * LAYERS_TEXT_BYTES + 32]u8,
	members: [LAYERS_ELEMENT_COUNT]dagda.Object_Id, // the focus scope: every element of the cascade
	scratch: [LAYERS_SCRATCH]dagda.Canvas_Element,
	card_of: [LAYERS_SCRATCH]i16,
	bounds:  [LAYERS_CARD_CAP]dagda.Rect, // each card's content, this frame
	has:     [LAYERS_CARD_CAP]bool,
}

Layers_Press :: struct {
	card:     int,
	target:   dagda.Object_Id,
	point:    dagda.Point,
	active:   bool,
	dragging: bool,
	drop:     int, // the card index the dragged card would take
}

Layers_View :: struct {
	open:      bool,
	closing:   bool,
	start_ms:  u64,
	duration:  u64,
	timer:     sdlhost.Timer_Id,
	peek:      bool, // F4 is down from the press that opened the view
	peek_ms:   u64,
	// Reports whether the peek key is still down; tests replace it.
	key_held:  proc() -> bool,
	count:     int,
	first_object: int,
	focus:     int,
	hovered:   int,
	press:     Layers_Press,
	skip_activate: dagda.Object_Id,
	master_end: int,
	scroll:    f32,
	// This frame's cascade: card k's sheet is card + k * step, less scroll.
	card:      dagda.Rect,
	step:      dagda.Point,
	spread:    f32, // 0 stacked, 1 fanned out
	tab_h:     f32,
	scope_id, footprint_id, marker_id: dagda.Object_Id,
	command_id: dagda.Object_Id, // View > Layers
	storage:   ^Layers_Storage,
}

layers_init :: proc(w: ^Window, storage: ^Layers_Storage) {
	w.layers.storage = storage
	w.layers.key_held = layers_f4_down
	w.layers.hovered = -1
}

layers_f4_down :: proc() -> bool {
	n: i32
	state := sdl.GetKeyboardState(&n)
	return state != nil && int(sdl.Scancode.F4) < int(n) && state[int(sdl.Scancode.F4)]
}

layers_view_ids :: proc(w: ^Window, out: []^dagda.Object_Id) -> (n: int) {
	v := &w.layers
	for id in ([LAYERS_FIXED_IDS]^dagda.Object_Id{&v.command_id, &v.scope_id, &v.footprint_id, &v.marker_id}) {
		out[n] = id
		n += 1
	}
	if v.storage == nil { return }
	for &card in v.storage.ids {
		for &id in card {
			out[n] = &id
			n += 1
		}
	}
	return
}

layers_available :: proc(w: ^Window) -> bool {
	return !w.sorter.active && !w.master_view.active && !w.presenting && w.selected != 0 && w.layers.storage != nil
}

// layers_progress is how far the cards are fanned out now, eased.
layers_progress :: proc(w: ^Window, now: u64) -> f32 {
	v := &w.layers
	p := f32(1)
	if v.duration > 0 && now < v.start_ms + v.duration {
		p = now <= v.start_ms ? 0 : f32(now - v.start_ms) / f32(v.duration)
	}
	e := 1 - (1 - p) * (1 - p) * (1 - p)
	return v.closing ? 1 - e : e
}

@(private = "file")
layers_animation_done :: proc(w: ^Window, now: u64) -> bool {
	v := &w.layers
	return v.duration == 0 || now >= v.start_ms + v.duration
}

@(private = "file")
layers_tick :: proc(data: rawptr, id: sdlhost.Timer_Id) -> bool {
	w := (^Window)(data)
	v := &w.layers
	if id != v.timer { return false }
	if !layers_update(w, sdlhost.host_now_ms()) {
		_ = sdlhost.cancel_timer(v.timer)
		v.timer = 0
	}
	return true
}

// layers_update moves the view on to time now: a peek ends when its key
// is let go, and a finished close puts the slide back. It reports whether
// the view still needs the frame timer.
layers_update :: proc(w: ^Window, now: u64) -> bool {
	v := &w.layers
	if v.peek && (v.key_held == nil || !v.key_held()) {
		v.peek = false
		// Held, it was a peek: letting go puts the slide back. A tap leaves
		// the view open.
		if now >= v.peek_ms + LAYERS_PEEK_HOLD_MS && v.open && !v.closing { layers_close(w) }
	}
	if !v.open { return false }
	if !layers_animation_done(w, now) { return true }
	if v.closing {
		layers_finish_close(w)
		return false
	}
	return v.peek
}

// layers_run_timer keeps the frame timer going; false when there is no
// host to run it, as in tests, and the change should be immediate.
@(private = "file")
layers_run_timer :: proc(w: ^Window) -> bool {
	v := &w.layers
	if v.timer == 0 { v.timer = sdlhost.set_interval(LAYERS_FRAME_MS, layers_tick, w) }
	return v.timer != 0
}

@(private = "file")
layers_animation_ms :: proc() -> u64 {
	return sdlhost.current_reduced_motion() ? 0 : LAYERS_ANIMATION_MS
}

// layers_open fans the current slide out.
layers_open :: proc(w: ^Window) -> bool {
	v := &w.layers
	if !layers_available(w) { return false }
	if v.open && !v.closing { return false }
	now := sdlhost.host_now_ms()
	if v.open && v.closing {
		// Reverse a close that is still running from where it is.
		left := v.duration > 0 && now < v.start_ms + v.duration ? v.start_ms + v.duration - now : 0
		v.closing = false
		v.start_ms = now - min(now, left)
	} else {
		v.open, v.closing = true, false
		v.duration = layers_animation_ms()
		v.start_ms = now
		v.scroll = 0
		v.press = {}
		v.hovered = -1
		v.focus = -1
		v.skip_activate = 0
		if w.format.selection.active { w.box.ending_edit = w.format.selection.id }
		w.box.drag = {}
		w.box.multi.marquee = false
		w.appearance.panel = nil
		w.chrome.layout_menu_open = false
		painter_cancel(w)
	}
	if v.duration > 0 && !layers_run_timer(w) { v.duration = 0 }
	return true
}

// layers_close folds the cards back into the slide; instant skips the
// animation, as when another view takes the window.
layers_close :: proc(w: ^Window, instant := false) -> bool {
	v := &w.layers
	if !v.open { return false }
	if v.closing && !instant { return false }
	now := sdlhost.host_now_ms()
	v.press = {}
	if instant || v.duration == 0 {
		layers_finish_close(w)
		return true
	}
	done := v.duration > 0 && now < v.start_ms + v.duration ? now - v.start_ms : v.duration
	v.closing = true
	v.start_ms = now - (v.duration - min(done, v.duration))
	if !layers_run_timer(w) { layers_finish_close(w) }
	return true
}

layers_toggle :: proc(w: ^Window) -> bool {
	if w.layers.open && !w.layers.closing { return layers_close(w) }
	return layers_open(w)
}

@(private = "file")
layers_finish_close :: proc(w: ^Window) {
	v := &w.layers
	v.open, v.closing, v.peek = false, false, false
	v.press = {}
	v.hovered = -1
	v.count = 0
	if v.timer != 0 {
		_ = sdlhost.cancel_timer(v.timer)
		v.timer = 0
	}
}

// layers_key_command runs View > Layers from its key: a press opens the
// view as a peek, a repeat does nothing, and a press while it is open
// closes it.
layers_key_command :: proc(w: ^Window, repeat: bool) -> bool {
	v := &w.layers
	if repeat { return v.open }
	if v.open && !v.closing { return layers_close(w) }
	if !layers_open(w) { return false }
	v.peek = true
	v.peek_ms = sdlhost.host_now_ms()
	_ = layers_run_timer(w)
	return true
}

// layers_card_label and layers_card_source are card i's texts this frame.
layers_card_label :: proc(w: ^Window, i: int) -> string {
	if w.layers.storage == nil || i < 0 || i >= w.layers.count { return "" }
	return w.layers.storage.cards[i].label
}

layers_card_source :: proc(w: ^Window, i: int) -> string {
	if w.layers.storage == nil || i < 0 || i >= w.layers.count { return "" }
	return w.layers.storage.cards[i].source
}

// layers_collect lists slide s's cards, back to front.
layers_collect :: proc(w: ^Window, s: ^deck.Slide) {
	v := &w.layers
	st := v.storage
	v.count, v.first_object = 0, 0
	if st == nil || s == nil { return }
	m, l := deck.slide_master_layout(w.doc, s)
	layout_name := l != nil ? deck.name_string(&l.name) : ""
	add :: proc(v: ^Layers_View, card: Layer_Card, label, source: string) -> ^Layer_Card {
		st := v.storage
		if v.count >= LAYERS_CARD_CAP { return nil }
		i := v.count
		v.count += 1
		st.cards[i] = card
		c := &st.cards[i]
		c.label = string(st.labels[i][:copy(st.labels[i][:], label)])
		c.source = string(st.sources[i][:copy(st.sources[i][:], source)])
		return c
	}
	layout_source :: proc(v: ^Layers_View, name: string) -> string {
		buf := v.storage.sources[v.count][:]
		return fmt.bprintf(buf, "Layout: %s", name)
	}

	master_id := m != nil ? u64(m.id) : 0
	layout_id := l != nil ? u64(l.id) : 0
	switch {
	case s.background.kind != .Inherit:
		add(v, {kind = .Background}, "Slide background", "Slide")
	case l != nil && l.background.kind != .Inherit:
		add(v, {kind = .Background, owner = layout_id}, "Layout background", layout_source(v, layout_name))
	case:
		add(v, {kind = .Background, owner = master_id}, "Master background", "Master")
	}
	art := deck.resolve_art(w.doc, s)
	if len(art.master_art) > 0 { add(v, {kind = .Master_Art, owner = master_id}, "Master art", "Master") }
	if len(art.layout_art) > 0 { add(v, {kind = .Layout_Art, owner = layout_id}, "Layout art", layout_source(v, layout_name)) }
	if deck.slide_has_header_footer(w.doc, s) {
		items: deck.Header_Footer_Items
		deck.header_footer_items(w.doc, s, exporter.local_today(), &items)
		for item, i in items.items[:items.count] {
			label := item.kind == .Date ? "Date" : item.kind == .Footer ? "Footer" : "Slide number"
			add(v, {kind = .Footer, id = dagda.Object_Id(i)}, label, "Header & Footer")
		}
	}
	v.first_object = v.count
	kids: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	name_buf: [LAYERS_TEXT_BYTES]u8
	for id in kids[:deck.group_children(s, 0, kids[:])] {
		if deck.is_group(s, id) {
			leaves: [deck.MAX_LAYERS]dagda.Object_Id
			n := deck.group_leaves(s, id, leaves[:])
			label := deck.group_name(s, id)
			if label == "" { label = "Group" }
			source := fmt.bprintf(v.storage.sources[min(v.count, LAYERS_CARD_CAP - 1)][:], "Group of %d", n)
			add(v, {kind = .Group, id = id, hidden = deck.group_hidden(s, id), locked = deck.group_locked(s, id), blocked = deck.group_any_locked(s, id)}, label, source)
			continue
		}
		if !deck.layer_visible(s, id) { continue }
		label := object_display_name(s, id, name_buf[:])
		source := "Slide"
		if deck.placeholder_slot(s, id) >= 0 {
			source = layout_name != "" ? fmt.bprintf(v.storage.sources[min(v.count, LAYERS_CARD_CAP - 1)][:], "Placeholder, Layout: %s", layout_name) : "Placeholder"
		}
		locked := deck.slide_object_locked(s, id)
		add(v, {kind = .Object, id = id, hidden = deck.object_hidden(s, id), locked = locked, blocked = locked}, label, source)
	}
	for i in 0 ..< v.count {
		c := &st.cards[i]
		c.tab = fmt.bprintf(st.tabs[i][:], "%s · %s", c.label, c.source)
		b := strings.builder_from_bytes(st.names[i][:])
		fmt.sbprintf(&b, "%s, from %s", c.label, c.source)
		if c.hidden { strings.write_string(&b, ", hidden") }
		if c.locked { strings.write_string(&b, ", locked") }
		c.name = strings.to_string(b)
	}
	if v.focus >= v.count { v.focus = v.count - 1 }
	if v.hovered >= v.count { v.hovered = -1 }
}

// layers_shows_hidden reports whether the open view draws hidden object id:
// it does when the object's card is hidden as a whole, under its veil.
layers_shows_hidden :: proc(w: ^Window, s: ^deck.Slide, id: dagda.Object_Id) -> bool {
	return w.layers.open && deck.layer_visible(s, id) && deck.object_hidden(s, deck.outermost_group(s, id))
}

// layers_frame lays out this frame's cascade and gives the slide its card
// size. window_canvas calls it once the stage is known.
layers_frame :: proc(w: ^Window) {
	v := &w.layers
	if !v.open { return }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || !layers_available(w) {
		layers_finish_close(w)
		return
	}
	layers_collect(w, s)
	now := sdlhost.host_now_ms()
	if v.closing && layers_animation_done(w, now) && v.timer == 0 {
		layers_finish_close(w)
		return
	}
	if v.focus < 0 { v.focus = layers_card_of_object(w, s, w.box.selected) }
	if v.focus < 0 { v.focus = v.count - 1 }
	v.spread = layers_progress(w, now)
	stage := w.chrome.stage_rect
	full := w.chrome.slide_rect
	v.tab_h = w.chrome.button_h
	n := max(1, v.count)
	aspect := full.height > 0 ? full.width / full.height : 16.0 / 9.0
	avail_w := max(1, stage.width - 2 * LAYERS_MARGIN)
	avail_h := max(1, stage.height - 2 * LAYERS_MARGIN - v.tab_h)
	dy := v.tab_h + 8
	ch := min(full.height * 0.8, max(LAYERS_MIN_CARD_H, avail_h - f32(n - 1) * dy))
	cw := ch * aspect
	if cw > avail_w * 0.85 {
		cw = avail_w * 0.85
		ch = cw / aspect
	}
	dx := n > 1 ? min(1.5 * dy, max(0, (avail_w - cw) / f32(n - 1))) : 0
	total_w := cw + f32(n - 1) * dx
	total_h := v.tab_h + ch + f32(n - 1) * dy
	x0 := stage.x + (stage.width - total_w) / 2
	y0 := stage.y + LAYERS_MARGIN + v.tab_h
	if total_h <= stage.height - 2 * LAYERS_MARGIN {
		y0 = stage.y + (stage.height - total_h) / 2 + v.tab_h
		v.scroll = 0
	} else {
		// Too many cards to show at once: keep the one in focus in view.
		lo := stage.y + LAYERS_MARGIN
		hi := stage.y + stage.height - LAYERS_MARGIN
		top := y0 + f32(max(v.focus, 0)) * dy - v.tab_h
		if top - v.scroll < lo { v.scroll = top - lo }
		if top + v.tab_h + ch - v.scroll > hi { v.scroll = top + v.tab_h + ch - hi }
		v.scroll = clamp(v.scroll, 0, total_h - (hi - lo))
	}
	v.card = {x0, y0, cw, ch}
	v.step = {dx, dy}
	w.chrome.slide_rect = v.card
}

// layers_sheet is card k's place this frame.
layers_sheet :: proc(w: ^Window, k: int) -> dagda.Rect {
	v := &w.layers
	mid := f32(max(v.count, 1) - 1) / 2
	t := mid + (f32(k) - mid) * v.spread
	return {v.card.x + t * v.step.x, v.card.y + t * v.step.y - v.scroll, v.card.width, v.card.height}
}

layers_card_of_object :: proc(w: ^Window, s: ^deck.Slide, id: dagda.Object_Id) -> int {
	v := &w.layers
	if id == 0 || v.storage == nil { return -1 }
	unit := deck.outermost_group(s, id)
	for k in v.first_object ..< v.count {
		if v.storage.cards[k].id == unit { return k }
	}
	return -1
}

// layers_card_of_id is the card one of the view's own elements belongs to.
layers_card_of_id :: proc(w: ^Window, id: dagda.Object_Id) -> int {
	v := &w.layers
	if !v.open || id == 0 || v.storage == nil { return -1 }
	for k in 0 ..< v.count {
		for own in v.storage.ids[k] {
			if own == id { return k }
		}
	}
	return -1
}

// layers_arrange sorts the slide's count elements in els by card and puts
// each card in its place, with its sheet, tab and hit area. It returns how
// many elements els now holds.
layers_arrange :: proc(w: ^Window, s: ^deck.Slide, els: []dagda.Canvas_Element, count: int, headline: dagda.Object_Id) -> int {
	v := &w.layers
	st := v.storage
	if st == nil || s == nil { return count }
	m := min(count, LAYERS_SCRATCH)
	copy(st.scratch[:m], els[:m])
	sheet_at := -1
	footer_base := window_footer_base(w, 0)
	title_id := deck.title_field(s).info.id
	for i in 0 ..< m {
		el := st.scratch[i]
		card := -1
		switch el.info.role {
		case ROLE_SLIDE_SHEET:
			card, sheet_at = 0, i
		case ROLE_BACKGROUND_PICTURE:
			card = 0
		case ROLE_BACKGROUND_ART, ROLE_BACKGROUND_TEXT:
			master := sheet_at >= 0 && i - sheet_at - 1 < v.master_end
			for c in 1 ..< v.first_object {
				kind := st.cards[c].kind
				if (master && kind == .Master_Art) || (!master && kind == .Layout_Art) { card = c; break }
			}
		case ROLE_SLIDE_DATE, ROLE_SLIDE_FOOTER, ROLE_SLIDE_NUMBER:
			for c in 1 ..< v.first_object {
				if st.cards[c].kind == .Footer && footer_base + st.cards[c].id == el.info.id { card = c; break }
			}
		case:
			if el.info.id == w.slide_id { card = 0; break }
			doc := el.info.id == headline ? title_id : el.info.id
			if deck.layer_index(s, doc) < 0 {
				shape := el.info.id ~ (el.kind == .Path ? w.shape_paths.mask : w.shape_text.mask)
				if (el.kind != .Label && el.kind != .Path) || deck.layer_index(s, shape) < 0 { break }
				doc = shape
			}
			card = layers_card_of_object(w, s, doc)
		}
		st.card_of[i] = i16(card)
	}
	// A field draws its box in the slide's colour; on a card it is clear.
	w.field_colors[0].background = sdl.Color{}
	w.field_colors[1].background = sdl.Color{}
	for &z in w.shapes.zones { z = {} }

	t := w.chrome.tokens
	base := v.card
	font := w.chrome.small_px
	// A card is a faint sheet of the slide's own colour, so its layer reads
	// as it does on the slide and the slide's background card stands out.
	paper := layers_mix(backdrop_color(w.doc, s), t.surface_sunken, 0.45)
	pad := f32(8)
	n := 0
	for k in 0 ..< v.count {
		card := &st.cards[k]
		ids := st.ids[k]
		sheet := layers_sheet(w, k)
		dx, dy := sheet.x - base.x, sheet.y - base.y
		hot := k == v.hovered || k == v.focus
		dragging := v.press.dragging && v.press.card == k
		chrome_add_graphic(w, {id = ids[0], fill = paper, stroke = hot ? t.accent : t.border_strong, stroke_width = hot ? 2 : 1})
		els[n] = {info = {id = ids[0], role = ROLE_LAYERS_SHEET}, kind = .Rectangle, bounds = sheet}
		n += 1
		st.has[k] = false
		for i in 0 ..< m {
			if int(st.card_of[i]) != k { continue }
			el := st.scratch[i]
			el.bounds.x += dx
			el.bounds.y += dy
			if st.has[k] { st.bounds[k] = rect_union(st.bounds[k], el.bounds) } else { st.bounds[k], st.has[k] = el.bounds, true }
			els[n] = el
			n += 1
		}
		if card.hidden {
			veil := paper
			veil.a = 190
			chrome_add_graphic(w, {id = ids[2], fill = veil})
			els[n] = {info = {id = ids[2], role = ROLE_LAYERS_VEIL}, kind = .Rectangle, bounds = sheet}
			n += 1
		}
		els[n] = {info = {id = ids[1], role = ROLE_LAYERS_HIT}, kind = .Rectangle, bounds = sheet}
		n += 1
		// The text is centred, so a padlock takes room on both sides.
		lock_w := card.locked ? font + 4 : 0
		tab_w := min(sheet.width, chrome_measure_text(w, card.tab, font) + 2 * pad + 2 * lock_w)
		tab := dagda.Rect{sheet.x, sheet.y - v.tab_h, tab_w, v.tab_h}
		style := dagda.Button_Style{
			fill = hot || dragging ? t.selection : t.surface_raised,
			hover = t.selection,
			pressed = t.control_pressed,
			border = hot ? t.accent : t.border_strong,
			text = hot || dragging ? t.selection_text : card.hidden ? chrome_muted_text(w) : t.text,
			corner_radius = chrome_control_radius(w),
			font_size = font,
		}
		chrome_add_button_style(w, ids[3], style)
		els[n] = {info = {id = ids[3], role = ROLE_LAYERS_CARD}, kind = .Button, text = card.tab, bounds = tab}
		n += 1
		chrome_add_a11y(w, {id = ids[3], role = .Button, name = card.name})
		if card.locked {
			size := font * 0.8
			bx := tab.x + tab.width - pad / 2 - size
			by := tab.y + tab.height / 2 - size * 0.15
			color := style.text.? or_else t.text
			chrome_add_graphic(w, {id = ids[4], stroke = color, stroke_width = 1.5, corner_radius = size * 0.3})
			chrome_add_graphic(w, {id = ids[5], fill = color, stroke = color, stroke_width = 1, corner_radius = 2})
			els[n] = {info = {id = ids[4], role = ROLE_LAYERS_LOCK_SHACKLE}, kind = .Frame, bounds = {bx + size * 0.2, by - size * 0.5, size * 0.6, size * 0.7}}
			els[n + 1] = {info = {id = ids[5], role = ROLE_LAYERS_LOCK}, kind = .Frame, bounds = {bx, by, size, size * 0.65}}
			n += 2
		}
	}
	// What the card under the pointer or in focus is, outlined above the
	// cards in front of it.
	if hot := v.hovered >= 0 ? v.hovered : v.focus; hot > 0 && hot < v.count && st.has[hot] {
		r := st.bounds[hot]
		chrome_add_graphic(w, {id = v.footprint_id, stroke = t.accent, stroke_width = 2, dash_length = 6, dash_gap = 4})
		els[n] = {info = {id = v.footprint_id, role = ROLE_LAYERS_FOOTPRINT}, kind = .Frame, bounds = {r.x - 2, r.y - 2, r.width + 4, r.height + 4}}
		n += 1
	}
	if v.press.dragging && v.press.drop != v.press.card {
		at := layers_sheet(w, v.press.drop)
		y := v.press.drop > v.press.card ? at.y + 3 : at.y - v.tab_h - 5
		chrome_add_graphic(w, {id = v.marker_id, fill = t.accent})
		els[n] = {info = {id = v.marker_id, role = ROLE_LAYERS_MARKER}, kind = .Rectangle, bounds = {at.x - 6, y, at.width + 12, 3}}
		n += 1
	}
	if v.count > 0 {
		// A modal scope: Tab stays on the tabs, presses elsewhere on the
		// window are inert, and focus goes back where it was on closing.
		members := 0
		for k in 0 ..< v.count {
			for id in st.ids[k] {
				if members < len(st.members) { st.members[members] = id; members += 1 }
			}
		}
		for id in ([2]dagda.Object_Id{v.footprint_id, v.marker_id}) {
			if members < len(st.members) { st.members[members] = id; members += 1 }
		}
		initial := st.ids[clamp(v.focus, 0, v.count - 1)][3]
		w.chrome.scopes[LAYERS_SCOPE_INDEX] = {id = v.scope_id, role = ROLE_LAYERS_SCOPE, kind = .Modal, members = st.members[:members], initial = initial, has_initial = true}
	}
	return n
}

@(private = "file")
layers_mix :: proc(a, b: dagda.Color, f: f32) -> dagda.Color {
	mix :: proc(x, y: u8, f: f32) -> u8 { return u8(math.round(f32(x) * f + f32(y) * (1 - f))) }
	return {mix(a.r, b.r, f), mix(a.g, b.g, f), mix(a.b, b.b, f), 255}
}

@(private = "file")
rect_union :: proc(a, b: dagda.Rect) -> dagda.Rect {
	x0, y0 := min(a.x, b.x), min(a.y, b.y)
	x1, y1 := max(a.x + a.width, b.x + b.width), max(a.y + a.height, b.y + b.height)
	return {x0, y0, x1 - x0, y1 - y0}
}

// layers_activate does what a click on card k does: an object is selected
// on the slide, master or layout art opens Slide Master view on its master
// or layout, and the slide's background and footer open their dialogs.
layers_activate :: proc(w: ^Window, k: int) -> bool {
	v := &w.layers
	if v.storage == nil || k < 0 || k >= v.count { return false }
	card := v.storage.cards[k]
	switch card.kind {
	case .Object, .Group:
		layers_close(w)
		w.keyboard.canvas_active = true
		_ = selection_pane_select_object(w, card.id, {})
		return true
	case .Master_Art, .Layout_Art, .Background:
		if card.owner == 0 {
			layers_close(w, instant = true)
			return command_run(w, .Format_Background, .Local)
		}
		layers_close(w, instant = true)
		if !master_view_open(w) { return true }
		w.master_view.owner = card.owner
		return true
	case .Footer:
		layers_close(w, instant = true)
		return command_run(w, .Header_Footer, .Local)
	}
	return false
}

// layers_action handles a card's tab, activated from the keyboard or by a
// click the pointer handler has not already taken.
layers_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed, handled: bool) {
	v := &w.layers
	if !v.open { return false, false }
	k := layers_card_of_id(w, id)
	if k < 0 { return false, false }
	if v.skip_activate == id {
		v.skip_activate = 0
		return false, true
	}
	if v.closing { return false, true }
	return layers_activate(w, k), true
}

layers_hover :: proc(w: ^Window, target: dagda.Object_Id) -> bool {
	v := &w.layers
	if !v.open { return false }
	k := layers_card_of_id(w, target)
	if k == v.hovered { return false }
	v.hovered = k
	return true
}

layers_focus_change :: proc(w: ^Window, change: sdlhost.Focus_Change) -> bool {
	v := &w.layers
	if !v.open || change.is_scope || !change.entered { return false }
	k := layers_card_of_id(w, change.id)
	if k < 0 || k == v.focus { return false }
	v.focus = k
	return true
}

// layers_drop_index is the card index a card dragged to point would take.
@(private = "file")
layers_drop_index :: proc(w: ^Window, point: dagda.Point) -> int {
	v := &w.layers
	first := layers_sheet(w, 0)
	d2 := v.step.x * v.step.x + v.step.y * v.step.y
	t := f32(0)
	if d2 > 0 {
		// Measured from the middle of card 0's tab.
		px, py := point.x - (first.x + v.step.x / 2), point.y - (first.y - v.tab_h / 2)
		t = (px * v.step.x + py * v.step.y) / d2
	}
	return clamp(int(math.round(t)), v.first_object, v.count - 1)
}

// layers_move puts card k's object or group at card index to, among the
// slide's other top-level objects, in one undo step.
layers_move :: proc(w: ^Window, k, to: int) -> bool {
	v := &w.layers
	st := v.storage
	if st == nil || k < v.first_object || k >= v.count || to == k { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	card := st.cards[k]
	if card.blocked {
		file_set_message(w, LAYERS_LOCKED_MESSAGE)
		return true
	}
	// The cards that stay, in order; the moved one goes before the one at
	// to - first_object among them, or last.
	others: [LAYERS_CARD_CAP]dagda.Object_Id
	on := 0
	for c in v.first_object ..< v.count {
		if c != k { others[on] = st.cards[c].id; on += 1 }
	}
	slot := clamp(to - v.first_object, 0, on)
	kids: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	kn := 0
	{
		all: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
		for id in all[:deck.group_children(s, 0, all[:])] {
			if id != card.id { kids[kn] = id; kn += 1 }
		}
	}
	place := kn
	if to > k {
		// In front of the card it was dropped on.
		if slot - 1 >= 0 && slot - 1 < on {
			for id, i in kids[:kn] { if id == others[slot - 1] { place = i + 1; break } }
		}
	} else if slot < on {
		for id, i in kids[:kn] { if id == others[slot] { place = i; break } }
	}
	res := deck.group_move(w.doc, s.id, card.id, 0, place, PERSON)
	if res.err == .Object_Locked {
		file_set_message(w, LAYERS_LOCKED_MESSAGE)
		return true
	}
	if res.err != .None { return false }
	v.focus = to
	return true
}

// layers_pointer: a press on a card arms it; a release where it was
// pressed activates it, and a drag along the cascade restacks it.
layers_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> (changed, handled: bool) {
	v := &w.layers
	if !v.open { return false, false }
	switch ev.phase {
	case .Press:
		v.skip_activate = 0
		k := ev.has_target ? layers_card_of_id(w, ev.target_id) : -1
		if k < 0 || v.closing { return false, false }
		v.press = {card = k, target = ev.target_id, point = ev.point, active = true, drop = k}
		return false, true
	case .Move:
		if !v.press.active { return false, false }
		if !v.press.dragging {
			ddx, ddy := ev.point.x - v.press.point.x, ev.point.y - v.press.point.y
			if ddx * ddx + ddy * ddy < 25 || v.press.card < v.first_object { return false, true }
			v.press.dragging = true
		}
		drop := layers_drop_index(w, ev.point)
		if drop == v.press.drop { return true, true }
		v.press.drop = drop
		return true, true
	case .Release:
		if !v.press.active { return false, false }
		press := v.press
		v.press = {}
		// The host activates a pressed tab on release too; this handles it.
		if press.card >= 0 && press.card < v.count && press.target == v.storage.ids[press.card][3] { v.skip_activate = press.target }
		if press.dragging {
			if press.drop != press.card { _ = layers_move(w, press.card, press.drop) }
			return true, true
		}
		if ev.has_target && layers_card_of_id(w, ev.target_id) == press.card {
			return layers_activate(w, press.card), true
		}
		return true, true
	case .Cancel:
		v.press = {}
		return true, true
	}
	return false, false
}

// layers_key: arrows and Home and End move between cards, Enter picks the
// card in focus and Escape closes the view. Other keys do nothing while it
// is open, so none reaches an object behind the cards.
layers_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	v := &w.layers
	if v.count == 0 { return key == .Escape && layers_close(w) }
	next := v.focus
	#partial switch key {
	case .Escape:
		return layers_close(w)
	case .Enter:
		return layers_activate(w, clamp(v.focus, 0, v.count - 1))
	case .Left, .Up:
		next = max(0, v.focus - 1)
	case .Right, .Down:
		next = min(v.count - 1, v.focus + 1)
	case .Home:
		next = 0
	case .End:
		next = v.count - 1
	case:
		return true
	}
	if next == v.focus { return true }
	v.focus = next
	_ = sdlhost.request_focus(v.storage.ids[next][3])
	return true
}
