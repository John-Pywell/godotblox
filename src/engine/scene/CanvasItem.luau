--!nonstrict
--!native
-- CanvasItem, Node2D (cached global transforms), CanvasLayer, Viewport / Window / SubViewport,
-- Camera2D, CanvasModulate and a few data-only 2D nodes.
--
-- Global transform cache (shared by Node2D and Control):
--   _xd                       true while the cached global transform is stale
--   _ga _gb _gc _gd _gx _gy   global affine:  x' = _ga*x + _gc*y + _gx,  y' = _gb*x + _gd*y + _gy
-- Invariants: a clean node has only clean CanvasItem ancestors; every descendant of a dirty
-- node is dirty. `markDirty` therefore stops at already-dirty nodes, and `_xform_changed`
-- (hook for physics bodies, cameras ...) fires once per clean -> dirty transition.
--
-- Rendering reads `visible`, `modulate`, `self_modulate`, `z_index`, `z_as_relative`,
-- `y_sort_enabled`, `show_behind_parent`, `light_mask`, `material` directly every frame, so
-- those are plain stored properties without setters.
--
-- When an item is drawn and what its draw_* calls record is in CanvasDraw.luau.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Node = require("./Node")
local Draw = require("./CanvasDraw")

local V2 = Types.V2
local Color = Types.Color
local Rect2 = Types.Rect2
local Transform2D = Types.Transform2D
local vcreate = vector.create
local cos, sin, atan2, sqrt, abs, floor = math.cos, math.sin, math.atan2, math.sqrt, math.abs, math.floor
local ZERO = V2.ZERO
local ONE = V2.ONE
local WHITE = Color.new(1, 1, 1, 1)

local function emit(obj, name, ...)
	local s = rawget(obj, name)
	if s then
		s:emit(...)
	end
end

---------------------------------------------------------------------------------------------
-- CanvasItem
---------------------------------------------------------------------------------------------
local CanvasItem = Class.native("CanvasItem", Node)

CanvasItem.NOTIFICATION_TRANSFORM_CHANGED = 2000
CanvasItem.NOTIFICATION_LOCAL_TRANSFORM_CHANGED = 35
CanvasItem.NOTIFICATION_DRAW = 30
CanvasItem.NOTIFICATION_VISIBILITY_CHANGED = 31
CanvasItem.NOTIFICATION_ENTER_CANVAS = 32
CanvasItem.NOTIFICATION_EXIT_CANVAS = 33
CanvasItem.NOTIFICATION_WORLD_2D_CHANGED = 36
CanvasItem.TEXTURE_FILTER_PARENT_NODE = 0
CanvasItem.TEXTURE_FILTER_NEAREST = 1
CanvasItem.TEXTURE_FILTER_LINEAR = 2
CanvasItem.TEXTURE_REPEAT_PARENT_NODE = 0
CanvasItem.TEXTURE_REPEAT_DISABLED = 1
CanvasItem.TEXTURE_REPEAT_ENABLED = 2
CanvasItem.TEXTURE_REPEAT_MIRROR = 3
CanvasItem.CLIP_CHILDREN_DISABLED = 0
CanvasItem.CLIP_CHILDREN_ONLY = 1
CanvasItem.CLIP_CHILDREN_AND_DRAW = 2

Class.signal(CanvasItem, "draw")
Class.signal(CanvasItem, "visibility_changed")
Class.signal(CanvasItem, "hidden")
Class.signal(CanvasItem, "item_rect_changed")

CanvasItem._is_canvas_item = true
CanvasItem._xd = true
CanvasItem._ga = 1
CanvasItem._gb = 0
CanvasItem._gc = 0
CanvasItem._gd = 1
CanvasItem._gx = 0
CanvasItem._gy = 0
CanvasItem._ctl = false -- Control nodes compute their local matrix differently
CanvasItem._xform_changed = false -- optional hook(self), see header
CanvasItem._layer = nil -- nearest CanvasLayer ancestor (set on tree enter)
CanvasItem._drawable = false -- true for classes that implement _draw_item

-- NOTIFICATION_VISIBILITY_CHANGED: the engine's part emits the signal, then the script is told.
local function notifyVisibility(node)
	emit(node, "visibility_changed")
	local hook = node._visibility_changed
	if hook then
		hook(node)
	end
	local f = node._notification
	if f then
		Signal.safeCall(f, node, 31)
	end
end

-- The node becomes visible or invisible in the tree, and with it its visible descendants.
local function propagateVisibility(node, visible)
	notifyVisibility(node)
	if visible then
		Draw.queueRedraw(node)
	else
		emit(node, "hidden")
	end
	local ch = node._children
	local i = 1
	while i <= #ch do
		local c = ch[i]
		if c._is_canvas_item and c.visible then
			propagateVisibility(c, visible)
		end
		i += 1
	end
end

Class.prop(CanvasItem, "visible", true, function(self, v)
	v = v and true or false
	if self.visible == v then
		return
	end
	self.visible = v
	local bp = rawget(self, "_bakedParent")
	if bp then bp._staticDisabled = true end
	-- Hidden children can be omitted from a cached subtree bound, even
	-- when the child itself (e.g. a Control) has no finite sprite bounds.
	if v and self._parent then Node._invalidateBounds(self._parent) end
	if self._tree then
		-- only relevant when the ancestors are visible too
		local p = self._parent
		local parentVisible = true
		if p and p._is_canvas_item then
			parentVisible = CanvasItem.is_visible_in_tree(p)
		elseif p and p._is_canvas_layer then
			parentVisible = p.visible
		end
		if parentVisible then
			propagateVisibility(self, v)
			return
		end
	end
	notifyVisibility(self)
end)
Class.prop(CanvasItem, "modulate", WHITE, function(self, v)
	self.modulate = v
	local bp = rawget(self, "_bakedParent")
	if bp then bp._staticDisabled = true end
end)
Class.prop(CanvasItem, "self_modulate", WHITE, function(self, v)
	self.self_modulate = v
	local bp = rawget(self, "_bakedParent")
	if bp then bp._staticDisabled = true end
end)
Class.prop(CanvasItem, "show_behind_parent", false, function(self, v)
	v = v and true or false
	self.show_behind_parent = v
	if v and self._parent then
		self._parent._hasBehind = true
	end
end)
Class.prop(CanvasItem, "top_level", false, function(self, v)
	v = v and true or false
	if self.top_level == v then
		return
	end
	self.top_level = v
	CanvasItem._force_dirty(self)
	if rawget(self, "_tree") then
		CanvasItem._top_level_changed(self)
	end
end)
Class.prop(CanvasItem, "clip_children", 0)
Class.prop(CanvasItem, "light_mask", 1)
Class.prop(CanvasItem, "visibility_layer", 1)
Class.prop(CanvasItem, "z_index", 0)
Class.prop(CanvasItem, "z_as_relative", true)
Class.prop(CanvasItem, "y_sort_enabled", false)
Class.prop(CanvasItem, "texture_filter", 0)
Class.prop(CanvasItem, "texture_repeat", 0)
Class.prop(CanvasItem, "material", nil)
Class.prop(CanvasItem, "use_parent_material", false)

function CanvasItem.is_visible(self): boolean
	return self.visible
end

function CanvasItem.show(self)
	Variant.setp(self, "visible", true)
end

function CanvasItem.hide(self)
	Variant.setp(self, "visible", false)
end

-- Whether the item and every CanvasItem above it are visible, and the CanvasLayer the topmost of
-- them is a child of. A node that is not a CanvasItem ends the chain.
function CanvasItem.is_visible_in_tree(self): boolean
	if not rawget(self, "_tree") then
		return false
	end
	local n = self
	while true do
		if rawget(n, "visible") == false then
			return false
		end
		local p = n._parent
		if p == nil then
			return true
		elseif rawget(p, "_is_canvas_item") then
			n = p
		else
			return not rawget(p, "_is_canvas_layer") or p.visible ~= false
		end
	end
end

function CanvasItem.move_to_front(self)
	local p = self._parent
	if p then
		p:move_child(self, -1)
	end
end

CanvasItem.set_as_top_level = CanvasItem.set_top_level

function CanvasItem.is_set_as_top_level(self): boolean
	return self.top_level
end

function CanvasItem.set_notify_transform(_self, _v) end

function CanvasItem.set_notify_local_transform(_self, _v) end

function CanvasItem.is_transform_notification_enabled(_self): boolean
	return false
end

function CanvasItem.is_local_transform_notification_enabled(_self): boolean
	return false
end

function CanvasItem.force_update_transform(_self) end

function CanvasItem.get_canvas_item(self)
	return self._id
end

function CanvasItem.get_canvas(self)
	local layer = self._layer
	return layer and layer._id or 0
end

function CanvasItem.get_world_2d(self)
	local vp = Node.get_viewport(self)
	return vp and vp:get_world_2d()
end

function CanvasItem.get_canvas_layer_node(self)
	return self._layer
end

function CanvasItem.set_visibility_layer_bit(self, layer: number, enabled: boolean)
	local bit = bit32.lshift(1, layer)
	if enabled then
		self.visibility_layer = bit32.bor(self.visibility_layer, bit)
	else
		self.visibility_layer = bit32.band(self.visibility_layer, bit32.bnot(bit))
	end
end

function CanvasItem.get_visibility_layer_bit(self, layer: number): boolean
	return bit32.band(self.visibility_layer, bit32.lshift(1, layer)) ~= 0
end

---------------------------------------------------------------------------------------------
-- transform cache
---------------------------------------------------------------------------------------------
local function markDirty(node)
	if rawget(node, "_drawBounds") then Node._invalidateBounds(node) end
	local bp = rawget(node, "_bakedParent")
	if bp then bp._staticDisabled = true end
	node._xd = true
	local hook = node._xform_changed
	if hook then
		hook(node)
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if rawget(c, "_xd") == false and not rawget(c, "top_level") then
			markDirty(c)
		end
	end
end

-- Mark this node and every CanvasItem below it dirty regardless of the current flags
-- (tree enter, reparenting, top_level change).
local function forceDirty(node)
	if node._drawBounds then Node._invalidateBounds(node) end
	local bp = rawget(node, "_bakedParent")
	if bp then bp._staticDisabled = true end
	node._xd = true
	local hook = node._xform_changed
	if hook then
		hook(node)
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._xd ~= nil then
			forceDirty(c)
		end
	end
end

CanvasItem._mark_dirty = markDirty
CanvasItem._force_dirty = forceDirty

-- Local matrix of a Control: rotation / scale around pivot_offset, then position.
local function controlLocal(node)
	local pos = node.position
	local rot = node.rotation
	local sc = node.scale
	local pv = node.pivot_offset
	local a, b, c, d
	if rot == 0 then
		a, b, c, d = sc.x, 0, 0, sc.y
	else
		local cr, sr = cos(rot), sin(rot)
		a, b, c, d = cr * sc.x, sr * sc.x, -sr * sc.y, cr * sc.y
	end
	local px, py = pv.x, pv.y
	-- T(pivot) * RS * T(-pivot), then + position
	local tx = px - (a * px + c * py) + pos.x
	local ty = py - (b * px + d * py) + pos.y
	return a, b, c, d, tx, ty
end

local function updateGlobal(node)
	local a, b, c, d, tx, ty
	if rawget(node, "_ctl") then
		a, b, c, d, tx, ty = controlLocal(node)
	else
		local pos = rawget(node, "position")
		local rot = rawget(node, "rotation") or 0
		local sc = rawget(node, "scale")
		local skew = rawget(node, "skew") or 0
		if pos then
			tx, ty = pos.x, pos.y
		else
			tx, ty = 0, 0
		end
		if rot == 0 and skew == 0 then
			if sc then
				a, b, c, d = sc.x, 0, 0, sc.y
			else
				a, b, c, d = 1, 0, 0, 1
			end
		else
			local sx, sy = if sc then sc.x else 1, if sc then sc.y else 1
			a = cos(rot) * sx
			b = sin(rot) * sx
			c = -sin(rot + skew) * sy
			d = cos(rot + skew) * sy
		end
	end
	local p = node._parent
	if p and p._xd ~= nil and not rawget(node, "top_level") then
		if p._xd then
			updateGlobal(p)
		end
		local pa, pb, pc, pd = p._ga, p._gb, p._gc, p._gd
		if pa == 1 and pb == 0 and pc == 0 and pd == 1 then
			node._ga = a
			node._gb = b
			node._gc = c
			node._gd = d
			node._gx = tx + p._gx
			node._gy = ty + p._gy
		else
			node._ga = pa * a + pc * b
			node._gb = pb * a + pd * b
			node._gc = pa * c + pc * d
			node._gd = pb * c + pd * d
			node._gx = pa * tx + pc * ty + p._gx
			node._gy = pb * tx + pd * ty + p._gy
		end
	else
		node._ga = a
		node._gb = b
		node._gc = c
		node._gd = d
		node._gx = tx
		node._gy = ty
	end
	node._xd = false
end

CanvasItem._update_global = updateGlobal

-- Nearest ancestor that takes part in the transform chain (nil for roots / top-level items).
local function xformParent(node)
	if node.top_level then
		return nil
	end
	local p = node._parent
	if p and p._xd ~= nil then
		return p
	end
	return nil
end

local function globalTransform(self)
	if self._xd then
		updateGlobal(self)
	end
	return Transform2D.raw(vcreate(self._ga, self._gb, 0), vcreate(self._gc, self._gd, 0), vcreate(self._gx, self._gy, 0))
end

function CanvasItem.get_global_transform(self)
	return globalTransform(self)
end

-- inverse-transform a point by a node's global affine
local function toLocalOf(node, x, y)
	if node._xd then
		updateGlobal(node)
	end
	local a, b, c, d = node._ga, node._gb, node._gc, node._gd
	local det = a * d - b * c
	local dx, dy = x - node._gx, y - node._gy
	if det == 0 then
		return 0, 0
	end
	return (d * dx - c * dy) / det, (a * dy - b * dx) / det
end

CanvasItem._to_local_xy = toLocalOf

-- Canvas transform that applies to this item: its CanvasLayer's transform, or the viewport's
-- canvas_transform (camera) when it is on the default canvas.
local function canvasTransform(self)
	local layer = self._layer
	if layer then
		return layer:get_final_transform()
	end
	local vp = Node.get_viewport(self)
	if vp then
		return vp:get_canvas_transform()
	end
	return Transform2D.IDENTITY
end

function CanvasItem.get_canvas_transform(self)
	return canvasTransform(self)
end

function CanvasItem.get_global_transform_with_canvas(self)
	return Transform2D.mul(canvasTransform(self), globalTransform(self))
end

function CanvasItem.get_viewport_transform(self)
	return canvasTransform(self)
end

function CanvasItem.get_screen_transform(self)
	return Transform2D.mul(canvasTransform(self), globalTransform(self))
end

function CanvasItem.get_viewport_rect(self)
	local vp = Node.get_viewport(self)
	if vp then
		return vp:get_visible_rect()
	end
	return Rect2.new(0, 0, 0, 0)
end

function CanvasItem.get_global_mouse_position(self)
	local vp = Node.get_viewport(self)
	if not vp then
		return ZERO
	end
	return Transform2D.xform(Transform2D.affine_inverse(canvasTransform(self)), vp:get_mouse_position())
end

function CanvasItem.get_local_mouse_position(self)
	local g = CanvasItem.get_global_mouse_position(self)
	local x, y = toLocalOf(self, g.x, g.y)
	return vcreate(x, y, 0)
end

function CanvasItem.make_canvas_position_local(self, p)
	local x, y = toLocalOf(self, p.x, p.y)
	return vcreate(x, y, 0)
end

-- A copy of the event with its position in the item's coordinates; other events as they are.
function CanvasItem.make_input_local(self, event)
	local position = event.position
	if position == nil then
		return event
	end
	local transform = Transform2D.affine_inverse(CanvasItem.get_global_transform_with_canvas(self))
	return event:xformed_by(transform)
end

local function findLayer(node)
	local p = node._parent
	while p do
		if p._is_canvas_layer then
			return p
		elseif p._is_canvas_item then
			return p._layer
		elseif p._is_viewport then
			return nil
		end
		p = p._parent
	end
	return nil
end

function CanvasItem._enter_native(self)
	self._layer = findLayer(self)
	self._xd = true
	local hook = self._xform_changed
	if hook then
		hook(self)
	end
	self._redrawPending = false
	Draw.queueRedraw(self)
	-- An item counts as invisible until it is in the tree.
	if (rawget(self, "visibility_changed") or self._notification or self._visibility_changed) and CanvasItem.is_visible_in_tree(self) then
		notifyVisibility(self)
	end
end

function CanvasItem._exit_native(self)
	self._layer = nil
end

function CanvasItem._parented(self)
	forceDirty(self)
end

-- queue_redraw and the draw_* methods
Draw.install(CanvasItem)

---------------------------------------------------------------------------------------------
-- Node2D
---------------------------------------------------------------------------------------------
local Node2D = Class.native("Node2D", CanvasItem)
Node2D._is_node2d = true

Class.prop(Node2D, "position", ZERO, function(self, v)
	self.position = v
	if not self._xd then
		markDirty(self)
	end
end)
Class.prop(Node2D, "rotation", 0, function(self, v)
	self.rotation = v
	if not self._xd then
		markDirty(self)
	end
end)
Class.prop(Node2D, "scale", ONE, function(self, v)
	-- Godot avoids a zero determinant
	local x, y = v.x, v.y
	if x == 0 then
		x = 0.00001
	end
	if y == 0 then
		y = 0.00001
	end
	if x ~= v.x or y ~= v.y then
		v = vcreate(x, y, 0)
	end
	self.scale = v
	if not self._xd then
		markDirty(self)
	end
end)
Class.prop(Node2D, "skew", 0, function(self, v)
	self.skew = v
	if not self._xd then
		markDirty(self)
	end
end)

Class.vprop(Node2D, "rotation_degrees", function(self)
	return math.deg(self.rotation)
end, function(self, v)
	self.rotation = math.rad(v)
	if not self._xd then
		markDirty(self)
	end
end)

Class.vprop(Node2D, "transform", function(self)
	return Transform2D.new(self.rotation, self.scale, self.skew, self.position)
end, function(self, t)
	self.position = t.origin
	self.rotation = Transform2D.get_rotation(t)
	self.scale = Transform2D.get_scale(t)
	self.skew = Transform2D.get_skew(t)
	if not self._xd then
		markDirty(self)
	end
end)

Class.vprop(Node2D, "global_position", function(self)
	if self._xd then
		updateGlobal(self)
	end
	return vcreate(self._gx, self._gy, 0)
end, function(self, v)
	local p = xformParent(self)
	if p then
		local x, y = toLocalOf(p, v.x, v.y)
		self.position = vcreate(x, y, 0)
	else
		self.position = v
	end
	if not self._xd then
		markDirty(self)
	end
end)

Class.vprop(Node2D, "global_rotation", function(self)
	if self._xd then
		updateGlobal(self)
	end
	return atan2(self._gb, self._ga)
end, function(self, v)
	local p = xformParent(self)
	if p then
		if p._xd then
			updateGlobal(p)
		end
		v -= atan2(p._gb, p._ga)
	end
	self.rotation = v
	if not self._xd then
		markDirty(self)
	end
end)

Class.vprop(Node2D, "global_rotation_degrees", function(self)
	if self._xd then
		updateGlobal(self)
	end
	return math.deg(atan2(self._gb, self._ga))
end, function(self, v)
	Node2D.set_global_rotation(self, math.rad(v))
end)

local function globalScaleOf(node)
	if node._xd then
		updateGlobal(node)
	end
	local a, b, c, d = node._ga, node._gb, node._gc, node._gd
	local det = a * d - b * c
	local sy = sqrt(c * c + d * d)
	if det < 0 then
		sy = -sy
	end
	return sqrt(a * a + b * b), sy
end

Class.vprop(Node2D, "global_scale", function(self)
	local sx, sy = globalScaleOf(self)
	return vcreate(sx, sy, 0)
end, function(self, v)
	local p = xformParent(self)
	if p then
		local sx, sy = globalScaleOf(p)
		v = vcreate(v.x / sx, v.y / sy, 0)
	end
	Node2D.set_scale(self, v)
end)

Class.vprop(Node2D, "global_skew", function(self)
	return Transform2D.get_skew(globalTransform(self))
end, function(self, v)
	local p = xformParent(self)
	if p then
		v -= Transform2D.get_skew(globalTransform(p))
	end
	Node2D.set_skew(self, v)
end)

Class.vprop(Node2D, "global_transform", globalTransform, function(self, t)
	local p = xformParent(self)
	if p then
		t = Transform2D.mul(Transform2D.affine_inverse(globalTransform(p)), t)
	end
	Node2D.set_transform(self, t)
end)

function Node2D.get_transform(self)
	return Transform2D.new(self.rotation, self.scale, self.skew, self.position)
end

function Node2D.translate(self, offset)
	Node2D.set_position(self, self.position + offset)
end

function Node2D.global_translate(self, offset)
	Node2D.set_global_position(self, Node2D.get_global_position(self) + offset)
end

function Node2D.rotate(self, radians: number)
	Node2D.set_rotation(self, self.rotation + radians)
end

function Node2D.apply_scale(self, ratio)
	Node2D.set_scale(self, self.scale * ratio)
end

function Node2D.move_local_x(self, delta: number, scaled: boolean?)
	local t = Node2D.get_transform(self)
	local m = t.x
	if not scaled then
		m = V2.normalized(m)
	end
	Node2D.set_position(self, self.position + m * delta)
end

function Node2D.move_local_y(self, delta: number, scaled: boolean?)
	local t = Node2D.get_transform(self)
	local m = t.y
	if not scaled then
		m = V2.normalized(m)
	end
	Node2D.set_position(self, self.position + m * delta)
end

function Node2D.to_local(self, globalPoint)
	local x, y = toLocalOf(self, globalPoint.x, globalPoint.y)
	return vcreate(x, y, 0)
end

function Node2D.to_global(self, localPoint)
	if self._xd then
		updateGlobal(self)
	end
	local x, y = localPoint.x, localPoint.y
	return vcreate(self._ga * x + self._gc * y + self._gx, self._gb * x + self._gd * y + self._gy, 0)
end

function Node2D.get_angle_to(self, point): number
	local x, y = toLocalOf(self, point.x, point.y)
	-- Godot: (to_local(point) * get_scale()).angle()
	local s = self.scale
	return atan2(y * s.y, x * s.x)
end

function Node2D.look_at(self, point)
	Node2D.rotate(self, Node2D.get_angle_to(self, point))
end

function Node2D.get_relative_transform_to_parent(self, parent)
	if parent == self then
		return Transform2D.IDENTITY
	end
	local p = self._parent
	if p == parent or p == nil or p._xd == nil then
		return Node2D.get_transform(self)
	end
	return Transform2D.mul(Node2D.get_relative_transform_to_parent(p, parent), Node2D.get_transform(self))
end

function Node2D.set_z_index(self, z: number)
	self.z_index = z
end

function Node2D.set_z_as_relative(self, v: boolean)
	self.z_as_relative = v
end

function Node2D.set_y_sort_enabled(self, v: boolean)
	self.y_sort_enabled = v
end

---------------------------------------------------------------------------------------------
-- CanvasLayer
---------------------------------------------------------------------------------------------
local CanvasLayer = Class.native("CanvasLayer", Node)
CanvasLayer._is_canvas_layer = true
Class.signal(CanvasLayer, "visibility_changed")

Class.prop(CanvasLayer, "layer", 1, function(self, v)
	self.layer = v
	local vp = self._viewport
	if vp then
		vp._layersDirty = true
		if vp._gui then
			vp._gui.dirty = true
		end
	end
end)
Class.prop(CanvasLayer, "visible", true, function(self, v)
	v = v and true or false
	if self.visible == v then
		return
	end
	self.visible = v
	local bp = rawget(self, "_bakedParent")
	if bp then bp._staticDisabled = true end
	emit(self, "visibility_changed")
	if self._tree then
		local ch = self._children
		for i = 1, #ch do
			local c = ch[i]
			if c._is_canvas_item and c.visible then
				propagateVisibility(c, v)
			end
		end
	end
end)
Class.prop(CanvasLayer, "offset", ZERO)
Class.prop(CanvasLayer, "rotation", 0)
Class.prop(CanvasLayer, "scale", ONE)
Class.prop(CanvasLayer, "follow_viewport_enabled", false)
Class.prop(CanvasLayer, "follow_viewport_scale", 1)
Class.prop(CanvasLayer, "custom_viewport", nil)
Class.vprop(CanvasLayer, "transform", function(self)
	return Transform2D.new(self.rotation, self.scale, 0, self.offset)
end, function(self, t)
	self.offset = t.origin
	self.rotation = Transform2D.get_rotation(t)
	self.scale = Transform2D.get_scale(t)
end)

function CanvasLayer.show(self)
	Variant.setp(self, "visible", true)
end

function CanvasLayer.hide(self)
	Variant.setp(self, "visible", false)
end

function CanvasLayer.is_visible(self): boolean
	return self.visible
end

function CanvasLayer.get_final_transform(self)
	local t = Transform2D.new(self.rotation, self.scale, 0, self.offset)
	if self.follow_viewport_enabled then
		local vp = self._viewport
		if vp then
			return Transform2D.mul(vp:get_canvas_transform(), t)
		end
	end
	return t
end

function CanvasLayer.get_canvas(self)
	return self._id
end

function CanvasLayer._enter_native(self)
	local vp = Node.get_viewport(self)
	self._viewport = vp
	if vp then
		vp._layers[self] = true
		vp._layersDirty = true
	end
end

function CanvasLayer._exit_native(self)
	local vp = self._viewport
	if vp then
		vp._layers[self] = nil
		vp._layersDirty = true
	end
	self._viewport = nil
end

---------------------------------------------------------------------------------------------
-- World2D (the physics space handle; filled in by the physics module)
---------------------------------------------------------------------------------------------
local World2D = Class.native("World2D", ObjectModule.Resource)
Class.prop(World2D, "direct_space_state", nil)
Class.prop(World2D, "space", 0)
Class.prop(World2D, "canvas", 0)
Class.prop(World2D, "navigation_map", 0)

---------------------------------------------------------------------------------------------
-- Viewport / Window / SubViewport
---------------------------------------------------------------------------------------------
local Viewport = Class.native("Viewport", Node)
Viewport._is_viewport = true
Class.signal(Viewport, "size_changed")
Class.signal(Viewport, "gui_focus_changed")

Class.prop(Viewport, "canvas_transform", Transform2D.IDENTITY)
Class.prop(Viewport, "global_canvas_transform", Transform2D.IDENTITY)
Class.prop(Viewport, "transparent_bg", false)
Class.prop(Viewport, "disable_3d", false)
Class.prop(Viewport, "snap_2d_transforms_to_pixel", false)
Class.prop(Viewport, "snap_2d_vertices_to_pixel", false)
Class.prop(Viewport, "canvas_item_default_texture_filter", 1)
Class.prop(Viewport, "gui_disable_input", false)
Class.prop(Viewport, "world_2d", nil)
Class.prop(Viewport, "world_3d", nil)
Class.prop(Viewport, "own_world_3d", false)
Class.prop(Viewport, "audio_listener_enable_2d", false)
Class.prop(Viewport, "physics_object_picking", false)
-- Godot's default window size. Main.boot gives the root viewport the project's base size.
Viewport._size = vcreate(1152, 648, 0)
Viewport._mouse = ZERO
Viewport._camera = nil
Viewport._inputHandled = false
Viewport._layersDirty = true
Viewport._focusOwner = nil
Viewport._gui = nil

function Viewport.__init(self)
	self._layers = {}
	self._cameras = {}
	self._guiRoots = {} -- the controls with no control above them
	self._parallax = {}
end

function Viewport.get_world_2d(self)
	local w = self.world_2d
	if w == nil then
		w = Class.instantiate(World2D)
		self.world_2d = w
	end
	return w
end

function Viewport.find_world_2d(self)
	return Viewport.get_world_2d(self)
end

-- The 3D world of this viewport: its own, else the one it was given, else that of the
-- viewport it is drawn in. The root viewport makes one when it is first asked.
function Viewport.find_world_3d(self)
	local w = self.world_3d
	if w then
		return w
	end
	local parent = if self.own_world_3d then nil else (self._parent and Node.get_viewport(self._parent))
	if parent then
		return Viewport.find_world_3d(parent)
	end
	w = Class.instantiate(Class.byName.World3D)
	self.world_3d = w
	return w
end

function Viewport.get_world_3d(self)
	return Viewport.find_world_3d(self)
end

function Viewport.get_camera_3d(self)
	return rawget(self, "_camera3d")
end

function Viewport.get_visible_rect(self)
	return Rect2.new(ZERO, self._size)
end

function Viewport.get_canvas_transform(self)
	local cam = self._camera
	if cam and cam._xfDirty then
		cam:_update_scroll()
	end
	return self.canvas_transform
end

function Viewport.set_canvas_transform(self, t)
	self.canvas_transform = t
end

function Viewport.get_final_transform(_self)
	return Transform2D.IDENTITY
end

function Viewport.get_screen_transform(_self)
	return Transform2D.IDENTITY
end

function Viewport.get_mouse_position(self)
	return self._mouse
end

function Viewport.warp_mouse(self, pos)
	self._mouse = pos
end

function Viewport.get_camera_2d(self)
	return self._camera
end

function Viewport.set_input_as_handled(self)
	self._inputHandled = true
	local tree = self._tree
	if tree and tree.root ~= self then
		tree.root._inputHandled = true
	end
end

function Viewport.is_input_handled(self): boolean
	return self._inputHandled
end

-- What controls need of a viewport is in gui/Gui.luau, which adds gui_get_focus_owner,
-- gui_release_focus and the like.
function Viewport.gui_is_dragging(_self): boolean
	return false
end

function Viewport.get_texture(self)
	local t = self._texture
	if t == nil then
		local VT = Class.byName.ViewportTexture
		t = Class.instantiate(VT)
		t._viewport = self
		self._texture = t
	end
	return t
end

function Viewport.get_viewport_rid(self)
	return self._id
end

function Viewport.update_mouse_cursor_state(_self) end

function Viewport.push_input(self, event, _local)
	local tree = self._tree
	if tree then
		tree:_dispatch_input(event)
	end
end

-- Gives the viewport another size: the controls in it lay themselves out again.
function Viewport._resize(self, size)
	self._size = size
	emit(self, "size_changed")
	if next(self._guiRoots) then
		Class.byName.Control._viewport_resized(self)
	end
end

local Window = Class.native("Window", Viewport)
Window._is_window = true
Window.MODE_WINDOWED = 0
Window.MODE_MINIMIZED = 1
Window.MODE_MAXIMIZED = 2
Window.MODE_FULLSCREEN = 3
Window.MODE_EXCLUSIVE_FULLSCREEN = 4
Window.CONTENT_SCALE_MODE_DISABLED = 0
Window.CONTENT_SCALE_MODE_CANVAS_ITEMS = 1
Window.CONTENT_SCALE_MODE_VIEWPORT = 2
Window.CONTENT_SCALE_ASPECT_KEEP = 1
Class.signal(Window, "close_requested")
Class.signal(Window, "focus_entered")
Class.signal(Window, "focus_exited")
Class.signal(Window, "window_input")
Class.signal(Window, "files_dropped")
Class.signal(Window, "mouse_entered")
Class.signal(Window, "mouse_exited")
Class.signal(Window, "go_back_requested")
Class.signal(Window, "visibility_changed")
Class.signal(Window, "about_to_popup")
Class.signal(Window, "theme_changed")
Class.signal(Window, "dpi_changed")
Class.signal(Window, "titlebar_changed")

Class.prop(Window, "title", "")
Class.prop(Window, "mode", 0, function(self, v)
	self.mode = v
	local DS = Window._displayServer
	if DS then
		DS.window_set_mode(v)
	end
end)
Class.prop(Window, "visible", true)
Class.prop(Window, "borderless", false)
Class.prop(Window, "unresizable", false)
Class.prop(Window, "always_on_top", false)
Class.prop(Window, "content_scale_mode", 2)
Class.prop(Window, "content_scale_aspect", 1)
Class.prop(Window, "content_scale_factor", 1)
Class.prop(Window, "content_scale_size", Viewport._size)
Class.prop(Window, "min_size", ZERO)
Class.prop(Window, "max_size", ZERO)
Class.prop(Window, "position", ZERO)
Class.prop(Window, "current_screen", 0)
Class.prop(Window, "theme", nil)
Class.vprop(Window, "size", function(self)
	return self._windowSize or self._size
end, function(self, v)
	self._windowSize = v
end)

function Window.move_to_center(_self) end

function Window.grab_focus(_self) end

function Window.has_focus(_self): boolean
	return true
end

function Window.is_embedded(_self): boolean
	return false
end

function Window.get_window_id(_self): number
	return 0
end

function Window.get_contents_minimum_size(_self)
	return ZERO
end

function Window.get_size_with_decorations(self)
	return Window.get_size(self)
end

function Window.set_flag(_self, _flag, _enabled) end

function Window.get_flag(_self, _flag): boolean
	return false
end

function Window.request_attention(_self) end

function Window.show(_self) end

function Window.hide(_self) end

function Window.is_visible(_self): boolean
	return true
end

local SubViewport = Class.native("SubViewport", Viewport)
-- Display owns labels for previously shown sources, even after the viewport
-- drops out of the renderer's weak set. Retire its image on resize or free.
function Viewport._releaseTarget(self)
	local rt = self._rt
	if rt then
		self._rt = nil
		rt.src.dead = true
		if rt.img and rt.release then rt.release(rt.img) end
	end
end
Viewport._predelete = Viewport._releaseTarget
SubViewport.UPDATE_DISABLED = 0
SubViewport.UPDATE_ONCE = 1
SubViewport.UPDATE_WHEN_VISIBLE = 2
SubViewport.UPDATE_WHEN_PARENT_VISIBLE = 3
SubViewport.UPDATE_ALWAYS = 4
SubViewport.CLEAR_MODE_ALWAYS = 0
Class.prop(SubViewport, "size_2d_override", ZERO)
Class.prop(SubViewport, "size_2d_override_stretch", false)
Class.prop(SubViewport, "render_target_clear_mode", 0)
Class.prop(SubViewport, "render_target_update_mode", 2)
Class.vprop(SubViewport, "size", function(self)
	return self._size
end, function(self, v)
	Viewport._resize(self, v)
end)

---------------------------------------------------------------------------------------------
-- Camera2D
---------------------------------------------------------------------------------------------
local Camera2D = Class.native("Camera2D", Node2D)
Camera2D.ANCHOR_MODE_FIXED_TOP_LEFT = 0
Camera2D.ANCHOR_MODE_DRAG_CENTER = 1
Camera2D.CAMERA2D_PROCESS_PHYSICS = 0
Camera2D.CAMERA2D_PROCESS_IDLE = 1

local function camDirty(self)
	self._xfDirty = true
end
Camera2D._xform_changed = camDirty
Camera2D._xfDirty = true
Camera2D._first = true
Camera2D._camPos = ZERO
Camera2D._smoothPos = ZERO
Camera2D._angle = 0
Camera2D._screenCenter = ZERO

local function camProp(name, default)
	Class.prop(Camera2D, name, default, function(self, v)
		self[name] = v
		self._xfDirty = true
	end)
end
camProp("offset", ZERO)
camProp("anchor_mode", 1)
camProp("ignore_rotation", true)
camProp("zoom", ONE)
camProp("limit_enabled", true)
camProp("limit_left", -10000000)
camProp("limit_top", -10000000)
camProp("limit_right", 10000000)
camProp("limit_bottom", 10000000)
camProp("limit_smoothed", false)
camProp("position_smoothing_enabled", false)
camProp("position_smoothing_speed", 5)
camProp("rotation_smoothing_enabled", false)
camProp("rotation_smoothing_speed", 5)
camProp("drag_horizontal_enabled", false)
camProp("drag_vertical_enabled", false)
camProp("drag_horizontal_offset", 0)
camProp("drag_vertical_offset", 0)
camProp("drag_left_margin", 0.2)
camProp("drag_top_margin", 0.2)
camProp("drag_right_margin", 0.2)
camProp("drag_bottom_margin", 0.2)
Class.prop(Camera2D, "enabled", true, function(self, v)
	self.enabled = v
	if not self._tree then
		return
	end
	local vp = self._viewport
	if v and vp and vp._camera == nil then
		Camera2D.make_current(self)
	elseif not v and vp and vp._camera == self then
		Camera2D.clear_current(self)
	end
end)
Class.prop(Camera2D, "process_callback", 1, function(self, v)
	self.process_callback = v
	if self._tree then
		Node.set_process_internal(self, v == 1)
		Node.set_physics_process_internal(self, v == 0)
	end
end)
Class.prop(Camera2D, "editor_draw_screen", true)
Class.prop(Camera2D, "editor_draw_limits", false)
Class.prop(Camera2D, "editor_draw_drag_margin", false)
Class.prop(Camera2D, "custom_viewport", nil)

function Camera2D.get_camera_transform(self)
	local vp = self._viewport
	if not self._tree or not vp then
		return Transform2D.IDENTITY
	end
	local screen = vp._size
	local zoom = self.zoom
	local zsx, zsy = 1 / zoom.x, 1 / zoom.y
	if self._xd then
		updateGlobal(self)
	end
	local nx, ny = self._gx, self._gy
	local cx, cy = self._camPos.x, self._camPos.y
	local rx, ry
	local center = self.anchor_mode == 1
	local lenabled = self.limit_enabled
	local ll, lt, lr, lb = self.limit_left, self.limit_top, self.limit_right, self.limit_bottom
	if not self._first then
		if center then
			if self.drag_horizontal_enabled then
				cx = math.min(cx, nx + screen.x * 0.5 * zsx * self.drag_left_margin)
				cx = math.max(cx, nx - screen.x * 0.5 * zsx * self.drag_right_margin)
			else
				local o = self.drag_horizontal_offset
				if o < 0 then
					cx = nx + screen.x * 0.5 * self.drag_right_margin * o
				else
					cx = nx + screen.x * 0.5 * self.drag_left_margin * o
				end
			end
			if self.drag_vertical_enabled then
				cy = math.min(cy, ny + screen.y * 0.5 * zsy * self.drag_top_margin)
				cy = math.max(cy, ny - screen.y * 0.5 * zsy * self.drag_bottom_margin)
			else
				local o = self.drag_vertical_offset
				if o < 0 then
					cy = ny + screen.y * 0.5 * self.drag_bottom_margin * o
				else
					cy = ny + screen.y * 0.5 * self.drag_top_margin * o
				end
			end
		else
			cx, cy = nx, ny
		end
		local sox = center and screen.x * 0.5 * zsx or 0
		local soy = center and screen.y * 0.5 * zsy or 0
		local rpx, rpy = cx - sox, cy - soy
		local rw, rh = screen.x * zsx, screen.y * zsy
		if lenabled and self.limit_smoothed then
			if rw > lr - ll then
				cx -= rpx + (rw - lr - ll) / 2
			elseif rpx < ll then
				cx -= rpx - ll
			elseif rpx + rw > lr then
				cx -= rpx + rw - lr
			end
			if rh > lb - lt then
				cy -= rpy + (rh - lb - lt) / 2
			elseif rpy < lt then
				cy -= rpy - lt
			elseif rpy + rh > lb then
				cy -= rpy + rh - lb
			end
		end
		if self.position_smoothing_enabled then
			local tree = self._tree
			local delta = self.process_callback == 0 and tree._physicsDelta or tree._processDelta
			local c = self.position_smoothing_speed * delta
			local sp = self._smoothPos
			rx = (cx - sp.x) * c + sp.x
			ry = (cy - sp.y) * c + sp.y
			self._smoothPos = vcreate(rx, ry, 0)
		else
			rx, ry = cx, cy
			self._smoothPos = vcreate(cx, cy, 0)
		end
		self._camPos = vcreate(cx, cy, 0)
	else
		rx, ry = nx, ny
		self._camPos = vcreate(nx, ny, 0)
		self._smoothPos = self._camPos
		self._first = false
	end
	local sox = center and screen.x * 0.5 * zsx or 0
	local soy = center and screen.y * 0.5 * zsy or 0
	local angle = 0
	if not self.ignore_rotation then
		local target = atan2(self._gb, self._ga)
		if self.rotation_smoothing_enabled then
			local tree = self._tree
			local step = self.rotation_smoothing_speed * (self.process_callback == 0 and tree._physicsDelta or tree._processDelta)
			local diff = math.fmod(target - self._angle, math.pi * 2)
			diff = math.fmod(2 * diff, math.pi * 2) - diff
			angle = self._angle + diff * step
		else
			angle = target
		end
		self._angle = angle
		local ca, sa = cos(angle), sin(angle)
		sox, soy = sox * ca - soy * sa, sox * sa + soy * ca
	end
	local px, py = rx - sox, ry - soy
	local rw, rh = screen.x * zsx, screen.y * zsy
	if lenabled and (not self.position_smoothing_enabled or not self.limit_smoothed) then
		local brx, bry = px + 2 * (rx - px), py + 2 * (ry - py)
		if brx - px > lr - ll then
			px = (ll + lr - (brx - px)) / 2
		elseif px < ll then
			px = ll
		elseif brx > lr then
			px = lr - (brx - px)
		end
		if bry - py > lb - lt then
			py = (lt + lb - (bry - py)) / 2
		elseif py < lt then
			py = lt
		elseif bry > lb then
			py = lb - (bry - py)
		end
	end
	local off = self.offset
	px += off.x
	py += off.y
	local _ = rw + rh
	-- xform: basis = scale(zoom_scale) [rotated], origin = screen_rect.position
	local a, b, c, d
	if angle ~= 0 then
		-- Godot's set_rotation keeps the scale of each basis column
		a, b = cos(angle) * zsx, sin(angle) * zsx
		c, d = -sin(angle) * zsy, cos(angle) * zsy
	else
		a, b, c, d = zsx, 0, 0, zsy
	end
	local hx, hy = screen.x * 0.5, screen.y * 0.5
	self._screenCenter = vcreate(a * hx + c * hy + px, b * hx + d * hy + py, 0)
	local t = Transform2D.raw(vcreate(a, b, 0), vcreate(c, d, 0), vcreate(px, py, 0))
	return Transform2D.affine_inverse(t)
end

function Camera2D._update_scroll(self)
	local vp = self._viewport
	if not self._tree or not vp then
		return
	end
	if vp._camera == self then
		self._xfDirty = false
		local xform = Camera2D.get_camera_transform(self)
		vp.canvas_transform = xform
		local screen = vp._size
		local center = self.anchor_mode == 1
		local screenOffset = center and screen * 0.5 or ZERO
		local adj = self._screenCenter - screen * 0.5
		for node in vp._parallax do
			node:_camera_moved(xform, screenOffset, adj)
		end
	end
end

function Camera2D._internal_process(self, _delta)
	Camera2D._update_scroll(self)
end

function Camera2D._internal_physics_process(self, _delta)
	Camera2D._update_scroll(self)
end

function Camera2D._enter_native(self)
	Node2D._enter_native(self)
	local vp = Node.get_viewport(self)
	self._viewport = vp
	if vp then
		vp._cameras[self] = true
		if self.enabled and vp._camera == nil then
			Camera2D.make_current(self)
		end
	end
	Node.set_process_internal(self, self.process_callback == 1)
	Node.set_physics_process_internal(self, self.process_callback == 0)
	self._first = true
	Camera2D._update_scroll(self)
end

function Camera2D._exit_native(self)
	local vp = self._viewport
	if vp then
		vp._cameras[self] = nil
		if vp._camera == self then
			vp._camera = nil
			vp.canvas_transform = Transform2D.IDENTITY
			-- another enabled camera takes over
			for cam in vp._cameras do
				if cam.enabled and cam._tree then
					Camera2D.make_current(cam)
					break
				end
			end
		end
	end
	self._viewport = nil
	Node2D._exit_native(self)
end

function Camera2D.make_current(self)
	local vp = self._viewport
	if not vp or not self.enabled then
		return
	end
	vp._camera = self
	self._xfDirty = true
	Camera2D._update_scroll(self)
end

function Camera2D.clear_current(self)
	local vp = self._viewport
	if vp and vp._camera == self then
		vp._camera = nil
		vp.canvas_transform = Transform2D.IDENTITY
	end
end

function Camera2D.is_current(self): boolean
	local vp = self._viewport
	return vp ~= nil and vp._camera == self
end

function Camera2D.get_screen_center_position(self)
	return self._screenCenter
end

function Camera2D.get_target_position(self)
	return self._camPos
end

function Camera2D.reset_smoothing(self)
	if self._xd then
		updateGlobal(self)
	end
	self._smoothPos = self._camPos
	Camera2D._update_scroll(self)
end

function Camera2D.force_update_scroll(self)
	Camera2D._update_scroll(self)
end

function Camera2D.align(self)
	if self._xd then
		updateGlobal(self)
	end
	self._camPos = vcreate(self._gx, self._gy, 0)
	Camera2D._update_scroll(self)
end

function Camera2D.set_limit(self, side: number, value: number)
	local names = { [0] = "limit_left", "limit_top", "limit_right", "limit_bottom" }
	self[names[side]] = value
	self._xfDirty = true
end

function Camera2D.get_limit(self, side: number): number
	local names = { [0] = "limit_left", "limit_top", "limit_right", "limit_bottom" }
	return self[names[side]]
end

function Camera2D.set_drag_margin(self, side: number, value: number)
	local names = { [0] = "drag_left_margin", "drag_top_margin", "drag_right_margin", "drag_bottom_margin" }
	self[names[side]] = value
end

function Camera2D.get_drag_margin(self, side: number): number
	local names = { [0] = "drag_left_margin", "drag_top_margin", "drag_right_margin", "drag_bottom_margin" }
	return self[names[side]]
end

---------------------------------------------------------------------------------------------
-- CanvasModulate / Marker2D / RemoteTransform2D
---------------------------------------------------------------------------------------------
local CanvasModulate = Class.native("CanvasModulate", Node2D)
CanvasModulate._is_canvas_modulate = true
Class.prop(CanvasModulate, "color", WHITE)

function CanvasModulate._enter_native(self)
	Node2D._enter_native(self)
	local vp = Node.get_viewport(self)
	self._viewport = vp
	if vp then
		local list = rawget(vp, "_modulates")
		if not list then
			list = {}
			vp._modulates = list
		end
		list[self] = true
	end
end

function CanvasModulate._exit_native(self)
	local vp = self._viewport
	if vp then
		local list = rawget(vp, "_modulates")
		if list then
			list[self] = nil
		end
	end
	self._viewport = nil
	Node2D._exit_native(self)
end

local Marker2D = Class.native("Marker2D", Node2D)
Class.prop(Marker2D, "gizmo_extents", 10)

local _ = { abs, floor, Array, Signal }

return {
	CanvasItem = CanvasItem,
	Node2D = Node2D,
	CanvasLayer = CanvasLayer,
	Viewport = Viewport,
	Window = Window,
	SubViewport = SubViewport,
	Camera2D = Camera2D,
	CanvasModulate = CanvasModulate,
	Marker2D = Marker2D,
	World2D = World2D,
}
