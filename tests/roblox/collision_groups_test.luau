--!nonstrict
-- Layers and masks as Roblox's collision groups (src/roblox/CollisionGroups.luau): what a client's part hits
-- before the server has registered its group, and when Roblox holds no more groups.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local T = require("../core/testkit")

local MOST = 32
local function place()
	local names, hits = { "Default" }, {}
	local function key(a: string, b: string): string
		return if a < b then a .. "|" .. b else b .. "|" .. a
	end
	local workspace = {}
	function workspace:IsCollisionGroupRegistered(name: string)
		return table.find(names, name) ~= nil
	end
	function workspace:GetRegisteredCollisionGroups()
		local list = {}
		for _, name in names do
			table.insert(list, { name = name })
		end
		return list
	end
	function workspace:GetMaxCollisionGroups()
		return MOST
	end
	function workspace:RegisterCollisionGroup(name: string)
		table.insert(names, name)
	end
	function workspace:CollisionGroupSetCollidable(a: string, b: string, on: boolean)
		hits[key(a, b)] = on
	end
	local listeners, sent = {}, {}
	local event = { OnServerEvent = { Connect = function(_, fn)
		table.insert(listeners, fn)
	end } }
	function event:FireServer(...)
		table.insert(sent, table.pack(...))
	end
	local folder = { FindFirstChild = function()
		return event
	end }
	local function load(server: boolean)
		return luau.load(fs.readFile("src/roblox/CollisionGroups.luau"), { debugName = "CollisionGroups", environment = {
			workspace = workspace,
			Instance = { new = function()
				return event
			end },
			game = { GetService = function()
				return { IsServer = function()
					return server
				end }
			end },
		} })()
	end
	return {
		folder = folder, server = load(true), client = load(false),
		answer = function()
			for _, args in sent do
				for _, fn in listeners do
					fn({}, table.unpack(args, 1, args.n))
				end
			end
			table.clear(sent)
		end,
		hit = function(a: string, b: string): boolean
			return hits[key(a, b)] ~= false
		end,
	}
end

local WORLD, PERSON, DEBRIS, PUSHER = 1, 2, 32, 64

T.section("a group that the server has not registered yet")
do
	local p = place()
	p.server.serve(p.folder)
	local onServer, onClient = p.server.finder(p.folder), p.client.finder(p.folder)
	local ground = onServer(WORLD, 0)
	local car, there = onServer(WORLD, WORLD)
	local person = onServer(PERSON, WORLD + PERSON)
	T.eq(there, true, "a server has its groups at once")

	local pusher
	pusher, there = onClient(PUSHER, 0)
	T.eq(there, false)
	T.ok(not p.hit(pusher, car), "what isn't to touch a car doesn't till then")
	T.ok(not p.hit(pusher, person) and not p.hit(pusher, ground))
	local debris = onClient(DEBRIS, WORLD + DEBRIS + PUSHER)
	T.ok(p.hit(debris, ground), "what falls on the ground does till then")
	p.answer()
	pusher, there = onClient(PUSHER, 0)
	T.eq(there, true, "then it is there")
	debris, there = onClient(DEBRIS, WORLD + DEBRIS + PUSHER)
	T.eq(there, true)
	T.ok(p.hit(pusher, debris) and not p.hit(pusher, car), "and hits what it should")
end

T.section("more groups than Roblox holds")
do
	local p = place()
	p.server.serve(p.folder)
	local onServer = p.server.finder(p.folder)
	local car = onServer(WORLD, WORLD)
	for i = 1, MOST do
		onServer(WORLD, i * 256)
	end
	local pusher, there = onServer(PUSHER, 0)
	T.eq(there, false)
	T.ok(not p.hit(pusher, car), "one that there is no room for still leaves the car alone")
	local ball = onServer(DEBRIS, WORLD)
	T.ok(p.hit(ball, car), "and one that should hit it does")
end

T.finish("collision_groups_test")
