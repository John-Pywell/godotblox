--!nonstrict
--!native
-- Method calls on receivers whose type is not known statically.
--
-- The transpiler turns `x.length()` into `M.length(x)` when it cannot tell whether `x` is a
-- String, a Vector2, an Array, a Dictionary, a Callable or an object. For every method name
-- defined by Str, Types.V2, Types.V3, Array, Dictionary.methods or Signal.Callable this module
-- holds one dispatcher:
--
--     M[name] = function(recv, ...)
--         string    -> Str[name](recv, ...)
--         vector    -> Types.V3[name](recv, ...) when the name is Vector3's only, or when the
--                      receiver or a vector argument has z ~= 0, or for `rotated(axis, angle)`;
--                      otherwise Types.V2[name](recv, ...)
--         function  -> Callable method applied to a raw Luau function (lambda)
--         table     -> Array[name] when recv is an Array, Dictionary.methods[name] when it is
--                      a Dictionary (looked up once at load time, so a dictionary entry named
--                      like a method can never shadow it), otherwise recv[name](recv, ...)
--
-- Dispatchers are built once at load time and each one only contains the branches of the
-- types that really implement the name (see `build`). Errors:
--     nil receiver             -> attempt to call method 'length' on a null value
--     no implementation        -> 'Array' has no method 'length'
--
-- `M.__names` is the set of generated names. Any other name (`M.queue_free(x)`) is created on
-- first use as a plain object dispatcher (`recv[name](recv, ...)` with the same errors).
--
-- `M.__three` holds the same dispatchers for a call one of whose arguments the transpiler knows
-- to be a Vector3 (`side.cross(Vector3.UP)`): a vector receiver is then a Vector3 too, whatever
-- its z. The generated code names it `M3`.
--
-- NOTE `repeat` is a Luau keyword: use `M["repeat"](x, n)`.

local Types = require("./Types")
local Array = require("./Array")
local Dictionary = require("./Dictionary")
local Signal = require("./Signal")
local Str = require("./Str")

local V2 = Types.V2
local V3 = Types.V3
local Callable = Signal.Callable
local dictMethods = Dictionary.methods
local unpack = table.unpack

local M = {}

---------------------------------------------------------------------------------------------
-- Errors
---------------------------------------------------------------------------------------------
local function typeName(x): string
	local t = type(x)
	if t == "string" then
		return "String"
	elseif t == "number" then
		return x % 1 == 0 and "int" or "float"
	elseif t == "boolean" then
		return "bool"
	elseif t == "vector" then
		return if x.z ~= 0 then "Vector3" else "Vector2"
	elseif t == "function" then
		return "Callable"
	elseif t == "table" then
		local mt = getmetatable(x)
		if type(mt) == "table" then
			local name = rawget(mt, "__type") -- Array, Dictionary, Color, Callable, Signal ...
			if type(name) == "string" then
				return name
			end
			local class = rawget(mt, "__index") -- object instance: metatable.__index is the class
			if type(class) == "table" then
				name = rawget(class, "__name")
				if type(name) == "string" then
					return name
				end
			end
		end
		return "Object"
	end
	return t
end

-- Called from a dispatcher, so level 3 is the code that made the method call.
local function fail(recv, name: string)
	if recv == nil then
		error("attempt to call method '" .. name .. "' on a null value", 3)
	end
	error("'" .. typeName(recv) .. "' has no method '" .. name .. "'", 3)
end

---------------------------------------------------------------------------------------------
-- Each name has a small method table indexed by primitive type or container
-- metatable. A false entry blocks fallback to an Array field or Dictionary key.
-- Other objects resolve methods through their own metatables.
---------------------------------------------------------------------------------------------
local function build(name: string, methods)
	local scalar, impl = nil, nil
	for key, f in methods do
		if type(key) == "string" then
			if scalar then
				-- More than one primitive type, e.g. String and Vector2 length().
				return function(recv, ...)
					local t = type(recv)
					local method
					if t == "table" then
						method = methods[getmetatable(recv)]
						if method == nil then
							method = recv[name]
						end
					else
						method = methods[t]
					end
					if type(method) == "function" then
						return method(recv, ...)
					end
					return fail(recv, name)
				end
			end
			scalar, impl = key, f
		end
	end

	if not scalar then
		-- Container and object methods only.
		return function(recv, ...)
			if type(recv) == "table" then
				local method = methods[getmetatable(recv)]
				if method == nil then
					method = recv[name]
				end
				if type(method) == "function" then
					return method(recv, ...)
				end
			end
			return fail(recv, name)
		end
	end

	if scalar == "function" and name == "call" then
		return function(recv, ...)
			local t = type(recv)
			if t == "function" then
				return recv(...)
			elseif t == "table" then
				local method = methods[getmetatable(recv)]
				if method == nil then
					method = recv.call
				end
				if type(method) == "function" then
					return method(recv, ...)
				end
			end
			return fail(recv, name)
		end
	end

	-- The common case has exactly one primitive implementation.
	return function(recv, ...)
		local t = type(recv)
		if t == scalar then
			return impl(recv, ...)
		elseif t == "table" then
			local method = methods[getmetatable(recv)]
			if method == nil then
				method = recv[name]
			end
			if type(method) == "function" then
				return method(recv, ...)
			end
		end
		return fail(recv, name)
	end
end

---------------------------------------------------------------------------------------------
-- Callable methods on raw Luau functions (lambdas / method references compiled to closures)
---------------------------------------------------------------------------------------------
local fnMethods = {}

function fnMethods.call(fn, ...)
	return fn(...)
end

function fnMethods.callv(fn, arguments)
	return fn(unpack(arguments, 0, arguments.n - 1))
end

function fnMethods.call_deferred(fn, ...)
	Signal.defer(fn, ...)
end

function fnMethods.bind(fn, ...)
	return Callable.bind(Callable.new(fn), ...)
end

function fnMethods.bindv(fn, arguments)
	return Callable.bind(Callable.new(fn), unpack(arguments, 0, arguments.n - 1))
end

function fnMethods.is_valid(): boolean
	return true
end

function fnMethods.is_null(): boolean
	return false
end

function fnMethods.is_custom(): boolean
	return true
end

function fnMethods.is_standard(): boolean
	return false
end

-- Every other Callable method: wrap the function in a Callable object first.
local function wrapFnMethod(impl)
	return function(fn, ...)
		return impl(Callable.new(fn), ...)
	end
end

---------------------------------------------------------------------------------------------
-- Build
---------------------------------------------------------------------------------------------
local STR_SKIP = Str.__static or {}
local V2_SKIP = { new = true, newi = true, from_angle = true, tostring = true }
local V3_SKIP = { new = true, newi = true, tostring = true, tostringi = true, octahedron_decode = true }
local ARRAY_SKIP = { new = true, wrap = true, from = true, is = true, to_list = true }
local CALLABLE_SKIP = { new = true, is = true, invoke = true }

local function isPublic(name): boolean
	return type(name) == "string" and string.byte(name) ~= 95 -- '_'
end

local names, implementations = {}, {}
local function collect(source, kind, skip)
	-- next reads fields directly, even for the Array class with its custom __index.
	for name, f in next, source do
		if type(f) == "function" and isPublic(name) and not skip[name] then
			local methods = implementations[name]
			if not methods then
				methods = { [Array] = false, [Dictionary] = false }
				implementations[name] = methods
				names[name] = true
			end
			if kind == "function" then
				methods[kind] = fnMethods[name] or wrapFnMethod(f)
			else
				methods[kind] = f
			end
		end
	end
end

collect(Str, "string", STR_SKIP)
---------------------------------------------------------------------------------------------
-- Vector methods: a vector value does not say whether it is a Vector2 or a Vector3
---------------------------------------------------------------------------------------------
local function isV3(v): boolean
	return type(v) == "vector" and v.z ~= 0
end

local vecMethods = {}
local both = {} -- the methods of both kinds of vector: name -> Vector3's
for name, f in next, V2 do
	if type(f) == "function" and not V2_SKIP[name] then
		vecMethods[name] = f
	end
end
for name, f3 in next, V3 do
	if type(f3) == "function" and not V3_SKIP[name] then
		local f2 = vecMethods[name]
		if f2 ~= nil then
			both[name] = f3
		end
		if f2 == nil then
			vecMethods[name] = f3
		elseif name == "rotated" then
			vecMethods[name] = function(v, a, b)
				if type(a) == "vector" then
					return f3(v, a, b)
				end
				return f2(v, a)
			end
		else
			vecMethods[name] = function(v, a, b, ...)
				if v.z ~= 0 or isV3(a) or isV3(b) then
					return f3(v, a, b, ...)
				end
				return f2(v, a, b, ...)
			end
		end
	end
end

collect(vecMethods, "vector", {})
collect(Array, Array, ARRAY_SKIP)
collect(dictMethods, Dictionary, {})
collect(Callable, "function", CALLABLE_SKIP)
-- An RID is a number, 0 for one of nothing.
collect({
	is_valid = function(rid: number): boolean
		return rid ~= 0
	end,
	get_id = function(rid: number): number
		return rid
	end,
}, "number", {})

for name, methods in implementations do
	M[name] = build(name, methods)
end
M.__names = names

local three = {}
for name, f3 in both do
	local methods = table.clone(implementations[name])
	methods.vector = f3
	three[name] = build(name, methods)
end

-- Object-only calls are outside the set of built-in instance methods.
local objectsOnly = { [Array] = false, [Dictionary] = false }
setmetatable(M, {
	__index = function(self, name)
		if not isPublic(name) or STR_SKIP[name] or V2_SKIP[name] or V3_SKIP[name] or ARRAY_SKIP[name] or CALLABLE_SKIP[name] then
			return nil
		end
		local f = build(name, objectsOnly)
		rawset(self, name, f)
		return f
	end,
})
-- (every other name is the same call as in M)
rawset(M, "__three", setmetatable(three, { __index = M }))

return M
