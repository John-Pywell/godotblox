extends RefCounted
# Typed, lossless encoding of Variant values into JSON-safe structures (floats as IEEE hex bits).

static func fbits(f: float) -> String:
	return PackedFloat64Array([f]).to_byte_array().hex_encode()

static func h(s: String) -> String:
	return s.to_utf8_buffer().hex_encode()

static func enc(v):
	match typeof(v):
		TYPE_NIL: return {"t": "nil"}
		TYPE_BOOL: return {"t": "bool", "v": v}
		TYPE_INT: return {"t": "int", "v": str(v)}
		TYPE_FLOAT: return {"t": "float", "v": fbits(v)}
		TYPE_STRING: return {"t": "str", "v": h(v)}
		TYPE_STRING_NAME: return {"t": "sname", "v": h(str(v))}
		TYPE_NODE_PATH: return {"t": "npath", "v": h(str(v))}
		TYPE_VECTOR2: return {"t": "v2", "v": [fbits(v.x), fbits(v.y)]}
		TYPE_VECTOR2I: return {"t": "v2i", "v": [v.x, v.y]}
		TYPE_VECTOR3: return {"t": "v3", "v": [fbits(v.x), fbits(v.y), fbits(v.z)]}
		TYPE_COLOR: return {"t": "color", "v": [fbits(v.r), fbits(v.g), fbits(v.b), fbits(v.a)]}
		TYPE_RECT2: return {"t": "rect2", "v": [fbits(v.position.x), fbits(v.position.y), fbits(v.size.x), fbits(v.size.y)]}
		TYPE_TRANSFORM2D: return {"t": "xform", "v": [fbits(v.x.x), fbits(v.x.y), fbits(v.y.x), fbits(v.y.y), fbits(v.origin.x), fbits(v.origin.y)]}
		TYPE_ARRAY:
			var out = []
			for x in v: out.append(enc(x))
			return {"t": "array", "v": out}
		TYPE_DICTIONARY:
			var out = []
			for k in v: out.append([enc(k), enc(v[k])])
			return {"t": "dict", "v": out}
		TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR2_ARRAY:
			var out = []
			for x in v: out.append(enc(x))
			return {"t": "packed", "k": typeof(v), "v": out}
	return {"t": "other", "type": typeof(v), "s": h(str(v))}
