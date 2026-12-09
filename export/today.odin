package export

import "core:c/libc"
import deck "../deck"

// local_today is the date on the person's clock, which an auto-updating
// header or footer date shows.
local_today :: proc() -> deck.Calendar_Date {
	now := libc.time(nil)
	tm := libc.localtime(&now)
	if tm == nil { return {1970, 1, 1} }
	return {int(tm.tm_year) + 1900, int(tm.tm_mon) + 1, int(tm.tm_mday)}
}

// today_or_local is date when it is set, else local_today.
today_or_local :: proc(date: deck.Calendar_Date) -> deck.Calendar_Date {
	return date.year != 0 ? date : local_today()
}
