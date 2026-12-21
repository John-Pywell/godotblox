--!nonstrict
-- queue_free deletes the node at the end of the frame (and only then).
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local tree = Main.boot({ autoloads = false, mainScene = "" })

local passed, failed = 0, 0
local function check(cond, what)
	if cond then
		passed += 1
	else
		failed += 1
		print("FAIL: " .. what)
	end
end

local Node = Class.byName.Node
local a = Node.new()
a.name = "A"
local b = Node.new()
b.name = "B"
a:add_child(b)
tree.root:add_child(a)
local exited = 0
local persistent = Signal.new(tree, "input_method_changed")
persistent:connect(Signal.Callable.new(b, "get_name"))
a:connect("tree_exited", function()
	exited += 1
end)
a:queue_free()
check(a:is_queued_for_deletion(), "marked as queued")
check(a:is_inside_tree(), "still in the tree in the same frame")
check(tree.root:get_node_or_null("A") == a, "still reachable in the same frame")
a:queue_free() -- twice is harmless
Main.frame(1 / 60)
check(exited == 1, "tree_exited fired once (" .. exited .. ")")
check(tree.root:get_node_or_null("A") == nil, "removed from the tree")
check(rawget(a, "_freed") == true, "node freed")
check(rawget(b, "_freed") == true, "child freed")
check(next(a._cmap) == nil, "deleted subtree released its child index")
persistent:connect(Signal.Callable.new(tree.root, "get_name"))
check(#persistent._conns == 1 and persistent._conns[1].callable.obj == tree.root,
	"reconnecting a persistent signal prunes the previous scene's listener")

-- outside the tree: freed at the end of the frame as well
local viewport = Class.byName.SubViewport.new()
local source, image, released = {}, {}, 0
viewport._rt = {src=source, img=image, release=function(img)
	assert(img == image)
	released += 1
end}
viewport:queue_free()
local c = Node.new()
c:queue_free()
Main.frame(1 / 60)
check(source.dead and released == 1 and viewport._rt == nil, "freed viewport retired its image")
check(rawget(c, "_freed") == true, "orphan freed")

-- Small edits must match a fresh depth-first traversal. In particular a
-- detached node may re-enter under a different parent before the next pass.
local log = {}
local function participant(parent, name)
	local n = Node.new()
	n.name = name
	n._process = function() table.insert(log, name) end
	parent:add_child(n)
	return n
end
local first = participant(tree.root, "First")
local second = participant(tree.root, "Second")
local function expect(order)
	table.clear(log)
	Main.frame(1 / 60)
	check(table.concat(log, ",") == order, "process order " .. order)
end
expect("First,Second")
local generation = tree._procGeneration
local child = participant(first, "Child")
expect("First,Child,Second")
child:reparent(second)
expect("First,Second,Child")
child:set_process(false)
second:remove_child(child)
first:add_child(child)
expect("First,Second")
child:set_process(true)
expect("First,Child,Second")
child:free()
expect("First,Second")
check(tree._procGeneration == generation, "small changes skipped full process rebuild")
first:free()
second:free()
expect("")

print(string.format("queue_free_test: %d passed, %d failed", passed, failed))
process.exit(failed > 0 and 1 or 0)
