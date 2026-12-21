--!nonstrict
-- The 3D value types (core/Types3D.luau) against Godot 4.5.1: every case of
-- tests/math/ref/math_ref.json (recorded by tests/make_refs.py from ref/gen_math_ref.gd) is
-- run on the runtime and its result compared with Godot's.
--
-- Floats match when |got - expected| <= TOLERANCE * max(1, |expected|): Godot computes in
-- float32 (real_t) with its own operation order, the runtime partly in doubles. Integers,
-- booleans and strings match exactly.
-- Run: lune run tests/math/math_ref_test.luau [group]

local process = require("@lune/process")
local T = require("../core/testkit")
local R = require("../files/refdec")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")
local Dictionary = require("../../src/engine/core/Dictionary")

local TOLERANCE = 1e-4

local V3 = Types.V3
local vcreate = vector.create
local F = R.f

-- cases whose difference from Godot is a documented limit (ARCHITECTURE.md, "Known limits")
local LIMITS = {
	["Vector3i vts"] = "Vector3i is a vector with whole components: var_to_str writes Vector3(...)",
}
local function limit(case, a): boolean
	if LIMITS[case.g .. " " .. case.k] then
		return true
	end
	-- a float with no fraction is a number like an int: var_to_str(2.0) writes 2
	return case.g == "float" and case.k == "vts" and a[1] == math.floor(a[1])
end

---------------------------------------------------------------------------------------------
-- decoding
---------------------------------------------------------------------------------------------
local function fs(list, from, count)
	local out = {}
	for i = 1, count do
		out[i] = F(list[from + i - 1])
	end
	return out
end

local function v3at(list, from)
	return vcreate(F(list[from]), F(list[from + 1]), F(list[from + 2]))
end

local function basisAt(list, from)
	return Types.Basis.raw(v3at(list, from), v3at(list, from + 3), v3at(list, from + 6))
end

local function v4at(list, from)
	local n = fs(list, from, 4)
	return Types.Vector4.raw(n[1], n[2], n[3], n[4])
end

local function dec(e)
	local t, v = e.t, e.v
	if t == "nil" then
		return nil
	elseif t == "bool" or t == "int" then
		return v
	elseif t == "float" then
		return F(v)
	elseif t == "str" then
		return R.h(v)
	elseif t == "v2" then
		return vcreate(F(v[1]), F(v[2]), 0)
	elseif t == "v3" then
		return v3at(v, 1)
	elseif t == "color" then
		local n = fs(v, 1, 4)
		return Types.Color.new(n[1], n[2], n[3], n[4])
	elseif t == "rect2" then
		local n = fs(v, 1, 4)
		return Types.Rect2.new(n[1], n[2], n[3], n[4])
	elseif t == "xform2d" then
		local n = fs(v, 1, 6)
		return Types.Transform2D.new(vcreate(n[1], n[2], 0), vcreate(n[3], n[4], 0), vcreate(n[5], n[6], 0))
	elseif t == "v3i" then
		return vcreate(v[1], v[2], v[3])
	elseif t == "v4" then
		return v4at(v, 1)
	elseif t == "basis" then
		return basisAt(v, 1)
	elseif t == "xform3d" then
		return Types.Transform3D.raw(basisAt(v, 1), v3at(v, 10))
	elseif t == "quat" then
		local n = fs(v, 1, 4)
		return Types.Quaternion.raw(n[1], n[2], n[3], n[4])
	elseif t == "aabb" then
		return Types.AABB.raw(v3at(v, 1), v3at(v, 4))
	elseif t == "plane" then
		return Types.Plane.raw(v3at(v, 1), F(v[4]))
	elseif t == "proj" then
		return Types.Projection.new(v4at(v, 1), v4at(v, 5), v4at(v, 9), v4at(v, 13))
	elseif t == "array" then
		local out = {}
		for i, x in v do
			out[i] = dec(x)
		end
		return out
	end
	error("cannot decode " .. tostring(t))
end

---------------------------------------------------------------------------------------------
-- comparison
---------------------------------------------------------------------------------------------
local function close(a: number, b: number): boolean
	if a ~= a or b ~= b then
		return a ~= a and b ~= b
	end
	if a == b then
		return true
	end
	return math.abs(a - b) <= TOLERANCE * math.max(1, math.abs(b))
end

local FIELDS = {
	[Types.Vector4] = { "x", "y", "z", "w" },
	[Types.Quaternion] = { "x", "y", "z", "w" },
	[Types.Basis] = { "x", "y", "z" },
	[Types.Transform3D] = { "basis", "origin" },
	[Types.AABB] = { "position", "size" },
	[Types.Plane] = { "normal", "d" },
	[Types.Projection] = { "x", "y", "z", "w" },
	[Types.Color] = { "r", "g", "b", "a" },
	[Types.Rect2] = { "position", "size" },
	[Types.Transform2D] = { "x", "y", "origin" },
}

local function same(got, expected): boolean
	local te = type(expected)
	if te == "number" then
		return type(got) == "number" and close(got, expected)
	elseif te == "vector" then
		return type(got) == "vector" and close(got.x, expected.x) and close(got.y, expected.y)
			and close(got.z, expected.z)
	elseif te == "table" then
		local mt = getmetatable(expected)
		if mt == nil then -- array
			if type(got) ~= "table" then
				return false
			end
			local list = if getmetatable(got) ~= nil and got.n ~= nil then got else nil
			for i, x in expected do
				local g = if list then list[i - 1] else got[i]
				if not same(g, x) then
					return false
				end
			end
			return true
		end
		if type(got) ~= "table" or getmetatable(got) ~= mt then
			return false
		end
		for _, name in FIELDS[mt] do
			if not same(got[name], expected[name]) then
				return false
			end
		end
		return true
	end
	return got == expected
end

local function show(x): string
	if type(x) == "string" then
		return string.format("%q", x)
	elseif type(x) == "vector" then
		return string.format("vector(%.9g, %.9g, %.9g)", x.x, x.y, x.z)
	elseif type(x) == "number" then
		return string.format("%.9g", x)
	end
	local ok, s = pcall(Variant.str1, x)
	return if ok then s else tostring(x)
end

---------------------------------------------------------------------------------------------
-- evaluation: what transpiled code does for a value of the case's static type
---------------------------------------------------------------------------------------------
local TABLES = {
	Basis = Types.Basis, Transform3D = Types.Transform3D, Quaternion = Types.Quaternion, AABB = Types.AABB,
	Plane = Types.Plane, Vector4 = Types.Vector4, Projection = Types.Projection,
}

local function static(group)
	if group == "Vector3" or group == "Vector3i" then
		return V3
	end
	return TABLES[group]
end

local function run(case, a)
	local g, k, n = case.g, case.k, case.n
	if k == "m" then
		local recv = a[1]
		if type(recv) == "vector" then
			return V3[n](table.unpack(a, 1, #case.a))
		end
		return recv[n](table.unpack(a, 1, #case.a))
	elseif k == "s" then
		return static(g)[n](table.unpack(a, 1, #case.a))
	elseif k == "c" then
		if g == "Vector3" then
			return V3.new(a[1])
		elseif g == "Vector3i" then
			return V3.newi(a[1])
		end
		return TABLES[g].new(table.unpack(a, 1, #case.a))
	elseif k == "op" then
		local x, y = a[1], a[2]
		if n == "+" then
			return x + y
		elseif n == "-" then
			return x - y
		elseif n == "*" then
			return x * y
		elseif n == "/" then
			return x / y
		elseif n == "==" then
			return x == y
		elseif n == "!=" then
			return x ~= y
		elseif n == "<" then
			return Variant.less(x, y)
		elseif n == ">=" then
			return not Variant.less(x, y)
		end
	elseif k == "neg" then
		return -a[1]
	elseif k == "not" then
		return not Variant.truthy(a[1])
	elseif k == "str" then
		if g == "float" then
			return Types.numstr(a[1], true) -- str() of a value typed float
		elseif g == "Vector3" then
			return V3.tostring(a[1])
		elseif g == "Vector3i" then
			return V3.tostringi(a[1])
		end
		return Variant.str1(a[1])
	elseif k == "vts" then
		return Variant.var_to_str(a[1])
	elseif k == "dkey" then
		return Dictionary.methods.has(Dictionary.fromPairs(1, { a[1], 1 }), a[2])
	end
	error("unknown case kind " .. k)
end

---------------------------------------------------------------------------------------------
local only = process.args[1]
local ref = R.load("tests/math/ref/math_ref.json")
local totals, groups = {}, {}
local failures = {} -- "group kind name" -> { count, first message }
local limited = 0
local seen = {} -- every "group kind name" run, one check each
for _, case in ref.cases do
	if only and case.g ~= only then
		continue
	end
	local key = case.g .. " " .. case.k
	local a = {}
	for i, e in case.a do
		a[i] = dec(e)
	end
	if limit(case, a) then
		limited += 1
		continue
	end
	local total = totals[case.g]
	if not total then
		total = { cases = 0, failed = 0 }
		totals[case.g] = total
		table.insert(groups, case.g)
	end
	total.cases += 1
	local expected = dec(case.r)
	local ok, got = pcall(run, case, a)
	local good = ok and same(got, expected)
	if not good then
		total.failed += 1
		local name = key .. " " .. case.n
		local f = failures[name]
		if not f then
			local args = {}
			for i, x in a do
				args[i] = show(x)
			end
			f = { count = 0, message = string.format("(%s) -> %s, Godot %s", table.concat(args, ", "),
				if ok then show(got) else "error: " .. tostring(got), show(expected)) }
			failures[name] = f
		end
		f.count += 1
	end
	seen[key .. " " .. case.n] = true
end

local names = {}
for name in failures do
	table.insert(names, name)
end
table.sort(names)
for _, name in names do
	print(string.format("MISMATCH %s x%d: %s", name, failures[name].count, failures[name].message))
end
local checks = {}
for name in seen do
	table.insert(checks, name)
end
table.sort(checks)
for _, name in checks do
	T.ok(failures[name] == nil, name)
end
for _, g in groups do
	print(string.format("%-12s %4d cases, %d failed", g, totals[g].cases, totals[g].failed))
end
print(string.format("tolerance %g relative (absolute below 1); %d cases skipped as documented limits", TOLERANCE, limited))
T.finish("math_ref_test")
