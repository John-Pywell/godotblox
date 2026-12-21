--!nonstrict
--!native
-- Input: InputEvent classes, the InputMap and Input singletons, OS key name helpers.
-- Ported from core/input/input.cpp, input_map.cpp, input_event.cpp (Godot 4.5.1).
--
-- Platform-facing API (the platform's input back end calls these on `require(scene/Input)`;
-- every feed_* call only buffers the event, like Godot's desktop builds: buffered events are
-- applied and dispatched at the start of the next frame by `beginFrame`, or by
-- Input.flush_buffered_events()):
--   feed_key(keycode, physical_keycode, pressed, echo, unicode, shift, ctrl, alt, meta)
--   feed_mouse_button(button_index, pressed, x, y, double_click)   x, y in viewport pixels (512x288)
--   feed_mouse_motion(x, y, rel_x, rel_y)                         idem
--   feed_joy_button(device, button, pressed)                       JoyButton values (0 = A ...)
--   feed_joy_axis(device, axis, value)                             JoyAxis values, -1..1 (triggers 0..1)
--   feed_joy_connection(device, connected, name)
-- Optional platform hooks in `Platform.input` (all may be nil):
--   setMouseMode(mode)                          Input.MOUSE_MODE_* changed
--   warpMouse(x, y)                             Input.warp_mouse
--   vibrate(device, weak, strong, duration)     Input.start_joy_vibration
--   stopVibration(device)                       Input.stop_joy_vibration
--   touch = true                                DisplayServer.is_touchscreen_available()
--
-- Module hooks: setup(project) builds the InputMap from project.godot ([input] section, with
-- `project.input_order` as the action order when the converter provides it); attach(tree, root);
-- beginFrame(tree, dt) flushes the buffered events.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Variant = require("../core/Variant")
local Types = require("../core/Types")
local Signal = require("../core/Signal")
local Platform = require("../core/Platform")
local GD = require("../core/GD")
local Keys = require("../core/Keys")
local Hooks = require("../core/Hooks")
local ObjectMod = require("./Object")
local Singletons = require("./Singletons")
local ResourceLoader = require("./ResourceLoader")

local Object, Resource = ObjectMod.Object, ObjectMod.Resource
local Engine, OS = Singletons.Engine, Singletons.OS
local G = GD.G

local vcreate = vector.create
local band, bor, lshift = bit32.band, bit32.bor, bit32.lshift
local abs = math.abs

local function f32(x: number): number
	return vcreate(x, 0, 0).x
end

local DEFAULT_DEADZONE = 0.2
local DEFAULT_TOGGLE_DEADZONE = 0.5
local ALL_DEVICES = -1
local MAX_EVENT = 32
local NEVER = math.huge -- UINT64_MAX frame number

local ModuleInput = {}

---------------------------------------------------------------------------------------------
-- InputEvent hierarchy (core/input/input_event.cpp)
---------------------------------------------------------------------------------------------
local InputEvent = Class.native("InputEvent", Resource)
InputEvent._kind = "" -- which of the classes below it is, for a quick look
InputEvent.DEVICE_ID_EMULATION = -1
InputEvent.DEVICE_ID_INTERNAL = -2
Class.prop(InputEvent, "device", 0)
InputEvent.pressed = false
InputEvent.canceled = false

local InputMap -- forward

-- InputMap::event_get_action_status -> valid, pressed, strength, raw, index
local function actionStatus(event, action, exact)
	return InputMap._status(event, action, exact)
end

function InputEvent.is_action(self, action, exact: boolean?): boolean
	return (actionStatus(self, action, exact == true))
end

function InputEvent.is_action_pressed(self, action, allowEcho: boolean?, exact: boolean?): boolean
	local valid, pressed = actionStatus(self, action, exact == true)
	return valid and pressed and (allowEcho == true or not self:is_echo())
end

function InputEvent.is_action_released(self, action, exact: boolean?): boolean
	local valid, pressed = actionStatus(self, action, exact == true)
	return valid and not pressed
end

function InputEvent.get_action_strength(self, action, exact: boolean?): number
	local valid, _, strength = actionStatus(self, action, exact == true)
	return valid and strength or 0
end

function InputEvent.get_action_raw_strength(self, action, exact: boolean?): number
	local valid, _, _, raw = actionStatus(self, action, exact == true)
	return valid and raw or 0
end

function InputEvent.is_canceled(self): boolean
	return self.canceled == true
end

function InputEvent.is_pressed(self): boolean
	return self.pressed == true and not self.canceled
end

function InputEvent.is_released(self): boolean
	return not self.pressed and not self.canceled
end

function InputEvent.is_echo(_self): boolean
	return false
end

function InputEvent.is_action_type(_self): boolean
	return false
end

function InputEvent.is_match(_self, _event, _exact): boolean
	return false
end

function InputEvent.as_text(_self): string
	return ""
end

function InputEvent.accumulate(_self, _event): boolean
	return false
end

-- A copy with its position, and its motion, taken through a transform; events without one stay.
function InputEvent.xformed_by(self, xform, offset)
	local position = self.position
	if position == nil then
		return self
	end
	local copy = table.clone(self)
	copy.position = Types.Transform2D.xform(xform, if offset then position + offset else position)
	if self.relative then
		copy.relative = Types.Transform2D.basis_xform(xform, self.relative)
		copy.velocity = Types.Transform2D.basis_xform(xform, self.velocity)
	end
	return copy
end

-- action_match(self, event, exact, deadzone) -> match, pressed, strength, raw
function InputEvent._match(_self, _event, _exact, _deadzone)
	return false
end

function InputEvent._to_string(self)
	return self:as_text()
end

local InputEventFromWindow = Class.native("InputEventFromWindow", InputEvent)
Class.prop(InputEventFromWindow, "window_id", 0)

-- InputEventWithModifiers -------------------------------------------------------------------
local InputEventWithModifiers = Class.native("InputEventWithModifiers", InputEventFromWindow)
Class.prop(InputEventWithModifiers, "alt_pressed", false)
Class.prop(InputEventWithModifiers, "shift_pressed", false)
Class.prop(InputEventWithModifiers, "ctrl_pressed", false, function(self, v) if not self.command_or_control_autoremap then self.ctrl_pressed = v == true end end)
Class.prop(InputEventWithModifiers, "meta_pressed", false, function(self, v) if not self.command_or_control_autoremap then self.meta_pressed = v == true end end)
Class.prop(InputEventWithModifiers, "command_or_control_autoremap", false, function(self, v) v = v == true if self.command_or_control_autoremap == v then return end self.command_or_control_autoremap = v self.ctrl_pressed = v self.meta_pressed = false end)

function InputEventWithModifiers.is_command_or_control_pressed(self): boolean
	return self.ctrl_pressed
end

function InputEventWithModifiers.get_modifiers_mask(self): number
	local m = 0
	if self.ctrl_pressed then
		m = bor(m, Keys.MASK_CTRL)
	end
	if self.shift_pressed then
		m = bor(m, Keys.MASK_SHIFT)
	end
	if self.alt_pressed then
		m = bor(m, Keys.MASK_ALT)
	end
	if self.meta_pressed then
		m = bor(m, Keys.MASK_META)
	end
	if self.command_or_control_autoremap then
		m = bor(m, Keys.MASK_CTRL)
	end
	return m
end

local function modsText(self): string
	local parts = {}
	if self.ctrl_pressed then
		table.insert(parts, Keys.MOD_NAMES.ctrl)
	end
	if self.shift_pressed then
		table.insert(parts, Keys.MOD_NAMES.shift)
	end
	if self.alt_pressed then
		table.insert(parts, Keys.MOD_NAMES.alt)
	end
	if self.meta_pressed then
		table.insert(parts, Keys.MOD_NAMES.meta)
	end
	return table.concat(parts, "+")
end

function InputEventWithModifiers.as_text(self): string
	return modsText(self)
end

function InputEventWithModifiers.set_modifiers_from_event(self, e)
	self.alt_pressed = e.alt_pressed
	self.shift_pressed = e.shift_pressed
	Variant.setp(self, "ctrl_pressed", e.ctrl_pressed)
	Variant.setp(self, "meta_pressed", e.meta_pressed)
end

local function withMods(self, kc: string): string
	if kc == "" then
		return kc
	end
	local m = modsText(self)
	return m == "" and kc or (m .. "+" .. kc)
end

-- InputEventKey -------------------------------------------------------------------------------
local InputEventKey = Class.native("InputEventKey", InputEventWithModifiers)
InputEventKey._kind = "key"
Class.prop(InputEventKey, "pressed", false)
Class.prop(InputEventKey, "keycode", 0)
Class.prop(InputEventKey, "physical_keycode", 0)
Class.prop(InputEventKey, "key_label", 0)
Class.prop(InputEventKey, "unicode", 0)
Class.prop(InputEventKey, "location", 0)
Class.prop(InputEventKey, "echo", false)
InputEventKey._is_key = true
InputEventKey._is_shortcut = true

function InputEventKey.is_echo(self): boolean
	return self.echo == true
end

function InputEventKey.is_action_type(_self): boolean
	return true
end

function InputEventKey.get_keycode_with_modifiers(self): number
	return bor(self.keycode, InputEventWithModifiers.get_modifiers_mask(self))
end

function InputEventKey.get_physical_keycode_with_modifiers(self): number
	return bor(self.physical_keycode, InputEventWithModifiers.get_modifiers_mask(self))
end

function InputEventKey.get_key_label_with_modifiers(self): number
	return bor(self.key_label, InputEventWithModifiers.get_modifiers_mask(self))
end

local function keyText(code: number): string
	if code ~= 0 then
		return Keys.keycodeGetString(code)
	end
	return "(Unset)"
end

function InputEventKey.as_text_keycode(self): string
	return withMods(self, keyText(self.keycode))
end

function InputEventKey.as_text_physical_keycode(self): string
	return withMods(self, keyText(self.physical_keycode))
end

function InputEventKey.as_text_key_label(self): string
	return withMods(self, keyText(self.key_label))
end

function InputEventKey.as_text_location(self): string
	local l = self.location
	return l == 1 and "left" or l == 2 and "right" or ""
end

function InputEventKey.as_text(self): string
	local kc
	if self.keycode == 0 and self.physical_keycode == 0 and self.key_label ~= 0 then
		kc = Keys.keycodeGetString(self.key_label) .. " (Unicode)"
	elseif self.keycode ~= 0 then
		kc = Keys.keycodeGetString(self.keycode)
	elseif self.physical_keycode ~= 0 then
		kc = Keys.keycodeGetString(self.physical_keycode) .. " (Physical)"
	else
		kc = "(Unset)"
	end
	return withMods(self, kc)
end

function InputEventKey._match(self, key, exact, _deadzone)
	if not Class.isInstance(key, InputEventKey) then
		return false
	end
	local match
	if self.keycode == 0 and self.physical_keycode == 0 and self.key_label ~= 0 then
		match = self.key_label == key.key_label
	elseif self.keycode ~= 0 then
		match = self.keycode == key.keycode
	elseif self.physical_keycode ~= 0 then
		match = self.physical_keycode == key.physical_keycode
		if self.location ~= 0 then
			match = match and self.location == key.location
		end
	else
		match = false
	end
	local am = InputEventWithModifiers.get_modifiers_mask(self)
	local km = InputEventWithModifiers.get_modifiers_mask(key)
	if key:is_pressed() then
		match = match and band(am, km) == am
	end
	if exact then
		match = match and am == km
	end
	if match then
		local p = key:is_pressed()
		local s = p and 1 or 0
		return true, p, s, s
	end
	return false
end

function InputEventKey.is_match(self, key, exact: boolean?): boolean
	if exact == nil then
		exact = true
	end
	if not Class.isInstance(key, InputEventKey) then
		return false
	end
	local same = not exact or InputEventWithModifiers.get_modifiers_mask(self) == InputEventWithModifiers.get_modifiers_mask(key)
	if self.keycode == 0 and self.physical_keycode == 0 and self.key_label ~= 0 then
		return self.key_label == key.key_label and same
	elseif self.keycode ~= 0 then
		return self.keycode == key.keycode and same
	elseif self.physical_keycode ~= 0 then
		if self.location ~= 0 and self.location ~= key.location then
			return false
		end
		return self.physical_keycode == key.physical_keycode and same
	end
	return false
end

function InputEventKey.create_reference(code: number, physical: boolean?)
	local e = Class.instantiate(InputEventKey)
	local c = band(code, Keys.CODE_MASK)
	if physical then
		e.physical_keycode = c
	else
		e.keycode = c
	end
	if c < 0xD800 or (c > 0xDFFF and c <= 0x10FFFF) then
		e.unicode = c
	end
	e.shift_pressed = band(code, Keys.MASK_SHIFT) ~= 0
	e.alt_pressed = band(code, Keys.MASK_ALT) ~= 0
	if band(code, Keys.MASK_CMD_OR_CTRL) ~= 0 then
		Variant.setp(e, "command_or_control_autoremap", true)
	else
		e.ctrl_pressed = band(code, Keys.MASK_CTRL) ~= 0
		e.meta_pressed = band(code, Keys.MASK_META) ~= 0
	end
	return e
end

-- InputEventMouse / MouseButton / MouseMotion ----------------------------------------------
local ZERO = vcreate(0, 0, 0)

local InputEventMouse = Class.native("InputEventMouse", InputEventWithModifiers)
Class.prop(InputEventMouse, "button_mask", 0)
Class.prop(InputEventMouse, "position", ZERO)
Class.prop(InputEventMouse, "global_position", ZERO)

local InputEventMouseButton = Class.native("InputEventMouseButton", InputEventMouse)
InputEventMouseButton._kind = "button"
Class.prop(InputEventMouseButton, "factor", 1)
Class.prop(InputEventMouseButton, "button_index", 0)
Class.prop(InputEventMouseButton, "canceled", false)
Class.prop(InputEventMouseButton, "pressed", false)
Class.prop(InputEventMouseButton, "double_click", false)

function InputEventMouseButton.is_action_type(_self): boolean
	return true
end

function InputEventMouseButton._match(self, mb, exact, _deadzone)
	if not Class.isInstance(mb, InputEventMouseButton) then
		return false
	end
	local match = self.button_index == mb.button_index
	local am = InputEventWithModifiers.get_modifiers_mask(self)
	local bm = InputEventWithModifiers.get_modifiers_mask(mb)
	if mb:is_pressed() then
		match = match and band(am, bm) == am
	end
	if exact then
		match = match and am == bm
	end
	if match then
		local p = mb:is_pressed()
		local s = p and 1 or 0
		return true, p, s, s
	end
	return false
end

function InputEventMouseButton.is_match(self, mb, exact: boolean?): boolean
	if exact == nil then
		exact = true
	end
	if not Class.isInstance(mb, InputEventMouseButton) then
		return false
	end
	return self.button_index == mb.button_index
		and (not exact or InputEventWithModifiers.get_modifiers_mask(self) == InputEventWithModifiers.get_modifiers_mask(mb))
end

function InputEventMouseButton.as_text(self): string
	local m = modsText(self)
	local s = m == "" and "" or (m .. "+")
	local idx = self.button_index
	local name = Keys.MOUSE_BUTTON_NAMES[idx]
	if name then
		s ..= name
	else
		s ..= "Button #" .. string.format("%d", idx)
	end
	if self.double_click then
		s ..= " (Double Click)"
	end
	return s
end

local InputEventMouseMotion = Class.native("InputEventMouseMotion", InputEventMouse)
InputEventMouseMotion._kind = "motion"
Class.prop(InputEventMouseMotion, "tilt", ZERO)
Class.prop(InputEventMouseMotion, "pressure", 0)
Class.prop(InputEventMouseMotion, "pen_inverted", false)
Class.prop(InputEventMouseMotion, "relative", ZERO)
Class.prop(InputEventMouseMotion, "screen_relative", ZERO)
Class.prop(InputEventMouseMotion, "velocity", ZERO)
Class.prop(InputEventMouseMotion, "screen_velocity", ZERO)

function InputEventMouseMotion.get_relative_screen_position(self)
	return self.screen_relative
end

function InputEventMouseMotion.as_text(self): string
	return "Mouse motion at position (" .. Variant.str(self.position) .. ") with velocity (" .. Variant.str(self.velocity) .. ")"
end

function InputEventMouseMotion.accumulate(self, m): boolean
	if not Class.isInstance(m, InputEventMouseMotion) then
		return false
	end
	if self.window_id ~= m.window_id or self:is_canceled() ~= m:is_canceled() or self:is_pressed() ~= m:is_pressed()
		or self.button_mask ~= m.button_mask or self.shift_pressed ~= m.shift_pressed or self.ctrl_pressed ~= m.ctrl_pressed
		or self.alt_pressed ~= m.alt_pressed or self.meta_pressed ~= m.meta_pressed then
		return false
	end
	self.position = m.position
	self.global_position = m.global_position
	self.velocity = m.velocity
	self.screen_velocity = m.screen_velocity
	self.relative += m.relative
	self.screen_relative += m.screen_relative
	return true
end

-- InputEventJoypadMotion / JoypadButton ------------------------------------------------------
local InputEventJoypadMotion = Class.native("InputEventJoypadMotion", InputEvent)
InputEventJoypadMotion._kind = "joyaxis"
Class.prop(InputEventJoypadMotion, "axis", 0)
Class.prop(InputEventJoypadMotion, "axis_value", 0, function(self, v) v = f32(v) self.axis_value = v self.pressed = abs(v) >= DEFAULT_TOGGLE_DEADZONE end)

function InputEventJoypadMotion.is_action_type(_self): boolean
	return true
end

-- Math::inverse_lerp in float precision
local function invLerp32(from: number, to: number, value: number): number
	return f32(f32(value - from) / f32(to - from))
end

function InputEventJoypadMotion._match(self, jm, exact, deadzone)
	if not Class.isInstance(jm, InputEventJoypadMotion) then
		return false
	end
	local match = self.axis == jm.axis
	if exact then
		match = match and (self.axis_value < 0) == (jm.axis_value < 0)
	end
	if not match then
		return false
	end
	local a = abs(jm.axis_value)
	local same = (self.axis_value < 0) == (jm.axis_value < 0) or jm.axis_value == 0
	local pressed = same and a >= deadzone
	local strength = 0
	if pressed then
		if deadzone == 1 then
			strength = 1
		else
			strength = math.clamp(invLerp32(deadzone, 1, a), 0, 1)
		end
	end
	return true, pressed, strength, same and a or 0
end

function InputEventJoypadMotion.is_match(self, jm, exact: boolean?): boolean
	if exact == nil then
		exact = true
	end
	if not Class.isInstance(jm, InputEventJoypadMotion) then
		return false
	end
	return self.axis == jm.axis and (not exact or (self.axis_value < 0) == (jm.axis_value < 0))
end

function InputEventJoypadMotion.as_text(self): string
	local desc = Keys.JOY_AXIS_NAMES[self.axis + 1] or "Unknown Joypad Axis"
	return string.format("Joypad Motion on Axis %d (%s) with Value %.2f", self.axis, desc, self.axis_value)
end

local InputEventJoypadButton = Class.native("InputEventJoypadButton", InputEvent)
InputEventJoypadButton._kind = "joybutton"
Class.prop(InputEventJoypadButton, "button_index", 0)
Class.prop(InputEventJoypadButton, "pressure", 0)
Class.prop(InputEventJoypadButton, "pressed", false)
InputEventJoypadButton._is_shortcut = true

function InputEventJoypadButton.is_action_type(_self): boolean
	return true
end

function InputEventJoypadButton._match(self, jb, _exact, _deadzone)
	if not Class.isInstance(jb, InputEventJoypadButton) then
		return false
	end
	if self.button_index ~= jb.button_index then
		return false
	end
	local p = jb:is_pressed()
	local s = p and 1 or 0
	return true, p, s, s
end

function InputEventJoypadButton.is_match(self, jb, _exact): boolean
	return Class.isInstance(jb, InputEventJoypadButton) and self.button_index == jb.button_index
end

function InputEventJoypadButton.as_text(self): string
	local i = self.button_index
	local text = string.format("Joypad Button %d", i)
	local desc = i >= 0 and Keys.JOY_BUTTON_NAMES[i + 1]
	if desc then
		text ..= " (" .. desc .. ")"
	end
	if self.pressure ~= 0 then
		text ..= ", Pressure: " .. Types.numstr(f32(self.pressure), true)
	end
	return text
end

-- InputEventAction ----------------------------------------------------------------------------
local InputEventAction = Class.native("InputEventAction", InputEvent)
InputEventAction._kind = "action"
Class.prop(InputEventAction, "action", "")
Class.prop(InputEventAction, "pressed", false)
Class.prop(InputEventAction, "strength", 1)
Class.prop(InputEventAction, "event_index", -1)

-- (no setter on "strength": the clamp of set_strength is applied where it is read)
local function actionStrength(self): number
	return f32(math.clamp(tonumber(self.strength) or 0, 0, 1))
end

function InputEventAction.set_strength(self, v)
	self.strength = f32(math.clamp(v, 0, 1))
end

function InputEventAction.get_strength(self): number
	return actionStrength(self)
end

function InputEventAction.is_action_type(_self): boolean
	return true
end

function InputEventAction._match(self, act, _exact, _deadzone)
	if not Class.isInstance(act, InputEventAction) then
		return false
	end
	if self.action ~= act.action then
		return false
	end
	local p = act:is_pressed()
	local s = p and 1 or 0
	return true, p, s, s
end

function InputEventAction.is_match(self, event, exact: boolean?): boolean
	if event == nil then
		return false
	end
	if exact == nil then
		exact = true
	end
	return event:is_action(self.action, exact)
end

function InputEventAction.as_text(self): string
	local a = InputMap._actions[tostring(self.action)]
	if a == nil then
		return ""
	end
	for _, e in a.events do
		return e:as_text()
	end
	return ""
end

-- Screen touch / drag (minimal: nothing feeds them on this platform yet) ---------------------
local InputEventScreenTouch = Class.native("InputEventScreenTouch", InputEventFromWindow)
InputEventScreenTouch._kind = "touch"
Class.prop(InputEventScreenTouch, "index", 0)
Class.prop(InputEventScreenTouch, "position", ZERO)
Class.prop(InputEventScreenTouch, "canceled", false)
Class.prop(InputEventScreenTouch, "pressed", false)
Class.prop(InputEventScreenTouch, "double_tap", false)

function InputEventScreenTouch.as_text(self): string
	local s = "Screen " .. (self.pressed and "touched" or "released") .. " at (" .. Variant.str(self.position) .. ")"
	return s
end

local InputEventScreenDrag = Class.native("InputEventScreenDrag", InputEventFromWindow)
InputEventScreenDrag._kind = "drag"
Class.prop(InputEventScreenDrag, "index", 0)
Class.prop(InputEventScreenDrag, "tilt", ZERO)
Class.prop(InputEventScreenDrag, "pressure", 0)
Class.prop(InputEventScreenDrag, "pen_inverted", false)
Class.prop(InputEventScreenDrag, "position", ZERO)
Class.prop(InputEventScreenDrag, "relative", ZERO)
Class.prop(InputEventScreenDrag, "screen_relative", ZERO)
Class.prop(InputEventScreenDrag, "velocity", ZERO)
Class.prop(InputEventScreenDrag, "screen_velocity", ZERO)

---------------------------------------------------------------------------------------------
-- InputMap (core/input/input_map.cpp)
---------------------------------------------------------------------------------------------
InputMap = Class.native("InputMap", Object)
InputMap._actions = {} -- name -> { deadzone, events = {event...} }
InputMap._order = {} -- action names in creation order
local actions = InputMap._actions
local order = InputMap._order

local warned = {}
local function warnMissing(action)
	local key = tostring(action)
	if not warned[key] then
		warned[key] = true
		Platform.warn("The InputMap action \"" .. key .. "\" doesn't exist.")
	end
end

local function getAction(action)
	local a = actions[action]
	if a == nil and type(action) ~= "string" and action ~= nil then
		a = actions[tostring(action)]
	end
	return a
end

-- _find_event -> index (1-based) or nil, pressed, strength, raw
local function findEvent(a, event, exact)
	local dev = event.device
	for i, e in a.events do
		local d = e.device
		if d == ALL_DEVICES or d == dev then
			local ok, p, s, r = e:_match(event, exact, a.deadzone)
			if ok then
				return i, p, s, r
			end
		end
	end
	return nil
end

-- event_get_action_status -> valid, pressed, strength, raw, index (0-based)
function InputMap._status(event, action, exact)
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return false, false, 0, 0, -1
	end
	if Class.isInstance(event, InputEventAction) then
		local pressed = event:is_pressed()
		local s = pressed and actionStrength(event) or 0
		local idx = event.event_index
		if idx < 0 then
			idx = #a.events
		end
		return tostring(event.action) == tostring(action), pressed, s, s, idx
	end
	local i, p, s, r = findEvent(a, event, exact)
	if i == nil then
		return false, false, 0, 0, -1
	end
	return true, p == true, s or 0, r or 0, i - 1
end

local function addAction(name: string, deadzone: number?)
	if actions[name] then
		Platform.warn("InputMap already has action \"" .. name .. "\".")
		return
	end
	actions[name] = { deadzone = f32(deadzone or DEFAULT_DEADZONE), events = {} }
	table.insert(order, name)
end

function InputMap.has_action(action): boolean
	return getAction(action) ~= nil
end

function InputMap.get_actions()
	return Array.from(table.clone(order))
end

function InputMap.add_action(action, deadzone: number?)
	addAction(tostring(action), deadzone)
end

function InputMap.erase_action(action)
	local name = tostring(action)
	if actions[name] == nil then
		warnMissing(name)
		return
	end
	actions[name] = nil
	table.remove(order, table.find(order, name))
end

function InputMap.action_get_deadzone(action): number
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return 0
	end
	return a.deadzone
end

function InputMap.action_set_deadzone(action, deadzone: number)
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return
	end
	a.deadzone = f32(deadzone)
end

function InputMap.action_add_event(action, event)
	if event == nil then
		return
	end
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return
	end
	if findEvent(a, event, true) then
		return
	end
	table.insert(a.events, event)
end

function InputMap.action_has_event(action, event): boolean
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return false
	end
	return event ~= nil and findEvent(a, event, true) ~= nil
end

local InputS -- forward (Input singleton)

function InputMap.action_erase_event(action, event)
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return
	end
	local i = event and findEvent(a, event, true)
	if i then
		table.remove(a.events, i)
		if InputS.is_action_pressed(action) then
			InputS.action_release(action)
		end
	end
end

function InputMap.action_erase_events(action)
	local a = getAction(action)
	if a == nil then
		warnMissing(action)
		return
	end
	table.clear(a.events)
end

function InputMap.action_get_events(action)
	local a = getAction(action)
	if a == nil then
		return Array.new()
	end
	return Array.from(table.clone(a.events))
end

function InputMap.event_is_action(event, action, exact: boolean?): boolean
	return (InputMap._status(event, action, exact == true))
end

function InputMap.get_action_description(action): string
	local a = getAction(action)
	if a == nil then
		return ""
	end
	local parts = {}
	for _, e in a.events do
		if Class.isInstance(e, InputEventKey) then
			table.insert(parts, e:as_text())
		end
	end
	return table.concat(parts, " or ")
end

-- builtin actions (InputMap::get_builtins with the non-macOS overrides applied)
local function builtinEvent(spec)
	local kind = spec[1]
	if kind == "K" then
		-- InputEventKey::create_reference
		local e = Class.instantiate(InputEventKey)
		local c = spec[2]
		e.keycode = c
		if c < 0xD800 or (c > 0xDFFF and c <= 0x10FFFF) then
			e.unicode = c
		end
		local m = spec[3]
		e.shift_pressed = band(m, 1) ~= 0
		e.alt_pressed = band(m, 2) ~= 0
		e.ctrl_pressed = band(m, 4) ~= 0
		e.meta_pressed = band(m, 8) ~= 0
		if band(m, 16) ~= 0 then
			Variant.setp(e, "command_or_control_autoremap", true)
		end
		return e
	elseif kind == "B" then
		local e = Class.instantiate(InputEventJoypadButton)
		e.button_index = spec[2]
		return e
	elseif kind == "M" then
		local e = Class.instantiate(InputEventJoypadMotion)
		e.axis = spec[2]
		Variant.setp(e, "axis_value", spec[3])
		return e
	end
	return nil
end

local function resetMap()
	table.clear(actions)
	table.clear(order)
end

local function loadMap(project)
	resetMap()
	local section = project and project.sections and project.sections.input or {}
	local projectNames = {}
	if type(project) == "table" and type(project.input_order) == "table" then
		for _, n in project.input_order do
			if section[n] ~= nil then
				table.insert(projectNames, n)
			end
		end
	else
		for n in section do
			table.insert(projectNames, n)
		end
		table.sort(projectNames)
	end
	local function addProject(name)
		local value = ResourceLoader.resolveValue(section[name])
		local deadzone = DEFAULT_DEADZONE
		local events
		if type(value) == "table" and getmetatable(value) == Dictionary then
			local dz = Dictionary.rawget(value, "deadzone")
			if type(dz) == "number" then
				deadzone = dz
			end
			events = Dictionary.rawget(value, "events")
		end
		addAction(name, deadzone)
		if events then
			for i = 0, (events.n or 0) - 1 do
				local e = events[i]
				if type(e) == "table" and Class.isInstance(e, InputEvent) then
					InputMap.action_add_event(name, e)
				end
			end
		end
	end
	-- Project settings list the builtin input/ui_* properties first (in builtin order); the
	-- project's own value replaces a builtin's.
	for _, b in Keys.BUILTIN_ACTIONS do
		local name = b[1]
		if section[name] ~= nil then
			addProject(name)
		else
			addAction(name, b[2])
			for _, spec in b[3] do
				local e = builtinEvent(spec)
				if e then
					InputMap.action_add_event(name, e)
				end
			end
		end
	end
	for _, name in projectNames do
		if actions[name] == nil then
			addProject(name)
		end
	end
end

local loadedProject = nil

function InputMap.load_from_project_settings()
	loadMap(loadedProject)
end

---------------------------------------------------------------------------------------------
-- Input singleton (core/input/input.cpp)
---------------------------------------------------------------------------------------------
InputS = Class.native("Input", Object)
local Input = InputS
Input.MOUSE_MODE_VISIBLE = 0
Input.MOUSE_MODE_HIDDEN = 1
Input.MOUSE_MODE_CAPTURED = 2
Input.MOUSE_MODE_CONFINED = 3
Input.MOUSE_MODE_CONFINED_HIDDEN = 4
Input.MOUSE_MODE_MAX = 5
Class.signal(Input, "joy_connection_changed")
-- Singletons are used directly, without Class.instantiate creating their signals.
Input.joy_connection_changed = Signal.new(Input, "joy_connection_changed")
Input._mouseMode = 0
Input.mouse_mode = 0
Input._screenMouse = ZERO
Input.use_accumulated_input = true
Input.emulate_mouse_from_touch = false
Input.emulate_touch_from_mouse = false

local state = nil

local function resetState()
	state = {
		actions = {}, -- name -> ActionState
		keys = {}, -- keycode -> true
		physKeys = {},
		labels = {},
		mouseButtons = {}, -- button index -> true
		joyButtons = {}, -- device -> { button -> true }
		joyAxis = {}, -- device -> { axis -> value }
		joypads = {}, -- device -> { name, connected }
		vibration = {}, -- device -> { weak, strong, duration }
		buffered = {},
		mousePos = ZERO,
		velocity = ZERO,
		screenVelocity = ZERO,
		track = { lastTick = 0, accum = ZERO, screenAccum = ZERO, t = 0 },
		disabled = false,
	}
end
resetState()

local function physFrames(): number
	-- Godot counts the running physics step already, and so does SceneTree._physics_step.
	return Engine.get_physics_frames()
end

local function procFrames(): number
	return Engine.get_process_frames()
end

local function newActionState()
	return {
		pressedPhys = NEVER,
		pressedProc = NEVER,
		releasedPhys = NEVER,
		releasedProc = NEVER,
		pressedId = 0,
		releasedId = 0,
		exact = true,
		apiPressed = false,
		apiStrength = 0,
		devices = {}, -- device -> { pressed = {}, strength = {}, raw = {} } (0-based event index)
		pressed = false,
		strength = 0,
		raw = 0,
	}
end

local function actionState(name: string)
	local s = state.actions[name]
	if s == nil then
		s = newActionState()
		state.actions[name] = s
	end
	return s
end

local function updateCache(name: string, s)
	local pressed, strength, raw = false, 0, 0
	local a = actions[name]
	local maxEvent = (a and #a.events or 0) + 1
	for _, d in s.devices do
		for i = 0, maxEvent - 1 do
			pressed = pressed or d.pressed[i] == true
			local st, rw = d.strength[i] or 0, d.raw[i] or 0
			if st > strength then
				strength = st
			end
			if rw > raw then
				raw = rw
			end
		end
	end
	if s.apiPressed then
		pressed = true
		if s.apiStrength > strength then
			strength = s.apiStrength
		end
		if s.apiStrength > raw then
			raw = s.apiStrength
		end
	end
	s.pressed, s.strength, s.raw = pressed, strength, raw
end

local function checkAction(action): string?
	if action == nil then
		warnMissing("")
		return nil
	end
	local name = tostring(action)
	if actions[name] == nil then
		warnMissing(name)
		return nil
	end
	return name
end

function Input.is_action_pressed(action, exact: boolean?): boolean
	local name = checkAction(action)
	if name == nil or state.disabled then
		return false
	end
	local s = state.actions[name]
	return s ~= nil and s.pressed and (not exact or s.exact)
end

function Input.is_action_just_pressed(action, exact: boolean?): boolean
	local name = checkAction(action)
	if name == nil or state.disabled then
		return false
	end
	local s = state.actions[name]
	if s == nil or (exact and not s.exact) then
		return false
	end
	if Engine.is_in_physics_frame() then
		return s.pressedPhys == physFrames()
	end
	return s.pressedProc == procFrames()
end

function Input.is_action_just_released(action, exact: boolean?): boolean
	local name = checkAction(action)
	if name == nil or state.disabled then
		return false
	end
	local s = state.actions[name]
	if s == nil or (exact and not s.exact) then
		return false
	end
	if Engine.is_in_physics_frame() then
		return s.releasedPhys == physFrames()
	end
	return s.releasedProc == procFrames()
end

function Input.is_action_just_pressed_by_event(action, event, exact: boolean?): boolean
	if event == nil or not Input.is_action_just_pressed(action, exact) then
		return false
	end
	return state.actions[tostring(action)].pressedId == event._id
end

function Input.is_action_just_released_by_event(action, event, exact: boolean?): boolean
	if event == nil or not Input.is_action_just_released(action, exact) then
		return false
	end
	return state.actions[tostring(action)].releasedId == event._id
end

function Input.get_action_strength(action, exact: boolean?): number
	local name = checkAction(action)
	if name == nil or state.disabled then
		return 0
	end
	local s = state.actions[name]
	if s == nil or (exact and not s.exact) then
		return 0
	end
	return s.strength
end

function Input.get_action_raw_strength(action, exact: boolean?): number
	local name = checkAction(action)
	if name == nil or state.disabled then
		return 0
	end
	local s = state.actions[name]
	if s == nil or (exact and not s.exact) then
		return 0
	end
	return s.raw
end

function Input.get_axis(negative, positive): number
	return f32(Input.get_action_strength(positive) - Input.get_action_strength(negative))
end

function Input.get_vector(negX, posX, negY, posY, deadzone: number?)
	local x = f32(Input.get_action_raw_strength(posX) - Input.get_action_raw_strength(negX))
	local y = f32(Input.get_action_raw_strength(posY) - Input.get_action_raw_strength(negY))
	deadzone = f32(deadzone or -1)
	if deadzone < 0 then
		local sum = f32(InputMap.action_get_deadzone(posX) + InputMap.action_get_deadzone(negX))
		sum = f32(sum + InputMap.action_get_deadzone(posY))
		sum = f32(sum + InputMap.action_get_deadzone(negY))
		deadzone = f32(0.25 * sum)
	end
	local length = f32(math.sqrt(f32(f32(x * x) + f32(y * y))))
	if length <= deadzone then
		return ZERO
	elseif length > 1 then
		return vcreate(f32(x / length), f32(y / length), 0)
	end
	local k = f32(invLerp32(deadzone, 1, length) / length)
	return vcreate(f32(x * k), f32(y * k), 0)
end

function Input.action_press(action, strength: number?)
	local name = checkAction(action)
	if name == nil then
		return
	end
	local s = actionState(name)
	if not s.pressed then
		s.pressedId = 0
		s.pressedPhys = physFrames() + 1
		s.pressedProc = procFrames()
	end
	s.exact = true
	s.apiPressed = true
	s.apiStrength = f32(math.clamp(strength or 1, 0, 1))
	updateCache(name, s)
end

function Input.action_release(action)
	local name = checkAction(action)
	if name == nil then
		return
	end
	local s = actionState(name)
	s.pressed, s.strength, s.raw = false, 0, 0
	s.releasedId = 0
	s.releasedPhys = physFrames() + 1
	s.releasedProc = procFrames()
	table.clear(s.devices)
	s.exact = true
	s.apiPressed = false
	s.apiStrength = 0
end

function Input.is_anything_pressed(): boolean
	if state.disabled then
		return false
	end
	if next(state.keys) or next(state.mouseButtons) then
		return true
	end
	for _, b in state.joyButtons do
		if next(b) then
			return true
		end
	end
	for _, s in state.actions do
		if s.pressed then
			return true
		end
	end
	return false
end

function Input.is_anything_pressed_except_mouse(): boolean
	if state.disabled then
		return false
	end
	if next(state.keys) then
		return true
	end
	for _, b in state.joyButtons do
		if next(b) then
			return true
		end
	end
	for _, s in state.actions do
		if s.pressed then
			return true
		end
	end
	return false
end

function Input.is_key_pressed(code: number): boolean
	return not state.disabled and state.keys[code] == true
end

function Input.is_physical_key_pressed(code: number): boolean
	return not state.disabled and state.physKeys[code] == true
end

function Input.is_key_label_pressed(code: number): boolean
	return not state.disabled and state.labels[code] == true
end

function Input.is_mouse_button_pressed(button: number): boolean
	return not state.disabled and state.mouseButtons[button] == true
end

local function maskOf(buttons): number
	local m = 0
	for b in buttons do
		if b >= 1 and b <= 32 then
			m = bor(m, lshift(1, b - 1))
		end
	end
	return m
end

function Input.get_mouse_button_mask(): number
	return maskOf(state.mouseButtons)
end

function Input.is_joy_button_pressed(device: number, button: number): boolean
	local b = state.joyButtons[device]
	return not state.disabled and b ~= nil and b[button] == true
end

local function setJoyAxis(device: number, axis: number, value: number)
	local t = state.joyAxis[device]
	if t == nil then
		t = {}
		state.joyAxis[device] = t
	end
	t[axis] = f32(value)
end

function Input.get_joy_axis(device: number, axis: number): number
	if state.disabled then
		return 0
	end
	local t = state.joyAxis[device]
	return t and t[axis] or 0
end

function Input.get_connected_joypads()
	local list = {}
	for d, j in state.joypads do
		if j.connected then
			table.insert(list, d)
		end
	end
	table.sort(list)
	return Array.from(list)
end

function Input.get_joy_name(device: number): string
	local j = state.joypads[device]
	return j and j.name or ""
end

function Input.get_joy_guid(device: number): string
	local j = state.joypads[device]
	return j and j.guid or ""
end

function Input.get_joy_info(_device: number)
	return Dictionary.new()
end

function Input.is_joy_known(device: number): boolean
	local j = state.joypads[device]
	return j ~= nil and j.connected
end

function Input.should_ignore_device(_vendor, _product): boolean
	return false
end

function Input.start_joy_vibration(device: number, weak: number, strong: number, duration: number?)
	if weak < 0 or weak > 1 or strong < 0 or strong > 1 then
		return
	end
	state.vibration[device] = { weak = f32(weak), strong = f32(strong), duration = f32(duration or 0), remaining = duration or 0 }
	local p = Platform.input
	if p and p.vibrate then
		p.vibrate(device, weak, strong, duration or 0)
	end
end

function Input.stop_joy_vibration(device: number)
	state.vibration[device] = nil
	local p = Platform.input
	if p and p.stopVibration then
		p.stopVibration(device)
	end
end

function Input.get_joy_vibration_strength(device: number)
	local v = state.vibration[device]
	return v and vcreate(v.weak, v.strong, 0) or ZERO
end

function Input.get_joy_vibration_duration(device: number): number
	local v = state.vibration[device]
	return v and v.duration or 0
end

function Input.vibrate_handheld(_ms, _amplitude) end

function Input.get_gravity()
	return vcreate(0, 0, 0)
end

function Input.get_accelerometer()
	return vcreate(0, 0, 0)
end

function Input.get_magnetometer()
	return vcreate(0, 0, 0)
end

function Input.get_gyroscope()
	return vcreate(0, 0, 0)
end

function Input.get_last_mouse_velocity()
	return state.velocity
end

function Input.get_last_mouse_screen_velocity()
	return state.screenVelocity
end

-- the setter may be called as Input.set_mouse_mode(m) or (via setp) setter(Input, m)
local function setMouseMode(a, b)
	local mode = b
	if mode == nil then
		mode = a
	end
	if type(mode) ~= "number" or mode < 0 or mode >= 5 then
		return
	end
	Input._mouseMode = mode
	Input.mouse_mode = mode
	local p = Platform.input
	if p and p.setMouseMode then
		p.setMouseMode(mode)
	end
end

local function getMouseMode(_self): number
	return Input._mouseMode
end

Input.__setters.mouse_mode = setMouseMode
Input.set_mouse_mode = setMouseMode
Input.get_mouse_mode = getMouseMode

function Input.warp_mouse(pos)
	state.mousePos = pos
	Input._screenMouse = pos
	local p = Platform.input
	if p and p.warpMouse then
		p.warpMouse(pos.x, pos.y)
	end
end

function Input.set_custom_mouse_cursor(_image, _shape, _hotspot) end

function Input.set_default_cursor_shape(_shape) end

function Input.get_current_cursor_shape(): number
	return 0
end

function Input.set_use_accumulated_input(v: boolean)
	Input.use_accumulated_input = v == true
end

function Input.is_using_accumulated_input(): boolean
	return Input.use_accumulated_input
end

function Input.set_emulate_touch_from_mouse(v)
	Input.emulate_touch_from_mouse = v == true
end

function Input.is_emulating_touch_from_mouse(): boolean
	return Input.emulate_touch_from_mouse
end

function Input.set_emulate_mouse_from_touch(v)
	Input.emulate_mouse_from_touch = v == true
end

function Input.is_emulating_mouse_from_touch(): boolean
	return Input.emulate_mouse_from_touch
end

function Input.set_disable_input(v)
	state.disabled = v == true
end

function Input.is_input_disabled(): boolean
	return state.disabled
end

function Input.add_joy_mapping(_mapping, _update) end

function Input.remove_joy_mapping(_guid) end

function Input.set_accelerometer(_v) end

function Input.set_gravity(_v) end

function Input.set_gyroscope(_v) end

function Input.set_magnetometer(_v) end

local theTree = nil
local theRoot = nil

local function trackVelocity(rel)
	local tr = state.track
	local tick = Platform.clock()
	local dt = tick - tr.lastTick
	tr.lastTick = tick
	if dt > 3 then
		state.velocity = ZERO
		state.screenVelocity = ZERO
		tr.accum = rel
		tr.screenAccum = rel
		tr.t = 0
		return
	end
	tr.accum += rel
	tr.screenAccum += rel
	tr.t += dt
	if tr.t < 0.1 then
		return
	end
	state.velocity = tr.accum / tr.t
	state.screenVelocity = tr.screenAccum / tr.t
	tr.accum = ZERO
	tr.screenAccum = ZERO
	tr.t = 0
end

local function setMousePos(pos)
	state.mousePos = pos
	Input._screenMouse = pos
	if theRoot then
		theRoot._mouse = pos
	end
end

local function isJoyEvent(event)
	return Class.isInstance(event, InputEventJoypadButton) or Class.isInstance(event, InputEventJoypadMotion)
end

-- Input::_parse_input_event_impl
local function parseImpl(event)
	local isKey = Class.isInstance(event, InputEventKey)
	if isKey and not event.echo then
		local p = event:is_pressed()
		if event.keycode ~= 0 then
			state.keys[event.keycode] = p or nil
		end
		if event.physical_keycode ~= 0 then
			state.physKeys[event.physical_keycode] = p or nil
		end
		if event.key_label ~= 0 then
			state.labels[event.key_label] = p or nil
		end
	end
	if Class.isInstance(event, InputEventMouseButton) then
		state.mouseButtons[event.button_index] = event:is_pressed() or nil
		if event.global_position ~= state.mousePos then
			setMousePos(event.global_position)
		end
	elseif Class.isInstance(event, InputEventMouseMotion) then
		if event.global_position ~= state.mousePos then
			setMousePos(event.global_position)
		end
		trackVelocity(event.relative)
	elseif Class.isInstance(event, InputEventJoypadButton) then
		local d = event.device
		local b = state.joyButtons[d]
		if b == nil then
			b = {}
			state.joyButtons[d] = b
		end
		b[event.button_index] = event:is_pressed() or nil
	elseif Class.isInstance(event, InputEventJoypadMotion) then
		setJoyAxis(event.device, event.axis, event.axis_value)
	end

	for _, name in order do
		local valid, _, strength, raw, index = InputMap._status(event, name, false)
		if valid and index >= 0 then
			if index >= MAX_EVENT then
				Platform.warn("Input singleton does not support more than 32 events assigned to an action.")
				break
			end
			-- Keyboard and mouse also report device zero. Disconnecting the
			-- first controller must leave their held actions alone.
			local dev = if isJoyEvent(event) then event.device else "desktop"
			local isPressed = event:is_action_pressed(name, true)
			local s = actionState(name)
			local d = s.devices[dev]
			if d == nil then
				d = { pressed = {}, strength = {}, raw = {} }
				s.devices[dev] = d
			end
			d.pressed[index] = isPressed
			d.strength[index] = strength
			d.raw[index] = raw
			if not isPressed then
				s.apiPressed = false
				s.apiStrength = 0
			end
			s.exact = (InputMap._status(event, name, true))
			local was = s.pressed
			updateCache(name, s)
			if s.pressed and not was then
				s.pressedId = event._id
				s.pressedPhys = physFrames() + 1
				s.pressedProc = procFrames()
			end
			if not s.pressed and was then
				s.releasedId = event._id
				s.releasedPhys = physFrames() + 1
				s.releasedProc = procFrames()
			end
		end
	end

	if theTree then
		theTree:_dispatch_input(event)
	end
end

function Input.parse_input_event(event)
	if event == nil then
		return
	end
	local buf = state.buffered
	local n = #buf
	if Input.use_accumulated_input and n > 0 and buf[n]:accumulate(event) then
		return
	end
	buf[n + 1] = event
end

function Input.flush_buffered_events()
	local buf = state.buffered
	while #buf > 0 do
		local e = table.remove(buf, 1)
		parseImpl(e)
	end
end

function Input.release_pressed_events()
	Input.flush_buffered_events()
	table.clear(state.keys)
	table.clear(state.physKeys)
	table.clear(state.labels)
	table.clear(state.mouseButtons)
	table.clear(state.joyButtons)
	table.clear(state.joyAxis)
	for device in state.vibration do
		Input.stop_joy_vibration(device)
	end
	for name, s in state.actions do
		if s.pressed or s.raw ~= 0 then Input.action_release(name) end
	end
end

-- Input::joy_connection_changed
local function joyConnectionChanged(device: number, connected: boolean, name: string?, guid: string?)
	if not connected then
		-- Input can arrive and the controller disconnect before the next frame.
		for i = #state.buffered, 1, -1 do
			local e = state.buffered[i]
			if e.device == device and isJoyEvent(e) then table.remove(state.buffered, i) end
		end
		if state.vibration[device] then Input.stop_joy_vibration(device) end
		for aname, s in state.actions do
			if s.devices[device] then
				s.devices[device] = nil
				updateCache(aname, s)
			end
		end
		state.joyButtons[device] = nil
		state.joyAxis[device] = nil
	end
	state.joypads[device] = { name = connected and (name or "") or "", guid = connected and (guid or "") or "", connected = connected }
	Signal.defer(function()
		Object._emit(Input, "joy_connection_changed", device, connected)
	end)
end

---------------------------------------------------------------------------------------------
-- platform feed
---------------------------------------------------------------------------------------------
-- The name of the key that a key counts as (Hooks.keys): its own while the player types.
function ModuleInput.key_stands_for(name: string): string
	local other = Hooks.keys[name]
	local tree = Engine._tree
	if other == nil or tree == nil then
		return other or name
	end
	local at = tree.root:gui_get_focus_owner()
	if at ~= nil and (at:is_class("TextEdit") or at:is_class("LineEdit") and at:is_editing()) then
		return name
	end
	return other
end

function ModuleInput.feed_key(keycode: number, physical: number?, pressed: boolean, echo: boolean?, unicode: number?, shift: boolean?, ctrl: boolean?, alt: boolean?, meta: boolean?)
	local e = Class.instantiate(InputEventKey)
	e.keycode = keycode or 0
	e.physical_keycode = physical or keycode or 0
	e.key_label = keycode or 0
	e.unicode = unicode or 0
	e.pressed = pressed == true
	e.echo = echo == true
	e.shift_pressed = shift == true
	e.ctrl_pressed = ctrl == true
	e.alt_pressed = alt == true
	e.meta_pressed = meta == true
	Input.parse_input_event(e)
	return e
end

local function pendingMask(): number
	-- button mask as it will be once the buffered button events are applied
	local buttons = table.clone(state.mouseButtons)
	for _, e in state.buffered do
		if Class.isInstance(e, InputEventMouseButton) then
			buttons[e.button_index] = e.pressed or nil
		end
	end
	return maskOf(buttons), buttons
end

function ModuleInput.feed_mouse_button(button: number, pressed: boolean, x: number, y: number, doubleClick: boolean?)
	local e = Class.instantiate(InputEventMouseButton)
	local pos = vcreate(x, y, 0)
	e.button_index = button
	e.pressed = pressed == true
	e.double_click = doubleClick == true
	e.position = pos
	e.global_position = pos
	local _, buttons = pendingMask()
	buttons[button] = pressed or nil
	e.button_mask = maskOf(buttons)
	Input.parse_input_event(e)
	return e
end

function ModuleInput.feed_mouse_motion(x: number, y: number, relX: number, relY: number)
	local e = Class.instantiate(InputEventMouseMotion)
	local pos = vcreate(x, y, 0)
	e.position = pos
	e.global_position = pos
	e.relative = vcreate(relX or 0, relY or 0, 0)
	e.screen_relative = e.relative
	e.velocity = state.velocity
	e.screen_velocity = state.screenVelocity
	e.button_mask = (pendingMask())
	Input.parse_input_event(e)
	return e
end

function ModuleInput.feed_joy_button(device: number, button: number, pressed: boolean)
	local e = Class.instantiate(InputEventJoypadButton)
	e.device = device
	e.button_index = button
	e.pressed = pressed == true
	e.pressure = pressed and 1 or 0
	Input.parse_input_event(e)
	return e
end

function ModuleInput.feed_joy_axis(device: number, axis: number, value: number)
	local e = Class.instantiate(InputEventJoypadMotion)
	e.device = device
	e.axis = axis
	Variant.setp(e, "axis_value", value)
	Input.parse_input_event(e)
	return e
end

function ModuleInput.feed_joy_connection(device: number, connected: boolean, name: string?)
	joyConnectionChanged(device, connected == true, name)
end

---------------------------------------------------------------------------------------------
-- OS key name helpers (core/os/keyboard.cpp)
---------------------------------------------------------------------------------------------
OS.get_keycode_string = function(code: number): string
	return Keys.keycodeGetString(code or 0)
end

OS.find_keycode_from_string = function(s: string): number
	return Keys.findKeycode(tostring(s))
end

---------------------------------------------------------------------------------------------
-- module hooks
---------------------------------------------------------------------------------------------
function ModuleInput.setup(project)
	loadedProject = project
	resetState()
	loadMap(project)
	rawset(G, "Input", Input)
	rawset(G, "InputMap", InputMap)
end

function ModuleInput.attach(tree, root)
	theTree = tree
	theRoot = root
	rawset(G, "Input", Input)
	rawset(G, "InputMap", InputMap)
end

function ModuleInput.beginFrame(_tree, dt)
	for device, motor in state.vibration do
		if motor.remaining > 0 then
			motor.remaining -= dt
			if motor.remaining <= 0 then Input.stop_joy_vibration(device) end
		end
	end
	Input.flush_buffered_events()
end

-- test helper: forget all input state (keeps the InputMap)
function ModuleInput._reset()
	resetState()
end

ModuleInput.Input = Input
ModuleInput.InputMap = InputMap
ModuleInput.InputEvent = InputEvent
ModuleInput.InputEventKey = InputEventKey
ModuleInput.InputEventMouseButton = InputEventMouseButton
ModuleInput.InputEventMouseMotion = InputEventMouseMotion
ModuleInput.InputEventJoypadButton = InputEventJoypadButton
ModuleInput.InputEventJoypadMotion = InputEventJoypadMotion
ModuleInput.InputEventAction = InputEventAction
ModuleInput.InputEventWithModifiers = InputEventWithModifiers
ModuleInput.InputEventScreenTouch = InputEventScreenTouch
ModuleInput.InputEventScreenDrag = InputEventScreenDrag
ModuleInput.loadMap = loadMap

return ModuleInput
