package deck

import "core:unicode/utf8"
import "dagda:dagda"

MAX_FAMILIES :: 64
Family_Name :: struct { bytes: [MAX_NAME_BYTES]u8, length: u8 }
Font_Table :: struct { names: [MAX_FAMILIES]Family_Name, count, default_family: u8 }

font_name :: proc(table: ^Font_Table, index: u8) -> string {
	if index == 0 || index > table.count { return "" }
	name := &table.names[index-1]
	return string(name.bytes[:name.length])
}

intern_font :: proc(table: ^Font_Table, name: string) -> (u8, bool) {
	if name == "" { return 0, true }
	if len(name)>len(Family_Name{}.bytes) || !utf8.valid_string(name) { return 0, false }
	for c in name { if c < 32 || c == 127 || c == 0xfffe || c == 0xffff { return 0, false } }
	for i in 0..<table.count { if font_name(table,i+1)==name { return i+1,true } }
	if table.count == MAX_FAMILIES { return 0,false }
	entry := &table.names[table.count]
	entry.length = u8(copy(entry.bytes[:], transmute([]u8)name))
	table.count += 1
	return table.count,true
}

set_default_font :: proc(d: ^Deck, name: string, actor: Actor) -> Commit_Result {
	table := d.fonts
	id, ok := intern_font(&table, name)
	if !ok { return {err=.Invalid_Text} }
	old := table.default_family
	if id == old { return {revision=d.revision} }
	if reserve(&d.history,len(d.history)+1)!=nil || !reserve_undo_entry(d) { return {err=.Alloc_Failed} }
	d.fonts = table
	clear_redo(d, actor.author)
	record_font(d,{old,id},actor,.Commit)
	return {revision=d.revision, changed=true}
}

record_font :: proc(d: ^Deck, pair: [2]u8, actor: Actor, kind: Change_Kind) {
	d.revision += 1
	old_fam, new_fam: u8
	if kind == .Undo {
		old_fam, new_fam = pair[1], pair[0]
		d.fonts.default_family = pair[0]
		append(&d.redo,Redo_Entry{kind=.Default_Font, actor=actor,font=pair})
	} else {
		old_fam, new_fam = pair[0], pair[1]
		d.fonts.default_family = pair[1]
		append(&d.history,Change{kind=.Default_Font, actor=actor,font=pair,before_revision=d.revision-1,after_revision=d.revision})
	}
	if len(d.masters) > 0 {
		m := &d.masters[0]
		if m.major_font == old_fam { m.major_font = new_fam }
		if m.minor_font == old_fam { m.minor_font = new_fam }
		// A master edit's undo snapshot predates this: make it conflict.
		m.revision = d.revision
	}
	for slide in d.order[:d.count] { slide_by_id(d,slide).layer_revision=d.revision }
	notify(d,{kind=kind,actor=actor,deck_revision=d.revision})
}

replay_font :: proc(d: ^Deck, index:int, actor:Actor, undoing:bool) -> Undo_Result {
	pair := undoing ? d.history[index].font : d.redo[index].font
	if d.fonts.default_family != pair[int(undoing)] { return {err=undoing ? .Undo_Conflict : .Redo_Conflict} }
	if undoing { ordered_remove(&d.history,index) } else {
		if reserve(&d.history,len(d.history)+1)!=nil { return {err=.Alloc_Failed} }
		ordered_remove(&d.redo,index)
	}
	record_font(d,pair,actor,undoing ? .Undo : .Redo)
	return {revision=d.revision}
}

font_bytes :: proc(t: ^Font_Table) -> int {
	if t.count==0 { return 0 }
	n := 6
	for &name in t.names[:t.count] { n += 1+int(name.length) }
	return n
}

write_fonts :: proc(dst:[]u8, at:int, t:^Font_Table) -> int {
	if t.count==0 { return at }
	p := at+2
	dst[at],dst[at+1] = t.count,t.default_family
	for &name in t.names[:t.count] {
		dst[p] = name.length
		p += 1
		p += copy(dst[p:],name.bytes[:name.length])
	}
	return put_u32(dst,p,u32(p-at))
}

read_fonts :: proc(data:[]u8,t:^Font_Table) -> bool {
	if len(data)<2 || data[0]==0 || data[0]>MAX_FAMILIES || data[1]>data[0] { return false }
	p := 2
	for i in 0..<data[0] {
		if p==len(data) { return false }
		n := int(data[p])
		p += 1
		if n==0 || n>len(data)-p { return false }
		id,ok := intern_font(t,string(data[p:p+n]))
		if !ok || id!=i+1 { return false }
		p += n
	}
	t.default_family = data[1]
	return p==len(data)
}

edit_family :: proc(d:^Deck, target:dagda.Action_Target, lo,hi:int, name:string, actor:Actor, apply:=true) -> Commit_Result {
	previous := d.fonts
	id,ok := intern_font(&d.fonts,name)
	if !ok { return {err=.Invalid_Text} }
	result := edit_format(d,target,{start=lo,end=hi,property=.Family,value={family=id}},actor,apply)
	if !result.changed { d.fonts = previous }
	return result
}

parse_points :: proc(text:string) -> (u16,bool) {
	if len(text)==0 { return 0,false }
	whole,frac,digits := 0,0,0
	dot := false
	for c,i in text {
		if c=='.' && i>0 && !dot { dot=true; continue }
		if c<'0' || c>'9' { return 0,false }
		if dot { digits+=1; if digits>2 { return 0,false }; frac=10*frac+int(c-'0') }
		else { whole=10*whole+int(c-'0'); if whole>400 { return 0,false } }
	}
	if dot && digits==0 { return 0,false }
	n := 100*whole + (digits==1 ? frac*10 : frac)
	return u16(n),n>0 && n<=40000
}
