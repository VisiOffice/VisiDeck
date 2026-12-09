package deck

import "dagda:dagda"

// Numeric values are part of the v6 file format.
Theme :: enum u8 {Office_Light, Office_Dark, Slate, Ocean, Sand}

Palette :: struct {
	background, title, body, accent, outline, line: dagda.Color,
}

palette :: proc(theme: Theme) -> Palette {
	rgb :: proc(hex: u32) -> dagda.Color {
		return {u8(hex >> 16), u8(hex >> 8), u8(hex), 255}
	}
	switch theme {
	case .Office_Light:
		return {rgb(0xfafbfe), rgb(0x171c29), rgb(0x2e3645), rgb(0x4c98db), rgb(0x1a4069), rgb(0x1a4069)}
	case .Office_Dark:
		return {rgb(0x1f242f), rgb(0xf5f7fc), rgb(0xd9dfea), rgb(0x81b5ff), rgb(0x4b80bf), rgb(0xa2c6fc)}
	case .Slate:
		return {rgb(0x344556), rgb(0xffffff), rgb(0xe3ebf1), rgb(0x9bc8cb), rgb(0x53878b), rgb(0xb0d6d9)}
	case .Ocean:
		return {rgb(0xe4f5fa), rgb(0x08354c), rgb(0x154c61), rgb(0x2087a2), rgb(0x10586f), rgb(0x096786)}
	case .Sand:
		return {rgb(0xf8eedb), rgb(0x452f1d), rgb(0x63452f), rgb(0xc78246), rgb(0x824d2c), rgb(0x764724)}
	}
	return {}
}

Theme_Change :: struct {before, after: Theme}

set_theme :: proc(d: ^Deck, theme: Theme, actor: Actor) -> Commit_Result {
	if d.count == 0 { return {err = .Unknown_Slide} }
	if theme > .Sand { return {err = .Invalid_Theme} }
	if d.theme == theme { return {revision = d.revision} }
	if reserve(&d.history, len(d.history)+1) != nil || !reserve_undo_entry(d) { return {err = .Alloc_Failed} }
	change := Theme_Change{d.theme, theme}
	clear_redo(d, actor.author)
	record_theme(d, change, actor, .Commit)
	return {revision = d.revision, changed = true}
}

@(private="file")
record_theme :: proc(d: ^Deck, change: Theme_Change, actor: Actor, kind: Change_Kind) {
	d.revision += 1
	if kind == .Undo {
		d.theme = change.before
		append(&d.redo, Redo_Entry{kind = .Theme, actor = actor, theme = change})
	} else {
		d.theme = change.after
		append(&d.history, Change{kind = .Theme, actor = actor, theme = change,
			before_revision = d.revision-1, after_revision = d.revision})
	}
	if len(d.masters) > 0 {
		sync_master_theme(&d.masters[0], d.theme)
		// A master edit's undo must not quietly take the theme back.
		d.masters[0].revision = d.revision
	}
	notify(d, {kind = kind, actor = actor, deck_revision = d.revision})
}

replay_theme :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	change := undoing ? d.history[index].theme : d.redo[index].theme
	if undoing {
		if d.theme != change.after { return {err = .Undo_Conflict, revision = d.revision} }
		ordered_remove(&d.history, index)
		record_theme(d, change, actor, .Undo)
	} else {
		if d.theme != change.before { return {err = .Redo_Conflict, revision = d.revision} }
		if reserve(&d.history, len(d.history)+1) != nil { return {err = .Alloc_Failed} }
		ordered_remove(&d.redo, index)
		record_theme(d, change, actor, .Redo)
	}
	return {revision = d.revision}
}
