package main

import "core:image"
import "core:math"
import "core:mem"
import "core:slice"
import "core:sync"
import "core:thread"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Dagda accepts an image for the entire element. Sample the visible region
// into a view-sized image. The editor, thumbnails and Present all use the
// same EMU intersection, including during a live drag.
Picture_View_Key :: struct {
	hash: deck.Image_Hash,
	rect: deck.Box_Rect, // where the whole image lies
	visible: deck.Box_Rect, // the part of it shown (a crop, the slide)
	width, height: int,
	flip: u8, // mirrored across (bit 0) and up and down (bit 1): picture_flip
}
Decoded_Picture :: struct { img: ^image.Image, frame: u64 }
Picture_View :: struct { source: sdlhost.Image_Source, frame: u64 }
// At most one thumbnail is decoding. Its input belongs to the job so a deck
// replacement, undo, or close can release the original picture immediately.
Thumbnail_Job :: struct {
	key: Picture_View_Key,
	bytes: []u8,
	handle: sdlhost.Rebuild_Handle,
	allocator: mem.Allocator,
	source: sdlhost.Image_Source,
	done, valid, cancelled: bool,
}
Picture_Views :: struct {
	async: bool,
	handle: sdlhost.Rebuild_Handle,
	worker: ^thread.Thread,
	job: Thumbnail_Job,
	frame: u64,
	decoded: map[deck.Image_Hash]Decoded_Picture,
	views: map[Picture_View_Key]Picture_View,
}

release_picture_views :: proc(v: ^Picture_Views) {
	if v.worker != nil {
		sync.atomic_store(&v.job.cancelled, true)
		finish_thumbnail(v)
		delete(v.job.source.bytes)
	}
	for _, d in v.decoded { image.destroy(d.img) }
	for _, view in v.views { delete(view.source.bytes) }
	delete(v.decoded)
	delete(v.views)
	v^ = {}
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

finish_thumbnail :: proc(v: ^Picture_Views) {
	thread.join(v.worker)
	thread.destroy(v.worker)
	v.worker = nil
	delete(v.job.bytes)
	v.job.bytes = nil
}

begin_picture_frame :: proc(w: ^Window) {
	v := w.shapes.picture_views
	v.frame += 1
	if v.worker != nil && sync.atomic_load(&v.job.done) {
		finish_thumbnail(v)
		if pic := deck.picture_by_hash(w.doc, v.job.key.hash); pic != nil {
			if pic.validation == .Pending {
				pic.validation = v.job.valid ? .Verified : .Invalid
				if !v.job.valid { file_set_message(w, CORRUPT_PICTURE_MESSAGE) }
			}
			if _, exists := v.views[v.job.key]; exists {
				delete(v.job.source.bytes)
			} else {
				v.views[v.job.key] = {v.job.source, v.frame-1}
			}
		} else {
			delete(v.job.source.bytes)
		}
		v.job = {}
	}
}

thumbnail_worker :: proc(job: ^Thumbnail_Job) {
	context.allocator = job.allocator
	if !sync.atomic_load(&job.cancelled) {
		job.source, job.valid = decode_thumbnail(job.bytes, job.key, &job.cancelled)
	}
	sync.atomic_store(&job.done, true)
	if !sync.atomic_load(&job.cancelled) { sdlhost.request_rebuild(job.handle) }
}

decode_thumbnail :: proc(bytes: []u8, key: Picture_View_Key, cancelled: ^bool = nil) -> (sdlhost.Image_Source, bool) {
	img, err := image.load_from_bytes(bytes, {.alpha_add_if_missing})
	defer image.destroy(img)
	if err != nil || img == nil || img.channels != 4 || (img.depth != 8 && img.depth != 16) { return {}, false }
	if cancelled != nil && sync.atomic_load(cancelled) { return {}, true }
	return sample_picture(img, key.rect, key.visible, key.width, key.height, key.flip), true
}

thumbnail_view :: proc(v: ^Picture_Views, pic: ^deck.Picture, full, visible: deck.Box_Rect, bounds: dagda.Rect, flip: u8 = 0) -> sdlhost.Image_Source {
	rect, shown := full, visible
	if visible == full { rect, shown = deck.SLIDE_RECT, deck.SLIDE_RECT }
	key := Picture_View_Key{pic.hash, rect, shown, max(1, int(math.ceil(bounds.width))), max(1, int(math.ceil(bounds.height))), flip}
	if view, ok := v.views[key]; ok {
		view.frame = v.frame
		v.views[key] = view
		return view.source
	}
	if v.async {
		if v.handle.id == 0 || v.worker != nil { return {} }
		bytes := slice.clone(pic.bytes) or_else nil
		if bytes != nil {
			v.job = {key=key, bytes=bytes, handle=v.handle, allocator=context.allocator}
			v.worker = thread.create_and_start_with_poly_data(&v.job, thumbnail_worker)
			if v.worker != nil { return {} }
			delete(bytes)
			v.job = {}
		}
	}
	source, valid := decode_thumbnail(pic.bytes, key)
	if pic.validation == .Pending { pic.validation = valid ? .Verified : .Invalid }
	v.views[key] = {source, v.frame}
	return source
}

picture_view :: proc(v: ^Picture_Views, pic: ^deck.Picture, full, visible: deck.Box_Rect, bounds: dagda.Rect, flip: u8 = 0) -> sdlhost.Image_Source {
	decoded := v.decoded[pic.hash]
	// A mirrored picture is always sampled, mirrored, at its size.
	if flip == 0 && visible == full && pic.validation == .Verified && (decoded.img == nil || decoded.frame != v.frame) {
		return {id=deck.get_u64(pic.hash[:], 0), bytes=pic.bytes, format=pic.bytes[0]==0x89 ? .PNG : .JPEG}
	}
	w := max(1, int(math.ceil(bounds.width)))
	h := max(1, int(math.ceil(bounds.height)))
	key := Picture_View_Key{pic.hash, full, visible, w, h, flip}
	if decoded.img == nil {
		img, err := image.load_from_bytes(pic.bytes, {.alpha_add_if_missing})
		if err != nil || img == nil || img.channels != 4 || (img.depth != 8 && img.depth != 16) {
			image.destroy(img)
			pic.validation = .Invalid
			return {}
		}
		decoded.img = img
		pic.validation = .Verified
	}
	decoded.frame = v.frame
	v.decoded[pic.hash] = decoded
	if flip == 0 && visible == full {
		img := decoded.img
		if img.depth == 16 {
			wide, _ := image.to_rgba16(img)
			for pixel, i in wide {
				for c in 0..<4 { img.pixels[4*i+c] = u8(pixel[c] >> 8) }
			}
			resize(&img.pixels, len(wide)*4)
			img.depth = 8
		}
		return {id=deck.get_u64(pic.hash[:], 0), format=.RGBA, width=img.width, height=img.height, bytes=img.pixels[:]}
	}
	if view, ok := v.views[key]; ok {
		view.frame = v.frame
		v.views[key] = view
		return view.source
	}
	source := sample_picture(decoded.img, full, visible, w, h, flip)
	v.views[key] = {source, v.frame}
	return source
}

sample_picture :: proc(img: ^image.Image, full, visible: deck.Box_Rect, w, h: int, flip: u8 = 0) -> sdlhost.Image_Source {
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
		sy := index(flip & 2 != 0 ? h-1-y : y, h, i64(visible.y)-i64(full.y), visible.height, full.height, img.height)
		for x in 0..<w {
			sx := index(flip & 1 != 0 ? w-1-x : x, w, i64(visible.x)-i64(full.x), visible.width, full.width, img.width)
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
	return {id=id, format=.RGBA, width=w, height=h, bytes=pixels}
}
