extends SceneTree
# Reference data for tests/physics/physics_ref_test.luau, produced by Godot 4.5.1 in a scratch
# project (see make_scratch.py; never run this against the game project):
#     Godot_console --headless --path <scratch> -s gen_physics_ref.gd -- <scenarios.json> <out.json>
# Records made after a scenario's last frame (cleanup) are dropped.
# Interprets tests/physics/ref/scenarios.json exactly like the Luau replay does.

var scenarios
var out := {}

class Driver extends Node2D:
	var sc
	var nodes := {}
	var frame := 0
	var records := []
	var done := false

	func v2(a) -> Vector2:
		return Vector2(a[0], a[1])

	func conv(v):
		if v is Array and v.size() == 2 and (v[0] is float or v[0] is int):
			return Vector2(v[0], v[1])
		return v

	func nm(o) -> String:
		if o == null:
			return ""
		return String(o.name)

	func make_shape(s):
		match s.kind:
			"rect":
				var r = RectangleShape2D.new()
				r.size = v2(s.size)
				return r
			"circle":
				var c = CircleShape2D.new()
				c.radius = s.r
				return c
			"capsule":
				var c = CapsuleShape2D.new()
				c.radius = s.r
				c.height = s.h
				return c
			"segment":
				var g = SegmentShape2D.new()
				g.a = v2(s.a)
				g.b = v2(s.b)
				return g
			"convex":
				var p = ConvexPolygonShape2D.new()
				var pts = PackedVector2Array()
				for q in s.points:
					pts.append(v2(q))
				p.points = pts
				return p
		return null

	func rec(arr):
		if not done:
			records.append(arr)

	func excl(st) -> Array[RID]:
		var out: Array[RID] = []
		for n in st.get("exclude", []):
			out.append(nodes[n].get_rid())
		return out

	func shape_params(st) -> PhysicsShapeQueryParameters2D:
		var p = PhysicsShapeQueryParameters2D.new()
		p.shape = make_shape(st.shape)
		p.transform = Transform2D(st.get("rot", 0.0), v2(st.at))
		p.motion = v2(st.get("motion", [0, 0]))
		p.collision_mask = int(st.get("mask", 0xFFFFFFFF))
		p.collide_with_areas = st.get("areas", false)
		p.exclude = excl(st)
		return p

	func run_step(st, delta):
		var op = st.op
		var n = nodes.get(st.get("node", ""), null)
		var dss = get_world_2d().direct_space_state
		match op:
			"slide":
				if st.has("vel"):
					n.velocity = v2(st.vel)
				if st.has("gravity"):
					n.velocity.y += st.gravity * delta
				if st.has("xvel"):
					n.velocity.x = st.xvel
				n.move_and_slide()
				var gp = n.global_position
				var fnv = n.get_floor_normal()
				var wn = n.get_wall_normal()
				var rv = n.get_real_velocity()
				rec([frame, "slide", nm(n), gp.x, gp.y, n.velocity.x, n.velocity.y, int(n.is_on_floor()), int(n.is_on_wall()), int(n.is_on_ceiling()), n.get_slide_collision_count(), fnv.x, fnv.y, wn.x, wn.y, rv.x, rv.y])
			"setvel":
				n.velocity = v2(st.vel)
			"collide":
				if st.has("at"):
					n.global_position = v2(st.at)
				var c = n.move_and_collide(v2(st.motion), st.get("test", false))
				var gp = n.global_position
				if c:
					rec([frame, "collide", nm(n), 1, gp.x, gp.y, c.get_position().x, c.get_position().y, c.get_normal().x, c.get_normal().y, c.get_travel().x, c.get_travel().y, c.get_remainder().x, c.get_remainder().y, c.get_depth(), nm(c.get_collider()), c.get_collider_shape_index()])
				else:
					rec([frame, "collide", nm(n), 0, gp.x, gp.y])
			"setpos":
				n.position = v2(st.pos)
			"move":
				n.position += v2(st.d)
			"ray":
				var q = PhysicsRayQueryParameters2D.create(v2(st.from_pt), v2(st.to_pt), int(st.get("mask", 0xFFFFFFFF)), excl(st))
				q.collide_with_areas = st.get("areas", false)
				q.hit_from_inside = st.get("inside", false)
				var r = dss.intersect_ray(q)
				if r.is_empty():
					rec([frame, "ray", st.label, 0])
				else:
					rec([frame, "ray", st.label, 1, r.position.x, r.position.y, r.normal.x, r.normal.y, nm(r.collider), r.shape, int(r.collider_id == r.collider.get_instance_id()), r.keys()])
			"point":
				var p = PhysicsPointQueryParameters2D.new()
				p.position = v2(st.at)
				p.collide_with_areas = st.get("areas", false)
				var res = dss.intersect_point(p)
				var names = []
				for d in res:
					names.append(nm(d.collider) + ":" + str(d.shape))
				names.sort()
				rec([frame, "point", st.label, names])
			"shape":
				var res = dss.intersect_shape(shape_params(st))
				var names = []
				for d in res:
					names.append(nm(d.collider) + ":" + str(d.shape))
				names.sort()
				rec([frame, "shape", st.label, names])
			"cast":
				var r = dss.cast_motion(shape_params(st))
				rec([frame, "cast", st.label, r[0], r[1]])
			"rest":
				var r = dss.get_rest_info(shape_params(st))
				if r.is_empty():
					rec([frame, "rest", st.label, 0])
				else:
					rec([frame, "rest", st.label, 1, r.point.x, r.point.y, r.normal.x, r.normal.y, nm(instance_from_id(r.collider_id)), r.shape])
			"raycast":
				if st.get("force", false):
					n.force_raycast_update()
				if n.is_colliding():
					var p = n.get_collision_point()
					var q = n.get_collision_normal()
					rec([frame, "raycast", nm(n), 1, p.x, p.y, q.x, q.y, nm(n.get_collider()), n.get_collider_shape()])
				else:
					rec([frame, "raycast", nm(n), 0])
			"pos":
				var gp = n.global_position
				var lv = Vector2()
				if n is RigidBody2D:
					lv = n.linear_velocity
				rec([frame, "pos", nm(n), gp.x, gp.y, n.rotation, lv.x, lv.y])
			"deferred":
				n.set_deferred(st.prop, conv(st.value))
			"set":
				n.set(st.prop, conv(st.value))
			"deferred_impulse":
				n.call_deferred("apply_central_impulse", v2(st.impulse))
			"free":
				n.queue_free()

	func _physics_process(delta):
		frame += 1
		if frame > int(sc.frames):
			done = true
			return
		for st in sc.steps:
			var f0 = int(st.get("from", 1))
			var f1 = int(st.get("to", f0))
			if frame >= f0 and frame <= f1:
				run_step(st, delta)


func build(driver, sc):
	for nd in sc.nodes:
		var n = ClassDB.instantiate(nd.type)
		n.name = nd.name
		n.position = driver.v2(nd.get("pos", [0, 0]))
		n.rotation = nd.get("rot", 0.0)
		if nd.has("layer"):
			n.collision_layer = int(nd.layer)
		if nd.has("mask"):
			n.collision_mask = int(nd.mask)
		for k in nd.get("props", {}):
			var v = driver.conv(nd.props[k])
			if v is float and float(int(v)) == v and k in ["motion_mode", "continuous_cd", "collision_layer", "collision_mask"]:
				v = int(v)
			n.set(k, v)
		if nd.has("material"):
			var m = PhysicsMaterial.new()
			m.bounce = nd.material.get("bounce", 0.0)
			m.friction = nd.material.get("friction", 1.0)
			n.physics_material_override = m
		for s in nd.get("shapes", []):
			var cs
			if s.kind == "polygon":
				cs = CollisionPolygon2D.new()
				var pts = PackedVector2Array()
				for q in s.points:
					pts.append(driver.v2(q))
				cs.build_mode = int(s.get("mode", 0))
				cs.polygon = pts
			else:
				cs = CollisionShape2D.new()
				cs.shape = driver.make_shape(s)
				cs.one_way_collision = s.get("oneway", false)
				cs.disabled = s.get("disabled", false)
			cs.position = driver.v2(s.get("pos", [0, 0]))
			cs.rotation = s.get("rot", 0.0)
			n.add_child(cs)
		driver.nodes[nd.name] = n
		driver.add_child(n)
		if n is Area2D:
			for sig in ["body_entered", "body_exited", "area_entered", "area_exited"]:
				n.connect(sig, func(o): driver.rec([driver.frame, "sig", String(n.name), sig, driver.nm(o), -1, -1]))
			for sig in ["body_shape_entered", "body_shape_exited", "area_shape_entered", "area_shape_exited"]:
				n.connect(sig, func(_rid, o, a, b): driver.rec([driver.frame, "sig", String(n.name), sig, driver.nm(o), a, b]))


func run_all():
	for sc in scenarios:
		var driver = Driver.new()
		driver.name = "Driver"
		driver.sc = sc
		get_root().add_child(driver)
		build(driver, sc)
		while not driver.done:
			await physics_frame
		out[sc.name] = driver.records
		driver.queue_free()
		for i in 3:
			await physics_frame
	var args = OS.get_cmdline_user_args()
	var f = FileAccess.open(args[1], FileAccess.WRITE)
	f.store_string(JSON.stringify(out, "", false, true))
	f.close()
	quit()


func _initialize():
	var args = OS.get_cmdline_user_args()
	var txt = FileAccess.get_file_as_string(args[0])
	scenarios = JSON.parse_string(txt).scenarios
	run_all()
