--!nonstrict
-- Area3D: what is inside a space, and what gravity and damping are there.
--
-- Ported from scene/3d/physics/area_3d.cpp (Godot 4.5). The back end tells of each pair of
-- shapes that begins or stops to overlap (area_set_monitor of physics3d/Backend.luau) at the
-- start of the physics frame after the step in which it happened, before any _physics_process;
-- here the pairs are counted per object, and the signals emitted.
--
-- Where Godot refuses: an area that leaves the tree or is switched off while it emits an in or
-- out signal keeps its list until that signal is over, and then says that everything has left.
--
-- Wind, the audio bus and the reverb bus are data only (Natives.luau has the properties).

local Class = require("../core/Class")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Physics3D = require("./Physics3D")
local Backend = require("../physics3d/Backend")

local CollisionObject3D = Physics3D.CollisionObject3D
local server = Backend.server
local fail, alive, emit = Physics3D.fail, Physics3D.alive, Physics3D.emit
local vcreate = vector.create

local Area3D = Class.native("Area3D", CollisionObject3D)
Area3D._is_area = true
Area3D.SPACE_OVERRIDE_DISABLED = 0
Area3D.SPACE_OVERRIDE_COMBINE = 1
Area3D.SPACE_OVERRIDE_COMBINE_REPLACE = 2
Area3D.SPACE_OVERRIDE_REPLACE = 3
Area3D.SPACE_OVERRIDE_REPLACE_COMBINE = 4
Class.signal(Area3D, "body_shape_entered")
Class.signal(Area3D, "body_shape_exited")
Class.signal(Area3D, "body_entered")
Class.signal(Area3D, "body_exited")
Class.signal(Area3D, "area_shape_entered")
Class.signal(Area3D, "area_shape_exited")
Class.signal(Area3D, "area_entered")
Class.signal(Area3D, "area_exited")

-- What is inside, bodies and areas apart: `list` in the order in which they came, `map` by
-- node, and the names of the signals.
local function newInside(kind: string)
	return {
		list = {},
		map = {},
		entered = kind .. "_entered",
		exited = kind .. "_exited",
		shapeEntered = kind .. "_shape_entered",
		shapeExited = kind .. "_shape_exited",
	}
end

local function tellAll(self, record, signal: string)
	for _, pair in table.clone(record.shapes) do
		emit(self, signal, record.rid, record.node, pair[1], pair[2])
	end
end

local function follow(self, inside, record)
	local node = record.node
	record.onEnter = function()
		record.inTree = true
		emit(self, inside.entered, node)
		tellAll(self, record, inside.shapeEntered)
	end
	record.onExit = function()
		record.inTree = false
		emit(self, inside.exited, node)
		tellAll(self, record, inside.shapeExited)
	end
	Variant.sig(node, "tree_entered"):connect(record.onEnter)
	Variant.sig(node, "tree_exiting"):connect(record.onExit)
end

local function unfollow(record)
	Variant.sig(record.node, "tree_entered"):disconnect(record.onEnter)
	Variant.sig(record.node, "tree_exiting"):disconnect(record.onExit)
end

local function clear(self)
	if self._locked then
		self._clearLater = true
		return
	end
	self._clearLater = false
	for _, inside in { self._bodies, self._areas } do
		local list = inside.list
		inside.list, inside.map = {}, {}
		for _, record in list do
			if alive(record.node) then
				unfollow(record)
				if record.inTree then
					tellAll(self, record, inside.shapeExited)
					emit(self, inside.exited, record.node)
				end
			end
		end
	end
end

local function changed(self, inside, added: boolean, other, otherShape: number, ownShape: number)
	local owner = other.owner
	if owner == nil then
		-- Made through PhysicsServer3D: there is no node to count for.
		emit(self, if added then inside.shapeEntered else inside.shapeExited, other, nil, otherShape, ownShape)
		return
	end
	local record = inside.map[owner]
	local node = if alive(owner) then owner else nil
	if added then
		if record == nil then
			record = { node = owner, rid = other, inTree = node ~= nil and node._tree ~= nil, shapes = {} }
			inside.map[owner] = record
			table.insert(inside.list, record)
			if node then
				follow(self, inside, record)
				if record.inTree then
					emit(self, inside.entered, node)
				end
			end
		end
		table.insert(record.shapes, { otherShape, ownShape })
		if node == nil or record.inTree then
			emit(self, inside.shapeEntered, other, node, otherShape, ownShape)
		end
	elseif record then
		local shapes = record.shapes
		for i, pair in shapes do
			if pair[1] == otherShape and pair[2] == ownShape then
				table.remove(shapes, i)
				break
			end
		end
		if #shapes == 0 then
			inside.map[owner] = nil
			table.remove(inside.list, table.find(inside.list, record))
			if node then
				unfollow(record)
				if record.inTree then
					emit(self, inside.exited, node)
				end
			end
		end
		if node == nil or record.inTree then
			emit(self, inside.shapeExited, other, node, otherShape, ownShape)
		end
	end
end

local function listener(self, inside)
	return function(...)
		self._locked = true
		Signal.safeCall(changed, self, inside, ...)
		self._locked = false
		if self._clearLater then
			clear(self)
		end
	end
end

local function watch(self)
	if self.monitoring then
		server.area_set_monitor(self._handle, listener(self, self._bodies), listener(self, self._areas))
	else
		server.area_set_monitor(self._handle, nil, nil)
	end
end

function Area3D.__init(self)
	self._locked, self._clearLater = false, false
	self._bodies, self._areas = newInside("body"), newInside("area")
	watch(self)
end

Class.prop(Area3D, "monitoring", true, function(self, v)
	v = v and true or false
	if self._locked then
		fail('Function blocked during in/out signal. Use set_deferred("monitoring", true/false).')
	elseif v ~= self.monitoring then
		self.monitoring = v
		watch(self)
		if not v then
			clear(self)
		end
	end
end)

Class.prop(Area3D, "monitorable", true, function(self, v)
	v = v and true or false
	if self._locked then
		fail('Function blocked during in/out signal. Use set_deferred("monitorable", true/false).')
	elseif v ~= self.monitorable then
		self.monitorable = v
		server.area_set_monitorable(self._handle, v)
	end
end)

function Area3D._space_changed(self, space)
	if space == nil then
		clear(self)
	end
end

local function nodesIn(self, inside, what: string)
	local out = Array.new()
	if self.monitoring then
		for _, record in inside.list do
			if alive(record.node) then
				out:append(record.node)
			end
		end
	else
		fail("Can't find overlapping " .. what .. " when monitoring is off.")
	end
	return out
end

local function hasAny(self, inside, what: string): boolean
	if self.monitoring then
		return #inside.list > 0
	end
	fail("Can't find overlapping " .. what .. " when monitoring is off.")
	return false
end

local function holds(inside, node): boolean
	if node == nil then
		fail('Parameter "p_body" is null.')
		return false
	end
	local record = inside.map[node]
	return record ~= nil and record.inTree
end

function Area3D.get_overlapping_bodies(self)
	return nodesIn(self, self._bodies, "bodies")
end

function Area3D.get_overlapping_areas(self)
	return nodesIn(self, self._areas, "areas")
end

function Area3D.has_overlapping_bodies(self): boolean
	return hasAny(self, self._bodies, "bodies")
end

function Area3D.has_overlapping_areas(self): boolean
	return hasAny(self, self._areas, "areas")
end

function Area3D.overlaps_body(self, body): boolean
	return holds(self._bodies, body)
end

function Area3D.overlaps_area(self, area): boolean
	return holds(self._areas, area)
end

---------------------------------------------------------------------------------------------
-- gravity and damping of the bodies inside
---------------------------------------------------------------------------------------------
Class.prop(Area3D, "priority", 0, function(self, v)
	self.priority = v
	server.area_set_param(self._handle, "priority", v)
end)

Class.prop(Area3D, "gravity_space_override", 0, function(self, v)
	self.gravity_space_override = v
	server.area_set_param(self._handle, "gravity_mode", v)
end)

Class.prop(Area3D, "gravity_point", false, function(self, v)
	self.gravity_point = v
	server.area_set_param(self._handle, "gravity_is_point", v)
end)

Class.prop(Area3D, "gravity_point_unit_distance", 0.0, function(self, v)
	self.gravity_point_unit_distance = v
	server.area_set_param(self._handle, "gravity_point_unit_distance", v)
end)

-- One value under two names: the point that attracts, or the direction.
Area3D._gravity_vec = vcreate(0, -1, 0)
local function getGravityVector(self)
	return self._gravity_vec
end
local function setGravityVector(self, v)
	self._gravity_vec = v
	server.area_set_param(self._handle, "gravity_vector", v)
end
Class.vprop(Area3D, "gravity_point_center", getGravityVector, setGravityVector)
Class.vprop(Area3D, "gravity_direction", getGravityVector, setGravityVector)

Class.prop(Area3D, "gravity", 9.8, function(self, v)
	self.gravity = v
	server.area_set_param(self._handle, "gravity", v)
end)

Class.prop(Area3D, "linear_damp_space_override", 0, function(self, v)
	self.linear_damp_space_override = v
	server.area_set_param(self._handle, "linear_damp_mode", v)
end)

Class.prop(Area3D, "linear_damp", 0.1, function(self, v)
	self.linear_damp = v
	server.area_set_param(self._handle, "linear_damp", v)
end)

Class.prop(Area3D, "angular_damp_space_override", 0, function(self, v)
	self.angular_damp_space_override = v
	server.area_set_param(self._handle, "angular_damp_mode", v)
end)

Class.prop(Area3D, "angular_damp", 0.1, function(self, v)
	self.angular_damp = v
	server.area_set_param(self._handle, "angular_damp", v)
end)

return { Area3D = Area3D }
