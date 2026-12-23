--!nonstrict
-- A skinned surface that a script made: a part with bones, like one of a mesh file, that follows
-- its skeleton and loses what a shrunk bone holds.
local T = require("../core/testkit")
local kit = require("./kit")(nil)
local Array = require("../../src/engine/core/Array")
local Types = require("../../src/engine/core/Types")
local Class = require("../../src/engine/core/Class")
local V = vector.create
local Transform3D, Basis = Types.Transform3D, Types.Basis
local near, shown = kit.near, kit.shown
local IDENTITY = Basis.new()

-- Two squares above each other; the lower is held by bind 0, the upper by bind 2, the points
-- between them by both. A vertex far away has no triangle.
local vertices = { V(-1, 0, 0), V(1, 0, 0), V(-1, 2, 0), V(1, 2, 0), V(-1, 4, 0), V(1, 4, 0), V(50, 50, 50) }
local arrays = Array.new()
arrays:resize(13)
arrays[0] = Array.from(vertices)
arrays[10] = Array.from({ 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0 })
arrays[11] = Array.from({ 1, 0, 0, 0, 1, 0, 0, 0, 0.75, 0.25, 0, 0, 0.75, 0.25, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 })
arrays[12] = Array.from({ 0, 2, 1, 1, 2, 3, 2, 4, 3, 3, 4, 5 })
local mesh = Class.instantiate(Class.byName.ArrayMesh)
mesh:add_surface_from_arrays(3, arrays)

local skeleton = kit.make("Skeleton3D")
for i = 0, 2 do
	skeleton:add_bone("bone" .. i)
end
local skin = Class.instantiate(Class.byName.Skin)
for i = 0, 2 do
	skin:add_bind(i, Transform3D.new(IDENTITY, V(0, 0, 0)))
end
kit.window:add_child(skeleton)
local node = kit.make("MeshInstance3D", { mesh = mesh, skin = skin })
skeleton:add_child(node)
node:set_skeleton_path("..")
kit.frames(2)

local function only()
	local parts = shown()
	T.eq(#parts, 1, "one part")
	return parts[1]
end
local part = only()
local shape = part.source.shape
T.ok(near(shape.size, V(2, 4, 0)) and near(shape.middle, V(0, 2, 0)), "the box of the triangles alone")
T.eq(#shape.bones, 2, "the binds that hold something")
T.eq(shape.bones[1][1], 0)
T.eq(shape.bones[2][1], 2)
T.eq(shape.holders[1][1], 1)
T.eq(shape.holders[3][1], 2, "the strongest first")
T.ok(near(shape.weights[3][1], 0.75) and near(shape.weights[3][2], 0.25))
local rest = shape.bones[2][2]
T.ok(near(rest, V(0, (2 * 1.5 + 4 * 2) / 3.5 - 2, 0) * kit.STUDS), "a bone rests amid what it holds")
T.eq(#part.bones, 2, "both bones have a place")
T.ok(near(part.bones[2].position, rest), "at rest")

skeleton:set_bone_pose_position(2, V(3, 0, 0))
kit.frames(2)
T.ok(only() == part, "the same part follows its skeleton")
T.ok(near(part.bones[2].position, rest + V(3, 0, 0) * kit.STUDS), "the bone moved")
T.ok(near(part.bones[1].position, shape.bones[1][2]), "the other did not")

skeleton:set_bone_pose_position(2, V(0, 0, 0))
skeleton:set_bone_pose_scale(2, V(0.0001, 0.0001, 0.0001))
kit.frames(2)
part = only()
T.eq(#part.source.shape.corners, 6, "what a shrunk bone holds is left out")
T.ok(near(part.source.shape.size, V(2, 2, 0)), "and is no part of the box")
skeleton:set_bone_pose_scale(0, V(0.0001, 0.0001, 0.0001))
kit.frames(2)
T.eq(#shown(), 0, "nothing is left of it")
skeleton:set_bone_pose_scale(0, V(1, 1, 1))
skeleton:set_bone_pose_scale(2, V(1, 1, 1))
kit.frames(2)
T.eq(#only().source.shape.corners, 12, "all of it is back")

-- without a skeleton it is in its rest pose
node:set_skeleton_path("")
node:set_skin(nil)
kit.frames(2)
only()
kit.clean()

-- a sheet that reads from behind, too
local Hooks = require("../../src/engine/core/Hooks")
Hooks.looks["res://printed.gdshader"] = function(_material, look)
	look.printed = true
end
local shader = kit.make("Shader")
shader:take_over_path("res://printed.gdshader")
local sheet = kit.add("MeshInstance3D", { mesh = kit.make("QuadMesh"), material_override = kit.make("ShaderMaterial", { shader = shader }) })
kit.frames(2)
shape = only().source.shape
T.eq(#shape.points, 8, "each side has points of its own")
T.eq(#shape.corners, 12)
for i = 1, 4 do
	T.ok(near(shape.points[i], shape.points[i + 4]) and near(shape.normals[i], -shape.normals[i + 4]))
	T.ok(near(shape.uvs[i + 4], V(1 - shape.uvs[i].x, shape.uvs[i].y, 0)), "the picture is turned round on the back")
end
T.eq(`{shape.corners[7]} {shape.corners[8]} {shape.corners[9]}`, `{shape.corners[1] + 4} {shape.corners[3] + 4} {shape.corners[2] + 4}`)
sheet:free()
kit.clean()
kit.finish("rigged_test")
