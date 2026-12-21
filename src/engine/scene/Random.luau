--!nonstrict
-- RandomNumberGenerator: a generator of its own on Godot's algorithm (core/Random.luau). A
-- new one is seeded from the clock, as in Godot; `seed` starts a stream that is the same on
-- every machine.
local Class = require("../core/Class")
local Random = require("../core/Random")
local ObjectModule = require("./Object")

local RandomNumberGenerator = Class.native("RandomNumberGenerator", ObjectModule.RefCounted)

-- The generator of an instance (made when it is first used).
local function generator(self)
	local g = rawget(self, "_generator")
	if g == nil then
		g = Random.new()
		Random.randomize(g)
		self._generator = g
	end
	return g
end

Class.vprop(RandomNumberGenerator, "seed", function(self)
	return Random.getSeed(generator(self))
end, function(self, value: number)
	Random.seed(generator(self), value)
end)

Class.vprop(RandomNumberGenerator, "state", function(self)
	return Random.getState(generator(self))
end, function(self, value: number)
	Random.setState(generator(self), value)
end)

function RandomNumberGenerator.randomize(self)
	Random.randomize(generator(self))
end

function RandomNumberGenerator.randi(self): number
	return Random.rand(generator(self))
end

function RandomNumberGenerator.randf(self): number
	return Random.randf(generator(self))
end

function RandomNumberGenerator.randi_range(self, from: number, to: number): number
	return Random.randomInt(generator(self), from, to)
end

function RandomNumberGenerator.randf_range(self, from: number, to: number): number
	return Random.randomFloat(generator(self), from, to)
end

function RandomNumberGenerator.randfn(self, mean: number?, deviation: number?): number
	return Random.randfnFloat(generator(self), mean or 0, deviation or 1)
end

function RandomNumberGenerator.rand_weighted(self, weights): number
	return Random.randWeighted(generator(self), weights)
end

return { RandomNumberGenerator = RandomNumberGenerator }
