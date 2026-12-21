--!nonstrict
-- Exported Node references of a scene (tests/gd2luau/project/exports.tscn): the scene file
-- holds paths, the instance holds the nodes.
local T = require("../core/testkit")
local H = require("./harness")

local scene = H.GD.G.load("res://exports.tscn")
T.ok(scene ~= nil, "the scene loads")
local root = scene:instantiate()
local holder = root:get_node("Holder")
local later = root:get_node("Later")
local deep = root:get_node("Later/Deep")

T.section("a path becomes the node it leads to")
T.ok(holder.target == later, "a node declared after the one that refers to it")
T.eq(holder.others.n, 3, "an array of paths keeps its length")
T.ok(holder.others[0] == later and holder.others[1] == root and holder.others[2] == deep, "an array of paths becomes the nodes")
T.eq(holder.missing, nil, "a path that leads nowhere gives null")
T.eq(holder.label, "holder", "other properties are untouched")

T.section("a setter is given the node")
T.ok(holder.watched == deep, "the property")
T.ok(holder.seen_by_setter == deep, "what the setter saw")

T.section("each instance refers to its own nodes")
local second = scene:instantiate()
T.ok(second:get_node("Holder").target == second:get_node("Later"), "the second instance's node")
T.ok(second:get_node("Holder").target ~= later, "not the first instance's")

T.finish("exports_test")
