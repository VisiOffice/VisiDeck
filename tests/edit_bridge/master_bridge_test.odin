package edit_bridge_test

import "core:fmt"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

@(private = "file")
master_target :: proc(d: ^deck.Deck, id: u64) -> dagda.Action_Target {
	return {id = dagda.Object_Id(id), base_revision = deck.master_object_revision(d, id) or_else 0}
}

@(private = "file")
advertises :: proc(edits: []dagda.Advertised_Edit, id: u64, name: string) -> bool {
	for e in edits { if u64(e.object_id) == id && e.edit == name { return true } }
	return false
}

// An agent edits the Slide Master through the advertised master edits:
// layouts, placeholders, art, text styles and themes, each one undo step,
// with stale and bad arguments refused and nothing changed.
@(test)
test_bridge_master_edits :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	m := u64(d.masters[0].id)
	first := u64(d.masters[0].layouts[0].id)

	edits := bridge.master_edits(&b, 0)
	testing.expect(t, advertises(edits, m, bridge.EDIT_ADD_LAYOUT))
	testing.expect(t, advertises(edits, m, bridge.EDIT_SET_TEXT_STYLE))
	testing.expect(t, advertises(edits, first, bridge.EDIT_DELETE_LAYOUT))
	testing.expect(t, !advertises(edits, m, bridge.EDIT_DELETE_LAYOUT))
	testing.expect(t, len(edits) <= bridge.MASTER_VIEW_EDITS)
	// The slide table does not carry master edits: they are a mode's.
	testing.expect(t, !advertises(bridge.advertised_edits(&b), m, bridge.EDIT_ADD_LAYOUT))

	// Add a layout.
	out := bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_ADD_LAYOUT, dagda.argument_text("Photo"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	last := &d.masters[0].layouts[len(d.masters[0].layouts) - 1]
	testing.expect_value(t, deck.name_string(&last.name), "Photo")
	photo := u64(last.id)
	testing.expect_value(t, out.current_revision, d.masters[0].revision)

	// A stale target changes nothing.
	stale := bridge.commit_master_edit(&b, 0, 0, {id = dagda.Object_Id(m), base_revision = out.current_revision - 1}, bridge.EDIT_ADD_LAYOUT, dagda.argument_text("x"), AGENT)
	testing.expect(t, stale.result != .Applied)
	steps := deck.history_len(&d)

	// Bad arguments are refused.
	for bad in ([?]string{"", "wizard", "picture 1 2 3", "title 0 0 0 10"}) {
		o := bridge.commit_master_edit(&b, 0, photo, master_target(&d, photo), bridge.EDIT_INSERT_PLACEHOLDER, dagda.argument_text(bad), AGENT)
		testing.expect(t, o.result != .Applied, bad)
	}
	for bad in ([?]string{"", "size=abc", "level=0;size=20", "color=#12", "bucket=x;size=20", "nonsense"}) {
		o := bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_SET_TEXT_STYLE, dagda.argument_text(bad), AGENT)
		testing.expect(t, o.result != .Applied, bad)
	}
	testing.expect_value(t, deck.history_len(&d), steps)

	// A picture placeholder on the new layout.
	out = bridge.commit_master_edit(&b, 0, photo, master_target(&d, photo), bridge.EDIT_INSERT_PLACEHOLDER, dagda.argument_text("picture 1000000 1000000 4000000 3000000"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	_, l := deck.find_layout(&d, deck.Layout_Id(photo))
	ph := l.placeholders[len(l.placeholders) - 1]
	testing.expect_value(t, ph.kind, deck.Placeholder_Type.Picture)
	testing.expect_value(t, ph.rect, deck.Box_Rect{1000000, 1000000, 4000000, 3000000})

	// Its edits are advertised once the layout is the one being edited.
	testing.expect(t, advertises(bridge.master_edits(&b, 0, photo), u64(ph.id), bridge.EDIT_SET_RECT))
	testing.expect(t, !advertises(bridge.master_edits(&b, 0, 0), u64(ph.id), bridge.EDIT_SET_RECT))
	out = bridge.commit_master_edit(&b, 0, photo, master_target(&d, u64(ph.id)), bridge.EDIT_SET_RECT, dagda.argument_rect({0, 0, 2000000, 2000000}), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)

	// The master title's font and colour.
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_SET_TEXT_STYLE, dagda.argument_text("bucket=title; level=all; font=DejaVu Serif; size=40; color=#C81E1E; bold=true"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	order, _ := deck.slide_order(&d)
	for sid in order[:2] {
		rc := deck.resolve_character(&d, deck.slide_by_id(&d, sid), 0, {}, is_placeholder = true, ph_kind = .Title)
		testing.expect_value(t, rc.family, "DejaVu Serif")
		testing.expect_value(t, rc.size, u16(4000))
		testing.expect_value(t, rc.color, dagda.Color{0xC8, 0x1E, 0x1E, 255})
		testing.expect(t, rc.bold)
	}
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_SET_TEXT_STYLE, dagda.argument_text("bucket=title; level=all; strikethrough=true"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.resolve_character(&d, deck.slide_by_id(&d, order[0]), 0, {}, is_placeholder = true, ph_kind = .Title).strikethrough)

	// Art: a text box with text, then a rectangle that gets text and a fill.
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_INSERT_ART, dagda.argument_text("text_box 0 6000000 3000000 400000 Company name"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	box := &d.masters[0].art[len(d.masters[0].art) - 1]
	testing.expect_value(t, string(box.box.field.text), "Company name")
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_INSERT_ART, dagda.argument_text("rectangle 0 0 1000000 500000"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	rect_id := deck.art_object_id(&d.masters[0].art[len(d.masters[0].art) - 1])
	edits = bridge.master_edits(&b, 0, m)
	testing.expect(t, advertises(edits, u64(rect_id), bridge.EDIT_SET_TEXT))
	out = bridge.commit_master_edit(&b, 0, m, master_target(&d, u64(rect_id)), bridge.EDIT_SET_TEXT, dagda.argument_text("Draft"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	out = bridge.commit_master_edit(&b, 0, m, master_target(&d, u64(rect_id)), bridge.EDIT_SET_FILL, dagda.argument_text("scheme accent3"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)

	// Theme, rename, move, duplicate and delete layout.
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, m), bridge.EDIT_APPLY_THEME, dagda.argument_text("ocean"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, d.theme, deck.Theme.Ocean)
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, photo), bridge.EDIT_RENAME_LAYOUT, dagda.argument_text("Picture page"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, photo), bridge.EDIT_MOVE_LAYOUT, dagda.argument_text("0"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, u64(d.masters[0].layouts[0].id), photo)
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, photo), bridge.EDIT_DUPLICATE_LAYOUT, dagda.argument_none(), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	used := u64(deck.slide_by_id(&d, order[1]).layout_id)
	out = bridge.commit_master_edit(&b, 0, 0, master_target(&d, used), bridge.EDIT_DELETE_LAYOUT, dagda.argument_text(fmt.tprint(photo)), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, u64(deck.slide_by_id(&d, order[1]).layout_id), photo)

	// Every edit was one step: undo all of them.
	for deck.history_len(&d) > 0 {
		if !testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None) { return }
	}
	testing.expect_value(t, deck.slide_by_id(&d, order[1]).layout_id, deck.Layout_Id(used))
	testing.expect_value(t, d.theme, deck.Theme.Office_Light)
	_, gone := deck.find_layout(&d, deck.Layout_Id(photo))
	testing.expect(t, gone == nil)
	testing.expect_value(t, len(d.masters[0].art), 0)

	// The generic preview and commit route master targets too.
	_, prev := bridge.preview(&b, master_target(&d, m), bridge.EDIT_ADD_LAYOUT, dagda.argument_text("x"))
	testing.expect(t, prev.result != .Applied) // not in the slide table
}
