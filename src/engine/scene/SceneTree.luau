--!nonstrict
--!native
-- SceneTree: owns the root viewport, groups, the process / physics / input node lists,
-- the delete queue and the main-loop iteration (Godot's Main::iteration ordering).
--
-- Order of one rendered frame (see `SceneTree._iterate`):
--   for each fixed physics step (60 Hz, at most 8 per frame):
--       physics server flush_queries (area/body enter-exit signals)
--       physics_frame signal, _physics_process on nodes (tree order), deferred calls,
--       physics timers, delete queue, physics server step, deferred calls
--   process_frame signal, deferred calls, _process on nodes, deferred calls, timers, delete queue
-- Rendering is driven by the platform after `_iterate` returns.

local Class = require("../core/Class")
local Signal = require("../core/Signal")
local Hooks = require("../core/Hooks")
local Slice = require("../core/Slice")
local Array = require("../core/Array")
local ObjectModule = require("./Object")
local Node = require("./Node")
local Gui = require("./gui/Gui")

local Object = ObjectModule.Object
local RefCounted = ObjectModule.RefCounted
local safeCall = Signal.safeCall
local onError = Signal._onError
local reportError = Signal.reportError
local flushDeferred = Signal.flushDeferred
local flushGroup = Signal.flushGroup
local treeLess = Node._treeLess

local function emit(obj, name, ...)
	local s = rawget(obj, name)
	if s then
		s:emit(...)
	end
end

---------------------------------------------------------------------------------------------
-- MainLoop / SceneTreeTimer
---------------------------------------------------------------------------------------------
local MainLoop = Class.native("MainLoop", Object)
MainLoop.NOTIFICATION_OS_MEMORY_WARNING = 2009
MainLoop.NOTIFICATION_TRANSLATION_CHANGED = 2010
MainLoop.NOTIFICATION_WM_ABOUT = 2011
MainLoop.NOTIFICATION_CRASH = 2012
MainLoop.NOTIFICATION_OS_IME_UPDATE = 2013
MainLoop.NOTIFICATION_APPLICATION_RESUMED = 2014
MainLoop.NOTIFICATION_APPLICATION_PAUSED = 2015
MainLoop.NOTIFICATION_APPLICATION_FOCUS_IN = 2016
MainLoop.NOTIFICATION_APPLICATION_FOCUS_OUT = 2017

local SceneTreeTimer = Class.native("SceneTreeTimer", RefCounted)
Class.prop(SceneTreeTimer, "time_left", 0)
Class.signal(SceneTreeTimer, "timeout")
SceneTreeTimer._always = true
SceneTreeTimer._physics = false
SceneTreeTimer._ignoreScale = false

---------------------------------------------------------------------------------------------
-- SceneTree
---------------------------------------------------------------------------------------------
local SceneTree = Class.native("SceneTree", MainLoop)

SceneTree.GROUP_CALL_DEFAULT = 0
SceneTree.GROUP_CALL_REVERSE = 1
SceneTree.GROUP_CALL_DEFERRED = 2
SceneTree.GROUP_CALL_UNIQUE = 4

Class.signal(SceneTree, "tree_changed")
Class.signal(SceneTree, "tree_process_mode_changed")
Class.signal(SceneTree, "node_added")
Class.signal(SceneTree, "node_removed")
Class.signal(SceneTree, "node_renamed")
Class.signal(SceneTree, "node_configuration_warning_changed")
Class.signal(SceneTree, "process_frame")
Class.signal(SceneTree, "physics_frame")
Class.signal(SceneTree, "scene_changed")

Class.prop(SceneTree, "root", nil)
Class.prop(SceneTree, "current_scene", nil)
Class.prop(SceneTree, "paused", false)
Class.prop(SceneTree, "auto_accept_quit", true)
Class.prop(SceneTree, "quit_on_go_back", true)
Class.prop(SceneTree, "debug_collisions_hint", false)
Class.prop(SceneTree, "debug_navigation_hint", false)
Class.prop(SceneTree, "debug_paths_hint", false)
Class.prop(SceneTree, "physics_interpolation", false)
Class.prop(SceneTree, "edited_scene_root", nil)
Class.prop(SceneTree, "multiplayer_poll", true)

SceneTree.PHYSICS_FPS = 60
SceneTree.MAX_PHYSICS_STEPS = 8

SceneTree._nodeCount = 0
SceneTree._structVersion = 0
SceneTree._procDirty = true
SceneTree._physDirty = true
SceneTree._inputDirty = true
SceneTree._procGeneration = 0
SceneTree._procPass = 0
SceneTree._inProc = false
SceneTree._procStale = 0
SceneTree._physGeneration = 0
SceneTree._physPass = 0
SceneTree._inPhys = false
SceneTree._physStale = 0
SceneTree._anyPriority = false
SceneTree._processDelta = 1 / 60
SceneTree._physicsDelta = 1 / 60
SceneTree._frames = 0
SceneTree._physFrames = 0
SceneTree._accum = 0
SceneTree._quit = false
SceneTree._inPhysics = false
SceneTree._timeScale = 1
SceneTree._flush_transforms = function() end -- tells moved nodes that they moved (Node3D.luau's attach)
SceneTree._physics = nil -- physics server: { flush_queries = fn(), step = fn(dt) }
SceneTree._loader = nil -- injected: function(path) -> PackedScene
SceneTree._onQuit = nil

function SceneTree.__init(self)
	self._groups = {}
	self._procList = {}
	self._procEdits = {}
	self._procEditCount = 0
	self._physList = {}
	self._physEdits = {}
	self._physEditCount = 0
	self._inputList = {}
	self._timers = {}
	self._deleteQueue = {}
	self._deleteCount = 0
end

-- Attach the root viewport (a Window node) and make it enter the tree.
function SceneTree._set_root(self, root)
	self.root = root
	Node._theTree = self
	if root.name == "" or root.name == nil then
		root.name = "root"
	end
	Node._propagateEnter(root, self, 0)
	Node._propagateReady(root)
end

function SceneTree.get_root(self)
	return self.root
end

---------------------------------------------------------------------------------------------
-- groups
---------------------------------------------------------------------------------------------
function SceneTree._group_add(self, name, node)
	local g = self._groups[name]
	if not g then
		g = { list = {}, set = {}, dirty = false }
		self._groups[name] = g
	end
	if g.set[node] then
		return
	end
	g.set[node] = true
	local list = g.list
	list[#list + 1] = node
	if #list > 1 then
		g.dirty = true
	end
end

function SceneTree._group_remove(self, name, node)
	local g = self._groups[name]
	if not g or not g.set[node] then
		return
	end
	g.set[node] = nil
	local list = g.list
	local n = #list
	if list[n] == node then
		list[n] = nil
	else
		local i = table.find(list, node)
		if i then
			table.remove(list, i)
		end
	end
	if n == 1 then
		self._groups[name] = nil
	end
end

-- Node order changed somewhere (move_child): every group may need re-sorting.
function SceneTree._groups_dirty(self)
	for _, g in self._groups do
		if #g.list > 1 then
			g.dirty = true
		end
	end
end

local function sortedGroup(self, name)
	local g = self._groups[name]
	if not g then
		return nil
	end
	if g.dirty then
		g.dirty = false
		table.sort(g.list, treeLess)
	end
	return g.list
end

SceneTree._sorted_group = sortedGroup

function SceneTree.get_nodes_in_group(self, name: string)
	local list = sortedGroup(self, name)
	local out = { n = 0 }
	if list then
		local n = #list
		for i = 1, n do
			out[i - 1] = list[i]
		end
		out.n = n
	end
	return Array.wrap(out)
end

function SceneTree.get_first_node_in_group(self, name: string)
	local list = sortedGroup(self, name)
	return list and list[1] or nil
end

function SceneTree.get_node_count_in_group(self, name: string): number
	local g = self._groups[name]
	return g and #g.list or 0
end

function SceneTree.has_group(self, name: string): boolean
	return self._groups[name] ~= nil
end

function SceneTree.call_group_flags(self, flags: number, name: string, method: string, ...)
	local list = sortedGroup(self, name)
	if not list then
		return
	end
	local snapshot = table.clone(list)
	local first, last, step = 1, #snapshot, 1
	if bit32.band(flags, 1) ~= 0 then
		first, last, step = #snapshot, 1, -1
	end
	local deferred = bit32.band(flags, 2) ~= 0
	for i = first, last, step do
		local node = snapshot[i]
		if not node._freed then
			local f = node[method]
			if f then
				if deferred then
					Signal.defer(Signal.Callable.new(node, method), ...)
				else
					safeCall(f, node, ...)
				end
			end
		end
	end
end

function SceneTree.call_group(self, name: string, method: string, ...)
	SceneTree.call_group_flags(self, 0, name, method, ...)
end

function SceneTree.notify_group(self, name: string, what: number)
	SceneTree.call_group_flags(self, 0, name, "notification", what)
end

function SceneTree.notify_group_flags(self, flags: number, name: string, what: number)
	SceneTree.call_group_flags(self, flags, name, "notification", what)
end

function SceneTree.set_group(self, name: string, property: string, value)
	SceneTree.call_group_flags(self, 0, name, "set", property, value)
end

function SceneTree.set_group_flags(self, flags: number, name: string, property: string, value)
	SceneTree.call_group_flags(self, flags, name, "set", property, value)
end

---------------------------------------------------------------------------------------------
-- process lists
---------------------------------------------------------------------------------------------
-- Hit pauses change which callbacks run, not the order of the list.
local function markProcess(node, tree)
	node._inProcList = tree._procGeneration
	local pauseOnly = Hooks.pauseOnlyProcess
	node._pauseOnly = pauseOnly ~= nil and pauseOnly(node) == true
end

local function collectProc(node, out, n)
	if node._iproc or node._proc then
		n += 1
		out[n] = node
		markProcess(node, node._tree)
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._np > 0 then
			n = collectProc(c, out, n)
		end
	end
	return n
end

local function collectPhys(node, out, n)
	if node._pproc or node._ipproc then
		n += 1
		out[n] = node
		node._inPhysList = node._tree._physGeneration
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._npp > 0 then
			n = collectPhys(c, out, n)
		end
	end
	return n
end

local function collectInput(node, out, n)
	if node._inp or node._uinp or node._ukinp or node._sinp then
		n += 1
		out[n] = node
		local selective = Hooks.selectiveInput
		node._selInput = selective ~= nil and selective.node(node) == true
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._ni > 0 then
			n = collectInput(c, out, n)
		end
	end
	return n
end

local function sortByPriority(list, key)
	local order = {}
	for i, node in list do
		order[node] = i
	end
	table.sort(list, function(a, b)
		local pa, pb = a[key], b[key]
		if pa ~= pb then
			return pa < pb
		end
		return order[a] < order[b]
	end)
end

local function rebuild(self, which)
	local out = {}
	local root = self.root
	if which == 1 then
		self._procDirty = false
		table.clear(self._procEdits)
		self._procEditCount = 0
		self._procGeneration += 1
		self._procStale = 0
		if root and root._np > 0 then
			collectProc(root, out, 0)
		end
		if self._anyPriority then
			sortByPriority(out, "process_priority")
		end
		self._procList = out
		local playOut, pn = {}, 0
		for i = 1, #out do
			local nd = out[i]
			if nd._iproc or not rawget(nd, "_pauseOnly") then
				pn += 1
				playOut[pn] = nd
			end
		end
		self._playProcList = playOut
	elseif which == 2 then
		self._physDirty = false
		table.clear(self._physEdits)
		self._physEditCount = 0
		self._physGeneration += 1
		self._physStale = 0
		if root and root._npp > 0 then
			collectPhys(root, out, 0)
		end
		if self._anyPriority then
			sortByPriority(out, "process_physics_priority")
		end
		self._physList = out
	else
		self._inputDirty = false
		if root and root._ni > 0 then
			collectInput(root, out, 0)
		end
		self._inputList = out
	end
	return out
end

local function applyEdits(self, list, edits, physics)
	if self._anyPriority then return rebuild(self, if physics then 2 else 1) end
	-- A projectile spawning or expiring should not require a walk of the
	-- whole scene. Remove detached entries before comparing tree positions,
	-- including nodes reparented between passes.
	local n = 0
	for i = 1, #list do
		local node = list[i]
		if not edits[node] then
			n += 1
			if n ~= i then list[n] = node end
		end
	end
	for i = n + 1, #list do list[i] = nil end
	for node in edits do
		local active = if physics then node._pproc or node._ipproc else node._proc or node._iproc
		if node._tree == self and active then
			local lo, hi = 1, #list + 1
			while lo < hi do
				local mid = (lo + hi) // 2
				if treeLess(list[mid], node) then lo = mid + 1 else hi = mid end
			end
			table.insert(list, lo, node)
			if physics then
				node._inPhysList = self._physGeneration
			else
				markProcess(node, self)
			end
		end
	end
	-- Also keep _playProcList in sync incrementally so timer/effect edits never
	-- force a full O(N) rebuild of _playProcList in processNodes.
	if not physics and self._playProcList then
		local pl = self._playProcList
		local pn = 0
		for i = 1, #pl do
			local node = pl[i]
			if not edits[node] then
				pn += 1
				if pn ~= i then pl[pn] = node end
			end
		end
		for i = pn + 1, #pl do pl[i] = nil end
		for node in edits do
			if node._tree == self and (node._iproc or (node._proc and not rawget(node, "_pauseOnly"))) then
				local lo, hi = 1, #pl + 1
				while lo < hi do
					local mid = (lo + hi) // 2
					if treeLess(pl[mid], node) then lo = mid + 1 else hi = mid end
				end
				table.insert(pl, lo, node)
			end
		end
	end
	table.clear(edits)
	if physics then
		self._physEditCount = 0
	else
		self._procEditCount = 0
	end
	return list
end

local function processNodes(self, delta)
	local list = self._procList
	if self._procDirty then
		list = rebuild(self, 1)
	elseif self._procEditCount > 0 then
		list = applyEdits(self, list, self._procEdits, false)
	end
	local paused = self.paused
	if not paused then
		local playList = self._playProcList
		if not playList then
			playList = {}
			local pn = 0
			for j = 1, #list do
				local nd = list[j]
				if nd._iproc or not rawget(nd, "_pauseOnly") then
					pn += 1
					playList[pn] = nd
				end
			end
			self._playProcList = playList
		end
		list = playList
	end
	local i, n = 1, #list
	local passId = self._procPass + 1
	self._procPass = passId
	self._inProc = true
	local frames = self._frames
	local throttle = Hooks.distanceThrottle
	local camX, camY = throttle and self._camX, self._camY
	local function run()
		if not paused then
			while i <= n do
				local node = list[i]
				i += 1
				Slice.turn()
				if node._tree == self and rawget(node, "_procSkip") ~= passId then
					local pm = node._pmode
					if pm == 1 or pm == 3 then
						local dt = delta
						if camX and rawget(node, "_throttled") and rawget(node, "_gx") then
							local dx = math.abs(node._gx - camX)
							local dy = math.abs(node._gy - camY)
							if dx > throttle.farX or dy > throttle.farY then
								if (node._id % 6) ~= (frames % 6) then continue end
							elseif dx > throttle.midX or dy > throttle.midY then
								if (node._id % 3) ~= (frames % 3) then continue end
							end
						end
						if node._iproc then
							local sl = rawget(node, "_offSleep")
							if sl and frames < sl and not node._proc then
								node._offAcc = (rawget(node, "_offAcc") or 0) + dt
								continue
							end
							local f = rawget(node, "_iprocFn")
							if f == nil then
								f = node._internal_process
								node._iprocFn = f or false
							end
							if f then
								f(node, dt)
							end
						end
						if node._proc and node._tree == self and not rawget(node, "_pauseOnly") then
							local f = rawget(node, "_procFn")
							if f == nil then
								f = node._process
								node._procFn = f or false
							end
							if f then
								f(node, dt)
							end
						end
					end
				end
			end
			return
		end
		while i <= n do
			local node = list[i]
			i += 1
			if node._tree == self and rawget(node, "_procSkip") ~= passId then
				local pm = node._pmode
				if pm == 2 or pm == 3 then
					if node._iproc then
						node._internal_process(node, delta)
					end
					if node._proc and node._tree == self then
						local f = node._process
						if f then
							f(node, delta)
						end
					end
				end
			end
		end
	end
	while i <= n do
		local ok, err = xpcall(run, onError)
		if not ok then
			reportError(err.msg, err.trace)
		end
	end
	self._inProc = false
end

local function physicsProcessNodes(self, delta)
	local list = self._physList
	if self._physDirty then
		list = rebuild(self, 2)
	elseif self._physEditCount > 0 then
		list = applyEdits(self, list, self._physEdits, true)
	end
	local i, n = 1, #list
	local paused = self.paused
	local passId = self._physPass + 1
	self._physPass = passId
	self._inPhys = true
	local pframes = self._physFrames
	local throttle = Hooks.distanceThrottle
	local camX, camY = throttle and self._camX, self._camY
	local function run()
		if not paused then
			while i <= n do
				local node = list[i]
				i += 1
				Slice.turn()
				if node._tree == self and rawget(node, "_physSkip") ~= passId then
					local pm = node._pmode
					if pm == 1 or pm == 3 then
						local dt = delta
						if camX and rawget(node, "_throttled") and rawget(node, "_gx") then
							local dx = math.abs(node._gx - camX)
							local dy = math.abs(node._gy - camY)
							if dx > throttle.farX or dy > throttle.farY then
								if (node._id % 6) ~= (pframes % 6) then continue end
							elseif dx > throttle.midX or dy > throttle.midY then
								if (node._id % 3) ~= (pframes % 3) then continue end
							end
						end
						if node._ipproc then
							local f = rawget(node, "_ipprocFn")
							if f == nil then
								f = node._internal_physics_process
								node._ipprocFn = f or false
							end
							if f then
								f(node, dt)
							end
						end
						if node._pproc and node._tree == self then
							local f = rawget(node, "_pprocFn")
							if f == nil then
								f = node._physics_process
								node._pprocFn = f or false
							end
							if f then
								f(node, dt)
							end
						end
					end
				end
			end
			return
		end
		while i <= n do
			local node = list[i]
			i += 1
			if node._tree == self and rawget(node, "_physSkip") ~= passId then
				local pm = node._pmode
				if pm == 2 or pm == 3 then
					if node._ipproc then
						node._internal_physics_process(node, delta)
					end
					if node._pproc and node._tree == self then
						local f = node._physics_process
						if f then
							f(node, delta)
						end
					end
				end
			end
		end
	end
	while i <= n do
		local ok, err = xpcall(run, onError)
		if not ok then
			reportError(err.msg, err.trace)
		end
	end
	self._inPhys = false
end

---------------------------------------------------------------------------------------------
-- input
---------------------------------------------------------------------------------------------
local INPUT_STAGES = {
	{ "_inp", "_input" },
	{ "_sinp", "_shortcut_input", "_shortcut_native" },
	{ "_ukinp", "_unhandled_key_input", "_unhandled_key_native" },
	{ "_uinp", "_unhandled_input" },
}

-- One event for one node: its script's method, then what its class does by itself.
local function deliver(root, node, event, method: string, native: string?)
	local f = node[method]
	if f then
		safeCall(f, node, event)
	end
	local own = native and node[native]
	if own and not root._inputHandled and node._tree then
		safeCall(own, node, event)
	end
end

-- Deliver an InputEvent of a window, the root window when none is given: `_input` on every node in reverse tree order, then,
-- each unless it was handled before, the controls (gui/Gui.luau), `_shortcut_input` and the
-- shortcuts of buttons, `_unhandled_key_input` and `_unhandled_input`. A window shown in this one
-- may take the event first; the nodes in it get what goes to that window only.
function SceneTree._dispatch_input(self, event, window)
	local root = window or self.root
	if not root then
		return
	end
	root._inputHandled = false
	Gui.before(root, event)
	if root._windows and Gui.toWindow(root, event) then
		root:set_input_as_handled()
		return
	end
	local separate = window ~= nil or root._windows ~= false
	local list = self._inputDirty and rebuild(self, 3) or self._inputList
	local isKey = event._is_key == true
	local selective = Hooks.selectiveInput
	local selected = selective == nil or selective.event(event) == true
	for s = 1, 4 do
		local stage = INPUT_STAGES[s]
		local flag, method, native = stage[1], stage[2], stage[3]
		if s == 3 and not isKey then
			continue
		end
		if s == 2 and not event._is_shortcut then
			continue
		end
		local last -- controls take shortcuts after all other nodes
		for i = #list, 1, -1 do
			local node = list[i]
			if node._selInput and not selected then
				continue
			end
			if separate and Node.get_window(node) ~= root then
				continue
			end
			if node[flag] and node._tree == self and Node.can_process(node) then
				if s == 2 and node._ctl then
					if node.shortcut_context == nil then
						last = last or {}
						table.insert(last, node)
						continue
					elseif not node:is_focus_owner_in_shortcut_context() then
						continue
					end
				end
				deliver(root, node, event, method, native)
				if root._inputHandled then
					break
				end
			end
		end
		for _, node in last or {} do
			if root._inputHandled then
				break
			end
			if node._tree == self then
				deliver(root, node, event, method, native)
			end
		end
		if s == 1 then
			if root._inputHandled then
				Gui.skipped(root, event)
			else
				Gui.input(root, event)
			end
		end
		if root._inputHandled then
			return
		end
	end
	-- The window gives what is left of the mouse and of fingers to the picking of physics bodies,
	-- which counts as handled.
	if event.position and Class.byName.Input.get_mouse_mode() ~= 2 --[[MOUSE_MODE_CAPTURED]] then
		root._inputHandled = true
	end
end

function SceneTree.set_input_as_handled(self)
	if self.root then
		self.root._inputHandled = true
	end
end

function SceneTree.is_input_handled(self): boolean
	return self.root ~= nil and self.root._inputHandled == true
end

---------------------------------------------------------------------------------------------
-- timers, delete queue
---------------------------------------------------------------------------------------------
function SceneTree.create_timer(self, time: number, processAlways: boolean?, processInPhysics: boolean?, ignoreTimeScale: boolean?)
	local t = SceneTreeTimer.new()
	t.time_left = time
	t._always = processAlways ~= false
	t._physics = processInPhysics == true
	t._ignoreScale = ignoreTimeScale == true
	table.insert(self._timers, t)
	return t
end

local function processTimers(self, delta, physics)
	local timers = self._timers
	local n = #timers
	if n == 0 then
		return
	end
	local keep = {}
	local fired
	for i = 1, n do
		local t = timers[i]
		if t._physics ~= physics or (self.paused and not t._always) then
			keep[#keep + 1] = t
		else
			local d = delta
			if t._ignoreScale and self._timeScale ~= 0 then
				d = delta / self._timeScale
			end
			local left = t.time_left - d
			t.time_left = left
			if left <= 0 then
				fired = fired or {}
				fired[#fired + 1] = t
			else
				keep[#keep + 1] = t
			end
		end
	end
	-- callbacks may create new timers: they are appended to the new list
	self._timers = keep
	if fired then
		for _, t in fired do
			emit(t, "timeout")
		end
	end
end

function SceneTree._queue_delete(self, obj)
	if obj._qfree then
		return
	end
	obj._qfree = true
	local n = self._deleteCount + 1
	self._deleteCount = n
	self._deleteQueue[n] = obj
end

function SceneTree.queue_delete(self, obj)
	SceneTree._queue_delete(self, obj)
end

local function flushDeleteQueue(self)
	local guard = 0
	while self._deleteCount > 0 do
		local queue, n = self._deleteQueue, self._deleteCount
		self._deleteQueue = {}
		self._deleteCount = 0
		for i = 1, n do
			local obj = queue[i]
			if not obj._freed then
				safeCall(obj.free, obj)
			end
		end
		guard += 1
		if guard > 100 then
			break
		end
	end
end

SceneTree._flush_delete_queue = flushDeleteQueue

---------------------------------------------------------------------------------------------
-- scene switching
---------------------------------------------------------------------------------------------
function SceneTree.get_current_scene(self)
	return self.current_scene
end

function SceneTree.unload_current_scene(self)
	local cur = self.current_scene
	if cur and not cur._freed then
		self.current_scene = nil
		local parent = cur._parent
		if parent then
			parent:remove_child(cur)
		end
		cur:free()
	end
end

function SceneTree.change_scene_to_packed(self, packed)
	if packed == nil then
		return 31
	end
	-- Godot 4: the current scene is detached immediately and freed, the new scene is
	-- instantiated at once but added at the end of the frame.
	local cur = self.current_scene
	if cur and not cur._freed then
		self.current_scene = nil
		local parent = cur._parent
		if parent then
			parent:remove_child(cur)
		end
		SceneTree._queue_delete(self, cur)
	end
	local inst = packed:instantiate()
	if inst == nil then
		return 20
	end
	self._pendingScene = inst
	Signal.defer(function()
		if self._pendingScene ~= inst then
			if not inst._freed and not inst._parent then
				inst:free()
			end
			return
		end
		self._pendingScene = nil
		self.root:add_child(inst)
		self.current_scene = inst
		emit(self, "scene_changed")
	end)
	return 0
end

function SceneTree.change_scene_to_file(self, path: string)
	local loader = self._loader
	local packed = loader and loader(path)
	if packed == nil then
		Signal.reportError("change_scene_to_file: cannot load " .. tostring(path), debug.traceback())
		return 19
	end
	return SceneTree.change_scene_to_packed(self, packed)
end

function SceneTree.reload_current_scene(self)
	local cur = self.current_scene
	if not cur then
		return 1
	end
	local path = cur.scene_file_path
	if path == nil or path == "" then
		return 1
	end
	return SceneTree.change_scene_to_file(self, path)
end

---------------------------------------------------------------------------------------------
-- misc API
---------------------------------------------------------------------------------------------
function SceneTree.get_node_count(self): number
	return self._nodeCount
end

function SceneTree.get_frame(self): number
	return self._frames
end

function SceneTree.get_processed_frames(self): number
	return self._frames
end

function SceneTree.is_paused(self): boolean
	return self.paused
end

function SceneTree.set_pause(self, v)
	self.paused = v
end

function SceneTree.quit(self, exitCode: number?)
	self._quit = true
	self._exitCode = exitCode or 0
	local f = self._onQuit
	if f then
		f(exitCode or 0)
	end
end

function SceneTree.has_quit(self): boolean
	return self._quit
end

function SceneTree.get_multiplayer(self, forPath: string?)
	local api = Node._net.tree_api
	return api and api(self, forPath)
end

function SceneTree.set_multiplayer(self, multiplayer, rootPath: string?)
	local set = Node._net.set_tree_api
	if set then
		set(self, multiplayer, rootPath)
	end
end

-- Tweens (scene/Tween.luau fills in the hooks)
SceneTree._tweens = {
	create = function(_tree)
		error("Tween is not loaded", 2)
	end,
	process = function(_tree, _delta: number, _physics: boolean) end,
	all = function(_tree)
		return {}
	end,
}

function SceneTree.create_tween(self)
	return SceneTree._tweens.create(self)
end

function SceneTree.get_processed_tweens(self)
	return Array.from(SceneTree._tweens.all(self))
end

function SceneTree.set_auto_accept_quit(self, v)
	self.auto_accept_quit = v
end

function SceneTree.is_debugging_collisions_hint(_self): boolean
	return false
end

---------------------------------------------------------------------------------------------
-- main loop
---------------------------------------------------------------------------------------------
-- One fixed physics step.
function SceneTree._physics_step(self)
	local step = 1 / SceneTree.PHYSICS_FPS
	local scaled = step * self._timeScale
	local physics = self._physics
	self._inPhysics = true
	self._physFrames += 1 -- Godot counts the step that is running (main.cpp Main::iteration)
	self._physicsDelta = scaled
	if physics then
		safeCall(physics.flush_queries, physics)
	end
	local flushTransforms = self._flush_transforms
	flushTransforms()
	emit(self, "physics_frame")
	flushGroup()
	physicsProcessNodes(self, scaled)
	flushGroup()
	flushDeferred()
	processTimers(self, scaled, true)
	SceneTree._tweens.process(self, scaled, true)
	flushTransforms()
	flushDeleteQueue(self)
	if physics then
		safeCall(physics.step, physics, scaled)
	end
	flushDeferred()
	self._inPhysics = false
end

-- One idle frame (`delta` = unscaled seconds since the previous idle frame).
function SceneTree._process_step(self, delta: number)
	local scaled = delta * self._timeScale
	self._processDelta = scaled
	local flushTransforms = self._flush_transforms
	emit(self, "process_frame")
	flushDeferred()
	flushTransforms()
	flushGroup()
	processNodes(self, scaled)
	flushGroup()
	flushDeferred()
	flushTransforms()
	processTimers(self, scaled, false)
	SceneTree._tweens.process(self, scaled, false)
	flushTransforms()
	flushDeleteQueue(self)
	flushDeferred()
	self._frames += 1
end

-- Advance the game by `delta` real seconds: 0..8 physics steps then one idle frame.
-- Returns the number of physics steps performed.
function SceneTree._iterate(self, delta: number): number
	local step = 1 / SceneTree.PHYSICS_FPS
	if delta < 0 then
		delta = 0
	end
	-- Heartbeat can deliver a short frame followed by a long one. Keep one
	-- tick through ordinary jitter, but carry the signed error so sustained
	-- rates below or above 60 Hz still advance by the actual elapsed time.
	local acc = self._accum + delta
	local steps = math.max(0, math.floor(acc / step + 0.5 + 1e-6))
	if math.abs(delta - step) < step * 0.5 and math.abs(acc - step) < step * 0.75 then
		steps = 1
	end
	if steps > SceneTree.MAX_PHYSICS_STEPS then
		steps = SceneTree.MAX_PHYSICS_STEPS
		acc = 0
	else
		acc -= steps * step
	end
	self._accum = acc
	for _ = 1, steps do
		SceneTree._physics_step(self)
		if self._quit then
			return steps
		end
	end
	SceneTree._process_step(self, delta)
	return steps
end

function SceneTree.is_in_physics_frame(self): boolean
	return self._inPhysics
end

SceneTree.SceneTreeTimer = SceneTreeTimer
SceneTree.MainLoop = MainLoop

return SceneTree
