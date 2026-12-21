#+test
package main

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(test)
test_symbol_table_and_search :: proc(t: ^testing.T) {
	table := SYMBOL_TABLE
	seen := make(map[rune]bool)
	defer delete(seen)
	per_cat: [Symbol_Category]int
	for entry in table {
		testing.expect(t, entry.ch != 0)
		testing.expect(t, len(entry.glyph) > 0 && utf8.valid_string(entry.glyph))
		testing.expect(t, len(entry.name) > 0)
		testing.expect(t, entry.category != .All)
		testing.expect(t, !seen[entry.ch], "duplicate code point in SYMBOL_TABLE")
		seen[entry.ch] = true
		per_cat[entry.category] += 1
	}
	for cat in Symbol_Category {
		if cat == .All { continue }
		testing.expect(t, per_cat[cat] > 0, "every symbol category must have entries")
	}

	out: [len(SYMBOL_TABLE)]int
	// Search by Unicode name: arrow, euro, degree, alpha.
	n_arrow := symbol_search(.All, "arrow", out[:])
	testing.expect(t, n_arrow >= 10)
	for idx in out[:n_arrow] {
		testing.expect(t, contains_ascii_fold(table[idx].name, "arrow") || table[idx].category == .Arrows)
	}

	n_euro := symbol_search(.All, "euro", out[:])
	testing.expect(t, n_euro >= 1)
	testing.expect_value(t, table[out[0]].ch, rune('€'))

	n_deg := symbol_search(.All, "degree", out[:])
	testing.expect(t, n_deg >= 1)
	testing.expect_value(t, table[out[0]].ch, rune('°'))

	n_alpha := symbol_search(.All, "alpha", out[:])
	testing.expect(t, n_alpha >= 2)
	found_small_alpha := false
	for idx in out[:n_alpha] {
		if table[idx].ch == 'α' { found_small_alpha = true }
	}
	testing.expect(t, found_small_alpha)

	// Multi-token search & code point search.
	n_right := symbol_search(.All, "rightwards arrow", out[:])
	testing.expect(t, n_right >= 1)
	testing.expect_value(t, table[out[0]].ch, rune('→'))

	n_cp := symbol_search(.All, "U+2192", out[:])
	testing.expect_value(t, n_cp, 1)
	testing.expect_value(t, table[out[0]].ch, rune('→'))

	n_hex := symbol_search(.All, "2200", out[:])
	testing.expect_value(t, n_hex, 1)
	testing.expect_value(t, table[out[0]].ch, rune('∀'))

	// Category filter narrows results.
	n_greek_arrow := symbol_search(.Greek, "arrow", out[:])
	testing.expect_value(t, n_greek_arrow, 0)
	n_curr := symbol_search(.Currency, "", out[:])
	testing.expect_value(t, n_curr, per_cat[.Currency])
}

@(test)
test_symbol_recent_persistence_and_cap :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	tmp_dir := "/tmp/visideck_symbol_recent_test"
	path := filepath.join({tmp_dir, "recent_symbols.txt"}) or_else ""
	defer delete(path)
	_ = os.remove(path)
	defer {
		_ = os.remove(path)
		_ = os.remove(tmp_dir)
	}
	w.symbol.recent_path = path
	w.symbol.recent_loaded = true

	// Record 25 distinct symbols: cap at SYMBOL_RECENT_MAX (20), most recent first.
	table := SYMBOL_TABLE
	for i in 0 ..< 25 {
		symbol_record_recent(w, table[i].ch)
	}
	testing.expect_value(t, w.symbol.recent_count, SYMBOL_RECENT_MAX)
	testing.expect_value(t, w.symbol.recent[0], table[24].ch)
	testing.expect_value(t, w.symbol.recent[SYMBOL_RECENT_MAX - 1], table[5].ch)

	// Re-recording an existing symbol moves it to the front without duplicating.
	symbol_record_recent(w, table[10].ch)
	testing.expect_value(t, w.symbol.recent_count, SYMBOL_RECENT_MAX)
	testing.expect_value(t, w.symbol.recent[0], table[10].ch)
	testing.expect_value(t, w.symbol.recent[1], table[24].ch)

	// Reload into a fresh window from disk.
	f2: Fixture
	if !start(t, &f2) { return }
	defer deck.destroy(&f2.doc)
	w2 := &f2.window
	w2.symbol.recent_path = path
	symbol_load_recent(w2)
	testing.expect_value(t, w2.symbol.recent_count, SYMBOL_RECENT_MAX)
	testing.expect_value(t, w2.symbol.recent[0], table[10].ch)
	testing.expect_value(t, w2.symbol.recent[1], table[24].ch)

	// Parser tolerates blanks, duplicates, invalid tokens, and optional prefixes.
	parsed: [SYMBOL_RECENT_MAX]rune
	n := symbol_parse_recent("  U+2192 \n20AC\nU+2192\nnot-hex\n0x03B1\n\n", parsed[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, parsed[0], rune('→'))
	testing.expect_value(t, parsed[1], rune('€'))
	testing.expect_value(t, parsed[2], rune('α'))
}

@(test)
test_symbol_availability_disabled_reason_and_insertion_targets :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)

	// Disabled when no text field has caret focus, with a clear palette reason.
	testing.expect(t, !command_available(w, .Symbol))
	testing.expect(t, len(command_disabled_reason(w, .Symbol)) > 0)
	testing.expect(t, !command_run(w, .Symbol, .Local))
	testing.expect(t, !w.symbol.open)

	s := deck.slide_by_id(&f.doc, w.selected)
	headline := headline_id(w, deck.title_field(s).info.id)

	// 1. Insert in title replacing a selection, inheriting caret formatting, in ONE undo step.
	testing.expect(t, deck.edit_format(&f.doc, {deck.title_field(s).info.id, deck.title_field(s).revision}, {start = 0, end = len(deck.title_field(s).text), bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&f.doc, {deck.title_field(s).info.id, deck.title_field(s).revision}, {start = 0, end = len(deck.title_field(s).text), property = .Ink, value = {ink = 0x01ff2233}}, PERSON).changed)
	w.format.selection = {active = true, id = headline, anchor = 10, caret = 17} // "results" in "Quarterly results"
	testing.expect(t, command_available(w, .Symbol))
	testing.expect(t, command_run(w, .Symbol, .Local))
	testing.expect(t, w.symbol.open)

	hist_before := deck.history_len(&f.doc)
	symbol_set_query(w, "euro")
	testing.expect(t, symbol_insert_selected(w, PERSON))
	testing.expect(t, !w.symbol.open)
	testing.expect_value(t, string(deck.title_field(s).text), "Quarterly €")
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	// Inserted symbol inherits bold + ink of the caret/selection position.
	sym_char := deck.character_at(deck.title_field(s).format, 10)
	testing.expect(t, sym_char.bits & deck.BOLD != 0)
	testing.expect_value(t, sym_char.ink, u32(0x01ff2233))

	// Single undo step restores exact original text.
	testing.expect(t, window_undo(w))
	testing.expect_value(t, string(deck.title_field(s).text), "Quarterly results")
	testing.expect(t, window_redo(w))
	testing.expect_value(t, string(deck.title_field(s).text), "Quarterly €")

	// 2. Insert into an empty body placeholder at caret 0 with pending typing style.
	w.format.selection = {active = true, id = deck.body_field(s).info.id, anchor = 0, caret = 0}
	w.format.typing = deck.Character{bits = deck.ITALIC}
	testing.expect(t, command_run(w, .Symbol, .Local))
	symbol_set_query(w, "for all")
	hist_body := deck.history_len(&f.doc)
	testing.expect(t, symbol_insert_selected(w, PERSON))
	testing.expect_value(t, string(deck.body_field(s).text), "∀")
	testing.expect_value(t, deck.history_len(&f.doc), hist_body + 1)
	testing.expect(t, deck.character_at(deck.body_field(s).format, 0).bits & deck.ITALIC != 0)
	testing.expect(t, window_undo(w))
	testing.expect_value(t, string(deck.body_field(s).text), "")

	// 3. Insert into an independent text box.
	box_id, box_err := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 3_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, box_err, deck.Error.None)
	tb := deck.text_box(s, box_id)
	testing.expect(t, deck.commit(&f.doc, {box_id, tb.field.revision}, "AB", PERSON).changed)
	window_canvas(w)
	w.format.selection = {active = true, id = box_id, anchor = 1, caret = 1}
	testing.expect(t, command_run(w, .Symbol, .Local))
	symbol_set_query(w, "rightwards arrow")
	hist_box := deck.history_len(&f.doc)
	testing.expect(t, symbol_insert_selected(w, PERSON))
	testing.expect_value(t, string(tb.field.text), "A→B")
	testing.expect_value(t, deck.history_len(&f.doc), hist_box + 1)
	testing.expect(t, window_undo(w))
	testing.expect_value(t, string(tb.field.text), "AB")

	// 4. Insert into speaker notes.
	w.notes_shown = true
	window_canvas(w)
	w.format.selection = {active = true, id = s.notes.info.id, anchor = 0, caret = 0}
	testing.expect(t, command_run(w, .Symbol, .Local))
	symbol_set_query(w, "degree")
	hist_notes := deck.history_len(&f.doc)
	testing.expect(t, symbol_insert_selected(w, PERSON))
	testing.expect_value(t, string(s.notes.text), "°")
	testing.expect_value(t, deck.history_len(&f.doc), hist_notes + 1)
	testing.expect(t, window_undo(w))
	testing.expect_value(t, string(s.notes.text), "")
}

@(test)
test_symbol_keyboard_grid_navigation_and_cancel :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)

	s := deck.slide_by_id(&f.doc, w.selected)
	headline := headline_id(w, deck.title_field(s).info.id)
	w.format.selection = {active = true, id = headline, anchor = len(deck.title_field(s).text), caret = len(deck.title_field(s).text)}

	// Seed two recent symbols so "Recently used" appears first.
	w.symbol.recent_loaded = true
	symbol_record_recent(w, '€')
	symbol_record_recent(w, 'α')

	testing.expect(t, command_run(w, .Symbol, .Local))
	els: [SYMBOL_DIALOG_ELEMENTS]dagda.Canvas_Element
	n := symbol_elements(w, els[:])
	testing.expect(t, n > 10)
	testing.expect(t, w.symbol.in_recent)
	ch0, ok0 := symbol_selected_rune(w)
	testing.expect(t, ok0)
	testing.expect_value(t, ch0, rune('α'))

	// Right moves to second recent symbol, then crosses into main grid.
	testing.expect(t, navigation_key(w, .Right, {}, false, .Local))
	ch1, _ := symbol_selected_rune(w)
	testing.expect_value(t, ch1, rune('€'))

	testing.expect(t, navigation_key(w, .Right, {}, false, .Local))
	testing.expect(t, !w.symbol.in_recent)
	testing.expect_value(t, w.symbol.cursor, 0)

	// Down moves one row down; Up returns; Up again crosses back into Recent.
	cols := w.symbol.last_cols
	testing.expect(t, navigation_key(w, .Down, {}, false, .Local))
	testing.expect_value(t, w.symbol.cursor, cols)
	testing.expect(t, navigation_key(w, .Up, {}, false, .Local))
	testing.expect_value(t, w.symbol.cursor, 0)
	testing.expect(t, navigation_key(w, .Up, {}, false, .Local))
	testing.expect(t, w.symbol.in_recent)

	// Escape closes without modifying the deck.
	rev_before := f.doc.revision
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.symbol.open)
	testing.expect_value(t, f.doc.revision, rev_before)

	// Reopen: search field carries the "symbol_search" key context with a scoped
	// Escape binding in DEFAULT_KEYMAP so Escape closes directly from the search box.
	testing.expect(t, command_run(w, .Symbol, .Local))
	_ = window_canvas(w)
	search_id := symbol_id(w, SYMBOL_ID_SEARCH)
	has_ctx := false
	for ctx in w.keyboard.contexts {
		if ctx.id == search_id && ctx.name == "symbol_search" {
			has_ctx = true
			break
		}
	}
	testing.expect(t, has_ctx)
	km: dagda.Keymap
	kerr, kok := dagda.keymap_parse(&km, DEFAULT_KEYMAP, .App)
	testing.expect(t, kok && kerr.message == "")
	defer dagda.keymap_destroy(&km)
	has_esc_bind := false
	for b in km.bindings {
		if b.action == "navigate.cancel" && b.key_context == "symbol_search" &&
		   b.keys.count == 1 && b.keys.strokes[0].key == "escape" && b.keys.strokes[0].mods == {} {
			has_esc_bind = true
			break
		}
	}
	testing.expect(t, has_esc_bind)

	// Search by typing into Search field and pressing Return.
	testing.expect(t, window_commit(w, search_id, "rightwards arrow"))
	ch_found, ok_found := symbol_selected_rune(w)
	testing.expect(t, ok_found)
	testing.expect_value(t, ch_found, rune('→'))

	dec := format_before_commit(w, {field_id = symbol_id(w, SYMBOL_ID_SEARCH), source = .Return})
	testing.expect_value(t, dec.kind, sdlhost.Text_Edit_Decision_Kind.Accept)
	testing.expect(t, window_commit(w, symbol_id(w, SYMBOL_ID_SEARCH), "rightwards arrow\n"))
	testing.expect(t, !w.symbol.open)
	testing.expect_value(t, string(deck.title_field(s).text), "Quarterly results→")
	testing.expect_value(t, w.symbol.recent[0], rune('→'))
}
