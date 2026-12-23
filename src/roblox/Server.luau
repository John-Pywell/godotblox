--!nonstrict
-- The server of a port. A port's Main.server.luau is little more than
--
--     require("@roblox/Server").run(script, {})
--
-- It keeps every player's files (Profiles.luau). With `multiplayer` it also hosts the game: the
-- same generated game boots here without a picture or a player, as a dedicated server, and is one
-- lobby among the experience's servers (Session.luau). Options, all of them optional:
--   multiplayer = true    host the game
--   prefix = ""           names the memory stores of the lobbies
--   max_players = n       how many a lobby holds (default: the experience's setting)
--   setup()               before the engine boots: set the hooks of @engine/core/Hooks
--   beforeTree(autoloads) the singletons exist and no _ready has run: adjust them
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Server = {}

-- A server that fell behind catches up by this many steps at a time.
local CATCH_UP = 3

local function host(script: Script, options, root: Instance, tag: string)
	local Config = require("@place/Config")
	local Platform = require("../engine/core/Platform")
	local Main = require("../engine/Main")
	local Place = require("./Place")
	Platform.headless = true
	if options.setup then
		options.setup()
	end
	local errors = Place.install(root, tag)
	if root:FindFirstChild("Meshes") then
		require("./Physics").install(root)
	end
	-- (soon: clients wait for the events it makes)
	local session = require("./Session").server(root, { prefix = options.prefix, max_players = options.max_players })
	-- What the server's own game writes to user:// lasts as long as the server does.
	local files = {}
	Platform.storageLoad = function()
		return files
	end
	Platform.storageSave = function(all)
		files = all
	end
	local skip = {}
	for _, name in Config.skipAutoloads do
		skip[name] = true
	end
	Place.long(Main.boot, {
		skipAutoloads = skip,
		beforeTree = function(_root, autoloads)
			if options.beforeTree then
				options.beforeTree(autoloads)
			end
		end,
	})
	Place.run(function(dt)
		session.pump()
		Main.frame(dt)
	end, errors.report, nil, CATCH_UP)
	script:SetAttribute("Booted", true)
end

function Server.run(script: Script, options)
	options = options or {}
	local name = require("@place/Config").name
	local root = ReplicatedStorage:WaitForChild(name)
	local tag = "[" .. name .. "] "
	-- The game makes its own figures of the players.
	Players.CharacterAutoLoads = false
	require("./Profiles").serve(root, tag)
	if options.multiplayer then
		local ok, err = xpcall(host, debug.traceback, script, options, root, tag)
		if not ok then
			script:SetAttribute("StartupError", string.sub(tostring(err), 1, 2000))
			warn(tag .. tostring(err))
		end
	end
end

return Server
