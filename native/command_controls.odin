// Commands attached to a particular row, object, popup or transient view.
// Keep the owning slide/object as an action argument so a right-click never
// implicitly changes the command target to the current selection.
package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Aux :: enum {
	Previous_Page, Next_Page, Open_Tile, Select_Slide, Previous, Next, Exit, Recent,
	Guard_Save, Guard_Discard, Guard_Cancel, Restore, Discard, Later, Help_Close, Help_Copy,
	Close_Appearance, New_Layout, Add_Layout,
	Row_Duplicate, Row_Up, Row_Down, Row_Delete,
	Object_Front, Object_Back, Object_Forward, Object_Backward, Object_Fill,
}
AUX_NAMES := [Aux]string{
	.Previous_Page="outline.page_up", .Next_Page="outline.page_down", .Open_Tile="sorter.open", .Select_Slide="outline.select",
	.Previous=ROLE_PRESENT_PREVIOUS, .Next=ROLE_PRESENT_NEXT, .Exit=ROLE_PRESENT_EXIT, .Recent=ROLE_FILE_RECENT,
	.Guard_Save=ROLE_FILE_PROMPT_SAVE, .Guard_Discard=ROLE_FILE_PROMPT_DISCARD, .Guard_Cancel=ROLE_FILE_PROMPT_CANCEL,
	.Restore="recovery.restore", .Discard="recovery.discard", .Later="recovery.later",
	.Help_Close=ROLE_HELP_CLOSE, .Help_Copy=ROLE_HELP_COPY, .Close_Appearance="appearance.close",
	.New_Layout="slide.new_layout_menu", .Add_Layout="slide.add_layout",
	.Row_Duplicate="outline.duplicate_slide", .Row_Up="outline.move_up", .Row_Down="outline.move_down", .Row_Delete="outline.delete_slide",
	.Object_Front="object.bring_to_front", .Object_Back="object.send_to_back", .Object_Forward="object.bring_forward",
	.Object_Backward="object.send_backward", .Object_Fill="object.fill_slide",
}
AUX_LABELS := [Aux]string{
	.Previous_Page="Previous page", .Next_Page="Next page", .Open_Tile="Open slide", .Select_Slide="Select slide",
	.Previous="Previous slide", .Next="Next slide", .Exit="Exit Present", .Recent="Open recent document",
	.Guard_Save="Save", .Guard_Discard="Discard changes", .Guard_Cancel="Cancel",
	.Restore="Restore recovery copy", .Discard="Discard recovery copy", .Later="Decide later",
	.Help_Close="Close", .Help_Copy="Copy build ID", .Close_Appearance="Close formatting options",
	.New_Layout="Choose layout for new slide", .Add_Layout="Add slide with layout",
	.Row_Duplicate="Duplicate slide", .Row_Up="Move slide up", .Row_Down="Move slide down", .Row_Delete="Delete slide",
	.Object_Front="Bring to front", .Object_Back="Send to back", .Object_Forward="Bring forward",
	.Object_Backward="Send backward", .Object_Fill="Fill slide",
}

AUX_CONTROLS :: len(Aux)+RECENT_MAX+len(LAYOUT_PRESETS)+OUTLINE_PAGE_SIZE*(2*len(Slide_Command)+1)+deck.MAX_LAYERS*len(ARRANGE_COMMANDS)

aux_bind :: proc(k: ^Keyboard, op: Aux, id: dagda.Object_Id, enabled: bool, arg := "") {
	if id == 0 { return }
	base := len(k.actions)-len(Aux)
	if enabled { k.actions[base+int(op)].disabled = false }
	k.controls[k.used] = {id=id, action=AUX_NAMES[op], arg=arg}
	k.used += 1
}

aux_sync :: proc(w: ^Window, n: int, editor: bool) {
	k := &w.keyboard
	if k.used > n { for &c in k.controls[n:k.used] { c = {} } }
	k.used = n
	base := len(k.actions)-len(Aux)
	for op in Aux { k.actions[base+int(op)] = {AUX_NAMES[op], AUX_LABELS[op], true} }
	for c in Present_Control {
		if w.presenting { aux_bind(k, Aux(int(Aux.Previous)+int(c)), w.present.control_ids[c], present_control_available(w,c)) }
	}
	if w.help.dialog != .None {
		aux_bind(k,.Help_Close,help_id(w, HELP_ID_CLOSE),true)
		aux_bind(k,.Help_Copy,help_id(w, HELP_ID_COPY),w.help.dialog == .About)
	}
	if w.file.prompt != .None {
		recovery := w.file.prompt == .Recovery
		first := recovery ? Aux.Restore : Aux.Guard_Save
		for i in 0..<3 {
			enabled := w.choosing == .None && (!recovery || !w.recovery.corrupt || i == 1)
			aux_bind(k, Aux(int(first)+i), file_id(w,FILE_ID_PROMPT_SAVE+i), enabled)
		}
	}
	if !editor { return }
	index, count, _ := selected_position(w)
	aux_bind(k,.Previous_Page,w.page_up_id,index/OUTLINE_PAGE_SIZE > 0)
	aux_bind(k,.Next_Page,w.page_down_id,index/OUTLINE_PAGE_SIZE < (count-1)/OUTLINE_PAGE_SIZE)
	aux_bind(k,.Open_Tile,w.sorter.open,w.sorter.active)
	aux_bind(k,.Close_Appearance,w.appearance.ids[6],w.appearance.panel != nil)
	aux_bind(k,.New_Layout,w.chrome.layout_btn_id,command_available(w,.Add_Slide) && !w.sorter.active)
	for id, i in w.chrome.layout_option_ids {
		aux_bind(k,.Add_Layout,id,command_available(w,.Add_Slide) && !w.sorter.active,w.slide_layout.items[i].info.role)
	}
	for i in 0..<w.file.recent_count {
		path, _ := file_recent(w,i)
		aux_bind(k,.Recent,file_id(w,FILE_ID_RECENT_0+i),true,path)
	}
	_, start, end := outline_page(w)
	for slot in 0..<end-start {
		s := deck.slide_by_id(w.doc,w.doc.order[start+slot])
		arg := fmt.bprintf(k.targets[slot][:], "%d", s.id)
		aux_bind(k,.Select_Slide,s.notes.info.id ~ w.thumbs.mask,true,arg)
		for alias in ([2]int{slot,slot+OUTLINE_PAGE_SIZE}) {
			for item, i in w.menus.rows[alias].items {
				cmd := Slide_Command(i)
				if cmd == .Duplicate {
					k.controls[k.used] = {id = item.info.id, action = action_name(.Duplicate)}
					k.used += 1
				} else if cmd == .Delete {
					k.controls[k.used] = {id = item.info.id, action = action_name(.Delete)}
					k.used += 1
				} else if s.id == w.selected && (cmd == .Move_Up || cmd == .Move_Down) {
					k.controls[k.used] = {id = item.info.id, action = action_name(cmd == .Move_Up ? .Move_Up : .Move_Down)}
					k.used += 1
				} else {
					aux_bind(k, Aux(int(Aux.Row_Duplicate)+i), item.info.id, item.enabled, arg)
				}
			}
		}
	}
	sel := deck.slide_by_id(w.doc, w.selected)
	sel_headline := sel != nil ? headline_id(w, sel.title.info.id) : 0
	active := active_box(w)
	arrange := ARRANGE_COMMANDS
	for row, j in w.menus.rows[2*OUTLINE_PAGE_SIZE:] {
		if len(row.items) == 0 { continue }
		target_doc := (sel != nil && row.target_id == sel_headline) ? sel.title.info.id : row.target_id
		arg := fmt.bprintf(k.targets[OUTLINE_PAGE_SIZE+j][:], "%d", row.target_id)
		for item, i in row.items {
			if target_doc != 0 && target_doc == active {
				k.controls[k.used] = {id = item.info.id, action = action_name(arrange[i])}
				k.used += 1
			} else {
				aux_bind(k, Aux(int(Aux.Object_Front)+i), item.info.id, item.enabled, arg)
			}
		}
	}
}

aux_perform :: proc(w: ^Window, inv: sdlhost.Action_Invocation) -> bool {
	// Resolve against this frame. An old argument cannot silently address
	// another document, object or row following a rebuild.
	for c in w.keyboard.controls[:w.keyboard.used] {
		if c.action != inv.name || c.arg != inv.arg || (inv.source == .Control && c.id != inv.control) { continue }
		if changed, handled := help_action(w,c.id); handled { return changed }
		if changed, handled := file_action(w,c.id); handled { return changed }
		return window_action(w,c.id,.Activate)
	}
	return false
}
