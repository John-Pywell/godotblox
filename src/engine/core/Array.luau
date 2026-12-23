--!nonstrict
--!native
-- Godot Array (also used for every Packed*Array but PackedByteArray, which ByteArray.luau is).
--
-- Storage is 0-based inside the Lua table itself: elements live at t[0] .. t[n-1] and the
-- length is the field `n`. That lets transpiled code use plain `arr[i]` for element access
-- (the metatable only handles negative / out-of-range indices and method lookup).
-- Never use `#arr`; use `arr.n` or `arr:size()`.

local Array = {}
Array.__type = "Array"

local Variant -- injected (deep equality / comparison / str)

local function new(n: number?, t)
	t = t or {}
	t.n = n or 0
	return setmetatable(t, Array)
end

-- Wrap a table already laid out as {[0]=a, b, c, n=3}.
function Array.wrap(t)
	return setmetatable(t, Array)
end

-- Build from a 1-based Lua list.
function Array.from(list, count: number?)
	local n = count or #list
	local t = table.create(n)
	for i = 1, n do
		t[i - 1] = list[i]
	end
	t.n = n
	return setmetatable(t, Array)
end

function Array.new()
	return new(0)
end

function Array.is(x): boolean
	return getmetatable(x) == Array
end

Array.__index = function(t, k)
	if type(k) == "number" then
		if k < 0 then
			return rawget(t, rawget(t, "n") + k)
		end
		return nil
	end
	return Array[k]
end

Array.__newindex = function(t, k, v)
	if type(k) == "number" then
		local n = rawget(t, "n")
		if k < 0 then
			k = n + k
		end
		if k >= 0 and k < n then
			rawset(t, k, v)
			return
		end
		error("Array index " .. tostring(k) .. " out of bounds (size " .. tostring(n) .. ")", 2)
	end
	rawset(t, k, v)
end

-- for-in support: `for _, v in arr do`
local function following(t, i: number)
	i += 1
	if i < rawget(t, "n") then
		return i, rawget(t, i)
	end
	return nil
end
Array.__iter = function(t)
	return following, t, -1
end

Array.__eq = function(a, b)
	local n = rawget(a, "n")
	if n ~= rawget(b, "n") then
		return false
	end
	if getmetatable(a) ~= Array or getmetatable(b) ~= Array then -- (a ByteArray)
		for i = 0, n - 1 do
			if a[i] ~= b[i] then
				return false
			end
		end
		return true
	end
	for i = 0, n - 1 do
		if not Variant.equals(rawget(a, i), rawget(b, i)) then
			return false
		end
	end
	return true
end

Array.__add = function(a, b)
	local an, bn = rawget(a, "n"), rawget(b, "n")
	local t = table.create(an + bn)
	for i = 0, an - 1 do
		t[i] = a[i]
	end
	for i = 0, bn - 1 do
		t[an + i] = b[i]
	end
	t.n = an + bn
	setmetatable(t, Array)
	if getmetatable(a) ~= Array then -- (a ByteArray, whose sum is one)
		return a.from(t)
	end
	return t
end

Array.__len = function(t)
	return rawget(t, "n")
end

Array.__tostring = function(t)
	local parts = table.create(t.n)
	for i = 0, t.n - 1 do
		parts[i + 1] = Variant.repr(rawget(t, i))
	end
	return "[" .. table.concat(parts, ", ") .. "]"
end

function Array.size(t): number
	return t.n
end

function Array.is_empty(t): boolean
	return t.n == 0
end

function Array.append(t, v)
	local n = t.n
	rawset(t, n, v)
	t.n = n + 1
end
Array.push_back = Array.append

function Array.append_array(t, other)
	local n = t.n
	for i = 0, other.n - 1 do
		rawset(t, n + i, other[i])
	end
	t.n = n + other.n
end

function Array.push_front(t, v)
	Array.insert(t, 0, v)
end

function Array.insert(t, pos: number, v): number
	local n = t.n
	if pos < 0 then
		pos = n + pos
	end
	if pos < 0 or pos > n then
		return 10 -- ERR_OUT_OF_BOUNDS
	end
	for i = n - 1, pos, -1 do
		rawset(t, i + 1, rawget(t, i))
	end
	rawset(t, pos, v)
	t.n = n + 1
	return 0 -- OK
end

function Array.remove_at(t, pos: number)
	local n = t.n
	if pos < 0 then
		pos = n + pos
	end
	if pos < 0 or pos >= n then
		return
	end
	for i = pos, n - 2 do
		rawset(t, i, rawget(t, i + 1))
	end
	rawset(t, n - 1, nil)
	t.n = n - 1
end

function Array.pop_back(t)
	local n = t.n
	if n == 0 then
		return nil
	end
	local v = rawget(t, n - 1)
	rawset(t, n - 1, nil)
	t.n = n - 1
	return v
end

function Array.pop_front(t)
	if t.n == 0 then
		return nil
	end
	local v = rawget(t, 0)
	Array.remove_at(t, 0)
	return v
end

function Array.pop_at(t, pos: number)
	local n = t.n
	if pos < 0 then
		pos = n + pos
	end
	if pos < 0 or pos >= n then
		return nil
	end
	local v = rawget(t, pos)
	Array.remove_at(t, pos)
	return v
end

function Array.find(t, what, from: number?): number
	local n = t.n
	local start = from or 0
	if start < 0 then
		start = n + start
	end
	if start < 0 then
		return -1
	end
	for i = start, n - 1 do
		if Variant.equals(rawget(t, i), what) then
			return i
		end
	end
	return -1
end

function Array.rfind(t, what, from: number?): number
	local n = t.n
	local start = from or -1
	if start < 0 then
		start = n + start
	end
	if start >= n then
		start = n - 1
	end
	for i = start, 0, -1 do
		if Variant.equals(rawget(t, i), what) then
			return i
		end
	end
	return -1
end

function Array.has(t, what): boolean
	for i = 0, t.n - 1 do
		local v = rawget(t, i)
		if v == what or Variant.equals(v, what) then
			return true
		end
	end
	return false
end

function Array.count(t, what): number
	local c = 0
	for i = 0, t.n - 1 do
		if Variant.equals(rawget(t, i), what) then
			c += 1
		end
	end
	return c
end

function Array.erase(t, what)
	local i = Array.find(t, what)
	if i >= 0 then
		Array.remove_at(t, i)
	end
end

function Array.clear(t)
	for i = 0, t.n - 1 do
		rawset(t, i, nil)
	end
	t.n = 0
end

-- From this many places on, they are filled by copying what is filled already.
local MANY = 32

-- Puts `v` into the places first..last.
local function spread(t, first: number, last: number, v)
	if last - first < MANY or v == nil then
		for i = first, last do
			rawset(t, i, v)
		end
		return
	end
	-- (place 0 is not in the array part of the table, which is what makes a copy fast)
	if first == 0 then
		rawset(t, 0, v)
		first = 1
	end
	for i = first, first + MANY - 1 do
		rawset(t, i, v)
	end
	local filled, count = MANY, last - first + 1
	while filled < count do
		local more = math.min(filled, count - filled)
		table.move(t, first, first + more - 1, first + filled)
		filled += more
	end
end

-- New places hold nil, or `zero`: the transpiler passes it for a packed or typed array.
function Array.resize(t, size: number, zero): number
	if size < 0 then
		return 31 -- ERR_INVALID_PARAMETER
	end
	local n = t.n
	for i = size, n - 1 do
		rawset(t, i, nil)
	end
	if zero ~= nil then
		spread(t, n, size - 1, zero)
	end
	t.n = size
	return 0 -- OK
end

function Array.fill(t, v)
	spread(t, 0, t.n - 1, v)
end

function Array.front(t)
	return rawget(t, 0)
end

function Array.back(t)
	return rawget(t, t.n - 1)
end

function Array.get(t, i: number)
	if i < 0 then
		i = t.n + i
	end
	return rawget(t, i)
end

function Array.set(t, i: number, v)
	t[i] = v
end

function Array.duplicate(t, deep: boolean?)
	local n = t.n
	local out = table.create(n)
	for i = 0, n - 1 do
		local v = rawget(t, i)
		if deep then
			v = Variant.duplicate(v, true)
		end
		out[i] = v
	end
	out.n = n
	return setmetatable(out, Array)
end

function Array.slice(t, begin: number, stop: number?, step: number?, deep: boolean?)
	local n = t.n
	local s = step == nil and 1 or step
	if s == 0 then
		return new(0)
	end
	local b = begin
	local e = stop == nil and (s > 0 and n or -n - 1) or stop
	if b < 0 then
		b = math.max(n + b, s > 0 and 0 or -1)
	end
	if e < 0 then
		e = math.max(n + e, s > 0 and 0 or -1)
	end
	b = math.min(b, s > 0 and n or n - 1)
	e = math.min(e, n)
	local out = new(0)
	if s > 0 then
		local i = b
		while i < e do
			Array.append(out, deep and Variant.duplicate(rawget(t, i), true) or rawget(t, i))
			i += s
		end
	else
		local i = b
		while i > e do
			Array.append(out, deep and Variant.duplicate(rawget(t, i), true) or rawget(t, i))
			i += s
		end
	end
	return out
end

function Array.reverse(t)
	local n = t.n
	for i = 0, math.floor(n / 2) - 1 do
		local a, b = rawget(t, i), rawget(t, n - 1 - i)
		rawset(t, i, b)
		rawset(t, n - 1 - i, a)
	end
end

local function toList(t)
	local n = t.n
	local list = table.create(n)
	for i = 0, n - 1 do
		list[i + 1] = rawget(t, i)
	end
	return list
end
Array.to_list = toList

local function fromListInto(t, list)
	for i = 1, #list do
		rawset(t, i - 1, list[i])
	end
end

local SORT_NIL = {}

local function toSortList(t)
	local n = t.n
	local list = table.create(n)
	for i = 0, n - 1 do
		local v = rawget(t, i)
		list[i + 1] = if v == nil then SORT_NIL else v
	end
	return list, n
end

local function fromSortListInto(t, list, n)
	for i = 1, n do
		local v = list[i]
		rawset(t, i - 1, if v == SORT_NIL then nil else v)
	end
end

function Array.sort(t)
	local list, n = toSortList(t)
	-- Numbers have an order of their own (NaN has none).
	local plain = true
	for _, v in list do
		if type(v) ~= "number" or v ~= v then
			plain = false
			break
		end
	end
	table.sort(list, if plain then nil else function(a, b)
		return Variant.less(if a == SORT_NIL then nil else a, if b == SORT_NIL then nil else b)
	end)
	fromSortListInto(t, list, n)
end

function Array.sort_custom(t, callable)
	local list, n = toSortList(t)
	local call = Variant.call
	local function less(a, b)
		return Variant.truthy(call(callable, if a == SORT_NIL then nil else a, if b == SORT_NIL then nil else b))
	end
	-- Insertion sort is stable and tolerant of inconsistent comparators (table.sort raises
	-- "invalid order function" for those); fall back to it for small arrays.
	if n <= 64 then
		for i = 2, n do
			local v = list[i]
			local j = i - 1
			while j >= 1 and less(v, list[j]) do
				list[j + 1] = list[j]
				j -= 1
			end
			list[j + 1] = v
		end
	else
		local ok = pcall(table.sort, list, less)
		if not ok then
			for i = 2, n do
				local v = list[i]
				local j = i - 1
				while j >= 1 and less(v, list[j]) do
					list[j + 1] = list[j]
					j -= 1
				end
				list[j + 1] = v
			end
		end
	end
	fromSortListInto(t, list, n)
end

function Array.shuffle(t)
	local rand = Variant.randi
	for i = t.n - 1, 1, -1 do
		local j = rand() % (i + 1)
		local a, b = rawget(t, i), rawget(t, j)
		rawset(t, i, b)
		rawset(t, j, a)
	end
end

function Array.pick_random(t)
	if t.n == 0 then
		return nil
	end
	return rawget(t, Variant.randi() % t.n)
end

function Array.min(t)
	local best = rawget(t, 0)
	for i = 1, t.n - 1 do
		local v = rawget(t, i)
		if Variant.less(v, best) then
			best = v
		end
	end
	return best
end

function Array.max(t)
	local best = rawget(t, 0)
	for i = 1, t.n - 1 do
		local v = rawget(t, i)
		if Variant.less(best, v) then
			best = v
		end
	end
	return best
end

function Array.filter(t, callable)
	local out = new(0)
	local call = Variant.call
	for i = 0, t.n - 1 do
		local v = rawget(t, i)
		if Variant.truthy(call(callable, v)) then
			Array.append(out, v)
		end
	end
	return out
end

function Array.map(t, callable)
	local n = t.n
	local out = table.create(n)
	local call = Variant.call
	for i = 0, n - 1 do
		out[i] = call(callable, rawget(t, i))
	end
	out.n = n
	return setmetatable(out, Array)
end

function Array.reduce(t, callable, accum)
	local call = Variant.call
	local start = 0
	if accum == nil then
		accum = rawget(t, 0)
		start = 1
	end
	for i = start, t.n - 1 do
		accum = call(callable, accum, rawget(t, i))
	end
	return accum
end

function Array.any(t, callable): boolean
	local call = Variant.call
	for i = 0, t.n - 1 do
		if Variant.truthy(call(callable, rawget(t, i))) then
			return true
		end
	end
	return false
end

function Array.all(t, callable): boolean
	local call = Variant.call
	for i = 0, t.n - 1 do
		if not Variant.truthy(call(callable, rawget(t, i))) then
			return false
		end
	end
	return true
end

function Array.bsearch(t, value, before: boolean?): number
	local lo, hi = 0, t.n
	local b = before == nil or before
	while lo < hi do
		local mid = math.floor((lo + hi) / 2)
		local v = rawget(t, mid)
		if b and Variant.less(v, value) or (not b and not Variant.less(value, v)) then
			lo = mid + 1
		else
			hi = mid
		end
	end
	return lo
end

function Array.hash(t): number
	local h = 5381
	for i = 0, t.n - 1 do
		h = (h * 33 + Variant.hash(rawget(t, i))) % 4294967296
	end
	return h
end

function Array.assign(t, other)
	if t == other then
		return
	end
	Array.clear(t)
	Array.append_array(t, other)
end

function Array.is_read_only(): boolean
	return false
end

function Array.is_typed(): boolean
	return false
end

-- PackedStringArray.join is String.join(array); expose the reverse convenience too.
function Array.join(t, sep: string): string
	local parts = table.create(t.n)
	for i = 0, t.n - 1 do
		parts[i + 1] = Variant.str(rawget(t, i))
	end
	return table.concat(parts, sep or "")
end

function Array._inject(v)
	Variant = v
end

return Array
