--!nonstrict
-- What the build makes of a model's long arrays for a place (tools/blobs.py), and how
-- tools/place.py writes a module's requires.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local T = require("../core/testkit")

local GENERATED = "tests/models/port/generated/"

-- What Python code that has the port as `port` prints as JSON.
local function python(code: string)
	local done = process.exec("python", { "-c", [[
import json, sys
sys.path.insert(0, "tools")
import project, blobs, place
port = project.load("tests/models/port")
print(json.dumps(]] .. code .. "))" })
	assert(done.ok, done.stderr)
	return serde.decode("json", done.stdout)
end

T.section("each array is packed whole")
local count = 0
for _, file in fs.readDir(GENERATED .. "models") do
	local name = string.match(file, "^(.*)%.bin$")
	if name then
		count += 1
		local packed = fs.readFile(GENERATED .. "blobs/" .. name .. ".zst")
		local content = fs.readFile(GENERATED .. "models/" .. file)
		T.ok(serde.decompress("zstd", packed) == content, name)
		T.eq(string.unpack("<I4", packed, 7), #content, "its header has the length, without which Roblox reads none of it")
	end
end
T.ok(count > 3, "there are some")
T.eq(serde.decode("json", fs.readFile(GENERATED .. "blobs/left_out.json")), {}, "none left out by default")

T.section("the pixels of the pictures that scripts read")
T.ok(fs.isFile(GENERATED .. "blobs/drawn/dot.png.rgba.zst") and not fs.isFile(GENERATED .. "blobs/dome.png.rgba.zst"), "and of no other")
local pixels, w, h = require("../../src/headless/Png").decode(fs.readFile("tests/models/project/checker.png"))
T.eq(#serde.decompress("zstd", fs.readFile(GENERATED .. "blobs/checker.png.rgba.zst")), w * h * 4)
T.ok(serde.decompress("zstd", fs.readFile(GENERATED .. "blobs/checker.png.rgba.zst")) == buffer.tostring(pixels), "are the picture's")
T.ok(fs.readFile(GENERATED .. "pictures/checker.png.rgba") == buffer.tostring(pixels), "for a headless run too")

T.section("what is left out")
local function without(drawn, read)
	return python(string.format("port.config.__setitem__('meshes', {'drawn': %s, 'read': %s}) or sorted(blobs.left_out(port))", drawn, read))
end
T.eq(without("['tower.gltf']", "[]"), { "tower.gltf.mesh0", "tower.gltf.mesh1" }, "the meshes of a model that is only drawn")
local kept = without("['tower.gltf']", "['Sto*']")
T.eq(#kept, 1, "but not one whose material is named")

T.section("requires")
local function rewritten(source: string): string
	return python("[place.rewrite(" .. serde.encode("json", source) .. ", 'Game')]")[1]
end
T.eq(rewritten('local A = require("./A")\nlocal function f(x) end\n'), 'local A = require(script.Parent["A"])\nlocal function f(x) end\n', "of a module beside it")
local shadowed = rewritten('--!native\nlocal function f(a, script)\n\treturn require("./A")\nend\n')
T.eq(shadowed, '--!native\nlocal _module = script local function f(a, script)\n\treturn require(_module.Parent["A"])\nend\n', "where a variable is called script")

T.finish("blobs_test")
