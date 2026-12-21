extends SceneTree
# Reference data for the PackedByteArray methods: numbers written into and read from bytes,
# hex text, and the conversions between packed arrays.
# Run by tests/make_refs.py, which passes the output path as the command line argument.

const SIZE := 10 # bytes in the array a number is written into
const AT := 1 # where it is written
const INTS := [
	0, 1, -1, 127, 128, 255, 256, -128, -129, 32767, 32768, 65535, 65536, -32768, -32769,
	2147483647, 2147483648, -2147483648, 4294967295, 4294967296, 1099511627776, -1099511627776,
	9007199254740991, -9007199254740991,
]
const FLOATS := [
	0.0, 1.0, -1.0, 0.5, 0.1, -2.75, 3.14159265358979, 0.00001, 0.000061, 0.00000003, 65504.0, 65519.0,
	65520.0, 70000.0, 1e10, 1e-10, 123456.789, 0.333251953125, 1.00048828125, 2049.0,
]
const HALF_LIMIT := 65536.0 # from here up a 16-bit float is infinity, which JSON cannot hold
const INT_KINDS := ["u8", "s8", "u16", "s16", "u32", "s32", "u64", "s64"]
const FLOAT_KINDS := ["half", "float", "double"]
const WIDTHS := {u8 = 1, s8 = 1, u16 = 2, s16 = 2, u32 = 4, s32 = 4, u64 = 8, s64 = 8, half = 2, float = 4, double = 8}


func _init() -> void:
	quit() # first: a script error below must not leave Godot running
	var out_path: String = OS.get_cmdline_user_args()[-1]
	var out := {}

	var encoded := []
	for kind in INT_KINDS + FLOAT_KINDS:
		for value in (FLOATS if kind in FLOAT_KINDS else INTS):
			if kind == "half" and absf(value) >= HALF_LIMIT:
				continue
			var bytes := PackedByteArray()
			bytes.resize(SIZE)
			encode(bytes, kind, AT, value)
			encoded.append({kind = kind, value = value, bytes = Array(bytes), back = decode(bytes, kind, AT)})
	out.encoded = encoded

	# a number that does not fit before the end is not written, and reads as 0
	var outside := []
	for kind in INT_KINDS + FLOAT_KINDS:
		var bytes := PackedByteArray()
		bytes.resize(SIZE)
		bytes.fill(7)
		var at: int = SIZE - WIDTHS[kind] + 1
		encode(bytes, kind, at, 1)
		outside.append({kind = kind, at = at, bytes = Array(bytes), back = decode(bytes, kind, at)})
	out.outside = outside

	var hex := []
	for bytes in [PackedByteArray(), PackedByteArray([0]), PackedByteArray([0, 1, 15, 16, 127, 128, 254, 255])]:
		hex.append({bytes = Array(bytes), text = bytes.hex_encode()})
	out.hex = hex

	var ints32 := PackedInt32Array([0, 1, -1, 2147483647, -2147483648, 123456])
	var ints64 := PackedInt64Array([0, 1, -1, 4294967296, -4294967297, 9007199254740991])
	var floats32 := PackedFloat32Array([0.0, 1.5, -2.25, 1000000.0, 0.1, -0.007])
	var floats64 := PackedFloat64Array([0.0, 1.5, -2.25, 1e100, 0.1, -0.007])
	var vectors2 := PackedVector2Array([Vector2(1, 2), Vector2(-0.5, 0.25), Vector2(100, -100)])
	var vectors3 := PackedVector3Array([Vector3(1, 2, 3), Vector3(-0.5, 0.25, 8), Vector3(0, -100, 0.125)])
	var vectors4 := PackedVector4Array([Vector4(1, 2, 3, 4), Vector4(-0.5, 0.25, 8, -16)])
	var colors := PackedColorArray([Color(1, 0.5, 0.25, 1), Color(0, 0.125, 2, 0.75)])
	var strings := PackedStringArray(["ab", "", "héllo"])
	out.to_bytes = {
		PackedInt32Array = {values = Array(ints32), bytes = Array(ints32.to_byte_array())},
		PackedInt64Array = {values = Array(ints64), bytes = Array(ints64.to_byte_array())},
		PackedFloat32Array = {values = Array(floats32), bytes = Array(floats32.to_byte_array())},
		PackedFloat64Array = {values = Array(floats64), bytes = Array(floats64.to_byte_array())},
		PackedVector2Array = {values = flat(vectors2, 2), bytes = Array(vectors2.to_byte_array())},
		PackedVector3Array = {values = flat(vectors3, 3), bytes = Array(vectors3.to_byte_array())},
		PackedVector4Array = {values = flat(vectors4, 4), bytes = Array(vectors4.to_byte_array())},
		PackedColorArray = {values = flat(colors, 4), bytes = Array(colors.to_byte_array())},
		PackedStringArray = {values = Array(strings), bytes = Array(strings.to_byte_array())},
	}

	# bytes read as each kind of array: 50 bytes, so every kind leaves some over
	var source := floats32.to_byte_array() + ints32.to_byte_array() + PackedByteArray([1, 2])
	var wide := floats64.to_byte_array() + PackedByteArray([1, 2, 3])
	out.from_bytes = {
		source = Array(source),
		wide = Array(wide),
		to_int32_array = Array(source.to_int32_array()),
		to_int64_array = Array(ints64.to_byte_array().to_int64_array()),
		to_float32_array = Array(floats32.to_byte_array().to_float32_array()),
		to_float64_array = Array(wide.to_float64_array()),
		to_vector2_array = flat(vectors2.to_byte_array().to_vector2_array(), 2),
		to_vector3_array = flat(vectors3.to_byte_array().to_vector3_array(), 3),
		to_vector4_array = flat(vectors4.to_byte_array().to_vector4_array(), 4),
		to_color_array = flat(colors.to_byte_array().to_color_array(), 4),
		counts = {
			to_int32_array = source.to_int32_array().size(),
			to_int64_array = source.to_int64_array().size(),
			to_float32_array = source.to_float32_array().size(),
			to_float64_array = source.to_float64_array().size(),
			to_vector2_array = source.to_vector2_array().size(),
			to_vector3_array = source.to_vector3_array().size(),
			to_vector4_array = source.to_vector4_array().size(),
			to_color_array = source.to_color_array().size(),
		},
	}

	var file := FileAccess.open(out_path, FileAccess.WRITE)
	file.store_string(JSON.stringify(out, "\t", true, true))
	file.close()


func encode(bytes: PackedByteArray, kind: String, at: int, value) -> void:
	match kind:
		"u8": bytes.encode_u8(at, value)
		"s8": bytes.encode_s8(at, value)
		"u16": bytes.encode_u16(at, value)
		"s16": bytes.encode_s16(at, value)
		"u32": bytes.encode_u32(at, value)
		"s32": bytes.encode_s32(at, value)
		"u64": bytes.encode_u64(at, value)
		"s64": bytes.encode_s64(at, value)
		"half": bytes.encode_half(at, value)
		"float": bytes.encode_float(at, value)
		"double": bytes.encode_double(at, value)


func decode(bytes: PackedByteArray, kind: String, at: int):
	match kind:
		"u8": return bytes.decode_u8(at)
		"s8": return bytes.decode_s8(at)
		"u16": return bytes.decode_u16(at)
		"s16": return bytes.decode_s16(at)
		"u32": return bytes.decode_u32(at)
		"s32": return bytes.decode_s32(at)
		"u64": return bytes.decode_u64(at)
		"s64": return bytes.decode_s64(at)
		"half": return bytes.decode_half(at)
		"float": return bytes.decode_float(at)
		"double": return bytes.decode_double(at)


# The components of every element of a packed array of vectors or colours, in order.
func flat(values, count: int) -> Array:
	var numbers := []
	for value in values:
		for index in count:
			numbers.append(value[index])
	return numbers
