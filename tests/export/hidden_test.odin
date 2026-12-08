package export_test

import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

// PDF leaves hidden slides out unless asked; a deck with every slide hidden
// exports nothing. PPTX keeps hidden slides and marks them, and import reads
// the mark back.
@(test)
test_hidden_slides_in_pdf_and_pptx :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Shown", "Backup"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	_, add_err := deck.add_slide(&d, "Also shown", {})
	testing.expect_value(t, add_err, deck.Error.None)
	order, _ := deck.slide_order(&d)
	testing.expect(t, deck.set_slide_hidden(&d, order[1], true, {}).changed)

	pdf, err := exporter.export_pdf_bytes(&d)
	if testing.expect_value(t, err, exporter.Error.None) {
		testing.expect(t, strings.contains(string(pdf), "/Count 2"), "hidden slide is left out of the PDF")
	}
	delete(pdf)
	all, all_err := exporter.export_pdf_bytes(&d, {include_hidden = true})
	if testing.expect_value(t, all_err, exporter.Error.None) {
		testing.expect(t, strings.contains(string(all), "/Count 3"), "include_hidden keeps every slide")
	}
	delete(all)

	pptx, perr := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	testing.expect_value(t, perr, exporter.Error.None)
	imported: deck.Deck
	defer deck.destroy(&imported)
	if testing.expect(t, exporter.import_pptx(&imported, pptx)) {
		testing.expect_value(t, imported.count, 3)
		for id, i in imported.order[:imported.count] {
			s := deck.slide_by_id(&imported, id)
			testing.expect_value(t, s.hidden, i == 1)
		}
	}

	testing.expect(t, deck.set_slide_hidden(&d, order[0], true, {}).changed)
	testing.expect(t, deck.set_slide_hidden(&d, order[2], true, {}).changed)
	none, none_err := exporter.export_pdf_bytes(&d)
	testing.expect_value(t, none_err, exporter.Error.Empty_Deck)
	testing.expect_value(t, len(none), 0)
	notes, notes_err := exporter.export_pdf_notes_bytes(&d, {include_hidden = true})
	testing.expect_value(t, notes_err, exporter.Error.None)
	delete(notes)
}
