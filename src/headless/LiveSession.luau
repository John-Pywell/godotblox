--!nonstrict
-- A session of several machines without Roblox: the server and each client are processes of
-- their own, and what src/roblox/Session.luau and Net.luau ask of Roblox is acted over a local
-- WebSocket. The modules of src/roblox are the real ones.
--
--     server:  local session = LiveSession.server(port, {max_players = n})
--     client:  local session = LiveSession.client(port, {user = 11, name = "Ann"})
-- like Session.server and Session.client: before Main.boot, with `session.pump()` before each
-- frame. Call them outside coroutines that may not yield. `session.close()` ends this machine's
-- part. Friends, teleports and other servers do not exist here (LobbyServices.single).
--
-- The frames of a live machine have to leave time for its socket: Runner's `live` option.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local net = require("@lune/net")
local task = require("@lune/task")

local LiveSession = {}

-- Seconds a client tries to reach the server, and between two tries.
local REACH = 60
local TRY_EVERY = 0.25
local PLACES = 12

---------------------------------------------------------------------------------------------
-- What travels: a list of values
---------------------------------------------------------------------------------------------
local pack
local function packValue(out, value)
	local kind = type(value)
	if value == nil then
		table.insert(out, "n")
	elseif kind == "boolean" then
		table.insert(out, if value then "t" else "f")
	elseif kind == "number" then
		table.insert(out, "d" .. string.pack("<d", value))
	elseif kind == "string" then
		table.insert(out, "s" .. string.pack("<s4", value))
	elseif kind == "buffer" then
		table.insert(out, "b" .. string.pack("<s4", buffer.tostring(value)))
	elseif kind == "table" then
		local n = 0
		for _ in value do
			n += 1
		end
		table.insert(out, "m" .. string.pack("<I4", n))
		for k, v in value do
			packValue(out, k)
			packValue(out, v)
		end
	else
		error("a " .. kind .. " cannot travel")
	end
end

function pack(...): string
	local out = { string.pack("<I1", select("#", ...)) }
	for i = 1, select("#", ...) do
		packValue(out, (select(i, ...)))
	end
	return table.concat(out)
end

local function unpackValue(text: string, at: number)
	local kind = string.sub(text, at, at)
	at += 1
	if kind == "n" then
		return nil, at
	elseif kind == "t" or kind == "f" then
		return kind == "t", at
	elseif kind == "d" then
		return string.unpack("<d", text, at)
	elseif kind == "s" then
		return string.unpack("<s4", text, at)
	elseif kind == "b" then
		local bytes, after = string.unpack("<s4", text, at)
		return buffer.fromstring(bytes), after
	end
	local n
	n, at = string.unpack("<I4", text, at)
	local out = {}
	for _ = 1, n do
		local k, v
		k, at = unpackValue(text, at)
		v, at = unpackValue(text, at)
		out[k] = v
	end
	return out, at
end

local function unpackAll(text: string)
	local n, at = string.unpack("<I1", text, 1)
	local values = {}
	for i = 1, n do
		values[i], at = unpackValue(text, at)
	end
	return values, n
end

---------------------------------------------------------------------------------------------
-- What of Roblox the modules touch
---------------------------------------------------------------------------------------------
local function event()
	local self = { listeners = {} }
	function self.Connect(_, fn)
		table.insert(self.listeners, fn)
	end
	function self.fire(...)
		for _, fn in self.listeners do
			task.spawn(fn, ...)
		end
	end
	return self
end

-- Loads modules of src/roblox with these globals; the engine's are the ones everybody requires.
local here = string.gsub(string.gsub((debug.info(1, "s")), "\\", "/"), "/[^/]*$", "")
if string.sub(here, 1, 1) == "[" then
	here = string.sub(here, 10)
end
local function loader(globals)
	local loaded = {}
	local function load(name: string)
		if loaded[name] == nil then
			local env = table.clone(globals)
			env.require = function(path: string)
				local other = string.match(path, "^%./(.+)$")
				if other then
					return load(other)
				end
				return (require)(path)
			end
			loaded[name] = luau.load(fs.readFile(`{here}/../roblox/{name}.luau`), { debugName = name, environment = env })()
		end
		return loaded[name]
	end
	return load
end

local function globalsWith(services, remote)
	return {
		game = {
			GetService = function(_, name: string)
				return services[name] or {}
			end,
			BindToClose = function() end,
			JobId = "live",
			PlaceId = 0,
		},
		Instance = { new = remote },
		Random = { new = function()
			return { NextInteger = function(_, from: number, to: number)
				return math.random(from, to)
			end }
		end },
		Enum = {},
		task = task,
		warn = function(...)
			print("WARNING:", ...)
		end,
	}
end

function LiveSession.server(port: number, options)
	local Players = { MaxPlayers = PLACES, PlayerAdded = event(), PlayerRemoving = event() }
	local sockets = {} -- player -> WebSocket
	local remotes = {}
	function Players.GetPlayers()
		local list = {}
		for player in sockets do
			table.insert(list, player)
		end
		return list
	end
	local folder = {}
	local load = loader(globalsWith({
		Players = Players,
		RunService = { IsStudio = function()
			return true
		end },
		TeleportService = { TeleportInitFailed = event() },
	}, function()
		local remote = { OnServerEvent = event() }
		function remote.FireClient(self, player, ...)
			local socket = sockets[player]
			if socket then
				pcall(socket.send, socket, pack(self.Name, ...), true) -- (one who just left hears nothing)
			end
		end
		return setmetatable({}, {
			__index = remote,
			__newindex = function(self, key: string, value)
				remote[key] = value
				if key == "Parent" then
					remotes[remote.Name] = self
				end
			end,
		})
	end))
	local handle = net.serve(port, {
		handleRequest = function()
			return "a session of godotblox"
		end,
		handleWebSocket = function(socket)
			local who = unpackAll(socket:next() or pack({}))[1]
			local player = { UserId = who.user, DisplayName = who.name, Name = who.name, FollowUserId = 0, Parent = Players }
			function player.GetJoinData()
				return { LaunchData = who.launch }
			end
			sockets[player] = socket
			Players.PlayerAdded.fire(player)
			while true do
				local text = socket:next()
				if text == nil then
					break
				end
				local values, n = unpackAll(text)
				local remote = remotes[values[1]]
				if remote then
					remote.OnServerEvent.fire(player, table.unpack(values, 2, n))
				end
			end
			player.Parent = nil
			sockets[player] = nil
			Players.PlayerRemoving.fire(player)
		end,
	})
	local session = load("Session").server(folder, options)
	function session.close()
		handle:stop()
	end
	return session
end

function LiveSession.client(port: number, who)
	local socket = nil
	local deadline = os.clock() + REACH
	repeat
		local ok, result = pcall(net.socket, "ws://127.0.0.1:" .. port)
		if ok then
			socket = result
		else
			assert(os.clock() < deadline, "no server on port " .. port)
			task.wait(TRY_EVERY)
		end
	until socket
	socket:send(pack({ user = who.user, name = who.name, launch = who.launch or "" }), true)
	local remotes = {}
	local folder = {}
	function folder.WaitForChild(_, name: string)
		if remotes[name] == nil then
			local remote = { OnClientEvent = event() }
			function remote.FireServer(_, ...)
				pcall(socket.send, socket, pack(name, ...), true)
			end
			remotes[name] = remote
		end
		return remotes[name]
	end
	local load = loader(globalsWith({ Players = { LocalPlayer = who }, SocialService = {} }, function()
		error("a client makes no remote")
	end))
	local session = load("Session").client(folder)
	task.spawn(function()
		while true do
			local ok, text = pcall(socket.next, socket)
			if not ok or text == nil then
				break
			end
			local values, n = unpackAll(text)
			local remote = remotes[values[1]]
			if remote then
				remote.OnClientEvent.fire(table.unpack(values, 2, n))
			end
		end
		session.ended = true
	end)
	function session.close()
		pcall(socket.close, socket)
	end
	return session
end

return LiveSession
