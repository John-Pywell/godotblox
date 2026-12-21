--!nonstrict
-- FileAccess / DirAccess / JSON / HTTPRequest / Marshalls (scene/Files.luau) and the user://
-- storage contract, including the save / load sequences of the game's Save.gd and Settings.gd.
-- Run from the toolkit root:  tools/bin/lune run tests/files/files_test.luau

local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local T = require("../core/testkit")
local R = require("./refdec")
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Types = require("../../src/engine/core/Types")
local Signal = require("../../src/engine/core/Signal")
local Platform = require("../../src/engine/core/Platform")
local GD = require("../../src/engine/core/GD")
local Files = require("../../src/engine/scene/Files")
local Singletons = require("../../src/engine/scene/Singletons")

local G = GD.G
local C = Class.byName
local FileAccess, DirAccess, JSON = G.FileAccess, G.DirAccess, G.JSON
local eq, ok, no = T.eq, T.ok, T.no
local V = vector.create

local OK, FAILED, ERR_FILE_NOT_FOUND, ERR_FILE_CANT_OPEN = 0, 1, 7, 12
local ERR_FILE_UNRECOGNIZED, ERR_FILE_CORRUPT, ERR_FILE_EOF = 15, 16, 18
local ERR_CANT_CREATE, ERR_INVALID_PARAMETER, ERR_ALREADY_EXISTS = 20, 31, 32

local function A(...)
	return Array.from({ ... }, select("#", ...))
end
local function D(...)
	return Dictionary.fromPairs(select("#", ...) // 2, { ... })
end
local function list(arr)
	local t = {}
	for i = 0, arr.n - 1 do
		t[i + 1] = arr[i]
	end
	return t
end

-- storage platform stubs ----------------------------------------------------------------------
local disk = nil -- what storageSave last persisted (copy)
local saves = {}
Platform.storageLoad = function()
	return disk and table.clone(disk) or nil
end
Platform.storageSave = function(files, changed)
	disk = table.clone(files)
	table.insert(saves, changed)
end
local warnings = {}
Platform.warn = function(msg)
	table.insert(warnings, msg)
end
local function fresh(initial)
	disk = initial
	table.clear(saves)
	Files._reset()
end

---------------------------------------------------------------------------------------------
T.section("store_var / get_var round trip")
fresh(nil)
local complex = D(
	"int", 42, "neg", -7, "big", 2 ^ 40 + 3, "huge", -(2 ^ 53), "float", 0.1, "f32", 3.25, "negz", -0.0,
	"str", "héllo 日本語 \0 nul", "empty", "", "t", true, "f", false, "nil", nil,
	"v2", V(1.5, -2.25, 0), "v3", V(1, 2, 3), "color", Types.Color.raw(0.1, 0.2, 0.3, 0.4),
	"rect", Types.Rect2.raw(V(1, 2, 0), V(3, 4, 0)), "xform", Types.Transform2D.raw(V(1, 0, 0), V(0, 1, 0), V(5, 6, 0)),
	"arr", A(1, "two", A(3, A()), D("k", 1)), 7, "int key", 1.5, "float key",
	"nested", D("a", D("b", D("c", A(nil, true))))
)
local f = FileAccess.open("user://data.bin", FileAccess.WRITE)
ok(f ~= nil, "open WRITE")
ok(f:store_var(complex))
ok(f:store_var("second"))
f:close()
f = FileAccess.open("user://data.bin", FileAccess.READ)
local back = f:get_var()
ok(R.same(back, complex, true), "dictionary survives: " .. T.show(back))
eq(f:get_var(), "second")
eq(f:get_position(), f:get_length())
no(f:eof_reached())
eq(f:get_var(), nil, "past the end")
ok(f:eof_reached())
f:close()
local bytes = G.var_to_bytes(complex)
ok(R.same(G.bytes_to_var(bytes), complex, true), "var_to_bytes / bytes_to_var")
eq(G.Marshalls.base64_to_variant(G.Marshalls.variant_to_base64(A(1, "x"))) and true, true)
eq(G.Marshalls.base64_to_utf8(G.Marshalls.utf8_to_base64("héllo")), "héllo")
eq(G.Marshalls.raw_to_base64(A(77, 97, 110)), "TWFu")
eq(list(G.Marshalls.base64_to_raw("TWFu")), { 77, 97, 110 })

-- large data stays fast
local bigArr = {}
for i = 1, 20000 do
	bigArr[i] = D("i", i, "name", "item" .. i, "pos", V(i, -i, 0))
end
local t0 = os.clock()
f = FileAccess.open("user://big.bin", FileAccess.WRITE)
f:store_var(Array.from(bigArr))
f:close()
f = FileAccess.open("user://big.bin", FileAccess.READ)
local bigBack = f:get_var()
local dt = os.clock() - t0
eq(bigBack.n, 20000)
eq(bigBack[19999].name, "item20000")
ok(dt < 1.5, string.format("20k dictionaries round trip in %.3fs", dt))

---------------------------------------------------------------------------------------------
T.section("binary access")
fresh(nil)
f = FileAccess.open("user://b.bin", FileAccess.WRITE)
f:store_8(0x1FF)
f:store_16(0xBEEF)
f:store_32(0xDEADBEEF)
f:store_64(-2)
f:store_float(1.1)
f:store_double(1.1)
f:store_half(-2.5)
f:store_pascal_string("pas")
f:store_buffer(A(1, 2, 3))
f.big_endian = true
f:store_16(0x0102)
f:store_32(0x01020304)
f:close()
f = FileAccess.open("user://b.bin", FileAccess.READ)
eq(f:get_length(), 1 + 2 + 4 + 8 + 4 + 8 + 2 + 7 + 3 + 2 + 4)
eq(f:get_8(), 0xFF)
eq(f:get_16(), 0xBEEF)
eq(f:get_32(), 0xDEADBEEF)
eq(f:get_64(), -2)
eq(f:get_float(), 1.100000023841858)
eq(f:get_double(), 1.1)
eq(f:get_half(), -2.5)
eq(f:get_pascal_string(), "pas")
eq(list(f:get_buffer(3)), { 1, 2, 3 })
f.big_endian = true
eq(f:get_16(), 0x0102)
eq(f:get_32(), 0x01020304)
no(f:eof_reached())
eq(f:get_8(), 0, "read past end")
ok(f:eof_reached())
eq(f:get_error(), ERR_FILE_EOF)
f:seek(1)
f.big_endian = false
eq(f:get_16(), 0xBEEF, "seek")
f:seek_end(-4)
eq(f:get_position(), f:get_length() - 4)
f:close()
no(f:is_open())

T.section("text access")
f = FileAccess.open("user://t.txt", FileAccess.WRITE)
f:store_string("\xEF\xBB\xBFline1\r\n")
f:store_line("line2")
f:store_csv_line(A("a", 'b"q', "c,d", "e\nf"))
f:store_string("last")
f:close()
f = FileAccess.open("user://t.txt", FileAccess.READ)
eq(f:get_as_text(), 'line1\r\nline2\na,"b""q","c,d","e\nf"\nlast')
eq(f:get_as_text(true), 'line1\nline2\na,"b""q","c,d","e\nf"\nlast')
eq(f:get_position(), 0, "get_as_text keeps the position")
f:seek(3)
eq(f:get_line(), "line1")
eq(f:get_line(), "line2")
eq(list(f:get_csv_line()), { "a", 'b"q', "c,d", "e\nf" })
no(f:eof_reached())
eq(f:get_line(), "last")
ok(f:eof_reached())
f:close()
eq(FileAccess.get_file_as_string("user://t.txt"), 'line1\r\nline2\na,"b""q","c,d","e\nf"\nlast')
eq(FileAccess.get_file_as_bytes("user://t.txt").n, 3 + 7 + 6 + 21 + 4)

T.section("open errors and modes")
fresh(nil)
eq(FileAccess.open("user://missing.txt", FileAccess.READ), nil)
eq(FileAccess.get_open_error(), ERR_FILE_NOT_FOUND)
eq(FileAccess.open("user://nodir/x.txt", FileAccess.WRITE), nil)
eq(FileAccess.get_open_error(), ERR_FILE_NOT_FOUND)
eq(FileAccess.open("res://x.txt", FileAccess.WRITE), nil)
eq(FileAccess.get_open_error(), ERR_FILE_CANT_OPEN)
f = FileAccess.open("user://m.txt", FileAccess.WRITE)
eq(FileAccess.get_open_error(), OK)
f:store_string("abcdef")
no(FileAccess.file_exists("user://m.txt"), "a new file appears when it is closed")
eq(f:get_8(), 0, "WRITE handle cannot read")
f:close()
ok(FileAccess.file_exists("user://m.txt"))
f = FileAccess.open("user://m.txt", FileAccess.READ_WRITE)
f:seek(2)
f:store_string("XY")
f:seek(0)
eq(f:get_buffer(6):get_string_from_utf8(), "abXYef")
f:close()
eq(FileAccess.get_file_as_string("user://m.txt"), "abXYef")
f = FileAccess.open("user://m.txt", FileAccess.WRITE_READ)
f:store_string("new")
f:seek(0)
eq(f:get_as_text(), "new")
f:close()
eq(FileAccess.get_file_as_string("user://m.txt"), "new")
f = FileAccess.open("user://m.txt", FileAccess.READ)
no(f:store_string("x"), "READ handle cannot write")
f:close()
-- unclosed writes are committed at the end of the frame (Godot closes on last reference)
local g = FileAccess.open("user://unclosed.txt", FileAccess.WRITE)
g:store_line("hello")
no(FileAccess.file_exists("user://unclosed.txt"))
Files.endFrame(nil, 0)
eq(FileAccess.get_file_as_string("user://unclosed.txt"), "hello\n")

T.section("encrypted files")
fresh(nil)
f = FileAccess.open_encrypted_with_pass("user://e.dat", FileAccess.WRITE, "secret")
ok(f ~= nil)
f:store_var(D("x", 1))
f:close()
f = FileAccess.open_encrypted_with_pass("user://e.dat", FileAccess.READ, "secret")
ok(f ~= nil and R.same(f:get_var(), D("x", 1)), "read back with the same password")
f:close()
eq(FileAccess.open_encrypted_with_pass("user://e.dat", FileAccess.READ, "wrong"), nil)
eq(FileAccess.get_open_error(), ERR_FILE_CORRUPT)
local plain = FileAccess.open("user://e.dat", FileAccess.READ)
eq(plain:get_buffer(4):get_string_from_utf8(), "GDEC", "plain open sees the header")
plain:close()
f = FileAccess.open("user://p.txt", FileAccess.WRITE)
f:store_string("plain")
f:close()
eq(FileAccess.open_encrypted_with_pass("user://p.txt", FileAccess.READ, "secret"), nil)
eq(FileAccess.get_open_error(), ERR_FILE_UNRECOGNIZED)
eq(FileAccess.open_encrypted_with_pass("user://none.dat", FileAccess.READ, "secret"), nil)
eq(FileAccess.get_open_error(), ERR_FILE_NOT_FOUND)
f = FileAccess.open_encrypted("user://k.dat", FileAccess.WRITE, A(1, 2, 3))
f:store_32(7)
f:close()
f = FileAccess.open_encrypted("user://k.dat", FileAccess.READ, A(1, 2, 3))
eq(f:get_32(), 7)
eq(f:get_length(), 4)

---------------------------------------------------------------------------------------------
T.section("DirAccess")
fresh(nil)
ok(DirAccess.dir_exists_absolute("user://"), "user:// root exists")
eq(DirAccess.open("user://nope"), nil)
eq(DirAccess.get_open_error(), ERR_INVALID_PARAMETER)
local d = DirAccess.open("user://")
ok(d ~= nil)
eq(d:get_current_dir(), "user://")
eq(d:make_dir("a"), OK)
eq(d:make_dir("a"), ERR_ALREADY_EXISTS)
eq(d:make_dir("x/y"), ERR_CANT_CREATE)
eq(d:make_dir_recursive("user://x/y/z/"), OK)
eq(d:make_dir_recursive("x/y/z"), OK, "recursive on existing")
ok(d:dir_exists("x/y"))
ok(DirAccess.dir_exists_absolute("user://x/y/z"))
eq(DirAccess.make_dir_absolute("res://new"), 2, "res:// is read only")
for _, n in { "a/B.txt", "a/c.txt", "a/.hidden", "a/A2.txt" } do
	local h = FileAccess.open("user://" .. n, FileAccess.WRITE)
	h:store_string(n)
	h:close()
end
d:make_dir("a/sub")
eq(d:change_dir("a"), OK)
eq(d:get_current_dir(), "user://a")
ok(d:file_exists("c.txt"))
ok(d:file_exists("user://a/c.txt"))
no(d:file_exists("sub"))
eq(list(d:get_files()), { "A2.txt", "B.txt", "c.txt" })
eq(list(d:get_directories()), { "sub" })
eq(list(DirAccess.get_files_at("user://a")), { "A2.txt", "B.txt", "c.txt" })
eq(list(DirAccess.get_directories_at("user://")), { "a", "x" })
d:list_dir_begin()
local seen = {}
local name = d:get_next()
while name ~= "" do
	table.insert(seen, name .. (d:current_is_dir() and "/" or ""))
	name = d:get_next()
end
d:list_dir_end()
eq(seen, { "A2.txt", "B.txt", "c.txt", "sub/" })
d.include_hidden = true
d.include_navigational = true
d:list_dir_begin()
seen = {}
name = d:get_next()
while name ~= "" do
	table.insert(seen, name .. (d:current_is_dir() and "/" or ""))
	name = d:get_next()
end
eq(seen, { "./", "../", ".hidden", "A2.txt", "B.txt", "c.txt", "sub/" })
eq(d:copy("c.txt", "user://x/c2.txt"), OK)
eq(FileAccess.get_file_as_string("user://x/c2.txt"), "a/c.txt")
eq(d:rename("c.txt", "c3.txt"), OK)
ok(d:file_exists("c3.txt"))
no(d:file_exists("c.txt"))
eq(d:remove("missing"), FAILED)
eq(DirAccess.remove_absolute("user://x/y"), FAILED, "non-empty directory")
eq(DirAccess.rename_absolute("user://x", "user://w"), OK, "directory rename moves children")
ok(FileAccess.file_exists("user://w/c2.txt"))
ok(DirAccess.dir_exists_absolute("user://w/y/z"))
no(DirAccess.dir_exists_absolute("user://x"))
eq(DirAccess.remove_absolute("user://w/y/z"), OK)
no(DirAccess.dir_exists_absolute("user://w/y/z"))

T.section("storage persistence")
local persisted = table.clone(disk)
ok(persisted["user://a/B.txt"] == "a/B.txt", "files are persisted")
ok(persisted["user://w/y/"] == "", "directories are persisted")
ok(#saves > 0)
Files._reset()
disk = persisted
ok(FileAccess.file_exists("user://a/B.txt"), "reloaded from storageLoad")
ok(DirAccess.dir_exists_absolute("user://a/sub"))
-- parent directories of stored files are implied
fresh({ ["user://deep/dir/f.txt"] = "x" })
ok(DirAccess.dir_exists_absolute("user://deep/dir"))
ok(DirAccess.dir_exists_absolute("user://deep"))

---------------------------------------------------------------------------------------------
T.section("JSON class")
local json = JSON.new()
eq(json:parse('{"a": [1, 2.5, "x"], "b": null}'), OK)
local data = json:get_data()
eq(Dictionary.rawget(data, "a")[1], 2.5)
eq(json:get_error_line(), 0)
eq(json:parse('{\n"a": }'), 43)
eq(json:get_error_line(), 1)
ok(json:get_error_message() ~= "")
eq(json:get_data(), data, "data unchanged after a failed parse")
eq(JSON.stringify(D("b", 1, "a", A(true, nil))), '{"a":[true,null],"b":1}')
eq(JSON.stringify(D("b", 1, "a", 2), "\t"), '{\n\t"a": 2,\n\t"b": 1\n}')
eq(JSON.parse_string("[1]")[0], 1)
eq(JSON.parse_string("[1"), nil)

---------------------------------------------------------------------------------------------
T.section("HTTPRequest")
local tree = C.SceneTree.new()
local root = C.Window.new()
root.name = "root"
tree.root = root
Classes.attach(tree, root)
tree:_set_root(root)
local http = C.HTTPRequest.new()
root:add_child(http)
local got = nil
http:connect("request_completed", function(result, code, headers, body)
	got = { result, code, headers.n, body.n }
end)
eq(http:request("https://example.com/api", A(), 2, '{"x":1}'), OK)
eq(http:request("https://example.com/api", A(), 2, "{}"), 44, "ERR_BUSY while a request is pending")
eq(got, nil, "completion is deferred")
Signal.flushDeferred()
eq(got, { 2, 0, 0, 0 }, "RESULT_CANT_CONNECT")
eq(http:request("https://example.com/again"), OK, "usable again")
Signal.flushDeferred()
local detached = C.HTTPRequest.new()
eq(detached:request("https://example.com"), 3, "ERR_UNCONFIGURED outside the tree")

---------------------------------------------------------------------------------------------
-- Save.gd / Settings.gd, as the transpiled scripts call the API
T.section("Save.gd sequence")
fresh(nil)
local P = "Security through obscurity"
local function ch(i)
	return string.sub(P, i + 1, i + 1)
end
local PASS = ch(1) .. ch(0) .. ch(5) .. ch(18) .. ch(4) .. ch(7) .. ch(9) .. ch(13) .. ch(0) .. ch(4)
local saveDir = "user://saves_v1.0/"
local g4 = saveDir .. "godot4/"
local template = g4 .. "%s.fsave"
-- _ready: make_dir_if_needed, convert (no old saves), archive_invalid_saves
local dir = DirAccess.open("user://")
if dir and not dir:dir_exists(g4) then
	eq(dir:make_dir_recursive(g4), OK)
end
for _, fname in { "File_1", "File_2", "File_3", "File_4" } do
	no(FileAccess.file_exists(g4 .. fname .. ".fsave"))
	no(FileAccess.file_exists(saveDir .. fname .. ".fsave"))
end
-- save_game
local datadic = D("/root/GameData", D("file_version", "1.2.3", "gold", 120), "Player", D("pos", V(10, 20, 0), "hp", 7.5))
local saveFile = FileAccess.open_encrypted_with_pass(string.format(template, "File_1"), FileAccess.WRITE, PASS)
saveFile:store_var(datadic)
saveFile:close()
ok(table.find(saves, "user://saves_v1.0/godot4/File_1.fsave") ~= nil, "storageSave told which file changed")
-- next session: everything comes back through storageLoad
local snapshot = table.clone(disk)
fresh(snapshot)
ok(FileAccess.file_exists(string.format(template, "File_1")))
local rf = FileAccess.open_encrypted_with_pass(string.format(template, "File_1"), FileAccess.READ, PASS)
ok(rf ~= nil)
local filedic = rf:get_var()
rf:close()
ok(R.same(filedic, datadic, true), "save file loads back")
eq(Dictionary.rawget(Dictionary.rawget(filedic, "/root/GameData"), "file_version"), "1.2.3")
-- archive an invalid save: rename inside the save directory
local bad = FileAccess.open_encrypted_with_pass(string.format(template, "File_2"), FileAccess.WRITE, PASS)
bad:store_var(D("junk", 1))
bad:close()
dir = DirAccess.open(g4)
eq(dir:rename(string.format(template, "File_2"), string.format(template, "archived_File_2")), OK)
no(FileAccess.file_exists(string.format(template, "File_2")))
ok(FileAccess.file_exists(string.format(template, "archived_File_2")))
-- delete_file
eq(dir:remove(string.format(template, "archived_File_2")), OK)
no(FileAccess.file_exists(string.format(template, "archived_File_2")))

T.section("Settings.gd sequence")
local sdir = "user://settings_v1.0"
local spath = sdir .. "/settings.json"
if not DirAccess.dir_exists_absolute(sdir) then
	eq(DirAccess.open("user://"):make_dir(sdir), OK)
end
no(FileAccess.file_exists(spath))
local settings = D("fullscreen", true, "fps", 60, "bus_db_master", -4.436975, "performance_mode", "fancy", "brightness", 1.0)
local sf = FileAccess.open(spath, FileAccess.WRITE)
sf:store_line(JSON.stringify(settings, "\t"))
sf:close()
fresh(table.clone(disk))
ok(FileAccess.file_exists(spath))
sf = FileAccess.open(spath, FileAccess.READ)
local conv = JSON.new()
eq(conv:parse(sf:get_as_text()), OK)
local loaded = conv:get_data()
sf:close()
eq(Dictionary.rawget(loaded, "fps"), 60)
eq(Dictionary.rawget(loaded, "bus_db_master"), -4.436975)
eq(Dictionary.rawget(loaded, "performance_mode"), "fancy")
eq(Dictionary.rawget(loaded, "fullscreen"), true)

-- Godot prints the same two errors: get_var at the end of a file, JSON.parse_string("[1")
eq(#warnings, 2, table.concat(warnings, " | "))
T.finish("files_test")
