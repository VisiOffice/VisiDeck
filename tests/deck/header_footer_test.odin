package deck_test

import "core:testing"
import deck "../../deck"

@(private = "file")
ALICE :: deck.Actor{author = 1, origin = .Human}
@(private = "file")
BOB :: deck.Actor{author = 2, origin = .Agent}
@(private = "file")
TODAY :: deck.Calendar_Date{2026, 12, 8}

@(private = "file")
four_slides :: proc(t: ^testing.T, d: ^deck.Deck) -> (order: [deck.MAX_SLIDES]deck.Slide_Id, ok: bool) {
	if !testing.expect_value(t, deck.init(d, {"One", "Two"}), deck.Error.None) { return }
	for title in ([2]string{"Three", "Four"}) {
		_, err := deck.add_slide(d, title, ALICE)
		testing.expect_value(t, err, deck.Error.None)
	}
	deck.clear_history(d)
	order, _ = deck.slide_order(d)
	return order, true
}

@(private = "file")
settings :: proc(flags: u8, footer := "", date := "", format := deck.Date_Format.ISO) -> deck.Header_Footer {
	return {flags = flags, date_format = format, date_text = transmute([]u8)date, footer_text = transmute([]u8)footer}
}

@(private = "file")
item_text :: proc(items: ^deck.Header_Footer_Items, kind: deck.Placeholder_Type) -> (string, bool) {
	for item in items.items[:items.count] {
		if item.kind == kind { return item.text, true }
	}
	return "", false
}

@(test)
test_date_formats :: proc(t: ^testing.T) {
	buf: [48]u8
	testing.expect_value(t, deck.format_date(buf[:], TODAY, .ISO), "2026-12-08")
	testing.expect_value(t, deck.format_date(buf[:], TODAY, .Long), "December 8, 2026")
	testing.expect_value(t, deck.format_date(buf[:], TODAY, .Short_US), "12/8/2026")
	testing.expect_value(t, deck.format_date(buf[:], TODAY, .Short_EU), "08/12/2026")
	testing.expect_value(t, deck.format_date(buf[:], TODAY, .Month_Year), "December 2026")
}

// A new deck shows no header or footer anywhere.
@(test)
test_header_footer_off_by_default :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	items: deck.Header_Footer_Items
	for id in order[:4] {
		s := deck.slide_by_id(&d, id)
		deck.header_footer_items(&d, s, TODAY, &items)
		testing.expect_value(t, items.count, 0)
		testing.expect(t, !deck.slide_has_header_footer(&d, s))
	}
	testing.expect(t, !deck.deck_uses_header_footer(&d))
}

// One slide's own settings, in one undo step, leave the others alone.
@(test)
test_slide_header_footer_and_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, order[1])
	rev := s.layer_revision
	want := settings(deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO, "Quarterly review", format = .Long)

	// Checking changes nothing.
	testing.expect(t, !deck.set_slide_header_footer(&d, s.id, want, ALICE, apply = false).changed)
	testing.expect(t, !s.has_footer_override)

	res := deck.set_slide_header_footer(&d, s.id, want, ALICE)
	testing.expect(t, res.changed)
	testing.expect(t, s.layer_revision > rev)
	testing.expect_value(t, deck.history_len(&d), 1)
	testing.expect(t, s.has_footer_override)
	items: deck.Header_Footer_Items
	deck.header_footer_items(&d, s, TODAY, &items)
	testing.expect_value(t, items.count, 3)
	text, _ := item_text(&items, .Date)
	testing.expect_value(t, text, "December 8, 2026")
	text, _ = item_text(&items, .Footer)
	testing.expect_value(t, text, "Quarterly review")
	text, _ = item_text(&items, .Slide_Number)
	testing.expect_value(t, text, "2")
	// Date left, footer centred, number right, in the master's boxes.
	testing.expect_value(t, items.items[0].align, deck.Paragraph_Align.Left)
	testing.expect_value(t, items.items[1].align, deck.Paragraph_Align.Center)
	testing.expect_value(t, items.items[2].align, deck.Paragraph_Align.Right)
	testing.expect_value(t, items.items[2].rect, deck.DEFAULT_SLIDE_NUMBER_RECT)
	testing.expect_value(t, items.items[0].size, deck.HEADER_FOOTER_POINTS)
	// Other slides are untouched.
	deck.header_footer_items(&d, deck.slide_by_id(&d, order[0]), TODAY, &items)
	testing.expect_value(t, items.count, 0)

	// Applying the same settings again changes nothing.
	testing.expect(t, !deck.set_slide_header_footer(&d, s.id, want, ALICE).changed)
	testing.expect_value(t, deck.history_len(&d), 1)

	// A fixed date shows its text.
	fixed := settings(deck.FOOTER_SHOW_DATE, date = "Board meeting")
	testing.expect(t, deck.set_slide_header_footer(&d, s.id, fixed, ALICE).changed)
	deck.header_footer_items(&d, s, TODAY, &items)
	testing.expect_value(t, items.count, 1)
	testing.expect_value(t, items.items[0].text, "Board meeting")

	// Undo goes back one step at a time; redo comes forward.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, deck.header_footer_equal(s.footer, settings(want.flags, "Quarterly review", format = .Long)))
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, !s.has_footer_override)
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, s.has_footer_override)
	testing.expect_value(t, string(s.footer.footer_text), "Quarterly review")

	// Reset follows the deck again.
	testing.expect(t, deck.reset_slide_header_footer(&d, s.id, ALICE).changed)
	testing.expect(t, !s.has_footer_override)
	testing.expect(t, !deck.reset_slide_header_footer(&d, s.id, ALICE).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, s.has_footer_override)

	// Bad settings are refused.
	for bad in ([?]deck.Header_Footer{
		settings(0x20),
		settings(deck.FOOTER_SHOW_FOOTER, "two\nlines"),
		{flags = deck.FOOTER_SHOW_DATE, date_format = deck.Date_Format(9)},
	}) {
		testing.expect_value(t, deck.set_slide_header_footer(&d, s.id, bad, ALICE).err, deck.Error.Invalid_Position)
	}
	long: [deck.MAX_FOOTER_BYTES + 1]u8
	for &b in long { b = 'a' }
	testing.expect_value(t, deck.set_slide_header_footer(&d, s.id, settings(deck.FOOTER_SHOW_FOOTER, string(long[:])), ALICE).err, deck.Error.Invalid_Position)
	testing.expect(t, deck.set_slide_header_footer(&d, s.id, settings(deck.FOOTER_SHOW_FOOTER, string(long[:deck.MAX_FOOTER_BYTES])), ALICE).changed)
}

// Apply to All is one undo step: the deck's default changes and every
// slide's own settings go.
@(test)
test_apply_header_footer_to_all :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	testing.expect(t, deck.set_slide_header_footer(&d, order[2], settings(deck.FOOTER_SHOW_FOOTER, "Own"), ALICE).changed)
	revs: [4]u64
	for id, i in order[:4] { revs[i] = u64(deck.slide_by_id(&d, id).layer_revision) }
	depth := deck.history_len(&d)

	all := settings(deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER, "Everyone")
	res := deck.apply_header_footer_to_all(&d, order[0], all, ALICE)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(&d), depth + 1)
	testing.expect(t, deck.header_footer_equal(d.footer, all))
	items: deck.Header_Footer_Items
	for id, i in order[:4] {
		s := deck.slide_by_id(&d, id)
		testing.expect(t, !s.has_footer_override)
		testing.expect(t, u64(s.layer_revision) > revs[i])
		deck.header_footer_items(&d, s, TODAY, &items)
		testing.expect_value(t, items.count, 2)
		text, _ := item_text(&items, .Footer)
		testing.expect_value(t, text, "Everyone")
	}
	testing.expect(t, deck.deck_uses_header_footer(&d))
	// Again changes nothing.
	testing.expect(t, !deck.apply_header_footer_to_all(&d, order[0], all, ALICE).changed)

	// One undo restores the slide's own and the empty default.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, deck.header_footer_is_empty(d.footer))
	own := deck.slide_by_id(&d, order[2])
	testing.expect(t, own.has_footer_override)
	testing.expect_value(t, string(own.footer.footer_text), "Own")
	testing.expect_value(t, deck.redo(&d, ALICE).err, deck.Error.None)
	testing.expect(t, !own.has_footer_override)
	testing.expect_value(t, string(d.footer.footer_text), "Everyone")

	// Another author's later change to the default blocks this undo.
	testing.expect(t, deck.apply_header_footer_to_all(&d, order[0], settings(deck.FOOTER_SHOW_SLIDE_NUMBER), BOB).changed)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&d, BOB).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
}

// Slide numbers count every slide, hidden ones too, and follow moves.
@(test)
test_slide_numbers_count_hidden_slides :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	testing.expect(t, deck.set_slide_hidden(&d, order[1], true, ALICE).changed)
	testing.expect(t, deck.apply_header_footer_to_all(&d, order[0], settings(deck.FOOTER_SHOW_SLIDE_NUMBER), ALICE).changed)
	items: deck.Header_Footer_Items
	want := [4]string{"1", "2", "3", "4"}
	for id, i in order[:4] {
		deck.header_footer_items(&d, deck.slide_by_id(&d, id), TODAY, &items)
		testing.expect_value(t, items.count, 1)
		testing.expect_value(t, items.items[0].text, want[i])
	}
	testing.expect_value(t, deck.move_slide(&d, order[3], 0, ALICE), deck.Error.None)
	deck.header_footer_items(&d, deck.slide_by_id(&d, order[3]), TODAY, &items)
	testing.expect_value(t, items.items[0].text, "1")
	deck.header_footer_items(&d, deck.slide_by_id(&d, order[2]), TODAY, &items)
	testing.expect_value(t, items.items[0].text, "4")
}

// "Don't show on title slide" hides all three on Title Slide layouts, for
// the deck's settings and for Apply on such a slide.
@(test)
test_dont_show_on_title_slide :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	// A new deck's first slide is a title slide.
	title := deck.slide_by_id(&d, order[0])
	_, l := deck.slide_master_layout(&d, title)
	testing.expect_value(t, l.kind, deck.Layout_Kind.Title_Slide)
	other := deck.slide_by_id(&d, order[1])
	all := settings(deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_DONT_SHOW_ON_TITLE, "Footer")
	testing.expect(t, deck.apply_header_footer_to_all(&d, order[0], all, ALICE).changed)
	items: deck.Header_Footer_Items
	deck.header_footer_items(&d, title, TODAY, &items)
	testing.expect_value(t, items.count, 0)
	deck.header_footer_items(&d, other, TODAY, &items)
	testing.expect_value(t, items.count, 2)
	// The dialog shows the deck's flag on every slide.
	hf, own, _ := deck.slide_header_footer(&d, title.id)
	testing.expect(t, !own)
	testing.expect(t, hf.flags & deck.FOOTER_DONT_SHOW_ON_TITLE != 0)

	// Apply with the flag on the title slide stores an override that
	// shows nothing; on another slide it shows what was asked.
	testing.expect(t, deck.set_slide_header_footer(&d, title.id, all, ALICE).changed)
	testing.expect(t, title.has_footer_override)
	testing.expect_value(t, title.footer.flags & deck.FOOTER_DONT_SHOW_ON_TITLE, 0)
	deck.header_footer_items(&d, title, TODAY, &items)
	testing.expect_value(t, items.count, 0)
	testing.expect(t, deck.set_slide_header_footer(&d, other.id, all, ALICE).changed)
	testing.expect_value(t, other.footer.flags & deck.FOOTER_DONT_SHOW_ON_TITLE, 0)
	deck.header_footer_items(&d, other, TODAY, &items)
	testing.expect_value(t, items.count, 2)

	// Without the flag, a title slide's own settings show.
	testing.expect(t, deck.set_slide_header_footer(&d, title.id, settings(deck.FOOTER_SHOW_SLIDE_NUMBER), ALICE).changed)
	deck.header_footer_items(&d, title, TODAY, &items)
	testing.expect_value(t, items.count, 1)
}

// Settings survive save and load, and a deck without any saves without HDRF.
@(test)
test_header_footer_save_round_trip :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	plain, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(plain)

	all := settings(deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO | deck.FOOTER_SHOW_FOOTER | deck.FOOTER_DONT_SHOW_ON_TITLE, "Deck footer", format = .Short_EU)
	testing.expect(t, deck.apply_header_footer_to_all(&d, order[0], all, ALICE).changed)
	testing.expect(t, deck.set_slide_header_footer(&d, order[3], settings(deck.FOOTER_SHOW_DATE | deck.FOOTER_SHOW_SLIDE_NUMBER, date = "1 April"), ALICE).changed)
	data, save_err := deck.save(&d)
	testing.expect_value(t, save_err, deck.Codec_Error.None)
	defer delete(data)
	testing.expect(t, len(data) > len(plain))

	back: deck.Deck
	testing.expect_value(t, deck.load(&back, data), deck.Codec_Error.None)
	defer deck.destroy(&back)
	testing.expect(t, deck.header_footer_equal(back.footer, all))
	border, _ := deck.slide_order(&back)
	last := deck.slide_by_id(&back, border[3])
	testing.expect(t, last.has_footer_override)
	testing.expect_value(t, string(last.footer.date_text), "1 April")
	testing.expect(t, !deck.slide_by_id(&back, border[0]).has_footer_override)
	again, again_err := deck.save(&back)
	testing.expect_value(t, again_err, deck.Codec_Error.None)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))

	// Undoing everything saves the original bytes again.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	restored, restored_err := deck.save(&d)
	testing.expect_value(t, restored_err, deck.Codec_Error.None)
	defer delete(restored)
	testing.expect_value(t, string(restored), string(plain))
}

// A duplicated slide keeps its own header and footer.
@(test)
test_duplicate_keeps_header_footer :: proc(t: ^testing.T) {
	d: deck.Deck
	order, ok := four_slides(t, &d)
	if !ok { return }
	defer deck.destroy(&d)
	testing.expect(t, deck.set_slide_header_footer(&d, order[0], settings(deck.FOOTER_SHOW_FOOTER, "Copied"), ALICE).changed)
	copy_id, err := deck.duplicate_slide(&d, order[0], ALICE)
	testing.expect_value(t, err, deck.Error.None)
	c := deck.slide_by_id(&d, copy_id.slide)
	testing.expect(t, c.has_footer_override)
	testing.expect_value(t, string(c.footer.footer_text), "Copied")
	// Undoing the duplicate, then the setting, leaves no leak.
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, ALICE).err, deck.Error.None)
}
