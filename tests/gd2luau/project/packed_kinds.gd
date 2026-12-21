extends RefCounted
## The bytes of packed arrays: the transpiler tells to_byte_array() which kind each one is.

var kept: PackedInt32Array = [1, -2]
var counts := PackedInt64Array([5])


func run(points: PackedVector2Array) -> Array:
	var floats: PackedFloat32Array = [1.5]
	var copy := floats
	var wide := PackedFloat64Array([1.5])
	var loose = [2.5]
	return [
		kept.to_byte_array(), counts.to_byte_array(), floats.to_byte_array(), copy.to_byte_array(),
		wide.to_byte_array(), points.to_byte_array(), (loose as PackedFloat64Array).to_byte_array(),
		kept.to_byte_array().to_int32_array().to_byte_array().size(),
	]
