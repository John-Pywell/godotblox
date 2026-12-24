--!nonstrict
-- The client of a port: boots the game in the player's client and runs it at 60 frames a second.
-- A port's Main.client.luau is little more than
--
--     require("@roblox/Client").run(script, {})
--
-- Options, all of them optional:
--   multiplayer = true    the game is a session that the server hosts (Session.luau); without it
--                         the game runs in each player's client alone
--   setup()               before the engine boots: set the hooks of @engine/core/Hooks
--   beforeTree(autoloads) the singletons exist and no _ready has run: adjust them
--   connected(context)    the game has booted; a game with touch controls of its own passes
--                         them to Devices.setTouchLayer here. For context, see below
--
-- The client draws the 3D world if the build put models into the place, and shows the interface
-- over it; a game without any is all interface, with the camera pointed at nothing.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Lighting = game:GetService("Lighting")
local StarterGui = game:GetService("StarterGui")
local GuiService = game:GetService("GuiService")

local Client = {}

-- A display may have more than 60 frames a second, which need no more messages than that.
local SEND_INTERVAL = 1 / 80
-- Frames between two reports of the FrameStats attribute.
local STATS_FRAMES = 120

-- A black screen with a line of text until the first frame is drawn.
local function startScreen(name: string)
	local status = Instance.new("ScreenGui")
	status.Name = name .. "Startup"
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
	status.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	return status, message
end

-- Asks for the player's files (user://) at once: the server round trip overlaps with loading the
-- engine and building the main scene. Returns a function that waits for them.
local function requestFiles(root: Instance)
	local files
	local done, waiter = false, nil
	task.spawn(function()
		local ok, result = pcall(function()
			return root:WaitForChild("Profile"):InvokeServer()
		end)
		if ok then
			files = result
		end
		done = true
		if waiter then
			local thread = waiter
			waiter = nil
			task.spawn(thread)
		end
	end)
	return function()
		if not done then
			waiter = coroutine.running()
			coroutine.yield()
		end
		return files
	end
end

-- Roblox's own interface, character and menu controls would keep buttons for themselves.
local function quietRoblox(player: Player)
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, false)
	end)
	pcall(function()
		player.DevComputerMovementMode = Enum.DevComputerMovementMode.Scriptable
		player.DevTouchMovementMode = Enum.DevTouchMovementMode.Scriptable
	end)
	pcall(function()
		GuiService.TouchControlsEnabled = false
		GuiService.AutoSelectGuiEnabled = false
		GuiService.GuiNavigationEnabled = false
	end)
	pcall(function()
		player.PlayerGui.ScreenOrientation = Enum.ScreenOrientation.LandscapeSensor
	end)
end

local function boot(script: LocalScript, options, status: ScreenGui)
	local player = Players.LocalPlayer
	local Config = require("@place/Config")
	local root = ReplicatedStorage:WaitForChild(Config.name)
	local tag = "[" .. Config.name .. "] "
	local awaitFiles = requestFiles(root)
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end
	local Platform = require("../engine/core/Platform")
	local Renderer = require("../engine/render/Renderer")
	local Stage = require("../engine/render3d/Stage")
	local Main = require("../engine/Main")
	local Display = require("./Display")
	local Devices = require("./Devices")
	local Place = require("./Place")

	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	local has3D = root:FindFirstChild("Meshes") ~= nil
	if not has3D then
		camera.FieldOfView = 1
		camera.CFrame = CFrame.new(0, 1e6, 0)
		pcall(function()
			Lighting.GlobalShadows = false
		end)
	end
	quietRoblox(player)
	require("./Chat").install(Config.chat or {})

	Platform.headless = false
	Platform.render = Display
	Display.guiName = Config.name
	-- The game's picture stays clear of Roblox's top bar, whose buttons would cover it.
	local function topbar()
		local ok, height = pcall(function()
			return math.max(GuiService.TopbarInset.Height, GuiService:GetGuiInset().Y)
		end)
		Display.setTopInset(if ok then height else 0)
	end
	topbar()
	GuiService:GetPropertyChangedSignal("TopbarInset"):Connect(topbar)
	Platform.locale = player.LocaleId
	if options.setup then
		options.setup()
	end
	local errors = Place.install(root, tag)
	local session = if options.multiplayer then require("./Session").client(root) else nil
	require("../engine/scene/Multiplayer").interval = SEND_INTERVAL
	if has3D then
		Stage.install(require("./World").driver(root))
		require("./Physics").install(root)
	end

	-- user:// files live in the player's profile on the server.
	local write
	local pending = false
	Platform.storageSave = function(all)
		if pending then
			return
		end
		pending = true
		task.defer(function()
			pending = false
			if write then
				write:FireServer(all)
			end
		end)
	end

	local skip = {}
	for _, name in Config.skipAutoloads do
		skip[name] = true
	end
	local function windowSize()
		local size = camera.ViewportSize
		local w, h = Display.room(size.X, size.Y)
		return vector.create(math.max(math.round(w), 1), math.max(math.round(h), 1), 0)
	end
	local globals
	Place.long(Main.boot, {
		skipAutoloads = skip,
		windowSize = windowSize(),
		beforeTree = function(_root, autoloads)
			globals = autoloads
			local files = awaitFiles()
			assert(files, "Your saves could not be loaded. Please reconnect.")
			Platform.storageLoad = function()
				return files
			end
			write = root:WaitForChild("Write")
			write.OnClientEvent:Connect(function(ok)
				if not ok then
					warn(tag .. "Save failed")
				end
			end)
			if options.beforeTree then
				options.beforeTree(autoloads)
			end
		end,
	})
	local tree = Main.tree

	-- For tests and tools that watch the session from Studio (tools/studio_run.py).
	local context = { Main = Main, tree = tree, globals = globals, root = root, script = script, Platform = Platform,
		Display = Display, Renderer = Renderer, Devices = Devices, Stage = Stage, session = session }
	if options.connected then
		options.connected(context)
	end
	Devices.connect()

	local cost = 0
	local function frame(dt)
		local began = os.clock()
		local size = windowSize()
		Main.resize(size.x, size.y)
		Devices.sweep()
		if session then
			session.pump()
		end
		Main.frame(dt)
		cost += os.clock() - began
	end
	local elapsed, frames = 0, 0
	Place.follow(frame, errors.report, function(dt)
		if status.Enabled then
			status.Enabled = false
		end
		elapsed += dt
		frames += 1
		if Platform.studio and frames == STATS_FRAMES then
			script:SetAttribute("FrameStats", string.format("%.1f fps, %.2f ms CPU, %d nodes, %d sprites, %d parts, %d errors",
				frames / elapsed, 1000 * cost / frames, tree:get_node_count(), Renderer.stats.blits, Stage.stats.parts, errors.count))
			elapsed, cost, frames = 0, 0, 0
		end
	end)
	if Platform.studio then
		-- tools/studio_run.py runs a test module in this session: it puts the module into
		-- ReplicatedStorage.StudioRun and names it in the TestRun attribute. The module
		-- returns function(context) -> result.
		script:GetAttributeChangedSignal("TestRun"):Connect(function()
			local name = script:GetAttribute("TestRun")
			if not name then
				return
			end
			local folder = ReplicatedStorage:FindFirstChild("StudioRun")
			local module = folder and folder:FindFirstChild(name)
			if not module then
				script:SetAttribute("RunResult", "ERROR no module " .. name)
				return
			end
			local ran, result = xpcall(function()
				return require(module)(context)
			end, debug.traceback)
			script:SetAttribute("RunResult", (if ran then "" else "ERROR ") .. tostring(result))
		end)
	end
	script:SetAttribute("Booted", true)
end

function Client.run(script: LocalScript, options)
	local name = require("@place/Config").name
	local status, message = startScreen(name)
	local ok, err = xpcall(boot, debug.traceback, script, options or {}, status)
	if not ok then
		message.Text = "Unable to start. Please reconnect."
		script:SetAttribute("StartupError", string.sub(tostring(err), 1, 2000))
		warn("[" .. name .. "] " .. tostring(err))
	end
end

return Client
