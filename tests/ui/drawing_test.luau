--!nonstrict
-- When canvas items are drawn, against Godot 4.5.1 (cases of tests/ui/project).
-- Run from the toolkit root:  python tools/run_tests.py ui
local H = require("./harness")
H.compare("drawing")
H.finish("drawing_test")
