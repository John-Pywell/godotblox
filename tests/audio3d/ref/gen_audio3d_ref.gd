extends SceneTree
# Reference data for AudioStreamPlayer3D: what players of a constant sound give each loudspeaker,
# by where they are, their settings and who listens. Every player has a bus with a capture on it.
# Run by tests/make_refs.py, which passes the output path as the argument.

const PLAYERS := 24
const LEVEL := 0.5 # of the sound
const SETTLE_MS := 400 # until every player was heard for some mixes

var rng := RandomNumberGenerator.new()
var sound := AudioStreamWAV.new()
var captures: Array[AudioEffectCapture] = []
var groups := []
var players: Array[AudioStreamPlayer3D] = []
var ears: Array[Node] = []
var since := 0


func _init() -> void:
	rng.seed = 4242
	var data := PackedByteArray()
	data.resize(8192)
	for i in data.size() / 2:
		data.encode_s16(i * 2, int(LEVEL * 32768))
	sound.format = AudioStreamWAV.FORMAT_16_BITS
	sound.data = data
	sound.loop_mode = AudioStreamWAV.LOOP_FORWARD
	sound.loop_end = data.size() / 2
	for i in PLAYERS:
		AudioServer.add_bus()
		AudioServer.set_bus_name(i + 1, "bus%d" % i)
		captures.append(AudioEffectCapture.new())
		AudioServer.add_bus_effect(i + 1, captures[i])


func _process(_delta: float) -> bool:
	if groups and Time.get_ticks_msec() - since < SETTLE_MS:
		return false
	if groups:
		var given: Dictionary = groups[-1]
		for i in PLAYERS:
			var heard := captures[i].get_buffer(captures[i].get_frames_available())
			given.players[i].heard = [heard[-1].x / LEVEL, heard[-1].y / LEVEL]
	for node in ears + players:
		node.free()
	ears.clear()
	players.clear()
	if groups.size() == 8:
		var file := FileAccess.open(OS.get_cmdline_user_args()[-1], FileAccess.WRITE)
		file.store_string(JSON.stringify(groups))
		file.close()
		return true
	begin(groups.size())
	since = Time.get_ticks_msec()
	return false


# What listens: a camera; with a listener beside it; that one and a viewport with a camera of its
# own that listens too, or doesn't; a listener without a camera; or nothing.
func begin(index: int) -> void:
	var group := {players = []}
	if index < 6:
		group.camera = place(3.0)
	if index in [2, 3, 6]:
		group.listener = place(3.0)
		group.listener[5] = 0.8
		group.listener[6] = 4.0 # (its axes are far from right angles)
	if index in [4, 5]:
		group.other = place(3.0)
		group.other_listens = index == 4
	if group.has("camera"):
		add(Camera3D.new(), group.camera, root)
	if group.has("listener"):
		add(AudioListener3D.new(), group.listener, root)
	if group.has("other"):
		var viewport := SubViewport.new()
		viewport.audio_listener_enable_3d = group.other_listens
		root.add_child(viewport)
		add(Camera3D.new(), group.other, viewport)
		ears.append(viewport)
	for i in PLAYERS:
		var player := AudioStreamPlayer3D.new()
		var given := {place = place(30.0 if i % 2 else 6.0), attenuation_model = i % 4}
		if i == 0:
			given.place = group.get("listener", group.get("camera", given.place)) # (where it is heard)
		given.unit_size = rng.randf_range(0.5, 12)
		if i % 3 == 0:
			given.max_distance = rng.randf_range(5, 40)
		if i % 3 == 1:
			given.panning_strength = [0.0, 0.5, 2.0, 3.0][i / 3 % 4]
		if i % 5 < 2:
			given.volume_db = rng.randf_range(-20, 10)
			given.max_db = rng.randf_range(-10, 6)
		given.heard = null
		group.players.append(given)
		for key in given:
			if key not in ["place", "heard"]:
				player.set(key, given[key])
		player.stream = sound
		player.bus = "bus%d" % i
		player.attenuation_filter_db = 0.0
		root.add_child(player)
		player.global_transform = transform(given.place)
		player.play()
		players.append(player)
		captures[i].clear_buffer()
	groups.append(group)


func add(node: Node3D, at: Array, below: Node) -> void:
	below.add_child(node)
	node.global_transform = transform(at)
	if below == root:
		ears.append(node)


# The position, the rotation and the scale of a place.
func place(size: float) -> Array:
	return [rng.randf_range(-size, size), rng.randf_range(-size, size), rng.randf_range(-size, size),
		rng.randf_range(-1.5, 1.5), rng.randf_range(-PI, PI), rng.randf_range(-1, 1), rng.randf_range(0.5, 2)]


func transform(at: Array) -> Transform3D:
	return Transform3D(Basis.from_euler(Vector3(at[3], at[4], at[5])).scaled(Vector3(at[6], 1, 1)), Vector3(at[0], at[1], at[2]))
