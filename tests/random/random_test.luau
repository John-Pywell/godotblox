--!nonstrict
-- RandomNumberGenerator and the global random functions against Godot 4.5
-- (tests/random/ref/random_ref.json, recorded by tests/make_refs.py random).
-- Run: lune run tests/random/random_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local Variant = require("../../src/engine/core/Variant")
local Array = require("../../src/engine/core/Array")
local Class = require("../../src/engine/core/Class")
local RandomNumberGenerator = require("../../src/engine/scene/Random").RandomNumberGenerator

local ref = serde.decode("json", fs.readFile("tests/random/ref/random_ref.json"))

-- A normal deviate goes through cos, log and sqrt of the platform's maths library: it may
-- differ from Godot's in the last bits of a 32-bit float (and of a double, globally).
local NORMAL_TOLERANCE_32 = 2e-6
local NORMAL_TOLERANCE_64 = 1e-12
-- Godot writes a float into JSON with an error in the seventeenth digit: floats compare
-- within that (a 32-bit float's own steps are a hundred million times larger).
local PRINTED = 1e-15
-- 64-bit numbers are compared as numbers: exact up to 2^53, rounded alike above it.
local COUNT = #ref.streams[1].randi

local function same(got, want, label: string, tolerance: number?)
	for i = 1, #want do
		local g, w = got[i], want[i]
		if g ~= w and not (tolerance and math.abs(g - w) <= tolerance * math.max(1, math.abs(w))) then
			T.eq(g, w, label .. " [" .. i .. "]")
			return
		end
	end
	T.ok(#got == #want, label)
end

local function take(next)
	local out = table.create(COUNT)
	for i = 1, COUNT do
		out[i] = next()
	end
	return out
end

---------------------------------------------------------------------------------------------
T.section("RandomNumberGenerator streams from a seed")
for _, stream in ref.streams do
	local seed = tonumber(stream.seed)
	local label = "seed " .. stream.seed
	local rng = Class.instantiate(RandomNumberGenerator)
	rng:set_seed(seed)
	T.eq(rng:get_seed(), tonumber(stream.seed_back), label .. ": seed read back")
	T.eq(rng:get_state(), tonumber(stream.state_start), label .. ": state after seeding")
	same(take(function() return rng:randi() end), stream.randi, label .. ": randi")
	T.eq(rng:get_state(), tonumber(stream.state_end), label .. ": state after the numbers")
	rng:set_seed(seed)
	same(take(function() return rng:randf() end), stream.randf, label .. ": randf", PRINTED)
	rng:set_seed(seed)
	local mixed = {}
	for index = 0, COUNT - 1 do
		local kind = index % 4
		if kind == 0 then
			table.insert(mixed, rng:randi())
		elseif kind == 1 then
			table.insert(mixed, rng:randf())
		elseif kind == 2 then
			table.insert(mixed, rng:randi_range(-3, 3))
		else
			table.insert(mixed, rng:randf_range(-2, 2))
		end
	end
	same(mixed, stream.mixed, label .. ": the four kinds in turn", PRINTED)
	for i, bounds in ref.int_ranges do
		rng:set_seed(seed)
		same(take(function() return rng:randi_range(bounds[1], bounds[2]) end), stream.randi_range[i], string.format("%s: randi_range(%d, %d)", label, bounds[1], bounds[2]))
	end
	for i, bounds in ref.float_ranges do
		rng:set_seed(seed)
		same(take(function() return rng:randf_range(bounds[1], bounds[2]) end), stream.randf_range[i], string.format("%s: randf_range(%g, %g)", label, bounds[1], bounds[2]), PRINTED)
	end
	for i, normal in ref.normals do
		rng:set_seed(seed)
		same(take(function() return rng:randfn(normal[1], normal[2]) end), stream.randfn[i], string.format("%s: randfn(%g, %g)", label, normal[1], normal[2]), NORMAL_TOLERANCE_32)
	end
	rng:set_seed(seed)
	same(take(function() return rng:randfn() end), stream.randfn_default, label .. ": randfn()", NORMAL_TOLERANCE_32)
	for i, weights in ref.weights do
		rng:set_seed(seed)
		same(take(function() return rng:rand_weighted(Array.from(weights)) end), stream.rand_weighted[i], label .. ": rand_weighted #" .. i)
	end
end

T.section("a state set by hand carries the stream on")
do
	local first = Class.instantiate(RandomNumberGenerator)
	first:set_seed(ref.state.seed)
	for _ = 1, ref.state.after do
		first:randi()
	end
	local second = Class.instantiate(RandomNumberGenerator)
	second:set_state(first:get_state())
	same(take(function() return first:randi() end), ref.state.first, "the first generator")
	-- the state went through one number: exact only while it is under 2^53
	if math.abs(first:get_state()) < 2 ^ 53 then
		same(take(function() return second:randi() end), ref.state.second, "the second generator")
	end
end

T.section("a new generator is seeded from the clock")
do
	local a = Class.instantiate(RandomNumberGenerator)
	local b = Class.instantiate(RandomNumberGenerator)
	T.ok(a:randi() ~= b:randi() or a:randi() ~= b:randi(), "two new generators give different numbers")
end

---------------------------------------------------------------------------------------------
T.section("the global functions after seed()")
for _, entry in ref.globals do
	local seed = tonumber(entry.seed)
	local label = "seed " .. entry.seed
	Variant.seed(seed)
	same(take(Variant.randi), entry.randi, label .. ": randi")
	Variant.seed(seed)
	same(take(Variant.randf), entry.randf, label .. ": randf", PRINTED)
	for i, bounds in ref.int_ranges do
		Variant.seed(seed)
		same(take(function() return Variant.randi_range(bounds[1], bounds[2]) end), entry.randi_range[i], string.format("%s: randi_range(%d, %d)", label, bounds[1], bounds[2]))
	end
	for i, bounds in ref.float_ranges do
		Variant.seed(seed)
		same(take(function() return Variant.randf_range(bounds[1], bounds[2]) end), entry.randf_range[i], string.format("%s: randf_range(%g, %g)", label, bounds[1], bounds[2]), PRINTED)
	end
	for i, normal in ref.normals do
		Variant.seed(seed)
		same(take(function() return Variant.randfn(normal[1], normal[2]) end), entry.randfn[i], string.format("%s: randfn(%g, %g)", label, normal[1], normal[2]), NORMAL_TOLERANCE_64)
	end
	Variant.seed(seed)
	local order = {}
	for i = 1, ref.shuffled do
		order[i] = i - 1
	end
	local shuffled = Array.from(order)
	shuffled:shuffle()
	T.eq(shuffled, Array.from(entry.shuffle), label .. ": shuffle")
	Variant.seed(seed)
	same(take(function() return Array.from(order):pick_random() end), entry.pick_random, label .. ": pick_random")
	local pair = Variant.rand_from_seed(seed)
	T.eq(pair[0], tonumber(entry.rand_from_seed[1]), label .. ": rand_from_seed number")
	T.eq(pair[1], tonumber(entry.rand_from_seed[2]), label .. ": rand_from_seed seed")
end

T.finish("random_test")
