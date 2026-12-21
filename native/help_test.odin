#+test
package main

import "core:fmt"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

help_test_last_url: string
help_test_fail_url: bool
help_test_last_copied: string

help_test_open_url :: proc(url: string) -> bool {
	help_test_last_url = url
	return !help_test_fail_url
}

help_test_copy_text :: proc(text: string) -> bool {
	help_test_last_copied = text
	return true
}

@(test)
test_help_menu_urls_and_fallback :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	help_menu := f.window.menus.bar[int(Menu.Help)]
	testing.expect_value(t, help_menu.text, "Help")
	testing.expect_value(t, len(help_menu.items), 4)
	testing.expect_value(t, help_menu.items[0].text, "Getting Started")
	testing.expect_value(t, help_menu.items[1].text, "Keyboard Shortcuts")
	testing.expect_value(t, help_menu.items[2].text, "Report a Problem")
	testing.expect_value(t, help_menu.items[3].text, "About VisiDeck")

	f.window.help.open_url = help_test_open_url
	help_test_last_url = ""
	help_test_fail_url = false

	testing.expect(t, command_run(&f.window, .Getting_Started, .Local))
	testing.expect_value(t, help_test_last_url, HELP_GETTING_STARTED_URL)
	testing.expect_value(t, file_message(&f.window), "")

	testing.expect(t, command_run(&f.window, .Report_Problem, .Local))
	testing.expect_value(t, help_test_last_url, HELP_REPORT_PROBLEM_URL)
	testing.expect_value(t, file_message(&f.window), "")

	help_test_fail_url = true
	testing.expect(t, command_run(&f.window, .Report_Problem, .Local))
	testing.expect(t, strings.contains(file_message(&f.window), HELP_REPORT_PROBLEM_URL))
}

@(test)
test_help_keyboard_shortcuts_generated_from_live_bindings :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	testing.expect(t, command_run(&f.window, .Keyboard_Shortcuts, .Local))
	testing.expect_value(t, f.window.help.dialog, Help_Dialog.Shortcuts)

	buf: [3072]u8
	generated := help_format_shortcuts(&f.window, buf[:])
	// Generated from w.shortcuts[:]
	testing.expect(t, strings.contains(generated, "Save"))
	testing.expect(t, strings.contains(generated, "Save As"))
	testing.expect(t, strings.contains(generated, "Bold"))
	testing.expect(t, strings.contains(generated, "Undo"))
	testing.expect(t, strings.contains(generated, "Paste as Plain Text"))
	testing.expect(t, strings.contains(generated, "Command Palette"))
	testing.expect(t, strings.contains(generated, "Shortcut Sheet"))
	testing.expect(t, strings.contains(generated, "KeyTips"))
	testing.expect(t, strings.contains(generated, "Tab / Shift+Tab"))
	testing.expect(t, strings.contains(generated, "End text editing and select box"))
	testing.expect(t, strings.contains(generated, "Next text field on slide"))
	testing.expect(t, strings.contains(generated, "Shift+F10 / Menu"))
	testing.expect(t, strings.contains(generated, "Context menu (text, object or slide)"))
	// Generated from BOX_KEY_BINDINGS, PRESENT_KEY_BINDINGS, SORTER_KEY_BINDINGS
	testing.expect(t, strings.contains(generated, "Nudge selected box left"))
	testing.expect(t, strings.contains(generated, "Next slide"))
	testing.expect(t, strings.contains(generated, "Return to editor"))

	// Mutating a real shortcut slot changes the generated output immediately (proving it is not static).
	orig := f.window.shortcuts[0]
	f.window.shortcuts[0] = {}
	buf2: [3072]u8
	without_save := help_format_shortcuts(&f.window, buf2[:])
	f.window.shortcuts[0] = orig
	testing.expect(t, !strings.contains(without_save, "Ctrl+S — Save") && !strings.contains(without_save, "Cmd+S — Save"))

	// Escape closes the shortcuts dialog.
	testing.expect(t, box_key(&f.window, .Escape, {}, false))
	testing.expect_value(t, f.window.help.dialog, Help_Dialog.None)
}

@(test)
test_help_about_dialog_and_copy_build_id :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	f.window.help.copy_text = help_test_copy_text
	help_test_last_copied = ""

	testing.expect(t, command_run(&f.window, .About, .Local))
	testing.expect_value(t, f.window.help.dialog, Help_Dialog.About)

	els: [8]dagda.Canvas_Element
	n := help_elements(&f.window, els[:])
	testing.expect_value(t, n, 7)
	build_id_el := els[4]
	testing.expect_value(t, build_id_el.info.role, ROLE_HELP_BUILD_ID)
	testing.expect(t, strings.contains(build_id_el.text, VISIDECK_VERSION))
	testing.expect(t, strings.contains(build_id_el.text, VISIDECK_COMMIT))
	testing.expect(t, strings.contains(build_id_el.text, VISIDECK_DAGDA_VERSION))
	testing.expect(t, strings.contains(build_id_el.text, fmt.tprintf("format v%d", deck.FORMAT_VERSION)))

	// Copy Build ID copies the exact build string and flips button label.
	changed, handled := help_action(&f.window, help_id(&f.window, HELP_ID_COPY))
	testing.expect(t, changed && handled)
	testing.expect_value(t, help_test_last_copied, build_id_el.text)
	testing.expect(t, f.window.help.copied)

	// Close button dismisses About.
	changed2, handled2 := help_action(&f.window, help_id(&f.window, HELP_ID_CLOSE))
	testing.expect(t, changed2 && handled2)
	testing.expect_value(t, f.window.help.dialog, Help_Dialog.None)
}
