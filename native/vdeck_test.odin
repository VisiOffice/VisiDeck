#+test
package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import exporter "../export"

@(test)
vdeck_parse_reads_a_png_conversion :: proc(t: ^testing.T) {
	o, f := vdeck_parse({"convert", "-", "--from", "pptx", "--to", "png", "--slide", "2", "--width", "640", "-o", "out.png"})
	defer delete(f.message)
	testing.expect_value(t, f.status, 0)
	testing.expect_value(t, o.command, Vdeck_Command.Convert)
	testing.expect_value(t, o.input, "-")
	testing.expect_value(t, o.from, Vdeck_Format.PPTX)
	testing.expect_value(t, o.to, Vdeck_Format.PNG)
	testing.expect_value(t, o.slide, 2)
	testing.expect_value(t, o.width, 640)
	testing.expect_value(t, o.output, "out.png")
	testing.expect_value(t, o.timeout_s, VDECK_DEFAULT_TIMEOUT_S)
}

@(test)
vdeck_parse_takes_the_format_from_the_output_name :: proc(t: ^testing.T) {
	o, f := vdeck_parse({"convert", "talk.pptx", "-o", "talk.vdeck"})
	defer delete(f.message)
	testing.expect_value(t, f.status, 0)
	testing.expect_value(t, o.to, Vdeck_Format.Visideck)
}

@(test)
vdeck_parse_refuses_bad_command_lines :: proc(t: ^testing.T) {
	cases := [][]string{
		{},
		{"frobnicate"},
		{"convert", "a.pptx"},                              // no --to
		{"convert", "-", "--to", "pdf"},                    // stdin without --from
		{"convert", "a.pptx", "--to", "pdf", "--slide", "1"}, // --slide is png only
		{"convert", "a.pptx", "--to", "png", "--width", "8"},
		{"convert", "a.pptx", "--to", "png", "--width", "x"},
		{"convert", "a.pptx", "--to", "docx"},
		{"convert", "a.pptx", "b.pptx", "--to", "pdf"},
		{"convert", "a.pptx", "--to"},
		{"info", "a.pptx", "--to", "pdf"},
		{"info", "a.pptx", "--timeout", "0"},
		{"info", "a.pptx", "--bogus"},
		{"--version", "extra"},
	}
	for args in cases {
		_, f := vdeck_parse(args)
		testing.expectf(t, f.status == VDECK_EXIT_USAGE, "%v gave status %d (%s)", args, f.status, f.message)
		delete(f.message)
	}
}

@(test)
vdeck_parse_names_binary_ppt :: proc(t: ^testing.T) {
	_, f := vdeck_parse({"info", "-", "--from", "ppt"})
	defer delete(f.message)
	testing.expect_value(t, f.status, VDECK_EXIT_FAILED)
}

@(test)
vdeck_parse_help_and_version :: proc(t: ^testing.T) {
	o, f := vdeck_parse({"convert", "--help"})
	testing.expect_value(t, f.status, 0)
	testing.expect_value(t, o.command, Vdeck_Command.Help)
	testing.expect_value(t, o.help_topic, Vdeck_Command.Convert)
	o, f = vdeck_parse({"help", "info"})
	testing.expect_value(t, o.help_topic, Vdeck_Command.Info)
	o, f = vdeck_parse({"--version"})
	testing.expect_value(t, o.command, Vdeck_Command.Version)
}

@(private = "file")
budget_test_overs: int

@(test)
vdeck_budget_counts_live_bytes_and_stops_at_the_limit :: proc(t: ^testing.T) {
	budget_test_overs = 0
	b := Vdeck_Budget{
		backing = context.allocator,
		limit = 1 * runtime.Megabyte,
		on_over = proc(_: ^Vdeck_Budget) { budget_test_overs += 1 },
	}
	a := vdeck_budget_allocator(&b)

	first := make([]u8, 600 * runtime.Kilobyte, a)
	testing.expect_value(t, b.live, 600 * runtime.Kilobyte)
	// Freed memory is given back to the budget, even through free(),
	// which does not pass the size.
	delete(first, a)
	testing.expect_value(t, b.live, 0)

	grown := make([dynamic]u8, 0, 16, a)
	for i in 0 ..< 1000 { append(&grown, u8(i)) }
	testing.expect_value(t, grown[999], u8(999 % 256))
	testing.expect_value(t, b.live, cap(grown))
	delete(grown)
	testing.expect_value(t, b.live, 0)

	aligned, err := runtime.mem_alloc(64, 64, a)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	testing.expect_value(t, uintptr(raw_data(aligned)) % 64, 0)
	runtime.mem_free(raw_data(aligned), a)

	_, over_err := runtime.mem_alloc(2 * runtime.Megabyte, 16, a)
	testing.expect_value(t, over_err, runtime.Allocator_Error.Out_Of_Memory)
	testing.expect_value(t, budget_test_overs, 1)
	testing.expect_value(t, b.live, 0)
}

@(test)
vdeck_limit_messages_name_the_limit :: proc(t: ^testing.T) {
	// A caller tells the importer's limits apart by their Import_Limit name.
	for limit in exporter.Import_Limit {
		if limit == .None { continue }
		reason := vdeck_import_limit_reason(limit)
		name := fmt.tprintf("%v limit", limit)
		testing.expectf(t, strings.contains(reason, name), "%v: %q does not say %q", limit, reason, name)
	}
	buf: [96]u8
	line := vdeck_timeout_message(buf[:], 60)
	testing.expect_value(t, line, "vdeck: the time limit of 60 s (--timeout) was exceeded\n")
	// The line is made before the alarm is set: even a huge value fits.
	testing.expect(t, strings.has_suffix(vdeck_timeout_message(buf[:], max(int)), "was exceeded\n"))
}
