package export_test

import "core:bytes"
import "core:hash"
import "core:testing"
import ozip "office:zip"
import deck "../../deck"
import exporter "../../export"

// Some tools write a Zip64 extra field into every local header with its
// sizes zero, while the 32-bit sizes are the real ones. Those sizes are
// not needed, so the file opens; the same package with a local header
// that disagrees with the central directory is still refused.

// with_zip64_placeholders rewrites pkg stored, each local header carrying
// a zeroed 16-byte Zip64 extra field. skew adds to the first entry's
// local uncompressed size.
@(private = "file")
with_zip64_placeholders :: proc(t: ^testing.T, pkg: []u8, skew: u32 = 0) -> []u8 {
	r, err := ozip.open(pkg)
	defer ozip.close(&r)
	if !testing.expect_value(t, err, ozip.Error.None) { return nil }
	b, central: bytes.Buffer
	defer bytes.buffer_destroy(&central)
	u16le :: proc(b: ^bytes.Buffer, v: int) { bytes.buffer_write(b, {u8(v), u8(v >> 8)}) }
	u32le :: proc(b: ^bytes.Buffer, v: u32) { bytes.buffer_write(b, {u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)}) }
	count := 0
	for e, i in ozip.entries(&r) {
		data, re := ozip.read_entry(&r, i)
		defer delete(data)
		if !testing.expect_value(t, re, ozip.Error.None) { bytes.buffer_destroy(&b); return nil }
		crc := hash.crc32(data)
		offset := u32(bytes.buffer_length(&b))
		size := u32(len(data))
		u32le(&b, 0x04034b50); u16le(&b, 45); u16le(&b, 0x0800); u16le(&b, 0); u16le(&b, 0); u16le(&b, 0x21)
		u32le(&b, crc); u32le(&b, size); u32le(&b, size + (skew if count == 0 else 0))
		u16le(&b, len(e.name)); u16le(&b, 20)
		bytes.buffer_write_string(&b, e.name)
		u16le(&b, 0x0001); u16le(&b, 16)
		for _ in 0 ..< 16 { bytes.buffer_write_byte(&b, 0) }
		bytes.buffer_write(&b, data)
		u32le(&central, 0x02014b50); u16le(&central, 45); u16le(&central, 45); u16le(&central, 0x0800); u16le(&central, 0)
		u16le(&central, 0); u16le(&central, 0x21)
		u32le(&central, crc); u32le(&central, size); u32le(&central, size)
		u16le(&central, len(e.name)); u16le(&central, 0); u16le(&central, 0); u16le(&central, 0); u16le(&central, 0)
		u32le(&central, 0); u32le(&central, offset)
		bytes.buffer_write_string(&central, e.name)
		count += 1
	}
	cd_offset := u32(bytes.buffer_length(&b))
	cd_size := u32(bytes.buffer_length(&central))
	bytes.buffer_write(&b, bytes.buffer_to_bytes(&central))
	u32le(&b, 0x06054b50); u16le(&b, 0); u16le(&b, 0); u16le(&b, count); u16le(&b, count)
	u32le(&b, cd_size); u32le(&b, cd_offset); u16le(&b, 0)
	return bytes.buffer_to_bytes(&b)
}

@(test)
zeroed_zip64_local_extras_import :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Placeholder sizes", "Still opens"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }

	rewritten := with_zip64_placeholders(t, pptx)
	defer delete(rewritten)
	back: deck.Deck
	defer deck.destroy(&back)
	if testing.expect(t, exporter.import_pptx(&back, rewritten), "zeroed Zip64 extras import") {
		testing.expect_value(t, back.count, 2)
		s := deck.slide_by_id(&back, back.order[0])
		testing.expect_value(t, string(s.placeholders[deck.TITLE_SLOT].field.text), "Placeholder sizes")
	}

	skewed := with_zip64_placeholders(t, pptx, 1)
	defer delete(skewed)
	refused: deck.Deck
	defer deck.destroy(&refused)
	testing.expect(t, !exporter.import_pptx(&refused, skewed), "a local size that disagrees with the directory is refused")
}
