--!nonstrict
-- Frame-by-frame Input semantics against Godot 4.5.1: replays tests/input/project/driver.gd
-- (the fixture's input map, 60 fps, one physics step per frame) and compares every log record
-- with tests/input/ref/sequence_ref.json, recorded by tests/make_refs.py.
-- Run from the toolkit root:  tools/bin/lune run tests/input/sequence_test.luau [-v]

local process = require("@lune/process")
local T = require("../core/testkit")
local R = require("../files/refdec")
local common = require("./common")
local InputMod = common.boot()
local Class = require("../../src/engine/core/Class")
local Variant = require("../../src/engine/core/Variant")
local Singletons = require("../../src/engine/scene/Singletons")
local Classes = require("../../src/engine/scene/Classes")

local verbose = table.find(process.args, "-v") ~= nil
local Input = InputMod.Input
local C = Class.byName

InputMod.setup(common.project())

local function fbits(x: number): string
	local b = buffer.create(8)
	buffer.writef64(b, 0, x)
	return (string.gsub(buffer.tostring(b), ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

local KEY_A, KEY_D, KEY_E, KEY_SPACE = 65, 68, 69, 32
local JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y, JOY_AXIS_TRIGGER_RIGHT = 0, 1, 5
local JOY_BUTTON_X, MOUSE_BUTTON_LEFT = 2, 1

local WATCH = { "attack", "roll", "move_left", "move_right", "ui_accept", "power2", "map_zoom_in", "map_zoom_out", "ui_left" }
local log = {}
local procIndex, physIndex = 0, 0
local done = false

local function key(pk, pressed, shift, echo)
	local e = C.InputEventKey.new()
	e.physical_keycode = pk
	e.keycode = pk
	e.pressed = pressed
	e.shift_pressed = shift == true
	e.echo = echo == true
	return e
end

local function jb(b, pressed)
	local e = C.InputEventJoypadButton.new()
	e.button_index = b
	e.pressed = pressed
	return e
end

local function jm(a, v)
	local e = C.InputEventJoypadMotion.new()
	e.axis = a
	Variant.setp(e, "axis_value", v)
	return e
end

local function mb(b, pressed)
	local e = C.InputEventMouseButton.new()
	e.button_index = b
	e.pressed = pressed
	return e
end

local function act(name, pressed, strength)
	local e = C.InputEventAction.new()
	e.action = name
	e.pressed = pressed
	e:set_strength(strength or 1)
	return e
end

local function snap(kind)
	local s = {}
	for i, a in WATCH do
		s[i] = { Input.is_action_pressed(a), Input.is_action_just_pressed(a), Input.is_action_just_released(a),
			fbits(Input.get_action_strength(a)), fbits(Input.get_action_raw_strength(a)), Input.is_action_pressed(a, true), Input.is_action_just_pressed(a, true) }
	end
	local v = Input.get_vector("move_left", "move_right", "move_up", "move_down")
	local v2 = Input.get_vector("map_zoom_in", "map_zoom_out", "ui_left", "power2", 0.3)
	table.insert(log, { k = kind, pi = procIndex, ph = physIndex, s = s,
		vec = { fbits(v.x), fbits(v.y), fbits(v2.x), fbits(v2.y) },
		axis = fbits(Input.get_axis("move_left", "move_right")),
		joy = { fbits(Input.get_joy_axis(0, 0)), fbits(Input.get_joy_axis(0, 1)), fbits(Input.get_joy_axis(0, 5)), Input.is_joy_button_pressed(0, 2) },
		keys = { Input.is_key_pressed(KEY_E), Input.is_physical_key_pressed(KEY_E), Input.is_key_pressed(KEY_SPACE), Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT), Input.is_anything_pressed() } })
end

local function inject(i)
	local p = Input.parse_input_event
	if i == 2 then p(key(KEY_A, true))
	elseif i == 4 then p(key(KEY_A, false))
	elseif i == 6 then Input.action_press("attack") snap("proc_after")
	elseif i == 8 then Input.action_release("attack") snap("proc_after")
	elseif i == 9 then p(jm(JOY_AXIS_LEFT_Y, -0.3)) p(jm(JOY_AXIS_LEFT_Y, -0.75))
	elseif i == 10 then p(jm(JOY_AXIS_LEFT_Y, 0.9))
	elseif i == 11 then p(jm(JOY_AXIS_LEFT_Y, 0.0))
	elseif i == 12 then p(jb(JOY_BUTTON_X, true)) p(mb(MOUSE_BUTTON_LEFT, true))
	elseif i == 14 then p(jb(JOY_BUTTON_X, false))
	elseif i == 15 then p(mb(MOUSE_BUTTON_LEFT, false))
	elseif i == 16 then p(act("attack", true))
	elseif i == 18 then p(act("attack", false))
	elseif i == 19 then p(key(KEY_A, true, true))
	elseif i == 20 then p(key(KEY_A, true, true, true))
	elseif i == 21 then p(key(KEY_A, false))
	elseif i == 22 then p(key(KEY_SPACE, true)) p(key(KEY_SPACE, false))
	elseif i == 23 then p(jm(JOY_AXIS_TRIGGER_RIGHT, 0.7))
	elseif i == 24 then p(jm(JOY_AXIS_TRIGGER_RIGHT, 0.2))
	elseif i == 25 then Input.action_press("move_right", 0.5)
	elseif i == 26 then p(key(KEY_D, true))
	elseif i == 27 then p(key(KEY_D, false))
	elseif i == 28 then Input.action_release("move_right")
	elseif i == 29 then p(jm(JOY_AXIS_LEFT_X, -0.6)) p(jm(JOY_AXIS_LEFT_Y, 0.4))
	elseif i == 31 then p(act("move_left", true, 0.25))
	elseif i == 33 then p(act("move_left", false))
	elseif i == 34 then p(jm(JOY_AXIS_LEFT_X, 0.0)) p(jm(JOY_AXIS_LEFT_Y, 0.0))
	elseif i == 35 then p(key(KEY_E, true))
	elseif i == 36 then p(key(KEY_E, false))
	elseif i == 38 then done = true
	end
end

local Driver = Class.define("SeqDriver", C.Node)

function Driver._input(_self, event)
	table.insert(log, { k = "input", pi = procIndex, class = event:get_class(), text = event:as_text(),
		ap = { event:is_action_pressed("attack"), event:is_action_pressed("roll", true), event:is_action_released("attack"), event:is_action("power2"), event:is_action_pressed("power2"),
			fbits(event:get_action_strength("power2")), event:is_action_pressed("move_left"), event:is_action_pressed("move_left", true), event:is_action_pressed("move_left", false, true), event:is_echo(), event:is_pressed() },
		jp = { Input.is_action_just_pressed("attack"), Input.is_action_pressed("attack"), Input.is_action_just_pressed("move_left") } })
end

function Driver._physics_process(_self, _delta)
	snap("phys")
	if physIndex == 30 then
		Input.action_press("roll")
		snap("phys_after")
	end
	if physIndex == 32 then
		Input.action_release("roll")
		snap("phys_after")
	end
	physIndex += 1
end

function Driver._process(_self, _delta)
	snap("proc")
	inject(procIndex)
	procIndex += 1
end

local tree = C.SceneTree.new()
local root = C.Window.new()
root.name = "root"
tree.root = root
Singletons.Engine._tree = tree
Classes.attach(tree, root)
tree:_set_root(root)
root:add_child(Driver.new())

local guard = 0
while not done and guard < 100 do
	guard += 1
	InputMod.beginFrame(tree, 1 / 60)
	tree:_iterate(1 / 60)
end

-- compare
local ref = R.load("tests/input/ref/sequence_ref.json").log
T.section("sequence")
T.eq(#log, #ref, "record count")
local firstBad = nil
for i = 1, math.min(#log, #ref) do
	local a, b = log[i], ref[i]
	local ok = a.k == b.k and a.pi == b.pi
	local where = string.format("#%d %s pi=%d ph=%s", i, b.k, b.pi, tostring(b.ph))
	if b.k == "input" then
		ok = ok and a.class == b.class and a.text == R.h(b.text) and R.same(a.ap, b.ap) and R.same(a.jp, b.jp)
	else
		ok = ok and a.ph == b.ph and R.same(a.s, b.s) and R.same(a.vec, b.vec) and a.axis == b.axis and R.same(a.joy, b.joy) and R.same(a.keys, b.keys)
	end
	T.ok(ok, where)
	if not ok and (verbose or firstBad == nil) then
		firstBad = firstBad or i
		print("  want " .. T.show(b) .. "\n  got  " .. T.show(a))
		if b.s then
			for j = 1, #WATCH do
				if not R.same(a.s[j], b.s[j]) then
					print("   " .. WATCH[j] .. " want " .. T.show(b.s[j]) .. " got " .. T.show(a.s[j]))
				end
			end
			for _, f in { "vec", "axis", "joy", "keys" } do
				if not R.same(a[f], b[f]) then
					print("   " .. f .. " want " .. T.show(b[f]) .. " got " .. T.show(a[f]))
				end
			end
		end
	end
end

T.finish("sequence_test")
