package main

import "core:fmt"
import "core:testing"
import "core:time"
import "dagda:dagda"
import deck "../deck"

@(test)
thumbnail_rebuild_200_slides :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	for deck.slide_count(&f.doc) < deck.MAX_SLIDES {
		_, err := deck.add_slide(&f.doc, "Quarterly report", PERSON)
		if !testing.expect_value(t, err, deck.Error.None) { return }
	}
	order, count := deck.slide_order(&f.doc)
	for id in order[:count] {
		for kind in ([3]deck.Shape_Kind{.Rectangle, .Ellipse, .Line}) {
			_, err := deck.insert_shape(&f.doc, id, default_shape(kind), PERSON)
			if !testing.expect_value(t, err, deck.Error.None) { return }
		}
	}
	w := &f.window
	first := window_canvas(w)
	shapes := 0
	for el in first.elements {
		if el.info.role == "thumbnail.rectangle" || el.info.role == "thumbnail.ellipse" || el.info.role == "thumbnail.line" { shapes += 1 }
	}
	testing.expect_value(t, shapes, 3*OUTLINE_PAGE_SIZE)
	// Include deck-to-canvas rebuilding and Dagda's viewport resolution.
	// Cycle full pages. SDL painting and driver transport are outside this measurement.
	RUNS :: 160
	started := time.tick_now()
	for i in 0..<RUNS {
		w.selected = order[(i % (count / OUTLINE_PAGE_SIZE))*OUTLINE_PAGE_SIZE]
		frame, ok := dagda.resolve_canvas(window_canvas(w), WINDOW_SIZE)
		if !testing.expect(t, ok) { return }
		dagda.frame_destroy(&frame)
	}
	ms := f64(time.tick_since(started)) / f64(time.Millisecond) / RUNS
	fmt.printfln("Thumbnail rebuild: %.3f ms/frame (%d slides, 600 shapes, %d visible slides, %d page changes; canvas build + resolve)", ms, count, OUTLINE_PAGE_SIZE, RUNS)
}
