--!nonstrict
-- Runs a scenario of tests/physics3d/project, transpiled into tests/physics3d/port/generated
-- (tools/run_tests.py builds that port before it runs these tests), and compares what it wrote
-- with what the same script wrote in Godot 4.5.1 (see tests/make_refs.py).
--
-- Godot was asked twice: with its own 3D physics (ref/<name>_ref.json), which the headless back
-- end is ported from, and with Jolt Physics (ref/jolt/). Where the two disagree a value may be
-- either's, so that a game that was written against one of them is not held to the other; how
-- many values only Jolt agrees with is printed, and each scenario says how many it allows.
--
--     local H = require("./harness")
--     H.scenario("rays")
--     H.T.finish("rays_test")
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root .. "/tests/physics3d/port")
Headless.prime() -- scripts load from inside metamethods, where file reads cannot yield
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local GD = require("../../src/engine/core/GD")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")
local T = require("../core/testkit")

local H = { T = T, errors = {}, width = 300 }
H.tree = Main.boot({ autoloads = false, mainScene = "" })

Signal.setErrorHandler(function(message, trace)
	table.insert(H.errors, tostring(message))
	if H.verbose then
		print(message, trace)
	end
end)

-- Godot computes with 32-bit floats throughout, this runtime with 64 bits between vectors, and
-- the recorder keeps 6 decimals.
local TOLERANCE = 2e-4

local function show(value): string
	local text = T.show(value)
	return if #text > H.width then string.sub(text, 1, H.width) .. "..." else text
end

local differ

-- As `differ`, for two lists whose order means nothing.
local function differAsSets(got, want, path: string, tolerance: number): string?
	if got.n ~= #want then
		return `{path}: {got.n} entries, Godot has {#want}: {show(got)}, Godot has {show(want)}`
	end
	local taken = {}
	for i = 0, got.n - 1 do
		local found = false
		for k, candidate in want do
			if not taken[k] and differ(got[i], candidate, path, tolerance) == nil then
				taken[k] = true
				found = true
				break
			end
		end
		if not found then
			return `{path}: {show(got[i])} is not in Godot's {show(want)}`
		end
	end
	return nil
end

-- The first difference as text, or nil.
function differ(got, want, path: string, tolerance: number): string?
	if type(want) == "number" then
		if type(got) == "number" and math.abs(got - want) <= tolerance * math.max(1, math.abs(want)) then
			return nil
		end
	elseif type(got) == "vector" then
		if type(want) == "table" and #want == 3 then
			return differ(got.x, want[1], path .. ".x", tolerance)
				or differ(got.y, want[2], path .. ".y", tolerance)
				or differ(got.z, want[3], path .. ".z", tolerance)
		end
	elseif type(got) == "table" and type(want) == "table" then
		local mt = getmetatable(got)
		if mt == Array then
			if got.n ~= #want then
				return `{path}: {got.n} entries, Godot has {#want}: {show(got)}, Godot has {show(want)}`
			end
			for i = 1, got.n do
				local d = differ(got[i - 1], want[i], `{path}[{i - 1}]`, tolerance)
				if d then
					return d
				end
			end
			return nil
		elseif mt == Dictionary then
			local held = {}
			for _, key in Dictionary.rawkeys(got) do
				held[tostring(key)] = true
				if key == "any order" then
					return differAsSets(Dictionary.rawget(got, key), want[key], path, tolerance)
				end
				local d = differ(Dictionary.rawget(got, key), want[tostring(key)], `{path}.{key}`, tolerance)
				if d then
					return d
				end
			end
			for key, value in want do
				if not held[key] then
					return `{path}.{key}: missing, Godot has {show(value)}`
				end
			end
			return nil
		elseif mt == Types.Transform3D then
			return differ(got.basis, want, path .. ".basis", tolerance) or differ(got.origin, want[4], path .. ".origin", tolerance)
		elseif mt == Types.Basis then
			return differ(got.x, want[1], path .. ".x", tolerance)
				or differ(got.y, want[2], path .. ".y", tolerance)
				or differ(got.z, want[3], path .. ".z", tolerance)
		end
	elseif got == want or (got == nil and want == "<null>") then
		return nil
	end
	if type(got) == "table" and got.is_class and got:is_class("Node") and tostring(got.name) == want then
		return nil
	end
	return `{path}: {show(got)}, Godot has {show(want)}`
end

local function recorded(path: string)
	return serde.decode("json", fs.readFile(path))
end

-- Runs a scenario script and checks every value it writes; an array value by value.
-- options: tolerance (number), fields (for values that are lists: the tolerance of the entries
-- that have one of their own, by their index), jolt (how many values may be Jolt's alone,
-- default 0), except (the paths of values, or of entries of values that are lists, which are
-- not compared; the test explains each), loose (tolerances of the values that have one of their
-- own, by the name they are written under), differing (how many values may differ, for a back
-- end whose bodies are moved by something else than Godot's solver; default 0), tell (print
-- every difference). Gives the scenario.
function H.scenario(name: string, options)
	options = options or {}
	local tolerance = options.tolerance or TOLERANCE
	local want = recorded(`tests/physics3d/ref/{name}_ref.json`)
	local jolt = recorded(`tests/physics3d/ref/jolt/{name}_ref.json`)
	local C = GD.loadScript(`res://{name}.gd`)
	assert(C, `cannot load res://{name}.gd`)
	local scenario = C.new()
	scenario.tree = H.tree
	local ok, message = true, nil
	local function run(f, ...)
		if ok then
			ok, message = xpcall(f, function(e)
				return tostring(e) .. "\n" .. debug.traceback()
			end, ...)
		end
	end
	-- (Where Godot calls the main loop's `_physics_process`.)
	local frame = 0
	local signal = Variant.sig(H.tree, "physics_frame")
	local function step()
		if frame == 0 then
			run(scenario.play, scenario)
		elseif frame <= scenario.frames then
			run(scenario.step, scenario, frame)
		end
		frame += 1
	end
	signal:connect(step)
	repeat
		Main.frame(1 / 60)
	until frame > scenario.frames or not ok
	signal:disconnect(step)
	T.ok(ok, `{name} runs to its end: {message}`)
	local joltAlone, wrong, checked = 0, 0, 0
	local except, excepted = {}, {}
	for _, path in options.except or {} do
		except[path] = true
	end
	local fields = options.fields
	local loose = options.loose or {}
	local function compare(path: string, got, want, tolerance: number): string?
		if fields and type(got) == "table" and getmetatable(got) == Array and type(want) == "table" then
			for i = 0, got.n - 1 do
				local entry = `{path}[{i}]`
				local d = differ(got[i], want[i + 1], entry, fields[i] or tolerance)
				if except[entry] then
					excepted[entry] = true
				elseif d then
					return d
				end
			end
			return if got.n == #want then nil else `{path}: {got.n} entries, Godot has {#want}`
		end
		return differ(got, want, path, tolerance)
	end
	local function check(path: string, got, a, b, key: string)
		if except[path] then
			excepted[path] = true
			return
		end
		checked += 1
		local most = loose[key] or tolerance
		local d = compare(path, got, a, most)
		if d and b ~= nil and compare(path, got, b, most) == nil then
			joltAlone += 1
			if options.tell then
				print("as Jolt: " .. d)
			end
			d = nil
		end
		if d then
			wrong += 1
			if options.tell then
				print(d)
			end
		end
		if options.differing then
			return
		elseif d == nil or wrong <= 10 then
			T.ok(d == nil, `{name}: {d}`)
		else
			T.ok(false, `{name}: more`)
		end
	end
	local seen = {}
	for _, key in Dictionary.rawkeys(scenario.out) do
		local path = tostring(key)
		seen[path] = true
		local got, a, b = Dictionary.rawget(scenario.out, key), want[path], jolt[path]
		if type(got) == "table" and getmetatable(got) == Array and type(a) == "table" and #a == got.n then
			for i = 1, got.n do
				check(`{path}[{i - 1}]`, got[i - 1], a[i], if type(b) == "table" then b[i] else nil, path)
			end
		else
			check(path, got, a, b, path)
		end
	end
	for key in want do
		T.ok(seen[key], `{name}: {key} is missing`)
	end
	for path in except do
		T.ok(excepted[path], `{name}: {path} is an exception for a value that is not there`)
	end
	T.ok(joltAlone <= (options.jolt or 0), `{name}: {joltAlone} values only as Jolt has them`)
	if options.differing then
		T.ok(checked > 0 and wrong <= options.differing, `{name}: {wrong} of {checked} values differ`)
	end
	-- What it leaves behind is not in the way of the next one.
	for i = H.tree.root:get_child_count() - 1, 0, -1 do
		H.tree.root:get_child(i):queue_free()
	end
	Main.frame(1 / 60)
	print(`{name}: {checked} values, {wrong} wrong, {joltAlone} as Jolt alone has them`)
	return scenario
end

return H
