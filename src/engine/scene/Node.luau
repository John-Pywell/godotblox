--!nonstrict
--!native
-- Node: scene tree membership, lifecycle callbacks, groups, paths, processing flags.
--
-- Internal instance fields (all prefixed with `_`):
--   _parent, _children (1-based Lua array), _cmap (name -> child), _idx (index in parent),
--   _tree (SceneTree while inside the tree), _depth, _groups (set), _uniq (unique-name map, on
--   scene roots), _pmode (resolved process mode), _proc/_pproc (script processing enabled),
--   _iproc/_ipproc (internal processing), _inp/_uinp/_ukinp/_sinp (input callbacks enabled),
--   _np/_npp/_ni/_nc (number of processing / physics-processing / input nodes and canvas items in
--   this subtree),
--   _rn (ready notified), _rd (ready done once), _qfree (queued for deletion)
--
-- Native subclasses hook into the lifecycle by overriding `_enter_native`, `_ready_native`,
-- `_exit_native`, `_parented`, `_added` (to a parent, and in its tree if it has one),
-- `_unparented`, `_predelete`, `_internal_process(delta)` and `_internal_physics_process(delta)`,
-- and `_post_enter_native`, which is called each time a node and its children have entered the
-- tree, just before `_ready` when that is due. An override must call the parent's version
-- explicitly (`Node2D._enter_native(self)`): classes are flat, so there is no automatic chaining.

local Class = require("../core/Class")
local Signal = require("../core/Signal")
local Hooks = require("../core/Hooks")
local Variant = require("../core/Variant")
local Array = require("../core/Array")
local Slice = require("../core/Slice")
local Str = require("../core/Str")
local ObjectModule = require("./Object")

local Object = ObjectModule.Object
local classOf = Class.classOf
local setp = Variant.setp
local safeCall = Signal.safeCall

local Node = Class.native("Node", Object)

Node.NOTIFICATION_ENTER_TREE = 10
Node.NOTIFICATION_EXIT_TREE = 11
Node.NOTIFICATION_READY = 13
Node.NOTIFICATION_PAUSED = 14
Node.NOTIFICATION_UNPAUSED = 15
Node.NOTIFICATION_PHYSICS_PROCESS = 16
Node.NOTIFICATION_PROCESS = 17
Node.NOTIFICATION_PARENTED = 18
Node.NOTIFICATION_UNPARENTED = 19
Node.PROCESS_MODE_INHERIT = 0
Node.PROCESS_MODE_PAUSABLE = 1
Node.PROCESS_MODE_WHEN_PAUSED = 2
Node.PROCESS_MODE_ALWAYS = 3
Node.PROCESS_MODE_DISABLED = 4
Node.DUPLICATE_SIGNALS = 1
Node.DUPLICATE_GROUPS = 2
Node.DUPLICATE_SCRIPTS = 4
Node.DUPLICATE_USE_INSTANTIATION = 8

Class.signal(Node, "ready")
Class.signal(Node, "renamed")
Class.signal(Node, "tree_entered")
Class.signal(Node, "tree_exiting")
Class.signal(Node, "tree_exited")
Class.signal(Node, "child_entered_tree")
Class.signal(Node, "child_exiting_tree")
Class.signal(Node, "child_order_changed")
Class.signal(Node, "replacing_by")
Class.signal(Node, "editor_description_changed")

-- class-level defaults of the internal state
Node._parent = nil
Node._tree = nil
Node._idx = 0
Node._depth = 0
Node._pmode = 1
Node._proc = false
Node._pproc = false
Node._iproc = false
Node._ipproc = false
Node._inp = false
Node._uinp = false
Node._ukinp = false
Node._sinp = false
Node._np = 0
Node._npp = 0
Node._ni = 0
Node._nc = 0
Node._rn = false
Node._rd = false

Node._theTree = nil -- the SceneTree singleton (set by SceneTree)
local uniqueCounter = 0

function Node.__init(self)
	self._children = {}
	self._cmap = {}
end

local function emit(self, name, ...)
	local s = rawget(self, name)
	if s ~= nil then
		s:emit(...)
	end
end

local noop = function() end
local TRANSLATION_CHANGED = 2010 -- MainLoop.NOTIFICATION_TRANSLATION_CHANGED
Node._front = 0
Node._back = 0
Node._enter_native = noop
Node._ready_native = noop
Node._exit_native = noop
Node._parented = noop
Node._added = noop
Node._unparented = noop

---------------------------------------------------------------------------------------------
-- properties
---------------------------------------------------------------------------------------------
-- Node::_generate_serial_child_name (no name/number separator): "Enemy" -> "Enemy2",
-- "Enemy3" -> "Enemy4", keeping zero padding ("Item007" -> "Item008").
local function serialName(cmap, name: string): string
	if cmap[name] == nil then
		return name
	end
	local base, nums = string.match(name, "^(.-)(%d*)$")
	if nums == "" then
		nums = "2"
	end
	while true do
		local attempt = base .. nums
		if cmap[attempt] == nil then
			return attempt
		end
		local nxt = tostring(tonumber(nums) + 1)
		nums = string.rep("0", #nums - #nxt) .. nxt
	end
end

Class.prop(Node, "name", "", function(self, v)
	v = tostring(v)
	local old = self.name
	if old == v then
		return
	end
	local parent = self._parent
	if parent then
		local cmap = parent._cmap
		if cmap[v] ~= nil then
			-- set_name validates with force_human_readable
			v = serialName(cmap, v)
		end
		if cmap[old] == self then
			cmap[old] = nil
		end
		cmap[v] = self
	end
	self.name = v
	if self.unique_name_in_owner then
		local owner = self.owner
		if owner then
			local u = rawget(owner, "_uniq")
			if not u then
				u = {}
				owner._uniq = u
			end
			if u[old] == self then
				u[old] = nil
			end
			u[v] = self
		end
	end
	emit(self, "renamed")
	local tree = self._tree
	if tree then
		emit(tree, "node_renamed", self)
	end
end)

Class.prop(Node, "owner", nil)
Class.prop(Node, "scene_file_path", "")
Class.prop(Node, "process_priority", 0, function(self, p)
	self.process_priority = p
	local tree = self._tree
	if tree then
		tree._procDirty = true
		tree._anyPriority = true
	end
end)
Class.prop(Node, "process_physics_priority", 0, function(self, p)
	self.process_physics_priority = p
	local tree = self._tree
	if tree then
		tree._physDirty = true
		tree._anyPriority = true
	end
end)
Class.prop(Node, "editor_description", "")

-- AutoTranslateMode: whether the engine translates what the node shows. INHERIT asks the nodes
-- above, and the tree's root always translates.
Class.prop(Node, "auto_translate_mode", 0, function(self, mode)
	if self.auto_translate_mode ~= mode then
		self.auto_translate_mode = mode
		Node.propagate_notification(self, TRANSLATION_CHANGED)
	end
end)

function Node.can_auto_translate(self): boolean
	local n = self
	while n do
		local mode = n.auto_translate_mode
		if mode ~= 0 then
			return mode == 1
		end
		n = n._parent
	end
	return true
end

function Node.atr(self, message, context)
	return if Node.can_auto_translate(self) then self:tr(message, context) else message
end

function Node.atr_n(self, message, plural, n: number, context)
	if Node.can_auto_translate(self) then
		return self:tr_n(message, plural, n, context)
	end
	return if n == 1 then message else plural
end

Class.prop(Node, "physics_interpolation_mode", 0)

local function resolveProcessMode(node)
	local pm = node.process_mode
	if pm == 0 then
		local parent = node._parent
		pm = parent and parent._pmode or 1
	end
	-- Player state changes close menus even during ordinary movement.
	-- Attached children already inherit this effective mode, so an unchanged
	-- assignment must not visit every object under a large y-sorted parent.
	if node._tree and node._pmode == pm then return end
	if node._pmode ~= pm then
		node._pmode = pm
		if node._tree and node._processModeChanged then node:_processModeChanged() end
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c.process_mode == 0 then
			resolveProcessMode(c)
		end
	end
end

Class.prop(Node, "process_mode", 0, function(self, v)
	self.process_mode = v
	resolveProcessMode(self)
end)

Class.prop(Node, "unique_name_in_owner", false, function(self, v)
	self.unique_name_in_owner = v
	local owner = self.owner
	if owner then
		local u = rawget(owner, "_uniq")
		if not u then
			u = {}
			owner._uniq = u
		end
		u[self.name] = v and self or nil
	end
end)

function Node.is_unique_name_in_owner(self): boolean
	return self.unique_name_in_owner
end

---------------------------------------------------------------------------------------------
-- processing flags
---------------------------------------------------------------------------------------------
local function bump(node, key, d)
	while node do
		node[key] += d
		node = node._parent
	end
end

-- Stage edits until the next process pass. A large scene change still uses
-- the linear tree walk, without retaining every node in a pending set.
local function queueProcessEdit(tree, node)
	if tree._procDirty then return end
	local edits = tree._procEdits
	if not edits[node] then
		edits[node] = true
		tree._procEditCount += 1
		if tree._procEditCount > 12 then tree._procDirty = true end
	end
end

local function queuePhysicsEdit(tree, node)
	if tree._physDirty then return end
	local edits = tree._physEdits
	if not edits[node] then
		edits[node] = true
		tree._physEditCount += 1
		if tree._physEditCount > 12 then tree._physDirty = true end
	end
end

local function setFlag(self, flag, other, countKey, dirtyKey, enable)
	enable = enable and true or false
	if self[flag] == enable then
		return
	end
	local was = self[flag] or self[other]
	self[flag] = enable
	local now = enable or self[other]
	if was ~= now then
		bump(self, countKey, now and 1 or -1)
		local tree = self._tree
		if tree then
			if dirtyKey == "_procDirty" then
				if not now then
					if tree._inProc then
						self._procOffPass = tree._procPass
					end
					tree._procStale += 1
					if tree._procStale > 64 then
						tree._procDirty = true
					end
				elseif self._inProcList == tree._procGeneration then
					if tree._inProc and self._procOffPass ~= tree._procPass then
						self._procSkip = tree._procPass
					end
					if tree._procStale > 0 then
						tree._procStale -= 1
					end
				else
					queueProcessEdit(tree, self)
				end
			else
				if not now then
					if tree._inPhys then
						self._physOffPass = tree._physPass
					end
					tree._physStale += 1
					if tree._physStale > 64 then
						tree._physDirty = true
					end
				elseif self._inPhysList == tree._physGeneration then
					if tree._inPhys and self._physOffPass ~= tree._physPass then
						self._physSkip = tree._physPass
					end
					if tree._physStale > 0 then
						tree._physStale -= 1
					end
				else
					queuePhysicsEdit(tree, self)
				end
			end
		end
	end
end

function Node.set_process(self, enable)
	setFlag(self, "_proc", "_iproc", "_np", "_procDirty", enable)
end

function Node.set_process_internal(self, enable)
	setFlag(self, "_iproc", "_proc", "_np", "_procDirty", enable)
end

function Node.set_physics_process(self, enable)
	setFlag(self, "_pproc", "_ipproc", "_npp", "_physDirty", enable)
end

function Node.set_physics_process_internal(self, enable)
	setFlag(self, "_ipproc", "_pproc", "_npp", "_physDirty", enable)
end

local function inputCount(self)
	return (self._inp or self._uinp or self._ukinp or self._sinp) and 1 or 0
end

local function setInputFlag(self, flag, enable)
	enable = enable and true or false
	if self[flag] == enable then
		return
	end
	local was = inputCount(self)
	self[flag] = enable
	local now = inputCount(self)
	if was ~= now then
		bump(self, "_ni", now - was)
	end
	local tree = self._tree
	if tree then
		tree._inputDirty = true
	end
end

function Node.set_process_input(self, enable)
	setInputFlag(self, "_inp", enable)
end

function Node.set_process_unhandled_input(self, enable)
	setInputFlag(self, "_uinp", enable)
end

function Node.set_process_unhandled_key_input(self, enable)
	setInputFlag(self, "_ukinp", enable)
end

function Node.set_process_shortcut_input(self, enable)
	setInputFlag(self, "_sinp", enable)
end

function Node.is_processing(self): boolean
	return self._proc
end

function Node.is_physics_processing(self): boolean
	return self._pproc
end

function Node.is_processing_internal(self): boolean
	return self._iproc
end

function Node.is_physics_processing_internal(self): boolean
	return self._ipproc
end

function Node.is_processing_shortcut_input(self): boolean
	return self._sinp
end

function Node.is_processing_input(self): boolean
	return self._inp
end

function Node.is_processing_unhandled_input(self): boolean
	return self._uinp
end

function Node.is_processing_unhandled_key_input(self): boolean
	return self._ukinp
end

function Node.can_process(self): boolean
	local tree = self._tree
	if not tree then
		return false
	end
	local pm = self._pmode
	if pm == 4 then
		return false
	elseif pm == 3 then
		return true
	end
	if tree.paused then
		return pm == 2
	end
	return pm == 1
end

-- Nodes are drawn where the last physics step left them: there is nothing to start anew.
function Node.reset_physics_interpolation(_self) end

function Node.get_process_delta_time(self): number
	local tree = self._tree or Node._theTree
	return tree and tree._processDelta or 0
end

function Node.get_physics_process_delta_time(self): number
	local tree = self._tree or Node._theTree
	return tree and tree._physicsDelta or (1 / 60)
end

function Node.set_process_mode(self, m)
	setp(self, "process_mode", m)
end

function Node.get_process_mode(self)
	return self.process_mode
end

---------------------------------------------------------------------------------------------
-- tree enter / ready / exit
---------------------------------------------------------------------------------------------
local function propagateEnter(node, tree, depth)
	Slice.turn()
	node._tree = tree
	node._depth = depth
	local pm = node.process_mode
	if pm == 0 then
		local parent = node._parent
		node._pmode = parent and parent._pmode or 1
	else
		node._pmode = pm
	end
	local groups = rawget(node, "_groups")
	if groups then
		for g in groups do
			tree:_group_add(g, node)
		end
	end
	tree._nodeCount += 1
	if node._proc or node._iproc then queueProcessEdit(tree, node) end
	if node._pproc or node._ipproc then queuePhysicsEdit(tree, node) end
	node:_enter_native()
	local f = node._enter_tree
	if f then
		safeCall(f, node)
	end
	emit(node, "tree_entered")
	emit(tree, "node_added", node)
	local parent = node._parent
	if parent then
		emit(parent, "child_entered_tree", node)
	end
	local ch = node._children
	local i = 1
	while i <= #ch do
		local c = ch[i]
		if c._tree ~= tree then
			propagateEnter(c, tree, depth + 1)
		end
		i += 1
	end
end

local function propagateReady(node)
	Slice.turn()
	node._rn = true
	local ch = node._children
	local i = 1
	while i <= #ch do
		propagateReady(ch[i])
		i += 1
	end
	if (node._ctl or node._notification) and node.auto_translate_mode ~= 2 then
		Object.notification(node, TRANSLATION_CHANGED)
	end
	local entered = node._post_enter_native
	if entered then
		entered(node)
	end
	if not node._rd then
		node._rd = true
		if node._input then
			Node.set_process_input(node, true)
		end
		if node._unhandled_input then
			Node.set_process_unhandled_input(node, true)
		end
		if node._unhandled_key_input then
			Node.set_process_unhandled_key_input(node, true)
		end
		if node._shortcut_input then
			Node.set_process_shortcut_input(node, true)
		end
		if node._process then
			Node.set_process(node, true)
		end
		if node._physics_process then
			Node.set_physics_process(node, true)
		end
		local onreadys = classOf(node).__onreadys
		for j = 1, #onreadys do
			safeCall(onreadys[j], node)
		end
		node:_ready_native()
		local f = node._ready
		if f then
			safeCall(f, node)
		end
		emit(node, "ready")
	end
end

local function propagateExit(node, tree)
	local ch = node._children
	for i = #ch, 1, -1 do
		local c = ch[i]
		if c and c._tree == tree then
			propagateExit(c, tree)
		end
	end
	local f = node._exit_tree
	if f then
		safeCall(f, node)
	end
	emit(node, "tree_exiting")
	node:_exit_native()
	emit(tree, "node_removed", node)
	local parent = node._parent
	if parent then
		emit(parent, "child_exiting_tree", node)
	end
	local groups = rawget(node, "_groups")
	if groups then
		for g in groups do
			tree:_group_remove(g, node)
		end
	end
	if node._inProcList == tree._procGeneration then queueProcessEdit(tree, node) end
	if node._inPhysList == tree._physGeneration then queuePhysicsEdit(tree, node) end
	node._tree = nil
	node._rn = false
	node._inProcList = nil
	node._inPhysList = nil
	tree._nodeCount -= 1
end

local function propagateAfterExit(node)
	local ch = node._children
	for i = #ch, 1, -1 do
		local c = ch[i]
		if c then
			propagateAfterExit(c)
		end
	end
	emit(node, "tree_exited")
end

Node._propagateEnter = propagateEnter
Node._propagateReady = propagateReady

local function markTreeDirty(tree, child)
	if child._ni > 0 then
		tree._inputDirty = true
	end
	tree._structVersion += 1
end

---------------------------------------------------------------------------------------------
-- children
---------------------------------------------------------------------------------------------
-- Subtree bounds are cached by the renderer in world space. Stop at the
-- first uncached ancestor (or a branch with no finite bound).
function Node._invalidateBounds(node)
	while node and node._drawBounds do
		node._drawBounds = nil
		local p = node._parent
		if node._pruned and p then
			-- A moved child might still be far from the camera. Recheck just
			-- this child before discarding a large container's visibility list.
			local list=p._drawChildren
			if list then
				if not list.changed then list.changed={} end
				list.changed[node]=true
			end
			node._pruned = nil
		end
		node = p
	end
end

-- `internal` (InternalMode) puts a child a class makes for itself in front of (1) or behind (2) the
-- children scripts see: `_front` and `_back` count them.
function Node.add_child(self, child, _force_readable_name, internal)
	if child == nil then
		error("add_child: child is null", 2)
	end
	if child._parent ~= nil then
		error("Can't add child '" .. tostring(child.name) .. "' to '" .. tostring(self.name) .. "', already has a parent '" .. tostring(child._parent.name) .. "'.", 2)
	end
	if child == self then
		error("Can't add child '" .. tostring(child.name) .. "' to itself.", 2)
	end
	local cmap = self._cmap
	local name = child.name
	if name == "" then
		if _force_readable_name then
			name = serialName(cmap, Class.nativeName(classOf(child)))
		else
			uniqueCounter += 1
			name = "@" .. Class.nativeName(classOf(child)) .. "@" .. tostring(uniqueCounter)
		end
		child.name = name
	elseif cmap[name] ~= nil then
		if _force_readable_name then
			name = serialName(cmap, name)
		else
			-- Node::_validate_child_name names a clash after the class, not the node
			uniqueCounter += 1
			name = "@" .. Class.nativeName(classOf(child)) .. "@" .. tostring(uniqueCounter)
		end
		child.name = name
	end
	local children = self._children
	local n = #children + 1
	if internal == 1 or internal == 2 then
		child._internal = internal
		if internal == 1 then
			self._front += 1
			n = self._front
		else
			self._back += 1
		end
	else
		n -= self._back
	end
	table.insert(children, n, child)
	for i = n, #children do
		children[i]._idx = i
	end
	cmap[name] = child
	child._parent = self
	if rawget(child, "show_behind_parent") then
		self._hasBehind = true
	end
	if child._np > 0 then
		bump(self, "_np", child._np)
	end
	if child._npp > 0 then
		bump(self, "_npp", child._npp)
	end
	if child._ni > 0 then
		bump(self, "_ni", child._ni)
	end
	if child._nc > 0 then
		bump(self, "_nc", child._nc)
	end
	local dc = self._drawChildren
	if dc then
		child._pruned = nil
		if n == #children then
			dc[#dc + 1] = child
		else
			self._drawChildren = nil
		end
	end
	Node._invalidateBounds(if self._is_canvas_item then self else self._parent)
	child:_parented()
	local tree = self._tree
	if tree then
		markTreeDirty(tree, child)
		-- A platform resource read can suspend a scene change in a signal
		-- coroutine. Physics must not see partially initialized siblings.
		tree._attaching = (tree._attaching or 0) + 1
		propagateEnter(child, tree, self._depth + 1)
		if self._rn then
			propagateReady(child)
		end
		tree._attaching -= 1
	end
	child:_added()
	emit(self, "child_order_changed")
end

function Node.add_sibling(self, sibling, force_readable_name)
	local parent = self._parent
	Node.add_child(parent, sibling, force_readable_name)
	Node.move_child(parent, sibling, Node.get_index(self) + 1)
end

function Node.remove_child(self, child)
	if child == nil or child._parent ~= self then
		error("remove_child: node is not a child of '" .. tostring(self.name) .. "'", 2)
	end
	local tree = self._tree
	if tree and child._tree == tree then
		markTreeDirty(tree, child)
		propagateExit(child, tree)
	end
	local dc = self._drawChildren
	if dc then
		if dc.changed then
			dc.changed[child] = nil
		end
		if child._pruned then
			child._pruned = nil
		else
			for i = #dc, 1, -1 do
				if dc[i] == child then
					table.remove(dc, i)
					break
				end
			end
		end
	end
	Node._invalidateBounds(self)
	child:_unparented()
	local children = self._children
	local idx = child._idx
	table.remove(children, idx)
	for i = idx, #children do
		children[i]._idx = i
	end
	local internal = child._internal
	if internal then
		if internal == 1 then
			self._front -= 1
		else
			self._back -= 1
		end
		child._internal = nil
	end
	local cmap = self._cmap
	if cmap[child.name] == child then
		cmap[child.name] = nil
	end
	child._parent = nil
	child._idx = 0
	if child._np > 0 then
		bump(self, "_np", -child._np)
	end
	if child._npp > 0 then
		bump(self, "_npp", -child._npp)
	end
	if child._ni > 0 then
		bump(self, "_ni", -child._ni)
	end
	if child._nc > 0 then
		bump(self, "_nc", -child._nc)
	end
	emit(self, "child_order_changed")
	if tree then
		propagateAfterExit(child)
	end
end

function Node.move_child(self, child, to_index: number)
	self._drawChildren = nil
	local children = self._children
	-- the children the index counts: those scripts see, or the internal ones on the child's side
	local internal = child._internal
	local first = if internal == 1 then 0 elseif internal == 2 then #children - self._back else self._front
	local n = if internal == 1 then self._front elseif internal == 2 then self._back else #children - self._front - self._back
	if to_index < 0 then
		to_index = n + to_index
	end
	local target = first + math.clamp(to_index + 1, 1, n)
	local from = child._idx
	if from == target then
		return
	end
	table.remove(children, from)
	table.insert(children, target, child)
	local a, b = math.min(from, target), math.max(from, target)
	for i = a, b do
		children[i]._idx = i
	end
	local tree = self._tree
	if tree then
		tree._procDirty = true
		tree._physDirty = true
		tree._inputDirty = true
		tree._structVersion += 1
		tree:_groups_dirty()
	end
	local moved = child._moved_in_parent
	if moved then
		moved(child)
	end
	emit(self, "child_order_changed")
end

function Node.move_to_front(self)
	local parent = self._parent
	if parent then
		Node.move_child(parent, self, -1)
	end
end

function Node.get_child_count(self, include_internal): number
	local n = #self._children
	return if include_internal then n else n - self._front - self._back
end

function Node.get_child(self, index: number, include_internal)
	local children = self._children
	local first = if include_internal then 0 else self._front
	local n = if include_internal then #children else #children - first - self._back
	if index < 0 then
		index = n + index
	end
	return if index >= 0 and index < n then children[first + index + 1] else nil
end

function Node.get_children(self, include_internal)
	local children = self._children
	local first = if include_internal then 0 else self._front
	local n = if include_internal then #children else #children - first - self._back
	local out = table.create(n)
	for i = 1, n do
		out[i - 1] = children[first + i]
	end
	out.n = n
	return Array.wrap(out)
end

function Node.get_parent(self)
	return self._parent
end

function Node.get_index(self, include_internal): number
	local p = self._parent
	if include_internal or not p or self._internal then
		return self._idx - 1
	end
	return self._idx - 1 - p._front
end

function Node.get_tree(self)
	return self._tree
end

function Node.is_inside_tree(self): boolean
	return self._tree ~= nil
end

function Node.is_node_ready(self): boolean
	return self._rd and self._tree ~= nil
end

function Node.request_ready(self)
	self._rd = false
end

function Node.get_owner(self)
	return self.owner
end

function Node.get_name(self): string
	return self.name
end

function Node.is_ancestor_of(self, node): boolean
	local p = node and node._parent
	while p do
		if p == self then
			return true
		end
		p = p._parent
	end
	return false
end

-- Tree order comparison (true when `a` comes before `b` in a depth-first walk).
local function treeLess(a, b): boolean
	if a == b then
		return false
	end
	local da, db = a._depth, b._depth
	local x, y = a, b
	while da > db do
		x = x._parent
		da -= 1
		if x == b then
			return false
		end
	end
	while db > da do
		y = y._parent
		db -= 1
		if y == a then
			return true
		end
	end
	local px, py = x._parent, y._parent
	while px ~= py do
		x, y = px, py
		px, py = x._parent, y._parent
		if px == nil or py == nil then
			return false
		end
	end
	return x._idx < y._idx
end
Node._treeLess = treeLess

function Node.is_greater_than(self, node): boolean
	return treeLess(node, self)
end

function Node.reparent(self, new_parent, keep_global_transform)
	local old = self._parent
	if old == new_parent then
		return
	end
	local keep = keep_global_transform ~= false
	local gt
	if keep and self.__getters.global_transform then
		gt = self:get_global_transform()
	end
	if old then
		Node.remove_child(old, self)
	end
	Node.add_child(new_parent, self)
	if gt then
		self:set_global_transform(gt)
	end
end

function Node.replace_by(self, node, _keep_groups)
	local parent = self._parent
	local idx = self._idx - 1
	if parent then
		Node.remove_child(parent, self)
	end
	local children = self._children
	while #children > 0 do
		local c = children[1]
		Node.remove_child(self, c)
		Node.add_child(node, c)
	end
	if parent then
		Node.add_child(parent, node)
		Node.move_child(parent, node, idx)
	end
end

---------------------------------------------------------------------------------------------
-- paths
---------------------------------------------------------------------------------------------
local pathCache = {}

local function splitPath(path: string)
	local c = pathCache[path]
	if c then
		return c
	end
	local nodePart = path
	local colon = string.find(path, ":", 1, true)
	if colon then
		nodePart = string.sub(path, 1, colon - 1)
	end
	local parts = {}
	for part in string.gmatch(nodePart, "[^/]+") do
		table.insert(parts, part)
	end
	c = { parts = parts, absolute = string.sub(nodePart, 1, 1) == "/", n = #parts, sub = colon and string.sub(path, colon + 1) or nil }
	pathCache[path] = c
	return c
end
Node._splitPath = splitPath

local function findUnique(cur, name)
	local u = rawget(cur, "_uniq")
	local n = u and u[name]
	if n then
		return n
	end
	local owner = cur.owner
	if owner then
		u = rawget(owner, "_uniq")
		return u and u[name]
	end
	return nil
end

local function getNodeOrNull(self, path)
	local direct = self._cmap[path]
	if direct then
		return direct
	end
	if path == nil or path == "" then
		return nil
	end
	local sp = splitPath(path)
	local parts = sp.parts
	local cur = self
	local first = 1
	if sp.absolute then
		local tree = self._tree or Node._theTree
		if not tree then
			return nil
		end
		cur = tree.root
		if sp.n == 0 then
			return cur
		end
		if parts[1] ~= cur.name then
			return nil
		end
		first = 2
	end
	for i = first, sp.n do
		local part = parts[i]
		if part == "." then
			-- stay
		elseif part == ".." then
			cur = cur._parent
		elseif string.byte(part, 1) == 37 then -- %Unique
			cur = findUnique(cur, string.sub(part, 2))
		else
			cur = cur._cmap[part]
		end
		if cur == nil then
			return nil
		end
	end
	return cur
end

Node.get_node_or_null = getNodeOrNull

local warned = {}

function Node.get_node(self, path)
	local n = getNodeOrNull(self, path)
	if n == nil then
		local key = tostring(path)
		if not warned[key] then
			warned[key] = true
			Signal.reportError('Node not found: "' .. key .. '" (relative to "' .. Node.get_path(self) .. '").', debug.traceback("", 2))
		end
	end
	return n
end

function Node.has_node(self, path): boolean
	return getNodeOrNull(self, path) ~= nil
end

function Node.get_node_and_resource(self, path)
	local sp = splitPath(path)
	local node = getNodeOrNull(self, path)
	local out = Array.new()
	out:append(node)
	out:append(nil)
	out:append(sp.sub or "")
	return out
end

function Node.get_path(self): string
	local parts = {}
	local n = self
	while n do
		table.insert(parts, 1, n.name)
		n = n._parent
	end
	if self._tree then
		return "/" .. table.concat(parts, "/")
	end
	return table.concat(parts, "/")
end

function Node.get_path_to(self, node, _use_unique_path): string
	if node == self then
		return "."
	end
	-- collect ancestors of self
	local depthOf = {}
	local n = self
	local d = 0
	while n do
		depthOf[n] = d
		n = n._parent
		d += 1
	end
	local down = {}
	n = node
	while n and depthOf[n] == nil do
		table.insert(down, 1, n.name)
		n = n._parent
	end
	if n == nil then
		return ""
	end
	local parts = {}
	for _ = 1, depthOf[n] do
		table.insert(parts, "..")
	end
	for _, name in down do
		table.insert(parts, name)
	end
	return table.concat(parts, "/")
end

local function nameMatches(name: string, pattern: string): boolean
	if string.find(pattern, "[%*%?]") then
		return Str.match(name, pattern)
	end
	return name == pattern
end

function Node.find_child(self, pattern: string, recursive, owned)
	if recursive == nil then
		recursive = true
	end
	if owned == nil then
		owned = true
	end
	local ch = self._children
	for i = 1, #ch do
		local c = ch[i]
		if (not owned or c.owner ~= nil) and nameMatches(c.name, pattern) then
			return c
		end
		if recursive then
			local r = Node.find_child(c, pattern, true, owned)
			if r then
				return r
			end
		end
	end
	return nil
end

function Node.find_children(self, pattern: string, type_: string?, recursive, owned)
	if recursive == nil then
		recursive = true
	end
	if owned == nil then
		owned = true
	end
	local out = Array.new()
	local function walk(node)
		local ch = node._children
		for i = 1, #ch do
			local c = ch[i]
			if (not owned or c.owner ~= nil) and nameMatches(c.name, pattern) and (type_ == nil or type_ == "" or Object.is_class(c, type_)) then
				out:append(c)
			end
			if recursive then
				walk(c)
			end
		end
	end
	walk(self)
	return out
end

function Node.find_parent(self, pattern: string)
	local p = self._parent
	while p do
		if nameMatches(p.name, pattern) then
			return p
		end
		p = p._parent
	end
	return nil
end

---------------------------------------------------------------------------------------------
-- groups
---------------------------------------------------------------------------------------------
function Node.add_to_group(self, group: string, _persistent)
	local groups = rawget(self, "_groups")
	if not groups then
		groups = {}
		self._groups = groups
	end
	if groups[group] then
		return
	end
	groups[group] = true
	local throttle = Hooks.distanceThrottle
	if throttle and group == throttle.group then self._throttled = true end
	local tree = self._tree
	if tree then
		tree:_group_add(group, self)
	end
end

function Node.remove_from_group(self, group: string)
	local groups = rawget(self, "_groups")
	if not groups or not groups[group] then
		return
	end
	groups[group] = nil
	local tree = self._tree
	if tree then
		tree:_group_remove(group, self)
	end
end

function Node.is_in_group(self, group: string): boolean
	local groups = rawget(self, "_groups")
	return groups ~= nil and groups[group] == true
end

function Node.get_groups(self)
	local out = Array.new()
	local groups = rawget(self, "_groups")
	if groups then
		for g in groups do
			out:append(g)
		end
	end
	return out
end

---------------------------------------------------------------------------------------------
-- deletion
---------------------------------------------------------------------------------------------
local function freeSubtree(node)
	local ch = node._children
	for i = #ch, 1, -1 do
		local c = ch[i]
		ch[i] = nil
		c._parent = nil
		freeSubtree(c)
	end
	if not rawget(node, "_freed") then
		local n = node._notification
		if n then
			n(node, 1)
		end
		local pd = node._predelete
		if pd then
			pd(node)
		end
		-- A pending callback may retain a deleted node. Release the scene
		-- graph and renderer caches, leaving script fields intact for awaits
		-- that were already queued during tree_exiting.
		table.clear(node._cmap)
		node.owner, node._uniq = nil, nil
		node._drawChildren, node._ysort, node._ysr = nil, nil, nil
		node._rc, node._displayPose = nil, nil
		node._freed = true
	end
end

function Node.free(self)
	if rawget(self, "_freed") then
		return
	end
	local parent = self._parent
	if parent then
		Node.remove_child(parent, self)
	end
	freeSubtree(self)
end

function Node.queue_free(self)
	if rawget(self, "_qfree") or rawget(self, "_freed") then
		return
	end
	local tree = self._tree or Node._theTree
	if tree then
		tree:_queue_delete(self) -- marks the node (_qfree) and deletes it at the end of the frame
	else
		self._qfree = true
		Node.free(self)
	end
end

---------------------------------------------------------------------------------------------
-- misc
---------------------------------------------------------------------------------------------
function Node.propagate_call(self, method: string, args, parent_first)
	local f = self[method]
	local list = args and Array.to_list(args) or {}
	local n = args and args.n or 0
	if parent_first and f then
		f(self, table.unpack(list, 1, n))
	end
	local ch = self._children
	for i = 1, #ch do
		Node.propagate_call(ch[i], method, args, parent_first)
	end
	if not parent_first and f then
		f(self, table.unpack(list, 1, n))
	end
end

function Node.propagate_notification(self, what: number)
	Object.notification(self, what)
	local ch = self._children
	for i = 1, #ch do
		Node.propagate_notification(ch[i], what)
	end
end

function Node.get_viewport(self)
	local n = self
	while n do
		if n._is_viewport then
			return n
		end
		n = n._parent
	end
	local tree = self._tree or Node._theTree
	return tree and tree.root
end

function Node.get_window(self)
	local n = self
	while n do
		if n._is_window then
			return n
		end
		n = n._parent
	end
	local tree = self._tree or Node._theTree
	return tree and tree.root
end

function Node.get_last_exclusive_window(self)
	return Node.get_window(self)
end

function Node.set_owner(self, owner)
	self.owner = owner
end

function Node.set_scene_file_path(self, p)
	self.scene_file_path = p
end

function Node.get_scene_file_path(self)
	return self.scene_file_path
end

function Node.set_name(self, name)
	setp(self, "name", name)
end

function Node.print_tree(self)
	local function walk(n, indent)
		print(indent .. tostring(n.name))
		for _, c in n._children do
			walk(c, indent .. "  ")
		end
	end
	walk(self, "")
end

Node.print_tree_pretty = Node.print_tree

-- Multiplayer (scene/Multiplayer.luau fills in the hooks; without it a node is alone and its
-- own authority).
local net = {
	api = function(_node)
		return nil
	end,
	rpc = function(_node, _target: number, _method: string, ...)
		return 0
	end,
	rpc_config = function(_node, _method: string, _config) end,
	set_authority = function(node, id: number, _recursive: boolean?)
		node._authority = id
	end,
}
Node._net = net
Node._authority = 1

function Node.get_multiplayer(self)
	return net.api(self)
end

Class.vprop(Node, "multiplayer", function(self) return net.api(self) end)

function Node.rpc(self, method: string, ...)
	return net.rpc(self, 0, method, ...)
end

function Node.rpc_id(self, peer: number, method: string, ...)
	return net.rpc(self, peer, method, ...)
end

function Node.rpc_config(self, method: string, config)
	net.rpc_config(self, method, config)
end

function Node.set_multiplayer_authority(self, id: number, recursive: boolean?)
	net.set_authority(self, id, recursive)
end

function Node.get_multiplayer_authority(self): number
	return self._authority
end

function Node.is_multiplayer_authority(self): boolean
	local api = net.api(self)
	return api == nil or self._authority == api:get_unique_id()
end

function Node.set_display_folded(_self, _v) end

function Node.update_configuration_warnings(_self) end

function Node.set_editable_instance(_self, _node, _editable) end

function Node.to_string(self): string
	return tostring(self.name) .. ":<" .. Class.nativeName(classOf(self)) .. "#" .. tostring(self._id) .. ">"
end

-- Duplicate this node and its children. Stored native properties and exported script
-- variables are copied; signal connections made with CONNECT_PERSIST (scene connections)
-- between nodes of the duplicated branch are re-created.
function Node.duplicate(self, flags: number?)
	flags = flags or 15
	local map = {}
	local Signal_ = Signal
	local function dup(node)
		local C = classOf(node)
		local copy = Class.instantiate(C)
		map[node] = copy
		local exports = C.__exports
		local nprops = C.__props
		local setters = C.__setters
		for k, v in node do
			if type(k) == "string" and (exports[k] ~= nil or (nprops and nprops[k])) and getmetatable(v) ~= Signal_ then
				if type(v) == "table" then
					local mt = getmetatable(v)
					if mt == Array or mt == Variant.ByteArray or mt == Variant.Dictionary then
						v = Variant.duplicate(v, true)
					end
				end
				if k ~= "name" and setters[k] then
					setters[k](copy, v)
				else
					rawset(copy, k, v)
				end
			end
		end
		local hook = copy._duplicated
		if hook then
			hook(copy, node)
		end
		if bit32.band(flags, 2) ~= 0 then
			local groups = rawget(node, "_groups")
			if groups then
				for g in groups do
					Node.add_to_group(copy, g)
				end
			end
		end
		for _, c in node._children do
			if not c._internal then
				local cc = dup(c)
				Node.add_child(copy, cc)
			end
		end
		return copy
	end
	local root = dup(self)
	for node, copy in map do
		local owner = node.owner
		if owner and map[owner] then
			copy.owner = map[owner]
			if node.unique_name_in_owner then
				setp(copy, "unique_name_in_owner", true)
			end
		end
	end
	if bit32.band(flags, 1) ~= 0 then
		for node, copy in map do
			for k, v in node do
				if getmetatable(v) == Signal_ then
					for _, conn in v:_persistent() do
						local target = conn.object
						local mapped = target and map[target]
						if mapped then
							local c = Signal.Callable.new(mapped, conn.method)
							local b = conn.binds
							if b then
								c = c:bind(table.unpack(b, 1, b.n))
							end
							Variant.sig(copy, k):connect(c, conn.flags)
						end
					end
				end
			end
		end
	end
	return root
end

function Node.create_tween(self)
	local tree = self._tree
	if tree == nil then
		error("Can't create Tween when not inside scene tree.", 2)
	end
	return tree:create_tween():bind_node(self)
end

return Node
