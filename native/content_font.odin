// Slides keep their face when the chrome follows the desktop font (#65).
//
// With App.follow_desktop_font (dagda#307) the host draws all text that
// names no family in the desktop's interface font, and a family that is
// not installed falls back to that font too. The chrome wants this: its
// buttons, menus, fields and labels name no family. A slide does not: its
// text, thumbnails, Present and Presenter View keep the face they had
// before. So while the host's own face is the desktop's, every piece of
// slide text names a family: content_family gives the deck's family when
// it is installed and otherwise the face the host loaded before it
// followed the desktop (fontconfig's sans-serif, which is what Dagda picks
// outside GNOME), by its family name.
//
// PNG export renders with a host of its own that never follows the
// desktop, and PDF and PPTX do not use the host's fonts, so exports are
// unchanged either way.
package main

import "core:c"
import "core:dynlib"
import "core:strings"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

Content_Family_Check :: struct {
	name:      [deck.MAX_NAME_BYTES]u8,
	name_len:  int,
	installed: bool,
}

Content_Fontconfig :: struct {
	lib:         dynlib.Library,
	cfg:         rawptr,
	name_parse:  proc "c" (cstring) -> rawptr,
	config_sub:  proc "c" (rawptr, rawptr, c.int) -> c.int,
	default_sub: proc "c" (rawptr),
	font_match:  proc "c" (rawptr, rawptr, ^c.int) -> rawptr,
	get_str:     proc "c" (rawptr, cstring, c.int, ^cstring) -> c.int,
	pat_destroy: proc "c" (rawptr),
	cfg_destroy: proc "c" (rawptr),
}

Content_Font :: struct {
	following:  bool, // the host was asked to follow the desktop font
	active:     bool, // the host's own face is not the content face now
	// Tests, which have no live host, set pinned to have the slides name
	// the content face as they would on a desktop that differs.
	pinned:     bool,
	family:     [DESKTOP_FAMILY_MAX]u8, // the content face's family
	family_len: int,
	path:       [DESKTOP_PATH_MAX]u8, // its regular face's file
	path_len:   int,
	// Families asked about, installed or not: a deck names at most
	// deck.MAX_FAMILIES, and the Font menu's list a few more.
	known:      [2 * deck.MAX_FAMILIES]Content_Family_Check,
	known_used: int,
	fc:         Content_Fontconfig,
}

// The host thread's; a window run has one host.
content_font: Content_Font

// content_family is the family slide text names, given the family the
// deck asks for ("" for the deck's default).
content_family :: proc(name: string) -> string {
	cf := &content_font
	if !cf.active { return name }
	if name != "" && content_family_installed(name) { return name }
	return string(cf.family[:cf.family_len])
}

// content_font_start resolves the content face, once, when the host is to
// follow the desktop font. It reports whether it found one; without it the
// host is not asked to follow, so slides can never change.
content_font_start :: proc() -> bool {
	cf := &content_font
	content_font_stop()
	if !content_fc_open(&cf.fc) { return false }
	pat := cf.fc.name_parse("sans-serif:style=Regular")
	if pat == nil { return false }
	defer cf.fc.pat_destroy(pat)
	_ = cf.fc.config_sub(cf.fc.cfg, pat, 0) // FcMatchPattern
	cf.fc.default_sub(pat)
	result: c.int
	m := cf.fc.font_match(cf.fc.cfg, pat, &result)
	if m == nil { return false }
	defer cf.fc.pat_destroy(m)
	fam, file: cstring
	if cf.fc.get_str(m, "family", 0, &fam) != 0 || fam == nil { return false }
	if cf.fc.get_str(m, "file", 0, &file) != 0 || file == nil { return false }
	f, p := string(fam), string(file)
	if len(f) == 0 || len(f) > len(cf.family) || len(p) == 0 || len(p) > len(cf.path) { return false }
	cf.family_len = copy(cf.family[:], f)
	cf.path_len = copy(cf.path[:], p)
	cf.following = true
	return true
}

// content_font_refresh runs at the start of each frame: the content face
// is needed only while the host's own face is another one, which is never
// so on a headless driver, whose face is fixed.
content_font_refresh :: proc() {
	cf := &content_font
	cf.active = cf.pinned
	if !cf.following || cf.pinned { return }
	// Dagda keeps its fixed face on these drivers, following or not.
	if driver := string(sdl.GetCurrentVideoDriver()); driver == "dummy" || driver == "offscreen" { return }
	loaded := sdlhost.default_font_path()
	cf.active = loaded != "" && loaded != string(cf.path[:cf.path_len])
}

content_font_stop :: proc() {
	cf := &content_font
	content_fc_close(&cf.fc)
	cf^ = {}
}

// content_family_installed asks fontconfig, once per name, whether the
// family is installed. As Dagda does, only a face whose own family name is
// the one asked for counts, not a substitute fontconfig offers.
content_family_installed :: proc(name: string) -> bool {
	cf := &content_font
	for &k in cf.known[:cf.known_used] {
		if strings.equal_fold(string(k.name[:k.name_len]), name) { return k.installed }
	}
	installed := content_fc_has_family(&cf.fc, name)
	if cf.known_used < len(cf.known) && len(name) <= len(cf.known[0].name) {
		k := &cf.known[cf.known_used]
		k.name_len = copy(k.name[:], name)
		k.installed = installed
		cf.known_used += 1
	}
	return installed
}

@(private = "file")
content_fc_open :: proc(fc: ^Content_Fontconfig) -> bool {
	when ODIN_OS != .Linux { return false }
	if fc.cfg != nil { return true }
	lib, loaded := dynlib.load_library("libfontconfig.so.1")
	if !loaded { return false }
	init_load := cast(proc "c" () -> rawptr)dynlib.symbol_address(lib, "FcInitLoadConfigAndFonts")
	fc.name_parse = cast(proc "c" (cstring) -> rawptr)dynlib.symbol_address(lib, "FcNameParse")
	fc.config_sub = cast(proc "c" (rawptr, rawptr, c.int) -> c.int)dynlib.symbol_address(lib, "FcConfigSubstitute")
	fc.default_sub = cast(proc "c" (rawptr))dynlib.symbol_address(lib, "FcDefaultSubstitute")
	fc.font_match = cast(proc "c" (rawptr, rawptr, ^c.int) -> rawptr)dynlib.symbol_address(lib, "FcFontMatch")
	fc.get_str = cast(proc "c" (rawptr, cstring, c.int, ^cstring) -> c.int)dynlib.symbol_address(lib, "FcPatternGetString")
	fc.pat_destroy = cast(proc "c" (rawptr))dynlib.symbol_address(lib, "FcPatternDestroy")
	fc.cfg_destroy = cast(proc "c" (rawptr))dynlib.symbol_address(lib, "FcConfigDestroy")
	if init_load == nil || fc.name_parse == nil || fc.config_sub == nil || fc.default_sub == nil ||
	   fc.font_match == nil || fc.get_str == nil || fc.pat_destroy == nil || fc.cfg_destroy == nil {
		dynlib.unload_library(lib)
		fc^ = {}
		return false
	}
	fc.cfg = init_load()
	if fc.cfg == nil {
		dynlib.unload_library(lib)
		fc^ = {}
		return false
	}
	fc.lib = lib
	return true
}

@(private = "file")
content_fc_close :: proc(fc: ^Content_Fontconfig) {
	if fc.cfg != nil { fc.cfg_destroy(fc.cfg) }
	if fc.lib != nil { dynlib.unload_library(fc.lib) }
	fc^ = {}
}

@(private = "file")
content_fc_has_family :: proc(fc: ^Content_Fontconfig, name: string) -> bool {
	if fc.cfg == nil || name == "" { return false }
	// fontconfig's name syntax gives '\', '-', ':' and ',' meaning.
	b := strings.builder_make(context.temp_allocator)
	for r in name {
		if r == '\\' || r == '-' || r == ':' || r == ',' { strings.write_byte(&b, '\\') }
		strings.write_rune(&b, r)
	}
	strings.write_string(&b, ":weight=80:slant=0")
	cpat := strings.clone_to_cstring(strings.to_string(b), context.temp_allocator)
	pat := fc.name_parse(cpat)
	if pat == nil { return false }
	defer fc.pat_destroy(pat)
	_ = fc.config_sub(fc.cfg, pat, 0)
	fc.default_sub(pat)
	result: c.int
	m := fc.font_match(fc.cfg, pat, &result)
	if m == nil { return false }
	defer fc.pat_destroy(m)
	for n := c.int(0); n < 16; n += 1 {
		fam: cstring
		if fc.get_str(m, "family", n, &fam) != 0 || fam == nil { break }
		if strings.equal_fold(string(fam), name) {
			file: cstring
			if fc.get_str(m, "file", 0, &file) != 0 || file == nil { return false }
			f := string(file)
			return len(f) > 0 && !strings.has_suffix(f, ".pcf") && !strings.has_suffix(f, ".pcf.gz") && !strings.has_suffix(f, ".bdf")
		}
	}
	return false
}
