package main

// The ribbon's icons: one monochrome glyph per command, drawn at 16 px for
// small buttons and, for the large buttons, at 32 px as well. Each glyph is
// an SVG under icons/src/<size>/ rendered by scripts/icons.sh to PNGs at 1x
// and 2x under icons/png/<size>/. Only a PNG's alpha is used: icon_rgba
// paints the glyph in the colour it is given, normally the chrome's text
// colour, so one asset serves the light, dark, high contrast and
// desktop-following appearances. The PNGs are built into the executable.

import "core:image"
import "core:image/png"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

// One entry per icon, in ribbon order. None is "no icon".
Icon :: enum u8 {
	None,
	Paste,
	Cut,
	Copy,
	Paste_Plain,
	Format_Painter,
	Undo,
	Redo,
	New_Slide,
	Slide_Layout,
	Slide_Reset,
	Duplicate_Slide,
	Delete_Slide,
	Hide_Slide,
	Move_Up,
	Move_Down,
	Bold,
	Italic,
	Underline,
	Strikethrough,
	Text_Smaller,
	Text_Larger,
	Text_Color,
	Align_Left,
	Align_Center,
	Align_Right,
	Bullets,
	Indent_Increase,
	Indent_Decrease,
	Text_Top,
	Text_Middle,
	Text_Bottom,
	Rectangle,
	Ellipse,
	Line,
	Shape_Fill,
	Shape_Outline,
	Bring_To_Front,
	Send_To_Back,
	Bring_Forward,
	Send_Backward,
	Fill_Slide,
	Center_On_Slide,
	Middle_On_Slide,
	Align_Left_Edge,
	Align_Right_Edge,
	Align_Top_Edge,
	Align_Bottom_Edge,
	Distribute_Horizontal,
	Distribute_Vertical,
	Lock,
	Group,
	Ungroup,
	Crop,
	Crop_Menu,
	Crop_Fill,
	Crop_Fit,
	Reset_Picture,
	Size_Position,
	Alt_Text,
	Find,
	Replace,
	Select,
	Picture,
	Text_Box,
	Symbol,
	Header_Footer,
	Date_Time,
	Slide_Number,
	Default_Font,
	Format_Background,
	Present_First,
	Present_Current,
	Presenter_View,
	Audience_Display,
	Slide_Sorter,
	Notes,
	Selection_Pane,
	Zoom_In,
	Zoom_Out,
	Zoom_Fit,
	Grid,
	Guides,
}

// The file name of each icon's SVG and PNGs, without extension or scale.
ICON_NAMES :: [Icon]string {
	.None                   = "",
	.Paste                  = "paste",
	.Cut                    = "cut",
	.Copy                   = "copy",
	.Paste_Plain            = "paste-plain",
	.Format_Painter         = "format-painter",
	.Undo                   = "undo",
	.Redo                   = "redo",
	.New_Slide              = "new-slide",
	.Slide_Layout           = "slide-layout",
	.Slide_Reset            = "slide-reset",
	.Duplicate_Slide        = "duplicate-slide",
	.Delete_Slide           = "delete-slide",
	.Hide_Slide             = "hide-slide",
	.Move_Up                = "move-up",
	.Move_Down              = "move-down",
	.Bold                   = "bold",
	.Italic                 = "italic",
	.Underline              = "underline",
	.Strikethrough          = "strikethrough",
	.Text_Smaller           = "text-smaller",
	.Text_Larger            = "text-larger",
	.Text_Color             = "text-color",
	.Align_Left             = "align-left",
	.Align_Center           = "align-center",
	.Align_Right            = "align-right",
	.Bullets                = "bullets",
	.Indent_Increase        = "indent-increase",
	.Indent_Decrease        = "indent-decrease",
	.Text_Top               = "text-top",
	.Text_Middle            = "text-middle",
	.Text_Bottom            = "text-bottom",
	.Rectangle              = "rectangle",
	.Ellipse                = "ellipse",
	.Line                   = "line",
	.Shape_Fill             = "shape-fill",
	.Shape_Outline          = "shape-outline",
	.Bring_To_Front         = "bring-to-front",
	.Send_To_Back           = "send-to-back",
	.Bring_Forward          = "bring-forward",
	.Send_Backward          = "send-backward",
	.Fill_Slide             = "fill-slide",
	.Center_On_Slide        = "center-on-slide",
	.Middle_On_Slide        = "middle-on-slide",
	.Align_Left_Edge        = "align-left-edge",
	.Align_Right_Edge       = "align-right-edge",
	.Align_Top_Edge         = "align-top-edge",
	.Align_Bottom_Edge      = "align-bottom-edge",
	.Distribute_Horizontal  = "distribute-horizontal",
	.Distribute_Vertical    = "distribute-vertical",
	.Lock                   = "lock",
	.Group                  = "group",
	.Ungroup                = "ungroup",
	.Crop                   = "crop",
	.Crop_Menu              = "crop-menu",
	.Crop_Fill              = "crop-fill",
	.Crop_Fit               = "crop-fit",
	.Reset_Picture          = "reset-picture",
	.Size_Position          = "size-position",
	.Alt_Text               = "alt-text",
	.Find                   = "find",
	.Replace                = "replace",
	.Select                 = "select",
	.Picture                = "picture",
	.Text_Box               = "text-box",
	.Symbol                 = "symbol",
	.Header_Footer          = "header-footer",
	.Date_Time              = "date-time",
	.Slide_Number           = "slide-number",
	.Default_Font           = "default-font",
	.Format_Background      = "format-background",
	.Present_First          = "present-first",
	.Present_Current        = "present-current",
	.Presenter_View         = "presenter-view",
	.Audience_Display       = "audience-display",
	.Slide_Sorter           = "slide-sorter",
	.Notes                  = "notes",
	.Selection_Pane         = "selection-pane",
	.Zoom_In                = "zoom-in",
	.Zoom_Out               = "zoom-out",
	.Zoom_Fit               = "zoom-fit",
	.Grid                   = "grid",
	.Guides                 = "guides",
}

Icon_Size :: enum u8 {
	Small, // 16 px
	Large, // 32 px
}

ICON_SIZE_PX :: [Icon_Size]int{.Small = 16, .Large = 32}

// The icon each command shows on the ribbon. A command not listed has none
// (theme choices, for one, are drawn as swatches).
COMMAND_ICONS :: #partial [Command]Icon {
	.Paste                 = .Paste,
	.Cut                   = .Cut,
	.Copy                  = .Copy,
	.Paste_Plain           = .Paste_Plain,
	.Format_Painter        = .Format_Painter,
	.Undo                  = .Undo,
	.Redo                  = .Redo,
	.Add_Slide             = .New_Slide,
	.Layout                = .Slide_Layout,
	.Reset                 = .Slide_Reset,
	.Duplicate             = .Duplicate_Slide,
	.Delete                = .Delete_Slide,
	.Hide_Slide            = .Hide_Slide,
	.Move_Up               = .Move_Up,
	.Move_Down             = .Move_Down,
	.Bold                  = .Bold,
	.Italic                = .Italic,
	.Underline             = .Underline,
	.Strikethrough         = .Strikethrough,
	.Smaller_Text          = .Text_Smaller,
	.Larger_Text           = .Text_Larger,
	.Text_Color            = .Text_Color,
	.Align_Left            = .Align_Left,
	.Align_Center          = .Align_Center,
	.Align_Right           = .Align_Right,
	.Bullets               = .Bullets,
	.Increase_Indent       = .Indent_Increase,
	.Decrease_Indent       = .Indent_Decrease,
	.Text_Top              = .Text_Top,
	.Text_Middle           = .Text_Middle,
	.Text_Bottom           = .Text_Bottom,
	.Rectangle             = .Rectangle,
	.Ellipse               = .Ellipse,
	.Line                  = .Line,
	.Shape_Fill            = .Shape_Fill,
	.Shape_Outline         = .Shape_Outline,
	.Front                 = .Bring_To_Front,
	.Back                  = .Send_To_Back,
	.Forward               = .Bring_Forward,
	.Backward              = .Send_Backward,
	.Fill_Slide            = .Fill_Slide,
	.Center_On_Slide       = .Center_On_Slide,
	.Middle_On_Slide       = .Middle_On_Slide,
	.Align_Left_Edge       = .Align_Left_Edge,
	.Align_Right_Edge      = .Align_Right_Edge,
	.Align_Top             = .Align_Top_Edge,
	.Align_Bottom          = .Align_Bottom_Edge,
	.Distribute_Horizontal = .Distribute_Horizontal,
	.Distribute_Vertical   = .Distribute_Vertical,
	.Lock                  = .Lock,
	.Group                 = .Group,
	.Ungroup               = .Ungroup,
	.Crop                  = .Crop,
	.Crop_Menu             = .Crop_Menu,
	.Crop_Fill             = .Crop_Fill,
	.Crop_Fit              = .Crop_Fit,
	.Reset_Picture         = .Reset_Picture,
	.Size_Position         = .Size_Position,
	.Alt_Text              = .Alt_Text,
	.Find                  = .Find,
	.Replace               = .Replace,
	.Select                = .Select,
	.Picture               = .Picture,
	.Text_Box              = .Text_Box,
	.Symbol                = .Symbol,
	.Header_Footer         = .Header_Footer,
	.Date_Time             = .Date_Time,
	.Slide_Number          = .Slide_Number,
	.Default_Font          = .Default_Font,
	.Format_Background     = .Format_Background,
	.Present_First         = .Present_First,
	.Present               = .Present_Current,
	.Use_Presenter_View    = .Presenter_View,
	.Audience_Display      = .Audience_Display,
	.Slide_Sorter          = .Slide_Sorter,
	.Toggle_Notes          = .Notes,
	.Toggle_Selection_Pane = .Selection_Pane,
	.Zoom_In               = .Zoom_In,
	.Zoom_Out              = .Zoom_Out,
	.Zoom_Fit              = .Zoom_Fit,
	.Show_Grid             = .Grid,
	.Show_Guides           = .Guides,
}

// The PNG bytes, [scale - 1] for 1x and 2x. Large icons exist only for
// the large buttons; the other entries are empty.
@(rodata)
icon_png_small := #partial [Icon][2][]u8 {
	.Paste                  = {#load("icons/png/16/paste@1x.png"), #load("icons/png/16/paste@2x.png")},
	.Cut                    = {#load("icons/png/16/cut@1x.png"), #load("icons/png/16/cut@2x.png")},
	.Copy                   = {#load("icons/png/16/copy@1x.png"), #load("icons/png/16/copy@2x.png")},
	.Paste_Plain            = {#load("icons/png/16/paste-plain@1x.png"), #load("icons/png/16/paste-plain@2x.png")},
	.Format_Painter         = {#load("icons/png/16/format-painter@1x.png"), #load("icons/png/16/format-painter@2x.png")},
	.Undo                   = {#load("icons/png/16/undo@1x.png"), #load("icons/png/16/undo@2x.png")},
	.Redo                   = {#load("icons/png/16/redo@1x.png"), #load("icons/png/16/redo@2x.png")},
	.New_Slide              = {#load("icons/png/16/new-slide@1x.png"), #load("icons/png/16/new-slide@2x.png")},
	.Slide_Layout           = {#load("icons/png/16/slide-layout@1x.png"), #load("icons/png/16/slide-layout@2x.png")},
	.Slide_Reset            = {#load("icons/png/16/slide-reset@1x.png"), #load("icons/png/16/slide-reset@2x.png")},
	.Duplicate_Slide        = {#load("icons/png/16/duplicate-slide@1x.png"), #load("icons/png/16/duplicate-slide@2x.png")},
	.Delete_Slide           = {#load("icons/png/16/delete-slide@1x.png"), #load("icons/png/16/delete-slide@2x.png")},
	.Hide_Slide             = {#load("icons/png/16/hide-slide@1x.png"), #load("icons/png/16/hide-slide@2x.png")},
	.Move_Up                = {#load("icons/png/16/move-up@1x.png"), #load("icons/png/16/move-up@2x.png")},
	.Move_Down              = {#load("icons/png/16/move-down@1x.png"), #load("icons/png/16/move-down@2x.png")},
	.Bold                   = {#load("icons/png/16/bold@1x.png"), #load("icons/png/16/bold@2x.png")},
	.Italic                 = {#load("icons/png/16/italic@1x.png"), #load("icons/png/16/italic@2x.png")},
	.Underline              = {#load("icons/png/16/underline@1x.png"), #load("icons/png/16/underline@2x.png")},
	.Strikethrough          = {#load("icons/png/16/strikethrough@1x.png"), #load("icons/png/16/strikethrough@2x.png")},
	.Text_Smaller           = {#load("icons/png/16/text-smaller@1x.png"), #load("icons/png/16/text-smaller@2x.png")},
	.Text_Larger            = {#load("icons/png/16/text-larger@1x.png"), #load("icons/png/16/text-larger@2x.png")},
	.Text_Color             = {#load("icons/png/16/text-color@1x.png"), #load("icons/png/16/text-color@2x.png")},
	.Align_Left             = {#load("icons/png/16/align-left@1x.png"), #load("icons/png/16/align-left@2x.png")},
	.Align_Center           = {#load("icons/png/16/align-center@1x.png"), #load("icons/png/16/align-center@2x.png")},
	.Align_Right            = {#load("icons/png/16/align-right@1x.png"), #load("icons/png/16/align-right@2x.png")},
	.Bullets                = {#load("icons/png/16/bullets@1x.png"), #load("icons/png/16/bullets@2x.png")},
	.Indent_Increase        = {#load("icons/png/16/indent-increase@1x.png"), #load("icons/png/16/indent-increase@2x.png")},
	.Indent_Decrease        = {#load("icons/png/16/indent-decrease@1x.png"), #load("icons/png/16/indent-decrease@2x.png")},
	.Text_Top               = {#load("icons/png/16/text-top@1x.png"), #load("icons/png/16/text-top@2x.png")},
	.Text_Middle            = {#load("icons/png/16/text-middle@1x.png"), #load("icons/png/16/text-middle@2x.png")},
	.Text_Bottom            = {#load("icons/png/16/text-bottom@1x.png"), #load("icons/png/16/text-bottom@2x.png")},
	.Rectangle              = {#load("icons/png/16/rectangle@1x.png"), #load("icons/png/16/rectangle@2x.png")},
	.Ellipse                = {#load("icons/png/16/ellipse@1x.png"), #load("icons/png/16/ellipse@2x.png")},
	.Line                   = {#load("icons/png/16/line@1x.png"), #load("icons/png/16/line@2x.png")},
	.Shape_Fill             = {#load("icons/png/16/shape-fill@1x.png"), #load("icons/png/16/shape-fill@2x.png")},
	.Shape_Outline          = {#load("icons/png/16/shape-outline@1x.png"), #load("icons/png/16/shape-outline@2x.png")},
	.Bring_To_Front         = {#load("icons/png/16/bring-to-front@1x.png"), #load("icons/png/16/bring-to-front@2x.png")},
	.Send_To_Back           = {#load("icons/png/16/send-to-back@1x.png"), #load("icons/png/16/send-to-back@2x.png")},
	.Bring_Forward          = {#load("icons/png/16/bring-forward@1x.png"), #load("icons/png/16/bring-forward@2x.png")},
	.Send_Backward          = {#load("icons/png/16/send-backward@1x.png"), #load("icons/png/16/send-backward@2x.png")},
	.Fill_Slide             = {#load("icons/png/16/fill-slide@1x.png"), #load("icons/png/16/fill-slide@2x.png")},
	.Center_On_Slide        = {#load("icons/png/16/center-on-slide@1x.png"), #load("icons/png/16/center-on-slide@2x.png")},
	.Middle_On_Slide        = {#load("icons/png/16/middle-on-slide@1x.png"), #load("icons/png/16/middle-on-slide@2x.png")},
	.Align_Left_Edge        = {#load("icons/png/16/align-left-edge@1x.png"), #load("icons/png/16/align-left-edge@2x.png")},
	.Align_Right_Edge       = {#load("icons/png/16/align-right-edge@1x.png"), #load("icons/png/16/align-right-edge@2x.png")},
	.Align_Top_Edge         = {#load("icons/png/16/align-top-edge@1x.png"), #load("icons/png/16/align-top-edge@2x.png")},
	.Align_Bottom_Edge      = {#load("icons/png/16/align-bottom-edge@1x.png"), #load("icons/png/16/align-bottom-edge@2x.png")},
	.Distribute_Horizontal  = {#load("icons/png/16/distribute-horizontal@1x.png"), #load("icons/png/16/distribute-horizontal@2x.png")},
	.Distribute_Vertical    = {#load("icons/png/16/distribute-vertical@1x.png"), #load("icons/png/16/distribute-vertical@2x.png")},
	.Lock                   = {#load("icons/png/16/lock@1x.png"), #load("icons/png/16/lock@2x.png")},
	.Group                  = {#load("icons/png/16/group@1x.png"), #load("icons/png/16/group@2x.png")},
	.Ungroup                = {#load("icons/png/16/ungroup@1x.png"), #load("icons/png/16/ungroup@2x.png")},
	.Crop                   = {#load("icons/png/16/crop@1x.png"), #load("icons/png/16/crop@2x.png")},
	.Crop_Menu              = {#load("icons/png/16/crop-menu@1x.png"), #load("icons/png/16/crop-menu@2x.png")},
	.Crop_Fill              = {#load("icons/png/16/crop-fill@1x.png"), #load("icons/png/16/crop-fill@2x.png")},
	.Crop_Fit               = {#load("icons/png/16/crop-fit@1x.png"), #load("icons/png/16/crop-fit@2x.png")},
	.Reset_Picture          = {#load("icons/png/16/reset-picture@1x.png"), #load("icons/png/16/reset-picture@2x.png")},
	.Size_Position          = {#load("icons/png/16/size-position@1x.png"), #load("icons/png/16/size-position@2x.png")},
	.Alt_Text               = {#load("icons/png/16/alt-text@1x.png"), #load("icons/png/16/alt-text@2x.png")},
	.Find                   = {#load("icons/png/16/find@1x.png"), #load("icons/png/16/find@2x.png")},
	.Replace                = {#load("icons/png/16/replace@1x.png"), #load("icons/png/16/replace@2x.png")},
	.Select                 = {#load("icons/png/16/select@1x.png"), #load("icons/png/16/select@2x.png")},
	.Picture                = {#load("icons/png/16/picture@1x.png"), #load("icons/png/16/picture@2x.png")},
	.Text_Box               = {#load("icons/png/16/text-box@1x.png"), #load("icons/png/16/text-box@2x.png")},
	.Symbol                 = {#load("icons/png/16/symbol@1x.png"), #load("icons/png/16/symbol@2x.png")},
	.Header_Footer          = {#load("icons/png/16/header-footer@1x.png"), #load("icons/png/16/header-footer@2x.png")},
	.Date_Time              = {#load("icons/png/16/date-time@1x.png"), #load("icons/png/16/date-time@2x.png")},
	.Slide_Number           = {#load("icons/png/16/slide-number@1x.png"), #load("icons/png/16/slide-number@2x.png")},
	.Default_Font           = {#load("icons/png/16/default-font@1x.png"), #load("icons/png/16/default-font@2x.png")},
	.Format_Background      = {#load("icons/png/16/format-background@1x.png"), #load("icons/png/16/format-background@2x.png")},
	.Present_First          = {#load("icons/png/16/present-first@1x.png"), #load("icons/png/16/present-first@2x.png")},
	.Present_Current        = {#load("icons/png/16/present-current@1x.png"), #load("icons/png/16/present-current@2x.png")},
	.Presenter_View         = {#load("icons/png/16/presenter-view@1x.png"), #load("icons/png/16/presenter-view@2x.png")},
	.Audience_Display       = {#load("icons/png/16/audience-display@1x.png"), #load("icons/png/16/audience-display@2x.png")},
	.Slide_Sorter           = {#load("icons/png/16/slide-sorter@1x.png"), #load("icons/png/16/slide-sorter@2x.png")},
	.Notes                  = {#load("icons/png/16/notes@1x.png"), #load("icons/png/16/notes@2x.png")},
	.Selection_Pane         = {#load("icons/png/16/selection-pane@1x.png"), #load("icons/png/16/selection-pane@2x.png")},
	.Zoom_In                = {#load("icons/png/16/zoom-in@1x.png"), #load("icons/png/16/zoom-in@2x.png")},
	.Zoom_Out               = {#load("icons/png/16/zoom-out@1x.png"), #load("icons/png/16/zoom-out@2x.png")},
	.Zoom_Fit               = {#load("icons/png/16/zoom-fit@1x.png"), #load("icons/png/16/zoom-fit@2x.png")},
	.Grid                   = {#load("icons/png/16/grid@1x.png"), #load("icons/png/16/grid@2x.png")},
	.Guides                 = {#load("icons/png/16/guides@1x.png"), #load("icons/png/16/guides@2x.png")},
}

@(rodata)
icon_png_large := #partial [Icon][2][]u8 {
	.Paste                  = {#load("icons/png/32/paste@1x.png"), #load("icons/png/32/paste@2x.png")},
	.New_Slide              = {#load("icons/png/32/new-slide@1x.png"), #load("icons/png/32/new-slide@2x.png")},
	.Rectangle              = {#load("icons/png/32/rectangle@1x.png"), #load("icons/png/32/rectangle@2x.png")},
	.Picture                = {#load("icons/png/32/picture@1x.png"), #load("icons/png/32/picture@2x.png")},
	.Text_Box               = {#load("icons/png/32/text-box@1x.png"), #load("icons/png/32/text-box@2x.png")},
	.Present_First          = {#load("icons/png/32/present-first@1x.png"), #load("icons/png/32/present-first@2x.png")},
	.Present_Current        = {#load("icons/png/32/present-current@1x.png"), #load("icons/png/32/present-current@2x.png")},
	.Slide_Sorter           = {#load("icons/png/32/slide-sorter@1x.png"), #load("icons/png/32/slide-sorter@2x.png")},
}

// The embedded PNG for an icon at a size and scale (1 or 2), or nil if
// there is none. A Large request for an icon drawn only at 16 px is nil:
// a small glyph is never scaled up to stand in for a large one.
icon_png :: proc(icon: Icon, size: Icon_Size, scale: int) -> []u8 {
	if icon == .None || scale < 1 || scale > 2 { return nil }
	switch size {
	case .Small: return icon_png_small[icon][scale-1]
	case .Large: return icon_png_large[icon][scale-1]
	}
	return nil
}

// The icon's pixels, tightly packed straight-alpha RGBA8, ready for an
// sdlhost.Image_Source with format .RGBA. Every pixel's colour is tint's;
// its alpha is the glyph's coverage scaled by tint.a. width and height are
// ICON_SIZE_PX[size] * scale. ok is false, with nothing allocated, for
// .None, a scale other than 1 or 2, a Large icon that has only a 16 px
// drawing, or a PNG that does not decode.
icon_rgba :: proc(icon: Icon, size: Icon_Size, scale: int, tint: dagda.Color, allocator := context.allocator) -> (pixels: []u8, width, height: int, ok: bool) {
	data := icon_png(icon, size, scale)
	if len(data) == 0 { return }
	img, err := png.load_from_bytes(data)
	defer image.destroy(img)
	if err != nil || img == nil || img.depth != 8 { return }
	stride := img.channels
	if stride != 2 && stride != 4 { return }
	n := img.width * img.height
	if len(img.pixels) < n * stride { return }
	out, alloc_err := make([]u8, 4 * n, allocator)
	if alloc_err != nil { return }
	for i in 0..<n {
		cover := u32(img.pixels[i*stride + stride - 1])
		px := out[4*i:][:4]
		px[0], px[1], px[2] = tint.r, tint.g, tint.b
		px[3] = u8((cover * u32(tint.a) + 127) / 255)
	}
	return out, img.width, img.height, true
}

// An image ID for an icon at a size, scale and tint. The tint is part of
// the ID because it is part of the pixels: when the chrome's text colour
// changes, the icon gets a new ID and the host uploads the new pixels. The
// top byte keeps these IDs apart from picture IDs, which are content hashes.
ICON_IMAGE_ID_TAG :: u64(0x1C) << 56

icon_image_id :: proc(icon: Icon, size: Icon_Size, scale: int, tint: dagda.Color) -> u64 {
	rgba := u64(tint.r) << 24 | u64(tint.g) << 16 | u64(tint.b) << 8 | u64(tint.a)
	return ICON_IMAGE_ID_TAG | u64(icon) << 40 | u64(size) << 36 | u64(scale & 0xf) << 32 | rgba
}

// The icon as an image for App.images. The caller owns source.bytes.
icon_image :: proc(icon: Icon, size: Icon_Size, scale: int, tint: dagda.Color, allocator := context.allocator) -> (source: sdlhost.Image_Source, ok: bool) {
	pixels, w, h := icon_rgba(icon, size, scale, tint, allocator) or_return
	return {id = icon_image_id(icon, size, scale, tint), format = .RGBA, width = w, height = h, bytes = pixels}, true
}
