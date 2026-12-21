--!nonstrict
--!native
-- AStar3D and AStar2D (core/math/a_star.cpp, Godot 4.5): points joined by hand.
--
-- The search follows Godot's step by step, with the same binary heap (SortArray's push_heap,
-- pop_heap and adjust_heap) and the same order of a point's neighbours, so that of several
-- paths of one cost it finds the one that Godot finds. Costs are rounded to float32, as Godot's
-- `real_t` is.
--
-- Godot keeps points and neighbours in an AHashMap: a list in the order of insertion in which
-- the last entry takes the place of a removed one. `Bag` is that list.
--
-- A 2D graph is the 3D one with a z of 0 (as in Godot, whose AStar2D holds an AStar3D).

local Class = require("../core/Class")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")

local RefCounted = ObjectModule.RefCounted
local vcreate = vector.create
local ZERO = vcreate(0, 0, 0)
local INF = math.huge

local function f32(x: number): number
	return vcreate(x, 0, 0).x
end

local function fail(message: string)
	Signal.reportError(message, "")
end

---------------------------------------------------------------------------------------------
-- Bag: values by key, in a list (1-based)
---------------------------------------------------------------------------------------------
local function newBag()
	return { at = {}, keys = {}, values = {} }
end

local function bagSet(bag, key: number, value)
	local at = bag.at[key]
	if at then
		bag.values[at] = value
		return
	end
	at = #bag.keys + 1
	bag.at[key] = at
	bag.keys[at] = key
	bag.values[at] = value
end

local function bagErase(bag, key: number)
	local at = bag.at[key]
	if at == nil then
		return
	end
	local keys, values = bag.keys, bag.values
	local last = #keys
	if at ~= last then
		keys[at], values[at] = keys[last], values[last]
		bag.at[keys[at]] = at
	end
	keys[last], values[last] = nil, nil
	bag.at[key] = nil
end

---------------------------------------------------------------------------------------------
-- The open list: a heap of points, the best first (SortArray with the comparator SortPoints)
---------------------------------------------------------------------------------------------
-- Whether `a` is the worse of two points: the heap keeps such ones below.
local function worse(a, b): boolean
	if a.f ~= b.f then
		return a.f > b.f
	end
	return a.g < b.g
end

-- (positions are 0-based, as in Godot; the table is 1-based)
local function pushHeap(heap, hole: number, top: number, point)
	local parent = (hole - 1) // 2
	while hole > top and worse(heap[parent + 1], point) do
		heap[hole + 1] = heap[parent + 1]
		hole = parent
		parent = (hole - 1) // 2
	end
	heap[hole + 1] = point
end

local function popHeap(heap)
	local len = #heap - 1
	local point = heap[len + 1]
	heap[len + 1] = nil
	if len == 0 then
		return
	end
	local hole = 0
	local second = 2
	while second < len do
		if worse(heap[second + 1], heap[second]) then
			second -= 1
		end
		heap[hole + 1] = heap[second + 1]
		hole = second
		second = 2 * (second + 1)
	end
	if second == len then
		heap[hole + 1] = heap[second]
		hole = second - 1
	end
	pushHeap(heap, hole, 0, point)
end

---------------------------------------------------------------------------------------------
-- Both classes
---------------------------------------------------------------------------------------------
local function define(name: string)
	local AStar = Class.native(name, RefCounted)
	Class.prop(AStar, "neighbor_filter_enabled", false)
	AStar.__init = function(self)
		self._points = newBag()
		self._free = 0
		self._pass = 1
	end

	local function find(self, id: number, what: string)
		local at = self._points.at[id]
		if at == nil then
			fail(`{name}.{what}: point with id {id} doesn't exist`)
			return nil
		end
		return self._points.values[at]
	end

	function AStar.is_neighbor_filter_enabled(self): boolean
		return self.neighbor_filter_enabled
	end

	function AStar.get_available_point_id(self): number
		local at = self._points.at
		local id = self._free
		while at[id] do
			id += 1
		end
		self._free = id
		return id
	end

	function AStar.add_point(self, id: number, position, weight: number?)
		weight = f32(weight or 1)
		if id < 0 then
			fail(`{name}.add_point: can't add a point with a negative id: {id}`)
			return
		elseif weight < 0 then
			fail(`{name}.add_point: can't add a point with a weight scale less than 0.0: {weight}`)
			return
		end
		local at = self._points.at[id]
		if at then
			local point = self._points.values[at]
			point.position, point.weight = position, weight
			return
		end
		bagSet(self._points, id, {
			id = id, position = position, weight = weight, enabled = true,
			neighbours = newBag(), -- the points one can go to from it
			from = newBag(), -- the points one can only come from
			open = 0, closed = 0, g = 0, f = 0, toStart = 0, toEnd = 0, previous = nil,
		})
	end

	function AStar.has_point(self, id: number): boolean
		return self._points.at[id] ~= nil
	end

	function AStar.get_point_position(self, id: number)
		local point = find(self, id, "get_point_position")
		return if point then point.position else ZERO
	end

	function AStar.set_point_position(self, id: number, position)
		local point = find(self, id, "set_point_position")
		if point then
			point.position = position
		end
	end

	function AStar.get_point_weight_scale(self, id: number): number
		local point = find(self, id, "get_point_weight_scale")
		return if point then point.weight else 0
	end

	function AStar.set_point_weight_scale(self, id: number, weight: number)
		local point = find(self, id, "set_point_weight_scale")
		if point then
			if weight < 0 then
				fail(`{name}.set_point_weight_scale: can't set a weight scale less than 0.0: {weight}`)
				return
			end
			point.weight = f32(weight)
		end
	end

	function AStar.remove_point(self, id: number)
		local point = find(self, id, "remove_point")
		if point == nil then
			return
		end
		for _, other in point.neighbours.values do
			bagErase(other.neighbours, id)
			bagErase(other.from, id)
		end
		for _, other in point.from.values do
			bagErase(other.neighbours, id)
			bagErase(other.from, id)
		end
		bagErase(self._points, id)
		self._free = id
	end

	function AStar.connect_points(self, id: number, toId: number, bidirectional: boolean?)
		if id == toId then
			fail(`{name}.connect_points: can't connect the point with id {id} to itself`)
			return
		end
		local a = find(self, id, "connect_points")
		local b = a and find(self, toId, "connect_points")
		if b == nil then
			return
		end
		bagSet(a.neighbours, toId, b)
		bagErase(a.from, toId)
		if bidirectional ~= false then
			bagSet(b.neighbours, id, a)
			bagErase(b.from, id)
		elseif b.neighbours.at[id] == nil then
			bagSet(b.from, id, a)
		end
	end

	function AStar.disconnect_points(self, id: number, toId: number, bidirectional: boolean?)
		local a = find(self, id, "disconnect_points")
		local b = a and find(self, toId, "disconnect_points")
		if b == nil then
			return
		end
		bagErase(a.neighbours, toId)
		bagErase(b.from, id)
		if bidirectional ~= false then
			bagErase(b.neighbours, id)
			bagErase(a.from, toId)
		elseif b.neighbours.at[id] then
			bagSet(a.from, toId, b)
		end
	end

	-- Joined at all, or (not `bidirectional`) so that one can go from the first to the second.
	function AStar.are_points_connected(self, id: number, toId: number, bidirectional: boolean?): boolean
		local at = self._points.at
		local a, b = at[id], at[toId]
		if a == nil or b == nil then
			return false
		end
		local values = self._points.values
		if values[a].neighbours.at[toId] then
			return true
		end
		return bidirectional ~= false and values[b].neighbours.at[id] ~= nil
	end

	function AStar.get_point_connections(self, id: number)
		local point = find(self, id, "get_point_connections")
		return Array.from(if point then point.neighbours.keys else {})
	end

	function AStar.get_point_ids(self)
		return Array.from(self._points.keys)
	end

	function AStar.get_point_count(self): number
		return #self._points.keys
	end

	-- (the tables grow as they need to: the capacity is what was asked for, or what is held)
	function AStar.get_point_capacity(self): number
		return math.max(self._reserved or 0, #self._points.keys)
	end

	function AStar.reserve_space(self, count: number)
		if count <= 0 then
			fail(`{name}.reserve_space: the new capacity must be greater than 0: {count}`)
			return
		end
		self._reserved = count
	end

	function AStar.clear(self)
		self._points = newBag()
		self._free = 0
	end

	function AStar.set_point_disabled(self, id: number, disabled: boolean?)
		local point = find(self, id, "set_point_disabled")
		if point then
			point.enabled = disabled == false
		end
	end

	function AStar.is_point_disabled(self, id: number): boolean
		local point = find(self, id, "is_point_disabled")
		return point ~= nil and not point.enabled
	end

	-- The nearest point's id (the smallest of several as near), or -1.
	function AStar.get_closest_point(self, position, includeDisabled: boolean?): number
		local best, bestDistance = -1, INF
		for _, point in self._points.values do
			if point.enabled or includeDisabled then
				local d = position - point.position
				local distance = f32(vector.dot(d, d))
				if distance < bestDistance or (distance == bestDistance and point.id < best) then
					best, bestDistance = point.id, distance
				end
			end
		end
		return best
	end

	-- The nearest place on any connection between two enabled points, or a vector of INF.
	function AStar.get_closest_position_in_segment(self, position)
		local bestDistance = INF
		local best = nil
		for _, a in self._points.values do
			if a.enabled then
				for _, b in a.neighbours.values do
					-- (a connection both ways is looked at once)
					if b.enabled and (a.id < b.id or b.neighbours.at[a.id] == nil) then
						local low, high = if a.id < b.id then a.position else b.position, if a.id < b.id then b.position else a.position
						local along = high - low
						local length2 = vector.dot(along, along)
						local near = low
						if length2 >= 1e-20 then
							local d = vector.dot(along, position - low) / length2
							near = if d <= 0 then low elseif d >= 1 then high else low + along * d
						end
						local off = position - near
						local distance = vector.dot(off, off)
						if distance < bestDistance then
							best, bestDistance = near, distance
						end
					end
				end
			end
		end
		return best or vcreate(INF, INF, if name == "AStar3D" then INF else 0)
	end

	local function distanceBetween(self, fromId: number, toId: number): number
		local points = self._points
		local a, b = points.at[fromId], points.at[toId]
		if a == nil or b == nil then
			return 0
		end
		return vector.magnitude(points.values[a].position - points.values[b].position)
	end
	-- What a script defines instead (each takes two ids)
	AStar._estimate_cost = distanceBetween
	AStar._compute_cost = distanceBetween
	function AStar._filter_neighbor(_self, _fromId: number, _neighbourId: number): boolean
		return false
	end

	-- Finds the way from one point to another. Returns the last point of the way: `finish`, or
	-- with `partial` the point nearest to it that can be reached; nil when there is none.
	local function solve(self, start, finish, partial: boolean?)
		if not finish.enabled and not partial then
			return nil
		end
		self._pass += 1
		local pass = self._pass
		local filter = self.neighbor_filter_enabled
		local finishId = finish.id
		-- the costs of the class itself are read off the positions, without a call for each
		local compute = if self._compute_cost ~= distanceBetween then self._compute_cost else nil
		local estimate = if self._estimate_cost ~= distanceBetween then self._estimate_cost else nil
		local goal = finish.position
		local function rest(point): number
			return if estimate then f32(estimate(self, point.id, finishId)) else vector.magnitude(point.position - goal)
		end
		local nearest = nil
		start.g, start.toStart = 0, 0
		start.f = rest(start)
		start.toEnd = start.f
		start.previous = nil
		local heap = { start }
		while heap[1] do
			local point = heap[1]
			if nearest == nil or nearest.toEnd > point.toEnd or (nearest.toEnd >= point.toEnd and nearest.toStart > point.toStart) then
				nearest = point
			end
			if point == finish then
				return finish
			end
			popHeap(heap)
			point.closed = pass
			local position = point.position
			for _, other in point.neighbours.values do
				if not other.enabled or other.closed == pass then
					continue
				end
				if filter and self:_filter_neighbor(point.id, other.id) then
					continue
				end
				local cost = if compute then f32(compute(self, point.id, other.id)) else vector.magnitude(position - other.position)
				local g = f32(point.g + f32(cost * other.weight))
				local new = other.open ~= pass
				if new then
					other.open = pass
				elseif g >= other.g then
					continue
				end
				other.previous = point
				other.g = g
				other.f = f32(g + rest(other))
				other.toStart = g
				other.toEnd = f32(other.f - g)
				pushHeap(heap, if new then #heap else table.find(heap, other) - 1, 0, other)
			end
		end
		return if partial then nearest else nil
	end

	local function way(self, fromId: number, toId: number, partial: boolean?, what: string, field: string)
		local a = find(self, fromId, what)
		local b = a and find(self, toId, what)
		if b == nil then
			return Array.from({})
		end
		local last = if a == b then a else solve(self, a, b, partial)
		local out = {}
		while last do
			table.insert(out, last[field])
			if last == a then
				break
			end
			last = last.previous
		end
		local n = #out
		for i = 1, n // 2 do
			out[i], out[n + 1 - i] = out[n + 1 - i], out[i]
		end
		return Array.from(out)
	end

	function AStar.get_point_path(self, fromId: number, toId: number, partial: boolean?)
		return way(self, fromId, toId, partial, "get_point_path", "position")
	end

	-- (Godot refuses a disabled start here, and in get_point_path does not)
	function AStar.get_id_path(self, fromId: number, toId: number, partial: boolean?)
		if fromId ~= toId and self:is_point_disabled(fromId) then
			return Array.from({})
		end
		return way(self, fromId, toId, partial, "get_id_path", "id")
	end

	return AStar
end

return { AStar3D = define("AStar3D"), AStar2D = define("AStar2D") }
