--!nonstrict
-- Constants and enums that read ones declared further down (tests/gd2luau/project/const_order.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")

T.section("a constant reads a constant, an enum and a preloaded script declared below it")
local BASE = 5
local DOUBLE = BASE * 2
local LAST = BASE + 1
T.eq(
	H.script("const_order").new():run(),
	Array.from({ DOUBLE, Array.from({ "first", "second" }), DOUBLE + LAST, DOUBLE + 1, BASE, LAST, DOUBLE })
)

T.section("get_script_constant_map() lists the script's constants and enums in declared order")
local constants = H.script("const_order").new():constants()
T.eq(constants:keys(), Array.from({ "DOUBLE", "LABELS", "FROM_ENUMS", "FIRST_FREE", "LAST", "Kind", "NAMES", "BASE" }))
T.eq(constants.DOUBLE, DOUBLE)
T.eq(constants.LAST, LAST)
T.eq(constants.Kind.B, DOUBLE)
T.eq(constants.NAMES.FIRST, "first")

T.finish("const_order_test")
