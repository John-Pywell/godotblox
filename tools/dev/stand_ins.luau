--!nonstrict
-- What of Godot's API the runtime implements, for tools/dev/stand_ins.py:
--     lune run stand_ins.luau <port directory> <file with a JSON list of "Class.member">
-- Prints a JSON object: "Class.member" -> "class" (for `new`: it has only its data), "method" (it
-- warns and returns nothing), "property" (kept, and nothing reads it), "signal" (never emitted) or
-- "unknown". What is implemented, by the class or one above or below it, is left out.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Headless = require("../../src/headless/Platform")

local port, list = process.args[1], process.args[2]
Headless.install(port)
Headless.setQuiet(true)
local Class = require("../../src/engine/core/Class")
local GD = require("../../src/engine/core/GD")
local Platform = require("../../src/engine/core/Platform")
local Natives = require("../../src/engine/scene/Natives")
local Main = require("../../src/engine/Main")

-- class -> { parent, methods, properties, signals }, from the table the runtime fills its gaps from
local known = {}
local anything = setmetatable({}, {
	__index = function()
		return function() end
	end,
})
local factory = Platform.loadModule("res://_natives")
if type(factory) ~= "function" then
	factory = require("../../src/engine/gen/NativeData")
end
for _, entry in factory(anything) do
	local methods, properties = {}, {}
	for name, mark, what in string.gmatch(entry[6] or "", "([%w_]+)([=<>])(%S+)") do
		methods[name] = if mark == "=" then "" else string.match(what, "^%d+:([^,]+)") or what
	end
	for i = 1, #entry[4], 2 do
		properties[entry[4][i]] = true
	end
	local signals = {}
	for _, name in entry[5] do
		signals[name] = true
	end
	known[entry[1]] = { parent = entry[2], methods = methods, properties = properties, signals = signals }
end

local wanted = serde.decode("json", fs.readFile(list))
local found = {}

local function implemented(class: string?)
	while class and Class.byName[class] == nil do
		class = known[class] and known[class].parent
	end
	return Class.byName[class or "Object"]
end

-- Whether the class `C`, one above it or one below it has the member.
local function has(C, name: string): boolean
	local at = C
	while at do
		if at[name] ~= nil or at.__props[name] or at.__getters[name] or at.__signals[name] then
			return true
		end
		at = at.__parent
	end
	for _, below in Class.byName do
		if below.__parent == C and has(below, name) then
			return true
		end
	end
	return false
end

local function declared(class: string, kind: string, name: string)
	local at = known[class]
	while at do
		if at[kind][name] then
			return at[kind][name]
		end
		at = known[at.parent]
	end
	return nil
end

local function missing(class: string, there, member: string): string?
	if there(member) then
		return nil
	end
	local method = declared(class, "methods", member)
	if method == "" then
		return "method"
	end
	local property = method or (declared(class, "properties", member) and member)
	if property == nil then
		return if declared(class, "signals", member) then "signal" else "unknown"
	end
	return if there("set_" .. property) or there("get_" .. property) then nil else "property"
end

-- Before the gaps are filled: what is there is implemented.
local install = Natives.install
Natives.install = function()
	for _, key in wanted do
		local class, member = string.match(key, "^(.-)%.(.*)$")
		local C = implemented(class)
		if member == "new" then
			found[key] = if Class.byName[class] then nil else "class"
		else
			found[key] = missing(class, function(name)
				return has(C, name)
			end, member)
		end
	end
	install()
end
local singletons = Natives.singletons
Natives.singletons = function(G)
	for _, key in wanted do
		local class, member = string.match(key, "^(.-)%.(.*)$")
		local singleton = rawget(G, class)
		if type(singleton) == "table" and singleton ~= Class.byName[class] then
			found[key] = missing(class, function(name)
				return rawget(singleton, name) ~= nil
			end, member)
		end
	end
	singletons(G)
end
Main.boot({ autoloads = false, mainScene = "" })
print(serde.encode("json", found))
