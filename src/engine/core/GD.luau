--!nonstrict
--!native
-- Runtime table handed to every transpiled script module (`return function(GD) ... end`).
-- See ARCHITECTURE.md ("Transpiled scripts") for the contract.

local Class = require("./Class")
local Types = require("./Types")
local Array = require("./Array")
local ByteArray = require("./ByteArray")
local Dictionary = require("./Dictionary")
local Signal = require("./Signal")
local Co = require("./Co")
local Slice = require("./Slice")
local Variant = require("./Variant")
local Str = require("./Str")
local MathFns = require("./MathFns")
local Dispatch = require("./Dispatch")
local Platform = require("./Platform")
local Rid = require("./Rid")

local Callable = Signal.Callable
local trunc = Types.trunc
local vcreate = vector.create

local GD = {}

---------------------------------------------------------------------------------------------
-- plain re-exports
---------------------------------------------------------------------------------------------
GD.M = Dispatch
GD.M3 = Dispatch.__three
GD.truthy = Variant.truthy
GD.bytes = ByteArray.of
GD.Str = Str
GD.V2 = Types.V2
GD.Color = Types.Color
GD.Rect2 = Types.Rect2
GD.Transform2D = Types.Transform2D
GD.V3 = Types.V3
GD.Vector4 = Types.Vector4
GD.Basis = Types.Basis
GD.Transform3D = Types.Transform3D
GD.Quaternion = Types.Quaternion
GD.AABB = Types.AABB
GD.Plane = Types.Plane
GD.Projection = Types.Projection
GD.A = Array.wrap
GD.D = Dictionary.fromPairs
GD.add = Variant.add
GD.less = Variant.less
GD.mod = Variant.mod
GD.contains = Variant.contains
GD.iter = Variant.iter
GD.setp = Variant.setp
GD.getp = Variant.getp
GD.sig = Variant.sig
GD.setf = Variant.setf
GD.getf = Variant.getf
GD.seti = Variant.seti
GD.idx = Variant.idx
GD.toint = trunc
GD.str = Variant.str
GD.strf = Variant.strf
GD.fmt = Variant.fmt
GD.Slice = Slice
GD.co = Co.run
GD.await = Co.await
GD.callable = Variant.callable
GD.member = Variant.member
GD.is = Variant.is
GD.as = Variant.as
GD.call = Callable.invoke
GD.range = Variant.range
GD.Class = Class
GD.Variant = Variant
GD.Signal = Signal
GD.Array = Array
GD.Dictionary = Dictionary

function GD.idiv(a: number, b: number): number
	if b == 0 then
		error("Division by zero error in operator '/'.", 2)
	end
	local q = a / b
	if q >= 0 then
		return math.floor(q)
	end
	return math.ceil(q)
end

function GD.len(x): number
	local t = type(x)
	if t == "string" then
		return utf8.len(x) or #x
	elseif t == "table" then
		local mt = getmetatable(x)
		if mt == Array or mt == ByteArray then
			return x.n
		elseif mt == Dictionary then
			return #Dictionary.rawkeys(x)
		end
	end
	error("len() is not supported for this type", 2)
end

-- array.append(value)
function GD.append(array, value)
	if getmetatable(array) == Array then
		local n = rawget(array, "n")
		rawset(array, n, value)
		array.n = n + 1
	else
		array:append(value)
	end
end

function GD.mcall(obj, name: string, ...)
	if obj == nil then
		error("attempt to call method '" .. name .. "' on a null value", 2)
	end
	local f = obj[name]
	if f == nil then
		error("Invalid call. Nonexistent function '" .. name .. "' in base '" .. tostring(obj) .. "'.", 2)
	end
	return f(obj, ...)
end

---------------------------------------------------------------------------------------------
-- builtin type tokens: usable in `is` checks (`__builtin`) and callable as conversions
---------------------------------------------------------------------------------------------
local types = {}
GD.types = types

local function token(name: string, ctor)
	local t = setmetatable({ __builtin = name }, {
		__call = function(_, ...)
			if ctor == nil then
				error(name .. " cannot be constructed", 2)
			end
			return ctor(...)
		end,
		__tostring = function()
			return name
		end,
	})
	types[name] = t
	return t
end

local function arrayCtor(src)
	if src == nil then
		return Array.new()
	end
	return Array.duplicate(ByteArray.plain(src), false)
end

token("int", MathFns.int)
token("float", MathFns.float)
token("bool", MathFns.bool)
token("String", function(x)
	if x == nil then
		return ""
	end
	return Variant.str(x)
end)
token("StringName", function(x)
	return x == nil and "" or Variant.str(x)
end)
token("NodePath", function(x)
	return x == nil and "" or Variant.str(x)
end)
token("Vector2", function(x, y)
	if x == nil then
		return Types.V2.ZERO
	elseif y == nil then
		return x
	end
	return vcreate(x, y, 0)
end)
token("Vector2i", function(x, y)
	if x == nil then
		return Types.V2.ZERO
	end
	return Types.V2.newi(x, y)
end)
token("Vector3", Types.V3.new)
token("Vector3i", Types.V3.newi)
token("Vector4", Types.Vector4.new)
token("Vector4i", Types.Vector4.newi)
token("Basis", Types.Basis.new)
token("Transform3D", Types.Transform3D.new)
token("Quaternion", Types.Quaternion.new)
token("AABB", Types.AABB.new)
token("Plane", Types.Plane.new)
token("Projection", Types.Projection.new)
token("Color", Types.Color.new)
token("Rect2", Types.Rect2.new)
token("Rect2i", Types.Rect2.new)
token("Transform2D", Types.Transform2D.new)
token("Array", arrayCtor)
for _, name in
	{
		"PackedInt32Array", "PackedInt64Array", "PackedFloat32Array", "PackedFloat64Array",
		"PackedStringArray", "PackedVector2Array", "PackedVector3Array", "PackedColorArray", "PackedVector4Array",
	}
do
	token(name, arrayCtor)
end
token("PackedByteArray", function(src)
	if src == nil then
		return ByteArray.new()
	end
	return ByteArray.from(src)
end)
token("Dictionary", function(src)
	if src == nil then
		return Dictionary.new()
	end
	return Variant.duplicate(src, false)
end)
token("Callable", function(obj, method)
	if obj == nil then
		return Callable.new(nil, nil)
	end
	return Callable.new(obj, method)
end)
token("Signal", function(obj, name)
	if obj == nil then
		return Signal.new(nil, "")
	end
	if name == nil and Signal.is(obj) then
		return Signal.new(obj.owner, obj.name)
	end
	return Variant.sig(obj, name)
end)
token("RID", function(from)
	return from or Rid.EMPTY
end)
token("Nil", nil)

---------------------------------------------------------------------------------------------
-- script classes
---------------------------------------------------------------------------------------------
local scripts = {} -- res path -> class
local failed = {}
local index = { class_names = {}, autoloads = {}, scripts = {} }
GD.scripts = scripts
GD.overrides = {} -- res path -> factory (hand-written replacements registered by the engine)

function GD.setIndex(t)
	index = t
	GD.index = t
end
GD.index = index

local function reportOnce(key: string, msg: string)
	if failed[key] then
		return
	end
	failed[key] = true
	Signal.reportError(msg, "")
end

local loadScript

local function resolveClass(name: string)
	if string.sub(name, 1, 6) == "res://" then
		return loadScript(name)
	end
	local c = Class.byName[name]
	if c then
		return c
	end
	local path = index.class_names[name]
	if path then
		return loadScript(path)
	end
	return nil
end
GD.resolveClass = resolveClass

-- Load (once) the transpiled script for a res://...gd path and return its class. An inner
-- class (`res://file.gd::Outer::Inner`) is defined by the module of its file.
function loadScript(path: string)
	local c = scripts[path]
	if c ~= nil then
		return c
	end
	if failed[path] then
		return nil
	end
	local file = string.match(path, "^(.-)::")
	if file then
		loadScript(file)
		return scripts[path]
	end
	local factory = GD.overrides[path] or Platform.loadModule(path)
	if type(factory) ~= "function" then
		reportOnce(path, "cannot load script " .. path)
		return nil
	end
	local ok, result = xpcall(factory, function(e)
		return tostring(e) .. "\n" .. debug.traceback(nil, 2)
	end, GD)
	if not ok then
		scripts[path] = nil
		reportOnce(path, "error while loading script " .. path .. ": " .. tostring(result))
		return nil
	end
	if scripts[path] == nil then
		scripts[path] = result
	end
	return scripts[path]
end
GD.loadScript = loadScript

function GD.class(path: string, className: string?, extends: string)
	local parent = resolveClass(extends)
	if parent == nil then
		error("script " .. path .. ": unknown base class '" .. tostring(extends) .. "'", 2)
	end
	local C = Class.define(className or path, parent)
	C.__path = path
	C.__script = true
	C.resource_path = path
	C.source_code = "" -- (as in an exported game)
	scripts[path] = C
	if className then
		Class.byName[className] = C
	end
	return C
end

function GD.members(C, names)
	local m = C.__members
	for _, name in names do
		m[name] = true
	end
end

-- entries: {name, typeName [, flag]}   flag 1 = Node-typed export, 2 = Array of nodes
function GD.exports(C, entries)
	local e = C.__exports
	for _, entry in entries do
		e[entry[1]] = entry
	end
end

function GD.signals(C, names)
	for _, name in names do
		Class.signal(C, name)
	end
end

-- The names of a script's own constants and enums, in the order it declares them (what
-- Script.get_script_constant_map() lists). Emitted when a script of the game asks for one.
function GD.consts(C, names)
	rawset(C, "__consts", names)
end

-- The @rpc methods of a script: name -> {mode, sync, transfer, channel}, with mode
-- "authority" | "any_peer", sync "call_remote" | "call_local", transfer "reliable" |
-- "unreliable" | "unreliable_ordered", channel a number. Stored under the raw key `__rpcs`,
-- over those of the base class (a script inherits its base script's RPC methods).
function GD.rpcs(C, entries)
	local merged = {}
	local parent = rawget(C, "__parent")
	local inherited = parent and parent.__rpcs
	if inherited then
		for name, conf in inherited do
			merged[name] = conf
		end
	end
	for name, conf in entries do
		merged[name] = conf
	end
	rawset(C, "__rpcs", merged)
end

---------------------------------------------------------------------------------------------
-- G: the global namespace of scripts
---------------------------------------------------------------------------------------------
local G = {}
GD.G = G

setmetatable(G, {
	__index = function(t, k)
		local c = Class.byName[k]
		if c == nil then
			local path = index.class_names[k]
			if path then
				c = loadScript(path)
			end
		end
		if c ~= nil then
			rawset(t, k, c)
			return c
		end
		reportOnce("G." .. tostring(k), "unknown global '" .. tostring(k) .. "'")
		return nil
	end,
})

for k, v in MathFns do
	G[k] = v
end
for name, t in types do
	G[name] = t
end

G.str = Variant.str
G.typeof = Variant.typeof
G.is_instance_valid = Variant.is_instance_valid
G.hash = Variant.hash
G.randf = Variant.randf
G.randi = Variant.randi
G.randf_range = Variant.randf_range
G.randi_range = Variant.randi_range
G.randfn = Variant.randfn
G.range = Variant.range
G.len = GD.len
G.weakref = function(obj)
	return Class.byName.Object.weakref(obj)
end

G.randomize = Variant.randomize
G.rand_from_seed = Variant.rand_from_seed

-- Color8(r8, g8, b8, a8 = 255): a colour from channels 0..255.
local COLOR8_MAX = 255
function G.Color8(r: number, g: number, b: number, a: number?)
	return Types.Color.new(r / COLOR8_MAX, g / COLOR8_MAX, b / COLOR8_MAX, (a or COLOR8_MAX) / COLOR8_MAX)
end

function G.seed(s)
	if type(s) == "number" then
		Variant.seed(s)
	end
end

function G.char(code: number): string
	local ok, s = pcall(utf8.char, code)
	return if ok then s else ""
end

function G.ord(s: string): number
	if s == "" then
		return 0
	end
	return utf8.codepoint(s, 1)
end

local VALUE_MTS = {
	[Types.Color] = true,
	[Types.Rect2] = true,
	[Types.Transform2D] = true,
	[Types.Basis] = true,
	[Types.Transform3D] = true,
	[Types.Quaternion] = true,
	[Types.AABB] = true,
	[Types.Plane] = true,
	[Types.Projection] = true,
	[Types.Vector4] = true,
	[Callable] = true,
	[Signal] = true,
}

function G.is_same(a, b): boolean
	if rawequal(a, b) then
		return true
	end
	if type(a) == "number" and type(b) == "number" and a ~= a and b ~= b then
		return true
	end
	if type(a) == "table" and type(b) == "table" then
		local mt = getmetatable(a)
		if mt == getmetatable(b) and VALUE_MTS[mt] then
			return a == b
		end
	end
	return false
end

local TYPE_NAMES = {
	[0] = "Nil", [1] = "bool", [2] = "int", [3] = "float", [4] = "String",
	[5] = "Vector2", [6] = "Vector2i", [7] = "Rect2", [8] = "Rect2i",
	[9] = "Vector3", [10] = "Vector3i", [11] = "Transform2D", [12] = "Vector4",
	[13] = "Vector4i", [14] = "Plane", [15] = "Quaternion", [16] = "AABB",
	[17] = "Basis", [18] = "Transform3D", [19] = "Projection", [20] = "Color",
	[21] = "StringName", [22] = "NodePath", [23] = "RID", [24] = "Object",
	[25] = "Callable", [26] = "Signal", [27] = "Dictionary", [28] = "Array",
	[29] = "PackedByteArray", [30] = "PackedInt32Array", [31] = "PackedInt64Array",
	[32] = "PackedFloat32Array", [33] = "PackedFloat64Array", [34] = "PackedStringArray",
	[35] = "PackedVector2Array", [36] = "PackedVector3Array", [37] = "PackedColorArray",
	[38] = "PackedVector4Array",
}

function G.type_string(t: number): string
	return TYPE_NAMES[t] or ""
end

function G.instance_from_id(id)
	return Class.fromId(id)
end

function G.is_instance_id_valid(id): boolean
	return Class.fromId(id) ~= nil
end

local function joinArgs(sep: string, ...): string
	local n = select("#", ...)
	local parts = table.create(n)
	for i = 1, n do
		parts[i] = Variant.str((select(i, ...)))
	end
	return table.concat(parts, sep)
end

function G.print(...)
	Platform.log(joinArgs("", ...))
end

function G.prints(...)
	Platform.log(joinArgs(" ", ...))
end

function G.printt(...)
	Platform.log(joinArgs("\t", ...))
end

function G.printraw(...)
	Platform.log(joinArgs("", ...))
end

function G.print_rich(...)
	Platform.log(joinArgs("", ...))
end

function G.print_debug(...)
	Platform.log(joinArgs("", ...))
end

function G.print_verbose(...) end

function G.printerr(...)
	Platform.warn(joinArgs("", ...))
end

function G.push_error(...)
	Platform.warn("ERROR: " .. joinArgs("", ...))
end

function G.push_warning(...)
	Platform.warn(joinArgs("", ...))
end

function G.var_to_str(v): string
	return Variant.var_to_str(v)
end

function G.get_stack()
	return Array.new()
end

function G.print_stack() end

-- `load` / `preload` are installed by scene/ResourceLoader.luau
function G.load(path: string)
	if string.sub(path, -3) == ".gd" then
		return loadScript(path)
	end
	error("ResourceLoader is not initialised", 2)
end
G.preload = G.load

return GD
