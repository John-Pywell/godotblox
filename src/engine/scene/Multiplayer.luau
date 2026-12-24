--!nonstrict
-- Godot's high-level multiplayer: MultiplayerAPI (SceneMultiplayer), the multiplayer peers and
-- remote procedure calls (scene/main/multiplayer_api.cpp, modules/multiplayer). Spawners and
-- synchronizers are in scene/Replication.luau.
--
-- Links. The peer that carries data is RobloxMultiplayerPeer. It works over any link, which the
-- platform gives through `Platform.net`:
--     Platform.net.serve() -> link        the link of the one server
--     Platform.net.connect() -> link      a new link from a client to that server
-- A link moves buffers, and says who is there:
--     link:send(key, reliable, data)      server: to the client `key`; client: to the server
--     link:poll() -> { event, ... }       what arrived since the last call, in order
--     link:close(key)                     server: drop the client `key`; client: leave
--     link.limit                          the most bytes an unreliable buffer may have
-- Events: {kind = "open", key =, info =}   server: a client linked (info: what the platform
--                                          says about it, handed on to that client)
--                                          client: the server is reached
--         {kind = "data", key =, data =, reliable =}
--         {kind = "close", key =}          server: that client left; client: the server is gone
--
-- Frames. A buffer holds entries one after another, each a Marshal-encoded Array
-- `[head, op, ...]`. From a client `head` is the peer the entry is for (0: everyone, a negative
-- id: everyone but that peer). From the server `head` is the peer it came from. A client only
-- links to the server, which passes entries on between clients, so every peer can reach every
-- other as Godot's server relay allows.
--
-- Peer ids. The server is 1 and gives each link a random id of its own (2 .. 2^31 - 1), told
-- in the welcome entry; a client's `get_unique_id()` is 0 until then.
--
-- Not implemented: MultiplayerPeerExtension and packet-level access (`put_packet`,
-- `send_bytes`, `peer_packet`), authentication callbacks, and channels (every reliable entry
-- to a peer arrives in the order sent). `unreliable_ordered` is sent as `unreliable`.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Marshal = require("../core/Marshal")
local Signal = require("../core/Signal")
local Platform = require("../core/Platform")
local ObjectModule = require("./Object")
local Node = require("./Node")

local Object, RefCounted = ObjectModule.Object, ObjectModule.RefCounted
local Callable = Signal.Callable
local emit = Object._emit

local Multiplayer = {}

local CONNECTION_DISCONNECTED, CONNECTION_CONNECTING, CONNECTION_CONNECTED = 0, 1, 2
local OK, ERR_UNAVAILABLE, ERR_UNCONFIGURED, ERR_INVALID_PARAMETER, ERR_CONNECTION_ERROR, ERR_ALREADY_IN_USE = 0, 2, 3, 31, 25, 22

-- Entry kinds. 1-9 belong to the peers, 10-19 to remote calls, 20-29 to scene replication.
local OP_WELCOME, OP_PEER_IN, OP_PEER_OUT = 1, 2, 3
local OP_RPC = 10
Multiplayer.OP_SPAWN, Multiplayer.OP_DESPAWN, Multiplayer.OP_SYNC, Multiplayer.OP_DELTA = 20, 21, 22, 23

-- Seconds a client waits for the server's welcome before the connection counts as failed.
local CONNECT_TIMEOUT = 30
-- The most bytes of an unreliable buffer when the link names no limit.
local UNRELIABLE_LIMIT = 900
local MAX_PEER_ID = 2147483647

local function report(message: string)
	Signal.reportError(message, "")
end

---------------------------------------------------------------------------------------------
-- MultiplayerPeer
---------------------------------------------------------------------------------------------
local MultiplayerPeer = Class.native("MultiplayerPeer", RefCounted)
MultiplayerPeer.CONNECTION_DISCONNECTED = CONNECTION_DISCONNECTED
MultiplayerPeer.CONNECTION_CONNECTING = CONNECTION_CONNECTING
MultiplayerPeer.CONNECTION_CONNECTED = CONNECTION_CONNECTED
MultiplayerPeer.TARGET_PEER_BROADCAST = 0
MultiplayerPeer.TARGET_PEER_SERVER = 1
MultiplayerPeer.TRANSFER_MODE_UNRELIABLE = 0
MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED = 1
MultiplayerPeer.TRANSFER_MODE_RELIABLE = 2
Class.signal(MultiplayerPeer, "peer_connected")
Class.signal(MultiplayerPeer, "peer_disconnected")
Class.prop(MultiplayerPeer, "refuse_new_connections", false)
Class.prop(MultiplayerPeer, "transfer_channel", 0)
Class.prop(MultiplayerPeer, "transfer_mode", 2)

function MultiplayerPeer.get_unique_id(_self): number
	return 1
end

function MultiplayerPeer.get_connection_status(_self): number
	return CONNECTION_DISCONNECTED
end

function MultiplayerPeer.is_server_relay_supported(_self): boolean
	return false
end

function MultiplayerPeer.generate_unique_id(_self): number
	return math.random(2, MAX_PEER_ID)
end

function MultiplayerPeer.close(_self) end

function MultiplayerPeer.disconnect_peer(_self, _peer, _force) end

function MultiplayerPeer.poll(_self) end

-- What a MultiplayerAPI asks of its peer: queue the entry `[op, ...]` for `target`, take what
-- arrived (`api:_peer_in(id)`, `api:_peer_out(id)`, `api:_receive(from, entry)`), and send
-- what is queued.
function MultiplayerPeer._send(_self, _target: number, _reliable: boolean, _entry) end

function MultiplayerPeer._poll(_self, _api) end

function MultiplayerPeer._flush(_self) end

-- OfflineMultiplayerPeer: the server of a session nobody else is in.
local OfflineMultiplayerPeer = Class.native("OfflineMultiplayerPeer", MultiplayerPeer)

function OfflineMultiplayerPeer.get_connection_status(_self): number
	return CONNECTION_CONNECTED
end

---------------------------------------------------------------------------------------------
-- RobloxMultiplayerPeer
---------------------------------------------------------------------------------------------
local LinkPeer = Class.native("RobloxMultiplayerPeer", MultiplayerPeer)

function LinkPeer.__init(self)
	self._link = nil
	self._server = false
	self._uid = 0
	self._status = CONNECTION_DISCONNECTED
	self._deadline = 0
	self._info = nil
	self._ids = {} -- server: link key -> peer id
	self._keys = {} -- server: peer id -> link key
	self._order = {} -- server: peer ids in the order they linked
	self._out = {} -- pending entries: link key (client: true) -> {reliable list, unreliable list}
end

function LinkPeer.create_server(self): number
	local net = Platform.net
	if net == nil or net.serve == nil then
		return ERR_UNAVAILABLE
	end
	if self._link then
		return ERR_ALREADY_IN_USE
	end
	self._link = net.serve()
	self._server = true
	self._uid = 1
	self._status = CONNECTION_CONNECTED
	return OK
end

function LinkPeer.create_client(self): number
	local net = Platform.net
	if net == nil or net.connect == nil then
		return ERR_UNAVAILABLE
	end
	if self._link then
		return ERR_ALREADY_IN_USE
	end
	self._link = net.connect()
	self._server = false
	self._uid = 0
	self._status = CONNECTION_CONNECTING
	self._deadline = Platform.clock() + CONNECT_TIMEOUT
	return OK
end

function LinkPeer.get_unique_id(self): number
	return self._uid
end

function LinkPeer.get_connection_status(self): number
	return self._status
end

function LinkPeer.is_server_relay_supported(_self): boolean
	return true
end

-- What the platform said about this client when it linked (see the "open" event), or nil.
function LinkPeer.get_link_info(self)
	return self._info
end

-- The link key of the client `peer` (server only), or nil.
function LinkPeer.get_peer_key(self, peer: number)
	return self._keys[peer]
end

local function queue(self, key, reliable: boolean, encoded: string)
	local out = self._out[key]
	if out == nil then
		out = { {}, {} }
		self._out[key] = out
	end
	local list = out[reliable and 1 or 2]
	list[#list + 1] = encoded
end

local function encodeEntry(head: number, entry): string
	local n = entry.n
	local framed = table.create(n + 1)
	framed[0] = head
	for i = 0, n - 1 do
		framed[i + 1] = entry[i]
	end
	framed.n = n + 1
	return Marshal.encode(Array.wrap(framed))
end

local function control(...)
	return Array.from({ ... }, select("#", ...))
end

function LinkPeer._send(self, target: number, reliable: boolean, entry)
	if self._status ~= CONNECTION_CONNECTED then
		return
	end
	if not self._server then
		queue(self, true, reliable, encodeEntry(target, entry))
		return
	end
	local encoded = encodeEntry(1, entry)
	if target > 0 then
		local key = self._keys[target]
		if key ~= nil then
			queue(self, key, reliable, encoded)
		end
		return
	end
	for id, key in self._keys do
		if id ~= -target then
			queue(self, key, reliable, encoded)
		end
	end
end

local function sendFrames(link, key, reliable: boolean, list)
	if #list == 0 then
		return
	end
	if reliable then
		link:send(key, true, buffer.fromstring(table.concat(list)))
		return
	end
	-- Unreliable entries go in buffers no larger than the link allows; one too large for
	-- any buffer goes reliably.
	local limit = link.limit or UNRELIABLE_LIMIT
	local group, size = {}, 0
	for _, encoded in list do
		local length = #encoded
		if length > limit then
			link:send(key, true, buffer.fromstring(encoded))
		else
			if size + length > limit then
				link:send(key, false, buffer.fromstring(table.concat(group)))
				group, size = {}, 0
			end
			group[#group + 1] = encoded
			size += length
		end
	end
	if size > 0 then
		link:send(key, false, buffer.fromstring(table.concat(group)))
	end
end

function LinkPeer._flush(self)
	local link = self._link
	if link == nil then
		return
	end
	for key, out in self._out do
		self._out[key] = nil
		local to = if key == true then nil else key
		sendFrames(link, to, true, out[1])
		sendFrames(link, to, false, out[2])
	end
end

local function freshId(self): number
	while true do
		local id = math.random(2, MAX_PEER_ID)
		if self._keys[id] == nil then
			return id
		end
	end
end

local function dropClient(self, api, id: number)
	local key = self._keys[id]
	self._keys[id] = nil
	self._ids[key] = nil
	self._out[key] = nil
	local at = table.find(self._order, id)
	if at then
		table.remove(self._order, at)
	end
	local gone = Marshal.encode(control(1, OP_PEER_OUT, id))
	for _, other in self._keys do
		queue(self, other, true, gone)
	end
	emit(self, "peer_disconnected", id)
	api:_peer_out(id)
end

-- Every entry of a buffer, decoded.
local function entries(data: buffer)
	local list = {}
	local at, stop = 0, buffer.len(data)
	while at < stop do
		local ok, entry, nextAt = Marshal.decodeBuffer(data, at, stop)
		if not ok or getmetatable(entry) ~= Array or entry.n < 2 then
			break
		end
		list[#list + 1] = entry
		at = nextAt
	end
	return list
end

-- The entry without its head.
local function body(entry)
	local n = entry.n - 1
	local out = table.create(n)
	for i = 0, n - 1 do
		out[i] = entry[i + 1]
	end
	out.n = n
	return Array.wrap(out)
end

local function pollServer(self, api, link)
	for _, event in link:poll() do
		local kind, key = event.kind, event.key
		if kind == "open" then
			if self.refuse_new_connections or self._ids[key] ~= nil then
				link:close(key)
			else
				local id = freshId(self)
				local others = Array.from(self._order)
				local joined = Marshal.encode(control(1, OP_PEER_IN, id))
				for _, other in self._keys do
					queue(self, other, true, joined)
				end
				self._ids[key] = id
				self._keys[id] = key
				table.insert(self._order, id)
				queue(self, key, true, Marshal.encode(control(1, OP_WELCOME, id, others, event.info)))
				emit(self, "peer_connected", id)
				api:_peer_in(id)
			end
		elseif kind == "close" then
			local id = self._ids[key]
			if id then
				dropClient(self, api, id)
			end
		elseif kind == "data" then
			local from = self._ids[key]
			if from then
				for _, entry in entries(event.data) do
					local target = entry[0]
					if type(target) == "number" then
						-- pass it on to the clients it is for, marked with who sent it
						if target ~= 1 then
							local passed = nil
							for id, other in self._keys do
								if id ~= from and (target == id or target == 0 or (target < 0 and id ~= -target)) then
									if passed == nil then
										entry[0] = from
										passed = Marshal.encode(entry)
									end
									queue(self, other, event.reliable ~= false, passed)
								end
							end
						end
						if target == 1 or target == 0 or (target < 0 and target ~= -1) then
							api:_receive(from, body(entry))
						end
					end
				end
			end
		end
		if self._link ~= link then
			return
		end
	end
end

local function pollClient(self, api, link)
	for _, event in link:poll() do
		local kind = event.kind
		if kind == "close" then
			self._link = nil
			self._status = CONNECTION_DISCONNECTED
			self._out = {}
			return
		elseif kind == "data" then
			for _, entry in entries(event.data) do
				local from, op = entry[0], entry[1]
				if from == 1 and op == OP_WELCOME then
					if self._status == CONNECTION_CONNECTING then
						self._uid = entry[2]
						self._info = entry[4]
						self._status = CONNECTION_CONNECTED
						emit(self, "peer_connected", 1)
						api:_peer_in(1)
						local others = entry[3]
						for i = 0, others.n - 1 do
							emit(self, "peer_connected", others[i])
							api:_peer_in(others[i])
						end
					end
				elseif self._status ~= CONNECTION_CONNECTED then
					-- nothing counts before the welcome
				elseif from == 1 and op == OP_PEER_IN then
					emit(self, "peer_connected", entry[2])
					api:_peer_in(entry[2])
				elseif from == 1 and op == OP_PEER_OUT then
					emit(self, "peer_disconnected", entry[2])
					api:_peer_out(entry[2])
				elseif type(from) == "number" then
					api:_receive(from, body(entry))
				end
				if self._link ~= link then
					return
				end
			end
		end
	end
	if self._status == CONNECTION_CONNECTING and Platform.clock() > self._deadline then
		link:close(nil)
		self._link = nil
		self._status = CONNECTION_DISCONNECTED
	end
end

function LinkPeer._poll(self, api)
	local link = self._link
	if link == nil then
		return
	end
	if self._server then
		pollServer(self, api, link)
	else
		pollClient(self, api, link)
	end
end

function LinkPeer.disconnect_peer(self, peer: number, _force)
	local key = self._keys[peer]
	if key == nil or self._link == nil then
		return
	end
	self._link:close(key)
	local api = self._api
	if api then
		dropClient(self, api, peer)
	end
end

function LinkPeer.close(self)
	local link = self._link
	if link == nil then
		return
	end
	self:_flush()
	if self._server then
		for _, key in self._keys do
			link:close(key)
		end
	end
	link:close(nil)
	self._link = nil
	self._status = CONNECTION_DISCONNECTED
	self._uid = if self._server then 1 else 0
	self._ids, self._keys, self._order, self._out = {}, {}, {}, {}
end

---------------------------------------------------------------------------------------------
-- MultiplayerAPI / SceneMultiplayer
---------------------------------------------------------------------------------------------
local MultiplayerAPI = Class.native("MultiplayerAPI", RefCounted)
MultiplayerAPI.RPC_MODE_DISABLED = 0
MultiplayerAPI.RPC_MODE_ANY_PEER = 1
MultiplayerAPI.RPC_MODE_AUTHORITY = 2

local SceneMultiplayer = Class.native("SceneMultiplayer", MultiplayerAPI)
Class.signal(SceneMultiplayer, "peer_connected")
Class.signal(SceneMultiplayer, "peer_disconnected")
Class.signal(SceneMultiplayer, "connected_to_server")
Class.signal(SceneMultiplayer, "connection_failed")
Class.signal(SceneMultiplayer, "server_disconnected")
Class.signal(SceneMultiplayer, "peer_authenticating")
Class.signal(SceneMultiplayer, "peer_authentication_failed")
Class.signal(SceneMultiplayer, "peer_packet")
Class.prop(SceneMultiplayer, "root_path", "/root")
Class.prop(SceneMultiplayer, "server_relay", true)
Class.prop(SceneMultiplayer, "allow_object_decoding", false)
Class.prop(SceneMultiplayer, "refuse_new_connections", false, function(self, v) self.refuse_new_connections = v; self._peer.refuse_new_connections = v end)
Class.prop(SceneMultiplayer, "multiplayer_peer", nil, function(self, v) SceneMultiplayer._set_peer(self, v) end)

-- Scene replication (scene/Replication.luau) fills these in.
local replication = {
	peer = function(_api, _id: number, _joined: boolean) end,
	receive = function(_api, _from: number, _entry) end,
	tick = function(_api, _delta: number) end,
	reset = function(_api) end,
}
Multiplayer.replication = replication

function SceneMultiplayer.__init(self)
	self._peers = {} -- connected peer ids, in order
	self._sender = 0
	self._status = CONNECTION_CONNECTED
	self._tree = nil
	self._warned = {}
	local offline = OfflineMultiplayerPeer.new()
	offline._api = self
	self._peer = offline
	self.multiplayer_peer = offline
end

function SceneMultiplayer._set_peer(self, peer)
	if peer == self._peer then
		return
	end
	if peer ~= nil and peer:get_connection_status() == CONNECTION_DISCONNECTED then
		report("Supplied MultiplayerPeer must be connecting or connected.")
		return
	end
	local old = self._peer
	if old then
		old._api = nil
	end
	replication.reset(self)
	self._peers = {}
	self._sender = 0
	if peer == nil then
		peer = OfflineMultiplayerPeer.new()
	end
	peer._api = self
	peer.refuse_new_connections = self.refuse_new_connections
	self._peer = peer
	self.multiplayer_peer = peer
	self._status = peer:get_connection_status()
end

function SceneMultiplayer.has_multiplayer_peer(self): boolean
	return self._peer ~= nil
end

function SceneMultiplayer.get_unique_id(self): number
	return self._peer:get_unique_id()
end

function SceneMultiplayer.is_server(self): boolean
	return self._peer:get_unique_id() == 1
end

function SceneMultiplayer.get_peers(self)
	return Array.from(self._peers)
end

function SceneMultiplayer.get_remote_sender_id(self): number
	return self._sender
end

function SceneMultiplayer.disconnect_peer(self, id: number)
	self._peer:disconnect_peer(id, false)
end

function SceneMultiplayer.clear(self)
	replication.reset(self)
	self._peers = {}
	self._sender = 0
end

-- The node RPC and replication paths are relative to, or nil outside a tree.
function SceneMultiplayer._root(self)
	local tree = self._tree
	if tree == nil then
		return nil
	end
	local root = tree.root
	if self.root_path == "/root" or self.root_path == "" then
		return root
	end
	return root:get_node_or_null(self.root_path)
end

-- The path that names `node` to the other peers, or nil when it is outside this API's root.
function SceneMultiplayer._path_of(self, node)
	local path = node:get_path()
	local base = self.root_path
	if base == "" then
		base = "/root"
	end
	if path == base then
		return "."
	end
	if string.sub(path, 1, #base + 1) == base .. "/" then
		return string.sub(path, #base + 2)
	end
	return nil
end

function SceneMultiplayer._node_at(self, path)
	local root = self:_root()
	if root == nil or type(path) ~= "string" then
		return nil
	end
	if path == "." then
		return root
	end
	return root:get_node_or_null(path)
end

function SceneMultiplayer._peer_in(self, id: number)
	table.insert(self._peers, id)
	replication.peer(self, id, true)
	if id == 1 then
		emit(self, "connected_to_server")
	end
	emit(self, "peer_connected", id)
end

function SceneMultiplayer._peer_out(self, id: number)
	local at = table.find(self._peers, id)
	if at == nil then
		return
	end
	replication.peer(self, id, false)
	table.remove(self._peers, at)
	emit(self, "peer_disconnected", id)
end

-- One warning per text: a peer that is behind sends the same mistake every frame.
function SceneMultiplayer._warn_once(self, message: string)
	if not self._warned[message] then
		self._warned[message] = true
		report(message)
	end
end

local rpcConfig

local function guarded(fn, ...)
	local ok, err = xpcall(fn, function(e)
		return { e, debug.traceback(nil, 2) }
	end, ...)
	if not ok then
		Signal.reportError(tostring(err[1]), err[2])
	end
end

function SceneMultiplayer._receive(self, from: number, entry)
	local op = entry[0]
	if op ~= OP_RPC then
		guarded(replication.receive, self, from, entry)
		return
	end
	local path, method = entry[1], entry[2]
	local node = self:_node_at(path)
	if node == nil then
		self:_warn_once(string.format("RPC '%s': node not found: %s", tostring(method), tostring(path)))
		return
	end
	local config = rpcConfig(node, method)
	if config == nil then
		self:_warn_once(string.format("RPC '%s' is not allowed on node %s: the method is not marked for RPC in the local script.", tostring(method), node:get_path()))
		return
	end
	if config[1] ~= "any_peer" and from ~= node._authority then
		self:_warn_once(string.format("RPC '%s' is not allowed on node %s from: %d. Mode is authority, authority is %d.", method, node:get_path(), from, node._authority))
		return
	end
	local fn = node[method]
	if type(fn) ~= "function" then
		return
	end
	self._sender = from
	guarded(fn, node, table.unpack(entry, 3, entry.n - 1))
	self._sender = 0
end

function SceneMultiplayer.poll(self): number
	local peer = self._peer
	peer:_poll(self)
	if self._peer ~= peer then
		-- One of its events had the session replaced (a server that closes and opens again when its
		-- last client leaves): the old peer's end is no longer this API's, as in Godot.
		return OK
	end
	local status = peer:get_connection_status()
	local before = self._status
	if status ~= before then
		self._status = status
		if status == CONNECTION_DISCONNECTED then
			-- a client's link to the server ended
			replication.reset(self)
			self._peers = {}
			if before == CONNECTION_CONNECTING then
				emit(self, "connection_failed")
			else
				emit(self, "server_disconnected")
			end
		end
	end
	return OK
end

function SceneMultiplayer._flush(self, delta: number)
	local peer = self._peer
	if peer:get_connection_status() == CONNECTION_CONNECTED then
		guarded(replication.tick, self, delta)
	end
	peer:_flush()
end

-- Sends the entry `[op, ...]` to `target` (0: everyone, a negative id: everyone but it).
function SceneMultiplayer._send(self, target: number, reliable: boolean, entry)
	self._peer:_send(target, reliable, entry)
end

---------------------------------------------------------------------------------------------
-- The tree's APIs
---------------------------------------------------------------------------------------------
local function defaultApi(tree)
	local api = tree._multiplayer
	if api == nil then
		api = SceneMultiplayer.new()
		api._tree = tree
		tree._multiplayer = api
	end
	return api
end

-- SceneTree.get_multiplayer(for_path)
local function treeApi(tree, forPath: string?)
	local custom = tree._multiplayer_custom
	if custom and forPath and forPath ~= "" then
		local best, bestLength = nil, -1
		for base, api in custom do
			if #base > bestLength and (forPath == base or string.sub(forPath, 1, #base + 1) == base .. "/") then
				best, bestLength = api, #base
			end
		end
		if best then
			return best
		end
	end
	return defaultApi(tree)
end

-- SceneTree.set_multiplayer(multiplayer, root_path)
local function setTreeApi(tree, api, rootPath: string?)
	if rootPath == nil or rootPath == "" then
		api._tree = tree
		api:set_root_path("/root")
		tree._multiplayer = api
		return
	end
	local custom = tree._multiplayer_custom
	if custom == nil then
		custom = {}
		tree._multiplayer_custom = custom
	end
	if api == nil then
		custom[rootPath] = nil
		if next(custom) == nil then
			tree._multiplayer_custom = nil
		end
		return
	end
	api._tree = tree
	api:set_root_path(rootPath)
	custom[rootPath] = api
end

local function nodeApi(node)
	local tree = node._tree or Multiplayer.tree
	if tree == nil then
		return nil
	end
	if tree._multiplayer_custom and node._tree then
		return treeApi(tree, node:get_path())
	end
	return defaultApi(tree)
end

Multiplayer.apiOf = nodeApi

---------------------------------------------------------------------------------------------
-- Remote procedure calls
---------------------------------------------------------------------------------------------
-- {mode, sync, transfer, channel} of `method` on `node`, or nil when it is not an RPC method:
-- from `Node.rpc_config`, else from the `@rpc` annotations of the node's script (GD.rpcs).
function rpcConfig(node, method)
	local own = rawget(node, "_rpc_config")
	if own then
		local config = own[method]
		if config ~= nil then
			return config or nil
		end
	end
	local declared = node.__rpcs
	return declared and declared[method]
end

local function rpc(node, target: number, method: string, ...)
	if node._tree == nil then
		report(string.format("rpc '%s': the node is not inside the tree", tostring(method)))
		return ERR_UNCONFIGURED
	end
	local api = nodeApi(node)
	local config = rpcConfig(node, method)
	if config == nil then
		report(string.format("Unable to get the RPC configuration for the function \"%s\" at path: \"%s\". This happens when the method is missing or not marked for RPC in the local script.", tostring(method), node:get_path()))
		return ERR_INVALID_PARAMETER
	end
	local peer = api._peer
	if peer:get_connection_status() ~= CONNECTION_CONNECTED then
		report("Trying to call an RPC via a multiplayer peer which is not connected.")
		return ERR_CONNECTION_ERROR
	end
	local me = peer:get_unique_id()
	local callLocal = config[2] == "call_local"
	if target == me and not callLocal then
		report("RPC '" .. method .. "' on yourself is not allowed by selected mode.")
		return ERR_INVALID_PARAMETER
	end
	if target ~= me and #api._peers > 0 then
		local path = api:_path_of(node)
		if path ~= nil then
			local count = select("#", ...)
			local entry = { [0] = OP_RPC, path, method, ... }
			entry.n = count + 3
			peer:_send(target, config[3] == "reliable", Array.wrap(entry))
		end
	end
	if callLocal and (target == 0 or target == me or (target < 0 and target ~= -me)) then
		local fn = node[method]
		if type(fn) == "function" then
			local before = api._sender
			api._sender = me
			guarded(fn, node, ...)
			api._sender = before
		end
	end
	return OK
end

-- Node.rpc_config(method, config): config is a Dictionary {rpc_mode, transfer_mode,
-- call_local, channel} as Godot takes it, or null to make the method no RPC.
local function setRpcConfig(node, method: string, config)
	local own = rawget(node, "_rpc_config")
	if own == nil then
		own = {}
		node._rpc_config = own
	end
	if config == nil then
		own[method] = false
		return
	end
	local mode = config:get("rpc_mode", MultiplayerAPI.RPC_MODE_AUTHORITY)
	local transfer = config:get("transfer_mode", MultiplayerPeer.TRANSFER_MODE_RELIABLE)
	own[method] = {
		if mode == MultiplayerAPI.RPC_MODE_ANY_PEER then "any_peer" else "authority",
		if config:get("call_local", false) then "call_local" else "call_remote",
		if transfer == MultiplayerPeer.TRANSFER_MODE_RELIABLE then "reliable"
			elseif transfer == MultiplayerPeer.TRANSFER_MODE_UNRELIABLE then "unreliable"
			else "unreliable_ordered",
		config:get("channel", 0),
	}
end

local function setAuthority(node, id: number, recursive: boolean?)
	node._authority = id
	if recursive ~= false then
		for _, child in node._children do
			setAuthority(child, id, true)
		end
	end
end

local hooks = Node._net
hooks.api = nodeApi
hooks.rpc = rpc
hooks.rpc_config = setRpcConfig
hooks.set_authority = setAuthority
hooks.tree_api = treeApi
hooks.set_tree_api = setTreeApi

-- `some_method.rpc(...)` and `some_method.rpc_id(peer, ...)`
function Callable.rpc(self, ...)
	return rpc(self.obj, 0, self.method, ...)
end

function Callable.rpc_id(self, peer: number, ...)
	return rpc(self.obj, peer, self.method, ...)
end

---------------------------------------------------------------------------------------------
-- Frame hooks (scene/Classes.luau)
---------------------------------------------------------------------------------------------
local function eachApi(tree, fn, ...)
	fn(defaultApi(tree), ...)
	local custom = tree._multiplayer_custom
	if custom then
		local list = {}
		for _, api in custom do
			list[#list + 1] = api
		end
		for _, api in list do
			fn(api, ...)
		end
	end
end

function Multiplayer.attach(tree, _root)
	Multiplayer.tree = tree
	defaultApi(tree)
end

function Multiplayer.beginFrame(tree, _delta: number)
	if tree.multiplayer_poll then
		eachApi(tree, SceneMultiplayer.poll)
		-- The physics hears what the messages moved before it tells where its bodies are. (Godot
		-- polls in the idle frame, which ends with this.)
		tree._flush_transforms()
	end
end

-- Seconds between two times that a session sends, at least: a fast display has more frames than it needs messages.
Multiplayer.interval = 0
local unsent = 0

function Multiplayer.endFrame(tree, delta: number)
	unsent += delta
	if unsent >= Multiplayer.interval then
		local since = unsent
		unsent = 0
		eachApi(tree, SceneMultiplayer._flush, since)
	end
end

Multiplayer.MultiplayerPeer = MultiplayerPeer
Multiplayer.OfflineMultiplayerPeer = OfflineMultiplayerPeer
Multiplayer.RobloxMultiplayerPeer = LinkPeer
Multiplayer.MultiplayerAPI = MultiplayerAPI
Multiplayer.SceneMultiplayer = SceneMultiplayer
Multiplayer.rpcConfig = rpcConfig
Multiplayer.guarded = guarded
Multiplayer.report = report

return Multiplayer
