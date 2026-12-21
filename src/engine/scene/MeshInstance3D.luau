--!nonstrict
--!native
-- MeshInstance3D, MultiMeshInstance3D and what they draw besides meshes: Skin and MultiMesh
-- (scene/3d/mesh_instance_3d.cpp, multimesh_instance_3d.cpp, scene/resources/multimesh.cpp,
-- 3d/skin.cpp).
--
-- The nodes tell the back end what happened to them through `Node3D.world.changed(node, what)`,
-- while they are in the tree, with one of these words:
--   "mesh"         another mesh, or the mesh's surfaces, materials or box changed
--   "materials"    a surface override material of the node was set
--   "blend_shapes" the weight of a blend shape was set
--   "skin"         the node hangs on another skeleton or skin (`get_skin_reference`)
--   "multimesh"    another MultiMesh, or its mesh, count, visible count or box changed
--   "instances"    transforms, colours or custom data of the MultiMesh's instances changed
-- "instances" is said once: the next time is after the back end has read the instances and set
-- `multimesh._read = true`.
--
-- `node:get_base()` is the Mesh or MultiMesh the node shows. It stands for Godot's RID: a node
-- given another one's base with `set_base` shows that without having it as its mesh.
--
-- For a back end that reads a whole MultiMesh there are its lists, indexed from 0 to
-- instance_count - 1, with nil for an instance nothing was set on (Godot's zeroed memory):
-- `_transforms` (Transform3D, or Transform2D in the 2D format), `_colors` and `_customs`.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Types = require("../core/Types")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Singletons = require("./Singletons")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local MeshModule = require("./Mesh")

local Resource = ObjectModule.Resource
local GeometryInstance3D = Node3DModule.GeometryInstance3D
local world = Node3DModule.world
local Mesh = MeshModule.Mesh
local fail, outOfRange = MeshModule.fail, MeshModule.outOfRange
local AABB, Basis, Color, Transform2D, Transform3D = Types.AABB, Types.Basis, Types.Color, Types.Transform2D, Types.Transform3D
local vcreate = vector.create

local ZERO = vcreate(0, 0, 0)

---------------------------------------------------------------------------------------------
-- Skin
---------------------------------------------------------------------------------------------
local Skin = Class.native("Skin", Resource)

-- The binds are three lists indexed from 0.
Skin.__init = function(self)
	self._count = 0
	self._bones, self._names, self._poses = {}, {}, {}
end

function Skin._duplicated(self, from)
	self._bones, self._names, self._poses = table.clone(from._bones), table.clone(from._names), table.clone(from._poses)
end

Class.vprop(Skin, "bind_count", function(self)
	return self._count
end, function(self, count: number)
	if count < 0 then
		fail('Condition "p_size < 0" is true.')
		return
	end
	for i = self._count, count - 1 do
		self._bones[i], self._names[i], self._poses[i] = -1, "", Transform3D.IDENTITY
	end
	for i = count, self._count - 1 do
		self._bones[i], self._names[i], self._poses[i] = nil, nil, nil
	end
	self._count = count
	Resource.emit_changed(self)
end)

local function bindSetter(list: string)
	return function(self, i: number, value)
		if not outOfRange("p_index", i, self._count) then
			self[list][i] = value
			Resource.emit_changed(self)
		end
	end
end

local function bindGetter(list: string, default)
	return function(self, i: number)
		if outOfRange("p_index", i, self._count) then
			return default
		end
		return self[list][i]
	end
end

Skin.set_bind_bone = bindSetter("_bones")
Skin.set_bind_name = bindSetter("_names")
Skin.set_bind_pose = bindSetter("_poses")
Skin.get_bind_bone = bindGetter("_bones", -1)
Skin.get_bind_name = bindGetter("_names", "")
Skin.get_bind_pose = bindGetter("_poses", Transform3D.IDENTITY)

function Skin.add_bind(self, bone: number, pose)
	local i = self._count
	Skin.set_bind_count(self, i + 1)
	Skin.set_bind_bone(self, i, bone)
	Skin.set_bind_pose(self, i, pose)
end

function Skin.add_named_bind(self, name: string, pose)
	local i = self._count
	Skin.set_bind_count(self, i + 1)
	Skin.set_bind_name(self, i, name)
	Skin.set_bind_pose(self, i, pose)
end

function Skin.clear_binds(self)
	self._count = 0
	self._bones, self._names, self._poses = {}, {}, {}
	Resource.emit_changed(self)
end

function Skin._setprop(self, key: string, value): boolean
	local index, what = string.match(key, "^bind/(%d+)/(%a+)$")
	local set = index and Skin["set_bind_" .. what]
	if not set then
		return false
	end
	set(self, tonumber(index), value)
	return true
end

function Skin._getprop(self, key: string)
	local index, what = string.match(key, "^bind/(%d+)/(%a+)$")
	local get = index and Skin["get_bind_" .. what]
	return if get then get(self, tonumber(index)) else nil
end

---------------------------------------------------------------------------------------------
-- MultiMesh
---------------------------------------------------------------------------------------------
local MultiMesh = Class.native("MultiMesh", Resource)

MultiMesh.TRANSFORM_2D = 0
MultiMesh.TRANSFORM_3D = 1
MultiMesh.INTERP_QUALITY_FAST = 0
MultiMesh.INTERP_QUALITY_HIGH = 1

local BAD_INSTANCE = "Instance index out of bounds. Instance index must be less than `instance_count` and greater than or equal to zero."
local ZERO_3D = Transform3D.raw(Basis.raw(ZERO, ZERO, ZERO), ZERO)
local ZERO_2D = Transform2D.new(ZERO, ZERO, ZERO)
local ZERO_COLOR = Color.raw(0, 0, 0, 0)

MultiMesh._read = true

MultiMesh.__init = function(self)
	self._transforms, self._colors, self._customs = {}, {}, {}
	-- the nodes that show it
	self._nodes = setmetatable({}, { __mode = "k" })
end

local function tellNodes(self, what: string)
	local hook = world.changed
	if hook then
		for node in self._nodes do
			if node._tree then
				hook(node, what)
			end
		end
	end
end

local function instancesChanged(self)
	self._box = nil
	if self._read then
		self._read = false
		tellNodes(self, "instances")
	end
end

function MultiMesh._mesh_changed(self, _announced: boolean)
	self._box = nil
	tellNodes(self, "multimesh")
end

function MultiMesh._duplicated(self, from)
	self._transforms, self._colors, self._customs =
		table.clone(from._transforms), table.clone(from._colors), table.clone(from._customs)
	self._nodes = setmetatable({}, { __mode = "k" })
	if self.mesh then
		Mesh._use(self.mesh, self)
	end
end

Class.prop(MultiMesh, "transform_format", 0, function(self, v: number)
	if self.instance_count > 0 then
		fail("Instance count must be 0 to change the transform format.")
		return
	end
	self.transform_format = v
end)
Class.prop(MultiMesh, "use_colors", false, function(self, v: boolean)
	if self.instance_count > 0 then
		fail("Instance count must be 0 to toggle whether colors are used.")
		return
	end
	self.use_colors = v
end)
Class.prop(MultiMesh, "use_custom_data", false, function(self, v: boolean)
	if self.instance_count > 0 then
		fail("Instance count must be 0 to toggle whether custom data is used.")
		return
	end
	self.use_custom_data = v
end)
Class.prop(MultiMesh, "custom_aabb", AABB.new(), function(self, v)
	self.custom_aabb = v
	tellNodes(self, "multimesh")
	Resource.emit_changed(self)
end)
-- Setting the count clears every instance, also when it stays the same.
Class.prop(MultiMesh, "instance_count", 0, function(self, v: number)
	if v < 0 then
		fail('Condition "p_count < 0" is true.')
		return
	end
	self.instance_count = v
	self._transforms, self._colors, self._customs = table.create(v), {}, {}
	self._box = nil
	tellNodes(self, "multimesh")
end)
Class.prop(MultiMesh, "visible_instance_count", -1, function(self, v: number)
	if v < -1 or v > self.instance_count then
		fail(`Condition "p_count {if v < 0 then "< -1" else "> instance_count"}" is true.`)
		return
	end
	if self.visible_instance_count ~= v then
		self.visible_instance_count = v
		tellNodes(self, "multimesh")
	end
end)
Class.prop(MultiMesh, "mesh", nil, function(self, v)
	local old = self.mesh
	if old then
		Mesh._drop(old, self)
	end
	self.mesh = v
	if v then
		v:get_rid() -- a primitive mesh is in use from here on
		Mesh._use(v, self)
	end
	MultiMesh._mesh_changed(self, true)
end)
Class.prop(MultiMesh, "physics_interpolation_quality", 0)

function MultiMesh.is_using_colors(self): boolean
	return self.use_colors
end

function MultiMesh.is_using_custom_data(self): boolean
	return self.use_custom_data
end

-- The instance is there and the MultiMesh has room for what is asked. `message` is for `ok`
-- being false.
local function allowed(self, i: number, ok: boolean, message: string): boolean
	if type(i) ~= "number" or i < 0 or i >= self.instance_count then
		Signal.reportError(BAD_INSTANCE, debug.traceback("", 3))
		return false
	end
	if not ok then
		Signal.reportError(message, debug.traceback("", 3))
	end
	return ok
end

function MultiMesh.set_instance_transform(self, i: number, transform)
	if allowed(self, i, self.transform_format == 1, "Can't set Transform3D on a Multimesh configured to use Transform2D. Ensure that you have set the `transform_format` to `TRANSFORM_3D`.") then
		self._transforms[i] = transform
		instancesChanged(self)
	end
end

function MultiMesh.get_instance_transform(self, i: number)
	if allowed(self, i, self.transform_format == 1, "Can't get Transform3D on a Multimesh configured to use Transform2D. Ensure that you have set the `transform_format` to `TRANSFORM_3D`.") then
		return self._transforms[i] or ZERO_3D
	end
	return Transform3D.IDENTITY
end

function MultiMesh.set_instance_transform_2d(self, i: number, transform)
	if allowed(self, i, self.transform_format == 0, "Can't set Transform2D on a Multimesh configured to use Transform3D. Ensure that you have set the `transform_format` to `TRANSFORM_2D`.") then
		self._transforms[i] = transform
		instancesChanged(self)
		Resource.emit_changed(self)
	end
end

function MultiMesh.get_instance_transform_2d(self, i: number)
	if allowed(self, i, self.transform_format == 0, "Can't get Transform2D on a Multimesh configured to use Transform3D. Ensure that you have set the `transform_format` to `TRANSFORM_2D`.") then
		return self._transforms[i] or ZERO_2D
	end
	return Transform2D.IDENTITY
end

function MultiMesh.set_instance_color(self, i: number, color)
	if allowed(self, i, self.use_colors, "Can't set instance color on a Multimesh that isn't using colors. Ensure that you have `use_colors` property of this Multimesh set to `true`.") then
		self._colors[i] = color
		instancesChanged(self)
	end
end

function MultiMesh.get_instance_color(self, i: number)
	if allowed(self, i, self.use_colors, "Can't get instance color on a Multimesh that isn't using colors. Ensure that you have `use_colors` property of this Multimesh set to `true`.") then
		return self._colors[i] or ZERO_COLOR
	end
	return Color.new()
end

function MultiMesh.set_instance_custom_data(self, i: number, data)
	if allowed(self, i, self.use_custom_data, "Can't get instance custom data on a Multimesh that isn't using custom data. Ensure that you have `use_custom_data` property of this Multimesh set to `true`.") then
		self._customs[i] = data
		instancesChanged(self)
	end
end

function MultiMesh.get_instance_custom_data(self, i: number)
	if allowed(self, i, self.use_custom_data, "Can't get instance custom data on a Multimesh that isn't using custom data. Ensure that you have `use_custom_data` property of this Multimesh set to `true`.") then
		return self._customs[i] or ZERO_COLOR
	end
	return Color.new()
end

function MultiMesh.reset_instance_physics_interpolation(self, i: number)
	allowed(self, i, true, "")
end

local function strideOf(self): number
	return (if self.transform_format == 0 then 8 else 12) + (if self.use_colors then 4 else 0) + (if self.use_custom_data then 4 else 0)
end

-- What the RIDs of MultiMeshes stand for, once a script asked for them.
local multimeshes = setmetatable({}, { __mode = "v" })

function MultiMesh.get_rid(self): number
	multimeshes[self._id] = self
	return self._id
end

function Singletons.RenderingServer.multimesh_set_buffer(rid: number, buffer)
	local multimesh = multimeshes[rid]
	if multimesh == nil then
		fail("RenderingServer.multimesh_set_buffer: the RID is not a MultiMesh's")
		return
	end
	multimesh:set_buffer(buffer)
end

function Singletons.RenderingServer.multimesh_get_buffer(rid: number)
	local multimesh = multimeshes[rid]
	if multimesh == nil then
		fail("RenderingServer.multimesh_get_buffer: the RID is not a MultiMesh's")
		return Array.new()
	end
	return multimesh:get_buffer()
end

-- All instances as one array of numbers: the three rows of the transform (two in the 2D
-- format, with a 0 where the z axis would be), the colour, the custom data.
Class.vprop(MultiMesh, "buffer", function(self)
	local count, stride = self.instance_count, strideOf(self)
	local flat = self.transform_format == 0
	local transforms, colors, customs = self._transforms, self._colors, self._customs
	local out = table.create(count * stride, 0)
	if count > 0 then
		out[0] = 0
	end
	for i = 0, count - 1 do
		local at = i * stride
		local t = transforms[i]
		if flat then
			if t then
				local x, y, origin = t.x, t.y, t.origin
				out[at], out[at + 1], out[at + 3] = x.x, y.x, origin.x
				out[at + 4], out[at + 5], out[at + 7] = x.y, y.y, origin.y
			end
			at += 8
		else
			if t then
				local basis, origin = t.basis, t.origin
				local x, y, z = basis.x, basis.y, basis.z
				out[at], out[at + 1], out[at + 2], out[at + 3] = x.x, y.x, z.x, origin.x
				out[at + 4], out[at + 5], out[at + 6], out[at + 7] = x.y, y.y, z.y, origin.y
				out[at + 8], out[at + 9], out[at + 10], out[at + 11] = x.z, y.z, z.z, origin.z
			end
			at += 12
		end
		if self.use_colors then
			local c = colors[i]
			if c then
				out[at], out[at + 1], out[at + 2], out[at + 3] = c.r, c.g, c.b, c.a
			end
			at += 4
		end
		if self.use_custom_data then
			local c = customs[i]
			if c then
				out[at], out[at + 1], out[at + 2], out[at + 3] = c.r, c.g, c.b, c.a
			end
		end
	end
	out.n = count * stride
	return Array.wrap(out)
end, function(self, buffer)
	local count, stride = self.instance_count, strideOf(self)
	if count == 0 then
		return
	end
	if buffer.n ~= count * stride then
		fail("Cannot set a buffer on a Multimesh that is a different size from the Multimesh's existing buffer.")
		return
	end
	local flat = self.transform_format == 0
	local transforms, colors, customs = self._transforms, self._colors, self._customs
	for i = 0, count - 1 do
		local at = i * stride
		if flat then
			transforms[i] = Transform2D.new(
				vcreate(buffer[at], buffer[at + 4], 0),
				vcreate(buffer[at + 1], buffer[at + 5], 0),
				vcreate(buffer[at + 3], buffer[at + 7], 0)
			)
			at += 8
		else
			transforms[i] = Transform3D.raw(
				Basis.raw(
					vcreate(buffer[at], buffer[at + 4], buffer[at + 8]),
					vcreate(buffer[at + 1], buffer[at + 5], buffer[at + 9]),
					vcreate(buffer[at + 2], buffer[at + 6], buffer[at + 10])
				),
				vcreate(buffer[at + 3], buffer[at + 7], buffer[at + 11])
			)
			at += 12
		end
		if self.use_colors then
			colors[i] = Color.raw(buffer[at], buffer[at + 1], buffer[at + 2], buffer[at + 3])
			at += 4
		end
		if self.use_custom_data then
			customs[i] = Color.raw(buffer[at], buffer[at + 1], buffer[at + 2], buffer[at + 3])
		end
	end
	instancesChanged(self)
end)

function MultiMesh.set_buffer_interpolated(self, current, _previous)
	MultiMesh.set_buffer(self, current)
end

-- The box round the mesh at every instance, the invisible ones included.
function MultiMesh.get_aabb(self)
	local custom = self.custom_aabb
	if custom.position ~= ZERO or custom.size ~= ZERO then
		return custom
	end
	local box = rawget(self, "_box")
	if box == nil then
		local mesh = self.mesh
		if mesh and self.instance_count > 0 then
			local own = mesh:get_aabb()
			local transforms = self._transforms
			local flat = self.transform_format == 0
			for i = 0, self.instance_count - 1 do
				local t = transforms[i] or (if flat then ZERO_2D else ZERO_3D)
				if flat then
					t = Transform3D.raw(Basis.raw(t.x, t.y, vcreate(0, 0, 1)), t.origin)
				end
				local placed = Transform3D.xform_aabb(t, own)
				box = if box then AABB.merge(box, placed) else placed
			end
		end
		box = box or AABB.new()
		self._box = box
	end
	return box
end

-- The lists of Godot 3, kept as properties.
local function listGetter(format: number?, enabled: string?, give)
	return function(self)
		local out = Array.new()
		if (format == nil or self.transform_format == format) and (enabled == nil or self[enabled]) then
			for i = 0, self.instance_count - 1 do
				give(self, i, out)
			end
		end
		return out
	end
end

-- `per` entries of the list belong to one instance.
local function listSetter(format: number?, per: number, take)
	return function(self, list)
		if (format ~= nil and self.transform_format ~= format) or (format == nil and list.n == 0) then
			return
		end
		if list.n // per ~= self.instance_count then
			fail(`Condition "{if per == 1 then "len" else `(len / {per})`} != instance_count" is true.`)
			return
		end
		for i = 0, self.instance_count - 1 do
			take(self, i, list)
		end
	end
end

Class.vprop(MultiMesh, "transform_array", listGetter(1, nil, function(self, i, out)
	local t = MultiMesh.get_instance_transform(self, i)
	local x, y, z = t.basis.x, t.basis.y, t.basis.z
	Array.append(out, vcreate(x.x, y.x, z.x))
	Array.append(out, vcreate(x.y, y.y, z.y))
	Array.append(out, vcreate(x.z, y.z, z.z))
	Array.append(out, t.origin)
end), listSetter(1, 4, function(self, i, list)
	local a, b, c = list[i * 4], list[i * 4 + 1], list[i * 4 + 2]
	local basis = Basis.raw(vcreate(a.x, b.x, c.x), vcreate(a.y, b.y, c.y), vcreate(a.z, b.z, c.z))
	MultiMesh.set_instance_transform(self, i, Transform3D.raw(basis, list[i * 4 + 3]))
end))
Class.vprop(MultiMesh, "transform_2d_array", listGetter(0, nil, function(self, i, out)
	local t = MultiMesh.get_instance_transform_2d(self, i)
	Array.append(out, t.x)
	Array.append(out, t.y)
	Array.append(out, t.origin)
end), listSetter(0, 3, function(self, i, list)
	MultiMesh.set_instance_transform_2d(self, i, Transform2D.new(list[i * 3], list[i * 3 + 1], list[i * 3 + 2]))
end))
Class.vprop(MultiMesh, "color_array", listGetter(nil, "use_colors", function(self, i, out)
	Array.append(out, MultiMesh.get_instance_color(self, i))
end), listSetter(nil, 1, function(self, i, list)
	MultiMesh.set_instance_color(self, i, list[i])
end))
Class.vprop(MultiMesh, "custom_data_array", listGetter(nil, "use_custom_data", function(self, i, out)
	Array.append(out, MultiMesh.get_instance_custom_data(self, i))
end), listSetter(nil, 1, function(self, i, list)
	MultiMesh.set_instance_custom_data(self, i, list[i])
end))

---------------------------------------------------------------------------------------------
-- MeshInstance3D
---------------------------------------------------------------------------------------------
local MeshInstance3D = Class.native("MeshInstance3D", GeometryInstance3D)

-- `_overrides` holds the override materials by surface, from 0; `_surfaces` counts the
-- surfaces that may have one. `_weights` holds the blend shape weights, from 0.
MeshInstance3D._surfaces = 0

local function tell(self, what: string)
	local hook = world.changed
	if hook and self._tree then
		hook(self, what)
	end
end

function MeshInstance3D._mesh_changed(self, announced: boolean)
	local mesh = self.mesh
	if announced and mesh then
		local count = mesh:get_surface_count()
		local overrides = rawget(self, "_overrides")
		if overrides then
			for i in overrides do
				if i >= count then
					overrides[i] = nil
				end
			end
		end
		self._surfaces = count
		local shapes = mesh:get_blend_shape_count()
		local weights = rawget(self, "_weights")
		if shapes > 0 or weights then
			local new = {}
			for i = 0, shapes - 1 do
				new[i] = weights and weights[i] or 0
			end
			self._weights = new
		end
	end
	tell(self, "mesh")
end

-- Hear of the changes of the mesh `v` too, or no longer of `old`.
local function follow(self, old, v)
	if old and old ~= v then
		Mesh._drop(old, self)
	end
	if v then
		v:get_rid() -- a primitive mesh is in use from here on
		Mesh._use(v, self)
	end
end

Class.prop(MeshInstance3D, "mesh", nil, function(self, v)
	local old = self.mesh
	if old == v then
		return
	end
	follow(self, rawget(self, "_base"), nil)
	follow(self, old, v)
	self.mesh = v
	self._base = nil
	if v then
		MeshInstance3D._mesh_changed(self, true)
	else
		-- (the override materials stay)
		self._weights = nil
		tell(self, "mesh")
	end
end)

function MeshInstance3D.get_base(self)
	return rawget(self, "_base") or self.mesh
end

function MeshInstance3D.set_base(self, base)
	local old = rawget(self, "_base")
	follow(self, if old ~= self.mesh then old else nil, base)
	self._base = base
	tell(self, "mesh")
end

function MeshInstance3D.get_surface_override_material_count(self): number
	return self._surfaces
end

function MeshInstance3D.set_surface_override_material(self, surface: number, material)
	if outOfRange("p_surface", surface, self._surfaces) then
		return
	end
	local overrides = rawget(self, "_overrides")
	if overrides == nil then
		overrides = {}
		self._overrides = overrides
	end
	overrides[surface] = material
	tell(self, "materials")
end

function MeshInstance3D.get_surface_override_material(self, surface: number)
	if outOfRange("p_surface", surface, self._surfaces) then
		return nil
	end
	local overrides = rawget(self, "_overrides")
	return overrides and overrides[surface]
end

-- The material a surface is drawn with (`material_overlay` comes on top of it).
function MeshInstance3D.get_active_material(self, surface: number)
	if self.material_override then
		return self.material_override
	end
	local mesh = self.mesh
	if mesh == nil or mesh:get_surface_count() == 0 then
		return nil
	end
	return MeshInstance3D.get_surface_override_material(self, surface) or mesh:surface_get_material(surface)
end

function MeshInstance3D.get_aabb(self)
	local mesh = self.mesh
	return if mesh then mesh:get_aabb() else AABB.new()
end

function MeshInstance3D.get_blend_shape_count(self): number
	return if self.mesh then self.mesh:get_blend_shape_count() else 0
end

function MeshInstance3D.find_blend_shape_by_name(self, name: string): number
	for i = 0, MeshInstance3D.get_blend_shape_count(self) - 1 do
		if self.mesh:get_blend_shape_name(i) == name then
			return i
		end
	end
	return -1
end

local function hasWeight(self, shape: number): boolean
	if self.mesh == nil then
		fail('Condition "mesh.is_null()" is true.')
		return false
	end
	local weights = rawget(self, "_weights")
	return not outOfRange("p_blend_shape", shape, if weights then self.mesh:get_blend_shape_count() else 0)
end

function MeshInstance3D.get_blend_shape_value(self, shape: number): number
	return if hasWeight(self, shape) then self._weights[shape] or 0 else 0
end

function MeshInstance3D.set_blend_shape_value(self, shape: number, value: number)
	if hasWeight(self, shape) then
		self._weights[shape] = value
		tell(self, "blend_shapes")
	end
end

function MeshInstance3D._setprop(self, key: string, value): boolean
	local surface = string.match(key, "^surface_material_override/(%d+)$")
	if surface then
		surface = tonumber(surface)
		if surface >= self._surfaces then
			return true -- there is no such property; nothing is stored
		end
		MeshInstance3D.set_surface_override_material(self, surface, value)
		return true
	end
	local shape = string.match(key, "^blend_shapes/(.+)$")
	if shape then
		local i = MeshInstance3D.find_blend_shape_by_name(self, shape)
		if i >= 0 then
			MeshInstance3D.set_blend_shape_value(self, i, value)
		end
		return true
	end
	return false
end

function MeshInstance3D._getprop(self, key: string)
	local surface = tonumber(string.match(key, "^surface_material_override/(%d+)$"))
	if surface then
		return if surface < self._surfaces then MeshInstance3D.get_surface_override_material(self, surface) else nil
	end
	local shape = string.match(key, "^blend_shapes/(.+)$")
	local i = if shape then MeshInstance3D.find_blend_shape_by_name(self, shape) else -1
	return if i >= 0 then MeshInstance3D.get_blend_shape_value(self, i) else nil
end

function MeshInstance3D._duplicated(self, from)
	GeometryInstance3D._duplicated(self, from)
	for _, name in { "_overrides", "_weights" } do
		local list = rawget(from, name)
		if list then
			self[name] = table.clone(list)
		end
	end
end

-- Skins ------------------------------------------------------------------------------------

local function resolveSkeleton(self)
	local reference = nil
	if self.skeleton ~= "" then
		local skeleton = Node.get_node_or_null(self, self.skeleton)
		if skeleton and skeleton._is_skeleton3d then
			local skin = rawget(self, "_skin")
			if skin == nil then
				-- one made for this node: every bone where it is at rest
				skin = skeleton:create_skin_from_rest_transforms()
				self._skin = skin
			end
			reference = skeleton:register_skin(skin)
		end
	end
	self._skin_reference = reference
end

Class.prop(MeshInstance3D, "skin", nil, function(self, v)
	self.skin = v
	self._skin = v
	if self._tree then
		resolveSkeleton(self)
		tell(self, "skin")
	end
end)
Class.prop(MeshInstance3D, "skeleton", "..", function(self, v)
	self.skeleton = v
	if self._tree then
		resolveSkeleton(self)
		tell(self, "skin")
	end
end)

function MeshInstance3D.set_skeleton_path(self, path)
	MeshInstance3D.set_skeleton(self, path)
end

function MeshInstance3D.get_skeleton_path(self)
	return self.skeleton
end

-- The skin on its skeleton, or nil while the node has none.
function MeshInstance3D.get_skin_reference(self)
	return rawget(self, "_skin_reference")
end

function MeshInstance3D._enter_native(self)
	resolveSkeleton(self)
	GeometryInstance3D._enter_native(self)
end

-- Collision --------------------------------------------------------------------------------

local function addBody(self, shape)
	local Body, Holder = Class.byName.StaticBody3D, Class.byName.CollisionShape3D
	if shape == nil or Body == nil or Holder == nil then
		fail('Parameter "static_body" is null.')
		return
	end
	local body, holder = Class.instantiate(Body), Class.instantiate(Holder)
	Variant.setp(holder, "shape", shape)
	body:add_child(holder, true)
	body:set_name(self.name .. "_col")
	Node.add_child(self, body, true)
	local owner = Node.get_owner(self)
	if owner then
		body:set_owner(owner)
		holder:set_owner(owner)
	end
end

function MeshInstance3D.create_trimesh_collision(self)
	addBody(self, self.mesh and self.mesh:create_trimesh_shape())
end

function MeshInstance3D.create_convex_collision(self, clean: boolean?, simplify: boolean?)
	addBody(self, self.mesh and self.mesh:create_convex_shape(clean ~= false, simplify == true))
end

---------------------------------------------------------------------------------------------
-- MultiMeshInstance3D
---------------------------------------------------------------------------------------------
local MultiMeshInstance3D = Class.native("MultiMeshInstance3D", GeometryInstance3D)

Class.prop(MultiMeshInstance3D, "multimesh", nil, function(self, v)
	local old = rawget(self, "_base") or self.multimesh
	if old then
		old._nodes[self] = nil
	end
	self.multimesh = v
	self._base = nil
	if v then
		v._nodes[self] = true
	end
	tell(self, "multimesh")
end)

function MultiMeshInstance3D.get_base(self)
	return rawget(self, "_base") or self.multimesh
end

function MultiMeshInstance3D.set_base(self, base)
	local old = MultiMeshInstance3D.get_base(self)
	if old then
		old._nodes[self] = nil
	end
	self._base = base
	if base then
		base._nodes[self] = true
	end
	tell(self, "multimesh")
end

function MultiMeshInstance3D.get_aabb(self)
	local multimesh = self.multimesh
	return if multimesh then multimesh:get_aabb() else AABB.new()
end

return {
	Skin = Skin,
	MultiMesh = MultiMesh,
	MeshInstance3D = MeshInstance3D,
	MultiMeshInstance3D = MultiMeshInstance3D,
}
