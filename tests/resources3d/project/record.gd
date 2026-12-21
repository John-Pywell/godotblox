extends SceneTree
# Runs a scenario script in Godot: record.gd -- <scenario name> <output path>.

const STEP := 0.000001


var scenario
var frame := 0


# (In the first frame: nodes added before it aren't inside the tree yet.)
func _process(_delta: float) -> bool:
	var args := OS.get_cmdline_user_args()
	if not scenario:
		scenario = load("res://%s.gd" % args[0]).new()
		scenario.tree = self
		scenario.play()
	if scenario.frames:
		scenario.step(frame)
	if frame < scenario.frames:
		frame += 1
		return false
	var text := JSON.stringify(encode(scenario.out), "", true, true)
	var file := FileAccess.open(args[1], FileAccess.WRITE)
	file.store_string(text)
	file.close()
	return true


func number(value: float) -> Variant:
	if is_nan(value) or is_inf(value):
		return str(value)
	return snappedf(value, STEP)


func numbers(values: Array) -> Array:
	return values.map(number)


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
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return numbers([value.x, value.y])
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return numbers([value.x, value.y, value.z])
		TYPE_QUATERNION, TYPE_VECTOR4:
			return numbers([value.x, value.y, value.z, value.w])
		TYPE_COLOR:
			return numbers([value.r, value.g, value.b, value.a])
		TYPE_PLANE:
			return numbers([value.x, value.y, value.z, value.d])
		TYPE_AABB:
			return encode([value.position, value.size])
		TYPE_BASIS:
			return encode([value.x, value.y, value.z])
		TYPE_TRANSFORM2D:
			return encode([value.x, value.y, value.origin])
		TYPE_TRANSFORM3D:
			return encode([value.basis.x, value.basis.y, value.basis.z, value.origin])
		TYPE_DICTIONARY:
			var found := {}
			for key in value:
				found[str(key)] = encode(value[key])
			return found
		TYPE_OBJECT:
			return value.get_class() if value else "<null>"
	return Array(value).map(encode)
