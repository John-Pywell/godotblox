extends SceneTree
# Records what Godot's Node3D and Camera3D do, for tests/node3d/node3d_test.luau: scripted
# changes to small trees of nodes, with the transforms they give.

const VIEW := Vector2i(640, 360)
const SCENARIOS := ["hierarchy", "euler", "order", "moves", "looks", "globals", "top_level", "visibility",
	"perspective", "keep_width", "orthogonal", "frustum", "offsets", "current"]


# (In the first frame: nodes added before it aren't inside the tree yet.)
func _process(_delta: float) -> bool:
	var out := {}
	for scenario in SCENARIOS:
		out[scenario] = call(scenario)
	var args := OS.get_cmdline_user_args()
	var file := FileAccess.open(args[args.size() - 1], FileAccess.WRITE)
	file.store_string(JSON.stringify(out, "\t"))
	file.close()
	return true


func v(value: Vector3) -> Array:
	return [value.x, value.y, value.z]


func t(value: Transform3D) -> Array:
	return v(value.basis.x) + v(value.basis.y) + v(value.basis.z) + v(value.origin)


func make(parent: Node, position := Vector3.ZERO, rotation := Vector3.ZERO, scale := Vector3.ONE) -> Node3D:
	var node := Node3D.new()
	node.position = position
	node.rotation = rotation
	node.scale = scale
	parent.add_child(node)
	return node


func hierarchy() -> Array:
	var a := make(root, Vector3(1, 2, 3), Vector3(0.3, -0.7, 1.9), Vector3(2, 0.5, 1.5))
	var b := make(a, Vector3(-4, 0.5, 2), Vector3(-1.1, 0.2, 0.4), Vector3(1, 3, 1))
	var c := make(b, Vector3(0.25, -6, 1), Vector3(2.5, 2.5, -0.6))
	var out := [t(a.transform), t(a.global_transform), t(b.global_transform), t(c.global_transform), v(c.global_position),
		v(c.to_local(Vector3(3, -2, 5))), v(c.to_global(Vector3(3, -2, 5))), v(c.global_rotation), t(Transform3D(c.global_basis, Vector3.ZERO))]
	a.position = Vector3(-7, 0, 1)
	out.append(t(c.global_transform))
	b.rotation.y += 1.0
	out.append(t(c.global_transform))
	return out


func euler() -> Array:
	var a := make(root)
	var out := []
	a.rotation = Vector3(0.4, 7.0, -3.5)
	out.append([v(a.rotation), v(a.scale), t(a.transform)])
	a.scale = Vector3(-1, 2, 3)
	out.append([v(a.rotation), v(a.scale), t(a.transform)])
	a.basis = Basis(Vector3(1, 2, -1).normalized(), 2.2).scaled(Vector3(1, 2, 0.5))
	out.append([v(a.rotation), v(a.scale), t(a.transform)])
	a.rotation.x = 0.1
	out.append([v(a.rotation), v(a.scale), t(a.transform)])
	a.quaternion = Quaternion(Vector3(0, 1, 1).normalized(), -1.3)
	out.append([v(a.rotation), v(a.scale), t(a.transform), [a.quaternion.x, a.quaternion.y, a.quaternion.z, a.quaternion.w]])
	a.rotation_degrees = Vector3(90, 45, -30)
	out.append([v(a.rotation), v(a.rotation_degrees), t(a.transform)])
	a.transform = Transform3D(Basis.from_euler(Vector3(1, 2, 3)).scaled(Vector3(-2, 1, 1)), Vector3(5, 6, 7))
	out.append([v(a.rotation), v(a.scale), v(a.position)])
	a.scale = Vector3(1, 1, 1)
	out.append([v(a.rotation), t(a.transform)])
	return out


func order() -> Array:
	var a := make(root)
	var out := []
	for order in 6:
		a.rotation_order = order
		a.rotation = Vector3(0.5, -1.2, 2.0)
		out.append(t(a.transform))
	a.rotation_order = EULER_ORDER_XYZ
	out.append(v(a.rotation))
	a.basis = Basis(Vector3(1, 1, 0).normalized(), 1.0)
	a.rotation_order = EULER_ORDER_ZXY
	out.append(v(a.rotation))
	return out


func moves() -> Array:
	var p := make(root, Vector3(1, 1, 1), Vector3(0.2, 0.4, 0.6), Vector3(1, 2, 1))
	var a := make(p, Vector3(2, 0, -1), Vector3(-0.5, 0.3, 0.9), Vector3(1.5, 1, 0.75))
	var out := []
	a.rotate(Vector3(1, 2, 3).normalized(), 0.7)
	out.append(t(a.transform))
	a.rotate_x(0.3)
	a.rotate_y(-0.6)
	a.rotate_z(1.1)
	out.append(t(a.transform))
	a.rotate_object_local(Vector3(0, 0, 1), 0.8)
	out.append(t(a.transform))
	a.translate(Vector3(1, 2, 3))
	out.append(t(a.transform))
	a.translate_object_local(Vector3(-1, 0.5, 2))
	out.append(t(a.transform))
	a.scale_object_local(Vector3(2, 1, 0.5))
	out.append(t(a.transform))
	a.global_rotate(Vector3(0, 1, 0), 0.9)
	out.append(t(a.transform))
	a.global_scale(Vector3(1, 2, 3))
	out.append(t(a.transform))
	a.global_translate(Vector3(4, 5, 6))
	out.append(t(a.transform))
	a.orthonormalize()
	out.append(t(a.transform))
	a.set_identity()
	out.append(t(a.transform))
	return out


func looks() -> Array:
	var p := make(root, Vector3(1, 1, 1), Vector3(0.2, 0.4, 0.6))
	var a := make(p, Vector3(2, 0, -1), Vector3.ZERO, Vector3(1, 2, 3))
	var out := []
	a.look_at(Vector3(10, 4, -3))
	out.append([t(a.global_transform), v(a.scale)])
	a.look_at(Vector3(-2, 0, 8), Vector3(0, 0, 1))
	out.append([t(a.global_transform), v(a.scale)])
	a.look_at(Vector3(5, 5, 5), Vector3.UP, true)
	out.append([t(a.global_transform), v(a.scale)])
	a.look_at_from_position(Vector3(0, 3, 0), Vector3(1, 3, 1))
	out.append([t(a.global_transform), t(a.transform)])
	return out


func globals() -> Array:
	var p := make(root, Vector3(1, -2, 3), Vector3(0.9, 0.1, -0.4), Vector3(2, 2, 0.5))
	var a := make(p, Vector3(1, 1, 1), Vector3(0.1, 0.2, 0.3))
	var out := []
	a.global_position = Vector3(5, 5, 5)
	out.append(t(a.transform))
	a.global_basis = Basis(Vector3(0, 1, 0), 1.0)
	out.append(t(a.transform))
	a.global_rotation = Vector3(0.5, 0.25, -0.75)
	out.append([t(a.transform), v(a.global_rotation)])
	a.global_rotation_degrees = Vector3(10, 20, 30)
	out.append([t(a.transform), v(a.global_rotation_degrees)])
	a.global_transform = Transform3D(Basis(Vector3(1, 0, 0), 0.5), Vector3(-1, -1, -1))
	out.append([t(a.transform), v(a.rotation), v(a.scale)])
	return out


func top_level() -> Array:
	var p := make(root, Vector3(1, -2, 3), Vector3(0.9, 0.1, -0.4), Vector3(2, 2, 0.5))
	var a := make(p, Vector3(1, 1, 1), Vector3(0.1, 0.2, 0.3))
	var b := make(a, Vector3(0, 2, 0))
	var out := [t(b.global_transform)]
	a.top_level = true
	out.append([t(a.transform), t(a.global_transform), t(b.global_transform)])
	p.position = Vector3(9, 9, 9)
	out.append([t(a.global_transform), t(b.global_transform)])
	a.top_level = false
	out.append([t(a.transform), t(a.global_transform), t(b.global_transform)])
	return out


func visibility() -> Array:
	var p := make(root)
	var a := make(p)
	var b := make(a)
	var marks := []
	a.visibility_changed.connect(func(): marks.append("a"))
	b.visibility_changed.connect(func(): marks.append("b"))
	var out := []
	p.visible = false
	out.append([a.visible, a.is_visible_in_tree(), b.is_visible_in_tree(), marks.duplicate()])
	a.visible = false
	out.append([a.is_visible_in_tree(), marks.duplicate()])
	p.visible = true
	out.append([a.is_visible_in_tree(), b.is_visible_in_tree(), marks.duplicate()])
	a.show()
	out.append([b.is_visible_in_tree(), marks.duplicate()])
	a.show()
	b.hide()
	out.append([b.is_visible_in_tree(), marks.duplicate()])
	return out


func view() -> SubViewport:
	var port := SubViewport.new()
	port.size = VIEW
	root.add_child(port)
	return port


const POINTS := [Vector3(0, 0, -5), Vector3(2, 1, -8), Vector3(-30, 4, -20), Vector3(1, 1, 6), Vector3(0.5, -0.25, -0.01),
	Vector3(100, 0, -3000), Vector3(0, 900, -4500), Vector3(3, 3, 3)]
const SPOTS := [Vector2(0, 0), Vector2(320, 180), Vector2(640, 360), Vector2(100, 300), Vector2(-50, 700)]


func shoot(camera: Camera3D) -> Array:
	var out := []
	for point in POINTS:
		var world: Vector3 = camera.global_transform * point
		var on := camera.unproject_position(world)
		out.append([[on.x, on.y], camera.is_position_behind(world), camera.is_position_in_frustum(world)])
	for spot in SPOTS:
		out.append([v(camera.project_ray_normal(spot)), v(camera.project_ray_origin(spot)), v(camera.project_local_ray_normal(spot)),
			v(camera.project_position(spot, 7.5)), v(camera.project_position(spot, 0.0))])
	var planes := []
	for plane in camera.get_frustum():
		planes.append([plane.normal.x, plane.normal.y, plane.normal.z, plane.d])
	out.append(planes)
	out.append(t(camera.get_camera_transform()))
	return out


func camera_in(port: SubViewport) -> Camera3D:
	var camera := Camera3D.new()
	camera.position = Vector3(3, 2, -4)
	camera.rotation = Vector3(-0.3, 2.2, 0.1)
	port.add_child(camera)
	return camera


func perspective() -> Array:
	var camera := camera_in(view())
	var out := [shoot(camera)]
	camera.fov = 40.0
	camera.near = 0.5
	camera.far = 120.0
	out.append(shoot(camera))
	camera.scale = Vector3(2, 3, 0.5)
	out.append(shoot(camera))
	return out


func keep_width() -> Array:
	var camera := camera_in(view())
	camera.keep_aspect = Camera3D.KEEP_WIDTH
	camera.fov = 100.0
	return shoot(camera)


func orthogonal() -> Array:
	var camera := camera_in(view())
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 12.0
	var out := [shoot(camera)]
	camera.keep_aspect = Camera3D.KEEP_WIDTH
	out.append(shoot(camera))
	return out


func frustum() -> Array:
	var camera := camera_in(view())
	camera.set_frustum(0.4, Vector2(0.1, 0.35), 0.5, 120.0)
	var out := [shoot(camera)]
	camera.keep_aspect = Camera3D.KEEP_WIDTH
	out.append(shoot(camera))
	return out


func offsets() -> Array:
	var camera := camera_in(view())
	camera.h_offset = 1.5
	camera.v_offset = -0.75
	return shoot(camera)


func current() -> Array:
	var port := view()
	var out := []
	var a := Camera3D.new()
	var b := Camera3D.new()
	var c := Camera3D.new()
	out.append([port.get_camera_3d() == null, a.current])
	port.add_child(a)
	port.add_child(b)
	out.append([port.get_camera_3d() == a, a.current, b.current, a.is_current()])
	b.make_current()
	out.append([port.get_camera_3d() == b, a.current, b.current])
	c.current = true
	out.append([c.current, c.is_current()])
	port.add_child(c)
	out.append([port.get_camera_3d() == c, b.current])
	c.clear_current()
	out.append([port.get_camera_3d() == a, port.get_camera_3d() == b, c.current])
	var now := port.get_camera_3d()
	port.remove_child(now)
	out.append([port.get_camera_3d() == a, port.get_camera_3d() == b, port.get_camera_3d() == c, now.current])
	now = port.get_camera_3d()
	now.clear_current(false)
	out.append([port.get_camera_3d() == null])
	now.current = true
	out.append([port.get_camera_3d() == now])
	return out
