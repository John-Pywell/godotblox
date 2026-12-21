--!nonstrict
-- An in-memory network for `Platform.net`: one server and any number of clients in the same
-- process, for tests of scene/Multiplayer.luau. What one side sends, the other finds at its
-- next poll, in order.
--
--     local hub = Loopback.new()
--     Platform.net = hub.net
--     hub.info = function(client) return ... end    -- what the server's "open" event says
--     hub.lose = function(reliable, data) return false end   -- true drops an unreliable buffer
--     hub.clients                                   -- the client links that are open
--
-- A client that connects before a server serves waits for it.

local Loopback = {}

-- The most bytes of an unreliable buffer, as a Roblox UnreliableRemoteEvent takes.
local UNRELIABLE_LIMIT = 900

function Loopback.new()
	local hub = { clients = {}, sent = 0, bytes = 0, info = nil, lose = nil }
	local server = nil
	local waiting = {}

	local function copy(data: buffer): buffer
		local out = buffer.create(buffer.len(data))
		buffer.copy(out, 0, data)
		return out
	end

	local function take(link)
		local events = link.events
		link.events = {}
		return events
	end

	local function open(client)
		table.insert(hub.clients, client)
		client.linked = true
		table.insert(server.events, { kind = "open", key = client, info = hub.info and hub.info(client) })
		table.insert(client.events, { kind = "open" })
	end

	local function forget(client)
		client.linked = false
		client.closed = true
		local at = table.find(hub.clients, client)
		if at then
			table.remove(hub.clients, at)
		end
		at = table.find(waiting, client)
		if at then
			table.remove(waiting, at)
		end
	end

	local net = {}
	hub.net = net

	function net.serve()
		local link = { events = {}, limit = UNRELIABLE_LIMIT }
		function link.send(_, key, reliable: boolean, data: buffer)
			if key.closed then
				return
			end
			hub.sent += 1
			hub.bytes += buffer.len(data)
			if not reliable and hub.lose and hub.lose(reliable, data) then
				return
			end
			table.insert(key.events, { kind = "data", data = copy(data), reliable = reliable })
		end
		function link.poll(_)
			return take(link)
		end
		function link.close(_, key)
			if key == nil then
				-- the server stops: every client loses it
				for _, client in table.clone(hub.clients) do
					forget(client)
					table.insert(client.events, { kind = "close" })
				end
				server = nil
				return
			end
			if not key.closed then
				forget(key)
				table.insert(key.events, { kind = "close" })
			end
		end
		server = link
		for _, client in waiting do
			open(client)
		end
		waiting = {}
		return link
	end

	function net.connect()
		local link = { events = {}, limit = UNRELIABLE_LIMIT, linked = false, closed = false }
		function link.send(_, _key, reliable: boolean, data: buffer)
			if link.closed or not link.linked or server == nil then
				return
			end
			hub.sent += 1
			hub.bytes += buffer.len(data)
			if not reliable and hub.lose and hub.lose(reliable, data) then
				return
			end
			table.insert(server.events, { kind = "data", key = link, data = copy(data), reliable = reliable })
		end
		function link.poll(_)
			return take(link)
		end
		function link.close(_, _key)
			if link.closed then
				return
			end
			local linked = link.linked
			forget(link)
			if linked and server then
				table.insert(server.events, { kind = "close", key = link })
			end
		end
		if server then
			open(link)
		else
			table.insert(waiting, link)
		end
		return link
	end

	return hub
end

return Loopback
