// Imports one PPTX file and says how it went, for run.py:
//
//   pptx-hostile <file.pptx>
//
// prints one line of key=value pairs: whether it imported, the slide
// count, the notes and limit the report gave, the milliseconds the import
// took, the peak bytes it allocated, and the allocations it leaked or
// freed wrongly. A deck that imported must also save and load again.
// Exits 0 when the import finished cleanly either way, 1 on a leak, a bad
// free or an imported deck that does not survive a save.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import deck "../../deck"
import exporter "../../export"

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: pptx-hostile <file.pptx>")
		os.exit(2)
	}
	raw, read_err := os.read_entire_file(os.args[1], context.allocator)
	if read_err != nil {
		fmt.eprintf("cannot read %s: %v\n", os.args[1], read_err)
		os.exit(2)
	}
	defer delete(raw)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	clean := true
	ok, slides, round_trip: bool
	count: int
	ms: f64
	notes := strings.builder_make()
	defer strings.builder_destroy(&notes)
	report: exporter.Import_Report
	{
		context.allocator = mem.tracking_allocator(&track)
		d: deck.Deck
		start := time.tick_now()
		ok = exporter.import_pptx_report(&d, raw, &report)
		ms = time.duration_milliseconds(time.tick_since(start))
		if ok {
			count = d.count
			slides = d.count > 0
			// What the importer hands over must be a deck the codec takes.
			data, e := deck.save(&d)
			if e == .None {
				again: deck.Deck
				round_trip = deck.load(&again, data) == .None && again.count == d.count
				deck.destroy(&again)
				delete(data)
			}
		}
		deck.destroy(&d)
		free_all(context.temp_allocator)
	}
	for note, kind in report.notes {
		if note.count == 0 { continue }
		if strings.builder_len(notes) > 0 { strings.write_byte(&notes, ',') }
		fmt.sbprintf(&notes, "%v", kind)
	}
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	if leaks > 0 || bad > 0 { clean = false }
	if ok && (!slides || !round_trip) { clean = false }
	fmt.printf("ok=%v slides=%d notes=%s limit=%v ms=%.0f peak=%d leaks=%d bad_frees=%d round_trip=%v\n",
		ok, count, strings.to_string(notes), report.limit, ms, track.peak_memory_allocated, leaks, bad, round_trip)
	if !clean { os.exit(1) }
}
