--!nonstrict
-- JSON codec (core/Json.luau, JSON class in scene/Files.luau) against Godot 4.5.1 output.
-- Reference: tests/files/ref/json_ref.json, recorded by tests/make_refs.py (ref/json.gd).
-- Run: lune run tests/files/json_test.luau

local T = require("../core/testkit")
local R = require("./refdec")
local _Variant = require("../../src/engine/core/Variant")
local Json = require("../../src/engine/core/Json")

local ref = R.load("tests/files/ref/json_ref.json")

local function show(s: string): string
	return (string.gsub(s, "[%c\"\\\128-\255]", function(c)
		return string.format("\\x%02X", string.byte(c))
	end))
end

---------------------------------------------------------------------------------------------
T.section("stringify")
local skipped = 0
for i, c in ref.stringify do
	local info = {}
	local v = R.dec(c.value, info)
	-- Known runtime limits: integral floats print as ints ("1" vs "1.0"), packed arrays are
	-- plain Arrays, Vector2i is a float vector.
	if info.intFloat or info.packed or info.other or info.bigInt or c.value.t == "v2i" then
		skipped += 1
	else
		local cases = {
			{ "plain", Json.stringify(v) },
			{ "tab", Json.stringify(v, "\t") },
			{ "two_unsorted", Json.stringify(v, "  ", false) },
			{ "full", Json.stringify(v, "", true, true) },
		}
		for _, k in cases do
			local want = R.h(c[k[1]])
			T.ok(k[2] == want, string.format("#%d %s: want %s got %s", i, k[1], show(want), show(k[2])))
		end
	end
end
print("stringify cases skipped (int/float, packed, Vector2i, |int| > 2^53):", skipped)

---------------------------------------------------------------------------------------------
T.section("parse")
for i, c in ref.parse do
	local text = R.h(c.text)
	local err, value, msg, ln = Json.parse(text)
	T.eq(err, c.err, string.format("#%d err for %s", i, show(text)))
	if c.err ~= 0 then
		T.eq(ln, c.line, string.format("#%d line for %s", i, show(text)))
		T.eq(msg, R.h(c.msg), string.format("#%d msg for %s", i, show(text)))
	else
		local want = R.dec(c.data)
		T.ok(R.same(value, want), string.format("#%d data for %s: got %s", i, show(text), T.show(value)))
	end
end

T.finish("json_test")
