--!nonstrict
--!native
-- ScrollContainer (scene/gui/scroll_container.cpp): shows a part of its children, which its two
-- scroll bars move. The bars are internal children, as in Godot. Dragging the content applies to
-- touch screens only, so it is left out.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Variant = require("../../core/Variant")
local Themes = require("../Theme")
local Rects = require("./Rects")
local Ranges = require("./Ranges")
local Containers = require("./Containers")
local Control = require("../Control").Control

local vcreate = vector.create
local floor, max, min = math.floor, math.max, math.min
local Rect2 = Types.Rect2
local toInt = Rects.toInt
local ZERO = vcreate(0, 0, 0)
local Container = Containers.Container
local fit, arranged, counted = Containers.fit, Containers.arranged, Containers.counted
local combinedMinimum = Control.get_combined_minimum_size
local DISABLED, AUTO, SHOW_ALWAYS, SHOW_NEVER, RESERVE = 0, 1, 2, 3, 4
local EXPAND = 2
local WHEEL_UP, WHEEL_DOWN, WHEEL_LEFT, WHEEL_RIGHT = 4, 5, 6, 7
local THEME_CHANGED = 45
local BEGIN, END = 0, 1

local Scroll = Class.native("ScrollContainer", Container)
Class.signal(Scroll, "scroll_started")
Class.signal(Scroll, "scroll_ended")
Themes.bind(Scroll, { panel = "stylebox", focus = "stylebox" })
Scroll._scrolls = true -- a window on its content: the searches for the next focus go by it
Class.prop(Scroll, "scroll_deadzone", 0)
Class.prop(Scroll, "follow_focus", false)
Scroll.is_following_focus = Scroll.get_follow_focus
Scroll._largest = ZERO

for _, name in { "horizontal_scroll_mode", "vertical_scroll_mode" } do
	Class.prop(Scroll, name, AUTO, function(self, v)
		if self[name] ~= v then
			self[name] = v
			self:update_minimum_size()
			self:queue_sort()
		end
	end)
end
Class.prop(Scroll, "draw_focus_border", false, function(self, v)
	if self.draw_focus_border ~= v then
		self.draw_focus_border = v
		if rawget(self, "_tree") then
			self:_sort()
			self:queue_redraw()
		end
	end
end)

function Scroll.__init(self)
	self:set_clip_contents(true)
	local function moved()
		self:queue_sort()
	end
	local h, v = Class.instantiate(Ranges.HScrollBar), Class.instantiate(Ranges.VScrollBar)
	h.name, v.name = "_h_scroll", "_v_scroll"
	self._h, self._v = h, v
	self:add_child(h, false, 2)
	self:add_child(v, false, 2)
	Variant.sig(h, "value_changed"):connect(moved)
	Variant.sig(v, "value_changed"):connect(moved)
	-- The border lies over the children, which are drawn above their container.
	local focus = Class.instantiate(Containers.PanelContainer)
	focus.name, focus.visible, focus.mouse_filter = "_focus", false, 2
	self._focusPanel = focus
	self:add_child(focus, false, 2)
end

function Scroll.get_h_scroll_bar(self)
	return self._h
end

function Scroll.get_v_scroll_bar(self)
	return self._v
end

-- (vprops with their names written out, which is what the transpiler looks for)
local function position(field: string)
	return function(self)
		return toInt(self[field].value)
	end, function(self, v)
		self[field]:set_value(toInt(v))
	end
end
Class.vprop(Scroll, "scroll_horizontal", position("_h"))
Class.vprop(Scroll, "scroll_vertical", position("_v"))
Scroll.get_h_scroll, Scroll.set_h_scroll = Scroll.get_scroll_horizontal, Scroll.set_scroll_horizontal
Scroll.get_v_scroll, Scroll.set_v_scroll = Scroll.get_scroll_vertical, Scroll.set_scroll_vertical
local function customStep(field: string)
	return function(self)
		return self[field].custom_step
	end, function(self, v)
		self[field].custom_step = v
	end
end
Class.vprop(Scroll, "scroll_horizontal_custom_step", customStep("_h"))
Class.vprop(Scroll, "scroll_vertical_custom_step", customStep("_v"))

-- What the panel, and a focus border that is larger, take of the size.
local function borders(self): (any, any)
	local items = Themes.items(self)
	local size, offset = items.panel:get_minimum_size(), items.panel:get_offset()
	if self.draw_focus_border then
		local focus, at = items.focus:get_minimum_size(), items.focus:get_offset()
		if focus.x > size.x or (focus.x == size.x and focus.y > size.y) then
			size = focus
		end
		if at.x > offset.x or (at.x == offset.x and at.y > offset.y) then
			offset = at
		end
	end
	return size, offset
end

local function isPart(self, child): boolean
	return child == self._h or child == self._v or child == self._focusPanel
end

local function shows(mode: number, needed: boolean): boolean
	return mode == SHOW_ALWAYS or mode == RESERVE or (mode == AUTO and needed)
end

function Scroll.get_minimum_size(self)
	local largest = ZERO
	for _, child in self._children do
		if counted(child) and not isPart(self, child) then
			largest = vector.max(largest, combinedMinimum(child))
		end
	end
	self._largest = largest
	local size = self.size
	local w, h = 0, 0
	if self.horizontal_scroll_mode == DISABLED then
		w = largest.x
		if shows(self.vertical_scroll_mode, largest.y > size.y) then
			w += self._v:get_minimum_size().x
		end
	end
	if self.vertical_scroll_mode == DISABLED then
		h = largest.y
		if shows(self.horizontal_scroll_mode, largest.x > size.x) then
			h += self._h:get_minimum_size().y
		end
	end
	return vcreate(w, h, 0) + (borders(self))
end

local function placeBars(self)
	if rawget(self, "_freed") or not self._barsMoved then
		return
	end
	self._barsMoved = false
	local items = Themes.items(self)
	local margins = {}
	for side = 0, 3 do
		local margin = items.panel:get_margin(side)
		if self.draw_focus_border then
			local focus = items.focus:get_margin(side)
			if focus > margin then
				margin += focus
			end
		end
		margins[side] = margin
	end
	local h, v = self._h, self._v
	local height = if h.visible then combinedMinimum(h).y else 0
	local width = if v.visible then combinedMinimum(v).x else 0
	local left, right = toInt(margins[0]), toInt(margins[2])
	h:set_anchor_and_offset(0, BEGIN, left, true)
	h:set_anchor_and_offset(2, END, -right - width, true)
	h:set_anchor_and_offset(1, END, -height - margins[3], true)
	h:set_anchor_and_offset(3, END, -margins[3], true)
	v:set_anchor_and_offset(0, END, -width - right, true)
	v:set_anchor_and_offset(2, END, -right, true)
	v:set_anchor_and_offset(1, BEGIN, margins[1], true)
	v:set_anchor_and_offset(3, END, -height - margins[3], true)
end

local function queueBars(self)
	self._barsMoved = true
	Signal.defer(placeBars, self)
end

local function updateBars(self, w: number, h: number)
	local hbar, vbar, largest = self._h, self._v, self._largest
	local hMode, vMode = self.horizontal_scroll_mode, self.vertical_scroll_mode
	hbar:set_visible(hMode == SHOW_ALWAYS or ((hMode == AUTO or hMode == RESERVE) and largest.x > w))
	vbar:set_visible(vMode == SHOW_ALWAYS or ((vMode == AUTO or vMode == RESERVE) and largest.y > h))
	hbar:set_max_value(largest.x)
	hbar:set_page(if vbar.visible then w - combinedMinimum(vbar).x else w)
	vbar:set_max_value(largest.y)
	vbar:set_page(if hbar.visible then h - combinedMinimum(hbar).y else h)
	queueBars(self)
end

function Scroll._sort(self)
	local taken, at = borders(self)
	local w, h = self.size.x - taken.x, self.size.y - taken.y
	updateBars(self, w, h)
	local hbar, vbar = self._h, self._v
	if hbar.visible or self.horizontal_scroll_mode == RESERVE then
		h -= hbar:get_minimum_size().y
	end
	if vbar.visible or self.vertical_scroll_mode == RESERVE then
		w -= vbar:get_minimum_size().x
	end
	local x, y = at.x - toInt(hbar.value), at.y - toInt(vbar.value)
	for _, child in self._children do
		if arranged(child) and not isPart(self, child) then
			local minimum = combinedMinimum(child)
			local cw, ch = minimum.x, minimum.y
			if bit32.band(child.size_flags_horizontal, EXPAND) ~= 0 then
				cw = max(w, cw)
			end
			if bit32.band(child.size_flags_vertical, EXPAND) ~= 0 then
				ch = max(h, ch)
			end
			fit(child, floor(x), floor(y), cw, ch)
		end
	end
	if self.draw_focus_border then
		self._focusPanel:set_position(ZERO)
		self._focusPanel:set_size(self.size)
	end
	self:queue_redraw()
end

local function focusInside(self): boolean
	local vp = self:get_viewport()
	local owner = vp and vp:gui_get_focus_owner()
	return owner ~= nil and (owner == self or self:is_ancestor_of(owner))
end

function Scroll._draw_native(self)
	Themes.items(self).panel:draw(self._id, Rect2.new(ZERO, self.size))
	self._borderShown = self.draw_focus_border and focusInside(self)
	self._focusPanel:set_visible(self._borderShown)
end

function Scroll.ensure_control_visible(self, control)
	if not self:is_ancestor_of(control) then
		return
	end
	local into = self:get_global_transform():affine_inverse() * control:get_global_transform()
	local rect = into * Rect2.new(ZERO, control.size)
	local size = self.size
	local side = if self._v.visible then self._v.size.x else 0
	local bottom = if self._h.visible then self._h.size.y else 0
	local dx = max(min(rect.position.x, 0), rect.position.x + rect.size.x - size.x + side)
	local dy = max(min(rect.position.y, 0), rect.position.y + rect.size.y - size.y + bottom)
	Scroll.set_scroll_horizontal(self, Scroll.get_scroll_horizontal(self) + dx)
	Scroll.set_scroll_vertical(self, Scroll.get_scroll_vertical(self) + dy)
end

function Scroll._gui_native(self, event)
	if event._kind ~= "button" or not event.pressed then
		return
	end
	local button = event.button_index
	if button < WHEEL_UP or button > WHEEL_RIGHT then
		return
	end
	local h, v = self._h, self._v
	local canH, canV = self.horizontal_scroll_mode ~= DISABLED, self.vertical_scroll_mode ~= DISABLED
	local beforeH, beforeV = h.value, v.value
	-- the bar the wheel stands for, unless shift is held or that bar has nothing to scroll
	local upright = button == WHEEL_UP or button == WHEEL_DOWN
	local bar, other, can, canOther = v, h, canV, canH
	local mode = self.vertical_scroll_mode
	if not upright then
		bar, other, can, canOther, mode = h, v, canH, canV, self.horizontal_scroll_mode
	end
	if (canOther and event.shift_pressed) or (not bar.visible and mode ~= SHOW_NEVER) then
		bar, can = other, true
	end
	if can then
		local direction = if button == WHEEL_UP or button == WHEEL_LEFT then -1 else 1
		bar:scroll(direction * bar.page / Ranges.ScrollBar.PAGE_DIVISOR * event.factor)
		if h.value ~= beforeH or v.value ~= beforeV then
			self:accept_event()
		end
	end
end

function Scroll._on_note(self, what: number)
	Container._on_note(self, what)
	if what == THEME_CHANGED then
		self._focusPanel:add_theme_stylebox_override("panel", Themes.items(self).focus)
		queueBars(self)
	end
end

function Scroll._ready_native(self)
	Container._ready_native(self)
	local vp = self:get_viewport()
	Variant.sig(vp, "gui_focus_changed"):connect(Variant.callable(self, "_gui_focus_moved"))
	Scroll._sort(self)
end

function Scroll._gui_focus_moved(self, control)
	if not rawget(self, "_tree") then
		return
	end
	if self.follow_focus and self:is_ancestor_of(control) then
		Scroll.ensure_control_visible(self, control)
	end
	if self.draw_focus_border and focusInside(self) ~= self._borderShown then
		self:queue_redraw()
	end
end

return { ScrollContainer = Scroll }
