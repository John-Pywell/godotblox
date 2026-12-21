--!nonstrict
-- StreamPeerBuffer (src/engine/scene/StreamPeer.luau) against Godot 4.5: runs of calls
-- (tests/bytes/ref/streams_ref.json, recorded by tests/make_refs.py bytes), and put_var against
-- get_var. Run: lune run tests/bytes/streams_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Array = require("../../src/engine/core/Array")
local ByteArray = require("../../src/engine/core/ByteArray")
local Signal = require("../../src/engine/core/Signal")
local Class = require("../../src/engine/core/Class")
local StreamPeerBuffer = Class.byName.StreamPeerBuffer

local ref = serde.decode("json", fs.readFile("tests/bytes/ref/streams_ref.json"))
local errors = 0
Signal.reportError = function()
	errors += 1
end


local function given(value)
	if type(value) == "table" and value.bytes then
		return ByteArray.from(Array.from(value.bytes))
	end
	return value
end

local function plain(value)
	if type(value) == "table" then
		value = ByteArray.plain(value)
	end
	if type(value) == "table" and getmetatable(value) == Array then
		local out = {}
		for i = 0, value.n - 1 do
			out[i + 1] = plain(value[i])
		end
		return out
	end
	return value
end

-- What Godot gave, in the shape that plain() gives.
local function wanted(value)
	if type(value) == "table" then
		if value.bytes then
			return value.bytes
		end
		local out = {}
		for i, item in value do
			out[i] = wanted(item)
		end
		return out
	end
	return value
end

local function text(value): string
	return serde.encode("json", value)
end

for k, run in ref.runs do
	T.section("run " .. k)
	local stream = StreamPeerBuffer.new()
	for i, step in run do
		local call = step.call
		local label = `{i} {text(call)}`
		local arguments = {}
		for a = 2, #call do
			arguments[a - 1] = given(call[a])
		end
		local left = stream:get_available_bytes()
		local got = plain(stream[call[1]](stream, table.unpack(arguments)))
		local want = wanted(step.gave)
		if call[1] == "get_data" and want[1] ~= 0 then
			T.eq(got[1], want[1], label .. " error")
			T.eq(#got[2], #want[2], label .. " count")
			T.eq(text(table.move(got[2], 1, left, 1, {})), text(table.move(want[2], 1, left, 1, {})), label .. " bytes")
		elseif want ~= nil then
			T.eq(text(got), text(want), label)
		end
		if step.position then
			T.eq(stream:get_position(), step.position, label .. " position")
		end
		if step.bytes then
			T.eq(text(plain(stream:get_data_array())), text(step.bytes), label .. " stream")
		end
	end
end

T.section("a copy")
local stream = StreamPeerBuffer.new()
stream:set_data_array(Array.from({ 1, 2, 3 }))
stream:seek(2)
local copy = stream:duplicate()
copy:put_u8(50)
stream:get_data_array():append(4)
T.eq(text(plain(stream:get_data_array())), text(ref.duplicate.original), "the original")
T.eq(text(plain(copy:get_data_array())), text(ref.duplicate.copy), "the copy")
T.eq(copy:get_position(), ref.duplicate.position, "its position")

T.section("values")
stream:clear()
stream:put_var("text")
stream:put_var(Array.from({ 1.5, vector.create(1, 2, 3) }))
stream:put_32(3)
stream:seek(0)
T.eq(stream:get_var(), "text", "text")
T.eq(stream:get_var(), Array.from({ 1.5, vector.create(1, 2, 3) }), "an array")
errors = 0
T.eq(stream:get_var(), nil, "a length without the bytes")
T.eq(errors, 1, "is an error")

T.finish("streams_test")
