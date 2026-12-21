--!nonstrict
-- Godot's collision layers and masks as Roblox's collision groups: one group for each pair of a
-- layer and a mask that something in the game has. Two groups collide when either's mask has a
-- layer of the other.
--
-- Only a server may register groups, and Roblox holds 32 with its own. A client asks its server
-- for one that is missing; until it is there its parts are in the default group, which hits
-- everything.
local RunService = game:GetService("RunService")

local PREFIX = "physics"
local EVENT = "CollisionGroups"
local band = bit32.band

local CollisionGroups = {}

local function nameOf(layer: number, mask: number): string
	return `{PREFIX} {layer} {mask}`
end

local function parse(name: string): (number?, number?)
	local layer, mask = string.match(name, `^{PREFIX} (%d+) (%d+)$`)
	return tonumber(layer), tonumber(mask)
end

local function register(layer: number, mask: number): boolean
	local name = nameOf(layer, mask)
	if workspace:IsCollisionGroupRegistered(name) then
		return true
	end
	local groups = workspace:GetRegisteredCollisionGroups()
	if #groups >= workspace:GetMaxCollisionGroups() then
		return false
	end
	workspace:RegisterCollisionGroup(name)
	for _, group in groups do
		local other, otherMask = parse(group.name)
		if other then
			workspace:CollisionGroupSetCollidable(name, group.name, band(layer, otherMask) ~= 0 or band(mask, other) ~= 0)
		end
	end
	workspace:CollisionGroupSetCollidable(name, name, band(layer, mask) ~= 0)
	return true
end

function CollisionGroups.serve(folder: Instance)
	local event = Instance.new("RemoteEvent")
	event.Name = EVENT
	event.OnServerEvent:Connect(function(_player, layer, mask)
		local function valid(bits): boolean
			return type(bits) == "number" and bits >= 0 and bits < 2 ^ 32 and bits % 1 == 0
		end
		if valid(layer) and valid(mask) then
			register(layer, mask)
		end
	end)
	event.Parent = folder
end

-- A function that gives the name of the group of a layer and a mask, and whether it is there
-- yet; otherwise the name is that of the default group.
function CollisionGroups.finder(folder: Instance)
	local ready, asked = {}, {}
	local server = RunService:IsServer()
	return function(layer: number, mask: number): (string, boolean)
		local name = nameOf(layer, mask)
		if ready[name] then
			return name, true
		end
		if server then
			ready[name] = register(layer, mask)
		elseif workspace:IsCollisionGroupRegistered(name) then
			ready[name] = true
		elseif not asked[name] then
			local event = folder:FindFirstChild(EVENT)
			if event then
				asked[name] = true;
				(event :: RemoteEvent):FireServer(layer, mask)
			end
		end
		return if ready[name] then name else "Default", ready[name] == true
	end
end

return CollisionGroups
