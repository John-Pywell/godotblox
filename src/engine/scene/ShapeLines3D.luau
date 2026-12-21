--!nonstrict
-- Shape3D.get_debug_mesh (scene/resources/3d/*_shape_3d.cpp, Godot 4.5): a shape as a mesh of
-- lines, which scripts use to see or to measure one (its get_aabb() is the shape's box). The
-- lines are Godot's, in Godot's order, but for the convex hull's, which come in an order of
-- their own. Godot's mesh has the shape's sides as a second surface; this one does not.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Types = require("../core/Types")
local ConvexHull = require("../core/ConvexHull")
local Signal = require("../core/Signal")
local Random = require("../core/Random")
require("./Mesh")
require("./Shapes3D")

local vcreate = vector.create
local f32 = Random.float32
local ZERO = vcreate(0, 0, 0)
local byName = Class.byName

-- Mesh's constants.
local ARRAY_VERTEX, ARRAY_COLOR, ARRAY_MAX = 0, 3, 13
local PRIMITIVE_LINES = 1
local LINE_COLOR = Types.Color.new(0, 0, 0, 0)

-- A circle is drawn a degree at a time.
local DEGREES = 360
-- How far the square that stands for a plane reaches, and how long its normal is drawn.
local PLANE_REACH, PLANE_NORMAL = 10, 3
-- Above this the plane's normal is taken for the x axis, when a direction across it is wanted.
local ALONG_X = 0.99

-- The points of a circle of radius 1: x is the sine of the angle and y the cosine, for 0 to
-- DEGREES + 1.
local circle = table.create(DEGREES + 2)
for i = 0, DEGREES + 1 do
	local angle = f32(math.rad(i))
	circle[i] = vcreate(math.sin(angle), math.cos(angle), 0)
end

-- function(shape, add) by class: add(a, b) draws a line.
local LINES = {}

-- The edges of a box in the order of AABB::get_edge, as the corners (0 or 1 on each axis).
local BOX_EDGES = {
	{ 1, 0, 0, 0, 0, 0 }, { 1, 0, 1, 1, 0, 0 }, { 0, 0, 1, 1, 0, 1 }, { 0, 0, 0, 0, 0, 1 },
	{ 0, 1, 0, 1, 1, 0 }, { 1, 1, 0, 1, 1, 1 }, { 1, 1, 1, 0, 1, 1 }, { 0, 1, 1, 0, 1, 0 },
	{ 0, 0, 1, 0, 1, 1 }, { 0, 0, 0, 0, 1, 0 }, { 1, 0, 0, 1, 1, 0 }, { 1, 0, 1, 1, 1, 1 },
}

function LINES.BoxShape3D(shape, add)
	local size = shape.size
	local low = size / -2
	for _, edge in BOX_EDGES do
		add(low + size * vcreate(edge[1], edge[2], edge[3]), low + size * vcreate(edge[4], edge[5], edge[6]))
	end
end

function LINES.SphereShape3D(shape, add)
	local radius = shape.radius
	for i = 0, DEGREES do
		local a, b = circle[i] * radius, circle[i + 1] * radius
		add(vcreate(a.x, 0, a.y), vcreate(b.x, 0, b.y))
		add(vcreate(0, a.x, a.y), vcreate(0, b.x, b.y))
		add(a, b)
	end
end

-- The two circles at the ends of an upright shape and four lines between them.
local function addRings(i: number, a, b, up, add)
	local from, to = vcreate(a.x, 0, a.y), vcreate(b.x, 0, b.y)
	add(from + up, to + up)
	add(from - up, to - up)
	if i % 90 == 0 then
		add(from + up, from - up)
	end
end

function LINES.CapsuleShape3D(shape, add)
	local radius = shape.radius
	local up = vcreate(0, shape.height * 0.5 - radius, 0)
	for i = 0, DEGREES - 1 do
		local a, b = circle[i] * radius, circle[i + 1] * radius
		addRings(i, a, b, up, add)
		local cap = if i < DEGREES / 2 then up else -up
		add(vcreate(0, a.x, a.y) + cap, vcreate(0, b.x, b.y) + cap)
		add(vcreate(a.y, a.x, 0) + cap, vcreate(b.y, b.x, 0) + cap)
	end
end

function LINES.CylinderShape3D(shape, add)
	local up = vcreate(0, shape.height * 0.5, 0)
	for i = 0, DEGREES - 1 do
		addRings(i, circle[i] * shape.radius, circle[i + 1] * shape.radius, up, add)
	end
end

function LINES.ConvexPolygonShape3D(shape, add)
	local solid = if shape.points.n > 1 then ConvexHull.solid(shape.points) else nil
	for _, edge in if solid then solid.edges else {} do
		add(solid.vertices[edge[1]], solid.vertices[edge[2]])
	end
end

-- Each edge once, however many triangles have it, from the greater corner to the lesser.
function LINES.ConcavePolygonShape3D(shape, add)
	local faces = shape.data
	if faces.n % 3 ~= 0 then
		Signal.reportError("ConcavePolygonShape3D: the faces are not a whole number of triangles", "")
		return
	end
	local seen = {}
	for i = 0, faces.n - 1 do
		local a, b = faces[i], faces[if i % 3 == 2 then i - 2 else i + 1]
		if a.x < b.x or (a.x == b.x and (a.y < b.y or (a.y == b.y and a.z < b.z))) then
			a, b = b, a
		end
		local others = seen[a]
		if others == nil then
			others = {}
			seen[a] = others
		end
		if not others[b] then
			others[b] = true
			add(a, b)
		end
	end
end

function LINES.WorldBoundaryShape3D(shape, add)
	local plane = shape.plane
	local normal = plane.normal
	local across = if math.abs(normal.x) > ALONG_X then vcreate(0, 1, 0) else vcreate(1, 0, 0)
	across = vector.normalize(across - normal * vector.dot(normal, across)) * PLANE_REACH
	local along = vector.normalize(vector.cross(normal, across)) * PLANE_REACH
	local middle = normal * plane.d
	local corners = { middle + across + along, middle + across - along, middle - across - along, middle - across + along }
	for i, corner in corners do
		add(corner, corners[i % 4 + 1])
	end
	add(middle, middle + normal * PLANE_NORMAL)
end

function LINES.SeparationRayShape3D(shape, add)
	add(ZERO, vcreate(0, 0, shape.length))
end

function LINES.HeightMapShape3D(shape, add)
	local width, depth, heights = shape.map_width, shape.map_depth, shape.map_data
	local function point(w: number, d: number)
		return vcreate(w - (width - 1) / 2, heights[d * width + w], d - (depth - 1) / 2)
	end
	for d = 0, depth - 1 do
		for w = 0, width - 1 do
			if w < width - 1 then
				add(point(w, d), point(w + 1, d))
			end
			if d < depth - 1 then
				add(point(w, d), point(w, d + 1))
			end
			if w < width - 1 and d < depth - 1 then
				add(point(w + 1, d), point(w, d + 1))
			end
		end
	end
end

-- The mesh is made once, and again after the shape has changed.
function byName.Shape3D.get_debug_mesh(self)
	if self._debugMesh then
		return self._debugMesh
	end
	local points, count = {}, 0
	for class, draw in LINES do
		if Class.isInstance(self, byName[class]) then
			draw(self, function(a, b)
				points[count], points[count + 1] = a, b
				count += 2
			end)
		end
	end
	local mesh = byName.ArrayMesh.new()
	if count > 0 then
		points.n = count
		local colors = table.create(count, LINE_COLOR)
		local arrays = Array.new()
		arrays:resize(ARRAY_MAX)
		arrays[ARRAY_VERTEX] = Array.wrap(points)
		arrays[ARRAY_COLOR] = Array.from(colors)
		mesh:add_surface_from_arrays(PRIMITIVE_LINES, arrays)
	end
	self._debugMesh = mesh
	return mesh
end

return LINES
