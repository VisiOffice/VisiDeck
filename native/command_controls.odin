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
	PNG_Size_720, PNG_Size_1080, PNG_Size_2160, PNG_Confirm, PNG_Cancel,
	Close_Appearance, New_Layout, Add_Layout,
	Row_Cut, Row_Copy, Row_Paste, Row_New, Row_Duplicate, Row_Delete, Row_Reset, Row_Hide, Row_Up, Row_Down, Row_Present,
	Object_Cut, Object_Copy, Object_Paste, Object_Edit_Text, Object_Change_Picture, Object_Save_As_Picture, Object_Delete,
	Object_Front, Object_Back, Object_Forward, Object_Backward, Object_Center, Object_Middle, Object_Fill, Object_Lock,
	Object_Group, Object_Ungroup,
	Slide_Paste,
}
AUX_NAMES := [Aux]string{
	.Previous_Page="outline.page_up", .Next_Page="outline.page_down", .Open_Tile="sorter.open", .Select_Slide="outline.select",
	.Previous=ROLE_PRESENT_PREVIOUS, .Next=ROLE_PRESENT_NEXT, .Exit=ROLE_PRESENT_EXIT, .Recent=ROLE_FILE_RECENT,
	.Guard_Save=ROLE_FILE_PROMPT_SAVE, .Guard_Discard=ROLE_FILE_PROMPT_DISCARD, .Guard_Cancel=ROLE_FILE_PROMPT_CANCEL,
	.Restore="recovery.restore", .Discard="recovery.discard", .Later="recovery.later",
	.Help_Close=ROLE_HELP_CLOSE, .Help_Copy=ROLE_HELP_COPY, .Close_Appearance="appearance.close",
	.PNG_Size_720=ROLE_EXPORT_PNG_720, .PNG_Size_1080=ROLE_EXPORT_PNG_1080, .PNG_Size_2160=ROLE_EXPORT_PNG_2160,
	.PNG_Confirm=ROLE_EXPORT_PNG_CONFIRM, .PNG_Cancel=ROLE_EXPORT_PNG_CANCEL,
	.New_Layout="slide.new_layout_menu", .Add_Layout="slide.add_layout",
	.Row_Cut="outline.cut_slide", .Row_Copy="outline.copy_slide", .Row_Paste="outline.paste_slide",
	.Row_New="outline.new_slide", .Row_Duplicate="outline.duplicate_slide", .Row_Delete="outline.delete_slide",
	.Row_Reset="outline.reset_slide", .Row_Hide="outline.hide_slide", .Row_Up="outline.move_up", .Row_Down="outline.move_down", .Row_Present="outline.present",
	.Object_Cut="object.cut", .Object_Copy="object.copy", .Object_Paste="object.paste",
	.Object_Edit_Text="object.context_edit_text", .Object_Change_Picture="object.change_picture", .Object_Save_As_Picture="object.save_as_picture", .Object_Delete="object.delete",
	.Object_Front="object.bring_to_front", .Object_Back="object.send_to_back", .Object_Forward="object.bring_forward",
	.Object_Backward="object.send_backward", .Object_Center="object.center_on_slide", .Object_Middle="object.middle_on_slide",
	.Object_Fill="object.fill_slide", .Object_Lock="object.lock",
	.Object_Group="object.group", .Object_Ungroup="object.ungroup",
	.Slide_Paste="canvas.paste",
}
AUX_LABELS := [Aux]string{
	.Previous_Page="Previous page", .Next_Page="Next page", .Open_Tile="Open slide", .Select_Slide="Select slide",
	.Previous="Previous slide", .Next="Next slide", .Exit="Exit Present", .Recent="Open recent document",
	.Guard_Save="Save", .Guard_Discard="Discard changes", .Guard_Cancel="Cancel",
	.Restore="Restore recovery copy", .Discard="Discard recovery copy", .Later="Decide later",
	.Help_Close="Close", .Help_Copy="Copy build ID", .Close_Appearance="Close formatting options",
	.PNG_Size_720="Export PNG at 1280×720", .PNG_Size_1080="Export PNG at 1920×1080", .PNG_Size_2160="Export PNG at 3840×2160",
	.PNG_Confirm="Export PNG…", .PNG_Cancel="Cancel PNG export",
	.New_Layout="Choose layout for new slide", .Add_Layout="Add slide with layout",
	.Row_Cut="Cut slide", .Row_Copy="Copy slide", .Row_Paste="Paste slide",
	.Row_New="New slide", .Row_Duplicate="Duplicate slide", .Row_Delete="Delete slide",
	.Row_Reset="Reset slide", .Row_Hide="Hide or show slide", .Row_Up="Move slide up", .Row_Down="Move slide down", .Row_Present="Present from this slide",
	.Object_Cut="Cut object", .Object_Copy="Copy object", .Object_Paste="Paste object",
	.Object_Edit_Text="Edit object text", .Object_Change_Picture="Change picture", .Object_Save_As_Picture="Save as picture", .Object_Delete="Delete object",
	.Object_Front="Bring to front", .Object_Back="Send to back", .Object_Forward="Bring forward",
	.Object_Backward="Send backward", .Object_Center="Center on slide", .Object_Middle="Middle on slide",
	.Object_Fill="Fill slide", .Object_Lock="Lock or unlock object",
	.Object_Group="Group objects", .Object_Ungroup="Ungroup",
	.Slide_Paste="Paste onto slide",
}

AUX_CONTROLS :: len(Aux)+RECENT_MAX+MAX_LAYOUT_CHOICES+OUTLINE_PAGE_SIZE*(2*len(Slide_Command)+1)+SLIDE_MENU_ITEMS+TEXT_CONTROLS_MAX+OBJECT_MENU_SLOTS*OBJECT_CONTROLS_MAX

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
	if w.png_export.open {
		aux_bind(k, .PNG_Size_720, png_export_id(w, PNG_EXPORT_ID_720), true)
		aux_bind(k, .PNG_Size_1080, png_export_id(w, PNG_EXPORT_ID_1080), true)
		aux_bind(k, .PNG_Size_2160, png_export_id(w, PNG_EXPORT_ID_2160), true)
		aux_bind(k, .PNG_Confirm, png_export_id(w, PNG_EXPORT_ID_CONFIRM), true)
		aux_bind(k, .PNG_Cancel, png_export_id(w, PNG_EXPORT_ID_CANCEL), true)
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
	for id, i in w.chrome.layout_option_ids[:w.slide_layout.count] {
		aux_bind(k,.Add_Layout,id,command_available(w,.Add_Slide) && !w.sorter.active,w.slide_layout.items[i].info.role)
	}
	for i in 0..<w.file.recent_count {
		path, _ := file_recent(w,i)
		aux_bind(k,.Recent,file_id(w,FILE_ID_RECENT_0+i),true,path)
	}
	// Slide Master view's rail menus are its own (master_view.odin).
	if w.master_view.active { return }
	has_text_field := sdlhost.current_text_command_state().has_field
	bind_object :: proc(k: ^Keyboard, item: sdlhost.Menu_Item, global_action: string, global_enabled: bool, aux_op: Aux, arg: string) {
		if item.info.id == 0 { return }
		if !item.enabled || global_enabled {
			k.controls[k.used] = {id = item.info.id, action = global_action}
			k.used += 1
		} else {
			aux_bind(k, aux_op, item.info.id, true, arg)
		}
	}
	bind_direct :: proc(k: ^Keyboard, item: sdlhost.Menu_Item, action: string) {
		if item.info.id == 0 { return }
		k.controls[k.used] = {id = item.info.id, action = action}
		k.used += 1
	}
	// Each availability check can query the system clipboard; ask once per
	// frame, not once per row.
	row_cut, row_copy := command_available(w, .Cut), command_available(w, .Copy)
	row_paste := command_available(w, .Paste) && !has_text_field
	row_reset, row_up, row_down := command_available(w, .Reset), command_available(w, .Move_Up), command_available(w, .Move_Down)
	row_hide := command_available(w, .Hide_Slide)
	_, start, end := outline_page(w)
	for slot in 0..<end-start {
		s := deck.slide_by_id(w.doc,w.doc.order[start+slot])
		arg := fmt.bprintf(k.targets[slot][:], "%d", s.id)
		aux_bind(k,.Select_Slide,s.notes.info.id ~ w.thumbs.mask,true,arg)
		for alias in ([2]int{slot,slot+OUTLINE_PAGE_SIZE}) {
			for item, i in w.menus.rows[alias].items {
				switch Slide_Command(i) {
				case .Cut:       bind_object(k, item, action_name(.Cut), row_cut, .Row_Cut, arg)
				case .Copy:      bind_object(k, item, action_name(.Copy), row_copy, .Row_Copy, arg)
				case .Paste:     bind_object(k, item, action_name(.Paste), row_paste, .Row_Paste, arg)
				case .New_Slide: bind_direct(k, item, action_name(.Add_Slide))
				case .Duplicate: bind_direct(k, item, action_name(.Duplicate))
				case .Delete:    bind_direct(k, item, action_name(.Delete))
				case .Layout:    // Submenu trigger; not a command.
				case .Reset:     bind_object(k, item, action_name(.Reset), row_reset, .Row_Reset, arg)
				case .Hide:      bind_object(k, item, action_name(.Hide_Slide), row_hide, .Row_Hide, arg)
				case .Move_Up:   bind_object(k, item, action_name(.Move_Up), row_up, .Row_Up, arg)
				case .Move_Down: bind_object(k, item, action_name(.Move_Down), row_down, .Row_Down, arg)
				case .Present:   bind_direct(k, item, action_name(.Present))
				}
			}
		}
	}
	sel := deck.slide_by_id(w.doc, w.selected)
	sel_headline := sel != nil ? headline_id(w, deck.title_field(sel).info.id) : 0
	edit_text_global := !w.sorter.active && object_can_edit_text(w, active_box(w))
	change_pic_global := !w.sorter.active && object_can_change_picture(w, active_box(w))
	save_pic_global := !w.sorter.active && object_can_save_picture(w, active_box(w))
	if !w.sorter.active && w.menus.rows[SLIDE_MENU_ROW].target_id != 0 {
		slide_items := w.menus.objects.slide_items
		bind_object(k, slide_items[int(Slide_Menu_Action.Paste)], action_name(.Paste), command_available(w, .Paste), .Slide_Paste, "")
		bind_direct(k, slide_items[int(Slide_Menu_Action.Select_All)], EXTRA_NAMES[.Select_All])
		bind_direct(k, slide_items[int(Slide_Menu_Action.New_Slide)], action_name(.Add_Slide))
		bind_direct(k, slide_items[int(Slide_Menu_Action.Duplicate_Slide)], action_name(.Duplicate))
		bind_direct(k, slide_items[int(Slide_Menu_Action.Delete_Slide)], action_name(.Delete))
		bind_direct(k, slide_items[int(Slide_Menu_Action.Reset_Slide)], action_name(.Reset))
		bind_direct(k, slide_items[int(Slide_Menu_Action.Hide_Slide)], action_name(.Hide_Slide))
		bind_direct(k, slide_items[int(Slide_Menu_Action.Format_Background)], action_name(.Format_Background))
		bind_direct(k, slide_items[int(Slide_Menu_Action.Present)], action_name(.Present))
	}
	if !w.sorter.active && w.menus.objects.text_body_count > 0 {
		objs := w.menus.objects
		for item, i in objs.text_top_body[:objs.text_body_count] {
			#partial switch objs.text_top_body_ops[i] {
			case .Cut:             bind_direct(k, item, action_name(.Cut))
			case .Copy:            bind_direct(k, item, action_name(.Copy))
			case .Paste:           bind_direct(k, item, action_name(.Paste))
			case .Paste_Plain:     bind_direct(k, item, action_name(.Paste_Plain))
			case .Select_All:      bind_direct(k, item, EXTRA_NAMES[.Select_All])
			case .Bold:            bind_direct(k, item, action_name(.Bold))
			case .Italic:          bind_direct(k, item, action_name(.Italic))
			case .Underline:       bind_direct(k, item, action_name(.Underline))
			case .Bullets:         bind_direct(k, item, action_name(.Bullets))
			case .Increase_Indent: bind_direct(k, item, action_name(.Increase_Indent))
			case .Decrease_Indent: bind_direct(k, item, action_name(.Decrease_Indent))
			case .Link:            bind_direct(k, item, action_name(.Link))
			case .Remove_Link:     bind_direct(k, item, action_name(.Remove_Link))
			}
		}
	}
	fill_slide_global := command_available(w, .Fill_Slide)
	lock_global := command_available(w, .Lock)
	group_global, ungroup_global := command_available(w, .Group), command_available(w, .Ungroup)
	front_global, fwd_global := command_available(w, .Front), command_available(w, .Forward)
	back_global, bwd_global := command_available(w, .Back), command_available(w, .Backward)
	center_global, middle_global := command_available(w, .Center_On_Slide), command_available(w, .Middle_On_Slide)
	obj_slot := 0
	for &slot in w.menus.objects.slots {
		if slot.owner_id == 0 || slot.top_count == 0 { continue }
		target_id := (sel != nil && slot.owner_id == deck.title_field(sel).info.id) ? sel_headline : slot.owner_id
		arg := fmt.bprintf(k.targets[OUTLINE_PAGE_SIZE+obj_slot][:], "%d", target_id)
		obj_slot += 1
		for item, i in slot.top[:slot.top_count] {
			#partial switch slot.top_ops[i] {
			case .Cut:             bind_object(k, item, action_name(.Cut), row_cut, .Object_Cut, arg)
			case .Copy:            bind_object(k, item, action_name(.Copy), row_copy, .Object_Copy, arg)
			case .Paste:           bind_object(k, item, action_name(.Paste), row_paste, .Object_Paste, arg)
			case .Edit_Text:       bind_object(k, item, EXTRA_NAMES[.Edit_Text], edit_text_global, .Object_Edit_Text, arg)
			case .Change_Picture:  bind_object(k, item, EXTRA_NAMES[.Change_Picture], change_pic_global, .Object_Change_Picture, arg)
			case .Save_As_Picture: bind_object(k, item, EXTRA_NAMES[.Save_As_Picture], save_pic_global, .Object_Save_As_Picture, arg)
			case .Fill_Slide:      bind_object(k, item, action_name(.Fill_Slide), fill_slide_global, .Object_Fill, arg)
			case .Lock:            bind_object(k, item, action_name(.Lock), lock_global && object_selected(w, slot.owner_id), .Object_Lock, arg)
			case .Group:           bind_object(k, item, action_name(.Group), group_global && object_selected(w, slot.owner_id), .Object_Group, arg)
			case .Ungroup:         bind_object(k, item, action_name(.Ungroup), ungroup_global && object_selected(w, slot.owner_id), .Object_Ungroup, arg)
			case .Delete:          bind_object(k, item, "selection.delete", true, .Object_Delete, arg)
			}
		}
		bind_object(k, slot.front_sub[0], action_name(.Front), front_global, .Object_Front, arg)
		bind_object(k, slot.front_sub[1], action_name(.Forward), fwd_global, .Object_Forward, arg)
		bind_object(k, slot.back_sub[0], action_name(.Back), back_global, .Object_Back, arg)
		bind_object(k, slot.back_sub[1], action_name(.Backward), bwd_global, .Object_Backward, arg)
		bind_object(k, slot.align_sub[0], action_name(.Center_On_Slide), center_global, .Object_Center, arg)
		bind_object(k, slot.align_sub[1], action_name(.Middle_On_Slide), middle_global, .Object_Middle, arg)
	}
}

aux_perform :: proc(w: ^Window, inv: sdlhost.Action_Invocation) -> bool {
	// Resolve against this frame. An old argument cannot silently address
	// another document, object or row following a rebuild.
	for c in w.keyboard.controls[:w.keyboard.used] {
		if c.action != inv.name || c.arg != inv.arg || (inv.source == .Control && c.id != inv.control) { continue }
		if changed, handled := help_action(w,c.id); handled { return changed }
		if changed, handled := png_export_action(w, c.id); handled { return changed }
		if changed, handled := format_background_action(w, c.id); handled { return changed }
		if changed, handled := header_footer_action(w, c.id); handled { return changed }
		if changed, handled := stack_dialog_action(w, c.id); handled { return changed }
		if changed, handled := size_dialog_action(w, c.id); handled { return changed }
		if changed, handled := slide_size_dialog_action(w, c.id); handled { return changed }
		if changed, handled := alt_text_action(w, c.id); handled { return changed }
		if changed, handled := link_action(w, c.id); handled { return changed }
		if changed, handled := comments_action(w, c.id); handled { return changed }
		if changed, handled := file_action(w,c.id); handled { return changed }
		return window_action(w,c.id,.Activate)
	}
	return false
}
