--!nonstrict
--!native
-- Control: the rectangle of an interface element, its minimum size, its theme items and what it
-- is told about (scene/gui/control.cpp).
--
-- `position` and `size` are what the last layout gave: the anchors and offsets make a rectangle
-- in the parent's (none outside a tree), and the minimum size widens it in the direction it
-- grows. Layout direction is always left to right.
--
-- NOTIFICATIONS. `Object.notification(self, what)` calls `_on_note(self, what)`, the engine's
-- part, and then the script's `_notification`. A class that listens defines `_on_note` and calls
-- that of its parent class first.
--
-- MINIMUM SIZE. A class overrides `get_minimum_size`; a script's `_get_minimum_size` counts for
-- classes that do not. What a class draws, it draws in `_draw_native`, with the theme items of
-- `Themes.items(self)` (see Theme.luau).

local Class = require("../core/Class")
local Types = require("../core/Types")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Platform = require("../core/Platform")
local CanvasItems = require("./CanvasItem")
local CanvasItem = CanvasItems.CanvasItem
local Object = require("./Object").Object
local Themes = require("./Theme")
local Focus = require("./gui/Focus")
local Gui = require("./gui/Gui")

local vcreate = vector.create
local abs, max = math.abs, math.max
local Rect2, Transform2D = Types.Rect2, Types.Transform2D
local emit = Object._emit
local defer = Signal.defer
local markDirty = CanvasItem._mark_dirty
local ZERO = vcreate(0, 0, 0)
local ONE = vcreate(1, 1, 0)
local EPSILON = 0.00001

local RESIZED, FOCUS_ENTER, FOCUS_EXIT, THEME_CHANGED, TRANSLATION_CHANGED, LAYOUT_DIRECTION_CHANGED = 40, 43, 44, 45, 2010, 49
local MOUSE_ENTER, MOUSE_EXIT = 41, 42
local WINDOW_THEME_CHANGED = 32

local Control = Class.native("Control", CanvasItem)
Control._ctl = true
-- What a script or a class may define. A miss would go the long way through the class.
Control._has_point = false
Control._gui_input = false
Control._gui_native = false
Control._is_container = false
Control._scrolls = false
Control.NOTIFICATION_RESIZED = RESIZED

for _, name in { "resized", "minimum_size_changed", "size_flags_changed", "theme_changed", "gui_input", "mouse_entered",
	"mouse_exited", "focus_entered", "focus_exited" } do
	Class.signal(Control, name)
end

local note = Object.notification

---------------------------------------------------------------------------------------------
-- layout
---------------------------------------------------------------------------------------------
-- The CanvasItem the control's anchors refer to; nil when that is the viewport.
local function parentItem(self)
	if self.top_level then
		return nil
	end
	local p = self._parent
	return if p and p._is_canvas_item then p else nil
end

-- get_parent_anchorable_rect().size
local function area(self)
	if not rawget(self, "_tree") then
		return ZERO
	end
	local p = parentItem(self)
	if p then
		if p._ctl then
			return p.size
		end
		local rect = p.get_anchorable_rect
		return if rect then rect(p).size else ZERO
	end
	return self:get_viewport()._size
end

local function near(a: number, b: number): boolean
	return a == b or abs(a - b) < max(EPSILON * abs(a), EPSILON)
end

local combinedMinimum

local function sizeChanged(self)
	local parent = area(self)
	local left = self.offset_left + self.anchor_left * parent.x
	local top = self.offset_top + self.anchor_top * parent.y
	local width = self.offset_right + self.anchor_right * parent.x - left
	local height = self.offset_bottom + self.anchor_bottom * parent.y - top
	local minimum = combinedMinimum(self)
	if minimum.x > width then
		local grow = self.grow_horizontal
		if grow == 0 then
			left += width - minimum.x
		elseif grow == 2 then
			left += 0.5 * (width - minimum.x)
		end
		width = minimum.x
	end
	if minimum.y > height then
		local grow = self.grow_vertical
		if grow == 0 then
			top += height - minimum.y
		elseif grow == 2 then
			top += 0.5 * (height - minimum.y)
		end
		height = minimum.y
	end
	local position, size = vcreate(left, top, 0), vcreate(width, height, 0)
	local oldPosition, oldSize = self.position, self.size
	local moved, sized = position ~= oldPosition, size ~= oldSize
	if not moved and not sized then
		return
	end
	self.position = position
	self.size = size
	if moved or sized then
		markDirty(self)
	end
	if rawget(self, "_tree") then
		local really = sized and not (near(size.x, oldSize.x) and near(size.y, oldSize.y))
		if really or not (near(position.x, oldPosition.x) and near(position.y, oldPosition.y)) then
			if really then
				self:queue_redraw()
			end
			emit(self, "item_rect_changed")
			local children = self._children
			for i = 1, #children do
				local child = children[i]
				if child and child._ctl and not child.top_level and rawget(child, "_tree") then
					sizeChanged(child)
				end
			end
			if really then
				note(self, RESIZED)
			end
		end
	end
end
Control._size_changed = sizeChanged

-- The controls whose anchors refer to the viewport follow its size.
function Control._viewport_resized(viewport)
	for root in viewport._guiRoots do
		if rawget(root, "_tree") and not parentItem(root) then
			sizeChanged(root)
		end
	end
end

local SIDES = { [0] = "left", "top", "right", "bottom" }
local ANCHOR, OFFSET = {}, {}
for i, side in SIDES do
	ANCHOR[i], OFFSET[i] = "anchor_" .. side, "offset_" .. side
end

local function setAnchor(self, side: number, anchor: number, keepOffset: boolean?, pushOpposite: boolean?)
	local parent = area(self)
	local range = if side % 2 == 0 then parent.x else parent.y
	local opposite = (side + 2) % 4
	local mine, other = ANCHOR[side], ANCHOR[opposite]
	local before = self[OFFSET[side]] + self[mine] * range
	local beforeOpposite = self[OFFSET[opposite]] + self[other] * range
	self[mine] = anchor
	if (side < 2 and anchor > self[other]) or (side >= 2 and anchor < self[other]) then
		if pushOpposite then
			self[other] = anchor
		else
			self[mine] = self[other]
		end
	end
	if not keepOffset then
		self[OFFSET[side]] = before - self[mine] * range
		if pushOpposite then
			self[OFFSET[opposite]] = beforeOpposite - self[other] * range
		end
	end
	if rawget(self, "_tree") then
		sizeChanged(self)
	end
	self:queue_redraw()
end

local function setOffset(self, side: number, value: number)
	local name = OFFSET[side]
	if self[name] ~= value then
		self[name] = value
		sizeChanged(self)
	end
end

for i, side in SIDES do
	-- as a property, an anchor leaves the offset and pushes the opposite anchor along
	Class.prop(Control, "anchor_" .. side, 0, function(self, v)
		setAnchor(self, i, v, true, true)
	end)
	Class.prop(Control, "offset_" .. side, 0, function(self, v)
		setOffset(self, i, v)
	end)
end

function Control.set_anchor(self, side: number, anchor: number, keepOffset: boolean?, pushOpposite: boolean?)
	setAnchor(self, side, anchor, keepOffset, if pushOpposite == nil then true else pushOpposite)
end

function Control.get_anchor(self, side: number): number
	return self[ANCHOR[side]]
end

Control.set_offset = setOffset

function Control.get_offset(self, side: number): number
	return self[OFFSET[side]]
end

function Control.set_anchor_and_offset(self, side: number, anchor: number, offset: number, pushOpposite: boolean?)
	setAnchor(self, side, anchor, false, pushOpposite)
	setOffset(self, side, offset)
end

function Control.set_begin(self, p)
	if self.offset_left ~= p.x or self.offset_top ~= p.y then
		self.offset_left, self.offset_top = p.x, p.y
		sizeChanged(self)
	end
end

function Control.set_end(self, p)
	if self.offset_right ~= p.x or self.offset_bottom ~= p.y then
		self.offset_right, self.offset_bottom = p.x, p.y
		sizeChanged(self)
	end
end

function Control.get_begin(self)
	return vcreate(self.offset_left, self.offset_top, 0)
end

function Control.get_end(self)
	return vcreate(self.offset_right, self.offset_bottom, 0)
end

for _, name in { "grow_horizontal", "grow_vertical" } do
	Class.prop(Control, name, 1, function(self, v)
		if self[name] ~= v then
			self[name] = v
			sizeChanged(self)
		end
	end)
end

-- The offsets, or with `keepOffsets` the anchors, of a rectangle in the parent.
local function place(self, x: number, y: number, w: number, h: number, keepOffsets: boolean?)
	local parent = area(self)
	if keepOffsets then
		if parent.x == 0 or parent.y == 0 then
			Platform.warn("the anchors of a control cannot be computed in a parent without a size")
			return
		end
		self.anchor_left = (x - self.offset_left) / parent.x
		self.anchor_top = (y - self.offset_top) / parent.y
		self.anchor_right = (x + w - self.offset_right) / parent.x
		self.anchor_bottom = (y + h - self.offset_bottom) / parent.y
	else
		self.offset_left = x - self.anchor_left * parent.x
		self.offset_top = y - self.anchor_top * parent.y
		self.offset_right = x + w - self.anchor_right * parent.x
		self.offset_bottom = y + h - self.anchor_bottom * parent.y
	end
end

local function setPosition(self, p, keepOffsets: boolean?)
	local size = self.size
	place(self, p.x, p.y, size.x, size.y, keepOffsets)
	sizeChanged(self)
end

local function setSize(self, v, keepOffsets: boolean?)
	local minimum = combinedMinimum(self)
	local position = self.position
	place(self, position.x, position.y, max(v.x, minimum.x), max(v.y, minimum.y), keepOffsets)
	sizeChanged(self)
end

Class.prop(Control, "position", ZERO, setPosition)
Class.prop(Control, "size", ZERO, setSize)

function Control.reset_size(self)
	setSize(self, ZERO)
end

-- What a container gives a child: its rectangle, with the anchors at the top left corner.
local function setRect(self, x: number, y: number, w: number, h: number)
	self.anchor_left, self.anchor_top, self.anchor_right, self.anchor_bottom = 0, 0, 0, 0
	self.offset_left, self.offset_top, self.offset_right, self.offset_bottom = x, y, x + w, y + h
	if rawget(self, "_tree") then
		sizeChanged(self)
	end
end
Control._set_rect = setRect

function Control.set_rect(self, rect)
	setRect(self, rect.position.x, rect.position.y, rect.size.x, rect.size.y)
end

-- Where a layout preset puts each side: 0 begin, 0.5 middle, 1 end; the order is that of
-- LayoutPreset, left top right bottom.
local PRESETS = {
	[0] = { 0, 0, 0, 0 }, { 1, 0, 1, 0 }, { 0, 1, 0, 1 }, { 1, 1, 1, 1 }, { 0, 0.5, 0, 0.5 }, { 0.5, 0, 0.5, 0 },
	{ 1, 0.5, 1, 0.5 }, { 0.5, 1, 0.5, 1 }, { 0.5, 0.5, 0.5, 0.5 }, { 0, 0, 0, 1 }, { 0, 0, 1, 0 }, { 1, 0, 1, 1 },
	{ 0, 1, 1, 1 }, { 0.5, 0, 0.5, 1 }, { 0, 0.5, 1, 0.5 }, { 0, 0, 1, 1 },
}

local function anchorsPreset(self, preset: number, keepOffsets: boolean?)
	local at = PRESETS[preset]
	for side = 0, 3 do
		setAnchor(self, side, at[side + 1], keepOffsets, true)
	end
end

-- The offset of one side: from the parent's `span` along the axis, for a control `length` long
-- between the places `from` and `to`.
local function presetOffset(span: number, anchor: number, from: number, to: number, isEnd: boolean, length: number, margin: number): number
	local at = if isEnd then to else from
	local base = span * (at - anchor)
	if at == 0.5 then
		return if isEnd then base + length / 2 else base - length / 2
	elseif isEnd then
		return if at == 1 then base - margin else base + length + margin
	end
	return if at == 0 then base + margin else base - length - margin
end

function Control.set_offsets_preset(self, preset: number, mode: number?, margin: number?)
	local at = PRESETS[preset]
	local by = margin or 0
	local minimum, size = self:get_minimum_size(), self.size
	local w = if mode == nil or mode == 0 or mode == 2 then minimum.x else size.x
	local h = if mode == nil or mode == 0 or mode == 1 then minimum.y else size.y
	local parent = area(self)
	self.offset_left = presetOffset(parent.x, self.anchor_left, at[1], at[3], false, w, by)
	self.offset_top = presetOffset(parent.y, self.anchor_top, at[2], at[4], false, h, by)
	self.offset_right = presetOffset(parent.x, self.anchor_right, at[1], at[3], true, w, by)
	self.offset_bottom = presetOffset(parent.y, self.anchor_bottom, at[2], at[4], true, h, by)
	sizeChanged(self)
end

function Control.set_anchors_and_offsets_preset(self, preset: number, mode: number?, margin: number?)
	anchorsPreset(self, preset, true)
	Control.set_offsets_preset(self, preset, mode, margin)
end

-- The direction a preset lets the control grow in, per axis: away from the side it holds on to.
local function setGrow(self, preset: number)
	local at = PRESETS[preset]
	local function direction(from: number, to: number): number
		return if from ~= to or from == 0.5 then 2 elseif from == 1 then 0 else 1
	end
	Variant.setp(self, "grow_horizontal", direction(at[1], at[3]))
	Variant.setp(self, "grow_vertical", direction(at[2], at[4]))
end

-- Scene files say how the editor lays the control out before they give anchors and offsets.
Control._layoutMode = 0
Class.vprop(Control, "layout_mode", function(self)
	return self._layoutMode
end, function(self, v)
	self._layoutMode = v
	if v == 0 then
		Control.set_anchors_and_offsets_preset(self, 0, 3)
		setGrow(self, 0)
	end
end)
Class.vprop(Control, "anchors_preset", function(self)
	if self._layoutMode ~= 1 and self._layoutMode ~= 3 then
		return 0
	end
	local l, t, r, b = self.anchor_left, self.anchor_top, self.anchor_right, self.anchor_bottom
	for preset, at in PRESETS do
		if at[1] == l and at[2] == t and at[3] == r and at[4] == b then
			return preset
		end
	end
	return -1
end, function(self, preset)
	if (self._layoutMode ~= 1 and self._layoutMode ~= 3) or preset == -1 then
		return
	end
	anchorsPreset(self, preset, true)
	Control.set_offsets_preset(self, preset, if preset <= 8 then 3 else 0)
	setGrow(self, preset)
end)
Control.set_anchors_preset = anchorsPreset -- (not the setter of the property above)

---------------------------------------------------------------------------------------------
-- minimum size
---------------------------------------------------------------------------------------------
function Control.get_minimum_size(self)
	local f = self._get_minimum_size
	return if f then f(self) else ZERO
end

Control._minimum = false -- the combined minimum size, false when it has to be asked again

combinedMinimum = function(self)
	local minimum = self._minimum
	if not minimum then
		minimum = vector.max(self:get_minimum_size(), self.custom_minimum_size)
		self._minimum = minimum
	end
	return minimum
end
Control.get_combined_minimum_size = combinedMinimum

-- A container listens to its children from when they are added on, which is after they entered
-- the tree if it is in one.
local function tellParent(self)
	local p = rawget(self, "_listener")
	if p then
		p:_child_minsize_changed()
	end
end

local function applyMinimum(self)
	self._minimumPending = false
	if rawget(self, "_freed") or not rawget(self, "_tree") then
		return
	end
	local minimum = combinedMinimum(self)
	if minimum ~= self._lastMinimum then
		self._lastMinimum = minimum
		sizeChanged(self)
		emit(self, "minimum_size_changed")
		tellParent(self)
	end
end
Control._lastMinimum = ZERO
Control._minimumPending = false

local function updateMinimum(self)
	if not rawget(self, "_tree") or self._minimumBlocked then
		return
	end
	local n = self
	while n and n._ctl and n._minimum do
		n._minimum = false
		if n.top_level then
			break
		end
		n = n._parent
	end
	if n and n._is_window then
		n:_child_controls_changed()
	end
	if self._minimumPending or not self:is_visible_in_tree() then
		return
	end
	self._minimumPending = true
	defer(applyMinimum, self)
end
Control.update_minimum_size = updateMinimum

function Control.set_block_minimum_size_adjust(self, block: boolean)
	self._minimumBlocked = block
end

Class.prop(Control, "custom_minimum_size", ZERO, function(self, v)
	if self.custom_minimum_size ~= v then
		self.custom_minimum_size = v
		updateMinimum(self)
	end
end)

for _, name in { "size_flags_horizontal", "size_flags_vertical", "size_flags_stretch_ratio" } do
	Class.prop(Control, name, 1, function(self, v)
		if self[name] == v then
			return
		end
		self[name] = v
		emit(self, "size_flags_changed")
		local p = rawget(self, "_listener")
		if p then
			p:queue_sort()
		end
	end)
end

---------------------------------------------------------------------------------------------
-- transform and rectangles
---------------------------------------------------------------------------------------------
for name, default in { rotation = 0, pivot_offset = ZERO } do
	Class.prop(Control, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			self:queue_redraw()
			markDirty(self)
		end
	end)
end
Class.prop(Control, "scale", ONE, function(self, v)
	if self.scale ~= v then
		self.scale = vcreate(if v.x == 0 then EPSILON else v.x, if v.y == 0 then EPSILON else v.y, 0)
		self:queue_redraw()
		markDirty(self)
	end
end)
Class.vprop(Control, "rotation_degrees", function(self)
	return math.deg(self.rotation)
end, function(self, v)
	Control.set_rotation(self, math.rad(v))
end)
-- Rotation and scale turn a control about its pivot.
local function transform(self)
	local pivot, position = self.pivot_offset, self.position
	local t = Transform2D.new(self.rotation, self.scale, 0, ZERO)
	return Transform2D.new(t.x, t.y, position + pivot - (t.x * pivot.x + t.y * pivot.y))
end
Control.get_transform = transform
Class.vprop(Control, "global_position", function(self)
	if self._xd then
		CanvasItem._update_global(self)
	end
	return vcreate(self._gx, self._gy, 0)
end, function(self, v, keepOffsets: boolean?)
	local p = parentItem(self)
	if p then
		local x, y = CanvasItem._to_local_xy(p, v.x, v.y)
		v = vcreate(x, y, 0)
	end
	setPosition(self, v - (transform(self).origin - self.position), keepOffsets)
end)

function Control.get_rect(self)
	local t = self:get_transform()
	return Rect2.new(t.origin, t:get_scale() * self.size)
end

function Control.get_global_rect(self)
	local t = self:get_global_transform()
	return Rect2.new(t.origin, t:get_scale() * self.size)
end

function Control.get_screen_position(self)
	return self:get_screen_transform().origin
end

function Control.get_screen_rect(self)
	local t = self:get_screen_transform()
	return Rect2.new(t.origin, t:get_scale() * self.size)
end

function Control.get_anchorable_rect(self)
	return Rect2.new(ZERO, self.size)
end

function Control.get_parent_area_size(self)
	return area(self)
end

function Control.get_parent_control(self)
	local p = self._parent
	return if p and p._ctl then p else nil
end

function Control.is_layout_rtl(_self): boolean
	return false
end

-- `_clips`, for the renderer: whether what the control and its children draw ends at its edges.
function Control._clip_changed(self)
	self._clips = if self.clip_contents or self.clip_text then true else nil
end
Class.prop(Control, "clip_contents", false, function(self, v)
	self.clip_contents = v
	Control._clip_changed(self)
	self:queue_redraw()
end)

---------------------------------------------------------------------------------------------
-- theme items
---------------------------------------------------------------------------------------------
-- Windows have a theme and theme items too, and a notification of another number for them.
local function noteTheme(node)
	note(node, if node._is_window then WINDOW_THEME_CHANGED else THEME_CHANGED)
end

local function themeChanged(self)
	if not rawget(self, "_freed") and rawget(self, "_tree") then
		Control._propagate_theme(self)
	end
end

-- NOTIFICATION_THEME_CHANGED for a control or window and the controls and windows below it.
function Control._propagate_theme(node)
	noteTheme(node)
	local children = node._children
	for i = 1, #children do
		local child = children[i]
		if child and (child._ctl or child._is_window) then
			Control._propagate_theme(child)
		end
	end
end

local function overrideChanged(self)
	if not self._bulkOverride and rawget(self, "_tree") then
		noteTheme(self)
	end
end

local function override(self, kind: string, name: string, value)
	if not rawget(self, "_themed") and #self._themeFields > 0 then
		Themes.items(self) -- keeps the items it was made with until it is in a tree
	end
	local overrides = rawget(self, "_overrides")
	if not overrides then
		overrides = {}
		self._overrides = overrides
	end
	local items = overrides[kind]
	if not items then
		items = {}
		overrides[kind] = items
	end
	local old = items[name]
	items[name] = value
	if Themes.RESOURCES[kind] and old ~= value then
		local changed = rawget(self, "_overrideSignal")
		if not changed then
			changed = { count = {}, call = Variant.callable(self, "_override_changed") }
			self._overrideSignal = changed
		end
		local count = changed.count
		if old then
			count[old] -= 1
			if count[old] == 0 then
				count[old] = nil
				Variant.sig(old, "changed"):disconnect(changed.call)
			end
		end
		if value then
			if not count[value] then
				Variant.sig(value, "changed"):connect(changed.call)
			end
			count[value] = (count[value] or 0) + 1
		end
	end
	overrideChanged(self)
end

local function overridden(self, kind: string, name: string)
	local overrides = rawget(self, "_overrides")
	local items = overrides and overrides[kind]
	return items and items[name]
end

-- The theme and the theme items of a class: of controls, and of windows (gui/Windows.luau).
function Control._theme_members(C)
	C._themeFields = {}
	C._override_changed = overrideChanged
	C._overridden = overridden

	Class.prop(C, "theme", nil, function(self, v)
		local old = self.theme
		if old == v then
			return
		end
		local changed = rawget(self, "_themeChanged")
		if not changed then
			changed = function()
				defer(themeChanged, self)
			end
			self._themeChanged = changed
		end
		if old then
			Variant.sig(old, "changed"):disconnect(changed)
		end
		self.theme = v
		if v then
			Variant.sig(v, "changed"):connect(changed)
		end
		if rawget(self, "_tree") then
			Control._propagate_theme(self)
		end
	end)

	Class.prop(C, "theme_type_variation", "", function(self, v)
		if self.theme_type_variation ~= v then
			self.theme_type_variation = v
			if rawget(self, "_tree") then
				noteTheme(self)
			end
		end
	end)

	for _, kind in Themes.KINDS do
		C["get_theme_" .. kind] = function(self, name: string, type: string?)
			local of = type or ""
			if of == "" or of == self.theme_type_variation or of == Class.nativeName(Class.classOf(self)) then
				local value = overridden(self, kind, name)
				if value ~= nil and (kind ~= "font_size" or value > 0) then
					return value
				end
			end
			return Themes.lookup(self, kind, name, of)
		end
		C["has_theme_" .. kind] = function(self, name: string, type: string?): boolean
			local of = type or ""
			if of == "" or of == self.theme_type_variation or of == Class.nativeName(Class.classOf(self)) then
				if overridden(self, kind, name) ~= nil then
					return true
				end
			end
			return Themes.has(self, kind, name, of)
		end
		C["add_theme_" .. kind .. "_override"] = function(self, name: string, value)
			override(self, kind, name, value)
		end
		C["remove_theme_" .. kind .. "_override"] = function(self, name: string)
			override(self, kind, name, nil)
		end
		C["has_theme_" .. kind .. "_override"] = function(self, name: string): boolean
			return overridden(self, kind, name) ~= nil
		end
	end

	function C.begin_bulk_theme_override(self)
		self._bulkOverride = true
	end

	function C.end_bulk_theme_override(self)
		self._bulkOverride = false
		overrideChanged(self)
	end

	function C.get_theme_default_font(self)
		return Themes.defaultOf(self, "default_font")
	end

	function C.get_theme_default_font_size(self): number
		return Themes.defaultOf(self, "default_font_size")
	end

	function C.get_theme_default_base_scale(self): number
		return Themes.defaultOf(self, "default_base_scale")
	end

	-- "theme_override_colors/font_color" and the like, in scene files and through set() and get()
	function C._setprop(self, key: string, value): boolean
		local section, name = string.match(key, "^theme_override_([%w_]+)/(.+)$")
		local kind = section and Themes.SECTIONS[section]
		if kind then
			override(self, kind, name, value)
			return true
		end
		return false
	end

	function C._getprop(self, key: string)
		local section, name = string.match(key, "^theme_override_([%w_]+)/(.+)$")
		local kind = section and Themes.SECTIONS[section]
		return if kind then overridden(self, kind, name) else nil
	end
end
Control._theme_members(Control)

---------------------------------------------------------------------------------------------
-- mouse and focus
---------------------------------------------------------------------------------------------
local function refreshMouse(self)
	local viewport = rawget(self, "_tree") and self:get_viewport()
	if viewport then
		Gui.refresh(viewport)
	end
end

Class.prop(Control, "mouse_filter", 0, function(self, v)
	if self.mouse_filter ~= v then
		self.mouse_filter = v
		refreshMouse(self)
	end
end)
Class.prop(Control, "mouse_force_pass_scroll_events", true)
Class.prop(Control, "mouse_default_cursor_shape", 0)
Class.prop(Control, "mouse_behavior_recursive", 0, function(self, v)
	if self.mouse_behavior_recursive ~= v then
		self.mouse_behavior_recursive = v
		Focus.recursive = true
		refreshMouse(self)
	end
end)
Control.set_force_pass_scroll_events = Control.set_mouse_force_pass_scroll_events
Control.is_force_pass_scroll_events = Control.get_mouse_force_pass_scroll_events
Control.set_default_cursor_shape = Control.set_mouse_default_cursor_shape
Control.get_default_cursor_shape = Control.get_mouse_default_cursor_shape
Control.get_mouse_filter_with_override = Focus.filterOf

function Control.get_cursor_shape(self, _position): number
	return self.mouse_default_cursor_shape
end

function Control.has_point(self, point): boolean
	local own = self._has_point
	if own then
		return own(self, point) and true or false
	end
	local size = self.size
	return point.x >= 0 and point.y >= 0 and point.x < size.x and point.y < size.y
end

function Control.accept_event(self)
	local viewport = rawget(self, "_tree") and self:get_viewport()
	if viewport then
		viewport:set_input_as_handled()
	end
end

function Control.warp_mouse(self, position)
	local viewport = self:get_viewport()
	if viewport then
		viewport:warp_mouse(Transform2D.xform(self:get_global_transform_with_canvas(), position))
	end
end

function Control.has_focus(self): boolean
	if not rawget(self, "_tree") then
		return false
	end
	local viewport = self:get_viewport()
	return viewport and viewport._focusOwner == self or false
end

function Control.grab_focus(self)
	local viewport = rawget(self, "_tree") and self:get_viewport()
	if not viewport then
		return
	end
	if Focus.modeOf(self) == 0 then
		Platform.warn("This control can't grab focus. Use set_focus_mode() and set_focus_behavior_recursive() to allow a control to get focus.")
		return
	end
	Gui.grabFocus(viewport, self)
end

function Control.release_focus(self)
	if Control.has_focus(self) then
		self:get_viewport():gui_release_focus()
	end
end

-- The control and what is inside it may no longer have the focus they have.
local function dropForbidden(node)
	if node._ctl and Control.has_focus(node) and Focus.modeOf(node) == 0 then
		Control.release_focus(node)
	end
	for _, child in node._children do
		if child._ctl then
			dropForbidden(child)
		end
	end
end

Class.prop(Control, "focus_mode", 0, function(self, v)
	if v == 0 and self.focus_mode ~= 0 then
		Control.release_focus(self)
	end
	self.focus_mode = v
end)
Class.prop(Control, "focus_behavior_recursive", 0, function(self, v)
	if self.focus_behavior_recursive ~= v then
		self.focus_behavior_recursive = v
		Focus.recursive = true
		dropForbidden(self)
	end
end)
Control.get_focus_mode_with_override = Focus.modeOf
Class.prop(Control, "shortcut_context", nil)

-- Whether the focus is on or inside the node that the control's shortcuts are meant for.
function Control.is_focus_owner_in_shortcut_context(self): boolean
	local context = self.shortcut_context
	if context == nil then
		return true
	end
	local viewport = self:get_viewport()
	local owner = viewport and viewport._focusOwner
	return owner ~= nil and (owner == context or context:is_ancestor_of(owner))
end

Control.find_next_valid_focus = Focus.next
Control.find_prev_valid_focus = Focus.previous
Control.find_valid_focus_neighbor = Focus.neighbour

local FOCUS_SIDES = { [0] = "focus_neighbor_left", "focus_neighbor_top", "focus_neighbor_right", "focus_neighbor_bottom" }
for i = 0, 3 do
	Class.prop(Control, FOCUS_SIDES[i], "")
end
Class.prop(Control, "focus_next", "")
Class.prop(Control, "focus_previous", "")

function Control.set_focus_neighbor(self, side: number, path)
	self[FOCUS_SIDES[side]] = path
end

function Control.get_focus_neighbor(self, side: number)
	return self[FOCUS_SIDES[side]]
end

---------------------------------------------------------------------------------------------
-- notifications
---------------------------------------------------------------------------------------------
function Control._on_note(self, what: number)
	if what == RESIZED then
		emit(self, "resized")
	elseif what == MOUSE_ENTER then
		emit(self, "mouse_entered")
	elseif what == MOUSE_EXIT then
		emit(self, "mouse_exited")
	elseif what == FOCUS_ENTER then
		emit(self, "focus_entered")
		self:queue_redraw()
	elseif what == FOCUS_EXIT then
		emit(self, "focus_exited")
		self:queue_redraw()
	elseif what == THEME_CHANGED then
		emit(self, "theme_changed")
		Themes.forget(self)
		self:queue_redraw()
		updateMinimum(self)
		sizeChanged(self)
	elseif what == TRANSLATION_CHANGED or what == LAYOUT_DIRECTION_CHANGED then
		if rawget(self, "_tree") then
			Themes.forget(self)
			self:queue_redraw()
			updateMinimum(self)
			sizeChanged(self)
		end
	end
end

function Control._visibility_changed(self)
	tellParent(self)
	if self:is_visible_in_tree() then
		updateMinimum(self)
		sizeChanged(self)
	else
		local viewport = rawget(self, "_tree") and self:get_viewport()
		if viewport then
			Gui.hidden(viewport, self)
		end
	end
end

-- Whether no control above it takes part in the control's layout: such controls are the
-- interface's roots, which the viewport knows.
local function isRoot(self): boolean
	local n = self
	while not n.top_level do
		n = n._parent
		if not n or not n._is_canvas_item then
			return true
		elseif n._ctl then
			return false
		end
	end
	return true
end

local function setRoot(self, viewport)
	viewport._guiRoots[self] = true
	self._guiViewport = viewport
	Gui.rootsChanged(viewport)
end

local function unsetRoot(self)
	local viewport = rawget(self, "_guiViewport")
	if viewport then
		viewport._guiRoots[self] = nil
		self._guiViewport = nil
		Gui.rootsChanged(viewport)
	end
end

-- `top_level` of an item in the tree changed: the topmost controls from it down may be others.
local function reroot(node)
	if node._ctl then
		if isRoot(node) then
			if not rawget(node, "_guiViewport") then
				setRoot(node, node:get_viewport())
			end
		else
			unsetRoot(node)
		end
		sizeChanged(node)
		return
	end
	for _, child in node._children do
		if child._is_canvas_item then
			reroot(child)
		end
	end
end

function CanvasItem._top_level_changed(self)
	reroot(self)
	Gui.refresh(self:get_viewport())
end

function Control._enter_native(self)
	if isRoot(self) then
		setRoot(self, self:get_viewport())
	end
	CanvasItem._enter_native(self)
	note(self, THEME_CHANGED)
end

-- A control that comes, goes or moves among its siblings: a container lays its children out
-- again, and every parent control draws again.
local function siblingsChanged(self)
	local p = self._parent
	if p and p._ctl then
		p:queue_redraw()
		local hook = p._child_minsize_changed
		if hook then
			hook(p)
		end
	end
end
function Control._moved_in_parent(self)
	siblingsChanged(self)
	local viewport = rawget(self, "_guiViewport")
	if viewport then
		Gui.rootsChanged(viewport)
	end
end
function Control._unparented(self)
	self._listener = nil
	siblingsChanged(self)
end
function Control._added(self)
	local p = self._parent
	self._listener = if p._is_container then p else nil
	siblingsChanged(self)
end

function Control._post_enter_native(self)
	updateMinimum(self)
	sizeChanged(self)
end

function Control._exit_native(self)
	local viewport = self:get_viewport()
	if viewport then
		Gui.removed(viewport, self)
	end
	unsetRoot(self)
	CanvasItem._exit_native(self)
end

-- A copy made by Node.duplicate: the properties are copied in no particular order, so the
-- rectangle is taken over whole.
function Control._duplicated(copy, original)
	for i = 0, 3 do
		copy[ANCHOR[i]], copy[OFFSET[i]] = original[ANCHOR[i]], original[OFFSET[i]]
	end
	copy.position, copy.size = original.position, original.size
	for kind, items in rawget(original, "_overrides") or {} do
		for name, value in items do
			override(copy, kind, name, value)
		end
	end
end

Gui.install(Control)

return { Control = Control, parentItem = parentItem }
