--!nonstrict
-- Client entry of a port. Copy to <port>/src/Main.client.luau and change what the game needs:
-- the options are in src/roblox/Client.luau.
require("@roblox/Client").run(script, {
	-- multiplayer = true,

	-- Game: set the hooks of @engine/core/Hooks here (looks of shaders, light rules, ...), for
	-- example by requiring a module of the port: require("@game/Hooks").
	setup = function() end,

	-- Game: adjust the autoload singletons (autoloads.Settings, ...) before any _ready runs.
	beforeTree = function(_autoloads) end,
})
