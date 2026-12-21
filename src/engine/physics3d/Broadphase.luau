--!nonstrict
--!native
-- A balanced tree of boxes over things that come, go and move: which of them a box or a segment
-- may touch. A thing is any table; the tree keeps its place in `thing._leaf`.
--
-- A thing with a box that has no end (a world boundary) is not in the tree, but looked at in
-- every query.

local vcreate = vector.create
local vmin, vmax = vector.min, vector.max
local max, min = math.max, math.min

local Broadphase = {}
Broadphase.__index = Broadphase

-- Boxes this large have no end.
local ENDLESS = 1e10
-- The inverse of a direction's zero component (see MeshTree).
local STEEP = 1e30
local SLACK = 1e-5

function Broadphase.new()
	return setmetatable({
		root = 0,
		free = 0, -- first unused node, linked through `parent`
		count = 0,
		lo = {}, hi = {}, parent = {}, left = {}, right = {}, height = {}, things = {},
		endless = {},
	}, Broadphase)
end

local function area(lo, hi): number
	local e = hi - lo
	return e.x * e.y + e.y * e.z + e.z * e.x
end

local function newNode(tree): number
	local node = tree.free
	if node ~= 0 then
		tree.free = tree.parent[node]
	else
		node = tree.count + 1
		tree.count = node
	end
	tree.parent[node], tree.left[node], tree.right[node], tree.height[node] = 0, 0, 0, 0
	return node
end

local function freeNode(tree, node: number)
	tree.parent[node] = tree.free
	tree.things[node] = nil
	tree.free = node
end

-- Rotates the taller child of `a` up when the children differ by more than one in height.
-- Returns the node that is now in a's place.
local function balance(tree, a: number): number
	local left, right, height, parent, lo, hi = tree.left, tree.right, tree.height, tree.parent, tree.lo, tree.hi
	if height[a] < 2 then
		return a
	end
	local b, c = left[a], right[a]
	local lean = height[c] - height[b]
	if lean >= -1 and lean <= 1 then
		return a
	end
	-- up: the taller child, stay: the other
	local up, stay = if lean > 1 then c else b, if lean > 1 then b else c
	local f, g = left[up], right[up]
	left[up] = a
	parent[up] = parent[a]
	parent[a] = up
	local above = parent[up]
	if above ~= 0 then
		if left[above] == a then
			left[above] = up
		else
			right[above] = up
		end
	else
		tree.root = up
	end
	-- the taller grandchild stays up, the other goes down
	local high, low = if height[f] > height[g] then f else g, if height[f] > height[g] then g else f
	right[up] = high
	left[a], right[a] = stay, low
	parent[low] = a
	lo[a], hi[a] = vmin(lo[stay], lo[low]), vmax(hi[stay], hi[low])
	lo[up], hi[up] = vmin(lo[a], lo[high]), vmax(hi[a], hi[high])
	height[a] = 1 + max(height[stay], height[low])
	height[up] = 1 + max(height[a], height[high])
	return up
end

local function refit(tree, node: number)
	local left, right, height, parent, lo, hi = tree.left, tree.right, tree.height, tree.parent, tree.lo, tree.hi
	while node ~= 0 do
		node = balance(tree, node)
		local l, r = left[node], right[node]
		height[node] = 1 + max(height[l], height[r])
		lo[node], hi[node] = vmin(lo[l], lo[r]), vmax(hi[l], hi[r])
		node = parent[node]
	end
end

local function insertLeaf(tree, leaf: number)
	if tree.root == 0 then
		tree.root = leaf
		tree.parent[leaf] = 0
		return
	end
	local left, right, parent, lo, hi = tree.left, tree.right, tree.parent, tree.lo, tree.hi
	local llo, lhi = lo[leaf], hi[leaf]
	-- Down to the node next to which the leaf adds the least surface.
	local at = tree.root
	while left[at] ~= 0 do
		local l, r = left[at], right[at]
		local whole = area(lo[at], hi[at])
		local joined = area(vmin(lo[at], llo), vmax(hi[at], lhi))
		local here = 2 * joined
		local down = 2 * (joined - whole)
		local costL = area(vmin(lo[l], llo), vmax(hi[l], lhi)) + down
		if left[l] ~= 0 then
			costL -= area(lo[l], hi[l])
		end
		local costR = area(vmin(lo[r], llo), vmax(hi[r], lhi)) + down
		if left[r] ~= 0 then
			costR -= area(lo[r], hi[r])
		end
		if here < costL and here < costR then
			break
		end
		at = if costL < costR then l else r
	end
	local above = parent[at]
	local joint = newNode(tree)
	parent[joint] = above
	left[joint], right[joint] = at, leaf
	parent[at], parent[leaf] = joint, joint
	if above == 0 then
		tree.root = joint
	elseif left[above] == at then
		left[above] = joint
	else
		right[above] = joint
	end
	refit(tree, joint)
end

local function removeLeaf(tree, leaf: number)
	if tree.root == leaf then
		tree.root = 0
		return
	end
	local left, right, parent = tree.left, tree.right, tree.parent
	local joint = parent[leaf]
	local above = parent[joint]
	local sibling = if left[joint] == leaf then right[joint] else left[joint]
	parent[sibling] = above
	if above == 0 then
		tree.root = sibling
	else
		if left[above] == joint then
			left[above] = sibling
		else
			right[above] = sibling
		end
		refit(tree, above)
	end
	freeNode(tree, joint)
end

local function isEndless(lo, hi): boolean
	return hi.x - lo.x > ENDLESS or hi.y - lo.y > ENDLESS or hi.z - lo.z > ENDLESS
end

-- Puts a thing in, or moves it; whether its place has changed. `slack`: how far it can move on
-- before the tree has to change.
function Broadphase.place(tree, thing, lo, hi, slack: number): boolean
	local leaf = thing._leaf
	if isEndless(lo, hi) then
		if leaf ~= 0 then
			if leaf then
				tree:remove(thing)
			end
			table.insert(tree.endless, thing)
			thing._leaf = 0
		end
		return true
	end
	if leaf == 0 then
		tree:remove(thing)
		leaf = nil
	end
	if leaf then
		local l, h = tree.lo[leaf], tree.hi[leaf]
		if l.x <= lo.x and l.y <= lo.y and l.z <= lo.z and h.x >= hi.x and h.y >= hi.y and h.z >= hi.z then
			-- Still inside; but not when it has become much smaller than its place.
			local spare = (h - l) - (hi - lo)
			if max(spare.x, spare.y, spare.z) <= slack * 4 + SLACK then
				return false
			end
		end
		removeLeaf(tree, leaf)
	else
		leaf = newNode(tree)
		tree.things[leaf] = thing
		thing._leaf = leaf
	end
	local grow = vcreate(slack, slack, slack)
	tree.lo[leaf], tree.hi[leaf] = lo - grow, hi + grow
	tree.left[leaf], tree.right[leaf], tree.height[leaf] = 0, 0, 0
	insertLeaf(tree, leaf)
	return true
end

function Broadphase.remove(tree, thing)
	local leaf = thing._leaf
	if leaf == nil then
		return
	end
	thing._leaf = nil
	if leaf == 0 then
		table.remove(tree.endless, table.find(tree.endless, thing))
		return
	end
	removeLeaf(tree, leaf)
	freeNode(tree, leaf)
end

-- The box in which the tree keeps a thing; nil for one without end.
function Broadphase.placeOf(tree, thing)
	local leaf = thing._leaf
	if leaf == 0 then
		return nil
	end
	return tree.lo[leaf], tree.hi[leaf]
end

-- Everything whose place meets the box lo..hi, into the list `out`; returns how many.
function Broadphase.cull(tree, lo, hi, out): number
	local count = 0
	for _, thing in tree.endless do
		count += 1
		out[count] = thing
	end
	if tree.root == 0 then
		return count
	end
	local los, his, left, right, things = tree.lo, tree.hi, tree.left, tree.right, tree.things
	local lx, ly, lz, hx, hy, hz = lo.x, lo.y, lo.z, hi.x, hi.y, hi.z
	local pending, top = { tree.root }, 1
	while top > 0 do
		local node = pending[top]
		top -= 1
		local a, b = los[node], his[node]
		if a.x <= hx and b.x >= lx and a.y <= hy and b.y >= ly and a.z <= hz and b.z >= lz then
			local l = left[node]
			if l == 0 then
				count += 1
				out[count] = things[node]
			else
				pending[top + 1], pending[top + 2] = right[node], l
				top += 2
			end
		end
	end
	return count
end

local function inverse(x: number): number
	if x == 0 then
		return STEEP
	end
	return max(-STEEP, min(STEEP, 1 / x))
end

local stack, stackNear = table.create(128), table.create(128)

-- fn(thing, limit) for everything whose place the segment meets, nearer ones first. fn returns
-- the part of the segment that is still of interest (at first 1); 0 ends the walk, but for what
-- the start is inside of.
function Broadphase.ray(tree, from, to, fn)
	local limit = 1
	for _, thing in tree.endless do
		limit = fn(thing, limit)
	end
	if tree.root == 0 then
		return
	end
	local los, his, left, right, things = tree.lo, tree.hi, tree.left, tree.right, tree.things
	local rel = to - from
	local inv = vcreate(inverse(rel.x), inverse(rel.y), inverse(rel.z))
	local top = 0
	local function near(node: number): number?
		local t1, t2 = (los[node] - from) * inv, (his[node] - from) * inv
		local a, b = vmin(t1, t2), vmax(t1, t2)
		local enter = max(a.x, a.y, a.z, 0)
		if enter <= min(b.x, b.y, b.z, limit) + SLACK then
			return enter
		end
		return nil
	end
	local at = near(tree.root)
	if at then
		top = 1
		stack[1], stackNear[1] = tree.root, at
	end
	while top > 0 do
		local node, enter = stack[top], stackNear[top]
		top -= 1
		if enter <= limit + SLACK then
			local l = left[node]
			if l == 0 then
				limit = fn(things[node], limit)
			else
				local r = right[node]
				local nearL, nearR = near(l), near(r)
				if nearL and nearR and nearL <= nearR then
					stack[top + 1], stackNear[top + 1] = r, nearR
					stack[top + 2], stackNear[top + 2] = l, nearL
					top += 2
				else
					if nearL then
						top += 1
						stack[top], stackNear[top] = l, nearL
					end
					if nearR then
						top += 1
						stack[top], stackNear[top] = r, nearR
					end
				end
			end
		end
	end
end

return Broadphase
