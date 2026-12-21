--!nonstrict
-- Run with lune run tests/core/dispatch_test.luau from the toolkit root.
local M = require("../../src/engine/core/Dispatch")
local Str = require("../../src/engine/core/Str")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Signal = require("../../src/engine/core/Signal")
local Class = require("../../src/engine/core/Class")
local T = require("./testkit")
local Callable, V = Signal.Callable, Types.V2.new
local eq, near, ok, no, raises, arr = T.eq, T.near, T.ok, T.no, T.raises, T.arr

T.section("method inventory")
local expected = {}
local function include(source, excluded)
	for name, value in next, source do
		if type(value) == "function" and string.sub(name, 1, 1) ~= "_" and not table.find(excluded, name) then
			expected[name] = true
		end
	end
end
include(Str, { "char", "ord", "chr", "num", "num_int64", "num_uint64", "humanize_size" })
include(Types.V2, { "new", "newi", "from_angle", "tostring" })
include(Types.V3, { "new", "newi", "tostring", "tostringi", "octahedron_decode" })
include(Array, { "new", "wrap", "from", "is", "to_list" })
include(Dictionary.methods, {})
for _, name in {
	"call", "callv", "bind", "bindv", "unbind", "is_valid", "is_null", "is_custom", "is_standard",
	"get_object", "get_method", "call_deferred", "get_bound_arguments", "get_bound_arguments_count", "get_argument_count",
	"get_id",
} do
	expected[name] = true
end
for name in M.__names do
	ok(expected[name] == true, "unexpected method " .. name)
end
for _, name in { "new", "newi", "from_angle", "tostring", "wrap", "from", "is", "to_list", "_inject", "num", "invoke" } do
	eq(M[name], nil, name)
end

T.section("every generated closure handles objects, null and unsupported receivers")
local seen = {}
local numMethods = 0
for name in expected do
	numMethods += 1
	local method = rawget(M, name)
	ok(M.__names[name] == true, name)
	eq(type(method), "function", name)
	eq(seen[method], nil, "dispatcher for " .. name)
	seen[method] = name
	local obj = { token = name }
	obj[name] = function(self, ...)
		return self.token, select("#", ...), ...
	end
	local tag, count, a, b, c = method(obj, 42, nil, false)
	ok(tag == name and count == 3 and a == 42 and b == nil and c == false, "forward receiver, arguments and results for " .. name)
	raises(function() method(nil) end, "attempt to call method '" .. name .. "' on a null value", name)
	raises(function() method(false) end, "'bool' has no method '" .. name .. "'", name)
	-- Even a function-valued key must never become a method on a Dictionary.
	if not Dictionary.methods[name] then
		local dict = Dictionary.new()
		dict[name] = function() return "shadow" end
		raises(function() method(dict) end, "'Dictionary' has no method '" .. name .. "'", name)
	end
	if not rawget(Array, name) then
		local items = Array.new()
		items[name] = function() return "shadow" end
		raises(function() method(items) end, "'Array' has no method '" .. name .. "'", name)
	end
end
print(string.format("dispatch_test: %d generated method names", numMethods))

T.section("string, vector and array collisions")
eq(M.length("泉と猫😀"), 4)
eq(M.length(V(3, 4)), 5)
eq(M.length(V(0, 0)), 0)
eq(M.find("泉abc泉", "泉", 1), 4)
eq(M.find(arr("泉", "a", "泉"), "泉", 1), 2)
eq(M.rfind("Привет", "е"), 4)
eq(M.rfind(arr(4, 5, 4), 4), 2)
eq(M.count("foofoo", "foo"), 2)
eq(M.count(arr(3, 1, 3), 3), 2)
eq(M["repeat"]("猫", 3), "猫猫猫")
eq(M.to_lower("ПРИВЕТ"), "привет")
eq(M.substr("海辺の町", 1, 2), "辺の")
eq(M.split("a::b:", ":", false), arr("a", "b"))
eq(M.join("💧", arr("a", "b")), "a💧b")
eq(M.join(arr("a", "b"), "💧"), "a💧b")
eq(M.reverse("東京"), "京東")
eq(M.insert("東京", 1, "!"), "東!京")
eq(M.erase("猫a犬", 1), "猫犬")
eq(M.hash("Test"), 2089606213)
ok(M.is_empty(""))
no(M.is_empty("0"))
ok(M.is_empty(arr()))
no(M.is_empty(arr(nil)))
ok(M.is_empty(Dictionary.new()))
no(M.is_empty(Dictionary.fromPairs(1, { "x", nil })))
eq(M.dot(V(3, 4), V(1, 2)), 11)
eq(M.cross(V(1, 0), V(0, 1)), 1)
eq(M.normalized(V(0, 5)), V(0, 1))
eq(M.min(V(-1, 9), V(2, -3)), V(-1, -3))
eq(M.max(V(-1, 9), V(2, -3)), V(2, 9))
eq(M.min(arr(7, 1, -4)), -4)
eq(M.max(arr(7, 1, -4)), 7)
eq(M.lerp(V(0, 4), V(4, 8), 0.5), V(2, 6))
near(M.angle(V(0, 1)), math.pi / 2)
ok(M.is_zero_approx(V(0, 0)))

T.section("zero-based arrays, holes, callbacks and method shadowing")
do
	local items = arr(1, nil, 3)
	items.size = "user field"
	items.get = false
	eq(M.size(items), 3)
	eq(M.get(items, 0), 1)
	eq(M.get(items, 1), nil)
	eq(M.get(items, -1), 3)
	eq(M.find(items, nil), 1)
	M.set(items, 1, 2)
	M.push_back(items, 4)
	M.append(items, 6)
	M.insert(items, 4, 5)
	eq(items, arr(1, 2, 3, 4, 5, 6))
	M.erase(items, 3)
	M.reverse(items)
	eq(items, arr(6, 5, 4, 2, 1))
	eq(M.pop_back(items), 1)
	eq(M.pop_front(items), 6)
	eq(M.slice(items, 0, 2), arr(5, 4))
	eq(M.map(items, function(x) return x * 2 end), arr(10, 8, 4))
	eq(M.filter(items, function(x) return x % 2 end), arr(5))
	eq(M.reduce(items, function(sum, x) return sum + x end, 1), 12)
	eq(M.hash(items), Array.hash(items))
	local duplicate = M.duplicate(items)
	M.clear(items)
	ok(M.is_empty(items))
	eq(duplicate, arr(5, 4, 2))
end

T.section("dictionary data never shadows methods")
do
	local d = Dictionary.new()
	d.size = 71
	d.get = false
	d.keys = "stored"
	d.has = nil
	d.erase = function() error("called a dictionary entry") end
	d.clear = nil
	d.hash = "user hash"
	eq(d.size, 71)
	eq(M.size(d), 7)
	eq(M.get(d, "size"), 71)
	eq(M.get(d, "get", "default"), false)
	eq(M.get(d, "has", "default"), nil)
	eq(M.get(d, "absent", "default"), "default")
	ok(M.has(d, "has"))
	no(M.has(d, "absent"))
	eq(M.keys(d), arr("size", "get", "keys", "has", "erase", "clear", "hash"))
	eq(M.hash(d), Dictionary.methods.hash(d))
	ok(M.set(d, "number", 3))
	eq(M.get_or_add(d, "number", 7), 3)
	eq(M.get_or_add(d, "another", 7), 7)
	ok(M.has_all(d, arr("clear", "get", "number")))
	eq(M.find_key(d, 3), "number")
	ok(M.erase(d, "erase"))
	no(M.erase(d, "erase"))
	local copy = M.duplicate(d)
	M.clear(d)
	ok(M.is_empty(d))
	no(M.is_empty(copy))
	eq(M.size(copy), 8)
	M.merge(d, Dictionary.fromPairs(2, { "b", 1, "a", 2 }))
	M.sort(d)
	eq(M.keys(d), arr("a", "b"))
	eq(M.values(d), arr(2, 1))
end

T.section("raw functions and Callable instances")
local function collect(...)
	return arr(...)
end
local function echo(...)
	return ...
end
for _, fn in { collect, Callable.new(collect) } do
	ok(M.is_valid(fn))
	no(M.is_null(fn))
	ok(M.is_custom(fn))
	no(M.is_standard(fn))
	eq(M.get_object(fn), nil)
	eq(M.get_method(fn), nil)
	eq(M.call(fn, nil, false, 3, nil), arr(nil, false, 3, nil))
	eq(M.callv(fn, arr()), arr())
	eq(M.callv(fn, arr(nil, false, nil, 7, nil)), arr(nil, false, nil, 7, nil))
	eq(M.get_bound_arguments(fn), arr())
	eq(M.get_bound_arguments_count(fn), 0)
	eq(M.get_argument_count(function(_a, _b) end), 2)
	local bound = M.bind(fn, "tail", nil)
	ok(Callable.is(bound))
	eq(M.get_bound_arguments_count(bound), 2)
	eq(M.get_bound_arguments(bound), arr("tail", nil))
	eq(M.call(bound, "first"), arr("first", "tail", nil))
	eq(M.call(M.bind(bound, "middle"), "first"), arr("first", "middle", "tail", nil))
	eq(M.call(M.bindv(fn, arr(1, nil, 3)), 0), arr(0, 1, nil, 3))
	eq(M.call(M.bindv(fn, arr())), arr())
	eq(M.call(M.unbind(fn, 2), 1, nil, 3, 4), arr(1, nil))
	eq(M.call(M.unbind(fn, 0), false), arr(false))
	eq(M.call(M.unbind(bound, 1), "x", "unused"), arr("x", "tail", nil))
end
eq(arr(M.call(echo, 7, nil, 9)), arr(7, nil, 9))
eq(arr(M.callv(echo, arr(7, nil, 9))), arr(7, nil, 9))
ok(M.is_null(Callable.new()))
no(M.is_valid(Callable.new()))

T.section("deferred calls preserve nil arguments and order")
do
	local events = arr()
	local function record(...)
		Array.append(events, arr(...))
	end
	M.call_deferred(record, 1, nil, 3)
	M.call_deferred(M.bind(record, 5), 4)
	eq(Signal.deferredPending(), 2)
	eq(events, arr())
	Signal.flushDeferred()
	eq(Signal.deferredPending(), 0)
	eq(events, arr(arr(1, nil, 3), arr(4, 5)))
end

T.section("native values and object methods")
do
	local Base = Class.define("DispatchBase")
	function Base.length(self, extra)
		return self.value + (extra or 0)
	end
	function Base.call(self, multiplier)
		return self.value * multiplier
	end
	local Derived = Class.define("DispatchDerived", Base)
	function Derived.size(self)
		return self.value
	end
	local obj = Derived.new()
	obj.value = 21
	eq(M.length(obj, 1), 22)
	eq(M.size(obj), 21)
	eq(M.call(obj, 2), 42)
	local standard = Callable.new(obj, "length")
	ok(M.is_valid(standard))
	no(M.is_custom(standard))
	ok(M.is_standard(standard))
	ok(rawequal(M.get_object(standard), obj))
	eq(M.get_method(standard), "length")
	eq(M.call(standard, 4), 25)
	local signal = Signal.new(obj, "changed")
	ok(rawequal(M.get_object(signal), obj))
	no(M.is_null(signal))
	eq(M.get_name(signal), "changed")
	eq(M.__names.get_name, nil)
	obj._freed = true
	no(M.is_valid(standard))
	eq(M.call(standard, 2), nil)
	raises(function() M.substr(obj, 1) end, "'DispatchDerived' has no method 'substr'")
end
do
	local color = Types.Color.new
	eq(M.lerp(color(0, 0, 0), color(1, 0, 1), 0.5), color(0.5, 0, 0.5))
	local r = Types.Rect2.new(1, 2, 4, 6)
	ok(M.is_equal_approx(r, Types.Rect2.new(V(1, 2), V(4, 6))))
	eq(M.get_center(r), V(3, 5))
	local x = Types.Transform2D.new(0, V(3, -5))
	eq(M.rotated(x, 0).origin, V(3, -5))
	eq(M.get_origin(x), V(3, -5))
end

T.section("RIDs are numbers")
ok(M.is_valid(7))
no(M.is_valid(0))
eq(M.get_id(7), 7)

T.section("missing implementations")
for _, row in {
	{ "length", 1, "int" }, { "length", 1.5, "float" }, { "length", {}, "Object" },
	{ "length", { length = true }, "Object" }, { "length", collect, "Callable" },
	{ "size", "word", "String" }, { "size", V(2, 3), "Vector2" }, { "size", Types.Color.new(), "Color" },
	{ "bind", "text", "String" }, { "call", arr(), "Array" }, { "call", Dictionary.new(), "Dictionary" },
	{ "keys", arr(), "Array" }, { "find", Dictionary.new(), "Dictionary" },
	{ "length", Signal.new(nil, ""), "Signal" }, { "append", Callable.new(collect), "Callable" },
} do
	local name, recv, kind = row[1], row[2], row[3]
	raises(function() M[name](recv) end, "'" .. kind .. "' has no method '" .. name .. "'")
end

T.section("vector methods choose Vector2 or Vector3")
do
	local v2 = vector.create(3, 4, 0)
	local v3 = vector.create(1, 2, 2)
	eq(M.length(v2), 5, "Vector2 length")
	eq(M.length(v3), 3, "Vector3 length")
	eq(M.cross(vector.create(1, 0, 0), vector.create(0, 1, 0)), 1, "Vector2 cross is a number")
	eq(M.cross(vector.create(1, 0, 0), vector.create(0, 0, 1)), vector.create(0, -1, 0), "a z argument makes it Vector3")
	near(M.rotated(vector.create(1, 0, 0), math.pi / 2).y, 1, "Vector2 rotated(angle)")
	near(M.rotated(vector.create(1, 0, 0), vector.create(0, 1, 0), math.pi / 2).z, -1, "Vector3 rotated(axis, angle)")
	eq(M.outer(vector.create(1, 0, 0), vector.create(1, 0, 0)).x, vector.create(1, 0, 0), "Vector3-only method")
	eq(M.inverse(Types.Basis.IDENTITY), Types.Basis.IDENTITY, "table types resolve through their metatable")
end

T.finish("dispatch_test")
