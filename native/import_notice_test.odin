#+test
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
DUO_TEMPLATE :: #load("../tests/fixtures/templates/duo.pptx", []u8)

// Opening a PowerPoint template shows the import notice once: its summary,
// Details with one line per difference, and × to dismiss it. Opening a
// VisiDeck document, or starting a new deck, shows none.
@(test)
test_import_notice_after_opening_a_template :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	dir, ok := scratch(t)
	if !ok { return }
	defer scratch_done(dir)
	pptx := fmt.aprintf("%s/duo.pptx", dir)
	defer delete(pptx)
	testing.expect_value(t, os.write_entire_file(pptx, DUO_TEMPLATE), nil)

	testing.expect(t, !import_notice_visible(w), "no notice before an import")
	if !testing.expect(t, file_do_open_path(w, pptx)) { return }
	testing.expect_value(t, len(w.doc.masters), 2)
	window_canvas(w)
	testing.expect(t, import_notice_visible(w), "notice after opening a template")
	testing.expect_value(t, import_notice_summary(w), "Imported 2 masters and 4 layouts from PowerPoint with 2 differences")
	testing.expect_value(t, w.import_notice.line_count, 2)

	elements: [IMPORT_NOTICE_VIEW_ID_COUNT]dagda.Canvas_Element
	n := import_notice_elements(w, elements[:])
	testing.expect_value(t, n, 4)
	roles := [4]string{ROLE_IMPORT_NOTICE, ROLE_IMPORT_SUMMARY, ROLE_IMPORT_DETAILS, ROLE_IMPORT_DISMISS}
	for role, i in roles { testing.expect_value(t, elements[i].info.role, role) }
	panel := elements[0].bounds
	close_at := elements[3].bounds

	// Details opens the list under the summary without moving ×.
	changed, handled := import_notice_action(w, import_notice_id(w, IMPORT_NOTICE_ID_DETAILS))
	testing.expect(t, changed && handled)
	n = import_notice_elements(w, elements[:])
	testing.expect_value(t, n, 5)
	testing.expect_value(t, elements[4].info.role, ROLE_IMPORT_LINES)
	testing.expect_value(t, elements[4].text, "1 shadow, glow or other effect left off (on master \"Duo Dark\")\n1 group taken apart into its objects (on master \"Duo Dark\")")
	testing.expect_value(t, elements[2].text, "Hide Details")
	testing.expect_value(t, elements[3].bounds, close_at)
	testing.expect(t, elements[0].bounds.height > panel.height, "the panel grows to hold the list")

	// The notice leaves the deck alone and goes with ×.
	revision := w.doc.revision
	changed, handled = import_notice_action(w, import_notice_id(w, IMPORT_NOTICE_ID_CLOSE))
	testing.expect(t, changed && handled)
	testing.expect(t, !import_notice_visible(w))
	testing.expect_value(t, w.doc.revision, revision)
	testing.expect_value(t, import_notice_elements(w, elements[:]), 0)
	_, handled = import_notice_action(w, import_notice_id(w, IMPORT_NOTICE_ID_CLOSE))
	testing.expect(t, !handled, "a dismissed notice takes no clicks")

	// A VisiDeck document opens without one.
	vdeck := fmt.aprintf("%s/deck.vdeck", dir)
	defer delete(vdeck)
	data, err := deck.save(w.doc)
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expect_value(t, os.write_entire_file(vdeck, data), nil)
	delete(data)
	testing.expect(t, file_do_open_path(w, pptx))
	testing.expect(t, w.import_notice.shown)
	testing.expect(t, file_do_open_path(w, vdeck))
	testing.expect(t, !w.import_notice.shown, "opening a document clears the notice")
}
