package export_test

import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// Object names and hidden flags (#55) are written to PPTX cNvPr and read
// back; a hidden object stays in the file, marked hidden, and is left out
// of the PDF.
@(test)
object_names_and_hidden_round_trip_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Named", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	s := deck.slide_by_id(&d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	logo, _ := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {100_000, 100_000, 1_000_000, 1_000_000}}, {}, png)
	band, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {0, 6_000_000, 2_000_000, 500_000}, fill = deck.color_from_rgba({10, 20, 30, 255}), outline = deck.color_transparent()}, {})
	plain, _ := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = {3_000_000, 3_000_000, 500_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, {})
	box, _ := deck.insert_text_box(&d, s.id, {200_000, 5_000_000, 3_000_000, 600_000}, {})
	testing.expect(t, deck.commit(&d, {box, deck.text_box(s, box).field.revision}, "Speaker cue", {}).changed)
	title := deck.title_field(s).info.id

	rename :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id, name: string) {
		_, rev := deck.object_revision(d, id)
		testing.expect(t, deck.set_object_name(d, {id, rev}, name, {}).changed)
	}
	rename(t, &d, logo, "Company <logo> & \"mark\"")
	rename(t, &d, band, "Footer band")
	rename(t, &d, box, "Cue")
	rename(t, &d, title, "Headline")
	hide := [2]dagda.Object_Id{logo, box}
	testing.expect(t, deck.set_hidden(&d, s.id, hide[:], true, {}).changed)

	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	testing.expect(t, strings.contains(text, `name="Company &lt;logo&gt; &amp; &quot;mark&quot;" hidden="1"/>`), "escaped picture name and hidden")
	testing.expect(t, strings.contains(text, `name="Footer band"/>`), "rectangle name")
	testing.expect(t, strings.contains(text, `name="Cue" hidden="1"/>`), "text box name and hidden")
	testing.expect(t, strings.contains(text, `name="Headline"/>`), "title name")
	testing.expect(t, strings.contains(text, `name="Ellipse `), "unnamed shape keeps its default name")
	testing.expect_value(t, strings.count(text, `hidden="1"`), 2)

	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	r := deck.slide_by_id(&imported, imported.order[0])
	if !testing.expect_value(t, len(r.shapes), 3) { return }
	testing.expect_value(t, deck.name_string(&r.shapes[0].name), "Company <logo> & \"mark\"")
	testing.expect(t, r.shapes[0].hidden)
	testing.expect_value(t, deck.name_string(&r.shapes[1].name), "Footer band")
	testing.expect(t, !r.shapes[1].hidden)
	// A default name is not stored: the object shows VisiDeck's default.
	testing.expect_value(t, deck.name_string(&r.shapes[2].name), "")
	testing.expect_value(t, deck.name_string(&deck.title_ph(r).name), "Headline")
	testing.expect_value(t, deck.name_string(&deck.body_ph(r).name), "")
	cue := 0
	for &b in r.boxes {
		if b.live && deck.name_string(&b.name) == "Cue" && b.hidden { cue += 1 }
	}
	testing.expect_value(t, cue, 1)
	_ = plain
}

@(test)
generated_names_are_not_kept :: proc(t: ^testing.T) {
	for name in ([?]string{"", "Title 1", "Content Placeholder 2", "Rectangle 3", "TextBox 4", "Text Box", "Oval 12", "Straight Connector 7", "Picture 5"}) {
		testing.expectf(t, exporter.generated_object_name(name), "%q is generated", name)
	}
	for name in ([?]string{"Logo", "Rectangle backdrop", "Title card", "Picture of team", "3"}) {
		testing.expectf(t, !exporter.generated_object_name(name), "%q is a person's name", name)
	}
}

@(test)
hidden_objects_are_left_out_of_the_pdf :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Picture", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	logo, _ := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {100_000, 100_000, 1_000_000, 1_000_000}}, {}, png)

	shown, err := exporter.export_pdf_bytes(&d)
	defer delete(shown)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	testing.expect(t, strings.contains(pdf_streams(shown), " Do"), "picture is drawn while shown")

	_, rev := deck.object_revision(&d, logo)
	testing.expect(t, deck.set_object_hidden(&d, {logo, rev}, true, {}).changed)
	hidden, herr := exporter.export_pdf_bytes(&d)
	defer delete(hidden)
	if !testing.expect_value(t, herr, exporter.Error.None) { return }
	testing.expect(t, !strings.contains(pdf_streams(hidden), " Do"), "hidden picture is not drawn")
}
