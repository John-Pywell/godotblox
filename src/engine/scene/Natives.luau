--!nonstrict
-- Completes the native class table from the generated Godot API data (the game's
-- generated/res/_natives.luau, else the bundled gen/NativeData.luau):
--   * classes the engine does not implement by hand become stubs (data-only classes)
--   * integer constants / enum values, signals and property defaults that a hand-written class
--     does not define itself are filled in
-- Must run after every hand-written class module was required and before any instance exists.

local Class = require("../core/Class")
local Platform = require("../core/Platform")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")

local vcreate = vector.create

local Natives = {}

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
}

Natives.stubs = {} -- names of classes that exist only as stubs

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
		for i = 1, #props, 2 do
			local pn, dv = props[i], props[i + 1]
			if C["set_" .. pn] == nil and C["get_" .. pn] == nil then
				if dv == ARR or dv == DICT then
					containers = containers or {}
					containers[#containers + 1] = pn
					containers[#containers + 1] = dv == ARR
					Class.prop(C, pn, nil)
				elseif dv == NIL then
					Class.prop(C, pn, nil)
				else
					Class.prop(C, pn, dv)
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
	end
end

return Natives
