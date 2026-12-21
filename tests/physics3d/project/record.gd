extends SceneTree
# Runs a scenario script in Godot: record.gd -- <scenario name> <output path>.

const STEP := 0.000001

var scenario
var frame := 0


# Called in each physics frame before the nodes' _physics_process.
func _physics_process(_delta: float) -> bool:
	var args := OS.get_cmdline_user_args()
	if not scenario:
		scenario = load("res://%s.gd" % args[0]).new()
		scenario.tree = self
		scenario.play()
	else:
		scenario.step(frame)
	if frame < scenario.frames:
		frame += 1
		return false
	var file := FileAccess.open(args[1], FileAccess.WRITE)
	file.store_string(JSON.stringify(encode(scenario.out), "", true, true))
	file.close()
	return true


func number(value: float) -> Variant:
	if is_nan(value) or is_inf(value):
		return str(value)
	return snappedf(value, STEP)


func encode(value: Variant) -> Variant:
	match typeof(value):
		TYPE_NIL:
			return "<null>"
		TYPE_BOOL, TYPE_INT:
			return value
		TYPE_FLOAT:
			return number(value)
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH:
			return str(value)
		TYPE_VECTOR3:
			return [number(value.x), number(value.y), number(value.z)]
		TYPE_BASIS:
			return encode([value.x, value.y, value.z])
		TYPE_TRANSFORM3D:
			return encode([value.basis.x, value.basis.y, value.basis.z, value.origin])
		TYPE_DICTIONARY:
			var found := {}
			for key in value:
				found[str(key)] = encode(value[key])
			return found
		TYPE_OBJECT:
			return str(value.name) if value is Node else "<object>"
	return Array(value).map(encode)
