--!nonstrict
--!native
-- Skeleton3D and SkinReference.
-- Ported from scene/3d/skeleton_3d.cpp (Godot 4.5). What changes a pose or follows a bone is in
-- SkeletonModifier3D.luau.
--
-- Bones are parallel 1-based lists; a transform is four vectors (three columns and an origin),
-- so that posing and composing a skeleton makes no garbage:
--   _pp _pr _pw _ps                 the pose: position, rotation (a vector and w), scale
--   _lx _ly _lz, _lstale            the pose's basis, and whether it is older than the last three
--   _gcx _gcy _gcz _gco, _gstale    the global pose, and whether it is stale (by place in `_order`)
--   _order _place _span             bones with every parent right before its descendants; a
--                                   bone's place in that order, and how many places its branch
--                                   takes
--   _up                             the parent, 0 for a bone without one
--
-- Every change of a pose asks for an update, which runs the next time that nodes are about to
-- be processed or have just been (Signal.deferToGroup): before the calls deferred in the same
-- scripts. In it the modifiers change the pose, `skeleton_updated` is emitted, and
-- `Node3D.world.changed(skeleton, "pose")` tells a back end to read the global poses. They are
-- what is to be drawn only until that call returns: then the pose goes back to what it was
-- before the modifiers. A SkinReference has the bone of each bind of its skin in `_bones`
-- (1-based both ways); the transform of a bind is that bone's global pose * the bind's pose.
--
-- Godot gives each skeleton in the tree a PhysicalBoneSimulator3D of its own, as an internal
-- child. Here a skeleton has one in `_simulator`, outside of its children, once it has a
-- PhysicalBone3D for a child; what has to do with it is in PhysicalBone3D.luau.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local MeshInstanceModule = require("./MeshInstance3D")

local Object = ObjectModule.Object
local RefCounted = ObjectModule.RefCounted
local Node3D = Node3DModule.Node3D
local Skin = MeshInstanceModule.Skin
local world = Node3DModule.world

local V3 = Types.V3
local Basis = Types.Basis
local Transform3D = Types.Transform3D
local Quaternion = Types.Quaternion
local Callable = Signal.Callable
local vcreate = vector.create
local newBasis, newXform = Basis.raw, Transform3D.raw

local ZERO, ONE = V3.ZERO, V3.ONE
local RIGHT, UP, BACK = V3.RIGHT, V3.UP, V3.BACK
local IDENTITY = Transform3D.IDENTITY
local NO_TURN = Quaternion.IDENTITY
local CMP_EPSILON = 0.00001

-- What a pending update is for.
local FLAG_MODIFIER, FLAG_POSE = 2, 4

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end

---------------------------------------------------------------------------------------------
-- SkinReference
---------------------------------------------------------------------------------------------
local SkinReference = Class.native("SkinReference", RefCounted)

SkinReference._version = 0 -- the version of the skeleton that `_bones` was made for
SkinReference._bones = false

function SkinReference.get_skeleton(self)
	return self
end

function SkinReference.get_skin(self)
	return self._skin
end

function SkinReference._skin_changed(self)
	self._version = 0
	local skeleton = self._skeleton_node
	if not rawget(skeleton, "_freed") then
		skeleton:_make_dirty()
	end
end

---------------------------------------------------------------------------------------------
-- Skeleton3D
---------------------------------------------------------------------------------------------
local Skeleton3D = Class.native("Skeleton3D", Node3D)

Skeleton3D.NOTIFICATION_UPDATE_SKELETON = 50
Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_PHYSICS = 0
Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE = 1
Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL = 2

Class.signal(Skeleton3D, "rest_updated")
Class.signal(Skeleton3D, "pose_updated")
Class.signal(Skeleton3D, "skeleton_updated")
Class.signal(Skeleton3D, "bone_enabled_changed")
Class.signal(Skeleton3D, "bone_list_changed")
Class.signal(Skeleton3D, "show_rest_only_changed")

Skeleton3D._is_skeleton3d = true
Skeleton3D._dirty = false -- a pose has changed since the global poses were brought up to date
Skeleton3D._rest_dirty = false
Skeleton3D._order_dirty = false
Skeleton3D._pending = 0 -- FLAG_*, 0 while no update is asked for
Skeleton3D._updating = false
Skeleton3D._delta = 0
Skeleton3D._version = 1
Skeleton3D._modifiers_dirty = false
Skeleton3D._over = false -- global pose overrides by bone, once there are any
Skeleton3D._bone_meta = false -- metadata by bone, once there is any: { keys, values }
Skeleton3D._saved = false -- whether `_backup` holds the pose from before the running update
Skeleton3D._backup = false -- lists like POSE_LISTS, kept from update to update
Skeleton3D._updater = false -- the callable of the deferred update
Skeleton3D._joined = false

-- What an update puts back.
local POSE_LISTS = { "_pp", "_pr", "_pw", "_ps", "_lx", "_ly", "_lz", "_lstale", "_gcx", "_gcy", "_gcz", "_gco", "_gstale" }
-- All lists with an entry for each bone.
local LISTS = { "_names", "_up", "_enabled", "_rest", "_grest", "_order", "_place", "_span", table.unpack(POSE_LISTS) }

local function clear(self)
	for _, name in LISTS do
		self[name] = {}
	end
	self._index = {}
	self._children_of = {}
	self._roots = {}
end

Skeleton3D.__init = function(self)
	clear(self)
	self._modifiers = {}
	self._bindings = setmetatable({}, { __mode = "k" })
end

local function badBone(self, bone): boolean
	if type(bone) == "number" and bone >= 0 and bone < #self._names then
		return false
	end
	Signal.reportError(`Index p_bone = {bone} is out of bounds (bone_size = {#self._names}).`, debug.traceback("", 3))
	return true
end

-- Global poses -----------------------------------------------------------------------------

local function updateOrder(self)
	if not self._order_dirty then
		return
	end
	local parent = self._up
	local count = #parent
	local roots, childrenOf = {}, table.create(count)
	for b = 1, count do
		childrenOf[b] = {}
	end
	for b = 1, count do
		local p = parent[b]
		if p > count then
			fail(`Bone {b - 1} has invalid parent: {p - 1}`)
			p = 0
			parent[b] = 0
		end
		table.insert(if p == 0 then roots else childrenOf[p], b)
	end
	self._roots, self._children_of = roots, childrenOf
	self._joined = false

	local order, place, span = {}, table.create(count, 1), table.create(count, 0)
	local function walk(b: number)
		local at = #order + 1
		order[at] = b
		place[b] = at
		for _, child in childrenOf[b] do
			walk(child)
		end
		span[b] = #order + 1 - at
	end
	for _, b in roots do
		walk(b)
	end
	self._order, self._place, self._span = order, place, span
	self._gstale = table.create(count, true)
	self._order_dirty = false
	Object._emit(self, "bone_list_changed")
end

local function branchStale(self, b: number)
	if self._order_dirty then
		return
	end
	local stale = self._gstale
	local at = self._place[b]
	if not stale[at] then
		for i = at, at + self._span[b] - 1 do
			stale[i] = true
		end
	end
end

local function allStale(self)
	local stale = self._gstale
	for i = 1, #stale do
		stale[i] = true
	end
end

local function updateLocal(self, b: number)
	local q, qw, s = self._pr[b], self._pw[b], self._ps[b]
	local qx, qy, qz = q.x, q.y, q.z
	local k = 2 / (qx * qx + qy * qy + qz * qz + qw * qw)
	local xs, ys, zs = qx * k, qy * k, qz * k
	local wx, wy, wz = qw * xs, qw * ys, qw * zs
	local xx, xy, xz = qx * xs, qx * ys, qx * zs
	local yy, yz, zz = qy * ys, qy * zs, qz * zs
	self._lx[b] = vcreate(1 - (yy + zz), xy + wz, xz - wy) * s.x
	self._ly[b] = vcreate(xy - wz, 1 - (xx + zz), yz + wx) * s.y
	self._lz[b] = vcreate(xz + wy, yz - wx, 1 - (xx + yy)) * s.z
	self._lstale[b] = false
end

-- Moves a global pose towards the one that overrides it.
local function applyOverride(self, b: number, over)
	local t = newXform(newBasis(self._gcx[b], self._gcy[b], self._gcz[b]), self._gco[b])
	t = Transform3D.interpolate_with(t, over.pose, over.amount)
	self._gcx[b], self._gcy[b], self._gcz[b], self._gco[b] = t.basis.x, t.basis.y, t.basis.z, t.origin
end

-- The global pose of a bone whose parent's is up to date.
local function compose(self, b: number)
	local lx, ly, lz, lo
	if self._enabled[b] and not self.show_rest_only then
		if self._lstale[b] then
			updateLocal(self, b)
		end
		lx, ly, lz, lo = self._lx[b], self._ly[b], self._lz[b], self._pp[b]
	else
		local rest = self._rest[b]
		local basis = rest.basis
		lx, ly, lz, lo = basis.x, basis.y, basis.z, rest.origin
	end
	local gx, gy, gz, go = self._gcx, self._gcy, self._gcz, self._gco
	local p = self._up[b]
	if p ~= 0 then
		local px, py, pz = gx[p], gy[p], gz[p]
		lx = px * lx.x + py * lx.y + pz * lx.z
		ly = px * ly.x + py * ly.y + pz * ly.z
		lz = px * lz.x + py * lz.y + pz * lz.z
		lo = px * lo.x + py * lo.y + pz * lo.z + go[p]
	end
	gx[b], gy[b], gz[b], go[b] = lx, ly, lz, lo
	local over = self._over
	if over and over[b] and over[b].amount >= CMP_EPSILON then
		applyOverride(self, b, over[b])
	end
end

local function updateGlobal(self, b: number)
	local stale, place = self._gstale, self._place
	if not stale[place[b]] then
		return
	end
	local p = self._up[b]
	if p ~= 0 then
		updateGlobal(self, p)
	end
	compose(self, b)
	stale[place[b]] = false
end

local function updateAll(self)
	updateOrder(self)
	local order, stale = self._order, self._gstale
	if self._rest_dirty then
		local rest, global, parent = self._rest, self._grest, self._up
		for _, b in order do
			local p = parent[b]
			global[b] = if p ~= 0 then Transform3D.mul(global[p], rest[b]) else rest[b]
		end
	end
	local over = self._over
	for i, b in order do
		if stale[i] then
			compose(self, b)
			if over and over[b] and over[b].reset then
				over[b].amount = 0
			end
			stale[i] = false
		end
	end
end

function Skeleton3D.force_update_all_bone_transforms(self)
	updateAll(self)
	local rested = self._rest_dirty
	self._rest_dirty = false
	if rested then
		Object._emit(self, "rest_updated")
	end
	self._dirty = false
	if not self._updating then
		Object._emit(self, "pose_updated")
	end
end

function Skeleton3D.force_update_bone_child_transform(self, bone: number)
	if not badBone(self, bone) then
		updateAll(self)
	end
end

local function updateDirty(self)
	if self._dirty then
		Skeleton3D.force_update_all_bone_transforms(self)
	end
end
Skeleton3D._update_dirty = updateDirty

-- Updates ----------------------------------------------------------------------------------

local function requestUpdate(self, flag: number)
	if self._tree then
		if self._pending == 0 and not self._updating then
			local updater = self._updater
			if not updater then
				updater = Callable.new(self, "_update_skeleton")
				self._updater = updater
			end
			Signal.deferToGroup(updater)
		end
		self._pending = bit32.bor(self._pending, flag)
	end
end

local function makeDirty(self)
	if not self._dirty then
		self._dirty = true
		requestUpdate(self, FLAG_POSE + FLAG_MODIFIER)
	end
end
Skeleton3D._make_dirty = makeDirty

-- The SkeletonModifier3D children have changed.
local function makeModifiersDirty(self)
	self._modifiers_dirty = true
	requestUpdate(self, FLAG_MODIFIER)
end
Skeleton3D._make_modifiers_dirty = makeModifiersDirty

local function findModifiers(self)
	if self._modifiers_dirty then
		local found = {}
		for _, child in self._children do
			if child._is_skeleton_modifier3d then
				table.insert(found, child)
			end
		end
		if self._simulator then
			table.insert(found, self._simulator)
		end
		self._modifiers = found
		self._modifiers_dirty = false
	end
	return self._modifiers
end

-- Keeps the pose as it is, before the first change to it inside an update.
local function save(self)
	if not self._updating or self._saved then
		return
	end
	local backup = self._backup
	if not backup then
		backup = {}
		for _, name in POSE_LISTS do
			backup[name] = {}
		end
		self._backup = backup
	end
	for _, name in POSE_LISTS do
		local list = self[name]
		table.move(list, 1, #list, 1, backup[name])
	end
	self._saved = #self._names
end

local function restore(self)
	local count, backup = self._saved, self._backup
	self._saved = false
	for _, name in POSE_LISTS do
		-- (Bones that the update added keep their pose.)
		table.move(backup[name], 1, count, 1, self[name])
	end
end

-- The rotation is x, y and z as a vector, and w.
local function setPose(self, b: number, position, rotation, w: number, scale)
	save(self)
	self._pp[b], self._pr[b], self._pw[b], self._ps[b] = position, rotation, w, scale
	self._lstale[b] = true
	if self._tree then
		makeDirty(self)
		branchStale(self, b)
	end
end

-- Sets what is given of the pose of bone `b` (from 1): nil for what stays as it is.
function Skeleton3D._pose_bone(self, b: number, position, rotation, w: number, scale)
	local positions = self._pp
	if positions[b] then
		if not rotation then
			rotation, w = self._pr[b], self._pw[b]
		end
		setPose(self, b, position or positions[b], rotation, w, scale or self._ps[b])
	end
end

local function poseOf(self, b: number)
	if self._lstale[b] then
		updateLocal(self, b)
	end
	return newXform(newBasis(self._lx[b], self._ly[b], self._lz[b]), self._pp[b])
end

local function setPoseTransform(self, b: number, t)
	local q = Basis.get_rotation_quaternion(t.basis)
	setPose(self, b, t.origin, vcreate(q.x, q.y, q.z), q.w, Basis.get_scale(t.basis))
end

-- A modifier with less than its full influence goes only that part of the way.
local function processPartly(self, modifier, delta: number, influence: number)
	local before = {}
	for b = 1, #self._names do
		before[b] = poseOf(self, b)
	end
	modifier:_process_modifier(delta)
	for b = 1, #before do
		local old, new = before[b], poseOf(self, b)
		if old ~= new then
			setPoseTransform(self, b, Transform3D.interpolate_with(old, new, influence))
		end
	end
end

local function processModifiers(self)
	local delta = self._delta
	for _, modifier in self._modifiers do
		if not modifier._freed then
			local influence = modifier.influence
			if influence < 1 then
				processPartly(self, modifier, delta, influence)
			else
				modifier:_process_modifier(delta)
			end
			updateDirty(self)
		end
	end
	self._delta = 0
end

-- The bone of every bind, by name or else by number.
local function bindBones(self, reference)
	local skin = reference._skin
	local count = #self._names
	local bones = {}
	for i = 1, skin:get_bind_count() do
		local name, bone = skin:get_bind_name(i - 1), skin:get_bind_bone(i - 1)
		local b = 1
		if name ~= "" then
			b = self._index[name]
			if b == nil then
				fail(`Skin bind #{i - 1} contains named bind '{name}' but Skeleton3D has no bone by that name.`)
				b = 1
			end
		elseif bone >= count then
			fail(`Skin bind #{i - 1} contains bone index bind: {bone} , which is greater than the skeleton bone count: {count}.`)
		elseif bone >= 0 then
			b = bone + 1
		else
			fail(`Skin bind #{i - 1} does not contain a name nor a bone index.`)
		end
		bones[i] = b
	end
	reference._bones = bones
	reference._version = self._version
end

-- For a back end that has to show the skeleton before its next update: brings the global poses and
-- the bones of a SkinReference up to date, and asks for an update, in which modifiers have their say.
function Skeleton3D._ready_poses(self, reference)
	updateDirty(self)
	if reference._version ~= self._version then
		bindBones(self, reference)
	end
	self:_make_dirty()
end

function Skeleton3D._update_skeleton(self)
	updateDirty(self)
	self._updating = true
	findModifiers(self)
	if bit32.band(self._pending, FLAG_MODIFIER) ~= 0 and self._modifiers[1] then
		processModifiers(self)
	end
	if bit32.band(self._pending, FLAG_POSE) ~= 0 then
		Object._emit(self, "skeleton_updated")
		for reference in self._bindings do
			if reference._version ~= self._version then
				bindBones(self, reference)
			end
		end
		local hook = world.changed
		if hook and self._tree then
			hook(self, "pose")
		end
		if self._saved then
			restore(self)
		end
	end
	self._saved = false
	self._updating = false
	self._pending = 0
	local notified = self._notification
	if notified then
		notified(self, Skeleton3D.NOTIFICATION_UPDATE_SKELETON)
	end
end

function Skeleton3D.advance(self, delta: number)
	if findModifiers(self)[1] then
		self._delta += delta
		requestUpdate(self, FLAG_MODIFIER)
	elseif self._dirty then
		-- something posed the skeleton inside its last update, too late to be part of it
		requestUpdate(self, FLAG_MODIFIER)
	end
end

Skeleton3D._internal_process = Skeleton3D.advance
Skeleton3D._internal_physics_process = Skeleton3D.advance

local function processChanged(self)
	local mode = self.modifier_callback_mode_process
	Node.set_process_internal(self, mode == 1)
	Node.set_physics_process_internal(self, mode == 0)
end

Class.prop(Skeleton3D, "modifier_callback_mode_process", 1, function(self, mode)
	if self.modifier_callback_mode_process ~= mode then
		self.modifier_callback_mode_process = mode
		processChanged(self)
	end
end)

function Skeleton3D._enter_native(self)
	Node3D._enter_native(self)
	self._simulator = false
	self._modifiers_dirty = true
	processChanged(self)
end

-- (After the children have entered the tree and are ready.)
function Skeleton3D._post_enter_native(self)
	makeDirty(self)
	makeModifiersDirty(self)
	updateDirty(self)
	self._pending = bit32.bor(self._pending, FLAG_POSE)
	Skeleton3D._update_skeleton(self)
end

Skeleton3D._simulator = false

-- (A skin outlives the skeletons that use it, and must not keep them.)
local function dropBindings(self)
	for reference in self._bindings do
		reference._skin:disconnect("changed", Callable.new(reference, "_skin_changed"))
	end
	table.clear(self._bindings)
end

Skeleton3D._predelete = dropBindings

-- Properties -------------------------------------------------------------------------------

Class.prop(Skeleton3D, "motion_scale", 1, function(self, v)
	if v <= 0 then
		self.motion_scale = 1
		fail("Motion scale must be larger than 0.")
		return
	end
	self.motion_scale = v
end)

Class.prop(Skeleton3D, "show_rest_only", false, function(self, v)
	save(self)
	self.show_rest_only = v
	Object._emit(self, "show_rest_only_changed")
	makeDirty(self)
	allStale(self)
end)

function Skeleton3D.is_show_rest_only(self): boolean
	return self.show_rest_only
end

-- Bones ------------------------------------------------------------------------------------

function Skeleton3D.get_version(self): number
	return self._version
end

function Skeleton3D.add_bone(self, name: string): number
	if name == "" or string.find(name, "[:/]") then
		fail("Bone name cannot be empty or contain ':' or '/'.")
		return -1
	elseif self._index[name] then
		fail(`Skeleton3D "{Object.to_string(self)}" already has a bone with name "{name}".`)
		return -1
	end
	local b = #self._names + 1
	self._names[b] = name
	self._index[name] = b
	self._up[b] = 0
	self._enabled[b] = true
	self._rest[b], self._grest[b] = IDENTITY, IDENTITY
	self._pp[b], self._pr[b], self._pw[b], self._ps[b] = ZERO, ZERO, 1, ONE
	self._lx[b], self._ly[b], self._lz[b], self._lstale[b] = RIGHT, UP, BACK, false
	self._gcx[b], self._gcy[b], self._gcz[b], self._gco[b] = RIGHT, UP, BACK, ZERO
	self._order_dirty = true
	self._rest_dirty = true
	self._version += 1
	makeDirty(self)
	return b - 1
end

function Skeleton3D.clear_bones(self)
	clear(self)
	dropBindings(self)
	self._over, self._bone_meta, self._saved = false, false, false
	self._order_dirty = true
	self._version += 1
	makeDirty(self)
end

function Skeleton3D.find_bone(self, name: string): number
	return (self._index[name] or 0) - 1
end

function Skeleton3D.get_bone_count(self): number
	return #self._names
end

function Skeleton3D.get_bone_name(self, bone: number): string
	if badBone(self, bone) then
		return ""
	end
	return self._names[bone + 1]
end

function Skeleton3D.set_bone_name(self, bone: number, name: string)
	if badBone(self, bone) then
		return
	end
	local taken = self._index[name]
	if taken then
		if taken ~= bone + 1 then
			fail(`Skeleton3D: '{self.name}', bone name:  '{name}' already exists.`)
		end
		return
	end
	self._index[self._names[bone + 1]] = nil
	self._names[bone + 1] = name
	self._index[name] = bone + 1
	self._version += 1
end

-- The names in one text, made again when the hierarchy changes (not when a name does).
function Skeleton3D.get_concatenated_bone_names(self): string
	local names = self._joined
	if not names then
		names = table.concat(self._names, ",")
		self._joined = names
	end
	return names
end

local function metaOf(self, bone: number)
	return self._bone_meta and self._bone_meta[bone + 1]
end

function Skeleton3D.get_bone_meta(self, bone: number, key: string)
	if badBone(self, bone) then
		return nil
	end
	local meta = metaOf(self, bone)
	return if meta then meta.values[key] else nil
end

function Skeleton3D.has_bone_meta(self, bone: number, key: string): boolean
	if badBone(self, bone) then
		return false
	end
	local meta = metaOf(self, bone)
	return meta ~= nil and meta ~= false and meta.values[key] ~= nil
end

function Skeleton3D.get_bone_meta_list(self, bone: number)
	if badBone(self, bone) then
		return Array.new()
	end
	local meta = metaOf(self, bone)
	return if meta then Array.from(meta.keys) else Array.new()
end

function Skeleton3D.set_bone_meta(self, bone: number, key: string, value)
	if badBone(self, bone) then
		return
	end
	local meta = metaOf(self, bone)
	if not meta then
		if value == nil then
			return
		end
		meta = { keys = {}, values = {} }
		self._bone_meta = self._bone_meta or {}
		self._bone_meta[bone + 1] = meta
	end
	local at = table.find(meta.keys, key)
	if value == nil and at then
		table.remove(meta.keys, at)
	elseif value ~= nil and not at then
		table.insert(meta.keys, key)
	end
	meta.values[key] = value
end

function Skeleton3D.get_bone_parent(self, bone: number): number
	if badBone(self, bone) then
		return -1
	end
	updateOrder(self)
	return self._up[bone + 1] - 1
end

function Skeleton3D.set_bone_parent(self, bone: number, parent: number)
	if badBone(self, bone) then
		return
	elseif parent < -1 then
		fail('Condition "p_parent != -1 && (p_parent < 0)" is true.')
		return
	elseif parent == bone then
		fail('Condition "p_bone == p_parent" is true.')
		return
	end
	self._up[bone + 1] = parent + 1
	self._order_dirty = true
	self._rest_dirty = true
	makeDirty(self)
end

function Skeleton3D.unparent_bone_and_rest(self, bone: number)
	if badBone(self, bone) then
		return
	end
	updateOrder(self)
	local rest, parent = self._rest, self._up
	local b = bone + 1
	local p = parent[b]
	while p ~= 0 do
		rest[b] = Transform3D.mul(rest[p], rest[b])
		p = parent[p]
	end
	parent[b] = 0
	self._order_dirty = true
	self._rest_dirty = true
	makeDirty(self)
end

local function indices(list)
	local out = { n = #list }
	for i, b in list do
		out[i - 1] = b - 1
	end
	return Array.wrap(out)
end

function Skeleton3D.get_bone_children(self, bone: number)
	if badBone(self, bone) then
		return Array.new()
	end
	updateOrder(self)
	return indices(self._children_of[bone + 1])
end

function Skeleton3D.get_parentless_bones(self)
	updateOrder(self)
	return indices(self._roots)
end

function Skeleton3D.is_bone_enabled(self, bone: number): boolean
	return not badBone(self, bone) and self._enabled[bone + 1]
end

function Skeleton3D.set_bone_enabled(self, bone: number, on: boolean?)
	if badBone(self, bone) then
		return
	end
	save(self)
	self._enabled[bone + 1] = on ~= false
	Object._emit(self, "bone_enabled_changed", bone)
	makeDirty(self)
	branchStale(self, bone + 1)
end

-- Rests ------------------------------------------------------------------------------------

function Skeleton3D.get_bone_rest(self, bone: number)
	if badBone(self, bone) then
		return IDENTITY
	end
	return self._rest[bone + 1]
end

function Skeleton3D.set_bone_rest(self, bone: number, rest)
	if badBone(self, bone) then
		return
	end
	save(self)
	self._rest[bone + 1] = rest
	self._rest_dirty = true
	makeDirty(self)
	branchStale(self, bone + 1)
end

function Skeleton3D.get_bone_global_rest(self, bone: number)
	if badBone(self, bone) then
		return IDENTITY
	end
	if self._rest_dirty then
		Skeleton3D.force_update_all_bone_transforms(self)
	end
	return self._grest[bone + 1]
end

function Skeleton3D.localize_rests(self)
	updateOrder(self)
	local rest = self._rest
	local queue = table.clone(self._roots)
	local i = 1
	while queue[i] do
		local b = queue[i]
		local p = self._up[b]
		if p ~= 0 then
			Skeleton3D.set_bone_rest(self, b - 1, Transform3D.mul(Transform3D.affine_inverse(rest[p]), rest[b]))
		end
		for _, child in self._children_of[b] do
			table.insert(queue, child)
		end
		i += 1
	end
end

function Skeleton3D.create_skin_from_rest_transforms(self)
	updateOrder(self)
	local skin = Skin.new()
	skin:set_bind_count(#self._names)
	local rest, parent, global = self._rest, self._up, {}
	for _, b in self._order do
		local p = parent[b]
		global[b] = if p ~= 0 then Transform3D.mul(global[p], rest[b]) else rest[b]
	end
	for b in self._names do
		skin:set_bind_bone(b - 1, b - 1)
		skin:set_bind_pose(b - 1, Transform3D.affine_inverse(global[b] or IDENTITY))
	end
	return skin
end

function Skeleton3D.register_skin(self, skin)
	if skin == nil then
		fail('Condition "p_skin.is_null()" is true. Returning: Ref<SkinReference>()')
		return nil
	end
	for reference in self._bindings do
		if reference._skin == skin then
			return reference
		end
	end
	local reference = SkinReference.new()
	reference._skeleton_node = self
	reference._skin = skin
	self._bindings[reference] = true
	skin:connect("changed", Callable.new(reference, "_skin_changed"))
	makeDirty(self)
	return reference
end

-- Poses ------------------------------------------------------------------------------------

function Skeleton3D.get_bone_pose(self, bone: number)
	if badBone(self, bone) then
		return IDENTITY
	end
	return poseOf(self, bone + 1)
end

function Skeleton3D.set_bone_pose(self, bone: number, pose)
	if not badBone(self, bone) then
		setPoseTransform(self, bone + 1, pose)
	end
end

function Skeleton3D.get_bone_pose_position(self, bone: number)
	if badBone(self, bone) then
		return ZERO
	end
	return self._pp[bone + 1]
end

function Skeleton3D.set_bone_pose_position(self, bone: number, position)
	if not badBone(self, bone) then
		local b = bone + 1
		setPose(self, b, position, self._pr[b], self._pw[b], self._ps[b])
	end
end

function Skeleton3D.get_bone_pose_rotation(self, bone: number)
	if badBone(self, bone) then
		return NO_TURN
	end
	local q = self._pr[bone + 1]
	return Quaternion.new(q.x, q.y, q.z, self._pw[bone + 1])
end

function Skeleton3D.set_bone_pose_rotation(self, bone: number, rotation)
	if not badBone(self, bone) then
		local b = bone + 1
		setPose(self, b, self._pp[b], vcreate(rotation.x, rotation.y, rotation.z), rotation.w, self._ps[b])
	end
end

function Skeleton3D.get_bone_pose_scale(self, bone: number)
	if badBone(self, bone) then
		return ZERO
	end
	return self._ps[bone + 1]
end

function Skeleton3D.set_bone_pose_scale(self, bone: number, scale)
	if not badBone(self, bone) then
		local b = bone + 1
		setPose(self, b, self._pp[b], self._pr[b], self._pw[b], scale)
	end
end

function Skeleton3D.reset_bone_pose(self, bone: number)
	if not badBone(self, bone) then
		setPoseTransform(self, bone + 1, self._rest[bone + 1])
	end
end

function Skeleton3D.reset_bone_poses(self)
	for b, rest in self._rest do
		setPoseTransform(self, b, rest)
	end
end

function Skeleton3D.get_bone_global_pose(self, bone: number)
	if badBone(self, bone) then
		return IDENTITY
	end
	local b = bone + 1
	updateOrder(self)
	updateGlobal(self, b)
	return newXform(newBasis(self._gcx[b], self._gcy[b], self._gcz[b]), self._gco[b])
end

function Skeleton3D.set_bone_global_pose(self, bone: number, pose)
	if badBone(self, bone) then
		return
	end
	local p = self._up[bone + 1]
	if p ~= 0 then
		pose = Transform3D.mul(Transform3D.affine_inverse(Skeleton3D.get_bone_global_pose(self, p - 1)), pose)
	end
	setPoseTransform(self, bone + 1, pose)
end

function Skeleton3D.set_bone_global_pose_override(self, bone: number, pose, amount: number, persistent: boolean?)
	if badBone(self, bone) then
		return
	end
	save(self)
	self._over = self._over or {}
	self._over[bone + 1] = { pose = pose, amount = amount, reset = not persistent }
	makeDirty(self)
	branchStale(self, bone + 1)
end

function Skeleton3D.get_bone_global_pose_override(self, bone: number)
	if badBone(self, bone) then
		return IDENTITY
	end
	local over = self._over and self._over[bone + 1]
	return if over then over.pose else IDENTITY
end

function Skeleton3D.clear_bones_global_pose_override(self)
	save(self)
	if self._over then
		for _, over in self._over do
			over.amount, over.reset = 0, true
		end
	end
	makeDirty(self)
	allStale(self)
end

-- (Godot refreshes the pose this gives only in some updates, and can give an older one.)
function Skeleton3D.get_bone_global_pose_no_override(self, bone: number)
	if badBone(self, bone) then
		return IDENTITY
	end
	updateDirty(self)
	local t = nil
	local b = bone + 1
	while b ~= 0 do
		local own = if self._enabled[b] and not self.show_rest_only then poseOf(self, b) else self._rest[b]
		t = if t then Transform3D.mul(own, t) else own
		b = self._up[b]
	end
	return t
end

-- What scenes store ------------------------------------------------------------------------

-- "bones/12/position" -> { bone = 12, what = "position", rest = "" }. Every skeleton has the
-- same keys, so each is taken apart once.
local keys = {}

local function parse(key: string)
	local found = keys[key]
	if found == nil then
		local bone, what, rest = string.match(key, "^bones/(%d+)/([%w_]+)/?(.*)$")
		found = if bone then { bone = tonumber(bone), what = what, rest = rest } else false
		keys[key] = found
	end
	return found
end

local WRITE = {
	parent = Skeleton3D.set_bone_parent,
	rest = Skeleton3D.set_bone_rest,
	enabled = Skeleton3D.set_bone_enabled,
	position = Skeleton3D.set_bone_pose_position,
	rotation = Skeleton3D.set_bone_pose_rotation,
	scale = Skeleton3D.set_bone_pose_scale,
}
local READ = {
	name = Skeleton3D.get_bone_name,
	parent = Skeleton3D.get_bone_parent,
	rest = Skeleton3D.get_bone_rest,
	enabled = Skeleton3D.is_bone_enabled,
	position = Skeleton3D.get_bone_pose_position,
	rotation = Skeleton3D.get_bone_pose_rotation,
	scale = Skeleton3D.get_bone_pose_scale,
}

function Skeleton3D._setprop(self, key: string, value): boolean
	local found = parse(key)
	if not found then
		return false
	end
	local bone, what = found.bone, found.what
	if what == "name" and bone == #self._names then
		Skeleton3D.add_bone(self, value)
		return true
	elseif what == "bone_meta" then
		Skeleton3D.set_bone_meta(self, bone, found.rest, value)
		return true
	end
	local write = WRITE[what]
	if write then
		write(self, bone, value)
		return true
	end
	return false
end

function Skeleton3D._getprop(self, key: string)
	local found = parse(key)
	if not found then
		return nil
	elseif found.what == "bone_meta" then
		return Skeleton3D.get_bone_meta(self, found.bone, found.rest)
	end
	local read = READ[found.what]
	return if read then read(self, found.bone) else nil
end

function Skeleton3D._duplicated(self, from)
	Node3D._duplicated(self, from)
	for _, name in LISTS do
		self[name] = table.clone(from[name])
	end
	self._index = table.clone(from._index)
	self._version = #self._names + 1
	if from._bone_meta then
		self._bone_meta = {}
		for b, meta in from._bone_meta do
			local values = {}
			for key, value in meta.values do
				values[key] = Variant.duplicate(value, true)
			end
			self._bone_meta[b] = { keys = table.clone(meta.keys), values = values }
		end
	end
	self._order_dirty = true
	self._rest_dirty = true
	self._dirty = true
end

return { Skeleton3D = Skeleton3D, SkinReference = SkinReference }
