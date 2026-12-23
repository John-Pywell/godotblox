--!nonstrict
-- Backend interface. The engine never touches Roblox or lune APIs directly: a platform module
-- (src/roblox/* through a port's Main.client.luau, or src/headless/*) fills in these fields
-- before the engine boots.
--
-- Module loading
--   loadModule(resPath) -> factory | nil   generated module for a res:// file, e.g.
--                                          "res://levels/a.tscn" -> generated/res/levels/a.tscn.luau
--   files                                  manifest of the original project tree:
--                                          { ["res://levels/"] = {"a.tscn", "sub/"}, ... }
-- Time
--   clock() -> seconds (monotonic), unixTime() -> seconds since epoch (fractional)
-- Storage (user:// virtual file system, see scene/Files.luau)
--   storageLoad() -> { [path] = string } | nil      storageSave(files, changedPath)
-- Rendering / audio / input back ends are attached by the platform as `Platform.render`,
-- `Platform.audio`, `Platform.input` (see render/Renderer.luau, scene/Audio.luau, scene/Input.luau).

local Platform = {}

Platform.name = "none"
Platform.headless = true
-- Whether tasks for other threads share the frames' time (scene/Threads.luau), as they must where
-- a player waits for the next frame. Off, every task ends after the frame that queued it.
Platform.sliced = false

function Platform.loadModule(_resPath: string)
	return nil
end

Platform.files = {} -- "res://Dir/" -> list of entry names (directories end with "/")

function Platform.clock(): number
	return os.clock()
end

function Platform.unixTime(): number
	return os.time()
end

function Platform.log(msg: string)
	print(msg)
end

function Platform.warn(msg: string)
	print("WARNING: " .. msg)
end

function Platform.storageLoad()
	return nil
end

function Platform.storageSave(_files, _changedPath) end

-- Optional features (nil when the platform has none)
Platform.render = nil
Platform.audio = nil
Platform.input = nil
Platform.locale = "en"
Platform.openUrl = nil
Platform.httpRequest = nil

-- Does the manifest know this res:// file?
function Platform.fileExists(resPath: string): boolean
	local dir, name = string.match(resPath, "^(.*/)([^/]+)$")
	if not dir then
		return false
	end
	local list = Platform.files[dir]
	if not list then
		return false
	end
	local set = Platform._fileSets and Platform._fileSets[dir]
	if not set then
		Platform._fileSets = Platform._fileSets or {}
		set = {}
		for _, n in list do
			set[n] = true
		end
		Platform._fileSets[dir] = set
	end
	return set[name] == true
end

function Platform.dirExists(resDir: string): boolean
	if string.sub(resDir, -1) ~= "/" then
		resDir ..= "/"
	end
	return Platform.files[resDir] ~= nil
end

return Platform
