--!nonstrict
-- Godot's collision layers and masks as Roblox's collision groups: one group for each pair of a
-- layer and a mask that something in the game has. Two groups collide when either's mask has a
-- layer of the other.
--
-- Only a server may register groups, and Roblox holds 32 with its own. A client asks its server
-- for one that is missing; until it is there (or for good, if Roblox holds no more) the group of
-- those there are that hits most nearly the same stands in for it. The default group hits
-- everything: something solid that goes along inside of a body, which it isn't to touch, would
-- throw that body away.
local RunService = game:GetService("RunService")

local PREFIX = "physics"
local EVENT = "CollisionGroups"
local DEFAULT = "Default"
local EVERY = 0xFFFFFFFF -- layers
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

-- The registered group that hits those there are most nearly as one of this layer and mask would;
-- of two as good, the one that hits less.
local function nearest(groups, layer: number, mask: number): string
	local best, fewest, least = DEFAULT, math.huge, math.huge
	for _, candidate in groups do
		local mine, myMask = parse(candidate.name)
		if candidate.name == DEFAULT then
			mine, myMask = EVERY, EVERY
		end
		if mine == nil then
			continue
		end
		local wrong, hits = 0, 0
		for _, group in groups do
			local other, otherMask = parse(group.name)
			if other then
				local wanted = band(layer, otherMask) ~= 0 or band(mask, other) ~= 0
				local hit = candidate.name == DEFAULT or band(mine, otherMask) ~= 0 or band(myMask, other) ~= 0
				wrong += if hit ~= wanted then 1 else 0
				hits += if hit then 1 else 0
			end
		end
		if wrong < fewest or wrong == fewest and hits < least then
			best, fewest, least = candidate.name, wrong, hits
		end
	end
	return best
end

function CollisionGroups.serve(folder: Instance)
	register(0, 0) -- (one that hits nothing can always stand in)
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
-- yet; otherwise the name is that of one that stands in for it.
function CollisionGroups.finder(folder: Instance)
	local ready, asked = {}, {}
	local standIns, known = {}, 0 -- name -> the group that stands in, among so many groups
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
		if ready[name] then
			return name, true
		end
		local groups = workspace:GetRegisteredCollisionGroups()
		if #groups ~= known then
			table.clear(standIns)
			known = #groups
		end
		standIns[name] = standIns[name] or nearest(groups, layer, mask)
		return standIns[name], false
	end
end

return CollisionGroups
