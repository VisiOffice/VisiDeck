package main

import "core:os"
import aw "../atomic_write"
import deck "../deck"

// How many temporary names a save tries before giving up.
SAVE_TEMP_ATTEMPTS :: aw.TEMP_ATTEMPTS

// save_temp_name is the temporary file a save of path tries on the given attempt.
save_temp_name :: proc(path: string, attempt: int, allocator := context.allocator) -> string {
	return aw.temp_name(path, attempt, allocator)
}

// What the temporary file is created with: the owner alone can read or write it.
SAVE_TEMP_PERMISSIONS :: aw.TEMP_PERMISSIONS

save_create_temp :: proc(path: string) -> (file: ^os.File, name: string, ok: bool) {
	return aw.create_temp(path)
}

save_error_from_atomic :: proc(err: aw.Error) -> Save_Error {
	switch err {
	case .None:
		return .None
	case .Inspect_Failed:
		return .Inspect_Failed
	case .Not_A_File:
		return .Not_A_File
	case .Create_Failed:
		return .Create_Failed
	case .Write_Failed:
		return .Write_Failed
	case .Replace_Failed:
		return .Replace_Failed
	}
	return .Write_Failed
}

// save_inspect looks at what is at path without opening it.
save_inspect :: proc(path: string) -> (exists: bool, perm: os.Permissions, err: Save_Error) {
	e, p, aerr := aw.inspect(path)
	return e, p, save_error_from_atomic(aerr)
}

// save_document writes the deck to path atomically using the document codec.
// The destination is inspected before encoding so a pipe or directory fails
// immediately without creating a temporary file.
save_document :: proc(doc: ^deck.Deck, path: string) -> Save_Error {
	exists, perm, inspect_err := save_inspect(path)
	if inspect_err != .None {
		return inspect_err
	}

	data, encode_err := deck.save(doc)
	if encode_err == .Corrupt { return .Invalid_Picture }
	if encode_err != .None {
		return .Encode_Failed
	}
	defer delete(data)
	return save_atomic_bytes(path, data, exists, perm)
}

save_atomic_bytes :: proc(path: string, data: []u8, set_mode: bool, perm: os.Permissions) -> Save_Error {
	return save_error_from_atomic(aw.write_bytes(path, data, set_mode, perm))
}
