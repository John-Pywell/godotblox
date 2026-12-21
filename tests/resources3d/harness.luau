--!nonstrict
-- Runs a scenario of tests/resources3d/project, transpiled into tests/resources3d/port/generated
-- (tools/run_tests.py builds that port before it runs these tests), and compares what it wrote
-- with what the same script wrote in Godot 4.5.1 (ref/<name>_ref.json, see tests/make_refs.py).
--
--     local H = require("./harness")
--     H.scenario("meshes")
--     H.T.finish("meshes_test")
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root .. "/tests/resources3d/port")
Headless.prime() -- scripts load from inside metamethods, where file reads cannot yield
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Array = require("../../src/engine/core/Array")
local ByteArray = require("../../src/engine/core/ByteArray")
local Dictionary = require("../../src/engine/core/Dictionary")
local GD = require("../../src/engine/core/GD")
local Signal = require("../../src/engine/core/Signal")
local Variant = require("../../src/engine/core/Variant")
local T = require("../core/testkit")

local H = { T = T, errors = {} }
H.tree = Main.boot({ autoloads = false, mainScene = "" })

Signal.setErrorHandler(function(message, trace)
	table.insert(H.errors, tostring(message))
	if H.verbose then
		print(message, trace)
	end
end)

-- Both sides compute in 32-bit floats, but some steps are 64-bit here: results differ by a few
-- of the last digits (the recorder keeps 6 decimals).
local TOLERANCE = 1e-5
-- Godot keeps the directions of a stored surface in 16 bits per number.
local LOOSE = { normal = 1e-4, tangent = 1e-4, weights = 2e-5 }
H.loose = LOOSE

local FIELDS = {
	Color = { "r", "g", "b", "a" },
	Quaternion = { "x", "y", "z", "w" },
	Vector4 = { "x", "y", "z", "w" },
	AABB = { "position", "size" },
	Basis = { "x", "y", "z" },
	Transform2D = { "x", "y", "origin" },
}
local kinds = {}
for name in FIELDS do
	kinds[require("../../src/engine/core/Types")[name]] = name
end
kinds[require("../../src/engine/core/Types").Plane] = "Plane"
kinds[require("../../src/engine/core/Types").Transform3D] = "Transform3D"

local function show(value): string
	local text = T.show(value)
	return if #text > 300 then string.sub(text, 1, 300) .. "..." else text
end

-- The first difference as text, or nil.
local function differ(got, want, path: string, tolerance: number): string?
	if type(want) == "number" then
		if type(got) == "number" and math.abs(got - want) <= tolerance * math.max(1, math.abs(want)) then
			return nil
		end
	elseif type(got) == "vector" then
		if type(want) == "table" and (#want == 2 or #want == 3) then
			local parts = { got.x, got.y, got.z }
			for i, w in want do
				local d = differ(parts[i], w, `{path}[{i - 1}]`, tolerance)
				if d then
					return d
				end
			end
			return nil
		end
	elseif type(got) == "table" and type(want) == "table" then
		got = ByteArray.plain(got)
		local mt = getmetatable(got)
		local kind = kinds[mt]
		local list
		if mt == Array then
			list = Array.to_list(got)
			if got.n ~= #want then
				return `{path}: {got.n} entries, Godot has {#want}`
			end
			for i = 1, got.n do
				local d = differ(list[i], want[i], `{path}[{i - 1}]`, tolerance)
				if d then
					return d
				end
			end
			return nil
		elseif mt == Dictionary then
			local seen = {}
			for _, key in Dictionary.rawkeys(got) do
				local name = tostring(key)
				seen[name] = true
				local d = differ(Dictionary.rawget(got, key), want[name], `{path}.{name}`, LOOSE[name] or tolerance)
				if d then
					return d
				end
			end
			for name in want do
				if not seen[name] then
					return `{path}.{name} is missing`
				end
			end
			return nil
		elseif kind == "Plane" then
			list = { got.normal.x, got.normal.y, got.normal.z, got.d }
		elseif kind == "Transform3D" then
			list = { got.basis.x, got.basis.y, got.basis.z, got.origin }
		elseif kind then
			list = {}
			for i, field in FIELDS[kind] do
				list[i] = got[field]
			end
		end
		if list then
			for i, w in want do
				local d = differ(list[i], w, `{path}[{i - 1}]`, tolerance)
				if d then
					return d
				end
			end
			return nil
		end
	elseif got == want or tostring(got) == want or (got == nil and want == "<null>") then
		return nil
	end
	if type(got) == "table" and got.get_class and got:get_class() == want then
		return nil
	end
	return `{path}: {show(got)}, Godot has {show(want)}`
end

-- Run a scenario script and check every value it writes.
function H.scenario(name: string)
	local want = serde.decode("json", fs.readFile(`tests/resources3d/ref/{name}_ref.json`))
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
	-- (Where Godot calls the main loop's `_process`: between the physics and the idle half of a
	-- frame.)
	local frame = 0
	local signal = Variant.sig(H.tree, "process_frame")
	local function step()
		if frame == 0 then
			run(scenario.play, scenario)
		end
		if scenario.frames > 0 then
			run(scenario.step, scenario, frame)
		end
		frame += 1
	end
	signal:connect(step)
	repeat
		Main.frame(1 / 60)
	until frame > scenario.frames
	signal:disconnect(step)
	T.ok(ok, `{name} runs to its end: {message}`)
	local seen = {}
	for _, key in Dictionary.rawkeys(scenario.out) do
		seen[key] = true
		local d = differ(Dictionary.rawget(scenario.out, key), want[key], key, LOOSE[key] or TOLERANCE)
		T.ok(d == nil, `{name}: {d}`)
	end
	for key in want do
		T.ok(seen[key], `{name}: {key} is missing`)
	end
end

return H
