--!nonstrict
--!native
-- Dynamic-typing helpers the transpiler emits calls to (truthiness, str(), `%` formatting,
-- polymorphic `+`, `in`, iteration, component assignment on value types, ...).

local Class = require("./Class")
local Types = require("./Types")
local Array = require("./Array")
local ByteArray = require("./ByteArray")
local Dictionary = require("./Dictionary")
local Signal = require("./Signal")
local Random = require("./Random")

local Callable = Signal.Callable
local V2, Color, Rect2, Transform2D = Types.V2, Types.Color, Types.Rect2, Types.Transform2D
local V3 = Types.V3
local Types3D = Types.Types3D
local Basis, Transform3D, Quaternion, AABB = Types.Basis, Types.Transform3D, Types.Quaternion, Types.AABB
local Plane, Projection, Vector4 = Types.Plane, Types.Projection, Types.Vector4
local VALUE3D = Types3D.metatables
local DEFAULT3D = Types3D.defaults
for mt in VALUE3D do
	Dictionary.valueTypes[mt] = true
end
Dictionary.valueTypes[Color] = true
Dictionary.valueTypes[Rect2] = true
Dictionary.valueTypes[Transform2D] = true
Dictionary.valueTypes[Array] = true
Dictionary.valueTypes[ByteArray] = true
Dictionary.valueTypes[Dictionary] = true
local INDEXED, COMPONENT -- below, with Variant.seti
local numstr = Types.numstr

local Variant = {}
Variant.Array = Array
Variant.ByteArray = ByteArray
Variant.Dictionary = Dictionary

local floor = math.floor

---------------------------------------------------------------------------------------------
-- Truthiness (GDScript: 0, 0.0, "", empty containers, zero vectors, null and freed objects
-- are all falsy).
---------------------------------------------------------------------------------------------
local ZERO = V2.ZERO

local function truthy(x): boolean
	if x == nil or x == false then
		return false
	elseif x == true then
		return true
	end
	local t = type(x)
	if t == "number" then
		return x ~= 0
	elseif t == "string" then
		return x ~= ""
	elseif t == "table" then
		local mt = getmetatable(x)
		if mt == Array or mt == ByteArray then
			return rawget(x, "n") > 0
		elseif mt == Dictionary then
			return #x > 0
		elseif mt == Rect2 then
			return x.position ~= ZERO or x.size ~= ZERO
		elseif mt == Color then
			-- false only for the default Color(), which is opaque black
			return x.r ~= 0 or x.g ~= 0 or x.b ~= 0 or x.a ~= 1
		elseif mt == Transform2D then
			return x ~= Transform2D.IDENTITY
		elseif mt == Callable then
			return not Callable.is_null(x)
		elseif mt == Signal then
			return x.owner ~= nil and x.name ~= ""
		elseif VALUE3D[mt] then
			return x ~= DEFAULT3D[mt]
		end
		return rawget(x, "_freed") ~= true
	elseif t == "vector" then
		return x ~= ZERO
	end
	return true
end
Variant.truthy = truthy

function Variant.equals(a, b): boolean
	return a == b
end

local TYPE_ORDER = { ["nil"] = 0, boolean = 1, number = 2, string = 3, vector = 4, table = 5, ["function"] = 6 }

local function less(a, b): boolean
	local ta, tb = type(a), type(b)
	if ta ~= tb then
		if ta == "boolean" and tb == "number" then
			return (a and 1 or 0) < b
		elseif ta == "number" and tb == "boolean" then
			return a < (b and 1 or 0)
		end
		return (TYPE_ORDER[ta] or 9) < (TYPE_ORDER[tb] or 9)
	end
	if ta == "number" or ta == "string" then
		return a < b
	elseif ta == "vector" then
		if a.x == b.x then
			if a.y == b.y then
				return a.z < b.z
			end
			return a.y < b.y
		end
		return a.x < b.x
	elseif ta == "boolean" then
		return (not a) and b
	elseif ta == "table" then
		local mt = getmetatable(a)
		if mt == ByteArray or getmetatable(b) == ByteArray then
			a, b = ByteArray.plain(a), ByteArray.plain(b)
			mt = getmetatable(a)
		end
		if mt == Array and getmetatable(b) == Array then
			local n = math.min(a.n, b.n)
			for i = 0, n - 1 do
				local x, y = rawget(a, i), rawget(b, i)
				if less(x, y) then
					return true
				elseif less(y, x) then
					return false
				end
			end
			return a.n < b.n
		end
		local ia, ib = rawget(a, "_id"), rawget(b, "_id")
		if ia and ib then
			return ia < ib
		end
	end
	return false
end
Variant.less = less

---------------------------------------------------------------------------------------------
-- String conversion
---------------------------------------------------------------------------------------------
local str

local C_ESCAPES = {
	["\\"] = "\\\\", ["\a"] = "\\a", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r",
	["\t"] = "\\t", ["\v"] = "\\v", ["'"] = "\\'", ['"'] = '\\"',
}

-- (String::c_escape)
function Variant.escape(s: string): string
	return (string.gsub(s, "[\\\a\b\f\n\r\t\v'\"]", C_ESCAPES))
end

-- A value inside an array or a dictionary.
local function repr(x): string
	if type(x) == "string" then
		return '"' .. Variant.escape(x) .. '"'
	end
	return str(x)
end
Variant.repr = repr

function str(x): string
	local t = type(x)
	if t == "string" then
		return x
	elseif t == "number" then
		return numstr(x)
	elseif t == "nil" then
		return "<null>"
	elseif t == "boolean" then
		return x and "true" or "false"
	elseif t == "vector" then
		-- a Vector3 whose z is 0 prints as a Vector2: what the transpiler cannot tell apart
		if x.z ~= 0 then
			return V3.tostring(x)
		end
		return V2.tostring(x)
	elseif t == "function" then
		return "<lambda>"
	end
	return tostring(x)
end
Variant.str1 = str

---------------------------------------------------------------------------------------------
-- var_to_str: Godot's VariantWriter text
---------------------------------------------------------------------------------------------
-- A float is written with the fewest significant digits that read back to the same value
-- (float32 for vector, color and 3D components), in fixed notation when its decimal exponent
-- is from FIXED_MIN_EXP to FIXED_MAX_EXP and in scientific notation otherwise.
local FIXED_MIN_EXP = -3
local FIXED_MAX_EXP = 15
local MAX_DIGITS = 17

local function toSingle(x: number): number
	return vector.create(x, 0, 0).x
end

-- `pointZero`: whole numbers in fixed notation end in ".0" (a float on its own; components
-- are written without it).
local function shortest(x: number, single: boolean, pointZero: boolean): string
	if x ~= x then
		return "nan"
	elseif x == math.huge then
		return "inf"
	elseif x == -math.huge then
		return "inf_neg"
	elseif x == 0 then
		return pointZero and "0.0" or "0"
	end
	local sign = ""
	if x < 0 then
		sign = "-"
		x = -x
	end
	local mantissa, exponent
	for p = 1, MAX_DIGITS do
		local s = string.format("%." .. (p - 1) .. "e", x)
		local y = tonumber(s)
		if single then
			y = toSingle(y)
		end
		if y == x or p == MAX_DIGITS then
			mantissa, exponent = string.match(s, "^([%d%.]+)e([-+]%d+)$")
			break
		end
	end
	local digits = string.gsub(string.gsub(mantissa, "%.", ""), "0+$", "")
	if digits == "" then
		digits = "0"
	end
	local len = #digits
	local n = tonumber(exponent) + 1 -- digits before the decimal point
	local out
	if n >= len and n <= FIXED_MAX_EXP then
		out = digits .. string.rep("0", n - len) .. (pointZero and ".0" or "")
	elseif n > 0 and n <= FIXED_MAX_EXP then
		out = string.sub(digits, 1, n) .. "." .. string.sub(digits, n + 1)
	elseif n > FIXED_MIN_EXP - 1 and n <= 0 then
		out = "0." .. string.rep("0", -n) .. digits
	else
		local e = n - 1
		out = string.sub(digits, 1, 1)
		if len > 1 then
			out ..= "." .. string.sub(digits, 2)
		end
		out ..= "e" .. (e < 0 and "-" or "+") .. string.format("%02d", math.abs(e))
	end
	return sign .. out
end

local function comps(...): string
	local parts = {}
	for i = 1, select("#", ...) do
		parts[i] = shortest(toSingle((select(i, ...))), true, false)
	end
	return table.concat(parts, ", ")
end

local function rowsText(m): string
	return comps(m.x.x, m.y.x, m.z.x, m.x.y, m.y.y, m.z.y, m.x.z, m.y.z, m.z.z)
end

local writeValue
function writeValue(x): string
	local t = type(x)
	if t == "nil" then
		return "null"
	elseif t == "boolean" then
		return x and "true" or "false"
	elseif t == "number" then
		if x == math.floor(x) and math.abs(x) < 2 ^ 53 then
			return string.format("%d", x)
		end
		return shortest(x, false, true)
	elseif t == "string" then
		return '"' .. string.gsub(string.gsub(x, "\\", "\\\\"), '"', '\\"') .. '"'
	elseif t == "vector" then
		if x.z ~= 0 then
			return "Vector3(" .. comps(x.x, x.y, x.z) .. ")"
		end
		return "Vector2(" .. comps(x.x, x.y) .. ")"
	elseif t == "table" then
		local mt = getmetatable(x)
		if mt == Array then
			local parts = table.create(x.n)
			for i = 0, x.n - 1 do
				parts[i + 1] = writeValue(x[i])
			end
			return "[" .. table.concat(parts, ", ") .. "]"
		elseif mt == ByteArray then
			return writeValue(ByteArray.plain(x))
		elseif mt == Dictionary then
			local keys = Dictionary.rawkeys(x)
			if #keys == 0 then
				return "{}"
			end
			local parts = table.create(#keys)
			for i, k in keys do
				parts[i] = writeValue(k) .. ": " .. writeValue(Dictionary.rawget(x, k))
			end
			return "{\n" .. table.concat(parts, ",\n") .. "\n}"
		elseif mt == Color then
			return "Color(" .. comps(x.r, x.g, x.b, x.a) .. ")"
		elseif mt == Rect2 then
			return "Rect2(" .. comps(x.position.x, x.position.y, x.size.x, x.size.y) .. ")"
		elseif mt == Transform2D then
			return "Transform2D(" .. comps(x.x.x, x.x.y, x.y.x, x.y.y, x.origin.x, x.origin.y) .. ")"
		elseif mt == Vector4 then
			return "Vector4(" .. comps(x.x, x.y, x.z, x.w) .. ")"
		elseif mt == Quaternion then
			return "Quaternion(" .. comps(x.x, x.y, x.z, x.w) .. ")"
		elseif mt == Plane then
			return "Plane(" .. comps(x.normal.x, x.normal.y, x.normal.z, x.d) .. ")"
		elseif mt == AABB then
			local p, sz = x.position, x.size
			return "AABB(" .. comps(p.x, p.y, p.z, sz.x, sz.y, sz.z) .. ")"
		elseif mt == Basis then
			return "Basis(" .. rowsText(x) .. ")"
		elseif mt == Transform3D then
			local o = x.origin
			return "Transform3D(" .. rowsText(x.basis) .. ", " .. comps(o.x, o.y, o.z) .. ")"
		elseif mt == Projection then
			local parts = {}
			for i, c in { x.x, x.y, x.z, x.w } do
				parts[i] = comps(c.x, c.y, c.z, c.w)
			end
			return "Projection(" .. table.concat(parts, ", ") .. ")"
		end
	end
	return repr(x)
end
Variant.var_to_str = writeValue

-- str(a, b, c): concatenation of all arguments
function Variant.str(...): string
	local n = select("#", ...)
	if n == 1 then
		return str((...))
	end
	local parts = table.create(n)
	for i = 1, n do
		parts[i] = str((select(i, ...)))
	end
	return table.concat(parts)
end

-- str() for a value statically known to be a float: always shows a decimal point.
function Variant.strf(x: number): string
	return numstr(x, true)
end

---------------------------------------------------------------------------------------------
-- `format % args`
---------------------------------------------------------------------------------------------
local function pad(s: string, width: number?, left: boolean, zero: boolean): string
	if not width or #s >= width then
		return s
	end
	if left then
		return s .. string.rep(" ", width - #s)
	end
	if zero then
		local sign = ""
		local c = string.sub(s, 1, 1)
		if c == "-" or c == "+" then
			sign = c
			s = string.sub(s, 2)
			width -= 1
		end
		return sign .. string.rep("0", width - #s) .. s
	end
	return string.rep(" ", width - #s) .. s
end

local function fmt(format: string, args): string
	local list
	local n
	if getmetatable(args) == Array then
		list = Array.to_list(args)
		n = args.n
	else
		list = { args }
		n = 1
	end
	local argi = 0
	local function nextArg()
		argi += 1
		if argi > n then
			error("not enough arguments for format string", 3)
		end
		return list[argi]
	end
	local out = {}
	local i = 1
	local len = #format
	while i <= len do
		local c = string.sub(format, i, i)
		if c ~= "%" then
			local j = string.find(format, "%", i, true) or (len + 1)
			table.insert(out, string.sub(format, i, j - 1))
			i = j
		else
			i += 1
			local plus, left, zero = false, false, false
			local width, precision = nil, nil
			-- flags
			while true do
				c = string.sub(format, i, i)
				if c == "+" then
					plus = true
				elseif c == "-" then
					left = true
				elseif c == "0" and width == nil then
					zero = true
				else
					break
				end
				i += 1
			end
			-- width
			if c == "*" then
				width = nextArg()
				i += 1
			else
				local j = i
				while string.find(string.sub(format, j, j), "%d") do
					j += 1
				end
				if j > i then
					width = tonumber(string.sub(format, i, j - 1))
					i = j
				end
			end
			c = string.sub(format, i, i)
			if c == "." then
				i += 1
				c = string.sub(format, i, i)
				if c == "*" then
					precision = nextArg()
					i += 1
				else
					local j = i
					while string.find(string.sub(format, j, j), "%d") do
						j += 1
					end
					precision = tonumber(string.sub(format, i, j - 1)) or 0
					i = j
				end
				c = string.sub(format, i, i)
			end
			i += 1
			if c == "%" then
				table.insert(out, "%")
			elseif c == "s" then
				table.insert(out, pad(str(nextArg()), width, left, false))
			elseif c == "d" then
				local v = nextArg()
				if type(v) == "boolean" then
					v = v and 1 or 0
				end
				v = Types.trunc(v)
				local s = string.format("%d", v)
				if plus and v >= 0 then
					s = "+" .. s
				end
				table.insert(out, pad(s, width, left, zero))
			elseif c == "f" then
				local v = nextArg()
				local s = string.format("%." .. tostring(precision or 6) .. "f", v)
				if plus and v >= 0 then
					s = "+" .. s
				end
				table.insert(out, pad(s, width, left, zero))
			elseif c == "x" or c == "X" or c == "o" then
				local v = floor(nextArg())
				table.insert(out, pad(string.format("%" .. c, v), width, left, zero))
			elseif c == "c" then
				local v = nextArg()
				if type(v) == "number" then
					v = utf8.char(v)
				end
				table.insert(out, pad(v, width, left, false))
			elseif c == "v" then
				table.insert(out, pad(str(nextArg()), width, left, false))
			else
				error("unsupported format character '" .. tostring(c) .. "'", 2)
			end
		end
	end
	return table.concat(out)
end
Variant.fmt = fmt

---------------------------------------------------------------------------------------------
-- Polymorphic operators
---------------------------------------------------------------------------------------------
function Variant.add(a, b)
	if type(a) == "string" then
		if type(b) == "string" then
			return a .. b
		end
		return a .. str(b)
	elseif type(b) == "string" then
		return str(a) .. b
	end
	return a + b
end

local fmod = math.fmod
function Variant.mod(a, b)
	if type(a) == "string" then
		return fmt(a, b)
	end
	return fmod(a, b)
end

-- `needle in haystack`
function Variant.contains(needle, haystack): boolean
	local t = type(haystack)
	if t == "table" then
		local mt = getmetatable(haystack)
		if mt == Array then
			return Array.has(haystack, needle)
		elseif mt == ByteArray then
			return ByteArray.has(haystack, needle)
		elseif mt == Dictionary then
			return Dictionary.methods.has(haystack, needle)
		end
		-- Object: property / member lookup
		local members = haystack.__members
		if members and members[needle] then
			return true
		end
		local getters = haystack.__getters
		if getters and getters[needle] ~= nil then
			return true
		end
		local setters = haystack.__setters
		if setters and setters[needle] ~= nil then
			return true
		end
		if type(needle) == "string" and string.byte(needle) ~= 95 then
			local v = haystack[needle]
			if v ~= nil and type(v) ~= "function" then
				return true
			end
		end
		return false
	elseif t == "string" then
		if needle == "" then
			return false
		end
		return string.find(haystack, needle, 1, true) ~= nil
	elseif t == "nil" then
		return false
	end
	error("'in' is not supported on " .. t, 2)
end

-- Iterator source for `for x in <expr>` when the type is not statically known.
function Variant.iter(x)
	local t = type(x)
	if t == "table" then
		return x -- Array / Dictionary define __iter
	elseif t == "number" then
		local i = -1
		return function()
			i += 1
			if i < x then
				return i, i
			end
			return nil
		end
	elseif t == "string" then
		local i = 0
		local codes = {}
		for _, cp in utf8.codes(x) do
			table.insert(codes, utf8.char(cp))
		end
		return function()
			i += 1
			local c = codes[i]
			if c then
				return i, c
			end
			return nil
		end
	elseif t == "vector" then
		local i = 0
		return function()
			i += 1
			if i == 1 then
				return 1, x.x
			elseif i == 2 then
				return 2, x.y
			end
			return nil
		end
	end
	error("cannot iterate over " .. t, 2)
end

-- range() as an Array (used when not directly in a for statement, or with a dynamic step)
function Variant.range(a, b, c)
	local start, stop, step = 0, a, 1
	if b ~= nil then
		start, stop = a, b
	end
	if c ~= nil then
		step = c
	end
	local out = {}
	local n = 0
	if step > 0 then
		local i = start
		while i < stop do
			out[n] = i
			n += 1
			i += step
		end
	elseif step < 0 then
		local i = start
		while i > stop do
			out[n] = i
			n += 1
			i += step
		end
	end
	out.n = n
	return Array.wrap(out)
end

---------------------------------------------------------------------------------------------
-- Value-type component access
---------------------------------------------------------------------------------------------
local vcreate = vector.create

-- `base.field = value` where base may be an immutable value type: returns the new base.
function Variant.setf(base, field, value)
	local t = type(base)
	if t == "vector" then
		if field == "x" then
			return vcreate(value, base.y, base.z)
		elseif field == "y" then
			return vcreate(base.x, value, base.z)
		elseif field == "z" then
			return vcreate(base.x, base.y, value)
		end
		error("Vector has no component " .. tostring(field), 2)
	elseif t == "table" then
		local mt = getmetatable(base)
		if mt == Color or mt == Rect2 or mt == Transform2D or VALUE3D[mt] then
			return mt.with(base, field, value)
		end
		Variant.setp(base, field, value)
		return base
	end
	error("cannot set '" .. tostring(field) .. "' on " .. t, 2)
end

-- `value[i]` of the 3D table types: Basis columns, Vector4 / Quaternion components,
-- Projection columns
INDEXED = { [Basis] = true, [Vector4] = true, [Quaternion] = true, [Projection] = true }
COMPONENT = { [0] = "x", [1] = "y", [2] = "z", [3] = "w" }

-- `base[index] = value` where base may be a vector or an indexed 3D type: returns the new base.
-- An object takes the value as `set` does, through the property's setter.
function Variant.seti(base, index, value)
	if type(base) == "vector" then
		if index == 0 then
			return vcreate(value, base.y, base.z)
		elseif index == 1 then
			return vcreate(base.x, value, base.z)
		end
		return vcreate(base.x, base.y, value)
	end
	local mt = getmetatable(base)
	if INDEXED[mt] then
		return mt.with(base, COMPONENT[index], value)
	end
	if mt ~= Dictionary and mt ~= Array and type(index) == "string" and base.__setters then
		base:set(index, value)
	else
		base[index] = value
	end
	return base
end

-- Read of a possibly-virtual component (Color.r8 / h / s / v).
function Variant.getf(base, field)
	if getmetatable(base) == Color then
		local v = rawget(base, field)
		if v ~= nil then
			return v
		end
		return Color.component(base, field)
	end
	return Variant.getp(base, field)
end

-- Generic indexed read for receivers that might be strings, vectors or objects (read as `get`
-- does, through the property's getter).
function Variant.idx(base, index)
	local t = type(base)
	if t == "string" then
		local len = utf8.len(base) or 0
		if index < 0 then
			index = len + index
		end
		if index < 0 or index >= len then
			return ""
		end
		local a = utf8.offset(base, index + 1)
		local b = utf8.offset(base, index + 2)
		if not a then
			return ""
		end
		return string.sub(base, a, b and (b - 1) or #base)
	elseif t == "vector" then
		if index == 0 or index == -2 then
			return base.x
		elseif index == 1 or index == -1 then
			return base.y
		elseif index == 2 then
			return base.z
		end
		return base.x
	elseif t == "table" then
		local mt = getmetatable(base)
		if mt == Dictionary or mt == Array or mt == ByteArray then
			return base[index]
		elseif INDEXED[mt] then
			return base[COMPONENT[index]]
		elseif type(index) == "string" and base.__getters then
			return base:get(index)
		end
	end
	return base[index]
end

---------------------------------------------------------------------------------------------
-- Property access with setters / virtual getters
---------------------------------------------------------------------------------------------
function Variant.setp(obj, name, value)
	local setters = obj.__setters
	if setters then
		local f = setters[name]
		if f then
			f(obj, value)
			return
		end
	end
	obj[name] = value
end

function Variant.getp(obj, name)
	local t = type(obj)
	if t == "table" then
		local getters = obj.__getters
		if getters then
			local f = getters[name]
			if f then
				return f(obj)
			end
		end
		return obj[name]
	elseif t == "vector" then
		return obj[name]
	elseif t == "nil" then
		error("attempt to read property '" .. tostring(name) .. "' on a null value", 2)
	end
	error("cannot read property '" .. tostring(name) .. "' on " .. t, 2)
end

-- Member read that lazily creates declared signals (native signals are not instantiated
-- until first used).
function Variant.sig(obj, name)
	local v = obj[name]
	if v ~= nil then
		return v
	end
	local signals = obj.__signals
	if signals and signals[name] then
		v = Signal.new(obj, name)
		rawset(obj, name, v)
		return v
	end
	return nil
end

---------------------------------------------------------------------------------------------
-- Callables
---------------------------------------------------------------------------------------------
-- Bound method reference (`obj.method` used as a value). The transpiler also writes this for a
-- receiver of unknown type when some class has a method of the name: of a Dictionary it is the
-- entry of that name, as in Godot (which never gives a Dictionary's own methods this way), and
-- of an AABB or another value its member (`box.end`).
function Variant.callable(obj, method)
	local meta = getmetatable(obj)
	if meta == Dictionary then
		return obj[method]
	elseif Dictionary.valueTypes[meta] and meta ~= Array then
		return Variant.getp(obj, method)
	end
	return Callable.new(obj, method)
end

-- `obj.name` for a receiver of unknown type when the name is a variable of one script and a
-- method of another: what the object holds under it, or else the method, bound.
function Variant.member(obj, name)
	local held = Variant.getp(obj, name)
	if type(held) ~= "function" or rawget(obj, name) ~= nil then
		return held -- (a lambda in a variable is the object's own)
	end
	return Callable.new(obj, name)
end

Variant.call = Callable.invoke

---------------------------------------------------------------------------------------------
-- Types
---------------------------------------------------------------------------------------------
Variant.TYPE_NIL = 0
Variant.TYPE_BOOL = 1
Variant.TYPE_INT = 2
Variant.TYPE_FLOAT = 3
Variant.TYPE_STRING = 4
Variant.TYPE_VECTOR2 = 5
Variant.TYPE_VECTOR2I = 6
Variant.TYPE_RECT2 = 7
Variant.TYPE_RECT2I = 8
Variant.TYPE_VECTOR3 = 9
Variant.TYPE_VECTOR3I = 10
Variant.TYPE_TRANSFORM2D = 11
Variant.TYPE_COLOR = 20
Variant.TYPE_STRING_NAME = 21
Variant.TYPE_NODE_PATH = 22
Variant.TYPE_RID = 23
Variant.TYPE_OBJECT = 24
Variant.TYPE_CALLABLE = 25
Variant.TYPE_SIGNAL = 26
Variant.TYPE_DICTIONARY = 27
Variant.TYPE_ARRAY = 28
Variant.TYPE_PACKED_BYTE_ARRAY = 29
Variant.TYPE_PACKED_INT32_ARRAY = 30
Variant.TYPE_PACKED_INT64_ARRAY = 31
Variant.TYPE_PACKED_FLOAT32_ARRAY = 32
Variant.TYPE_PACKED_FLOAT64_ARRAY = 33
Variant.TYPE_PACKED_STRING_ARRAY = 34
Variant.TYPE_PACKED_VECTOR2_ARRAY = 35
Variant.TYPE_MAX = 39

function Variant.typeof(x): number
	local t = type(x)
	if t == "nil" then
		return 0
	elseif t == "boolean" then
		return 1
	elseif t == "number" then
		-- ints and floats are indistinguishable at runtime; integral values report as int
		if x == floor(x) and x == x and math.abs(x) ~= math.huge then
			return 2
		end
		return 3
	elseif t == "string" then
		return 4
	elseif t == "vector" then
		return if x.z ~= 0 then 9 else 5
	elseif t == "function" then
		return 25
	elseif t == "table" then
		local mt = getmetatable(x)
		if mt == Array then
			return 28
		elseif mt == ByteArray then
			return 29
		elseif mt == Dictionary then
			return 27
		elseif mt == Color then
			return 20
		elseif mt == Rect2 then
			return 7
		elseif mt == Transform2D then
			return 11
		elseif mt == Callable then
			return 25
		elseif mt == Signal then
			return 26
		elseif mt == Basis then
			return 17
		elseif mt == Transform3D then
			return 18
		elseif mt == Quaternion then
			return 15
		elseif mt == AABB then
			return 16
		elseif mt == Plane then
			return 14
		elseif mt == Projection then
			return 19
		elseif mt == Vector4 then
			return 12
		end
		return 24
	end
	return 24
end

-- Builtin type tokens (G.String, G.int, ...) carry `__builtin`; classes are class tables.
function Variant.is(x, T): boolean
	if T == nil then
		return false
	end
	local b = rawget(T, "__builtin")
	if b then
		local t = type(x)
		if b == "String" or b == "StringName" or b == "NodePath" then
			return t == "string"
		elseif b == "int" then
			return t == "number" and x == floor(x) and x ~= math.huge and x ~= -math.huge
		elseif b == "float" then
			return t == "number"
		elseif b == "bool" then
			return t == "boolean"
		elseif b == "Vector2" or b == "Vector2i" or b == "Vector3" or b == "Vector3i" then
			return t == "vector"
		elseif b == "Basis" or b == "Transform3D" or b == "Quaternion" or b == "AABB" or b == "Plane" or b == "Projection" then
			return getmetatable(x) == Types[b]
		elseif b == "Vector4" or b == "Vector4i" then
			return getmetatable(x) == Vector4
		elseif b == "PackedByteArray" then
			return getmetatable(x) == ByteArray
		elseif b == "Array" or string.sub(b, 1, 6) == "Packed" then
			return getmetatable(x) == Array
		elseif b == "Dictionary" then
			return getmetatable(x) == Dictionary
		elseif b == "Color" then
			return getmetatable(x) == Color
		elseif b == "Rect2" or b == "Rect2i" then
			return getmetatable(x) == Rect2
		elseif b == "Transform2D" then
			return getmetatable(x) == Transform2D
		elseif b == "Callable" then
			return t == "function" or getmetatable(x) == Callable
		elseif b == "Signal" then
			return getmetatable(x) == Signal
		end
		return false
	end
	if type(x) ~= "table" or rawget(x, "_freed") then
		return false
	end
	return Class.isInstance(x, T)
end

function Variant.as(x, T)
	if x ~= nil and Variant.is(x, T) then
		return x
	end
	local b = T and rawget(T, "__builtin")
	if b then
		-- value conversions (`x as int`, `x as String` ...)
		if b == "int" then
			return Types.trunc(tonumber(x) or 0)
		elseif b == "float" then
			return tonumber(x) or 0
		elseif b == "String" then
			return str(x)
		elseif b == "bool" then
			return truthy(x)
		end
	end
	return nil
end

function Variant.is_instance_valid(x): boolean
	return type(x) == "table" and rawget(x, "_freed") ~= true and rawget(x, "_id") ~= nil
end

---------------------------------------------------------------------------------------------
-- Misc
---------------------------------------------------------------------------------------------
local function strhash(s: string): number
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + string.byte(s, i)) % 4294967296
	end
	return h
end

local function numhash(x: number): number
	if x ~= x then
		return 0x7fc00000
	elseif x == math.huge then
		return 0x7f800000
	elseif x == -math.huge then
		return 0xff800000
	end
	return floor(x * 1000003) % 4294967296
end

function Variant.hash(x): number
	local t = type(x)
	if t == "string" then
		return strhash(x)
	elseif t == "number" then
		return numhash(x)
	elseif t == "boolean" then
		return x and 1 or 0
	elseif t == "vector" then
		return (numhash(x.x * 73) + numhash(x.y * 19) + numhash(x.z * 7)) % 4294967296
	elseif t == "table" then
		local mt = getmetatable(x)
		if mt == Array then
			return Array.hash(x)
		elseif mt == ByteArray then
			return x:hash()
		elseif mt == Dictionary then
			return Dictionary.methods.hash(x)
		end
		return rawget(x, "_id") or strhash(tostring(x))
	end
	return 0
end

function Variant.duplicate(x, deep: boolean?)
	if type(x) == "table" then
		local mt = getmetatable(x)
		if mt == Array then
			return Array.duplicate(x, deep)
		elseif mt == ByteArray then
			return ByteArray.duplicate(x)
		elseif mt == Dictionary then
			return Dictionary.methods.duplicate(x, deep)
		end
	end
	return x
end

-- Randomness: Godot's global functions, on the one generator they share (core/Random.luau).
local globalRandom = Random.global

function Variant.randf(): number
	return Random.randUnit(globalRandom)
end

function Variant.randi(): number
	return Random.rand(globalRandom)
end

function Variant.randi_range(a: number, b: number): number
	return Random.randomInt(globalRandom, a, b)
end

function Variant.randf_range(a: number, b: number): number
	return Random.randomDouble(globalRandom, a, b)
end

function Variant.randfn(mean: number?, deviation: number?): number
	return Random.randfnDouble(globalRandom, mean or 0, deviation or 1)
end

function Variant.seed(value: number)
	Random.seed(globalRandom, value)
end

function Variant.randomize()
	Random.randomize(globalRandom)
end

-- rand_from_seed(seed) -> [a random number, the seed]
function Variant.rand_from_seed(value: number)
	local generator = Random.new(value)
	local r = Random.rand(generator)
	if r == 0 then
		r = Random.rand(generator)
	end
	return Array.from({ r, value })
end

Array._inject(Variant)
require("./Bytes").install() -- the methods of a PackedByteArray, and to_byte_array of an Array
Dictionary._inject(Variant)
Signal._inject(Variant)

return Variant
