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

local busy = 0
local queue, first = {}, 1 -- threads that wait for their turn

local function enter()
	if busy >= AT_ONCE then
		table.insert(queue, coroutine.running())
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
		if first > #queue and queue[first] == nil then
			queue, first = {}, 1
		end
		-- Resume on the next Heartbeat. Consecutive synchronous failures can
		-- exhaust task.defer's re-entrancy limit and strand the remaining queue.
		task.delay(0, thread)
	else
		busy -= 1
	end
end

local function made(make, options)
	local mesh = make()
	local began = os.clock()
	while mesh == nil do
		if os.clock() - began > PATIENCE then
			error("no memory", 0)
		end
		task.wait()
		mesh = make()
	end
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
