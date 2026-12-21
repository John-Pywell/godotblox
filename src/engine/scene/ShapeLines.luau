--!nonstrict
-- Shape3D.get_debug_mesh: the outlines of a shape as a mesh of lines, with Godot's points in
-- Godot's order (scene/resources/3d/*_shape_3d.cpp). A script asks for it to learn how big a
-- shape is, whatever its kind. Godot adds the filled sides as a second surface; it is left out.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local ConvexHull = require("../core/ConvexHull")
local Shapes3D = require("./Shapes3D")

local vcreate = vector.create
local sin, cos, rad = math.sin, math.cos, math.rad
local PRIMITIVE_LINES = 1
local ZERO = vcreate(0, 0, 0)
-- The setting debug/shapes/collision/shape_color.
local LINE_COLOR = Types.Color.new(0, 0.6, 0.7, 0.42)
-- Half the side of the square drawn of an endless plane, and the length of its normal.
local PLANE_REACH, PLANE_NORMAL = 10, 3

local function circlePoint(degree: number, radius: number): (number, number)
	return sin(rad(degree)) * radius, cos(rad(degree)) * radius
end

-- The corners of the edges of the box from -h to h (AABB.get_edge).
local BOX = {
	{ 1, -1, -1, -1, -1, -1 }, { 1, -1, 1, 1, -1, -1 }, { -1, -1, 1, 1, -1, 1 }, { -1, -1, -1, -1, -1, 1 },
	{ -1, 1, -1, 1, 1, -1 }, { 1, 1, -1, 1, 1, 1 }, { 1, 1, 1, -1, 1, 1 }, { -1, 1, 1, -1, 1, -1 },
	{ -1, -1, -1, -1, 1, -1 }, { 1, -1, -1, 1, 1, -1 }, { 1, -1, 1, 1, 1, 1 }, { -1, -1, 1, -1, 1, 1 },
}

-- class -> function(shape, line): calls `line(a, b)` for each of its lines
local draw = {}

function draw.BoxShape3D(shape, line)
	local h = shape.size / 2
	for _, e in BOX do
		line(vcreate(e[1], e[2], e[3]) * h, vcreate(e[4], e[5], e[6]) * h)
	end
end

function draw.SphereShape3D(shape, line)
	for i = 0, 360 do
		local ax, ay = circlePoint(i, shape.radius)
		local bx, by = circlePoint(i + 1, shape.radius)
		line(vcreate(ax, 0, ay), vcreate(bx, 0, by))
		line(vcreate(0, ax, ay), vcreate(0, bx, by))
		line(vcreate(ax, ay, 0), vcreate(bx, by, 0))
	end
end

function draw.CylinderShape3D(shape, line)
	local d = vcreate(0, shape.height / 2, 0)
	for i = 0, 359 do
		local ax, ay = circlePoint(i, shape.radius)
		local bx, by = circlePoint(i + 1, shape.radius)
		local a, b = vcreate(ax, 0, ay), vcreate(bx, 0, by)
		line(a + d, b + d)
		line(a - d, b - d)
		if i % 90 == 0 then
			line(a + d, a - d)
		end
	end
end

function draw.CapsuleShape3D(shape, line)
	local d = vcreate(0, shape.height / 2 - shape.radius, 0)
	for i = 0, 359 do
		local ax, ay = circlePoint(i, shape.radius)
		local bx, by = circlePoint(i + 1, shape.radius)
		local a, b = vcreate(ax, 0, ay), vcreate(bx, 0, by)
		line(a + d, b + d)
		line(a - d, b - d)
		if i % 90 == 0 then
			line(a + d, a - d)
		end
		-- the half circles of the ends, over and under the middle part
		local side = if i < 180 then d else -d
		line(vcreate(0, ax, ay) + side, vcreate(0, bx, by) + side)
		line(vcreate(ax, ay, 0) + (if i < 90 or i >= 270 then d else -d), vcreate(bx, by, 0) + (if i < 90 or i >= 270 then d else -d))
	end
end

function draw.ConvexPolygonShape3D(shape, line)
	local points = shape.points
	local solid = points and ConvexHull.solid(points)
	for _, edge in solid and solid.edges or {} do
		line(solid.vertices[edge[1]], solid.vertices[edge[2]])
	end
end

function draw.ConcavePolygonShape3D(shape, line)
	local faces = shape:get_faces()
	local drawn = {}
	for i = 0, faces.n - 3, 3 do
		for k = 0, 2 do
			local a, b = faces[i + k], faces[i + (k + 1) % 3]
			local name, back = tostring(a) .. "|" .. tostring(b), tostring(b) .. "|" .. tostring(a)
			if not drawn[name] and not drawn[back] then
				drawn[name] = true
				line(a, b)
			end
		end
	end
end

function draw.WorldBoundaryShape3D(shape, line)
	local normal, middle = shape.plane.normal, shape.plane:get_center()
	local flat = math.abs(normal.x) <= math.abs(normal.y) and math.abs(normal.x) <= math.abs(normal.z)
	local side = vector.normalize(vector.cross(normal, if flat then vcreate(1, 0, 0) else vcreate(0, 1, 0))) * PLANE_REACH
	local other = vector.normalize(vector.cross(normal, side)) * PLANE_REACH
	local corners = { middle + side - other, middle - side - other, middle - side + other, middle + side + other }
	for i = 1, 4 do
		line(corners[i], corners[i % 4 + 1])
	end
	line(middle, middle + normal * PLANE_NORMAL)
end

function draw.SeparationRayShape3D(shape, line)
	line(ZERO, vcreate(0, 0, shape.length))
end

function draw.HeightMapShape3D(shape, line)
	local width, depth, data = shape.map_width, shape.map_depth, shape.map_data
	local function at(x: number, z: number)
		return vcreate(x - (width - 1) / 2, data[z * width + x], z - (depth - 1) / 2)
	end
	for z = 0, depth - 1 do
		for x = 0, width - 1 do
			if x < width - 1 then
				line(at(x, z), at(x + 1, z))
			end
			if z < depth - 1 then
				line(at(x, z), at(x, z + 1))
			end
			if x < width - 1 and z < depth - 1 then
				line(at(x + 1, z), at(x, z + 1))
			end
		end
	end
end

-- Kept until the shape changes.
function Shapes3D.Shape3D.get_debug_mesh(self)
	local mesh = rawget(self, "_debug_mesh")
	if mesh then
		return mesh
	end
	mesh = Class.instantiate(Class.byName.ArrayMesh)
	local points, colors, n = {}, {}, 0
	local maker = draw[self:get_class()]
	if maker then
		maker(self, function(a, b)
			points[n], points[n + 1] = a, b
			colors[n], colors[n + 1] = LINE_COLOR, LINE_COLOR
			n += 2
		end)
	end
	if n > 0 then
		local arrays = Array.new()
		arrays:resize(13)
		points.n, colors.n = n, n
		arrays[0], arrays[3] = Array.wrap(points), Array.wrap(colors)
		mesh:_add_arrays(PRIMITIVE_LINES, arrays, 0)
	end
	self._debug_mesh = mesh
	return mesh
end

return {}
