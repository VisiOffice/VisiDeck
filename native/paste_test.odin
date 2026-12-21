#+test
package main

import "core:strings"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(test)
test_parse_html_paste_browser_and_word_processor_samples :: proc(t: ^testing.T) {
	buf: strings.Builder
	defer strings.builder_destroy(&buf)
	runs: [dynamic]deck.Run
	defer delete(runs)

	// 1. Firefox-style HTML: semantic tags, entities, line breaks, unordered list, links & styles dropped.
	firefox := `<p style="font-family: Georgia; font-size: 24px; color: #cc0000;">First <strong>bold</strong> &amp; <em>italic</em><br><u>under</u> <a href="https://example.com">link</a></p><ul><li><b>One</b></li><li>Two</li></ul>`
	testing.expect(t, parse_html_paste(firefox, true, &buf, &runs))
	testing.expect_value(t, strings.to_string(buf), "First bold & italic\nunder link\n- One\n- Two")
	testing.expect_value(t, len(runs), 4)
	testing.expect_value(t, runs[0], deck.Run{6, 10, {bits = deck.BOLD, bits_mask = deck.BOLD}})
	testing.expect_value(t, runs[1], deck.Run{13, 19, {bits = deck.ITALIC, bits_mask = deck.ITALIC}})
	testing.expect_value(t, runs[2], deck.Run{20, 25, {bits = deck.UNDERLINE, bits_mask = deck.UNDERLINE}})
	testing.expect_value(t, runs[3], deck.Run{33, 36, {bits = deck.BOLD, bits_mask = deck.BOLD}})

	// 2. Chromium / CF_HTML fragment with inline CSS weights, font/colour noise, and skipped <style>/<script>.
	chromium := `<html><head><style>b{color:red}</style><script>bad()</script><title>Ignore</title></head><body><!--StartFragment--><span style="color:rgb(32,33,36);font-family:Arial;font-size:16px">Hello <span style="font-weight:700">strong</span> <span style="font-style:italic;text-decoration:underline">both</span></span><!--EndFragment--></body></html>`
	testing.expect(t, parse_html_paste(chromium, true, &buf, &runs))
	testing.expect_value(t, strings.to_string(buf), "Hello strong both")
	testing.expect_value(t, len(runs), 2)
	testing.expect_value(t, runs[0], deck.Run{6, 12, {bits = deck.BOLD, bits_mask = deck.BOLD}})
	testing.expect_value(t, runs[1], deck.Run{13, 17, {bits = deck.ITALIC | deck.UNDERLINE, bits_mask = deck.ITALIC | deck.UNDERLINE}})

	// 3. Google Docs outer <b style="font-weight:normal;"> wrapper does not make plain text bold.
	gdocs := `<b id="docs-internal-guid-1" style="font-weight:normal;"><span style="font-size:18pt;">Plain </span><span style="font-weight:700;color:#112233;">Heavy</span></b>`
	testing.expect(t, parse_html_paste(gdocs, true, &buf, &runs))
	testing.expect_value(t, strings.to_string(buf), "Plain Heavy")
	testing.expect_value(t, len(runs), 1)
	testing.expect_value(t, runs[0], deck.Run{6, 11, {bits = deck.BOLD, bits_mask = deck.BOLD}})

	// 4. LibreOffice Writer multi-paragraph + table + tabs in <pre>.
	lo := `<!DOCTYPE html><html><head><meta charset="utf-8"><style>p{margin:0}</style></head><body><p>Alpha <b><i>BI</i></b></p><table><tr><td>C1</td><td><u>C2</u></td></tr></table><pre>a` + "\t" + `b</pre></body></html>`
	testing.expect(t, parse_html_paste(lo, true, &buf, &runs))
	testing.expect_value(t, strings.to_string(buf), "Alpha BI\nC1 C2\na  b")
	testing.expect_value(t, len(runs), 2)
	testing.expect_value(t, runs[0], deck.Run{6, 8, {bits = deck.BOLD | deck.ITALIC, bits_mask = deck.BOLD | deck.ITALIC}})
	testing.expect_value(t, runs[1], deck.Run{12, 14, {bits = deck.UNDERLINE, bits_mask = deck.UNDERLINE}})

	// 5. Single-line mode (title): collapses line breaks to spaces and omits bullet prefixes.
	testing.expect(t, parse_html_paste(`<p><b>Top</b></p><ul><li>Sub</li></ul>`, false, &buf, &runs))
	testing.expect_value(t, strings.to_string(buf), "Top Sub")
	testing.expect_value(t, len(runs), 1)
	testing.expect_value(t, runs[0], deck.Run{0, 3, {bits = deck.BOLD, bits_mask = deck.BOLD}})

	// 6. Invalid UTF-8 or empty/style-only HTML returns false so caller falls back to plain text.
	testing.expect(t, !parse_html_paste("\xff\xfe", true, &buf, &runs))
	testing.expect(t, !parse_html_paste("<style>p{}</style><!-- comment -->", true, &buf, &runs))
}

@(test)
test_paste_plain_and_html_commit_one_undo_step_across_fields :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	defer strings.builder_destroy(&f.window.bullet_edit_text)
	w := &f.window

	// Add an independent text box and show speaker notes so all four text fields are live.
	w.notes_shown = true
	s := deck.slide_by_id(&f.doc, w.selected)
	box_id, box_err := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 3_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, box_err, deck.Error.None)
	window_sync(w)

	headline := headline_id(w, f.a.object.id)
	body, _ := deck.find_body(&f.doc, w.selected)
	notes, _ := deck.find_notes(&f.doc, w.selected)

	// Helper simulating Dagda's on_text_before_commit -> on_commit paste cycle.
	simulate_paste :: proc(w: ^Window, field_id: dagda.Object_Id, lo, hi: int, plain: string, html: string, has_html: bool, paste_plain: bool) -> bool {
		snap, ok := field_snapshot(w, field_id)
		if !ok { return false }
		cur := snap.text
		proposed := strings.concatenate({cur[:lo], plain, cur[hi:]})
		defer delete(proposed)

		w.format.paste_plain = paste_plain
		defer w.format.paste_plain = false
		w.format.pending_id = field_id
		w.format.pending = {start = lo, end = hi, style = w.format.typing}
		w.format.pending_family = w.appearance.pending_family
		if w.format.pending_runs != nil { clear(w.format.pending_runs) }

		p := sdlhost.Text_Edit_Proposal{
			field_id       = field_id,
			source         = .Paste,
			current_text   = cur,
			range_start    = lo,
			range_end      = hi,
			anchor         = lo,
			caret          = hi,
			inserted_text  = plain,
			proposed_text  = proposed,
			proposed_caret = lo + len(plain),
		}
		dec := paste_before_commit_with_html(w, p, html, has_html)
		if dec.kind == .Refuse { return false }
		final_text := dec.kind == .Replace ? dec.text : proposed
		return window_commit(w, field_id, final_text)
	}

	// Verify Paste as Plain Text strips destination bold/italic/colour/size,
	// ignores pending typing style and external text/html, and takes 1 undo step
	// in all four field kinds (title, body, text box, notes).
	fields := [4]dagda.Object_Id{headline, body.object.id, box_id, notes.object.id}
	for fid in fields {
		testing.expect(t, window_commit(w, fid, "Styled"))
		snap, _ := field_snapshot(w, fid)
		doc_id := snap.object.id
		testing.expect(t, deck.edit_format(&f.doc, {id = doc_id, base_revision = snap.revision}, {start = 0, end = 6, bit = deck.BOLD, enabled = true}, PERSON).changed)
		snap, _ = field_snapshot(w, fid)
		testing.expect(t, deck.edit_format(&f.doc, {id = doc_id, base_revision = snap.revision}, {start = 0, end = 6, property = .Ink, value = {ink = deck.ink_value({200, 20, 20, 255})}}, PERSON).changed)

		// Even with pending italic typing style AND rich text/html on clipboard,
		// Paste as Plain Text inserts plain text with zero character formatting.
		w.format.typing = deck.Character{bits = deck.ITALIC}
		before_depth := deck.history_len(&f.doc)
		testing.expect(t, simulate_paste(w, fid, 6, 6, " plain", "<b><i><u>rich</u></i></b>", true, true))
		testing.expect_value(t, deck.history_len(&f.doc), before_depth + 1)

		_, df := deck.field_by_id(&f.doc, doc_id)
		testing.expect_value(t, string(df.text), "Styled plain")
		testing.expect_value(t, deck.character_at(df.format, 0).bits, deck.BOLD)
		testing.expect(t, deck.character_at(df.format, 0).ink != 0)
		for pos in 6 ..< len(df.text) {
			testing.expect_value(t, deck.character_at(df.format, pos), deck.Character{})
		}

		// One undo step restores the field to before the paste.
		testing.expect(t, window_undo(w))
		testing.expect_value(t, deck.history_len(&f.doc), before_depth)
		testing.expect_value(t, string(df.text), "Styled")
		w.format.typing = nil
	}

	// Verify ordinary Paste with text/html keeps bold/italic/underline/line breaks
	// and drops font/size/colour in one undo step, even right after styled text,
	// and undo/redo restores both text and runs.
	testing.expect(t, window_commit(w, body.object.id, "Intro: "))
	before_depth := deck.history_len(&f.doc)
	html := `<p style="color:#ff0000;font-size:32pt;font-family:Comic Sans MS;"><b>Key</b> <i>point</i></p><p><u>Action</u></p>`
	testing.expect(t, simulate_paste(w, body.object.id, 7, 7, "Key point\nAction", html, true, false))
	testing.expect_value(t, deck.history_len(&f.doc), before_depth + 1)

	_, body_field := deck.field_by_id(&f.doc, body.object.id)
	testing.expect_value(t, string(body_field.text), "Intro: Key point\nAction")
	// Pre-existing "Intro: " keeps its bold+red style; pasted HTML runs keep only B/I/U.
	testing.expect_value(t, deck.character_at(body_field.format, 0).bits, deck.BOLD)
	testing.expect(t, deck.character_at(body_field.format, 0).ink != 0)
	testing.expect_value(t, deck.character_at(body_field.format, 7), deck.Character{bits = deck.BOLD, bits_mask = deck.BOLD})
	testing.expect_value(t, deck.character_at(body_field.format, 10), deck.Character{})
	testing.expect_value(t, deck.character_at(body_field.format, 11), deck.Character{bits = deck.ITALIC, bits_mask = deck.ITALIC})
	testing.expect_value(t, deck.character_at(body_field.format, 17), deck.Character{bits = deck.UNDERLINE, bits_mask = deck.UNDERLINE})
	// Dropped colour/size/family remain zero across the pasted range.
	for run in body_field.format.runs {
		if run.start < 7 { continue }
		testing.expect_value(t, run.style.family, u8(0))
		testing.expect_value(t, run.style.size, u16(0))
		testing.expect_value(t, run.style.ink, u32(0))
	}

	testing.expect(t, window_undo(w))
	testing.expect_value(t, string(body_field.text), "Intro: ")
	testing.expect_value(t, len(body_field.format.runs), 1)
	testing.expect(t, window_redo(w))
	testing.expect_value(t, string(body_field.text), "Intro: Key point\nAction")
	testing.expect_value(t, len(body_field.format.runs), 4)
}

@(test)
test_paste_plain_unfocused_is_disabled_and_never_inserts_picture :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	window_sync(w)

	// Outside a focused text field, Paste as Plain Text is disabled and does nothing.
	testing.expect(t, !command_available(w, .Paste_Plain))
	rev := f.doc.revision
	testing.expect(t, !command_run(w, .Paste_Plain, .Local))
	testing.expect_value(t, f.doc.revision, rev)
	testing.expect_value(t, deck.history_len(&f.doc), 0)
}
