--!nonstrict
-- Client entry of a port: boots the game in the player's client and runs it at 60 frames a
-- second. Copy to <port>/src/Main.client.luau and change what the game needs; the places
-- where games usually differ are marked "Game:".
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer
local Config = require("@place/Config")
local root = ReplicatedStorage:WaitForChild(Config.name)
local TAG = "[" .. Config.name .. "] "

-- Shown until the first frame is drawn.
local status = Instance.new("ScreenGui")
status.Name = Config.name .. "Startup"
status.IgnoreGuiInset = true
status.ResetOnSpawn = false
status.DisplayOrder = 40
local message = Instance.new("TextLabel")
message.BackgroundColor3 = Color3.new(0, 0, 0)
message.Size = UDim2.fromScale(1, 1)
message.TextColor3 = Color3.new(1, 1, 1)
message.Text = "Loading"
message.TextSize = 24
message.Font = Enum.Font.SourceSans
message.Parent = status
status.Parent = player:WaitForChild("PlayerGui")

local function boot()
	-- Ask for the player's files (user://) at once: the server round trip overlaps with
	-- loading the engine and building the main scene.
	local files
	local profileDone, profileWaiter = false, nil
	task.spawn(function()
		local ok, result = pcall(function()
			return root:WaitForChild("Profile"):InvokeServer()
		end)
		if ok then files = result end
		profileDone = true
		if profileWaiter then
			local co = profileWaiter
			profileWaiter = nil
			task.spawn(co)
		end
	end)
	local function awaitProfile()
		if not profileDone then
			profileWaiter = coroutine.running()
			coroutine.yield()
		end
	end

	if not game:IsLoaded() then game.Loaded:Wait() end
	-- The game is drawn as 2D interface elements. Point the camera at nothing.
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	camera.FieldOfView = 1
	camera.CFrame = CFrame.new(0, 1e6, 0)
	pcall(function() game:GetService("Lighting").GlobalShadows = false end)
	pcall(function() game:GetService("StarterGui"):SetCoreGuiEnabled(Enum.CoreGuiType.All, false) end)

	local index = require("@place/Index")
	local content = require("@place/ContentMap")
	local Platform = require("@engine/core/Platform")
	local Signal = require("@engine/core/Signal")
	local Renderer = require("@engine/render/Renderer")
	local Display = require("@roblox/Display")
	local Devices = require("@roblox/Devices")
	local Main = require("@engine/Main")

	-- Game: set the hooks of @engine/core/Hooks here (shader ports, light rules, ...),
	-- for example by requiring a module of the port: require("@game/Hooks").

	Platform.name = "Roblox"
	Platform.studio = RunService:IsStudio()
	Platform.headless = false
	Platform.render = Display
	Display.guiName = Config.name
	Platform.locale = player.LocaleId
	Platform.warn = warn
	Platform.log = if Platform.studio then print else function() end
	-- Images and sounds: uploaded assets in a published place, Studio's content folder
	-- (where tools/assets.py copies them) otherwise.
	Platform.audioRegions = content and content.audioRegions
	Platform.audioRates = content and content.audioRates
	Platform.contentUri = function(path, optional)
		if not content then return "rbxasset://" .. Config.content .. "/" .. path end
		if optional then return content[path] end
		-- One value only: assert would also return the message as a second result.
		return (assert(content[path], "Missing uploaded asset " .. path))
	end
	local modules = {}
	local function load(group, key)
		local path = group .. "/" .. key
		local name = index[path]
		if not name then return nil end
		local result = modules[path]
		if not result then
			result = require(root[group]:WaitForChild(name))
			modules[path] = result
		end
		return result
	end
	Platform.loadModule = function(path)
		return load("res", string.sub(path, 7))
	end
	Platform.loadAsset = function(name) return load("assets", name) end

	-- user:// files live in the player's profile on the server (Main.server).
	local write
	local pending = false
	Platform.storageSave = function(all)
		if pending then return end
		pending = true
		task.defer(function()
			pending = false
			if write then write:FireServer(all) end
		end)
	end

	local errors = {}
	local errorCount = 0
	local function report(err, trace)
		errorCount += 1
		err = tostring(err)
		if not errors[err] then
			errors[err] = true
			warn(TAG .. err .. "\n" .. (trace or ""))
		end
	end
	Signal.setErrorHandler(report)

	-- A global class lookup can occur in a Luau metamethod, where require
	-- cannot yield. Resolve the script factories before loading scenes.
	local gameIndex = Platform.loadModule("res://_index")
	for _, path in gameIndex.class_names do Platform.loadModule(path) end

	local skip = {}
	for _, name in Config.skipAutoloads do skip[name] = true end
	local globals
	local tree = Main.boot({
		skipAutoloads = skip,
		beforeTree = function(_root, autoloads)
			globals = autoloads
			awaitProfile()
			assert(files, "Your saves could not be loaded. Please reconnect.")
			Platform.storageLoad = function() return files end
			write = root:WaitForChild("Write")
			write.OnClientEvent:Connect(function(ok)
				if not ok then warn(TAG .. "Save failed") end
			end)
			-- Game: adjust the autoload singletons (autoloads.Settings, ...) before any _ready runs.
		end,
	})

	-- Roblox's own character and menu controls would keep buttons for themselves.
	pcall(function()
		player.DevComputerMovementMode = Enum.DevComputerMovementMode.Scriptable
		player.DevTouchMovementMode = Enum.DevTouchMovementMode.Scriptable
	end)
	pcall(function()
		local gui = game:GetService("GuiService")
		gui.TouchControlsEnabled = false
		gui.AutoSelectGuiEnabled = false
		gui.GuiNavigationEnabled = false
	end)
	pcall(function() player.PlayerGui.ScreenOrientation = Enum.ScreenOrientation.LandscapeSensor end)
	-- Game: a game with touch controls of its own passes them to Devices.setTouchLayer here.
	Devices.connect()

	local function frame(dt)
		Devices.sweep()
		Main.frame(dt)
	end
	-- The game runs at a fixed 60 frames a second, as Godot does with a 60 Hz display:
	-- each game frame is one physics step and one idle frame of 1/60 s. Real time not
	-- simulated yet is kept within half a step of zero, so that uneven frame times from
	-- Roblox still give exactly one step per 60 Hz frame. A faster display skips the frames
	-- that come between.
	local STEP = 1 / 60
	local pace = 0
	local busy = false
	local elapsed, cost, frames = 0, 0, 0
	RunService.Heartbeat:Connect(function(dt)
		if busy then return end
		pace += math.min(dt, .25)
		local ticks = math.floor(pace / STEP + .5)
		if ticks < 1 then return end
		if ticks > 1 then
			pace = 0
		else
			pace -= STEP
		end
		busy = true
		local t = os.clock()
		local ok, err = xpcall(frame, debug.traceback, STEP)
		if not ok then report(err) end
		busy = false
		if status.Enabled then status.Enabled = false end
		if Platform.studio then
			-- For tests and tools that watch the session from Studio.
			cost += os.clock() - t
			elapsed += dt
			frames += 1
			if frames == 120 then
				script:SetAttribute("FrameStats", string.format("%.1f fps, %.2f ms CPU, %d nodes, %d sprites, %d errors",
					frames / elapsed, 1000 * cost / frames, tree:get_node_count(), Renderer.stats.blits, errorCount))
				elapsed, cost, frames = 0, 0, 0
			end
		end
	end)
	if Platform.studio then
		-- tools/studio_run.py runs a test module in this session: it puts the module into
		-- ReplicatedStorage.StudioRun and names it in the TestRun attribute. The module
		-- returns function(context) -> result.
		local context = { Main = Main, tree = tree, globals = globals, root = root, script = script,
			Platform = Platform, Display = Display, Renderer = Renderer, Devices = Devices }
		script:GetAttributeChangedSignal("TestRun"):Connect(function()
			local name = script:GetAttribute("TestRun")
			if not name then return end
			local folder = ReplicatedStorage:FindFirstChild("StudioRun")
			local module = folder and folder:FindFirstChild(name)
			if not module then
				script:SetAttribute("RunResult", "ERROR no module " .. name)
				return
			end
			local ran, result = xpcall(function() return require(module)(context) end, debug.traceback)
			script:SetAttribute("RunResult", (if ran then "" else "ERROR ") .. tostring(result))
		end)
	end
	script:SetAttribute("Booted", true)
end

local ok, err = xpcall(boot, debug.traceback)
if not ok then
	message.Text = "Unable to start. Please reconnect."
	script:SetAttribute("StartupError", string.sub(tostring(err), 1, 2000))
	warn(TAG .. tostring(err))
end
