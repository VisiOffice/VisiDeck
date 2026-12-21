#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
comment_dialog_elements :: proc(w: ^Window) -> []dagda.Canvas_Element {
	window_canvas(w)
	buf := make([]dagda.Canvas_Element, 64, context.temp_allocator)
	return buf[:comments_elements(w, buf)]
}

@(private = "file")
role_index :: proc(elements: []dagda.Canvas_Element, role: string) -> int {
	for el, i in elements { if el.info.role == role { return i } }
	return -1
}

// Insert > Comment… starts a thread on the selection; the dialog lists the
// slide's threads and replies, resolves, reopens and deletes the selected
// one, each one undo step made as the person at the desk.
@(test)
test_comments_dialog :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	roles := COMMAND_ROLES
	menus := COMMAND_MENU
	testing.expect_value(t, menus[Command.Insert_Comment], Menu.Insert)
	testing.expect_value(t, menus[Command.View_Comments], Menu.View)
	testing.expect_value(t, roles[Command.Insert_Comment], ROLE_INSERT_COMMENT)
	testing.expect_value(t, command_label(w, .Insert_Comment), INSERT_COMMENT_LABEL)
	testing.expect(t, command_available(w, .Insert_Comment))
	testing.expect(t, command_id(w, .Insert_Comment)^ != 0 && command_id(w, .View_Comments)^ != 0)

	_, handled := menu_action(w, command_id(w, .Insert_Comment)^, .Local)
	testing.expect(t, handled)
	testing.expect(t, w.comments.open && dialog_open(w))
	testing.expect_value(t, w.comments.anchor.kind, deck.Comment_Anchor_Kind.Slide)
	els := comment_dialog_elements(w)
	for role in ([?]string{ROLE_COMMENTS_PANEL, ROLE_COMMENTS_TARGET, ROLE_COMMENTS_EMPTY, ROLE_COMMENTS_INPUT, ROLE_COMMENTS_ADD, ROLE_COMMENTS_REPLY, ROLE_COMMENTS_RESOLVE, ROLE_COMMENTS_DELETE, ROLE_COMMENTS_CLOSE}) {
		testing.expect(t, role_index(els, role) >= 0, role)
	}
	scope := w.chrome.scopes[len(w.chrome.scope_ids)]
	testing.expect_value(t, scope.initial, cm_id(w, CM_ID_INPUT))
	window_canvas(w)
	testing.expect_value(t, w.editable[len(w.editable) - HF_FIELD_SLOTS_FROM_END], cm_id(w, CM_ID_INPUT))

	// Nothing typed, nothing added.
	changed, ok := comments_action(w, cm_id(w, CM_ID_ADD))
	testing.expect(t, ok && !changed)
	accepted, taken := comments_commit(w, cm_id(w, CM_ID_INPUT), "  Tighten this slide  ")
	testing.expect(t, accepted && taken)
	changed, _ = comments_action(w, cm_id(w, CM_ID_ADD))
	testing.expect(t, changed)
	threads := deck.comment_threads(w.doc)
	testing.expect_value(t, len(threads), 1)
	th := &threads[0]
	testing.expect_value(t, th.anchor, deck.Comment_Anchor{kind = .Slide, slide = w.selected})
	testing.expect_value(t, th.messages[0].text, "Tighten this slide")
	testing.expect_value(t, th.messages[0].author.id, COMMENT_DESKTOP_ID)
	testing.expect(t, th.messages[0].created > 0)
	testing.expect_value(t, w.comments.selected, th.id)
	testing.expect_value(t, w.comments.input_len, 0)
	info, _ := deck.history_at(w.doc, deck.history_len(w.doc) - 1)
	testing.expect_value(t, info.kind, deck.Change_Kind.Comment)
	testing.expect_value(t, info.actor, PERSON)

	// The thread is listed; a reply, a resolve and a reopen follow.
	els = comment_dialog_elements(w)
	testing.expect(t, role_index(els, ROLE_COMMENTS_ROW) >= 0)
	testing.expect(t, role_index(els, ROLE_COMMENTS_EMPTY) < 0)
	comments_commit(w, cm_id(w, CM_ID_INPUT), "Done")
	changed, _ = comments_action(w, cm_id(w, CM_ID_REPLY))
	testing.expect(t, changed)
	testing.expect_value(t, len(deck.comment_thread(w.doc, w.comments.selected).messages), 2)
	changed, _ = comments_action(w, cm_id(w, CM_ID_RESOLVE))
	testing.expect(t, changed && deck.comment_thread(w.doc, w.comments.selected).resolved)
	els = comment_dialog_elements(w)
	testing.expect_value(t, els[role_index(els, ROLE_COMMENTS_RESOLVE)].text, "Reopen")
	comments_action(w, cm_id(w, CM_ID_RESOLVE))
	testing.expect(t, !deck.comment_thread(w.doc, w.comments.selected).resolved)

	// Undo takes the steps back one at a time.
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect(t, deck.comment_thread(w.doc, w.comments.selected).resolved)

	// Delete removes the thread; Escape closes the dialog.
	changed, _ = comments_action(w, cm_id(w, CM_ID_DELETE))
	testing.expect(t, changed)
	testing.expect_value(t, len(deck.comment_threads(w.doc)), 0)
	testing.expect(t, comments_key(w, .Escape, {}))
	testing.expect(t, !w.comments.open && !dialog_open(w))

	// View > Comments… opens on the first thread.
	id, _ := deck.add_comment(w.doc, {kind = .Slide, slide = w.selected}, "From a peer", {id = "peer", name = "Pat"}, 1, {author = 2})
	_, handled = menu_action(w, command_id(w, .View_Comments)^, .Local)
	testing.expect(t, handled && w.comments.open)
	testing.expect_value(t, w.comments.selected, id)
	comments_close(w)
}
