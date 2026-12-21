--!nonstrict
-- The `Roblox` singleton (src/roblox/Api.luau) between a game's scripts and the lobbies of an
-- experience's servers: a server and its clients over an in-memory link, with other servers
-- on one simulated memory store.
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Platform = require("../../src/engine/core/Platform")
local Loopback = require("../../src/headless/Loopback")
local Lobbies = require("../../src/roblox/Lobbies")
local Api = require("../../src/roblox/Api")
local T = require("../core/testkit")
local tree = Main.boot({ autoloads = false, mainScene = "" })

local MAX = 4
local STEP = 1 / 60
local function frames(count: number)
	for _ = 1, count do
		Main.frame(STEP)
	end
end

-- The experience: one memory store, and what every server needs of Roblox.
local world = { store = {}, listed = {}, clock = 1000, teleports = {}, reserved = 0, friends = {}, seed = 7 }
local function services(job: string, private: string)
	return {
		lobbies = {
			get = function(key)
				return world.store[key]
			end,
			set = function(key, value, _ttl)
				world.store[key] = value
				return true
			end,
			remove = function(key)
				world.store[key] = nil
				return true
			end,
		},
		listed = {
			set = function(key, value, _ttl)
				world.listed[key] = value
				return true
			end,
			remove = function(key)
				world.listed[key] = nil
				return true
			end,
			range = function(count)
				local out = {}
				for key, value in world.listed do
					if #out < count then
						table.insert(out, { key = key, value = value })
					end
				end
				return out
			end,
		},
		reserve = function()
			world.reserved += 1
			return "code" .. world.reserved, "private" .. world.reserved
		end,
		teleport = function(player, target)
			table.insert(world.teleports, { user = player.user, code = target.code, job = target.job })
			return true
		end,
		friends = function(player, user)
			return world.friends[player.user .. ":" .. user] == true
		end,
		job = job,
		private = private,
		now = function()
			return world.clock
		end,
		random = function(n)
			world.seed = world.seed * 48271 % 2147483647
			return world.seed % n + 1
		end,
	}
end
local function sent(user: number)
	for i, teleport in world.teleports do
		if teleport.user == user then
			table.remove(world.teleports, i)
			return teleport
		end
	end
	return nil
end

-- One machine of the game: a branch of the tree with a MultiplayerAPI of its own.
local Node = Class.byName.Node
local SceneMultiplayer = Class.byName.SceneMultiplayer
local LinkPeer = Class.byName.RobloxMultiplayerPeer
local function machine(name: string)
	local branch = Node.new()
	branch.name = name
	tree.root:add_child(branch)
	local api = SceneMultiplayer.new()
	tree:set_multiplayer(api, "/root/" .. name)
	return api
end
local function heard(object, signal: string)
	local list = {}
	object:connect(signal, function(...)
		table.insert(list, { ... })
	end)
	return list
end

local hub = Loopback.new()
Platform.net = hub.net
local players = {} -- link -> player
local linking = nil -- the player whose client links next

local lobbies = Lobbies.new(services("job-1", ""))
T.ok(lobbies:start(MAX), "the server's lobby is registered")
local multiplayerS = machine("S")
local clients = {} -- user -> client singleton
local server = Api.server({
	lobbies = lobbies,
	run = function(work)
		work()
	end,
	multiplayer = function()
		return multiplayerS
	end,
	player = function(key)
		return players[key]
	end,
	send = function(player, name, value)
		clients[player.user]:answered(name, value)
	end,
})
hub.info = function(link)
	players[link] = linking
	return server:link_info(linking)
end
local serverPeer = LinkPeer.new()
serverPeer:create_server()
multiplayerS:set_multiplayer_peer(serverPeer)
local admitted = heard(server, "lobby_admitted")

local invitedTo = nil
local spoken = {}
local function client(name: string, player)
	local api = machine(name)
	local singleton = Api.client({
		multiplayer = function()
			return api
		end,
		send = function(word, value)
			server:asked(player, word, value)
		end,
		invite = function(code)
			invitedTo = code
		end,
		speaker = function(user, position, volumeDb, cutoffHz)
			table.insert(spoken, { user, position, volumeDb, cutoffHz })
		end,
	})
	clients[player.user] = singleton
	local function connect()
		linking = player
		local peer = LinkPeer.new()
		peer:create_client()
		api:set_multiplayer_peer(peer)
		frames(3)
		return peer
	end
	return api, singleton, connect
end

---------------------------------------------------------------------------------------------
T.section("arrival")
local ann = { user = 11, name = "Ann", follow = 0, launch = "" }
T.eq(server:settled(ann), false, "a player's link waits for their arrival")
T.eq(server:arrived(ann), "title", "the first player of a server gets its title")
T.eq(server:settled(ann), true)
local multiplayerA, robloxA, connectA = client("A", ann)
T.eq(robloxA:arrival()["action"], "title", "before the link there is only the title")
connectA()
local a = multiplayerA:get_unique_id()
T.ok(a >= 2, "the client linked")
T.eq(robloxA:arrival()["action"], "title")
T.eq(robloxA:arrival()["notice"], "")
T.eq(robloxA:lobby_code(), lobbies.id, "a client knows the id of its server's lobby")
T.eq(server:lobby_code(), lobbies.id)
T.eq(#lobbies.id, 6)

T.section("admit")
server:lobby_admit(a)
T.eq(#admitted, 0, "the scripts hear nothing outside their own frame")
server:pump()
T.eq(#admitted, 1)
T.eq(admitted[1][1], a)
T.eq(admitted[1][2], "enter", "the first player is let into the lobby")
local user = server:peer_user(a)
T.eq(user["id"], 11)
T.eq(user["name"], "Ann")
T.eq(server:peer_user(12345)["id"], 0, "a peer nobody is behind has no user")
server:lobby_admit(12345)
server:pump()
T.eq(admitted[2][2], "failed", "and is not let in")
server:lobby_members(Array.from({ a }), MAX, false)
T.eq(lobbies.record.players, 1, "the scripts' lobby is the registered one")
T.eq(lobbies.members[11], true)

T.section("listing")
local info = Dictionary.new()
info["name"] = "Ann"
info["players"] = 1
info["max_players"] = MAX
info["day"] = 2
server:lobby_list(info)
T.ok(world.listed[lobbies.id] ~= nil, "a listed lobby is in the public list")
T.eq(world.listed[lobbies.id].name, "Ann")
T.eq(world.listed[lobbies.id].day, 2)
server:lobby_unlist()
T.eq(world.listed[lobbies.id], nil, "and out of it once unlisted")

-- another server's lobby, listed
local other = Lobbies.new(services("job-2", ""))
other:start(MAX)
other:publish({ name = "Bo", players = 2, max_players = MAX, day = 5, listed = true, users = { 21, 22 } })

T.section("search")
local found = heard(robloxA, "lobby_found")
robloxA:lobby_search()
T.eq(#found, 0)
robloxA:pump()
T.eq(#found, 1, "a search is answered")
local list = found[1][1]
T.eq(list.n, 1, "with the lobbies other servers listed")
T.eq(list[0]["id"], other.id)
T.eq(list[0]["name"], "Bo")
T.eq(list[0]["players"], 2)
T.eq(list[0]["max_players"], MAX)
T.eq(list[0]["day"], 5)

T.section("join")
local joined = heard(robloxA, "lobby_joined")
robloxA:lobby_join(other.id)
robloxA:pump()
T.eq(joined[1][1], "sent", "joining another server's lobby sends the player there")
local teleport = sent(11)
T.ok(teleport ~= nil and teleport.job == "job-2", "to that server")
T.eq(world.store["T:11"].lobby, other.id, "with a ticket for its lobby")
world.store["T:11"] = nil
robloxA:lobby_join(string.lower(lobbies.id))
robloxA:pump()
T.eq(joined[2][1], "enter", "this server's own id means its lobby")
robloxA:lobby_join("NOSUCH")
robloxA:pump()
T.eq(joined[3][1], "failed", "an id nobody has fails")
robloxA:lobby_join(string.rep("x", 500))
robloxA:pump()
T.eq(joined[4][1], "failed", "and so does nonsense")

T.section("invite")
robloxA:lobby_invite()
T.eq(invitedTo, lobbies.id, "an invite carries the lobby's id")
local bea = { user = 12, name = "Bea", follow = 0, launch = lobbies.id }
T.eq(server:arrived(bea), "enter", "a player who comes by an invite goes straight in")
local multiplayerB, robloxB, connectB = client("B", bea)
local peerB = connectB()
T.eq(robloxB:arrival()["action"], "enter", "and their client is told so")
local b = multiplayerB:get_unique_id()
server:lobby_admit(b)
server:pump()
T.eq(admitted[#admitted][2], "enter")
server:lobby_members(Array.from({ a, b }), MAX, false)
T.eq(lobbies.record.players, 2)
peerB:close()
frames(2)
connectB()
T.eq(robloxB:arrival()["action"], "title", "what a player came for is told once")
b = multiplayerB:get_unique_id()

T.section("speakers")
robloxA:speaker_at(12, vector.create(1, 2, 3), -6, 4000)
T.eq(spoken[1], { 12, vector.create(1, 2, 3), -6, 4000 }, "a speaker goes to the platform as the game gave it")

T.section("strangers")
local cy = { user = 13, name = "Cy", follow = 0, launch = "" }
T.eq(server:arrived(cy), "sent", "a stranger to an unlisted lobby is sent to a server of their own")
T.ok(sent(13) ~= nil)
T.eq(server:settled(cy), false, "and their client does not link here")
server:stayed(cy)
T.eq(server:settled(cy), true, "unless they could not be sent")
T.eq(server:link_info(cy)["action"], "title")
server:departed(cy)
world.friends["14:11"] = true
local di = { user = 14, name = "Di", follow = 11, launch = "" }
T.eq(server:arrived(di), "enter", "a friend who follows a member goes straight in")

T.section("kick")
server:lobby_members(Array.from({ a, b }), MAX, false)
server:lobby_kick(b, "LOBBY_KICKED")
teleport = sent(12)
T.ok(teleport ~= nil and teleport.code ~= nil, "a kicked player is sent to a server of their own")
T.eq(lobbies.members[12], nil, "and is out of the lobby")
-- that server, as it starts and they arrive
local own = Lobbies.new(services("job-3", "private" .. world.reserved))
own:start(MAX)
local server3 = Api.server({
	lobbies = own,
	run = function(work)
		work()
	end,
	multiplayer = function()
		return nil
	end,
	player = function()
		return nil
	end,
	send = function() end,
})
T.eq(server3:arrived(bea), "title")
local told = server3:link_info(bea)
T.eq(told["action"], "title")
T.eq(told["notice"], "LOBBY_KICKED", "where the game's word waits for them")
T.eq(told["code"], own.id)
T.eq(server3:link_info(bea)["notice"], "", "once")

T.section("leaving")
server:departed(ann)
T.eq(lobbies.present[11], nil)
T.eq(server:settled(ann), false)

T.finish("api_test")
