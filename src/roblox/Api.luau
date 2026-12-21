--!nonstrict
-- The `Roblox` singleton of a game's scripts (`Engine.get_singleton("Roblox")`): what the
-- platform does for a multiplayer game, as GodotSteam's `Steam` is for Steam. Every server is
-- one lobby (Lobbies.luau); the scripts decide who is in it, and this says who may be, finds
-- the lobbies of other servers and moves players between them.
--
-- On the server (it hosts the session: peer 1):
--     lobby_admit(peer)                  a peer asks into this server's lobby; answered by
--     signal lobby_admitted(peer, result)    "enter", "sent" (on their way to a server of
--                                            their own) or "failed"
--     peer_user(peer) -> {id, name}      the Roblox user behind a peer
--     lobby_members(peers, max_players, running)   who the scripts have in the lobby
--     lobby_kick(peer, notice)           out of this server, with the game's word for them
--     lobby_list(info)                   on the public list: {name, players, max_players, day}
--     lobby_unlist()
-- On a client:
--     arrival() -> {action, notice}      what this player came to the server for: "enter"
--                                        (straight into its lobby) or "title", and the game's
--                                        word they were sent with ("" for none)
--     lobby_join(id)                     into the lobby with that id; answered by
--     signal lobby_joined(result)            "enter" (it is this server's), "sent" or "failed"
--     lobby_search()                     the public list; answered by
--     signal lobby_found(lobbies)            an Array of {id, name, players, max_players, day}
--     lobby_invite()                     Roblox's invite prompt, for this server's lobby
--     speaker_at(user, position, volume_db, cutoff_hz)   where a Roblox user's player is
--                                        (metres), every frame: their chat bubbles and voice
--                                        come from there (Chat.luau)
-- On both:
--     lobby_code() -> String             the id of this server's lobby
--
-- This module holds the logic and no Roblox API. Session.luau gives it the real things:
--   server: {lobbies =, run = fn(work), player = fn(link key) -> player?, multiplayer = fn() -> MultiplayerAPI,
--            send = fn(player, name, ...)}
--   client: {multiplayer = fn() -> MultiplayerAPI, send = fn(name, ...), invite = fn(code),
--            speaker = fn(user, position, volumeDb, cutoffHz) (position in metres)}
-- `run(work)` calls `work` where it may wait (the stores and teleports of Lobbies do), one
-- piece of work after another. What a piece of work has to tell the scripts waits in a queue
-- that `pump()` empties from the game's own thread, once a frame.
-- A player is what Lobbies takes ({user, follow, launch, ...}) with `name`, their display name.

local Class = require("../engine/core/Class")
local Array = require("../engine/core/Array")
local Dictionary = require("../engine/core/Dictionary")
local ObjectModule = require("../engine/scene/Object")

local Object = ObjectModule.Object
local emit = Object._emit

local Api = {}

local Roblox = Class.native("Roblox", Object)
Class.signal(Roblox, "lobby_admitted")
Class.signal(Roblox, "lobby_joined")
Class.signal(Roblox, "lobby_found")

-- Words of the request channel between a client's singleton and the server's
local JOIN, JOINED, SEARCH, FOUND = "join", "joined", "search", "found"
-- The most lobbies a search hands to the scripts
local SEARCH_MAX = 100
-- The longest text a client may send as a lobby id
local ID_MAX = 32

function Roblox.__init(self)
	self._backend = nil
	self._server = false
	self._queue = {} -- what waits for pump: functions
	self._arrivals = {} -- server: user -> {action, notice}, till that player's first link
end

local function later(self, work)
	table.insert(self._queue, work)
end

-- Tells the scripts what happened since the last call. Call it from the game's thread.
function Roblox.pump(self)
	local queue = self._queue
	if #queue == 0 then
		return
	end
	self._queue = {}
	for _, work in queue do
		work()
	end
end

local function dictionary(fields)
	local d = Dictionary.new()
	for _, pair in fields do
		d[pair[1]] = pair[2]
	end
	return d
end

local function peerPlayer(self, peer: number)
	local backend = self._backend
	local api = backend.multiplayer()
	local link = api and api.multiplayer_peer
	if link == nil or link.get_peer_key == nil then
		return nil
	end
	local key = link:get_peer_key(peer)
	return key ~= nil and backend.player(key) or nil
end

---------------------------------------------------------------------------------------------
-- Server
---------------------------------------------------------------------------------------------
function Roblox.lobby_admit(self, peer: number)
	if not self._server then
		return
	end
	local player = peerPlayer(self, peer)
	if player == nil then
		later(self, function()
			emit(self, "lobby_admitted", peer, "failed")
		end)
		return
	end
	local backend = self._backend
	backend.run(function()
		local result = backend.lobbies:play(player)
		later(self, function()
			emit(self, "lobby_admitted", peer, result)
		end)
	end)
end

function Roblox.peer_user(self, peer: number)
	local player = self._server and peerPlayer(self, peer) or nil
	return dictionary({ { "id", player and player.user or 0 }, { "name", player and player.name or "" } })
end

function Roblox.lobby_members(self, peers, maxPlayers: number, _running: boolean)
	if not self._server then
		return
	end
	local users = {}
	for i = 0, peers.n - 1 do
		local player = peerPlayer(self, peers[i])
		if player then
			table.insert(users, player.user)
		end
	end
	local backend = self._backend
	backend.run(function()
		backend.lobbies:publish({ users = users, players = #users, max_players = maxPlayers })
	end)
end

function Roblox.lobby_kick(self, peer: number, notice)
	if not self._server then
		return
	end
	local player = peerPlayer(self, peer)
	if player == nil then
		return
	end
	local backend = self._backend
	backend.run(function()
		backend.lobbies:kick(player, tostring(notice or ""))
	end)
end

function Roblox.lobby_list(self, info)
	if not self._server then
		return
	end
	local state = {
		name = tostring(info:get("name", "")),
		players = info:get("players", 0),
		max_players = info:get("max_players", 0),
		day = info:get("day", 0),
		listed = true,
	}
	local backend = self._backend
	backend.run(function()
		backend.lobbies:publish(state)
	end)
end

function Roblox.lobby_unlist(self)
	if not self._server then
		return
	end
	local backend = self._backend
	backend.run(function()
		backend.lobbies:publish({ listed = false })
	end)
end

-- (Session) A player came to this server: what becomes of them is found (Lobbies.arrive) and
-- kept for their first link. Call it inside `run`. Returns "enter", "title" or "sent".
function Roblox.arrived(self, player)
	local action, notice = self._backend.lobbies:arrive(player)
	if action ~= "sent" then
		self._arrivals[player.user] = { action, notice or "" }
	end
	return action
end

-- (Session) A player who was being sent elsewhere stays after all: they get the title.
function Roblox.stayed(self, player)
	if self._arrivals[player.user] == nil then
		self._arrivals[player.user] = { "title", "" }
	end
end

-- (Session) A player left this server. Call it inside `run`.
function Roblox.departed(self, player)
	self._arrivals[player.user] = nil
	self._backend.lobbies:depart(player)
end

-- (Session) Whether a player's arrival is settled, so that their link can open.
function Roblox.settled(self, player): boolean
	return self._arrivals[player.user] ~= nil
end

-- (Session) What a client's link is told as it opens: the first link of a player carries
-- what they came for, a later one the title.
function Roblox.link_info(self, player)
	local arrival = self._arrivals[player.user]
	local action, notice = "title", ""
	if arrival and arrival ~= true then
		action, notice = arrival[1], arrival[2]
	end
	self._arrivals[player.user] = true
	return dictionary({ { "action", action }, { "notice", notice }, { "code", self._backend.lobbies.id } })
end

-- (Session) A client's singleton asks for something.
function Roblox.asked(self, player, name, id)
	local backend = self._backend
	if name == JOIN then
		if type(id) ~= "string" or #id > ID_MAX then
			return
		end
		backend.run(function()
			local result = backend.lobbies:join(player, id)
			backend.send(player, JOINED, result)
		end)
	elseif name == SEARCH then
		backend.run(function()
			local found = backend.lobbies:list()
			local out = {}
			for i = 1, math.min(#found, SEARCH_MAX) do
				local entry = found[i]
				out[i] = { id = entry.id, name = entry.name, players = entry.players, max_players = entry.max_players, day = entry.day }
			end
			backend.send(player, FOUND, out)
		end)
	end
end

---------------------------------------------------------------------------------------------
-- Client
---------------------------------------------------------------------------------------------
-- What the server's link said as it opened, or nil
local function linkInfo(self)
	local api = self._backend.multiplayer()
	local link = api and api.multiplayer_peer
	local info = link and link.get_link_info and link:get_link_info()
	if getmetatable(info) == Dictionary then
		return info
	end
	return nil
end

function Roblox.arrival(self)
	local info = not self._server and linkInfo(self) or nil
	return dictionary({ { "action", info and info:get("action", "title") or "title" }, { "notice", info and info:get("notice", "") or "" } })
end

function Roblox.lobby_code(self): string
	if self._server then
		return self._backend.lobbies.id
	end
	local info = linkInfo(self)
	return info and info:get("code", "") or ""
end

function Roblox.lobby_join(self, id)
	if self._server then
		return
	end
	self._backend.send(JOIN, string.sub(tostring(id), 1, ID_MAX))
end

function Roblox.lobby_search(self)
	if self._server then
		return
	end
	self._backend.send(SEARCH)
end

function Roblox.lobby_invite(self)
	if self._server then
		return
	end
	local invite = self._backend.invite
	if invite then
		invite(Roblox.lobby_code(self))
	end
end

-- (Session) The server's singleton answers.
function Roblox.speaker_at(self, user: number, position, volumeDb: number, cutoffHz: number)
	local speaker = self._backend and self._backend.speaker
	if speaker then
		speaker(user, position, volumeDb, cutoffHz)
	end
end

function Roblox.answered(self, name, value)
	if name == JOINED then
		later(self, function()
			emit(self, "lobby_joined", tostring(value))
		end)
	elseif name == FOUND and type(value) == "table" then
		local lobbies = Array.new()
		for _, entry in value do
			if type(entry) == "table" then
				lobbies:append(dictionary({
					{ "id", tostring(entry.id) },
					{ "name", tostring(entry.name) },
					{ "players", tonumber(entry.players) or 0 },
					{ "max_players", tonumber(entry.max_players) or 0 },
					{ "day", tonumber(entry.day) or 0 },
				}))
			end
		end
		later(self, function()
			emit(self, "lobby_found", lobbies)
		end)
	end
end

---------------------------------------------------------------------------------------------
function Api.server(backend)
	local self = Roblox.new()
	self._backend = backend
	self._server = true
	return self
end

function Api.client(backend)
	local self = Roblox.new()
	self._backend = backend
	self._server = false
	return self
end

Api.Roblox = Roblox

return Api
