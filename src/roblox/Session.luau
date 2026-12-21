--!nonstrict
-- A multiplayer game on Roblox: the server of a place hosts the game's session and is one
-- lobby among the experience's servers; every player's client links to it.
--
--     server:  local session = Session.server(folder, {prefix = "", max_players = n})
--     client:  local session = Session.client(folder)
-- before `Main.boot` (and after Platform.loadModule is set), and `session.pump()` once a frame
-- before `Main.frame`.
--
-- Either call gives the game's scripts their network (`Platform.net`: Net.luau) and the
-- `Roblox` singleton (Api.luau). The server's also keeps the lobby registered with the other
-- servers (Lobbies.luau), finds what each arriving player came for before their client may
-- link, and marks the build as a dedicated server (`OS.has_feature("dedicated_server")`).
--
-- `folder` is an Instance both sides reach (the place's folder in ReplicatedStorage); the
-- server makes its RemoteEvents in it. `prefix` names the memory stores, so that the
-- experiences of two games, or a test place, never share lobbies.

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local SocialService = game:GetService("SocialService")

local Platform = require("../engine/core/Platform")
local Singletons = require("../engine/scene/Singletons")
local Net = require("./Net")
local Api = require("./Api")
local Chat = require("./Chat")
local Stage = require("../engine/render3d/Stage")

local Session = {}

local SERVICE = "Service"
-- Seconds a client's link waits for its player's arrival to be settled before it is refused.
local GATE_WAIT = 30
-- Seconds between looks while it waits.
local GATE_STEP = 0.1
-- Seconds a client waits for the server's events to exist.
local FOLDER_WAIT = 60

-- The game's MultiplayerAPI, once the game has booted.
local function multiplayer()
	local Main = require("../engine/Main")
	return Main.tree and Main.tree:get_multiplayer()
end

function Session.server(folder: Instance, options)
	options = options or {}
	require("../engine/Main").prepare()
	local Lobbies = require("./Lobbies")
	local LobbyServices = require("./LobbyServices")
	local lobbies = Lobbies.new(LobbyServices.pick(options.prefix or ""), options.lobbies)

	-- One piece of work after another: what Lobbies does waits on stores and teleports.
	local queue, working = {}, false
	local function run(work)
		table.insert(queue, work)
		if working then
			return
		end
		working = true
		task.spawn(function()
			while #queue > 0 do
				local ok, err = xpcall(table.remove(queue, 1), debug.traceback)
				if not ok then
					warn("[Session] " .. tostring(err))
				end
			end
			working = false
		end)
	end

	local records = {} -- Player -> what Lobbies and Api call a player
	local function record(instance: Player)
		local launch = ""
		pcall(function()
			local data = instance:GetJoinData()
			if type(data.LaunchData) == "string" then
				launch = data.LaunchData
			end
		end)
		return { user = instance.UserId, name = instance.DisplayName, follow = instance.FollowUserId, launch = launch, instance = instance }
	end

	local service = Instance.new("RemoteEvent")
	service.Name = SERVICE
	local api = Api.server({
		lobbies = lobbies,
		run = run,
		multiplayer = multiplayer,
		player = function(key)
			return records[key.player]
		end,
		send = function(player, name, value)
			if player.instance.Parent == Players then
				service:FireClient(player.instance, name, value)
			end
		end,
	})
	service.OnServerEvent:Connect(function(instance, name, value)
		local player = records[instance]
		if player and type(name) == "string" then
			api:asked(player, name, value)
		end
	end)
	service.Parent = folder

	Platform.net = Net.server(folder, function(instance)
		local deadline = os.clock() + GATE_WAIT
		while instance.Parent == Players do
			local player = records[instance]
			if player and api:settled(player) then
				return api:link_info(player)
			end
			if os.clock() > deadline then
				return nil
			end
			task.wait(GATE_STEP)
		end
		return nil
	end)

	run(function()
		lobbies:start(options.max_players or Players.MaxPlayers)
	end)
	local function added(instance: Player)
		local player = record(instance)
		records[instance] = player
		run(function()
			if instance.Parent == Players then
				api:arrived(player)
			end
		end)
	end
	Players.PlayerAdded:Connect(added)
	for _, instance in Players:GetPlayers() do
		added(instance)
	end
	Players.PlayerRemoving:Connect(function(instance)
		local player = records[instance]
		records[instance] = nil
		if player then
			run(function()
				api:departed(player)
			end)
		end
	end)
	-- A player whose teleport did not start is still here: they get the title.
	TeleportService.TeleportInitFailed:Connect(function(instance)
		local player = records[instance]
		if player then
			api:stayed(player)
		end
	end)
	task.spawn(function()
		while true do
			task.wait(lobbies.refresh)
			run(function()
				lobbies:heartbeat()
			end)
		end
	end)
	game:BindToClose(function()
		lobbies:close()
	end)

	Singletons.OS._features.dedicated_server = true
	Singletons.Engine.register_singleton("Roblox", api)
	return {
		api = api,
		lobbies = lobbies,
		pump = function()
			api:pump()
		end,
	}
end

function Session.client(folder: Instance)
	require("../engine/Main").prepare()
	local service = folder:WaitForChild(SERVICE, FOLDER_WAIT)
	local api = Api.client({
		multiplayer = multiplayer,
		send = function(name, value)
			if service then
				service:FireServer(name, value)
			end
		end,
		invite = function(code)
			pcall(function()
				local invite = Instance.new("ExperienceInviteOptions")
				invite.LaunchData = code
				SocialService:PromptGameInvite(Players.LocalPlayer, invite)
			end)
		end,
		speaker = function(user, position, volumeDb, cutoffHz)
			local scale = Stage.scale
			Chat.speakerAt(user, Vector3.new(position.x * scale, position.y * scale, position.z * scale), volumeDb, cutoffHz)
		end,
	})
	if service then
		service.OnClientEvent:Connect(function(name, value)
			api:answered(name, value)
		end)
	end
	Platform.net = Net.client(folder)
	Singletons.Engine.register_singleton("Roblox", api)
	return {
		api = api,
		pump = function()
			api:pump()
		end,
	}
end

return Session
