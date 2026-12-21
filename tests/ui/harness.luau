--!nonstrict
-- Runs the cases of tests/ui/project in the runtime and compares what they say with what they
-- said in Godot (tests/ui/ref/<suite>_ref.json, recorded by tests/make_refs.py ui).
--
--     local H = require("./harness")
--     H.compare("drawing")            -- every case of ref/drawing_ref.json
--     H.finish("drawing_test")
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root .. "/tests/ui/port")
Headless.setQuiet(true)
Headless.prime() -- scripts load from inside metamethods, where file reads cannot yield
local Main = require("../../src/engine/Main")
local GD = require("../../src/engine/core/GD")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Array = require("../../src/engine/core/Array")
local T = require("../core/testkit")

local H = {}
H.T = T
H.root = root
H.errors = {}

Signal.setErrorHandler(function(message, trace)
	table.insert(H.errors, tostring(message))
	print("SCRIPT ERROR: " .. tostring(message))
	print("    " .. string.sub(string.gsub(tostring(trace), "\n", "\n    "), 1, 900))
end)
H.tree = Main.boot({ autoloads = false, mainScene = "" })
assert(GD.loadScript("res://case.gd"), "tests/ui/port/generated is missing: run python tools/run_tests.py ui")

-- The lines a case says.
function H.run(name: string): { string }
	local script = GD.loadScript("res://" .. name .. ".gd")
	assert(script, "no case " .. name)
	local case = Class.instantiate(script)
	H.tree.root:add_child(case)
	local state = case:run() -- a FunctionState while it waits for frames
	local waits = type(state) == "table"
	local frames = 0
	while waits and not state.done do
		Main.frame(1 / 60)
		frames += 1
		if frames == 5000 then -- what it said until then shows where it stopped
			Array.append(case.lines, "(does not end)")
			break
		end
	end
	local lines = Array.to_list(case.lines)
	case:free()
	Main.frame(1 / 60)
	return lines
end

-- Whether two lines say the same: what stands between their numbers exactly, and the numbers up
-- to the rounding of 32-bit floats, which depends on the order in which the engine adds.
local NUMBER = "%-?%d+%.%d+"
function H.same(want: string?, got: string?): boolean
	if want == got then
		return true
	elseif not want or not got or string.gsub(want, NUMBER, "#") ~= string.gsub(got, NUMBER, "#") then
		return false
	end
	local numbers = string.gmatch(got, NUMBER)
	for number in string.gmatch(want, NUMBER) do
		if math.abs(tonumber(number) - tonumber(numbers())) > 0.0001 then
			return false
		end
	end
	return true
end

function H.compare(suite: string)
	local ref = serde.decode("json", fs.readFile(`{root}/tests/ui/ref/{suite}_ref.json`))
	local names = {}
	for name in ref do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		T.section(name)
		local want, got = ref[name], H.run(name)
		for i = 1, math.max(#want, #got) do
			local same = H.same(want[i], got[i])
			T.eq(if same then want[i] else got[i], want[i], `line {i}`)
			if not same then
				-- what follows is off as well: show the place, not every line after it
				for k = math.max(1, i - 6), i + 6 do
					print(`    {if k == i then ">" else " "} {k}  Godot: {want[k] or "-"}    here: {got[k] or "-"}`)
				end
				break
			end
		end
	end
	T.section("errors")
	T.eq(#H.errors, 0, "script errors")
end

H.finish = T.finish

return H
