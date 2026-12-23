--!nonstrict
-- The renderer passes over every branch of the tree without canvas items, by the count that
-- each node keeps of those below it: the count is right whatever moves about.
local T = require("./testkit")
require("../../src/engine/scene/Classes").load()
local Class = require("../../src/engine/core/Class")

local KINDS = { "Node", "Node3D", "Node2D", "Control", "CanvasLayer", "Node3D" }
local random = 11
local function pick(n: number): number
	random = (random * 16807) % 2147483647
	return random % n + 1
end

local function new(class: string)
	return Class.instantiate(Class.byName[class])
end

local function counted(node): number
	local n = if node._is_canvas_item then 1 else 0
	for _, child in node._children do
		n += counted(child)
	end
	return n
end

local function above(node, other): boolean
	while node do
		if node == other then
			return true
		end
		node = node._parent
	end
	return false
end

T.section("canvas items below a node")
local root = new("Node")
local nodes = { root }
for i = 1, 400 do
	local node = new(KINDS[pick(#KINDS)])
	nodes[pick(#nodes)]:add_child(node)
	table.insert(nodes, node)
	if i % 3 == 0 then
		local moved = nodes[1 + pick(#nodes - 1)]
		local to = nodes[pick(#nodes)]
		moved._parent:remove_child(moved)
		if above(to, moved) then
			to = root
		end
		to:add_child(moved)
	end
end
local wrong = 0
for _, node in nodes do
	if node._nc ~= counted(node) then
		wrong += 1
	end
end
T.eq(wrong, 0, "each node knows how many there are")
T.ok(root._nc > 50, "and there are some")
local bare = new("Node3D")
bare:add_child(new("Node3D"))
T.eq(bare._nc, 0, "a branch of the 3D world has none")
T.finish("canvas_count_test")
