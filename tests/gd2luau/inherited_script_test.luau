--!nonstrict
-- A scene that gives a node of the scene it inherits or instances another script
-- (tests/gd2luau/project/inherited.tscn). The expected values are what Godot 4.5.1 gives.
local T = require("../core/testkit")
local H = require("./harness")

local load = H.GD.G.load
local root = load("res://inherited.tscn"):instantiate()

T.section("a script that extends the old one")
local got = root:report()
T.eq(got[0], true, "a resource that the first scene gave")
T.eq(got[1], 3, "a number that it gave")
T.eq(got[2], "inherited", "what the inheriting scene gives itself")
T.eq(got[3], nil, "a variable that the first scene emptied")
T.eq(got[4], 7, "one with a setter")
T.eq(got[5], 6, "a variable that is not exported starts anew, and _init runs once on it")
T.eq(got[6].n, 1, "the setter ran once in the new script")
T.eq(got[7], 2, "the new script's own variable")

T.section("a script that only shares a name with it")
local child = root:get_node("Child")
T.eq(child.amount, 3, "the variable they both have")
T.eq(child.other, 4, "one of its own")
T.eq(child:get("held"), nil, "one it doesn't have")

T.section("set_script carries nothing over")
local base = load("res://inherited_base.tscn"):instantiate()
base.plain = 40
base:set_script(H.script("inherited_other"))
got = base:report()
T.eq(got[0], false, "an exported variable")
T.eq(got[1], 1, "and another")
T.ok(got[3] ~= nil, "one with a default")
T.eq(got[5], 6, "one that isn't exported")
T.eq(got[6].n, 0, "no setter ran")

T.finish("inherited_script_test")
