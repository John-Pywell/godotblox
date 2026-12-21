extends SceneTree
# Where the particles of CPUParticles3D are, how big, turned and coloured: what the node hands to
# the rendering server after some frames (20 numbers for each particle: three rows of a transform,
# a colour, and its angle, age, frame of the picture and share of the lifetime).

const LOOK_AT := [0, 1, 4, 9, 15, 24]
const SETTINGS := {
	"falling": {gravity = Vector3(1, -9.8, 0), initial_velocity_min = 2.0, initial_velocity_max = 5.0},
	"a cone": {direction = Vector3(1, 2, -1), spread = 30.0, flatness = 0.5, initial_velocity_min = 3.0, initial_velocity_max = 3.0, gravity = Vector3.ZERO},
	"straight up": {direction = Vector3.UP, spread = 20.0, initial_velocity_min = 1.0, initial_velocity_max = 2.0},
	"slowed": {initial_velocity_min = 4.0, initial_velocity_max = 6.0, damping_min = 3.0, damping_max = 20.0, gravity = Vector3.ZERO},
	"pushed": {initial_velocity_min = 1.0, initial_velocity_max = 2.0, linear_accel_min = 1.0, linear_accel_max = 5.0, radial_accel_min = -4.0, radial_accel_max = 4.0,
		tangential_accel_min = 1.0, tangential_accel_max = 6.0},
	"a ball": {emission_shape = 1, emission_sphere_radius = 2.0, initial_velocity_max = 1.0},
	"a shell": {emission_shape = 2, emission_sphere_radius = 2.0},
	"a box": {emission_shape = 3, emission_box_extents = Vector3(1, 2, 3), gravity = Vector3.ZERO},
	"a point": {emission_shape = 5, emission_points = [Vector3(1, 2, 3)], emission_normals = [Vector3(0, 0.6, 0.8)], emission_colors = [Color(0.5, 1, 0.25, 0.5)],
		initial_velocity_min = 2.0, spread = 10.0},
	"a ring": {emission_shape = 6, emission_ring_axis = Vector3(0, 2, 1), emission_ring_radius = 3.0, emission_ring_inner_radius = 1.0, emission_ring_height = 0.5,
		emission_ring_cone_angle = 60.0, gravity = Vector3.ZERO},
	"turning": {angle_min = 10.0, angle_max = 90.0, angular_velocity_min = -200.0, angular_velocity_max = 400.0, particle_flag_rotate_y = true,
		scale_amount_min = 0.5, scale_amount_max = 2.0, anim_offset_max = 0.5, anim_speed_min = 1.0, anim_speed_max = 2.0},
	"pointing": {particle_flag_align_y = true, initial_velocity_min = 2.0, initial_velocity_max = 4.0},
	"flat": {particle_flag_disable_z = true, orbit_velocity_min = 0.1, orbit_velocity_max = 0.5, initial_velocity_max = 3.0, angle_max = 45.0},
	"coloured": {color = Color(0.9, 0.5, 0.25, 0.75), hue_variation_min = -0.5, hue_variation_max = 0.5},
	"uneven": {randomness = 1.0, lifetime_randomness = 0.8, explosiveness = 0.4, initial_velocity_min = 1.0},
	"at once": {explosiveness = 1.0, one_shot = true, initial_velocity_min = 1.0, initial_velocity_max = 2.0},
	"double time": {speed_scale = 2.0, initial_velocity_min = 1.0},
	"in the world": {local_coords = false, initial_velocity_min = 2.0, emission_shape = 3, radial_accel_min = 2.0},
	"whole frames": {fract_delta = false, initial_velocity_min = 2.0},
}

var nodes := {}
var out := {}
var frame := -1


func curve() -> Curve:
	var c := Curve.new()
	c.max_value = 3.0
	c.add_point(Vector2(0, 0.5))
	c.add_point(Vector2(0.4, 3))
	c.add_point(Vector2(1, 0))
	return c


func ramp() -> Gradient:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0, 0.5, 1])
	g.colors = PackedColorArray([Color(1, 0, 0, 1), Color(0, 1, 0.5, 0.5), Color(0, 0, 1, 0)])
	return g


func begin() -> void:
	var all := SETTINGS.duplicate()
	all["on curves"] = {scale_amount_curve = curve(), damping_curve = curve(), damping_min = 1.0, damping_max = 2.0, angle_curve = curve(), angle_min = 30.0,
		initial_velocity_min = 3.0, linear_accel_curve = curve(), linear_accel_min = 1.0}
	all["on ramps"] = {color_ramp = ramp(), color_initial_ramp = ramp(), color = Color(0.5, 1, 1, 1)}
	all["in three curves"] = {split_scale = true, scale_curve_x = curve(), scale_curve_z = curve()}
	for name in all:
		var node := CPUParticles3D.new()
		node.amount = 6
		node.lifetime = 0.3
		node.local_coords = true
		node.use_fixed_seed = true
		node.seed = 1234
		node.position = Vector3(1, 2, 3)
		node.rotation = Vector3(0.5, 1, 0)
		node.scale = Vector3(2, 2, 2)
		for key in all[name]:
			node.set(key, all[name][key])
		root.add_child(node)
		nodes[name] = node
		out[name] = []


func _process(_delta: float) -> bool:
	if frame == 0:
		begin()
	elif LOOK_AT.has(frame - 1):
		RenderingServer.frame_pre_draw.emit() # (nothing is drawn without a window: the nodes hand over their particles here)
		for name in nodes:
			out[name].append(Array(RenderingServer.multimesh_get_buffer(nodes[name].get_base())).map(func(v): return snappedf(v, 0.00001)))
	frame += 1
	if frame <= LOOK_AT[-1] + 1:
		return false
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	file.store_string(JSON.stringify({"frames": LOOK_AT, "buffers": out}, "", true) + "\n")
	file.close()
	return true
