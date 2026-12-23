--!nonstrict
-- Godot's high-level multiplayer over an in-memory link: one server and its clients in one
-- tree, each under a branch with a MultiplayerAPI of its own (SceneTree.set_multiplayer).
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Platform = require("../../src/engine/core/Platform")
local Loopback = require("../../src/headless/Loopback")
local T = require("../core/testkit")
local tree = Main.boot({ autoloads = false, mainScene = "" })
local GD = Main.GD

local errors = {}
Signal.setErrorHandler(function(message, _trace)
	table.insert(errors, tostring(message))
end)
local function took(pattern: string): boolean
	for i, message in errors do
		if string.find(message, pattern, 1, true) then
			table.remove(errors, i)
			return true
		end
	end
	return false
end

local now = 100
Platform.clock = function()
	return now
end
local STEP = 1 / 60
local function frames(count: number)
	for _ = 1, count do
		now += STEP
		Main.frame(STEP)
	end
end

local hub = Loopback.new()
Platform.net = hub.net

local Node = Class.byName.Node
local SceneMultiplayer = Class.byName.SceneMultiplayer
local LinkPeer = Class.byName.RobloxMultiplayerPeer
local MultiplayerPeer = Class.byName.MultiplayerPeer
local Spawner = Class.byName.MultiplayerSpawner
local Synchronizer = Class.byName.MultiplayerSynchronizer
local Config = Class.byName.SceneReplicationConfig

-- A script with RPC methods, as the transpiler writes one.
local Probe = GD.class("res://probe.gd", nil, "Node")
GD.members(Probe, { "calls" })
Probe.__rpcs = {
	any_local = { "any_peer", "call_local", "reliable", 0 },
	any_remote = { "any_peer", "call_remote", "reliable", 0 },
	auth_remote = { "authority", "call_remote", "reliable", 0 },
	fast = { "any_peer", "call_remote", "unreliable", 0 },
}
function Probe.__init(self)
	self.calls = {}
end
local function note(self, name, ...)
	table.insert(self.calls, { name = name, from = self:get_multiplayer():get_remote_sender_id(), args = { ... }, count = select("#", ...) })
end
function Probe.any_local(self, ...)
	note(self, "any_local", ...)
end
function Probe.any_remote(self, ...)
	note(self, "any_remote", ...)
end
function Probe.auth_remote(self, ...)
	note(self, "auth_remote", ...)
end
function Probe.fast(self, ...)
	note(self, "fast", ...)
end
function Probe.plain(self, ...)
	note(self, "plain", ...)
end

-- A replicated thing: `pos` replicates always, `hp` on change, `tag` only with the spawn.
local Thing = GD.class("res://thing.gd", nil, "Node")
GD.members(Thing, { "pos", "hp", "tag", "tag_at_ready", "bag" })
function Thing.__init(self)
	self.pos = vector.create(0, 0, 0)
	self.hp = 1
	self.tag = "made"
	self.tag_at_ready = ""
	self.bag = Array.new()
end
function Thing._ready(self)
	self.tag_at_ready = self.tag
end

local function thingConfig()
	local config = Config.new()
	config:add_property(".:pos")
	config:add_property(".:hp")
	config:property_set_replication_mode(".:hp", Config.REPLICATION_MODE_ON_CHANGE)
	config:add_property(".:tag")
	config:property_set_replication_mode(".:tag", Config.REPLICATION_MODE_NEVER)
	config:add_property(".:bag")
	config:property_set_replication_mode(".:bag", Config.REPLICATION_MODE_ON_CHANGE)
	return config
end

-- One machine: a branch of the tree with its own API, a probe, a spawner and what it spawns.
local machines = {}
local function machine(name: string)
	local m = { name = name, events = {}, spawned = {}, despawned = {} }
	local branch = Node.new()
	branch.name = name
	tree.root:add_child(branch)
	local api = SceneMultiplayer.new()
	tree:set_multiplayer(api, "/root/" .. name)
	local game = Node.new()
	game.name = "Game"
	branch:add_child(game)
	local probe = Probe.new()
	probe.name = "Probe"
	game:add_child(probe)
	local things = Node.new()
	things.name = "Things"
	game:add_child(things)
	local spawner = Spawner.new()
	spawner.name = "Spawner"
	spawner:set_spawn_path("../Things")
	spawner:set_spawn_function(function(data)
		local thing = Thing.new()
		thing.name = data:get("name", "thing")
		thing.hp = data:get("hp", 1)
		thing._owner = data:get("owner", 1)
		if api:is_server() then
			thing.tag = "from the server"
		end
		local sync = Synchronizer.new()
		sync.name = "Sync"
		sync:set_replication_config(thingConfig())
		thing:add_child(sync)
		thing:set_multiplayer_authority(thing._owner)
		return thing
	end)
	game:add_child(spawner)
	spawner:connect("spawned", function(node)
		table.insert(m.spawned, node.name)
	end)
	spawner:connect("despawned", function(node)
		table.insert(m.despawned, node.name)
	end)
	for _, signal in { "peer_connected", "peer_disconnected", "connected_to_server", "connection_failed", "server_disconnected" } do
		api:connect(signal, function(id)
			table.insert(m.events, if id then signal .. " " .. tostring(id) else signal)
		end)
	end
	m.branch, m.api, m.probe, m.things, m.spawner = branch, api, probe, things, spawner
	machines[name] = m
	return m
end

local function happened(m, event: string): boolean
	local at = table.find(m.events, event)
	if at then
		table.remove(m.events, at)
		return true
	end
	return false
end

-- The calls a probe took since the last look.
local function calls(m)
	local list = m.probe.calls
	m.probe.calls = {}
	return list
end

local function connect(m)
	local peer = LinkPeer.new()
	T.eq(peer:create_client(), 0, m.name .. " starts connecting")
	m.api:set_multiplayer_peer(peer)
	return peer
end

---------------------------------------------------------------------------------------------
T.section("offline")
local S = machine("S")
T.eq(S.api:is_server(), true, "a tree with no session is its own server")
T.eq(S.api:get_unique_id(), 1)
T.eq(S.api:get_peers().n, 0)
T.eq(S.probe:is_multiplayer_authority(), true)
T.eq(S.probe:get_multiplayer(), S.api, "a node's API is its branch's")
T.eq(tree:get_multiplayer("/root/S/Game"), S.api)
T.ok(tree:get_multiplayer() ~= S.api, "the tree's own API is another")
S.probe:rpc("any_local", 1)
local got = calls(S)
T.eq(#got, 1, "call_local runs here with nobody connected")
T.eq(got[1].from, 1, "a local call's sender is this machine")
S.probe:rpc("any_remote", 1)
T.eq(#calls(S), 0, "call_remote does not run here")
S.probe:rpc("plain")
T.ok(took("Unable to get the RPC configuration"), "a method that is no RPC is refused")
T.eq(#calls(S), 0)

---------------------------------------------------------------------------------------------
T.section("connecting")
local serverPeer = LinkPeer.new()
T.eq(serverPeer:create_server(), 0)
S.api:set_multiplayer_peer(serverPeer)
T.eq(S.api:is_server(), true)
local A, B = machine("A"), machine("B")
hub.info = function(_client)
	return "hello"
end
local peerA = connect(A)
T.eq(peerA:get_connection_status(), MultiplayerPeer.CONNECTION_CONNECTING)
T.eq(A.api:is_server(), false, "a connecting client is no server")
T.eq(A.api:get_unique_id(), 0, "a client has no id before the server's welcome")
A.probe:rpc("any_local", 1)
T.ok(took("not connected"), "no RPC while connecting")
frames(3)
T.ok(happened(A, "connected_to_server"), "the client hears it is connected")
T.ok(happened(A, "peer_connected 1"))
local a = A.api:get_unique_id()
T.ok(a >= 2, "the server gave the client an id")
T.ok(happened(S, "peer_connected " .. a), "the server hears of the client")
T.eq(peerA:get_link_info(), "hello", "what the platform says about a client reaches it")
local peerB = connect(B)
frames(3)
local b = B.api:get_unique_id()
T.ok(b >= 2 and b ~= a, "every client has its own id")
T.ok(happened(B, "connected_to_server") and happened(B, "peer_connected 1") and happened(B, "peer_connected " .. a), "a client hears of the clients before it")
T.ok(happened(A, "peer_connected " .. b), "a client hears of the clients after it")
T.ok(happened(S, "peer_connected " .. b))
T.eq(A.api:get_peers().n, 2)
T.eq(S.api:get_peers().n, 2)
T.eq(#errors, 0, "no errors: " .. table.concat(errors, "; "))

---------------------------------------------------------------------------------------------
T.section("rpc")
A.probe:rpc("any_local", 5, nil, "x", nil)
got = calls(A)
T.eq(#got, 1, "call_local runs on the caller")
T.eq(got[1].from, a, "with the caller as sender")
frames(2)
got = calls(S)
T.eq(#got, 1, "a broadcast reaches the server")
T.eq(got[1].from, a)
T.eq(got[1].count, 4, "null arguments keep their place")
T.eq(got[1].args[1], 5)
T.eq(got[1].args[2], nil)
T.eq(got[1].args[3], "x")
frames(1)
got = calls(B)
T.eq(#got, 1, "a broadcast reaches the other client through the server")
T.eq(got[1].from, a, "which sees who sent it")
T.eq(got[1].count, 4)
T.eq(#calls(A), 0, "and never comes back")

A.probe:rpc_id(1, "any_local", 1)
frames(3)
T.eq(#calls(S), 1, "rpc_id(1) reaches the server")
T.eq(#calls(B) + #calls(A), 0, "and only it")
A.probe:rpc_id(b, "any_remote", 2)
frames(3)
got = calls(B)
T.eq(#got, 1, "rpc_id reaches another client")
T.eq(got[1].from, a)
T.eq(#calls(S) + #calls(A), 0, "and only it")
A.probe:rpc_id(-b, "any_remote", 3)
frames(3)
T.eq(#calls(S), 1, "a negative id leaves that peer out")
T.eq(#calls(B), 0)
A.probe:rpc_id(a, "any_local", 4)
T.eq(#calls(A), 1, "rpc_id to yourself runs here when the method calls locally")
frames(3)
T.eq(#calls(S) + #calls(B), 0)
A.probe:rpc_id(a, "any_remote", 4)
T.ok(took("on yourself is not allowed"), "and is refused when it does not")
T.eq(#calls(A), 0)
Signal.Callable.new(B.probe, "any_remote"):rpc_id(1, "by callable")
frames(2)
got = calls(S)
T.eq(#got, 1, "method.rpc_id(...) is the same call")
T.eq(got[1].args[1], "by callable")
Signal.Callable.new(S.probe, "any_remote"):rpc()
frames(2)
T.eq(#calls(A) + #calls(B), 2, "method.rpc() too")

-- values survive the trip
local d = Dictionary.new()
d["k"] = Array.from({ 1, "two", vector.create(1, 2, 3) })
S.probe:rpc("any_remote", d, 1.5, true, "")
frames(2)
got = calls(A)
T.eq(got[1].args[1]["k"][2], vector.create(1, 2, 3), "containers and vectors arrive whole")
T.eq(got[1].args[2], 1.5)
T.eq(got[1].args[3], true)
T.eq(got[1].args[4], "")
calls(B)

T.section("rpc authority")
A.probe:rpc("auth_remote")
frames(3)
T.eq(#calls(S) + #calls(B), 0, "an authority RPC from someone else is not run")
T.ok(took("is not allowed on node"), "and is reported")
T.ok(took("is not allowed on node"), "by each peer that got it")
A.probe:rpc("auth_remote")
frames(3)
T.eq(#errors, 0, "once")
S.probe:rpc("auth_remote")
frames(2)
T.eq(#calls(A), 1, "the authority's call runs")
T.eq(#calls(B), 1)
T.eq(#calls(S), 0, "call_remote: not on the caller")
for _, m in { S, A, B } do
	m.probe:set_multiplayer_authority(a)
end
T.eq(A.probe:is_multiplayer_authority(), true)
T.eq(S.probe:is_multiplayer_authority(), false)
T.eq(S.probe:get_multiplayer_authority(), a)
A.probe:rpc("auth_remote")
frames(3)
T.eq(#calls(S), 1, "a client that has the authority may call")
T.eq(#calls(B), 1)
for _, m in { S, A, B } do
	m.probe:set_multiplayer_authority(1)
end

T.section("rpc_config")
local config = Dictionary.new()
config["rpc_mode"] = 1
config["call_local"] = true
config["transfer_mode"] = MultiplayerPeer.TRANSFER_MODE_RELIABLE
for _, m in { S, A, B } do
	m.probe:rpc_config("plain", config)
end
B.probe:rpc("plain", 9)
T.eq(#calls(B), 1, "a method configured by rpc_config calls locally")
frames(3)
T.eq(#calls(S) + #calls(A), 2, "and remotely")
for _, m in { S, A, B } do
	m.probe:rpc_config("plain", nil)
end
B.probe:rpc("plain", 9)
T.ok(took("Unable to get the RPC configuration"), "until the configuration is taken away")

T.section("unreliable")
A.probe:rpc("fast", 1)
frames(3)
T.eq(#calls(S) + #calls(B), 2, "unreliable calls arrive on a link that loses nothing")
hub.lose = function()
	return true
end
A.probe:rpc("fast", 2)
A.probe:rpc("any_remote", 3)
frames(3)
got = calls(S)
T.eq(#got, 1, "a lost unreliable call is gone, a reliable one is not")
T.eq(got[1].name, "any_remote")
calls(B)
A.probe:rpc("fast", string.rep("x", 2000))
frames(3)
T.eq(#calls(S), 1, "a call too large for an unreliable buffer goes reliably")
calls(B)
hub.lose = nil

T.section("missing node")
local stray = Probe.new()
stray.name = "Stray"
A.branch:get_node("Game"):add_child(stray)
stray:rpc("any_remote", 1)
frames(3)
T.ok(took("node not found"), "a call for a node that is not there is reported")
T.ok(took("node not found"), "by each peer that lacks it")
stray:rpc("any_remote", 1)
frames(3)
T.eq(#errors, 0, "once")
stray:queue_free()
frames(1)

---------------------------------------------------------------------------------------------
T.section("spawn")
local function data(name: string, hp: number, owner: number?)
	local out = Dictionary.new()
	out["name"] = name
	out["hp"] = hp
	out["owner"] = owner or 1
	return out
end
T.eq(A.spawner:spawn(data("nope", 1)), nil, "only the authority spawns")
T.ok(took("only the spawner's authority"))
local t1 = S.spawner:spawn(data("t1", 3))
T.ok(t1 ~= nil and t1:get_parent() == S.things, "the spawned node is under the spawn path")
T.eq(t1.tag_at_ready, "from the server")
frames(2)
local a1, b1 = A.things:get_node_or_null("t1"), B.things:get_node_or_null("t1")
T.ok(a1 ~= nil and b1 ~= nil, "every client has the node")
T.eq(a1.hp, 3, "made by its own spawn function from the data")
T.eq(a1.tag_at_ready, "from the server", "with the server's state set before it is ready")
T.eq(A.spawned[1], "t1", "and the spawner says so")
T.eq(#S.spawned, 0, "the authority's spawner does not")
local t2 = S.spawner:spawn(data("t1", 4))
T.eq(t2.name, "t2", "a taken name is made unique")
frames(2)
T.ok(A.things:get_node_or_null("t2") ~= nil, "and the clients use the server's name")
T.eq(A.things:get_node("t2").hp, 4)

T.section("synchronizer")
t1.pos = vector.create(1, 2, 3)
frames(2)
T.eq(a1.pos, vector.create(1, 2, 3), "a property that replicates always reaches the clients")
T.eq(b1.pos, vector.create(1, 2, 3))
local synced, deltas = 0, 0
a1:get_node("Sync"):connect("synchronized", function()
	synced += 1
end)
a1:get_node("Sync"):connect("delta_synchronized", function()
	deltas += 1
end)
local before = hub.sent
frames(10)
T.eq(hub.sent, before, "nothing is sent while nothing changes")
frames(40)
T.ok(hub.sent > before, "an unchanged state is sent again after a while")
T.ok(synced >= 1, "and the synchronizer says when a state arrived")
t1.hp = 9
frames(2)
T.eq(a1.hp, 9, "a property that replicates on change reaches the clients")
T.eq(b1.hp, 9)
T.eq(deltas, 1, "once")
t1.bag:append("coin")
frames(2)
T.eq(a1.bag.n, 1, "a container changed in place counts as changed")
T.eq(deltas, 2)
t1.tag = "changed later"
frames(40)
T.eq(a1.tag, "from the server", "a property that never replicates stays as spawned")
a1.pos = vector.create(9, 9, 9)
frames(40)
T.eq(t1.pos, vector.create(1, 2, 3), "a peer without the authority changes nothing for the others")
T.eq(a1.pos, vector.create(1, 2, 3), "and is put right by the next state")

hub.lose = function()
	return true
end
t1.pos = vector.create(4, 5, 6)
frames(5)
T.eq(a1.pos, vector.create(1, 2, 3), "a lost state does not arrive")
hub.lose = nil
frames(40)
T.eq(a1.pos, vector.create(4, 5, 6), "the next one does")

-- a node whose authority passes to a client
for _, m in { S, A, B } do
	m.things:get_node("t2"):set_multiplayer_authority(a)
end
A.things:get_node("t2").pos = vector.create(2, 2, 2)
frames(4)
T.eq(S.things:get_node("t2").pos, vector.create(2, 2, 2), "a node replicates from whoever has its authority")
T.eq(B.things:get_node("t2").pos, vector.create(2, 2, 2))

-- a client has the authority over its own thing from the start
S.spawner:spawn(data("mine", 5, b))
frames(3)
local s2, a2, b2 = S.things:get_node("mine"), A.things:get_node("mine"), B.things:get_node("mine")
T.eq(a2:get_node("Sync"):get_multiplayer_authority(), b, "the spawn function gives the node to its owner on every machine")
b2.pos = vector.create(7, 7, 7)
b2.hp = 70
frames(4)
T.eq(s2.pos, vector.create(7, 7, 7), "a client's own node replicates to the server")
T.eq(a2.pos, vector.create(7, 7, 7), "and to the other clients")
T.eq(s2.hp, 70)
T.eq(a2.hp, 70)
s2.pos = vector.create(0, 1, 0)
frames(40)
T.eq(b2.pos, vector.create(7, 7, 7), "the server cannot overrule it")

T.section("late join")
local C = machine("C")
connect(C)
frames(4)
local c = C.api:get_unique_id()
local c1, c2 = C.things:get_node_or_null("t1"), C.things:get_node_or_null("mine")
T.ok(c1 ~= nil and c2 ~= nil, "a client that connects later gets what was spawned")
T.eq(C.spawned[1], "t1", "in the order it was spawned")
T.eq(c1.hp, 9, "with the state it has by then")
T.eq(c1.pos, vector.create(4, 5, 6))
T.eq(c1.tag, "changed later")
frames(40)
T.eq(c2.hp, 70, "and the on-change values of a node another client has")
T.eq(c2.pos, vector.create(7, 7, 7))
T.ok(happened(A, "peer_connected " .. c) and happened(B, "peer_connected " .. c))

T.section("despawn")
t1:queue_free()
frames(3)
T.eq(A.things:get_node_or_null("t1"), nil, "a node the authority frees goes everywhere")
T.eq(B.things:get_node_or_null("t1"), nil)
T.eq(C.things:get_node_or_null("t1"), nil)
T.eq(A.despawned[1], "t1", "and the spawner says so")
T.ok(A.things:get_node_or_null("t2") ~= nil, "the others stay")
T.eq(#errors, 0, "no errors: " .. table.concat(errors, "; "))

---------------------------------------------------------------------------------------------
T.section("leaving")
peerB:close()
T.eq(peerB:get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED)
B.api:set_multiplayer_peer(nil)
T.eq(B.api:is_server(), true, "a machine that left is its own server again")
frames(3)
T.ok(happened(S, "peer_disconnected " .. b), "the server hears a client leave")
T.ok(happened(A, "peer_disconnected " .. b), "and so do the other clients")
T.eq(S.api:get_peers().n, 2)
T.eq(A.api:get_peers().n, 2)
S.api:disconnect_peer(c)
T.ok(happened(S, "peer_disconnected " .. c), "the server can drop a client")
frames(2)
T.ok(happened(C, "server_disconnected"), "which hears the server is gone")
T.eq(C.api:get_peers().n, 0)
T.ok(happened(A, "peer_disconnected " .. c))
-- a new connection is a new peer
local peerB2 = connect(B)
frames(3)
local b2id = B.api:get_unique_id()
T.ok(b2id ~= b and b2id >= 2, "a client that connects again is a new peer")
T.ok(happened(B, "connected_to_server"))
T.ok(B.things:get_node_or_null("t2") ~= nil)
serverPeer:close()
frames(2)
T.ok(happened(A, "server_disconnected"), "the server closing ends every client's session")
T.ok(happened(B, "server_disconnected"))
T.eq(peerB2:get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED)

T.section("no server")
local D = machine("D")
local peerD = connect(D)
frames(3)
T.eq(peerD:get_connection_status(), MultiplayerPeer.CONNECTION_CONNECTING, "a client waits for a server")
now += 60
frames(2)
T.ok(happened(D, "connection_failed"), "and gives up after a while")
T.eq(peerD:get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED)

T.section("a session replaced from its own event")
-- A server that, as its last client leaves, closes its session and goes offline (to open a new
-- one later) hasn't lost a server: the closed peer it replaced isn't its session any more.
local E = machine("E")
local hostE = LinkPeer.new()
T.eq(hostE:create_server(), 0)
E.api:set_multiplayer_peer(hostE)
local F = machine("F")
local peerF = connect(F)
frames(3)
local f = F.api:get_unique_id()
T.ok(happened(E, "peer_connected " .. f), "a client joins the new server")
E.api:connect("peer_disconnected", function(_id)
	if E.api:get_peers().n == 0 then
		hostE:close()
		E.api:set_multiplayer_peer(nil)
	end
end)
peerF:close()
F.api:set_multiplayer_peer(nil)
frames(3)
T.ok(happened(E, "peer_disconnected " .. f), "the server hears its last client leave")
T.eq(happened(E, "server_disconnected"), false, "and, offline now by its own doing, doesn't hear its server's gone")
T.eq(E.api:is_server(), true)
T.eq(E.api:get_unique_id(), 1)
T.eq(#errors, 0, "no errors: " .. table.concat(errors, "; "))

T.section("a body moved from a message")
-- What a message moves stays there: the physics, which tells where its bodies are next, hears of it first.
local G = machine("G")
local hostG = LinkPeer.new()
T.eq(hostG:create_server(), 0)
G.api:set_multiplayer_peer(hostG)
local falling = Class.instantiate(Class.byName.RigidBody3D)
local collision = Class.instantiate(Class.byName.CollisionShape3D)
collision:set_shape(Class.instantiate(Class.byName.BoxShape3D))
falling:add_child(collision)
tree.root:add_child(falling)
frames(5)
G.api:connect("peer_connected", function(_id)
	falling:set_position(vector.create(40, 30, 20))
end)
connect(machine("H"))
frames(3)
T.ok(vector.magnitude(falling.position - vector.create(40, 30, 20)) < 1, `the body is where it was put: {falling.position}`)

T.finish("multiplayer_test")
