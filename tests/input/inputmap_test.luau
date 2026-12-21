--!nonstrict
-- InputMap contents against Godot 4.5.1: builtin actions only (project without [input]) and the
-- fixture project's project.godot. Reference: tests/input/ref/inputmap_builtins_ref.json and
-- inputmap_project_ref.json, recorded by tests/make_refs.py (project/dump_map.gd).
-- Run from the toolkit root:  tools/bin/lune run tests/input/inputmap_test.luau

local T = require("../core/testkit")
local R = require("../files/refdec")
local common = require("./common")
local InputMod = common.boot()
local Class = require("../../src/engine/core/Class")
local Singletons = require("../../src/engine/scene/Singletons")
local OS = Singletons.OS
local InputMap = InputMod.InputMap

local function fbits(x: number): string
	local b = buffer.create(8)
	buffer.writef64(b, 0, x)
	return (string.gsub(buffer.tostring(b), ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

local function checkEvent(e, d, label)
	T.eq(e:get_class(), d.class, label .. " class")
	T.eq(e.device, d.device, label .. " device")
	T.eq(e:as_text(), R.h(d.text), label .. " text")
	if d.mods then
		T.eq({ e.shift_pressed, e.alt_pressed, e.ctrl_pressed, e.meta_pressed, e.command_or_control_autoremap }, d.mods, label .. " mods")
	end
	if d.class == "InputEventKey" then
		T.eq({ e.keycode, e.physical_keycode, e.key_label, e.unicode, e.location }, { d.keycode, d.physical_keycode, d.key_label, d.unicode, d.location }, label .. " codes")
		T.eq(e:get_keycode_with_modifiers(), d.kwm, label .. " kwm")
		T.eq(e:get_physical_keycode_with_modifiers(), d.pkwm, label .. " pkwm")
		T.eq(OS.get_keycode_string(e:get_physical_keycode_with_modifiers()), R.h(d.kstr), label .. " kstr")
	elseif d.class == "InputEventMouseButton" then
		T.eq(e.button_index, d.button_index, label .. " button")
		T.eq(e.double_click, d.double_click, label .. " double")
		T.eq(fbits(e.factor), d.factor, label .. " factor")
	elseif d.class == "InputEventJoypadButton" then
		T.eq(e.button_index, d.button_index, label .. " button")
		T.eq(fbits(e.pressure), d.pressure, label .. " pressure")
	elseif d.class == "InputEventJoypadMotion" then
		T.eq(e.axis, d.axis, label .. " axis")
		T.eq(fbits(e.axis_value), d.axis_value, label .. " value")
	end
end

local function checkMap(ref, ordered: boolean)
	local names = InputMap.get_actions()
	local got = {}
	for i = 0, names.n - 1 do
		got[i + 1] = names[i]
	end
	local want = {}
	for i, a in ref.actions do
		want[i] = R.h(a.name)
	end
	if ordered then
		T.eq(got, want, "action order")
	else
		local sg, sw = table.clone(got), table.clone(want)
		table.sort(sg)
		table.sort(sw)
		T.eq(sg, sw, "action set")
	end
	for _, a in ref.actions do
		local name = R.h(a.name)
		T.ok(InputMap.has_action(name), name .. " exists")
		if InputMap.has_action(name) then
			T.eq(fbits(InputMap.action_get_deadzone(name)), a.deadzone, name .. " deadzone")
			local evs = InputMap.action_get_events(name)
			T.eq(evs.n, #a.events, name .. " event count")
			for i, d in a.events do
				if evs[i - 1] then
					checkEvent(evs[i - 1], d, name .. "[" .. (i - 1) .. "]")
				end
			end
		end
	end
	return got, want
end

T.section("builtins")
InputMod.setup(nil)
checkMap(R.load("tests/input/ref/inputmap_builtins_ref.json"), true)

T.section("fixture project")
local project = common.project()
InputMod.setup(project)
local got, want = checkMap(R.load("tests/input/ref/inputmap_project_ref.json"), project.input_order ~= nil)
-- builtin part keeps Godot's order even without the converter's input_order list
local nb = 0
for i, n in want do
	if string.sub(n, 1, 3) == "ui_" then
		nb = i
	end
end
T.eq({ table.unpack(got, 1, nb) }, { table.unpack(want, 1, nb) }, "builtin action order")
if project.input_order == nil then
	print("note: project.input_order not provided by the converter; project actions are sorted by name")
end

T.section("api")
InputMap.add_action("test_a")
T.ok(InputMap.has_action("test_a"))
T.eq(InputMap.action_get_deadzone("test_a"), 0.20000000298023224)
local k = Class.byName.InputEventKey.new()
k.keycode = 65
InputMap.action_add_event("test_a", k)
local k2 = Class.byName.InputEventKey.new()
k2.keycode = 65
InputMap.action_add_event("test_a", k2) -- duplicate: ignored
T.eq(InputMap.action_get_events("test_a").n, 1)
T.ok(InputMap.action_has_event("test_a", k2))
T.ok(InputMap.event_is_action(k2, "test_a"))
k2.shift_pressed = true
T.ok(InputMap.event_is_action(k2, "test_a"), "extra modifier matches when not exact")
T.no(InputMap.event_is_action(k2, "test_a", true), "exact")
InputMap.action_set_deadzone("test_a", 0.3)
T.eq(InputMap.action_get_deadzone("test_a"), 0.30000001192092896)
InputMap.action_erase_event("test_a", k)
T.eq(InputMap.action_get_events("test_a").n, 0)
InputMap.erase_action("test_a")
T.no(InputMap.has_action("test_a"))

T.finish("inputmap_test")
