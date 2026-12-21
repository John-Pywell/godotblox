extends RefCounted
## The elements of a typed array are of its type: a method that Vector2 and Vector3 both have gives
## Vector3's result on an element that is a Vector3 with a z of 0, which nothing tells from a
## Vector2 when the script runs.

const FLAT: Array[Vector3] = [Vector3(1, 0, 0), Vector3(0, 1, 0)]
const WRITTEN = [Vector3(2, 0, 0), Vector3(0, 3, 0)]

var kept: PackedVector3Array = [Vector3(1, 0, 0), Vector3(0, 1, 0)]
var made := PackedVector3Array([Vector3(1, 0, 0), Vector3(0, 2, 0)])
var plane: Array[Vector2] = [Vector2(1, 0), Vector2(0, 1)]


class Probe:
	func angle_to(_to: Vector3) -> String:
		return "probe"


func corners() -> Array[Vector3]:
	return [Vector3(3, 0, 0), Vector3(0, 3, 0)]


static func packed() -> PackedVector3Array:
	return PackedVector3Array([Vector3(4, 0, 0), Vector3(0, 4, 0)])


func given(points: Array[Vector3], flat: PackedVector2Array) -> String:
	return str(points[0].cross(points[1]), " ", flat[0].cross(flat[1]))


# What `a` and `b` are is not said: the Vector3 each call is given says it.
func loose(a, b) -> String:
	return str(a.cross(Vector3.BACK), " ", (a - b).cross(Vector3.RIGHT), " ", a.angle_to(Vector3(1, 0, 0)))


func angle(a) -> String:
	return str(a.angle_to(Vector3(1, 0, 0)))


# What `by` and `off` are is not said either: what a Vector3 is multiplied by, added to or taken from is one.
func scaled(by, off) -> String:
	var moved = Vector3(1, 0, 0) * by + off
	return str(moved, " ", (off - Vector3(0, 1, 0)).min_axis_index(), " ", (by * Vector3(0, 1, 0)).min_axis_index())


func run() -> Array:
	var lines := []
	lines.append(str(kept[0], " ", kept[0].cross(kept[1]), " ", made[0].cross(made[1])))
	lines.append(str(FLAT[0].cross(FLAT[1]), " ", WRITTEN[0].cross(WRITTEN[1])))
	lines.append(str(plane[0], " ", plane[0].cross(plane[1])))
	lines.append(str(corners()[0].cross(corners()[1]), " ", packed()[1].cross(packed()[0])))
	lines.append(given(FLAT, PackedVector2Array([Vector2(1, 0), Vector2(0, 2)])))
	var copy := kept
	var edge = copy[1] - copy[0]
	var corner = copy[0]
	lines.append(str(edge.cross(corner), " ", corner.min_axis_index(), " ", corner.maxf(0.5)))
	var total := Vector3.ZERO
	for point in kept:
		total += point.cross(Vector3(1, 2, 0))
		lines.append(str(point, " ", point.min_axis_index()))
	lines.append(str(total))
	for point in [Vector3(1, 0, 0), Vector3(0, 1, 0)]:
		lines.append(str(point.cross(kept[0]), " ", point.min_axis_index()))
	lines.append(str(kept.slice(1)[0].cross(kept[0]), " ", FLAT.back().cross(FLAT.front())))
	lines.append(str(FLAT.duplicate()[1].angle_to(FLAT[0]), " ", (kept + made)[3].cross(kept[0])))
	var moved := Transform3D(Basis.IDENTITY, Vector3(0, 1, 0)) * kept
	lines.append(str(moved[0], " ", moved[0].min_axis_index(), " ", (kept * Transform3D.IDENTITY)[1]))
	lines.append(str((kept if total.x > 100.0 else made)[1].cross(made[0])))
	var anything = [Vector3(0, 5, 0), Vector3(5, 0, 0)]
	lines.append(str((anything as PackedVector3Array)[0].cross(anything[1])))
	var shape := ConvexPolygonShape3D.new()
	shape.points = PackedVector3Array([Vector3(6, 0, 0), Vector3(0, 6, 0), Vector3(0, 0, 6), Vector3(0, 0, 0)])
	lines.append(str(shape.points[0].cross(shape.points[1]), " ", shape.get_points()[1].min_axis_index()))
	lines.append(loose(Vector3(0, 1, 0), Vector3(1, 0, 0)))
	lines.append(str(angle(Vector3(0, 1, 0)), " ", angle(Probe.new())))
	lines.append(scaled(2.0, Vector3(0, 1, 0)))
	return lines
