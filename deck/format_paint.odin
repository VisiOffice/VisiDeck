package deck

import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"

// Format_Paint describes an atomic format-painter application on one field:
// optional character style (full replacement or ink-only), optional paragraph
// alignment, and optional body bullet/indent level, committed as one undo step.
Format_Paint :: struct {
	start, end:   int,
	apply_char:   bool,
	char_style:   Character,
	ink_only:     bool,
	apply_align:  bool,
	align:        dagda.Label_H_Align,
	apply_list:   bool,
	bulleted:     bool,
	indent_level: int,
}

Group_Paint_Item :: struct {
	id:          dagda.Object_Id,
	is_shape:    bool,
	shape_after: Shape,
	field_op:    Format_Paint,
	family_name: string,
}

@(private = "file")
line_list_prefix_len :: proc(line: string) -> int {
	spaces := 0
	for spaces < len(line) && line[spaces] == ' ' {
		spaces += 1
	}
	for marker in ([2]string{"- ", "• "}) {
		if strings.has_prefix(line[spaces:], marker) {
			return spaces + len(marker)
		}
	}
	return spaces
}

@(private = "file")
validate_paint :: proc(d: ^Deck, field: ^Field, op: Format_Paint, style: Character) -> Error {
	text := string(field.text)
	lo, hi := op.start, op.end
	if lo < 0 || hi < lo || hi > len(text) ||
	   dagda.clamp_grapheme_boundary(text, lo) != lo ||
	   dagda.clamp_grapheme_boundary(text, hi) != hi {
		return .Invalid_Position
	}
	if op.apply_align && !dagda.label_h_align_valid(op.align) {
		return .Invalid_Position
	}
	if op.apply_list && (op.indent_level < 0 || op.indent_level > 32 || field.info.role != ROLE_BODY) {
		return .Invalid_Position
	}
	if op.apply_char && !valid_character(style, d.fonts.count, require_mask = false) {
		return .Invalid_Position
	}
	return .None
}

// Build the painted text and formatting without publishing it.
build_painted_field :: proc(d: ^Deck, field: ^Field, op: Format_Paint, style: Character) -> ([]u8, Formatting, bool, Error) {
	text := string(field.text)
	lo, hi := op.start, op.end
	f: Formatting
	next_text: []u8
	f.runs.allocator, f.aligns.allocator, f.paragraphs.allocator = d.allocator, d.allocator, d.allocator
	norm_style := normalize_character(style)
	transferred := false
	defer {
		if !transferred {
			free_format(f)
			delete(next_text, d.allocator)
		}
	}

	first_para := paragraph_at(text, lo)
	last_para := paragraph_at(text, max(lo, hi - 1))

	if !op.apply_list {
		for at := 0; at < len(text); {
			cur, end := character_segment(field.format, at, len(text))
			if op.apply_char && lo < hi {
				if at < lo {
					end = min(end, lo)
				} else if at < hi {
					end = min(end, hi)
					if op.ink_only {
						cur.ink = norm_style.ink
					} else {
						cur = norm_style
					}
				}
			}
			if !add_character(&f, at, end, cur) {
				return nil, {}, false, .Alloc_Failed
			}
			at = end
		}
		for p in 0 ..= paragraph_at(text, len(text)) {
			ps := paragraph_style_at(field.format, p)
			a := alignment_at(field.format, p)
			if op.apply_align && first_para <= p && p <= last_para {
				a = op.align
				if a == .Left {
					ps.mask &~= PARA_ALIGN
					ps.align = .Inherit
				} else {
					ps.mask |= PARA_ALIGN
					ps.align = label_to_para_align(a)
				}
			}
			if ps.mask != 0 {
				if _, e := append(&f.paragraphs, Paragraph_Entry{p, ps}); e != nil {
					return nil, {}, false, .Alloc_Failed
				}
			}
			if a != .Left {
				if _, e := append(&f.aligns, dagda.Text_Paragraph_Align{p, a}); e != nil {
					return nil, {}, false, .Alloc_Failed
				}
			}
		}
		if format_equal(field.format, f) {
			return nil, {}, false, .None
		}
		storage, clone_err := clone_text(text, d.allocator)
		if clone_err != .None {
			return nil, {}, false, clone_err
		}
		next_text = storage
		transferred = true
		return next_text, f, true, .None
	}

	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)

	i := 0
	para := 0
	for {
		line_end := dagda.line_end_offset(text, i)
		has_nl := line_end < len(text)
		seg_end := has_nl ? line_end + 1 : line_end
		dest_line_start := strings.builder_len(b)

		if first_para <= para && para <= last_para {
			line := text[i:line_end]
			old_prefix := line_list_prefix_len(line)
			for _ in 0 ..< op.indent_level * 2 {
				strings.write_byte(&b, ' ')
			}
			if op.bulleted {
				strings.write_string(&b, "- ")
			}
			new_prefix_len := strings.builder_len(b) - dest_line_start
			content_src := i + old_prefix
			strings.write_string(&b, text[content_src:seg_end])

			if new_prefix_len > 0 {
				prefix_style := character_at(field.format, min(content_src, line_end))
				if op.apply_char && lo < hi && lo <= i && hi >= content_src {
					if op.ink_only {
						prefix_style.ink = norm_style.ink
					} else {
						prefix_style = norm_style
					}
				}
				if !add_character(&f, dest_line_start, dest_line_start + new_prefix_len, prefix_style) {
					return nil, {}, false, .Alloc_Failed
				}
			}

			dest_content := dest_line_start + new_prefix_len
			it := utf8.decode_grapheme_iterator_make(text[content_src:seg_end])
			for {
				cluster, g, ok := utf8.decode_grapheme_iterate(&it)
				if !ok {
					break
				}
				src := content_src + g.byte_index
				dst := dest_content + g.byte_index
				c := character_at(field.format, src)
				if op.apply_char && lo < hi && src >= lo && src < hi {
					if op.ink_only {
						c.ink = norm_style.ink
					} else {
						c = norm_style
					}
				}
				if !add_character(&f, dst, dst + len(cluster), c) {
					return nil, {}, false, .Alloc_Failed
				}
			}
		} else {
			strings.write_string(&b, text[i:seg_end])
			shift := dest_line_start - i
			for at := i; at < seg_end; {
				cur, end := character_segment(field.format, at, seg_end)
				if !add_character(&f, at + shift, end + shift, cur) {
					return nil, {}, false, .Alloc_Failed
				}
				at = end
			}
		}

		ps := paragraph_style_at(field.format, para)
		a := alignment_at(field.format, para)
		if op.apply_align && first_para <= para && para <= last_para {
			a = op.align
			if a == .Left {
				ps.mask &~= PARA_ALIGN
				ps.align = .Inherit
			} else {
				ps.mask |= PARA_ALIGN
				ps.align = label_to_para_align(a)
			}
		}
		if ps.mask != 0 {
			if _, e := append(&f.paragraphs, Paragraph_Entry{para, ps}); e != nil {
				return nil, {}, false, .Alloc_Failed
			}
		}
		if a != .Left {
			if _, e := append(&f.aligns, dagda.Text_Paragraph_Align{para, a}); e != nil {
				return nil, {}, false, .Alloc_Failed
			}
		}

		if !has_nl {
			break
		}
		i = seg_end
		para += 1
	}

	built := strings.to_string(b)
	if built == text && format_equal(field.format, f) {
		return nil, {}, false, .None
	}
	storage, clone_err := clone_text(built, d.allocator)
	if clone_err != .None {
		return nil, {}, false, clone_err
	}
	next_text = storage
	transferred = true
	return next_text, f, true, .None
}

// Apply character, paragraph alignment, and optional body list formatting to a
// field in one undo step.
paint_format :: proc(d: ^Deck, target: dagda.Action_Target, op: Format_Paint, actor: Actor, family_name := "", apply := true) -> Commit_Result {
	field, err := resolve(d, target)
	if err != .None {
		return {err = err, revision = field != nil ? field.revision : 0}
	}
	prev_fonts := d.fonts
	style := op.char_style
	if op.apply_char && !op.ink_only && family_name != "" {
		fid, ok := intern_font(&d.fonts, family_name)
		if !ok {
			d.fonts = prev_fonts
			return {err = .Invalid_Text, revision = field.revision}
		}
		style.family = fid
	}
	if check := validate_paint(d, field, op, style); check != .None {
		d.fonts = prev_fonts
		return {err = check, revision = field.revision}
	}
	if !apply {
		d.fonts = prev_fonts
		return {revision = field.revision}
	}
	storage, next_fmt, changed, build_err := build_painted_field(d, field, op, style)
	if build_err != .None || !changed {
		d.fonts = prev_fonts
		return {err = build_err, revision = field.revision}
	}
	res := commit_field(d, field, storage, field.rect, false, actor, next_fmt)
	if !res.changed {
		d.fonts = prev_fonts
	}
	return res
}

// Apply format-painter edits to multiple objects on one slide in one undo step.
group_paint :: proc(d: ^Deck, slide: Slide_Id, items: []Group_Paint_Item, actor: Actor) -> Commit_Result {
	if slide_by_id(d, slide) == nil {
		return {err = .Unknown_Slide}
	}
	prev_fonts := d.fonts
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	for item in items {
		if item.is_shape {
			owner, sh, _ := find_shape(d, item.id)
			if sh == nil || owner.id != slide {
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = .Unknown_Object}
			}
			after := normalize_shape_colors(item.shape_after)
			if !valid_shape(after, allow_inherit_zero = false) || after.id != sh.id || after.kind != sh.kind || after.image != sh.image {
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = .Invalid_Position}
			}
			if shape_equal(after, sh^, ignore_revision = true) {
				continue
			}
			cloned_after, aerr := clone_shape(after, d.allocator)
			if aerr != .None {
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = aerr}
			}
			cloned_expected, eerr := clone_shape(sh^, d.allocator)
			if eerr != .None {
				free_shape(cloned_after, d.allocator)
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = eerr}
			}
			if _, e := append(&g.items, Object_Edit{id = item.id, kind = .Shape, shape = cloned_after, expected_shape = cloned_expected}); e != nil {
				free_shape(cloned_after, d.allocator)
				free_shape(cloned_expected, d.allocator)
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = .Alloc_Failed}
			}
		} else {
			owner, f := field_by_id(d, item.id)
			if f == nil || owner.id != slide {
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = .Unknown_Object}
			}
			style := item.field_op.char_style
			if item.field_op.apply_char && !item.field_op.ink_only && item.family_name != "" {
				fid, ok := intern_font(&d.fonts, item.family_name)
				if !ok {
					free_group(d, g)
					d.fonts = prev_fonts
					return {err = .Invalid_Text}
				}
				style.family = fid
			}
			if check := validate_paint(d, f, item.field_op, style); check != .None {
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = check}
			}
			storage, next_fmt, changed, build_err := build_painted_field(d, f, item.field_op, style)
			if build_err != .None {
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = build_err}
			}
			if !changed {
				continue
			}
			edit := Object_Edit{id = item.id, hash = field_hash(f), format = next_fmt}
			if string(storage) == string(f.text) {
				delete(storage, d.allocator)
				edit.kind = .Format
			} else {
				edit.kind = .Paint
				edit.text = storage
			}
			if _, e := append(&g.items, edit); e != nil {
				free_format(edit.format)
				delete(edit.text, d.allocator)
				free_group(d, g)
				d.fonts = prev_fonts
				return {err = .Alloc_Failed}
			}
		}
	}
	res := commit_group(d, g, actor)
	if !res.changed {
		d.fonts = prev_fonts
	}
	return res
}
