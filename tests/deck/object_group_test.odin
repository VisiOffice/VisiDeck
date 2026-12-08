package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
group_edits_keep_ids_order_and_other_authors_work :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	box, e := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON)
	testing.expect_value(t, e, deck.Error.None)
	b := deck.text_box(s, box)
	testing.expect(t, deck.commit(&d, {box, b.field.revision}, "Credit", PERSON).changed)
	shape, err := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = deck.DEFAULT_TITLE_RECT}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	ids := [3]dagda.Object_Id{deck.title_field(s).info.id, box, shape}
	before := deck.history_len(&d)
	testing.expect(t, deck.group_format(&d, s.id, ids[:], {bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	for id in ids[:2] {
		_, f := deck.field_by_id(&d, id)
		testing.expect_value(t, deck.style_at(f.format, 0), deck.BOLD)
	}
	// A changed member refuses the whole undo, including the untouched title.
	testing.expect(t, deck.commit(&d, {box, b.field.revision}, "Agent edit", PEER).changed)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.style_at(deck.title_field(s).format, 0), deck.BOLD)
	testing.expect_value(t, deck.undo(&d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.style_at(deck.title_field(s).format, 0), u8(0))
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)

	testing.expect(t, deck.group_delete(&d, s.id, ids[:], PERSON).changed)
	testing.expect_value(t, deck.layer_count(s), 2)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_id(s, 2), box)
	testing.expect_value(t, deck.layer_id(s, 3), shape)
	testing.expect_value(t, string(deck.text_box(s, box).field.text), "Credit")

	bytes, ce := deck.copy_objects(&d, s.id, ids[:])
	testing.expect_value(t, ce, deck.Codec_Error.None)
	defer delete(bytes)
	dst := deck.slide_by_id(&d, d.order[1])
	out: [deck.MAX_LAYERS]dagda.Object_Id
	n, pe := deck.paste_objects(&d, dst.id, bytes, PERSON, out[:])
	testing.expect_value(t, pe, deck.Error.None)
	testing.expect_value(t, n, 3)
	if n != 3 { return }
	for id, i in out[: n] { testing.expect(t, id != ids[i]); testing.expect_value(t, deck.layer_id(dst, 2 + i), id) }
	testing.expect_value(t, string(deck.text_box(dst, out[0]).field.text), "Title")
	testing.expect_value(t, deck.style_at(deck.text_box(dst, out[1]).field.format, 0), deck.BOLD)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_count(dst), 2)
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	for id, i in out[: n] { testing.expect_value(t, deck.layer_id(dst, 2 + i), id) }
}
