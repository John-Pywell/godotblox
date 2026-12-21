--!nonstrict
--!native
-- SpinBox (scene/gui/spin_box.cpp): a number in a LineEdit with a button to raise and one to
-- lower it.
--
-- The text follows the value when the box is drawn. A typed text is a sum in Godot's Expression;
-- here it may hold numbers, + - * / % ** and brackets.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Str = require("../../core/Str")
local MathFns = require("../../core/MathFns")
local Signal = require("../../core/Signal")
local Object = require("../Object").Object
local Themes = require("../Theme")
local Timer = require("../Timer")
local Rects = require("./Rects")
local Ranges = require("./Ranges")
local LineEdit = require("./LineEdit").LineEdit
local Control = require("../Control").Control

local vcreate = vector.create
local abs, max = math.abs, math.max
local Rect2 = Types.Rect2
local toInt = Rects.toInt
local calculate = Ranges.calculate
local THEME_CHANGED, TRANSLATION_CHANGED, MOUSE_EXIT = 45, 2010, 42
local LEFT, RIGHT, WHEEL_UP, WHEEL_DOWN = 1, 2, 4, 5
local MOUSE_VISIBLE, MOUSE_HIDDEN, MOUSE_CAPTURED = 0, 1, 2
local INTERNAL_FRONT, PASS, FULL_RECT, DEFERRED = 1, 1, 15, 1
local EPSILON = 0.00001
local HOLD_DELAY, HOLD_RATE = 0.6, 0.075 -- seconds a button is held before it repeats, and between repeats
local DRAG_START = 2 -- pixels
local DRAG_SPEED, DRAG_CURVE = 0.01, 1.8 -- steps for a drag of d pixels: DRAG_SPEED * d ^ DRAG_CURVE

---------------------------------------------------------------------------------------------
-- sums
---------------------------------------------------------------------------------------------

-- The value of the sum a text begins with, nil when it begins with none. As in GDScript, whole
-- numbers divide into a whole number.
local function evaluate(text: string): number?
	local at = 1
	local failed = false
	local sum

	local function sign(pattern: string): string?
		at = string.match(text, "^%s*()", at) :: any
		local found = string.match(text, "^" .. pattern, at)
		if found then
			at += #found
		end
		return found
	end

	local function atom(): (number, boolean)
		if sign("%(") then
			local value, whole = sum()
			failed = failed or not sign("%)")
			return value, whole
		end
		local digits = sign("%d+%.?%d*[eE][+-]?%d+") or sign("%d+%.%d*") or sign("%.%d+") or sign("%d+")
		local value = digits and tonumber(digits)
		if not value then
			failed = true
			return 0, true
		end
		return value, not string.find(digits, "[%.eE]")
	end

	local function signed(): (number, boolean)
		if sign("%-") then
			local value, whole = signed()
			return -value, whole
		elseif sign("%+") then
			return signed()
		end
		local value, whole = atom()
		while not failed and sign("%*%*") do
			local power, wholePower = atom()
			value, whole = value ^ power, whole and wholePower
		end
		return value, whole
	end

	local function product(): (number, boolean)
		local value, whole = signed()
		while not failed do
			local operator = sign("[%*/%%]")
			if not operator then
				break
			end
			local other, wholeOther = signed()
			whole = whole and wholeOther
			if operator == "*" then
				value *= other
			elseif whole and other == 0 then
				value = 0
			elseif operator == "/" then
				value = if whole then toInt(value / other) else value / other
			else
				failed = failed or not whole
				value = math.fmod(value, other)
			end
		end
		return value, whole
	end

	function sum(): (number, boolean)
		local value, whole = product()
		while not failed do
			local operator = sign("[%+%-]")
			if not operator then
				break
			end
			local other, wholeOther = product()
			value += if operator == "+" then other else -other
			whole = whole and wholeOther
		end
		return value, whole
	end

	local value = sum()
	return if failed then nil else value
end

---------------------------------------------------------------------------------------------
-- SpinBox
---------------------------------------------------------------------------------------------
local SpinBox = Class.native("SpinBox", Ranges.Range)
do
	local items = {
		buttons_vertical_separation = "constant", field_and_buttons_separation = "constant", buttons_width = "constant",
		set_min_buttons_width_from_icons = "constant", updown = "icon",
		field_and_buttons_separator = "stylebox", up_down_buttons_separator = "stylebox",
	}
	for _, side in { "up", "down" } do
		for _, state in { "", "_hover", "_pressed", "_disabled" } do
			items[side .. state] = "icon"
			items[`{side}{state}_icon_modulate`] = "color"
		end
		for _, state in { "", "_hovered", "_pressed", "_disabled" } do
			items[`{side}_background{state}`] = "stylebox"
		end
	end
	Themes.bind(SpinBox, items)
end
SpinBox.custom_arrow_step = 0
SpinBox._blockWidth = 0 -- of the buttons and their distance from the text
SpinBox._buttonsLeft, SpinBox._buttonsWidth = 0, 0
SpinBox._upHeight, SpinBox._downTop, SpinBox._downHeight = 0, 0, 0
SpinBox._shownValue = "" -- the value's text, without prefix and suffix
SpinBox._accepted = true -- no text is being typed
SpinBox._dragAllowed = false
SpinBox._drag = nil -- while the mouse drags the value: { from, y }
SpinBox._over, SpinBox._pressing = nil, nil -- "up" or "down"

-- (SpinBox::_compute_sizes)
local function measure(self)
	local items = Themes.items(self)
	local gap = items.field_and_buttons_separation
	local w = items.buttons_width + gap
	if items.set_min_buttons_width_from_icons ~= 0 or items.buttons_width < 0 then
		local widest = items.updown:get_width()
		for _, side in { "up", "down" } do
			for _, state in { "", "_hover", "_pressed", "_disabled" } do
				widest = max(widest, items[side .. state]:get_width())
			end
		end
		w = max(widest + gap, w)
	end
	if w ~= self._blockWidth then
		local edit = self._edit
		edit:set_offset(0, 0)
		edit:set_offset(2, -w)
		self._blockWidth = w
	end
	local width, height = toInt(self.size.x), toInt(self.size.y)
	local between = math.clamp(items.buttons_vertical_separation, 0, height)
	self._buttonsWidth = w - gap
	self._buttonsLeft = width - self._buttonsWidth
	self._upHeight = toInt((height - between) / 2)
	self._downHeight = height - self._upHeight - between
	self._downTop = height - self._downHeight
end

function SpinBox.get_minimum_size(self)
	return self._edit:get_combined_minimum_size() + vcreate(self._blockWidth, 0, 0)
end

-- (SpinBox::_update_text)
local function updateText(self, onlyIfChanged: boolean?)
	local step = self.step
	local value = Str.num(self.value, if step < 1e-13 then 16 else MathFns.step_decimals(step))
	if onlyIfChanged and value == self._shownValue then
		return
	end
	self._shownValue = value
	local edit = self._edit
	if not edit:is_editing() then
		if self.prefix ~= "" then
			value = self.prefix .. " " .. value
		end
		if self.suffix ~= "" then
			value ..= " " .. self.suffix
		end
	end
	if not self._accepted and self.update_on_text_changed and not string.find(edit.text, "[%.,]") then
		value = Str.num(self.value, 0)
	end
	LineEdit._set_text_with_selection(edit, value)
end

local function setValue(self, value: number)
	self:set_value(value)
end

local function submit(self, given: string)
	if given == "" then
		return
	end
	local text = given
	if self.update_on_text_changed then
		text = string.gsub(given, ",", ".")
		local pointFirst = string.sub(text, 1, 1) == "."
		if not pointFirst and string.sub(given, -1) == "." then
			return
		elseif pointFirst then
			self._edit:set_text("0.")
			self._edit:set_caret_column(2)
			return
		end
	end
	local before, behind = self.prefix .. " ", " " .. self.suffix
	local value = evaluate(Str.trim_suffix(Str.trim_prefix((string.gsub(text, ";", ",")), before), behind))
		or evaluate(Str.trim_suffix(Str.trim_prefix(given, before), behind))
	if value then
		setValue(self, value)
	end
	updateText(self)
end

function SpinBox._text_changed(self, text: string)
	self._accepted = false
	local caret = self._edit.caret_column
	submit(self, text)
	if self.update_on_text_changed and not string.find(text, "^[%.,]") then
		self._edit:set_caret_column(caret)
	end
end

local function editingToggled(self, on: boolean)
	local edit = self._edit
	local Input = Class.byName.Input
	if on then
		local caret = edit.caret_column
		updateText(self)
		edit:set_caret_column(caret)
		if edit.select_all_on_focus and not Input.is_mouse_button_pressed(LEFT) then
			edit:select_all()
		end
		return
	end
	self._accepted = true
	if Input.is_action_pressed("ui_cancel") or edit.text == "" then
		updateText(self)
	else
		edit:set_text(Str.trim_suffix(Str.trim_suffix(edit.text, "."), ","))
		updateText(self, true)
		submit(self, edit.text)
	end
end

-- One step up or down, to a multiple of the arrows' step.
local function stepBy(self, up: boolean)
	local arrows = self.custom_arrow_step
	local step = MathFns.snapped(if arrows ~= 0 then arrows else self.step, self.step)
	local value = self.value
	local new = calculate(self, value, step)
	if up and new <= value + EPSILON or not up and new >= value - EPSILON then
		new = calculate(self, value + (if up then step else -step), step)
	end
	setValue(self, new)
end

local function holdTimeout(self)
	local timer = self._timer
	if self._drag or not Class.byName.Input.is_mouse_button_pressed(LEFT) then
		timer:stop()
		return
	end
	stepBy(self, self:get_local_mouse_position().y < self.size.y / 2)
	if timer.one_shot then
		timer:set_wait_time(HOLD_RATE)
		timer:set_one_shot(false)
		timer:start()
	end
end

local function endDrag(self)
	if self._drag then
		self._drag = nil
		local Input = Class.byName.Input
		Input.set_mouse_mode(MOUSE_HIDDEN)
		self:warp_mouse(self._dragStart)
		Input.set_mouse_mode(MOUSE_VISIBLE)
	end
end

function SpinBox.__init(self)
	local edit = Class.instantiate(LineEdit)
	self._edit = edit
	edit:set_emoji_menu_enabled(false)
	self:add_child(edit, false, INTERNAL_FRONT)
	edit:set_theme_type_variation("SpinBoxInnerLineEdit")
	edit:set_anchors_and_offsets_preset(FULL_RECT)
	edit:set_mouse_filter(PASS)
	Object.connect(edit, "text_submitted", function(text)
		submit(self, text)
	end, DEFERRED)
	Object.connect(edit, "editing_toggled", function(on)
		editingToggled(self, on)
	end, DEFERRED)
	Object.connect(edit, "gui_input", function()
		if self._drag then
			edit:accept_event()
		end
	end)
	local timer = Class.instantiate(Timer)
	self._timer = timer
	Object.connect(timer, "timeout", function()
		holdTimeout(self)
	end)
	self:add_child(timer, false, INTERNAL_FRONT)
end

function SpinBox.get_line_edit(self)
	return self._edit
end

function SpinBox.apply(self)
	submit(self, self._edit.text)
end

for _, name in { "prefix", "suffix" } do
	Class.prop(SpinBox, name, "", function(self, v)
		if self[name] ~= v then
			self[name] = v
			updateText(self)
		end
	end)
end
Class.prop(SpinBox, "custom_arrow_step", 0)
Class.prop(SpinBox, "update_on_text_changed", false, function(self, v)
	if self.update_on_text_changed == v then
		return
	end
	self.update_on_text_changed = v
	local changed = self._onTyped
	if not changed then
		changed = function(text)
			SpinBox._text_changed(self, text)
		end
		self._onTyped = changed
	end
	if v then
		Object.connect(self._edit, "text_changed", changed, DEFERRED)
	else
		Object.disconnect(self._edit, "text_changed", changed)
	end
end)
Class.vprop(SpinBox, "alignment", function(self)
	return self._edit.alignment
end, function(self, v)
	self._edit:set_horizontal_alignment(v)
end)
SpinBox.get_horizontal_alignment, SpinBox.set_horizontal_alignment = SpinBox.get_alignment, SpinBox.set_alignment
Class.vprop(SpinBox, "select_all_on_focus", function(self)
	return self._edit.select_all_on_focus
end, function(self, v)
	self._edit:set_select_all_on_focus(v)
end)
SpinBox.is_select_all_on_focus = SpinBox.get_select_all_on_focus
Class.vprop(SpinBox, "editable", function(self)
	return self._edit.editable
end, function(self, v)
	self._edit:set_editable(v)
	self:queue_redraw()
end)
SpinBox.is_editable = SpinBox.get_editable

---------------------------------------------------------------------------------------------
-- input
---------------------------------------------------------------------------------------------
local function buttonAt(self, position): string?
	local x, y = position.x - self._buttonsLeft, position.y
	if x < 0 or x >= self._buttonsWidth or y < 0 then
		return nil
	elseif y < self._upHeight then
		return "up"
	elseif y >= self._downTop and y < self._downTop + self._downHeight then
		return "down"
	end
	return nil
end

function SpinBox._gui_native(self, event)
	local edit = self._edit
	if not edit.editable then
		return
	end
	local kind = event._kind
	if kind == "button" then
		local button, on = event.button_index, buttonAt(self, event.position)
		if event.pressed then
			if button == LEFT then
				self._accepted = true
				edit:grab_focus()
				if on then
					stepBy(self, on == "up")
				end
				self._pressing = on
				self:queue_redraw()
				local timer = self._timer
				timer:set_wait_time(HOLD_DELAY)
				timer:set_one_shot(true)
				timer:start()
				self._dragAllowed = true
				self._dragStart = event.position
			elseif button == RIGHT then
				edit:grab_focus()
				if on then
					setValue(self, if on == "up" then self.max_value else self.min_value)
				end
			elseif (button == WHEEL_UP or button == WHEEL_DOWN) and edit:is_editing() then
				setValue(self, self.value + self.step * event.factor * (if button == WHEEL_UP then 1 else -1))
				self:accept_event()
			end
		elseif button == LEFT then
			if self._pressing then
				self._pressing = nil
				self:queue_redraw()
			end
			self._timer:stop()
			endDrag(self)
			self._dragAllowed = false
			edit._selectOnRelease = false
		end
	elseif kind == "motion" then
		local over = buttonAt(self, event.position)
		if over ~= self._over then
			self._over = over
			self:queue_redraw()
		end
		if bit32.band(event.button_mask, 1) ~= 0 then
			local drag = self._drag
			if drag then
				drag.y += event.relative.y
				local steps = -DRAG_SPEED * abs(drag.y) ^ DRAG_CURVE * math.sign(drag.y)
				setValue(self, math.clamp(drag.from + self.step * steps, self.min_value, self.max_value))
			elseif self._dragAllowed and vector.magnitude(self._dragStart - event.position) > DRAG_START then
				Class.byName.Input.set_mouse_mode(MOUSE_CAPTURED)
				self._drag = { from = self.value, y = 0 }
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- notifications, drawing
---------------------------------------------------------------------------------------------
function SpinBox._enter_native(self)
	Control._enter_native(self)
	measure(self)
	updateText(self)
end

function SpinBox._exit_native(self)
	endDrag(self)
	Control._exit_native(self)
end

function SpinBox._visibility_changed(self)
	Control._visibility_changed(self)
	self._dragAllowed = false
	endDrag(self)
end

local updateMinimum = Control.update_minimum_size
function SpinBox._on_note(self, what: number)
	Control._on_note(self, what)
	if what == MOUSE_EXIT and self._over then
		self._over = nil
		self:queue_redraw()
	elseif what == THEME_CHANGED then
		Signal.defer(function()
			if not rawget(self, "_freed") then
				updateMinimum(self)
				updateMinimum(self._edit)
			end
		end)
	elseif what == TRANSLATION_CHANGED then
		self:queue_redraw()
	end
end

-- The look of a button: what follows "up" and "down" in the names of its icon and of its box.
local function stateOf(self, side: string, atEnd: boolean): (string, string)
	if atEnd or not self._edit.editable then
		return "_disabled", "_disabled"
	elseif self._drag then
		return "", ""
	elseif self._pressing == side then
		return "_pressed", "_pressed"
	elseif self._over == side then
		return "_hover", "_hovered"
	end
	return "", ""
end

local function drawButton(self, items, side: string, atEnd: boolean, top: number, height: number, arrow: boolean)
	local state, boxState = stateOf(self, side, atEnd)
	local left, width = self._buttonsLeft, self._buttonsWidth
	items[`{side}_background{boxState}`]:draw(self._id, Rect2.new(left, top, width, height))
	if arrow then
		local icon = items[side .. state]
		local at = vcreate(left + toInt((width - icon:get_width()) / 2), top + toInt((height - icon:get_height()) / 2), 0)
		icon:draw(self._id, at, items[`{side}{state}_icon_modulate`])
	end
end

function SpinBox._draw_native(self)
	updateText(self, true)
	measure(self)
	local items = Themes.items(self)
	local id = self._id
	local height = toInt(self.size.y)
	local value = self.value
	items.up_down_buttons_separator:draw(id, Rect2.new(self._buttonsLeft, self._upHeight, self._buttonsWidth, self._downTop - self._upHeight))
	items.field_and_buttons_separator:draw(id, Rect2.new(toInt(self.size.x) - self._blockWidth, 0, items.field_and_buttons_separation, height))
	local both = items.updown -- one icon for the two buttons takes the place of theirs
	local size = both:get_size()
	local arrows = abs(size.x) < EPSILON and abs(size.y) < EPSILON
	drawButton(self, items, "up", value == self.max_value and not self.allow_greater, 0, self._upHeight, arrows)
	drawButton(self, items, "down", value == self.min_value and not self.allow_lesser, self._downTop, self._downHeight, arrows)
	if not arrows then
		both:draw(id, vcreate(self._buttonsLeft + toInt((self._buttonsWidth - size.x) / 2), toInt((height - size.y) / 2), 0))
	end
end

return { SpinBox = SpinBox, evaluate = evaluate }
