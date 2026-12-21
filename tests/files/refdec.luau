--!nonstrict
-- Decoder for the typed reference data written by the enc.gd of the reference drivers (Godot 4.5.1):
-- strings are hex encoded UTF-8, floats hex encoded IEEE doubles (little endian).

local serde = require("@lune/serde")
local fs = require("@lune/fs")

local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Types = require("../../src/engine/core/Types")

local R = {}

function R.load(path: string)
	return serde.decode("json", fs.readFile(path))
end

function R.h(hex: string): string
	return (string.gsub(hex, "%x%x", function(c)
		return string.char(tonumber(c, 16))
	end))
end

function R.f(hex: string): number
	return buffer.readf64(buffer.fromstring(R.h(hex)), 0)
end

-- Decode a typed value. `info` (optional table) collects flags:
--   info.intFloat  an integral float occurs (Godot prints "1.0", this runtime "1")
--   info.packed    a packed array occurs
--   info.other     an unsupported type occurs
--   info.vec       a vector type occurs
--   info.bigInt    an int beyond 2^53 (not representable)
function R.dec(e, info)
	info = info or {}
	local t, v = e.t, e.v
	if t == "nil" then
		return nil
	elseif t == "bool" then
		return v
	elseif t == "int" then
		local x = tonumber(v)
		if math.abs(x) >= 2 ^ 53 then
			info.bigInt = true
		end
		return x
	elseif t == "float" then
		local x = R.f(v)
		if x == math.floor(x) or x ~= x then
			info.intFloat = true
		end
		return x
	elseif t == "str" or t == "sname" or t == "npath" then
		return R.h(v)
	elseif t == "v2" then
		info.vec = true
		return vector.create(R.f(v[1]), R.f(v[2]), 0)
	elseif t == "v2i" then
		info.vec = true
		return vector.create(v[1], v[2], 0)
	elseif t == "v3" then
		info.vec = true
		return vector.create(R.f(v[1]), R.f(v[2]), R.f(v[3]))
	elseif t == "color" then
		return Types.Color.raw(R.f(v[1]), R.f(v[2]), R.f(v[3]), R.f(v[4]))
	elseif t == "rect2" then
		return Types.Rect2.raw(vector.create(R.f(v[1]), R.f(v[2]), 0), vector.create(R.f(v[3]), R.f(v[4]), 0))
	elseif t == "xform" then
		return Types.Transform2D.raw(
			vector.create(R.f(v[1]), R.f(v[2]), 0),
			vector.create(R.f(v[3]), R.f(v[4]), 0),
			vector.create(R.f(v[5]), R.f(v[6]), 0)
		)
	elseif t == "array" or t == "packed" then
		if t == "packed" then
			info.packed = true
		end
		local list = {}
		for i, x in v do
			list[i] = R.dec(x, info)
		end
		return Array.from(list, #v)
	elseif t == "dict" then
		local flat = {}
		for i, kv in v do
			flat[i * 2 - 1] = R.dec(kv[1], info)
			flat[i * 2] = R.dec(kv[2], info)
		end
		return Dictionary.fromPairs(#v, flat)
	end
	info.other = true
	return nil
end

-- Deep, ordered equality (dictionary keys in insertion order; NaN == NaN; 0 ~= -0 only for
-- plain numbers when `strictZero`).
function R.same(a, b, strictZero: boolean?): boolean
	local ta, tb = type(a), type(b)
	if ta ~= tb then
		return false
	end
	if ta == "number" then
		if a ~= a then
			return b ~= b
		end
		if strictZero and a == 0 and b == 0 then
			return 1 / a == 1 / b
		end
		return a == b
	elseif ta == "vector" then
		return a == b
	elseif ta == "table" then
		local ma, mb = getmetatable(a), getmetatable(b)
		if ma ~= mb then
			return false
		end
		if ma == Array then
			if rawget(a, "n") ~= rawget(b, "n") then
				return false
			end
			for i = 0, rawget(a, "n") - 1 do
				if not R.same(rawget(a, i), rawget(b, i), strictZero) then
					return false
				end
			end
			return true
		elseif ma == Dictionary then
			local ka, kb = Dictionary.rawkeys(a), Dictionary.rawkeys(b)
			if #ka ~= #kb then
				return false
			end
			for i = 1, #ka do
				if not R.same(ka[i], kb[i], strictZero) then
					return false
				end
				if not R.same(Dictionary.rawget(a, ka[i]), Dictionary.rawget(b, kb[i]), strictZero) then
					return false
				end
			end
			return true
		end
		for k, v in a do
			if not R.same(v, b[k], strictZero) then
				return false
			end
		end
		for k in b do
			if a[k] == nil then
				return false
			end
		end
		return true
	end
	return a == b
end

return R
