// Generator, exporter, and PPTX reimport verifier for the #12 five-slide weekly update fixture.
// Usage:
//   weekly-update generate <photo.jpg> <out.vdeck> <out.pdf> <out-notes.pdf> <out.pptx>
//   weekly-update reimport-check <orig.vdeck> <exported.pptx>
package main

import "core:bytes"
import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import "dagda:dagda"
import deck "../../../deck"
import exporter "../../../export"

ACTOR :: deck.Actor{author = 1, origin = .Human}

must_commit :: proc(d: ^deck.Deck, snap: deck.Field_Snapshot, text: string) -> deck.Field_Snapshot {
	res := deck.commit(d, deck.target_of(snap), text, ACTOR)
	if res.err != .None {
		fmt.eprintf("commit failed (%v) for %q\n", res.err, text)
		os.exit(1)
	}
	next, err := deck.snapshot(d, snap.object.id)
	if err != .None {
		fmt.eprintf("snapshot failed (%v)\n", err)
		os.exit(1)
	}
	return next
}

style_substr :: proc(d: ^deck.Deck, snap: deck.Field_Snapshot, needle: string, bit: u8) -> deck.Field_Snapshot {
	idx := strings.index(snap.text, needle)
	if idx < 0 {
		fmt.eprintf("substring %q not found in %q\n", needle, snap.text)
		os.exit(1)
	}
	res := deck.edit_format(d, deck.target_of(snap), {start = idx, end = idx + len(needle), bit = bit, enabled = true}, ACTOR)
	if res.err != .None {
		fmt.eprintf("edit_format style failed (%v) for %q\n", res.err, needle)
		os.exit(1)
	}
	next, _ := deck.snapshot(d, snap.object.id)
	return next
}

align_substr :: proc(d: ^deck.Deck, snap: deck.Field_Snapshot, needle: string, align: dagda.Label_H_Align) -> deck.Field_Snapshot {
	idx := strings.index(snap.text, needle)
	if idx < 0 {
		fmt.eprintf("substring %q not found in %q\n", needle, snap.text)
		os.exit(1)
	}
	res := deck.edit_format(d, deck.target_of(snap), {start = idx, end = idx + len(needle), align = align}, ACTOR)
	if res.err != .None {
		fmt.eprintf("edit_format align failed (%v) for %q\n", res.err, needle)
		os.exit(1)
	}
	next, _ := deck.snapshot(d, snap.object.id)
	return next
}

generate :: proc(photo_path, vdeck_path, pdf_path, pdf_notes_path, pptx_path: string) -> int {
	photo_bytes, read_err := os.read_entire_file(photo_path, context.allocator)
	if read_err != nil {
		fmt.eprintf("cannot read photo %q: %v\n", photo_path, read_err)
		return 1
	}
	defer delete(photo_bytes)

	d: deck.Deck
	if err := deck.init(&d, {"Slide 1", "Slide 2"}); err != .None {
		fmt.eprintf("deck.init failed: %v\n", err)
		return 1
	}
	defer deck.destroy(&d)

	if r := deck.set_theme(&d, .Ocean, ACTOR); r.err != .None {
		fmt.eprintf("set_theme failed: %v\n", r.err)
		return 1
	}
	for i in 3 ..= 5 {
		if _, err := deck.add_slide(&d, fmt.tprintf("Slide %d", i), ACTOR); err != .None {
			fmt.eprintf("add_slide %d failed: %v\n", i, err)
			return 1
		}
	}

	order, count := deck.slide_order(&d)
	if count != 5 {
		fmt.eprintf("expected 5 slides, got %d\n", count)
		return 1
	}

	// --- Slide 1: Full-slide photo + caption (title) + credit (body) + styled notes ---
	// Current format lacks Blank layout / extra text boxes (#1), explicit white text (#3),
	// and Fill Slide crop (#5), so we use a pre-cropped 16:9 photo and position title/body.
	{
		sid := order[0]
		_ = deck.apply_layout(&d, sid, .Title_Slide, ACTOR)
		photo := deck.Shape{
			kind = .Picture,
			rect = {0, 0, deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU},
		}
		if _, err := deck.insert_shape(&d, sid, photo, ACTOR, photo_bytes, false); err != .None {
			fmt.eprintf("insert full-slide photo failed: %v\n", err)
			return 1
		}

		t, _ := deck.find_title(&d, sid, deck.ROLE_TITLE)
		t = must_commit(&d, t, "Weekly Product Update — Q4 Launch")
		_ = deck.set_box_rect(&d, deck.target_of(t), {727_881, 4_550_000, 10_736_239, 980_000}, ACTOR)
		t, _ = deck.find_title(&d, sid, deck.ROLE_TITLE)
		t = style_substr(&d, t, "Weekly Product Update", deck.BOLD)
		t = align_substr(&d, t, "Weekly Product Update", .Center)

		b, _ := deck.find_body(&d, sid)
		b = must_commit(&d, b, "Photo credit: Field Studio — Zoë Martin")
		_ = deck.set_box_rect(&d, deck.target_of(b), {727_881, 5_620_000, 10_736_239, 720_000}, ACTOR)
		b, _ = deck.find_body(&d, sid)
		b = style_substr(&d, b, "Field Studio — Zoë Martin", deck.ITALIC)
		b = align_substr(&d, b, "Photo credit", .Center)

		n, _ := deck.find_notes(&d, sid)
		n = must_commit(&d, n, "Welcome everyone.\nHighlight the café field test and Q4 launch window.")
		n = style_substr(&d, n, "Welcome everyone.", deck.BOLD)
		n = align_substr(&d, n, "Welcome everyone.", .Center)
		n = style_substr(&d, n, "café field test", deck.ITALIC)
		n = style_substr(&d, n, "Q4 launch window", deck.UNDERLINE)
	}

	// --- Slide 2: Styled text & paragraph alignments ---
	{
		sid := order[1]
		t, _ := deck.find_title(&d, sid, deck.ROLE_TITLE)
		t = must_commit(&d, t, "Executive Summary")
		t = style_substr(&d, t, "Executive Summary", deck.BOLD)
		t = align_substr(&d, t, "Executive Summary", .Center)

		b, _ := deck.find_body(&d, sid)
		b = must_commit(&d, b, "Revenue grew 18% to €48k this sprint.\nKey milestone: beta format v7 shipped.\nNext checkpoint: Friday 15:00 CET")
		b = style_substr(&d, b, "Revenue grew 18%", deck.BOLD)
		b = style_substr(&d, b, "€48k", deck.BOLD)
		b = style_substr(&d, b, "€48k", deck.UNDERLINE)
		b = style_substr(&d, b, "beta format v7", deck.ITALIC)
		b = align_substr(&d, b, "Key milestone", .Center)
		b = align_substr(&d, b, "Next checkpoint", .Right)

		n, _ := deck.find_notes(&d, sid)
		n = must_commit(&d, n, "Call out €48k revenue before moving to milestones.")
		n = style_substr(&d, n, "€48k", deck.BOLD)
		n = style_substr(&d, n, "milestones", deck.UNDERLINE)
	}

	// --- Slide 3: Nested bullets with styled spans ---
	{
		sid := order[2]
		t, _ := deck.find_title(&d, sid, deck.ROLE_TITLE)
		t = must_commit(&d, t, "Engineering Milestones")
		t = style_substr(&d, t, "Engineering Milestones", deck.BOLD)

		b, _ := deck.find_body(&d, sid)
		b = must_commit(
			&d,
			b,
			"Core deliverables:\n• Format v7 text styling (bold, italic, underline)\n  • Paragraph alignment in editor, Present, PDF & PPTX\n    • LibreOffice round-trip verified\n• Slide Sorter grid and drag reorder\nReady for Linux beta testing.",
		)
		b = style_substr(&d, b, "Format v7", deck.BOLD)
		b = style_substr(&d, b, "bold, italic, underline", deck.ITALIC)
		b = style_substr(&d, b, "Slide Sorter", deck.BOLD)
		b = style_substr(&d, b, "Slide Sorter", deck.UNDERLINE)

		n, _ := deck.find_notes(&d, sid)
		n = must_commit(&d, n, "Pause for engineering questions.\nRemind reviewers about Slide Sorter shortcuts.")
		n = style_substr(&d, n, "Slide Sorter shortcuts", deck.ITALIC)
	}

	// --- Slide 4: Moved shape & resized text box ---
	{
		sid := order[3]
		t, _ := deck.find_title(&d, sid, deck.ROLE_TITLE)
		t = must_commit(&d, t, "Delivery Track & Diagram")

		b, _ := deck.find_body(&d, sid)
		b = must_commit(&d, b, "Left column tracks schedule:\n• Beta fixtures automated\n• Recipient review in progress")
		_ = deck.set_box_rect(&d, deck.target_of(b), {727_881, 2_365_612, 5_200_000, 3_600_000}, ACTOR)
		b, _ = deck.find_body(&d, sid)
		b = style_substr(&d, b, "Beta fixtures", deck.BOLD)

		callout := deck.Shape{
			kind          = .Rectangle,
			rect          = {6_400_000, 2_250_000, 4_200_000, 1_500_000},
			fill          = deck.color_from_rgba({32, 135, 162, 255}),
			outline       = deck.color_from_rgba({16, 88, 111, 255}),
			outline_width = 28_575,
			corner_radius = 152_400,
		}
		callout_id, err := deck.insert_shape(&d, sid, callout, ACTOR)
		if err != .None {
			fmt.eprintf("insert callout rect failed: %v\n", err)
			return 1
		}
		// Move the shape explicitly to exercise moved-shape geometry.
		_, sh, _ := deck.find_shape(&d, callout_id)
		if res := deck.set_box_rect(&d, {id = sh.id, base_revision = sh.revision}, {6_950_000, 2_500_000, 4_200_000, 1_500_000}, ACTOR); res.err != .None {
			fmt.eprintf("move callout shape failed: %v\n", res.err)
			return 1
		}

		badge := deck.Shape{
			kind          = .Ellipse,
			rect          = {7_050_000, 4_350_000, 1_750_000, 1_250_000},
			fill          = deck.color_from_rgba({230, 155, 65, 255}),
			outline       = deck.color_from_rgba({120, 70, 20, 255}),
			outline_width = 28_575,
		}
		_, _ = deck.insert_shape(&d, sid, badge, ACTOR)

		connector := deck.Shape{
			kind          = .Line,
			rect          = {8_950_000, 4_650_000, 2_100_000, 650_000},
			outline       = deck.color_from_rgba({9, 103, 134, 255}),
			outline_width = 38_100,
			line_ends     = 12,
		}
		_, _ = deck.insert_shape(&d, sid, connector, ACTOR)

		n, _ := deck.find_notes(&d, sid)
		n = must_commit(&d, n, "Point to the moved callout box on the right.")
		n = style_substr(&d, n, "moved callout box", deck.BOLD)
	}

	// --- Slide 5: Risks & Next Steps ---
	{
		sid := order[4]
		t, _ := deck.find_title(&d, sid, deck.ROLE_TITLE)
		t = must_commit(&d, t, "Risks & Next Steps")
		t = style_substr(&d, t, "Risks & Next Steps", deck.BOLD)
		t = align_substr(&d, t, "Risks & Next Steps", .Center)

		b, _ := deck.find_body(&d, sid)
		b = must_commit(&d, b, "• Complete recipient validation (#12)\n• Address any picture autosave stalls (#13)\n• Gather beta feedback from Zoë & team")
		b = style_substr(&d, b, "recipient validation", deck.UNDERLINE)
		b = style_substr(&d, b, "picture autosave stalls", deck.ITALIC)

		n, _ := deck.find_notes(&d, sid)
		n = must_commit(&d, n, "Thank the team and open Q&A.\nShare follow-up notes after the call.")
		n = style_substr(&d, n, "open Q&A", deck.BOLD)
		n = align_substr(&d, n, "Thank the team", .Center)
	}

	// Save .vdeck and verify reopen via deck.load
	raw, serr := deck.save(&d)
	if serr != .None {
		fmt.eprintf("deck.save failed: %v\n", serr)
		return 1
	}
	defer delete(raw)
	if os.write_entire_file(vdeck_path, raw) != nil {
		fmt.eprintf("cannot write %q\n", vdeck_path)
		return 1
	}

	reopened: deck.Deck
	if lerr := deck.load(&reopened, raw); lerr != .None {
		fmt.eprintf("deck.load refused saved weekly update: %v\n", lerr)
		return 1
	}
	defer deck.destroy(&reopened)

	if err := exporter.export_pdf_file(&reopened, pdf_path); err != .None {
		fmt.eprintf("export_pdf_file failed: %v\n", err)
		return 1
	}
	if err := exporter.export_pdf_notes_file(&reopened, pdf_notes_path); err != .None {
		fmt.eprintf("export_pdf_notes_file failed: %v\n", err)
		return 1
	}
	if err := exporter.export_pptx_file(&reopened, pptx_path); err != .None {
		fmt.eprintf("export_pptx_file failed: %v\n", err)
		return 1
	}

	fmt.printf("Generated weekly update: %s (%d bytes), %s, %s, %s\n", vdeck_path, len(raw), pdf_path, pdf_notes_path, pptx_path)
	return 0
}

reimport_check :: proc(orig_vdeck_path, pptx_path: string) -> int {
	orig_bytes, err1 := os.read_entire_file(orig_vdeck_path, context.allocator)
	if err1 != nil {
		fmt.eprintf("cannot read %q: %v\n", orig_vdeck_path, err1)
		return 1
	}
	defer delete(orig_bytes)

	pptx_bytes, err2 := os.read_entire_file(pptx_path, context.allocator)
	if err2 != nil {
		fmt.eprintf("cannot read %q: %v\n", pptx_path, err2)
		return 1
	}
	defer delete(pptx_bytes)

	hash_before: [32]u8
	{
		ctx: sha2.Context_256
		sha2.init_256(&ctx)
		sha2.update(&ctx, pptx_bytes)
		sha2.final(&ctx, hash_before[:])
	}

	orig: deck.Deck
	if lerr := deck.load(&orig, orig_bytes); lerr != .None {
		fmt.eprintf("deck.load failed on %q: %v\n", orig_vdeck_path, lerr)
		return 1
	}
	defer deck.destroy(&orig)

	imported: deck.Deck
	if err := deck.init(&imported, {"", ""}); err != .None {
		fmt.eprintf("deck.init failed: %v\n", err)
		return 1
	}
	defer deck.destroy(&imported)

	if !exporter.import_pptx(&imported, pptx_bytes) {
		fmt.eprintln("exporter.import_pptx returned false")
		return 1
	}

	// Verify the original PPTX file on disk remained completely intact.
	pptx_after, err3 := os.read_entire_file(pptx_path, context.allocator)
	if err3 != nil {
		fmt.eprintf("cannot re-read %q: %v\n", pptx_path, err3)
		return 1
	}
	defer delete(pptx_after)
	hash_after: [32]u8
	{
		ctx: sha2.Context_256
		sha2.init_256(&ctx)
		sha2.update(&ctx, pptx_after)
		sha2.final(&ctx, hash_after[:])
	}
	if !bytes.equal(hash_before[:], hash_after[:]) {
		fmt.eprintln("original PPTX file changed during reimport")
		return 1
	}

	o_order, o_count := deck.slide_order(&orig)
	i_order, i_count := deck.slide_order(&imported)
	if o_count != i_count {
		fmt.eprintf("slide count mismatch on PPTX reimport: got %d, want %d\n", i_count, o_count)
		return 1
	}

	ok := true
	for idx in 0 ..< o_count {
		so := deck.slide_by_id(&orig, o_order[idx])
		si := deck.slide_by_id(&imported, i_order[idx])
		names := [3]string{"title", "body", "notes"}
		fo := [3]^deck.Field{deck.title_field(so), deck.body_field(so), &so.notes}
		fi := [3]^deck.Field{deck.title_field(si), deck.body_field(si), &si.notes}
		for f in 0 ..< 3 {
			if string(fo[f].text) != string(fi[f].text) {
				fmt.eprintf("slide %d %s text mismatch:\n  want: %q\n  got:  %q\n", idx + 1, names[f], string(fo[f].text), string(fi[f].text))
				ok = false
			}
			if !deck.format_equal(fo[f].format, fi[f].format) {
				fmt.eprintf("slide %d %s formatting mismatch:\n  want runs=%v aligns=%v\n  got  runs=%v aligns=%v\n",
					idx + 1, names[f], fo[f].format.runs[:], fo[f].format.aligns[:], fi[f].format.runs[:], fi[f].format.aligns[:])
				ok = false
			}
		}
	}

	if !ok {
		return 1
	}
	fmt.printf("PASS  PPTX reimport (%d slides: all titles, bodies, bullets, bold/italic/underline runs, alignments, and styled speaker notes preserved; original PPTX intact)\n", i_count)
	return 0
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 6 && args[0] == "generate" {
		os.exit(generate(args[1], args[2], args[3], args[4], args[5]))
	}
	if len(args) == 3 && args[0] == "reimport-check" {
		os.exit(reimport_check(args[1], args[2]))
	}
	fmt.eprintln("usage: weekly-update generate <photo.jpg> <out.vdeck> <out.pdf> <out-notes.pdf> <out.pptx>")
	fmt.eprintln("       weekly-update reimport-check <orig.vdeck> <exported.pptx>")
	os.exit(2)
}
