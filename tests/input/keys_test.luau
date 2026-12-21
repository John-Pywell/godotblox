--!nonstrict
-- Key names, find_keycode, InputEvent.as_text / *_with_modifiers against Godot 4.5.1.
-- Reference: tests/input/ref/keys_ref.json, recorded by tests/make_refs.py (project/keys.gd).
-- Run from the toolkit root:  tools/bin/lune run tests/input/keys_test.luau

local T = require("../core/testkit")
local R = require("../files/refdec")
local common = require("./common")
local InputMod = common.boot()
local Class = require("../../src/engine/core/Class")
local Variant = require("../../src/engine/core/Variant")
local Singletons = require("../../src/engine/scene/Singletons")
local OS = Singletons.OS

local ref = R.load("tests/input/ref/keys_ref.json")
InputMod.setup(common.project())

T.section("OS.get_keycode_string")
for _, e in ref.names do
	T.eq(OS.get_keycode_string(e[1]), R.h(e[2]), "code " .. e[1])
end
T.section("modifier masks")
for _, e in ref.mods do
	T.eq(OS.get_keycode_string(e[1]), R.h(e[2]), "code " .. e[1])
end
T.section("OS.find_keycode_from_string")
for _, e in ref.finds do
	T.eq(OS.find_keycode_from_string(R.h(e[1])), e[2], "find '" .. R.h(e[1]) .. "'")
end

-- build an event from a dump_map.gd record
local function build(d)
	local e = Class.instantiate(Class.byName[d.class])
	e.device = d.device or 0
	if d.mods then
		e.shift_pressed = d.mods[1]
		e.alt_pressed = d.mods[2]
		Variant.setp(e, "ctrl_pressed", d.mods[3])
		Variant.setp(e, "meta_pressed", d.mods[4])
		if d.mods[5] then
			Variant.setp(e, "command_or_control_autoremap", true)
		end
	end
	if d.class == "InputEventKey" then
		e.keycode = d.keycode
		e.physical_keycode = d.physical_keycode
		e.key_label = d.key_label
		e.unicode = d.unicode
		e.location = d.location
	elseif d.class == "InputEventMouseButton" then
		e.button_index = d.button_index
		e.double_click = d.double_click
		e.factor = R.f(d.factor)
	elseif d.class == "InputEventJoypadButton" then
		e.button_index = d.button_index
		e.pressure = R.f(d.pressure)
	elseif d.class == "InputEventJoypadMotion" then
		e.axis = d.axis
		Variant.setp(e, "axis_value", R.f(d.axis_value))
	elseif d.class == "InputEventMouseMotion" then
		e.position = vector.create(10, 20.5, 0)
		e.velocity = vector.create(1, -2, 0)
	end
	return e
end


T.section("as_text")
for i, d in ref.texts do
	local e = build(d)
	T.eq(e:as_text(), R.h(d.text), string.format("#%d %s", i, d.class))
	if d.class == "InputEventKey" then
		T.eq(e:get_keycode_with_modifiers(), d.kwm, "#" .. i .. " kwm")
		T.eq(e:get_physical_keycode_with_modifiers(), d.pkwm, "#" .. i .. " pkwm")
		T.eq(OS.get_keycode_string(e:get_physical_keycode_with_modifiers()), R.h(d.kstr), "#" .. i .. " kstr")
	end
end

T.section("InputEventAction.as_text")
for _, a in ref.actions_as_text do
	local e = Class.instantiate(InputMod.InputEventAction)
	e.action = R.h(a[1])
	T.eq(e:as_text(), R.h(a[2]), R.h(a[1]))
end

T.finish("keys_test")
