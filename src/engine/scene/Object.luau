--!nonstrict
--!native
-- Object, RefCounted, Resource, WeakRef: the roots of the native class hierarchy.

local Class = require("../core/Class")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")

local Callable = Signal.Callable
local setp, getp = Variant.setp, Variant.getp
local safeCall = Signal.safeCall

---------------------------------------------------------------------------------------------
-- Object
---------------------------------------------------------------------------------------------
local Object = Class.native("Object", nil)

Object.NOTIFICATION_POSTINITIALIZE = 0
Object.NOTIFICATION_PREDELETE = 1
Object.CONNECT_DEFERRED = 1
Object.CONNECT_PERSIST = 2
Object.CONNECT_ONE_SHOT = 4
Object.CONNECT_REFERENCE_COUNTED = 8

function Object.get_class(self): string
	return Class.nativeName(Class.classOf(self))
end

-- `is_class("Node2D")`: native class names and script class_names along the inheritance chain.
function Object.is_class(self, name: string): boolean
	local chain = Class.classOf(self).__chain
	for i = #chain, 1, -1 do
		if chain[i].__name == name then
			return true
		end
	end
	return false
end

function Object.get_script(self)
	local c = Class.classOf(self)
	while c do
		if rawget(c, "__script") then
			return rawget(c, "__origin") or c
		end
		c = c.__parent
	end
	return nil
end

-- Script.get_script_constant_map(), called on a script class (what get_script() gives): the
-- script's own constants and enums by name, not those of the script it extends.
function Object.get_script_constant_map(script)
	local map = Dictionary.new()
	for _, name in rawget(script, "__consts") or {} do
		map[name] = script[name]
	end
	return map
end

-- Replace the script of an existing object. The instance keeps its identity: its metatable is
-- swapped, fields of the old script are dropped, and the initialisers of the new script and of
-- every script it extends run, then `_init`: a script that both extend starts anew too.
function Object.set_script(self, script)
	local old = Class.classOf(self)
	if script == nil or script == old then
		return
	end
	Class.finalize(script)
	-- a node keeps its native type when the script extends a more generic class
	script = Class.scriptFor(script, Class.nativeOf(old))
	if script == old then
		return
	end
	for name in old.__members do
		rawset(self, name, nil)
	end
	setmetatable(self, script.__mt)
	local had = {}
	for _, c in old.__chain do
		had[c] = not rawget(c, "__script")
	end
	for _, c in script.__chain do
		if not had[c] then
			local f = rawget(c, "__init")
			if f then
				f(self)
			end
		end
	end
	local init = script._init
	if init then
		init(self)
	end
end

-- The same for a scene that gives a node of the scene it instances or inherits another script:
-- what the exported variables of the old script held goes to those of the new one, through their
-- setters.
function Object._change_script(self, script)
	local names, values = {}, {}
	for name in Class.classOf(self).__exports do
		table.insert(names, name)
		values[name] = getp(self, name)
	end
	table.sort(names)
	Object.set_script(self, script)
	for _, name in names do
		if self.__exports[name] then
			setp(self, name, values[name])
		end
	end
end

function Object.get_instance_id(self): number
	return Class.idOf(self)
end

function Object.get(self, name)
	local getters = self.__getters
	local f = getters[name]
	if f then
		return f(self)
	end
	local v = self[name]
	if v == nil then
		if string.find(name, ":", 1, true) then
			return Object.get_indexed(self, name)
		end
		local special = self._getprop
		if special and string.find(name, "/", 1, true) then
			return special(self, name)
		end
	end
	return v
end

-- Write a property by name. Names with a slash ("bones/3/position") belong to the class's
-- `_setprop`, the one that scenes are loaded through.
local function write(self, name: string, value)
	local special = self._setprop
	if special and string.find(name, "/", 1, true) and special(self, name, value) then
		return
	end
	setp(self, name, value)
end

function Object.set(self, name, value)
	write(self, name, value)
end

-- "position:x" style access (used by animations and set_indexed)
function Object.get_indexed(self, path: string)
	local v = self
	for part in string.gmatch(path, "[^:]+") do
		if v == nil then
			return nil
		end
		v = if v == self then Object.get(self, part) else Variant.getf(v, part)
	end
	return v
end

function Object.set_indexed(self, path: string, value)
	local first, rest = string.match(path, "^([^:]+):(.+)$")
	if not first then
		write(self, path, value)
		return
	end
	local base = getp(self, first)
	local second, third = string.match(rest, "^([^:]+):(.+)$")
	if second then
		local inner = Variant.getf(base, second)
		inner = Variant.setf(inner, third, value)
		setp(self, first, Variant.setf(base, second, inner))
	else
		setp(self, first, Variant.setf(base, rest, value))
	end
end

function Object.call(self, name: string, ...)
	local f = self[name]
	if f == nil then
		error("Invalid call. Nonexistent function '" .. tostring(name) .. "' in base '" .. tostring(self) .. "'.", 2)
	end
	return f(self, ...)
end

function Object.callv(self, name: string, args)
	local f = self[name]
	if f == nil then
		error("Invalid call. Nonexistent function '" .. tostring(name) .. "' in base '" .. tostring(self) .. "'.", 2)
	end
	return f(self, table.unpack(Array.to_list(args), 1, args.n))
end

function Object.call_deferred(self, name: string, ...)
	Signal.defer(Callable.new(self, name), ...)
end

function Object.set_deferred(self, name: string, value)
	Signal.defer(function()
		if not rawget(self, "_freed") then
			setp(self, name, value)
		end
	end)
end

function Object.has_method(self, name: string): boolean
	return type(self[name]) == "function"
end

-- A finalized class contains the effective inherited methods as well as
-- the script's own methods. Achievements enumerates their names at runtime.
function Object.get_method_list(self)
	local names = {}
	for name, method in Class.classOf(self) do
		if type(method) == "function" and name ~= "new" and string.sub(name,1,2) ~= "__" then
			table.insert(names, name)
		end
	end
	table.sort(names)
	local out = Array.new()
	for _, name in names do
		out:append(Dictionary.fromPairs(1, { "name", name }))
	end
	return out
end

function Object.has_signal(self, name: string): boolean
	if self.__signals[name] then
		return true
	end
	return getmetatable(rawget(self, name)) == Signal
end

function Object.add_user_signal(self, name: string)
	if rawget(self, name) == nil then
		rawset(self, name, Signal.new(self, name))
	end
end

function Object.has_user_signal(self, name: string): boolean
	return not self.__signals[name] and getmetatable(rawget(self, name)) == Signal
end

local function signalOf(self, name)
	local s = Variant.sig(self, name)
	if getmetatable(s) ~= Signal then
		error("In Object of type '" .. Object.get_class(self) .. "': Attempt to use nonexistent signal '" .. tostring(name) .. "'.", 3)
	end
	return s
end

function Object.connect(self, name: string, callable, flags: number?)
	return signalOf(self, name):connect(callable, flags)
end

function Object.disconnect(self, name: string, callable)
	local s = rawget(self, name)
	if s then
		s:disconnect(callable)
	end
end

function Object.is_connected(self, name: string, callable): boolean
	local s = rawget(self, name)
	if getmetatable(s) ~= Signal then
		return false
	end
	return s:is_connected(callable)
end

function Object.emit_signal(self, name: string, ...)
	local s = rawget(self, name)
	if s ~= nil then
		s:emit(...)
	end
end

-- Engine-side emit (same as emit_signal, kept separate so scripts can shadow nothing).
Object._emit = Object.emit_signal

function Object.get_signal_connection_list(self, name: string)
	local s = rawget(self, name)
	if getmetatable(s) ~= Signal then
		return Array.new()
	end
	return s:get_connections()
end

function Object.get_signal_list(self)
	local out = Array.new()
	for name in self.__signals do
		out:append(Dictionary.fromPairs(1, { "name", name }))
	end
	return out
end

function Object.set_block_signals(self, enable: boolean)
	self._block_signals = enable
end

function Object.is_blocking_signals(self): boolean
	return self._block_signals == true
end

-- The engine's part of a notification (`_on_note` of the classes that have one), then the
-- script's; the other way round when reversed.
function Object.notification(self, what: number, reversed: boolean?)
	local native, n = self._on_note, self._notification
	if reversed and n then
		safeCall(n, self, what)
	end
	if native then
		native(self, what)
	end
	if n and not reversed then
		safeCall(n, self, what)
	end
end

function Object.set_meta(self, name: string, value)
	local m = rawget(self, "_meta")
	if not m then
		m = {}
		self._meta = m
	end
	m[name] = value
end

function Object.get_meta(self, name: string, default)
	local m = rawget(self, "_meta")
	local v = m and m[name]
	if v == nil then
		return default
	end
	return v
end

function Object.has_meta(self, name: string): boolean
	local m = rawget(self, "_meta")
	return m ~= nil and m[name] ~= nil
end

function Object.remove_meta(self, name: string)
	local m = rawget(self, "_meta")
	if m then
		m[name] = nil
	end
end

function Object.get_meta_list(self)
	local out = Array.new()
	local m = rawget(self, "_meta")
	if m then
		for k in m do
			out:append(k)
		end
	end
	return out
end

-- Script variables (declared with GD.members) as property dictionaries.
function Object.get_property_list(self)
	local out = Array.new()
	local names = {}
	for name in self.__members do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		out:append(Dictionary.fromPairs(2, { "name", name, "type", Variant.typeof(self[name]) }))
	end
	return out
end

function Object.is_queued_for_deletion(self): boolean
	return rawget(self, "_qfree") == true
end

function Object.free(self)
	if rawget(self, "_freed") then
		return
	end
	local n = self._notification
	if n then
		n(self, 1)
	end
	local pd = self._predelete
	if pd then
		pd(self)
	end
	self._freed = true
end

function Object.to_string(self): string
	return "<" .. Object.get_class(self) .. "#" .. tostring(self._id) .. ">"
end

-- tr(message, context) and tr_n(message, plural, n, context): the text in the game's
-- language. TranslationServer sets `translation.translate` when it is installed; without it
-- the message is the text.
local translation = { translate = nil, plural = nil }

function Object.tr(_self, message, context)
	local translate = translation.translate
	if translate then
		return translate(message, context)
	end
	return message
end

function Object.tr_n(_self, message, plural, n: number, context)
	local translate = translation.plural
	if translate then
		return translate(message, plural, n, context)
	end
	return if n == 1 then message else plural
end

function Object.cancel_free(_self) end

---------------------------------------------------------------------------------------------
-- RefCounted / Resource / WeakRef
---------------------------------------------------------------------------------------------
local RefCounted = Class.native("RefCounted", Object)

function RefCounted.reference(_self): boolean
	return true
end

function RefCounted.unreference(_self): boolean
	return false
end

function RefCounted.get_reference_count(_self): number
	return 1
end

function RefCounted.init_ref(_self): boolean
	return true
end

local Resource = Class.native("Resource", RefCounted)
Class.prop(Resource, "resource_path", "")
Class.prop(Resource, "resource_name", "")
Class.prop(Resource, "resource_local_to_scene", false)
Class.prop(Resource, "resource_scene_unique_id", "")
Class.signal(Resource, "changed")
Class.signal(Resource, "setup_local_to_scene_requested")

function Resource.get_path(self): string
	return self.resource_path
end

function Resource.set_path(self, path: string)
	self.resource_path = path
end

function Resource.take_over_path(self, path: string)
	self.resource_path = path
end

function Resource.get_name(self): string
	return self.resource_name
end

function Resource.set_name(self, name: string)
	self.resource_name = name
end

function Resource.get_rid(self)
	return self._id
end

function Resource.emit_changed(self)
	Object._emit(self, "changed")
end

function Resource.get_local_scene(_self)
	return nil
end

function Resource.setup_local_to_scene(_self) end

-- A resource without a file of its own: made by a script, or part of a scene or resource file.
local function isBuiltIn(resource): boolean
	local path = resource.resource_path
	return path == "" or string.find(path, "::", 1, true) ~= nil or string.sub(path, 1, 8) == "local://"
end

local copyResource

-- The copy of a property value. `made` maps the resources copied so far to their copies in a
-- deep duplicate, and is nil in a shallow one, which shares the resources a resource holds. A
-- deep one copies those that have no file of their own, each once.
local function copyValue(v, made)
	if type(v) ~= "table" then
		return v
	end
	local mt = getmetatable(v)
	if mt == Variant.ByteArray then
		return Variant.duplicate(v)
	elseif mt == Array then
		local out = Variant.duplicate(v, false)
		if made then
			for i = 0, out.n - 1 do
				out[i] = copyValue(out[i], made)
			end
		end
		return out
	elseif mt == Dictionary then
		local out = Variant.duplicate(v, false)
		if made then
			for _, key in Dictionary.rawkeys(v) do
				out[key] = copyValue(Dictionary.rawget(v, key), made)
			end
		end
		return out
	elseif made and mt and Class.isInstance(v, Resource) and isBuiltIn(v) then
		return made[v] or copyResource(v, made)
	end
	return v
end

-- Every stored field goes to a new instance of the same class. Then the class's hook
-- `_duplicated(copy, from, value)` puts right what must not be shared; `value` is nil in a
-- shallow duplicate and copies a value of a deep one.
function copyResource(self, made)
	local copy = Class.construct(Class.classOf(self))
	if made then
		made[self] = copy
	end
	for k, v in self do
		if k ~= "_id" and getmetatable(v) ~= Signal then
			rawset(copy, k, copyValue(v, made))
		end
	end
	copy.resource_path = ""
	local dup = copy._duplicated
	if dup then
		dup(copy, self, if made
			then function(v)
				return copyValue(v, made)
			end
			else nil)
	end
	return copy
end

function Resource.duplicate(self, deep: boolean?)
	return copyResource(self, if deep then {} else nil)
end

Resource.duplicate_deep = function(self)
	return Resource.duplicate(self, true)
end

local WeakRef = Class.native("WeakRef", RefCounted)

function WeakRef.get_ref(self)
	local o = self._ref
	if o ~= nil and rawget(o, "_freed") then
		return nil
	end
	return o
end

function Object.weakref(obj)
	local w = Class.instantiate(WeakRef)
	w._ref = obj
	return w
end

return {
	translation = translation,
	Object = Object,
	RefCounted = RefCounted,
	Resource = Resource,
	WeakRef = WeakRef,
}
