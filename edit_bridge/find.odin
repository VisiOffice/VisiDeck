package edit_bridge

import "core:encoding/json"
import "core:unicode/utf8"
import "dagda:dagda"
import deck "../deck"

EDIT_REPLACE_ALL :: "replace_all"

Replace_All_Spec :: struct {
	find:       string,
	replace:    string,
	match_case: bool,
	whole_word: bool,
}

// Parse JSON argument {"find": "...", "replace": "...", "match_case": bool, "whole_word": bool}.
// Returned strings borrow from the parsed JSON value; destroy val when done.
parse_replace_all :: proc(arg: string) -> (spec: Replace_All_Spec, val: json.Value, ok: bool) {
	parsed, err := json.parse_string(arg)
	if err != .None {
		return {}, nil, false
	}
	obj, is_obj := parsed.(json.Object)
	if !is_obj {
		json.destroy_value(parsed)
		return {}, nil, false
	}
	has_find := false
	for k, v in obj {
		switch k {
		case "find":
			s, is_s := v.(json.String)
			if !is_s || len(s) == 0 || !utf8.valid_string(s) {
				json.destroy_value(parsed)
				return {}, nil, false
			}
			spec.find = s
			has_find = true
		case "replace":
			s, is_s := v.(json.String)
			if !is_s || !utf8.valid_string(s) {
				json.destroy_value(parsed)
				return {}, nil, false
			}
			spec.replace = s
		case "match_case":
			b, is_b := v.(json.Boolean)
			if !is_b {
				json.destroy_value(parsed)
				return {}, nil, false
			}
			spec.match_case = b
		case "whole_word":
			b, is_b := v.(json.Boolean)
			if !is_b {
				json.destroy_value(parsed)
				return {}, nil, false
			}
			spec.whole_word = b
		case:
			json.destroy_value(parsed)
			return {}, nil, false
		}
	}
	if !has_find {
		json.destroy_value(parsed)
		return {}, nil, false
	}
	return spec, parsed, true
}

replace_all_affects_field :: proc(d: ^deck.Deck, arg: string, field_id: dagda.Object_Id) -> bool {
	if field_id == 0 { return false }
	spec, val, ok := parse_replace_all(arg)
	if !ok { return false }
	defer json.destroy_value(val)
	matches := make([dynamic]deck.Find_Match, 0, 8, context.temp_allocator)
	deck.find_matches(d, spec.find, {match_case = spec.match_case, whole_word = spec.whole_word}, &matches)
	for m in matches {
		if m.field == field_id { return true }
	}
	return false
}

replace_all_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s := deck.slide_by_id(d, deck.Slide_Id(target.id))
	if s == nil {
		return {err = .Unknown_Object}
	}
	if s.layer_revision != target.base_revision {
		return {err = .Stale_Revision, revision = s.layer_revision}
	}
	spec, val, ok := parse_replace_all(arg)
	if !ok {
		return {err = .Invalid_Position, revision = s.layer_revision}
	}
	defer json.destroy_value(val)
	_, res := deck.replace_all(d, spec.find, spec.replace, {match_case = spec.match_case, whole_word = spec.whole_word}, actor, apply)
	return res
}
