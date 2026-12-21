extends "res://scenario.gd"
# move_and_slide in many places, each in a lane of its own: floors, slopes round the floor angle,
# steps, walls, corners, ceilings, platforms that move, and every property that changes how.

const LANE := 12.0
const DELTA := 1.0 / 60.0
const GRAVITY := 20.0

var lanes := []


func box(size: Vector3) -> BoxShape3D:
	var shape := BoxShape3D.new()
	shape.size = size
	return shape


func capsule(radius := 0.4, height := 1.8) -> CapsuleShape3D:
	var shape := CapsuleShape3D.new()
	shape.radius = radius
	shape.height = height
	return shape


# A body of a lane, given by its middle.
func put(lane: Dictionary, size: Vector3, middle: Vector3, tilt := 0.0, kind = StaticBody3D) -> CollisionObject3D:
	return body(box(size), Transform3D(Basis(Vector3(0, 0, 1), tilt), middle + Vector3(0, 0, lane.z)), 1, kind)


# A slope that starts at the origin of the lane and climbs along x, 10 long.
func slope(lane: Dictionary, degrees: float) -> void:
	var angle := deg_to_rad(degrees)
	var along := Vector3(cos(angle), sin(angle), 0)
	var out_of := Vector3(-sin(angle), cos(angle), 0)
	put(lane, Vector3(10, 1, 6), along * 5 - out_of * 0.5, angle)


# `drive(character, frame)` sets the velocity it wants; gravity is added while in the air.
func lane(name: String, shape: Shape3D, from: Vector3, drive: Callable, change := {}) -> Dictionary:
	var character := CharacterBody3D.new()
	var node := CollisionShape3D.new()
	node.shape = shape
	character.add_child(node)
	var made := {"name": name, "who": character, "drive": drive, "z": lanes.size() * LANE, "trace": [], "gravity": true}
	character.position = from + Vector3(0, 0, made.z)
	character.collision_layer = 2
	for key in change:
		if key == "gravity":
			made.gravity = change[key]
		else:
			character.set(key, change[key])
	tree.root.add_child(character)
	lanes.append(made)
	return made


func walk(x: float, z := 0.0) -> Callable:
	return func(character: CharacterBody3D, _frame: int) -> void:
		character.velocity.x = x
		character.velocity.z = z


func floor_of(made: Dictionary) -> void:
	put(made, Vector3(30, 1, 10), Vector3(0, -0.5, 0))


func play() -> void:
	frames = 80
	var made: Dictionary
	made = lane("flat", capsule(), Vector3(-3, 1.5, 0), walk(4, 1))
	floor_of(made)
	made = lane("box on flat", box(Vector3(0.8, 1.8, 0.8)), Vector3(-3, 1.5, 0), walk(4, 1))
	floor_of(made)
	for degrees in [20.0, 44.0, 45.0, 47.0, 60.0]:
		made = lane("up %d" % degrees, capsule(), Vector3(-1.5, 0.95, 0), walk(4))
		floor_of(made)
		slope(made, degrees)
		made = lane("down %d" % degrees, capsule(), Vector3(5, 5 * tan(deg_to_rad(degrees)) + 1.6, 0), walk(-4))
		floor_of(made)
		slope(made, degrees)
	made = lane("rest on slope", capsule(), Vector3(4, 4 * tan(deg_to_rad(30)) + 1.3, 0), walk(0))
	slope(made, 30)
	made = lane("slides on slope", capsule(), Vector3(4, 4 * tan(deg_to_rad(30)) + 1.3, 0), walk(0), {"floor_stop_on_slope": false})
	slope(made, 30)
	made = lane("constant speed up", capsule(), Vector3(-1.5, 0.95, 0), walk(4), {"floor_constant_speed": true})
	floor_of(made)
	slope(made, 35)
	made = lane("constant speed down", capsule(), Vector3(5, 5 * tan(deg_to_rad(35)) + 1.3, 0), walk(-4), {"floor_constant_speed": true})
	floor_of(made)
	slope(made, 35)
	made = lane("no snap down", capsule(), Vector3(5, 5 * tan(deg_to_rad(20)) + 1.3, 0), walk(-6), {"floor_snap_length": 0.0})
	floor_of(made)
	slope(made, 20)
	made = lane("long snap over edge", capsule(), Vector3(-1, 1.4, 0), walk(3), {"floor_snap_length": 0.6})
	put(made, Vector3(4, 1, 4), Vector3(-1, 0, 0))
	put(made, Vector3(8, 1, 4), Vector3(4, -0.4, 0))
	made = lane("steeper limit", capsule(), Vector3(-1.5, 0.95, 0), walk(4), {"floor_max_angle": deg_to_rad(65)})
	floor_of(made)
	slope(made, 60)
	made = lane("shallower limit", capsule(), Vector3(-1.5, 0.95, 0), walk(4), {"floor_max_angle": deg_to_rad(10)})
	floor_of(made)
	slope(made, 20)
	for height in [0.05, 0.2, 0.5]:
		made = lane("step of %.2f" % height, capsule(), Vector3(-1.5, 0.95, 0), walk(4))
		floor_of(made)
		put(made, Vector3(6, height, 6), Vector3(3, height / 2, 0))
	made = lane("step for a box", box(Vector3(0.8, 1.8, 0.8)), Vector3(-1.5, 0.95, 0), walk(4))
	floor_of(made)
	put(made, Vector3(6, 0.1, 6), Vector3(3, 0.05, 0))
	made = lane("wall ahead", capsule(), Vector3(-1.5, 0.95, 0), walk(4))
	floor_of(made)
	put(made, Vector3(1, 4, 6), Vector3(1, 2, 0))
	made = lane("wall aslant", capsule(), Vector3(-1.5, 0.95, -2), walk(4, 2))
	floor_of(made)
	put(made, Vector3(1, 4, 8), Vector3(1, 2, 0))
	made = lane("wall nearly ahead", capsule(), Vector3(-1.5, 0.95, -1), walk(4, 0.7))
	floor_of(made)
	put(made, Vector3(1, 4, 8), Vector3(1, 2, 0))
	made = lane("wall, any angle slides", capsule(), Vector3(-1.5, 0.95, -1), walk(4, 0.7), {"wall_min_slide_angle": 0.0})
	floor_of(made)
	put(made, Vector3(1, 4, 8), Vector3(1, 2, 0))
	made = lane("leaning wall", capsule(), Vector3(-1.5, 0.95, 0), walk(4, 1))
	floor_of(made)
	put(made, Vector3(1, 6, 8), Vector3(2, 2, 0), -0.4)
	made = lane("leaning wall climbed", capsule(), Vector3(-1.5, 0.95, 0), walk(4, 1), {"floor_block_on_wall": false})
	floor_of(made)
	put(made, Vector3(1, 6, 8), Vector3(2, 2, 0), -0.4)
	made = lane("corner", capsule(), Vector3(-1.5, 0.95, -1), walk(4, 3))
	floor_of(made)
	put(made, Vector3(1, 4, 8), Vector3(1, 2, 0))
	put(made, Vector3(8, 4, 1), Vector3(-1, 2, 1.5))
	made = lane("falls along a wall", capsule(), Vector3(-0.2, 6, 0), walk(3))
	floor_of(made)
	put(made, Vector3(1, 12, 6), Vector3(1, 6, 0))
	made = lane("between leaning walls", capsule(), Vector3(0, 3, 0), walk(0))
	put(made, Vector3(1, 6, 6), Vector3(1.6, 2, 0), -0.35)
	put(made, Vector3(1, 6, 6), Vector3(-1.6, 2, 0), 0.35)
	var jump := func(character: CharacterBody3D, frame: int) -> void:
		character.velocity.x = 2
		if frame == 15:
			character.velocity.y = 9
	made = lane("ceiling", capsule(), Vector3(-1.5, 0.95, 0), jump)
	floor_of(made)
	put(made, Vector3(10, 1, 6), Vector3(0, 3.3, 0))
	made = lane("ceiling, no slide", capsule(), Vector3(-1.5, 0.95, 0), jump, {"slide_on_ceiling": false})
	floor_of(made)
	put(made, Vector3(10, 1, 6), Vector3(0, 3.3, 0))
	made = lane("leaning ceiling", capsule(), Vector3(-1.5, 0.95, 0), jump)
	floor_of(made)
	put(made, Vector3(10, 1, 6), Vector3(0, 3.6, 0), 0.4)
	# Platforms.
	var leave := func(character: CharacterBody3D, frame: int) -> void:
		if frame == 40:
			character.velocity.y = 6
	for mode in [CharacterBody3D.PLATFORM_ON_LEAVE_ADD_VELOCITY, CharacterBody3D.PLATFORM_ON_LEAVE_ADD_UPWARD_VELOCITY, CharacterBody3D.PLATFORM_ON_LEAVE_DO_NOTHING]:
		made = lane("platform sideways, leave %d" % mode, capsule(), Vector3(0, 1.5, 0), leave, {"platform_on_leave": mode})
		made.platform = put(made, Vector3(4, 0.5, 4), Vector3.ZERO, 0, AnimatableBody3D)
		made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(), Vector3(sin(frame * 0.05) * 2, 0, 0))
		made = lane("platform down, leave %d" % mode, capsule(), Vector3(0, 1.5, 0), leave, {"platform_on_leave": mode})
		made.platform = put(made, Vector3(4, 0.5, 4), Vector3.ZERO, 0, AnimatableBody3D)
		made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(), Vector3(0, -frame * 0.03, 0))
	made = lane("platform up", capsule(), Vector3(0, 1.5, 0), walk(0.5))
	made.platform = put(made, Vector3(4, 0.5, 4), Vector3.ZERO, 0, AnimatableBody3D)
	made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(), Vector3(0, frame * 0.03, 0))
	made = lane("platform turns", capsule(), Vector3(1, 1.5, 0.5), walk(0))
	made.platform = put(made, Vector3(4, 0.5, 4), Vector3.ZERO, 0, AnimatableBody3D)
	made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(Vector3.UP, frame * 0.03), Vector3.ZERO)
	made = lane("platform ignored", capsule(), Vector3(0, 1.5, 0), walk(0), {"platform_floor_layers": 4})
	made.platform = put(made, Vector3(4, 0.5, 4), Vector3.ZERO, 0, AnimatableBody3D)
	made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(), Vector3(frame * 0.02, 0, 0))
	made = lane("pushed by a wall", capsule(), Vector3(0, 0.95, 0), walk(0))
	floor_of(made)
	made.platform = put(made, Vector3(1, 4, 4), Vector3(-2, 2.1, 0), 0, AnimatableBody3D)
	made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(), Vector3(-2 + frame * 0.04, 2.1, 0))
	made = lane("ceiling comes down", capsule(), Vector3(0, 0.95, 0), jump)
	floor_of(made)
	made.platform = put(made, Vector3(8, 1, 4), Vector3(0, 4, 0), 0, AnimatableBody3D)
	made.path = func(frame: int) -> Transform3D: return Transform3D(Basis(), Vector3(0, 4 - frame * 0.02, 0))
	made = lane("conveyor", capsule(), Vector3(-1, 1.5, 0), walk(0))
	var belt: StaticBody3D = put(made, Vector3(8, 0.5, 4), Vector3.ZERO)
	belt.constant_linear_velocity = Vector3(1.5, 0, 0.5)
	made = lane("turntable", capsule(), Vector3(1, 1.5, 0), walk(0))
	belt = put(made, Vector3(8, 0.5, 4), Vector3.ZERO)
	belt.constant_angular_velocity = Vector3(0, 0.8, 0)
	# Floating.
	for angle in [0.1, 0.5, 1.2]:
		made = lane("floats at %.1f" % angle, capsule(), Vector3(-1.5, 0, 0), walk(4 * cos(angle), 4 * sin(angle)),
			{"motion_mode": CharacterBody3D.MOTION_MODE_FLOATING, "gravity": false})
		put(made, Vector3(1, 4, 8), Vector3(1, 0, 0))
	made = lane("floats into a corner", capsule(), Vector3(-1.5, 0, 0), walk(3, 3),
		{"motion_mode": CharacterBody3D.MOTION_MODE_FLOATING, "gravity": false})
	put(made, Vector3(1, 4, 8), Vector3(1, 0, 0))
	put(made, Vector3(8, 4, 1), Vector3(-1, 0, 2))
	# Which way is up, how careful, how often.
	made = lane("up is x", box(Vector3(1.8, 0.8, 0.8)), Vector3(1.5, 0, 0), walk(-3, 1), {"up_direction": Vector3(2, 0, 0), "gravity": false})
	put(made, Vector3(1, 8, 8), Vector3(-0.5, 0, 0))
	made = lane("wide margin", capsule(), Vector3(-1.5, 0.95, 0), walk(4, 1), {"safe_margin": 0.08})
	floor_of(made)
	put(made, Vector3(1, 4, 6), Vector3(1, 2, 0))
	made = lane("one slide", capsule(), Vector3(-1.5, 0.95, -2), walk(4, 2), {"max_slides": 1})
	floor_of(made)
	put(made, Vector3(1, 4, 8), Vector3(1, 2, 0))
	made = lane("locked axis", capsule(), Vector3(-1.5, 0.95, 0), walk(4, 2), {"axis_lock_linear_z": true})
	floor_of(made)
	made = lane("mesh floor", capsule(), Vector3(-1.8, 2.5, 0), walk(2))
	body(surfaces().concave, Transform3D(Basis.from_scale(Vector3(2, 1, 2)), Vector3(0, 0, made.z)))
	made = lane("height map", box(Vector3(0.6, 1, 0.6)), Vector3(-1.8, 2.5, 0), walk(2))
	body(surfaces().heights, Transform3D(Basis(), Vector3(0, 0, made.z)))
	# Legs that are a ray.
	var ray := SeparationRayShape3D.new()
	ray.length = 1.2
	made = lane("ray legs", capsule(0.4, 1.0), Vector3(-2, 1.6, 0), walk(3))
	var legs := CollisionShape3D.new()
	legs.shape = ray
	legs.rotation.x = PI / 2
	made.who.add_child(legs)
	floor_of(made)
	put(made, Vector3(6, 0.3, 6), Vector3(3, 0.15, 0))
	made = lane("ray legs down a step", capsule(0.4, 1.0), Vector3(-1.5, 1.9, 0), walk(3), {"floor_snap_length": 0.4})
	legs = legs.duplicate()
	made.who.add_child(legs)
	floor_of(made)
	put(made, Vector3(3, 0.3, 6), Vector3(-1.5, 0.15, 0))
	# Two walls that meet at a sharp angle.
	made = lane("sharp corner", capsule(), Vector3(-2.5, 0.95, 0), walk(5, 0.3))
	floor_of(made)
	for side in [-1, 1]:
		body(box(Vector3(6, 4, 1)), Transform3D(Basis(Vector3.UP, side * 0.6), Vector3(0, 2, side * 1.6 + made.z)))


func step(frame: int) -> void:
	for made in lanes:
		if made.has("platform"):
			var place: Transform3D = made.path.call(frame)
			place.origin.z += made.z
			made.platform.global_transform = place
		var character: CharacterBody3D = made.who
		made.drive.call(character, frame)
		if made.gravity and not character.is_on_floor():
			character.velocity += Vector3.DOWN * GRAVITY * DELTA
		var moved := character.move_and_slide()
		var state := int(character.is_on_floor()) + int(character.is_on_wall()) * 2 + int(character.is_on_ceiling()) * 4 + int(moved) * 8
		var only := int(character.is_on_floor_only()) + int(character.is_on_wall_only()) * 2 + int(character.is_on_ceiling_only()) * 4
		var last := character.get_last_slide_collision()
		var normals := []
		for i in character.get_slide_collision_count():
			var collision := character.get_slide_collision(i)
			for k in collision.get_collision_count():
				normals.append(collision.get_normal(k))
		if frame % 4 == 0 or frame < 6:
			made.trace.append([frame, character.position - Vector3(0, 0, made.z), character.velocity, state, only, character.get_slide_collision_count(),
				character.get_floor_normal(), character.get_wall_normal(), character.get_last_motion(), character.get_real_velocity(),
				character.get_position_delta(), character.get_platform_velocity(), character.get_platform_angular_velocity(),
				{"any order": normals}, last.get_collider() == made.get("platform") if last else null])
	if frame == frames:
		for made in lanes:
			out[made.name] = made.trace
