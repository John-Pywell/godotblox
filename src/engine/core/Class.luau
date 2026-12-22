--!nonstrict
--!native
-- Class system shared by hand-written engine classes and transpiled GDScript classes.
--
-- A class is a plain table `C`. After `Class.finalize(C)` (first instantiation) it is *flat*: every inherited
-- method/constant/default is copied into it, so instances (`setmetatable({}, C.__mt)`,
-- `__mt.__index == C`) resolve any member with a single table lookup.
--
-- Conventions
--   C.__name      class name ("Node2D", or the res:// path of a script without class_name)
--   C.__parent    parent class table (nil for Object)
--   C.__native    true for engine classes
--   C.__init      optional function(self): per-instance field setup for THIS class only
--                 (called base-first; put only mutable/per-instance state here: defaults that
--                 are immutable values live on the class table itself and are inherited)
--   C.__onready   optional function(self): @onready initialisers of THIS class (base-first)
--   C.__setters   name -> function(self, value)   (merged with parents at finalize)
--   C.__getters   name -> function(self)          (virtual properties; merged with parents)
--   C.__signals   name -> true                     (declared signals; merged with parents)
--   C.__chain     array of classes from root to C  (built at finalize)
--
-- Property access model (see ARCHITECTURE.md):
--   reads of stored properties are raw field reads (`obj.position`)
--   writes to properties that have a setter go through `obj:set_<name>(v)` / `GD.setp(obj, name, v)`
--   virtual properties are read through `obj:get_<name>()` / `GD.getp(obj, name)`

local Class = {}

Class.byName = {} -- native + script class_name -> class
local nextInstanceId = 1

local RESERVED = {
	__name = true, __parent = true, __native = true, __init = true, __onready = true,
	__setters = true, __getters = true, __signals = true, __chain = true, __mt = true,
	__final = true, __path = true, __inits = true, __onreadys = true, __super = true,
	__abstract = true, __tool = true, __members = true, __script = true, __exports = true,
	__props = true,
}

local function noop() end

-- Create a class. `parent` may be nil only for the root (Object).
function Class.define(name: string, parent)
	local C = {}
	C.__name = name
	C.__parent = parent
	C.__setters = {}
	C.__getters = {}
	C.__signals = {}
	C.__members = {}
	C.__props = {} -- stored native property names (Class.prop)
	C.__exports = {} -- exported script variables: name -> {type, flag}
	if parent then
		-- Until the class is finalized (first instantiation) inherited members resolve through
		-- this fallback, so class-level code can already read parent constants.
		setmetatable(C, { __index = parent })
		-- `C.__super.method(self, ...)`: parent's implementation, or a no-op for virtuals the
		-- parent does not implement (GDScript allows `super._ready()` on any base).
		C.__super = setmetatable({}, {
			__index = function(_, k)
				local v = parent[k]
				if v == nil then
					return noop
				end
				return v
			end,
		})
	end
	C.new = function(...)
		return Class.instantiate(C, ...)
	end
	return C
end

-- Engine (native) class registered by name.
function Class.native(name: string, parent)
	local C = Class.define(name, parent)
	C.__native = true
	Class.byName[name] = C
	return C
end

-- Stored property with default value and optional setter.
-- The default lives on the class table; the setter (if any) must store with `self[name] = v`.
function Class.prop(C, name: string, default, setter)
	C[name] = default
	C.__props[name] = true
	if setter then
		C.__setters[name] = setter
		C["set_" .. name] = setter
	else
		C["set_" .. name] = function(self, v)
			self[name] = v
		end
	end
	C["get_" .. name] = function(self)
		return self[name]
	end
end

-- Virtual (computed) property.
function Class.vprop(C, name: string, getter, setter)
	C.__getters[name] = getter
	C["get_" .. name] = getter
	if setter then
		C.__setters[name] = setter
		C["set_" .. name] = setter
	end
end

function Class.signal(C, name: string)
	C.__signals[name] = true
end

function Class.finalize(C)
	if rawget(C, "__final") then
		return C
	end
	local parent = C.__parent
	local chain = {}
	if parent then
		if not rawget(parent, "__final") then
			Class.finalize(parent)
		end
		for k, v in parent do
			if not RESERVED[k] and k ~= "new" and rawget(C, k) == nil then
				C[k] = v
			end
		end
		for k, v in parent.__setters do
			if C.__setters[k] == nil then
				C.__setters[k] = v
			end
		end
		for k, v in parent.__getters do
			if C.__getters[k] == nil then
				C.__getters[k] = v
			end
		end
		for k in parent.__signals do
			C.__signals[k] = true
		end
		for k in parent.__members do
			C.__members[k] = true
		end
		for k in parent.__props do
			C.__props[k] = true
		end
		for k, v in parent.__exports do
			if C.__exports[k] == nil then
				C.__exports[k] = v
			end
		end
		for _, c in parent.__chain do
			table.insert(chain, c)
		end
	end
	table.insert(chain, C)
	C.__chain = chain
	local inits, onreadys = {}, {}
	for _, c in chain do
		local f = rawget(c, "__init")
		if f then
			table.insert(inits, f)
		end
		local g = rawget(c, "__onready")
		if g then
			table.insert(onreadys, g)
		end
	end
	C.__inits = inits
	C.__onreadys = onreadys
	C.__mt = {
		__index = C,
		__tostring = function(self)
			local f = self.to_string
			if f then
				return f(self)
			end
			return "<" .. tostring(C.__name) .. ">"
		end,
	}
	C.__final = true
	return C
end

-- Create an instance, run field initialisers base-first, then `_init(...)`.
function Class.instantiate(C, ...)
	if not rawget(C, "__final") then
		Class.finalize(C)
	end
	local self = setmetatable({}, C.__mt)
	self._id = nextInstanceId
	nextInstanceId += 1
	if C._is_canvas_item then self._is_canvas_item = true end
	if C._drawable then self._drawable = true end
	if C._ctl then self._ctl = true end
	if C._is_canvas_layer then self._is_canvas_layer = true end
	if C._is_viewport then self._is_viewport = true end
	local inits = C.__inits
	for i = 1, #inits do
		inits[i](self)
	end
	local init = C._init
	if init then
		init(self, ...)
	end
	return self
end

-- Instance creation without calling `_init` (used when a scene attaches a script to a node).
function Class.construct(C)
	if not rawget(C, "__final") then
		Class.finalize(C)
	end
	local self = setmetatable({}, C.__mt)
	self._id = nextInstanceId
	nextInstanceId += 1
	if C._is_canvas_item then self._is_canvas_item = true end
	if C._drawable then self._drawable = true end
	if C._ctl then self._ctl = true end
	if C._is_canvas_layer then self._is_canvas_layer = true end
	if C._is_viewport then self._is_viewport = true end
	local inits = C.__inits
	for i = 1, #inits do
		inits[i](self)
	end
	return self
end

-- Objects by instance id: those whose id something was told, which is the only way to come by
-- one. An object that nothing else holds does not stay for it.
local byId = setmetatable({}, { __mode = "v" })

-- The instance id of an object, to give away.
function Class.idOf(obj): number
	local id = obj._id
	byId[id] = obj
	return id
end

-- The live object with an instance id, or nil.
function Class.fromId(id)
	local obj = byId[id]
	if obj ~= nil and obj._freed then
		return nil
	end
	return obj
end

function Class.classOf(obj)
	local mt = getmetatable(obj)
	return mt and mt.__index
end

-- `obj is C` for object instances.
function Class.isInstance(obj, C): boolean
	if type(obj) ~= "table" then
		return false
	end
	local mt = getmetatable(obj)
	if not mt then
		return false
	end
	local oc = mt.__index
	if oc == C then
		return true
	end
	if type(oc) ~= "table" then
		return false
	end
	local chain = rawget(oc, "__chain")
	if not chain then
		return false
	end
	-- from the end: the chain of a rebased class ends with the original script classes
	for i = #chain, 1, -1 do
		if chain[i] == C then
			return true
		end
	end
	return false
end

function Class.inherits(C, base): boolean
	local chain = rawget(C, "__chain")
	if not chain then
		Class.finalize(C)
		chain = C.__chain
	end
	for i = #chain, 1, -1 do
		if chain[i] == base then
			return true
		end
	end
	return false
end

-- Nearest native ancestor name ("Node2D") — what Godot's get_class() returns for scripted nodes.
function Class.nativeName(C): string
	local c = C
	while c do
		if rawget(c, "__native") then
			return c.__name
		end
		c = c.__parent
	end
	return "Object"
end

-- Nearest native ancestor class.
function Class.nativeOf(C)
	local c = C
	while c do
		if rawget(c, "__native") then
			return c
		end
		c = c.__parent
	end
	return nil
end

-- A script resource exposes its static functions without a receiver. Native methods
-- inherited by the resource itself (has_method, for example) still need one.
function Class.staticCall(obj, name, method): boolean
	if not rawget(obj, "__script") then
		return false
	end
	local native = Class.nativeOf(obj)
	return native == nil or native[name] ~= method
end

-- A script attached to a node whose native type is more specific than the class the script
-- extends (a `type="TileMap"` node with a script that `extends CanvasItem`): the node's class
-- is the script's own members on top of that native class. `X.__origin` is the script; the
-- chain of X ends with the original script classes, so `is` checks and per-class
-- initialisers work as for the script itself.
local rebasedCache = setmetatable({}, { __mode = "k" })

function Class.rebased(S, N)
	local byN = rebasedCache[S]
	if byN == nil then
		byN = {}
		rebasedCache[S] = byN
	end
	local X = byN[N]
	if X then
		return X
	end
	Class.finalize(S)
	Class.finalize(N)
	X = Class.define(S.__name, N)
	X.__script = rawget(S, "__script")
	X.__path = rawget(S, "__path")
	X.__origin = S
	local chain = table.clone(N.__chain)
	for _, c in S.__chain do
		if not rawget(c, "__native") then
			table.insert(chain, c)
			local parent = c.__parent
			-- own members: whatever differs from the (flattened) parent
			for k, v in c do
				if not RESERVED[k] and k ~= "new" and v ~= parent[k] then
					X[k] = v
				end
			end
			for k, v in c.__setters do
				if parent.__setters[k] ~= v then
					X.__setters[k] = v
				end
			end
			for k, v in c.__getters do
				if parent.__getters[k] ~= v then
					X.__getters[k] = v
				end
			end
			for k, v in c.__exports do
				if parent.__exports[k] ~= v then
					X.__exports[k] = v
				end
			end
			for k in c.__signals do
				X.__signals[k] = true
			end
			for k in c.__members do
				X.__members[k] = true
			end
		end
	end
	Class.finalize(X)
	local inits, onreadys = {}, {}
	for _, c in chain do
		local f = rawget(c, "__init")
		if f then
			table.insert(inits, f)
		end
		local g = rawget(c, "__onready")
		if g then
			table.insert(onreadys, g)
		end
	end
	X.__chain = chain
	X.__inits = inits
	X.__onreadys = onreadys
	byN[N] = X
	return X
end

-- The class a node of native type N gets when `script` is attached to it.
function Class.scriptFor(script, N)
	if N == nil or Class.inherits(script, N) then
		return script
	end
	local base = Class.nativeOf(script)
	if base and Class.inherits(N, base) then
		return Class.rebased(script, N)
	end
	return script
end

Class.noop = noop

return Class
