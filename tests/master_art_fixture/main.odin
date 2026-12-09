// Writes tests/fixtures/master-art-v10.vdeck, the deck the background
// acceptance checks open: three slides on a master that draws a green
// band along the bottom of every slide, and a layout that adds a red
// disc in the top right corner.
//
//	master_art_fixture <path>
package master_art_fixture

import "core:fmt"
import "core:os"
import "dagda:dagda"
import deck "../../deck"

BAND :: deck.Box_Rect{0, 6_400_800, 12_192_000, 457_200}
DISC :: deck.Box_Rect{11_125_200, 152_400, 762_000, 762_000}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: master_art_fixture <path>")
		os.exit(2)
	}
	d: deck.Deck
	if deck.init(&d, {"Master art", "Second slide"}) != .None { os.exit(1) }
	defer deck.destroy(&d)
	if _, err := deck.add_slide(&d, "Third slide", {}); err != .None { os.exit(1) }
	order, _ := deck.slide_order(&d)
	m, l := deck.slide_master_layout(&d, deck.slide_by_id(&d, order[0]))
	m.art.allocator = d.allocator
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {
		id = dagda.Object_Id(deck.MASTER_ID_START + 900), kind = .Rectangle, rect = BAND,
		fill = deck.color_from_rgba({20, 160, 40, 255}), outline = deck.color_transparent(),
	}})
	l.art.allocator = d.allocator
	append(&l.art, deck.Art_Object{kind = .Shape, shape = {
		id = dagda.Object_Id(deck.MASTER_ID_START + 901), kind = .Ellipse, rect = DISC,
		fill = deck.color_from_rgba({200, 10, 10, 255}), outline = deck.color_transparent(),
	}})
	deck.clear_history(&d)
	data, err := deck.save(&d)
	if err != .None {
		fmt.eprintf("could not save: %v\n", err)
		os.exit(1)
	}
	defer delete(data)
	if werr := os.write_entire_file(os.args[1], data); werr != nil {
		fmt.eprintf("could not write %q: %v\n", os.args[1], werr)
		os.exit(1)
	}
	fmt.printf("%d bytes written to %s\n", len(data), os.args[1])
}
