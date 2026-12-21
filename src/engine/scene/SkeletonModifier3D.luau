--!nonstrict
-- SkeletonModifier3D and BoneAttachment3D.
-- Ported from scene/3d/skeleton_modifier_3d.cpp and bone_attachment_3d.cpp (Godot 4.5).
--
-- When modifiers run is up to the skeleton they are children of: see Skeleton3D.luau.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Signal = require("../core/Signal")
local Platform = require("../core/Platform")
local ObjectModule = require("./Object")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local SkeletonModule = require("./Skeleton3D")

local Object = ObjectModule.Object
local Node3D = Node3DModule.Node3D
local Skeleton3D = SkeletonModule.Skeleton3D
local Transform3D = Types.Transform3D
local Callable = Signal.Callable
local safeCall = Signal.safeCall

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end

---------------------------------------------------------------------------------------------
-- SkeletonModifier3D
---------------------------------------------------------------------------------------------
local SkeletonModifier3D = Class.native("SkeletonModifier3D", Node3D)

SkeletonModifier3D.BONE_AXIS_PLUS_X = 0
SkeletonModifier3D.BONE_AXIS_MINUS_X = 1
SkeletonModifier3D.BONE_AXIS_PLUS_Y = 2
SkeletonModifier3D.BONE_AXIS_MINUS_Y = 3
SkeletonModifier3D.BONE_AXIS_PLUS_Z = 4
SkeletonModifier3D.BONE_AXIS_MINUS_Z = 5

Class.signal(SkeletonModifier3D, "modification_processed")

SkeletonModifier3D._is_skeleton_modifier3d = true
SkeletonModifier3D._skeleton = false -- the skeleton it was a child of when it last entered the tree

function SkeletonModifier3D.get_skeleton(self)
	local skeleton = self._skeleton
	return if skeleton and not rawget(skeleton, "_freed") then skeleton else nil
end

local function wakeSkeleton(self)
	local skeleton = (self._tree or self._hidden) and SkeletonModifier3D.get_skeleton(self)
	if skeleton then
		skeleton:_make_dirty()
	end
end

Class.prop(SkeletonModifier3D, "active", true, function(self, v)
	if self.active ~= v then
		self.active = v
		if self._active_changed then
			self:_active_changed()
		end
		wakeSkeleton(self)
	end
end)
Class.prop(SkeletonModifier3D, "influence", 1)

function SkeletonModifier3D.is_active(self): boolean
	return self.active
end

function SkeletonModifier3D._process_modifier(self, delta: number)
	if not self.active then
		return
	end
	if self._process_modification_with_delta then
		safeCall(self._process_modification_with_delta, self, delta)
	elseif self._process_modification then
		safeCall(self._process_modification, self)
	end
	Object._emit(self, "modification_processed")
end

function SkeletonModifier3D._enter_native(self)
	Node3D._enter_native(self)
	local old = SkeletonModifier3D.get_skeleton(self)
	local parent = self._parent
	local new = if parent and parent._is_skeleton3d then parent else nil
	self._skeleton = new or false
	if old ~= new and self._skeleton_changed then
		safeCall(self._skeleton_changed, self, old, new)
	end
	if new and self._validate_bone_names then
		safeCall(self._validate_bone_names, self)
	end
end

SkeletonModifier3D._exit_native = wakeSkeleton

local function listChanged(self)
	local parent = self._parent
	if parent and parent._is_skeleton3d then
		parent:_make_modifiers_dirty()
	end
end

function SkeletonModifier3D._parented(self)
	Node3D._parented(self)
	listChanged(self)
end
SkeletonModifier3D._unparented = listChanged
SkeletonModifier3D._moved_in_parent = listChanged

---------------------------------------------------------------------------------------------
-- BoneAttachment3D
---------------------------------------------------------------------------------------------
local BoneAttachment3D = Class.native("BoneAttachment3D", Node3D)

BoneAttachment3D._is_bone_attachment3d = true
BoneAttachment3D._bound = false
BoneAttachment3D._external = false -- the skeleton that `external_skeleton` leads to
BoneAttachment3D._overriding = false
BoneAttachment3D._override_dirty = false
BoneAttachment3D._following = false

local function skeletonAt(self, path: string)
	local node = Node.get_node_or_null(self, path)
	if node and not node._is_skeleton3d then
		fail("Cannot update external skeleton cache: Skeleton3D Nodepath does not point to a Skeleton3D node!")
		return nil
	end
	return node
end

local function findExternal(self)
	self._external = false
	local path = self.external_skeleton
	if path ~= "" then
		self._external = skeletonAt(self, path) or false
		return
	end
	-- An attachment below another one hangs on the same skeleton.
	local parent = self._parent
	if parent and parent._is_bone_attachment3d then
		findExternal(parent)
		local skeleton = if parent.external_skeleton ~= "" then skeletonAt(parent, parent.external_skeleton) else nil
		if skeleton then
			self._external = skeleton
			self.external_skeleton = Node.get_path_to(self, skeleton)
		end
	end
end

local function getSkeleton(self)
	if self.use_external_skeleton then
		if not self._external then
			findExternal(self)
		end
		local skeleton = self._external
		return if skeleton and not rawget(skeleton, "_freed") then skeleton else nil
	end
	local parent = self._parent
	return if parent and parent._is_skeleton3d then parent else nil
end
BoneAttachment3D.get_skeleton = getSkeleton

local function bind(self)
	local skeleton = getSkeleton(self)
	if skeleton and not self._bound then
		if self.bone_idx <= -1 then
			self.bone_idx = Skeleton3D.find_bone(skeleton, self.bone_name)
		end
		if self.bone_idx ~= -1 then
			skeleton:connect("skeleton_updated", Callable.new(self, "on_skeleton_update"))
			self._bound = true
			BoneAttachment3D.on_skeleton_update(self)
		end
	end
end

local function unbind(self)
	if self._bound then
		local skeleton = getSkeleton(self)
		if skeleton then
			skeleton:disconnect("skeleton_updated", Callable.new(self, "on_skeleton_update"))
		end
		self._bound = false
	end
end

-- Poses the bone after the node.
local function poseBone(self)
	if not self._tree then
		return
	end
	if self.override_pose and not self._overriding then
		local skeleton = getSkeleton(self)
		if not skeleton then
			fail("Cannot override pose: Skeleton not found!")
			return
		elseif self.bone_idx < 0 or self.bone_idx >= #skeleton._names then
			fail("Cannot override pose: Bone index is out of range!")
			return
		end
		local pose = if self.use_external_skeleton
			then Transform3D.mul(Transform3D.affine_inverse(Node3D.get_global_transform(skeleton)), Node3D.get_global_transform(self))
			else Node3D.get_transform(self)
		self._overriding = true
		Skeleton3D.set_bone_global_pose(skeleton, self.bone_idx, pose)
		skeleton:_update_dirty()
	end
	self._overriding = false
end
BoneAttachment3D._transform_notified = poseBone

function BoneAttachment3D.on_skeleton_update(self)
	if self._following then
		return
	end
	self._following = true
	local skeleton = if self.bone_idx >= 0 then getSkeleton(self) else nil
	if skeleton then
		if self.override_pose then
			if not self._override_dirty then
				poseBone(self)
				self._override_dirty = true
			end
		elseif not self.use_external_skeleton then
			Node3D.set_transform(self, Skeleton3D.get_bone_global_pose(skeleton, self.bone_idx))
		elseif skeleton._tree then
			Node3D.set_global_transform(self,
				Transform3D.mul(Node3D.get_global_transform(skeleton), Skeleton3D.get_bone_global_pose(skeleton, self.bone_idx)))
		end
	end
	self._following = false
end

function BoneAttachment3D._internal_process(self)
	self._override_dirty = false
end

Class.prop(BoneAttachment3D, "bone_idx", -1, function(self, bone: number)
	if self._tree then
		unbind(self)
	end
	self.bone_idx = bone
	local skeleton = getSkeleton(self)
	if skeleton then
		if bone <= -1 or bone >= #skeleton._names then
			Platform.warn(`Bone index {bone} out of range! Cannot connect BoneAttachment to node!`)
			self.bone_idx = -1
		else
			self.bone_name = skeleton._names[bone + 1]
		end
	end
	if self._tree then
		bind(self)
	else
		BoneAttachment3D.on_skeleton_update(self)
	end
end)

Class.prop(BoneAttachment3D, "bone_name", "", function(self, name: string)
	self.bone_name = name
	local skeleton = getSkeleton(self)
	if skeleton then
		BoneAttachment3D.set_bone_idx(self, Skeleton3D.find_bone(skeleton, name))
	end
end)

Class.prop(BoneAttachment3D, "override_pose", false, function(self, v)
	if self.override_pose == v then
		return
	end
	self.override_pose = v
	Node3D.set_notify_transform(self, v)
	Node.set_process_internal(self, v)
	if not v and self.bone_idx >= 0 then
		local skeleton = getSkeleton(self)
		if skeleton then
			Skeleton3D.reset_bone_pose(skeleton, self.bone_idx)
		end
	end
end)

Class.prop(BoneAttachment3D, "use_external_skeleton", false, function(self, v)
	self.use_external_skeleton = v
	if v then
		unbind(self)
		findExternal(self)
		bind(self)
		poseBone(self)
	end
end)

Class.prop(BoneAttachment3D, "external_skeleton", "", function(self, path: string)
	self.external_skeleton = path
	findExternal(self)
end)

function BoneAttachment3D._enter_native(self)
	Node3D._enter_native(self)
	if self.use_external_skeleton then
		findExternal(self)
	end
	bind(self)
end

BoneAttachment3D._exit_native = unbind

return { SkeletonModifier3D = SkeletonModifier3D, BoneAttachment3D = BoneAttachment3D }
