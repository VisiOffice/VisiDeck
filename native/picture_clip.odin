package main

import "core:image"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Dagda accepts an image for the entire element. Sample the visible region
// into a view-sized image. The editor, thumbnails and Present all use the
// same EMU intersection, including during a live drag.
Picture_View_Key :: struct {
	hash: deck.Image_Hash,
	rect: deck.Box_Rect,
	width, height: int,
}
Decoded_Picture :: struct { img: ^image.Image, frame: u64 }
Picture_View :: struct { source: sdlhost.Image_Source, frame: u64 }
Picture_Views :: struct {
	frame: u64,
	decoded: map[deck.Image_Hash]Decoded_Picture,
	views: map[Picture_View_Key]Picture_View,
}

release_picture_views :: proc(v: ^Picture_Views) {
	for _, d in v.decoded { image.destroy(d.img) }
	for _, view in v.views { delete(view.source.bytes) }
	delete(v.decoded)
	delete(v.views)
}

prune_picture_views :: proc(v: ^Picture_Views) {
	for key, d in v.decoded {
		if d.frame == v.frame { continue }
		image.destroy(d.img)
		delete_key(&v.decoded, key)
	}
	for key, view in v.views {
		if view.frame == v.frame { continue }
		delete(view.source.bytes)
		delete_key(&v.views, key)
	}
}

picture_view :: proc(v: ^Picture_Views, pic: ^deck.Picture, full, visible: deck.Box_Rect, bounds: dagda.Rect) -> sdlhost.Image_Source {
	if visible == full {
		return {id=deck.get_u64(pic.hash[:], 0), bytes=pic.bytes, format=pic.bytes[0]==0x89 ? .PNG : .JPEG}
	}
	w := max(1, int(math.ceil(bounds.width)))
	h := max(1, int(math.ceil(bounds.height)))
	key := Picture_View_Key{pic.hash, full, w, h}
	decoded := v.decoded[pic.hash]
	if decoded.img == nil {
		img, err := image.load_from_bytes(pic.bytes, {.alpha_add_if_missing})
		if err != nil || img == nil || img.channels != 4 || (img.depth != 8 && img.depth != 16) {
			image.destroy(img)
			return {}
		}
		decoded.img = img
	}
	decoded.frame = v.frame
	v.decoded[pic.hash] = decoded
	if view, ok := v.views[key]; ok {
		view.frame = v.frame
		v.views[key] = view
		return view.source
	}
	img := decoded.img
	pixels, err := make([]u8, 4*w*h)
	if err != nil { return {} }
	// Sample at destination pixel centers, so fractional source pixels at a
	// cropped edge keep their proper share of the visible image.
	index :: proc(i, n: int, offset: i64, span, full_size: i32, pixels: int) -> int {
		pos := f64(offset) + (f64(i)+0.5)*f64(span)/f64(n)
		return clamp(int(pos*f64(pixels)/f64(full_size)), 0, pixels-1)
	}
	wide, _ := image.to_rgba16(img)
	for y in 0..<h {
		sy := index(y, h, i64(visible.y)-i64(full.y), visible.height, full.height, img.height)
		for x in 0..<w {
			sx := index(x, w, i64(visible.x)-i64(full.x), visible.width, full.width, img.width)
			i := sy*img.width+sx
			dst := pixels[(y*w+x)*4:][:4]
			if img.depth == 16 {
				for c in 0..<4 { dst[c] = u8(wide[i][c] >> 8) }
			} else {
				copy(dst, img.pixels[4*i:][:4])
			}
		}
	}
	// Dagda caches immutable textures by ID. Include the image dimensions
	// because the same byte sequence can describe differently shaped images.
	digest := deck.picture_hash(pixels)
	id := deck.get_u64(digest[:], 0) ~ (u64(w)<<32) ~ u64(h)
	source := sdlhost.Image_Source{id=id, format=.RGBA, width=w, height=h, bytes=pixels}
	v.views[key] = {source, v.frame}
	return source
}
