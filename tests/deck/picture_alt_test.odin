package deck_test

import "core:hash"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
picture_alt_is_one_undo_step_and_saves :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	src := #load("../fixtures/shape-tile.png", []u8)
	id, err := deck.insert_shape(d, slide, {kind = .Picture, rect = {1_000_000, 1_000_000, 4_000_000, 2_000_000}}, PERSON, src)
	testing.expect_value(t, err, deck.Error.None)
	_, sh, _ := deck.find_shape(d, id)

	// A deck without alt text saves as it always did: no sub-tag.
	plain, _ := deck.save(d)
	defer delete(plain)

	start := deck.history_len(d)
	desc := "A red tile.\nTwo lines, café."
	res := deck.set_picture_alt(d, {id, sh.revision}, desc, false, PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(d), start + 1)
	testing.expect_value(t, deck.picture_alt_text(sh^), desc)
	// The same again changes nothing.
	testing.expect(t, !deck.set_picture_alt(d, {id, sh.revision}, desc, false, PERSON).changed)

	described, e := deck.save(d)
	defer delete(described)
	testing.expect_value(t, e, deck.Codec_Error.None)
	// One sub-tag (3 + 1 + text) and, with no name, the block's length (4).
	testing.expect_value(t, len(described), len(plain) + 4 + 3 + 1 + len(desc))

	// Decorative clears the description, in one more step.
	testing.expect(t, deck.set_picture_alt(d, {id, sh.revision}, "ignored", true, PERSON).changed)
	testing.expect(t, sh.decorative)
	testing.expect_value(t, len(sh.alt_text), 0)
	testing.expect_value(t, deck.picture_alt_text(sh^), "")
	decorative, _ := deck.save(d)
	defer delete(decorative)
	testing.expect_value(t, len(decorative), len(plain) + 4 + 3 + 1)

	// Undo walks back through both edits.
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect(t, !sh.decorative)
	testing.expect_value(t, string(sh.alt_text), desc)
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect(t, sh.decorative)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)

	// Save and open again: the description is kept, the bytes are stable.
	bytes, _ := deck.save(d)
	defer delete(bytes)
	testing.expect_value(t, string(bytes), string(described))
	testing.expect_value(t, deck.load(d, bytes), deck.Codec_Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, string(sh.alt_text), desc)
	testing.expect(t, !sh.decorative)
	again, _ := deck.save(d)
	defer delete(again)
	testing.expect_value(t, string(again), string(bytes))

	// Clearing it saves byte-for-byte as the deck without alt text.
	testing.expect(t, deck.set_picture_alt(d, {id, sh.revision}, "", false, PERSON).changed)
	cleared, _ := deck.save(d)
	defer delete(cleared)
	testing.expect_value(t, len(cleared), len(plain))

	// A locked picture still takes alt text.
	_ = deck.set_object_locked(d, {id, sh.revision}, true, PERSON)
	testing.expect(t, deck.set_picture_alt(d, {id, sh.revision}, "Locked", false, PERSON).changed)

	// Bad text, stale revisions and other kinds are refused.
	testing.expect_value(t, deck.set_picture_alt(d, {id, sh.revision}, "bell\x07", false, PERSON).err, deck.Error.Invalid_Text)
	long := make([]u8, deck.MAX_ALT_TEXT_BYTES + 1)
	defer delete(long)
	for &b in long { b = 'a' }
	testing.expect_value(t, deck.set_picture_alt(d, {id, sh.revision}, string(long), false, PERSON).err, deck.Error.Invalid_Text)
	testing.expect_value(t, deck.set_picture_alt(d, {id, sh.revision - 1}, "x", false, PERSON).err, deck.Error.Stale_Revision)
	rect_id, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {0, 0, 100, 100}}, PERSON)
	_, rect, _ := deck.find_shape(d, rect_id)
	testing.expect_value(t, deck.set_picture_alt(d, {rect_id, rect.revision}, "x", false, PERSON).err, deck.Error.Unknown_Object)
	testing.expect(t, !deck.valid_shape({kind = .Rectangle, rect = {0, 0, 100, 100}, decorative = true}))
}

@(test)
picture_alt_travels_with_copies :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	src := #load("../fixtures/shape-tile.png", []u8)
	id, _ := deck.insert_shape(d, slide, {kind = .Picture, rect = {0, 0, 800, 400}}, PERSON, src)
	_, sh, _ := deck.find_shape(d, id)
	_ = deck.set_picture_alt(d, {id, sh.revision}, "Logo", false, PERSON)

	data, cerr := deck.copy_objects(d, slide, []dagda.Object_Id{id})
	defer delete(data)
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	inserted: [4]dagda.Object_Id
	n, perr := deck.paste_objects(d, f.slides[1], data, PERSON, inserted[:])
	testing.expect_value(t, perr, deck.Error.None)
	testing.expect_value(t, n, 1)
	_, pasted, _ := deck.find_shape(d, inserted[0])
	testing.expect(t, pasted != nil)
	if pasted != nil { testing.expect_value(t, string(pasted.alt_text), "Logo") }
}

@(test)
picture_alt_payload_is_checked :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	src := #load("../fixtures/shape-tile.png", []u8)
	id, _ := deck.insert_shape(d, f.slides[0], {kind = .Picture, rect = {0, 0, 800, 400}}, PERSON, src)
	_, sh, _ := deck.find_shape(d, id)
	_ = deck.set_picture_alt(d, {id, sh.revision}, "Zq", false, PERSON)
	good, _ := deck.save(d)
	defer delete(good)
	at := -1
	for i in 0 ..< len(good) - 6 {
		if good[i] == deck.EXT_SUBTAG_PICTURE_ALT && good[i + 1] == 3 && good[i + 2] == 0 && good[i + 3] == 0 && good[i + 4] == 'Z' && good[i + 5] == 'q' { at = i; break }
	}
	testing.expect(t, at >= 0)
	if at < 0 { return }
	damage :: proc(t: ^testing.T, d: ^deck.Deck, good: []u8, at: int, flags: u8, c: u8, want: deck.Codec_Error) {
		bad := make([]u8, len(good))
		defer delete(bad)
		copy(bad, good)
		bad[at + 3] = flags
		bad[at + 4] = c
		deck.put_u32(bad, len(bad) - 4, hash.crc32(bad[:len(bad) - 4]))
		testing.expect_value(t, deck.load(d, bad), want)
	}
	// Decorative with a description, an unknown flag, a control character.
	damage(t, d, good, at, 1, 'Z', .Corrupt)
	damage(t, d, good, at, 2, 'Z', .Corrupt)
	damage(t, d, good, at, 0, 0x01, .Corrupt)
	damage(t, d, good, at, 0, 0xFF, .Invalid_Text)
	// Undamaged, it opens.
	testing.expect_value(t, deck.load(d, good), deck.Codec_Error.None)
}
