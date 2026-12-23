--!nonstrict
-- MeshParts of the shapes that scripts hand over. A client has room for very few EditableMeshes
-- (a new one counts as if it had all the triangles it may ever get), so few are made at once,
-- each in its turn, and none is kept: Roblox makes fixed content of one, and it goes.
--
-- The server and Studio have no such limit, and take the same way.
local AssetService = game:GetService("AssetService")

local Editables = {}

local AT_ONCE = 4 -- (a client has room for 8, which other scripts may want)
local PATIENCE = 30 -- seconds that one waits for room before it is given up
Editables.FULL = "no memory" -- (the error then)

local busy = 0
-- The threads that wait for their turn: queue[first] to queue[last]. (The length of a table that
-- starts with holes means nothing, so the ends are counted.)
local queue, first, last = {}, 1, 0

local function enter()
	if busy >= AT_ONCE then
		last += 1
		queue[last] = coroutine.running()
		coroutine.yield()
	else
		busy += 1
	end
end

local function leave()
	local thread = queue[first]
	if thread then
		queue[first] = nil
		first += 1
		if first > last then
			queue, first, last = {}, 1, 0
		end
		-- Resume on the next Heartbeat. Consecutive synchronous failures can
		-- exhaust task.defer's re-entrancy limit and strand the remaining queue.
		task.delay(0, thread)
	else
		busy -= 1
	end
end

-- What `make` makes, asked again and again while there is no room for it (nil). Waits, and raises an
-- error when it takes too long. Meshes and pictures share the room, so a picture that is refused
-- while meshes are made is refused for a moment only.
function Editables.patient(make: () -> any)
	local made = make()
	local began = os.clock()
	while made == nil do
		if os.clock() - began > PATIENCE then
			error(Editables.FULL, 0)
		end
		task.wait()
		made = make()
	end
	return made
end

local function made(make, options)
	local mesh = Editables.patient(make)
	local ok, result, content = pcall(AssetService.CreateDataModelContentAsync, AssetService, Content.fromObject(mesh))
	if not (ok and result == Enum.CreateContentResult.Success) then
		mesh:Destroy()
		error(tostring(result), 0)
	end
	mesh:Destroy()
	return AssetService:CreateMeshPartAsync(content, options)
end

-- A MeshPart of the EditableMesh that `make` makes and fills in (nil: there is no room for one
-- now), with the options of CreateMeshPartAsync. Waits, and raises what goes wrong.
function Editables.part(make: () -> any, options)
	enter()
	local ok, part = pcall(made, make, options)
	leave()
	if not ok then
		error(part, 0)
	end
	return part
end

return Editables
