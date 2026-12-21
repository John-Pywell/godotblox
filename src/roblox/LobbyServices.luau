--!nonstrict
-- What Lobbies runs on (its `services`): Roblox's own, or a single server's stand-ins.
--
-- LobbyServices.roblox(prefix): MemoryStoreService for the two stores (a hash map of lobbies, a sorted map for the
-- public list, named `prefix` .. "lobbies" and "listed"), TeleportService for reserved servers and teleports, and
-- Roblox's friends. Every call that can fail (a quota, an outage, a teleport refused) is caught: a read then gives
-- nil and a write false, as Lobbies expects. A player here carries `instance`, their Player.
--
-- LobbyServices.single(): for a place with no experience behind it (a local place file in Studio and its test
-- servers), where there are no memory stores and no teleports: the stores are tables in this server, no server can be
-- reserved or teleported to, and everyone's taken for a friend, so a test server's players share its lobby.
--
-- LobbyServices.pick(prefix): Roblox's own in an experience's server, the stand-ins in Studio.

local MemoryStoreService = game:GetService("MemoryStoreService")
local TeleportService = game:GetService("TeleportService")
local RunService = game:GetService("RunService")

local LobbyServices = {}

-- A method of a Roblox object by the first of `names` it has (Roblox has renamed yielding methods to end in Async)
local function method(object, names)
	for _, name in names do
		local ok, found = pcall(function()
			return object[name]
		end)
		if ok and found ~= nil then
			return found
		end
	end
	error("no method " .. table.concat(names, " or "))
end

function LobbyServices.roblox(prefix)
	local lobbies = MemoryStoreService:GetHashMap(prefix .. "lobbies")
	local listed = MemoryStoreService:GetSortedMap(prefix .. "listed")
	local random = Random.new()
	local reserve = method(TeleportService, {"ReserveServerAsync", "ReserveServer"})
	local services = {}

	services.lobbies = {
		get = function(key)
			local ok, value = pcall(lobbies.GetAsync, lobbies, key)
			return if ok then value else nil
		end,
		set = function(key, value, ttl)
			return (pcall(lobbies.SetAsync, lobbies, key, value, ttl))
		end,
		remove = function(key)
			return (pcall(lobbies.RemoveAsync, lobbies, key))
		end,
	}

	services.listed = {
		set = function(key, value, ttl)
			return (pcall(listed.SetAsync, listed, key, value, ttl))
		end,
		remove = function(key)
			return (pcall(listed.RemoveAsync, listed, key))
		end,
		range = function(count)
			local ok, items = pcall(listed.GetRangeAsync, listed, Enum.SortDirection.Ascending, count)
			return if ok then items else nil
		end,
	}

	function services.reserve()
		local ok, code, private = pcall(reserve, TeleportService, game.PlaceId)
		if not ok then
			return nil
		end
		return code, private
	end

	function services.teleport(player, target)
		local options = Instance.new("TeleportOptions")
		if target.code ~= nil then
			options.ReservedServerAccessCode = target.code
		else
			options.ServerInstanceId = target.job
		end
		return (pcall(TeleportService.TeleportAsync, TeleportService, game.PlaceId, {player.instance}, options))
	end

	function services.friends(player, user)
		local ok, result = pcall(function()
			return method(player.instance, {"IsFriendsWithAsync", "IsFriendsWith"})(player.instance, user)
		end)
		return ok and result == true
	end

	services.job = game.JobId
	services.private = game.PrivateServerId
	services.now = os.clock

	function services.random(n)
		return random:NextInteger(1, n)
	end

	return services
end

function LobbyServices.single()
	local random = Random.new()
	local services = {}

	local function store()
		local map = {}
		local s = {}
		function s.get(key)
			local item = map[key]
			if item == nil or item.expires <= os.clock() then
				return nil
			end
			return item.value
		end
		function s.set(key, value, ttl)
			map[key] = {value = if type(value) == "table" then table.clone(value) else value, expires = os.clock() + ttl}
			return true
		end
		function s.remove(key)
			map[key] = nil
			return true
		end
		function s.range(count)
			local keys = {}
			for key, item in map do
				if item.expires > os.clock() then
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

	services.lobbies = store()
	services.listed = store()

	function services.reserve()
		return nil
	end

	function services.teleport(_player, _target)
		return false
	end

	function services.friends(_player, _user)
		return true
	end

	services.job = "single"
	services.private = ""
	services.now = os.clock

	function services.random(n)
		return random:NextInteger(1, n)
	end

	return services
end

function LobbyServices.pick(prefix)
	if RunService:IsStudio() then
		return LobbyServices.single()
	end
	return LobbyServices.roblox(prefix)
end

return LobbyServices
