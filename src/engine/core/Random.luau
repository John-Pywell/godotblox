--!nonstrict
--!native
-- Godot's random number generator (RandomPCG: PCG32, XSH-RR output), so that a seed gives the
-- numbers it gives in Godot, and the same numbers on every machine a game runs on.
--
-- The 64-bit state is kept as two 32-bit halves: a Luau number holds 53 bits exactly. A seed
-- is exact up to 2^53; a state read as one number (get_state) is rounded above that.
--
--     local rng = Random.new()      -- seeded from the clock
--     rng:seed(1234)
--     rng:rand()                    -- 0 .. 2^32 - 1
--     rng:randf()                   -- 0 .. 1, a 32-bit float (RandomNumberGenerator.randf)
--     rng:randd()                   -- 0 .. 1, a double (the global randf())
--     Random.global                 -- the generator of the global functions and Array.shuffle
local Platform = require("./Platform")

local Random = {}
Random.__index = Random

local TWO_16 = 65536
local TWO_32 = 4294967296
local TWO_53 = 9007199254740992

-- PCG's multiplier 6364136223846793005 and Godot's default increment 1442695040888963407 and
-- seed 12047754176567800795, as high and low halves.
local MULTIPLIER_HIGH, MULTIPLIER_LOW = 0x5851F42D, 0x4C957F2D
local INCREMENT_HIGH, INCREMENT_LOW = 0x14057B7E, 0xF767814F
local DEFAULT_SEED_HIGH, DEFAULT_SEED_LOW = 0xA7323897, 0x838D73DB
-- Below this a normal deviate's first number is nudged up, so its logarithm is finite.
local EPSILON = 0.00001

local scratch = buffer.create(4)

-- `v` rounded to the nearest 32-bit float.
local function float32(v: number): number
	buffer.writef32(scratch, 0, v)
	return buffer.readf32(scratch, 0)
end
Random.float32 = float32

-- The product of two 32-bit numbers as its high and low 32 bits.
local function multiply(a: number, b: number): (number, number)
	local a1, a0 = a // TWO_16, a % TWO_16
	local b1, b0 = b // TWO_16, b % TWO_16
	local low = a0 * b0
	local middle = a0 * b1 + a1 * b0 + low // TWO_16
	return a1 * b1 + middle // TWO_16, (middle % TWO_16) * TWO_16 + low % TWO_16
end

-- The high and low halves of a whole number, as a 64-bit two's complement integer.
local function halves(v: number): (number, number)
	v = math.floor(v)
	return math.floor(v / TWO_32) % TWO_32, v % TWO_32
end

-- The next 32-bit number: advances the state and returns the output of the state before.
function Random.rand(self): number
	local high, low = self.high, self.low
	local carry, newLow = multiply(low, MULTIPLIER_LOW)
	local _, cross1 = multiply(low, MULTIPLIER_HIGH)
	local _, cross2 = multiply(high, MULTIPLIER_LOW)
	newLow += self.incLow
	local newHigh = carry + cross1 + cross2 + self.incHigh
	if newLow >= TWO_32 then
		newLow -= TWO_32
		newHigh += 1
	end
	self.low = newLow
	self.high = newHigh % TWO_32
	-- ((state >> 18) ^ state) >> 27, turned right by the state's top five bits
	local shiftedHigh = bit32.rshift(high, 18)
	local shiftedLow = bit32.bor(bit32.lshift(high, 14), bit32.rshift(low, 18))
	local mixedHigh = bit32.bxor(shiftedHigh, high)
	local mixedLow = bit32.bxor(shiftedLow, low)
	local output = bit32.bor(bit32.lshift(mixedHigh, 5), bit32.rshift(mixedLow, 27))
	return bit32.rrotate(output, bit32.rshift(high, 27))
end
local rand = Random.rand

-- A number in 0 .. bound - 1, every one as likely as the others.
function Random.randBounded(self, bound: number): number
	local threshold = (TWO_32 - bound) % bound
	while true do
		local r = rand(self)
		if r >= threshold then
			return r % bound
		end
	end
end

-- Starts the generator from `seed` (a whole number).
function Random.seed(self, seed: number)
	self.seedValue = seed
	local seedHigh, seedLow = halves(seed)
	self.high, self.low = 0, 0
	rand(self)
	local low = self.low + seedLow
	local high = self.high + seedHigh
	if low >= TWO_32 then
		low -= TWO_32
		high += 1
	end
	self.low, self.high = low, high % TWO_32
	rand(self)
end

function Random.getSeed(self): number
	return self.seedValue
end

-- The state as one number, and from one (see the note on exactness at the top).
function Random.getState(self): number
	local high = self.high
	if high >= TWO_32 / 2 then
		high -= TWO_32 -- Godot's integers are signed
	end
	return high * TWO_32 + self.low
end

function Random.setState(self, state: number)
	if state ~= Random.getState(self) then
		self.high, self.low = halves(state)
	end
end

-- Seeds the generator from the clock and its own state, like Godot's randomize().
function Random.randomize(self)
	local now = math.floor(Platform.unixTime() * 1000000 + Platform.clock() * 1000000) % TWO_53
	local _, mixedLow = multiply(now % TWO_32, self.low)
	Random.seed(self, (now + mixedLow + INCREMENT_LOW) % TWO_53)
end

-- The count of leading zero bits of a 32-bit number decides the exponent of a random float.
local countlz = bit32.countlz

-- 0 .. 1 as a 32-bit float.
function Random.randf(self): number
	local exponent = rand(self)
	if exponent == 0 then
		return 0
	end
	local significand = float32(bit32.bor(rand(self), 0x80000001))
	return math.ldexp(significand, -32 - countlz(exponent))
end

-- 0 .. 1 as the global randf() makes it: a 32-bit number over the largest one, in 32-bit
-- floats (so 1 is possible).
local LARGEST_32 = float32(TWO_32 - 1)
function Random.randUnit(self): number
	return float32(float32(rand(self)) / LARGEST_32)
end

-- 0 .. 1 as a double.
function Random.randd(self): number
	local exponent = rand(self)
	if exponent == 0 then
		return 0
	end
	local high = bit32.bor(rand(self), 0x80000000)
	local low = bit32.bor(rand(self), 1)
	-- (the sum rounds to a double the way the 64-bit significand does in Godot)
	return math.ldexp(high * TWO_32 + low, -64 - countlz(exponent))
end

-- A whole number between `from` and `to`, both included.
function Random.randomInt(self, from: number, to: number): number
	if from == to then
		return from
	end
	local low, high = math.min(from, to), math.max(from, to)
	local span = high - low
	if span >= TWO_32 - 1 then
		return rand(self) + low
	end
	return Random.randBounded(self, span + 1) + low
end

-- Between `from` and `to` in 32-bit float arithmetic (RandomNumberGenerator.randf_range) and
-- in doubles (the global randf_range).
function Random.randomFloat(self, from: number, to: number): number
	from, to = float32(from), float32(to)
	return float32(float32(Random.randf(self) * float32(to - from)) + from)
end

function Random.randomDouble(self, from: number, to: number): number
	return Random.randd(self) * (to - from) + from
end

-- A normally distributed number (Box-Muller), from 32-bit floats and from doubles.
function Random.randfnFloat(self, mean: number, deviation: number): number
	local first = Random.randf(self)
	if first < EPSILON then
		first = float32(first + EPSILON)
	end
	local angle = float32(float32(2 * math.pi) * Random.randf(self))
	local spread = float32(float32(math.cos(angle)) * float32(math.sqrt(float32(-2 * float32(math.log(first))))))
	return float32(float32(mean) + float32(float32(deviation) * spread))
end

function Random.randfnDouble(self, mean: number, deviation: number): number
	local first = Random.randd(self)
	if first < EPSILON then
		first += EPSILON
	end
	return mean + deviation * (math.cos(2 * math.pi * Random.randd(self)) * math.sqrt(-2 * math.log(first)))
end

-- The index of one of `weights` (an Array of numbers), each as likely as its weight is large;
-- -1 for no weights.
function Random.randWeighted(self, weights): number
	local count = weights.n
	if count == 0 then
		return -1
	end
	local sum = 0
	for i = 0, count - 1 do
		sum = float32(sum + float32(rawget(weights, i)))
	end
	local remaining = float32(Random.randf(self) * sum)
	for i = 0, count - 1 do
		remaining = float32(remaining - float32(rawget(weights, i)))
		if remaining < 0 then
			return i
		end
	end
	for i = count - 1, 0, -1 do
		if rawget(weights, i) > 0 then
			return i
		end
	end
	return -1
end

-- A generator with Godot's default seed; `seed` starts it elsewhere.
function Random.new(seed: number?)
	local self = setmetatable({
		high = 0,
		low = 0,
		incHigh = bit32.bor(bit32.lshift(INCREMENT_HIGH, 1), bit32.rshift(INCREMENT_LOW, 31)),
		incLow = bit32.bor(bit32.lshift(INCREMENT_LOW, 1), 1),
		seedValue = 0,
	}, Random)
	if seed ~= nil then
		Random.seed(self, seed)
	else
		-- the default seed is past 2^53: its halves go in as they are
		rand(self)
		local low = self.low + DEFAULT_SEED_LOW
		local high = self.high + DEFAULT_SEED_HIGH
		if low >= TWO_32 then
			low -= TWO_32
			high += 1
		end
		self.low, self.high = low, high % TWO_32
		rand(self)
		self.seedValue = DEFAULT_SEED_HIGH * TWO_32 + DEFAULT_SEED_LOW
	end
	return self
end

-- The generator behind the global functions (randi(), randf(), seed() ...), Array.shuffle()
-- and Array.pick_random(). Godot seeds it from the clock when the game starts: Main does the
-- same; until then it runs from the default seed.
Random.global = Random.new()

return Random
