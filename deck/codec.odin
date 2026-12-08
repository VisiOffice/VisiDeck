// Saving and loading a deck.
//
// The codec turns a deck into bytes and back. It reads and writes
// memory only: files, browser storage and transport belong to the
// caller. It reads and writes one byte at a time, so the same bytes
// come out on every target, native or js_wasm32.
//
// Format version 10 (see docs/format-v10.md and v10_codec.odin) uses a
// sectioned container (`SLSZ`, `FONT`, `MSTR`, `HDRF`, `SLDS`, `gude`, `ASET`)
// with per-record extension blocks and a trailing IEEE CRC-32. Save always
// writes v10, including synthesized masters/layouts and migrated IDs.
//
// Legacy versions v1–v9 remain readable and migrate to a single synthesized
// master with the four built-in layouts:
//
//	offset  size  field (v1–v9)
//	0       8     magic, the bytes "VISIDECK"
//	8       4     format version (u32), 1..9
//	12      4     slide count (u32)
//	16      ...   one slide record per slide, in presentation order:
//	                8  slide ID (u64)
//	                8  title ID (u64)
//	                4  title length in bytes (u32)
//	                n  title text, UTF-8, not terminated
//	                8  body ID (u64)
//	                4  body length in bytes (u32)
//	                m  body text, UTF-8, not terminated
//	               32  title then body rectangle (x, y, width, height as signed i32 EMU)
//	                8  notes ID (u64)
//	                4  notes length in bytes (u32)
//	                k  notes text in UTF-8
//	                1  layout preset (v5), independent of the stored rectangles
//	                4  shape count (low 30 bits), followed by that many SHAPE_RECORD_SIZE records
//	                ... if bit 31 is set, three formatting tables (see format_codec.odin)
//	                ... if bit 30 is set, independent text boxes and layer IDs (see layer_codec.odin)
//	                ... after all slides, one length-prefixed asset per distinct image hash
//	                ... optional v9 font table (marked by bit 7 of the theme byte)
//	end-5   1     deck theme (v6 onward)
//	end-4   4     CRC-32 (IEEE) of every byte before it (u32)
//
// v2 records end after the body. v1 records end after the title.
// Older documents acquire default geometry and empty notes when loaded.
// v1–v4 slides receive the Title and Content preset for Reset.
//
// The reader accepts MIN_SLIDES through MAX_SLIDES (1 to 200).
// The record layout is independent of those limits. Older readers
// that require two slides reject a one-slide file with
// Unsupported_Slide_Count, just as smaller readers reject large decks.
//
// A document preserves slide order, all object IDs, box geometry and UTF-8 text.
//
// What it does not keep:
//
//   - Revisions. A revision orders changes within one open deck. See
//     load for the revisions a loaded deck starts with.
//   - Undo history and authors. A loaded deck has nothing to undo.
//   - Observers. They belong to the open deck, not to the document.
//
// A reader accepts a document only if all of this holds: the magic
// matches, the version is supported, the slide count is in range, the
// checksum matches, the document ends exactly where its records say it
// does, every ID is unique and non-zero, text is valid UTF-8 and each
// rectangle intersects the slide.
package deck

import "core:hash"
import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

FORMAT_MAGIC :: "VISIDECK"
// v3 introduced text geometry and notes. v4 added shapes and pictures. v5 adds the layout preset.
// v10 introduces sectioned container, masters, layouts, multi-placeholders, backgrounds, art, footers, guides, locks, shape text.
FORMAT_VERSION :: FORMAT_VERSION_V10
FORMAT_THEME_SIZE :: 1
FORMAT_VERSION_9 :: 9
FORMAT_VERSION_2 :: 2
FORMAT_VERSION_1 :: 1

FORMAT_HEADER_SIZE :: len(FORMAT_MAGIC) + 4 + 4
// The fixed part of a slide record: everything apart from text bytes.
FORMAT_SLIDE_FIXED_SIZE :: FORMAT_SLIDE_FIXED_SIZE_2 + 32 + FORMAT_BODY_FIXED_SIZE + 4 + 1
FORMAT_SLIDE_FIXED_SIZE_2 :: FORMAT_SLIDE_FIXED_SIZE_1 + FORMAT_BODY_FIXED_SIZE
// The same in version 1, which is also where a version 2 record's
// title text starts.
FORMAT_SLIDE_FIXED_SIZE_1 :: 8 + 8 + 4
FORMAT_BODY_FIXED_SIZE :: 8 + 4
FORMAT_CHECKSUM_SIZE :: 4

Codec_Error :: enum {
	None,
	// The bytes do not start with FORMAT_MAGIC.
	Not_A_Deck,
	// The format version is one this reader does not know.
	Unsupported_Version,
	// The document ends before its header, a slide record or its
	// checksum is complete.
	Truncated,
	// The checksum does not match, or bytes follow the checksum.
	Corrupt,
	// The document holds a number of slides this model cannot hold:
	// fewer than MIN_SLIDES or more than this build's MAX_SLIDES.
	Unsupported_Slide_Count,
	// An ID is zero.
	Invalid_Id,
	// An ID appears more than once.
	Duplicate_Id,
	// A title or a body is not valid UTF-8.
	Invalid_Text,
	// A title or a body is too long for the format's 32-bit length.
	Text_Too_Long,
	// The whole document would be larger than a buffer can be on this
	// target, although every text fits the format.
	Document_Too_Large,
	// save_into was given too small a buffer.
	Buffer_Too_Small,
	Alloc_Failed,
}

put_u32 :: proc(dst: []u8, at: int, value: u32) -> int {
	for i in 0 ..< 4 {
		dst[at + i] = u8(value >> (8 * uint(i)))
	}
	return at + 4
}

put_u64 :: proc(dst: []u8, at: int, value: u64) -> int {
	for i in 0 ..< 8 {
		dst[at + i] = u8(value >> (8 * uint(i)))
	}
	return at + 8
}

get_u32 :: proc(src: []u8, at: int) -> u32 {
	value: u32
	for i in 0 ..< 4 {
		value |= u32(src[at + i]) << (8 * uint(i))
	}
	return value
}

get_u64 :: proc(src: []u8, at: int) -> u64 {
	value: u64
	for i in 0 ..< 8 {
		value |= u64(src[at + i]) << (8 * uint(i))
	}
	return value
}

// document_size is the exact size of an unstyled, shape-free default-master
// version 10 document with one slide per given length, each the length of that
// slide's title in bytes. Optional body and notes lengths follow the same order.
document_size :: proc(lengths: []int, limit := max(int), bodies: []int = nil, notes: []int = nil) -> (size: int, err: Codec_Error) {
	if len(lengths) < MIN_SLIDES || len(lengths) > MAX_SLIDES || (bodies != nil && len(bodies) != len(lengths)) || (notes != nil && len(notes) != len(lengths)) {
		return 0, .Unsupported_Slide_Count
	}
	// Each length is checked first, so the 64-bit sum cannot wrap.
	// Header(16) + MSTR section + SLDS section header(8) + slides + CRC(4).
	total := u64(FORMAT_HEADER_SIZE + v10_default_mstr_section_size() + 8 + FORMAT_CHECKSUM_SIZE)
	for length in lengths {
		if length < 0 || u64(length) > u64(max(u32)) {
			return 0, .Text_Too_Long
		}
		total += u64(FORMAT_V10_SLIDE_FIXED_SIZE) + u64(length)
	}
	for fields in ([2][]int{bodies, notes}) {
		for length in fields {
			if length < 0 || u64(length) > u64(max(u32)) {
				return 0, .Text_Too_Long
			}
			total += u64(length)
		}
	}
	if limit < 0 || total > u64(limit) {
		return 0, .Document_Too_Large
	}
	return int(total), .None
}

// saved_size is the exact number of bytes save and save_into write for
// the deck as it is now, or the reason the deck cannot be saved.
saved_size :: proc(deck: ^Deck) -> (size: int, err: Codec_Error) {
	used := live_picture_hashes(deck) or_return
	defer delete(used)
	return saved_size_with_pictures(deck, used)
}

saved_size_with_pictures :: proc(deck: ^Deck, used: map[Image_Hash]bool, defer_validation := false) -> (size: int, err: Codec_Error) {
	return v10_saved_size_with_pictures(deck, used, defer_validation)
}

// save_into writes the deck's document into dst and returns the number
// of bytes written, which is saved_size. The deck is not changed. The
// sizes are checked before anything is written: on an error dst is
// untouched.
save_into :: proc(deck: ^Deck, dst: []u8) -> (written: int, err: Codec_Error) {
	used := live_picture_hashes(deck) or_return
	defer delete(used)
	size := saved_size_with_pictures(deck, used) or_return
	if len(dst) < size {
		return 0, .Buffer_Too_Small
	}
	write_document_payload(deck, dst[:size], used)
	finish_save_snapshot(dst[:size])
	return size, .None
}

// Capture an owned snapshot while the deck is stable. The caller may finish
// its checksum on another thread and must delete the buffer after use.
save_snapshot :: proc(deck: ^Deck, allocator := context.allocator) -> (data: []u8, err: Codec_Error) {
	used := live_picture_hashes(deck) or_return
	defer delete(used)
	size := saved_size_with_pictures(deck, used) or_return
	data = non_zero_make([]u8, size, allocator) or_else nil
	if data == nil { return nil, .Alloc_Failed }
	write_document_payload(deck, data, used)
	return data, .None
}

Staged_Picture :: struct {
	picture: Picture,
	destination: []u8,
	was_pending: bool,
}

// Capture mutable slide records on the owning thread. The writer can then
// fill the reserved asset slots from their immutable bytes and seal the CRC.
// The deck allocator must stay alive until release_staged_save.
Staged_Save :: struct {
	data: []u8,
	pictures: [dynamic]Staged_Picture,
	allocator: mem.Allocator,
}

stage_save :: proc(d: ^Deck, allocator := context.allocator) -> (s: Staged_Save, err: Codec_Error) {
	used := live_picture_hashes(d) or_return
	defer delete(used)
	size := saved_size_with_pictures(d, used, defer_validation=true) or_return
	s.allocator, s.pictures.allocator = allocator, allocator
	if reserve(&s.pictures, len(used)) != nil { return {}, .Alloc_Failed }
	for &pic in d.pictures {
		if !used[pic.hash] { continue }
		held, hold_err := retain_picture(&pic, d.allocator)
		if hold_err != .None {
			release_staged_save(&s)
			return {}, hold_err
		}
		append(&s.pictures, Staged_Picture{picture=held, was_pending=held.validation == .Pending})
	}
	s.data = non_zero_make([]u8, size, allocator) or_else nil
	if s.data == nil { release_staged_save(&s); return {}, .Alloc_Failed }
	write_document_payload(d, s.data, used, s.pictures[:])
	return s, .None
}

finish_staged_save :: proc(s: ^Staged_Save) -> Codec_Error {
	for &entry in s.pictures {
		if !verify_picture(&entry.picture) { return .Corrupt }
		copy(entry.destination, entry.picture.bytes)
	}
	finish_save_snapshot(s.data)
	return .None
}

// Call on the owning thread once the writer has finished, also on failure.
release_staged_save :: proc(s: ^Staged_Save) {
	for entry in s.pictures { release_picture(entry.picture, entry.picture.owners.allocator) }
	delete(s.pictures)
	delete(s.data, s.allocator)
	s^ = {}
}

// In test suites, acceptance builds, and debug builds, every finalized v10 save
// is reparsed with the v10 reader so any writer/model mismatch fails loudly.
VERIFY_V10_SAVE :: #config(VISIDECK_VERIFY_SAVE, ODIN_TEST || ODIN_DEBUG || #config(VISIDECK_TEST_ADD_SLIDE, false))

finish_save_snapshot :: proc(data: []u8) {
	at := len(data) - FORMAT_CHECKSUM_SIZE
	put_u32(data, at, hash.crc32(data[:at]))
	when VERIFY_V10_SAVE {
		_, parse_err := parse_v10(data, .On_Use)
		if parse_err != .Alloc_Failed {
			assert(parse_err == .None, "v10 writer produced bytes rejected by parse_v10")
		}
	}
}

@(private = "file")
write_document_payload :: proc(deck: ^Deck, dst: []u8, used: map[Image_Hash]bool, staged: []Staged_Picture = nil) {
	write_v10_document_payload(deck, dst, used, staged)
}

// save returns the deck's document in a new buffer the caller owns and
// releases with delete(data, allocator). The deck is not changed, and
// saving does not advance any revision. The sizes are checked before
// anything is allocated.
save :: proc(deck: ^Deck, allocator := context.allocator) -> (data: []u8, err: Codec_Error) {
	data = save_snapshot(deck, allocator) or_return
	finish_save_snapshot(data)
	return data, .None
}

// One slide of a parsed document. body is zero and body_text empty for
// a slide of a version 1 document, which has no body to name.
Saved_Slide :: struct {
	version:u32,
	family_count:u8,
	font_data:[]u8,
	formats: [3][]u8,
	extension: []u8,
	layout: Slide_Layout,
	shapes, assets: []u8,
	slide:     Slide_Id,
	title:     dagda.Object_Id,
	text:      []u8,
	body:      dagda.Object_Id,
	body_text: []u8,
	notes: dagda.Object_Id,
	notes_text: []u8,
	title_rect, body_rect: Box_Rect,
}

// parse checks a whole document, of version 1 through 9, and returns its
// slides in presentation order: the first count entries of slides. The
// Text and shape records borrow data. Image verification uses temporary storage.
parse :: proc(data: []u8, picture_check := Picture_Check.On_Load) -> (slides: [MAX_SLIDES]Saved_Slide, count: int, err: Codec_Error) {
	magic := FORMAT_MAGIC
	magic_len := min(len(data), len(magic))
	if string(data[:magic_len]) != magic[:magic_len] {
		return {}, 0, .Not_A_Deck
	}
	if len(data) < len(FORMAT_MAGIC) + 4 {
		return {}, 0, .Truncated
	}
	// The version is checked before anything else is read, because
	// versions lay out the rest differently.
	version := get_u32(data, len(FORMAT_MAGIC))
	if version < FORMAT_VERSION_1 || version > FORMAT_VERSION {
		return {}, 0, .Unsupported_Version
	}
	if version == FORMAT_VERSION_V10 {
		sec, verr := parse_v10(data, picture_check)
		if verr != .None { return {}, 0, verr }
		return {}, sec.slide_count, .None
	}
	has_bodies := version >= FORMAT_VERSION_2
	has_layout := version >= 3
	has_shapes := version >= 4
	if len(data) < FORMAT_HEADER_SIZE {
		return {}, 0, .Truncated
	}
	declared := get_u32(data, len(FORMAT_MAGIC) + 4)

	// skip_text steps over one length-prefixed text whose length field
	// is at `at`, or reports that the document ends first.
	skip_text :: proc(data: []u8, at: int) -> (next: int, ok: bool) {
		if len(data) - at < 4 {
			return at, false
		}
		text_len := u64(get_u32(data,at))
		if u64(len(data) - at - 4) < text_len {
			return at, false
		}
		return at + 4 + int(text_len), true
	}

	// Walk the records to find where the document should end, for any
	// slide count, so that damage is reported as damage.
	at := FORMAT_HEADER_SIZE
	for _ in 0 ..< declared {
		if len(data) - at < 16 {
			return {}, 0, .Truncated
		}
		ok: bool
		at, ok = skip_text(data, at + 16)
		if !ok {
			return {}, 0, .Truncated
		}
		if has_bodies {
			if len(data) - at < 8 {
				return {}, 0, .Truncated
			}
			at, ok = skip_text(data, at + 8)
			if !ok {
				return {}, 0, .Truncated
			}
		}
		if has_layout {
			if len(data) - at < 40 {
				return {}, 0, .Truncated
			}
			at, ok = skip_text(data, at + 40)
			if !ok {
				return {}, 0, .Truncated
			}
		}
		if version >= 5 {
			if at >= len(data) { return {}, 0, .Truncated }
			if data[at] > (version >= 8 ? u8(Slide_Layout.Blank) : u8(Slide_Layout.Section_Header)) { return {}, 0, .Corrupt }
			at += 1
		}
		if has_shapes {
			if len(data)-at < 4 { return {}, 0, .Truncated }
			raw := get_u32(data,at)
			formatted := version>=7 && raw&FORMAT_PRESENT!=0
			mask := (version >= 8 ? LAYERS_PRESENT : 0) | (formatted ? FORMAT_PRESENT : 0)
			n := u64(raw &~ mask)
			if n > MAX_SLIDE_SHAPES { return {}, 0, .Document_Too_Large }
			if n * SHAPE_RECORD_SIZE > u64(len(data)-at-4) { return {}, 0, .Truncated }
			at += 4 + int(n)*SHAPE_RECORD_SIZE
			if formatted {
				begin := at
				for _ in 0..<3 {
					at,ok = format_end(data,at,version)
					if !ok { return {},0,.Truncated }
				}
				if at-begin == 24 { return {},0,.Corrupt }
			}
			if version >= 8 && raw&LAYERS_PRESENT != 0 {
				if len(data)-at<4 { return {}, 0, .Truncated }
				length := u64(get_u32(data, at))
				if length<4 || length>u64(len(data)-at-4) { return {}, 0, .Truncated }
				at += 4+int(length)
			}
		}
	}
	theme_size := version >= 6 ? FORMAT_THEME_SIZE : 0
	if len(data) - at < FORMAT_CHECKSUM_SIZE + theme_size {
		return {}, 0, .Truncated
	}
	assets: []u8
	font_data: []u8
	fonts: Font_Table
	end := len(data)-FORMAT_CHECKSUM_SIZE-theme_size
	if version >= 9 && data[end]&128 != 0 {
		if end-at < 4 { return {},0,.Corrupt }
		length := u64(get_u32(data,end-4))
		if length > u64(end-4-at) { return {},0,.Corrupt }
		font_data = data[end-4-int(length):end-4]
		if !read_fonts(font_data,&fonts) { return {},0,.Corrupt }
		end -= 4+int(length)
	}
	if has_shapes {
		assets = data[at:end]
		at = len(data)-FORMAT_CHECKSUM_SIZE-theme_size
	}
	if version >= 6 {
		if (data[at] & (version >= 9 ? 127 : 255)) > u8(Theme.Sand) { return {}, 0, .Corrupt }
		at += FORMAT_THEME_SIZE
	}
	if len(data) - at > FORMAT_CHECKSUM_SIZE || get_u32(data, at) != hash.crc32(data[:at]) {
		return {}, 0, .Corrupt
	}
	if declared < MIN_SLIDES || declared > MAX_SLIDES {
		return {}, 0, .Unsupported_Slide_Count
	}
	count = int(declared)

	at = FORMAT_HEADER_SIZE
	for &saved in slides[:count] {
		saved.version, saved.family_count = version, fonts.count
		saved.slide = Slide_Id(get_u64(data, at))
		saved.title = dagda.Object_Id(get_u64(data, at + 8))
		text_len := int(get_u32(data, at + 16))
		at += FORMAT_SLIDE_FIXED_SIZE_1
		saved.text = data[at:][:text_len]
		at += text_len
		if has_bodies {
			saved.body = dagda.Object_Id(get_u64(data, at))
			body_len := int(get_u32(data, at + 8))
			at += FORMAT_BODY_FIXED_SIZE
			saved.body_text = data[at:][:body_len]
			at += body_len
		}
		saved.title_rect, saved.body_rect = DEFAULT_TITLE_RECT, DEFAULT_BODY_RECT
		if has_layout {
			for rect in ([2]^Box_Rect{&saved.title_rect, &saved.body_rect}) {
				rect^ = {
					x = i32(get_u32(data, at)),
					y = i32(get_u32(data, at + 4)),
					width = i32(get_u32(data, at + 8)),
					height = i32(get_u32(data, at + 12)),
				}
				if !valid_rect(rect^) {
					return {}, 0, .Corrupt
				}
				at += 16
			}
			saved.notes = dagda.Object_Id(get_u64(data, at))
			length := int(get_u32(data, at + 8))
			at += FORMAT_BODY_FIXED_SIZE
			saved.notes_text = data[at:][:length]
			at += length
		}
		if version >= 5 {
			saved.layout = Slide_Layout(data[at])
			at += 1
		}
		if has_shapes {
			raw := get_u32(data,at)
			n := int(raw &~ (FORMAT_PRESENT | LAYERS_PRESENT))
			at += 4
			saved.shapes = data[at:][:n*SHAPE_RECORD_SIZE]
			at += len(saved.shapes)
			if raw&FORMAT_PRESENT!=0 {
				for &f in saved.formats {
					end,_ := format_end(data,at,version)
					f = data[at:end]
					at = end
				}
			}
			if raw&LAYERS_PRESENT != 0 {
				length := int(get_u32(data, at)); at += 4
				saved.extension = data[at: at+length]; at += length
			}
		}
	}
	slides[0].assets = assets
	ids: [MAX_IDS]u64
	n := 0
	for saved in slides[:count] {
		ids[n] = u64(saved.slide)
		ids[n + 1] = u64(saved.title)
		n += 2
		if has_bodies {
			ids[n] = u64(saved.body)
			n += 1
		}
		if has_layout {
			ids[n] = u64(saved.notes)
			n += 1
		}
	}
	for id, i in ids[:n] {
		if id == 0 {
			return {}, 0, .Invalid_Id
		}
		for j in 0 ..< i {
			if ids[j] == id {
				return {}, 0, .Duplicate_Id
			}
		}
	}
	for saved in slides[:count] {
		for text, i in ([3][]u8{saved.text, saved.body_text, saved.notes_text}) {
			if !utf8.valid_string(string(text)) { return {}, 0, .Invalid_Text }
			if e := validate_format(saved.formats[i], string(text), version, fonts.count); e != .None { return {}, 0, e }
		}
	}
	if has_shapes {
		if e := validate_shapes(slides[:count], ids[:n], assets, picture_check); e != .None { return {}, 0, e }
	}
	slides[0].font_data = font_data
	return slides, count, .None
}

// Both modes verify the CRC, SHA-256 digests and asset references. On_Use
// postpones decompressing pictures until display or serialization.
Picture_Check :: enum { On_Load, On_Use }

// The records borrow the validated bytes. Keep them alive and immutable until
// load_prepared returns. A recovery prompt can then commit exactly what it checked.
Prepared_Document :: struct {
	picture_check: Picture_Check,
	version:       u32,
	data:          []u8,
	slides:        [MAX_SLIDES]Saved_Slide,
	count:         int,
	v10:           V10_Sections,
}

prepare_load :: proc(data: []u8, picture_check := Picture_Check.On_Load) -> (doc: Prepared_Document, err: Codec_Error) {
	magic := FORMAT_MAGIC
	magic_len := min(len(data), len(magic))
	if string(data[:magic_len]) != magic[:magic_len] {
		return {}, .Not_A_Deck
	}
	if len(data) < len(FORMAT_MAGIC) + 4 {
		return {}, .Truncated
	}
	version := get_u32(data, len(FORMAT_MAGIC))
	if version < FORMAT_VERSION_1 || version > FORMAT_VERSION {
		return {}, .Unsupported_Version
	}
	if version == FORMAT_VERSION_V10 {
		sec, verr := parse_v10(data, picture_check)
		if verr != .None { return {}, verr }
		doc.version = version
		doc.v10 = sec
		doc.count = sec.slide_count
		doc.data = data
		doc.picture_check = picture_check
		return doc, .None
	}
	doc.slides, doc.count, err = parse(data, picture_check)
	if err == .None {
		doc.version = version
		doc.data = data
		doc.picture_check = picture_check
	}
	return
}

// load replaces the deck's document with the one in data. The deck may
// be zeroed (never initialised, or destroyed) or open.
//
// On any error the deck is exactly as it was: text, order, IDs,
// revisions, history and observers. data is only read, and is not
// referred to after load returns.
//
// On success:
//
//   - Slides, how many there are, their order, their IDs, their title
//     and body IDs and their text are the document's.
//   - A version 1 document has no bodies. Each slide gets an empty one,
//     and each of those an ID the document does not use: the highest
//     free ID for the first slide in presentation order, the next
//     highest free one for the second, and so on (fresh_body_id).
//     Saving the deck writes those IDs down, and from then on they are
//     the document's.
//   - Revisions restart. Loading counts as one change to the deck: the
//     deck revision advances by one, and every title starts at that new
//     revision. A zeroed deck therefore loads with every revision at 1.
//     Over an open deck, every title's revision is higher than any
//     revision the deck has reported before, so a target taken before
//     the load is always rejected as stale, or as unknown if its ID is
//     gone. It can never land on the loaded text.
//   - The undo history is empty. Changes made before the load cannot be
//     undone, and undo reports Nothing_To_Undo until a new commit.
//   - Snapshots and event text borrowed before the load are invalid.
//   - Observers stay registered. No event is emitted for the load: the
//     caller that asked for it re-reads the deck.
//
// A zeroed deck takes the given allocator. An open deck keeps its own.
load :: proc(deck: ^Deck, data: []u8, allocator := context.allocator, picture_check := Picture_Check.On_Load) -> Codec_Error {
	doc, err := prepare_load(data, picture_check)
	if err != .None { return err }
	return load_prepared(deck, &doc, allocator)
}

load_prepared :: proc(deck: ^Deck, doc: ^Prepared_Document, allocator := context.allocator) -> Codec_Error {
	if doc.count == 0 { return .Corrupt }
	if doc.version == FORMAT_VERSION_V10 {
		return load_v10_prepared(deck, doc, allocator)
	}
	data, saved, count := doc.data, doc.slides, doc.count
	is_open := deck.allocator.procedure != nil
	alloc := is_open ? deck.allocator : allocator

	// Clone all three fields before replacing the open document.
	texts: [3 * MAX_SLIDES][]u8
	for i in 0 ..< 3 * count {
		slide := &saved[i / 3]
		source := ([3][]u8{slide.text, slide.body_text, slide.notes_text})[i % 3]
		storage, alloc_err := make([]u8, len(source), alloc)
		if alloc_err != nil {
			for j in 0 ..< i {
				delete(texts[j], alloc)
			}
			return .Alloc_Failed
		}
		copy(storage, source)
		texts[i] = storage
	}
	// Bodies a version 1 document does not name get the highest free IDs.
	ids: Ids
	for slide in saved[:count] {
		ids.structural[ids.n] = u64(slide.slide)
		ids.structural[ids.n + 1] = u64(slide.title)
		ids.n += 2
		if slide.body != 0 {
			ids.bodies[ids.body_count] = u64(slide.body)
			ids.body_count += 1
		}
	}
	for &slide in saved[:count] {
		if slide.body == 0 {
			slide.body = dagda.Object_Id(fresh_body_id(&ids))
			ids.bodies[ids.body_count] = u64(slide.body)
			ids.body_count += 1
		}
	}

	for &slide in saved[:count] {
		if slide.notes == 0 {
			slide.notes = dagda.Object_Id(allocate_note_id(&ids))
		}
	}

	formats: [3*MAX_SLIDES]Formatting
	for i in 0..<3*count {
		f, e := read_format(saved[i/3].formats[i%3], alloc, saved[i/3].version)
		if e!=.None {
			for t in texts { delete(t,alloc) }
			for prior in formats[:i] { free_format(prior) }
			return e
		}
		formats[i]=f
	}
	lists: [MAX_SLIDES][dynamic]Shape
	pics: [dynamic]Picture
	shape_ids: map[u64]bool
	extras: [MAX_SLIDES]Slide
	e := load_shapes(saved[:count], alloc, deck.revision+1, doc.picture_check, &lists, &pics, &shape_ids)
	if e == .None {
		for record, i in saved[:count] {
			if record.extension == nil { continue }
			if shape_ids == nil {
				shape_ids = make(map[u64]bool, alloc)
			}
			e = decode_layers(record, &shape_ids, &extras[i], alloc, deck.revision+1)
			if e != .None { break }
		}
	}
	if e != .None {
		for &s in extras[:count] { free_text_boxes(&s, alloc) }
		delete(shape_ids)
		for list in lists { delete(list) }
		for pic in pics { release_picture(pic, alloc) }
		delete(pics)
		for text in texts { delete(text, alloc) }
		for f in formats { free_format(f) }
		return e
	}
	// Synthesize v10 master + 4 layouts for v1-v9 migration, skipping every loaded ID.
	loaded_fonts: Font_Table
	if len(saved[0].font_data) > 0 { read_fonts(saved[0].font_data, &loaded_fonts) }
	loaded_theme := Theme.Office_Light
	if get_u32(data, 8) >= 6 {
		loaded_theme = Theme(data[len(data)-FORMAT_CHECKSUM_SIZE-FORMAT_THEME_SIZE]&127)
	}
	used_ids, uerr := make(map[u64]bool, 4 * count + len(shape_ids) + 32)
	if uerr != nil {
		for &s in extras[:count] { free_text_boxes(&s, alloc) }
		delete(shape_ids)
		for list in lists { delete(list) }
		for pic in pics { release_picture(pic, alloc) }
		delete(pics)
		for text in texts { delete(text, alloc) }
		for f in formats { free_format(f) }
		return .Alloc_Failed
	}
	defer delete(used_ids)
	for slide in saved[:count] {
		used_ids[u64(slide.slide)] = true
		used_ids[u64(slide.title)] = true
		used_ids[u64(slide.body)] = true
		used_ids[u64(slide.notes)] = true
	}
	for id in shape_ids { used_ids[id] = true }

	master, merr := build_default_master(loaded_theme, loaded_fonts.default_family, deck.revision + 1, &used_ids, alloc)
	masters: [dynamic]Master
	if merr == .None {
		masters.allocator = alloc
		if reserve(&masters, 1) != nil {
			free_master(master, alloc)
			merr = .Alloc_Failed
		} else {
			append(&masters, master)
		}
	}
	if merr != .None {
		for &s in extras[:count] { free_text_boxes(&s, alloc) }
		delete(shape_ids)
		for list in lists { delete(list) }
		for pic in pics { release_picture(pic, alloc) }
		delete(pics)
		for text in texts { delete(text, alloc) }
		for f in formats { free_format(f) }
		return .Alloc_Failed
	}

	// Nothing below can fail.
	if is_open {
		for pic in deck.pictures { release_picture(pic, alloc) }
		delete(deck.pictures)
		free_masters(&deck.masters, alloc)
		free_header_footer(deck.footer, alloc)
		delete(deck.guides)
		free_unknown_sections(&deck.unknown_sections, alloc)
		delete(deck.shape_ids)
		delete(deck.retired_ids)
		deck.retired_ids = nil
		for &slide in deck.slides {
			free_text_boxes(&slide, alloc)
			for sh in slide.shapes { free_shape(sh, alloc) }
			delete(slide.shapes)
			for ph in slide.extra_placeholders { free_slide_placeholder(ph, alloc) }
			delete(slide.extra_placeholders)
			free_header_footer(slide.footer, alloc)
			for f in ([3]Field{slide.title,slide.body,slide.notes}) { free_format(f.format) }
			delete(slide.title.text, alloc)
			delete(slide.body.text, alloc)
			delete(slide.notes.text, alloc)
			delete(slide.title_name, alloc)
			delete(slide.body_name, alloc)
			delete(slide.unknown_ext, alloc)
			delete(slide.title_ext, alloc)
			delete(slide.body_ext, alloc)
		}
		clear_history(deck)
		clear_all_redo(deck)
	} else {
		deck.allocator = alloc
		deck.deleted.allocator = alloc
		deck.history = make([dynamic]Change, 0, 0, alloc)
		deck.redo = make([dynamic]Redo_Entry, 0, 0, alloc)
	}
	deck.revision += 1
	deck.slides = {}
	deck.order = {}
	deck.count = count
	deck.fonts = loaded_fonts
	deck.theme = loaded_theme
	deck.masters = masters
	deck.footer = {}
	deck.guides = nil
	deck.guides.allocator = alloc
	deck.grid_spacing = 0
	deck.slide_width = SLIDE_WIDTH_EMU
	deck.slide_height = SLIDE_HEIGHT_EMU
	deck.pictures = pics
	deck.shape_ids = shape_ids
	deck.shape_cursor = 0
	for slide, i in saved[:count] {
		if len(lists[i]) > 0 { deck.shape_cursor = 1<<48 }
		place := layout_placement(slide.layout)
		title_meta, body_meta: Placeholder_Meta
		if slide.layout == .Blank {
			title_meta = {present = len(texts[3 * i]) > 0, kind = .Title, index = 0, has_rect = true}
			body_meta = {present = len(texts[3 * i + 1]) > 0, kind = .Body, index = 1, has_rect = true}
		} else {
			title_meta = {present = true, kind = .Title, index = 0, has_rect = slide.title_rect != place.title}
			body_meta = {present = true, kind = slide.layout == .Title_Slide ? .Subtitle : .Body, index = 1, has_rect = slide.body_rect != place.body}
		}
		deck.slides[i] = {
			layer_revision     = deck.revision,
			boxes              = extras[i].boxes,
			layers             = extras[i].layers,
			layout             = slide.layout,
			layout_id          = layout_id_for_preset(deck, slide.layout),
			show_master_shapes = true,
			background         = {kind = .Inherit},
			title_meta         = title_meta,
			body_meta          = body_meta,
			shapes             = lists[i],
			id                 = slide.slide,
			title              = {info = {id = slide.title, role = ROLE_TITLE}, revision = deck.revision, format=formats[3 * i], text = texts[3 * i], rect = slide.title_rect},
			body               = {info = {id = slide.body, role = ROLE_BODY}, revision = deck.revision, format=formats[3 * i + 1], text = texts[3 * i + 1], rect = slide.body_rect},
			notes              = {info = {id = slide.notes, role = ROLE_NOTES}, revision = deck.revision, format=formats[3 * i + 2], text = texts[3 * i + 2]},
		}
		deck.order[i] = slide.slide
	}
	return .None
}
