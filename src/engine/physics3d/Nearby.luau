--!nonstrict
--!native
-- What a simulation outside (Delegated.luau) has of the bodies that it does not move: the
-- shapes, and of a mesh the few triangles, that are near a body it does move. They are made when
-- such a body comes near and freed a while after it has gone, so that a level costs the
-- simulation nothing where nothing happens.
--
-- A solid is {object, entry, handle (the driver's), scale, needed (the tick it was last near
-- something)}. An entry has its solids in `_solids`, by group of triangles or 0.

local Types = require("../core/Types")
local Pieces = require("./Pieces")
local Shapes = require("./Shapes")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local tmul, affineInverse = Transform3D.mul, Transform3D.affine_inverse
local vcreate, vabs = vector.create, vector.abs
local vmin, vmax = vector.min, vector.max
local magnitude = vector.magnitude
local band = bit32.band

-- What is looked for round a body: this far, and as far as it gets in this many seconds, but no further than
-- MOST (a body that was put somewhere else has the speed of the jump for a moment).
local REACH = 0.5
local AHEAD = 0.6
local MOST = 20
-- Ticks between two looks round a body.
local EVERY = 8
-- Ticks that a solid is kept when nothing is near it, and between two times they are gone over; and
-- how many are freed in a tick at most, as each costs the simulation time.
local KEPT = 600
local SWEEP = 60
local FREED = 12
-- How many are made in a tick at most, of those that a body doesn't reach at once: with some left, it looks
-- round again in the next tick.
local MADE = 24
-- How far a body gets till well after the next tick (seconds).
local SOON = 3 / 60
-- Scales that differ by less than this are the same.
local SAME_SCALE = 1e-4

local Nearby = {}
Nearby.__index = Nearby

-- `made(object, handle)` is called for every solid, `met(object)` for every body of the engine's
-- that another one comes near.
function Nearby.new(driver, made, met)
	return setmetatable({ driver = driver, made = made, met = met, tick = 0, solids = {}, found = {}, old = {}, room = MADE }, Nearby)
end

local function forget(self, solid)
	solid.entry._solids[solid.group] = nil
	solid.object._held[solid] = nil
	self.solids[solid] = nil
	self.driver.free(solid.handle)
end

local function make(self, entry, group: number)
	local object = entry.object
	local frame = Transform3D.orthonormalized(object._t)
	local t = tmul(affineInverse(frame), entry.world)
	local pieces = {}
	if entry.shape.concave then
		Pieces.group(entry.shape, group, t, pieces)
	else
		Pieces.of(entry.shape, t, pieces)
	end
	local solid = { object = object, entry = entry, group = group, scale = Basis.get_scale(object._t.basis) }
	solid.handle = self.driver.solid({
		t = frame, pieces = pieces, friction = object._friction, bounce = object._bounce, layer = object._layer,
		linear = object._linear, angular = object._angular, object = object,
	})
	entry._solids[group] = solid
	object._held = object._held or {}
	object._held[solid] = true
	self.solids[solid] = true
	self.made(object, solid.handle)
	return solid
end

local function need(self, entry, group: number)
	local solids = entry._solids
	if solids == nil then
		solids = {}
		entry._solids = solids
	end
	local solid = solids[group] or make(self, entry, group)
	solid.needed = self.tick
end

-- The box lo..hi of the world, in the space of an entry's shape.
local function inside(entry, lo, hi)
	local inv = entry.inv
	if inv == nil then
		inv = affineInverse(entry.world)
		entry.inv = inv
	end
	local c, h = (lo + hi) * 0.5, (hi - lo) * 0.5
	local X, Y, Z = inv.basis.x, inv.basis.y, inv.basis.z
	local centre = X * c.x + Y * c.y + Z * c.z + inv.origin
	local reach = vabs(X) * h.x + vabs(Y) * h.y + vabs(Z) * h.z
	return centre - reach, centre + reach
end

-- Sees to it that everything the body may run into soon is there.
function Nearby.around(self, body)
	if body._lookedAt and self.tick - body._lookedAt < EVERY then
		return
	end
	local lo, hi
	for _, entry in body._shapes do
		if entry._leaf then
			lo = if lo then vmin(lo, entry.lo) else entry.lo
			hi = if hi then vmax(hi, entry.hi) else entry.hi
		end
	end
	if lo == nil then
		return
	end
	body._lookedAt = self.tick
	local speed = magnitude(body._linear)
	local reach, soon = math.min(REACH + speed * AHEAD, MOST), math.min(REACH + speed * SOON, MOST)
	reach, soon = vcreate(reach, reach, reach), vcreate(soon, soon, soon)
	local soonLo, soonHi = lo - soon, hi + soon
	lo -= reach
	hi += reach
	local left = false
	local found, mask = self.found, body._mask
	local count = body._space._tree:cull(lo, hi, found)
	local met = nil
	for i = 1, count do
		local entry = found[i]
		local object = entry.object
		if object._sim and object ~= body then
			if not object._active and (band(object._layer, mask) ~= 0 or band(body._layer, object._mask) ~= 0) then
				met = met or {}
				met[object] = true
			end
		elseif object ~= body and object.kind == "body" and band(object._layer, mask) ~= 0 then
			local shape = entry.shape
			if shape.concave then
				local from, to = inside(entry, soonLo, soonHi)
				shape:groups(from, to, function(group)
					need(self, entry, group)
				end)
				from, to = inside(entry, lo, hi)
				shape:groups(from, to, function(group)
					if entry._solids and entry._solids[group] then
						need(self, entry, group)
					elseif self.room > 0 then
						self.room -= 1
						need(self, entry, group)
					else
						left = true
					end
				end)
			elseif shape.kind ~= Shapes.SEPARATION_RAY then
				need(self, entry, 0)
			end
		end
	end
	table.clear(found)
	if left then
		body._lookedAt = self.tick - EVERY + 1 -- (the rest in the next tick)
	end
	for object in met or {} do
		self.met(object)
	end
end

-- The body has moved, or has got another velocity: its solids go along.
function Nearby.moved(self, object)
	local held = object._held
	if held == nil or next(held) == nil then
		return
	end
	local scale = Basis.get_scale(object._t.basis)
	local frame = Transform3D.orthonormalized(object._t)
	for solid in table.clone(held) do
		if magnitude(solid.scale - scale) > SAME_SCALE then
			forget(self, solid)
		else
			self.driver.move(solid.handle, frame, object._linear, object._angular)
		end
	end
end

-- The body is another: its solids are made anew when they are next needed.
function Nearby.drop(self, object)
	for solid in table.clone(object._held or {}) do
		forget(self, solid)
	end
end

function Nearby.step(self)
	self.tick += 1
	self.room = MADE
	local old = self.old
	if #old == 0 and self.tick % SWEEP == 0 then
		for solid in self.solids do
			if self.tick - solid.needed > KEPT then
				table.insert(old, solid)
			end
		end
	end
	for _ = 1, math.min(FREED, #old) do
		local solid = table.remove(old)
		-- (something may have come near it again, or done away with it)
		if self.solids[solid] and self.tick - solid.needed > KEPT then
			forget(self, solid)
		end
	end
end

return Nearby
