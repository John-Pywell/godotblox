--!nonstrict
--!native
-- BaseButton, ButtonGroup, Shortcut, Button, CheckBox, CheckButton and ColorPickerButton
-- (scene/gui/base_button.cpp, button.cpp, check_box.cpp, check_button.cpp).
--
-- A native class says what a press does in `_pressed_native(self)`, which runs between a
-- script's _pressed() and the signal. ColorPickerButton shows its color and has no picker:
-- pressing it only sends the signals of a button.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Array = require("../../core/Array")
local Variant = require("../../core/Variant")
local ObjectModule = require("../Object")
local Fonts = require("../Fonts")
local Themes = require("../Theme")
local Rects = require("./Rects")
local Control = require("../Control").Control

local vcreate = vector.create
local floor, ceil, max, round = math.floor, math.ceil, math.max, math.round
local emit, safeCall = ObjectModule.Object._emit, Signal.safeCall
local Resource = ObjectModule.Resource
local Rect2, Color = Types.Rect2, Types.Color
local toInt = Rects.toInt
local ZERO = vcreate(0, 0, 0)
local updateMinimum = Control.update_minimum_size
local RESIZED, MOUSE_ENTER, MOUSE_EXIT, FOCUS_EXIT, THEME_CHANGED, SCROLL_BEGIN, TRANSLATION_CHANGED = 40, 41, 42, 44, 45, 47, 2010
local LEFT, CENTER, RIGHT = 0, 1, 2 -- alignments; top, center, bottom for vertical ones
local DRAW_NORMAL, DRAW_PRESSED, DRAW_HOVER, DRAW_DISABLED, DRAW_HOVER_PRESSED = 0, 1, 2, 3, 4
local ON_PRESS, ON_RELEASE = 0, 1 -- ActionMode

---------------------------------------------------------------------------------------------
-- Shortcut and ButtonGroup
---------------------------------------------------------------------------------------------
local Shortcut = Class.native("Shortcut", Resource)
function Shortcut.__init(self)
	self.events = Array.new()
end
Class.prop(Shortcut, "events", nil, function(self, v)
	self.events = v
	self:emit_changed()
end)

function Shortcut.matches_event(self, event): boolean
	for _, own in self.events do
		if own and own:is_match(event, true) then
			return true
		end
	end
	return false
end

function Shortcut.has_valid_event(self): boolean
	for _, own in self.events do
		if own then
			return true
		end
	end
	return false
end

function Shortcut.get_as_text(self): string
	for _, own in self.events do
		if own then
			return own:as_text()
		end
	end
	return "None"
end

local Group = Class.native("ButtonGroup", Resource)
Class.signal(Group, "pressed")
Class.prop(Group, "allow_unpress", false)
Group.is_allow_unpress = Group.get_allow_unpress

function Group.__init(self)
	self._buttons = {}
end

function Group.get_pressed_button(self)
	for _, button in self._buttons do
		if button:is_pressed() then
			return button
		end
	end
	return nil
end

function Group.get_buttons(self)
	return Array.from(table.clone(self._buttons))
end

---------------------------------------------------------------------------------------------
-- BaseButton
---------------------------------------------------------------------------------------------
local Base = Class.native("BaseButton", Control)
Class.signal(Base, "button_down")
Class.signal(Base, "button_up")
Class.signal(Base, "pressed")
Class.signal(Base, "toggled")
Base.focus_mode = 2 -- FOCUS_ALL
Base._down = false -- the pressed state of a toggle button
Base._attempt = false -- pressed, and the button or key still held
Base._inside = false -- the mouse is over it during such a press
Base._hover = false
Base._announced = false -- button_down was sent, button_up is due
Base._byMouse = false -- during a press by the mouse
Base._feedback = false -- shown as pressed for a moment after its shortcut

Class.prop(Base, "action_mode", ON_RELEASE)
Class.prop(Base, "button_mask", 1)
Class.prop(Base, "keep_pressed_outside", false)
Class.prop(Base, "shortcut_feedback", true)
Class.prop(Base, "shortcut_in_tooltip", true)
Base.is_keep_pressed_outside = Base.get_keep_pressed_outside
Base.is_shortcut_feedback, Base.is_shortcut_in_tooltip_enabled = Base.get_shortcut_feedback, Base.get_shortcut_in_tooltip

local function sendPressed(self)
	local f = self._pressed
	if f then
		safeCall(f, self)
	end
	local native = self._pressed_native
	if native then
		native(self)
	end
	emit(self, "pressed")
end

local function sendToggled(self, on: boolean)
	local f = self._toggled
	if f then
		safeCall(f, self, on)
	end
	emit(self, "toggled", on)
end

-- Only one button of a group is down.
local function unpressGroup(self)
	local group = self.button_group
	if not group then
		return
	end
	if self.toggle_mode and not group.allow_unpress then
		self._down = true
	end
	for _, other in table.clone(group._buttons) do
		if other ~= self then
			Base.set_pressed(other, false)
		end
	end
end

local function toggle(self)
	self._down = not self._down
	unpressGroup(self)
	if self.button_group then
		emit(self.button_group, "pressed", self)
	end
	sendToggled(self, self._down)
	sendPressed(self)
end

function Base.set_pressed_no_signal(self, on: boolean)
	if self.toggle_mode and self._down ~= on then
		self._down = on
		self:queue_redraw()
	end
end

function Base.is_pressed(self): boolean
	return if self.toggle_mode then self._down else self._attempt
end

function Base.set_pressed(self, on: boolean)
	local before = self._down
	Base.set_pressed_no_signal(self, on)
	if self._down == before then
		return
	end
	if on then
		unpressGroup(self)
		if self.button_group then
			emit(self.button_group, "pressed", self)
		end
	end
	sendToggled(self, self._down)
end
Class.vprop(Base, "button_pressed", Base.is_pressed, Base.set_pressed)

Class.prop(Base, "toggle_mode", false, function(self, on)
	if not on then
		Base.set_pressed(self, false)
	end
	self.toggle_mode = on
end)
Base.is_toggle_mode = Base.get_toggle_mode

local function endPress(self)
	self._attempt, self._inside = false, false
	if self._announced then
		self._announced = false
		emit(self, "button_up")
	end
end

Class.prop(Base, "disabled", false, function(self, v)
	if self.disabled == v then
		return
	end
	self.disabled = v
	if v then
		if not self.toggle_mode then
			self._down = false
		end
		endPress(self)
	end
	self:queue_redraw()
	updateMinimum(self)
end)
Base.is_disabled = Base.get_disabled

Class.prop(Base, "button_group", nil, function(self, v)
	local old = self.button_group
	if old == v then
		return
	elseif old then
		table.remove(old._buttons, table.find(old._buttons, self))
	end
	self.button_group = v
	if v then
		table.insert(v._buttons, self)
	end
	self:queue_redraw()
end)

function Base._predelete(self)
	self:set_button_group(nil)
end

Class.prop(Base, "shortcut", nil, function(self, v)
	if self.shortcut ~= v then
		self.shortcut = v
		self:set_process_shortcut_input(v ~= nil)
	end
end)

function Base.is_pressing(self): boolean
	return self._attempt
end

function Base.is_hovered(self): boolean
	return self._hover
end

function Base.get_draw_mode(self): number
	if self.disabled then
		return DRAW_DISABLED
	elseif self._feedback then
		return DRAW_HOVER_PRESSED
	elseif self._hover and not self._attempt then
		return if self._down then DRAW_HOVER_PRESSED else DRAW_HOVER
	end
	local down = self._down
	if self._attempt and (self._inside or self.keep_pressed_outside) then
		down = not down
	end
	return if down then DRAW_PRESSED else DRAW_NORMAL
end

-- (BaseButton::on_action_event)
local function act(self, event, mouse: boolean)
	local down = event:is_pressed()
	if down and (not mouse or self._hover) then
		self._attempt, self._inside = true, true
		if not self._announced then
			self._announced = true
			emit(self, "button_down")
		end
	end
	if self._attempt and self._inside and down == (self.action_mode == ON_PRESS) then
		if self.toggle_mode then
			if self.action_mode == ON_PRESS then
				self._attempt, self._inside = false, false
			end
			toggle(self)
		else
			sendPressed(self)
		end
	end
	if not down then
		endPress(self)
	end
	self:queue_redraw()
end

function Base._gui_native(self, event)
	if self.disabled then
		return
	end
	local kind = event._kind
	local masked = kind == "button" and event.button_index > 0
		and bit32.band(self.button_mask, bit32.lshift(1, event.button_index - 1)) ~= 0
	if masked or event:is_action("ui_accept", true) and not event:is_echo() then
		self._byMouse = masked
		act(self, event, kind == "button")
		self._byMouse = false
	elseif kind == "motion" and self._attempt then
		local inside = self:has_point(event.position)
		if inside ~= self._inside then
			self._inside = inside
			self:queue_redraw()
		end
	end
end

function Base._shortcut_native(self, event)
	local shortcut = self.shortcut
	if self.disabled or not shortcut or not event:is_pressed() or event:is_echo() or not self:is_visible_in_tree()
		or not shortcut:matches_event(event) then
		return
	end
	if self.toggle_mode then
		toggle(self)
	else
		sendPressed(self)
	end
	self:queue_redraw()
	self:accept_event()
	local tree = rawget(self, "_tree")
	if self.shortcut_feedback and tree then
		self._feedback = true
		local timer = tree:create_timer(0.2) -- gui/timers/button_shortcut_feedback_highlight_time
		self._feedbackTimer = timer
		Variant.sig(timer, "timeout"):connect(function()
			if self._feedbackTimer == timer and not rawget(self, "_freed") then
				self._feedback = false
				self:queue_redraw()
			end
		end)
	end
end

function Base._on_note(self, what: number)
	Control._on_note(self, what)
	if what == MOUSE_ENTER or what == MOUSE_EXIT then
		self._hover = what == MOUSE_ENTER
		self:queue_redraw()
	elseif what == SCROLL_BEGIN then
		self._attempt = false
		self:queue_redraw()
	elseif what == FOCUS_EXIT then
		self._attempt = false
		if self._announced then
			self._announced = false
			emit(self, "button_up")
		end
	end
end

local function letGo(self)
	if not self.toggle_mode then
		self._down = false
	end
	self._hover, self._attempt, self._inside = false, false, false
end

function Base._visibility_changed(self)
	Control._visibility_changed(self)
	if not self:is_visible_in_tree() then
		letGo(self)
	end
end

function Base._exit_native(self)
	Control._exit_native(self)
	letGo(self)
end

---------------------------------------------------------------------------------------------
-- Button
---------------------------------------------------------------------------------------------
local Button = Class.native("Button", Base)
local BOXES = { "normal", "hover_pressed", "pressed", "hover", "disabled" }
Themes.bind(Button, {
	normal = "stylebox", pressed = "stylebox", hover = "stylebox", hover_pressed = "stylebox", disabled = "stylebox", focus = "stylebox",
	font_color = "color", font_focus_color = "color", font_pressed_color = "color", font_hover_color = "color",
	font_hover_pressed_color = "color", font_disabled_color = "color", font_outline_color = "color",
	icon_normal_color = "color", icon_focus_color = "color", icon_pressed_color = "color", icon_hover_color = "color",
	icon_hover_pressed_color = "color", icon_disabled_color = "color",
	font = "font", font_size = "font_size", outline_size = "constant", line_spacing = "constant", icon = "icon",
	h_separation = "constant", icon_max_width = "constant", align_to_largest_stylebox = "constant",
})
-- the TextServer.LineBreakFlag set of each AutowrapMode: off, arbitrary, word, smart word
local BREAKS = { [0] = 1, 1 + 4, 1 + 2, 1 + 2 + 8 }
Button._words = "" -- the text, translated
Button._shapePending = true
Button._marginLeft, Button._marginRight = 0, 0 -- what a derived class draws beside the text

function Button.__init(self)
	self._paragraph = Class.instantiate(Fonts.TextParagraph)
end

-- The largest margins and size of its style boxes, kept with the theme items they come from.
local function largest(items)
	local all = items._derived
	if not all then
		local size = ZERO
		all = { [0] = 0, 0, 0, 0 }
		for _, name in BOXES do
			local box = items[name]
			if name ~= "hover_pressed" or box ~= Themes.db.fallback_stylebox then
				size = vector.max(size, box:get_minimum_size())
				for side = 0, 3 do
					all[side] = max(all[side], box:get_margin(side))
				end
			end
		end
		all.size = vector.max(size, vcreate(all[0] + all[2], all[1] + all[3], 0))
		items._derived = all
	end
	return all
end
Button._largest_style = function(self)
	return largest(Themes.items(self)).size
end

local function currentBox(self, items)
	local mode = self:get_draw_mode()
	if mode == DRAW_NORMAL then
		return items.normal
	elseif mode == DRAW_HOVER then
		return items.hover
	elseif mode == DRAW_DISABLED then
		return items.disabled
	elseif mode == DRAW_HOVER_PRESSED and items.hover_pressed ~= Themes.db.fallback_stylebox then
		return items.hover_pressed
	end
	return items.pressed
end

local function iconOf(self, items)
	local icon = self.icon
	if icon then
		return icon
	end
	local own = items.icon
	return if own ~= Themes.db.fallback_icon then own else nil
end

local function fitIcon(items, size)
	local most = items.icon_max_width
	if most > 0 and size.x > most then
		return vcreate(most, size.y * most / size.x, 0)
	end
	return size
end
Button._fit_icon = fitIcon

local function shapeInto(self, items, paragraph, text: string)
	paragraph:clear()
	paragraph:set_break_flags(bit32.bor(BREAKS[self.autowrap_mode], self.autowrap_trim_flags))
	paragraph:set_line_spacing(items.line_spacing)
	paragraph:set_text_overrun_behavior(self.text_overrun_behavior)
	if items.font_size > 0 then
		paragraph:add_string(text, items.font, items.font_size)
	end
end

-- The button's text, shaped again once something it depends on has changed.
local function paragraphOf(self, items)
	local paragraph = self._paragraph
	if self._shapePending then
		self._shapePending = false
		shapeInto(self, items, paragraph, self._words)
	end
	return paragraph
end

local function reshape(self)
	self._shapePending = true
	self:queue_redraw()
	updateMinimum(self)
end

-- The size for a text and an icon; the text nil: the button's own.
function Button._size_for(self, text: string?, icon)
	local items = Themes.items(self)
	local paragraph
	if text and text ~= "" then
		paragraph = Class.instantiate(Fonts.TextParagraph)
		shapeInto(self, items, paragraph, text)
	else
		paragraph = paragraphOf(self, items)
	end
	local hasText = self._words ~= "" or text ~= nil and text ~= ""
	local size = paragraph:get_size()
	local w, h = size.x, size.y
	if self.clip_text or self.text_overrun_behavior ~= 0 or self.autowrap_mode ~= 0 then
		w = 0
	end
	local beside = self.vertical_icon_alignment == CENTER
	if not self.expand_icon and icon then
		local iconSize = fitIcon(items, icon:get_size())
		h = if beside then max(h, iconSize.y) else h + iconSize.y
		if self.icon_alignment ~= CENTER then
			w += iconSize.x + (if hasText then max(0, items.h_separation) else 0)
		else
			w = max(w, iconSize.x)
		end
	end
	if hasText then
		local height = items.font:get_height(items.font_size)
		h = if beside then max(h, height) else h + height
	end
	local box = if items.align_to_largest_stylebox ~= 0 then largest(items).size else currentBox(self, items):get_minimum_size()
	return box + vcreate(w, h, 0)
end

function Button.get_minimum_size(self)
	return Button._size_for(self, nil, iconOf(self, Themes.items(self)))
end

for name, default in {
	text_overrun_behavior = 0, autowrap_mode = 0, autowrap_trim_flags = 128, clip_text = false, expand_icon = false,
	icon_alignment = LEFT, vertical_icon_alignment = CENTER,
} do
	Class.prop(Button, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			reshape(self)
		end
	end)
end
for name, default in { flat = false, alignment = CENTER } do
	Class.prop(Button, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			self:queue_redraw()
		end
	end)
end
Class.prop(Button, "text_direction", 0)
Class.prop(Button, "language", "")
Button.is_expand_icon, Button.is_flat = Button.get_expand_icon, Button.get_flat
Button.get_text_alignment, Button.set_text_alignment = Button.get_alignment, Button.set_alignment

function Button._icon_changed(self)
	self:queue_redraw()
	updateMinimum(self)
end
Class.prop(Button, "icon", nil, function(self, v)
	local old = self.icon
	if old == v then
		return
	end
	local changed = Variant.callable(self, "_icon_changed")
	if old then
		Variant.sig(old, "changed"):disconnect(changed)
	end
	self.icon = v
	if v then
		Variant.sig(v, "changed"):connect(changed)
	end
	Button._icon_changed(self)
end)
Button.get_button_icon, Button.set_button_icon = Button.get_icon, Button.set_icon

-- The text in the language in use; OptionButton asks its selected item how.
function Button._translated(self, text: string): string
	return self:atr(text)
end

Class.prop(Button, "text", "", function(self, v)
	v = if type(v) == "string" then v else tostring(v or "")
	local shown = self:_translated(v)
	if self.text ~= v or self._words ~= shown then
		self.text = v
		self._words = shown
		reshape(self)
	end
end)

function Button._on_note(self, what: number)
	Base._on_note(self, what)
	if what == TRANSLATION_CHANGED then
		self._words = self:_translated(self.text)
		reshape(self)
	elseif what == THEME_CHANGED or what == RESIZED and self.autowrap_mode ~= 0 then
		reshape(self)
	end
end

function Button._duplicated(copy, original)
	Control._duplicated(copy, original)
	copy._words = original._words
	copy._shapePending = true
end

local function colorsOf(self, items): (any, any)
	local mode = self:get_draw_mode()
	if mode == DRAW_NORMAL then
		if self:has_focus() then
			return items.font_focus_color, items.icon_focus_color
		end
		return items.font_color, items.icon_normal_color
	elseif mode == DRAW_HOVER_PRESSED then
		return items.font_hover_pressed_color, items.icon_hover_pressed_color
	elseif mode == DRAW_PRESSED then
		return items.font_pressed_color, items.icon_pressed_color
	elseif mode == DRAW_HOVER then
		return items.font_hover_color, items.icon_hover_color
	end
	return items.font_disabled_color, items.icon_disabled_color
end

function Button._draw_native(self)
	local items = Themes.items(self)
	local size = self.size
	local id = self._id
	local whole = Rect2.new(ZERO, size)
	local box = currentBox(self, items)
	if not self.flat then
		box:draw(id, whole)
	end
	if self:has_focus() then
		items.focus:draw(id, whole)
	end
	local icon, shown = iconOf(self, items), self._words
	if shown == "" and not icon then
		return
	end
	local left, top, right, bottom
	if items.align_to_largest_stylebox ~= 0 then
		local all = largest(items)
		left, top, right, bottom = all[0], all[1], all[2], all[3]
	else
		left, top, right, bottom = box:get_margin(0), box:get_margin(1), box:get_margin(2), box:get_margin(3)
	end
	local separation = max(0, items.h_separation)
	local besideLeft, besideRight = self._marginLeft, self._marginRight
	besideLeft += if besideLeft > 0 then separation else 0
	besideRight += if besideRight > 0 then separation else 0
	local wholeW, wholeH = size.x - left - right - besideLeft - besideRight, size.y - top - bottom
	local w, h = wholeW, wholeH
	local color, iconColor = colorsOf(self, items)
	local iconAlignment, iconPlace = self.icon_alignment, self.vertical_icon_alignment
	local paragraph = paragraphOf(self, items)

	if icon then
		local iconSize = icon:get_size()
		if self.expand_icon then
			local textSize = paragraph:get_size()
			local cut = self.clip_text or self.text_overrun_behavior ~= 0 or self.autowrap_mode ~= 0
			local roomW, roomH = wholeW, wholeH
			if not cut and iconAlignment ~= CENTER and textSize.x > 0 then
				roomW -= textSize.x + separation
			end
			if iconPlace ~= CENTER then
				roomH -= textSize.y
			end
			local iw, ih = iconSize.x * roomH / iconSize.y, roomH
			if iw > roomW then
				iw, ih = roomW, iconSize.y * roomW / iconSize.x
			end
			iconSize = vcreate(iw, ih, 0)
		end
		iconSize = fitIcon(items, iconSize)
		local iw, ih = round(iconSize.x), round(iconSize.y)
		if iw > 0 then
			local x, y
			if iconAlignment == RIGHT then
				x = size.x - right - besideRight - iw
			else
				x = left + besideLeft + (if iconAlignment == CENTER then (wholeW - iw) / 2 else 0)
			end
			if iconPlace == RIGHT then
				y = size.y - bottom - ih
			else
				y = top + (if iconPlace == CENTER then (wholeH - ih) / 2 else 0)
			end
			self:draw_texture_rect(icon, Rect2.new(floor(x), floor(y), iw, ih), false, iconColor)
		end
		if shown ~= "" then
			if iconAlignment ~= CENTER then
				w -= iw + separation
			end
			if iconPlace ~= CENTER then
				h -= ih
			end
		end
	end
	if shown == "" then
		return
	end
	local alignment = self.alignment
	paragraph:set_alignment(alignment)
	local width = ceil(max(1, w))
	if self.autowrap_mode ~= 0 and math.abs(width - paragraph.width) > 0.00001 then
		updateMinimum(self)
	end
	paragraph:set_width(width)
	local x = left + besideLeft + (if alignment == CENTER then (w - width) / 2 else 0)
	if iconAlignment == LEFT then
		x += wholeW - w
	end
	local y = (h - paragraph:get_size().y) / 2 + top
	if iconPlace == LEFT then
		y += wholeH - h
	end
	local at = vcreate(x, y, 0)
	if items.outline_size > 0 and items.font_outline_color.a > 0 then
		paragraph:draw_outline(id, at, items.outline_size, items.font_outline_color)
	end
	paragraph:draw(id, at, color)
end

---------------------------------------------------------------------------------------------
-- CheckBox and CheckButton
---------------------------------------------------------------------------------------------
-- The size of the largest of the named icons.
local function iconSize(items, names)
	local size = ZERO
	for _, name in names do
		size = vector.max(size, items[name]:get_size())
	end
	return fitIcon(items, size)
end

local function withIcon(self, size)
	local icon = self:_check_size()
	if icon.x <= 0 and icon.y <= 0 then
		return size
	end
	local items = Themes.items(self)
	local padding = largest(items).size
	local w, h = size.x - padding.x, size.y - padding.y
	if w > 0 and icon.x > 0 then
		w += max(0, items.h_separation)
	end
	return vcreate(w + icon.x, max(h, icon.y), 0) + padding
end

local function checkable(C, onLeft: boolean)
	C.toggle_mode = true
	C.alignment = LEFT
	function C.__init(self)
		local size = self:_check_size().x
		self._marginLeft, self._marginRight = if onLeft then size else 0, if onLeft then 0 else size
	end
	function C.get_minimum_size(self)
		return withIcon(self, Button.get_minimum_size(self))
	end
	function C._on_note(self, what: number)
		Button._on_note(self, what)
		if what == THEME_CHANGED or what == TRANSLATION_CHANGED then
			C.__init(self)
		end
	end
end

local function drawCheck(self, icon, items, x: number, y: number, color)
	local size = fitIcon(items, icon:get_size())
	icon:draw_rect(self._id, Rect2.new(x, y, size.x, size.y), false, color)
end

local CheckBox = Class.native("CheckBox", Button)
local CHECKS = { "checked", "unchecked", "radio_checked", "radio_unchecked", "checked_disabled", "unchecked_disabled",
	"radio_checked_disabled", "radio_unchecked_disabled" }
Themes.bind(CheckBox, {
	check_v_offset = "constant", checkbox_checked_color = "color", checkbox_unchecked_color = "color",
	checked = "icon", unchecked = "icon", radio_checked = "icon", radio_unchecked = "icon",
	checked_disabled = "icon", unchecked_disabled = "icon", radio_checked_disabled = "icon", radio_unchecked_disabled = "icon",
})
checkable(CheckBox, true)

function CheckBox._check_size(self)
	return iconSize(Themes.items(self), CHECKS)
end

function CheckBox._draw_native(self)
	Button._draw_native(self)
	local items = Themes.items(self)
	local on = self:is_pressed()
	local name = (if self.button_group then "radio_" else "") .. (if on then "checked" else "unchecked") .. (if self.disabled then "_disabled" else "")
	local y = toInt((self.size.y - self:_check_size().y) / 2) + items.check_v_offset
	drawCheck(self, items[name], items, items.normal:get_margin(0), y, if on then items.checkbox_checked_color else items.checkbox_unchecked_color)
end

local CheckButton = Class.native("CheckButton", Button)
Themes.bind(CheckButton, {
	check_v_offset = "constant", button_checked_color = "color", button_unchecked_color = "color",
	checked = "icon", unchecked = "icon", checked_disabled = "icon", unchecked_disabled = "icon",
})
checkable(CheckButton, false)
local SWITCHES, OFF_SWITCHES = { "checked", "unchecked" }, { "checked_disabled", "unchecked_disabled" }

function CheckButton._check_size(self)
	return iconSize(Themes.items(self), if self.disabled then OFF_SWITCHES else SWITCHES)
end

function CheckButton._draw_native(self)
	Button._draw_native(self)
	local items = Themes.items(self)
	local on = self:is_pressed()
	local names = if self.disabled then OFF_SWITCHES else SWITCHES
	local size = self:_check_size()
	local x = self.size.x - (size.x + items.normal:get_margin(2))
	local y = (self.size.y - size.y) / 2 + items.check_v_offset
	drawCheck(self, items[names[if on then 1 else 2]], items, x, y, if on then items.button_checked_color else items.button_unchecked_color)
end

---------------------------------------------------------------------------------------------
-- ColorPickerButton
---------------------------------------------------------------------------------------------
local Picker = Class.native("ColorPickerButton", Button)
Class.signal(Picker, "color_changed")
Class.signal(Picker, "popup_closed")
Class.signal(Picker, "picker_created")
Picker.toggle_mode = true
Themes.bind(Picker, { bg = "icon" })
Class.prop(Picker, "color", Color.new(0, 0, 0, 1), function(self, v)
	if self.color ~= v then
		self.color = v
		self:queue_redraw()
	end
end)
Class.prop(Picker, "edit_alpha", true, function(self, v)
	self.edit_alpha = v
	self:queue_redraw()
end)
Class.prop(Picker, "edit_intensity", true)
Picker.get_pick_color, Picker.set_pick_color = Picker.get_color, Picker.set_color

function Picker._draw_native(self)
	Button._draw_native(self)
	local items = Themes.items(self)
	local size = self.size - items.normal:get_minimum_size()
	local r = Rect2.new(items.normal:get_offset(), size)
	self:draw_texture_rect(items.bg, r, true)
	self:draw_rect(r, self.color)
end

return { BaseButton = Base, Button = Button, ButtonGroup = Group, Shortcut = Shortcut }
