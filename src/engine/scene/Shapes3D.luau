--!nonstrict
-- The Shape3D resources. They hold their properties and nothing else: what a shape is made of
-- is worked out by the back end that simulates it (physics3d/Backend.luau), which is told when
-- a property changes.
--
-- A shape resource is its own RID.
--
-- get_debug_mesh is in ShapeLines.luau.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")
local Backend = require("../physics3d/Backend")

local Object = ObjectModule.Object
local Resource = ObjectModule.Resource
local server = Backend.server
local vcreate = vector.create
local max, min = math.max, math.min

local FORMAT_R8, FORMAT_RF, FORMAT_RH = 2, 8, 12

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end

local Shape3D = Class.native("Shape3D", Resource)
Class.prop(Shape3D, "custom_solver_bias", 0.0)
Class.prop(Shape3D, "margin", 0.04)

local function changed(self)
	self._debugMesh = nil
	if server.shape_changed then
		server.shape_changed(self)
	end
	Object._emit(self, "changed")
end

function Shape3D.get_rid(self)
	return self
end

-- What can be asked of an RID.
function Shape3D.is_valid(_self): boolean
	return true
end

function Shape3D.get_id(self): number
	return self._id
end

-- What a back end keeps on a shape stays with the original.
function Shape3D._duplicated(copy, _from)
	copy._geometry = nil
	copy._entries = nil
	copy._debugMesh = nil
end

---------------------------------------------------------------------------------------------
-- solids
---------------------------------------------------------------------------------------------
local BoxShape3D = Class.native("BoxShape3D", Shape3D)
Class.prop(BoxShape3D, "size", vcreate(1, 1, 1), function(self, v)
	if v.x < 0 or v.y < 0 or v.z < 0 then
		fail("BoxShape3D size cannot be negative.")
		return
	end
	self.size = v
	changed(self)
end)

local SphereShape3D = Class.native("SphereShape3D", Shape3D)
Class.prop(SphereShape3D, "radius", 0.5, function(self, v)
	if v < 0 then
		fail("SphereShape3D radius cannot be negative.")
		return
	end
	self.radius = v
	changed(self)
end)

local CapsuleShape3D = Class.native("CapsuleShape3D", Shape3D)
Class.prop(CapsuleShape3D, "radius", 0.5, function(self, v)
	if v < 0 then
		fail("CapsuleShape3D radius cannot be negative.")
		return
	end
	self.radius = v
	if v > self.height * 0.5 then
		self.height = v * 2
	end
	changed(self)
end)
Class.prop(CapsuleShape3D, "height", 2.0, function(self, v)
	if v < 0 then
		fail("CapsuleShape3D height cannot be negative.")
		return
	end
	self.height = v
	if self.radius > v * 0.5 then
		self.radius = v * 0.5
	end
	changed(self)
end)
Class.vprop(CapsuleShape3D, "mid_height", function(self)
	return self.height - self.radius * 2
end, function(self, v)
	if v < 0 then
		fail("CapsuleShape3D mid-height cannot be negative.")
		return
	end
	self.height = v + self.radius * 2
	changed(self)
end)

local CylinderShape3D = Class.native("CylinderShape3D", Shape3D)
Class.prop(CylinderShape3D, "radius", 0.5, function(self, v)
	if v < 0 then
		fail("CylinderShape3D radius cannot be negative.")
		return
	end
	self.radius = v
	changed(self)
end)
Class.prop(CylinderShape3D, "height", 2.0, function(self, v)
	if v < 0 then
		fail("CylinderShape3D height cannot be negative.")
		return
	end
	self.height = v
	changed(self)
end)

local ConvexPolygonShape3D = Class.native("ConvexPolygonShape3D", Shape3D)
Class.prop(ConvexPolygonShape3D, "points", nil, function(self, v)
	self.points = v
	changed(self)
end)
function ConvexPolygonShape3D.__init(self)
	self.points = Array.new()
end

---------------------------------------------------------------------------------------------
-- surfaces
---------------------------------------------------------------------------------------------
local ConcavePolygonShape3D = Class.native("ConcavePolygonShape3D", Shape3D)
Class.prop(ConcavePolygonShape3D, "data", nil, function(self, v)
	self.data = v
	changed(self)
end)
Class.prop(ConcavePolygonShape3D, "backface_collision", false, function(self, v)
	self.backface_collision = v and true or false
	changed(self)
end)
function ConcavePolygonShape3D.__init(self)
	self.data = Array.new()
end

function ConcavePolygonShape3D.set_faces(self, faces)
	ConcavePolygonShape3D.set_data(self, faces)
end

function ConcavePolygonShape3D.get_faces(self)
	return self.data
end

function ConcavePolygonShape3D.set_backface_collision_enabled(self, on: boolean)
	ConcavePolygonShape3D.set_backface_collision(self, on)
end

function ConcavePolygonShape3D.is_backface_collision_enabled(self): boolean
	return self.backface_collision
end

local WorldBoundaryShape3D = Class.native("WorldBoundaryShape3D", Shape3D)
Class.prop(WorldBoundaryShape3D, "plane", Types.Plane.new(vcreate(0, 1, 0), 0), function(self, v)
	self.plane = v
	changed(self)
end)

local SeparationRayShape3D = Class.native("SeparationRayShape3D", Shape3D)
Class.prop(SeparationRayShape3D, "length", 1.0, function(self, v)
	self.length = v
	changed(self)
end)
Class.prop(SeparationRayShape3D, "slide_on_slope", false, function(self, v)
	self.slide_on_slope = v and true or false
	changed(self)
end)

---------------------------------------------------------------------------------------------
-- height map
---------------------------------------------------------------------------------------------
local HeightMapShape3D = Class.native("HeightMapShape3D", Shape3D)

-- The heights for another size of map: the numbers stay in their order, and new ones are 0.
local function resize(self, width: number, depth: number)
	local before, after = self.map_data, table.create(width * depth, 0)
	for i = 1, min(before.n, width * depth) do
		after[i] = before[i - 1]
	end
	self.map_data = Array.from(after)
	changed(self)
end

Class.prop(HeightMapShape3D, "map_width", 2, function(self, v)
	if v >= 1 and v ~= self.map_width then
		self.map_width = v
		resize(self, v, self.map_depth)
	end
end)
Class.prop(HeightMapShape3D, "map_depth", 2, function(self, v)
	if v >= 1 and v ~= self.map_depth then
		self.map_depth = v
		resize(self, self.map_width, v)
	end
end)
Class.prop(HeightMapShape3D, "map_data", nil, function(self, v)
	local size = self.map_width * self.map_depth
	if v == nil or v.n ~= size then
		return
	end
	local copy = table.create(size)
	local low, high = v[0], v[0]
	for i = 0, size - 1 do
		copy[i + 1] = v[i]
		low, high = min(low, v[i]), max(high, v[i])
	end
	self.map_data = Array.from(copy)
	self._low, self._high = low, high
	changed(self)
end)
HeightMapShape3D._low, HeightMapShape3D._high = 0, 0

function HeightMapShape3D.__init(self)
	self.map_data = Array.from({ 0, 0, 0, 0 })
end

function HeightMapShape3D.get_min_height(self): number
	return self._low
end

function HeightMapShape3D.get_max_height(self): number
	return self._high
end

function HeightMapShape3D.update_map_data_from_image(self, image, heightMin: number, heightMax: number)
	if image == nil then
		fail("Heightmap update image requires a valid Image reference.")
		return
	end
	local format = image:get_format()
	if format ~= FORMAT_RF and format ~= FORMAT_RH and format ~= FORMAT_R8 then
		fail("Heightmap update image requires Image in format FORMAT_RF (32 bit), FORMAT_RH (16 bit), or FORMAT_R8 (8 bit).")
		return
	end
	local width, depth = image:get_width(), image:get_height()
	if width < 2 or depth < 2 then
		fail("Heightmap update image requires a minimum Image size of 2.")
		return
	end
	if heightMin > heightMax then
		fail("Heightmap update image requires height_max to be greater than height_min.")
		return
	end
	local heights = table.create(width * depth)
	for z = 0, depth - 1 do
		for x = 0, width - 1 do
			table.insert(heights, heightMin + (heightMax - heightMin) * image:get_pixel(x, z).r)
		end
	end
	self.map_width, self.map_depth = width, depth
	HeightMapShape3D.set_map_data(self, Array.from(heights))
end

return {
	Shape3D = Shape3D,
	ConvexPolygonShape3D = ConvexPolygonShape3D,
}
