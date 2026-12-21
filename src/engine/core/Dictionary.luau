--!nonstrict
--!native
-- Godot Dictionary: insertion-ordered map with value semantics for == and support for
-- null values. Implemented as a proxy table: user keys never live in the proxy itself, so
-- `d[key]` / `d.key` always go through the metatable (data wins over method names).
--
-- Keys of a value type held in a table (Color, Rect2, Transform2D, Basis, Transform3D,
-- Quaternion, AABB, Plane, Projection, Vector4; registered in `Dictionary.valueTypes` by
-- Variant) are compared by value: each is replaced by one canonical instance per value
-- before it is used as a raw key.

local Dictionary = {}
Dictionary.__type = "Dictionary"

local Variant -- injected

local KEYS = table.freeze({}) -- ordered list of keys (1-based Lua list)
local VALS = table.freeze({}) -- key -> value (NIL sentinel for null)
local NIL = table.freeze({})

local methods = {}
Dictionary.methods = methods

local valueTypes = {} -- metatable -> true
Dictionary.valueTypes = valueTypes
local interned = setmetatable({}, { __mode = "v" }) -- value text -> canonical instance

-- -0 and 0 are one key, as are all NaNs (Godot's float hashing does the same).
local function numText(n: number): string
	if n == 0 then
		return "0"
	elseif n ~= n then
		return "nan"
	end
	return string.format("%.17g", n)
end

local function valueText(x): string
	local t = type(x)
	if t == "number" then
		return numText(x)
	elseif t == "vector" then
		return "(" .. numText(x.x) .. "," .. numText(x.y) .. "," .. numText(x.z) .. ")"
	elseif t == "table" then
		local names = {}
		for name in next, x do
			table.insert(names, name)
		end
		table.sort(names)
		local parts = table.create(#names)
		for i, name in names do
			parts[i] = name .. "=" .. valueText(rawget(x, name))
		end
		local mt = getmetatable(x)
		return (mt and tostring(rawget(mt, "__type")) or "") .. "{" .. table.concat(parts, ",") .. "}"
	end
	return tostring(x)
end

local function canon(k)
	if type(k) ~= "table" or not valueTypes[getmetatable(k)] then
		return k
	end
	local text = valueText(k)
	local c = interned[text]
	if c == nil then
		interned[text] = k
		return k
	end
	return c
end
Dictionary.canon = canon

local function new()
	local t = {}
	t[KEYS] = {}
	t[VALS] = {}
	return setmetatable(t, Dictionary)
end

function Dictionary.new()
	return new()
end

-- Build from a flat list {k1, v1, k2, v2, ...} with `n` pairs.
function Dictionary.fromPairs(n: number, flat)
	local keys = table.create(n)
	local vals = {}
	local count = 0
	for i = 1, n do
		local k, v = canon(flat[i * 2 - 1]), flat[i * 2]
		if v == nil then
			v = NIL
		end
		if vals[k] == nil then
			count += 1
			keys[count] = k
		end
		vals[k] = v
	end
	local t = {}
	t[KEYS] = keys
	t[VALS] = vals
	return setmetatable(t, Dictionary)
end

function Dictionary.is(x): boolean
	return getmetatable(x) == Dictionary
end

Dictionary.__index = function(t, k)
	k = canon(k)
	local v = rawget(t, VALS)[k]
	if v ~= nil then
		if v == NIL then
			return nil
		end
		return v
	end
	return methods[k]
end

Dictionary.__newindex = function(t, k, v)
	k = canon(k)
	local vals = rawget(t, VALS)
	if vals[k] == nil then
		table.insert(rawget(t, KEYS), k)
	end
	if v == nil then
		v = NIL
	end
	vals[k] = v
end

-- `for _, key in dict do`
Dictionary.__iter = function(t)
	local keys = rawget(t, KEYS)
	local i = 0
	return function()
		i += 1
		local k = keys[i]
		if k ~= nil then
			return i, k
		end
		return nil
	end
end

Dictionary.__len = function(t)
	return #rawget(t, KEYS)
end

Dictionary.__eq = function(a, b)
	local ak, bk = rawget(a, KEYS), rawget(b, KEYS)
	if #ak ~= #bk then
		return false
	end
	local av, bv = rawget(a, VALS), rawget(b, VALS)
	for _, k in ak do
		local x, y = av[k], bv[k]
		if y == nil then
			return false
		end
		if x ~= y and not Variant.equals(x, y) then
			return false
		end
	end
	return true
end

Dictionary.__tostring = function(t)
	local keys, vals = rawget(t, KEYS), rawget(t, VALS)
	local parts = table.create(#keys)
	for i, k in keys do
		local v = vals[k]
		if v == NIL then
			v = nil
		end
		parts[i] = Variant.repr(k) .. ": " .. Variant.repr(v)
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end

-- Raw accessors for engine code (avoid metamethod overhead).
function Dictionary.rawget(t, k)
	k = canon(k)
	local v = rawget(t, VALS)[k]
	if v == NIL then
		return nil
	end
	return v
end

function Dictionary.rawkeys(t)
	return rawget(t, KEYS)
end

function methods.size(t): number
	return #rawget(t, KEYS)
end

function methods.is_empty(t): boolean
	return #rawget(t, KEYS) == 0
end

function methods.has(t, k): boolean
	return rawget(t, VALS)[canon(k)] ~= nil
end

function methods.has_all(t, keysArr): boolean
	local vals = rawget(t, VALS)
	for _, k in keysArr do
		if vals[canon(k)] == nil then
			return false
		end
	end
	return true
end

function methods.keys(t)
	return Variant.Array.from(rawget(t, KEYS))
end

function methods.values(t)
	local keys, vals = rawget(t, KEYS), rawget(t, VALS)
	local n = #keys
	local out = table.create(n)
	for i = 1, n do
		local v = vals[keys[i]]
		if v == NIL then
			v = nil
		end
		out[i - 1] = v
	end
	out.n = n
	return Variant.Array.wrap(out)
end

function methods.get(t, k, default)
	k = canon(k)
	local v = rawget(t, VALS)[k]
	if v == nil then
		return default
	end
	if v == NIL then
		return nil
	end
	return v
end

function methods.get_or_add(t, k, default)
	k = canon(k)
	local vals = rawget(t, VALS)
	local v = vals[k]
	if v == nil then
		t[k] = default
		return default
	end
	if v == NIL then
		return nil
	end
	return v
end

function methods.set(t, k, v)
	t[k] = v
	return true
end

function methods.erase(t, k): boolean
	k = canon(k)
	local vals = rawget(t, VALS)
	if vals[k] == nil then
		return false
	end
	vals[k] = nil
	local keys = rawget(t, KEYS)
	local i = table.find(keys, k)
	if i then
		table.remove(keys, i)
	end
	return true
end

function methods.clear(t)
	table.clear(rawget(t, KEYS))
	table.clear(rawget(t, VALS))
end

function methods.duplicate(t, deep: boolean?)
	local out = new()
	local okeys, ovals = rawget(out, KEYS), rawget(out, VALS)
	local vals = rawget(t, VALS)
	for i, k in rawget(t, KEYS) do
		okeys[i] = k
		local v = vals[k]
		if deep and v ~= NIL then
			v = Variant.duplicate(v, true)
		end
		ovals[k] = v
	end
	return out
end

function methods.merge(t, other, overwrite: boolean?)
	local vals = rawget(t, VALS)
	local ovals = rawget(other, VALS)
	for _, k in rawget(other, KEYS) do
		if overwrite or vals[k] == nil then
			local v = ovals[k]
			if vals[k] == nil then
				table.insert(rawget(t, KEYS), k)
			end
			vals[k] = v
		end
	end
end

function methods.merged(t, other, overwrite: boolean?)
	local out = methods.duplicate(t)
	methods.merge(out, other, overwrite)
	return out
end

function methods.find_key(t, value)
	local vals = rawget(t, VALS)
	for _, k in rawget(t, KEYS) do
		local v = vals[k]
		if v == NIL then
			v = nil
		end
		if v == value or Variant.equals(v, value) then
			return k
		end
	end
	return nil
end

function methods.hash(t): number
	local h = 5381
	local vals = rawget(t, VALS)
	for _, k in rawget(t, KEYS) do
		local v = vals[k]
		if v == NIL then
			v = nil
		end
		h = (h * 33 + Variant.hash(k)) % 4294967296
		h = (h * 33 + Variant.hash(v)) % 4294967296
	end
	return h
end

function methods.is_read_only(): boolean
	return false
end

function methods.make_read_only() end

function methods.sort(t)
	table.sort(rawget(t, KEYS), Variant.less)
end

function Dictionary._inject(v)
	Variant = v
end

return Dictionary
