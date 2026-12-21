--!nonstrict
-- CPUParticles3D, GPUParticles3D and ParticleProcessMaterial: when the nodes emit, when a burst is
-- over, and their settings. What their particles look like and where they are is worked out by what
-- draws them (render3d/Particles.luau); a CPUParticles3D keeps no more of its particles than how
-- long each one lives.
--
-- The nodes tell it through `Node3D.world.changed(node, what)`:
--   "emitter"    a setting got another value (many a frame may come)
--   "emitting"   `emitting` was written        "restart"   `restart()` was called
-- and the material through `Materials.world.changed(material, name)`, as other materials do.
-- Ported from scene/3d/cpu_particles_3d.cpp and scene/3d/gpu_particles_3d.cpp (Godot 4.5).

local Class = require("../core/Class")
local MathFns = require("../core/MathFns")
local Platform = require("../core/Platform")
local Random = require("../core/Random")
local Variant = require("../core/Variant")
local Node = require("./Node")
local ObjectModule = require("./Object")
local Node3DModule = require("./Node3D")
local Materials = require("./graphics/Materials")

local GeometryInstance3D = Node3DModule.GeometryInstance3D
local world = Node3DModule.world
local emit = ObjectModule.Object._emit
local setProcess = Node.set_process_internal
local float32 = Random.float32

local PREPARED_STEP = 1 / 30 -- of the time that passes at once, unless fixed_fps says otherwise
local LONGEST_FRAME = 0.1 -- what fixed_fps makes up for
local SHORTEST_FRAME = 0.001

local function tell(self, what: string)
	local hook = world.changed
	if hook and self._tree then
		hook(self, what)
	end
end

-- The least and the greatest value of a range: the one that is written takes the other along.
local function keepOrder(self, name: string, value)
	local range, which = string.match(name, "^(.+)_(m[ia][nx])$")
	if range == nil or type(value) ~= "number" then
		return
	end
	local other = range .. (if which == "min" then "_max" else "_min")
	local bound = self[other]
	if bound and (if which == "min" then value > bound else value < bound) then
		self["set_" .. other](self, value)
	end
end

local function told(self, name: string, before)
	keepOrder(self, name, self[name])
	if before ~= self[name] then
		tell(self, "emitter")
	end
end

local function define(C)
	C._told = told
	Class.signal(C, "finished")
	Class.prop(C, "amount", 8, function(self, amount)
		if amount < 1 then
			return Platform.warn("ERROR: Amount of particles must be greater than 0.")
		end
		self.amount = amount
		self._alive = {}
		tell(self, "emitter")
	end)
	Class.prop(C, "lifetime", 1, function(self, seconds)
		if seconds <= 0 then
			return Platform.warn("ERROR: Particles lifetime must be greater than 0.")
		end
		self.lifetime = seconds
		tell(self, "emitter")
	end)
	for name, default in { explosiveness = 0, randomness = 0, speed_scale = 1, preprocess = 0 } do
		Class.prop(C, name, default, function(self, value)
			local before = self[name]
			self[name] = value
			told(self, name, before)
		end)
	end
	Class.prop(C, "seed", 0)
	Class.prop(C, "use_fixed_seed", false)
	C.is_emitting = function(self): boolean
		return self.emitting
	end
end

---------------------------------------------------------------------------------------------
-- CPUParticles3D
---------------------------------------------------------------------------------------------
local CPUParticles3D = Class.native("CPUParticles3D", GeometryInstance3D)
define(CPUParticles3D)
Class.prop(CPUParticles3D, "one_shot", false, function(self, on)
	self.one_shot = on
	tell(self, "emitter")
end)
Class.prop(CPUParticles3D, "lifetime_randomness", 0)
Class.prop(CPUParticles3D, "fixed_fps", 0)

function CPUParticles3D.__init(self)
	self.seed = Variant.randi()
	self._active = true
	self._time = 0
	self._cycle = 0
	self._remainder = 0
	self._requested = 0
	-- by particle: nil when it is not there, else how old it is and how old it gets
	self._alive = {}
	self._lives = {}
end

local function times(a: number, b: number): number -- of 32 bits
	return ((a // 65536 * b % 65536) * 65536 + a % 65536 * b) % 4294967296
end

local function idhash(x: number): number
	x = times(bit32.bxor(bit32.rshift(x, 16), x), 0x45d9f3b)
	x = times(bit32.bxor(bit32.rshift(x, 16), x), 0x45d9f3b)
	return bit32.bxor(bit32.rshift(x, 16), x)
end

-- How long the particle lives, drawn after everything else that is drawn for it.
local function lifeOf(self, index: number): number
	if self.lifetime_randomness == 0 then
		return self.lifetime
	end
	local rng = Random.new((self.seed + 1 + index + self._cycle) % 4294967296)
	local before = 4 + (if self.color_initial_ramp then 1 else 0) + (if self.particle_flag_disable_z then 2 else 3)
	for _ = 1, before do
		Random.randf(rng)
	end
	return self.lifetime * (1 - Random.randf(rng) * self.lifetime_randomness)
end

-- CPUParticles3D::_particles_process
local function advance(self, delta: number)
	delta *= float32(self.speed_scale)
	local lifetime = self.lifetime
	local before = self._time
	local time = before + delta
	if time > lifetime then
		time = time % lifetime
		self._cycle += 1
		if self.one_shot then
			self.emitting = false
		end
	end
	self._time = time
	local emitting = self.emitting
	local count, cycle = self.amount, self._cycle
	local spread, randomness = 1 - float32(self.explosiveness), float32(self.randomness)
	local alive, lives = self._alive, self._lives
	local any = false
	for i = 0, count - 1 do
		local age = alive[i]
		if not emitting and age == nil then
			continue
		end
		local phase = i / count
		if randomness > 0 then
			local from = if phase >= time / lifetime then cycle - 1 else cycle
			phase += randomness * (idhash((from * count + i) % 4294967296) % 65536) / 65536 / count
		end
		local start = phase * spread * lifetime
		local restart
		if time > before then
			restart = start >= before and start < time
		else
			restart = delta > 0 and (start >= before or start < time)
		end
		if restart or (age and age * spread > lives[i]) then
			if emitting then
				alive[i] = 0
				lives[i] = lifeOf(self, i)
				any = true
			else
				alive[i] = nil
			end
		elseif age then
			if age > lives[i] then
				alive[i] = nil
			else
				alive[i] = age + delta
			end
			any = true
		end
	end
	if self._active and not any and not MathFns.is_equal_approx(time, 0) then
		self._active = false
		emit(self, "finished")
	end
end

-- CPUParticles3D::_update_internal
local function update(self)
	if not self:is_visible_in_tree() then
		return
	end
	if not self._active and not self.emitting then
		setProcess(self, false)
		self._time, self._remainder, self._cycle = 0, 0, 0
		return
	end
	local fps = self.fixed_fps
	local step = if fps > 0 then 1 / fps else PREPARED_STEP
	local prepare = self._requested
	self._requested = 0
	if self._time == 0 and self.preprocess > 0 then
		prepare += self.preprocess
	end
	if prepare > 0 then
		local speed = self.speed_scale
		self.speed_scale = 1
		while prepare > 0 do
			advance(self, step)
			prepare -= step
		end
		self.speed_scale = speed
	end
	local delta = Node.get_process_delta_time(self)
	if fps > 0 then
		local left = self._remainder + (if delta <= 0 then SHORTEST_FRAME else math.min(delta, LONGEST_FRAME))
		while left >= step do
			advance(self, step)
			left -= step
		end
		self._remainder = left
	else
		advance(self, delta)
	end
end

-- The first update comes at once, without the delay of a frame.
local function begin(self)
	self._active = true
	setProcess(self, true)
	if self._time == 0 then
		update(self)
	end
end

Class.prop(CPUParticles3D, "emitting", true, function(self, on)
	if self.emitting == on then
		return
	end
	if on and self.one_shot and not self.use_fixed_seed then
		self.seed = Variant.randi()
	end
	self.emitting = on
	if on then
		begin(self)
	end
	tell(self, "emitting")
end)

function CPUParticles3D.restart(self, keepSeed: boolean?)
	self._time, self._remainder, self._cycle = 0, 0, 0
	self._alive = {}
	if not keepSeed and not self.use_fixed_seed then
		self.seed = Variant.randi()
	end
	self.emitting = true
	begin(self)
	tell(self, "restart")
end

function CPUParticles3D.request_particles_process(self, seconds: number)
	self._requested = seconds
end

function CPUParticles3D._visibility_changed(self)
	GeometryInstance3D._visibility_changed(self)
	if self.emitting and self._time == 0 then
		update(self)
	end
end

function CPUParticles3D._enter_native(self)
	GeometryInstance3D._enter_native(self)
	setProcess(self, self.emitting)
	if self.emitting and self._time == 0 then
		update(self)
	end
end

CPUParticles3D._internal_process = update

---------------------------------------------------------------------------------------------
-- GPUParticles3D: the node goes by the clock alone, whatever its particles do.
---------------------------------------------------------------------------------------------
local GPUParticles3D = Class.native("GPUParticles3D", GeometryInstance3D)
define(GPUParticles3D)

function GPUParticles3D.__init(self)
	self.seed = Variant.randi()
	self._active = false
	self._canceled = false
	self._ticking = false -- whether Godot would process it; only a burst has something to do
	self._time, self._emissionTime, self._activeTime = 0, 0, 0
end

local function tick(self, on: boolean)
	self._ticking = on
	setProcess(self, on and self.one_shot)
end

Class.prop(GPUParticles3D, "one_shot", false, function(self, on)
	self.one_shot = on
	tick(self, self._ticking)
	tell(self, "emitter")
end)

Class.prop(GPUParticles3D, "emitting", true, function(self, on)
	if on and self.one_shot then
		if not self.emitting and not self.use_fixed_seed then
			self.seed = Variant.randi()
		end
		if self._active or self.emitting then
			self._canceled = true
		else
			self._active = true
			self._canceled = false
			self._time = 0
			self._emissionTime = self.lifetime
			self._activeTime = self.lifetime * (2 - self.explosiveness)
		end
	end
	self.emitting = on
	tick(self, on or self.one_shot)
	tell(self, "emitting")
end)

function GPUParticles3D.restart(self, keepSeed: boolean?)
	if not keepSeed and not self.use_fixed_seed then
		self.seed = Variant.randi()
	end
	self.emitting = true
	self._active = true
	self._canceled = false
	self._time = 0
	self._emissionTime = self.lifetime * (1 - self.explosiveness)
	self._activeTime = self.lifetime * (2 - self.explosiveness)
	tick(self, true)
	tell(self, "restart")
end

function GPUParticles3D.request_particles_process(_self, _seconds: number) end

function GPUParticles3D.emit_particle(_self, _transform, _velocity, _color, _custom, _flags) end

function GPUParticles3D._enter_native(self)
	GeometryInstance3D._enter_native(self)
	tick(self, true)
end

function GPUParticles3D._internal_process(self, delta: number)
	self._time += delta
	if self._time > self._emissionTime then
		self.emitting = false
		if not self._active then
			tick(self, false)
		end
	end
	if self._time > self._activeTime then
		if self._active and not self._canceled then
			emit(self, "finished")
		end
		self._active = false
		if not self.emitting then
			tick(self, false)
		end
	end
end

---------------------------------------------------------------------------------------------
-- ParticleProcessMaterial
---------------------------------------------------------------------------------------------
local ParticleProcessMaterial = Class.native("ParticleProcessMaterial", Materials.Material)

function ParticleProcessMaterial._told(self, name: string, before)
	keepOrder(self, name, self[name])
	local hook = Materials.world.changed
	if hook and before ~= self[name] then
		hook(self, name)
	end
end

return { CPUParticles3D = CPUParticles3D, GPUParticles3D = GPUParticles3D, ParticleProcessMaterial = ParticleProcessMaterial }
