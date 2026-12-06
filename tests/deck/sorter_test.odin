package deck_test

import "core:slice"
import "core:testing"
import deck "../../deck"

@(test)
sorter_move_history :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	for title in ([2]string{"C","D"}) {
		_, err := deck.add_slide(&d, title, PERSON)
		testing.expect_value(t, err, deck.Error.None)
	}
	a,b,c,z := d.order[0],d.order[1],d.order[2],d.order[3]
	before, _ := deck.find_title(&d,b,deck.ROLE_TITLE)
	testing.expect_value(t, deck.move_slide(&d,b,3,PERSON,undoable=true), deck.Error.None)
	testing.expect(t, slice.equal(d.order[:4], []deck.Slide_Id{a,c,z,b}))
	testing.expect_value(t, deck.history_len(&d),3)
	testing.expect_value(t, deck.move_slide(&d,b,3,PERSON,undoable=true), deck.Error.None)
	testing.expect_value(t, deck.history_len(&d),3)
	after, _ := deck.find_title(&d,b,deck.ROLE_TITLE)
	testing.expect_value(t, after.object.id, before.object.id)
	testing.expect_value(t, after.revision, before.revision)
	testing.expect_value(t, deck.undo(&d,PERSON).err,deck.Error.None)
	testing.expect(t, slice.equal(d.order[:4], []deck.Slide_Id{a,b,c,z}))
	testing.expect_value(t, deck.redo(&d,PERSON).err,deck.Error.None)
	testing.expect(t, slice.equal(d.order[:4], []deck.Slide_Id{a,c,z,b}))
	testing.expect_value(t, deck.move_slide(&d,b,0,PEER,undoable=true), deck.Error.None)
	testing.expect_value(t, deck.undo(&d,PERSON).err,deck.Error.Undo_Conflict)
	testing.expect(t, slice.equal(d.order[:4], []deck.Slide_Id{b,a,c,z}))
	testing.expect_value(t, deck.undo(&d,PEER).err,deck.Error.None)
	testing.expect_value(t, deck.undo(&d,PERSON).err,deck.Error.None)
	testing.expect(t, slice.equal(d.order[:4], []deck.Slide_Id{a,b,c,z}))
}
