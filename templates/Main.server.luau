--!nonstrict
-- Server entry of a port. Copy to <port>/src/Main.server.luau and change what the game needs:
-- the options are in src/roblox/Server.luau. It keeps the players' saves and, of a multiplayer
-- game, hosts the session.
require("@roblox/Server").run(script, {
	-- multiplayer = true,

	-- Game: the same hooks as in Main.client.luau.
	setup = function() end,
	beforeTree = function(_autoloads) end,
})
