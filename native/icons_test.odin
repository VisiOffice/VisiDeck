#+test
package main

import "core:testing"
import "dagda:dagda"

// The commands the ribbon shows as large buttons. The Rectangle's large
// icon also stands for the Shapes group.
LARGE_ICON_COMMANDS :: [?]Command{.Paste, .Add_Slide, .Rectangle, .Picture, .Text_Box, .Present_First, .Present, .Slide_Sorter}

@(test)
test_every_command_icon_has_small_assets :: proc(t: ^testing.T) {
	names := ICON_NAMES
	command_icons := COMMAND_ICONS
	count := 0
	for icon in command_icons {
		if icon == .None { continue }
		count += 1
		testing.expectf(t, len(icon_png(icon, .Small, 1)) > 0, "%v has no 16 px @1x PNG", icon)
		testing.expectf(t, len(icon_png(icon, .Small, 2)) > 0, "%v has no 16 px @2x PNG", icon)
		testing.expectf(t, names[icon] != "", "%v has no file name", icon)
	}
	testing.expect(t, count >= len(LARGE_ICON_COMMANDS))
	// Every icon is some command's, and has a distinct name.
	for icon in Icon {
		if icon == .None { continue }
		used := false
		for c in command_icons { used ||= c == icon }
		testing.expectf(t, used, "%v is not any command's icon", icon)
		for other in Icon {
			if other != icon && other != .None { testing.expectf(t, names[other] != names[icon], "%v and %v share a name", icon, other) }
		}
	}
	testing.expect_value(t, command_icons[.Office_Light], Icon.None)
	testing.expect_value(t, command_icons[.Save], Icon.None)
	// Group and Ungroup (#85) have their own glyphs.
	testing.expect_value(t, command_icons[.Group], Icon.Group)
	testing.expect_value(t, command_icons[.Ungroup], Icon.Ungroup)
}

@(test)
test_large_buttons_have_large_assets_and_others_do_not :: proc(t: ^testing.T) {
	command_icons := COMMAND_ICONS
	is_large: [Icon]bool
	for c in LARGE_ICON_COMMANDS {
		icon := command_icons[c]
		testing.expectf(t, icon != .None, "large button %v has no icon", c)
		is_large[icon] = true
		testing.expectf(t, len(icon_png(icon, .Large, 1)) > 0, "%v has no 32 px @1x PNG", icon)
		testing.expectf(t, len(icon_png(icon, .Large, 2)) > 0, "%v has no 32 px @2x PNG", icon)
	}
	for icon in Icon {
		if icon == .None || is_large[icon] { continue }
		testing.expectf(t, len(icon_png(icon, .Large, 1)) == 0, "%v has a 32 px PNG but no large button", icon)
		// A small drawing is never scaled up to stand in for a large one.
		pixels, w, h, ok := icon_rgba(icon, .Large, 1, {0, 0, 0, 255})
		testing.expect(t, !ok && pixels == nil && w == 0 && h == 0)
	}
}

@(test)
test_icon_pngs_decode_at_their_size_with_ink_and_space :: proc(t: ^testing.T) {
	sizes := ICON_SIZE_PX
	for icon in Icon {
		if icon == .None { continue }
		for size in Icon_Size {
			for scale in 1..=2 {
				if len(icon_png(icon, size, scale)) == 0 { continue }
				pixels, w, h, ok := icon_rgba(icon, size, scale, {0, 0, 0, 255})
				defer delete(pixels)
				testing.expectf(t, ok, "%v %v @%vx does not decode", icon, size, scale)
				want := sizes[size] * scale
				testing.expectf(t, w == want && h == want, "%v %v @%vx is %vx%v, want %v", icon, size, scale, w, h, want)
				testing.expect_value(t, len(pixels), 4 * w * h)
				opaque, clear := 0, 0
				for i in 0..<w*h {
					switch pixels[4*i+3] {
					case 255: opaque += 1
					case 0:   clear += 1
					}
				}
				testing.expectf(t, opaque > 0 && clear > 0, "%v %v @%vx: %v opaque, %v clear pixels", icon, size, scale, opaque, clear)
			}
		}
	}
}

@(test)
test_icon_rgba_paints_the_tint :: proc(t: ^testing.T) {
	tints := [?]dagda.Color{{243, 243, 243, 255}, {28, 30, 34, 255}, {0, 120, 212, 128}}
	for icon in Icon {
		if icon == .None { continue }
		for size in Icon_Size {
			for scale in 1..=2 {
				if len(icon_png(icon, size, scale)) == 0 { continue }
				full, _, _, full_ok := icon_rgba(icon, size, scale, {255, 255, 255, 255})
				defer delete(full)
				testing.expect(t, full_ok)
				for tint in tints {
					pixels, w, h, ok := icon_rgba(icon, size, scale, tint)
					defer delete(pixels)
					testing.expect(t, ok && len(pixels) == len(full))
					if !ok || len(pixels) != len(full) { continue }
					wrong := 0
					for i in 0..<w*h {
						px := pixels[4*i:][:4]
						want_a := u8((u32(full[4*i+3]) * u32(tint.a) + 127) / 255)
						if px[3] != want_a { wrong += 1 }
						if px[3] > 0 && (px[0] != tint.r || px[1] != tint.g || px[2] != tint.b) { wrong += 1 }
					}
					testing.expectf(t, wrong == 0, "%v %v @%vx tinted %v: %v wrong pixels", icon, size, scale, tint, wrong)
				}
			}
		}
	}
}

@(test)
test_icon_requests_without_an_asset_fail :: proc(t: ^testing.T) {
	ink := dagda.Color{0, 0, 0, 255}
	for size in Icon_Size {
		_, _, _, ok := icon_rgba(.None, size, 1, ink)
		testing.expect(t, !ok)
	}
	for scale in ([?]int{0, 3, -1}) {
		_, _, _, ok := icon_rgba(.Bold, .Small, scale, ink)
		testing.expect(t, !ok)
	}
	_, _, _, ok := icon_rgba(.Bold, .Large, 2, ink)
	testing.expect(t, !ok)
}

@(test)
test_icon_image_ids_follow_the_pixels :: proc(t: ^testing.T) {
	light := dagda.Color{243, 243, 243, 255}
	dark := dagda.Color{28, 30, 34, 255}
	source, ok := icon_image(.Paste, .Large, 2, dark)
	defer delete(source.bytes)
	testing.expect(t, ok)
	testing.expect(t, source.format == .RGBA)
	testing.expect_value(t, source.width, 64)
	testing.expect_value(t, source.height, 64)
	testing.expect_value(t, len(source.bytes), 64 * 64 * 4)
	testing.expect_value(t, source.id, icon_image_id(.Paste, .Large, 2, dark))
	testing.expect(t, source.id & ICON_IMAGE_ID_TAG == ICON_IMAGE_ID_TAG)

	// A different icon, size, scale or tint is different pixels, so a different ID.
	ids := [?]u64{
		icon_image_id(.Paste, .Large, 2, dark),
		icon_image_id(.Paste, .Large, 2, light),
		icon_image_id(.Paste, .Large, 1, dark),
		icon_image_id(.Paste, .Small, 2, dark),
		icon_image_id(.Cut, .Large, 2, dark),
		icon_image_id(.Paste, .Large, 2, {28, 30, 34, 128}),
	}
	for a, i in ids {
		testing.expect(t, a != 0)
		for b, j in ids { if i != j { testing.expectf(t, a != b, "ids %v and %v collide", i, j) } }
	}

	_, missing := icon_image(.Cut, .Large, 1, dark)
	testing.expect(t, !missing)
}
