package export_test

import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

// A cropped picture (#82) is written as its frame with the crop as the
// picture's source rectangle, and read back as the same frame and crop.
// A fitted picture's negative insets travel the same way.
@(test)
picture_crop_round_trips_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Cropped", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	s := deck.slide_by_id(&d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	frame := deck.Box_Rect{1_000_000, 1_000_000, 2_000_000, 2_000_000}
	cropped, _ := deck.insert_shape(&d, s.id, {kind = .Picture, rect = frame}, {}, png)
	fitted, _ := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {4_000_000, 1_000_000, 2_000_000, 2_000_000}}, {}, png)
	edge, _ := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {-500_000, 4_000_000, 2_000_000, 1_000_000}}, {}, png)
	testing.expect(t, deck.crop_pictures(&d, s.id, {cropped}, .Fill, {}).changed)
	testing.expect(t, deck.crop_pictures(&d, s.id, {fitted}, .Fit, {}).changed)
	_, c, _ := deck.find_shape(&d, cropped)
	testing.expect(t, deck.set_picture_crop(&d, {cropped, c.revision}, frame, {25_000, 10_000, 25_000, 5_000}, {}).changed)

	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	testing.expect(t, strings.contains(text, `<a:srcRect l="25000" t="10000" r="25000" b="5000"/>`), "crop as the source rectangle")
	testing.expect(t, strings.contains(text, `<a:srcRect l="0" t="-50000" r="0" b="-50000"/>`), "fit as negative insets")
	testing.expect(t, strings.contains(text, `<a:off x="1000000" y="1000000"/><a:ext cx="2000000" cy="2000000"/>`), "the frame is the picture's place")
	testing.expect(t, strings.contains(text, `<a:srcRect l="25000" t="0" r="0" b="0"/>`), "a picture off the slide is still cut at its edge")

	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	r := deck.slide_by_id(&imported, imported.order[0])
	if !testing.expect_value(t, len(r.shapes), 3) { return }
	testing.expect_value(t, r.shapes[0].rect, frame)
	testing.expect_value(t, r.shapes[0].crop, deck.Picture_Crop{25_000, 10_000, 25_000, 5_000})
	testing.expect_value(t, r.shapes[1].crop, deck.Picture_Crop{0, -50_000, 0, -50_000})
	// The edge stays the whole picture hanging off the slide, as before.
	testing.expect_value(t, r.shapes[2].rect, deck.Box_Rect{-500_000, 4_000_000, 2_000_000, 1_000_000})
	testing.expect_value(t, r.shapes[2].crop, deck.Picture_Crop{})
	_ = edge
}

// The PDF draws the whole image at its place and clips it to the frame.
@(test)
picture_crop_clips_in_the_pdf :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Cropped", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	// 127000 EMU is 10 pt.
	frame := deck.Box_Rect{1_270_000, 1_270_000, 2_540_000, 2_540_000}
	id, _ := deck.insert_shape(&d, s.id, {kind = .Picture, rect = frame}, {}, png)
	plain, _ := exporter.export_pdf_bytes(&d)
	defer delete(plain)
	testing.expect(t, strings.contains(pdf_streams(plain), "200.00 0 0 200.00 100.00 240.00 cm"), "uncropped picture as before")
	testing.expect(t, deck.crop_pictures(&d, s.id, {id}, .Fill, {}).changed)
	cropped, err := exporter.export_pdf_bytes(&d)
	defer delete(cropped)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	streams := pdf_streams(cropped)
	testing.expect(t, strings.contains(streams, "100.00 240.00 200.00 200.00 re W n 400.00 0 0 200.00 0.00 240.00 cm"), "clipped to the frame, image at its place")
}
