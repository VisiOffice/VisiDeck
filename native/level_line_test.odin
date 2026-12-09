#+test
package main

import "core:image"
import "core:image/png"
import "core:testing"
import deck "../deck"
import "dagda:dagda"

// A level or upright line is 1 EMU tall or wide, a sliver of a pixel.
// line_bounds makes that extent zero, and since Dagda v0.17 (dagda#320)
// the host draws such a line at its stroke width; before, a slide's level
// line drew nothing. A PNG export lays the slide out as Present does, so
// this checks Present's slide lines and the master's art lines.
@(test)
test_level_and_upright_lines_draw :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Lines", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	id := order[0]

	RED :: dagda.Color{200, 30, 30, 255}
	BLUE :: dagda.Color{30, 40, 200, 255}
	GREEN :: dagda.Color{20, 150, 40, 255}
	// 76 200 EMU is 6 pt: 4 pixels on a 640-pixel-wide export.
	// line_ends 4 ends the line on the right, 8 at the bottom.
	line :: proc(rect: deck.Box_Rect, color: dagda.Color, ends: u8) -> deck.Shape {
		return {kind = .Line, rect = rect, line_ends = ends, fill = deck.color_transparent(), outline = deck.color_from_rgba(color), outline_width = 76_200}
	}
	// A level line a third of the way down, and an upright one at three quarters across.
	_, err := deck.insert_shape(&d, id, line({1_219_200, 2_286_000, 9_753_600, 1}, RED, 4), PERSON)
	testing.expect_value(t, err, deck.Error.None)
	_, err = deck.insert_shape(&d, id, line({9_144_000, 685_800, 1, 5_486_400}, GREEN, 8), PERSON)
	testing.expect_value(t, err, deck.Error.None)
	// A level line in the master's art, three quarters of the way down.
	m := &d.masters[0]
	m.art.allocator = d.allocator
	art := line({1_219_200, 5_143_500, 9_753_600, 1}, BLUE, 4)
	art.id = dagda.Object_Id(deck.MASTER_ID_START + 901)
	append(&m.art, deck.Art_Object{kind = .Shape, shape = art})

	data, perr := export_slide_png_bytes(&d, id, {640, 360})
	defer delete(data)
	testing.expect_value(t, perr, nil)
	img, _ := png.load_from_bytes(data, {.alpha_add_if_missing})
	defer png.destroy(img)
	at :: proc(img: ^image.Image, x, y: int) -> dagda.Color {
		p := img.pixels[(y * img.width + x) * 4:]
		return {p[0], p[1], p[2], 255}
	}
	near :: proc(a, b: dagda.Color) -> bool {
		return abs(int(a.r) - int(b.r)) <= 12 && abs(int(a.g) - int(b.g)) <= 12 && abs(int(a.b) - int(b.b)) <= 12
	}
	// The slide's level line at y = 120, the master's at y = 270, and the
	// upright line at x = 480; each is about 4 pixels across.
	for x in ([3]int{100, 320, 400}) {
		testing.expectf(t, near(at(img, x, 120), RED), "level line at x=%d: %v", x, at(img, x, 120))
		testing.expectf(t, near(at(img, x, 270), BLUE), "master line at x=%d: %v", x, at(img, x, 270))
		testing.expect(t, !near(at(img, x, 126), RED) && !near(at(img, x, 114), RED), "the level line is thin")
	}
	for y in ([3]int{60, 180, 300}) {
		testing.expectf(t, near(at(img, 480, y), GREEN), "upright line at y=%d: %v", y, at(img, 480, y))
		testing.expect(t, !near(at(img, 486, y), GREEN) && !near(at(img, 474, y), GREEN), "the upright line is thin")
	}
}
