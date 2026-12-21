--!nonstrict
-- Keeps every player's user:// files (saves, settings) in a DataStore, on the server.
--
--     Profiles.serve(root)          once; root: ReplicatedStorage.<Name>
--
-- The client asks for its files once (the Profile RemoteFunction) and sends them back whenever
-- one changes (the Write RemoteEvent). A record carries a version: a session can only save over
-- the version it read, so a second session of the same player never overwrites newer progress.
-- What a client sends is only checked for size and shape (Profile.luau).
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Profile = require("./Profile")

local Profiles = {}

-- Seconds between a change and its save, and between the looks for saves that failed.
local SAVE_DELAY = 3
local RETRY_EVERY = 30
local TRIES = 4

function Profiles.serve(root: Instance, tag: string)
	-- Studio keeps profiles in memory: test sessions do not touch real saves.
	local store = if RunService:IsStudio() then nil else game:GetService("DataStoreService"):GetDataStore("Profiles")
	local sessions, memory = {}, {}

	local remote = Instance.new("RemoteFunction")
	remote.Name = "Profile"
	local saves = Instance.new("RemoteEvent")
	saves.Name = "Write"

	local function key(player) return "player-" .. player.UserId end
	local function retry(f)
		for i = 1, TRIES do
			local ok, result = pcall(f)
			if ok then return true, result end
			warn(tag .. "Storage operation failed", result)
			if i < TRIES then task.wait(i) end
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
			warn(tag .. "Stale session, keeping newer progress for", player.UserId)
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
		local packed = Profile.pack(files)
		if not packed then
			saves:FireClient(player, false)
			return
		end
		s.files = packed
		s.generation += 1
		if not s.delayed then
			s.delayed = true
			task.delay(SAVE_DELAY, function()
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
		while task.wait(RETRY_EVERY) do
			for player, s in sessions do
				if not s.closing then task.spawn(flush, player, s) end
			end
		end
	end)

	remote.Parent = root
	saves.Parent = root
end

return Profiles
