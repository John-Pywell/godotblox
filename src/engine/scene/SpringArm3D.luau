--!nonstrict
-- SpringArm3D: keeps its children as far along its +z axis as nothing is in the way.
-- Ported from scene/3d/physics/spring_arm_3d.cpp (Godot 4.5).

local Class = require("../core/Class")
local Types = require("../core/Types")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local Backend = require("../physics3d/Backend")

local Node3D, Camera3D = Node3DModule.Node3D, Node3DModule.Camera3D
local Transform3D = Types.Transform3D
local globalTransform = Node3D._global
local server = Backend.server

local SpringArm3D = Class.native("SpringArm3D", Node3D)
Class.prop(SpringArm3D, "collision_mask", 1)
Class.prop(SpringArm3D, "shape", nil)
Class.prop(SpringArm3D, "spring_length", 1)
Class.prop(SpringArm3D, "margin", 0.01)
SpringArm3D._current = 0

function SpringArm3D.__init(self)
	self._exclude = {}
end

function SpringArm3D.set_length(self, length: number)
	self.spring_length = length
end

function SpringArm3D.get_length(self): number
	return self.spring_length
end

function SpringArm3D.add_excluded_object(self, rid)
	self._exclude[rid] = true
end

function SpringArm3D.remove_excluded_object(self, rid): boolean
	local held = self._exclude[rid] ~= nil
	self._exclude[rid] = nil
	return held
end

function SpringArm3D.clear_excluded_objects(self)
	self._exclude = {}
end

function SpringArm3D.get_hit_length(self): number
	return self._current
end

function SpringArm3D._enter_native(self)
	Node3D._enter_native(self)
	Node.set_physics_process_internal(self, true)
end

function SpringArm3D._exit_native(self)
	Node.set_physics_process_internal(self, false)
	Node3D._exit_native(self)
end

-- The last Camera3D among the children.
local function cameraOf(self)
	for i = #self._children, 1, -1 do
		local child = self._children[i]
		if Class.isInstance(child, Camera3D) then
			return child
		end
	end
	return nil
end

-- How much of `motion` is free, from 0 to 1 (below 0 where a ray hits within the margin).
local function free(self, t, motion): number
	local space = Physics3D.spaceOf(Node3D.get_world_3d(self))
	local filter = { mask = self.collision_mask, bodies = true, areas = false, exclude = self._exclude }
	local shape, from = self.shape, t
	if shape == nil then
		local camera = cameraOf(self)
		if camera then
			shape = Camera3D.get_pyramid_shape_rid(camera)
			from = Transform3D.new(globalTransform(camera).basis, t.origin)
		end
	end
	if shape then
		return (server.cast_motion(space, shape, from, motion, 0, filter))
	end
	local handle, position = server.intersect_ray(space, t.origin, t.origin + motion, filter, false, true, false)
	if handle then
		return (vector.magnitude(position - t.origin) - self.margin) / self.spring_length
	end
	return 1
end

function SpringArm3D._internal_physics_process(self, _delta)
	local t = globalTransform(self)
	local direction = t.basis.z
	self._current = self.spring_length * free(self, t, direction * self.spring_length)
	local origin = t.origin + direction * self._current
	for i = #self._children, 1, -1 do
		local child = self._children[i]
		if child._is_node3d then
			Node3D.set_global_transform(child, Transform3D.new(globalTransform(child).basis, origin))
		end
	end
end

return { SpringArm3D = SpringArm3D }
