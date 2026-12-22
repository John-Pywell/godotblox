--!nonstrict
--!native
-- Callable, Signal and the deferred-call message queue.
--
-- A GDScript Callable is either a raw Luau function (lambdas) or a Callable table
-- {obj, method, fn, binds}. Engine code must accept both: use Callable.invoke(c, ...).

local Class = require("./Class")
local Callable = {}
Callable.__index = Callable
Callable.__type = "Callable"

local Signal = {}
Signal.__index = Signal
Signal.__type = "Signal"

local Variant -- injected

local unpack = table.unpack

---------------------------------------------------------------------------------------------
-- Error reporting: script errors must never kill the main loop.
---------------------------------------------------------------------------------------------
local errorHandler = function(msg, trace)
	print("SCRIPT ERROR: " .. tostring(msg) .. "\n" .. tostring(trace))
end

local function onError(e)
	return { msg = e, trace = debug.traceback(nil, 2) }
end

local function safeCall(f, ...)
	local ok, err = xpcall(f, onError, ...)
	if not ok then
		errorHandler(err.msg, err.trace)
	end
	return ok, err
end

---------------------------------------------------------------------------------------------
-- Callable
---------------------------------------------------------------------------------------------
-- Callable.new(obj, "method") | Callable.new(fn)
function Callable.new(obj, method)
	if type(obj) == "function" then
		return setmetatable({ fn = obj }, Callable)
	end
	if method == nil and getmetatable(obj) == Callable then
		return setmetatable({
			obj = obj.obj,
			method = obj.method,
			fn = obj.fn,
			binds = obj.binds,
			_unbind = obj._unbind,
		}, Callable)
	end
	return setmetatable({ obj = obj, method = method }, Callable)
end

function Callable.is(x): boolean
	return getmetatable(x) == Callable
end

local function isFreed(obj): boolean
	return obj == nil or rawget(obj, "_freed") == true
end

function Callable.call(self, ...)
	local unbind = self._unbind
	if unbind and unbind > 0 then
		local n = select("#", ...) - unbind
		local base = setmetatable({ obj = self.obj, method = self.method, fn = self.fn, binds = self.binds }, Callable)
		if n <= 0 then
			return Callable.call(base)
		end
		local args = table.pack(...)
		return Callable.call(base, unpack(args, 1, n))
	end
	local binds = self.binds
	local obj = self.obj
	local f = self.fn
	if obj ~= nil then
		if rawget(obj, "_freed") then
			return nil
		end
		f = obj[self.method]
		if f == nil then
			error("Callable: method '" .. tostring(self.method) .. "' not found on " .. tostring(obj), 2)
		end
	end
	if obj ~= nil and not Class.staticCall(obj, self.method, f) then
		if binds == nil then
			return f(obj, ...)
		end
		local n = select("#", ...)
		if n == 0 then
			return f(obj, unpack(binds, 1, binds.n))
		end
		local args = table.pack(...)
		for i = 1, binds.n do
			args[n + i] = binds[i]
		end
		return f(obj, unpack(args, 1, n + binds.n))
	end
	if f == nil then
		return nil
	end
	if type(f) ~= "function" then
		-- nested callable
		f = function(...)
			return Callable.call(self.fn, ...)
		end
	end
	if binds == nil then
		return f(...)
	end
	local n = select("#", ...)
	if n == 0 then
		return f(unpack(binds, 1, binds.n))
	end
	local args = table.pack(...)
	for i = 1, binds.n do
		args[n + i] = binds[i]
	end
	return f(unpack(args, 1, n + binds.n))
end

function Callable.callv(self, arr)
	return Callable.call(self, unpack(Variant.Array.to_list(arr), 1, arr.n))
end

function Callable.bind(self, ...)
	local c = setmetatable({ obj = self.obj, method = self.method, fn = self.fn }, Callable)
	local extra = table.pack(...)
	local old = self.binds
	if old then
		-- Godot: later binds come first among bound args? No: bind() appends, so that
		-- c.bind(a).bind(b) calls with (..., b, a). Keep Godot's order.
		local merged = { n = extra.n + old.n }
		for i = 1, extra.n do
			merged[i] = extra[i]
		end
		for i = 1, old.n do
			merged[extra.n + i] = old[i]
		end
		c.binds = merged
	else
		c.binds = extra
	end
	return c
end

function Callable.bindv(self, arr)
	return Callable.bind(self, unpack(Variant.Array.to_list(arr), 1, arr.n))
end

function Callable.unbind(self, count: number)
	local c = setmetatable({
		obj = self.obj,
		method = self.method,
		fn = self.fn,
		binds = self.binds,
		_unbind = (self._unbind or 0) + (if count > 0 then count else 0),
	}, Callable)
	return c
end

function Callable.is_valid(self): boolean
	if self.obj ~= nil then
		return not isFreed(self.obj) and self.obj[self.method] ~= nil
	end
	return self.fn ~= nil
end

function Callable.is_null(self): boolean
	return self.obj == nil and self.fn == nil
end

function Callable.is_custom(self): boolean
	return self.fn ~= nil
end

function Callable.is_standard(self): boolean
	return self.fn == nil
end

function Callable.get_object(self)
	return self.obj
end

function Callable.get_method(self)
	return self.method
end

function Callable.get_bound_arguments(self)
	local b = self.binds
	if not b then
		return Variant.Array.new()
	end
	return Variant.Array.from(b, b.n)
end

function Callable.get_bound_arguments_count(self): number
	return self.binds and self.binds.n or 0
end

-- The parameters it still takes: those of the function without the bound ones, and one more for
-- each that `unbind` drops.
function Callable.get_argument_count(self): number
	local obj, f = self.obj, self.fn
	local count = 0
	if obj ~= nil then
		local method = if isFreed(obj) then nil else obj[self.method]
		if type(method) == "function" then
			count = debug.info(method, "a") - 1 -- (self)
		end
	elseif type(f) == "function" then
		count = debug.info(f, "a")
	elseif f ~= nil then
		count = Callable.get_argument_count(f)
	end
	count = math.max(count, 0) - Callable.get_bound_arguments_count(self)
	return math.max(count, 0) + (self._unbind or 0)
end

function Callable.call_deferred(self, ...)
	Signal.defer(self, ...)
end

Callable.__eq = function(a, b)
	if a.obj ~= b.obj or a.method ~= b.method or a.fn ~= b.fn or (a._unbind or 0) ~= (b._unbind or 0) then
		return false
	end
	local ab, bb = a.binds, b.binds
	if ab == nil and bb == nil then
		return true
	end
	if ab == nil or bb == nil or ab.n ~= bb.n then
		return false
	end
	for i = 1, ab.n do
		if not Variant.equals(ab[i], bb[i]) then
			return false
		end
	end
	return true
end

Callable.__tostring = function(c)
	if c.obj ~= nil then
		return tostring(c.obj) .. "::" .. tostring(c.method)
	end
	return "<lambda>"
end

Callable.__call = function(self, ...)
	return Callable.call(self, ...)
end

-- Invoke a Callable table or a raw function.
local function invoke(c, ...)
	if type(c) == "function" then
		return c(...)
	end
	return Callable.call(c, ...)
end
Callable.invoke = invoke

local function sameCallable(a, b): boolean
	if a == b then
		return true
	end
	if type(a) == "table" and type(b) == "table" then
		-- compare ignoring binds, like Godot's connect/disconnect matching on the base callable
		return a.obj == b.obj and a.method == b.method and a.fn == b.fn
	elseif type(a) == "function" and type(b) == "table" then
		return b.fn == a and b.obj == nil and b.binds == nil and (b._unbind or 0) == 0
	elseif type(b) == "function" and type(a) == "table" then
		return a.fn == b and a.obj == nil and a.binds == nil and (a._unbind or 0) == 0
	end
	return false
end

local function callableValid(c): boolean
	if type(c) == "function" then
		return true
	end
	local obj = c.obj
	if obj ~= nil then
		return not rawget(obj, "_freed")
	end
	return true
end

---------------------------------------------------------------------------------------------
-- Deferred message queue
---------------------------------------------------------------------------------------------
local queue = {}
local queueCount = 0

-- Queue `callable(...)` to run when the message queue is next flushed.
function Signal.defer(callable, ...)
	queueCount += 1
	queue[queueCount] = { callable, table.pack(...) }
end

function Signal.flushDeferred()
	local guard = 0
	while queueCount > 0 do
		local batch, n = queue, queueCount
		queue = {}
		queueCount = 0
		for i = 1, n do
			local item = batch[i]
			local c = item[1]
			if callableValid(c) then
				local args = item[2]
				safeCall(invoke, c, unpack(args, 1, args.n))
			end
		end
		guard += 1
		if guard > 1000 then
			errorHandler("deferred call queue did not settle after 1000 passes", "")
			break
		end
	end
end

function Signal.deferredPending(): number
	return queueCount
end

-- What Godot sends to a node's process group (Node::notify_deferred_thread_group): calls that
-- run right before and right after the nodes are processed, ahead of the message queue.
local group = {}
local groupCount = 0

function Signal.deferToGroup(callable)
	groupCount += 1
	group[groupCount] = callable
end

function Signal.flushGroup()
	local i = 1
	while i <= groupCount do
		local c = group[i]
		group[i] = nil
		if callableValid(c) then
			safeCall(invoke, c)
		end
		i += 1
	end
	groupCount = 0
end

---------------------------------------------------------------------------------------------
-- Signal
---------------------------------------------------------------------------------------------
Signal.CONNECT_DEFERRED = 1
Signal.CONNECT_PERSIST = 2
Signal.CONNECT_ONE_SHOT = 4
Signal.CONNECT_REFERENCE_COUNTED = 8

function Signal.new(owner, name: string)
	return setmetatable({ owner = owner, name = name, _conns = false }, Signal)
end

Signal.__eq = function(a, b)
	return a.owner == b.owner and a.name == b.name
end

function Signal.is(x): boolean
	return getmetatable(x) == Signal
end

local function prune(conns)
	local live = {}
	for _,c in conns do
		if callableValid(c.callable) then live[#live+1] = c end
	end
	return live
end

function Signal.connect(self, callable, flags: number?)
	local conns = self._conns
	if not conns then
		conns = {}
		self._conns = conns
	end
	local f = flags or 0
	local dead = false
	for _, c in conns do
		if not callableValid(c.callable) then dead = true end
		if sameCallable(c.callable, callable) then
			if bit32.band(f, 8) ~= 0 then
				c.refs = (c.refs or 1) + 1
				return 0
			end
			return 31 -- ERR_INVALID_PARAMETER (already connected)
		end
	end
	-- Long-lived signals such as input_method_changed may never fire
	-- between scene changes. Drop freed listeners when the next scene connects.
	if dead then
		conns = prune(conns)
		self._conns = conns
	end
	table.insert(conns, { callable = callable, flags = f })
	return 0
end

function Signal.disconnect(self, callable)
	local conns = self._conns
	if not conns then
		return
	end
	for i, c in conns do
		if sameCallable(c.callable, callable) then
			if c.refs and c.refs > 1 then
				c.refs -= 1
				return
			end
			-- copy-on-write so that an in-progress emit keeps iterating its snapshot
			local copy = table.clone(conns)
			table.remove(copy, i)
			self._conns = copy
			return
		end
	end
end

function Signal.is_connected(self, callable): boolean
	local conns = self._conns
	if not conns then
		return false
	end
	for _, c in conns do
		if sameCallable(c.callable, callable) then
			return true
		end
	end
	return false
end

function Signal.has_connections(self): boolean
	return self._conns and #self._conns > 0 or false
end

function Signal.get_connections(self)
	local out = Variant.Array.new()
	if self._conns then
		for _, c in self._conns do
			local d = Variant.Dictionary.new()
			d.signal = self
			d.callable = c.callable
			d.flags = c.flags
			out:append(d)
		end
	end
	return out
end

-- Connections made with CONNECT_PERSIST to object methods (scene connections); used by
-- Node.duplicate. Returns a list of {object, method, binds, flags}.
function Signal._persistent(self)
	local out = {}
	local conns = self._conns
	if conns then
		for _, c in conns do
			local callable = c.callable
			if bit32.band(c.flags, 2) ~= 0 and type(callable) == "table" and callable.obj ~= nil then
				table.insert(out, { object = callable.obj, method = callable.method, binds = callable.binds, flags = c.flags })
			end
		end
	end
	return out
end

function Signal.get_name(self): string
	return self.name
end

function Signal.get_object(self)
	return self.owner
end

function Signal.is_null(self): boolean
	return self.owner == nil
end

function Signal.emit(self, ...)
	local conns = self._conns
	if not conns then
		return
	end
	local n = #conns
	if n == 0 then
		return
	end
	local dead = false
	for i = 1, n do
		local c = conns[i]
		local callable = c.callable
		if not callableValid(callable) then
			dead = true
		else
			local flags = c.flags
			if flags ~= 0 and bit32.band(flags, 4) ~= 0 then
				Signal.disconnect(self, callable)
			end
			if flags ~= 0 and bit32.band(flags, 1) ~= 0 then
				Signal.defer(callable, ...)
			else
				safeCall(invoke, callable, ...)
			end
		end
	end
	if dead then
		local cur = self._conns
		if cur then
			self._conns = prune(cur)
		end
	end
end

-- One-shot raw Luau listener (used by await and engine internals).
function Signal.once(self, fn)
	local conns = self._conns
	if not conns then
		conns = {}
		self._conns = conns
	end
	table.insert(conns, { callable = fn, flags = 4 })
end

Signal.__tostring = function(s)
	return tostring(s.owner) .. "::[signal]" .. tostring(s.name)
end

Signal.Callable = Callable
Signal.safeCall = safeCall
Signal._onError = onError

function Signal.setErrorHandler(f)
	errorHandler = f
end

function Signal.reportError(msg, trace)
	errorHandler(msg, trace)
end

function Signal._inject(v)
	Variant = v
end

return Signal
