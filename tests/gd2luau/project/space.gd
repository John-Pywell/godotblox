# 3D value types: constructors, constants, operators, methods, component and index writes,
# typed defaults, str() and untyped dispatch.
class_name Space
extends RefCounted

var xform := Transform3D()
var flat: Vector3
var box: AABB


func run() -> Array:
	var out := []
	var v := Vector3(1, 2, 3)
	var w := Vector3i(4, 5, 6)
	out.append(str(v + Vector3(w)))
	out.append(str(v * 2.0, " ", -v))
	out.append(str(Vector3.UP.cross(Vector3.RIGHT)))
	out.append(str(v.length_squared()))
	v.z = 0
	out.append(str(v))
	v[2] = 7
	out.append(str(v.z))
	out.append(str(flat))
	xform.origin.y = 4
	xform = xform.rotated(Vector3.UP, PI / 2)
	out.append(str(xform.origin.snappedf(0.001)))
	out.append(str((xform * Vector3(1, 0, 0)).snappedf(0.001)))
	var b := Basis.from_euler(Vector3(0, PI, 0))
	out.append(str(b.get_euler().snappedf(0.001)))
	out.append(str(b[0].snappedf(0.001)))
	var q := Quaternion(Vector3.UP, PI / 2)
	out.append(str((q * Vector3.FORWARD).snappedf(0.001)))
	out.append(str(q.get_angle()))
	box.size = Vector3.ONE
	box.position.x = -1
	out.append(str(box, " ", box.end, " ", box.get_volume()))
	var p := Plane(Vector3.UP, 2)
	out.append(str(p.distance_to(Vector3(0, 5, 0)), " ", p.x, p.y))
	var u = Vector3(0, 3, 4)
	out.append(str(u.length(), " ", u.normalized()))
	var u2 = Vector2(3, 4)
	out.append(str(u2.length(), " ", u2.normalized()))
	out.append(str(Vector4(1, 2, 3, 4).dot(Vector4.ONE)))
	var ident = Basis()
	var turned = b
	out.append(str(Transform3D() == Transform3D.IDENTITY, Basis() != b, true if ident else false, true if turned else false))
	out.append(var_to_str(Vector3(1, 0.5, -2)))
	var d := {Vector3(1, 1, 1): "v", Basis(): "b"}
	out.append(str(d[Vector3.ONE], d[Basis.IDENTITY], d.size()))
	out.append(str(typeof(v) == TYPE_VECTOR3, typeof(b) == TYPE_BASIS, v is Vector3, b is Basis))
	var lo := Vector3(1, 2, 3)
	var hi := Vector3(1, 2, 4)
	out.append(str(lo < hi, lo > hi, lo <= lo, hi >= lo, Vector2(1, 5) < Vector2(2, 0)))
	var zero := 0.0
	zero *= -1.0
	out.append(str(zero, " ", 0.1 + 0.2, " ", 123.456789012345678, " ", 0.00001))
	return out
