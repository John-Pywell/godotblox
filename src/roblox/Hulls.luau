--!nonstrict
-- Convex solids for Physics.luau: a MeshPart whose collisions are the hull of a few points. Roblox
-- makes one in its own time, once for all bodies with the same solid; until then, and where it
-- cannot, the solid is its box.
local AssetService = game:GetService("AssetService")

local Editables = require("./Editables")

local Hulls = {}

local solids = {} -- key -> {template, waiting (list of functions)}

local function build(points)
	return Editables.part(function()
		local mesh = AssetService:CreateEditableMesh()
		if mesh == nil then
			return nil
		end
		local ids = table.create(#points)
		for i, point in points do
			ids[i] = mesh:AddVertex(point)
		end
		-- Any triangles do that use every point.
		for i = 2, #ids - 1 do
			mesh:AddTriangle(ids[1], ids[i], ids[i + 1])
		end
		return mesh
	end, { CollisionFidelity = Enum.CollisionFidelity.Hull })
end

-- A part with the solid, whose points are in studs from the middle of its box; or nil, and
-- `ready()` is called when there is one. `key` is the same for the same solid.
function Hulls.get(key, points, ready: () -> ())
	local solid = solids[key]
	if solid == nil then
		solid = { waiting = {} }
		solids[key] = solid
		task.spawn(function()
			local ok, part
			repeat -- (there may be room for it later, and a box stops at a kerb that the solid clears)
				ok, part = pcall(build, points)
			until ok or part ~= Editables.FULL
			local waiting = solid.waiting
			solid.waiting = {}
			if ok and part then
				solid.template = part
				for _, fn in waiting do
					fn()
				end
			end
		end)
	end
	if solid.template then
		return solid.template:Clone()
	end
	table.insert(solid.waiting, ready)
	return nil
end

return Hulls
