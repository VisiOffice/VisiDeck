package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent crops a picture to a shape, sets its crop exactly, resets it,
// and sets exact sizes of a picture, a shape and a group; each is one undo
// step, and bad arguments change nothing.
@(test)
test_bridge_crop_and_size :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	s := deck.slide_by_id(&d, d.order[0])
	src := #load("../fixtures/shape-tile.png", []u8) // 8 by 4
	frame := deck.Box_Rect{1_000_000, 1_000_000, 4_000_000, 2_000_000}
	pic, err := deck.insert_shape(&d, s.id, {kind = .Picture, rect = frame}, AGENT, src)
	testing.expect_value(t, err, deck.Error.None)
	ink := deck.color_from_rgba({1, 2, 3, 255})
	box, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {6_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = ink}, AGENT)
	for name in ([?]string{bridge.EDIT_SET_SIZE, bridge.EDIT_CROP_PICTURE, bridge.EDIT_SET_PICTURE_CROP}) {
		testing.expect(t, advertised_as(&b, pic, name, .Text))
	}
	testing.expect(t, advertised_as(&b, box, bridge.EDIT_SET_SIZE, .Text))
	testing.expect(t, !advertised_as(&b, box, bridge.EDIT_CROP_PICTURE, .Text))

	target :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Action_Target {
		_, rev := deck.object_revision(d, id)
		return {id, rev}
	}
	_, sh, _ := deck.find_shape(&d, pic)
	history := deck.history_len(&d)

	// Refused: nonsense, a zero ratio, insets that leave nothing.
	for bad in ([?][2]string{
		{bridge.EDIT_CROP_PICTURE, "square"}, {bridge.EDIT_CROP_PICTURE, "0:1"},
		{bridge.EDIT_SET_PICTURE_CROP, "1,2,3"}, {bridge.EDIT_SET_PICTURE_CROP, "60000,0,50000,0"},
		{bridge.EDIT_SET_SIZE, `{"width":0}`}, {bridge.EDIT_SET_SIZE, `{"depth":5}`}, {bridge.EDIT_SET_SIZE, `{}`},
	}) {
		_, out := bridge.preview(&b, target(&d, pic), bad[0], dagda.argument_text(bad[1]))
		testing.expectf(t, out.result != .Applied, "%s %q refused", bad[0], bad[1])
	}
	testing.expect_value(t, deck.history_len(&d), history)

	// A square crop of a 2:1 picture cuts a quarter off each side.
	prev, ok := bridge.preview(&b, target(&d, pic), bridge.EDIT_CROP_PICTURE, dagda.argument_text("1:1"))
	testing.expect_value(t, ok.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&prev)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{})
	out := bridge.commit(&b, target(&d, pic), bridge.EDIT_CROP_PICTURE, dagda.argument_text("1:1"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})
	testing.expect_value(t, sh.rect, deck.Box_Rect{2_000_000, 1_000_000, 2_000_000, 2_000_000})
	testing.expect_value(t, deck.history_len(&d), history + 1)
	text, read := bridge.picture_crop(&d, pic, context.temp_allocator)
	testing.expect(t, read)
	testing.expect_value(t, text, `{"frame":[2000000,1000000,2000000,2000000],"image":[1000000,1000000,4000000,2000000],"crop":[25000,0,25000,0]}`)

	// Exact insets keep the image where it is.
	out = bridge.commit(&b, target(&d, pic), bridge.EDIT_SET_PICTURE_CROP, dagda.argument_text("10000, 0, 0, 50000"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{10_000, 0, 0, 50_000})
	testing.expect_value(t, sh.rect, deck.Box_Rect{1_400_000, 1_000_000, 3_600_000, 1_000_000})
	out = bridge.commit(&b, target(&d, pic), bridge.EDIT_CROP_PICTURE, dagda.argument_text("reset"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{})
	testing.expect_value(t, sh.rect, frame)
	testing.expect_value(t, deck.history_len(&d), history + 3)

	// Exact size: a picture keeping its proportions, a rectangle not.
	out = bridge.commit(&b, target(&d, pic), bridge.EDIT_SET_SIZE, dagda.argument_text(`{"width":2000000,"lock_aspect":true,"x":0}`), AGENT)
	testing.expect_value(t, out.deck_err, deck.Error.None)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, sh.rect, deck.Box_Rect{0, 1_000_000, 2_000_000, 1_000_000})
	out = bridge.commit(&b, target(&d, box), bridge.EDIT_SET_SIZE, dagda.argument_text(`{"width":3000000,"y":2000000}`), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	_, rect, _ := deck.find_shape(&d, box)
	testing.expect_value(t, rect.rect, deck.Box_Rect{6_000_000, 2_000_000, 3_000_000, 1_000_000})
	testing.expect_value(t, deck.history_len(&d), history + 5)

	// A group scales its objects, in one step.
	ids := [2]dagda.Object_Id{pic, box}
	group, made := deck.group_objects(&d, s.id, ids[:], AGENT, "Pair", true)
	testing.expect_value(t, made.err, deck.Error.None)
	testing.expect(t, advertised_as(&b, group, bridge.EDIT_SET_SIZE, .Text))
	g := deck.group_by_id(s, group)
	before := deck.history_len(&d)
	out = bridge.commit(&b, {group, g.revision}, bridge.EDIT_SET_SIZE, dagda.argument_text(`{"width":4500000,"height":1000000}`), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	bounds, _ := deck.object_rect(&d, s, group)
	testing.expect_value(t, bounds.width, i32(4_500_000))
	testing.expect_value(t, bounds.height, i32(1_000_000))
	testing.expect_value(t, deck.history_len(&d), before + 1)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	bounds, _ = deck.object_rect(&d, s, group)
	testing.expect_value(t, bounds.width, i32(9_000_000))
}
