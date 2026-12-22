extends SceneTree
# Run by tools/models.py on a game's Godot project (godot --headless --path <project> -s <this file> -- <jobs.json>):
# writes every imported model it is given as a text scene or resource that tools/tscn2lua.py can convert. What is
# big in a model goes into files beside the text: the arrays of its meshes, its pictures, its other long arrays.
#
# jobs.json: {"out": "<absolute folder>", "models": ["models/car.glb", ...]} (res-relative paths)
# For a model `rel`, under the folder `out`:
#   <rel>.tscn or <rel>.tres   what load("res://" + rel) gives, saved by Godot as text, but for these of its
#                              resources (a resource that is a file of the project is named by its path, as ever):
#                                - an ArrayMesh is one with no surfaces whose metadata MESH_META says what it held:
#                                    {"data": "<rel>.mesh<N>", "blend_shapes": PackedStringArray,
#                                     "surfaces": [{"primitive", "format", "vertices", "indices", "aabb", "name",
#                                       "material"}]}
#                                - a texture that holds its own picture (an ImageTexture and its like: what an
#                                  importer makes of a picture inside the model) is a texture of the path
#                                  res://<rel>.image<N>.png, a file the project does not have
#                                - a packed array of numbers, vectors or colours of DATA_MIN bytes or more that a
#                                  resource holds as a property (the faces of a collision shape) is empty, and the
#                                  resource's metadata DATA_META says where it is: {"<property>": "<rel>.data<N>"}
#   <rel>.mesh<N>.bin          the arrays of mesh N as Mesh.surface_get_arrays gives them (so with Godot's own decoding
#                              of compressed surfaces), see put_mesh
#   <rel>.image<N>.png         picture N, uncompressed, without mipmaps. Pictures of one model that are equal are one
#   <rel>.data<N>.bin          array N, see put_data
#   <rel>.done.json            {"kind": "scene" | "resource", "meshes": N, "images": N, "arrays": N, "warnings": [...]}
#                              or {"error": "..."}, written last: a model without it was not exported
# Nothing of the project is written.

const MESH_META = "godotblox_mesh"
const MAGIC = "GBM1"
const DATA_META = "godotblox_data"
const DATA_MAGIC = "GBD1"
# Bytes from which an array gets a file of its own
const DATA_MIN = 2048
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
# Resources that are saved as they are, with all they hold
const LEAVES = ["Image", "Animation", "AnimationLibrary", "Skin", "Script", "Font", "AudioStream", "Shader"]
# Textures that hold a picture of their own
const PICTURES = ["ImageTexture", "PortableCompressedTexture2D", "CompressedTexture2D"]

var out_dir := ""
var rel := "" # the model being exported
var stand_ins := {} # ArrayMesh instance id -> the mesh that stands in for it
var searched := {} # Resource instance id -> true
var mesh_count := 0
var pictures := {} # texture instance id -> the texture that stands in for it
var picture_files := {} # what a picture is (its size, format and the hash of its bytes) -> the texture of its file
var image_count := 0
var data_count := 0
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
	pictures.clear()
	picture_files.clear()
	mesh_count = 0
	image_count = 0
	data_count = 0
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
		result = counted("scene") if failed == OK else {"error": "saving failed: %s" % error_string(failed)}
	else:
		var resource: Resource = swapped(loaded, true)
		var failed := ResourceSaver.save(resource, out_dir + "/" + rel + ".tres")
		result = counted("resource") if failed == OK else {"error": "saving failed: %s" % error_string(failed)}
	var done := FileAccess.open(out_dir + "/" + rel + ".done.json", FileAccess.WRITE)
	done.store_string(JSON.stringify(result))
	done.close()


func counted(kind: String) -> Dictionary:
	return {"kind": kind, "meshes": mesh_count, "images": image_count, "arrays": data_count, "warnings": warnings}


func search_node(node: Node) -> void:
	if node is MeshInstance3D and node.has_meta("roblox_mesh"):
		node.mesh = node.get_meta("roblox_mesh")
		node.remove_meta("roblox_mesh")
		if node.has_meta("roblox_transform"):
			node.transform = node.get_meta("roblox_transform")
			node.remove_meta("roblox_transform")
	search(node)
	for child in node.get_children(true):
		search_node(child)


# Every stored property of `object` that holds one of the resources this export replaces, or holds something that
# does, holds what replaces it; and the long arrays of a resource are in files
func search(object: Object) -> void:
	var moved := {}
	for property in object.get_property_list():
		if property.usage & PROPERTY_USAGE_STORAGE == 0 || property.name == "script":
			continue
		if object is Resource && KINDS.get(property.type, 0) != 0 && property.type != TYPE_PACKED_BYTE_ARRAY:
			var file := moved_out(object, property.name)
			if file != "":
				moved[property.name] = file
			continue
		if property.type != TYPE_OBJECT && property.type != TYPE_ARRAY && property.type != TYPE_DICTIONARY:
			continue
		var value = object.get(property.name)
		var with = swapped(value)
		if !is_same(with, value):
			object.set(property.name, with)
	if !moved.is_empty():
		object.set_meta(DATA_META, moved)


# `value` with the resources in it replaced (the same value when none is). `main`: it is the model itself.
func swapped(value, main := false):
	if value is Resource:
		# (a resource that is a file of its own stays in that file: the text names its path)
		if !main && !value.resource_path.is_empty() && !value.resource_path.contains("::"):
			return value
		if value is ArrayMesh:
			return stand_in(value)
		if PICTURES.any(func(kind): return value.is_class(kind)):
			return picture(value)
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


# The texture that stands in for `texture`, which holds a picture of its own: one of the path of that picture's
# file, which the text then names as it names any file of the project
func picture(texture: Texture2D) -> Texture2D:
	var id := texture.get_instance_id()
	if pictures.has(id):
		return pictures[id]
	pictures[id] = texture
	var image := texture.get_image()
	if image == null || image.is_empty():
		warnings.append("a texture without a picture is left as it is")
		return texture
	if image.is_compressed():
		image = image.duplicate()
		var failed := image.decompress()
		if failed != OK:
			warnings.append("a picture in the format %d cannot be read (%s): its texture is left as it is" % [
				image.get_format(), error_string(failed)])
			return texture
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_MD5)
	hashing.update(image.get_data())
	var what := "%d %d %d %s" % [image.get_width(), image.get_height(), image.get_format(), hashing.finish().hex_encode()]
	if !picture_files.has(what):
		var file := "%s.image%d.png" % [rel, image_count]
		var failed := image.save_png(out_dir + "/" + file)
		if failed != OK:
			warnings.append("a picture could not be saved (%s): its texture is left as it is" % error_string(failed))
			return texture
		image_count += 1
		var named := ImageTexture.new()
		named.take_over_path("res://" + file)
		picture_files[what] = named
	pictures[id] = picture_files[what]
	return pictures[id]


# Puts the array that `resource` holds as `property` in a file, if it is long, and returns the file's name ("" when
# the array stays)
func moved_out(resource: Resource, property: String) -> String:
	var array = resource.get(property)
	if !KINDS.has(typeof(array)) || array.is_empty():
		return ""
	var bytes: PackedByteArray = array.to_byte_array()
	if bytes.size() < DATA_MIN:
		return ""
	var none = array.duplicate()
	none.clear()
	resource.set(property, none)
	if !resource.get(property).is_empty():
		return "" # (a class that will not be without it)
	var data := "%s.data%d" % [rel, data_count]
	data_count += 1
	put_data(out_dir + "/" + data + ".bin", typeof(array), array.size(), bytes)
	return data


# The file of one array, little-endian: "GBD1", u8 kind (KINDS), u32 elements, the elements as PackedXArray.to_byte_array
# gives them
func put_data(path: String, type: int, count: int, bytes: PackedByteArray) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(DATA_MAGIC.to_ascii_buffer())
	file.store_8(KINDS[type])
	file.store_32(count)
	file.store_buffer(bytes)
	file.close()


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
			"material": swapped(mesh.surface_get_material(surface)),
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
