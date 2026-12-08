package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
test_set_slide_hidden_undo_redo_and_save :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	alice := deck.Actor{author = 1, origin = .Human}
	bob := deck.Actor{author = 2, origin = .Agent}
	_, add_err := deck.add_slide(&d, "Wrap", alice)
	testing.expect_value(t, add_err, deck.Error.None)
	deck.clear_history(&d)
	order, count := deck.slide_order(&d)
	testing.expect_value(t, count, 3)

	// Default is visible.
	hidden, herr := deck.slide_hidden(&d, order[1])
	testing.expect_value(t, herr, deck.Error.None)
	testing.expect(t, !hidden)

	// Unknown slide rejected.
	_, uerr := deck.slide_hidden(&d, deck.Slide_Id(999999))
	testing.expect_value(t, uerr, deck.Error.Unknown_Slide)
	bad := deck.set_slide_hidden(&d, deck.Slide_Id(999999), true, alice)
	testing.expect_value(t, bad.err, deck.Error.Unknown_Slide)

	// No-op when already visible: no revision advance, no history entry.
	rev0 := d.revision
	noop := deck.set_slide_hidden(&d, order[1], false, alice)
	testing.expect_value(t, noop.err, deck.Error.None)
	testing.expect(t, !noop.changed)
	testing.expect_value(t, d.revision, rev0)
	testing.expect_value(t, deck.history_len(&d), 0)

	// Hide slide 2 in one undo step, observing the event.
	events: [dynamic]deck.Event
	defer delete(events)
	obs :: proc(data: rawptr, ev: deck.Event) {
		append((^[dynamic]deck.Event)(data), ev)
	}
	testing.expect(t, deck.add_observer(&d, obs, &events))

	res := deck.set_slide_hidden(&d, order[1], true, alice)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, d.revision, rev0 + 1)
	testing.expect_value(t, deck.history_len(&d), 1)
	testing.expect_value(t, len(events), 1)
	testing.expect_value(t, events[0].kind, deck.Change_Kind.Commit)
	testing.expect_value(t, events[0].slide, order[1])
	testing.expect_value(t, events[0].actor, alice)

	hidden, _ = deck.slide_hidden(&d, order[1])
	testing.expect(t, hidden)

	// No-op when already hidden.
	noop2 := deck.set_slide_hidden(&d, order[1], true, alice)
	testing.expect_value(t, noop2.err, deck.Error.None)
	testing.expect(t, !noop2.changed)
	testing.expect_value(t, deck.history_len(&d), 1)

	// Undo restores visible; redo restores hidden.
	u := deck.undo(&d, alice)
	testing.expect_value(t, u.err, deck.Error.None)
	testing.expect_value(t, u.object, dagda.Object_Id(order[1]))
	hidden, _ = deck.slide_hidden(&d, order[1])
	testing.expect(t, !hidden)
	testing.expect_value(t, deck.redo_depth(&d, alice.author), 1)

	r := deck.redo(&d, alice)
	testing.expect_value(t, r.err, deck.Error.None)
	testing.expect_value(t, r.object, dagda.Object_Id(order[1]))
	hidden, _ = deck.slide_hidden(&d, order[1])
	testing.expect(t, hidden)

	// Save & reload preserves hidden flag (and reparses).
	saved, serr := deck.save(&d)
	if !testing.expect_value(t, serr, deck.Codec_Error.None) {
		return
	}
	defer delete(saved)
	reopened: deck.Deck
	if !testing.expect_value(t, deck.load(&reopened, saved), deck.Codec_Error.None) {
		return
	}
	defer deck.destroy(&reopened)
	rorder, rcount := deck.slide_order(&reopened)
	testing.expect_value(t, rcount, 3)
	h0, _ := deck.slide_hidden(&reopened, rorder[0])
	h1, _ := deck.slide_hidden(&reopened, rorder[1])
	h2, _ := deck.slide_hidden(&reopened, rorder[2])
	testing.expect(t, !h0 && h1 && !h2)

	// Conflict check: Bob unhides slide 2 -> Alice cannot undo her earlier hide.
	bob_res := deck.set_slide_hidden(&d, order[1], false, bob)
	testing.expect_value(t, bob_res.err, deck.Error.None)
	testing.expect(t, bob_res.changed)

	conflict := deck.undo(&d, alice)
	testing.expect_value(t, conflict.err, deck.Error.Undo_Conflict)

	// Once Bob undoes his unhide, Alice can undo her hide again.
	testing.expect_value(t, deck.undo(&d, bob).err, deck.Error.None)
	hidden, _ = deck.slide_hidden(&d, order[1])
	testing.expect(t, hidden)
	testing.expect_value(t, deck.undo(&d, alice).err, deck.Error.None)
	hidden, _ = deck.slide_hidden(&d, order[1])
	testing.expect(t, !hidden)
}

@(test)
test_slide_hidden_interactions_with_duplicate_delete_and_insert_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	alice := deck.Actor{author = 1, origin = .Human}
	bob := deck.Actor{author = 2, origin = .Human}

	// Add slide 3, then Bob hides it: Alice's undo of Add_Slide must conflict
	// because Slide_State covers hidden.
	added, aerr := deck.add_slide(&d, "Three", alice)
	if !testing.expect_value(t, aerr, deck.Error.None) { return }
	testing.expect(t, deck.set_slide_hidden(&d, added.slide, true, bob).changed)
	testing.expect_value(t, deck.undo(&d, alice).err, deck.Error.Undo_Conflict)

	// Duplicate a hidden slide: copy inherits hidden == true.
	dup, derr := deck.duplicate_slide(&d, added.slide, alice)
	if !testing.expect_value(t, derr, deck.Error.None) { return }
	dup_hidden, _ := deck.slide_hidden(&d, dup.slide)
	testing.expect(t, dup_hidden)

	// Delete a hidden slide, then undo delete: restored slide stays hidden.
	testing.expect_value(t, deck.delete_slide(&d, dup.slide, alice), deck.Error.None)
	u := deck.undo(&d, alice)
	testing.expect_value(t, u.err, deck.Error.None)
	testing.expect_value(t, u.restored_slide, dup.slide)
	restored_hidden, _ := deck.slide_hidden(&d, dup.slide)
	testing.expect(t, restored_hidden)

	// Copy/paste slide preserves hidden flag in one undo step.
	clip, cerr := deck.copy_slide(&d, dup.slide)
	if !testing.expect_value(t, cerr, deck.Codec_Error.None) { return }
	defer delete(clip)
	pasted, perr := deck.paste_slide(&d, dup.slide, clip, alice)
	if !testing.expect_value(t, perr, deck.Error.None) { return }
	pasted_hidden, _ := deck.slide_hidden(&d, pasted.slide)
	testing.expect(t, pasted_hidden)
}
