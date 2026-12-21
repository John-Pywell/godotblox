--!nonstrict
-- @rpc annotations: GD.rpcs tables with Godot's defaults, inherited by a derived script
-- (tests/gd2luau/project/rpcs.gd, rpcs_child.gd).
local T = require("../core/testkit")
local H = require("./harness")

local function conf(t)
	return t and { t[1], t[2], t[3], t[4] } or nil
end

local Rpcs = H.script("rpcs")
local own = rawget(Rpcs, "__rpcs")
T.section("defaults")
T.eq(conf(own.plain), { "authority", "call_remote", "reliable", 0 })
T.eq(conf(own.ask), { "any_peer", "call_local", "reliable", 0 })
T.section("every argument, the channel a constant")
T.eq(conf(own.stream), { "authority", "call_remote", "unreliable_ordered", 3 })
T.eq(conf(own.tell), { "any_peer", "call_remote", "reliable", 0 })
T.section("methods without @rpc")
T.eq(own.not_remote, nil)

T.section("a derived script inherits and overrides")
local Child = H.script("rpcs_child")
local mine = rawget(Child, "__rpcs")
T.eq(conf(mine.plain), { "authority", "call_remote", "reliable", 0 })
T.eq(conf(mine.stream), { "authority", "call_remote", "unreliable_ordered", 3 })
T.eq(conf(mine.ping), { "authority", "call_remote", "unreliable", 0 })
T.eq(conf(mine.tell), { "any_peer", "call_local", "reliable", 0 })
T.eq(conf(own.ping), nil)

T.finish("rpc_test")
