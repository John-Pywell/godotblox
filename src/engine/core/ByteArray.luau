--!nonstrict
--!native
-- Godot's PackedByteArray: bytes in a Luau buffer, one byte each, where the elements of an Array
-- take sixteen.
--
-- It reads like an Array: `bytes[i]`, `bytes.n`, `for _, v in bytes do`, and every method of
-- Array. `_b` is the buffer, which may be longer than `n`; appending replaces it when it is full,
-- so nothing may keep it across a change of size. Code that knows it has one reads and writes
-- the buffer itself (transpiled code does, where a script declares the type):
-- `readu8(bytes._b, i)`.
--
-- Bytes.luau adds the methods only byte arrays have.
local Array = require("./Array")

local ByteArray = {}
ByteArray.__type = "PackedByteArray"

local readu8, writeu8 = buffer.readu8, buffer.writeu8

-- The fewest bytes a growing array makes room for.
local FIRST_CAPACITY = 16
-- Which part of its room an array that shrinks may leave unused before it moves to a smaller one.
local SHRINK_BELOW = 0.5

---------------------------------------------------------------------------------------------
-- making one
---------------------------------------------------------------------------------------------
-- An array of the first `n` bytes of `b` (all of them by default), which it takes over.
function ByteArray.wrap(b: buffer, n: number?)
	return setmetatable({ n = n or buffer.len(b), _b = b }, ByteArray)
end

function ByteArray.new(n: number?)
	return ByteArray.wrap(buffer.create(n or 0))
end

function ByteArray.is(x): boolean
	return getmetatable(x) == ByteArray
end

function ByteArray.fromString(s: string)
	return ByteArray.wrap(buffer.fromstring(s))
end

-- A byte array of its own with the elements of `source`, an array of either kind.
function ByteArray.from(source)
	local n = source.n
	local b = buffer.create(n)
	if getmetatable(source) == ByteArray then
		buffer.copy(b, 0, source._b, 0, n)
	else
		for i = 0, n - 1 do
			writeu8(b, i, rawget(source, i) or 0)
		end
	end
	return ByteArray.wrap(b, n)
end

-- What a variable declared as a PackedByteArray holds once `value` is stored in it.
function ByteArray.of(value)
	if value == nil or getmetatable(value) == ByteArray then
		return value
	end
	return ByteArray.from(value)
end

-- The array as an ordinary Array (itself when it is one).
function ByteArray.plain(t)
	if getmetatable(t) ~= ByteArray then
		return t
	end
	local n, b = t.n, t._b
	local out = table.create(n)
	for i = 0, n - 1 do
		out[i] = readu8(b, i)
	end
	out.n = n
	return Array.wrap(out)
end

-- The bytes of either kind of array as a buffer of just that size, which the caller owns.
function ByteArray.copyOf(t): buffer
	return ByteArray.from(t)._b
end

function ByteArray.toString(t): string
	if getmetatable(t) ~= ByteArray then
		t = ByteArray.from(t)
	end
	return buffer.readstring(t._b, 0, t.n)
end

---------------------------------------------------------------------------------------------
-- elements
---------------------------------------------------------------------------------------------
ByteArray.__index = function(t, k)
	if type(k) == "number" then
		local n = rawget(t, "n")
		if k < 0 then
			k += n
		end
		if k >= 0 and k < n then
			return readu8(rawget(t, "_b"), k)
		end
		return nil
	end
	return ByteArray[k]
end

ByteArray.__newindex = function(t, k, v)
	if type(k) == "number" then
		local n = rawget(t, "n")
		local at = if k < 0 then n + k else k
		if at < 0 or at >= n then
			error("Array index " .. tostring(k) .. " out of bounds (size " .. tostring(n) .. ")", 2)
		end
		writeu8(rawget(t, "_b"), at, v)
		return
	end
	rawset(t, k, v)
end

ByteArray.__iter = function(t)
	local i = -1
	return function()
		i += 1
		if i < t.n then
			return i, readu8(t._b, i)
		end
		return nil
	end
end

ByteArray.__eq = Array.__eq
ByteArray.__add = Array.__add
ByteArray.__len = Array.__len
ByteArray.__tostring = function(t)
	return tostring(ByteArray.plain(t))
end

---------------------------------------------------------------------------------------------
-- size
---------------------------------------------------------------------------------------------
-- Makes room for `size` bytes, at least doubling so that appending one at a time stays cheap.
local function reserve(t, size: number)
	local capacity = buffer.len(t._b)
	if size > capacity then
		local larger = buffer.create(math.max(size, capacity * 2, FIRST_CAPACITY))
		buffer.copy(larger, 0, t._b, 0, t.n)
		t._b = larger
	end
end

function ByteArray.append(t, v)
	local n = t.n
	if n >= buffer.len(t._b) then
		reserve(t, n + 1)
	end
	writeu8(t._b, n, v)
	t.n = n + 1
end
ByteArray.push_back = ByteArray.append

function ByteArray.append_array(t, other)
	local n, more = t.n, other.n
	local from = if getmetatable(other) == ByteArray then other else ByteArray.from(other)
	reserve(t, n + more)
	buffer.copy(t._b, n, from._b, 0, more)
	t.n = n + more
end

function ByteArray.clear(t)
	t._b = buffer.create(0)
	t.n = 0
end

-- New places hold 0.
function ByteArray.resize(t, size: number): number
	if size < 0 then
		return 31 -- ERR_INVALID_PARAMETER
	end
	local n, capacity = t.n, buffer.len(t._b)
	if size > capacity or size < capacity * SHRINK_BELOW then
		local b = buffer.create(size)
		buffer.copy(b, 0, t._b, 0, math.min(n, size))
		t._b = b
	elseif size > n then
		buffer.fill(t._b, n, 0, size - n)
	end
	t.n = size
	return 0 -- OK
end

function ByteArray.fill(t, v: number)
	buffer.fill(t._b, 0, v % 256, t.n)
end

function ByteArray.pop_back(t)
	local n = t.n
	if n == 0 then
		return nil
	end
	t.n = n - 1
	return readu8(t._b, n - 1)
end

---------------------------------------------------------------------------------------------
-- reading
---------------------------------------------------------------------------------------------
function ByteArray.get(t, i: number)
	return t[i]
end

function ByteArray.front(t)
	return t[0]
end

function ByteArray.back(t)
	return t[t.n - 1]
end

function ByteArray.duplicate(t, _deep: boolean?)
	return ByteArray.from(t)
end

function ByteArray.slice(t, begin: number, stop: number?)
	local n = t.n
	local first = math.clamp(if begin < 0 then n + begin else begin, 0, n)
	local last = if stop == nil then n else math.clamp(if stop < 0 then n + stop else stop, 0, n)
	local count = math.max(last - first, 0)
	local b = buffer.create(count)
	buffer.copy(b, 0, t._b, first, count)
	return ByteArray.wrap(b, count)
end

function ByteArray.find(t, what, from: number?): number
	local b = t._b
	for i = math.max(from or 0, 0), t.n - 1 do
		if readu8(b, i) == what then
			return i
		end
	end
	return -1
end

function ByteArray.has(t, what): boolean
	return ByteArray.find(t, what) >= 0
end

function ByteArray.count(t, what): number
	local b, found = t._b, 0
	for i = 0, t.n - 1 do
		if readu8(b, i) == what then
			found += 1
		end
	end
	return found
end

ByteArray.size = Array.size
ByteArray.is_empty = Array.is_empty
ByteArray.set = Array.set

ByteArray.get_string_from_utf8 = ByteArray.toString
ByteArray.get_string_from_ascii = ByteArray.toString

---------------------------------------------------------------------------------------------
-- the other methods of Array
---------------------------------------------------------------------------------------------
-- Rarely called on bytes: they work on a copy that is an ordinary Array. Those that change
-- the array have the result written back.
local CHANGING = {
	"push_front", "insert", "remove_at", "pop_front", "pop_at", "erase", "reverse", "sort", "sort_custom", "shuffle",
	"assign",
}
local READING = {
	"rfind", "to_list", "pick_random", "min", "max", "filter", "map", "reduce", "any", "all", "bsearch", "hash",
	"is_read_only", "is_typed", "join",
}

for _, name in CHANGING do
	local method = Array[name]
	ByteArray[name] = function(t, ...)
		local copy = ByteArray.plain(t)
		local result = method(copy, ...)
		t._b, t.n = ByteArray.copyOf(copy), copy.n
		return result
	end
end

for _, name in READING do
	local method = Array[name]
	ByteArray[name] = function(t, ...)
		return method(ByteArray.plain(t), ...)
	end
end

return ByteArray
