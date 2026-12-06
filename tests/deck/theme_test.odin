package deck_test

import "core:math"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

luminance :: proc(c: dagda.Color) -> f64 {
	linear :: proc(channel: u8) -> f64 {
		v := f64(channel)/255
		return v <= 0.04045 ? v/12.92 : math.pow((v + 0.055)/1.055, 2.4)
	}
	return 0.2126*linear(c.r) + 0.7152*linear(c.g) + 0.0722*linear(c.b)
}

@(test)
theme_contrast :: proc(t: ^testing.T) {
	for theme in deck.Theme {
		p := deck.palette(theme)
		bg := luminance(p.background)
		for color in ([2]dagda.Color{p.title, p.body}) {
			fg := luminance(color)
			testing.expectf(t, (max(bg,fg)+0.05)/(min(bg,fg)+0.05) >= 4.5, "%v text contrast", theme)
		}
		testing.expect(t, luminance(p.outline) < luminance(p.accent))
	}
}

@(test)
theme_history_and_storage :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	testing.expect_value(t, f.d.theme, deck.Theme.Office_Light)
	testing.expect(t, deck.set_theme(&f.d, .Ocean, PERSON).changed)
	testing.expect(t, !deck.set_theme(&f.d, .Ocean, PERSON).changed)
	testing.expect(t, deck.set_theme(&f.d, .Slate, PEER).changed)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.history_len(&f.d), 2)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, f.d.theme, deck.Theme.Ocean)
	testing.expect_value(t, deck.redo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, f.d.theme, deck.Theme.Slate)
	data, err := deck.save(&f.d)
	defer delete(data)
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expect(t, deck.set_theme(&f.d, .Sand, PERSON).changed)
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	testing.expect_value(t, f.d.theme, deck.Theme.Slate)
}
