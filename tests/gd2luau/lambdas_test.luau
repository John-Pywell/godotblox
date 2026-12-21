--!nonstrict
-- Multi-line lambdas in brackets, statement lambdas, inline lambdas with several statements,
-- `as` and the ternary, `!` after an operator (tests/gd2luau/project/lambdas.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")

local obj = H.script("lambdas").new()

T.section("a block closed by a bracket on its last line")
T.eq(obj:closed_on_last_line(), 41)

T.section("a block closed by a dedent, then a comma")
T.eq(obj:closed_by_dedent(), Array.from({ "positive", 30 }))

T.section("nested lambdas")
T.eq(obj:nested(), 6)

T.section("lambdas as statement values")
T.eq(obj:statement_lambda(), 10)

T.section("a parenthesised lambda")
T.eq(obj:called_at_once(), "ab")

T.section("inline lambdas with several statements")
T.eq(obj:inline_statements(), Array.from({ 7, 8, 100, 200 }))

T.section("as inside a ternary")
T.eq(obj:cast_in_ternary(true), 5)
T.eq(obj:cast_in_ternary(false), -1)

T.section("a ternary of lambdas")
T.eq(obj:ternary_lambda(true), 1)
T.eq(obj:ternary_lambda(false), 2)

T.section("not after an operator")
T.eq(obj:not_after_operator(true, false), false)
T.eq(obj:not_after_operator(true, true), true)

T.finish("lambdas_test")
