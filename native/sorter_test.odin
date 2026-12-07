package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

@(private = "file")
sorter_test_button :: proc(down: bool, x, y: f32, clicks: u8) -> sdl.Event {
	ev: sdl.Event
	ev.type = down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP
	ev.button.button = sdl.BUTTON_LEFT
	ev.button.down = down
	ev.button.x = x
	ev.button.y = y
	ev.button.clicks = clicks
	return ev
}

@(private = "file")
sorter_test_motion :: proc(x, y: f32) -> sdl.Event {
	ev: sdl.Event
	ev.type = .MOUSE_MOTION
	ev.motion.x = x
	ev.motion.y = y
	return ev
}

@(private = "file")
sorter_tile_center :: proc(t: ^testing.T, resolved: dagda.Frame, id: dagda.Object_Id, loc := #caller_location) -> (f32, f32) {
	el, ok := dagda.find(resolved, id)
	testing.expect(t, ok, "sorter tile not found in frame", loc = loc)
	return el.bounds.x + el.bounds.width / 2, el.bounds.y + el.bounds.height / 2
}

@(test)
test_sorter_single_click_selects_and_double_click_opens :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	c, err := window_add_slide(&f.window, "Third slide")
	testing.expect_value(t, err, deck.Error.None)

	testing.expect(t, sorter_toggle(&f.window))
	testing.expect(t, f.window.sorter.active)
	testing.expect_value(t, f.window.selected, f.a.slide)

	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)

	bx, by := sorter_tile_center(t, resolved, f.b.object.id)
	cx, cy := sorter_tile_center(t, resolved, c.object.id)

	// Single click on slide 2 selects it and stays in Slide Sorter.
	p: sdlhost.Pointer_State
	d1 := sorter_test_button(true, bx, by, 1)
	u1 := sorter_test_button(false, bx, by, 1)
	_ = sdlhost.pointer_handle_event(&p, resolved, &d1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &u1, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)
	testing.expect_value(t, f.window.selected, f.b.slide)

	// Double-click on slide 3 (clicks=1 down/up then clicks=2 down/up) opens slide 3.
	c_d1 := sorter_test_button(true, cx, cy, 1)
	c_u1 := sorter_test_button(false, cx, cy, 1)
	c_d2 := sorter_test_button(true, cx, cy, 2)
	c_u2 := sorter_test_button(false, cx, cy, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_d1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_u1, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)
	testing.expect_value(t, f.window.selected, c.slide)
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_d2, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active, "double-click waits for release so a drag never opens")
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_u2, window_pointer, &f.window)
	testing.expect(t, !f.window.sorter.active)
	testing.expect_value(t, f.window.selected, c.slide)
}

@(test)
test_sorter_drag_and_cancel_never_open_on_double_click :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	c, err := window_add_slide(&f.window, "Third slide")
	testing.expect_value(t, err, deck.Error.None)

	testing.expect(t, sorter_toggle(&f.window))
	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)

	ax, ay := sorter_tile_center(t, resolved, f.a.object.id)
	c_el, ok := dagda.find(resolved, c.object.id)
	testing.expect(t, ok)
	dest_x := c_el.bounds.x + c_el.bounds.width * 0.8
	dest_y := c_el.bounds.y + c_el.bounds.height / 2

	p: sdlhost.Pointer_State

	// Press-drag-release with clicks=2 reorders instead of opening.
	d2 := sorter_test_button(true, ax, ay, 2)
	m := sorter_test_motion(dest_x, dest_y)
	u := sorter_test_button(false, dest_x, dest_y, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved, &d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &m, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &u, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active, "press-drag-release must never count as a double-click")
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, order[2], f.a.slide)

	// Press(clicks=2), drag away, move back onto press point, release: still a drag, never opens.
	resolved2 := frame(t, &f)
	defer dagda.frame_destroy(&resolved2)
	bx, by := sorter_tile_center(t, resolved2, f.b.object.id)
	b_d2 := sorter_test_button(true, bx, by, 2)
	b_away := sorter_test_motion(bx + 20, by)
	b_back := sorter_test_motion(bx, by)
	b_u := sorter_test_button(false, bx, by, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_away, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_back, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_u, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)

	// Double-click press cancelled by Escape never opens.
	esc: sdl.Event
	esc.type = .KEY_DOWN
	esc.key.key = sdl.K_ESCAPE
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &esc, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)

	// Double-click on empty background never opens.
	bg_d1 := sorter_test_button(true, 4, 4, 1)
	bg_u1 := sorter_test_button(false, 4, 4, 1)
	bg_d2 := sorter_test_button(true, 4, 4, 2)
	bg_u2 := sorter_test_button(false, 4, 4, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_d1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_u1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_u2, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)
}
