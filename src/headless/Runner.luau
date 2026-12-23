--!nonstrict
-- Headless runner: boots a game under Lune and runs frames without a window. The working
-- directory is the game's port directory (or pass --port).
--
--   lune run <godotblox>/src/headless/run.luau -- [frames] [--scene res://X.tscn] [--quiet]
--       [--port dir]               the port directory (default: the working directory)
--       [--render]                 software-render every frame (prints renderer statistics)
--       [--shot out.png]           render and save the last frame (implies --render)
--       [--shots dir --every N]    save a frame every N frames as dir/frame_00010.png
--       [--strict]                 exit with status 1 when a script raised an error
--       [--res dir]                another folder of generated modules, searched after the port's
--       [--autoload Name=res://x.gd]  a singleton added after the project's own
--       [--no-autoloads]           do not create the project's autoloads
--       [--delegated]              rigid bodies as on a platform with physics of its own (with
--                                  Simulation.luau in its place)
--       [--args a b ...]           the rest of the line is OS.get_cmdline_user_args()
--
-- The run ends early when the game calls get_tree().quit().
--
-- A game with Luau of its own (hooks, singleton adjustments) starts from its port directory's
-- src/Main.headless.luau instead, which loads that code and then calls Runner.main.
local process = require("@lune/process")
local task = require("@lune/task")
local Headless = require("./Platform")
local Signal = require("../engine/core/Signal")
local Slice = require("../engine/core/Slice")

local Runner = {}

local STEP = 1 / 60
-- Seconds a frame of a live machine runs before other threads get a turn
local TURN = 0.1

local function breathe()
	task.wait()
end

-- How many different script errors a run prints in full (the summary line counts them all).
local MAX_ERRORS_SHOWN = 60

-- Command line -> { frames, scene, quiet, render, shot, shotsDir, every, port, strict, res,
-- autoloads, noAutoloads, delegated, userArgs }
function Runner.parse(args)
	local o = { frames = 60, every = 10, res = {}, autoloads = {} }
	local i = 1
	while i <= #args do
		local a = args[i]
		if a == "--scene" then
			o.scene = args[i + 1]
			i += 1
		elseif a == "--port" then
			o.port = args[i + 1]
			i += 1
		elseif a == "--quiet" then
			o.quiet = true
		elseif a == "--strict" then
			o.strict = true
		elseif a == "--render" then
			o.render = true
		elseif a == "--shot" then
			o.shot = args[i + 1]
			o.render = true
			i += 1
		elseif a == "--shots" then
			o.shotsDir = args[i + 1]
			o.render = true
			i += 1
		elseif a == "--every" then
			o.every = tonumber(args[i + 1]) or 10
			i += 1
		elseif a == "--res" then
			local dir = string.gsub(args[i + 1], "\\", "/")
			table.insert(o.res, if string.sub(dir, -1) == "/" then dir else dir .. "/")
			i += 1
		elseif a == "--autoload" then
			local name, path = string.match(args[i + 1], "^([%w_]+)=(.+)$")
			assert(name, "--autoload takes Name=res://path")
			table.insert(o.autoloads, { name = name, path = path })
			i += 1
		elseif a == "--delegated" then
			o.delegated = true
		elseif a == "--no-autoloads" then
			o.noAutoloads = true
		elseif a == "--args" then
			o.userArgs = table.move(args, i + 1, #args, 1, {})
			break
		elseif tonumber(a) then
			o.frames = tonumber(a)
		end
		i += 1
	end
	return o
end

-- Boots the port and runs o.frames frames. `boot` is merged into the options of Main.boot
-- (beforeTree, skipAutoloads, ...), and may have
--   prepare()           called when the platform is set up, before the game boots
--   frame(tree, n)      called before each frame; returns true to end the run
--   delegated = true    as --delegated, for a port with physics of its own in its overrides
--   live = true         frames take the time they stand for, and leave room for other threads
--                       (a session over sockets: LiveSession.luau), pausing as on a platform
-- Returns the tree and the number of script errors.
function Runner.run(o, boot)
	Headless.install(o.port or process.cwd)
	Headless.setQuiet(o.quiet == true)
	for _, dir in o.res or {} do
		table.insert(Headless.extraResDirs, dir)
	end
	Headless.prime() -- scripts load from inside metamethods, where file reads cannot yield
	local Platform = require("../engine/core/Platform")
	Platform.userArgs = o.userArgs
	Platform.sliced = boot ~= nil and boot.live == true
	if o.render then
		Headless.enableRender()
	end

	local errors = {}
	local errorCount = 0
	local distinctCount = 0
	Signal.setErrorHandler(function(msg, trace)
		errorCount += 1
		local key = tostring(msg)
		local e = errors[key]
		if e then
			e.count += 1
			return
		end
		distinctCount += 1
		errors[key] = { count = 1, trace = trace, order = errorCount }
		if distinctCount <= MAX_ERRORS_SHOWN then
			print("SCRIPT ERROR: " .. key)
			if trace and trace ~= "" then
				local n = 0
				for line in string.gmatch(tostring(trace), "[^\n]+") do
					n += 1
					if n <= 8 then
						print("    " .. line)
					end
				end
			end
		end
	end)

	local options = { mainScene = o.scene }
	local skip = {}
	for _, name in Headless.portConfig.skip_autoloads or {} do
		skip[name] = true
	end
	options.skipAutoloads = skip
	options.extraAutoloads = o.autoloads
	if o.noAutoloads then
		options.autoloads = false
	end
	boot = boot or {}
	for k, v in boot do
		options[k] = v
	end
	if o.delegated or boot.delegated then
		local Delegated = require("../engine/physics3d/Delegated")
		require("../engine/physics3d/Backend").install(Delegated.new(require("./Simulation").new()))
	end
	if boot.prepare then
		boot.prepare()
	end

	local Main = require("../engine/Main")
	local t0 = os.clock()
	local tree = Main.boot(options)
	print(string.format("boot: %.2fs, %d modules (%.1f MB, %.2fs load), %d nodes", os.clock() - t0, Headless.stats.modules, Headless.stats.bytes / 1e6, Headless.stats.seconds, tree:get_node_count()))
	local t1 = os.clock()
	local Renderer = require("../engine/render/Renderer")
	local ran = 0
	for f = 1, o.frames do
		if boot.frame and boot.frame(tree, f) then
			break
		end
		if boot.live then
			task.wait(math.max(t1 + (f - 1) * STEP - os.clock(), 0))
		end
		if boot.live then
			Slice.frame(TURN, breathe, Main.frame, STEP)
		else
			Main.frame(STEP)
		end
		ran = f
		if tree:has_quit() then
			break
		end
		if o.shotsDir and f % o.every == 0 then
			Headless.savePng(Renderer.framebuffer(), string.format("%s/frame_%05d.png", o.shotsDir, f))
		end
	end
	if o.render then
		local st = Renderer.stats
		local n, bytes = Renderer.cacheInfo()
		print(string.format("render: %d items, %d blits, %d xblits, %d fills, %d canvases (%d lit); cache %d images, %.1f MB", st.items, st.blits, st.xblits, st.fills, st.canvases, st.lit, n, bytes / 1e6))
	end
	if o.shot then
		Headless.savePng(Renderer.framebuffer(), o.shot)
		print("saved " .. o.shot)
	end
	local dt = os.clock() - t1
	print(string.format("%d frames in %.2fs (%.2f ms/frame), %d nodes, %d distinct errors (%d total)", ran, dt, dt / math.max(ran, 1) * 1000, tree:get_node_count(), distinctCount, errorCount))
	return tree, errorCount
end

-- Runs with the options of the command line; `boot` as in Runner.run.
function Runner.main(boot)
	local o = Runner.parse(process.args)
	local _, errorCount = Runner.run(o, boot)
	if o.strict and errorCount > 0 then
		process.exit(1)
	end
end

return Runner
