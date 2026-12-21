package main

import "core:strings"
import "dagda:dagda"

dialog_open :: proc(w: ^Window) -> bool {
	return w.file.prompt != .None || w.help.dialog != .None || w.symbol.open || w.png_export.open || w.format_bg.open || w.hf.open || w.comments.open || w.stack.open || w.size_dialog.open || w.slide_size_dialog.open || w.alt_text.open || w.links.dialog.open
}

dialog_bounds :: proc(w: ^Window, width, height: f32) -> dagda.Rect {
	vp := w.viewport
	width := clamp(width, 1, max(1, vp.width - 32))
	height := clamp(height, 1, max(1, vp.height - 32))
	return {(vp.width-width)/2, (vp.height-height)/2, width, height}
}

dialog_element :: proc(out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role: string, kind: dagda.Element_Kind, text: string, bounds: dagda.Rect) {
	out[n^] = {info={id=id, role=role}, kind=kind, text=text, bounds=bounds}
	n^ += 1
}

// The backdrop and panel come after every editor element in paint and hit order.
dialog_surface :: proc(w: ^Window, out: []dagda.Canvas_Element, panel: dagda.Object_Info, bounds: dagda.Rect) {
	t := w.chrome.tokens
	scrim := file_id(w, FILE_ID_BACKDROP)
	out[0] = {info={id=scrim, role="dialog.backdrop"}, kind=.Rectangle, bounds={0, 0, w.viewport.width, w.viewport.height}}
	out[1] = {info=panel, kind=.Rectangle, bounds=bounds}
	chrome_add_graphic(w, {id=scrim, fill=t.scrim})
	chrome_add_graphic(w, {id=panel.id, fill=t.surface_raised, stroke=t.border, stroke_width=1, corner_radius=w.chrome.omarchy_look ? f32(4) : t.radius})
}

// Dagda restores the opener when the scope leaves the frame. The scrim is
// outside the scope so a press there cannot clear the current dialog focus.
dialog_scope :: proc(w: ^Window, elements: []dagda.Canvas_Element, initial: dagda.Object_Id) {
	panel := elements[1].info
	members := w.chrome.dialog_members[:len(elements)-2]
	for el, i in elements[2:] { members[i] = el.info.id }
	w.chrome.scopes[len(w.chrome.scope_ids)] = {
		id=panel.id, role=panel.role, kind=.Modal, members=members, initial=initial, has_initial=true,
	}
}

// Use the same font metrics and horizontal padding as the host. A single
// long line (including the raw build ID) can shrink without changing its text.
dialog_font_size :: proc(w: ^Window, text: string, width, desired: f32) -> f32 {
	measured := chrome_measure_text(w, text, desired)
	return min(desired, desired * max(1, width-34) / max(1, measured))
}

dialog_label :: proc(w: ^Window, el: dagda.Canvas_Element, preferred: f32, muted := false, valign := dagda.Label_V_Align.Middle) {
	t := w.chrome.tokens
	lines := 1 + strings.count(el.text, "\n")
	available := el.bounds.height - (lines > 1 ? 24 : 2)
	px := dialog_font_size(w, el.text, el.bounds.width, min(preferred, max(1, available)/(1+1.35*f32(lines-1))))
	chrome_add_label_style(w, el.info.id, {box=.None, color=muted ? chrome_muted_text(w) : t.text, font_size=px, align=.Left, valign=valign})
}

dialog_button :: proc(w: ^Window, el: dagda.Canvas_Element, primary: bool) {
	t := w.chrome.tokens
	style := chrome_primary_button_style(w)
	if !primary {
		style.fill, style.hover, style.pressed = t.control, t.control_hover, t.control_pressed
		style.border, style.text = t.border, t.text
	}
	style.font_size = dialog_font_size(w, el.text, el.bounds.width, w.chrome.control_px)
	chrome_add_button_style(w, el.info.id, style)
}
