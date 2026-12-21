extends SceneTree
# Records the reference data of tests/math/math_ref_test.luau: every method, static function,
# constructor and operator of Vector3, Vector3i, Basis, Transform3D, Quaternion, AABB, Plane,
# Vector4 and the parts of Projection a game uses, over edge inputs and seeded random ones, plus
# str(), var_to_str(), truthiness, equality and Dictionary keys of those types.
#
# Usage (tests/make_refs.py runs it): godot --headless -s gen_math_ref.gd -- <out.json>
#
# A case is {g: group, k: kind, n: name, a: [args], r: result}. Kinds:
#   m    method: args[0].n(args[1..])          s    static function: g.n(args)
#   c    constructor: g(args)                  op   binary operator n: args[0] n args[1]
#   neg  -args[0]                              not  not args[0] (truthiness)
#   str  str(args[0])                          vts  var_to_str(args[0])
#   dkey {args[0]: 1}.has(args[1])
# Values are encoded by enc() below: floats as the hex of their IEEE double bits.

const SEED := 4521
const CASES := 10 # per method and operator; the first ones take edge inputs

var rng := RandomNumberGenerator.new()

func fbits(f: float) -> String:
	return PackedFloat64Array([f]).to_byte_array().hex_encode()

func fl(values: Array) -> Array:
	var out := []
	for v in values:
		out.append(fbits(v))
	return out

func enc(v):
	match typeof(v):
		TYPE_NIL: return {"t": "nil"}
		TYPE_BOOL: return {"t": "bool", "v": v}
		TYPE_INT: return {"t": "int", "v": v}
		TYPE_FLOAT: return {"t": "float", "v": fbits(v)}
		TYPE_STRING: return {"t": "str", "v": v.to_utf8_buffer().hex_encode()}
		TYPE_VECTOR2: return {"t": "v2", "v": fl([v.x, v.y])}
		TYPE_COLOR: return {"t": "color", "v": fl([v.r, v.g, v.b, v.a])}
		TYPE_RECT2: return {"t": "rect2", "v": fl([v.position.x, v.position.y, v.size.x, v.size.y])}
		TYPE_TRANSFORM2D: return {"t": "xform2d", "v": fl([v.x.x, v.x.y, v.y.x, v.y.y, v.origin.x, v.origin.y])}
		TYPE_VECTOR3: return {"t": "v3", "v": fl([v.x, v.y, v.z])}
		TYPE_VECTOR3I: return {"t": "v3i", "v": [v.x, v.y, v.z]}
		TYPE_VECTOR4: return {"t": "v4", "v": fl([v.x, v.y, v.z, v.w])}
		TYPE_VECTOR4I: return {"t": "v4i", "v": [v.x, v.y, v.z, v.w]}
		TYPE_BASIS: return {"t": "basis", "v": fl([v.x.x, v.x.y, v.x.z, v.y.x, v.y.y, v.y.z, v.z.x, v.z.y, v.z.z])}
		TYPE_TRANSFORM3D:
			var b: Basis = v.basis
			return {"t": "xform3d", "v": fl([b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z, v.origin.x, v.origin.y, v.origin.z])}
		TYPE_QUATERNION: return {"t": "quat", "v": fl([v.x, v.y, v.z, v.w])}
		TYPE_AABB: return {"t": "aabb", "v": fl([v.position.x, v.position.y, v.position.z, v.size.x, v.size.y, v.size.z])}
		TYPE_PLANE: return {"t": "plane", "v": fl([v.normal.x, v.normal.y, v.normal.z, v.d])}
		TYPE_PROJECTION:
			var out := []
			for c in [v.x, v.y, v.z, v.w]:
				out.append_array(fl([c.x, c.y, c.z, c.w]))
			return {"t": "proj", "v": out}
		TYPE_PACKED_VECTOR3_ARRAY:
			var out := []
			for x in v:
				out.append(enc(x))
			return {"t": "array", "v": out}
	push_error("no encoding for type %d" % typeof(v))
	return {"t": "other", "type": typeof(v)}

# ---------------------------------------------------------------------------------- inputs
func f() -> float: return rng.randf_range(-10.0, 10.0)
func fpos() -> float: return rng.randf_range(0.05, 10.0)
func v3() -> Vector3: return Vector3(f(), f(), f())
func v3pos() -> Vector3: return Vector3(fpos(), fpos(), fpos())
func v3n() -> Vector3:
	var v := v3()
	while v.length() < 0.01:
		v = v3()
	return v.normalized()
func euler() -> Vector3: return Vector3(rng.randf_range(-PI, PI), rng.randf_range(-PI, PI), rng.randf_range(-PI, PI))
func brot() -> Basis: return Basis.from_euler(euler())
func qn() -> Quaternion: return brot().get_rotation_quaternion()

# kind -> [edge values, random generator]
func gen(kind: String, i: int):
	var edges := []
	var r = null
	match kind:
		"f": edges = [0.0, 1.0, -1.0, 0.5]; r = f()
		"wide":
			edges = [0.1, 1.0 / 3.0, 1e15, 1e16, 1e-5, 0.0001, 123.456, 99.99999, 1e300, INF, -INF, NAN,
				0.1 + 0.2, 1e20, 2.5, -7.25, 5e-324, 12345678.9, 666.6666666666666]
			r = rng.randf() * pow(10.0, rng.randf_range(-9.0, 18.0)) * (1.0 if rng.randf() < 0.5 else -1.0)
		"fpos": edges = [1.0, 0.5, 2.0]; r = fpos()
		"t": edges = [0.0, 1.0, 0.5, 0.25]; r = rng.randf()
		"angle": edges = [0.0, PI / 2, PI, -PI / 4]; r = rng.randf_range(-TAU, TAU)
		"i": edges = [0, 1, -1, 3]; r = rng.randi_range(-8, 8)
		"ipos": edges = [1, 2, 3]; r = rng.randi_range(1, 8)
		"idx8": edges = [0, 7, 3]; r = rng.randi_range(0, 7)
		"order": edges = [0, 1, 2, 3, 4, 5]; r = rng.randi_range(0, 5)
		"bool": edges = [true, false]; r = rng.randf() < 0.5
		"uv": edges = [Vector2(0.5, 0.5), Vector2(0, 0), Vector2(1, 1), Vector2(0.25, 0.75)]; r = Vector2(rng.randf(), rng.randf())
		"v3": edges = [Vector3.ZERO, Vector3.ONE, Vector3.UP, Vector3(1e-7, 0, 0), Vector3(-3, 4, 0)]; r = v3()
		"v3nz": edges = [Vector3.ONE, Vector3(1, 2, 3), Vector3(-3, 4, -1), Vector3(0.5, -2, 7)]; r = v3()
		"v3pos": edges = [Vector3.ONE, Vector3(2, 3, 4), Vector3(0.5, 0.5, 0.5)]; r = v3pos()
		"v3n": edges = [Vector3.UP, Vector3.RIGHT, Vector3.BACK, Vector3(1, 1, 1).normalized()]; r = v3n()
		"v3i": edges = [Vector3i.ZERO, Vector3i.ONE, Vector3i(-3, 4, 0), Vector3i(7, -8, 9)]; r = Vector3i(rng.randi_range(-20, 20), rng.randi_range(-20, 20), rng.randi_range(-20, 20))
		"v3inz": edges = [Vector3i.ONE, Vector3i(3, 4, 5), Vector3i(-2, 2, 7)]; r = Vector3i(rng.randi_range(1, 9), rng.randi_range(1, 9), rng.randi_range(1, 9))
		"v4": edges = [Vector4.ZERO, Vector4.ONE, Vector4(1, -2, 3, -4)]; r = Vector4(f(), f(), f(), f())
		"basis": edges = [Basis.IDENTITY, Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Basis.FLIP_X, Basis(Vector3(1, 2, 3), Vector3(4, 5, 6), Vector3(7, 8, 10))]; r = Basis(v3(), v3(), v3())
		"brot": edges = [Basis.IDENTITY, Basis.from_euler(Vector3(0, PI, 0)), Basis.from_euler(Vector3(PI / 2, 0, 0)), Basis(Vector3.UP, PI / 3)]; r = brot()
		"bscale": edges = [Basis.IDENTITY, Basis.from_scale(Vector3(2, 3, 4)), Basis(Vector3.UP, 1.0).scaled(Vector3(1, 2, 0.5))]; r = brot().scaled(v3pos())
		"quat": edges = [Quaternion.IDENTITY, Quaternion(0, 0, 0, 0), Quaternion(1, 2, 3, 4)]; r = Quaternion(f(), f(), f(), f())
		"qn": edges = [Quaternion.IDENTITY, Quaternion(0, 1, 0, 0), Quaternion(Vector3.UP, PI / 2), Quaternion(-0.5, 0.5, -0.5, 0.5)]; r = qn()
		"xform": edges = [Transform3D.IDENTITY, Transform3D(Basis.from_scale(Vector3(2, 2, 2)), Vector3(1, 2, 3))]; r = Transform3D(brot().scaled(v3pos()), v3())
		"xrot": edges = [Transform3D.IDENTITY, Transform3D(Basis(Vector3.UP, PI / 2), Vector3(1, 0, 0))]; r = Transform3D(brot(), v3())
		"aabb": edges = [AABB(), AABB(Vector3.ZERO, Vector3.ONE), AABB(Vector3(-1, -2, -3), Vector3(2, 4, 6))]; r = AABB(v3(), v3pos())
		"aabbany": edges = [AABB(Vector3(1, 1, 1), Vector3(-2, 3, -4)), AABB()]; r = AABB(v3(), v3())
		"plane": edges = [Plane(Vector3.UP, 0), Plane(Vector3.RIGHT, 2), Plane(Vector3(1, 1, 0).normalized(), -1)]; r = Plane(v3n(), f())
		"vec2": edges = [Vector2.ZERO, Vector2(1.5, -2), Vector2(1e-7, 1e10)]; r = Vector2(f(), f())
		"color": edges = [Color(), Color(1, 0.5, 0), Color(0, 0, 0, 0)]; r = Color(rng.randf(), rng.randf(), rng.randf(), rng.randf())
		"rect2": edges = [Rect2(), Rect2(1, 2, 3, 4)]; r = Rect2(f(), f(), fpos(), fpos())
		"xform2d": edges = [Transform2D(), Transform2D(PI / 3, Vector2(1, 2))]; r = Transform2D(f(), Vector2(fpos(), fpos()), f(), Vector2(f(), f()))
		"proj": edges = [Projection.IDENTITY, Projection(Vector4(1, 2, 3, 4), Vector4(0, 1, 0, 2), Vector4(5, 0, 1, 0), Vector4(0.5, 0.5, 0, 1))]; r = Projection(Vector4(f(), f(), f(), f()), Vector4(f(), f(), f(), f()), Vector4(f(), f(), f(), f()), Vector4(f(), f(), f(), f()))
		_: push_error("unknown input kind " + kind)
	if i < edges.size():
		return edges[i]
	return r

func args_for(kinds: Array, i: int) -> Array:
	var out := []
	for j in kinds.size():
		# argument j uses the edge values shifted by j, so edge rows mix
		var row := i
		if i < 4:
			row = (i + j) % 4
		out.append(gen(kinds[j], row))
	return out

# ---------------------------------------------------------------------------------- spec
# [group, kind, name, input kinds]
func spec() -> Array:
	var s := []
	var v3m := {
		"abs": [], "angle_to": ["v3"], "bezier_derivative": ["v3", "v3", "v3", "t"],
		"bezier_interpolate": ["v3", "v3", "v3", "t"], "bounce": ["v3n"], "ceil": [], "clamp": ["v3", "v3"],
		"clampf": ["f", "f"], "cross": ["v3"], "cubic_interpolate": ["v3", "v3", "v3", "t"],
		"cubic_interpolate_in_time": ["v3", "v3", "v3", "t", "fpos", "fpos", "fpos"], "direction_to": ["v3"],
		"distance_squared_to": ["v3"], "distance_to": ["v3"], "dot": ["v3"], "floor": [], "inverse": [],
		"is_equal_approx": ["v3"], "is_finite": [], "is_normalized": [], "is_zero_approx": [], "length": [],
		"length_squared": [], "lerp": ["v3", "t"], "limit_length": ["fpos"], "max": ["v3"], "max_axis_index": [],
		"maxf": ["f"], "min": ["v3"], "min_axis_index": [], "minf": ["f"], "move_toward": ["v3", "fpos"],
		"normalized": [], "outer": ["v3"], "posmod": ["fpos"], "posmodv": ["v3pos"],
		"project": ["v3nz"], "reflect": ["v3n"], "rotated": ["v3n", "angle"], "round": [], "sign": [],
		"signed_angle_to": ["v3", "v3n"], "slerp": ["v3", "t"], "slide": ["v3n"], "snapped": ["v3pos"],
		"snappedf": ["fpos"],
	}
	for n in v3m:
		s.append(["Vector3", "m", n, ["v3"] + v3m[n]])
	s.append(["Vector3", "m", "inverse", ["v3nz"]])
	s.append(["Vector3", "m", "octahedron_encode", ["v3n"]])
	s.append(["Vector3", "s", "octahedron_decode", ["uv"]])
	for op in ["+", "-", "*", "/", "==", "!=", "<", ">=", ]:
		s.append(["Vector3", "op", op, ["v3", "v3nz" if op == "/" else "v3"]])
	s.append(["Vector3", "op", "*", ["v3", "f"]])
	s.append(["Vector3", "op", "/", ["v3", "fpos"]])
	s.append(["Vector3", "op", "*", ["f", "v3"]])
	s.append(["Vector3", "op", "*", ["v3", "basis"]])
	s.append(["Vector3", "op", "*", ["v3", "qn"]])
	s.append(["Vector3", "op", "*", ["v3", "xform"]])
	s.append(["Vector3", "neg", "-", ["v3"]])
	s.append(["Vector3", "c", "Vector3", ["v3i"]])

	var v3im := {
		"abs": [], "clamp": ["v3i", "v3i"], "clampi": ["i", "i"], "distance_squared_to": ["v3i"],
		"distance_to": ["v3i"], "length": [], "length_squared": [], "max": ["v3i"], "max_axis_index": [],
		"maxi": ["i"], "min": ["v3i"], "min_axis_index": [], "mini": ["i"], "sign": [], "snapped": ["v3inz"],
		"snappedi": ["ipos"],
	}
	for n in v3im:
		s.append(["Vector3i", "m", n, ["v3i"] + v3im[n]])
	for op in ["+", "-", "*", "==", "<"]:
		s.append(["Vector3i", "op", op, ["v3i", "v3i"]])
	s.append(["Vector3i", "c", "Vector3i", ["v3"]])

	var bm := {
		"determinant": [], "get_euler": ["order"], "get_rotation_quaternion": [], "get_scale": [],
		"inverse": [], "is_conformal": [], "is_equal_approx": ["basis"], "is_finite": [],
		"orthonormalized": [], "rotated": ["v3n", "angle"], "scaled": ["v3"], "scaled_local": ["v3"],
		"tdotx": ["v3"], "tdoty": ["v3"], "tdotz": ["v3"], "transposed": [],
	}
	for n in bm:
		s.append(["Basis", "m", n, ["basis"] + bm[n]])
	s.append(["Basis", "m", "get_euler", ["bscale", "order"]])
	s.append(["Basis", "m", "get_euler", ["brot", "order"]])
	s.append(["Basis", "m", "get_rotation_quaternion", ["bscale"]])
	s.append(["Basis", "m", "get_scale", ["bscale"]])
	s.append(["Basis", "m", "inverse", ["bscale"]])
	s.append(["Basis", "m", "is_conformal", ["bscale"]])
	s.append(["Basis", "m", "orthonormalized", ["bscale"]])
	s.append(["Basis", "m", "slerp", ["brot", "brot", "t"]])
	s.append(["Basis", "s", "from_euler", ["v3", "order"]])
	s.append(["Basis", "s", "from_scale", ["v3"]])
	s.append(["Basis", "s", "looking_at", ["v3nz", "v3n", "bool"]])
	s.append(["Basis", "c", "Basis", ["qn"]])
	s.append(["Basis", "c", "Basis", ["v3n", "angle"]])
	s.append(["Basis", "c", "Basis", ["v3", "v3", "v3"]])
	for op in [["basis", "*", "basis"], ["basis", "*", "v3"], ["basis", "*", "f"], ["basis", "/", "fpos"], ["basis", "==", "basis"], ["brot", "*", "brot"]]:
		s.append(["Basis", "op", op[1], [op[0], op[2]]])

	var tm := {
		"affine_inverse": [], "interpolate_with": ["xform", "t"], "inverse": [], "is_equal_approx": ["xform"],
		"is_finite": [], "orthonormalized": [], "rotated": ["v3n", "angle"],
		"rotated_local": ["v3n", "angle"], "scaled": ["v3"], "scaled_local": ["v3"], "translated": ["v3"],
		"translated_local": ["v3"],
	}
	for n in tm:
		s.append(["Transform3D", "m", n, ["xform"] + tm[n]])
	s.append(["Transform3D", "m", "inverse", ["xrot"]])
	s.append(["Transform3D", "m", "looking_at", ["xform", "v3nz", "v3n", "bool"]])
	s.append(["Transform3D", "c", "Transform3D", ["basis", "v3"]])
	s.append(["Transform3D", "c", "Transform3D", ["v3", "v3", "v3", "v3"]])
	s.append(["Transform3D", "c", "Transform3D", ["proj"]])
	for op in [["xform", "*", "xform"], ["xform", "*", "v3"], ["xform", "*", "aabb"], ["xform", "*", "plane"], ["xform", "*", "f"], ["xform", "/", "fpos"], ["xform", "==", "xform"], ["aabb", "*", "xform"], ["plane", "*", "xform"]]:
		s.append(["Transform3D", "op", op[1], [op[0], op[2]]])

	var qm := {
		"angle_to": ["qn"], "dot": ["quat"], "exp": [], "get_angle": [], "get_axis": [], "get_euler": ["order"],
		"inverse": [], "is_equal_approx": ["quat"], "is_finite": [], "is_normalized": [], "length": [],
		"length_squared": [], "log": [], "normalized": [],
	}
	for n in qm:
		s.append(["Quaternion", "m", n, ["quat"] + qm[n]])
	for n in ["exp", "get_angle", "get_axis", "get_euler", "inverse", "log"]:
		s.append(["Quaternion", "m", n, ["qn"] + (["order"] if n == "get_euler" else [])])
	s.append(["Quaternion", "m", "slerp", ["qn", "qn", "t"]])
	s.append(["Quaternion", "m", "slerpni", ["qn", "qn", "t"]])
	s.append(["Quaternion", "m", "spherical_cubic_interpolate", ["qn", "qn", "qn", "qn", "t"]])
	s.append(["Quaternion", "m", "spherical_cubic_interpolate_in_time", ["qn", "qn", "qn", "qn", "t", "fpos", "fpos", "fpos"]])
	s.append(["Quaternion", "s", "from_euler", ["v3"]])
	s.append(["Quaternion", "c", "Quaternion", ["v3n", "angle"]])
	s.append(["Quaternion", "c", "Quaternion", ["v3n", "v3n"]])
	s.append(["Quaternion", "c", "Quaternion", ["brot"]])
	s.append(["Quaternion", "c", "Quaternion", ["f", "f", "f", "f"]])
	for op in [["quat", "+", "quat"], ["quat", "-", "quat"], ["quat", "*", "quat"], ["qn", "*", "v3"], ["quat", "*", "f"], ["quat", "/", "fpos"], ["quat", "==", "quat"]]:
		s.append(["Quaternion", "op", op[1], [op[0], op[2]]])
	s.append(["Quaternion", "neg", "-", ["quat"]])

	var am := {
		"abs": [], "encloses": ["aabb"], "expand": ["v3"], "get_center": [], "get_endpoint": ["idx8"],
		"get_longest_axis": [], "get_longest_axis_index": [], "get_longest_axis_size": [],
		"get_shortest_axis": [], "get_shortest_axis_index": [], "get_shortest_axis_size": [],
		"get_support": ["v3"], "get_volume": [], "grow": ["f"], "has_point": ["v3"], "has_surface": [],
		"has_volume": [], "intersection": ["aabb"], "intersects": ["aabb"], "intersects_plane": ["plane"],
		"intersects_ray": ["v3", "v3nz"], "intersects_segment": ["v3", "v3"], "is_equal_approx": ["aabb"],
		"is_finite": [], "merge": ["aabb"],
	}
	for n in am:
		s.append(["AABB", "m", n, ["aabb"] + am[n]])
	s.append(["AABB", "m", "abs", ["aabbany"]])
	s.append(["AABB", "m", "get_center", ["aabbany"]])
	s.append(["AABB", "op", "==", ["aabb", "aabb"]])
	s.append(["AABB", "c", "AABB", ["v3", "v3"]])

	var pm := {
		"distance_to": ["v3"], "get_center": [], "has_point": ["v3", "fpos"], "intersect_3": ["plane", "plane"],
		"intersects_ray": ["v3", "v3nz"], "intersects_segment": ["v3", "v3"], "is_equal_approx": ["plane"],
		"is_finite": [], "is_point_over": ["v3"], "normalized": [], "project": ["v3"],
	}
	for n in pm:
		s.append(["Plane", "m", n, ["plane"] + pm[n]])
	s.append(["Plane", "c", "Plane", ["v3"]])
	s.append(["Plane", "c", "Plane", ["v3n", "f"]])
	s.append(["Plane", "c", "Plane", ["v3n", "v3"]])
	s.append(["Plane", "c", "Plane", ["v3", "v3", "v3"]])
	s.append(["Plane", "c", "Plane", ["f", "f", "f", "f"]])
	s.append(["Plane", "op", "==", ["plane", "plane"]])
	s.append(["Plane", "neg", "-", ["plane"]])

	var v4m := {"abs": [], "dot": ["v4"], "is_equal_approx": ["v4"], "length": [], "length_squared": [], "lerp": ["v4", "t"], "normalized": []}
	for n in v4m:
		s.append(["Vector4", "m", n, ["v4"] + v4m[n]])
	for op in ["+", "-", "*", "=="]:
		s.append(["Vector4", "op", op, ["v4", "v4"]])
	s.append(["Vector4", "op", "*", ["v4", "f"]])
	s.append(["Vector4", "op", "/", ["v4", "fpos"]])
	s.append(["Vector4", "neg", "-", ["v4"]])

	s.append(["Projection", "c", "Projection", ["v4", "v4", "v4", "v4"]])
	s.append(["Projection", "c", "Projection", ["xform"]])
	s.append(["Projection", "op", "*", ["proj", "proj"]])
	s.append(["Projection", "op", "*", ["proj", "v4"]])
	s.append(["Projection", "op", "==", ["proj", "proj"]])

	# str, var_to_str, truthiness and Dictionary keys
	for k in [["Vector3", "v3nz"], ["Vector3i", "v3inz"], ["Basis", "basis"], ["Transform3D", "xform"], ["Quaternion", "quat"], ["AABB", "aabb"], ["Plane", "plane"], ["Vector4", "v4"], ["Projection", "proj"]]:
		s.append([k[0], "str", "str", [k[1]]])
		s.append([k[0], "vts", "var_to_str", [k[1]]])
		s.append([k[0], "dkey", "has", [k[1], k[1]]])
	for k in [["Vector3", "v3"], ["Basis", "basis"], ["Transform3D", "xform"], ["Quaternion", "quat"], ["AABB", "aabb"], ["Plane", "plane"], ["Vector4", "v4"], ["Projection", "proj"]]:
		s.append([k[0], "not", "not", [k[1]]])
	# Variant: floats in str() and var_to_str(), the 2D value types
	for i in 3:
		s.append(["float", "str", "str", ["wide"]])
		s.append(["float", "vts", "var_to_str", ["wide"]])
	for k in [["Vector2", "vec2"], ["Color", "color"], ["Rect2", "rect2"], ["Transform2D", "xform2d"]]:
		s.append([k[0], "str", "str", [k[1]]])
		s.append([k[0], "vts", "var_to_str", [k[1]]])
		s.append([k[0], "dkey", "has", [k[1], k[1]]])
		s.append([k[0], "not", "not", [k[1]]])
		s.append([k[0], "op", "==", [k[1], k[1]]])
	return s

# ---------------------------------------------------------------------------------- run
func static_call(group: String, name: String, a: Array):
	match group + "." + name:
		"Vector3.octahedron_decode": return Vector3.octahedron_decode(a[0])
		"Basis.from_euler": return Basis.from_euler(a[0], a[1])
		"Basis.from_scale": return Basis.from_scale(a[0])
		"Basis.looking_at": return Basis.looking_at(a[0], a[1], a[2])
		"Quaternion.from_euler": return Quaternion.from_euler(a[0])
	push_error("no static " + group + "." + name)
	return null

func source(kind: String, group: String, name: String, n: int) -> String:
	var names := []
	for i in n:
		names.append("a%d" % i)
	match kind:
		"m": return "a0.%s(%s)" % [name, ", ".join(names.slice(1))]
		"c": return "%s(%s)" % [group, ", ".join(names)]
		"op": return "a0 %s a1" % name
		"neg": return "-a0"
		"not": return "not a0"
		"str": return "str(a0)"
		"vts": return "var_to_str(a0)"
		"dkey": return "{a0: 1}.has(a1)"
	push_error("unknown kind " + kind)
	return ""

func evaluate(kind: String, group: String, name: String, a: Array):
	if kind == "s":
		return static_call(group, name, a)
	var names := PackedStringArray()
	for i in a.size():
		names.append("a%d" % i)
	var e := Expression.new()
	var src := source(kind, group, name, a.size())
	if e.parse(src, names) != OK:
		push_error("cannot parse %s: %s" % [src, e.get_error_text()])
		return null
	var r = e.execute(a)
	if e.has_execute_failed():
		push_error("%s failed: %s" % [src, e.get_error_text()])
	return r

func _init() -> void:
	quit() # first: a script error below must not leave Godot running
	var out_path: String = OS.get_cmdline_user_args()[-1]
	rng.seed = SEED
	var cases := []
	for entry in spec():
		for i in CASES:
			var a := args_for(entry[3], i)
			var r = evaluate(entry[1], entry[0], entry[2], a)
			var ea := []
			for x in a:
				ea.append(enc(x))
			cases.append({"g": entry[0], "k": entry[1], "n": entry[2], "a": ea, "r": enc(r)})
	var file := FileAccess.open(out_path, FileAccess.WRITE)
	file.store_string(JSON.stringify({"godot": Engine.get_version_info().string, "seed": SEED, "cases": cases}, "", false))
	file.close()
