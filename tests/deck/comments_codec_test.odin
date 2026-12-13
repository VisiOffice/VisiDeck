package deck_test

import "core:hash"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(private = "file")
ANN :: deck.Comment_Person{id = "ann", name = "Ann Lee"}
@(private = "file")
BO :: deck.Comment_Person{id = "bo_2", name = "Bo"}
@(private = "file")
NOW :: i64(1_765_000_000_000)

@(private = "file")
set_text :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id, text: string, actor := PERSON) {
	snap, err := deck.text_snapshot(d, id)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.commit(d, deck.target_of(snap), text, actor).err, deck.Error.None)
}

@(private = "file")
range_of :: proc(d: ^deck.Deck, id: deck.Comment_Id) -> [2]int {
	th := deck.comment_thread(d, id)
	return {th.anchor.start, th.anchor.end}
}

@(test)
comments_save_and_reopen :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	shape, _ := deck.insert_shape(d, f.slides[1], {kind = .Rectangle, rect = {100, 200, 3_000_000, 1_500_000},
		fill = deck.color_from_rgba({20, 40, 90, 255}), outline = deck.color_from_rgba({0, 0, 0, 255})}, PERSON)
	a, _ := deck.add_comment(d, {kind = .Text, object = f.first, start = 10, end = 17}, "Which?\nAll of them?", ANN, NOW, PERSON)
	deck.reply_comment(d, a, "Q3 \"only\" ✓", {id = "bo_2", name = "Bø"}, NOW + 5, PEER)
	deck.resolve_comment(d, a, BO, NOW + 9, PEER)
	b, _ := deck.add_comment(d, {kind = .Object, object = shape}, "Gone soon", ANN, NOW, PERSON)
	gone, _ := deck.add_comment(d, {kind = .Slide, slide = f.slides[0]}, "Deleted", ANN, NOW, PERSON)
	deck.delete_comment_thread(d, gone, PERSON)
	_, sh, _ := deck.find_shape(d, shape)
	deck.delete_shape(d, {id = shape, base_revision = sh.revision}, PERSON)

	data, err := deck.save(d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)

	e: deck.Deck
	testing.expect_value(t, deck.load(&e, data), deck.Codec_Error.None)
	defer deck.destroy(&e)
	testing.expect_value(t, len(deck.comment_threads(&e)), 2)
	ta := deck.comment_thread(&e, a)
	testing.expect(t, ta != nil)
	testing.expect_value(t, ta.anchor, deck.comment_thread(d, a).anchor)
	testing.expect_value(t, len(ta.messages), 2)
	testing.expect_value(t, ta.messages[0].text, "Which?\nAll of them?")
	testing.expect_value(t, ta.messages[1].text, "Q3 \"only\" ✓")
	testing.expect_value(t, ta.messages[1].author.name, "Bø")
	testing.expect_value(t, ta.messages[1].created, NOW + 5)
	testing.expect(t, ta.resolved)
	testing.expect_value(t, ta.resolved_by, BO)
	testing.expect_value(t, ta.resolved_at, NOW + 9)
	testing.expect(t, deck.comment_attached(&e, ta))
	// The thread on the deleted shape is saved as an orphan and stays one.
	tb := deck.comment_thread(&e, b)
	testing.expect(t, tb.orphaned && !deck.comment_attached(&e, tb))
	// IDs carry on where they left off.
	next, _ := deck.add_comment(&e, {kind = .Slide, slide = f.slides[0]}, "New", ANN, NOW, PERSON)
	testing.expect(t, next > gone)
	// Ranges keep following the text after reopening.
	set_text(t, &e, f.first, "Our Quarterly results")
	testing.expect_value(t, range_of(&e, a), [2]int{14, 21})

	// Saving again writes the same bytes as the first save, orphan included.
	deck.delete_comment_thread(&e, next, PERSON)
	set_text(t, &e, f.first, "Quarterly results")
	again, aerr := deck.save(&e)
	testing.expect_value(t, aerr, deck.Codec_Error.None)
	defer delete(again)
	testing.expect_value(t, len(again), len(data))
}

@(test)
comments_absent_from_older_files_and_bounded :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	// A deck with no comments writes no comment section.
	plain, err := deck.save(d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(plain)
	testing.expect(t, !strings.contains(string(plain), "cmnt"))

	deck.add_comment(d, {kind = .Slide, slide = f.slides[0]}, "Hello", ANN, NOW, PERSON)
	with, _ := deck.save(d)
	defer delete(with)
	testing.expect(t, strings.contains(string(with), "cmnt"))

	// Opening a file without comments over a deck with some clears them.
	testing.expect_value(t, deck.load(d, plain), deck.Codec_Error.None)
	testing.expect_value(t, len(deck.comment_threads(d)), 0)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.Nothing_To_Undo)

	// A damaged comment section is refused like any other damage.
	at := strings.index(string(with), "cmnt")
	bad := make([]u8, len(with))
	defer delete(bad)
	copy(bad, with)
	bad[at + 8] = 0 // next_id = 0
	bad[at + 9] = 0
	deck.put_u32(bad, len(bad) - 4, hash.crc32(bad[:len(bad) - 4]))
	e: deck.Deck
	testing.expect_value(t, deck.load(&e, bad), deck.Codec_Error.Corrupt)
	testing.expect_value(t, len(deck.comment_threads(d)), 0)
}
