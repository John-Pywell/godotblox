--!nonstrict
-- The picture of a SubViewport on a surface of the 3D world: a part of Stage.luau.
--
-- Such a picture is drawn by scripts, so a driver shows it on a panel: a flat rectangle that lies
-- where the picture is on the surface. Of a shape that isn't flat only one side has it, the largest
-- whose corners say how it lies there; the others have the plain colour of the material.
--
--     Panels.pictured(look) -> texture, glows      the ViewportTexture a look shows, if it shows one,
--                                                  and whether that is its glow ("too": the
--                                                  surface has the same picture under its glow)
--     Panels.faceOf(arrays, primitive, look) -> face or nil
--         middle (metres), right, up, back (unit vectors), size, whole (the surface is nothing else),
--         region {u, v, across, down} of the picture, 0 to 1; across is negative if it is mirrored
--     Panels.add(piece, texture), Panels.remove(piece), Panels.frame(): keep the pictures up to date

local Renderer = require("../render/Renderer")
local Platform = require("../core/Platform")

local vcreate, cross, dot, magnitude, normalize = vector.create, vector.cross, vector.dot, vector.magnitude, vector.normalize
local ARRAY_VERTEX, ARRAY_TEX_UV, ARRAY_INDEX = 0, 4, 12
local PRIMITIVE_TRIANGLE_STRIP = 4
-- Triangles lie in one plane when their normals and distances differ by less.
local SAME = 1e-3
-- How far a corner may be from where the picture's directions put it (a share of the picture).
local OFF = 0.02
-- A side whose triangles cover less of its rectangle than this is not taken for one.
local FULL = 0.6
-- A side with less of the picture than this is a facet of something round.
local LEAST_PART = 0.1

local Panels = {}

local showing = {} -- piece -> its ViewportTexture
local warned = {}

function Panels.warnOnce(text: string)
	if not warned[text] then
		warned[text] = true
		Platform.warn(text)
	end
end

function Panels.pictured(look)
	local texture, glows = look.glowTexture, true
	if texture == nil or texture._find_viewport == nil then
		texture, glows = look.texture, false
	end
	if texture and texture._find_viewport then
		return texture, if glows and texture == look.texture then "too" else glows
	end
	return nil, false
end

local function sidesOf(arrays, primitive: number, look)
	local vertices, uvs, index = arrays[ARRAY_VERTEX], arrays[ARRAY_TEX_UV], arrays[ARRAY_INDEX]
	if vertices == nil or uvs == nil or uvs.n == 0 then
		return {}, 0
	end
	local scale, offset = look.uvScale, look.uvOffset
	local total = if index and index.n > 0 then index.n else vertices.n
	local sides, whole = {}, 0
	local strip = primitive == PRIMITIVE_TRIANGLE_STRIP
	local function corner(i: number)
		local k = if index and index.n > 0 then index[i] else i
		local uv = uvs[k]
		return { at = vertices[k], u = uv.x * scale.x + offset.x, v = uv.y * scale.y + offset.y }
	end
	for i = 0, total - 3, if strip then 1 else 3 do
		local a, b, c = corner(i), corner(i + 1), corner(i + 2)
		if strip and i % 2 == 1 then
			b, c = c, b
		end
		local normal = cross(c.at - a.at, b.at - a.at) -- (Godot's front is clockwise)
		local area = magnitude(normal) / 2
		if area == 0 then
			continue
		end
		normal = normalize(normal)
		whole += area
		local far = dot(normal, a.at)
		local side = nil
		for _, held in sides do
			if magnitude(held.normal - normal) < SAME and math.abs(held.far - far) < SAME then
				side = held
				break
			end
		end
		if side == nil then
			side = { normal = normal, far = far, area = 0, corners = {}, best = 0 }
			table.insert(sides, side)
		end
		if area > side.best then
			side.best, side.a, side.b, side.c = area, a, b, c
		end
		side.area += area
		for _, one in { a, b, c } do
			table.insert(side.corners, one)
		end
	end
	return sides, whole
end

-- The rectangle in which a side shows the picture, or nil when it doesn't lie straight on it.
local function rectangle(side, whole: number)
	local a, b, c = side.a, side.b, side.c
	local p, q = b.at - a.at, c.at - a.at
	local bu, bv, cu, cv = b.u - a.u, b.v - a.v, c.u - a.u, c.v - a.v
	local det = bu * cv - bv * cu
	if math.abs(det) < 1e-9 then
		return nil
	end
	local across, down = (p * cv - q * bv) / det, (q * bu - p * cu) / det -- metres for the whole picture
	local wide, high = magnitude(across), magnitude(down)
	if math.abs(dot(across, down)) > OFF * wide * high then
		return nil
	end
	local u0, v0, u1, v1 = math.huge, math.huge, -math.huge, -math.huge
	for _, one in side.corners do
		if magnitude(a.at + across * (one.u - a.u) + down * (one.v - a.v) - one.at) > OFF * math.max(wide, high) then
			return nil
		end
		u0, v0, u1, v1 = math.min(u0, one.u), math.min(v0, one.v), math.max(u1, one.u), math.max(v1, one.v)
	end
	if u0 < -OFF or v0 < -OFF or u1 > 1 + OFF or v1 > 1 + OFF then
		return nil -- (it would repeat)
	end
	local size = vcreate(wide * (u1 - u0), high * (v1 - v0), 0)
	if side.area < FULL * size.x * size.y or (u1 - u0) * (v1 - v0) < LEAST_PART then
		return nil
	end
	local right, up, back = across / wide, down / -high, side.normal
	local region = { u0, v0, u1 - u0, v1 - v0 }
	if dot(cross(right, up), back) < 0 then
		right = -right
		region = { u1, v0, u0 - u1, v1 - v0 }
	end
	return { right = right, up = up, back = back, size = size, region = region, whole = side.area > whole * (1 - SAME),
		middle = a.at + across * ((u0 + u1) / 2 - a.u) + down * ((v0 + v1) / 2 - a.v) }
end

function Panels.faceOf(arrays, primitive: number, look)
	local sides, whole = sidesOf(arrays, primitive, look)
	table.sort(sides, function(a, b)
		return a.area > b.area
	end)
	for _, side in sides do
		local face = rectangle(side, whole)
		if face then
			return face
		end
	end
	return nil
end

function Panels.add(piece, texture)
	showing[piece] = texture
	piece.target, piece.version = nil, nil
end

function Panels.remove(piece)
	showing[piece] = nil
end

function Panels.reset()
	showing = {}
end

-- The pictures that were drawn anew. The renderer draws a viewport from when it is first asked for.
function Panels.frame(driver)
	for piece, texture in showing do
		if not piece.drawn then
			continue
		end
		local viewport = texture:_find_viewport()
		if viewport == nil or Renderer.gfx() == nil then
			continue
		end
		if rawget(viewport, "_camera3d") then
			Panels.warnOnce("Stage: the picture of a viewport with a Camera3D is not shown on a surface")
			continue
		end
		local target = Renderer.viewportTarget(viewport)
		if piece.wide ~= target.w or piece.high ~= target.h then
			-- (a Sprite3D is as big as its picture)
			local first = piece.wide == nil
			piece.wide, piece.high = target.w, target.h
			if not first then
				texture:emit_changed()
			end
		end
		if piece.target ~= target or piece.version ~= target.src.ver then
			piece.target, piece.version = target, target.src.ver
			driver.picture(piece.part, target.img, target.w, target.h)
		end
	end
end

return Panels
