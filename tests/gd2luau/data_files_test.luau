--!nonstrict
-- Files that scripts read themselves (tests/gd2luau/project/facts), which the build takes by the
-- filters of the project's export preset: tools/gen_files.py and FileAccess.
local T = require("../core/testkit")
local H = require("./harness")
local Platform = require("../../src/engine/core/Platform")
Platform.files = Platform.loadModule("res://_files")
local FileAccess, JSON = H.GD.G.FileAccess, H.GD.G.JSON

local warnings = {}
Platform.warn = function(text)
	table.insert(warnings, tostring(text))
end

T.section("a file that the include filter names")
local text = FileAccess.get_file_as_string("res://facts/plain.json")
T.eq(text, '{"name": "caf\u{e9} \\"x\\"",\r\n\t"list": [1, 2.5]}\n', "its text, byte for byte")
local parsed = JSON.parse_string(text)
T.eq(parsed and parsed.name, 'caf\u{e9} "x"', "which parses")
local bytes = FileAccess.get_file_as_bytes("res://facts/bytes.bin")
T.eq(bytes.n, 6, "a file that is no text: its length")
T.eq(bytes[1], 0, "a zero byte")
T.eq(bytes[2], 255, "a byte that is no UTF-8")
T.eq(#warnings, 0, "no warnings")

T.section("files that an exported game does not have")
T.eq(FileAccess.get_file_as_string("res://facts/kept/out.json"), "", "one the exclude filter names")
T.eq(FileAccess.get_file_as_string("res://facts/kept/out.json"), "", "read again")
T.eq(#warnings, 1, "one warning for a file")
T.ok(string.find(warnings[1] or "", "res://facts/kept/out.json", 1, true) ~= nil, "which names it")

T.section("which files a folder has")
local listed = {}
for _, name in H.GD.G.DirAccess.get_files_at("res://facts/shapes") do
	table.insert(listed, name)
end
T.eq(table.concat(listed, " "), "ship.blend", "a .blend that Godot imports, and not one it keeps or doesn't know")

T.finish("data_files_test")
