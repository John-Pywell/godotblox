extends SceneTree
# Run by tools/models.py on a game's Godot project (godot --headless --path <project> -s <this file> -- <jobs.json>):
# writes every imported model it is given as a text scene or resource that tools/tscn2lua.py can convert, with the
# arrays of its meshes beside it.
#
# jobs.json: {"out": "<absolute folder>", "models": ["models/car.glb", ...]} (res-relative paths)
# For a model `rel`, under the folder `out`:
#   <rel>.tscn or <rel>.tres   what load("res://" + rel) gives, saved by Godot as text. Every ArrayMesh in it is one
#                              with no surfaces whose metadata MESH_META says what it held:
#                                {"data": "<rel>.mesh<N>", "blend_shapes": PackedStringArray,
#                                 "surfaces": [{"primitive", "format", "vertices", "indices", "aabb", "name", "material"}]}
#   <rel>.mesh<N>.bin          the arrays of mesh N as Mesh.surface_get_arrays gives them (so with Godot's own decoding
#                              of compressed surfaces), see put_mesh
#   <rel>.done.json            {"kind": "scene" | "resource", "meshes": N, "warnings": [...]} or {"error": "..."},
#                              written last: a model without it was not exported
# Nothing of the project is written.

const MESH_META = "godotblox_mesh"
const MAGIC = "GBM1"
# The kinds of array in a .bin file: the number written before each
const KINDS = {
	TYPE_NIL: 0,
	TYPE_PACKED_VECTOR3_ARRAY: 1,
	TYPE_PACKED_VECTOR2_ARRAY: 2,
	TYPE_PACKED_COLOR_ARRAY: 3,
	TYPE_PACKED_FLOAT32_ARRAY: 4,
	TYPE_PACKED_INT32_ARRAY: 5,
	TYPE_PACKED_BYTE_ARRAY: 6,
	TYPE_PACKED_FLOAT64_ARRAY: 7,
	TYPE_PACKED_VECTOR4_ARRAY: 8,
}
# Resources that hold no mesh: they are not searched for one
const LEAVES = ["Texture", "Image", "Material", "Animation", "AnimationLibrary", "Skin", "Shape3D", "Script", "Font",
	"AudioStream", "Shader"]

var out_dir := ""
var rel := "" # the model being exported
var stand_ins := {} # ArrayMesh instance id -> the mesh that stands in for it
var searched := {} # Resource instance id -> true
var mesh_count := 0
var warnings: Array[String] = []


func _initialize() -> void:
	var arguments := OS.get_cmdline_user_args()
	if arguments.is_empty():
		push_error("models_export.gd: no jobs file given")
		quit(1)
		return
	var jobs = JSON.parse_string(FileAccess.get_file_as_string(arguments[0]))
	out_dir = str(jobs.out)
	for model in jobs.models:
		export(str(model))
	quit(0)


func export(model: String) -> void:
	rel = model
	stand_ins.clear()
	searched.clear()
	mesh_count = 0
	warnings.clear()
	DirAccess.make_dir_recursive_absolute((out_dir + "/" + rel).get_base_dir())
	var loaded := load("res://" + rel)
	var result := {}
	if loaded == null:
		result = {"error": "Godot could not load it"}
	elif loaded is PackedScene:
		var root: Node = loaded.instantiate()
		search_node(root)
		var packed := PackedScene.new()
		var failed := packed.pack(root)
		if failed == OK:
			failed = ResourceSaver.save(packed, out_dir + "/" + rel + ".tscn")
		root.free()
		result = {"kind": "scene", "meshes": mesh_count, "warnings": warnings} if failed == OK else {"error": "saving failed: %s" % error_string(failed)}
	else:
		var resource: Resource = swapped(loaded)
		var failed := ResourceSaver.save(resource, out_dir + "/" + rel + ".tres")
		result = {"kind": "resource", "meshes": mesh_count, "warnings": warnings} if failed == OK else {"error": "saving failed: %s" % error_string(failed)}
	var done := FileAccess.open(out_dir + "/" + rel + ".done.json", FileAccess.WRITE)
	done.store_string(JSON.stringify(result))
	done.close()


func search_node(node: Node) -> void:
	search(node)
	for child in node.get_children(true):
		search_node(child)


# Every stored property of `object` that holds an ArrayMesh, or holds something that does, holds its stand-in
func search(object: Object) -> void:
	for property in object.get_property_list():
		if property.usage & PROPERTY_USAGE_STORAGE == 0 || property.name == "script":
			continue
		if property.type != TYPE_OBJECT && property.type != TYPE_ARRAY && property.type != TYPE_DICTIONARY:
			continue
		var value = object.get(property.name)
		var with = swapped(value)
		if !is_same(with, value):
			object.set(property.name, with)


# `value` with the ArrayMeshes in it replaced (the same value when it holds none)
func swapped(value):
	if value is ArrayMesh:
		return stand_in(value)
	if value is Resource:
		if !searched.has(value.get_instance_id()) && !LEAVES.any(func(leaf): return value.is_class(leaf)):
			searched[value.get_instance_id()] = true
			search(value)
		return value
	if value is Array:
		for i in value.size():
			var with = swapped(value[i])
			if !is_same(with, value[i]):
				value[i] = with
	elif value is Dictionary:
		for key in value:
			var with = swapped(value[key])
			if !is_same(with, value[key]):
				value[key] = with
	return value


# The mesh that stands in for `mesh` in the text file: no surfaces, what it held in its metadata, its arrays in a file
func stand_in(mesh: ArrayMesh) -> ArrayMesh:
	var id := mesh.get_instance_id()
	if stand_ins.has(id):
		return stand_ins[id]
	var data := "%s.mesh%d" % [rel, mesh_count]
	mesh_count += 1
	var surfaces := []
	for surface in mesh.get_surface_count():
		surfaces.append({
			"primitive": mesh.surface_get_primitive_type(surface),
			"format": mesh.surface_get_format(surface),
			"vertices": mesh.surface_get_array_len(surface),
			"indices": mesh.surface_get_array_index_len(surface),
			"aabb": RenderingServer.mesh_get_surface(mesh.get_rid(), surface).aabb,
			"name": mesh.surface_get_name(surface),
			"material": mesh.surface_get_material(surface),
		})
	var blend_shapes := PackedStringArray()
	for shape in mesh.get_blend_shape_count():
		blend_shapes.append(mesh.get_blend_shape_name(shape))
	put_mesh(mesh, out_dir + "/" + data + ".bin")
	var empty := ArrayMesh.new()
	empty.resource_name = mesh.resource_name
	empty.custom_aabb = mesh.custom_aabb
	empty.blend_shape_mode = mesh.blend_shape_mode
	empty.set_meta(MESH_META, {"data": data, "blend_shapes": blend_shapes, "surfaces": surfaces})
	stand_ins[id] = empty
	return empty


# The file of a mesh's arrays, little-endian:
#   "GBM1", u32 surfaces, then for each surface: its Mesh.ARRAY_MAX arrays, u32 blend shapes, and for each blend shape
#   its Mesh.ARRAY_MAX arrays.
#   An array: u8 kind (KINDS; 0: none, and nothing follows), u32 elements, the elements as PackedXArray.to_byte_array
#   gives them (a Vector3 is three 32-bit floats, a Color four).
func put_mesh(mesh: ArrayMesh, path: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(MAGIC.to_ascii_buffer())
	file.store_32(mesh.get_surface_count())
	for surface in mesh.get_surface_count():
		put_arrays(file, mesh.surface_get_arrays(surface))
		var shapes := mesh.surface_get_blend_shape_arrays(surface)
		file.store_32(shapes.size())
		for shape in shapes:
			put_arrays(file, shape)
	file.close()


func put_arrays(file: FileAccess, arrays: Array) -> void:
	for slot in Mesh.ARRAY_MAX:
		var array = arrays[slot] if slot < arrays.size() else null
		if !KINDS.has(typeof(array)):
			warnings.append("an array of type %d in slot %d is left out" % [typeof(array), slot])
			array = null
		file.store_8(KINDS[typeof(array)])
		if array != null:
			file.store_32(array.size())
			file.store_buffer(array if array is PackedByteArray else array.to_byte_array())
