extends "res://scenario.gd"
# What an Area3D tells and lists: bodies of each kind and other areas that come, go, are freed,
# leave the tree, change their layers or their shapes, or are not to be seen; and areas that
# begin and stop to look. Each case is at a place of its own, 30 apart.

var areas := {}
var now := 0
var acts := []
var count := 0


func box(size: Vector3) -> BoxShape3D:
	var shape := BoxShape3D.new()
	shape.size = size
	return shape


func place() -> Vector3:
	return Vector3(count * 30, 0, 0)


func object(name: String, kind, at: Vector3, change := {}, size := Vector3.ONE) -> CollisionObject3D:
	var made := body(box(size), Transform3D(Basis(), place() + at), 1, kind)
	made.name = name
	for key in change:
		made.set(key, change[key])
	return made


func watch(name: String, change := {}) -> Area3D:
	var area: Area3D = object(name, Area3D, Vector3.ZERO, change, Vector3(4, 4, 4))
	var said := []
	var lists := []
	areas[name] = [area, said, lists]
	var label := func(other) -> String: return str(other.name) if is_instance_valid(other) else "nothing"
	area.body_entered.connect(func(other): said.append([now, "body in", label.call(other), area.overlaps_body(other)]))
	area.body_exited.connect(func(other): said.append([now, "body out", label.call(other)]))
	area.area_entered.connect(func(other): said.append([now, "area in", label.call(other), area.overlaps_area(other)]))
	area.area_exited.connect(func(other): said.append([now, "area out", label.call(other)]))
	area.body_shape_entered.connect(func(rid, other, shape, own): said.append([now, "body shape in", label.call(other), shape, own, rid == other.get_rid()]))
	area.body_shape_exited.connect(func(_rid, other, shape, own): said.append([now, "body shape out", label.call(other), shape, own]))
	area.area_shape_entered.connect(func(_rid, other, shape, own): said.append([now, "area shape in", label.call(other), shape, own]))
	area.area_shape_exited.connect(func(_rid, other, shape, own): said.append([now, "area shape out", label.call(other), shape, own]))
	return area


# Ends a case; `act` is called with each frame.
func then(act := Callable()) -> void:
	count += 1
	if act.is_valid():
		acts.append(act)


# Moves through the place along x in 40 frames, from the 5th.
func through(who: Node3D) -> Callable:
	var from := who.position
	return func(frame): who.position = from + Vector3(clampf((frame - 5) * 0.2, 0, 8), 0, 0)


func play() -> void:
	frames = 60
	var who: CollisionObject3D
	for kind in [StaticBody3D, CharacterBody3D, AnimatableBody3D, Area3D]:
		watch("Watcher of kind %d" % count)
		who = object("Mover%d" % count, kind, Vector3(-4, 0, 0))
		then(through(who))
	watch("Watcher of a fall")
	object("Faller", RigidBody3D, Vector3(0, 6, 0))
	then()
	watch("Moving watcher")
	object("Stands", StaticBody3D, Vector3(2, 0, 0))
	then(through(areas["Moving watcher"][0]))
	watch("Watcher of both")
	object("StandsA", StaticBody3D, Vector3(1, 0, 0))
	object("StandsB", CharacterBody3D, Vector3(-1, 0, 0))
	object("StandsC", Area3D, Vector3(0, 1, 0))
	then()
	watch("Sees no layer", {"collision_mask": 2})
	var unseen := object("Unseen", CharacterBody3D, Vector3.ZERO)
	then(func(frame):
		if frame == 20: unseen.collision_layer = 2
		if frame == 40: areas["Sees no layer"][0].collision_mask = 4)
	watch("Watches later", {"monitoring": false})
	object("There", CharacterBody3D, Vector3.ZERO)
	object("ThereToo", Area3D, Vector3.ZERO)
	then(func(frame):
		if frame == 20: areas["Watches later"][0].monitoring = true
		if frame == 40: areas["Watches later"][0].monitoring = false)
	watch("Not to be seen", {"monitorable": false})
	watch("Sees what it can")
	object("Body%d" % count, StaticBody3D, Vector3.ZERO)
	then(func(frame):
		if frame == 20: areas["Not to be seen"][0].monitorable = true
		if frame == 40: areas["Not to be seen"][0].monitorable = false)
	watch("Watcher of the leaving")
	var freed := object("Freed", CharacterBody3D, Vector3(0, 0, 1))
	var removed := object("Removed", StaticBody3D, Vector3(0, 0, -1))
	var disabled := object("Disabled", CharacterBody3D, Vector3(1, 0, 0))
	var paused := object("Paused", CharacterBody3D, Vector3(-1, 0, 0))
	then(func(frame):
		if frame == 10: freed.queue_free()
		if frame == 15: tree.root.remove_child(removed)
		if frame == 25: tree.root.add_child(removed)
		if frame == 20: disabled.get_child(0).disabled = true
		if frame == 30: disabled.get_child(0).disabled = false
		if frame == 22: paused.process_mode = Node.PROCESS_MODE_DISABLED
		if frame == 35: paused.process_mode = Node.PROCESS_MODE_INHERIT)
	watch("Watcher of what comes straight back")
	var back := object("Back", StaticBody3D, Vector3(1, 0, 0))
	var blinks := object("Blinks", CharacterBody3D, Vector3(-1, 0, 0))
	var area_back := object("AreaBack", Area3D, Vector3(0, 0, 1))
	then(func(frame):
		if frame in [10, 20]:
			for who_back in [back, area_back]:
				tree.root.remove_child(who_back)
				tree.root.add_child(who_back)
		if frame == 30:
			blinks.get_child(0).disabled = true
			blinks.get_child(0).disabled = false)
	var gone := watch("Leaves itself")
	object("Stays", StaticBody3D, Vector3.ZERO)
	then(func(frame):
		if frame == 20: tree.root.remove_child(gone)
		if frame == 30: tree.root.add_child(gone))
	# Several shapes on both sides.
	watch("Many shapes")
	var more := CollisionShape3D.new()
	more.shape = box(Vector3(1, 1, 4))
	more.position = Vector3(3, 0, 0)
	areas["Many shapes"][0].add_child(more)
	who = object("Pair", AnimatableBody3D, Vector3(-4, 0, 0))
	more = CollisionShape3D.new()
	more.shape = box(Vector3(0.5, 0.5, 0.5))
	more.position = Vector3(1.5, 0, 0)
	who.add_child(more)
	then(through(who))
	# Switched off by what it is told.
	var once := watch("Only once")
	once.body_entered.connect(func(_other): once.set_deferred("monitoring", false))
	object("First", StaticBody3D, Vector3(1, 0, 0))
	then()
	# What it is not to do inside a signal is refused.
	var stubborn := watch("Refuses")
	stubborn.body_entered.connect(func(_other):
		stubborn.monitoring = false
		stubborn.monitorable = false
		areas["Refuses"][1].append(["then", stubborn.monitoring, stubborn.monitorable]))
	object("Again", StaticBody3D, Vector3(1, 0, 0))
	then()
	# One that leaves while it tells.
	var leaver := watch("Leaves in a signal")
	leaver.body_entered.connect(func(_other): tree.root.remove_child(leaver))
	object("SeenOnce", StaticBody3D, Vector3(1, 0, 0))
	object("SeenToo", StaticBody3D, Vector3(-1, 0, 0))
	then()
	watch("Watcher of a frozen body")
	who = object("Frozen", RigidBody3D, Vector3(-4, 0, 0), {"freeze": true, "freeze_mode": RigidBody3D.FREEZE_MODE_KINEMATIC})
	then(through(who))


func step(frame: int) -> void:
	now = frame
	for name in areas:
		var area: Area3D = areas[name][0]
		if area.is_inside_tree() and area.monitoring and frame % 5 == 0:
			var bodies := area.get_overlapping_bodies().map(func(b): return str(b.name))
			var others := area.get_overlapping_areas().map(func(b): return str(b.name))
			bodies.sort()
			others.sort()
			areas[name][2].append([frame, bodies, others, area.has_overlapping_bodies(), area.has_overlapping_areas()])
	for act in acts:
		act.call(frame)
	if frame == frames:
		for name in areas:
			# The order in which one step's news comes is the engine's own.
			var by_frame := {}
			for news in areas[name][1]:
				by_frame.get_or_add(news[0], []).append(news.slice(1))
			for at in by_frame:
				by_frame[at] = {"any order": by_frame[at]}
			out[name] = by_frame
			out[name + " lists"] = areas[name][2]
