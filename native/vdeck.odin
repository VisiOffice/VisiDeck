// vdeck: convert and inspect presentations from the command line, with no
// window and no display.
//
// vdeck is built from this package with -define:VISIDECK_VDECK=true, so a
// PNG is drawn by the very code Present and Export as PNG use
// (export_slide_png_bytes and present_slide_elements) rather than a copy.
// main picks vdeck_main at compile time, and Odin only generates what its
// entry point reaches, so none of the window, menus or host loop is in the
// vdeck executable.
package main

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import aw "../atomic_write"
import deck "../deck"
import exporter "../export"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

VDECK :: #config(VISIDECK_VDECK, false)

// Exit statuses. Callers branch on these, so they are part of the interface.
VDECK_EXIT_OK :: 0
VDECK_EXIT_FAILED :: 1 // unreadable, invalid or unsupported input, or the output could not be written
VDECK_EXIT_USAGE :: 2
VDECK_EXIT_LIMIT :: 3

// Defaults for the whole run. A preview service runs vdeck on files it did
// not make, so every run is bounded even when the caller sets nothing.
VDECK_DEFAULT_MAX_INPUT_MIB :: 100
VDECK_DEFAULT_MAX_MEMORY_MIB :: 1024
VDECK_DEFAULT_TIMEOUT_S :: 60
VDECK_DEFAULT_PNG_WIDTH :: 1920

VDECK_USAGE :: `vdeck - convert and inspect presentations without a window

usage:
  vdeck convert <input> --to <format> [-o <output>] [options]
  vdeck info <input> [--from <format>] [options]
  vdeck help [<command>]
  vdeck --help
  vdeck --version

commands:
  convert   write the presentation in another format
  info      print the slide count, slide titles, slide size and import
            notes as one JSON object

<input> is a file, or - for standard input (then --from is required).
Input formats:  pptx, visideck (vdeck is the same format)
Output formats: pptx, visideck, pdf, png

limits (every command):
  --max-input <MiB>    refuse input larger than this (default 100)
  --max-memory <MiB>   stop if the work needs more memory (default 1024)
  --timeout <seconds>  stop if the work takes longer (default 60)

exit status:
  0  done; a presentation file that could only be partly brought across
     still exits 0 and lists what was simplified or left out
  1  the input is unreadable, invalid or unsupported, or the output
     could not be written
  2  usage error
  3  a size, time or memory limit was exceeded
On a non-zero exit, standard error has one line starting "vdeck: ".

Run "vdeck help convert" or "vdeck help info" for each command's options.
`

VDECK_CONVERT_USAGE :: `usage: vdeck convert <input> --to <format> [-o <output>] [options]

Convert a presentation. Nothing is drawn on screen; no display is needed.

  <input>              a .pptx, .visideck or .vdeck file, or - for
                       standard input
  --from <format>      the input's format: pptx or visideck. Required
                       with -; otherwise taken from the file's contents
                       and name
  --to <format>        pptx, visideck, pdf or png. May be left out when
                       -o names a file ending in one of those
  -o <output>          the file to write, replaced atomically. Without
                       -o, or with -o -, the result goes to standard
                       output (not to a terminal)
  --slide <N>          png only: the slide to draw, counting from 1,
                       hidden slides included (default 1)
  --width <pixels>     png only: the image width, 16 to 8192 (default
                       1920); the height follows the slide's shape
  --max-input, --max-memory, --timeout
                       limits, as in "vdeck --help"

A PDF leaves out hidden slides, as the editor's Export does.
When a presentation file had things VisiDeck could only approximate or
had to leave out, each is printed on standard error as "note: ...",
and the exit status is still 0.

examples:
  vdeck convert talk.pptx --to pdf -o talk.pdf
  vdeck convert talk.pptx --to png --slide 3 --width 640 > slide3.png
  cat talk.pptx | vdeck convert - --from pptx --to visideck -o talk.visideck
`

VDECK_INFO_USAGE :: `usage: vdeck info <input> [--from <format>] [options]

Print one JSON object describing a presentation:

  {"format":"pptx","slide_count":3,
   "slide_size":{"width_emu":12192000,"height_emu":6858000},
   "slides":[{"index":1,"title":"Q3 plan","hidden":false}, ...],
   "notes":["2 tables, charts or diagrams left out", ...],
   "partial":true}

  format       the input's format: pptx or visideck
  slide_size   the size slides are drawn at, in EMU (914400 to the inch)
  slides       every slide in order, counting from 1; title is "" when
               a slide has none
  notes        what the import simplified or left out; always empty for
               a visideck file
  partial      true when there is any note

  <input>              a file, or - for standard input
  --from <format>      pptx or visideck; required with -
  --max-input, --max-memory, --timeout
                       limits, as in "vdeck --help"
`

Vdeck_Format :: enum {
	None,
	PPTX,
	Visideck,
	PDF,
	PNG,
}

VDECK_FORMAT_NAMES := [Vdeck_Format]string {
	.None     = "",
	.PPTX     = "pptx",
	.Visideck = "visideck",
	.PDF      = "pdf",
	.PNG      = "png",
}

Vdeck_Command :: enum {
	None,
	Convert,
	Info,
	Help,
	Version,
}

Vdeck_Options :: struct {
	command:        Vdeck_Command,
	help_topic:     Vdeck_Command,
	input:          string,
	output:         string,
	from, to:       Vdeck_Format,
	slide:          int,
	width:          int,
	has_slide:      bool,
	has_width:      bool,
	max_input_mib:  int,
	max_memory_mib: int,
	timeout_s:      int,
}

// Vdeck_Failure is the one line printed after "vdeck: " and the status.
Vdeck_Failure :: struct {
	status:  int,
	message: string,
}

vdeck_fail :: proc(status: int, format: string, args: ..any) -> Vdeck_Failure {
	return {status = status, message = fmt.aprintf(format, ..args)}
}

vdeck_format_named :: proc(name: string, output: bool) -> Vdeck_Format {
	switch strings.to_lower(name, context.temp_allocator) {
	case "pptx":
		return .PPTX
	case "visideck", "vdeck":
		return .Visideck
	case "pdf":
		return output ? .PDF : .None
	case "png":
		return output ? .PNG : .None
	}
	return .None
}

vdeck_format_of_path :: proc(path: string, output: bool) -> Vdeck_Format {
	ext := filepath.ext(path)
	if len(ext) < 2 { return .None }
	return vdeck_format_named(ext[1:], output)
}

vdeck_positive :: proc(s: string) -> (int, bool) {
	n, ok := strconv.parse_int(s, 10)
	if !ok || n <= 0 { return 0, false }
	return n, true
}

// vdeck_parse reads the command line (without the program name). A usage
// failure comes back with VDECK_EXIT_USAGE.
vdeck_parse :: proc(args: []string) -> (o: Vdeck_Options, failure: Vdeck_Failure) {
	o.max_input_mib = VDECK_DEFAULT_MAX_INPUT_MIB
	o.max_memory_mib = VDECK_DEFAULT_MAX_MEMORY_MIB
	o.timeout_s = VDECK_DEFAULT_TIMEOUT_S
	o.slide = 1
	o.width = VDECK_DEFAULT_PNG_WIDTH
	if len(args) == 0 {
		return o, vdeck_fail(VDECK_EXIT_USAGE, "no command given; run \"vdeck --help\"")
	}
	switch args[0] {
	case "convert":
		o.command = .Convert
	case "info":
		o.command = .Info
	case "help", "--help", "-h":
		o.command = .Help
		if len(args) > 1 {
			switch args[1] {
			case "convert": o.help_topic = .Convert
			case "info": o.help_topic = .Info
			case: return o, vdeck_fail(VDECK_EXIT_USAGE, "no help for %q; the commands are convert and info", args[1])
			}
		}
		if len(args) > 2 {
			return o, vdeck_fail(VDECK_EXIT_USAGE, "too many arguments to help")
		}
		return o, {}
	case "--version":
		o.command = .Version
		if len(args) > 1 {
			return o, vdeck_fail(VDECK_EXIT_USAGE, "--version takes no arguments")
		}
		return o, {}
	case:
		return o, vdeck_fail(VDECK_EXIT_USAGE, "unknown command %q; run \"vdeck --help\"", args[0])
	}

	to_name := ""
	for i := 1; i < len(args); i += 1 {
		arg := args[i]
		if arg == "--help" || arg == "-h" {
			o.help_topic = o.command
			o.command = .Help
			return o, {}
		}
		// "-" alone is standard input, not an option.
		if arg == "-" || !strings.has_prefix(arg, "-") {
			if o.input != "" {
				return o, vdeck_fail(VDECK_EXIT_USAGE, "more than one input given (%q and %q)", o.input, arg)
			}
			o.input = arg
			continue
		}
		takes_value := false
		switch arg {
		case "--from", "--to", "-o", "--output", "--slide", "--width", "--max-input", "--max-memory", "--timeout":
			takes_value = true
		case:
			return o, vdeck_fail(VDECK_EXIT_USAGE, "unknown option %q", arg)
		}
		if takes_value && i + 1 >= len(args) {
			return o, vdeck_fail(VDECK_EXIT_USAGE, "%s needs a value", arg)
		}
		value := args[i + 1]
		i += 1
		ok := true
		switch arg {
		case "--from":
			o.from = vdeck_format_named(value, false)
			if o.from == .None {
				if strings.equal_fold(value, "ppt") {
					return o, vdeck_fail(VDECK_EXIT_FAILED, "old binary .ppt files are not supported; save the file as .pptx first")
				}
				return o, vdeck_fail(VDECK_EXIT_USAGE, "unknown input format %q; use pptx or visideck", value)
			}
		case "--to":
			to_name = value
			o.to = vdeck_format_named(value, true)
			if o.to == .None {
				return o, vdeck_fail(VDECK_EXIT_USAGE, "unknown output format %q; use pptx, visideck, pdf or png", value)
			}
		case "-o", "--output":
			if o.output != "" {
				return o, vdeck_fail(VDECK_EXIT_USAGE, "more than one output given")
			}
			if value == "" {
				return o, vdeck_fail(VDECK_EXIT_USAGE, "%s needs a file name", arg)
			}
			o.output = value
		case "--slide":
			o.slide, ok = vdeck_positive(value)
			o.has_slide = true
		case "--width":
			o.width, ok = vdeck_positive(value)
			o.has_width = true
			if ok && (o.width < PNG_MIN_DIM || o.width > PNG_MAX_DIM) {
				return o, vdeck_fail(VDECK_EXIT_USAGE, "--width must be from %d to %d", PNG_MIN_DIM, PNG_MAX_DIM)
			}
		case "--max-input":
			o.max_input_mib, ok = vdeck_positive(value)
		case "--max-memory":
			o.max_memory_mib, ok = vdeck_positive(value)
		case "--timeout":
			o.timeout_s, ok = vdeck_positive(value)
		}
		if !ok {
			return o, vdeck_fail(VDECK_EXIT_USAGE, "%s needs a whole number above 0, not %q", arg, value)
		}
	}

	if o.input == "" {
		return o, vdeck_fail(VDECK_EXIT_USAGE, "no input given; name a file, or - for standard input")
	}
	if o.input == "-" && o.from == .None {
		return o, vdeck_fail(VDECK_EXIT_USAGE, "reading standard input needs --from pptx or --from visideck")
	}
	if o.command == .Info {
		if o.output != "" || to_name != "" || o.has_slide || o.has_width {
			return o, vdeck_fail(VDECK_EXIT_USAGE, "info takes only an input, --from and the limits")
		}
		return o, {}
	}
	if o.to == .None {
		if o.output != "" && o.output != "-" {
			o.to = vdeck_format_of_path(o.output, true)
		}
		if o.to == .None {
			return o, vdeck_fail(VDECK_EXIT_USAGE, "say which format to write with --to pptx, visideck, pdf or png")
		}
	}
	if o.to != .PNG && (o.has_slide || o.has_width) {
		return o, vdeck_fail(VDECK_EXIT_USAGE, "--slide and --width are for --to png only")
	}
	return o, {}
}

// --- Limits ---

// Every exit-3 message names the limit that was met, so a caller can tell
// a file that needs a higher --max-memory from one the importer will never
// take: vdeck's own limits by their option and value, the importer's by
// the Import_Limit name.

// The wall-clock limit is SIGALRM: it stops a run stuck anywhere, in the
// importer, in a renderer or waiting on a pipe, without the work having to
// check a clock.
@(private = "file")
vdeck_timeout_buf: [96]u8

@(private = "file")
vdeck_timeout_line: string

@(private = "file")
vdeck_on_alarm :: proc "c" (_: posix.Signal) {
	posix.write(2, raw_data(vdeck_timeout_line), c.size_t(len(vdeck_timeout_line)))
	posix._exit(VDECK_EXIT_LIMIT)
}

// vdeck_timeout_message is the line the alarm prints. It is made before
// the alarm is set, because a signal handler must not format or allocate.
vdeck_timeout_message :: proc(buf: []u8, seconds: int) -> string {
	return fmt.bprintf(buf, "vdeck: the time limit of %d s (--timeout) was exceeded\n", seconds)
}

vdeck_start_timer :: proc(seconds: int) {
	vdeck_timeout_line = vdeck_timeout_message(vdeck_timeout_buf[:], seconds)
	posix.signal(.SIGALRM, vdeck_on_alarm)
	posix.alarm(c.uint(seconds))
}

// Vdeck_Budget wraps the heap so the Odin side of the run (reading,
// unzipping, the document model, export buffers, the renderer's tables)
// cannot hold more than limit bytes at once. Each block keeps its size in
// a header, because free is not always told the size.
Vdeck_Budget :: struct {
	backing:  runtime.Allocator,
	live:     int,
	peak:     int,
	limit:    int,
	// Called instead of exiting when set (tests).
	on_over:  proc(b: ^Vdeck_Budget),
}

@(private = "file")
VDECK_BUDGET_HEADER :: 16

@(private = "file")
vdeck_budget_over :: proc(b: ^Vdeck_Budget) {
	if b.on_over != nil {
		b.on_over(b)
		return
	}
	line := fmt.tprintf("vdeck: the memory limit of %d MiB (--max-memory) was exceeded\n", b.limit / runtime.Megabyte)
	posix.write(2, raw_data(line), c.size_t(len(line)))
	posix._exit(VDECK_EXIT_LIMIT)
}

@(private = "file")
vdeck_budget_alloc :: proc(b: ^Vdeck_Budget, size, alignment: int, zeroed: bool, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	align := max(alignment, 1)
	pad := max(align, VDECK_BUDGET_HEADER)
	if size < 0 || size > b.limit - b.live || size > max(int) - pad {
		vdeck_budget_over(b)
		return nil, .Out_Of_Memory
	}
	mode: runtime.Allocator_Mode = zeroed ? .Alloc : .Alloc_Non_Zeroed
	raw, err := b.backing.procedure(b.backing.data, mode, size + pad, align, nil, 0, loc)
	if err != nil { return nil, err }
	user := rawptr(uintptr(raw_data(raw)) + uintptr(pad))
	header := (^[2]int)(uintptr(user) - VDECK_BUDGET_HEADER)
	header^ = {pad, size}
	b.live += size
	b.peak = max(b.peak, b.live)
	return ([^]byte)(user)[:size], nil
}

@(private = "file")
vdeck_budget_free :: proc(b: ^Vdeck_Budget, ptr: rawptr, loc := #caller_location) {
	if ptr == nil { return }
	header := (^[2]int)(uintptr(ptr) - VDECK_BUDGET_HEADER)^
	pad, size := header[0], header[1]
	b.live -= size
	base := rawptr(uintptr(ptr) - uintptr(pad))
	b.backing.procedure(b.backing.data, .Free, 0, 0, base, size + pad, loc)
}

vdeck_budget_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	b := (^Vdeck_Budget)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		return vdeck_budget_alloc(b, size, alignment, mode == .Alloc, loc)
	case .Free:
		vdeck_budget_free(b, old_memory, loc)
		return nil, nil
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			return vdeck_budget_alloc(b, size, alignment, mode == .Resize, loc)
		}
		if size == 0 {
			vdeck_budget_free(b, old_memory, loc)
			return nil, nil
		}
		had := (^[2]int)(uintptr(old_memory) - VDECK_BUDGET_HEADER)^[1]
		fresh, err := vdeck_budget_alloc(b, size, alignment, mode == .Resize, loc)
		if err != nil { return nil, err }
		runtime.mem_copy_non_overlapping(raw_data(fresh), old_memory, min(had, size))
		vdeck_budget_free(b, old_memory, loc)
		return fresh, nil
	case .Query_Features:
		set := (^runtime.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		}
		return nil, nil
	case .Free_All, .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, .Mode_Not_Implemented
}

vdeck_budget_allocator :: proc(b: ^Vdeck_Budget) -> runtime.Allocator {
	return {procedure = vdeck_budget_proc, data = b}
}

// --- Input and output ---

// The first bytes of an OLE2 compound file, which is what a binary .ppt is.
@(private = "file")
VDECK_OLE_MAGIC :: [8]u8{0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1}

vdeck_input_name :: proc(input: string) -> string {
	return input == "-" ? "standard input" : input
}

// vdeck_read reads all of fd, refusing more than cap bytes. It stops at
// cap + 1, so a huge or endless stream costs no more than the cap.
@(private = "file")
vdeck_read_fd :: proc(fd: posix.FD, cap: int) -> (data: []u8, over: bool, ok: bool) {
	buf := make([dynamic]u8, 0, min(cap + 1, 1 << 20))
	chunk: [64 * 1024]u8
	for {
		n := posix.read(fd, &chunk[0], len(chunk))
		if n < 0 {
			if posix.errno() == .EINTR { continue }
			delete(buf)
			return nil, false, false
		}
		if n == 0 { break }
		if len(buf) + int(n) > cap {
			delete(buf)
			return nil, true, true
		}
		append(&buf, ..chunk[:n])
	}
	return buf[:], false, true
}

vdeck_read_input :: proc(o: ^Vdeck_Options) -> (data: []u8, failure: Vdeck_Failure) {
	cap := o.max_input_mib * runtime.Megabyte
	name := vdeck_input_name(o.input)
	over, ok: bool
	if o.input == "-" {
		data, over, ok = vdeck_read_fd(0, cap)
	} else {
		cpath := strings.clone_to_cstring(o.input, context.temp_allocator)
		fd := posix.open(cpath, {})
		if fd < 0 {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot open: %s", name, posix.strerror(posix.errno()))
		}
		defer posix.close(fd)
		st: posix.stat_t
		if posix.fstat(fd, &st) != .OK {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot read: %s", name, posix.strerror(posix.errno()))
		}
		if posix.S_ISDIR(st.st_mode) {
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: is a directory", name)
		}
		// A regular file says its size up front: refuse it before reading.
		if posix.S_ISREG(st.st_mode) && i64(st.st_size) > i64(cap) {
			return nil, vdeck_fail(VDECK_EXIT_LIMIT, "%s: the file is larger than the input limit of %d MiB (--max-input)", name, o.max_input_mib)
		}
		data, over, ok = vdeck_read_fd(fd, cap)
	}
	if !ok {
		return nil, vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot read: %s", name, posix.strerror(posix.errno()))
	}
	if over {
		return nil, vdeck_fail(VDECK_EXIT_LIMIT, "%s: the input is larger than the input limit of %d MiB (--max-input)", name, o.max_input_mib)
	}
	return data, {}
}

// vdeck_detect says what the bytes are: --from when given, otherwise the
// contents, then the name. A binary .ppt is named as such either way, so
// the caller knows to use another converter.
vdeck_detect :: proc(o: ^Vdeck_Options, data: []u8) -> (format: Vdeck_Format, failure: Vdeck_Failure) {
	name := vdeck_input_name(o.input)
	ole := VDECK_OLE_MAGIC
	if len(data) >= len(ole) && string(data[:len(ole)]) == string(ole[:]) ||
	   o.from == .None && strings.equal_fold(filepath.ext(o.input), ".ppt") {
		return .None, vdeck_fail(VDECK_EXIT_FAILED, "%s: old binary .ppt files are not supported; save the file as .pptx first", name)
	}
	if o.from != .None { return o.from, {} }
	if len(data) >= len(deck.FORMAT_MAGIC) && string(data[:len(deck.FORMAT_MAGIC)]) == deck.FORMAT_MAGIC {
		return .Visideck, {}
	}
	if len(data) >= 4 && string(data[:4]) == "PK\x03\x04" {
		return .PPTX, {}
	}
	if f := vdeck_format_of_path(o.input, false); f != .None {
		return f, {}
	}
	return .None, vdeck_fail(VDECK_EXIT_FAILED, "%s: not a presentation format vdeck reads (pptx or visideck)", name)
}

// vdeck_load opens data into doc. report is filled for a .pptx.
vdeck_load :: proc(o: ^Vdeck_Options, format: Vdeck_Format, data: []u8, doc: ^deck.Deck, report: ^exporter.Import_Report) -> Vdeck_Failure {
	name := vdeck_input_name(o.input)
	#partial switch format {
	case .PPTX:
		if !exporter.import_pptx_report(doc, data, report) {
			if report.limit != .None {
				return vdeck_fail(VDECK_EXIT_LIMIT, "%s: %s", name, vdeck_import_limit_reason(report.limit))
			}
			return vdeck_fail(VDECK_EXIT_FAILED, "%s: not a readable .pptx file", name)
		}
	case .Visideck:
		#partial switch err := deck.load(doc, data, picture_check = .On_Load); err {
		case .None:
		case .Alloc_Failed, .Document_Too_Large:
			return vdeck_fail(VDECK_EXIT_LIMIT, "%s: the document is too large to open", name)
		case .Unsupported_Version:
			return vdeck_fail(VDECK_EXIT_FAILED, "%s: written by a newer VisiDeck; this build cannot open it", name)
		case .Not_A_Deck:
			return vdeck_fail(VDECK_EXIT_FAILED, "%s: not a VisiDeck document", name)
		case:
			return vdeck_fail(VDECK_EXIT_FAILED, "%s: the VisiDeck document is damaged (%v)", name, err)
		}
	}
	return {}
}

// vdeck_import_limit_reason says which of the importer's limits refused a
// file, by its Import_Limit name, and what that limit is. These limits are
// the importer's own (PPTX_LIMITS); no vdeck option raises them.
vdeck_import_limit_reason :: proc(limit: exporter.Import_Limit) -> string {
	l := exporter.PPTX_LIMITS
	switch limit {
	case .Entries:
		return fmt.tprintf("refused at the importer's Entries limit: more than %d parts in the file", l.entries)
	case .Part_Size:
		return fmt.tprintf("refused at the importer's Part_Size limit: one part over %d MiB", l.part_bytes / runtime.Megabyte)
	case .Part_Elements:
		return fmt.tprintf("refused at the importer's Part_Elements limit: one part with more than %d tags", l.part_elements)
	case .Bytes:
		return fmt.tprintf("refused at the importer's Bytes limit: more than %d MiB of text to read in all", l.xml_bytes / runtime.Megabyte)
	case .None:
	}
	return "refused at one of the importer's limits"
}

// vdeck_notes is the import report as sentences, in the report's order.
vdeck_notes :: proc(report: ^exporter.Import_Report) -> []string {
	notes := make([dynamic]string, 0, len(exporter.Import_Note_Kind))
	buf: [512]u8
	for kind in exporter.Import_Note_Kind {
		line := exporter.import_report_line(report, kind, buf[:])
		if line != "" { append(&notes, strings.clone(line)) }
	}
	return notes[:]
}

@(private = "file")
vdeck_write_fd :: proc(fd: posix.FD, data: []u8) -> bool {
	rest := data
	for len(rest) > 0 {
		n := posix.write(fd, raw_data(rest), c.size_t(len(rest)))
		if n < 0 {
			if posix.errno() == .EINTR { continue }
			return false
		}
		rest = rest[n:]
	}
	return true
}

vdeck_write_output :: proc(o: ^Vdeck_Options, data: []u8) -> Vdeck_Failure {
	if o.output == "" || o.output == "-" {
		if !vdeck_write_fd(1, data) {
			return vdeck_fail(VDECK_EXIT_FAILED, "cannot write to standard output: %s", posix.strerror(posix.errno()))
		}
		return {}
	}
	exists, perm, err := aw.inspect(o.output)
	if err == .None {
		err = aw.write_bytes(o.output, data, exists, perm)
	}
	#partial switch err {
	case .None:
		return {}
	case .Not_A_File:
		return vdeck_fail(VDECK_EXIT_FAILED, "%s: not an ordinary file; vdeck will not write there", o.output)
	}
	return vdeck_fail(VDECK_EXIT_FAILED, "%s: cannot write the file (%v)", o.output, err)
}

// --- Commands ---

Vdeck_Info_Slide :: struct {
	index:  int    `json:"index"`,
	title:  string `json:"title"`,
	hidden: bool   `json:"hidden"`,
}

Vdeck_Info :: struct {
	format:      string `json:"format"`,
	slide_count: int    `json:"slide_count"`,
	slide_size:  struct {
		width_emu:  i64 `json:"width_emu"`,
		height_emu: i64 `json:"height_emu"`,
	} `json:"slide_size"`,
	slides:      []Vdeck_Info_Slide `json:"slides"`,
	notes:       []string           `json:"notes"`,
	partial:     bool               `json:"partial"`,
}

vdeck_info_json :: proc(doc: ^deck.Deck, format: Vdeck_Format, notes: []string) -> (string, bool) {
	order, count := deck.slide_order(doc)
	info: Vdeck_Info
	info.format = VDECK_FORMAT_NAMES[format]
	info.slide_count = count
	// The deck's slide size (#23): 16:9, 4:3, or the size an imported file
	// kept; one VisiDeck cannot keep has a note saying it was stretched.
	sw, sh := deck.slide_dimensions(doc)
	info.slide_size.width_emu = i64(sw)
	info.slide_size.height_emu = i64(sh)
	slides := make([]Vdeck_Info_Slide, count)
	for id, i in order[:count] {
		s := deck.slide_by_id(doc, id)
		hidden, _ := deck.slide_hidden(doc, id)
		slides[i] = {index = i + 1, title = string(deck.title_field(s).text), hidden = hidden}
	}
	info.slides = slides
	info.notes = notes
	info.partial = len(notes) > 0
	data, err := json.marshal(info)
	if err != nil { return "", false }
	return string(data), true
}

vdeck_png :: proc(o: ^Vdeck_Options, doc: ^deck.Deck) -> (data: []u8, failure: Vdeck_Failure) {
	order, count := deck.slide_order(doc)
	if o.slide > count {
		return nil, vdeck_fail(VDECK_EXIT_USAGE, "--slide %d: the presentation has %d slide%s", o.slide, count, count == 1 ? "" : "s")
	}
	aw, ah := png_aspect(doc)
	size, ok := png_size_for_width(o.width, aw, ah)
	if !ok {
		return nil, vdeck_fail(VDECK_EXIT_USAGE, "--width %d gives an image size vdeck cannot draw", o.width)
	}
	if !vdeck_font_found(fontconfig = true) {
		return nil, vdeck_export_failure(.No_Font, "png")
	}
	png, err := export_slide_png_bytes(doc, order[o.slide - 1], size)
	if err != .None {
		// render_png only says it failed. When no font file is where Dagda
		// looks, the fontconfig the check above counted on had none either.
		if err == .Write_Failed && !vdeck_font_found(fontconfig = false) {
			err = .No_Font
		}
		return nil, vdeck_export_failure(err, "png")
	}
	return png, {}
}

// vdeck_font_found says whether Dagda's renderer will find a font, looking
// where it looks: DAGDA_FONT, then its list of usual files, then
// fontconfig. Without this, a PNG with no font fails with Dagda's own line
// on standard error and then a vague one, where a PDF says what is wrong.
// fontconfig is only asked by the renderer itself, so with fontconfig it
// counts when it can be loaded at all; a static vdeck never can.
vdeck_font_found :: proc(fontconfig: bool) -> bool {
	lib: sdlhost.FT_Library
	if sdlhost.FT_Init_FreeType(&lib) != 0 { return false }
	defer sdlhost.FT_Done_FreeType(lib)
	opens :: proc(lib: sdlhost.FT_Library, path: string) -> bool {
		face: sdlhost.FT_Face
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		if sdlhost.FT_New_Face(lib, cpath, 0, &face) != 0 { return false }
		sdlhost.FT_Done_Face(face)
		return true
	}
	if path, ok := os.lookup_env("DAGDA_FONT", context.temp_allocator); ok && opens(lib, path) {
		return true
	}
	for path in dagda.DEFAULT_FONT_PATHS {
		if opens(lib, path) { return true }
	}
	if fontconfig {
		if fc, ok := dynlib.load_library("libfontconfig.so.1"); ok {
			dynlib.unload_library(fc)
			return true
		}
	}
	return false
}

vdeck_export_failure :: proc(err: exporter.Error, what: string) -> Vdeck_Failure {
	#partial switch err {
	case .Empty_Deck:
		return vdeck_fail(VDECK_EXIT_FAILED, "nothing to write: every slide is hidden")
	case .No_Font:
		return vdeck_fail(VDECK_EXIT_FAILED, "no TrueType font found for the %s; install one or set DAGDA_FONT", what)
	case .Invalid_Font, .Font_Subset_Failed:
		return vdeck_fail(VDECK_EXIT_FAILED, "the font could not be used for the %s", what)
	case .Invalid_Picture:
		return vdeck_fail(VDECK_EXIT_FAILED, "a picture in the presentation is damaged; the %s was not written", what)
	case .Alloc_Failed:
		return vdeck_fail(VDECK_EXIT_LIMIT, "out of memory while making the %s", what)
	}
	return vdeck_fail(VDECK_EXIT_FAILED, "the %s could not be made", what)
}

vdeck_convert :: proc(o: ^Vdeck_Options, doc: ^deck.Deck) -> (data: []u8, failure: Vdeck_Failure) {
	#partial switch o.to {
	case .Visideck:
		bytes, err := deck.save(doc)
		#partial switch err {
		case .None:
			return bytes, {}
		case .Corrupt:
			return nil, vdeck_fail(VDECK_EXIT_FAILED, "a picture in the presentation is damaged; nothing was written")
		case .Alloc_Failed, .Document_Too_Large:
			return nil, vdeck_fail(VDECK_EXIT_LIMIT, "the document is too large to save")
		}
		return nil, vdeck_fail(VDECK_EXIT_FAILED, "the document could not be saved (%v)", err)
	case .PPTX:
		bytes, err := exporter.export_pptx_bytes(doc)
		if err != .None { return nil, vdeck_export_failure(err, "pptx") }
		return bytes, {}
	case .PDF:
		bytes, err := exporter.export_pdf_bytes(doc)
		if err != .None { return nil, vdeck_export_failure(err, "pdf") }
		return bytes, {}
	case .PNG:
		return vdeck_png(o, doc)
	}
	return nil, vdeck_fail(VDECK_EXIT_USAGE, "no output format")
}

vdeck_print_failure :: proc(f: Vdeck_Failure) {
	// One line, so a caller can show it as it is.
	msg, _ := strings.replace_all(f.message, "\n", " ", context.temp_allocator)
	fmt.eprintfln("vdeck: %s", msg)
}

// vdeck_run does one command and returns the exit status. It does not
// set limits; vdeck_main does, so tests can run commands in-process.
vdeck_run :: proc(o: ^Vdeck_Options) -> int {
	data, failure := vdeck_read_input(o)
	if failure.status != 0 {
		vdeck_print_failure(failure)
		return failure.status
	}
	format: Vdeck_Format
	format, failure = vdeck_detect(o, data)
	if failure.status != 0 {
		vdeck_print_failure(failure)
		return failure.status
	}
	doc: deck.Deck
	report: exporter.Import_Report
	failure = vdeck_load(o, format, data, &doc, &report)
	delete(data)
	if failure.status != 0 {
		vdeck_print_failure(failure)
		return failure.status
	}
	defer deck.destroy(&doc)
	notes := vdeck_notes(&report)

	if o.command == .Info {
		text, ok := vdeck_info_json(&doc, format, notes)
		if !ok {
			vdeck_print_failure(vdeck_fail(VDECK_EXIT_FAILED, "could not write the JSON"))
			return VDECK_EXIT_FAILED
		}
		text = strings.concatenate({text, "\n"})
		if !vdeck_write_fd(1, transmute([]u8)text) {
			vdeck_print_failure(vdeck_fail(VDECK_EXIT_FAILED, "cannot write to standard output"))
			return VDECK_EXIT_FAILED
		}
		return VDECK_EXIT_OK
	}

	// Binary on a terminal is noise at best; the caller meant to redirect.
	if (o.output == "" || o.output == "-") && posix.isatty(1) {
		vdeck_print_failure(vdeck_fail(VDECK_EXIT_USAGE, "will not write %s to a terminal; give -o <file> or redirect standard output", VDECK_FORMAT_NAMES[o.to]))
		return VDECK_EXIT_USAGE
	}
	out: []u8
	out, failure = vdeck_convert(o, &doc)
	if failure.status != 0 {
		vdeck_print_failure(failure)
		return failure.status
	}
	failure = vdeck_write_output(o, out)
	delete(out)
	if failure.status != 0 {
		vdeck_print_failure(failure)
		return failure.status
	}
	for note in notes {
		fmt.eprintfln("note: %s", note)
	}
	return VDECK_EXIT_OK
}

vdeck_main :: proc(args: []string) -> int {
	o, failure := vdeck_parse(args)
	if failure.status != 0 {
		vdeck_print_failure(failure)
		return failure.status
	}
	switch o.command {
	case .Help:
		#partial switch o.help_topic {
		case .Convert: fmt.print(VDECK_CONVERT_USAGE)
		case .Info: fmt.print(VDECK_INFO_USAGE)
		case: fmt.print(VDECK_USAGE)
		}
		return VDECK_EXIT_OK
	case .Version:
		fmt.printfln("vdeck %s", VISIDECK_VERSION)
		return VDECK_EXIT_OK
	case .Convert, .Info, .None:
	}
	vdeck_start_timer(o.timeout_s)
	budget := Vdeck_Budget{backing = context.allocator, limit = o.max_memory_mib * runtime.Megabyte}
	context.allocator = vdeck_budget_allocator(&budget)
	return vdeck_run(&o)
}
