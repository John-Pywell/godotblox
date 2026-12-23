--!nonstrict
-- Engine behaviours checked against Godot 4.5: focus, child names, awaits, Array and Variant edge
-- cases, timers, RichTextLabel layout, polygon decomposition, area signals.
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
-- A synthetic font, so the text checks need no generated assets: every glyph is 6 px wide and
-- draws nothing, lines are 12 px high.
do
	local Platform = require("../../src/engine/core/Platform")
	local loadAsset = Platform.loadAsset
	function Platform.loadAsset(name: string)
		if name == "fonts/index" then
			return { default_size = 16, default = "test://font", fonts = {
				["test://font"] = { kind = "file", sizes = { [16] = "test_16" }, chain = { "test://font" }, empty_primary = false, system_fallback = { [16] = {} } },
			} }
		elseif name == "fonts/test_16" then
			local glyphs = {}
			for cp = 32, 126 do
				glyphs[cp] = { 0, 0, 0, 0, 0, 0, 0, 6 }
			end
			return { name = "test_16", size = 16, ascent = 9, descent = 3, line_height = 12, antialiased = false, subpixel = false,
				keep_rounding_remainders = false, faces = { { name = "test", ascent = 9, descent = 3 } }, pages = {}, glyphs = glyphs, kerning = {}, ligatures = {} }
		end
		return loadAsset(name)
	end
end
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Co = require("../../src/engine/core/Co")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")
local Singletons = require("../../src/engine/scene/Singletons")
Main.boot({ autoloads = false, mainScene = "" })

local passed, failed = 0, 0
local function check(cond, what)
	if cond then
		passed += 1
	else
		failed += 1
		print("FAIL: " .. what)
	end
end

local tree = Singletons.Engine._tree
local rootNode = tree:get_root()
local Callable = Signal.Callable

-- A method looked up on a script resource takes only the explicit arguments.
do
	local GD = require("../../src/engine/core/GD")
	local scriptClass = GD.class("res://static_dispatch.gd", nil, "RefCounted")
	function scriptClass.combine(first, second)
		return first == "a" and second == "b"
	end
	function scriptClass.instance(self, value)
		return self == value
	end
	local object = scriptClass.new()
	check(scriptClass:call("combine", "a", "b"), "static call")
	check(scriptClass:callv("combine", Array.from({ "a", "b" })), "static callv")
	check(Callable.new(scriptClass, "combine"):bind("b"):call("a"), "bound static callable")
	check(object:call("instance", object), "instance call keeps its receiver")
	check(scriptClass:call("has_method", "combine"), "script resource methods keep their receiver")
end

-- Control focus registers with the viewport and emits focus signals.
do
	local Button = Class.byName.Button
	local a, b = Class.instantiate(Button), Class.instantiate(Button)
	rootNode:add_child(a)
	rootNode:add_child(b)
	local log = {}
	a:connect("focus_entered", Callable.new(function() table.insert(log, "a+") end))
	a:connect("focus_exited", Callable.new(function() table.insert(log, "a-") end))
	b:connect("focus_entered", Callable.new(function() table.insert(log, "b+") end))
	a:grab_focus()
	check(a:has_focus(), "grab_focus gives focus")
	check(rootNode:gui_get_focus_owner() == a, "viewport sees the focus owner")
	b:grab_focus()
	check(not a:has_focus() and b:has_focus(), "focus moves")
	check(table.concat(log, ",") == "a+,a-,b+", "focus signals: " .. table.concat(log, ","))
	b:release_focus()
	check(rootNode:gui_get_focus_owner() == nil, "release_focus clears the owner")
	a:free()
	b:free()
end

-- Name clashes follow Node::_validate_child_name / _generate_serial_child_name.
do
	local Node, Node2D = Class.byName.Node, Class.byName.Node2D
	local parent = Class.instantiate(Node)
	local a, b = Class.instantiate(Node2D), Class.instantiate(Node2D)
	a.name, b.name = "Bar", "Bar"
	parent:add_child(a)
	parent:add_child(b)
	check(string.match(b.name, "^@Node2D@%d+$") ~= nil, "add_child clash uses the class name: " .. b.name)
	local c = Class.instantiate(Node2D)
	c.name = "Bar"
	parent:add_child(c, true)
	check(c.name == "Bar2", "readable clash numbers the name: " .. c.name)
	local d = Class.instantiate(Node2D)
	parent:add_child(d)
	d:set_name("Bar2")
	check(d.name == "Bar3", "rename clash numbers the name: " .. d.name)
	local e = Class.instantiate(Node2D)
	parent:add_child(e)
	e:set_name("Bar")
	check(e.name == "Bar4", "rename of an undecorated clash: " .. e.name)
	parent:free()
end

-- Disconnecting a bound or unbound callable matches the connection on its base callable.
do
	local Node = Class.byName.Node
	local n = Class.instantiate(Node)
	local hits = 0
	local obj = { f = function() hits += 1 end }
	n:add_user_signal("ping")
	local cb = Callable.new(obj, "f")
	n:connect("ping", Callable.unbind(cb, 1))
	n:emit_signal("ping", 5)
	check(hits == 1, "unbound callable drops the extra argument")
	check(Callable.get_object(Callable.unbind(cb, 1)) == obj, "unbind keeps the target object")
	n:disconnect("ping", Callable.unbind(cb, 1))
	n:emit_signal("ping", 5)
	check(hits == 1, "disconnect of an unbound callable")
	n:free()
end

-- Awaiting a signal with several arguments resumes with them as an Array (Godot 4).
do
	local sig = Signal.new(nil, "two")
	local got
	Co.run(function()
		got = Co.await(sig)
	end)
	Signal.emit(sig, 1, 2)
	check(Array.is(got) and got.n == 2 and got[0] == 1 and got[1] == 2, "await with two args gives an Array")
	-- An error after an await finishes the state, so awaiters do not hang.
	local st = Co.run(function()
		Co.await(sig)
		error("boom")
	end)
	local resumed = false
	Co.run(function()
		Co.await(st)
		resumed = true
	end)
	Signal.emit(sig, 0, 0)
	check(resumed, "awaiter resumes after the awaited function errors")
end

-- Array edge cases.
do
	local a = Array.from({ 3, nil, 1 }, 3)
	a:sort()
	check(a.n == 3 and a[0] == nil and a[1] == 1 and a[2] == 3, "sort keeps nulls")
	-- long arrays are filled and sorted another way than short ones
	for _, n in { 1, 31, 32, 33, 34, 100, 5000 } do
		local long = Array.new()
		Array.resize(long, n, 0)
		Array.fill(long, -1)
		Array.resize(long, n + 40, 7)
		local right = long.n == n + 40 and rawget(long, n + 40) == nil
		for i = 0, long.n - 1 do
			right = right and long[i] == if i < n then -1 else 7
			long[i] = i * 7919 % 10007
		end
		long:sort()
		for i = 1, long.n - 1 do
			right = right and long[i - 1] <= long[i]
		end
		check(right, `an array of {n} numbers`)
	end
	local b = Array.from({ 1, 2 }, 2)
	check(b:insert(5, 9) ~= 0 and b.n == 2, "insert out of bounds is refused")
	check(b:find(2, -1) == 1, "find with negative from")
	check(b:slice(0, 2, 0).n == 0, "slice with step 0")
	b:assign(b)
	check(b.n == 2, "assign to itself keeps the items")
end

-- Variant helpers.
do
	check(Variant.idx("ab", 5) == "", "string index past the end")
	check(Variant.idx(Types.V2.new(3, 4), -1) == 4, "Vector2 negative index")
	check(not Variant.contains("", "abc"), "'' in string is false")
	check(not Variant.truthy(Types.Rect2.new(0, 0, 0, 0)), "empty Rect2 is falsy")
	check(Variant.truthy(Types.Rect2.new(0, 0, 1, 1)), "Rect2 with size is truthy")
	check(not Variant.is(math.huge, { __builtin = "int" }), "inf is not an int")
end

-- Text of vectors, rectangles and colours (expected text printed by Godot 4.5.1): a vector
-- component has six decimals, one fewer for each further digit before the point; a colour
-- component has four.
do
	local V2, Rect2, Color = Types.V2, Types.Rect2, Types.Color
	local cases = {
		{ 0.1, "0.1", "0.1" }, { 2.25, "2.25", "2.25" }, { 9.999999, "9.999999", "10.0" },
		{ 40.666668, "40.66667", "40.6667" }, { 42.000004, "42.0", "42.0" }, { 99.99999, "100.0", "100.0" },
		{ 1234.5678, "1234.568", "1234.5677" }, { 12345.678, "12345.68", "12345.6777" },
		{ 123456.7, "123456.7", "123456.7031" }, { 1234567.5, "1234568", "1234567.5" },
		{ 999999.9, "1000000", "999999.875" }, { 0.000001, "0.000001", "0.0" }, { 0.0000001, "0.0", "0.0" },
		{ 3.14159265, "3.141593", "3.1416" }, { -40.666668, "-40.66667", "-40.6667" },
		{ -1234.5678, "-1234.568", "-1234.5677" }, { 16777216, "16777216.0", "16777216.0" },
		{ 0.333333333, "0.333333", "0.3333" }, { 0.00012345, "0.000123", "0.0001" }, { 7.0000005, "7.0", "7.0" },
	}
	for _, case in cases do
		local x, vec, col = case[1], case[2], case[3]
		local v = V2.new(x, 0)
		check(Variant.str(v) == "(" .. vec .. ", 0.0)", "str(Vector2(" .. x .. ", 0)): " .. Variant.str(v))
		local r = Rect2.new(x, 0, x, 1)
		check(Variant.str(r) == "[P: (" .. vec .. ", 0.0), S: (" .. vec .. ", 1.0)]", "str(Rect2) with " .. x .. ": " .. Variant.str(r))
		-- Colour channels are float32 in Godot.
		local c = Color.new(V2.new(x, 0).x, 0, 0, 1)
		check(Variant.str(c) == "(" .. col .. ", 0.0, 0.0, 1.0)", "str(Color(" .. x .. ", 0, 0, 1)): " .. Variant.str(c))
	end
end

-- Strings inside arrays and dictionaries are written with escapes.
do
	local text = "a'b\"c\nd\te\\f"
	local want = [["a\'b\"c\nd\te\\f"]]
	check(Variant.str(Array.from({ text })) == "[" .. want .. "]", "str([text]): " .. Variant.str(Array.from({ text })))
	check(Variant.str(text) == text, "str(text): " .. Variant.str(text))
end

-- Transform2D.interpolate_with keeps skew.
do
	local T = Types.Transform2D
	local a = T.new(0, Types.V2.new(1, 1), 0, Types.V2.new(0, 0))
	local b = T.new(0, Types.V2.new(1, 1), 0.5, Types.V2.new(0, 0))
	local m = T.interpolate_with(a, b, 0.5)
	check(math.abs(T.get_skew(m) - 0.25) < 1e-4, "interpolate_with skew: " .. tostring(T.get_skew(m)))
end

-- AnimationPlayer.play() with no name still queues the animation's "next".
do
	local AnimationPlayer, AnimationLibrary, Animation = Class.byName.AnimationPlayer, Class.byName.AnimationLibrary, Class.byName.Animation
	local p = Class.instantiate(AnimationPlayer)
	rootNode:add_child(p)
	local lib = Class.instantiate(AnimationLibrary)
	for _, name in { "a", "b" } do
		local anim = Class.instantiate(Animation)
		anim.length = 1
		lib:add_animation(name, anim)
	end
	p:add_animation_library("", lib)
	p:animation_set_next("a", "b")
	p:play("a")
	p:stop(true)
	p:play()
	local q = p:get_queue()
	check(q.n == 1 and q[0] == "b", "play() queues next of the current animation")
	p:free()
end

-- Scripts read Timer.time_left as a stored property: a stopped or expired timer reads 0, as in
-- Godot.
do
	local t = Class.instantiate(Class.byName.Timer)
	t.one_shot = true
	rootNode:add_child(t)
	check(t.time_left == 0 and t:is_stopped(), "new timer reads time_left 0")
	t:start(0.05)
	check(t.time_left > 0 and not t:is_stopped(), "started timer counts down")
	t:stop()
	check(t.time_left == 0 and t:is_stopped(), "stopped timer reads time_left 0")
	t:start(0.05)
	for _ = 1, 10 do
		tree:_process_step(1 / 60)
	end
	check(t.time_left == 0 and t:is_stopped(), "expired one-shot timer reads time_left 0")
	t:free()
end

-- RichTextLabel: the last line of a paragraph takes paragraph_separation in place of
-- line_separation, and content height keeps the final paragraph_separation only when
-- line_separation >= 0 (Godot 4.5 Line::get_height, get_content_height).
do
	local l = Class.instantiate(Class.byName.RichTextLabel)
	rootNode:add_child(l)
	l.text = "a"
	local lh = l:get_content_height()
	l:add_theme_constant_override("line_separation", -5)
	l:add_theme_constant_override("paragraph_separation", -3)
	l.text = "a\nb"
	check(l:get_content_height() == 2 * lh - 3, "negative line_separation: paragraph gap is line height + paragraph_separation")
	l:add_theme_constant_override("line_separation", 2)
	l:add_theme_constant_override("paragraph_separation", 3)
	check(l:get_content_height() == 2 * lh + 6, "positive line_separation: height keeps the last paragraph_separation")
	l:free()
end

-- RichTextLabel: Godot 4.5 centres or bottom-aligns only text that fits (text_rect.size.y >
-- total_height); taller text stays top-aligned, so its first line is not cut off.
do
	local l = Class.instantiate(Class.byName.RichTextLabel)
	rootNode:add_child(l)
	l.text = "a\n"
	local h = l:get_content_height()
	local function firstY()
		l:get_content_height()
		return l._layout.list[1].y
	end
	l.size = vector.create(40, h + 10, 0)
	local top = firstY()
	l.vertical_alignment = 1
	check(firstY() == top + 5, "text that fits is centred")
	l.vertical_alignment = 2
	check(firstY() == top + 10, "text that fits is bottom-aligned")
	l.size = vector.create(40, h - 4, 0)
	l.vertical_alignment = 1
	check(firstY() == top, "centred text taller than its box stays top-aligned")
	l.vertical_alignment = 2
	check(firstY() == top, "bottom-aligned text taller than its box stays top-aligned")
	l:free()
end

-- Concave CollisionPolygon2D / tile polygons split into the same convex pieces, in the same
-- order, as Godot 4.5's decompose_polygon_in_convex (expected strings printed by Godot 4.5.1).
-- Areas report enter/exit per piece, so a different split fires body_entered at different
-- places for a body that moves inside the area.
do
	local PP = require("../../src/engine/core/PolyPartition")
	local function show(flat)
		local out = {}
		for _, piece in PP.decompose(flat) do
			local s = {}
			for k = 1, #piece, 2 do
				s[#s + 1] = string.format("%.1f,%.1f", piece[k], piece[k + 1])
			end
			out[#out + 1] = table.concat(s, " ")
		end
		return table.concat(out, " | ")
	end
	check(show({ 0, 0, 10, 0, 10, 10, 5, 5, 0, 10 }) == "10.0,0.0 10.0,10.0 5.0,5.0 | 0.0,0.0 10.0,0.0 5.0,5.0 | 0.0,10.0 0.0,0.0 5.0,5.0", "decompose: notched square")
	check(show({ -4021, -715, -1542, -584, -433, -1483, 1616, -805, 1431, 1808, -4341, 1898 })
		== "1431.0,1808.0 -4341.0,1898.0 -4021.0,-715.0 -1542.0,-584.0 | 1616.0,-805.0 1431.0,1808.0 -1542.0,-584.0 -433.0,-1483.0", "decompose: large hexagon")
	check(show({ 0, 0, 40, 0, 40, 8, 25, 8, 25, 20, 32, 26, 16, 40, 3, 22, 12, 12, 0, 8 })
		== "25.0,20.0 32.0,26.0 16.0,40.0 3.0,22.0 12.0,12.0 | 25.0,8.0 25.0,20.0 12.0,12.0 | 12.0,12.0 0.0,8.0 0.0,0.0 40.0,0.0 25.0,8.0 | 25.0,8.0 40.0,0.0 40.0,8.0", "decompose: irregular")
end

-- A body teleported from one convex piece of an area to another: Godot destroys the stale
-- broad-phase pair before it sets up the new one, so the body exits, then enters, on that frame
-- (Godot 4.5.1 prints exactly this log for the same scene).
do
	local V = vector.create
	local area = Class.instantiate(Class.byName.Area2D)
	local poly = Class.instantiate(Class.byName.CollisionPolygon2D)
	poly.polygon = Array.from({ V(0, 0, 0), V(300, 0, 0), V(300, 100, 0), V(100, 100, 0), V(100, 300, 0), V(0, 300, 0) }, 6)
	area:add_child(poly)
	rootNode:add_child(area)
	local log, frame = {}, 0
	area:connect("body_entered", Callable.new(function() table.insert(log, "f" .. frame .. " entered") end))
	area:connect("body_exited", Callable.new(function() table.insert(log, "f" .. frame .. " exited") end))
	area:connect("body_shape_entered", Callable.new(function(_, _, _, s) table.insert(log, "f" .. frame .. " shape_entered " .. s) end))
	area:connect("body_shape_exited", Callable.new(function(_, _, _, s) table.insert(log, "f" .. frame .. " shape_exited " .. s) end))
	local body = Class.instantiate(Class.byName.CharacterBody2D)
	local cs = Class.instantiate(Class.byName.CollisionShape2D)
	local rs = Class.instantiate(Class.byName.RectangleShape2D)
	rs.size = V(10, 10, 0)
	cs.shape = rs
	body:add_child(cs)
	body.position = V(250, 50, 0)
	rootNode:add_child(body)
	-- counted and moved from physics_frame, as the Godot script does
	local tick = Callable.new(function()
		frame += 1
		if frame == 5 then
			body:set_position(V(50, 250, 0))
		end
	end)
	tree:connect("physics_frame", tick)
	for _ = 1, 9 do
		tree:_iterate(1 / 60)
	end
	tree:disconnect("physics_frame", tick)
	local got = table.concat(log, "; ")
	check(got == "f1 entered; f1 shape_entered 0; f6 exited; f6 shape_exited 0; f6 entered; f6 shape_entered 1", "area teleport between pieces: " .. got)
	body:free()
	area:free()
end

-- Bytes of a resource file, as scripts see them: an array
do
	local ResourceLoader = require("../../src/engine/scene/ResourceLoader")
	local resource = Class.instantiate(Class.byName.Resource)
	ResourceLoader.applyProp(resource, "metadata/levels", ResourceLoader.Enc.pbytes_b(3, "AQL/"))
	local levels = resource:get_meta("levels")
	check(levels:size() == 3 and levels[0] == 1 and levels[2] == 255, "bytes in metadata")
end

-- A basis is made orthonormal however small it is
do
	local Basis = require("../../src/engine/core/Types").Basis
	for _, size in { 1, 1e-3, 1e-6 } do
		local small = Basis.from_euler(vector.create(0.3, 0.5, 0.7)):scaled(vector.create(size, size, size))
		local whole, turn = small:orthonormalized(), small:get_rotation_quaternion()
		check(math.abs(whole.x.x - 0.762485) < 1e-4 and math.abs(whole.z.y + 0.29552) < 1e-4, "orthonormalized at " .. size)
		check(math.abs(turn.x - 0.219896) < 1e-4 and math.abs(turn.w - 0.912627) < 1e-4, "its rotation at " .. size)
	end
end

print(string.format("port_fixes_test: %d passed, %d failed", passed, failed))
process.exit(failed > 0 and 1 or 0)
