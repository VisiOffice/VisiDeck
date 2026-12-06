package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Appearance :: enum {Family, Size, Text, Fill, Outline, Default}
APPEARANCE_NAMES := [6]string{"Font Family", "Point Size", "Text Colour", "Shape Fill", "Shape Outline", "Default Font"}
FAMILIES :: [?]string{"Liberation Sans","Liberation Serif","Liberation Mono","DejaVu Sans","DejaVu Serif","Noto Sans"}
SIZES :: [?]string{"8","9","10","11","12","14","16","18","20","22","24","28","32","36","40","44","48","54","60","72","96"}
OPTION_CAP :: 1 + len(FAMILIES) + deck.MAX_FAMILIES
APPEARANCE_CONTROL_IDS :: 7 + 3*OPTION_CAP + 3*9

Appearance_View :: struct {
	menu_ids: [Appearance]dagda.Object_Id,
	ids: [APPEARANCE_CONTROL_IDS]dagda.Object_Id,
	panel: Maybe(Appearance),
	dropdowns: [3]dagda.Dropdown,
	options: [3][OPTION_CAP]dagda.Dropdown_Option,
	pickers: [3]dagda.Color_Picker,
	swatches: [3][9]dagda.Color_Swatch,
	value_text: [32]u8,
	pending_family: Maybe(string),
	preview: struct {
		id: dagda.Object_Id,
		property: Appearance,
		start,end: int,
		color: dagda.Color,
	},
}

appearance_kind :: proc(command:Command) -> Appearance {
	if command==.Default_Font { return .Default }
	return Appearance(int(command)-int(Command.Font_Family))
}

appearance_selection :: proc(w:^Window) -> (f:^deck.Field,lo,hi:int) {
	f,lo,hi=format_selection(w)
	if w.box.selected!=0 && (f==nil || f.info.id!=w.box.selected) {
		_,f=deck.field_by_id(w.doc,w.box.selected)
		if f==nil { return nil,0,0 }
		return f,0,len(f.text)
	}
	return
}

appearance_available :: proc(w:^Window,k:Appearance) -> bool {
	if w.file.prompt!=.None || w.sorter.active || w.presenting { return false }
	if k==.Default { return true }
	if k==.Fill || k==.Outline {
		_,sh,_:=deck.find_shape(w.doc,w.box.selected)
		return sh!=nil && sh.kind!=.Picture && (k==.Outline || sh.kind!=.Line)
	}
	f,_,_:=appearance_selection(w)
	return f!=nil
}

appearance_value :: proc(w:^Window, k:Appearance) -> (value:deck.Character,mixed:bool) {
	f,lo,hi:=appearance_selection(w)
	if f==nil { return }
	if lo==hi { return w.format.typing.? or_else deck.character_at(f.format,max(0,lo-1)),false }
	value=deck.character_at(f.format,lo)
	for at:=lo; at<hi; {
		c,next:=deck.character_segment(f.format,at,hi)
		if k==.Family && c.family!=value.family || k==.Size && c.size!=value.size || k==.Text && c.ink!=value.ink { return value,true }
		at=next
	}
	return
}

appearance_options :: proc(w:^Window,k:Appearance,slot:int,current:string,mixed:bool) {
	a:=&w.appearance
	opts:=&a.options[slot]
	n:=0
	add :: proc(opts:^ [OPTION_CAP]dagda.Dropdown_Option,n:^int, ids:[]dagda.Object_Id,text:string) {
		for o in opts[:n^] { if o.text==text { return } }
		opts[n^]={info={id=ids[n^],role="appearance.option"},text=text}
		n^+=1
	}
	ids:=a.ids[7+slot*OPTION_CAP:][:OPTION_CAP]
	add(opts,&n,ids,"Default")
	if k==.Size {
		for text in SIZES { add(opts,&n,ids,text) }
	} else {
		for name in FAMILIES { add(opts,&n,ids,name) }
		for i in 0..<w.doc.fonts.count { add(opts,&n,ids,deck.font_name(&w.doc.fonts,i+1)) }
	}
	selected:Maybe(dagda.Object_Id)
	if !mixed { for o in opts[:n] { if o.text==current { selected=o.info.id; break } } }
	a.dropdowns[slot]={id=a.ids[int(k)],kind=.List,options=opts[:n],selected=selected,disabled=!appearance_available(w,k)}
}

appearance_elements :: proc(w:^Window,out:[]dagda.Canvas_Element) -> (n:int) {
	a:=&w.appearance
	a.dropdowns,a.pickers={},{}
	panel,open:=a.panel.?
	if w.presenting || w.sorter.active || w.file.prompt!=.None || w.toolbar_hidden && !open { return }
	p:=deck.palette(w.doc.theme)
	for k in Appearance {
		if open && k!=panel || !open && (k==.Default || !appearance_available(w,k)) { continue }
		c,mixed:=appearance_value(w,k)
		label:=APPEARANCE_NAMES[k]
		w.tooltips[len(TOOLBAR_COMMANDS)+int(k)]={id=a.ids[int(k)],text=label,command=a.menu_ids[k]}
		switch k {
		case .Family,.Size,.Default:
			slot:=k==.Default ? 2 : int(k)
			value:="Default"
			if k==.Size {
				if c.size!=0 { value=fmt.bprintf(a.value_text[:],"%.2f",f32(c.size)/100); if c.size%100==0 { value=fmt.bprintf(a.value_text[:],"%d",c.size/100) } }
			} else {
				id:=k==.Default ? w.doc.fonts.default_family : c.family
				if id!=0 { value=deck.font_name(&w.doc.fonts,id) }
				if k==.Family && w.format.typing!=nil { value=a.pending_family.? or_else value; if value=="" { value="Default" } }
			}
			appearance_options(w,k,slot,value,mixed)
			if value!="Default" { label=value }
		case .Text,.Fill,.Outline:
			slot:=int(k)-int(Appearance.Text)
			colors:=[9]dagda.Color{p.title,p.body,p.accent,p.outline,p.line,p.background,{0,0,0,255},{255,255,255,255},{}}
			names:=[9]string{"Theme title","Theme body","Accent","Accent outline","Line","Background","Black","White",k==.Fill ? "No Fill" : "No Outline"}
			count:=k==.Text ? 8 : 9
			for color,i in colors[:count] {
				a.swatches[slot][i]={info={id=a.ids[7+3*OPTION_CAP+slot*9+i],role="appearance.swatch"},name=names[i],color=color}
			}
			value:Maybe(dagda.Color)
			if k==.Text && !mixed {
				base:=p.body
				if f,_,_:=appearance_selection(w); f!=nil && f.info.role==deck.ROLE_TITLE { base=p.title }
				value=deck.ink_color(c.ink,base)
			} else if _,sh,_:=deck.find_shape(w.doc,w.box.selected); sh!=nil && k!=.Text { value=k==.Fill ? sh.fill : sh.outline }
			a.pickers[slot]={id=a.ids[int(k)],kind=.Full,swatches=a.swatches[slot][:count],value=value,alpha=k!=.Text,disabled=!appearance_available(w,k)}
		}
		if mixed { label="Mixed" }
		roles:=[6]string{"toolbar.font_family","toolbar.point_size","toolbar.text_color","toolbar.fill","toolbar.outline","design.font_chooser"}
		left:=[6]f32{784,936,1016,975,1063,0}
		width:=[6]f32{148,76,107,84,109,148}
		r:=dagda.Rect{left[k],TOOLBAR_Y,width[k],TOOLBAR_HEIGHT}
		if open { r={176,TOOLBAR_Y,180,TOOLBAR_HEIGHT} }
		out[n]={info={id=a.ids[int(k)],role=roles[k]},kind=appearance_available(w,k) ? .Button : .Label,text=label,bounds=r}
		n+=1
	}
	if open { out[n]={info={id=a.ids[6],role="appearance.done"},kind=.Button,text="Done",bounds={376,TOOLBAR_Y,84,TOOLBAR_HEIGHT}}; n+=1 }
	return
}

appearance_dropdown :: proc(data:rawptr,choice:sdlhost.Dropdown_Choice) -> sdlhost.Dropdown_Result {
	w:=(^Window)(data)
	a:=&w.appearance
	for dropdown,slot in a.dropdowns {
		if dropdown.kind==.None || dropdown.id!=choice.dropdown_id || dropdown.disabled { continue }
		k:=slot==2 ? Appearance.Default : Appearance(slot)
		actor:=action_actor(sdlhost.current_action_origin())
		for o in dropdown.options {
			if o.info.id!=choice.option_id { continue }
			name:=o.text=="Default" ? "" : o.text
			if k==.Default { if deck.set_default_font(w.doc,name,actor).err!=.None { return .Refused }; return .Accepted }
			f,lo,hi:=appearance_selection(w)
			if f==nil { return .Refused }
			target:=dagda.Action_Target{f.info.id,f.revision}
			c:=caret_character(w,f,lo)
			if k==.Family {
				if lo==hi { a.pending_family=name; w.format.typing=c }
				else if deck.edit_family(w.doc,target,lo,hi,name,actor).err!=.None { return .Refused }
			} else {
				size,_:=deck.parse_points(name)
				if lo==hi { c.size=size; w.format.typing=c }
				else if deck.edit_format(w.doc,target,{start=lo,end=hi,property=.Size,value={size=size}},actor).err!=.None { return .Refused }
			}
			return .Accepted
		}
	}
	return .Refused
}

caret_character :: proc(w:^Window,f:^deck.Field,at:int) -> deck.Character {
	return w.format.typing.? or_else deck.character_at(f.format,max(0,at-1))
}

appearance_color :: proc(data:rawptr,event:sdlhost.Color_Event) -> sdlhost.Color_Result {
	w:=(^Window)(data)
	w.appearance.preview={}
	if event.kind==.Cancel { return .Accepted }
	color,ok:=event.color.?
	if !ok { return event.kind==.Preview ? .Accepted : .Refused }
	actor:=action_actor(sdlhost.current_action_origin())
	for picker,i in w.appearance.pickers {
		if picker.kind==.None || picker.disabled || picker.id!=event.picker_id { continue }
		if event.kind==.Preview {
			id:=w.box.selected
			lo,hi:=0,0
			if i==0 {
				f:^deck.Field
				f,lo,hi=appearance_selection(w)
				if f==nil { return .Accepted }
				id=f.info.id
			}
			w.appearance.preview={id,Appearance(int(Appearance.Text)+i),lo,hi,color}
			return .Accepted
		}
		if i==0 {
			f,lo,hi:=appearance_selection(w)
			if f==nil { return .Refused }
			ink:=deck.ink_value(color)
			if lo==hi { c:=caret_character(w,f,lo); c.ink=ink; w.format.typing=c }
			else if deck.edit_format(w.doc,{f.info.id,f.revision},{start=lo,end=hi,property=.Ink,value={ink=ink}},actor).err!=.None { return .Refused }
		} else {
			_,sh,pos:=deck.find_shape(w.doc,w.box.selected)
			if sh==nil { return .Refused }
			next:=sh^
			if i==1 {
				next.fill=color
			} else {
				next.outline=color
				if color.a!=0 && next.outline_width==0 { next.outline_width=default_shape(sh.kind,w.doc.theme).outline_width }
			}
			if deck.modify_shape(w.doc,{sh.id,sh.revision},next,pos,actor).err!=.None { return .Refused }
		}
		return .Accepted
	}
	return .Refused
}
