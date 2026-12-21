--!nonstrict
-- The scenario of mesh_nodes.gd (see harness.luau), then what Godot's headless run can't
-- record: the instances of a MultiMesh, and what the nodes tell the platform's back end.
local H = require("./harness")
local T = H.T
H.scenario("mesh_nodes")

local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local world = require("../../src/engine/scene/Node3D").world
local materialWorld = require("../../src/engine/scene/graphics/Materials").world
local Transform3D, Transform2D, Basis, AABB, Color = Types.Transform3D, Types.Transform2D, Types.Basis, Types.AABB, Types.Color
local V = vector.create

local function make(name: string)
	return Class.instantiate(Class.byName[name])
end

T.section("multimesh instances")
do
	local multi = make("MultiMesh")
	multi:set_transform_format(1)
	multi:set_use_colors(true)
	multi:set_use_custom_data(true)
	multi:set_instance_count(3)
	T.eq(multi:get_instance_transform(1).origin, V(0, 0, 0))
	T.eq(multi:get_instance_transform(1).basis.x, V(0, 0, 0), "an instance nothing was set on is all zeros")
	local place = Transform3D.raw(Basis.from_euler(V(0.5, 1, -0.25)), V(1, 2, 3))
	multi:set_instance_transform(1, place)
	multi:set_instance_color(1, Color.new(0.25, 0.5, 0.75, 1))
	multi:set_instance_custom_data(2, Color.new(9, 8, 7, 6))
	T.eq(multi:get_instance_transform(1), place)
	T.eq(multi:get_instance_color(1), Color.new(0.25, 0.5, 0.75, 1))
	T.eq(multi:get_instance_custom_data(2), Color.new(9, 8, 7, 6))
	T.eq(multi:get_instance_color(0), Color.new(0, 0, 0, 0))
	local numbers = multi:get_buffer()
	T.eq(numbers.n, 60)
	T.eq(numbers[20 + 3], 1, "the origin ends the rows")
	T.eq(numbers[20 + 1], place.basis.y.x, "rows, not columns")
	T.eq(numbers[20 + 14], 0.75)
	T.eq(numbers[40 + 16], 9)
	local other = make("MultiMesh")
	other:set_transform_format(1)
	other:set_use_colors(true)
	other:set_use_custom_data(true)
	other:set_instance_count(3)
	other:set_buffer(numbers)
	T.ok(Transform3D.is_equal_approx(other:get_instance_transform(1), place), "the buffer carries the transform")
	T.eq(other:get_instance_custom_data(2), Color.new(9, 8, 7, 6))
	local before = #H.errors
	multi:set_instance_transform(3, place)
	multi:set_instance_transform(-1, place)
	multi:set_instance_transform_2d(0, Transform2D.IDENTITY)
	T.eq(#H.errors - before, 3, "instances that aren't there and the other kind of transform")
	local copy = multi:duplicate()
	copy:set_instance_transform(1, Transform3D.IDENTITY)
	T.eq(multi:get_instance_transform(1), place, "a copy has instances of its own")
	multi:set_instance_count(1)
	T.eq(multi:get_instance_transform(0).basis.x, V(0, 0, 0), "a new count clears the instances")

	local flat = make("MultiMesh")
	flat:set_instance_count(2)
	flat:set_instance_transform_2d(1, Transform2D.new(V(1, 2, 0), V(3, 4, 0), V(5, 6, 0)))
	local got = {}
	local list = flat:get_buffer()
	for i = 8, 15 do
		table.insert(got, list[i])
	end
	T.eq(table.concat(got, " "), "1 3 0 5 2 4 0 6")
end

T.section("multimesh box")
do
	local multi = make("MultiMesh")
	multi:set_transform_format(1)
	multi:set_instance_count(2)
	T.eq(multi:get_aabb(), AABB.new(), "no mesh")
	local box = make("BoxMesh")
	multi:set_mesh(box)
	multi:set_instance_transform(0, Transform3D.raw(Basis.IDENTITY, V(4, 0, 0)))
	multi:set_instance_transform(1, Transform3D.raw(Basis.from_scale(V(2, 2, 2)), V(0, 0, 0)))
	T.eq(multi:get_aabb(), AABB.raw(V(-1, -1, -1), V(5.5, 2, 2)))
	box:set_size(V(3, 1, 1))
	T.eq(multi:get_aabb(), AABB.raw(V(-3, -1, -1), V(8.5, 2, 2)), "the box follows the mesh")
	local node = make("MultiMeshInstance3D")
	node:set_multimesh(multi)
	T.eq(node:get_aabb(), multi:get_aabb())
	node:free()
end

T.section("the back end's hooks")
do
	local said = {}
	world.changed = function(node, what)
		table.insert(said, node.name .. " " .. what)
	end
	local function heard(): string
		local text = table.concat(said, ", ")
		table.clear(said)
		return text
	end
	local node = make("MeshInstance3D")
	node:set_name("Mesh")
	node:set_mesh(make("BoxMesh"))
	T.eq(heard(), "", "nothing is said outside the tree")
	H.tree.root:add_child(node)
	heard()
	node.mesh:set_size(V(1, 2, 3))
	T.eq(heard(), "Mesh mesh")
	node.mesh:set_size(V(1, 2, 3))
	T.eq(heard(), "", "the same size again")
	node:set_surface_override_material(0, make("StandardMaterial3D"))
	T.eq(heard(), "Mesh materials")
	node:set_skin(make("Skin"))
	T.eq(heard(), "Mesh skin")
	local old = node.mesh
	local mesh = make("ImmediateMesh")
	node:set_mesh(mesh)
	T.eq(heard(), "Mesh mesh")
	old:set_size(V(9, 9, 9))
	T.eq(heard(), "", "a mesh the node no longer has")
	mesh:surface_begin(1)
	mesh:surface_add_vertex(V(0, 0, 0))
	mesh:surface_add_vertex(V(1, 0, 0))
	mesh:surface_end()
	T.eq(heard(), "Mesh mesh")
	mesh:clear_surfaces()
	T.eq(heard(), "Mesh mesh", "cleared, though Godot emits no signal")

	local second = make("MeshInstance3D")
	second:set_name("Second")
	H.tree.root:add_child(second)
	heard()
	second:set_base(node:get_base())
	T.eq(heard(), "Second mesh")
	T.eq(second:get_base(), mesh)
	T.eq(second.mesh, nil, "a base is not a mesh")
	mesh:surface_begin(1)
	mesh:surface_add_vertex(V(0, 0, 0))
	mesh:surface_end()
	local both = heard()
	T.ok(both == "Mesh mesh, Second mesh" or both == "Second mesh, Mesh mesh", both)

	local crowd = make("MultiMeshInstance3D")
	crowd:set_name("Crowd")
	H.tree.root:add_child(crowd)
	heard()
	local multi = make("MultiMesh")
	multi:set_transform_format(1)
	crowd:set_multimesh(multi)
	T.eq(heard(), "Crowd multimesh")
	multi:set_instance_count(5)
	T.eq(heard(), "Crowd multimesh")
	multi:set_instance_transform(0, Transform3D.IDENTITY)
	multi:set_instance_transform(1, Transform3D.IDENTITY)
	T.eq(heard(), "Crowd instances", "said once")
	multi._read = true
	multi:set_instance_transform(2, Transform3D.IDENTITY)
	T.eq(heard(), "Crowd instances", "and again after they were read")
	multi:set_mesh(old)
	T.eq(heard(), "Crowd multimesh")
	old:set_size(V(2, 2, 2))
	T.eq(heard(), "Crowd multimesh", "the mesh of the instances")
	world.changed = nil

	materialWorld.changed = function(material, name)
		table.insert(said, material:get_class() .. " " .. name)
	end
	local shader = make("ShaderMaterial")
	shader:set_shader_parameter("speed", 1)
	shader:set("shader_parameter/speed", 2)
	T.eq(shader:get_shader_parameter("speed"), 2)
	T.eq(shader:get("shader_parameter/speed"), 2)
	T.eq(heard(), "ShaderMaterial speed, ShaderMaterial speed")
	local material = make("StandardMaterial3D")
	material:set("albedo_color", Color.new(1, 0, 0))
	material:set_flag(0, true)
	T.eq(heard(), "StandardMaterial3D albedo_color, StandardMaterial3D no_depth_test")
	materialWorld.changed = nil
	node:free()
	second:free()
	crowd:free()
end

T.section("levels of detail")
do
	local sphere = make("SphereMesh")
	sphere:set_radial_segments(24)
	sphere:set_rings(12)
	local arrays = sphere:get_mesh_arrays()
	local importer = make("ImporterMesh")
	importer:add_surface(3, arrays, Array.new(), nil, nil, "", 0)
	importer:generate_lods(25, 60, Array.new())
	local count = importer:get_surface_lod_count(0)
	T.ok(count >= 2, `{count} levels`)
	local full, last = arrays[12].n, math.huge
	for i = 0, count - 1 do
		local indices = importer:get_surface_lod_indices(0, i)
		T.eq(indices.n % 3, 0)
		T.ok(indices.n < full * 0.75 and indices.n > 0, `level {i} has {indices.n} of {full} indices`)
		T.ok(indices.n < last, "coarser and coarser")
		last = indices.n
		local size = importer:get_surface_lod_size(0, i)
		-- the corners are vertices of the sphere, and the triangles face outwards
		local turned = 0
		for k = 0, indices.n - 3, 3 do
			local a, b, c = arrays[0][indices[k]], arrays[0][indices[k + 1]], arrays[0][indices[k + 2]]
			local n = vector.cross(c - a, b - a)
			if vector.dot(n, a + b + c) <= -1e-6 then
				turned += 1
				print(i, k, a, b, c, n)
			end
		end
		T.eq(turned, 0, `level {i}: triangles turned over`)
		T.ok(size > 0 and size < 1, `level {i} is off by {size}`)
	end
end

T.finish("mesh_nodes_test")
