package deck_test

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
thread_count_on :: proc(d: ^deck.Deck, slide: deck.Slide_Id) -> int {
	return deck.comments_on_slide(d, slide, nil)
}

@(private = "file")
range_of :: proc(d: ^deck.Deck, id: deck.Comment_Id) -> [2]int {
	th := deck.comment_thread(d, id)
	return {th.anchor.start, th.anchor.end}
}

@(test)
comments_on_slide_object_and_text :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]

	a, err := deck.add_comment(d, {kind = .Slide, slide = slide}, "Whole slide", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, a, deck.Comment_Id(1))
	// The slide is found from the object.
	b, berr := deck.add_comment(d, {kind = .Object, object = f.first}, "On the title", BO, NOW + 1, PEER)
	testing.expect_value(t, berr, deck.Error.None)
	testing.expect_value(t, deck.comment_thread(d, b).anchor.slide, slide)
	// "Quarterly results": "results" is bytes 10..17.
	c, cerr := deck.add_comment(d, {kind = .Text, object = f.first, start = 10, end = 17}, "Which ones?", ANN, NOW + 2, PERSON)
	testing.expect_value(t, cerr, deck.Error.None)
	testing.expect(t, a < b && b < c)

	ids: [8]deck.Comment_Id
	testing.expect_value(t, deck.comments_on_slide(d, slide, ids[:]), 3)
	testing.expect_value(t, ids[0], a)
	testing.expect_value(t, ids[2], c)
	testing.expect_value(t, thread_count_on(d, f.slides[1]), 0)
	testing.expect_value(t, deck.comments_on_object(d, f.first, ids[:]), 2)
	testing.expect_value(t, deck.open_comment_count(d), 3)

	th := deck.comment_thread(d, c)
	testing.expect_value(t, len(th.messages), 1)
	testing.expect_value(t, th.messages[0].text, "Which ones?")
	testing.expect_value(t, th.messages[0].author.id, "ann")
	testing.expect_value(t, th.messages[0].author.name, "Ann Lee")
	testing.expect_value(t, th.messages[0].created, NOW + 2)
	testing.expect(t, deck.comment_attached(d, th))

	b_json := strings.builder_make()
	defer strings.builder_destroy(&b_json)
	deck.write_comment_thread_json(&b_json, d, th)
	testing.expect_value(t, strings.to_string(b_json),
		`{"id":"5","anchor":{"kind":"text","slide":"1","object":"2","ranges":[["10","17"]]},"messages":[{"id":"6","author":"ann","author_name":"Ann Lee","created":"1765000000002","text":"Which ones?"}],"resolved":false,"attached":true}`)
}

@(test)
comments_refuse_bad_input :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	rev := d.revision
	_, err := deck.add_comment(d, {kind = .Slide, slide = slide}, "", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Empty_Comment)
	_, err = deck.add_comment(d, {kind = .Slide, slide = slide}, "a\r\nb", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Invalid_Text)
	long := strings.repeat("x", deck.MAX_COMMENT_TEXT_LEN + 1)
	defer delete(long)
	_, err = deck.add_comment(d, {kind = .Slide, slide = slide}, long, ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Comment_Too_Long)
	_, err = deck.add_comment(d, {kind = .Slide, slide = slide}, "Hi", {id = "", name = "Nobody"}, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Invalid_Author)
	_, err = deck.add_comment(d, {kind = .Slide, slide = slide}, "Hi", {id = "a b", name = "Spaced"}, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Invalid_Author)
	_, err = deck.add_comment(d, {kind = .Slide, slide = 999}, "Hi", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Unknown_Slide)
	_, err = deck.add_comment(d, {kind = .Object, object = 12345}, "Hi", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Unknown_Object)
	// An object on another slide is not on this one.
	_, err = deck.add_comment(d, {kind = .Object, slide = f.slides[1], object = f.first}, "Hi", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Unknown_Object)
	// A range must be non-empty and inside the text.
	_, err = deck.add_comment(d, {kind = .Text, object = f.first, start = 3, end = 3}, "Hi", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Invalid_Position)
	_, err = deck.add_comment(d, {kind = .Text, object = f.first, start = 0, end = 99}, "Hi", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Invalid_Position)
	set_text(t, d, f.first, "Café")
	_, err = deck.add_comment(d, {kind = .Text, object = f.first, start = 0, end = 4}, "Hi", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Invalid_Position) // inside é
	testing.expect_value(t, len(deck.comment_threads(d)), 0)
	testing.expect_value(t, d.revision, rev + 1) // only the text edit
	_, err = deck.reply_comment(d, 77, "x", ANN, NOW, PERSON)
	testing.expect_value(t, err, deck.Error.Unknown_Comment)
	testing.expect_value(t, deck.resolve_comment(d, 77, ANN, NOW, PERSON), deck.Error.Unknown_Comment)
}

@(test)
comments_reply_edit_delete_resolve :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	th_id, _ := deck.add_comment(d, {kind = .Slide, slide = slide}, "Shorter?", ANN, NOW, PERSON)
	root := deck.comment_thread(d, th_id).messages[0].id
	r1, err := deck.reply_comment(d, th_id, "Agreed", BO, NOW + 10, PEER)
	testing.expect_value(t, err, deck.Error.None)
	r2, _ := deck.reply_comment(d, th_id, "Done", ANN, NOW + 20, PERSON)
	th := deck.comment_thread(d, th_id)
	testing.expect_value(t, len(th.messages), 3)
	testing.expect_value(t, th.messages[1].id, r1)
	testing.expect_value(t, th.messages[2].author.id, "ann")

	// Only the author edits or deletes a message.
	testing.expect_value(t, deck.edit_comment(d, th_id, r1, "Nope", ANN, NOW, PERSON), deck.Error.Not_Comment_Author)
	testing.expect_value(t, deck.delete_comment(d, th_id, r1, ANN, PERSON), deck.Error.Not_Comment_Author)
	testing.expect_value(t, deck.edit_comment(d, th_id, r1, "Agreed, mostly", BO, NOW + 30, PEER), deck.Error.None)
	th = deck.comment_thread(d, th_id)
	testing.expect_value(t, th.messages[1].text, "Agreed, mostly")
	testing.expect_value(t, th.messages[1].edited, NOW + 30)
	testing.expect_value(t, th.messages[1].created, NOW + 10)
	// The same text again is no change.
	hist := deck.history_len(d)
	testing.expect_value(t, deck.edit_comment(d, th_id, r1, "Agreed, mostly", BO, NOW + 40, PEER), deck.Error.None)
	testing.expect_value(t, deck.history_len(d), hist)

	testing.expect_value(t, deck.resolve_comment(d, th_id, BO, NOW + 50, PEER), deck.Error.None)
	th = deck.comment_thread(d, th_id)
	testing.expect(t, th.resolved)
	testing.expect_value(t, th.resolved_by.id, "bo_2")
	testing.expect_value(t, th.resolved_by.name, "Bo")
	testing.expect_value(t, th.resolved_at, NOW + 50)
	testing.expect_value(t, deck.open_comment_count(d, slide), 0)
	testing.expect_value(t, deck.resolve_comment(d, th_id, ANN, NOW + 60, PERSON), deck.Error.None)
	testing.expect_value(t, deck.comment_thread(d, th_id).resolved_by.id, "bo_2") // already resolved
	testing.expect_value(t, deck.reopen_comment(d, th_id, PERSON), deck.Error.None)
	th = deck.comment_thread(d, th_id)
	testing.expect(t, !th.resolved)
	testing.expect_value(t, th.resolved_by.id, "")

	testing.expect_value(t, deck.delete_comment(d, th_id, r2, ANN, PERSON), deck.Error.None)
	testing.expect_value(t, len(deck.comment_thread(d, th_id).messages), 2)
	testing.expect_value(t, deck.delete_comment(d, th_id, r2, ANN, PERSON), deck.Error.Unknown_Comment)
	// The root goes; the reply stays.
	testing.expect_value(t, deck.delete_comment(d, th_id, root, ANN, PERSON), deck.Error.None)
	testing.expect_value(t, len(deck.comment_thread(d, th_id).messages), 1)
	// The last message takes the thread with it.
	testing.expect_value(t, deck.delete_comment(d, th_id, r1, BO, PEER), deck.Error.None)
	testing.expect(t, deck.comment_thread(d, th_id) == nil)

	// A whole thread can be deleted at once.
	other, _ := deck.add_comment(d, {kind = .Slide, slide = slide}, "Again", ANN, NOW, PERSON)
	deck.reply_comment(d, other, "Yes", BO, NOW, PEER)
	testing.expect_value(t, deck.delete_comment_thread(d, other, PERSON), deck.Error.None)
	testing.expect_value(t, len(deck.comment_threads(d)), 0)
	// IDs are never handed out twice.
	again, _ := deck.add_comment(d, {kind = .Slide, slide = slide}, "Third", ANN, NOW, PERSON)
	testing.expect(t, again > other)
}

@(test)
comments_undo_redo_per_author :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	th_id, _ := deck.add_comment(d, {kind = .Slide, slide = slide}, "First", ANN, NOW, PERSON)
	reply, _ := deck.reply_comment(d, th_id, "Reply", BO, NOW, PEER)
	info, _ := deck.history_at(d, deck.history_len(d) - 1)
	testing.expect_value(t, info.kind, deck.Change_Kind.Comment)
	testing.expect_value(t, info.actor, PEER)

	// Undoing the add would throw away the peer's reply.
	rev := d.revision
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, d.revision, rev)
	testing.expect_value(t, deck.undo(d, PEER).err, deck.Error.None)
	testing.expect_value(t, len(deck.comment_thread(d, th_id).messages), 1)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.comment_thread(d, th_id) == nil)
	testing.expect_value(t, f.events.count > 0, true)

	// Redo brings back the same IDs.
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.redo(d, PEER).err, deck.Error.None)
	th := deck.comment_thread(d, th_id)
	testing.expect_value(t, len(th.messages), 2)
	testing.expect_value(t, th.messages[1].id, reply)
	testing.expect_value(t, th.messages[1].text, "Reply")

	// Edit, resolve, reopen and delete each undo as one step.
	deck.edit_comment(d, th_id, th.messages[0].id, "First, edited", ANN, NOW + 1, PERSON)
	deck.resolve_comment(d, th_id, ANN, NOW + 2, PERSON)
	testing.expect_value(t, deck.delete_comment_thread(d, th_id, PERSON), deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	th = deck.comment_thread(d, th_id)
	testing.expect(t, th != nil && th.resolved)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	th = deck.comment_thread(d, th_id)
	testing.expect(t, !th.resolved)
	testing.expect_value(t, th.messages[0].text, "First, edited")
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	th = deck.comment_thread(d, th_id)
	testing.expect_value(t, th.messages[0].text, "First")
	testing.expect_value(t, th.messages[0].edited, i64(0))
	// A new change drops the author's redo.
	deck.reply_comment(d, th_id, "New", ANN, NOW, PERSON)
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.Nothing_To_Redo)

	// A peer's resolve blocks undoing a reply under it only while it stands.
	deck.resolve_comment(d, th_id, BO, NOW, PEER)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(deck.comment_thread(d, th_id).messages), 2)
}

@(test)
comment_ranges_follow_text_edits :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	set_text(t, d, f.first, "The quick fox")
	id, _ := deck.add_comment(d, {kind = .Text, object = f.first, start = 4, end = 9}, "Faster?", ANN, NOW, PERSON) // "quick"

	set_text(t, d, f.first, "Oh, the quick fox") // before: shifts
	testing.expect_value(t, range_of(d, id), [2]int{8, 13})
	set_text(t, d, f.first, "Oh, the quick brown fox") // after the end edge: stays
	testing.expect_value(t, range_of(d, id), [2]int{8, 13})
	set_text(t, d, f.first, "Oh, the very quick brown fox") // at the start edge: does not join
	testing.expect_value(t, range_of(d, id), [2]int{13, 18})
	set_text(t, d, f.first, "Oh, the very quiiick brown fox") // inside: joins
	testing.expect_value(t, range_of(d, id), [2]int{13, 20})
	set_text(t, d, f.first, "Oh, the very qk brown fox") // part deleted: shrinks
	testing.expect_value(t, range_of(d, id), [2]int{13, 15})
	set_text(t, d, f.first, "Oh, the very brown fox") // all deleted: collapses, thread stays
	testing.expect_value(t, range_of(d, id), [2]int{13, 13})
	testing.expect(t, deck.comment_attached(d, deck.comment_thread(d, id)))

	// Undo puts the text back, and the range with it.
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, range_of(d, id), [2]int{13, 15})
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, range_of(d, id), [2]int{13, 20})
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, range_of(d, id), [2]int{13, 15})

	// Replacing the whole text through the range keeps nothing of it.
	set_text(t, d, f.first, "Something else entirely", PEER)
	r := range_of(d, id)
	testing.expect_value(t, r[0], r[1])
}

@(test)
comment_ranges_in_shape_and_box_text :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	shape, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {100, 200, 3_000_000, 1_500_000},
		fill = deck.color_from_rgba({20, 40, 90, 255}), outline = deck.color_from_rgba({0, 0, 0, 255})}, PERSON)
	set_text(t, d, shape, "Plan A")
	id, err := deck.add_comment(d, {kind = .Text, object = shape, start = 5, end = 6}, "Why A?", BO, NOW, PEER)
	testing.expect_value(t, err, deck.Error.None)
	set_text(t, d, shape, "Our Plan A")
	testing.expect_value(t, range_of(d, id), [2]int{9, 10})

	box, berr := deck.insert_text_box(d, slide, {1_000_000, 1_000_000, 2_000_000, 500_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	set_text(t, d, box, "Caption")
	bid, _ := deck.add_comment(d, {kind = .Text, object = box, start = 0, end = 7}, "Shorter", ANN, NOW, PERSON)
	set_text(t, d, box, "A Caption")
	testing.expect_value(t, range_of(d, bid), [2]int{2, 9})
	testing.expect_value(t, deck.comments_on_object(d, box, nil), 1)
}

@(test)
comments_detach_with_their_object_and_slide :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[1]
	shape, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {100, 200, 3_000_000, 1_500_000},
		fill = deck.color_from_rgba({20, 40, 90, 255}), outline = deck.color_from_rgba({0, 0, 0, 255})}, PERSON)
	on_shape, _ := deck.add_comment(d, {kind = .Object, object = shape}, "Bigger", ANN, NOW, PERSON)
	on_slide, _ := deck.add_comment(d, {kind = .Slide, slide = slide}, "Cut this slide?", BO, NOW, PEER)

	_, sh, _ := deck.find_shape(d, shape)
	testing.expect_value(t, deck.delete_shape(d, {id = shape, base_revision = sh.revision}, PERSON).err, deck.Error.None)
	testing.expect(t, !deck.comment_attached(d, deck.comment_thread(d, on_shape)))
	ids: [4]deck.Comment_Id
	testing.expect_value(t, deck.comments_on_slide(d, slide, ids[:]), 1)
	testing.expect_value(t, ids[0], on_slide)
	testing.expect_value(t, deck.detached_comments(d, ids[:]), 1)
	testing.expect_value(t, ids[0], on_shape)
	// The thread itself still takes replies and resolves.
	_, rerr := deck.reply_comment(d, on_shape, "It was deleted", BO, NOW, PEER)
	testing.expect_value(t, rerr, deck.Error.None)
	deck.undo(d, PEER)
	// Undoing the delete attaches it again.
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.comment_attached(d, deck.comment_thread(d, on_shape)))

	testing.expect_value(t, deck.delete_slide(d, slide, PERSON), deck.Error.None)
	testing.expect_value(t, deck.detached_comments(d, ids[:]), 2)
	testing.expect_value(t, deck.open_comment_count(d), 0)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.comments_on_slide(d, slide, nil), 2)
}

@(test)
comments_are_not_copied_with_slides_or_objects :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	deck.add_comment(d, {kind = .Slide, slide = slide}, "On the slide", ANN, NOW, PERSON)
	deck.add_comment(d, {kind = .Text, object = f.first, start = 0, end = 9}, "On the title", ANN, NOW, PERSON)
	copy, err := deck.duplicate_slide(d, slide, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.comments_on_slide(d, copy.slide, nil), 0)
	testing.expect_value(t, deck.comments_on_slide(d, slide, nil), 2)

	data, cerr := deck.copy_objects(d, slide, {f.first})
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	defer delete(data)
	inserted: [4]dagda.Object_Id
	n, perr := deck.paste_objects(d, f.slides[1], data, PERSON, inserted[:])
	testing.expect_value(t, perr, deck.Error.None)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, deck.comments_on_object(d, inserted[0], nil), 0)
	testing.expect_value(t, len(deck.comment_threads(d)), 2)
}
