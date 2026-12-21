--!nonstrict
-- Scene replication: MultiplayerSpawner, MultiplayerSynchronizer and SceneReplicationConfig
-- (modules/multiplayer/scene_replication_interface.cpp). Entries travel through the
-- MultiplayerAPI of scene/Multiplayer.luau; every path in them is relative to its root.
--
--     [OP_SPAWN, spawner path, node name, scene index or -1, data, states]
--     [OP_DESPAWN, spawner path, node name]
--     [OP_SYNC, synchronizer path, sequence, value, ...]         unreliable
--     [OP_DELTA, synchronizer path, index, value, ...]           reliable
--
-- A spawner's authority sends a spawn when the node it spawned is ready, a despawn when that
-- node leaves the tree, and every node it still tracks to a peer that connects. `states`
-- carries, for each synchronizer of the spawned node that the sender has authority over, the
-- values of its properties marked `spawn`; the receiver sets them as the synchronizer enters
-- the tree, before the node is ready.
--
-- A synchronizer's authority sends the properties that replicate always (unreliably: when a
-- value changed, and again every SYNC_REFRESH seconds in case a buffer was lost) and those
-- that replicate on change (reliably, each to every peer that has not had its latest value,
-- so a peer that connects late gets them all).
--
-- Not implemented: visibility of spawned nodes (a synchronizer's filters only decide who gets
-- its values; nothing is despawned for a peer that may not see it), and `spawn_limit`.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Node = require("./Node")
local ResourceLoader = require("./ResourceLoader")
local Multiplayer = require("./Multiplayer")

local Object, Resource = ObjectModule.Object, ObjectModule.Resource
local Callable = Signal.Callable
local emit = Object._emit
local report = Multiplayer.report
local apiOf = Multiplayer.apiOf
local OP_SPAWN, OP_DESPAWN, OP_SYNC, OP_DELTA = Multiplayer.OP_SPAWN, Multiplayer.OP_DESPAWN, Multiplayer.OP_SYNC, Multiplayer.OP_DELTA

local REPLICATION_MODE_NEVER, REPLICATION_MODE_ALWAYS, REPLICATION_MODE_ON_CHANGE = 0, 1, 2

-- Seconds after which an unchanged, always-replicated state is sent again.
local SYNC_REFRESH = 0.5
-- Sequence numbers of unreliable states wrap here.
local SEQUENCE_WRAP = 65536

local Replication = {}

local function invoke(callable, ...)
	if type(callable) == "function" then
		return callable(...)
	end
	return Callable.call(callable, ...)
end

local function list(...)
	return Array.from({ ... }, select("#", ...))
end

-- What an API keeps about replication: its spawners and synchronizers that are in the tree.
local function state(api)
	local s = api._replication
	if s == nil then
		s = { spawners = {}, syncs = {}, pending = nil }
		api._replication = s
	end
	return s
end

---------------------------------------------------------------------------------------------
-- SceneReplicationConfig
---------------------------------------------------------------------------------------------
local Config = Class.native("SceneReplicationConfig", Resource)
Config.REPLICATION_MODE_NEVER = REPLICATION_MODE_NEVER
Config.REPLICATION_MODE_ALWAYS = REPLICATION_MODE_ALWAYS
Config.REPLICATION_MODE_ON_CHANGE = REPLICATION_MODE_ON_CHANGE

function Config.__init(self)
	self._properties = {} -- {path =, spawn =, mode =}, in order
	self._version = 0
end

local function property(self, path: string)
	for i, p in self._properties do
		if p.path == path then
			return p, i
		end
	end
	return nil, nil
end

function Config.add_property(self, path: string, index: number?)
	if property(self, path) then
		return
	end
	local p = { path = path, spawn = true, mode = REPLICATION_MODE_ALWAYS }
	if index == nil or index < 0 or index >= #self._properties then
		table.insert(self._properties, p)
	else
		table.insert(self._properties, index + 1, p)
	end
	self._version += 1
end

function Config.has_property(self, path: string): boolean
	return property(self, path) ~= nil
end

function Config.remove_property(self, path: string)
	local _, at = property(self, path)
	if at then
		table.remove(self._properties, at)
		self._version += 1
	end
end

function Config.get_properties(self)
	local out = Array.new()
	for _, p in self._properties do
		out:append(p.path)
	end
	return out
end

function Config.property_get_index(self, path: string): number
	local _, at = property(self, path)
	return if at then at - 1 else -1
end

function Config.property_get_spawn(self, path: string): boolean
	local p = property(self, path)
	return p ~= nil and p.spawn
end

function Config.property_set_spawn(self, path: string, enabled: boolean)
	local p = property(self, path)
	if p then
		p.spawn = enabled and true or false
		self._version += 1
	end
end

function Config.property_get_replication_mode(self, path: string): number
	local p = property(self, path)
	return if p then p.mode else REPLICATION_MODE_NEVER
end

function Config.property_set_replication_mode(self, path: string, mode: number)
	local p = property(self, path)
	if p then
		p.mode = mode
		self._version += 1
	end
end

function Config.property_get_sync(self, path: string): boolean
	return Config.property_get_replication_mode(self, path) == REPLICATION_MODE_ALWAYS
end

function Config.property_set_sync(self, path: string, enabled: boolean)
	Config.property_set_replication_mode(self, path, if enabled then REPLICATION_MODE_ALWAYS else REPLICATION_MODE_NEVER)
end

function Config.property_get_watch(self, path: string): boolean
	return Config.property_get_replication_mode(self, path) == REPLICATION_MODE_ON_CHANGE
end

function Config.property_set_watch(self, path: string, enabled: boolean)
	Config.property_set_replication_mode(self, path, if enabled then REPLICATION_MODE_ON_CHANGE else REPLICATION_MODE_NEVER)
end

-- Loader hook: "properties/N/path", "properties/N/spawn", "properties/N/replication_mode",
-- and the "sync" and "watch" flags of older files.
function Config._setprop(self, key: string, value): boolean
	local index, what = string.match(key, "^properties/(%d+)/(.+)$")
	if index == nil then
		return false
	end
	local at = tonumber(index) + 1
	local properties = self._properties
	for i = #properties + 1, at do
		properties[i] = { path = "", spawn = true, mode = REPLICATION_MODE_ALWAYS }
	end
	local p = properties[at]
	if what == "path" then
		p.path = tostring(value)
	elseif what == "spawn" then
		p.spawn = value and true or false
	elseif what == "replication_mode" then
		p.mode = value
	elseif what == "sync" then
		if p.mode ~= REPLICATION_MODE_ON_CHANGE then
			p.mode = if value then REPLICATION_MODE_ALWAYS else REPLICATION_MODE_NEVER
		end
	elseif what == "watch" then
		if value then
			p.mode = REPLICATION_MODE_ON_CHANGE
		end
	end
	self._version += 1
	return true
end

---------------------------------------------------------------------------------------------
-- MultiplayerSynchronizer
---------------------------------------------------------------------------------------------
local Sync = Class.native("MultiplayerSynchronizer", Node)
Sync.VISIBILITY_PROCESS_IDLE = 0
Sync.VISIBILITY_PROCESS_PHYSICS = 1
Sync.VISIBILITY_PROCESS_NONE = 2
Class.signal(Sync, "synchronized")
Class.signal(Sync, "delta_synchronized")
Class.signal(Sync, "visibility_changed")
Class.prop(Sync, "root_path", "..", function(self, v) self.root_path = v; self._plan = nil end)
Class.prop(Sync, "replication_interval", 0)
Class.prop(Sync, "delta_interval", 0)
Class.prop(Sync, "replication_config", nil, function(self, v) self.replication_config = v; self._plan = nil end)
Class.prop(Sync, "visibility_update_mode", 0)
Class.prop(Sync, "public_visibility", true)

function Sync.__init(self)
	self._filters = {}
	self._shown = {} -- peer -> true, for peers named by set_visibility_for
	self._plan = nil
	self._api = nil
end

local function resetSync(self)
	self._sent = nil -- the always-replicated values as last sent
	self._since = 0 -- seconds since they were sent
	self._wait = 0 -- seconds since the last always-replicated check
	self._sequence = 0
	self._heard = nil -- sequence of the newest state received
	self._heard_from = 0 -- and the peer it came from
	self._watched = nil -- the on-change values as last seen
	self._changed = nil -- for each of them, the tick it last changed at
	self._told = {} -- peer -> the tick its on-change values are from
	self._tick = 0
	self._delta_wait = 0
end

function Sync.get_root_node(self)
	return self:get_node_or_null(self.root_path)
end

-- The properties of the config resolved against the root node: lists of
-- {node, property path} for the always-replicated, on-change and spawn properties.
local function plan(self)
	local config = self.replication_config
	local root = Sync.get_root_node(self)
	if config == nil or root == nil then
		return nil
	end
	local p = self._plan
	if p and p.root == root and p.version == config._version then
		return p
	end
	p = { root = root, version = config._version, always = {}, watch = {}, spawn = {} }
	for _, entry in config._properties do
		local nodePath, prop = string.match(entry.path, "^([^:]*):(.+)$")
		if nodePath ~= nil then
			local target = if nodePath == "" or nodePath == "." then root else root:get_node_or_null(nodePath)
			local item = { node = target, prop = prop, path = entry.path }
			if entry.mode == REPLICATION_MODE_ALWAYS then
				table.insert(p.always, item)
			elseif entry.mode == REPLICATION_MODE_ON_CHANGE then
				table.insert(p.watch, item)
			end
			if entry.spawn then
				table.insert(p.spawn, item)
			end
			if target == nil then
				p.partial = true
			end
		end
	end
	-- a property of a node that is not there yet is looked for again
	self._plan = if p.partial then nil else p
	return p
end

local function read(item)
	local node = item.node
	if node == nil or rawget(node, "_freed") then
		return nil
	end
	return Object.get_indexed(node, item.prop)
end

local function write(item, value)
	local node = item.node
	if node == nil or rawget(node, "_freed") then
		return
	end
	Object.set_indexed(node, item.prop, value)
end

local function visibleTo(self, peer: number): boolean
	for _, filter in self._filters do
		if not Variant.truthy(invoke(filter, peer)) then
			return false
		end
	end
	return self.public_visibility or self._shown[peer] == true
end

function Sync.get_visibility_for(self, peer: number): boolean
	return visibleTo(self, peer)
end

function Sync.set_visibility_for(self, peer: number, visible: boolean)
	if peer == 0 then
		Variant.setp(self, "public_visibility", visible)
	else
		self._shown[peer] = visible or nil
	end
	emit(self, "visibility_changed", peer)
end

function Sync.add_visibility_filter(self, filter)
	table.insert(self._filters, filter)
end

function Sync.remove_visibility_filter(self, filter)
	for i, f in self._filters do
		if f == filter or Variant.equals(f, filter) then
			table.remove(self._filters, i)
			return
		end
	end
end

function Sync.update_visibility(self, forPeer: number?)
	emit(self, "visibility_changed", forPeer or 0)
end

-- The peers that get this synchronizer's values: 0 for everyone, else a list of ids.
local function audience(self, api)
	if #self._filters == 0 and self.public_visibility then
		return 0
	end
	local peers = {}
	for _, peer in api._peers do
		if visibleTo(self, peer) then
			peers[#peers + 1] = peer
		end
	end
	return peers
end

local function same(a, b): boolean
	return a == b or Variant.equals(a, b)
end

-- A value kept to compare with later: containers are copied, since scripts change them in place.
local function keep(value)
	if type(value) == "table" then
		local mt = getmetatable(value)
		if mt == Array or mt == Variant.ByteArray or (mt and mt.__type == "Dictionary") then
			return Variant.duplicate(value, true)
		end
	end
	return value
end

local function sendAlways(self, api, p, path: string, delta: number)
	local items = p.always
	local count = #items
	if count == 0 then
		return
	end
	self._wait += delta
	self._since += delta
	if self._wait < self.replication_interval then
		return
	end
	self._wait = 0
	local sent = self._sent
	local values = table.create(count)
	local changed = sent == nil
	for i, item in items do
		local value = read(item)
		values[i] = value
		if not changed and not same(value, sent[i]) then
			changed = true
		end
	end
	if not changed and self._since < SYNC_REFRESH then
		return
	end
	for i = 1, count do
		values[i] = keep(values[i])
	end
	self._sent = values
	self._since = 0
	self._sequence = (self._sequence + 1) % SEQUENCE_WRAP
	local entry = { [0] = OP_SYNC, path, self._sequence }
	for i = 1, count do
		entry[i + 2] = values[i]
	end
	entry.n = count + 3
	entry = Array.wrap(entry)
	local to = audience(self, api)
	if to == 0 then
		api:_send(0, false, entry)
	else
		for _, peer in to do
			api:_send(peer, false, entry)
		end
	end
end

local function sendWatched(self, api, p, path: string, delta: number)
	local items = p.watch
	local count = #items
	if count == 0 then
		return
	end
	self._delta_wait += delta
	if self._delta_wait < self.delta_interval then
		return
	end
	self._delta_wait = 0
	local watched, changed = self._watched, self._changed
	if watched == nil then
		watched, changed = table.create(count), table.create(count, 0)
		self._watched, self._changed = watched, changed
	end
	local tick = self._tick + 1
	local any = false
	for i, item in items do
		local value = read(item)
		if changed[i] == 0 or not same(value, watched[i]) then
			watched[i] = keep(value)
			changed[i] = tick
			any = true
		end
	end
	if any then
		self._tick = tick
	else
		tick = self._tick
	end
	local told = self._told
	for _, peer in api._peers do
		local last = told[peer] or 0
		if last < tick and visibleTo(self, peer) then
			local entry = { [0] = OP_DELTA, path }
			local n = 2
			for i = 1, count do
				if changed[i] > last then
					entry[n] = i - 1
					entry[n + 1] = watched[i]
					n += 2
				end
			end
			entry.n = n
			api:_send(peer, true, Array.wrap(entry))
			told[peer] = tick
		end
	end
end

-- The values of the spawn properties, for the spawn entry of this synchronizer's root.
local function spawnState(self)
	local p = plan(self)
	local values = Array.new()
	if p then
		for _, item in p.spawn do
			values:append(read(item))
		end
	end
	return values
end

local function applySpawnState(self, values)
	local p = plan(self)
	if p == nil then
		return
	end
	for i, item in p.spawn do
		if i <= values.n then
			write(item, values[i - 1])
		end
	end
end

function Sync._enter_native(self)
	local api = apiOf(self)
	self._api = api
	resetSync(self)
	self._plan = nil
	if api == nil then
		return
	end
	local s = state(api)
	table.insert(s.syncs, self)
	-- the state that came with the spawn of this synchronizer's root
	local pending = s.pending
	if pending and self._authority == pending.from then
		local root = Sync.get_root_node(self)
		if root == pending.node then
			local values = pending.states[root:get_path_to(self)]
			if values then
				applySpawnState(self, values)
			end
		end
	end
end

function Sync._exit_native(self)
	local api = self._api
	self._api = nil
	if api then
		local syncs = state(api).syncs
		local at = table.find(syncs, self)
		if at then
			table.remove(syncs, at)
		end
	end
end

local function receiveSync(api, from: number, entry)
	local self = api:_node_at(entry[1])
	if self == nil or self._api ~= api or self._authority ~= from then
		return
	end
	local p = plan(self)
	if p == nil then
		return
	end
	if entry[0] == OP_SYNC then
		local sequence = entry[2]
		if self._heard_from ~= from then
			-- another authority counts from its own start
			self._heard_from = from
			self._heard = nil
		end
		local heard = self._heard
		if heard ~= nil then
			local ahead = (sequence - heard) % SEQUENCE_WRAP
			if ahead == 0 or ahead > SEQUENCE_WRAP / 2 then
				return -- older than what was applied
			end
		end
		self._heard = sequence
		for i, item in p.always do
			if i + 2 < entry.n then
				write(item, entry[i + 2])
			end
		end
		emit(self, "synchronized")
	else
		local items = p.watch
		for at = 2, entry.n - 2, 2 do
			local item = items[entry[at] + 1]
			if item then
				write(item, entry[at + 1])
			end
		end
		emit(self, "delta_synchronized")
	end
end

---------------------------------------------------------------------------------------------
-- MultiplayerSpawner
---------------------------------------------------------------------------------------------
local Spawner = Class.native("MultiplayerSpawner", Node)
Class.signal(Spawner, "spawned")
Class.signal(Spawner, "despawned")
Class.prop(Spawner, "spawn_path", "")
Class.prop(Spawner, "spawn_limit", 0)
Class.prop(Spawner, "spawn_function", nil)

function Spawner.__init(self)
	self._scenes = {} -- spawnable scene paths, in order
	self._tracked = {} -- {node =, data =, scene =}, in spawn order
	self._api = nil
	self._watching = nil
end

function Spawner._setprop(self, key: string, value): boolean
	if key ~= "_spawnable_scenes" then
		return false
	end
	self._scenes = {}
	if value ~= nil then
		for i = 0, value.n - 1 do
			table.insert(self._scenes, tostring(value[i]))
		end
	end
	return true
end

function Spawner.add_spawnable_scene(self, path: string)
	table.insert(self._scenes, path)
end

function Spawner.get_spawnable_scene_count(self): number
	return #self._scenes
end

function Spawner.get_spawnable_scene(self, index: number): string
	return self._scenes[index + 1] or ""
end

function Spawner.clear_spawnable_scenes(self)
	self._scenes = {}
end

function Spawner.get_spawn_node(self)
	if self.spawn_path == "" then
		return nil
	end
	return self:get_node_or_null(self.spawn_path)
end

local function tracked(self, node)
	for i, t in self._tracked do
		if t.node == node then
			return t, i
		end
	end
	return nil, nil
end

-- The synchronizers whose root is `node`, by their path from it.
local function synchronizersOf(node, api)
	local found = {}
	for _, sync in state(api).syncs do
		if Sync.get_root_node(sync) == node then
			found[#found + 1] = sync
		end
	end
	return found
end

local function spawnEntry(self, api, t)
	local path = api:_path_of(self)
	if path == nil then
		return nil
	end
	local states = Array.new()
	local me = api:get_unique_id()
	for _, sync in synchronizersOf(t.node, api) do
		if sync._authority == me then
			states:append(list(t.node:get_path_to(sync), spawnState(sync)))
		end
	end
	return list(OP_SPAWN, path, t.node.name, t.scene or -1, t.data, states)
end

local function announce(self, t)
	local api = self._api
	if api == nil or self._authority ~= api:get_unique_id() or #api._peers == 0 then
		return
	end
	local entry = spawnEntry(self, api, t)
	if entry then
		api:_send(0, true, entry)
	end
end

local function nodeLeft(self, node)
	local t, at = tracked(self, node)
	if t == nil then
		return
	end
	table.remove(self._tracked, at)
	local api = self._api
	if api == nil or self._authority ~= api:get_unique_id() or #api._peers == 0 then
		return
	end
	local path = api:_path_of(self)
	if path then
		api:_send(0, true, list(OP_DESPAWN, path, node.name))
	end
end

local function track(self, node, data, scene: number?)
	local t = { node = node, data = data, scene = scene }
	table.insert(self._tracked, t)
	t.left = function()
		nodeLeft(self, node)
	end
	node:connect("tree_exiting", t.left)
	return t
end

local function untrackAll(self)
	for _, t in self._tracked do
		if t.left and not rawget(t.node, "_freed") and t.node:is_connected("tree_exiting", t.left) then
			t.node:disconnect("tree_exiting", t.left)
		end
	end
	self._tracked = {}
end

function Spawner.spawn(self, data)
	local api = self._api
	if api == nil or self._tree == nil or self._authority ~= api:get_unique_id() then
		report("MultiplayerSpawner.spawn: only the spawner's authority can spawn, and only inside the tree")
		return nil
	end
	if self.spawn_function == nil then
		report("MultiplayerSpawner.spawn: custom spawning needs a spawn_function")
		return nil
	end
	local parent = Spawner.get_spawn_node(self)
	if parent == nil then
		report("MultiplayerSpawner.spawn: cannot find the spawn node, check spawn_path: " .. tostring(self.spawn_path))
		return nil
	end
	local node = invoke(self.spawn_function, data)
	if node == nil then
		report("MultiplayerSpawner.spawn: the spawn_function returned no node")
		return nil
	end
	local t = track(self, node, data, nil)
	parent:add_child(node, true)
	if node._tree then
		announce(self, t)
	end
	return node
end

-- A child the authority adds to the spawn node from one of the spawnable scenes is spawned
-- for everyone.
local function childEntered(self, node)
	local api = self._api
	if api == nil or self._authority ~= api:get_unique_id() or tracked(self, node) then
		return
	end
	local scene = table.find(self._scenes, node.scene_file_path)
	if scene == nil then
		return
	end
	local t = track(self, node, nil, scene - 1)
	-- the spawn goes out once the node is ready, with the state it then has
	Signal.defer(function()
		if node._tree and tracked(self, node) == t then
			announce(self, t)
		end
	end)
end

function Spawner._enter_native(self)
	local api = apiOf(self)
	self._api = api
	if api then
		table.insert(state(api).spawners, self)
	end
end

function Spawner._ready_native(self)
	local parent = Spawner.get_spawn_node(self)
	if parent and #self._scenes > 0 then
		self._watching = { parent, function(node)
			childEntered(self, node)
		end }
		parent:connect("child_entered_tree", self._watching[2])
	end
end

function Spawner._exit_native(self)
	local api = self._api
	self._api = nil
	if api then
		local spawners = state(api).spawners
		local at = table.find(spawners, self)
		if at then
			table.remove(spawners, at)
		end
	end
	local watching = self._watching
	self._watching = nil
	if watching and not rawget(watching[1], "_freed") and watching[1]:is_connected("child_entered_tree", watching[2]) then
		watching[1]:disconnect("child_entered_tree", watching[2])
	end
	untrackAll(self)
end

local function receiveSpawn(api, from: number, entry)
	local self = api:_node_at(entry[1])
	if self == nil or self._api ~= api then
		api:_warn_once("spawn: spawner not found: " .. tostring(entry[1]))
		return
	end
	if self._authority ~= from then
		api:_warn_once(string.format("spawn from %d refused: the authority of %s is %d", from, self:get_path(), self._authority))
		return
	end
	local parent = Spawner.get_spawn_node(self)
	if parent == nil then
		api:_warn_once("spawn: cannot find the spawn node of " .. self:get_path())
		return
	end
	local name, scene, data, states = entry[2], entry[3], entry[4], entry[5]
	local node
	if scene >= 0 then
		local path = self._scenes[scene + 1]
		local packed = path and ResourceLoader.load(path)
		node = packed and packed:instantiate()
	elseif self.spawn_function ~= nil then
		node = invoke(self.spawn_function, data)
	end
	if node == nil then
		api:_warn_once("spawn: " .. self:get_path() .. " could not make the node " .. tostring(name))
		return
	end
	node:set_name(name)
	local t = track(self, node, data, if scene >= 0 then scene else nil)
	t.remote = true
	local byPath = {}
	for i = 0, states.n - 1 do
		byPath[states[i][0]] = states[i][1]
	end
	local s = state(api)
	local before = s.pending
	s.pending = { node = node, from = from, states = byPath }
	parent:add_child(node)
	s.pending = before
	emit(self, "spawned", node)
end

local function receiveDespawn(api, from: number, entry)
	local self = api:_node_at(entry[1])
	if self == nil or self._api ~= api or self._authority ~= from then
		return
	end
	local parent = Spawner.get_spawn_node(self)
	local node = parent and parent:get_node_or_null(entry[2])
	if node == nil then
		return
	end
	local t, at = tracked(self, node)
	if t == nil then
		return
	end
	table.remove(self._tracked, at)
	if node:is_connected("tree_exiting", t.left) then
		node:disconnect("tree_exiting", t.left)
	end
	emit(self, "despawned", node)
	local holder = node:get_parent()
	if holder then
		holder:remove_child(node)
	end
	node:queue_free()
end

---------------------------------------------------------------------------------------------
-- What the MultiplayerAPI calls
---------------------------------------------------------------------------------------------
local hooks = Multiplayer.replication

-- A peer connected or left.
function hooks.peer(api, id: number, joined: boolean)
	local s = state(api)
	if not joined then
		for _, sync in s.syncs do
			sync._told[id] = nil
			sync._shown[id] = nil
		end
		return
	end
	local me = api:get_unique_id()
	for _, spawner in table.clone(s.spawners) do
		if spawner._authority == me then
			for _, t in table.clone(spawner._tracked) do
				if t.node._tree then
					local entry = spawnEntry(spawner, api, t)
					if entry then
						api:_send(id, true, entry)
					end
				end
			end
		end
	end
end

function hooks.receive(api, from: number, entry)
	local op = entry[0]
	if op == OP_SYNC or op == OP_DELTA then
		receiveSync(api, from, entry)
	elseif op == OP_SPAWN then
		receiveSpawn(api, from, entry)
	elseif op == OP_DESPAWN then
		receiveDespawn(api, from, entry)
	end
end

-- Once a frame, after the tree ran: the authorities send what their synchronizers hold.
function hooks.tick(api, delta: number)
	if #api._peers == 0 then
		return
	end
	local me = api:get_unique_id()
	for _, sync in table.clone(state(api).syncs) do
		if sync._authority == me and sync._tree then
			local p = plan(sync)
			local path = p and api:_path_of(sync)
			if path then
				sendAlways(sync, api, p, path, delta)
				sendWatched(sync, api, p, path, delta)
			end
		end
	end
end

-- The API's peer changed: what was sent and heard belongs to the session before.
function hooks.reset(api)
	local s = state(api)
	for _, sync in s.syncs do
		resetSync(sync)
	end
end

Replication.SceneReplicationConfig = Config
Replication.MultiplayerSynchronizer = Sync
Replication.MultiplayerSpawner = Spawner

return Replication
