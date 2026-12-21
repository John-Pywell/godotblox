--!nonstrict
-- SkeletonIK3D: bends a chain of bones so that its tip reaches a target.
-- Ported from scene/3d/skeleton_ik_3d.cpp (Godot 4.5), the FABRIK solver included.
--
-- A chain is a list from the root bone to the tip. Each link holds `initial`, the bone's global
-- pose before solving, `at`, where the solver has it, and `length`, the way from the link before it.
-- min_distance and max_iterations are read when the chain is built: when the node enters the tree
-- or a bone is named.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local SkeletonModule = require("./Skeleton3D")
local SkeletonModifierModule = require("./SkeletonModifier3D")

local Node3D = Node3DModule.Node3D
local Skeleton3D = SkeletonModule.Skeleton3D
local SkeletonModifier3D = SkeletonModifierModule.SkeletonModifier3D
local Basis, Transform3D = Types.Basis, Types.Transform3D
local magnitude = vector.magnitude
local ZERO = vector.create(0, 0, 0)

-- The solver stops when a round brings the tip closer by no more than this.
local LEAST_PROGRESS = 0.005

local SkeletonIK3D = Class.native("SkeletonIK3D", SkeletonModifier3D)
SkeletonIK3D._running = false
SkeletonIK3D._chain = false
SkeletonIK3D._target_ref = false -- the node that target_node leads to, once it was found

local function unit(v)
	local length = magnitude(v)
	return if length == 0 then ZERO else v / length
end

---------------------------------------------------------------------------------------------
-- the solver
---------------------------------------------------------------------------------------------
local function buildChain(self, skeleton, root: number, tip: number)
	if root == -1 or root >= tip then
		return nil
	end
	local bones = {}
	local bone = tip
	while bone > root do
		table.insert(bones, 1, bone)
		bone = Skeleton3D.get_bone_parent(skeleton, bone)
	end
	table.insert(bones, 1, root)
	local chain = { max_iterations = self.max_iterations, min_distance = self.min_distance }
	for i, b in bones do
		local initial = Skeleton3D.get_bone_global_pose(skeleton, b)
		chain[i] = {
			bone = b, initial = initial, at = initial.origin, direction = ZERO,
			length = if i > 1 then magnitude(initial.origin - chain[i - 1].at) else 0,
		}
	end
	-- the link that the magnet pulls, for a chain with more than one bone below the root
	local half = (#bones - 1) // 2
	chain.middle = if half > 0 then #bones - half else nil
	return chain
end

-- From link `last` to the root: each link its length away from the next one.
local function backwards(chain, last: number, goal)
	for i = last, 1, -1 do
		local link = chain[i]
		link.at = goal
		if i > 1 then
			goal += unit(chain[i - 1].at - goal) * link.length
		end
	end
end

-- From the root to link `last`.
local function forwards(chain, last: number, origin)
	for i = 1, last do
		local link, child = chain[i], chain[i + 1]
		link.at = origin
		if child then
			origin += unit(child.at - origin) * child.length
		end
	end
end

local function solve(chain, last: number, goal, tipGoal, origin)
	local distance, before = 1e4, 0
	local rounds = chain.max_iterations
	while distance > chain.min_distance and math.abs(before - distance) > LEAST_PROGRESS and rounds ~= 0 do
		before = distance
		rounds -= 1
		backwards(chain, last, goal)
		forwards(chain, last, origin)
		distance = magnitude(tipGoal - chain[#chain].at)
	end
end

-- Basis::rotate_to_align
local function aligned(basis, from, to)
	local axis = unit(vector.cross(from, to))
	if axis == ZERO then
		return basis
	end
	return Basis.from_axis_angle(axis, math.acos(math.clamp(vector.dot(from, to), -1, 1))) * basis
end

local function solveChain(self)
	local chain = self._chain
	local skeleton = SkeletonModifier3D.get_skeleton(self)
	if not chain or skeleton == nil then
		return
	end
	for _, link in ipairs(chain) do
		link.initial = Skeleton3D.get_bone_global_pose(skeleton, link.bone)
		link.at = link.initial.origin
	end
	local origin = chain[1].at
	local goal = Transform3D.affine_inverse(Node3D.get_global_transform(skeleton)) * self._goal
	if self.use_magnet and chain.middle then
		solve(chain, chain.middle, self.magnet, goal.origin, origin)
	end
	solve(chain, #chain, goal.origin, goal.origin, origin)
	for i, link in ipairs(chain) do
		local child = chain[i + 1]
		local basis = link.initial.basis
		if child then
			basis = aligned(basis, unit(child.initial.origin - link.initial.origin), unit(child.at - link.at))
		elseif self.override_tip_basis then
			basis = goal.basis
		else
			basis = basis * goal.basis
		end
		-- (the bones above it have turned: where it is and its scale are read again)
		local pose = Skeleton3D.get_bone_global_pose(skeleton, link.bone)
		basis = Basis.scaled(Basis.orthonormalized(basis), Basis.get_scale(pose.basis))
		Skeleton3D.set_bone_global_pose(skeleton, link.bone, Transform3D.new(basis, pose.origin))
	end
end

---------------------------------------------------------------------------------------------
-- the node
---------------------------------------------------------------------------------------------
local function targetTransform(self)
	local node = self._target_ref
	if (not node or node._freed) and self.target_node ~= "" then
		node = Node.get_node_or_null(self, self.target_node)
		node = if node and node._is_node3d then node else false
		self._target_ref = node
	end
	if node and not node._freed and node._tree then
		return Node3D.get_global_transform(node)
	end
	return self.target
end

local function reloadGoal(self)
	if self._chain then
		self._goal = targetTransform(self)
	end
end

local function reloadChain(self)
	self._chain = false
	local skeleton = SkeletonModifier3D.get_skeleton(self)
	if skeleton then
		self._chain = buildChain(self, skeleton, Skeleton3D.find_bone(skeleton, self.root_bone),
			Skeleton3D.find_bone(skeleton, self.tip_bone)) or false
		reloadGoal(self)
	end
end

Class.prop(SkeletonIK3D, "root_bone", "", function(self, name: string)
	self.root_bone = name
	reloadChain(self)
end)
Class.prop(SkeletonIK3D, "tip_bone", "", function(self, name: string)
	self.tip_bone = name
	reloadChain(self)
end)
Class.prop(SkeletonIK3D, "target", Transform3D.IDENTITY, function(self, t)
	self.target = t
	reloadGoal(self)
end)
Class.prop(SkeletonIK3D, "target_node", "", function(self, path: string)
	self.target_node = path
	self._target_ref = false
	reloadGoal(self)
end)
Class.prop(SkeletonIK3D, "override_tip_basis", true)
Class.prop(SkeletonIK3D, "use_magnet", false)
Class.prop(SkeletonIK3D, "magnet", ZERO)
Class.prop(SkeletonIK3D, "min_distance", 0.01)
Class.prop(SkeletonIK3D, "max_iterations", 10)
Class.vprop(SkeletonIK3D, "interpolation", function(self)
	return self.influence
end, function(self, v)
	SkeletonModifier3D.set_influence(self, v)
end)

SkeletonIK3D.set_target_transform = function(self, t)
	self:set_target(t)
end
SkeletonIK3D.get_target_transform = function(self)
	return self.target
end
SkeletonIK3D.set_magnet_position = function(self, position)
	self.magnet = position
end
SkeletonIK3D.get_magnet_position = function(self)
	return self.magnet
end
SkeletonIK3D.is_override_tip_basis = function(self): boolean
	return self.override_tip_basis
end
SkeletonIK3D.is_using_magnet = function(self): boolean
	return self.use_magnet
end
SkeletonIK3D.get_parent_skeleton = SkeletonModifier3D.get_skeleton

function SkeletonIK3D.is_running(self): boolean
	return self._running
end

function SkeletonIK3D.start(self, oneTime: boolean?)
	self._running = true
	if oneTime then
		SkeletonModifier3D._process_modifier(self, 0)
		self._running = false
	end
end

function SkeletonIK3D.stop(self)
	self._running = false
end

function SkeletonIK3D._process_modification(self)
	if not self._running then
		return
	end
	-- (a target node that was freed leaves the goal where it was)
	if self._target_ref and not self._target_ref._freed then
		reloadGoal(self)
	end
	solveChain(self)
end

function SkeletonIK3D._enter_native(self)
	SkeletonModifier3D._enter_native(self)
	reloadChain(self)
end

function SkeletonIK3D._exit_native(self)
	SkeletonModifier3D._exit_native(self)
	self._running = false
end

return { SkeletonIK3D = SkeletonIK3D }
