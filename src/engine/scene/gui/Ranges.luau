--!nonstrict
--!native
-- Range and the controls that show or change its value: ScrollBar, Slider, ProgressBar and
-- TextureProgressBar (scene/gui/range.cpp, scroll_bar.cpp, slider.cpp, progress_bar.cpp).

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Hooks = require("../../core/Hooks")
local Object = require("../Object").Object
local Fonts = require("../Fonts")
local Themes = require("../Theme")
local Rects = require("./Rects")
local Control = require("../Control").Control

local vcreate = vector.create
local abs, floor, max, min, log = math.abs, math.floor, math.max, math.min, math.log
local Rect2 = Types.Rect2
local emit = Object._emit
local toInt, shown = Rects.toInt, Rects.shown
local ZERO = vcreate(0, 0, 0)
local MOUSE_ENTER, MOUSE_EXIT, THEME_CHANGED = 41, 42, 45
local WHEEL_UP, WHEEL_DOWN, LEFT = 4, 5, 1
local FOCUS_ALL, FOCUS_ACCESSIBILITY = 2, 3

local function near(a: number, b: number): boolean
	return a == b or abs(a - b) < max(0.00001 * abs(a), 0.00001)
end

---------------------------------------------------------------------------------------------
-- Range
---------------------------------------------------------------------------------------------
local Range = Class.native("Range", Control)
Class.signal(Range, "value_changed")
Class.signal(Range, "changed")

-- The value snapped to a multiple of the step, as the decimal numbers both stand for.
local function snapped(value: number, step: number): number
	local ratio = value / step
	local n = floor(ratio + 0.5 + 1e-12 * max(1, abs(ratio)))
	local scale = 1
	for _ = 1, 14 do
		local whole = step * scale
		local rounded = floor(whole + 0.5)
		if rounded > 0 and abs(whole - rounded) < 1e-9 * rounded then
			return n * rounded / scale
		end
		scale *= 10
	end
	return n * step
end

-- share() makes ranges have one value: `_shared` lists them, and each keeps a copy.
local function write(self, name: string, value)
	local group = rawget(self, "_shared")
	if group then
		for _, range in group do
			range[name] = value
		end
	else
		self[name] = value
	end
end

local function each(self, f)
	local group = rawget(self, "_shared")
	if group then
		for _, range in table.clone(group) do
			if rawget(range, "_tree") then
				f(range)
			end
		end
	elseif rawget(self, "_tree") then
		f(self)
	end
end

local function valueNotice(self)
	local value = self.value
	local native, script = self._value_moved, self._value_changed
	if native then
		native(self, value)
	end
	if script then
		script(self, value)
	end
	emit(self, "value_changed", value)
	self:queue_redraw()
end

local function changedNotice(self)
	emit(self, "changed")
	self:queue_redraw()
end

local function calculate(self, v: number, step: number): number
	if step > 0 then
		v = snapped(v - self.min_value, step) + self.min_value
	end
	if self.rounded then
		v = if v >= 0 then floor(v + 0.5) else math.ceil(v - 0.5)
	end
	if not self.allow_greater and v > self.max_value - self.page then
		v = self.max_value - self.page
	end
	if not self.allow_lesser and v < self.min_value then
		v = self.min_value
	end
	return v
end

local function setValue(self, v: number)
	local before = self.value
	local value = calculate(self, v, self.step)
	if value ~= before then
		write(self, "value", value)
		each(self, valueNotice)
	end
end

function Range.set_value_no_signal(self, v: number)
	local value = calculate(self, v, self.step)
	if value ~= self.value then
		write(self, "value", value)
		each(self, self.queue_redraw)
	end
end

Class.prop(Range, "value", 0, setValue)
Class.prop(Range, "min_value", 0, function(self, v)
	if self.min_value ~= v then
		write(self, "min_value", v)
		write(self, "max_value", max(self.max_value, v))
		write(self, "page", math.clamp(self.page, 0, self.max_value - v))
		setValue(self, self.value)
		each(self, changedNotice)
	end
end)
Class.prop(Range, "max_value", 100, function(self, v)
	v = max(v, self.min_value)
	if self.max_value ~= v then
		write(self, "max_value", v)
		write(self, "page", math.clamp(self.page, 0, v - self.min_value))
		setValue(self, self.value)
		each(self, changedNotice)
	end
end)
Class.prop(Range, "step", 1, function(self, v)
	if self.step ~= v then
		write(self, "step", v)
		each(self, changedNotice)
	end
end)
Class.prop(Range, "page", 0, function(self, v)
	v = math.clamp(v, 0, self.max_value - self.min_value)
	if self.page ~= v then
		write(self, "page", v)
		setValue(self, self.value)
		each(self, changedNotice)
	end
end)
Class.prop(Range, "rounded", false)
for name in { exp_edit = 1, allow_greater = 1, allow_lesser = 1 } do
	Class.prop(Range, name, false, function(self, v)
		write(self, name, v)
	end)
end
Range.get_min, Range.set_min, Range.get_max, Range.set_max = Range.get_min_value, Range.set_min_value, Range.get_max_value, Range.set_max_value
Range.is_using_rounded_values, Range.set_use_rounded_values = Range.get_rounded, Range.set_rounded
Range.is_ratio_exp, Range.set_exp_ratio = Range.get_exp_edit, Range.set_exp_edit
Range.is_greater_allowed, Range.is_lesser_allowed = Range.get_allow_greater, Range.get_allow_lesser

-- The value between min and max as 0 to 1, by the exponent when `exp_edit` is set.
local function exponents(self): (number, number)
	local low = if self.min_value == 0 then 0 else log(self.min_value, 2)
	return low, log(self.max_value, 2)
end

local function getRatio(self): number
	local low, high = self.min_value, self.max_value
	if near(high, low) then
		return 1
	end
	local value = math.clamp(self.value, low, high)
	if self.exp_edit and low >= 0 then
		local from, to = exponents(self)
		local ratio = (log(value, 2) - from) / (to - from)
		return if ratio ~= ratio then 0 else math.clamp(ratio, 0, 1)
	end
	return math.clamp((value - low) / (high - low), 0, 1)
end

local function ratioValue(self, ratio: number): number
	local low, high = self.min_value, self.max_value
	local v
	if self.exp_edit and low >= 0 then
		local from, to = exponents(self)
		v = 2 ^ (from + (to - from) * ratio)
	else
		v = (high - low) * ratio
		if self.step > 0 then
			local steps = v / self.step
			v = (if steps >= 0 then floor(steps + 0.5) else math.ceil(steps - 0.5)) * self.step
		end
		v += low
	end
	return math.clamp(v, low, high)
end

Class.vprop(Range, "ratio", getRatio, function(self, v)
	setValue(self, ratioValue(self, v))
end)
Range.get_as_ratio, Range.set_as_ratio = getRatio, Range.set_ratio

function Range.share(self, with)
	local group = rawget(self, "_shared")
	if not group then
		group = { self }
		self._shared = group
	end
	Range.unshare(with)
	group[#group + 1] = with
	with._shared = group
	for _, name in { "min_value", "max_value", "value", "step", "page", "exp_edit", "allow_greater", "allow_lesser" } do
		with[name] = self[name]
	end
	changedNotice(with)
	valueNotice(with)
end

function Range.unshare(self)
	local group = rawget(self, "_shared")
	if group then
		table.remove(group, table.find(group, self))
		self._shared = nil
	end
end
Range._predelete = Range.unshare

---------------------------------------------------------------------------------------------
-- ScrollBar
---------------------------------------------------------------------------------------------
local ScrollBar = Class.native("ScrollBar", Range)
local HScrollBar = Class.native("HScrollBar", ScrollBar)
HScrollBar.size_flags_vertical = 0
local VScrollBar = Class.native("VScrollBar", ScrollBar)
ScrollBar.PAGE_DIVISOR = 8
VScrollBar._vertical = true
VScrollBar.size_flags_horizontal = 0
Class.signal(ScrollBar, "scrolling")
ScrollBar.step = 0
ScrollBar.focus_mode = FOCUS_ACCESSIBILITY
Class.prop(ScrollBar, "custom_step", -1)
Themes.bind(ScrollBar, {
	scroll = "stylebox", scroll_focus = "stylebox", grabber = "stylebox", grabber_highlight = "stylebox",
	grabber_pressed = "stylebox", increment = "icon", increment_highlight = "icon", increment_pressed = "icon",
	decrement = "icon", decrement_highlight = "icon", decrement_pressed = "icon",
})
HScrollBar._themeFields, VScrollBar._themeFields = ScrollBar._themeFields, ScrollBar._themeFields
-- what the mouse is over: nil, "decrement", "increment" or "range"
ScrollBar._over = nil

-- A length along the bar, of a size and of an icon.
local function along(self, size): number
	return if self._vertical then size.y else size.x
end

local function iconLength(self, icon): number
	return if self._vertical then icon:get_height() else icon:get_width()
end

local function grabberMinimum(self, items): number
	return along(self, items.grabber:get_minimum_size())
end

local function areaSize(self, items): number
	return along(self, self.size) - along(self, items.scroll:get_minimum_size()) - iconLength(self, items.increment)
		- iconLength(self, items.decrement) - grabberMinimum(self, items)
end

local function grabberSize(self, items): number
	local range = self.max_value - self.min_value
	if range <= 0 then
		return 0
	end
	return max(self.page, 0) / range * areaSize(self, items) + grabberMinimum(self, items)
end

function ScrollBar.get_minimum_size(self)
	local items = Themes.items(self)
	local background = items.scroll:get_minimum_size()
	local length = iconLength(self, items.increment) + iconLength(self, items.decrement) + along(self, background)
		+ grabberMinimum(self, items)
	if self._vertical then
		return vcreate(max(items.increment:get_width(), background.x), length, 0)
	end
	return vcreate(length, max(items.increment:get_height(), background.y), 0)
end

function ScrollBar._draw_native(self)
	local items, id = Themes.items(self), self._id
	local over = self._over
	local decrement = if self._decrementing then items.decrement_pressed elseif over == "decrement" then items.decrement_highlight
		else items.decrement
	local increment = if self._incrementing then items.increment_pressed elseif over == "increment" then items.increment_highlight
		else items.increment
	local grabber = if self._drag then items.grabber_pressed elseif over == "range" then items.grabber_highlight else items.grabber
	local first, last = iconLength(self, decrement), iconLength(self, increment)
	local w, h = self.size.x, self.size.y
	if first > 0 then
		self:draw_texture(decrement, ZERO)
	end
	local style = if self:has_focus() then items.scroll_focus else items.scroll
	local start = getRatio(self) * areaSize(self, items) + first
	if self._vertical then
		style:draw(id, Rect2.new(0, first, w, h - first - last))
		if last > 0 then
			self:draw_texture(increment, vcreate(0, h - last, 0))
		end
		grabber:draw(id, Rect2.new(0, start + items.scroll:get_margin(1), w, grabberSize(self, items)))
	else
		style:draw(id, Rect2.new(first, 0, w - first - last, h))
		if last > 0 then
			self:draw_texture(increment, vcreate(w - last, 0, 0))
		end
		grabber:draw(id, Rect2.new(start + items.scroll:get_margin(0), 0, grabberSize(self, items), h))
	end
end

function ScrollBar.scroll_to(self, position: number)
	local before = self.value
	setValue(self, position)
	if not near(before, self.value) then
		emit(self, "scrolling")
	end
end

function ScrollBar.scroll(self, amount: number)
	ScrollBar.scroll_to(self, self.value + amount)
end

local function pageBy(self, direction: number)
	local change = if self.page ~= 0 then self.page else (self.max_value - self.min_value) / 16
	ScrollBar.scroll_to(self, math.clamp(self.value + direction * change, self.min_value, self.max_value - self.page))
end

local function stepBy(self, direction: number)
	ScrollBar.scroll(self, direction * (if self.custom_step >= 0 then self.custom_step else self.step))
end

function ScrollBar._gui_native(self, event)
	local kind = event._kind
	local items = Themes.items(self)
	if kind == "button" then
		self:accept_event()
		local button = event.button_index
		if event.pressed and (button == WHEEL_DOWN or button == WHEEL_UP) then
			local change = (if self.page ~= 0 then self.page / ScrollBar.PAGE_DIVISOR else (self.max_value - self.min_value) / 16)
				* event.factor
			ScrollBar.scroll(self, max(change, self.step) * (if button == WHEEL_UP then -1 else 1))
		end
		if button ~= LEFT then
			return
		end
		if event.pressed then
			local at = along(self, event.position)
			local first = iconLength(self, items.decrement)
			if at < first then
				self._decrementing = true
				stepBy(self, -1)
			elseif at > along(self, self.size) - iconLength(self, items.increment) then
				self._incrementing = true
				stepBy(self, 1)
			else
				at -= first + items.scroll:get_margin(if self._vertical then 1 else 0)
				local start = getRatio(self) * areaSize(self, items)
				if at < start then
					pageBy(self, -1)
				elseif at - start < grabberSize(self, items) then
					self._drag = { at = at, ratio = getRatio(self) }
				else
					pageBy(self, 1)
				end
			end
		else
			self._incrementing, self._decrementing, self._drag = false, false, nil
		end
		self:queue_redraw()
	elseif kind == "motion" then
		self:accept_event()
		local at = along(self, event.position)
		local first = iconLength(self, items.decrement)
		local drag = self._drag
		if drag then
			at -= first + items.scroll:get_margin(if self._vertical then 1 else 0)
			local before = self.value
			setValue(self, ratioValue(self, drag.ratio + (at - drag.at) / areaSize(self, items)))
			if not near(before, self.value) then
				emit(self, "scrolling")
			end
		else
			local over = if at < first then "decrement"
				elseif at > along(self, self.size) - iconLength(self, items.increment) then "increment" else "range"
			if over ~= self._over then
				self._over = over
				self:queue_redraw()
			end
		end
	end
	if event:is_pressed() then
		local back, forward = "ui_left", "ui_right"
		if self._vertical then
			back, forward = "ui_up", "ui_down"
		end
		if event:is_action(back, true) then
			stepBy(self, -1)
		elseif event:is_action(forward, true) then
			stepBy(self, 1)
		elseif event:is_action("ui_home", true) then
			ScrollBar.scroll_to(self, self.min_value)
		elseif event:is_action("ui_end", true) then
			ScrollBar.scroll_to(self, self.max_value)
		end
	end
end

function ScrollBar._on_note(self, what: number)
	Control._on_note(self, what)
	if what == MOUSE_EXIT then
		self._over = nil
		self:queue_redraw()
	end
end

function ScrollBar._visibility_changed(self)
	Control._visibility_changed(self)
	if not self.visible then
		self._incrementing, self._decrementing, self._drag = false, false, nil
	end
end

---------------------------------------------------------------------------------------------
-- Slider
---------------------------------------------------------------------------------------------
local REPEAT_DELAY, REPEAT_RATE = 0.5, 1 / 20 -- a direction held on a gamepad

local Slider = Class.native("Slider", Range)
local HSlider = Class.native("HSlider", Slider)
HSlider.size_flags_vertical = 0
local VSlider = Class.native("VSlider", Slider)
VSlider._vertical = true
VSlider.size_flags_horizontal = 0
Class.signal(Slider, "drag_started")
Class.signal(Slider, "drag_ended")
Slider.focus_mode = FOCUS_ALL
Slider.step = 1
Class.prop(Slider, "custom_step", -1)
Class.prop(Slider, "scrollable", true)
shown(Slider, "tick_count", 0)
shown(Slider, "ticks_on_borders", false)
shown(Slider, "ticks_position", 0)
Class.prop(Slider, "editable", true, function(self, v)
	if self.editable ~= v then
		self._drag = nil
		self.editable = v
		self:queue_redraw()
	end
end)
Slider.is_editable, Slider.is_scrollable = Slider.get_editable, Slider.get_scrollable
Slider.set_ticks, Slider.get_ticks = Slider.set_tick_count, Slider.get_tick_count
Slider._over = false
Themes.bind(Slider, {
	slider = "stylebox", grabber_area = "stylebox", grabber_area_highlight = "stylebox", grabber = "icon",
	grabber_highlight = "icon", grabber_disabled = "icon", tick = "icon", center_grabber = "constant",
	grabber_offset = "constant", tick_offset = "constant",
})
HSlider._themeFields, VSlider._themeFields = Slider._themeFields, Slider._themeFields

function Slider.get_minimum_size(self)
	local items = Themes.items(self)
	local style = items.slider:get_minimum_size()
	local w, h = toInt(style.x), toInt(style.y)
	if self._vertical then
		return vcreate(max(w, items.grabber:get_width()), h, 0)
	end
	return vcreate(w, max(h, items.grabber:get_height()), 0)
end

function Slider._draw_native(self)
	local items, id = Themes.items(self), self._id
	local w, h = toInt(self.size.x), toInt(self.size.y)
	local ratio = getRatio(self)
	local lit = self.editable and (self._over or self:has_focus())
	local grabber = if not self.editable then items.grabber_disabled elseif lit then items.grabber_highlight else items.grabber
	local filled = if lit then items.grabber_area_highlight else items.grabber_area
	local style, tick = items.slider, items.tick
	local gw, gh = grabber:get_width(), grabber:get_height()
	local tw, th = tick:get_width(), tick:get_height()
	local centered = items.center_grabber ~= 0
	local ticks, position = self.tick_count, self.ticks_position
	local vertical = self._vertical
	local thick = toInt(if vertical then style:get_minimum_size().x else style:get_minimum_size().y)
	local length = (if vertical then h else w) - (if centered then 0 elseif vertical then gh else gw)
	local shift = if not centered then 0 elseif vertical then gh // 2 else -(gw // 2)
	if vertical then
		style:draw(id, Rect2.new(toInt(w / 2) - toInt(thick / 2), 0, thick, h))
		filled:draw(id, Rect2.new(toInt((w - thick) / 2), toInt(math.round(h - length * ratio - gh // 2 + shift)), thick,
			toInt(math.round(length * ratio + gh // 2 - shift))))
	else
		local top = toInt((h - thick) / 2)
		style:draw(id, Rect2.new(0, top, w, thick))
		filled:draw(id, Rect2.new(0, top, toInt(length * ratio + gw // 2 + shift), thick))
	end
	if ticks > 1 then
		local offset = if vertical then gh // 2 - th // 2 - shift else gw // 2 - tw // 2 + shift
		for i = 0, ticks - 1 do
			if self.ticks_on_borders or (i ~= 0 and i + 1 ~= ticks) then
				local at = toInt(i * length / (ticks - 1) + offset)
				local before = toInt(if vertical then (w - thick) / 2 else (h - thick) / 2)
				if position == 0 or position == 2 then
					local side = thick + before + items.tick_offset
					self:draw_texture(tick, if vertical then vcreate(side, at, 0) else vcreate(at, side, 0))
				end
				if position == 1 or position == 2 then
					if vertical then
						self:draw_texture_rect(tick, Rect2.new(before - tw - items.tick_offset, at, -tw, th), false)
					else
						self:draw_texture_rect(tick, Rect2.new(at, before - th - items.tick_offset, tw, -th), false)
					end
				end
				if position == 3 then
					self:draw_texture(tick, if vertical then vcreate(toInt((w - tw) / 2) + items.tick_offset, at, 0)
						else vcreate(at, toInt((h - th) / 2) + items.tick_offset, 0))
				end
			end
		end
	end
	if vertical then
		self:draw_texture(grabber, vcreate(w // 2 - gw // 2 + items.grabber_offset, toInt(h - ratio * length - gh + shift), 0))
	else
		self:draw_texture(grabber, vcreate(toInt(ratio * length + shift), h // 2 - gh // 2 + items.grabber_offset, 0))
	end
end

local function slideBy(self, direction: number)
	setValue(self, self.value + direction * (if self.custom_step >= 0 then self.custom_step else self.step))
end

function Slider._gui_native(self, event)
	if not self.editable then
		return
	end
	local kind = event._kind
	local vertical = self._vertical
	if kind == "button" then
		local button = event.button_index
		if button == LEFT then
			if event.pressed then
				local items = Themes.items(self)
				local grabber = if self._over or self:has_focus() then items.grabber_highlight else items.grabber
				local at = toInt(along(self, event.position))
				local length = if items.center_grabber ~= 0 then 0 else iconLength(self, grabber)
				local before = getRatio(self)
				emit(self, "drag_started")
				local ratio = (at - length / 2) / (along(self, self.size) - length)
				-- one value_changed for the press, whether the value changes or not
				write(self, "value", calculate(self, ratioValue(self, if vertical then 1 - ratio else ratio), self.step))
				self._drag = { at = at, before = before, ratio = getRatio(self) }
				each(self, valueNotice)
			else
				local drag = self._drag
				self._drag = nil
				emit(self, "drag_ended", drag ~= nil and not near(drag.before, getRatio(self)))
			end
		elseif self.scrollable and event.pressed and (button == WHEEL_UP or button == WHEEL_DOWN) then
			if self:get_focus_mode_with_override() ~= 0 then
				self:grab_focus()
			end
			setValue(self, self.value + (if button == WHEEL_UP then self.step else -self.step))
		end
	elseif kind == "motion" then
		local drag = self._drag
		if drag then
			local items = Themes.items(self)
			local motion = along(self, event.position) - drag.at
			local length = toInt(along(self, self.size))
				- (if items.center_grabber ~= 0 then 0 else iconLength(self, items.grabber_highlight))
			if length > 0 then
				setValue(self, ratioValue(self, drag.ratio + (if vertical then -motion else motion) / length))
			end
		end
	else
		local down, up = "ui_left", "ui_right"
		if vertical then
			down, up = "ui_down", "ui_up"
		end
		local direction = if event:is_action_pressed(down, true) then -1 elseif event:is_action_pressed(up, true) then 1 else 0
		if direction ~= 0 then
			if kind == "joybutton" or kind == "joyaxis" then
				local Input = Class.byName.Input
				if not Input.is_action_just_pressed_by_event(if direction < 0 then down else up, event, true) then
					return
				end
				self._repeat = REPEAT_DELAY
				self:set_process_internal(true)
			end
			slideBy(self, direction)
			self:accept_event()
		elseif event:is_action("ui_home", true) and event:is_pressed() then
			setValue(self, self.min_value)
			self:accept_event()
		elseif event:is_action("ui_end", true) and event:is_pressed() then
			setValue(self, self.max_value)
			self:accept_event()
		end
	end
end

function Slider._internal_process(self, delta: number)
	local Input = Class.byName.Input
	local down, up = "ui_left", "ui_right"
	if self._vertical then
		down, up = "ui_down", "ui_up"
	end
	for _, action in { "ui_left", "ui_right", "ui_up", "ui_down" } do
		if Input.is_action_just_released(action) then
			self:set_process_internal(false)
			return
		end
	end
	self._repeat -= delta
	if self._repeat <= 0 then
		self._repeat += REPEAT_RATE
		if Input.is_action_pressed(down) then
			slideBy(self, -1)
		end
		if Input.is_action_pressed(up) then
			slideBy(self, 1)
		end
	end
end

function Slider._on_note(self, what: number)
	Control._on_note(self, what)
	if what == MOUSE_ENTER or what == MOUSE_EXIT then
		self._over = what == MOUSE_ENTER
		self:queue_redraw()
	end
end

function Slider._visibility_changed(self)
	Control._visibility_changed(self)
	self._over, self._drag = false, nil
end

function Slider._exit_native(self)
	Control._exit_native(self)
	self._over, self._drag = false, nil
end

---------------------------------------------------------------------------------------------
-- ProgressBar
---------------------------------------------------------------------------------------------
local ProgressBar = Class.native("ProgressBar", Range)
ProgressBar.size_flags_vertical = 0
ProgressBar.FILL_BEGIN_TO_END, ProgressBar.FILL_END_TO_BEGIN = 0, 1
ProgressBar.FILL_TOP_TO_BOTTOM, ProgressBar.FILL_BOTTOM_TO_TOP = 2, 3
ProgressBar.step = 0.01
shown(ProgressBar, "fill_mode", 0)
shown(ProgressBar, "show_percentage", true, true)
ProgressBar.is_percentage_shown = ProgressBar.get_show_percentage
Class.prop(ProgressBar, "indeterminate", false, function(self, v)
	if self.indeterminate ~= v then
		self.indeterminate = v
		self._progress = 0
		self:set_process_internal(v)
		self:update_minimum_size()
		self:queue_redraw()
	end
end)
ProgressBar.is_indeterminate = ProgressBar.get_indeterminate
ProgressBar._progress = 0
Themes.bind(ProgressBar, {
	background = "stylebox", fill = "stylebox", font = "font", font_size = "font_size", font_color = "color",
	font_outline_color = "color", outline_size = "constant",
})
local INDETERMINATE_SPEED = 200 -- pixels a second, at least

function ProgressBar.get_minimum_size(self)
	local items = Themes.items(self)
	local background = items.background:get_minimum_size()
	local size = vector.max(background, items.fill:get_minimum_size())
	if self.show_percentage then
		local _, _, height = Fonts.plainLine("100%", items.font, items.font_size)
		return vcreate(size.x, max(size.y, background.y + height), 0)
	end
	return vector.max(size, vcreate(1, 1, 0))
end

function ProgressBar._internal_process(self, delta: number)
	if self:is_visible_in_tree() then
		self._progress += delta * max(INDETERMINATE_SPEED, max(self.size.x, self.size.y) / 2)
		self:queue_redraw()
	end
end

function ProgressBar._draw_native(self)
	local items, id = Themes.items(self), self._id
	local w, h = self.size.x, self.size.y
	local whole = Rect2.new(0, 0, w, h)
	items.background:draw(id, whole)
	local mode, fill = self.fill_mode, items.fill
	local across = mode < 2
	local length = if across then w else h
	if self.indeterminate then
		local part = min(w, h) * 2
		if self._progress > length + part then
			self._progress = if mode == 1 or mode == 3 then -part else 0
		end
		local at = if mode == 1 or mode == 3 then length - self._progress else self._progress - part
		fill:draw(id, (if across then Rect2.new(at, 0, part, h) else Rect2.new(0, at, w, part)):intersection(whole))
		return
	end
	local ratio = getRatio(self)
	local least = toInt(along({ _vertical = not across }, fill:get_minimum_size()))
	local part = math.round(ratio * (length - least))
	if part > 0 then
		local at = if mode == 1 or mode == 3 then math.round((1 - ratio) * (length - least)) else 0
		fill:draw(id, if across then Rect2.new(at, 0, part + least, h) else Rect2.new(0, at, w, part + least))
	end
	if self.show_percentage then
		local low, high = self.min_value, self.max_value
		local percent = 1
		if not near(high, low) then
			if self.exp_edit and low >= 0 and self.value >= 0 then
				local from, to = exponents(self)
				percent = ((if self.value == 0 then 0 else log(self.value, 2)) - from) / (to - from)
			else
				percent = (self.value - low) / (high - low)
			end
			percent = math.clamp(percent, if self.allow_lesser then percent else 0, if self.allow_greater then percent else 1)
		end
		local line, lineW, lineH = Fonts.plainLine(tostring(toInt(percent * 100)) .. "%", items.font, items.font_size)
		local x, y = math.round((w - lineW) / 2), math.round((h - lineH) / 2)
		if items.outline_size > 0 and items.font_outline_color.a > 0 then
			Fonts.drawLine(line, x, y, -1, 0, items.font_outline_color, items.outline_size)
		end
		Fonts.drawLine(line, x, y, -1, 0, items.font_color, 0)
	end
end

---------------------------------------------------------------------------------------------
-- TextureProgressBar
---------------------------------------------------------------------------------------------
local Bar = Class.native("TextureProgressBar", Range)
Bar._drawable = true
Bar.mouse_filter = 1

function Bar.get_minimum_size(self)
	if self.nine_patch_stretch then
		return vcreate(self.stretch_margin_left + self.stretch_margin_right, self.stretch_margin_top + self.stretch_margin_bottom, 0)
	end
	local texture = self.texture_under or self.texture_over or self.texture_progress
	return if texture then vcreate(texture:get_width(), texture:get_height(), 0) else vcreate(1, 1, 0)
end
for _, name in { "texture_under", "texture_over", "texture_progress" } do
	Class.prop(Bar, name, nil, function(self, v)
		if self[name] ~= v then
			self[name] = v
			self:update_minimum_size()
		end
	end)
end

-- A display that downsamples both axes of a texture squeezed horizontally blends the solid
-- rows of a thin bar with its transparent border. Textures listed in Hooks.solidBarRows are
-- drawn as one rectangle per row instead, inside the one-pixel border, preserving the crop.
local function barTexture(R, t, tint, ratio, mode, offset)
	if not t or ratio <= 0 then
		return
	end
	local w, h = t:get_width(), t:get_height()
	local x, y = 0, 0
	if mode == 2 or mode == 3 then
		if mode == 3 then
			y = h * (1 - ratio)
		end
		h *= ratio
	else
		if mode == 1 then
			x = w * (1 - ratio)
		end
		w *= ratio
	end
	local rows = Hooks.solidBarRows[t.resource_path]
	if rows and mode == 0 then
		local width = min(w, t:get_width() - 1) - 1
		if width > 0 then
			for i, rgb in rows do
				R:rect(offset.x + 1, offset.y + i, width, 1,
					Types.Color.new(rgb[1] / 255 * tint.r, rgb[2] / 255 * tint.g, rgb[3] / 255 * tint.b, tint.a))
			end
		end
		return
	end
	R:texture_c(t, x + offset.x, y + offset.y, w, h, x, y, w, h, tint)
end

function Bar._draw_item(self, R)
	barTexture(R, self.texture_under, self.tint_under, 1, 0, ZERO)
	barTexture(R, self.texture_progress, self.tint_progress, getRatio(self), self.fill_mode, self.texture_progress_offset or ZERO)
	barTexture(R, self.texture_over, self.tint_over, 1, 0, ZERO)
end

local _ = THEME_CHANGED
return { Range = Range, ScrollBar = ScrollBar, HScrollBar = HScrollBar, VScrollBar = VScrollBar, Slider = Slider, Bar = Bar, near = near, calculate = calculate }
