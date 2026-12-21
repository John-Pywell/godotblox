--!nonstrict
-- Lobbies across the servers of one Roblox experience: every server is one lobby.
--
-- A player who starts the experience lands in a public server and sees the game's title there; the game's Play puts
-- them in that server's lobby (play). Friends reach it the way Roblox offers (Join on a friend, an invite), with no
-- teleport when the server's a public one. Anyone else needs the lobby's id (its code for friends: join) or to find it
-- on the public list (list), once the game has listed it (publish): the server they're in sends them over.
--
-- Roblox also puts strangers in a server (it fills servers, and its server list lets anyone pick one). A stranger is
-- welcome in a listed lobby, and in a server whose lobby has nobody in it yet. Otherwise they're sent to a server of
-- their own, a reserved one, which nobody reaches without being sent (fresh): on arriving in a lobby that's taken
-- (arrive), or on pressing Play in one (play). A player the lobby kicked goes the same way (kick). Who's let into a
-- lobby: admits.
--
-- The servers share two memory stores:
--   lobbies   id -> record {id, job, code, name, players, max_players, day, listed}: a lobby, and how its server's
--                   reached (its job id; a reserved server's access code)
--             "S:<private server id>" -> {code}: a reserved server's access code, left by the server that reserved it
--                   for the reserved server to learn (a server isn't told its own)
--             "U:<user id>" -> id: the lobby whose server a user is in, for a friend who follows them
--             "T:<user id>" -> ticket: what a player was sent to another server for: {lobby = id} (to join that
--                   lobby), {enter = true} (they pressed Play), {notice = text} (the game's word for them, as a kick's)
--   listed    id -> entry {name, players, max_players, day}: the public list, read whole by a search
-- A record, a user's entry and a list entry expire after `ttl` seconds unless the lobby's server writes them again
-- (every `refresh` seconds: heartbeat), so a server that died falls off by itself. A full lobby leaves the public list
-- till it has room.
--
-- This module holds the logic and no Roblox API: `services` supplies the stores and the teleports (LobbyServices has
-- the real ones, and a single server's stand-ins for Studio), so tests run many servers against one simulated store.
--
-- services:
--   lobbies: {get(key) -> value?, set(key, value, ttl) -> ok, remove(key) -> ok}
--   listed:  {set(key, value, ttl) -> ok, remove(key) -> ok, range(count) -> {{key =, value =}}?}
--   reserve() -> code, private         a new reserved server's access code and private server id (nil when it can't)
--   teleport(player, target) -> ok     sends a player to a server: {code = access code} or {job = job id}
--   friends(player, user) -> boolean   whether the player's a friend of that user
--   job: string                        this server's job id
--   private: string                    its private server id ("" for a public server)
--   now() -> seconds
--   random(n) -> integer in 1..n
-- Store calls may fail (a quota, an outage): get and range then return nil, and a write returns false.
--
-- A player is {user = user id, follow = the user id they followed into the experience (0: none), launch = the lobby id
-- they were invited to ("": none)}, plus whatever `teleport` and `friends` need of them.

local Lobbies = {}
Lobbies.__index = Lobbies

local ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ" -- (Crockford's base 32: no I, L, O or U to misread)
local RECORD_KEYS = {"name", "players", "max_players", "day", "listed"}

local DEFAULTS = {
	ttl = 90, -- seconds a record lives without being written again
	refresh = 30, -- seconds between a server's rewrites of its record
	ticket_ttl = 120, -- seconds a ticket, or a reserved server's code, waits for its player or server to turn up
	list_cache = 3, -- seconds a server reuses the public list it last read
	list_max = 200, -- lobbies a search reads at the most (one store request)
	id_length = 6, -- letters in a lobby's id
	id_tries = 8, -- ids tried for one no other lobby has
}

function Lobbies.new(services, config)
	local self = setmetatable({}, Lobbies)
	self.services = services
	for key, value in DEFAULTS do
		self[key] = if config and config[key] ~= nil then config[key] else value
	end
	self.id = "" -- this server's lobby ("" till start)
	self.record = nil -- its record, as last given to the stores
	self.written = -math.huge -- ...and when they last took all of it
	self.present = {} -- user -> player: who's in this server
	self.indexed = {} -- user -> true: whose "U:" entries this server wrote
	self.members = {} -- user -> true: who's in the lobby (the game's word, publish; and who play has just let in)
	self.invited = {} -- user -> true: who came for this lobby (a ticket, an invite, its id)
	self.list_read = nil -- the public list as last read...
	self.list_time = -math.huge -- ...and when
	return self
end

local function user_key(user)
	return "U:" .. tostring(user)
end

local function ticket_key(user)
	return "T:" .. tostring(user)
end

local function count(set)
	local n = 0
	for _ in set do
		n += 1
	end
	return n
end

-- A lobby id from what a player typed: capitals, the letters people mix up read as the ones they look like
function Lobbies.clean_id(text)
	text = string.upper(tostring(text or ""))
	text = string.gsub(text, "[%s%-]", "")
	text = string.gsub(text, "O", "0")
	text = string.gsub(text, "[IL]", "1")
	return text
end

function Lobbies:_new_id()
	local services = self.services
	local id = ""
	for _ = 1, self.id_tries do
		local letters = table.create(self.id_length)
		for i = 1, self.id_length do
			local at = services.random(#ALPHABET)
			letters[i] = string.sub(ALPHABET, at, at)
		end
		id = table.concat(letters)
		if services.lobbies.get(id) == nil then
			break
		end
	end
	return id
end

-- (As the server starts) This server's lobby, for `max_players`: given an id and registered, unlisted, with nobody in
-- it. A reserved server learns its access code here. Returns whether the stores took it (heartbeat tries again).
function Lobbies:start(max_players)
	local services = self.services
	local code = nil
	if services.private ~= "" then
		local own = services.lobbies.get("S:" .. services.private)
		if type(own) == "table" then
			code = own.code
		end
	end
	self.id = self:_new_id()
	self.record = {id = self.id, job = services.job, code = code, name = "", players = 0, max_players = max_players,
		day = 0, listed = false}
	return self:_write()
end

-- Whether `player` may be in this server's lobby: there's room, and they're in it already, or nobody is, or it's
-- listed, or they came for it, or they followed or are a friend of someone in it
function Lobbies:admits(player)
	if self.members[player.user] then
		return true
	end
	local members = count(self.members)
	if members >= self.record.max_players then
		return false
	end
	if members == 0 or self.record.listed or self.invited[player.user] then
		return true
	end
	if player.follow ~= nil and self.members[player.follow] then
		return true
	end
	for user in self.members do
		if self.services.friends(player, user) then
			return true
		end
	end
	return false
end

-- A player's arrived in this server. Returns what becomes of them, and the game's word for them if they were sent
-- with one (a kick's):
--   "enter"   they came for this lobby (its id, an invite, a friend in it, their own Play): straight into it
--   "title"   the game's title, as for anyone starting the experience
--   "sent"    they're on their way to another server: the lobby they were invited to or whose friend they followed,
--             or one of their own (a stranger to the lobby here)
function Lobbies:arrive(player)
	local services = self.services
	local user = player.user
	self.present[user] = player
	self.indexed[user] = true
	services.lobbies.set(user_key(user), self.id, self.ttl)
	local ticket = services.lobbies.get(ticket_key(user))
	if type(ticket) == "table" then
		services.lobbies.remove(ticket_key(user))
		if ticket.notice ~= nil then
			return "title", ticket.notice
		end
		if ticket.lobby == self.id then
			self.invited[user] = true
			return self:_enter(player) or "title"
		end
		if ticket.enter then
			return self:_enter(player) or "title"
		end
	end
	local launch = Lobbies.clean_id(player.launch)
	if launch == self.id then
		self.invited[user] = true
		return self:_enter(player) or "title"
	elseif launch ~= "" and self:join(player, launch) == "sent" then
		return "sent"
	end
	local follow = player.follow or 0
	if follow ~= 0 then
		if self.members[follow] then
			return self:_enter(player) or "title"
		elseif self.present[follow] ~= nil then
			return "title" -- (their friend's here, at the title)
		end
		local id = services.lobbies.get(user_key(follow))
		if type(id) == "string" and id ~= self.id and self:join(player, id) == "sent" then
			return "sent"
		end
	end
	if next(self.members) ~= nil and not self:admits(player) and self:fresh(player, nil) then
		return "sent"
	end
	return "title"
end

-- Lets a player the lobby admits into it: "enter", or nil. They count as in it from here; the game's next word
-- (publish) says who is.
function Lobbies:_enter(player)
	if not self:admits(player) then
		return nil
	end
	self.members[player.user] = true
	return "enter"
end

-- (The game's Play) A player wants into this server's lobby: "enter"; or "sent", to a server of their own, which
-- they arrive in the lobby of; or "failed" (no lobby here for them, and none could be made)
function Lobbies:play(player)
	local entered = self:_enter(player)
	if entered then
		return entered
	end
	if self:fresh(player, {enter = true}) then
		return "sent"
	end
	return "failed"
end

-- A player wants into the lobby with that id (typed, or picked from the public list): "enter" (it's this server's);
-- "sent" (on their way to its server); or "failed" and why ("gone": no such lobby, "full", "store", "teleport")
function Lobbies:join(player, id)
	local services = self.services
	id = Lobbies.clean_id(id)
	if id == self.id and id ~= "" then
		self.invited[player.user] = true
		if self:_enter(player) then
			return "enter"
		end
		return "failed", "full"
	end
	local record = if id ~= "" then services.lobbies.get(id) else nil
	if type(record) ~= "table" then
		return "failed", "gone"
	end
	if record.players >= record.max_players then
		return "failed", "full"
	end
	if not services.lobbies.set(ticket_key(player.user), {lobby = id}, self.ticket_ttl) then
		return "failed", "store"
	end
	local target = if record.code ~= nil then {code = record.code} else {job = record.job}
	if not services.teleport(player, target) then
		return "failed", "teleport"
	end
	return "sent"
end

-- Sends a player to a server of their own, a new reserved one, with `ticket` waiting there for them (nil: none: they
-- get its title). Returns whether they're on their way.
function Lobbies:fresh(player, ticket)
	local services = self.services
	local code, private = services.reserve()
	if code == nil then
		return false
	end
	if not services.lobbies.set("S:" .. private, {code = code}, self.ticket_ttl) then
		return false
	end
	if ticket ~= nil and not services.lobbies.set(ticket_key(player.user), ticket, self.ticket_ttl) then
		return false
	end
	return services.teleport(player, {code = code})
end

-- (The game's kick) A player's out of this lobby and this server: off to a server of their own, where the game's told
-- `notice`. Returns whether they're on their way (false: they stay in this server, at its title).
function Lobbies:kick(player, notice)
	self.members[player.user] = nil
	self.invited[player.user] = nil
	return self:fresh(player, {notice = notice})
end

-- A player's left this server
function Lobbies:depart(player)
	local services = self.services
	local user = player.user
	self.present[user] = nil
	self.members[user] = nil
	self.invited[user] = nil
	if self.indexed[user] then
		self.indexed[user] = nil
		-- (they may be in their next server already, which has written its own)
		if services.lobbies.get(user_key(user)) == self.id then
			services.lobbies.remove(user_key(user))
		end
	end
end

-- The public list: {id, name, players, max_players, day} for each listed lobby with room, the fullest first (ties by
-- id, so the order holds between searches). Read from the store at most once every `list_cache` seconds on a server;
-- a failed read gives the last one again.
function Lobbies:list()
	local services = self.services
	local now = services.now()
	if self.list_read ~= nil and now - self.list_time < self.list_cache then
		return self.list_read
	end
	local items = services.listed.range(self.list_max)
	if items == nil then
		return self.list_read or {}
	end
	local list = {}
	for _, item in items do
		local entry = item.value
		if type(entry) == "table" and entry.players < entry.max_players then
			table.insert(list, {id = item.key, name = entry.name, players = entry.players,
				max_players = entry.max_players, day = entry.day})
		end
	end
	table.sort(list, function(a, b)
		if a.players ~= b.players then
			return a.players > b.players
		end
		return a.id < b.id
	end)
	self.list_read = list
	self.list_time = now
	return list
end

-- (The game) The lobby as it stands: `state` has name, players, max_players, day, listed, and users (the user ids in
-- it); a key left out stays as it was. Written to the stores when it differs from what they have.
function Lobbies:publish(state)
	local record = self.record
	if record == nil then
		return false
	end
	local changed = false
	for _, key in RECORD_KEYS do
		if state[key] ~= nil and record[key] ~= state[key] then
			record[key] = state[key]
			changed = true
		end
	end
	if state.users ~= nil then
		self.members = {}
		for _, user in state.users do
			self.members[user] = true
		end
	end
	if changed then
		return self:_write()
	end
	return true
end

function Lobbies:_write()
	local services = self.services
	local record = self.record
	local ok = services.lobbies.set(record.id, record, self.ttl)
	for user in self.present do
		ok = services.lobbies.set(user_key(user), record.id, self.ttl) and ok
	end
	if record.listed and record.players < record.max_players then
		ok = services.listed.set(record.id, {name = record.name, players = record.players,
			max_players = record.max_players, day = record.day}, self.ttl) and ok
	else
		ok = services.listed.remove(record.id) and ok
	end
	self.written = if ok then services.now() else -math.huge
	return ok
end

-- (Every so often) The record written again when it's due, so it doesn't expire; a write that failed is tried again on
-- the next call
function Lobbies:heartbeat()
	if self.record ~= nil and self.services.now() - self.written >= self.refresh then
		return self:_write()
	end
	return true
end

-- (As the server closes) Its lobby's over: off the list, its record and its users' entries gone
function Lobbies:close()
	local record = self.record
	if record == nil then
		return
	end
	local services = self.services
	services.listed.remove(record.id)
	services.lobbies.remove(record.id)
	for user in self.indexed do
		if services.lobbies.get(user_key(user)) == record.id then
			services.lobbies.remove(user_key(user))
		end
	end
	self.indexed = {}
	self.present = {}
	self.members = {}
	self.invited = {}
	self.record = nil
end

return Lobbies
