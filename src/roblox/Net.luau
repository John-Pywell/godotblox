--!nonstrict
-- The links of scene/Multiplayer.luau (`Platform.net`) over Roblox's own networking: a
-- RemoteEvent for what must arrive, an UnreliableRemoteEvent for what may be lost, both under
-- a folder the server makes. Every player of a server is one possible link to it.
--
--     server:  Platform.net = Net.server(folder, gate)
--     client:  Platform.net = Net.client(folder)
--
-- A client may link, leave and link again (a game's client reconnects as it goes back to its
-- title): each link has a number, and what belongs to an older link of the same player is
-- dropped. `gate(player) -> info` is asked when a player's client links; it may wait, and its
-- answer travels to that client with the link's opening (nil refuses the link).
--
-- Remote arguments: the reliable event carries (word, link number, buffer?), the unreliable
-- one (link number, buffer).

local Players = game:GetService("Players")

local Net = {}

local RELIABLE, UNRELIABLE = "Net", "NetFast"
local OPEN, DATA, CLOSE = "open", "data", "close"
-- The most bytes of an unreliable buffer: an UnreliableRemoteEvent drops anything over 900
-- bytes, and the link number travels with it.
local UNRELIABLE_LIMIT = 880
-- The largest buffer a client may send. Larger ones are dropped unread.
local CLIENT_BUFFER_MAX = 262144
-- Seconds a client waits for the server's events to exist.
local FOLDER_WAIT = 60

function Net.server(folder: Instance, gate)
	local reliable = Instance.new("RemoteEvent")
	reliable.Name = RELIABLE
	local unreliable = Instance.new("UnreliableRemoteEvent")
	unreliable.Name = UNRELIABLE

	local events = {} -- what the link has for the next poll
	local keys = {} -- player -> the key of their link: {player =, number =, open = boolean}
	local serving = false

	local function drop(player)
		local key = keys[player]
		keys[player] = nil
		if key and key.open then
			key.open = false
			table.insert(events, { kind = "close", key = key })
		end
	end

	reliable.OnServerEvent:Connect(function(player, word, number, data)
		if type(number) ~= "number" then
			return
		end
		local key = keys[player]
		if word == OPEN then
			if key and key.number >= number then
				return
			end
			drop(player)
			key = { player = player, number = number, open = false }
			keys[player] = key
			task.spawn(function()
				local info = gate(player)
				if keys[player] ~= key or player.Parent ~= Players then
					return
				end
				if info == nil then
					keys[player] = nil
					reliable:FireClient(player, CLOSE, number)
					return
				end
				key.open = true
				table.insert(events, { kind = "open", key = key, info = info })
			end)
		elseif key == nil or key.number ~= number then
			return
		elseif word == CLOSE then
			drop(player)
		elseif word == DATA and key.open and typeof(data) == "buffer" and buffer.len(data) <= CLIENT_BUFFER_MAX then
			table.insert(events, { kind = "data", key = key, data = data, reliable = true })
		end
	end)
	unreliable.OnServerEvent:Connect(function(player, number, data)
		local key = keys[player]
		if key and key.open and key.number == number and typeof(data) == "buffer" and buffer.len(data) <= CLIENT_BUFFER_MAX then
			table.insert(events, { kind = "data", key = key, data = data, reliable = false })
		end
	end)
	Players.PlayerRemoving:Connect(drop)
	reliable.Parent = folder
	unreliable.Parent = folder

	local link = { limit = UNRELIABLE_LIMIT }

	function link.send(_, key, isReliable: boolean, data: buffer)
		if not key.open or keys[key.player] ~= key then
			return
		end
		if isReliable then
			reliable:FireClient(key.player, DATA, key.number, data)
		else
			unreliable:FireClient(key.player, key.number, data)
		end
	end

	function link.poll(_)
		if not serving then
			return {}
		end
		local taken = events
		events = {}
		return taken
	end

	function link.close(_, key)
		if key == nil then
			-- the session ends: every client's link closes, and a client may link anew
			serving = false
			for player, open in keys do
				keys[player] = nil
				open.open = false
				reliable:FireClient(player, CLOSE, open.number)
			end
			events = {}
			return
		end
		if keys[key.player] == key then
			keys[key.player] = nil
			key.open = false
			reliable:FireClient(key.player, CLOSE, key.number)
		end
	end

	local net = {}

	function net.serve()
		serving = true
		return link
	end

	return net
end

function Net.client(folder: Instance)
	local reliable = folder:WaitForChild(RELIABLE, FOLDER_WAIT)
	local unreliable = folder:WaitForChild(UNRELIABLE, FOLDER_WAIT)
	local current = nil -- the link in use
	local count = 0

	if reliable then
		reliable.OnClientEvent:Connect(function(word, number, data)
			local link = current
			if link == nil or link.number ~= number then
				return
			end
			if word == DATA and typeof(data) == "buffer" then
				table.insert(link.events, { kind = "data", data = data, reliable = true })
			elseif word == CLOSE then
				current = nil
				link.closed = true
				table.insert(link.events, { kind = "close" })
			end
		end)
	end
	if unreliable then
		unreliable.OnClientEvent:Connect(function(number, data)
			local link = current
			if link and link.number == number and typeof(data) == "buffer" then
				table.insert(link.events, { kind = "data", data = data, reliable = false })
			end
		end)
	end

	local net = {}

	function net.connect()
		if current then
			current:close(nil)
		end
		count += 1
		local link = { number = count, events = {}, closed = false, limit = UNRELIABLE_LIMIT }

		function link.send(_, _key, isReliable: boolean, data: buffer)
			if link.closed then
				return
			end
			if isReliable then
				reliable:FireServer(DATA, link.number, data)
			else
				unreliable:FireServer(link.number, data)
			end
		end

		function link.poll(_)
			local taken = link.events
			link.events = {}
			return taken
		end

		function link.close(_, _key)
			if link.closed then
				return
			end
			link.closed = true
			if current == link then
				current = nil
			end
			reliable:FireServer(CLOSE, link.number)
		end

		if reliable == nil or unreliable == nil then
			link.closed = true
			table.insert(link.events, { kind = "close" })
			return link
		end
		current = link
		reliable:FireServer(OPEN, link.number)
		return link
	end

	return net
end

return Net
