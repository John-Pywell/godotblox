local Headless = require("../../src/headless/Platform")
Headless.install(require("@lune/process").cwd)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local tree = Main.boot({mainScene="", autoloads=false})

-- A short Heartbeat used to leave the player stationary for one render
-- and move twice on the next, even though each pair spans exactly two ticks.
for _ = 1, 60 do
	assert(tree:_iterate(.013) == 1)
	assert(tree:_iterate(2/60 - .013) == 1)
end
for _, fps in {55, 60, 65, 90, 120, 30, 15} do
	local count = 0
	for _ = 1, fps do count += tree:_iterate(1/fps) end
	assert(count == 60, string.format("%d Hz advanced %d ticks", fps, count))
end
assert(tree:_iterate(.1) == 6)
assert(tree:_iterate(1) == 8)
assert(tree:_iterate(0) == 0)
print("PASS frame jitter, sustained frame rates and catch-up limit")

local Node = require("../../src/engine/scene/Node")
local setp = Main.GD.setp
local a,b,c = Node.new(),Node.new(),Node.new()
local calls = {}
local function tick()
	table.clear(calls)
	tree:_iterate(1/60)
	return table.concat(calls)
end
for i,node in {a,b,c} do
	node._physics_process = function() table.insert(calls,tostring(i)) end
end
tree.root:add_child(a)
tree.root:add_child(b)
assert(tick()=="12")
local phys,proc = tree._physGeneration,tree._procGeneration
a:add_child(c)
assert(tick()=="132")
a:remove_child(c)
b:add_child(c)
assert(tick()=="123")
setp(b,"process_mode",4)
assert(tick()=="1")
setp(b,"process_mode",0)
assert(tick()=="123")
tree.paused=true
assert(tick()=="")
tree.paused=false
b:remove_child(c)
assert(tick()=="12")
assert(tree._physGeneration==phys and tree._procGeneration==proc, "small edits or hit pause rebuilt the scene's lists")
print("PASS physics callback order, reparenting, inherited modes and hit pause")
