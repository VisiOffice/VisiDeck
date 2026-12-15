// Edit > Review Agent Edits: the desktop's switch for settings.review.agents
// (#78, edit_bridge/plan.odin). Checked, an agent's direct edit becomes a
// proposed change the person accepts or rejects from its chip; unchecked
// (the default), agents edit the deck directly.
//
// It is in Edit because it decides how edits reach the deck, beside Undo,
// Find and Replace; there is no Review or Tools menu.
//
// Only a person can change it: the menu item, its key and the command
// palette are the person's, and when an agent invokes it through the
// driver the engine refuses (set_agent_mode, Not_Reviewer), so an agent
// can never let itself edit directly.
//
// It lasts for the window's session, across opening other documents (the
// engine keeps the mode when it drops plans), and starts unchecked at each
// launch. It is not saved in the file.
package main

import "dagda:dagda/sdlhost"
import bridge "../edit_bridge"

ROLE_REVIEW_AGENTS_MENU :: "edit.review_agents"
REVIEW_AGENTS_LABEL :: "Review Agent Edits"

review_agents_available :: proc(w: ^Window) -> bool {
	return !w.presenting && w.file.prompt == .None && w.choosing == .None
}

// review_agents_toggle flips the mode for a person; an agent's request is
// refused and changes nothing.
review_agents_toggle :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	r := &w.review.store
	mode: bridge.Review_Mode = r.agents == .Propose ? .Edit : .Propose
	return bridge.set_agent_mode(r, mode, action_actor(origin)) == .None
}
