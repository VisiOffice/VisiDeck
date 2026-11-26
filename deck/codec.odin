// Saving and loading a deck.
//
// The codec turns a deck into bytes and back. It reads and writes
// memory only: files, browser storage and transport belong to the
// caller. It reads and writes one byte at a time, so the same bytes
// come out on every target, native or js_wasm32.
//
// Format version 1. All integers are little-endian.
//
//	offset  size  field
//	0       8     magic, the bytes "VISIDECK"
//	8       4     format version (u32), 1
//	12      4     slide count (u32)
//	16      ...   one slide record per slide, in presentation order:
//	                8  slide ID (u64)
//	                8  title ID (u64)
//	                4  title length in bytes (u32)
//	                n  title text, UTF-8, not terminated
//	end-4   4     CRC-32 (IEEE) of every byte before it (u32)
//
// A slide record holds exactly one title, whose role is ROLE_TITLE.
// Nothing else is stored.
//
// What a document keeps: slide order, slide IDs, title IDs and the
// exact bytes of every title.
//
// What it does not keep:
//
//   - Revisions. A revision orders changes within one open deck. See
//     load for the revisions a loaded deck starts with.
//   - Undo history and authors. A loaded deck has nothing to undo.
//   - Observers. They belong to the open deck, not to the document.
//
// A reader accepts a document only if all of this holds: the magic and
// version match, the slide count is SLIDE_COUNT, the checksum matches,
// the document ends exactly where its records say it does, every ID is
// non-zero and appears once (slide IDs and title IDs share one space,
// as they do in init), and every title is valid UTF-8.
package deck

import "core:hash"
import "core:unicode/utf8"
import "dagda:dagda"

FORMAT_MAGIC :: "VISIDECK"
FORMAT_VERSION :: 1

FORMAT_HEADER_SIZE :: len(FORMAT_MAGIC) + 4 + 4
FORMAT_SLIDE_FIXED_SIZE :: 8 + 8 + 4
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
	// The document holds a number of slides this model cannot hold.
	Unsupported_Slide_Count,
	// An ID is zero.
	Invalid_Id,
	// An ID appears more than once.
	Duplicate_Id,
	// A title is not valid UTF-8.
	Invalid_Text,
	// A title is too long for the format's 32-bit length.
	Text_Too_Long,
	// The whole document would be larger than a buffer can be on this
	// target, although every title fits the format.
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

// document_size is the exact size of a version 1 document whose
// titles have the given lengths in bytes. It reports Text_Too_Long when
// a length does not fit the format's 32-bit field, and
// Document_Too_Large when the total is more than limit. The default
// limit is the largest buffer the target can describe, which on
// js_wasm32 is smaller than two titles the format itself allows.
document_size :: proc(lengths: [SLIDE_COUNT]int, limit := max(int)) -> (size: int, err: Codec_Error) {
	// Each length is checked first, so the 64-bit sum cannot wrap.
	total := u64(FORMAT_HEADER_SIZE + FORMAT_CHECKSUM_SIZE)
	for length in lengths {
		if length < 0 || u64(length) > u64(max(u32)) {
			return 0, .Text_Too_Long
		}
		total += u64(FORMAT_SLIDE_FIXED_SIZE) + u64(length)
	}
	if limit < 0 || total > u64(limit) {
		return 0, .Document_Too_Large
	}
	return int(total), .None
}

// saved_size is the exact number of bytes save and save_into write for
// the deck as it is now, or the reason the deck cannot be saved.
saved_size :: proc(deck: ^Deck) -> (size: int, err: Codec_Error) {
	lengths: [SLIDE_COUNT]int
	for &slide, i in deck.slides {
		lengths[i] = len(slide.title.text)
	}
	return document_size(lengths)
}

// save_into writes the deck's document into dst and returns the number
// of bytes written, which is saved_size. The deck is not changed. The
// sizes are checked before anything is written: on an error dst is
// untouched.
save_into :: proc(deck: ^Deck, dst: []u8) -> (written: int, err: Codec_Error) {
	size := saved_size(deck) or_return
	if len(dst) < size {
		return 0, .Buffer_Too_Small
	}
	at := copy(dst, FORMAT_MAGIC)
	at = put_u32(dst, at, FORMAT_VERSION)
	at = put_u32(dst, at, SLIDE_COUNT)
	for id in deck.order {
		slide := slide_by_id(deck, id)
		at = put_u64(dst, at, u64(slide.id))
		at = put_u64(dst, at, u64(slide.title.info.id))
		at = put_u32(dst, at, u32(len(slide.title.text)))
		at += copy(dst[at:], slide.title.text)
	}
	at = put_u32(dst, at, hash.crc32(dst[:at]))
	return at, .None
}

// save returns the deck's document in a new buffer the caller owns and
// releases with delete(data, allocator). The deck is not changed, and
// saving does not advance any revision. The sizes are checked before
// anything is allocated.
save :: proc(deck: ^Deck, allocator := context.allocator) -> (data: []u8, err: Codec_Error) {
	size := saved_size(deck) or_return
	storage, alloc_err := make([]u8, size, allocator)
	if alloc_err != nil {
		return nil, .Alloc_Failed
	}
	written, save_err := save_into(deck, storage)
	if save_err != .None {
		delete(storage, allocator)
		return nil, save_err
	}
	return storage[:written], .None
}

Saved_Slide :: struct {
	slide: Slide_Id,
	title: dagda.Object_Id,
	text:  []u8,
}

// parse checks a whole document and returns its slides in presentation
// order. The texts point into data. Nothing is allocated.
parse :: proc(data: []u8) -> (slides: [SLIDE_COUNT]Saved_Slide, err: Codec_Error) {
	magic := FORMAT_MAGIC
	magic_len := min(len(data), len(magic))
	if string(data[:magic_len]) != magic[:magic_len] {
		return {}, .Not_A_Deck
	}
	if len(data) < len(FORMAT_MAGIC) + 4 {
		return {}, .Truncated
	}
	// The version is checked before anything else is read, because a
	// later version may lay out the rest differently.
	if get_u32(data, len(FORMAT_MAGIC)) != FORMAT_VERSION {
		return {}, .Unsupported_Version
	}
	if len(data) < FORMAT_HEADER_SIZE {
		return {}, .Truncated
	}
	count := get_u32(data, len(FORMAT_MAGIC) + 4)

	// Walk the records to find where the document should end, for any
	// slide count, so that damage is reported as damage.
	at := FORMAT_HEADER_SIZE
	for _ in 0 ..< count {
		if len(data) - at < FORMAT_SLIDE_FIXED_SIZE {
			return {}, .Truncated
		}
		text_len := u64(get_u32(data, at + 16))
		at += FORMAT_SLIDE_FIXED_SIZE
		if u64(len(data) - at) < text_len {
			return {}, .Truncated
		}
		at += int(text_len)
	}
	if len(data) - at < FORMAT_CHECKSUM_SIZE {
		return {}, .Truncated
	}
	if len(data) - at > FORMAT_CHECKSUM_SIZE || get_u32(data, at) != hash.crc32(data[:at]) {
		return {}, .Corrupt
	}
	if count != SLIDE_COUNT {
		return {}, .Unsupported_Slide_Count
	}

	at = FORMAT_HEADER_SIZE
	for &saved in slides {
		saved.slide = Slide_Id(get_u64(data, at))
		saved.title = dagda.Object_Id(get_u64(data, at + 8))
		text_len := int(get_u32(data, at + 16))
		at += FORMAT_SLIDE_FIXED_SIZE
		saved.text = data[at:][:text_len]
		at += text_len
	}
	ids: [2 * SLIDE_COUNT]u64
	for saved, i in slides {
		ids[2 * i] = u64(saved.slide)
		ids[2 * i + 1] = u64(saved.title)
	}
	for id, i in ids {
		if id == 0 {
			return {}, .Invalid_Id
		}
		for j in 0 ..< i {
			if ids[j] == id {
				return {}, .Duplicate_Id
			}
		}
	}
	for saved in slides {
		if !utf8.valid_string(string(saved.text)) {
			return {}, .Invalid_Text
		}
	}
	return slides, .None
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
//   - Slides, their order, their IDs, their title IDs and their text
//     are the document's.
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
load :: proc(deck: ^Deck, data: []u8, allocator := context.allocator) -> Codec_Error {
	saved, err := parse(data)
	if err != .None {
		return err
	}
	is_open := deck.allocator.procedure != nil
	alloc := is_open ? deck.allocator : allocator

	texts: [SLIDE_COUNT][]u8
	for slide, i in saved {
		storage, alloc_err := make([]u8, len(slide.text), alloc)
		if alloc_err != nil {
			for j in 0 ..< i {
				delete(texts[j], alloc)
			}
			return .Alloc_Failed
		}
		copy(storage, slide.text)
		texts[i] = storage
	}

	// Nothing below can fail.
	if is_open {
		for &slide in deck.slides {
			delete(slide.title.text, alloc)
		}
		for change in deck.history {
			delete(change.before, alloc)
		}
		clear(&deck.history)
	} else {
		deck.allocator = alloc
		deck.history = make([dynamic]Change, 0, 0, alloc)
	}
	deck.revision += 1
	for slide, i in saved {
		deck.slides[i] = {
			id = slide.slide,
			title = {info = {id = slide.title, role = ROLE_TITLE}, revision = deck.revision, text = texts[i]},
		}
		deck.order[i] = slide.slide
	}
	return .None
}
