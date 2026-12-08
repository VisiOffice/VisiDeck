package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(private = "file")
shape_target :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Action_Target {
	_, sh, _ := deck.find_shape(d, id)
	return {id = id, base_revision = sh.revision}
}

@(test)
shape_text_commits_formats_and_undoes_as_one_shape :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	id, err := deck.insert_shape(d, slide, {kind = .Ellipse, rect = {100, 200, 3_000_000, 1_500_000},
		fill = deck.color_from_rgba({20, 40, 90, 255}), outline = deck.color_from_rgba({0, 0, 0, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	line, _ := deck.insert_shape(d, slide, {kind = .Line, rect = {0, 0, 900, 1}, outline = deck.color_from_rgba({0, 0, 0, 255})}, PERSON)

	// Lines and pictures take no text.
	_, none := deck.text_field_by_id(d, line)
	testing.expect(t, none == nil)
	testing.expect_value(t, deck.commit(d, shape_target(d, line), "x", PERSON).err, deck.Error.Unknown_Object)

	snap, serr := deck.text_snapshot(d, id)
	testing.expect_value(t, serr, deck.Error.None)
	testing.expect_value(t, snap.object.role, deck.ROLE_SHAPE_TEXT)
	testing.expect_value(t, snap.text, "")
	res := deck.commit(d, deck.target_of(snap), "Hello world", PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	_, sh, _ := deck.find_shape(d, id)
	testing.expect(t, sh.has_text)
	testing.expect_value(t, string(sh.text.text), "Hello world")
	testing.expect_value(t, sh.revision, res.revision)
	// A stale target is refused.
	testing.expect_value(t, deck.commit(d, deck.target_of(snap), "Other", PERSON).err, deck.Error.Stale_Revision)

	// Formatting through the ordinary text procedures.
	bold := deck.Format_Edit{start = 0, end = 5, bit = deck.BOLD, enabled = true}
	testing.expect(t, deck.edit_format(d, shape_target(d, id), bold, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, deck.range_state(sh.text.format, 0, 5, deck.BOLD), dagda.Toggle_State.On)
	left := deck.Format_Edit{start = 0, end = 0, align = .Left}
	testing.expect(t, deck.edit_format(d, shape_target(d, id), left, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, deck.shape_paragraph_align(sh.text.format, 0), dagda.Label_H_Align.Left)
	centre := deck.Format_Edit{start = 0, end = 0, align = .Center}
	testing.expect(t, deck.edit_format(d, shape_target(d, id), centre, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, deck.shape_paragraph_align(sh.text.format, 0), dagda.Label_H_Align.Center)

	testing.expect(t, deck.set_shape_text_valign(d, shape_target(d, id), .Bottom, PERSON).changed)
	testing.expect(t, deck.set_shape_text_size(d, shape_target(d, id), 24, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, sh.text.body_props.valign, deck.Text_V_Align.Bottom)
	testing.expect_value(t, deck.shape_text_points(sh), u16(24))

	// Moving the shape keeps its text; undo walks back one step per action.
	testing.expect(t, deck.set_box_rect(d, shape_target(d, id), {500, 600, 3_000_000, 1_500_000}, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, string(sh.text.text), "Hello world")
	depth := deck.history_len(d)
	for _ in 0 ..< 7 {
		testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	}
	testing.expect_value(t, deck.history_len(d), depth - 7)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect(t, !sh.has_text)
	testing.expect_value(t, len(sh.text.text), 0)
	for _ in 0 ..< 7 {
		testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	}
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, string(sh.text.text), "Hello world")
	testing.expect_value(t, sh.rect.x, i32(500))

	// Clearing all of it drops the text record.
	testing.expect(t, deck.commit(d, shape_target(d, id), "", PERSON).changed)
	testing.expect(t, deck.set_shape_text_valign(d, shape_target(d, id), .Middle, PERSON).changed)
	testing.expect(t, deck.set_shape_text_size(d, shape_target(d, id), 18, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, len(sh.text.format.runs), 0)
}

@(test)
shape_text_saves_finds_replaces_and_deletes_with_its_shape :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	id, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {100, 200, 3_000_000, 1_500_000},
		fill = deck.color_from_rgba({250, 250, 240, 255}), outline = deck.color_from_rgba({0, 0, 0, 255})}, PERSON)
	testing.expect(t, deck.commit(d, shape_target(d, id), "Plan A\nplan B", PERSON).changed)

	matches: [dynamic]deck.Find_Match
	defer delete(matches)
	testing.expect_value(t, deck.find_matches(d, "plan", {}, &matches), 2)
	testing.expect_value(t, matches[0].field, id)
	replaced, res := deck.replace_all(d, "plan", "Goal", {}, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, replaced, 2)
	_, sh, _ := deck.find_shape(d, id)
	testing.expect_value(t, string(sh.text.text), "Goal A\nGoal B")
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, string(sh.text.text), "Plan A\nplan B")
	testing.expect_value(t, deck.find_matches(d, "plan", {match_case = true}, &matches), 1)
	testing.expect(t, deck.replace_match(d, matches[0], "step", PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, string(sh.text.text), "Plan A\nstep B")

	// The text colour contrasts with a light fill; text round-trips.
	s := deck.slide_by_id(d, slide)
	ink := deck.shape_text_color(d, s, sh)
	testing.expect(t, int(ink.r) + int(ink.g) + int(ink.b) < 3 * 128)
	data, save_err := deck.save(d)
	defer delete(data)
	testing.expect_value(t, save_err, deck.Codec_Error.None)
	reopened: deck.Deck
	defer deck.destroy(&reopened)
	testing.expect_value(t, deck.load(&reopened, data), deck.Codec_Error.None)
	_, back, _ := deck.find_shape(&reopened, id)
	testing.expect(t, back != nil && back.has_text)
	testing.expect_value(t, string(back.text.text), "Plan A\nstep B")

	// Deleting the shape takes its text; undo brings both back.
	testing.expect(t, deck.delete_shape(d, shape_target(d, id), PERSON).changed)
	// The second slide's title, "Next steps", also matches.
	testing.expect_value(t, deck.find_matches(d, "step", {}, &matches), 1)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.find_matches(d, "step", {}, &matches), 2)

	// Grouped formatting reaches shape text.
	ids := []dagda.Object_Id{id}
	testing.expect(t, deck.group_format(d, slide, ids, {bit = deck.ITALIC, enabled = true}, PERSON).changed)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, deck.range_state(sh.text.format, 0, len(sh.text.text), deck.ITALIC), dagda.Toggle_State.On)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, deck.range_state(sh.text.format, 0, len(sh.text.text), deck.ITALIC), dagda.Toggle_State.Off)

	// A dark fill gets light text; an explicit colour wins.
	dark := sh^
	dark.fill = deck.color_from_rgba({10, 10, 30, 255})
	light_ink := deck.shape_text_color(d, s, &dark)
	testing.expect(t, int(light_ink.r) + int(light_ink.g) + int(light_ink.b) > 3 * 128)
	transparent := sh^
	transparent.fill = deck.color_transparent()
	dark_ink := deck.shape_text_color(d, s, &transparent)
	testing.expect(t, int(dark_ink.r) + int(dark_ink.g) + int(dark_ink.b) < 3 * 128)
}
