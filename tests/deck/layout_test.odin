package deck_test

import "core:testing"
import scenario "../codec_scenario"
import deck "../../deck"

@(test)
box_move_resize_history_and_save :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	body := body_of(t, &f.d, f.slides[0])
	target := deck.target_of(body)
	testing.expect_value(t, body.rect, deck.layout_placement(.Title_Slide).body)
	for invalid in ([]deck.Box_Rect{
		{}, {0, 0, 1, -1}, {deck.SLIDE_WIDTH_EMU, 0, 1, 1},
		{0, deck.SLIDE_HEIGHT_EMU, 1, 1}, {-50, 0, 50, 10}, {0, -50, 10, 50},
	}) {
		testing.expect_value(t, deck.set_box_rect(&f.d, target, invalid, PERSON).err, deck.Error.Invalid_Position)
	}
	testing.expect(t, !deck.set_box_rect(&f.d, target, body.rect, PERSON).changed)
	testing.expect_value(t, deck.history_len(&f.d), 0)
	testing.expect_value(t, f.events.count, 0)
	moved := deck.Box_Rect{-150_000, 1_000_000, 4_000_000, 2_000_000}
	testing.expect(t, deck.set_box_rect(&f.d, target, moved, PERSON).changed)
	testing.expect_value(t, deck.commit(&f.d, target, "stale", PEER).err, deck.Error.Stale_Revision)
	edit(t, &f.d, body.object.id, "peer body", PEER)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, body_of(t, &f.d, body.slide).rect, body.rect)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&f.d, PEER).err, deck.Error.None)
	data, err := deck.save(&f.d)
	defer delete(data)
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expect_value(t, deck.get_u32(data, 8), u32(deck.FORMAT_VERSION))
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	loaded := body_of(t, &f.d, body.slide)
	testing.expect_value(t, loaded.rect, moved)
	testing.expect_value(t, loaded.text, "peer body")
	testing.expect_value(t, loaded.object.id, body.object.id)
}

@(test)
notes_and_layout_survive_duplicate_delete_and_reopen :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	first := f.slides[0]
	notes, err := deck.find_notes(&f.d, first)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, notes.text, "")
	testing.expect_value(t, deck.set_box_rect(&f.d, deck.target_of(notes), deck.DEFAULT_TITLE_RECT, PERSON).err, deck.Error.Invalid_Position)
	script :: "Opening remarks\n第二行"
	edit(t, &f.d, notes.object.id, script, PERSON)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, notes.object.id), "")
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	title_rect := deck.Box_Rect{100, 200, 300, 400}
	testing.expect(t, deck.set_box_rect(&f.d, target_at(t, &f.d, f.first), title_rect, PERSON).changed)
	added, dup_err := deck.duplicate_slide(&f.d, first, PERSON)
	testing.expect_value(t, dup_err, deck.Error.None)
	testing.expect_value(t, added.rect, title_rect)
	copy, _ := deck.find_notes(&f.d, added.slide)
	testing.expect(t, copy.object.id != notes.object.id && copy.text == script)
	edit(t, &f.d, copy.object.id, "different notes", PERSON)
	testing.expect_value(t, deck.delete_slide(&f.d, first, PERSON), deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).restored_slide, first)
	testing.expect_value(t, text_of(t, &f.d, notes.object.id), script)
	edit(t, &f.d, notes.object.id, "updated notes", PEER)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Redo_Conflict)
	data, save_err := deck.save(&f.d)
	defer delete(data)
	testing.expect_value(t, save_err, deck.Codec_Error.None)
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	testing.expect_value(t, text_of(t, &f.d, notes.object.id), "updated notes")
	testing.expect_value(t, text_of(t, &f.d, copy.object.id), "different notes")
}

@(test)
invalid_v3_layout_or_notes_leave_open_document_intact :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	notes, _ := deck.find_notes(&f.d, f.slides[0])
	edit(t, &f.d, notes.object.id, "A", PERSON)
	// Build a valid v3 document by hand from a v2 baseline, with 1 byte of notes ("A").
	v2 := build_doc_v2({{1, 2, FIRST, max(u64), ""}, {3, 4, SECOND, max(u64) - 1, ""}})
	defer delete(v2)
	v9 := scenario.default_v9(v2, {0, 1}, true)
	defer delete(v9)
	// Insert "A" as slide 0's notes into a v3 document.
	v3 := make([]u8, len(v9) - 1 - 2 * 5 + 1)
	defer delete(v3)
	copy(v3[:16], v9[:16])
	deck.put_u32(v3, 8, 3)
	layout := deck.FORMAT_HEADER_SIZE + deck.FORMAT_SLIDE_FIXED_SIZE_2 + len(FIRST)
	// Slide 0: up to notes length (layout + 40), then len=1, "A".
	copy(v3[16:layout+40], v9[16:layout+40])
	deck.put_u32(v3, layout + 40, 1)
	v3[layout + 44] = 'A'
	// Slide 1 starts in v9 after slide 0's notes(0) + layout(1) + shapes(4) = layout + 44 + 5.
	s1_v9 := layout + 44 + 5
	s1_len := len(v9) - 1 - 4 - 5 - s1_v9
	copy(v3[layout + 45:], v9[s1_v9:][:s1_len])
	scenario.reseal(v3)
	bad := make([]u8, len(v3))
	defer delete(bad)
	for want in ([]deck.Codec_Error{.Corrupt, .Duplicate_Id, .Invalid_Text}) {
		copy(bad, v3)
		#partial switch want {
		case .Corrupt:       deck.put_u32(bad, layout + 8, 0) // zero title width
		case .Duplicate_Id:  deck.put_u64(bad, layout + 32, u64(f.first))
		case .Invalid_Text:  bad[layout + 44] = 0xff
		case: unreachable()
		}
		scenario.reseal(bad)
		expect_rejected(t, &f, bad, want)
		testing.expect_value(t, text_of(t, &f.d, notes.object.id), "A")
	}
}

@(test)
layout_reset_and_history :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	s := deck.slide_by_id(&f.d, f.slides[0])
	original := deck.layout_placement(.Title_Slide)
	section := deck.layout_placement(.Section_Header)
	testing.expect_value(t, deck.placement_of(s), original)
	testing.expect_value(t, deck.slide_by_id(&f.d, f.slides[1]).layout, deck.Slide_Layout.Title_and_Content)
	testing.expect(t, deck.apply_layout(&f.d, s.id, .Section_Header, PERSON).changed)
	testing.expect_value(t, deck.placement_of(s), section)
	testing.expect_value(t, deck.history_len(&f.d), 1)
	testing.expect_value(t, f.events.count, 1)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.placement_of(s), original)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.placement_of(s), section)
	body := body_of(t, &f.d, s.id)
	moved := body.rect
	moved.x += 300_000
	testing.expect(t, deck.set_box_rect(&f.d, deck.target_of(body), moved, PEER).changed)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.title_field(s).rect, section.title)
	testing.expect_value(t, deck.body_field(s).rect, moved)
	testing.expect(t, deck.reset_slide(&f.d, s.id, PERSON).changed)
	testing.expect_value(t, deck.placement_of(s), section)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.body_field(s).rect, moved)
	bytes, err := deck.save(&f.d)
	defer delete(bytes)
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expect_value(t, deck.load(&f.d, bytes), deck.Codec_Error.None)
	s = deck.slide_by_id(&f.d, f.slides[0])
	testing.expect_value(t, s.layout, section.layout)
	testing.expect_value(t, deck.body_field(s).rect, moved)
	testing.expect(t, deck.reset_slide(&f.d, s.id, PERSON).changed)
	testing.expect_value(t, deck.placement_of(s), section)
}
