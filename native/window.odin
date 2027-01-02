// The VisiDeck window as one Dagda canvas: one page of thumbnails and
// the selected slide’s editable headline and body.
//
// The host owns focus, the caret, selection, input-method composition
// and painting. This file owns what is VisiDeck's: which slide is
// selected, how a visual field maps to a deck title, and how a finished
// edit, an undo or an agent's proposal reaches the deck.
package main

import "core:strings"
import "dagda:dagda"
import "dagda:dagda/driver"
import "dagda:dagda/sdlhost"
import "dagda:dagda/spelldict"
import deck "../deck"
import bridge "../edit_bridge"
import exporter "../export"
import sdl "vendor:sdl3"

DESKTOP_AUTHOR :: deck.Author_Id(1)
PERSON :: deck.Actor{author = DESKTOP_AUTHOR, origin = .Human}
// A local agent edits on the desktop author's behalf, so its changes
// share that author's undo history.
AGENT :: deck.Actor{author = DESKTOP_AUTHOR, origin = .Agent}

// Thumbnail pagination: one page of slides at a time.
OUTLINE_PAGE_SIZE :: 12

ADD_SLIDE_LABEL :: "Add Slide"
DUPLICATE_LABEL :: "Duplicate"
MOVE_UP_LABEL :: "Move Up"
SAVE_LABEL :: "Save"
SAVE_AS_LABEL :: "Save As"
EXPORT_PDF_LABEL :: "Export PDF"
EXPORT_PPTX_LABEL :: "Export PowerPoint"
// The longest path the window keeps for its document.
MAX_PATH :: 4096
SAVED_MESSAGE :: "Saved"
EXPORTED_PDF_MESSAGE :: "Exported PDF"
EXPORTED_PPTX_MESSAGE :: "Exported PowerPoint"

// VisiDeck's editing accents: the blue selection, preedit background and
// focus border it has always had. The caret is left to Dagda, which draws
// it in the field's text colour, one logical pixel wide, blinking at the
// desktop's rate.
EDITING_COLORS :: sdlhost.Editing_Colors{
	selection          = sdl.Color{58, 108, 190, 255},
	preedit_background = sdl.Color{62, 78, 118, 255},
	focus_border       = sdl.Color{108, 178, 255, 255},
}

CORRUPT_PICTURE_MESSAGE :: "A picture in this deck is damaged. Remove it or reopen a good copy."

// Save_Error is why a save did not happen. After any of them the
// document on disk is what it was and the deck is untouched.
Save_Error :: enum {
	None,
	// The deck could not be encoded.
	Encode_Failed,
	Invalid_Picture,
	// The temporary file beside the document could not be created.
	Create_Failed,
	// The temporary file could not be written in full or flushed.
	Write_Failed,
	// The destination is there but could not be looked at, so the new
	// file could not be given its permissions.
	Inspect_Failed,
	// The destination is something other than an ordinary file: a
	// named pipe, a directory, a device. It is left alone.
	Not_A_File,
	// The temporary file could not be moved over the document.
	Replace_Failed,
	// Save As could not ask where to save: the chooser did not open.
	Chooser_Failed,
	// The chosen path is longer than MAX_PATH.
	Path_Too_Long,
}

// Ask for a path for w.choosing for Open, Save As or Export PDF,
// starting at current. The chooser delivers its answer later on the
// window thread.
Choose_Proc :: #type proc(w: ^Window, current: string) -> bool

// Save_Proc writes the whole deck to path. It must leave the file at
// path either as it was or complete, and must not change the deck.
Save_Proc :: #type proc(doc: ^deck.Deck, path: string) -> Save_Error

// Export_Error is why a PDF export did not happen. After any of them
// the deck and its saved path are untouched.
Export_Error :: enum {
	None,
	Empty_Deck,
	No_Font,
	Invalid_Font,
	Invalid_Picture,
	Font_Subset_Failed,
	Alloc_Failed,
	Write_Failed,
	Chooser_Failed,
	Path_Too_Long,
}

// Export_Kind records which format owns the export status line.
Export_Kind :: enum {
	PDF,
	PPTX,
	PNG,
}

// Export_PDF_Proc writes the deck as a 16:9 PDF to path without changing
// the deck or the document's save path.
Export_PDF_Proc :: #type proc(doc: ^deck.Deck, path: string) -> exporter.Error

// Export_PPTX_Proc writes the deck as a 16:9 PowerPoint (.pptx) to path
// without changing the deck or the document's save path.
Export_PPTX_Proc :: #type proc(doc: ^deck.Deck, path: string) -> exporter.Error

export_error_from_pdf :: proc(err: exporter.Error) -> Export_Error {
	switch err {
	case .None:
		return .None
	case .Invalid_Picture:
		return .Invalid_Picture
	case .Empty_Deck:
		return .Empty_Deck
	case .No_Font:
		return .No_Font
	case .Invalid_Font:
		return .Invalid_Font
	case .Font_Subset_Failed:
		return .Font_Subset_Failed
	case .Alloc_Failed:
		return .Alloc_Failed
	case .Write_Failed:
		return .Write_Failed
	}
	return .Write_Failed
}

export_error_message :: proc(kind: Export_Kind, err: Export_Error) -> string {
	switch err {
	case .None:
		switch kind {
		case .PDF:  return EXPORTED_PDF_MESSAGE
		case .PPTX: return EXPORTED_PPTX_MESSAGE
		case .PNG:  return EXPORTED_PNG_MESSAGE
		}
	case .Invalid_Picture:
		return CORRUPT_PICTURE_MESSAGE
	case .Empty_Deck:
		return kind == .PDF ? "Not exported: every slide is hidden." : "Not exported: the deck has no slides."
	case .No_Font, .Invalid_Font, .Font_Subset_Failed:
		return kind == .PNG ? "Not exported: could not prepare a font for PNG export." : "Not exported: could not prepare a PDF font."
	case .Alloc_Failed, .Write_Failed:
		switch kind {
		case .PDF:  return "Not exported: could not write the PDF file."
		case .PPTX: return "Not exported: could not write the PowerPoint file."
		case .PNG:  return "Not exported: could not write the PNG file."
		}
	case .Chooser_Failed:
		return "Not exported: the file chooser could not be opened."
	case .Path_Too_Long:
		return "Not exported: that path is too long."
	}
	return ""
}

export_pdf_error_message :: proc(err: Export_Error) -> string {
	return export_error_message(.PDF, err)
}

export_pptx_error_message :: proc(err: Export_Error) -> string {
	return export_error_message(.PPTX, err)
}

export_png_error_message :: proc(err: Export_Error) -> string {
	return export_error_message(.PNG, err)
}

save_error_message :: proc(err: Save_Error) -> string {
	switch err {
	case .None:
		return SAVED_MESSAGE
	case .Invalid_Picture:
		return CORRUPT_PICTURE_MESSAGE
	case .Encode_Failed:
		return "Not saved: the deck could not be encoded."
	case .Create_Failed:
		return "Not saved: could not create a file beside the document."
	case .Write_Failed:
		return "Not saved: could not write the new file."
	case .Inspect_Failed:
		return "Not saved: could not read the document's permissions."
	case .Not_A_File:
		return "Not saved: that is not an ordinary file."
	case .Replace_Failed:
		return "Not saved: could not replace the document."
	case .Chooser_Failed:
		return "Not saved: the file chooser could not be opened."
	case .Path_Too_Long:
		return "Not saved: that path is too long."
	}
	return ""
}
MOVE_DOWN_LABEL :: "Move Down"
DECK_FULL_LABEL :: "Deck is full"
// The title a slide added from the window starts with.
NEW_SLIDE_TITLE :: "Untitled slide"

// An outline row is the document's title: it carries the deck's own
// title ID and role, and it is the only element an agent can edit. The
// headline shows the same title under an ID of its own, which no deck
// object uses and no edit is advertised for.
//
// A title ID can be any non-zero u64, so no fixed ID or offset is safe
// for the elements that are not document objects. window_sync gives
// them IDs outside the deck's live, undoable and upcoming IDs,
// and the window finds a field's title by looking
// it up, never by arithmetic on the ID.
//
// The deck can grow while the window is open. The host is given its
// lists once, when it starts, and reads them again whenever it needs
// them; it keeps focus, the caret, the selection and a composition by
// the ID of the field they are in. So:
//
//   - the lists the host holds are as long as the largest deck needs
//     from the start, and window_sync rewrites what is in them;
//   - a field's ID never changes while the field exists. A headline's ID
//     is chosen clear of every title ID the deck will assign
//     (deck.upcoming_title_ids), so a new slide's title cannot land on
//     a field the person is typing in.
ROLE_HEADLINE :: "canvas.headline"
ROLE_SLIDE :: "canvas.slide"
ROLE_SELECTED :: "outline.selected"
ROLE_ADD_SLIDE :: "deck.add_slide"
ROLE_DUPLICATE :: "deck.duplicate_slide"
ROLE_MOVE_UP :: "deck.move_up"
ROLE_SAVE :: "deck.save"
ROLE_SAVE_AS :: "deck.save_as"
ROLE_EXPORT_PDF :: "deck.export_pdf"
ROLE_EXPORT_PPTX :: "deck.export_pptx"
ROLE_SAVE_STATUS :: "deck.save_status"
ROLE_MOVE_DOWN :: "deck.move_down"

// Room for chrome surfaces/dividers, dashed placeholder frames, one page of
// thumbnails, the slide sheet, headline, body, shapes, notes pane, toolbar
// and status bar. The menus are not canvas elements: the host draws them.
ELEMENT_COUNT :: deck.MAX_SLIDE_SHAPES + 1 + LAYERS_ELEMENT_COUNT + REVIEW_ELEMENT_COUNT + RIBBON_ELEMENTS + SELECTION_PANE_ROW_CONTROLS + SELECTION_PANE_ROWS + 5 + BACKDROP_CANVAS_SLOTS * BACKDROP_IDS + deck.MAX_LAYERS * (BOX_DECORATIONS + 5) + 96 + MAX_LAYOUT_CHOICES + GUIDE_ELEMENT_COUNT + SNAP_ELEMENT_COUNT + RULER_ELEMENT_COUNT + 2 + SHAPE_TEXT_LABELS + THUMB_GRAPHICS + OUTLINE_PAGE_SIZE * THUMB_PARTS + 6 + deck.MAX_SLIDE_SHAPES + CROP_VIEW_ID_COUNT + max(OUTLINE_PAGE_SIZE + 2 + 11 + len(TOOLBAR_COMMANDS) + BOX_DECORATIONS, PRESENT_ELEMENT_COUNT)

// Field pairs a deck title with the element that shows it on the slide.
// The outline row for the title uses the title's own ID.
Field :: struct {
	title:          dagda.Object_Id,
	headline:       dagda.Object_Id,
	row_ids:        [Slide_Command]dagda.Object_Id,
	row_layout_ids: [MAX_LAYOUT_CHOICES]dagda.Object_Id,
}

WINDOW_MAX_EDITS :: 13 * deck.MAX_SLIDES + 20 + len(bridge.GROUP_EDITS) * deck.MAX_SLIDE_GROUPS + 2 * len(bridge.OBJECT_META_EDITS) + len(bridge.BACKGROUND_EDITS) + len(bridge.HEADER_FOOTER_EDITS) + bridge.PLACEHOLDER_EDIT_COUNT * deck.MAX_PLACEHOLDERS + len(bridge.GUIDE_EDITS) + (1 + len(bridge.OBJECT_META_EDITS) + len(bridge.SHAPE_EDITS) + len(bridge.SHAPE_TEXT_EDITS)) * deck.MAX_SLIDE_SHAPES

Window :: struct {
	keyboard: Keyboard,
	palette:  ^Palette_Storage,
	viewport:   dagda.Size,
	chrome:     Chrome_State,
	zoom:       Zoom_State,
	format: Format_View,
	painter: Format_Painter,
	rebuild_handle: sdlhost.Rebuild_Handle,
	editor_window_id: sdlhost.Window_Id,
	appearance: Appearance_View,
	shapes: Shape_View,
	shape_text: Shape_Text_State,
	shape_paths: Shape_Paths, // preset shape outlines (#53)
	adjust: Adjust_Drag, // a preset's adjustment handle (#53)
	thumbs: Thumbnails,
	sorter: Sorter,
	master_view: Master_View,
	selection_pane: Selection_Pane,
	help:   Help_State,
	symbol: Symbol_State,
	png_export: PNG_Export_State,
	format_bg: Format_Background_State,
	hf: Header_Footer_Dialog,
	stack: Stack_Dialog,
	comments: Comments_Dialog,
	crop: Crop_Mode, // picture crop mode (#82)
	review: Review_View, // an agent's plan under review (#78)
	layers: Layers_View, // View > Layers (#77)
	size_dialog: Size_Dialog, // Size and Position (#82)
	slide_size_dialog: Slide_Size_Dialog, // Design > Slide Size > Custom Size…
	alt_text: Alt_Text_Dialog, // a picture's Alt Text… (#28)
	links: Window_Links, // Insert > Link… and links in Present (#24)
	import_notice: Import_Notice,
	find:   Find_State,
	guides: Guides_View,
	snap:   Snap_View,
	desktop: Desktop_State,
	// Every family entry the host borrows: format.families, then chrome.families.
	text_families: []sdlhost.Text_Family_Entry,
	theme_ids: [deck.Theme]dagda.Object_Id,
	slide_layout: Layout_View,
	placement: Placement,
	lock_single: [1]dagda.Object_Id,
	box_styles_used: int,
	span_storage: ^[LAYER_STYLES][dynamic]dagda.Text_Style_Span,
	// The last five: Header & Footer's two fields, Insert Symbol's search,
	// and Find's two fields.
	placeholders: [11+deck.MAX_SLIDE_SHAPES+deck.MAX_PLACEHOLDERS]sdlhost.Text_Placeholder, // +3: Size and Position (#82)
	box: Box_Edit,
	recovery: ^Recovery,
	doc:        ^deck.Deck,
	edit_count: int,
	selected:   deck.Slide_Id,
	// How many slides the deck had at the last window_sync. Only the
	// first count entries of fields are in use.
	count:      int,
	// One entry per title, in presentation order.
	fields:     [deck.MAX_SLIDES]Field,
	// The slide sheet and the status line.
	slide_id:   dagda.Object_Id,
	// The first of the backdrops' view IDs (see backdrop_namespace).
	backdrop_base: dagda.Object_Id,
	backdrop_text_used: int, // of the art text label pool, this frame
	backdrop_drawn: [BACKDROP_CANVAS_SLOTS]bool,
	// The date and slide number text each canvas slot draws this frame.
	footer_texts: [BACKDROP_CANVAS_SLOTS]Footer_Texts,
	status_id:  dagda.Object_Id,
	status_notes_id: dagda.Object_Id,
	notes_placeholder_id: dagda.Object_Id,
	debug_status_id: dagda.Object_Id,
	// The menu bar's items: Add Slide, Move Up and Move Down, Save and
	// Save As, Duplicate, Undo, and the View menu's show and hide of the
	// toolbar. Each carries its command's role; see command_id.
	add_id:     dagda.Object_Id,
	up_id:      dagda.Object_Id,
	down_id:    dagda.Object_Id,
	save_id:    dagda.Object_Id,
	// The line that says what the last save came to.
	save_status_id: dagda.Object_Id,
	save_as_id: dagda.Object_Id,
	// The mark beside the selected slide's row.
	mark_id:    dagda.Object_Id,
	dup_id:     dagda.Object_Id,
	undo_id:    dagda.Object_Id,
	toggle_toolbar_id: dagda.Object_Id,
	toggle_notes_id: dagda.Object_Id,
	present_id: dagda.Object_Id,
	present_first_id: dagda.Object_Id,
	use_presenter_view_id: dagda.Object_Id,
	audience_display_id: dagda.Object_Id,
	delete_id: dagda.Object_Id,
	export_menu_id: dagda.Object_Id,
	export_pdf_id: dagda.Object_Id,
	export_pptx_id: dagda.Object_Id,
	export_png_id: dagda.Object_Id,
	page_up_id, page_down_id: dagda.Object_Id,
	ids_revision: dagda.Revision,
	// The toolbar's buttons, in TOOLBAR_COMMANDS order.
	toolbar_ids: [len(TOOLBAR_COMMANDS)]dagda.Object_Id,
	tooltips: [SELECTION_PANE_ROW_TOOLTIP_BASE + SELECTION_PANE_ROWS]dagda.Tooltip,
	notes_toggle: [RIBBON_TOGGLE_BASE + RIBBON_TOGGLES]dagda.Toggle_Button,
	field_colors: [12+deck.MAX_SLIDE_SHAPES+deck.MAX_PLACEHOLDERS]sdlhost.Field_Editing_Colors,
	// The chrome fields' text size, borrowed by sdlhost.App.field_styles (chrome_fields.odin).
	field_styles: [CHROME_FIELD_SLOTS]dagda.Field_Style,
	// What the host borrows for its menu bar and the rows' menus.
	menus:      Menus,
	// Whether the toolbar is put away.
	toolbar_hidden: bool,
	// Whether the speaker-notes pane is shown in the editor (kept for the session).
	notes_shown: bool,
	// Label styles borrowed by sdlhost.App.label_styles (slots 0..1 Present, slots 2..4 editor placeholders).
	label_styles: []dagda.Label_Style_Entry,
	// The presentation, while there is one; see present.odin.
	presenting:  bool,
	present_focus_id: dagda.Object_Id,
	present_focus_slide: deck.Slide_Id,
	bullet_edit_text: strings.Builder,
	list_proposal: dagda.Object_Id,
	// A renumbered list edit waiting for its commit (body_before_commit).
	list_text: strings.Builder,
	list_format: Maybe(deck.Formatting),
	present:     Presentation,
	layout:     Toolbar_Layout,
	ribbon:     Ribbon_State,
	ribbon_body: Ribbon_Body,
	app_images: []sdlhost.Image_Source, // shapes' images, then the ribbon's icons
	// Where Save writes: the file the deck was opened from, or the one
	// the last Save As that worked wrote. Empty for a deck that has
	// neither, which Save cannot save. The window keeps its own copy,
	// in path_buf.
	path:       string,
	path_buf:   [MAX_PATH]u8,
	// What writes the deck to a path, and what asks for a path.
	save:       Save_Proc,
	choose:     Choose_Proc,
	// What exports the deck to PDF, PowerPoint, or PNG (uses the same chooser seam).
	export_pdf:  Export_PDF_Proc,
	export_pptx: Export_PPTX_Proc,
	export_png:  Export_PNG_Proc,
	// A chooser is open and has not answered.
	choosing:   Chooser_Mode,
	chooser_revision: dagda.Revision,
	// What the last Save came to, and the deck revision it wrote.
	save_tried: bool,
	save_error: Save_Error,
	saved_revision: dagda.Revision,
	// What the last Export came to, and whether it owns the status line.
	export_tried:      bool,
	export_kind:       Export_Kind,
	export_error:      Export_Error,
	exported_revision: dagda.Revision,
	status_is_export:  bool,
	// New, Open, the close guard and recent files;
	// see file_lifecycle.odin.
	file:       File_State,
	shortcuts:  [FILE_SHORTCUT_SLOTS]sdlhost.Menu_Shortcut,
	// Locally editable fields on the selected slide (plus the symbol search and find/replace fields when open). The host borrows these slots.
	multiline: [3+deck.MAX_SLIDE_SHAPES+deck.MAX_PLACEHOLDERS]dagda.Object_Id,
	// Fields in which Tab and Shift+Tab indent: the body and further body,
	// subtitle and content placeholders. The host keeps the whole array,
	// so unused slots repeat the body.
	tab_targets: [1+deck.MAX_PLACEHOLDERS]dagda.Object_Id,
	editable:  [12+deck.MAX_SLIDE_SHAPES+deck.MAX_PLACEHOLDERS]dagda.Object_Id,
	// The host borrows this fixed buffer across frames. Unused entries
	// have the invalid object ID zero.
	advertised: [WINDOW_MAX_EDITS]dagda.Advertised_Edit,
	elements:   []dagda.Canvas_Element,
	position_buf: [32]u8,
	debug_status_buf: [64]u8,
	test_object_clipboard: Maybe([]u8),
	test_slide_clipboard:  ^[dynamic]u8,
}

// Match the previous frame by title ID so a reorder keeps the headline
// and its row's menu item IDs together.
field_for_title :: proc(w: ^Window, title: dagda.Object_Id) -> Field {
	for field in w.fields[:w.count] {
		if field.title == title {
			return field
		}
	}
	return {title = title}
}

headline_id :: proc(w: ^Window, title: dagda.Object_Id) -> dagda.Object_Id {
	return field_for_title(w, title).headline
}

// is_title reports whether an element ID is an outline row, which is to
// say a title of the deck.
is_title :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	for field in w.fields[:w.count] {
		if field.title == id {
			return true
		}
	}
	return false
}

// Non-document element IDs shared by every slide. Each field keeps its
// own headline and row command IDs separately.
VIEW_ID_COUNT :: (deck.MAX_LAYERS - 1) * BOX_DECORATIONS + 1 + CHROME_ID_COUNT + ZOOM_EXTRA_ID_COUNT + (SELECTION_PANE_ID_COUNT - 2) + APPEARANCE_CONTROL_IDS + 9 + BOX_DECORATIONS + 8 + int(TEST_ADD_SLIDE) + len(Command) + len(TOOLBAR_COMMANDS) + PRESENT_ELEMENT_COUNT + PRESENTER_VIEW_ID_COUNT + AUDIENCE_DISPLAY_ITEMS + FILE_VIEW_ID_COUNT + HELP_VIEW_ID_COUNT + SYMBOL_VIEW_ID_COUNT + PNG_EXPORT_VIEW_ID_COUNT + FORMAT_BACKGROUND_VIEW_ID_COUNT + 1 + HEADER_FOOTER_VIEW_ID_COUNT + 3 + STACK_VIEW_ID_COUNT + COMMENTS_VIEW_ID_COUNT + 2 + FIND_VIEW_ID_COUNT + IMPORT_NOTICE_VIEW_ID_COUNT + GUIDE_VIEW_ID_COUNT - 13 + CROP_VIEW_ID_COUNT + SIZE_VIEW_ID_COUNT + SLIDE_SIZE_DIALOG_VIEW_ID_COUNT + ALT_TEXT_VIEW_ID_COUNT + LINK_VIEW_ID_COUNT + PRESENT_LINK_CAP + SNAP_VIEW_ID_COUNT + (MAX_LAYOUT_CHOICES - 4) + TOOLBAR_LAYOUT_ID_COUNT + RIBBON_ID_COUNT + REVIEW_VIEW_ID_COUNT + LAYERS_VIEW_ID_COUNT + 1

view_ids :: proc(w: ^Window) -> (ids: [VIEW_ID_COUNT]^dagda.Object_Id, n: int) {
	first := [?]^dagda.Object_Id {
		&w.sorter.command, &w.sorter.open, &w.sorter.marker,
		&w.slide_layout.open_id, &w.slide_layout.reset_id, &w.slide_layout.hide_id, &w.slide_layout.choices[0], &w.slide_layout.choices[1],
		&w.slide_layout.choices[2], &w.slide_layout.choices[3], &w.placement.id, &w.menus.clipboard_ids[0], &w.menus.clipboard_ids[1], &w.menus.clipboard_ids[2], &w.menus.clipboard_ids[3], &w.painter.menu_id,
		&w.status_id, &w.add_id, &w.up_id, &w.down_id, &w.save_id, &w.save_as_id, &w.save_status_id, &w.mark_id, &w.dup_id,
		&w.undo_id, &w.toggle_toolbar_id, &w.toggle_notes_id,
		&w.zoom.zoom_in_id, &w.zoom.zoom_out_id, &w.zoom.zoom_fit_id,
		&w.zoom.status_id, &w.zoom.vtrack_id, &w.zoom.vthumb_id, &w.zoom.htrack_id, &w.zoom.hthumb_id,
		&w.export_menu_id, &w.export_pdf_id, &w.export_pptx_id, &w.export_png_id,
		&w.adjust.id,
	}
	for id in first {
		ids[n] = id
		n += 1
	}
	for &id in w.slide_layout.choices[4:] {
		ids[n] = &id
		n += 1
	}
	for &id in w.toolbar_ids[:int(TOOLBAR_PRESENT)] {
		ids[n] = &id
		n += 1
	}
	ids[n] = &w.present_id
	n += 1
	ids[n] = &w.toolbar_ids[TOOLBAR_PRESENT]
	n += 1
	for id in ([3]^dagda.Object_Id{&w.present.sheet_id, &w.present.title_id, &w.present.position_id}) {
		ids[n] = id
		n += 1
	}
	for &id in w.present.control_ids {
		ids[n] = &id
		n += 1
	}
	ids[n] = &w.present.body_id
	n += 1
	ids[n] = &w.present_first_id
	n += 1
	ids[n] = &w.use_presenter_view_id
	n += 1
	ids[n] = &w.audience_display_id
	n += 1
	for &id in w.present.displays.item_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.present.presenter_ids {
		ids[n] = &id
		n += 1
	}
	ids[n] = &w.delete_id
	n += 1
	ids[n] = &w.page_up_id
	n += 1
	ids[n] = &w.page_down_id
	n += 1
	for &id in w.appearance.menu_ids { ids[n]=&id; n+=1 }
	for &id in w.appearance.ids { ids[n]=&id; n+=1 }
	for &id in w.format.ids { ids[n]=&id; n+=1 }
	for &id in w.toolbar_ids[TOOLBAR_PRESENT+1:] { ids[n]=&id; n+=1 }
	for &id in w.file.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.help.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.symbol.storage.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.png_export.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.format_bg.view_ids {
		ids[n] = &id
		n += 1
	}
	ids[n] = &w.format_bg.command
	n += 1
	for &id in w.hf.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.hf.commands {
		ids[n] = &id
		n += 1
	}
	for &id in w.stack.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.comments.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.comments.commands {
		ids[n] = &id
		n += 1
	}
	for &id in w.crop.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.size_dialog.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.slide_size_dialog.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.alt_text.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.links.dialog.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.links.action_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.find.storage.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.import_notice.view_ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.guides.ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.snap.ids {
		ids[n] = &id
		n += 1
	}
	for &id in w.desktop.menu_ids {
		ids[n] = &id
		n += 1
	}
	ids[n] = &w.status_notes_id
	n += 1
	ids[n] = &w.notes_placeholder_id
	n += 1
	when TEST_ADD_SLIDE {
		ids[n] = &w.debug_status_id
		n += 1
	}
	for command in ([?]Command{.Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Distribute_Horizontal, .Distribute_Vertical, .Lock, .Group, .Ungroup, .Stack_Layout, .Rotate_Menu, .Rotate_Right, .Rotate_Left, .Flip_Horizontal, .Flip_Vertical, .Center_On_Slide, .Middle_On_Slide, .Smaller_Text, .Larger_Text, .Text_Box, .Duplicate_Box, .Front, .Back, .Fill_Slide, .Rectangle, .Ellipse, .Line, .Picture, .Shape_Delete, .Forward, .Backward, .Text_Top, .Text_Middle, .Text_Bottom, .Strikethrough, .Highlight, .Clear_Formatting, .Change_Case, .Sentence_Case, .Lowercase, .Uppercase, .Capitalize_Words, .Numbering, .Text_Valign, .List_Menu, .Crop_Menu, .Crop, .Aspect_1_1, .Aspect_4_3, .Aspect_3_2, .Aspect_16_9, .Aspect_3_4, .Aspect_2_3, .Aspect_9_16, .Crop_Fill, .Crop_Fit, .Reset_Picture, .Size_Position, .Alt_Text, .Link, .Remove_Link, .Slide_Size_Menu, .Slide_Size_Wide, .Slide_Size_Standard, .Slide_Size_Custom, .Shapes_Menu, .Rounded_Rectangle, .Triangle, .Right_Arrow, .Left_Arrow, .Up_Arrow, .Down_Arrow, .Chevron, .Star, .Callout}) {
		ids[n] = command_id(w, command)
		n += 1
	}
	for &id in w.theme_ids {
		ids[n] = &id
		n += 1
	}
	for &color in w.box.decorations[:BOX_DECORATIONS] {
		color.role = .Selection
		ids[n] = &color.id
		n += 1
	}
	for &id in w.box.extra_ids { ids[n] = &id; n += 1 }
	n += chrome_view_ids(w, ids[n:])
	n += selection_pane_view_ids(w, ids[n:])
	n += ribbon_view_ids(w, ids[n:])
	n += ribbon_view_ids_body(w, ids[n:])
	n += review_view_ids(w, ids[n:])
	n += layers_view_ids(w, ids[n:])
	return
}

// The document reserves both its live IDs and those needed for undo or
// future slides. Build a set once per revision for all view allocations.
reserve_document_ids :: proc(ids: ^deck.Ids, occupied: ^map[dagda.Object_Id]bool) {
	occupied^[0] = true
	for id in ids.structural[:ids.n] { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.notes[:ids.note_count] { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.bodies[:ids.body_count] { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.retired { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.shapes { occupied^[dagda.Object_Id(id)] = true }
	for &removed in ids.deleted {
		s := &removed.slide
		occupied^[dagda.Object_Id(s.id)] = true
		occupied^[deck.title_field(s).info.id] = true
		occupied^[deck.body_field(s).info.id] = true
		occupied^[s.notes.info.id] = true
	}
}

// Keep surviving view IDs. A load may claim one outright, and deleting
// or restoring a slide changes the set of IDs reserved for future growth.
sync_view_ids :: proc(w: ^Window) {
	doc_ids := deck.reserved_ids(w.doc)
	used := make(map[dagda.Object_Id]bool)
	defer delete(used)
	reserve_document_ids(&doc_ids, &used)
	highest: u64
	for id in doc_ids.structural[:doc_ids.n] {
		highest = max(highest, id)
	}
	// Start away from both ends of the allocator and its current
	// structural frontier, so deleting a neighbour preserves caret identity.
	next := dagda.Object_Id(highest < 1 << 31 ? 1 << 32 : highest / 2)
	view, n := view_ids(w)
	layouts := layout_choice_count(w)
	keep :: proc(id: ^dagda.Object_Id, used: ^map[dagda.Object_Id]bool) {
		if used^[id^] {
			id^ = 0
		} else if id^ != 0 {
			used^[id^] = true
		}
	}
	assign :: proc(id, next: ^dagda.Object_Id, used: ^map[dagda.Object_Id]bool) {
		if id^ != 0 {
			return
		}
		for used^[next^] {
			next^ += 1
		}
		id^ = next^
		used^[id^] = true
		next^ += 1
	}
	for &field in w.fields[:w.count] {
		keep(&field.headline, &used)
		for &id in field.row_ids {
			keep(&id, &used)
		}
		// Only the deck's layouts have row items, so only they hold IDs.
		for &id in field.row_layout_ids[:layouts] {
			keep(&id, &used)
		}
	}
	for id in view[:n] {
		keep(id, &used)
	}
	master_view_keep_ids(w, &used)
	for &field in w.fields[:w.count] {
		assign(&field.headline, &next, &used)
		for &id in field.row_ids {
			assign(&id, &next, &used)
		}
		for &id in field.row_layout_ids[:layouts] {
			assign(&id, &next, &used)
		}
	}
	for id in view[:n] {
		assign(id, &next, &used)
	}
	object_menus_sync_ids(w, &next, &used)
	// Last, so Slide Master view's IDs leave every other view ID as it was.
	master_view_assign_ids(w, &next, &used)
	w.box.decorations[BOX_DECORATIONS] = {id=w.mark_id, role=.Selection}
	backdrop_namespace(w, &used)
	thumbnail_namespace(w, used)
	shape_text_namespace(w, used)
	shape_path_namespace(w, used)
	// Row IDs exist only while the pane is open, so the mask is checked
	// against every live ID only then; opening the pane forces this pass.
	w.selection_pane.mask_valid = w.selection_pane.open
	if w.selection_pane.open { selection_pane_namespace(w, used) }
}

// window_sync brings the window's fields into line with the deck as it
// is now: a field per title in presentation order, and the lists the
// host and an agent read. It runs before every frame is described, so
// a slide added since the last frame is on screen, editable and
// discoverable in the next one.
//
// A title that was there before keeps its headline's ID, and with it
// whatever the host holds for that field: focus, caret, selection,
// composition. A new title gets a new headline ID. The one case in
// which an existing view element is given a new ID is a document opened
// over the deck whose titles use it; nothing of the old document's
// editing state means anything then.
window_sync :: proc(w: ^Window) {
	shape_text_sync(w)
	order, count := deck.slide_order(w.doc)
	if w.count == 0 {
		w.sorter.drag = {}
		w.box.selected, w.box.drag = 0, {}
	}
	if w.count == 0 || w.ids_revision != w.doc.revision || (w.selection_pane.open && !w.selection_pane.mask_valid) {
		fresh: [deck.MAX_SLIDES]Field
		for slide, i in order[:count] {
			title, _ := deck.find_title(w.doc, slide, deck.ROLE_TITLE)
			fresh[i] = field_for_title(w, title.object.id)
		}
		w.fields = fresh
		w.count = count
		sync_view_ids(w)
		w.ids_revision = w.doc.revision
	}

	// The selected slide is still there unless a document was opened.
	if _, err := deck.find_title(w.doc, w.selected, deck.ROLE_TITLE); err != .None && count > 0 {
		w.selected = order[0]
	}

	w.slide_id = dagda.Object_Id(w.selected)
	body, _ := deck.find_body(w.doc, w.selected)
	notes, _ := deck.find_notes(w.doc, w.selected)
	w.multiline = {0 = body.object.id, 1 = notes.object.id}
	w.editable = {0 = w.fields[deck.slide_index(w.doc, w.selected)].headline, 1 = body.object.id,
	              2 = w.notes_shown ? notes.object.id : body.object.id}
	for &id in w.editable[3:] { id = body.object.id }
	for &id in w.tab_targets { id = body.object.id }
	tabs := 1
	if w.master_view.active && !w.presenting {
		master_view_sync_editable(w, w.editable[3:], w.multiline[2:])
	} else if s := deck.slide_by_id(w.doc, w.selected); s != nil && !w.presenting && !w.sorter.active {
		j := 0
		it := 0
		for t in deck.next_free_text(w.doc, s, &it) {
			// A hidden object has no field on the canvas to edit.
			if deck.object_hidden(s, t.field.info.id) { continue }
			w.editable[3+j], w.multiline[2+j] = t.field.info.id, t.field.info.id
			j += 1
			if t.placeholder != nil && deck.is_primary_body_kind(t.placeholder.kind) && tabs < len(w.tab_targets) {
				w.tab_targets[tabs] = t.field.info.id
				tabs += 1
			}
		}
		if w.shape_text.editing != 0 {
			view := shape_text_view_id(w, w.shape_text.editing)
			w.editable[3+j], w.multiline[2+j] = view, view
		}
		if deck.object_hidden(s, deck.title_field(s).info.id) { w.editable[0] = 0 }
	}
	if w.symbol.open {
		sid := symbol_id(w, SYMBOL_ID_SEARCH)
		w.editable[len(w.editable) - 3] = sid
		w.multiline[len(w.multiline) - 1] = sid
	} else {
		w.editable[len(w.editable) - 3] = body.object.id
		w.multiline[len(w.multiline) - 1] = body.object.id
	}
	if w.find.open && !w.presenting && !w.sorter.active {
		w.editable[len(w.editable) - 2] = find_id(w, FIND_ID_QUERY)
		w.editable[len(w.editable) - 1] = w.find.replace_mode ? find_id(w, FIND_ID_REPLACE_INPUT) : body.object.id
	} else {
		w.editable[len(w.editable) - 2] = body.object.id
		w.editable[len(w.editable) - 1] = body.object.id
	}
	header_footer_sync(w)
	size_dialog_sync(w)
	slide_size_dialog_sync(w)
	alt_text_sync(w)
	link_sync(w)
	comments_sync(w)
	selection_pane_sync_fields(w)
	if w.painter.clear_ending_next {
		w.painter.clear_ending_next = false
		w.box.ending_edit = 0
	}
	if w.box.ending_edit != 0 {
		for &id in w.editable { if id == w.box.ending_edit { id = 0 } }
		if w.painter.blur_restore {
			w.painter.blur_restore = false
			w.painter.clear_ending_next = true
			if w.rebuild_handle.event_type != 0 {
				sdlhost.request_rebuild(w.rebuild_handle)
			}
		}
	}
	for &entry in w.advertised[:w.edit_count] { entry = {} }
	w.edit_count = bridge.advertise_into(w.doc, w.advertised[:], w.selected)
	menus_sync(w)
}

window_init :: proc(w: ^Window, doc: ^deck.Deck, storage: ^Canvas_Storage) -> bool {
	w^ = {}
	w.doc = doc
	w.elements = storage.elements[:]
	w.file.combined = storage.combined[:]
	w.zoom.chrome_ids = storage.zoom_chrome_ids[:]
	w.menus.rows = storage.objects.rows[:]
	w.menus.objects = &storage.objects
	w.keyboard.controls = storage.controls[:]
	w.palette = &storage.palette
	w.selection_pane.storage = &storage.selection_pane
	w.symbol.storage = &storage.symbol
	w.find.storage = &storage.find
	layers_init(w, &storage.layers)
	w.find.current = -1
	w.snap.targets = deck.DEFAULT_SNAP_TARGETS
	palette_init(w)
	w.span_storage = &storage.box_spans
	w.shape_text.aligns = &storage.shape_aligns
	w.label_styles = storage.labels[:]
	w.format.styled = storage.styled[:]
	w.format.wraps = storage.wraps[:]
	w.format.families = storage.families[:LAYER_STYLES]
	w.text_families = storage.families[:]
	w.format.pending_runs = &storage.paste_runs
	w.format.paste_buf = &storage.paste_buf
	w.shapes.graphics = storage.graphics[:]
	w.shapes.images = storage.images[:BACKDROP_GRAPHIC_START + BACKDROP_GRAPHICS]
	w.ribbon_body.images = storage.images[BACKDROP_GRAPHIC_START + BACKDROP_GRAPHICS:]
	w.ribbon_body.icons = &storage.ribbon_icons
	w.app_images = storage.images[:]
	w.shapes.zones = storage.zones[:]
	w.shapes.picture_views = &storage.picture_views
	shape_paths_bind(&w.shape_paths, &storage.shape_paths)
	order, count := deck.slide_order(doc)
	if count == 0 {
		return false
	}
	w.selected = order[0]
	chrome_init(w, storage)
	review_init(w)
	menus_init(w)
	window_sync(w)
	return true
}

// window_add_slide appends a slide to the deck as the given actor, the
// person at the desk unless the caller says otherwise. Which IDs it
// gets, what the add does to revisions and that it is not part of undo
// are the deck's rules. The selection does not move. The new row is in
// the next frame; the caller reports the change to the host, or asks it
// to rebuild.
window_add_slide :: proc(w: ^Window, title: string, actor := PERSON) -> (deck.Title_Snapshot, deck.Error) {
	return deck.add_slide(w.doc, title, actor)
}

// window_duplicate inserts a copy of a slide right after it with
// deck.duplicate_slide, for an activation that came from origin, and
// reports whether it did. What is copied, which IDs the copy
// gets, what that does to revisions and that it is not part of undo are
// the deck's rules. The copy holds the committed title and body: a
// composition still open in a field is not text yet and is not copied.
//
// Selection follows Add Slide. The person's own activation selects the
// copy, so its headline and body are on the slide to edit. A driver's
// leaves the selection where it is: the selected slide keeps its row,
// its headline and body keep their IDs, and whatever the person is
// typing or composing there stays. A full deck is left as it was.
window_duplicate :: proc(w: ^Window, slide: deck.Slide_Id, origin: sdlhost.Action_Origin) -> bool {
	copy, err := deck.duplicate_slide(w.doc, slide, action_actor(origin))
	if err != .None {
		return false
	}
	if origin == .Local {
		w.selected = copy.slide
		w.keyboard.canvas_active = false
	}
	return true
}

// Deleting the current slide leaves its successor on screen, or its
// predecessor at the end. A row menu can delete a different slide while
// the selected headline keeps focus.
window_delete :: proc(w: ^Window, slide: deck.Slide_Id, actor: deck.Actor) -> bool {
	index := deck.slide_index(w.doc, slide)
	if deck.delete_slide(w.doc, slide, actor) != .None {
		return false
	}
	if w.selected == slide {
		order, count := deck.slide_order(w.doc)
		w.selected = order[min(index, count - 1)]
		w.keyboard.canvas_active = false
	}
	return true
}

// action_actor is who an activation is recorded as. Dagda says where
// the activation came from; what that means for authorship is decided
// here. An activation a driver sent over the socket is the desktop
// author's agent, as an agent's rename is. Anything else, the person's
// click or key, is the person. Both are the same author.
action_actor :: proc(origin: sdlhost.Action_Origin) -> deck.Actor {
	return origin == .Driver ? AGENT : PERSON
}

window_duplicate_selected :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	return window_duplicate(w, w.selected, origin)
}

// slide_position is where a slide is in the presentation order, and how
// many slides there are.
slide_position :: proc(w: ^Window, slide: deck.Slide_Id) -> (index: int, count: int, found: bool) {
	at := deck.slide_index(w.doc, slide)
	return max(0, at), deck.slide_count(w.doc), at >= 0
}

selected_position :: proc(w: ^Window) -> (index: int, count: int, found: bool) {
	return slide_position(w, w.selected)
}

// window_move moves a slide one place up (step -1) or down (step +1)
// with deck.move_slide, from wherever it is now, and reports whether it
// moved.
// What a move does to revisions and that it is not part of undo are
// the deck's rules. The selection is a slide ID, so it goes with the
// slide: the same slide is selected afterwards, the same headline is on
// the canvas under the same ID, and whatever is being typed there
// stays. At the first position there is no up and at the last no down;
// such a move changes nothing.
window_move :: proc(w: ^Window, slide: deck.Slide_Id, step: int, actor := PERSON) -> bool {
	index, count, found := slide_position(w, slide)
	to := index + step
	if !found || to < 0 || to >= count {
		return false
	}
	return deck.move_slide(w.doc, slide, to, actor, undoable=true) == .None
}

window_move_selected :: proc(w: ^Window, step: int, actor := PERSON) -> bool {
	return window_move(w, w.selected, step, actor)
}

// window_adopt_path makes path the document Save writes to. The
// window copies it. A path longer than MAX_PATH is refused and the
// previous one stays.
window_adopt_path :: proc(w: ^Window, path: string) -> bool {
	w.shapes.picture_too_large = false
	if len(path) > len(w.path_buf) {
		return false
	}
	// path may be the window's own copy.
	n := copy(w.path_buf[:], path)
	w.path = string(w.path_buf[:n])
	return true
}

// window_set_document tells the window where its deck was opened from
// (empty for an untitled deck) and how a deck is written to a path.
// With a path, Save is available. A window that is never told cannot
// save at all.
window_set_document :: proc(w: ^Window, path: string, save: Save_Proc) -> bool {
	w.save = save
	if !window_adopt_path(w, path) {
		return false
	}
	// The deck as opened is the clean baseline for unsaved changes.
	w.saved_revision = w.doc.revision
	return true
}

// window_set_chooser gives the window a way to ask where to save,
// which makes Save As available, for an untitled deck as well.
window_set_chooser :: proc(w: ^Window, choose: Choose_Proc) {
	w.choose = choose
}

// window_set_pdf_exporter wires File > Export PDF with an exporter.
// It uses the window's file chooser (window_set_chooser) and never
// modifies the deck or its saved path.
window_set_pdf_exporter :: proc(w: ^Window, export_fn: Export_PDF_Proc) {
	w.export_pdf = export_fn
}

// window_set_pptx_exporter wires File > Export > Export PowerPoint with an
// exporter. It uses the window's file chooser and never modifies the deck or
// its saved path.
window_set_pptx_exporter :: proc(w: ^Window, export_fn: Export_PPTX_Proc) {
	w.export_pptx = export_fn
}

// window_set_png_exporter wires File > Export > Current Slide as PNG… with an
// exporter. It uses the window's file chooser and never modifies the deck or
// its saved path.
window_set_png_exporter :: proc(w: ^Window, export_fn: Export_PNG_Proc) {
	w.export_png = export_fn
}

window_can_save :: proc(w: ^Window) -> bool {
	return w.path != "" && w.save != nil
}

window_can_save_as :: proc(w: ^Window) -> bool {
	return w.save != nil && w.choose != nil
}

window_can_export_pdf :: proc(w: ^Window) -> bool {
	return !w.presenting && w.export_pdf != nil && w.choose != nil && deck.slide_count(w.doc) > 0
}

window_export_pdf :: proc(w: ^Window) -> bool {
	return window_can_export_pdf(w) && window_choose_file(w, .Export_PDF)
}

window_can_export_pptx :: proc(w: ^Window) -> bool {
	return !w.presenting && w.export_pptx != nil && w.choose != nil && deck.slide_count(w.doc) > 0
}

window_export_pptx :: proc(w: ^Window) -> bool {
	return window_can_export_pptx(w) && window_choose_file(w, .Export_PPTX)
}

window_can_export_png :: proc(w: ^Window) -> bool {
	return !w.presenting && w.export_png != nil && w.choose != nil && deck.slide_count(w.doc) > 0 && w.selected != 0
}

window_export_png :: proc(w: ^Window) -> bool {
	return png_export_open(w)
}

// window_export_pdf_chosen finishes File > Export PDF on the window's thread
// after the chooser answers. Cancelling leaves everything untouched; writing
// a PDF leaves the document path, deck, revisions and undo history unchanged.
window_export_pdf_chosen :: proc(w: ^Window, path: string, chosen: bool) -> Export_Error {
	w.choosing = .None
	if !chosen || w.export_pdf == nil {
		return .None
	}
	err: Export_Error
	if len(path) == 0 {
		err = .Write_Failed
	} else if len(path) > len(w.path_buf) {
		err = .Path_Too_Long
	} else {
		err = export_error_from_pdf(w.export_pdf(w.doc, path))
	}
	w.export_kind = .PDF
	w.export_error = err
	w.export_tried = true
	if err == .None {
		w.exported_revision = w.doc.revision
	}
	w.status_is_export = true
	return err
}

// window_export_pptx_chosen finishes File > Export PowerPoint on the window's
// thread after the chooser answers. Cancelling leaves everything untouched;
// writing a PPTX leaves the document path, deck, revisions and undo history
// unchanged.
window_export_pptx_chosen :: proc(w: ^Window, path: string, chosen: bool) -> Export_Error {
	w.choosing = .None
	if !chosen || w.export_pptx == nil {
		return .None
	}
	err: Export_Error
	if len(path) == 0 {
		err = .Write_Failed
	} else if len(path) > len(w.path_buf) {
		err = .Path_Too_Long
	} else {
		err = export_error_from_pdf(w.export_pptx(w.doc, path))
	}
	w.export_kind = .PPTX
	w.export_error = err
	w.export_tried = true
	if err == .None {
		w.exported_revision = w.doc.revision
	}
	w.status_is_export = true
	return err
}

// window_export_png_chosen finishes File > Export > Current Slide as PNG… on
// the window's thread after the chooser answers. Cancelling leaves everything
// untouched; writing a PNG leaves the document path, deck, revisions and undo
// history unchanged.
window_export_png_chosen :: proc(w: ^Window, path: string, chosen: bool) -> Export_Error {
	w.choosing = .None
	if !chosen || w.export_png == nil {
		return .None
	}
	err: Export_Error
	if len(path) == 0 {
		err = .Write_Failed
	} else if len(path) > len(w.path_buf) {
		err = .Path_Too_Long
	} else {
		aw, ah := png_aspect(w.doc)
		size := png_preset_size(w.png_export.preset, aw, ah)
		err = export_error_from_pdf(w.export_png(w.doc, w.selected, path, size))
	}
	w.export_kind = .PNG
	w.export_error = err
	w.export_tried = true
	if err == .None {
		w.exported_revision = w.doc.revision
	}
	w.status_is_export = true
	return err
}

// window_save_as opens the chooser. Nothing is written and nothing
// about the document changes until it answers. While one chooser is
// open another is not opened.
window_save_as :: proc(w: ^Window) -> bool {
	return window_can_save_as(w) && window_choose_file(w, .Save)
}

window_choose_file :: proc(w: ^Window, mode: Chooser_Mode) -> bool {
	w.shapes.picture_too_large = false
	if w.choose == nil || w.choosing != .None {
		return false
	}
	w.choosing = mode
	w.chooser_revision = w.doc.revision
	if !w.choose(w, w.path) {
		window_file_chosen(w, "", false, true)
	}
	return true
}

// window_save_as_chosen is the chooser's answer, given on the window's
// thread: the path the person chose, or chosen = false if they
// cancelled.
//
// Cancelling changes nothing at all: the document Save writes to, the
// deck and the line under the slide are as they were. A chosen path is
// written with the same save as Save. Only if that works does the path
// become the document: the next Save goes there. If it fails, the
// previous path is still the document, the deck is untouched, and the
// line under the slide says why.
window_save_as_chosen :: proc(w: ^Window, path: string, chosen: bool) -> Save_Error {
	w.choosing = .None
	if !chosen || w.save == nil {
		return .None
	}
	path := save_as_destination(path)
	err := Save_Error.Path_Too_Long
	if len(path) > 0 && len(path) <= len(w.path_buf) {
		err = w.save(w.doc, path)
	}
	if err == .None {
		window_adopt_path(w, path)
		file_add_recent(w, w.path)
		w.saved_revision = w.doc.revision
		recovery_clear(w)
	}
	w.save_error = err
	w.save_tried = true
	w.status_is_export = false
	return err
}

// window_save writes the deck to the file it was opened from and
// remembers how that went for the line under the slide. Saving is not
// an edit: selection, revisions and the undo history are as they were,
// whether it worked or not.
window_save :: proc(w: ^Window) -> Save_Error {
	w.shapes.picture_too_large = false
	if !window_can_save(w) {
		return .None
	}
	w.save_error = w.save(w.doc, w.path)
	w.save_tried = true
	if w.save_error == .None {
		w.saved_revision = w.doc.revision
		recovery_clear(w)
	}
	w.status_is_export = false
	return w.save_error
}

// window_action is what the host calls when an element or a menu item
// is activated: a click on it, Enter or Space with the keyboard on it,
// or a driver's invoke. Everything that can be activated is a toolbar
// button or a menu item; see menu.odin.
//
// A local Add Slide or Duplicate activation selects the new slide.
// Driver activation preserves the person's selection and the identity
// of their editable field. A move never changes which slide is
// selected, whoever asks.
window_action :: proc(user_data: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	w := (^Window)(user_data)
	if action != .Activate {
		return false
	}
	if sdlhost.current_action_origin() == .Local && is_chrome_control(w, id) {
		w.keyboard.canvas_active = false
	}
	ribbon_end_peek(w, id)
	if changed, handled := ribbon_action(w, id); handled {
		return changed
	}
	if changed, handled := ribbon_tab_action(w, id); handled {
		return changed
	}
	if !w.presenting && w.file.prompt == .None {
		if changed, handled := master_view_action(w, id, sdlhost.current_action_origin()); handled {
			return changed
		}
		if id == w.chrome.layout_btn_id {
			if !command_available(w, .Add_Slide) { return false }
			w.chrome.layout_menu_open = !w.chrome.layout_menu_open
			return true
		}
		for opt_id, i in w.chrome.layout_option_ids {
			if id == opt_id {
				w.chrome.layout_menu_open = false
				if !command_available(w, .Add_Slide) { return false }
				origin := sdlhost.current_action_origin()
				added, err := add_slide_with_layout_choice(w, i, action_actor(origin))
				if err != .None { return false }
				if origin == .Local { w.selected = added.slide }
				return true
			}
		}
		if w.sorter.active && id == w.sorter.open { return sorter_toggle(w) }
		if s, field := deck.field_by_id(w.doc, id ~ w.thumbs.mask); field != nil && field == &s.notes {
			w.selected, w.thumbs.navigating = s.id, true
			w.keyboard.canvas_active = false
			return true
		}
		if changed, handled := selection_pane_action(w, id, sdlhost.current_action_origin()); handled {
			return changed
		}
		if changed, handled := find_action(w, id, sdlhost.current_action_origin()); handled {
			return changed
		}
		if changed, handled := review_action(w, id, sdlhost.current_action_origin()); handled {
			return changed
		}
		if changed, handled := layers_action(w, id); handled {
			return changed
		}
	}
	if w.appearance.panel!=nil && id==w.appearance.ids[6] { w.appearance.panel=nil; return true }
	if layout_action(w, id, action_actor(sdlhost.current_action_origin())) {
		return true
	}
	if !w.presenting && (id == w.page_up_id || id == w.page_down_id) {
		index, count, _ := selected_position(w)
		step := id == w.page_down_id ? OUTLINE_PAGE_SIZE : -OUTLINE_PAGE_SIZE
		to := clamp(index + step, 0, count - 1)
		if index / OUTLINE_PAGE_SIZE == to / OUTLINE_PAGE_SIZE {
			return false
		}
		order, _ := deck.slide_order(w.doc)
		w.selected = order[to]
		return true
	}
	changed, _ := menu_action(w, id, sdlhost.current_action_origin())
	return changed
}

// field_snapshot maps the body, notes, outline row, or headline to the deck
// field it edits.
field_snapshot :: proc(w: ^Window, field: dagda.Object_Id) -> (deck.Title_Snapshot, bool) {
	if field != 0 && !is_title(w, field) {
		snap, err := deck.snapshot(w.doc, field)
		if err == .None { return snap, true }
		if _, sh := shape_text_view_owner(w, field); sh != nil {
			snap, err = deck.text_snapshot(w.doc, sh.id)
			return snap, err == .None
		}
	}
	for known in w.fields[:w.count] {
		if field == known.title || field == known.headline {
			title, err := deck.snapshot(w.doc, known.title)
			return title, err == .None
		}
	}
	return {}, false
}

// Selection determines the page after every navigation or document change.
outline_page :: proc(w: ^Window) -> (selected, first, end: int) {
	selected = deck.slide_index(w.doc, w.selected)
	first = selected / OUTLINE_PAGE_SIZE * OUTLINE_PAGE_SIZE
	if w.sorter.active && w.sorter.drag.slide != 0 && w.sorter.drag.revision == w.doc.revision { first = w.sorter.drag.page }
	end = min(first + OUTLINE_PAGE_SIZE, deck.slide_count(w.doc))
	return
}

page_elements :: proc(w: ^Window, start, end, count: int, out: []dagda.Canvas_Element) -> int {
	if count <= OUTLINE_PAGE_SIZE { return 0 }
	area: dagda.Rect
	if w.sorter.active {
		area = {12, w.chrome.status_rect.y - w.chrome.button_h - 8, 220, w.chrome.button_h}
	} else {
		rail := w.chrome.rail_rect
		area = {rail.x + RAIL_PAD, rail.y + rail.height - w.chrome.button_h - 8, max(80, rail.width - 2 * RAIL_PAD), w.chrome.button_h}
	}
	gap := f32(8)
	btn_w := max(32, (area.width - gap) * 0.5)
	up_avail := start > 0
	down_avail := end < count
	out[0] = {info = {id = w.page_up_id, role = "outline.page_up"}, kind = up_avail ? .Button : .Label,
	          text = "Page Up", bounds = {area.x, area.y, btn_w, area.height}}
	out[1] = {info = {id = w.page_down_id, role = "outline.page_down"}, kind = down_avail ? .Button : .Label,
	          text = "Page Down", bounds = {area.x + btn_w + gap, area.y, btn_w, area.height}}
	if up_avail {
		chrome_add_button_style(w, w.page_up_id, chrome_ghost_button_style(w, false, w.chrome.small_px))
	} else {
		chrome_add_label_style(w, w.page_up_id, chrome_disabled_label_style(w, w.chrome.small_px))
	}
	if down_avail {
		chrome_add_button_style(w, w.page_down_id, chrome_ghost_button_style(w, false, w.chrome.small_px))
	} else {
		chrome_add_label_style(w, w.page_down_id, chrome_disabled_label_style(w, w.chrome.small_px))
	}
	return 2
}

// window_canvas describes the window from the deck as it is now. The
// title text is borrowed from the deck, so the host must resolve a new
// frame after every change; it does so whenever a callback here reports
// one.
window_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	w := (^Window)(user_data)
	defer keyboard_sync(w)
	defer chrome_field_styles_sync(w)
	defer sync_wrap_targets(w.format.styled, w.format.wraps)
	if vp, ok := sdlhost.current_viewport(); ok && vp.width > 0 && vp.height > 0 {
		w.viewport = vp
	} else if w.viewport.width <= 0 || w.viewport.height <= 0 {
		w.viewport = DEFAULT_WINDOW_SIZE
	}
	for &entry in w.format.styled { entry = {} }
	for &entry in w.format.families { entry = {} }
	begin_picture_frame(w)
	defer prune_picture_views(w.shapes.picture_views)
	w.box_styles_used = 0
	w.format.typing_entry = {}
	w.notes_toggle = {}
	w.placeholders = {}
	_ = painter_flush_pending(w)
	recovery_flush(w)
	for i in 0 ..< THUMB_GRAPHIC_START + w.thumbs.graphics_used {
		w.shapes.graphics[i], w.shapes.images[i] = {}, {}
	}
	w.thumbs.graphics_used = 0
	shape_paths_reset(&w.shape_paths)
	backdrop_frame_reset(w)
	for &z in w.shapes.zones { z = {} }
	for &style in w.label_styles[THUMB_STYLES_START:CHROME_LABELS_START] { style = {} }
	chrome_frame_reset(w)
	ribbon_frame_reset(w)
	w.zoom.canvas_zoom = {}
	w.zoom.chrome_used = 0
	window_sync(w)
	present_links_reset(&w.links.present)
	if w.presenting && !w.present.show_windows {
		w.box.selected, w.box.drag = 0, {}
		// Present's sheet, like its letterbox, keeps the system's
		// light/dark whatever the chrome follows (desktop.odin).
		w.chrome.palette.sheet = w.chrome.palette.letterbox
		return present_canvas(w)
	}
	w.chrome.palette.sheet = w.chrome.tokens.sheet
	w.label_styles[0] = {}
	w.label_styles[1] = {}
	if w.master_view.active { return master_view_canvas(w) }
	if w.sorter.active { return sorter_canvas(w) }
	if w.find.open { find_ensure_matches(w) }
	// This first editor frame covers Escape, the Exit button and the end
	// of the show. Only the original slide may receive its saved session.
	if w.present_focus_id != 0 {
		if w.selected == w.present_focus_slide {
			sdlhost.restore_text_focus(w.present_focus_id)
		}
		w.present_focus_id = 0
	}
	review_frame(w)
	order, count := deck.slide_order(w.doc)
	index, start, end := outline_page(w)
	bar_h := toolbar_required_height(w)
	st_h := status_bar_height(w, index + 1, count)
	chrome_compute_layout(w, bar_h, st_h)
	// While the slide is pulled apart it is laid out at card size.
	layers_frame(w)

	n := 0
	n += chrome_backdrop_elements(w, w.elements[n:])
	if w.chrome.rail_shown {
		page_count := end - start
		for slide, slot in order[start:end] {
			n += thumbnail_elements(w, deck.slide_by_id(w.doc, slide), start + slot, slot, thumbnail_bounds(w, slot, page_count, count), w.elements[n:])
		}
		n += page_elements(w, start, end, count, w.elements[n:])
	}

	// While a proposed change is previewed, the slide is drawn from a copy
	// of the deck with the change made (review.odin).
	previewing := review_swap_in(w)
	title, err := deck.find_title(w.doc, w.selected, deck.ROLE_TITLE)
	body, _ := deck.find_body(w.doc, w.selected)
	headline := headline_id(w, title.object.id)
	if previewing && headline == 0 { headline = title.object.id }
	theme_editor_fields(w, headline, body.object.id, w.multiline[1])
	s := deck.slide_by_id(w.doc, w.selected)
	slide_bounds := editor_slide_bounds(w)
	// Text sizes follow a 16:9 sheet as tall as this one (#23).
	wide := sheet_wide_width(w.doc, slide_bounds)
	slide_text_px := max(f32(12), 24.0 * wide / 824.89)
	title_look, body_look := deck.slide_title_look(w.doc, s), deck.slide_body_look(w.doc, s)
	set_styled(w, 0, headline, deck.title_field(s).format, wide / 960, slide_text_px * title_look.scale, len(deck.title_field(s).text), &title_look)
	set_styled(w, 1, deck.body_field(s).info.id, deck.body_field(s).format, wide / 960, slide_text_px * body_look.scale, len(deck.body_field(s).text), &body_look)
	set_styled(w, 2, s.notes.info.id, s.notes.format, wide / 960)
	if !previewing { box_sync(w, title, body, headline) }
	slide_start := n
	n += chrome_slide_border_element(w, slide_bounds, w.elements[n:])
	n += slide_background(w, s, w.slide_id, ROLE_SLIDE, slide_bounds, w.elements[n:])
	p_bg := backdrop_color(w.doc, s)
	ph_col := (int(p_bg.r) + int(p_bg.g) + int(p_bg.b) < 380) ? sdl.Color{136, 146, 164, 255} : sdl.Color{148, 156, 170, 255}
	w.placeholders = {0 = {id = headline, text = "Click to add title", color = ph_col}, 1 = {id = body.object.id, text = "Click to add text", color = ph_col}}
	if w.symbol.open {
		tok := w.chrome.tokens
		ph := chrome_muted_text(w)
		sid := symbol_id(w, SYMBOL_ID_SEARCH)
		w.placeholders[len(w.placeholders) - 3] = {
			id    = sid,
			text  = "Search symbols…",
			color = {ph.r, ph.g, ph.b, ph.a},
		}
		w.field_colors[len(w.field_colors) - 3] = {
			id         = sid,
			text       = {tok.text.r, tok.text.g, tok.text.b, tok.text.a},
			background = {tok.control.r, tok.control.g, tok.control.b, tok.control.a},
			border     = {tok.border.r, tok.border.g, tok.border.b, tok.border.a},
		}
	}
	if w.find.open {
		tok := w.chrome.tokens
		ph := chrome_muted_text(w)
		qid := find_id(w, FIND_ID_QUERY)
		w.placeholders[len(w.placeholders) - 2] = {
			id    = qid,
			text  = "Find…",
			color = {ph.r, ph.g, ph.b, ph.a},
		}
		w.field_colors[len(w.field_colors) - 2] = {
			id         = qid,
			text       = {tok.text.r, tok.text.g, tok.text.b, tok.text.a},
			background = {tok.control.r, tok.control.g, tok.control.b, tok.control.a},
			border     = {tok.border.r, tok.border.g, tok.border.b, tok.border.a},
		}
		if w.find.replace_mode {
			rid := find_id(w, FIND_ID_REPLACE_INPUT)
			w.placeholders[len(w.placeholders) - 1] = {
				id    = rid,
				text  = "Replace with…",
				color = {ph.r, ph.g, ph.b, ph.a},
			}
			w.field_colors[len(w.field_colors) - 1] = {
				id         = rid,
				text       = {tok.text.r, tok.text.g, tok.text.b, tok.text.a},
				background = {tok.control.r, tok.control.g, tok.control.b, tok.control.a},
				border     = {tok.border.r, tok.border.g, tok.border.b, tok.border.a},
			}
		}
	}
	if bits, explicit := w.format.typing.?; explicit && w.format.selection.active {
		style := canvas_character(bits, wide / 960, &w.doc.fonts)
		if family, chosen := w.appearance.pending_family.?; chosen { style.font_family = content_family(family) }
		// Preedit inherits surrounding runs. An explicit off must override that inheritance.
		style.bold = bits.bits & deck.BOLD != 0
		style.italic = bits.bits & deck.ITALIC != 0
		style.underline = bits.bits & deck.UNDERLINE != 0
		style.strikethrough = bits.bits & deck.STRIKETHROUGH != 0
		w.format.typing_entry[0] = {id = w.format.selection.id, style = style}
	}
	title_bounds := box_bounds(w, title)
	body_bounds := box_bounds(w, body)
	first_layer := n
	if err == .None && headline != 0 {
		w.elements[n] = {
			info   = {id = headline, role = ROLE_HEADLINE},
			kind   = .Label,
			text   = title.text,
			bounds = title_bounds,
		}
		chrome_add_a11y(w, {id = headline, role = .Text_Field, name = object_a11y_name(w, s, title.object.id, "Slide title")})
		n += 1
	}
	w.elements[n] = {info = body.object, kind = .Label, text = body.text, bounds = body_bounds}
	chrome_add_a11y(w, {id = body.object.id, role = .Text_Field, name = object_a11y_name(w, s, body.object.id, "Slide body")})
	n += 1
	n += shape_elements(w, w.selected, slide_bounds, w.elements[n:], true)
	n = first_layer + finish_layers(w, s, slide_bounds, w.elements[first_layer:], n - first_layer, headline, body.object.id, .Editor)
	if w.layers.open {
		// Pulled apart into cards (layers_view.odin), with no overlays.
		n = slide_start + layers_arrange(w, s, w.elements[slide_start:], n - slide_start, headline)
	} else {
		n += chrome_placeholder_overlays(w, s, headline, title_bounds, body_bounds, w.elements[n:])
		n += guides_elements(w, slide_bounds, w.elements[n:])
		n += ruler_preview_elements(w, slide_bounds, w.elements[n:])
		if w.placement.active { w.elements[n] = {info = {id = w.placement.id, role = "insert.placement"}, kind = .Rectangle, bounds = slide_bounds}; n += 1 }
		n += group_overlays(w, w.elements[n:], 5 * deck.MAX_LAYERS)
		for id, i in selected_objects(w) {
			if previewing { break }
			if crop_owns(w, id) { n += crop_decorations(w, w.elements[n:]); continue }
			field, _ := box_snapshot(w, id)
			n += box_decorations(w, box_bounds(w, field), w.elements[n:], i, object_locked(w, id))
		}
		if !previewing { n += adjust_handle_elements(w, w.elements[n:]) }
		if w.box.multi.marquee {
			w.elements[n] = {info = {id = w.box.extra_ids[len(w.box.extra_ids) - 1], role = "selection.marquee"}, kind = .Frame, bounds = marquee_bounds(&w.box.multi)}
			n += 1
		}
		n += snap_elements(w, slide_bounds, w.elements[n:])
	}
	review_swap_out(w)
	slide_end := n
	n += ruler_elements(w, w.elements[n:])
	n += notes_pane_elements(w, w.elements[n:])
	n += selection_pane_elements(w, w.elements[n:])
	n += zoom_scrollbar_elements(w, w.elements[n:])
	n += find_bar_elements(w, w.elements[n:])
	n += toolbar_elements(w, w.elements[n:])
	n += status_bar_elements(w, w.elements[n:], index + 1, count)
	zoom_sync_canvas_zoom(w, w.elements[:n], slide_start, slide_end)
	chips := n
	n += review_elements(w, w.elements[n:])
	zoom_append_chrome_ids(w, w.elements[chips:n])
	return {size = w.viewport, elements = w.elements[:n]}
}

// window_commit takes the host's proposed replacement for a field and
// commits it to the document field it shows, at that field's current
// revision, as the person at the desk.
window_commit :: proc(user_data: rawptr, field: dagda.Object_Id, new_text: string) -> bool {
	w := (^Window)(user_data)
	if w.symbol.open && field == symbol_id(w, SYMBOL_ID_SEARCH) {
		if w.symbol.submit_on_commit {
			w.symbol.submit_on_commit = false
			return symbol_insert_selected(w, PERSON)
		}
		symbol_set_query(w, new_text)
		return true
	}
	if accepted, handled := header_footer_commit(w, field, new_text); handled {
		return accepted
	}
	if accepted, handled := size_dialog_commit(w, field, new_text); handled {
		return accepted
	}
	if accepted, handled := slide_size_dialog_commit(w, field, new_text); handled {
		return accepted
	}
	if accepted, handled := alt_text_commit(w, field, new_text); handled {
		return accepted
	}
	if accepted, handled := link_commit(w, field, new_text); handled {
		return accepted
	}
	if accepted, handled := comments_commit(w, field, new_text); handled {
		return accepted
	}
	if w.find.open && field == find_id(w, FIND_ID_QUERY) {
		return find_set_query(w, new_text)
	}
	if w.selection_pane.open && field == w.selection_pane.search_id {
		return selection_pane_query(w, new_text)
	}
	if w.selection_pane.renaming != 0 && field == w.selection_pane.rename_id {
		return selection_pane_rename_draft(w, new_text)
	}
	if w.find.open && w.find.replace_mode && field == find_id(w, FIND_ID_REPLACE_INPUT) {
		return find_set_replace(w, new_text)
	}
	if w.file.prompt == .Recovery {
		return false
	}
	if w.master_view.active {
		if ok, handled := master_view_commit(w, field, new_text); handled { return ok }
	}
	snapshot, found := field_snapshot(w, field)
	if !found {
		return false
	}
	splice: Maybe(deck.Text_Splice)
	if w.format.pending_id == field { splice=w.format.pending }
	w.format.pending_id=0
	if w.list_proposal == field && field != 0 {
		w.list_proposal = 0
		format, pending := w.list_format.?
		if !pending {
			return deck.commit_list(w.doc, deck.target_of(snapshot), new_text, PERSON).changed
		}
		// A renumbered list edit: publish the formatting worked out for it,
		// or if the text is not what was proposed, commit it as usual.
		w.list_format = nil
		_, f := deck.text_field_by_id(w.doc, snapshot.object.id)
		if f != nil && new_text == strings.to_string(w.list_text) && deck.target_of(snapshot).base_revision == f.revision {
			return deck.commit_text_format(w.doc, f, new_text, format, PERSON).changed
		}
		deck.free_format(format)
	}
	previous := w.doc.fonts
	if hint,ok:=splice.?; ok {
		if name,chosen:=w.format.pending_family.?; chosen {
			style:=hint.style.? or_else deck.Character{}
			id,accepted:=deck.intern_font(&w.doc.fonts,name)
			if !accepted { return false }
			style.family=id
			hint.style=style
			splice=hint
		}
	}
	res := deck.commit(w.doc, deck.target_of(snapshot), new_text, PERSON,splice)
	if !res.changed { w.doc.fonts=previous }
	return res.err == .None && res.changed
}

// window_undo is Ctrl+Z. While the deck is being presented it does
// nothing: presenting never changes the deck.
window_undo :: proc(user_data: rawptr) -> bool {
	w := (^Window)(user_data)
	if w.presenting || dialog_open(w) {
		return false
	}
	return undo_for_author(w, PERSON)
}

undo_for_author :: proc(w: ^Window, actor: deck.Actor) -> bool {
	index := deck.slide_index(w.doc, w.selected)
	result := deck.undo(w.doc, actor)
	if result.restored_slide != 0 {
		w.selected = result.restored_slide
	} else if result.err == .None && deck.slide_index(w.doc, w.selected) < 0 {
		order, _ := deck.slide_order(w.doc)
		w.selected = order[max(0, index-1)]
	}
	return result.err == .None
}

window_field_undo :: proc(user_data: rawptr, _: dagda.Object_Id) -> bool {
	return window_undo(user_data)
}

// window_pointer selects a slide when its outline row is pressed with
// the primary button. The host keeps a secondary press, which opens the
// row's menu, and every press while a menu is open.
window_pointer :: proc(user_data: rawptr, event: sdlhost.Pointer_Event) -> bool {
	w := (^Window)(user_data)
	ev := event
	if w.symbol.open { return symbol_pointer(w, ev) }
	if dialog_open(w) { return false }
	if w.master_view.active && !w.presenting && w.file.prompt == .None {
		if ev.phase == .Press && ev.has_target && is_chrome_control(w, ev.target_id) { w.keyboard.canvas_active = false }
		return master_view_pointer(w, ev)
	}
	if w.layers.open && !w.presenting && w.file.prompt == .None {
		if changed, handled := layers_pointer(w, ev); handled { return changed }
	}
	// A press on a shape's text, while it is not being edited, is a press on
	// the shape. A double-click on a rectangle or ellipse edits its text.
	if ev.has_target && !w.presenting {
		if shape := shape_text_hit(w, ev.target_id); shape != 0 {
			ev.target_id, ev.region = shape, .Interior
		}
		if ev.phase == .Press && ev.modifiers == {} && w.file.prompt == .None && !w.sorter.active &&
		   w.painter.mode == .Off && !w.placement.active && sdlhost.current_pointer_clicks() >= 2 {
			// A double-click on a group enters it (#85).
			if group_double_click(w, ev) { return true }
			if s, sh, _ := deck.find_shape(w.doc, ev.target_id); sh != nil && s.id == w.selected && deck.shape_takes_text(sh.kind) {
				return edit_text_object(w, sh.id)
			}
		}
	}
	if ev.phase == .Press && ev.has_target && is_chrome_control(w, ev.target_id) {
		w.keyboard.canvas_active = false
	}
	if ribbon_popover_open(w) && ev.phase == .Press && !(ev.has_target && ribbon_owns(w, ev.target_id)) {
		ribbon_close_popover(w)
		if !(ev.has_target && ribbon_is_control(w, ev.target_id)) { return true }
	}
	if w.chrome.layout_menu_open && ev.phase == .Press {
		inside := ev.has_target && (ev.target_id == w.chrome.layout_btn_id || ev.target_id == w.chrome.layout_popover_id)
		for opt_id in w.chrome.layout_option_ids { inside ||= ev.has_target && ev.target_id == opt_id }
		if !inside {
			w.chrome.layout_menu_open = false
			return true
		}
	}
	if !w.presenting && w.file.prompt == .None && chrome_split_pointer(w, ev) { return true }
	if !w.presenting && w.file.prompt == .None && zoom_pointer(w, ev) { return true }
	if !w.presenting && w.file.prompt == .None && !w.sorter.active && selection_pane_pointer(w, ev) { return true }
	if w.sorter.active && !w.presenting && w.file.prompt == .None { return sorter_pointer(w, ev) }
	if w.placement.active && !w.presenting && w.file.prompt == .None { return place_pointer(w, ev) }
	if ev.phase == .Press && !w.presenting && w.file.prompt == .None {
		sp := &w.selection_pane
		on_sp := ev.has_target && (ev.target_id == sp.bg_id || ev.target_id == sp.title_id ||
		         ev.target_id == sp.up_btn_id || ev.target_id == sp.down_btn_id ||
		         ev.target_id == sp.close_btn_id || ev.target_id == sp.header_line_id ||
		         ev.target_id == sp.empty_id || ev.target_id == sp.divider_id ||
		         selection_pane_is_control_id(w, ev.target_id))
		if !on_sp {
			selection_pane_blur_host_focus(w)
		}
	}
	if !w.presenting && w.file.prompt == .None && w.crop.active {
		if crop_changed, crop_handled := crop_pointer(w, ev); crop_handled { return crop_changed }
	}
	if !w.presenting && w.file.prompt == .None {
		if ruler_changed, ruler_handled := ruler_pointer(w, ev); ruler_handled {
			return ruler_changed
		}
		if guide_changed, guide_handled := guides_pointer(w, ev); guide_handled {
			return guide_changed
		}
		if painter_changed, painter_handled := painter_pointer(w, ev); painter_handled {
			return painter_changed
		}
	}
	if !w.presenting && w.file.prompt == .None {
		if adjust_changed, adjust_handled := adjust_pointer(w, ev); adjust_handled { return adjust_changed }
	}
	box_changed := !w.presenting && w.file.prompt == .None && box_pointer(w, ev)
	if ev.phase == .Press {
		w.thumbs.navigating = !w.presenting && w.file.prompt == .None && ev.has_target && is_title(w, ev.target_id)
		if w.thumbs.navigating { w.keyboard.canvas_active = false }
	}
	if ev.phase != .Press || !w.thumbs.navigating {
		return box_changed
	}
	title, err := deck.snapshot(w.doc, ev.target_id)
	if err != .None || title.slide == w.selected {
		return box_changed
	}
	w.selected = title.slide
	return true
}

window_agent_edit :: proc(
	user_data: rawptr,
	target: dagda.Action_Target,
	edit: string,
	arg: dagda.Edit_Argument,
) -> dagda.Edit_Result {
	w := (^Window)(user_data)
	if w.file.prompt == .Recovery {
		return .Not_Handled
	}
	revision, found := window_revision_of(w, target.id)
	if !found {
		return .Unknown_Object
	}
	if target.base_revision != revision {
		return .Stale_Revision
	}
	comp := sdlhost.current_composition()
	if comp.active {
		if title, ok := field_snapshot(w, comp.field_id); ok {
			if title.object.id == target.id {
				return .Busy_Composing
			}
			if edit == bridge.EDIT_REPLACE_ALL && bridge.replace_all_affects_field(w.doc, arg.text, title.object.id) {
				return .Busy_Composing
			}
		}
	}
	// With agents set to propose, a direct edit waits for the person (#78).
	if w.review.store.agents == .Propose && bridge.proposable(edit) {
		return bridge.propose_one(&w.review.store, w.doc, w.advertised[:w.edit_count], target, edit, arg, AGENT).result
	}
	return bridge.commit_declared(w.doc, w.advertised[:w.edit_count], target, edit, arg, AGENT, &w.review.store).result
}

window_validate_edit :: proc(user_data: rawptr, target: dagda.Action_Target, edit: string, arg: dagda.Edit_Argument) -> dagda.Edit_Result {
	w := (^Window)(user_data)
	if edit == bridge.EDIT_PROPOSE_PLAN || edit == bridge.EDIT_ADD_SLIDE {
		return bridge.map_deck_error(bridge.check_edit(w.doc, target, edit, arg).err)
	}
	if edit == "insert_text_box" { return bridge.map_deck_error(bridge.insert_box_edit(w.doc, target, arg.rect, {}, false).err) }
	if edit == bridge.EDIT_REPLACE_ALL { return bridge.map_deck_error(bridge.replace_all_edit(w.doc, target, arg.text, {}, false).err) }
	if edit == bridge.EDIT_SET_RECT {
		return bridge.map_deck_error(deck.check_box_rect(w.doc, target, bridge.box_rect(arg.rect)).err)
	}
	if bridge.is_format_edit(edit) {
		return bridge.map_deck_error(bridge.format_edit(w.doc, target, edit, arg.text, {}, false).err)
	}
	if edit != bridge.EDIT_REPLACE_TEXT {
		return bridge.map_deck_error(bridge.shape_edit(w.doc, target, edit, arg.text, {}, false).err)
	}
	return .Applied
}

window_revision_of :: proc(user_data: rawptr, id: dagda.Object_Id) -> (dagda.Revision, bool) {
	w := (^Window)(user_data)
	if s := deck.slide_by_id(w.doc, deck.Slide_Id(id)); s != nil { return s.layer_revision, true }
	if _, sh, _ := deck.find_shape(w.doc, id); sh != nil { return sh.revision, true }
	title, err := deck.snapshot(w.doc, id)
	return title.revision, err == .None
}

// window_app is the whole of VisiDeck's contract with the host. w must
// outlive the returned value.
SPELL_WORDS := [?]string{"VisiDeck", "Dagda"}

window_app :: proc(w: ^Window) -> sdlhost.App {
	return {
		title                 = "VisiDeck",
		width                 = i32(DEFAULT_WINDOW_SIZE.width),
		height                = i32(DEFAULT_WINDOW_SIZE.height),
		user_data             = w,
		canvas                = window_canvas,
		canvas_zoom           = &w.zoom.canvas_zoom,
		on_zoom               = window_zoom,
		on_wheel              = window_wheel,
		handle                = window_action,
		on_pointer            = window_pointer,
		claim_modified_press  = box_claim_modified_press,
		on_focus_change       = window_focus_change,
		on_appearance         = window_appearance_changed,
		on_file_drop          = window_file_drop,
		on_paste              = window_paste,
		actions               = w.keyboard.actions[:],
		on_action             = keyboard_action,
		action_controls       = w.keyboard.controls[:],
		tab_order             = w.selection_pane.storage != nil ? w.selection_pane.storage.tab_order[:] : nil,
		key_contexts          = w.keyboard.contexts[:],
		keymap                = DEFAULT_KEYMAP,
		on_keymap_status      = keyboard_status,
		command_palette       = {
			enabled = true,
			modes   = w.palette != nil ? w.palette.modes[:] : nil,
			rows    = palette_slide_rows,
			info    = w.palette != nil ? w.palette.info[:] : nil,
		},
		key_tips              = w.palette != nil ? w.palette.key_tips[:] : nil,
		menu_access_keys      = w.palette != nil ? w.palette.access_keys[:] : nil,
		spell_check           = {targets=w.editable[:len(w.editable)-3], fallback=spelldict.EN_US, words=SPELL_WORDS[:]},
		on_undo               = window_undo,
		on_redo               = window_redo,
		on_text_redo          = window_field_redo,
		menu_checks           = w.menus.checks[:],
		dropdowns=w.appearance.dropdowns[:], on_dropdown=appearance_dropdown,
		color_pickers=w.appearance.pickers[:], on_color=appearance_color,
		submenus              = w.menus.objects.submenus[:],
		text_placeholders     = w.placeholders[:],
		typing_styles         = w.format.typing_entry[:],
		menu_shortcuts        = w.shortcuts[:],
		on_close_request      = window_close_request,
		rebuild_handle        = &w.rebuild_handle,
		on_fullscreen         = present_fullscreen,
		on_hover              = window_hover,
		pointer_shape         = box_pointer_shape,
		edge_zones            = w.shapes.zones[:],
		graphics              = w.shapes.graphics[:],
		paths                 = w.shape_paths.entries,
		rotations             = w.shape_paths.rotations,
		images                = w.app_images,
		decoration_colors     = w.box.decorations[:],
		editing_colors        = EDITING_COLORS,
		field_editing_colors  = w.field_colors[:],
		field_styles          = w.field_styles[:],
		tooltips              = w.tooltips[:],
		toggle_buttons        = w.notes_toggle[:],
		on_text_selection     = editor_text_selection,
		label_styles          = w.label_styles[:],
		palette               = &w.chrome.palette,
		button_styles         = w.chrome.button_styles,
		focus_scopes          = w.chrome.scopes[:],
		scroll_containers     = w.chrome.scroll_containers[:],
		accessibility_nodes   = w.chrome.a11y_nodes,
		edits                 = driver.Edit_Source {
			edits = w.advertised[:],
			handler = window_agent_edit,
			validate = window_validate_edit,
			user_data = w,
			revision_of = window_revision_of,
		},
		text_edit             = {enabled = true, on_commit = window_commit, on_undo = window_field_undo},
		editable_text_targets = w.editable[:],
		multiline_text_targets = w.multiline[:],
		tab_text_targets      = w.tab_targets[:],
		styled_texts          = w.format.styled[:],
		wrap_text_targets     = w.format.wraps,
		text_links            = w.links.present.table[:],
		text_families         = w.text_families,
		// The desktop's interface font for the chrome while following
		// Omarchy (desktop.odin); slide text names its family.
		follow_desktop_font   = w.desktop.follow_font,
		chrome_font           = desktop_chrome_font(w),
		on_text_before_commit = format_before_commit,
		keep_text_focus_on_press = status_keep_focus,
		menus                 = w.menus.bar[:],
		menus_hidden          = &w.presenting,
		context_menus         = w.menus.rows[:],
		context_menu_target   = window_context_menu_target,
	}
}
