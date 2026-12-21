--!nonstrict
-- Completes the native class table from the generated Godot API data (the game's
-- generated/res/_natives.luau, else the bundled gen/NativeData.luau):
--   * classes the engine does not implement by hand become stubs (data-only classes)
--   * integer constants / enum values, signals and property defaults that a hand-written class
--     does not define itself are filled in
--   * a class with a `_told(self, name, before)` hears of every value written to such a property
--   * a method of Godot's that sets or gets a property does that (`set_faces` writes `data`,
--     `set_flag(index, value)` writes the property with that index)
--   * any other method of Godot's that no class implements exists all the same: it warns once
--     that it is missing and returns the default of its return type (0, false, "", an empty
--     Array, nil for an object, ...). `Natives.missing` counts the calls by "Class.method"
-- Must run after every hand-written class module was required and before any instance exists.

local Class = require("../core/Class")
local Platform = require("../core/Platform")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Variant = require("../core/Variant")

local vcreate = vector.create
local V3 = Types.V3
local Basis = Types.Basis

local Natives = {}

-- "Class.method" -> how often a method that is not implemented was called
Natives.missing = {}

-- What a missing method returns, by the letter the class data gives for its return type.
local RETURNS = {
	n = function() return 0 end,
	b = function() return false end,
	s = function() return "" end,
	["2"] = function() return Types.V2.ZERO end,
	["3"] = function() return V3.ZERO end,
	["4"] = function() return Types.Vector4.ZERO end,
	c = function() return Types.Color.new(0, 0, 0, 1) end,
	a = function() return Array.new() end,
	d = function() return Dictionary.new() end,
	t = function() return Types.Transform3D.IDENTITY end,
	m = function() return Basis.IDENTITY end,
	q = function() return Types.Quaternion.IDENTITY end,
	x = function() return Types.AABB.new() end,
	r = function() return Types.Rect2.new(0, 0, 0, 0) end,
	p = function() return Types.Plane.new() end,
	T = function() return Types.Transform2D.IDENTITY end,
}

-- A function standing in for `class.method`.
local function missing(class: string, method: string, letter: string)
	local key = class .. "." .. method
	local make = RETURNS[letter]
	local counts = Natives.missing
	return function()
		local n = counts[key]
		if n == nil then
			Platform.warn(key .. "() is not implemented")
			n = 0
		end
		counts[key] = n + 1
		if make then
			return make()
		end
		return nil
	end
end

-- The setter (`mark` ">") or getter ("<") of the property `what` names, or of the properties
-- "index:name,index:name" by the index that is its first argument.
local function accessor(mark: string, what: string)
	local setp, getp = Variant.setp, Variant.getp
	if string.find(what, ":", 1, true) == nil then
		if mark == ">" then
			return function(self, value)
				setp(self, what, value)
			end
		end
		return function(self)
			return getp(self, what)
		end
	end
	local byIndex = {}
	for index, property in string.gmatch(what, "(%d+):([^,]+)") do
		byIndex[tonumber(index)] = property
	end
	if mark == ">" then
		return function(self, index, value)
			local property = byIndex[index]
			if property then
				setp(self, property, value)
			end
		end
	end
	return function(self, index)
		local property = byIndex[index]
		if property then
			return getp(self, property)
		end
		return nil
	end
end

-- Gives `target` every method of the list "name=letter name>property name<property ..." that
-- it lacks.
local function fill(target, class: string, methods: string)
	for name, mark, what in string.gmatch(methods, "([%w_]+)([=<>])(%S+)") do
		if target[name] == nil then
			if mark == "=" then
				target[name] = missing(class, name, what)
			else
				target[name] = accessor(mark, what)
			end
		end
	end
end

local NIL, ARR, DICT = {}, {}, {}
local E = {
	NIL = NIL,
	ARR = ARR,
	DICT = DICT,
	V2 = function(x, y)
		return vcreate(x, y, 0)
	end,
	V3 = function(x, y, z)
		return vcreate(x, y, z)
	end,
	Color = Types.Color.new,
	Rect2 = Types.Rect2.new,
	T2 = function(xx, xy, yx, yy, ox, oy)
		return Types.Transform2D.new(vcreate(xx, xy, 0), vcreate(yx, yy, 0), vcreate(ox, oy, 0))
	end,
	V4 = function(x, y, z, w)
		return Types.Vector4.new(x, y, z, w)
	end,
	Plane = function(x, y, z, d)
		return Types.Plane.new(vcreate(x, y, z), d)
	end,
	Quat = function(x, y, z, w)
		return Types.Quaternion.new(x, y, z, w)
	end,
	AABB = function(px, py, pz, sx, sy, sz)
		return Types.AABB.new(vcreate(px, py, pz), vcreate(sx, sy, sz))
	end,
	-- The nine numbers of a basis are its three columns, as Godot prints it.
	Basis = function(xx, xy, xz, yx, yy, yz, zx, zy, zz)
		return Basis.new(vcreate(xx, xy, xz), vcreate(yx, yy, yz), vcreate(zx, zy, zz))
	end,
	T3 = function(xx, xy, xz, yx, yy, yz, zx, zy, zz, ox, oy, oz)
		return Types.Transform3D.new(vcreate(xx, xy, xz), vcreate(yx, yy, yz), vcreate(zx, zy, zz), vcreate(ox, oy, oz))
	end,
}

Natives.stubs = {} -- names of classes that exist only as stubs

-- class name -> its own methods ("name=letter ..."), and its parent's name
local methodsOf, parentOf = {}, {}

function Natives.install()
	if Natives.installed then
		return
	end
	Natives.installed = true
	-- A game's own table (generated/res/_natives.luau) covers every class its scripts and
	-- scenes use; the bundled one covers the classes of the runtime.
	local factory = Platform.loadModule("res://_natives")
	if type(factory) ~= "function" then
		factory = require("../gen/NativeData")
	end
	local data = factory(E)
	for _, entry in data do
		local name, parentName, consts, props, signals = entry[1], entry[2], entry[3], entry[4], entry[5]
		methodsOf[name] = entry[6]
		parentOf[name] = parentName
		local C = Class.byName[name]
		if C == nil then
			local parent = parentName and Class.byName[parentName] or nil
			if parentName and parent == nil then
				error("Natives: parent " .. parentName .. " of " .. name .. " is missing")
			end
			C = Class.native(name, parent)
			Natives.stubs[name] = true
		end
		if rawget(C, "__final") then
			error("Natives.install: class " .. name .. " was instantiated too early")
		end
		for k, v in consts do
			if C[k] == nil then
				C[k] = v
			end
		end
		local containers
		local told = C._told
		for i = 1, #props, 2 do
			local pn, dv = props[i], props[i + 1]
			if C["set_" .. pn] == nil and C["get_" .. pn] == nil then
				local setter = nil
				if told then
					setter = function(self, value)
						local before = self[pn]
						self[pn] = value
						told(self, pn, before)
					end
				end
				if dv == ARR or dv == DICT then
					containers = containers or {}
					containers[#containers + 1] = pn
					containers[#containers + 1] = dv == ARR
				end
				if dv == ARR or dv == DICT or dv == NIL then
					Class.prop(C, pn, nil, setter)
				else
					Class.prop(C, pn, dv, setter)
				end
			end
		end
		if containers then
			-- container-valued properties get a fresh Array / Dictionary per instance
			local old = rawget(C, "__init")
			C.__init = function(self)
				if old then
					old(self)
				end
				for i = 1, #containers, 2 do
					self[containers[i]] = containers[i + 1] and Array.new() or Dictionary.new()
				end
			end
		end
		for _, s in signals do
			Class.signal(C, s)
		end
		-- After the properties, whose setters and getters are methods of Godot's too.
		if entry[6] then
			fill(C, name, entry[6])
		end
	end
end

-- The engine singletons scripts call with a dot (G.RenderingServer.x()) are plain tables in the
-- script namespace `G`: each gets what it lacks of its class and of the classes above it.
-- Runs once every singleton is in `G`.
function Natives.singletons(G)
	for name in methodsOf do
		local singleton = rawget(G, name)
		if type(singleton) == "table" and singleton ~= Class.byName[name] then
			-- what every object answers about itself, for a table that is not an instance
			if singleton.has_method == nil then
				singleton.has_method = function(method: string): boolean
					return type(rawget(singleton, method)) == "function"
				end
			end
			if singleton.get_class == nil then
				singleton.get_class = function(): string
					return name
				end
			end
			local class = name
			while class do
				if methodsOf[class] then
					fill(singleton, class, methodsOf[class])
				end
				class = parentOf[class]
			end
		end
	end
end

return Natives
