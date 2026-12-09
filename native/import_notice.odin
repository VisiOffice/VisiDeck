package main

import "core:fmt"
import "core:math"
import "core:strings"
import exporter "../export"
import "dagda:dagda"

// The import notice: after a PowerPoint file whose template VisiDeck
// brought across opens, a small panel at the top of the slide says so in
// one line, with Details for what could only be approximated or was left
// out (exporter.Import_Report) and × to dismiss it. It does not block
// editing and is shown once per opened file.

IMPORT_NOTICE_ID_PANEL :: 0
IMPORT_NOTICE_ID_SUMMARY :: 1
IMPORT_NOTICE_ID_DETAILS :: 2
IMPORT_NOTICE_ID_CLOSE :: 3
IMPORT_NOTICE_ID_LINES :: 4
IMPORT_NOTICE_VIEW_ID_COUNT :: 5

ROLE_IMPORT_NOTICE :: "import.notice"
ROLE_IMPORT_SUMMARY :: "import.summary"
ROLE_IMPORT_DETAILS :: "import.details"
ROLE_IMPORT_DISMISS :: "import.dismiss"
ROLE_IMPORT_LINES :: "import.lines"

Import_Notice :: struct {
	view_ids:    [IMPORT_NOTICE_VIEW_ID_COUNT]dagda.Object_Id,
	shown:       bool,
	details:     bool,
	summary_buf: [160]u8,
	summary_len: int,
	lines_buf:   [2048]u8,
	lines_len:   int,
	line_count:  int,
}

import_notice_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.import_notice.view_ids[slot]
}

// import_notice_show takes what an import reported. A file VisiDeck wrote
// itself, with nothing to report, shows no notice.
import_notice_show :: proc(w: ^Window, report: ^exporter.Import_Report) {
	n := &w.import_notice
	n.shown, n.details, n.summary_len, n.lines_len, n.line_count = false, false, 0, 0, 0
	if report == nil { return }
	differences := exporter.import_report_count(report)
	if !report.template && differences == 0 { return }
	b := strings.builder_from_bytes(n.summary_buf[:])
	if report.template {
		fmt.sbprintf(&b, "Imported %d %s and %d %s from PowerPoint", report.masters, report.masters == 1 ? "master" : "masters",
			report.layouts, report.layouts == 1 ? "layout" : "layouts")
	} else {
		strings.write_string(&b, "Imported from PowerPoint")
	}
	if differences > 0 {
		fmt.sbprintf(&b, " with %d %s", differences, differences == 1 ? "difference" : "differences")
	}
	n.summary_len = strings.builder_len(b)
	lines := strings.builder_from_bytes(n.lines_buf[:])
	line: [256]u8
	for kind in exporter.Import_Note_Kind {
		text := exporter.import_report_line(report, kind, line[:])
		if text == "" { continue }
		if n.line_count > 0 { strings.write_byte(&lines, '\n') }
		strings.write_string(&lines, text)
		n.line_count += 1
	}
	n.lines_len = strings.builder_len(lines)
	n.shown = true
}

import_notice_reset :: proc(w: ^Window) {
	w.import_notice.shown, w.import_notice.details = false, false
}

import_notice_visible :: proc(w: ^Window) -> bool {
	return w.import_notice.shown && !w.presenting && !dialog_open(w) && w.chrome.stage_rect.width > 120
}

import_notice_summary :: proc(w: ^Window) -> string {
	return string(w.import_notice.summary_buf[:w.import_notice.summary_len])
}

import_notice_lines :: proc(w: ^Window) -> string {
	return string(w.import_notice.lines_buf[:w.import_notice.lines_len])
}

import_notice_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if !import_notice_visible(w) || len(out) < IMPORT_NOTICE_VIEW_ID_COUNT { return 0 }
	c := &w.chrome
	t := c.tokens
	stage := c.stage_rect
	notice := &w.import_notice
	bh := c.button_h
	gap := f32(6)
	pad := f32(10)
	has_details := notice.line_count > 0
	details_label := notice.details ? "Hide Details" : "Details"
	details_w := has_details ? math.ceil(chrome_measure_text(w, "Hide Details", c.control_px)) + 20 : 0
	close_w := max(bh, math.ceil(chrome_measure_text(w, "×", c.control_px)) + 14)
	summary := import_notice_summary(w)
	summary_w := math.ceil(chrome_measure_text(w, summary, c.small_px, true)) + 24
	width := 2 * pad + summary_w + gap + (has_details ? details_w + gap : 0) + close_w
	// The panel keeps one width whether Details is open or not, so × stays
	// where it was.
	rest := import_notice_lines(w)
	for line in strings.split_lines_iterator(&rest) {
		width = max(width, math.ceil(chrome_measure_text(w, line, c.small_px, true)) + 2 * pad + 8)
	}
	width = min(stage.width - 24, width)
	line_h := math.ceil(c.small_px * 1.6)
	lines_h := notice.details ? f32(notice.line_count) * line_h + 12 : 0
	height := bh + 12 + lines_h
	panel := dagda.Rect{stage.x + (stage.width - width) / 2, stage.y + 12, width, height}

	panel_id := import_notice_id(w, IMPORT_NOTICE_ID_PANEL)
	out[n] = {info = {id = panel_id, role = ROLE_IMPORT_NOTICE}, kind = .Rectangle, bounds = panel}
	chrome_add_graphic(w, {id = panel_id, fill = t.surface_raised, stroke = t.border, stroke_width = 1, corner_radius = t.radius})
	n += 1

	row_y := panel.y + 6
	close_x := panel.x + panel.width - pad - close_w
	details_x := close_x - (has_details ? gap + details_w : 0)
	sid := import_notice_id(w, IMPORT_NOTICE_ID_SUMMARY)
	summary_rect := dagda.Rect{panel.x + pad, row_y, max(1, details_x - gap - panel.x - pad), bh}
	out[n] = {info = {id = sid, role = ROLE_IMPORT_SUMMARY}, kind = .Label, text = summary, bounds = summary_rect}
	chrome_add_label_style(w, sid, {box = .None, color = t.text, font_size = dialog_font_size(w, summary, summary_rect.width + 18, c.small_px), align = .Left, valign = .Middle})
	n += 1

	if has_details {
		did := import_notice_id(w, IMPORT_NOTICE_ID_DETAILS)
		out[n] = {info = {id = did, role = ROLE_IMPORT_DETAILS}, kind = .Button, text = details_label, bounds = {details_x, row_y, details_w, bh}}
		chrome_add_button_style(w, did, chrome_ghost_button_style(w, notice.details, c.control_px))
		chrome_add_a11y(w, {id = did, role = .Button, name = notice.details ? "Hide import details" : "Show import details"})
		n += 1
	}
	cid := import_notice_id(w, IMPORT_NOTICE_ID_CLOSE)
	out[n] = {info = {id = cid, role = ROLE_IMPORT_DISMISS}, kind = .Button, text = "×", bounds = {close_x, row_y, close_w, bh}}
	chrome_add_button_style(w, cid, chrome_ghost_button_style(w, false, c.control_px))
	chrome_add_a11y(w, {id = cid, role = .Button, name = "Dismiss import notice"})
	n += 1

	if notice.details {
		lid := import_notice_id(w, IMPORT_NOTICE_ID_LINES)
		text := import_notice_lines(w)
		out[n] = {info = {id = lid, role = ROLE_IMPORT_LINES}, kind = .Label, text = text, bounds = {panel.x + pad, row_y + bh + 4, panel.width - 2 * pad, lines_h - 4}}
		chrome_add_label_style(w, lid, {box = .None, color = t.text_muted, font_size = c.small_px, align = .Left, valign = .Top})
		n += 1
	}
	return n
}

// import_notice_action handles Details and dismiss.
import_notice_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if !import_notice_visible(w) || id == 0 { return false, false }
	switch id {
	case import_notice_id(w, IMPORT_NOTICE_ID_DETAILS):
		w.import_notice.details = !w.import_notice.details
		return true, true
	case import_notice_id(w, IMPORT_NOTICE_ID_CLOSE):
		import_notice_reset(w)
		return true, true
	}
	return false, false
}
