--!nonstrict
-- Server entry of a port: keeps every player's user:// files (saves, settings) in a
-- DataStore. Copy to <port>/src/Main.server.luau and add what the game needs.
--
-- The game itself runs in each player's client. The client asks for its files once
-- (the Profile RemoteFunction) and sends them back whenever one changes (the Write
-- RemoteEvent). A record carries a version: a session can only save over the version it
-- read, so a second session of the same player never overwrites newer progress.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require("@place/Config")
local Profile = require("@roblox/Profile")
local root = ReplicatedStorage:WaitForChild(Config.name)
local TAG = "[" .. Config.name .. "]"

-- The game has no characters in the 3D world.
Players.CharacterAutoLoads = false

-- Studio keeps profiles in memory: test sessions do not touch real saves.
local studio = RunService:IsStudio()
local store = if studio then nil else game:GetService("DataStoreService"):GetDataStore("Profiles")
local sessions, memory = {}, {}

local remote = Instance.new("RemoteFunction")
remote.Name = "Profile"
local saves = Instance.new("RemoteEvent")
saves.Name = "Write"

local function key(player) return "player-" .. player.UserId end
local function retry(f)
	for i = 1, 4 do
		local ok, result = pcall(f)
		if ok then return true, result end
		warn(TAG, "Storage operation failed", result)
		if i < 4 then task.wait(i) end
	end
	return false
end
local function update(k, transform)
	return retry(function()
		if store then return store:UpdateAsync(k, transform) end
		local result = transform(memory[k])
		if result then memory[k] = result end
		return result
	end)
end

local function load(player)
	local k = key(player)
	local session = sessions[player]
	if session then return session end
	local ok, data = retry(function()
		if store then return store:GetAsync(k) end
		return memory[k]
	end)
	if not ok or player.Parent ~= Players then return nil end
	if data == nil then data = { version = 0, files = {} } end
	if type(data) ~= "table" or type(data.version) ~= "number" or type(data.files) ~= "table" then return nil end
	if sessions[player] then return sessions[player] end
	session = { version = data.version, files = data.files, generation = 0, saved = 0 }
	sessions[player] = session
	return session
end

local function flush(player, s)
	if s.saving or s.saved == s.generation or s.conflict then return end
	s.saving = true
	local gen = s.generation
	local files, version = s.files, s.version
	local ok, saved = update(key(player), function(old)
		return Profile.save(old, version, files)
	end)
	if ok and saved then
		s.version, s.saved = saved.version, gen
	elseif ok then
		s.conflict = true
		warn(TAG, "Stale session, keeping newer progress for", player.UserId)
	end
	s.saving = false
	if player.Parent == Players then saves:FireClient(player, s.saved == gen) end
end

remote.OnServerInvoke = function(player)
	local s = load(player)
	if not s then return nil end
	return Profile.unpack(s.files)
end

saves.OnServerEvent:Connect(function(player, files)
	local s = sessions[player]
	if not s or s.conflict or s.closing then return end
	-- Whatever a client sends is only checked for size and shape (Profile.pack). A game
	-- that must not trust its clients' progress validates it here.
	local packed = Profile.pack(files)
	if not packed then
		saves:FireClient(player, false)
		return
	end
	s.files = packed
	s.generation += 1
	if not s.delayed then
		s.delayed = true
		task.delay(3, function()
			s.delayed = false
			if sessions[player] == s then flush(player, s) end
		end)
	end
end)

local function close(player)
	local s = sessions[player]
	if s then
		if s.closing then
			while sessions[player] == s do task.wait(.1) end
			return
		end
		s.closing = true
		while s.saving do task.wait(.1) end
		flush(player, s)
		sessions[player] = nil
	end
end
Players.PlayerRemoving:Connect(close)
game:BindToClose(function()
	for player in sessions do task.spawn(close, player) end
	while next(sessions) do task.wait(.1) end
end)
task.spawn(function()
	while task.wait(30) do
		for player, s in sessions do
			if not s.closing then task.spawn(flush, player, s) end
		end
	end
end)

remote.Parent = root
saves.Parent = root
