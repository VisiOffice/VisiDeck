package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(test)
test_find_bar_open_cache_highlights_and_wrap :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	order, _ := deck.slide_order(&f.doc)
	s1 := deck.slide_by_id(&f.doc, order[0])
	s2 := deck.slide_by_id(&f.doc, order[1])

	testing.expect(t, deck.commit(&f.doc, deck.target_of(deck.field_snapshot(s1, &s1.body)), "quarterly plan and plan two", PERSON).changed)
	testing.expect(t, deck.commit(&f.doc, deck.target_of(deck.field_snapshot(s1, &s1.notes)), "notes plan here", PERSON).changed)
	box_id, berr := deck.insert_text_box(&f.doc, s1.id, {1_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	bsnap, _ := deck.snapshot(&f.doc, box_id)
	testing.expect(t, deck.commit(&f.doc, deck.target_of(bsnap), "box plan", PERSON).changed)
	testing.expect(t, deck.commit(&f.doc, deck.target_of(deck.field_snapshot(s2, &s2.title)), "Slide two Plan", PERSON).changed)

	// Closed find bar emits zero bar height and zero highlight spans.
	window_canvas(w)
	testing.expect_value(t, find_bar_height(w), f32(0))
	for sp in w.span_storage[1] {
		testing.expect(t, sp.style.background == nil)
	}

	// Open Find via Edit > Find….
	testing.expect(t, command_run(w, .Find, .Local))
	testing.expect(t, w.find.open)
	testing.expect(t, !w.find.replace_mode)
	testing.expect(t, find_bar_height(w) > 0)

	// Enter query "plan": 5 matches (2 in s1 body, 1 in s1 box, 1 in s1 notes, 1 in s2 title).
	testing.expect(t, window_commit(w, find_id(w, FIND_ID_QUERY), "plan"))
	testing.expect_value(t, len(find_matches_slice(w)), 5)
	testing.expect_value(t, find_status_text(w), "1 of 5")
	testing.expect_value(t, w.selected, s1.id)
	testing.expect(t, !w.notes_shown)

	// Canvas highlights all visible matches on slide 1 with current match distinct.
	window_canvas(w)
	body_bg := 0
	body_current := 0
	for sp in w.span_storage[1] {
		if bg, ok := sp.style.background.?; ok {
			body_bg += 1
			if bg == FIND_CURRENT_BG { body_current += 1 }
			testing.expect_value(t, sp.style.color.? or_else dagda.Color{}, FIND_MATCH_INK)
		}
	}
	testing.expect_value(t, body_bg, 2)
	testing.expect_value(t, body_current, 1)

	// Step through all 5 matches and wrap back to 0.
	// First step lands on match 0 (s1 body first "plan").
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.find.current, 0)
	testing.expect_value(t, w.selected, s1.id)
	testing.expect(t, !w.notes_shown)

	// Match 1: second "plan" in s1 body.
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.find.current, 1)

	// Match 2: text box on s1.
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.find.current, 2)
	testing.expect_value(t, find_matches_slice(w)[2].field, box_id)

	// Match 3: speaker notes on s1 -> auto-opens notes pane.
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.find.current, 3)
	testing.expect(t, w.notes_shown)
	testing.expect(t, w.find.opened_notes)

	// Match 4: slide 2 title -> switches to slide 2.
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.find.current, 4)
	testing.expect_value(t, w.selected, s2.id)

	// Wrap forward back to match 0 on slide 1.
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.find.current, 0)
	testing.expect_value(t, w.selected, s1.id)

	// Wrap backward back to match 4 on slide 2.
	testing.expect(t, find_step(w, -1))
	testing.expect_value(t, w.find.current, 4)
	testing.expect_value(t, w.selected, s2.id)

	// No matches: reports "No matches" without changing slide.
	testing.expect(t, window_commit(w, find_id(w, FIND_ID_QUERY), "does-not-exist"))
	testing.expect_value(t, len(find_matches_slice(w)), 0)
	testing.expect_value(t, find_status_text(w), "No matches")
	testing.expect(t, find_step(w, +1))
	testing.expect_value(t, w.selected, s2.id)

	// Close restores saved slide and hides auto-opened notes pane.
	testing.expect(t, find_close(w))
	testing.expect(t, !w.find.open)
	testing.expect(t, !w.notes_shown)
	window_canvas(w)
	for sp in w.span_storage[1] {
		testing.expect(t, sp.style.background == nil)
	}
}

@(test)
test_find_replace_and_replace_all_undo_and_options :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	order, _ := deck.slide_order(&f.doc)
	s1 := deck.slide_by_id(&f.doc, order[0])
	s2 := deck.slide_by_id(&f.doc, order[1])

	testing.expect(t, deck.commit(&f.doc, deck.target_of(deck.field_snapshot(s1, &s1.title)), "Plan planning plan", PERSON).changed)
	testing.expect(t, deck.edit_format(&f.doc, deck.target_of(deck.field_snapshot(s1, &s1.title)), {start = 0, end = 4, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.commit(&f.doc, deck.target_of(deck.field_snapshot(s2, &s2.notes)), "slide two plan", PERSON).changed)

	testing.expect(t, command_run(w, .Replace, .Local))
	testing.expect(t, w.find.open)
	testing.expect(t, w.find.replace_mode)

	testing.expect(t, window_commit(w, find_id(w, FIND_ID_QUERY), "plan"))
	testing.expect(t, window_commit(w, find_id(w, FIND_ID_REPLACE_INPUT), "roadmap"))
	testing.expect_value(t, len(find_matches_slice(w)), 4)

	// Toggle Whole word: skips "planning" -> 3 matches ("Plan", "plan", "plan").
	changed, handled := find_action(w, find_id(w, FIND_ID_WORD), .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, w.find.whole_word)
	testing.expect_value(t, len(find_matches_slice(w)), 3)

	// Toggle Match case: skips "Plan" -> 2 matches ("plan" in s1 title, "plan" in s2 notes).
	changed, handled = find_action(w, find_id(w, FIND_ID_CASE), .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, w.find.match_case)
	testing.expect_value(t, len(find_matches_slice(w)), 2)

	// Turn off Match case so we can test Replace on bold "Plan", then Replace All on the remaining 2.
	_, _ = find_action(w, find_id(w, FIND_ID_CASE), .Local)
	testing.expect_value(t, len(find_matches_slice(w)), 3)
	testing.expect_value(t, w.find.current, 0)

	// Single Replace replaces bold "Plan" with "roadmap" keeping bold, and moves to next match.
	changed, handled = find_action(w, find_id(w, FIND_ID_REPLACE_BTN), .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, string(s1.title.text), "roadmap planning plan")
	testing.expect_value(t, deck.style_at(s1.title.format, 0), deck.BOLD)
	testing.expect_value(t, deck.style_at(s1.title.format, 6), deck.BOLD)
	testing.expect_value(t, deck.style_at(s1.title.format, 8), u8(0))
	testing.expect_value(t, len(find_matches_slice(w)), 2)

	// Replace All as Driver replaces remaining 2 matches in ONE undo step with Agent origin.
	hist_before := deck.history_len(&f.doc)
	changed, handled = find_action(w, find_id(w, FIND_ID_REPLACE_ALL_BTN), .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, find_status_text(w), "Replaced 2")
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	info, ok := deck.history_at(&f.doc, deck.history_len(&f.doc) - 1)
	testing.expect(t, ok)
	testing.expect_value(t, info.actor, AGENT)
	testing.expect_value(t, string(s1.title.text), "roadmap planning roadmap")
	testing.expect_value(t, string(s2.notes.text), "slide two roadmap")

	// Single undo reverts both Replace All changes at once.
	testing.expect(t, window_undo(w))
	testing.expect_value(t, string(s1.title.text), "roadmap planning plan")
	testing.expect_value(t, string(s2.notes.text), "slide two plan")
}

@(test)
test_find_text_version_of_tracks_field_revisions :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)

	order, _ := deck.slide_order(&f.doc)
	s1 := deck.slide_by_id(&f.doc, order[0])
	hl := headline_id(w, s1.title.info.id)

	v1, ok1 := window_text_version_of(w, hl)
	testing.expect(t, ok1)
	testing.expect_value(t, v1, u64(s1.title.revision))

	testing.expect(t, deck.commit(&f.doc, deck.target_of(deck.field_snapshot(s1, &s1.title)), "Updated", PERSON).changed)
	v2, ok2 := window_text_version_of(w, hl)
	testing.expect(t, ok2)
	testing.expect(t, v2 > v1)

	// UI fields (find query) are unversioned so Dagda hashes their text.
	_, ok_q := window_text_version_of(w, find_id(w, FIND_ID_QUERY))
	testing.expect(t, !ok_q)
}
