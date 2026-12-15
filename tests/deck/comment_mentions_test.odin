package deck_test

import "core:testing"
import deck "../../deck"

@(test)
comment_display_hides_mention_grant_ids :: proc(t: ^testing.T) {
	buf: [256]u8
	ID :: "[gr_ABCDEFGHIJKLMNOPQRSTUV]"
	testing.expect_value(t, deck.comment_display_text("plain text", buf[:]), "plain text")
	testing.expect_value(t, deck.comment_display_text("hi @ana@example.com" + ID + ", see this", buf[:]), "hi @ana@example.com, see this")
	testing.expect_value(t, deck.comment_display_text("@a@x.io" + ID + " and @b@y.io[gr_abcdefghijklmnopqrstu_]", buf[:]), "@a@x.io and @b@y.io")
	// Only straight after an @address: a bracket elsewhere stays.
	testing.expect_value(t, deck.comment_display_text("see " + ID, buf[:]), "see " + ID)
	testing.expect_value(t, deck.comment_display_text("@ " + ID, buf[:]), "@ " + ID)
	// Not a grant ID: wrong length or characters.
	testing.expect_value(t, deck.comment_display_text("@a@x.io[gr_short]", buf[:]), "@a@x.io[gr_short]")
	testing.expect_value(t, deck.comment_display_text("@a@x.io[gr_ABCDEFGHIJKLMNOPQRSTU!]", buf[:]), "@a@x.io[gr_ABCDEFGHIJKLMNOPQRSTU!]")
}
