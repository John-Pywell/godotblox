--!nonstrict
--!native
-- The shapes of a body as the simple solids that a simulation outside is given (Delegated.luau).
--
-- A piece is a table in the space of the body, whose own transform has no scale:
--   {kind = "box", t, size}
--   {kind = "ball", t, radius}
--   {kind = "cylinder", t, radius, height}       along y
--   {kind = "hull", t, points, lo, hi, key}      a convex solid: its corners (list), its box, and
--                                                what is the same for hulls that are the same
--   {kind = "triangle", a, b, c, normal}         a side of a mesh, seen from where `normal`
--                                                points; it has no thickness
-- `t` is a Transform3D without scale. A scale is worked into the sizes, a skewed one only nearly.

local Types = require("../core/Types")
local Shapes = require("./Shapes")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local newTransform, xform = Transform3D.raw, Transform3D.xform
local vcreate = vector.create
local cross, dot, magnitude = vector.cross, vector.dot, vector.magnitude
local max = math.max

-- How far a plane without end reaches in a simulation, and how thick it is there (metres).
local PLANE_REACH, PLANE_DEPTH = 400, 4

local Pieces = {}

local UP, SIDE = vcreate(0, 1, 0), vcreate(1, 0, 0)

-- A transform without its scale, and the scale.
local function parted(t)
	local b = t.basis
	local scale = vcreate(magnitude(b.x), magnitude(b.y), magnitude(b.z))
	return newTransform(Basis.orthonormalized(b), t.origin), scale
end

local make = {}

make[Shapes.BOX] = function(shape, t, out)
	local frame, scale = parted(t)
	table.insert(out, { kind = "box", t = frame, size = shape.half * 2 * scale })
end

make[Shapes.SPHERE] = function(shape, t, out)
	local frame, scale = parted(t)
	table.insert(out, { kind = "ball", t = frame, radius = shape.radius * max(scale.x, scale.y, scale.z) })
end

make[Shapes.CYLINDER] = function(shape, t, out)
	local frame, scale = parted(t)
	table.insert(out, { kind = "cylinder", t = frame, radius = shape.radius * max(scale.x, scale.z), height = shape.height * scale.y })
end

make[Shapes.CAPSULE] = function(shape, t, out)
	local frame, scale = parted(t)
	local radius, middle = shape.radius * max(scale.x, scale.z), shape.middle * scale.y
	if middle > 0 then
		table.insert(out, { kind = "cylinder", t = frame, radius = radius, height = middle * 2 })
		for _, side in { middle, -middle } do
			table.insert(out, { kind = "ball", t = newTransform(frame.basis, frame.origin + frame.basis.y * side), radius = radius })
		end
	else
		table.insert(out, { kind = "ball", t = frame, radius = radius })
	end
end

make[Shapes.CONVEX] = function(shape, t, out)
	if #shape.vertices < 4 then
		return
	end
	local frame, scale = parted(t)
	local points = table.create(#shape.vertices)
	for i, v in shape.vertices do
		points[i] = v * scale
	end
	-- (A solid is made anew when its shape changes, so it stands for its points.)
	local hulls = shape.hulls
	if hulls == nil then
		hulls = {}
		shape.hulls = hulls
	end
	local name = string.format("%.4f %.4f %.4f", scale.x, scale.y, scale.z)
	hulls[name] = hulls[name] or {}
	table.insert(out, { kind = "hull", t = frame, points = points, lo = shape.lo * scale, hi = shape.hi * scale, key = hulls[name] })
end

make[Shapes.WORLD_BOUNDARY] = function(shape, t, out)
	local normal = vector.normalize(Basis.xform(t.basis, shape.normal))
	local at = xform(t, shape.normal * shape.d)
	local across = vector.normalize(cross(normal, if math.abs(normal.x) < 0.9 then SIDE else UP))
	table.insert(out, {
		kind = "box", t = newTransform(Basis.raw(across, normal, cross(across, normal)), at - normal * (PLANE_DEPTH / 2)),
		size = vcreate(PLANE_REACH, PLANE_DEPTH, PLANE_REACH),
	})
end

-- The pieces of a shape that is no mesh, whose transform in the body's space is t.
function Pieces.of(shape, t, out)
	local maker = make[shape.kind]
	if maker then
		maker(shape, t, out)
	end
end

-- The pieces of one of a mesh's groups of triangles (Shapes.luau).
function Pieces.group(shape, group: number, t, out)
	local mirrored = Basis.determinant(t.basis) < 0
	shape:triangles(group, function(a, b, c)
		a, b, c = xform(t, a), xform(t, b), xform(t, c)
		local normal = cross(a - c, a - b)
		local length = magnitude(normal)
		if length > 0 then
			table.insert(out, { kind = "triangle", a = a, b = b, c = c, normal = normal / (if mirrored then -length else length) })
		end
	end)
end

return Pieces
