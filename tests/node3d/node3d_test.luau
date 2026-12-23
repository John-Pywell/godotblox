--!nonstrict
-- Node3D and Camera3D against Godot 4.5.1: the scripted trees of
-- tests/node3d/ref/gen_node3d_ref.gd, compared with what Godot recorded in
-- tests/node3d/ref/node3d_ref.json. Then what Godot's headless run can't record: remote
-- transforms, transform notifications and on-screen notifiers.
-- Run from the toolkit root:  tools/bin/lune run tests/node3d/node3d_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")
local T = require("../core/testkit")
local tree = Main.boot({ autoloads = false, mainScene = "" })

local ref = serde.decode("json", fs.readFile("tests/node3d/ref/node3d_ref.json"))
local Node3D = Class.byName.Node3D
local Camera3D = Class.byName.Camera3D
local SubViewport = Class.byName.SubViewport
local RemoteTransform3D = Class.byName.RemoteTransform3D
local Notifier = Class.byName.VisibleOnScreenNotifier3D
local V3, Basis, Transform3D, Quaternion, AABB = Types.V3, Types.Basis, Types.Transform3D, Types.Quaternion, Types.AABB
local V = vector.create
local ONE = V(1, 1, 1)

local errors = {}
Signal.setErrorHandler(function(message, _trace)
	table.insert(errors, tostring(message))
end)

-- Godot computes in 32-bit floats; a chain of matrix products differs by a few of their steps.
local TOLERANCE = 2e-4
-- The size of the viewport the cameras look through, in the recorder and here.
local VIEW = V(640, 360, 0)

local function alike(got, want): boolean
	if type(want) == "number" then
		return type(got) == "number" and math.abs(got - want) <= TOLERANCE * math.max(1, math.abs(want))
	elseif type(want) == "table" then
		if type(got) ~= "table" or #got ~= #want then
			return false
		end
		for i, item in want do
			if not alike(got[i], item) then
				return false
			end
		end
		return true
	end
	return got == want
end

local function show(value): string
	if type(value) == "table" then
		local parts = {}
		for i, item in value do
			parts[i] = show(item)
		end
		return "[" .. table.concat(parts, ", ") .. "]"
	end
	return tostring(value)
end

local function compare(got, want, label: string)
	T.ok(alike(got, want), label .. "\n  got  " .. show(got) .. "\n  want " .. show(want))
end

-- Godot reads a view's planes back out of its projection matrix, where the far plane is the
-- difference of two nearly equal 32-bit numbers: with the default near and far it is off by
-- about a thousandth. Plane distances are therefore compared this loosely.
local PLANE_TOLERANCE = 5e-3
-- shoot() records the planes before the camera transform, which comes last.
local function planesAlike(got, want): boolean
	for i, plane in want do
		for k = 1, 3 do
			if not alike(got[i][k], plane[k]) then
				return false
			end
		end
		if math.abs(got[i][4] - plane[4]) > PLANE_TOLERANCE * math.max(1, math.abs(plane[4])) then
			return false
		end
	end
	return #got == #want
end

local function compareShot(got, want, label: string)
	local planes = #want - 1
	T.eq(#got, #want, label .. ": as many records as Godot made")
	for i, item in want do
		if i == planes then
			T.ok(planesAlike(got[i], item), label .. " planes\n  got  " .. show(got[i]) .. "\n  want " .. show(item))
		else
			compare(got[i], item, label .. " #" .. i)
		end
	end
end

-- Each item of a scenario against the same item of Godot's record.
local function scenario(name: string, got)
	local want = ref[name]
	T.eq(#got, #want, name .. ": as many records as Godot made")
	for i, item in got do
		compare(item, want[i], name .. " #" .. i)
	end
end

local function v(value)
	return { value.x, value.y, value.z }
end

local function t(value)
	local b = value.basis
	return { b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z, value.origin.x, value.origin.y, value.origin.z }
end

local function make(parent, position, rotation, scale)
	local node = Class.instantiate(Node3D)
	node:set_position(position or V3.ZERO)
	node:set_rotation(rotation or V3.ZERO)
	node:set_scale(scale or ONE)
	parent:add_child(node)
	return node
end

local function withY(vec, y)
	return V(vec.x, y, vec.z)
end

---------------------------------------------------------------------------------------------
-- transforms
---------------------------------------------------------------------------------------------
do
	local a = make(tree.root, V(1, 2, 3), V(0.3, -0.7, 1.9), V(2, 0.5, 1.5))
	local b = make(a, V(-4, 0.5, 2), V(-1.1, 0.2, 0.4), V(1, 3, 1))
	local c = make(b, V(0.25, -6, 1), V(2.5, 2.5, -0.6))
	local out = {
		t(a:get_transform()), t(a:get_global_transform()), t(b:get_global_transform()), t(c:get_global_transform()),
		v(c:get_global_position()), v(c:to_local(V(3, -2, 5))), v(c:to_global(V(3, -2, 5))), v(c:get_global_rotation()),
		t(Transform3D.new(c:get_global_basis(), V3.ZERO)),
	}
	a:set_position(V(-7, 0, 1))
	table.insert(out, t(c:get_global_transform()))
	local r = b:get_rotation()
	b:set_rotation(withY(r, r.y + 1))
	table.insert(out, t(c:get_global_transform()))
	scenario("hierarchy", out)
end

do
	local a = make(tree.root)
	local out = {}
	a:set_rotation(V(0.4, 7.0, -3.5))
	table.insert(out, { v(a:get_rotation()), v(a:get_scale()), t(a:get_transform()) })
	a:set_scale(V(-1, 2, 3))
	table.insert(out, { v(a:get_rotation()), v(a:get_scale()), t(a:get_transform()) })
	a:set_basis(Basis.scaled(Basis.from_axis_angle(V3.normalized(V(1, 2, -1)), 2.2), V(1, 2, 0.5)))
	table.insert(out, { v(a:get_rotation()), v(a:get_scale()), t(a:get_transform()) })
	local r = a:get_rotation()
	a:set_rotation(V(0.1, r.y, r.z))
	table.insert(out, { v(a:get_rotation()), v(a:get_scale()), t(a:get_transform()) })
	a:set_quaternion(Quaternion.from_axis_angle(V3.normalized(V(0, 1, 1)), -1.3))
	local q = a:get_quaternion()
	table.insert(out, { v(a:get_rotation()), v(a:get_scale()), t(a:get_transform()), { q.x, q.y, q.z, q.w } })
	a:set_rotation_degrees(V(90, 45, -30))
	table.insert(out, { v(a:get_rotation()), v(a:get_rotation_degrees()), t(a:get_transform()) })
	a:set_transform(Transform3D.new(Basis.scaled(Basis.from_euler(V(1, 2, 3)), V(-2, 1, 1)), V(5, 6, 7)))
	table.insert(out, { v(a:get_rotation()), v(a:get_scale()), v(a.position) })
	a:set_scale(ONE)
	table.insert(out, { v(a:get_rotation()), t(a:get_transform()) })
	scenario("euler", out)
end

do
	local a = make(tree.root)
	local out = {}
	for order = 0, 5 do
		a:set_rotation_order(order)
		a:set_rotation(V(0.5, -1.2, 2.0))
		table.insert(out, t(a:get_transform()))
	end
	a:set_rotation_order(0)
	table.insert(out, v(a:get_rotation()))
	a:set_basis(Basis.from_axis_angle(V3.normalized(V(1, 1, 0)), 1.0))
	a:set_rotation_order(4)
	table.insert(out, v(a:get_rotation()))
	scenario("order", out)
end

do
	local p = make(tree.root, V(1, 1, 1), V(0.2, 0.4, 0.6), V(1, 2, 1))
	local a = make(p, V(2, 0, -1), V(-0.5, 0.3, 0.9), V(1.5, 1, 0.75))
	local out = {}
	local function note()
		table.insert(out, t(a:get_transform()))
	end
	a:rotate(V3.normalized(V(1, 2, 3)), 0.7)
	note()
	a:rotate_x(0.3)
	a:rotate_y(-0.6)
	a:rotate_z(1.1)
	note()
	a:rotate_object_local(V(0, 0, 1), 0.8)
	note()
	a:translate(V(1, 2, 3))
	note()
	a:translate_object_local(V(-1, 0.5, 2))
	note()
	a:scale_object_local(V(2, 1, 0.5))
	note()
	a:global_rotate(V(0, 1, 0), 0.9)
	note()
	a:global_scale(V(1, 2, 3))
	note()
	a:global_translate(V(4, 5, 6))
	note()
	a:orthonormalize()
	note()
	a:set_identity()
	note()
	scenario("moves", out)
end

do
	local p = make(tree.root, V(1, 1, 1), V(0.2, 0.4, 0.6))
	local a = make(p, V(2, 0, -1), V3.ZERO, V(1, 2, 3))
	local out = {}
	a:look_at(V(10, 4, -3))
	table.insert(out, { t(a:get_global_transform()), v(a:get_scale()) })
	a:look_at(V(-2, 0, 8), V(0, 0, 1))
	table.insert(out, { t(a:get_global_transform()), v(a:get_scale()) })
	a:look_at(V(5, 5, 5), V3.UP, true)
	table.insert(out, { t(a:get_global_transform()), v(a:get_scale()) })
	a:look_at_from_position(V(0, 3, 0), V(1, 3, 1))
	table.insert(out, { t(a:get_global_transform()), t(a:get_transform()) })
	scenario("looks", out)
end

do
	local p = make(tree.root, V(1, -2, 3), V(0.9, 0.1, -0.4), V(2, 2, 0.5))
	local a = make(p, ONE, V(0.1, 0.2, 0.3))
	local out = {}
	a:set_global_position(V(5, 5, 5))
	table.insert(out, t(a:get_transform()))
	a:set_global_basis(Basis.from_axis_angle(V(0, 1, 0), 1.0))
	table.insert(out, t(a:get_transform()))
	a:set_global_rotation(V(0.5, 0.25, -0.75))
	table.insert(out, { t(a:get_transform()), v(a:get_global_rotation()) })
	a:set_global_rotation_degrees(V(10, 20, 30))
	table.insert(out, { t(a:get_transform()), v(a:get_global_rotation_degrees()) })
	a:set_global_transform(Transform3D.new(Basis.from_axis_angle(V(1, 0, 0), 0.5), V(-1, -1, -1)))
	table.insert(out, { t(a:get_transform()), v(a:get_rotation()), v(a:get_scale()) })
	scenario("globals", out)
end

do
	local p = make(tree.root, V(1, -2, 3), V(0.9, 0.1, -0.4), V(2, 2, 0.5))
	local a = make(p, ONE, V(0.1, 0.2, 0.3))
	local b = make(a, V(0, 2, 0))
	local out = { t(b:get_global_transform()) }
	a:set_top_level(true)
	table.insert(out, { t(a:get_transform()), t(a:get_global_transform()), t(b:get_global_transform()) })
	p:set_position(V(9, 9, 9))
	table.insert(out, { t(a:get_global_transform()), t(b:get_global_transform()) })
	a:set_top_level(false)
	table.insert(out, { t(a:get_transform()), t(a:get_global_transform()), t(b:get_global_transform()) })
	scenario("top_level", out)
end

do
	local p = make(tree.root)
	local a = make(p)
	local b = make(a)
	local marks = {}
	Variant.sig(a, "visibility_changed"):connect(function()
		table.insert(marks, "a")
	end)
	Variant.sig(b, "visibility_changed"):connect(function()
		table.insert(marks, "b")
	end)
	local out = {}
	p:set_visible(false)
	table.insert(out, { a.visible, a:is_visible_in_tree(), b:is_visible_in_tree(), table.clone(marks) })
	a:set_visible(false)
	table.insert(out, { a:is_visible_in_tree(), table.clone(marks) })
	p:set_visible(true)
	table.insert(out, { a:is_visible_in_tree(), b:is_visible_in_tree(), table.clone(marks) })
	a:show()
	table.insert(out, { b:is_visible_in_tree(), table.clone(marks) })
	a:show()
	b:hide()
	table.insert(out, { b:is_visible_in_tree(), table.clone(marks) })
	scenario("visibility", out)
end

---------------------------------------------------------------------------------------------
-- cameras
---------------------------------------------------------------------------------------------
local POINTS = { V(0, 0, -5), V(2, 1, -8), V(-30, 4, -20), V(1, 1, 6), V(0.5, -0.25, -0.01), V(100, 0, -3000), V(0, 900, -4500), V(3, 3, 3) }
local SPOTS = { V(0, 0, 0), V(320, 180, 0), V(640, 360, 0), V(100, 300, 0), V(-50, 700, 0) }

local function view()
	local port = Class.instantiate(SubViewport)
	port:set_size(VIEW)
	tree.root:add_child(port)
	return port
end

local function shoot(camera)
	local out = {}
	for _, point in POINTS do
		local world = Transform3D.xform(camera:get_global_transform(), point)
		local on = camera:unproject_position(world)
		table.insert(out, { { on.x, on.y }, camera:is_position_behind(world), camera:is_position_in_frustum(world) })
	end
	for _, spot in SPOTS do
		table.insert(out, {
			v(camera:project_ray_normal(spot)), v(camera:project_ray_origin(spot)), v(camera:project_local_ray_normal(spot)),
			v(camera:project_position(spot, 7.5)), v(camera:project_position(spot, 0)),
		})
	end
	local planes = {}
	for _, plane in camera:get_frustum() do
		table.insert(planes, { plane.normal.x, plane.normal.y, plane.normal.z, plane.d })
	end
	table.insert(out, planes)
	table.insert(out, t(camera:get_camera_transform()))
	return out
end

local function cameraIn(port)
	local camera = Class.instantiate(Camera3D)
	camera:set_position(V(3, 2, -4))
	camera:set_rotation(V(-0.3, 2.2, 0.1))
	port:add_child(camera)
	return camera
end

do
	local camera = cameraIn(view())
	local out = { shoot(camera) }
	camera:set_fov(40)
	camera:set_near(0.5)
	camera:set_far(120)
	table.insert(out, shoot(camera))
	camera:set_scale(V(2, 3, 0.5))
	table.insert(out, shoot(camera))
	for i, shot in out do
		compareShot(shot, ref.perspective[i], "perspective " .. i)
	end
end

do
	local camera = cameraIn(view())
	camera:set_keep_aspect(Camera3D.KEEP_WIDTH)
	camera:set_fov(100)
	compareShot(shoot(camera), ref.keep_width, "keep_width")
end

do
	local camera = cameraIn(view())
	camera:set_projection(Camera3D.PROJECTION_ORTHOGONAL)
	camera:set_size(12)
	local out = { shoot(camera) }
	camera:set_keep_aspect(Camera3D.KEEP_WIDTH)
	table.insert(out, shoot(camera))
	for i, shot in out do
		compareShot(shot, ref.orthogonal[i], "orthogonal " .. i)
	end
end

do
	local camera = cameraIn(view())
	camera:set_frustum(0.4, V(0.1, 0.35, 0), 0.5, 120)
	local out = { shoot(camera) }
	camera:set_keep_aspect(Camera3D.KEEP_WIDTH)
	table.insert(out, shoot(camera))
	for i, shot in out do
		compareShot(shot, ref.frustum[i], "frustum " .. i)
	end
end

do
	local camera = cameraIn(view())
	camera:set_h_offset(1.5)
	camera:set_v_offset(-0.75)
	compareShot(shoot(camera), ref.offsets, "offsets")
end

do
	local port = view()
	local out = {}
	local a = Class.instantiate(Camera3D)
	local b = Class.instantiate(Camera3D)
	local c = Class.instantiate(Camera3D)
	table.insert(out, { port:get_camera_3d() == nil, a:get_current() })
	port:add_child(a)
	port:add_child(b)
	table.insert(out, { port:get_camera_3d() == a, a:get_current(), b:get_current(), a:is_current() })
	b:make_current()
	table.insert(out, { port:get_camera_3d() == b, a:get_current(), b:get_current() })
	c:set_current(true)
	table.insert(out, { c:get_current(), c:is_current() })
	port:add_child(c)
	table.insert(out, { port:get_camera_3d() == c, b:get_current() })
	c:clear_current()
	table.insert(out, { port:get_camera_3d() == a, port:get_camera_3d() == b, c:get_current() })
	local now = port:get_camera_3d()
	port:remove_child(now)
	table.insert(out, { port:get_camera_3d() == a, port:get_camera_3d() == b, port:get_camera_3d() == c, now:get_current() })
	now = port:get_camera_3d()
	now:clear_current(false)
	table.insert(out, { port:get_camera_3d() == nil })
	now:set_current(true)
	table.insert(out, { port:get_camera_3d() == now })
	scenario("current", out)
end

T.eq(#errors, 0, "the recorded scenarios raise no errors: " .. table.concat(errors, " | "))

---------------------------------------------------------------------------------------------
-- outside the tree, duplicates, worlds
---------------------------------------------------------------------------------------------
do
	local loose = Class.instantiate(Node3D)
	loose:set_position(V(1, 2, 3))
	local got = loose:get_global_transform()
	T.ok(got == Transform3D.IDENTITY, "a node outside the tree has no global transform")
	T.eq(#errors, 1, "and asking for it is an error")
	loose:look_at(V(1, 1, 1))
	T.eq(#errors, 2, "as is look_at outside the tree")
	table.clear(errors)

	local a = make(tree.root, V(1, 2, 3))
	a:look_at_from_position(V(1, 1, 1), V(1, 1, 1))
	T.eq(#errors, 1, "looking at one's own position is an error")
	compare(v(a.position), { 1, 2, 3 }, "that leaves the node where it was")
	table.clear(errors)

	a:set_rotation(V(0.4, 7.0, -3.5))
	a:set_scale(V(2, 2, 2))
	local child = make(a, V(0, 1, 0))
	local copy = a:duplicate()
	tree.root:add_child(copy)
	compare(v(copy:get_rotation()), { 0.4, 7.0, -3.5 }, "a duplicate keeps the rotation as written")
	compare(t(copy:get_global_transform()), t(a:get_global_transform()), "and the whole transform")
	compare(t(copy:get_child(0):get_global_transform()), t(child:get_global_transform()), "and so do its children")

	local world = a:get_world_3d()
	T.ok(world ~= nil and world == tree.root:find_world_3d(), "nodes of the root viewport share its world")
	local port = view()
	local inside = make(port)
	T.ok(inside:get_world_3d() == world, "a viewport without a world of its own uses the one around it")
	local own = Class.instantiate(SubViewport)
	own:set_own_world_3d(true)
	tree.root:add_child(own)
	T.ok(make(own):get_world_3d() ~= world, "a viewport with a world of its own does not")
end

---------------------------------------------------------------------------------------------
-- what follows a frame: remote transforms, transform notifications, on-screen notifiers
---------------------------------------------------------------------------------------------
local function frame()
	Main.frame(1 / 60)
end

do
	local holder = make(tree.root, V(10, 0, 0), V(0, 1, 0), V(2, 2, 2))
	local target = make(tree.root, V(-5, -5, -5))
	target:set_name("Target")
	local remote = Class.instantiate(RemoteTransform3D)
	holder:add_child(remote)
	remote:set_position(V(0, 3, 0))
	remote:set_remote_path(remote:get_path_to(target))
	frame()
	compare(t(target:get_global_transform()), t(remote:get_global_transform()), "a remote transform puts its target where it is")
	holder:set_position(V(0, 0, 7))
	frame()
	compare(t(target:get_global_transform()), t(remote:get_global_transform()), "and keeps it there as it moves")
	remote:set_update_rotation(false)
	remote:set_update_scale(false)
	target:set_global_transform(Transform3D.IDENTITY)
	holder:set_position(V(1, 1, 1))
	frame()
	compare(v(target:get_global_position()), v(remote:get_global_position()), "a remote that only moves its target moves it")
	compare(v(target:get_scale()), { 1, 1, 1 }, "and leaves its scale")
	compare(v(target:get_rotation()), { 0, 0, 0 }, "and its rotation")
end

do
	local probe = Class.define("Node3DProbe", Node3D)
	local heard = {}
	function probe._notification(_self, what)
		table.insert(heard, what)
	end
	local parent = make(tree.root)
	local node = Class.instantiate(probe)
	parent:add_child(node)
	table.clear(heard)
	parent:set_position(V(1, 0, 0))
	frame()
	T.eq(#heard, 0, "a node that didn't ask hears nothing of its transform")
	node:set_notify_transform(true)
	parent:set_position(V(2, 0, 0))
	parent:set_position(V(3, 0, 0))
	T.eq(#heard, 0, "a node that asked hears nothing until the frame ends")
	frame()
	T.eq(#heard, 1, "then once, however often it moved")
	T.eq(heard[1], Node3D.NOTIFICATION_TRANSFORM_CHANGED, "that its transform changed")
	node:set_notify_local_transform(true)
	table.clear(heard)
	node:set_position(V(0, 1, 0))
	T.eq(heard[1], Node3D.NOTIFICATION_LOCAL_TRANSFORM_CHANGED, "a node that asked hears of its local transform at once")
end

do
	local port = view()
	local camera = cameraIn(port)
	local notifier = Class.instantiate(Notifier)
	local marks = {}
	Variant.sig(notifier, "screen_entered"):connect(function()
		table.insert(marks, "in")
	end)
	Variant.sig(notifier, "screen_exited"):connect(function()
		table.insert(marks, "out")
	end)
	port:add_child(notifier)
	local function at(point)
		notifier:set_global_position(Transform3D.xform(camera:get_global_transform(), point))
		frame()
	end
	at(V(0, 0, -10))
	T.ok(notifier:is_on_screen(), "a notifier in front of the camera is on screen")
	at(V(0, 0, 10))
	T.ok(not notifier:is_on_screen(), "one behind it is not")
	at(V(500, 0, -10))
	T.ok(not notifier:is_on_screen(), "nor one far off to the side")
	-- The top of the view at depth 10 is `edge` up. A point `k` above it is k * cos(half the FOV) outside the top plane,
	-- and the notifier's box, which isn't turned with the camera, reaches between 1 and sqrt(3) towards that plane.
	local edge = 10 * math.tan(math.rad(camera.fov) / 2)
	at(V(0, edge + 0.9, -10))
	T.ok(notifier:is_on_screen(), "one whose box reaches into the view is on screen")
	at(V(0, edge + 2.4, -10))
	T.ok(not notifier:is_on_screen(), "one whose box stays above it is not")
	notifier:set_aabb(AABB.new(V(-3, -3, -3), V(6, 6, 6)))
	frame()
	T.ok(notifier:is_on_screen(), "until its box grows")
	notifier:hide()
	frame()
	T.ok(not notifier:is_on_screen(), "a hidden notifier is off screen")
	notifier:show()
	frame()
	port:remove_child(notifier)
	T.eq(table.concat(marks, " "), "in out in out in out in out", "each change is told once")
end

T.eq(#errors, 0, "nothing else raises errors: " .. table.concat(errors, " | "))
T.finish("node3d_test")
