--!nonstrict
-- Lobbies across servers (src/roblox/Lobbies.luau), with several simulated servers on one simulated memory store:
-- a server's first player gets its title and its lobby; friends are let in and strangers sent to servers of their
-- own; a listed lobby is found and joined from another server, an unlisted one by its id; followed friends and
-- invites lead to the right server; kicked players leave with the game's word; full, closed and dead lobbies are
-- off the list; ids typed by hand are read; store failures are survived; a single server with no teleports (Studio)
-- still shares its lobby.

local T = require("../core/testkit")
local Lobbies = require("../../src/roblox/Lobbies")

local MAX = 4

-- One experience: a clock, the two stores (values expire), its servers, who's friends, and where players were sent
local function world()
	local w = {time = 0, lobbies = {}, listed = {}, reserved = 0, jobs = 0, sent = {}, down = false, range_calls = 0,
		seed = 1, friends = {}, by_code = {}, by_job = {}, teleports = true, all_friends = false}

	local function store(map)
		local s = {}
		function s.get(key)
			if w.down then
				return nil
			end
			local item = map[key]
			if item == nil or item.expires <= w.time then
				return nil
			end
			return item.value
		end
		function s.set(key, value, ttl)
			if w.down then
				return false
			end
			-- (a store holds its own copy)
			local copy = value
			if type(value) == "table" then
				copy = table.clone(value)
			end
			map[key] = {value = copy, expires = w.time + ttl}
			return true
		end
		function s.remove(key)
			if w.down then
				return false
			end
			map[key] = nil
			return true
		end
		function s.range(count)
			if w.down then
				return nil
			end
			w.range_calls += 1
			local keys = {}
			for key, item in map do
				if item.expires > w.time then
					table.insert(keys, key)
				end
			end
			table.sort(keys)
			local items = {}
			for i = 1, math.min(count, #keys) do
				items[i] = {key = keys[i], value = map[keys[i]].value}
			end
			return items
		end
		return s
	end

	-- A server of the experience, started: a public one, or the reserved one with that private server id
	function w.server(private, config, max_players)
		w.jobs += 1
		local job = "job" .. w.jobs
		local server = Lobbies.new({
			lobbies = store(w.lobbies),
			listed = store(w.listed),
			job = job,
			private = private or "",
			now = function()
				return w.time
			end,
			random = function(n)
				w.seed = (w.seed * 48271) % 2147483647 -- (Park and Miller's: exact in a double)
				return w.seed % n + 1
			end,
			reserve = function()
				if w.down or not w.teleports then
					return nil
				end
				w.reserved += 1
				return "code" .. w.reserved, "private" .. w.reserved
			end,
			teleport = function(player, target)
				if not w.teleports then
					return false
				end
				w.sent[player.user] = target
				return true
			end,
			friends = function(player, user)
				return w.all_friends or w.friends[player.user .. ":" .. user] == true
			end,
		}, config)
		server:start(max_players or MAX)
		w.by_job[job] = server
		return server
	end

	function w.befriend(a, b)
		w.friends[a.user .. ":" .. b.user] = true
		w.friends[b.user .. ":" .. a.user] = true
	end

	-- The server a player was last sent to (a reserved one starts as its first player gets there), the player having
	-- left `from`
	function w.follow(player, from)
		local target = w.sent[player.user]
		w.sent[player.user] = nil
		if from ~= nil then
			from:depart(player)
		end
		if target.job ~= nil then
			return w.by_job[target.job]
		end
		if w.by_code[target.code] == nil then
			w.by_code[target.code] = w.server("private" .. string.sub(target.code, 5))
		end
		return w.by_code[target.code]
	end
	return w
end

local function person(user, name)
	return {user = user, name = name, follow = 0, launch = ""}
end

-- The game's word after a player's let in: who's in the lobby
local function seat(server, name, users, listed, day)
	return server:publish({name = name, players = #users, max_players = MAX, day = day or 0, listed = listed or false,
		users = users})
end

T.section("a server's lobby")
do
	local w = world()
	local a = w.server()
	local roxy = person(101, "Roxy")
	T.eq(#a.id, 6, "a lobby's id has six letters")
	T.ok(w.server().id ~= a.id, "and another server's lobby has another")
	T.eq(a:arrive(roxy), "title", "the first player in a server sees the title")
	T.eq(a:play(roxy), "enter", "and Play puts them in its lobby")
	seat(a, "Roxy", {101})
	T.eq(#w.server():list(), 0, "a lobby isn't on the public list till it's listed")
	T.eq(a:play(roxy), "enter", "someone in the lobby is let in again")
end

T.section("friends and strangers")
do
	local w = world()
	local a = w.server()
	local roxy, bean, gus, kit = person(101, "Roxy"), person(102, "Bean"), person(103, "Gus"), person(104, "Kit")
	w.befriend(roxy, bean)
	a:arrive(roxy)
	a:play(roxy)
	seat(a, "Roxy", {101})

	-- A friend who followed is in at once; a friend who turned up some other way gets the title, and Play lets them in
	local follower = person(102, "Bean")
	follower.follow = 101
	T.eq(a:arrive(follower), "enter", "a friend who followed a member is straight in the lobby")
	seat(a, "Roxy", {101, 102})
	w.befriend(gus, bean)
	T.eq(a:arrive(gus), "title", "a member's friend isn't sent away")
	T.eq(a:play(gus), "enter", "and Play lets them in")
	seat(a, "Roxy", {101, 102, 103})

	-- A stranger's sent to a server of their own
	local action = a:arrive(kit)
	T.eq(action, "sent", "a stranger to an unlisted lobby is sent on")
	T.ok(w.sent[104].code ~= nil, "to a reserved server")
	local own = w.follow(kit, a)
	T.ok(own ~= a, "which is another server")
	T.eq(own.record.code, "code1", "that learnt its own access code")
	T.eq(own:arrive(kit), "title", "where they see the title")
	T.eq(own:play(kit), "enter", "and Play gives them its lobby")
	T.eq(a.present[104], nil, "and they're no longer in the first server")
end

T.section("strangers sharing a server with no lobby yet")
do
	local w = world()
	local a = w.server()
	local roxy, kit = person(101, "Roxy"), person(104, "Kit")
	T.eq(a:arrive(roxy), "title")
	T.eq(a:arrive(kit), "title", "nobody's in the lobby: a second stranger stays")
	T.eq(a:play(roxy), "enter")
	seat(a, "Roxy", {101})
	T.eq(a:play(kit), "sent", "the lobby's taken: Play sends the other to their own")
	local own = w.follow(kit, a)
	T.eq(own:arrive(kit), "enter", "which they arrive in the lobby of, having pressed Play")
end

T.section("the public list, across servers")
do
	local w = world()
	local a, b = w.server(), w.server()
	local roxy, bean = person(101, "Roxy"), person(102, "Bean")
	a:arrive(roxy)
	a:play(roxy)
	seat(a, "Roxy", {101})
	b:arrive(bean)
	T.eq(#b:list(), 0, "unlisted: not found")

	seat(a, "Roxy", {101}, true)
	w.time += 10 -- (past b's cached list)
	local list = b:list()
	T.eq(#list, 1, "listed: another server finds it")
	T.eq(list[1].id, a.id)
	T.eq(list[1].name, "Roxy")
	T.eq(list[1].players, 1)
	T.eq(list[1].max_players, MAX)
	T.eq(list[1].day, 0)
	T.eq(list[1].code, nil, "the list doesn't say how a server's reached")
	T.eq(list[1].job, nil)

	T.eq(b:join(bean, list[1].id), "sent", "a listed lobby's joined from another server")
	T.eq(w.sent[102].job, a.services.job, "a public server's reached by its job id")
	T.eq(w.follow(bean, b), a)
	T.eq(a:arrive(bean), "enter", "and the player arrives in its lobby")
	seat(a, "Roxy", {101, 102}, true, 3)
	w.time += 10
	T.eq(b:list()[1].players, 2, "the list hears of who's in it")
	T.eq(b:list()[1].day, 3, "and of the run's day")

	-- A stranger Roblox put in a listed lobby's server is welcome
	local kit = person(104, "Kit")
	T.eq(a:arrive(kit), "title", "a stranger to a listed lobby stays")
	T.eq(a:play(kit), "enter")
	seat(a, "Roxy", {101, 102, 104}, true, 3)

	-- A second lobby with fewer players: listed after the fuller one
	local gus = person(103, "Gus")
	b:arrive(gus)
	b:play(gus)
	seat(b, "Gus", {103}, true)
	local c = w.server()
	list = c:list()
	T.eq(#list, 2)
	T.eq(list[1].id, a.id, "the fuller lobby first")
	T.eq(list[2].id, b.id)

	-- Full: off the list, and not joined
	seat(a, "Roxy", {101, 102, 104, 105}, true, 3)
	w.time += 10
	list = c:list()
	T.eq(#list, 1, "a full lobby leaves the list")
	T.eq(list[1].id, b.id)
	local late = person(106, "Late")
	local result, why = c:join(late, a.id)
	T.eq(result, "failed")
	T.eq(why, "full")
	T.eq(a:play(late), "sent", "a full lobby lets nobody in: Play sends them to their own")
	seat(a, "Roxy", {101, 102, 104}, true, 3)
	w.time += 10
	T.eq(#c:list(), 2, "with room again, it's back")

	-- Unlisted again, then closed
	seat(a, "Roxy", {101, 102, 104}, false, 3)
	w.time += 10
	T.eq(#c:list(), 1, "unlisted again: gone from the list")
	a:close()
	result, why = c:join(late, a.id)
	T.eq(result, "failed")
	T.eq(why, "gone")
end

T.section("an unlisted lobby, by its id")
do
	T.eq(Lobbies.clean_id(" ab-c1 0 "), "ABC10")
	T.eq(Lobbies.clean_id("oil"), "011")
	T.eq(Lobbies.clean_id(nil), "")
	local w = world()
	local a, b = w.server(), w.server()
	local roxy, kit = person(101, "Roxy"), person(104, "Kit")
	a:arrive(roxy)
	a:play(roxy)
	seat(a, "Roxy", {101})
	b:arrive(kit)
	local typed = string.lower(string.sub(a.id, 1, 3)) .. " - " .. string.sub(a.id, 4)
	T.eq(b:join(kit, typed), "sent", "an id typed in lower case with a dash joins")
	T.eq(w.follow(kit, b), a)
	T.eq(a:arrive(kit), "enter", "a stranger who came by the id is let in")
	local result, why = b:join(kit, "")
	T.eq(result, "failed")
	T.eq(why, "gone")
	result, why = b:join(kit, "ZZZZZZ")
	T.eq(why, "gone", "an id no lobby has")

	-- This server's own id: no teleport
	local gus = person(103, "Gus")
	a:arrive(gus) -- (sent on, as a stranger; say the send hadn't happened yet)
	w.sent[103] = nil
	T.eq(a:join(gus, a.id), "enter", "the id of the server a player's in lets them into its lobby")
	T.eq(w.sent[103], nil)
end

T.section("following a friend, and invites")
do
	local w = world()
	local a = w.server()
	local kit, roxy, bean = person(104, "Kit"), person(101, "Roxy"), person(102, "Bean")
	-- Roxy ends up in a reserved server (a stranger to Kit's lobby)
	a:arrive(kit)
	a:play(kit)
	seat(a, "Kit", {104})
	T.eq(a:arrive(roxy), "sent")
	local r = w.follow(roxy, a)
	r:arrive(roxy)
	r:play(roxy)
	seat(r, "Roxy", {101})

	-- Bean follows Roxy: Roblox can't put them in a reserved server, so they land in some public one
	local b = w.server()
	local follower = person(102, "Bean")
	follower.follow = 101
	T.eq(b:arrive(follower), "sent", "a follower's sent to the friend's server")
	T.eq(w.sent[102].code, "code1", "a reserved server's reached by its access code")
	T.eq(w.follow(follower, b), r)
	T.eq(r:arrive(follower), "enter", "and arrives in the friend's lobby")
	T.eq(w.lobbies["T:102"], nil, "a ticket's used once")

	-- A friend at the title of the same server: the follower waits there too
	local c = w.server()
	local gus, pal = person(103, "Gus"), person(107, "Pal")
	c:arrive(gus)
	pal.follow = 103
	T.eq(c:arrive(pal), "title", "a follower of a player at the title gets the title")

	-- An invite names the lobby: from another server, and from its own
	local d = w.server()
	local guest = person(108, "Guest")
	guest.launch = string.lower(r.id)
	T.eq(d:arrive(guest), "sent", "an invited player's sent to the lobby they were invited to")
	T.eq(w.follow(guest, d), r)
	guest.launch = ""
	T.eq(r:arrive(guest), "enter")
	local invited = person(109, "Invited")
	invited.launch = a.id
	T.eq(a:arrive(invited), "enter", "an invite to the server's own lobby lets a stranger in")

	-- An invite to a lobby that's gone: the title
	local e = w.server()
	local stale = person(110, "Stale")
	stale.launch = "ZZZZZZ"
	T.eq(e:arrive(stale), "title", "an invite to no lobby gives the title")
end

T.section("kicks")
do
	local w = world()
	local a = w.server()
	local roxy, bean = person(101, "Roxy"), person(102, "Bean")
	w.befriend(roxy, bean)
	a:arrive(roxy)
	a:play(roxy)
	a:arrive(bean)
	a:play(bean)
	seat(a, "Roxy", {101, 102})
	T.eq(a:kick(bean, "KICKED"), true, "a kicked player's sent on")
	T.eq(a.members[102], nil, "and out of the lobby at once")
	local own = w.follow(bean, a)
	local action, notice = own:arrive(bean)
	T.eq(action, "title", "to the title of a server of their own")
	T.eq(notice, "KICKED", "with the game's word for them")
	local again, none = own:arrive(bean)
	T.eq(none, nil, "told once")
	T.eq(again, "title")
end

T.section("room")
do
	local w = world()
	local a = w.server(nil, nil, 2)
	local roxy, bean, gus = person(101, "Roxy"), person(102, "Bean"), person(103, "Gus")
	w.all_friends = true
	a:arrive(roxy)
	a:arrive(bean)
	a:arrive(gus)
	T.eq(a:play(roxy), "enter")
	T.eq(a:play(bean), "enter")
	T.eq(a:play(gus), "sent", "players let in count before the game's said so: no room for a third")
	T.eq(a:admits(gus), false)
	a:depart(bean)
	T.eq(a:admits(gus), true, "a player who's left makes room")
end

T.section("the list is cached on a server")
do
	local w = world()
	local a, b = w.server(), w.server()
	a:arrive(person(101, "Roxy"))
	seat(a, "Roxy", {101}, true)
	local before = w.range_calls
	b:list()
	b:list()
	b:list()
	T.eq(w.range_calls - before, 1, "three searches in a row read the store once")
	w.time += b.list_cache
	b:list()
	T.eq(w.range_calls - before, 2, "and again once the cache is old")
end

T.section("heartbeat and expiry")
do
	local w = world()
	local a, b = w.server(), w.server()
	local roxy = person(101, "Roxy")
	a:arrive(roxy)
	a:play(roxy)
	seat(a, "Roxy", {101}, true)
	-- Kept alive: several lifetimes pass with heartbeats
	for _ = 1, 20 do
		w.time += a.refresh
		a:heartbeat()
	end
	T.eq(#b:list(), 1, "a lobby whose server keeps writing stays listed")
	local follower = person(102, "Bean")
	follower.follow = 101
	T.eq(b:arrive(follower), "sent", "and its players can still be followed")
	-- The server dies: its record runs out
	w.time += a.ttl + 1
	T.eq(#b:list(), 0, "a dead server's lobby falls off the list")
	local result, why = b:join(person(103, "Gus"), a.id)
	T.eq(result, "failed")
	T.eq(why, "gone")
	local late = person(104, "Late")
	late.follow = 101
	T.eq(b:arrive(late), "title", "and its players can't be followed")
end

T.section("leaving a server")
do
	local w = world()
	local a, b = w.server(), w.server()
	local roxy = person(101, "Roxy")
	a:arrive(roxy)
	T.eq(w.lobbies["U:101"].value, a.id, "a player's indexed to the server they're in")
	-- On to another server, which hears of them before the first hears they've gone
	b:arrive(roxy)
	a:depart(roxy)
	T.eq(w.lobbies["U:101"].value, b.id, "the server they left doesn't remove the next one's entry")
	b:depart(roxy)
	T.eq(w.lobbies["U:101"], nil, "gone from the experience: no entry")
	a:arrive(roxy)
	a:close()
	T.eq(w.lobbies["U:101"], nil, "a closing server removes its players' entries")
	T.eq(w.lobbies[a.id], nil, "and its record")
end

T.section("store failures")
do
	local w = world()
	local a, b = w.server(), w.server()
	local roxy, bean, kit = person(101, "Roxy"), person(102, "Bean"), person(104, "Kit")
	a:arrive(roxy)
	a:play(roxy)
	seat(a, "Roxy", {101}, true)
	T.eq(#b:list(), 1)
	w.down = true
	w.time += 10
	T.eq(#b:list(), 1, "a failed read gives the last list again")
	T.eq(seat(a, "Roxy", {101, 102}, true), false, "a failed write says so")
	T.eq(a:heartbeat(), false, "and is tried again at once")
	local result, why = b:join(bean, a.id)
	T.eq(result, "failed")
	T.eq(why, "gone", "a lobby that can't be read can't be joined")
	seat(a, "Roxy", {101}, false)
	a.members = {[101] = true}
	T.eq(a:play(kit), "failed", "no server can be reserved: Play fails for a stranger")
	T.eq(a:kick(kit, "KICKED"), false, "and a kicked player stays")
	w.down = false
	seat(a, "Roxy", {101, 102}, true)
	T.eq(a:heartbeat(), true, "the write's made once the store's back")
	w.time += 10
	T.eq(b:list()[1].players, 2, "and the list has the change")
	T.eq(w.server():list()[1].players, 2)

	-- A server that started with the stores down registers once they're back
	w.down = true
	local c = w.server()
	T.eq(#c.id, 6, "a server has an id even so")
	T.eq(w.lobbies[c.id], nil)
	w.down = false
	T.eq(c:heartbeat(), true)
	T.ok(w.lobbies[c.id] ~= nil, "its record's written at the next heartbeat")
end

T.section("one server, no teleports (Studio)")
do
	local w = world()
	w.teleports = false
	w.all_friends = true
	local a = w.server()
	local one, two = person(-1, "Player1"), person(-2, "Player2")
	T.eq(a:arrive(one), "title")
	T.eq(a:arrive(two), "title")
	T.eq(a:play(one), "enter")
	seat(a, "Player1", {-1}, true)
	local list = a:list()
	T.eq(#list, 1, "the server's own lobby is on its list")
	T.eq(a:join(two, list[1].id), "enter", "and is joined from the list, in place")
	seat(a, "Player1", {-1, -2}, true)
	T.eq(a:kick(two, "KICKED"), false, "a kick can't send anyone away")
	T.eq(a:admits(two), true)
end

T.finish("lobbies_test")
