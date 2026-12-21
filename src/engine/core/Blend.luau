--!nonstrict
--!native
-- What Animation::interpolate_variant and its relatives (scene/resources/animation.cpp, Godot 4.5)
-- do with the value types that are tables: one function per metatable in each list, for
-- animations and tweens. Numbers, vectors and arrays are up to the caller.
--
--   interpolate[mt](a, b, c)
--   cubic[mt](a, b, pre, post, c, bT, preT, postT)
--   add[mt](a, b)            the sum, as a relative tween means it: rotations one after the other
--   difference[mt](a, b)     what `blend` has to be given to go from b to a
--   blend[mt](a, b, c)       a and the part c of b
--   zero[mt]                 Variant::zero
--
-- `slerp`, `slerpFromIdentity` and `multiply` work on rotations taken apart, a vector (x, y, z)
-- and w, for the tracks of many bones: they make no table.

local Types = require("./Types")
local MathFns = require("./MathFns")

local V3 = Types.V3
local Vector4 = Types.Vector4
local Basis = Types.Basis
local Quaternion = Types.Quaternion
local Transform2D = Types.Transform2D
local Transform3D = Types.Transform3D
local AABB = Types.AABB
local Plane = Types.Plane

local cubicInTime = MathFns.cubic_interpolate_in_time
local vectorCubic = V3.cubic_interpolate_in_time
local newBasis, newXform = Basis.raw, Transform3D.raw

local interpolate, cubic, add, difference, blend, zero = {}, {}, {}, {}, {}, {}

interpolate[Vector4] = Vector4.lerp
cubic[Vector4] = function(a, b, pre, post, c, bT, preT, postT)
	return Vector4.new(
		cubicInTime(a.x, b.x, pre.x, post.x, c, bT, preT, postT),
		cubicInTime(a.y, b.y, pre.y, post.y, c, bT, preT, postT),
		cubicInTime(a.z, b.z, pre.z, post.z, c, bT, preT, postT),
		cubicInTime(a.w, b.w, pre.w, post.w, c, bT, preT, postT)
	)
end
add[Vector4] = function(a, b)
	return a + b
end
difference[Vector4] = function(a, b)
	return a - b
end
blend[Vector4] = function(a, b, c)
	return a + b * c
end
zero[Vector4] = Vector4.new(0, 0, 0, 0)

interpolate[Plane] = function(a, b, c)
	return Plane.new(V3.lerp(a.normal, b.normal, c), a.d + (b.d - a.d) * c)
end
cubic[Plane] = function(a, b, pre, post, c, bT, preT, postT)
	return Plane.new(vectorCubic(a.normal, b.normal, pre.normal, post.normal, c, bT, preT, postT),
		cubicInTime(a.d, b.d, pre.d, post.d, c, bT, preT, postT))
end
add[Plane] = function(a, b)
	return Plane.new(a.normal + b.normal, a.d + b.d)
end
difference[Plane] = function(a, b)
	return Plane.new(a.normal - b.normal, a.d - b.d)
end
blend[Plane] = function(a, b, c)
	return Plane.new(a.normal + b.normal * c, a.d + b.d * c)
end
zero[Plane] = Plane.new(V3.ZERO, 0)

interpolate[AABB] = function(a, b, c)
	return AABB.new(V3.lerp(a.position, b.position, c), V3.lerp(a.size, b.size, c))
end
cubic[AABB] = function(a, b, pre, post, c, bT, preT, postT)
	return AABB.new(vectorCubic(a.position, b.position, pre.position, post.position, c, bT, preT, postT),
		vectorCubic(a.size, b.size, pre.size, post.size, c, bT, preT, postT))
end
add[AABB] = function(a, b)
	return AABB.new(a.position + b.position, a.size + b.size)
end
difference[AABB] = function(a, b)
	return AABB.new(a.position - b.position, a.size - b.size)
end
blend[AABB] = function(a, b, c)
	return AABB.new(a.position + b.position * c, a.size + b.size * c)
end
zero[AABB] = AABB.new(V3.ZERO, V3.ZERO)

-- (Transposed: Godot interpolates the rows and makes the columns of the result of them.)
local function basisCubic(a, b, pre, post, c, bT, preT, postT)
	return Basis.transposed(newBasis(vectorCubic(a.x, b.x, pre.x, post.x, c, bT, preT, postT),
		vectorCubic(a.y, b.y, pre.y, post.y, c, bT, preT, postT),
		vectorCubic(a.z, b.z, pre.z, post.z, c, bT, preT, postT)))
end
interpolate[Basis] = Basis.lerp
cubic[Basis] = basisCubic
add[Basis] = function(a, b)
	return a * b
end
difference[Basis] = function(a, b)
	return Basis.inverse(b) * a
end
blend[Basis] = function(a, b, c)
	return newBasis(a.x + b.x * c, a.y + b.y * c, a.z + b.z * c)
end
zero[Basis] = Basis.IDENTITY

interpolate[Quaternion] = Quaternion.slerp
cubic[Quaternion] = Quaternion.spherical_cubic_interpolate_in_time
add[Quaternion] = function(a, b)
	return a * b
end
difference[Quaternion] = function(a, b)
	return Quaternion.inverse(b) * a
end
blend[Quaternion] = function(a, b, c)
	return a * Quaternion.slerp(Quaternion.IDENTITY, b, c)
end
zero[Quaternion] = Quaternion.IDENTITY

interpolate[Transform2D] = Transform2D.interpolate_with
cubic[Transform2D] = function(a, b, pre, post, c, bT, preT, postT)
	return Transform2D.new(vectorCubic(a.x, b.x, pre.x, post.x, c, bT, preT, postT),
		vectorCubic(a.y, b.y, pre.y, post.y, c, bT, preT, postT),
		vectorCubic(a.origin, b.origin, pre.origin, post.origin, c, bT, preT, postT))
end
add[Transform2D] = Transform2D.mul
difference[Transform2D] = function(a, b)
	return Transform2D.mul(Transform2D.affine_inverse(b), a)
end
blend[Transform2D] = function(a, b, c)
	return Transform2D.mul(a, Transform2D.interpolate_with(Transform2D.IDENTITY, b, c))
end
zero[Transform2D] = Transform2D.IDENTITY

interpolate[Transform3D] = Transform3D.interpolate_with
cubic[Transform3D] = function(a, b, pre, post, c, bT, preT, postT)
	return newXform(basisCubic(a.basis, b.basis, pre.basis, post.basis, c, bT, preT, postT),
		vectorCubic(a.origin, b.origin, pre.origin, post.origin, c, bT, preT, postT))
end
add[Transform3D] = Transform3D.mul
difference[Transform3D] = function(a, b)
	return Transform3D.mul(Transform3D.affine_inverse(b), a)
end
blend[Transform3D] = function(a, b, c)
	return Transform3D.mul(a, Transform3D.interpolate_with(Transform3D.IDENTITY, b, c))
end
zero[Transform3D] = Transform3D.IDENTITY

local function dot(av, aw: number, bv, bw: number): number
	return av.x * bv.x + av.y * bv.y + av.z * bv.z + aw * bw
end

local function isUnit(v, w: number): boolean
	return math.abs(dot(v, w, v, w) - 1) < 0.001
end

-- Quaternion::slerp (the identity for a rotation that is not normalized, as there).
local function slerp(av, aw: number, bv, bw: number, t: number)
	if not isUnit(av, aw) or not isUnit(bv, bw) then
		return V3.ZERO, 1
	end
	local cosom = dot(av, aw, bv, bw)
	if cosom < 0 then
		cosom, bv, bw = -cosom, -bv, -bw
	end
	local from, to = 1 - t, t
	if 1 - cosom > 0.00001 then
		local omega = math.acos(cosom)
		local sinom = math.sin(omega)
		from, to = math.sin(from * omega) / sinom, math.sin(to * omega) / sinom
	end
	return av * from + bv * to, aw * from + bw * to
end

local function slerpFromIdentity(v, w: number, t: number)
	return slerp(V3.ZERO, 1, v, w, t)
end

-- a * b
local function multiply(av, aw: number, bv, bw: number)
	return bv * aw + av * bw + vector.cross(av, bv), aw * bw - (av.x * bv.x + av.y * bv.y + av.z * bv.z)
end

return {
	interpolate = interpolate, cubic = cubic, add = add, difference = difference, blend = blend, zero = zero,
	slerp = slerp, slerpFromIdentity = slerpFromIdentity, multiply = multiply,
}
