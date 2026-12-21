--!nonstrict
-- Headless entry of a port, for a game with Luau of its own. Copy to
-- <port>/src/Main.headless.luau; tools/run_headless.py then starts the game from it:
--
--   python <godotblox>/tools/run_headless.py --port <port> 600 --quiet
--
-- A port without this file runs from the toolkit's src/headless/run.luau.
local Runner = require("@headless/Runner")

-- Game: set the hooks of @engine/core/Hooks here, as Main.client.luau does, for example by
-- requiring a module of the port: require("@game/Hooks").

Runner.main({
	-- Game: adjust the autoload singletons before any _ready runs.
	beforeTree = function(_root, _globals) end,
})
