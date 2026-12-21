--!nonstrict
-- CPUParticles3D and GPUParticles3D on the stage: a part of Stage.luau, which calls it.
--
-- An emitter is drawn in one of two ways:
--   * spray   flat pictures that face the camera, and little plain balls: the platform's own
--             emitters do them (Spray.luau). A steady one is told its rate once and costs
--             nothing more; one that lets out its particles in bursts is told how many, each frame.
--   * swarm   any other mesh, or forces that no emitter knows of: a part for each particle, moved
--             every frame (Swarm.luau). Only as long as one is alive.
-- A node that emits nothing and has no particles left is not looked at again until it does.
--
-- What is left out: trails, sub-emitters, attractors, collisions, turbulence, `emit_particle`,
-- `request_particles_process`, inherited velocity, the velocities that ParticleProcessMaterial has
-- beyond CPUParticles3D (radial, directional, their limit), the frames of a picture in a swarm,
-- and `preprocess` in a spray.

local Class = require("../core/Class")
local Node3D = require("../scene/Node3D").Node3D
local Camera3D = require("../scene/Node3D").Camera3D
local Recipe = require("./Recipe")
local Spray = require("./Spray")
local Swarm = require("./Swarm")
local Looks = require("./Looks")

local vcreate, cross, normalize, magnitude = vector.create, vector.cross, vector.normalize, vector.magnitude
local cos, sin, floor = math.cos, math.sin, math.floor
local FACE_Z = 2 -- PlaneMesh.FACE_Z
local ALIGN_BILLBOARD, ALIGN_BILLBOARD_Y = 1, 3 -- GPUParticles3D.TRANSFORM_ALIGN_*
-- What passes at once of the time before the first frame (seconds).
local PREPARED_STEP = 1 / 30
-- A ball counts as round when its height is this close to its width (a share of it).
local ROUND = 0.3
-- A colour is told again when it has changed by this much.
local VISIBLE_CHANGE = 1 / 64

local Particles = {
	-- An emitter whose forces only a swarm can follow becomes one if it has no more particles than this.
	few = 64,
	-- A swarm has no more particles than this: one with more shows this many of them.
	most = 256,
}

-- What Stage.luau gives: driver(), scale(), count(more parts), look(state, mesh, surface), shapes(mesh,
-- surface, look, inverted), uses(state, material: it is told of changes), hold(source), release(source), addPiece, clear, put, moved(part, frame).
local stage = nil
local live = {} -- states that emit, or have particles in the air
local sending, counts, sent = {}, {}, 0 -- parts that let out particles once everything is in its place

function Particles.setup(given)
	stage, live, sent = given, {}, 0
end

---------------------------------------------------------------------------------------------
-- Which way
---------------------------------------------------------------------------------------------
local function isFlat(mesh): boolean
	local C = Class.byName
	return Class.isInstance(mesh, C.QuadMesh) or (Class.isInstance(mesh, C.PlaneMesh) and mesh.orientation == FACE_Z)
end

-- What an emitter could show for this mesh: the size of its picture and whether it is a disc.
local function pictureOf(mesh, look, faces: boolean)
	if isFlat(mesh) then
		if look.billboard > 0 or faces then
			return mesh.size, false
		end
	elseif Class.isInstance(mesh, Class.byName.SphereMesh) and look.texture == nil and not mesh.is_hemisphere then
		local wide = mesh.radius * 2
		if math.abs(mesh.height - wide) <= wide * ROUND then
			return vcreate(wide, mesh.height, 0), true
		end
	end
	return nil, false
end

-- -> "spray" with the size of the picture and whether it is a disc, or "swarm", or nil
local function wayOf(state, recipe, look)
	local mesh = recipe.meshes[1]
	local faces = state.node.transform_align
	local size, round = pictureOf(mesh, look, faces == ALIGN_BILLBOARD or faces == ALIGN_BILLBOARD_Y)
	local driver = stage.driver()
	if size and #recipe.meshes == 1 and state.world.main and driver.nozzle and driver.sprays(look)
		and not (Spray.strange(recipe) and recipe.amount <= Particles.few) then
		return "spray", size, round
	end
	return "swarm"
end

---------------------------------------------------------------------------------------------
-- Sprays
---------------------------------------------------------------------------------------------
local function releaseKit(kit)
	for _, item in kit or {} do
		stage.release(item.shape.source)
	end
end

local function drop(state)
	local driver = stage.driver()
	for _, nozzle in state.nozzles or {} do
		driver.free(nozzle.part)
		stage.count(-1)
	end
	stage.clear(state)
	releaseKit(state.kit)
	state.nozzles, state.bodies, state.kit, state.swarm = nil, nil, nil, nil
end

-- The values of Spray.luau in the platform's units.
local function enlarged(values, k: number)
	values.box *= k
	values.speed = { values.speed[1] * k, values.speed[2] * k }
	values.acceleration *= k
	for _, key in values.sizes do
		key[2] *= k
		key[3] *= k
	end
	return values
end

local function placeNozzles(state)
	local t = Node3D.get_global_transform(state.node)
	local basis, scale = t.basis, stage.scale()
	local driver = stage.driver()
	local function on(v)
		return basis.x * v.x + basis.y * v.y + basis.z * v.z
	end
	for _, nozzle in state.nozzles do
		local up, right = on(nozzle.up), on(nozzle.right)
		if up == vector.zero or right == vector.zero then
			continue -- (a node shrunk to nothing)
		end
		up = normalize(up)
		local back = cross(right, up)
		if back == vector.zero then
			continue
		end
		back = normalize(back)
		stage.moved(nozzle.part, driver.frame((t.origin + on(nozzle.place)) * scale, cross(up, back), up, back))
	end
	-- What the emitter does in the coordinates of the node depends on how that stands.
	local before = state.basis
	local turned = before == nil or math.abs(magnitude(before.x) - magnitude(basis.x)) > 1e-3
	if not turned and state.recipe.stays and state.recipe.gravity ~= vector.zero then
		turned = magnitude(before.x - basis.x) + magnitude(before.y - basis.y) > 1e-3
	end
	if turned then
		state.basis = basis
		for _, nozzle in state.nozzles do
			local values = enlarged(Spray.values(state.recipe, state.look, nozzle, basis, state.size), scale)
			values.round = state.round
			driver.spray(nozzle.part, values)
		end
	end
end

-- How many particles of a cycle have been let out when it has gone on for `time`.
local function letOut(r, time: number): number
	local amount = r.amount
	local span = (1 - r.explosiveness) * r.lifetime
	if time <= 0 then
		return 0
	end
	return if span <= 0 then amount else math.min(floor(time / span * amount) + 1, amount)
end

local function isSteady(r): boolean
	return not r.once and r.explosiveness == 0
end

local function setRate(state, rate: number)
	if state.rate ~= rate then
		state.rate = rate
		for _, nozzle in state.nozzles do
			stage.driver().rate(nozzle.part, rate / #state.nozzles)
		end
	end
end

local function setPace(state, pace: number)
	if state.pace ~= pace then
		state.pace = pace
		for _, nozzle in state.nozzles do
			stage.driver().pace(nozzle.part, pace)
		end
	end
end

local function spray(state, delta: number): boolean
	local r, node = state.recipe, state.node
	setPace(state, if node:can_process() and r.speed > 0 then 1 else 0)
	if isSteady(r) then
		if node.emitting then
			local life = r.lifetime * (if r.even then 1 else 1 - r.lifeRandom / 2) -- (see Recipe.even)
			setRate(state, r.amount * r.ratio * r.speed / life)
			return true
		end
		setRate(state, 0)
		return false
	end
	setRate(state, 0)
	if not state.going or not (r.once or node.emitting) then
		return false
	elseif state.pace == 0 then
		return true
	end
	local before = state.time
	local now = before + delta * r.speed
	local count
	if now > r.lifetime then
		count = r.amount - letOut(r, before)
		now %= r.lifetime
		if r.once then
			state.going = false
		else
			count += letOut(r, now)
		end
	else
		count = letOut(r, now) - letOut(r, before)
	end
	state.time = now
	state.owed += count * r.ratio
	count = floor(state.owed + 1e-6)
	state.owed -= count
	local nozzles = state.nozzles
	-- In turn, so that each gets as many.
	for i = 1, math.min(count, #nozzles) do
		local nozzle = nozzles[(state.turn + i - 1) % #nozzles + 1]
		sent += 1
		sending[sent], counts[sent] = nozzle.part, count // #nozzles + (if i <= count % #nozzles then 1 else 0)
	end
	state.turn = (state.turn + count) % #nozzles
	return state.going
end

---------------------------------------------------------------------------------------------
-- Swarms
---------------------------------------------------------------------------------------------
-- The shapes that each particle shows.
local function kitOf(state, recipe)
	local kit = {}
	for _, mesh in recipe.meshes do
		for surface = 0, mesh:get_surface_count() - 1 do
			local look = stage.look(state, mesh, surface)
			for _, shape in stage.shapes(mesh, surface, look, false) do
				stage.hold(shape.source)
				table.insert(kit, { shape = shape, look = look, surface = surface })
			end
		end
	end
	return kit
end

-- Whether the parts that there are can show these shapes too.
local function fits(state, kit): boolean
	local old = state.kit
	if old == nil or #old ~= #kit or state.unready then
		return false
	end
	for i, item in kit do
		if item.shape.source ~= old[i].shape.source then
			return false
		end
	end
	return true
end

local function bodyOf(state, index: number)
	local body = state.bodies[index]
	if body == nil then
		body = {}
		for i, item in state.kit do
			local piece = stage.addPiece(state, item.shape.source, item.surface, index, item.shape.middle, item.shape.size, item.shape.density)
			piece.coarse = true
			if piece.part then
				piece.drawn = false
				stage.driver().show(piece.part, false)
			else
				state.unready = true
			end
			body[i] = piece
		end
		state.bodies[index] = body
	end
	return body
end

local function drawPiece(state, piece, look, p, x, y, z, place, rgb, alpha: number)
	local driver, part = stage.driver(), piece.part
	if part == nil then
		return
	end
	local size = p.size
	if look.billboard > 0 or state.faces then
		local eye = state.eye
		if eye == nil then
			return
		end
		local wide = if look.keepScale or state.faces then vcreate(magnitude(x), magnitude(y), magnitude(z)) * size else vector.one
		local a, b, c = eye.x, eye.y, eye.z
		if look.billboard == 2 then
			a = normalize(cross(vcreate(0, 1, 0), c))
			b = vcreate(0, 1, 0)
			c = cross(a, b)
		elseif look.sheet and p.turn ~= 0 then
			local k, s = cos(p.turn), sin(p.turn)
			a, b = a * k - b * s, a * s + b * k
		end
		x, y, z = a * wide.x, b * wide.y, c * wide.z
	else
		x, y, z = x * size.x, y * size.y, z * size.z
	end
	local frame = stage.put(state, piece, x, y, z, place)
	if frame then
		stage.moved(part, frame)
	end
	local tint, shown = Recipe.shown(rgb, alpha, look)
	shown *= state.solid
	if piece.look ~= look or piece.shadow ~= state.shadow then
		piece.look, piece.shadow, piece.tint, piece.alpha = look, state.shadow, tint, shown
		driver.look(part, look, shown, state.shadow, piece.density)
		driver.tint(part, tint, shown)
	elseif magnitude(piece.tint - tint) > VISIBLE_CHANGE or math.abs(piece.alpha - shown) > VISIBLE_CHANGE then
		piece.tint, piece.alpha = tint, shown
		driver.tint(part, tint, shown)
	end
	local drawn = frame ~= nil and shown > 0 and not look.hidden
	if piece.drawn ~= drawn then
		piece.drawn = drawn
		driver.show(part, drawn)
	end
end

local function swarm(state, delta: number): boolean
	local r, node, own = state.recipe, state.node, state.swarm
	local emitting = state.going or (node.emitting and not r.once)
	if not node:can_process() then
		delta = 0
	end
	local t = Node3D.get_global_transform(node)
	if state.fresh then
		state.fresh = false
		local left = r.prepared
		while left > 0 do
			emitting = Swarm.step(own, PREPARED_STEP, emitting, t)
			left -= PREPARED_STEP
		end
	end
	if delta * r.speed > 0 then
		emitting = Swarm.step(own, delta * r.speed, emitting, t)
	end
	state.going = emitting and r.once
	local camera = state.world.camera
	state.eye = camera and Camera3D.get_camera_transform(camera).basis
	local basis, origin = t.basis, t.origin
	for i, p in own.particles do
		if p.alive then
			local rgb, alpha = Swarm.color(own, p)
			local x, y, z, place = p.x, p.y, p.z, p.position
			if r.stays then
				x = basis.x * x.x + basis.y * x.y + basis.z * x.z
				y = basis.x * y.x + basis.y * y.y + basis.z * y.z
				z = basis.x * z.x + basis.y * z.y + basis.z * z.z
				place = origin + basis.x * place.x + basis.y * place.y + basis.z * place.z
			end
			for k, piece in bodyOf(state, i) do
				drawPiece(state, piece, state.kit[k].look, p, x, y, z, place, rgb, alpha)
			end
		elseif state.bodies[i] then
			for _, piece in state.bodies[i] do
				if piece.part and piece.drawn then
					piece.drawn = false
					stage.driver().show(piece.part, false)
				end
			end
		end
	end
	return (emitting and not r.once) or state.going or own.living > 0
end

---------------------------------------------------------------------------------------------
-- What the stage tells
---------------------------------------------------------------------------------------------
-- The node was heard of: "emitter", "emitting" or "restart" -> whether there is work for `update`.
function Particles.heard(state, what: string): boolean
	if what == "restart" then
		state.begin, state.anew = true, true
	elseif what == "emitting" then
		-- (a node whose burst is over says nothing, so this one was switched off)
		state.begin = state.node.emitting
		state.going = state.going and state.begin
	elseif what ~= "emitter" then
		return false
	else
		state.changed = true
	end
	return true
end

local function begin(state)
	state.begin = false
	if state.way == "swarm" then
		if state.anew or state.swarm.living == 0 then
			Swarm.start(state.swarm, state.node.seed)
			state.fresh = true
		end
		state.going = state.recipe.once
	else
		if state.anew then
			for _, nozzle in state.nozzles do
				stage.driver().clear(nozzle.part)
			end
		end
		state.time, state.owed, state.going = 0, 0, true
	end
	state.anew = false
end

-- The node is seen, and something about it is not as it was. `whole`: its look may be another.
function Particles.update(state, whole: boolean)
	if state.recipe == nil then
		state.begin = state.node.emitting
	end
	if whole or state.changed or state.recipe == nil then
		state.changed = false
		local node = state.node
		local recipe = Recipe.of(node)
		if recipe == nil then
			drop(state)
			state.recipe, state.way = false, nil
			live[state] = nil
			return
		end
		if node.process_material then
			stage.uses(state, node.process_material)
		end
		local look = stage.look(state, recipe.meshes[1], 0)
		local way, size, round = wayOf(state, recipe, look)
		state.solid, state.shadow = 1 - node.transparency, node.cast_shadow ~= 0
		state.faces = node.transform_align == ALIGN_BILLBOARD or node.transform_align == ALIGN_BILLBOARD_Y
		if way == "swarm" then
			recipe.amount = math.min(recipe.amount, Particles.most)
			local kit, own = kitOf(state, recipe), state.swarm
			if own and own.recipe.amount ~= recipe.amount then
				own = nil
			end
			if own and fits(state, kit) then
				releaseKit(state.kit)
			else
				drop(state)
				state.bodies, state.unready = {}, false
			end
			state.kit = kit
			if own == nil then
				own = Swarm.new(recipe, node.seed)
				state.begin = state.begin or node.emitting
			end
			own.recipe, state.swarm = recipe, own
		else
			local nozzles = Spray.nozzles(recipe)
			if state.way ~= "spray" or #nozzles ~= #state.nozzles then
				drop(state)
				state.rate, state.pace, state.turn = nil, nil, 0
				state.begin = state.begin or node.emitting
			end
			local driver = stage.driver()
			for i, nozzle in nozzles do
				local old = state.nozzles and state.nozzles[i]
				if old then
					nozzle.part = old.part
				else
					nozzle.part = driver.nozzle(state.world.container)
					stage.count(1)
				end
			end
			state.nozzles, state.basis = nozzles, nil
		end
		state.recipe, state.look, state.way, state.size, state.round = recipe, look, way, size, round
	end
	if not state.recipe then
		return
	end
	if state.begin then
		begin(state)
	end
	if state.nozzles then
		if state.away then
			for _, nozzle in state.nozzles do
				stage.driver().show(nozzle.part, true)
			end
		end
		placeNozzles(state)
	end
	state.away = false
	live[state] = true
end

-- The node is not seen any more.
function Particles.hide(state)
	live[state] = nil
	if state.nozzles and not state.away then
		for _, nozzle in state.nozzles do
			stage.driver().clear(nozzle.part)
			stage.driver().show(nozzle.part, false)
		end
	end
	state.away = true
end

function Particles.gone(state)
	live[state] = nil
	drop(state)
end

function Particles.frame(delta: number)
	for state in live do
		if not (if state.way == "spray" then spray(state, delta) else swarm(state, delta)) then
			live[state] = nil
		end
	end
end

-- Everything is in its place: the particles can come out.
function Particles.send()
	local driver = sent > 0 and stage.driver()
	for i = 1, sent do
		driver.emit(sending[i], counts[i])
		sending[i] = nil
	end
	sent = 0
end

function Particles.living(): number
	local n = 0
	for _ in live do
		n += 1
	end
	return n
end

return Particles
