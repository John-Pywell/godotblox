--!nonstrict
--!native
-- StreamPeer and StreamPeerBuffer (core/io/stream_peer.cpp, Godot 4.5): numbers, text and
-- values written into and read from a run of bytes in memory.
--
-- The bytes are kept in a Luau buffer that grows by doubling, so that writing a byte at a time
-- costs the same however long the stream is; `data_array` is a copy of them, as it is in Godot
-- for whoever changes it. put_var and get_var use the runtime's own format (core/Marshal.luau).
--
-- What is read past the end is 0. (Godot gives whatever was in that memory for all but a
-- single byte.)

local Class = require("../core/Class")
local Array = require("../core/Array")
local Bytes = require("../core/Bytes")
local Marshal = require("../core/Marshal")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")

local readu8, writeu8 = buffer.readu8, buffer.writeu8

local OK, ERR_INVALID_PARAMETER = 0, 31
local FIRST_CAPACITY = 64
-- A character that ASCII lacks, in UTF-8, and what String.ascii() makes of it.
local NOT_ASCII, WITHOUT = "[\194-\244][\128-\191]*", " "

local StreamPeer = Class.native("StreamPeer", ObjectModule.RefCounted)
Class.prop(StreamPeer, "big_endian", false)

function StreamPeer.is_big_endian_enabled(self): boolean
	return self.big_endian
end

local StreamPeerBuffer = Class.native("StreamPeerBuffer", StreamPeer)

function StreamPeerBuffer.__init(self)
	self._bytes = buffer.create(FIRST_CAPACITY)
	self._size = 0
	self._at = 0
end

local function fail(message: string)
	Signal.reportError(message, "")
end

---------------------------------------------------------------------------------------------
-- the bytes
---------------------------------------------------------------------------------------------
-- Makes room for `size` bytes, keeping the ones there.
local function reserve(self, size: number)
	local capacity = buffer.len(self._bytes)
	if size > capacity then
		local larger = buffer.create(math.max(size, capacity * 2))
		buffer.copy(larger, 0, self._bytes, 0, self._size)
		self._bytes = larger
	end
end

-- Where to write the next `count` bytes; the stream is that much further on.
local function advance(self, count: number): number
	local at = self._at
	local stop = at + count
	if stop > self._size then
		reserve(self, stop)
		self._size = stop
	end
	self._at = stop
	return at
end

local function putString(self, text: string)
	buffer.writestring(self._bytes, advance(self, #text), text)
end

local function takeString(self, count: number): string
	local at = self._at
	count = math.clamp(self._size - at, 0, count)
	self._at = at + count
	return buffer.readstring(self._bytes, at, count)
end

local function arrayOf(b: buffer, from: number, count: number)
	local out = table.create(count)
	for i = 0, count - 1 do
		out[i] = readu8(b, from + i)
	end
	out.n = count
	return setmetatable(out, Array)
end

function StreamPeerBuffer.get_size(self): number
	return self._size
end

function StreamPeerBuffer.get_position(self): number
	return self._at
end

function StreamPeerBuffer.get_available_bytes(self): number
	return self._size - self._at
end

function StreamPeerBuffer.seek(self, position: number)
	if position < 0 or position > self._size then
		fail(string.format("StreamPeerBuffer.seek: %d is not in a stream of %d bytes", position, self._size))
		return
	end
	self._at = position
end

-- The place in the stream stays, even when it is then past the end.
function StreamPeerBuffer.resize(self, size: number)
	reserve(self, size)
	if size < self._size then
		buffer.fill(self._bytes, size, 0, self._size - size)
	end
	self._size = size
end

function StreamPeerBuffer.clear(self)
	self:resize(0)
	self._at = 0
end

function StreamPeerBuffer.duplicate(self)
	local copy = StreamPeerBuffer.new()
	reserve(copy, self._size)
	buffer.copy(copy._bytes, 0, self._bytes, 0, self._size)
	copy._size = self._size
	return copy
end

Class.vprop(StreamPeerBuffer, "data_array", function(self)
	return arrayOf(self._bytes, 0, self._size)
end, function(self, bytes)
	self:clear()
	self:put_data(bytes)
	self._at = 0
end)

function StreamPeerBuffer.put_data(self, bytes): number
	local at, b = advance(self, bytes.n), self._bytes
	for i = 0, bytes.n - 1 do
		writeu8(b, at + i, bytes[i])
	end
	return OK
end

-- What was sent of the bytes, after the error: all of them.
function StreamPeerBuffer.put_partial_data(self, bytes)
	return Array.from({ self:put_data(bytes), bytes.n })
end

-- [error, bytes]: as many bytes as were asked for, or the error that there are fewer.
function StreamPeerBuffer.get_data(self, count: number)
	local at = self._at
	local have = math.clamp(self._size - at, 0, count)
	self._at = at + have
	local bytes = arrayOf(self._bytes, at, have)
	for i = have, count - 1 do
		rawset(bytes, i, 0)
	end
	bytes.n = count
	return Array.from({ if have == count then OK else ERR_INVALID_PARAMETER, bytes })
end

-- [error, bytes]: up to as many bytes as were asked for.
function StreamPeerBuffer.get_partial_data(self, count: number)
	local at = self._at
	local have = math.clamp(self._size - at, 0, count)
	self._at = at + have
	return Array.from({ OK, arrayOf(self._bytes, at, have) })
end

---------------------------------------------------------------------------------------------
-- numbers
---------------------------------------------------------------------------------------------
-- The other order of a buffer's first `size` bytes.
local function swap(scratch: buffer, size: number)
	for i = 0, size // 2 - 1 do
		local j = size - 1 - i
		local a, b = readu8(scratch, i), readu8(scratch, j)
		writeu8(scratch, i, b)
		writeu8(scratch, j, a)
	end
end

-- The names of the numbers' functions, and what Bytes calls the same kinds.
local KINDS = {
	["8"] = "s8", u8 = "u8", ["16"] = "s16", u16 = "u16", ["32"] = "s32", u32 = "u32", ["64"] = "s64", u64 = "u64",
	half = "half", float = "float", double = "double",
}

for name, kind in KINDS do
	local size, write, read, scratch = Bytes.codec(kind)
	StreamPeerBuffer["put_" .. name] = function(self, value: number)
		write(value)
		if self.big_endian then
			swap(scratch, size)
		end
		local at = advance(self, size)
		buffer.copy(self._bytes, at, scratch, 0, size)
	end
	StreamPeerBuffer["get_" .. name] = function(self): number
		local at = self._at
		local have = math.clamp(self._size - at, 0, size)
		if have < size then
			buffer.fill(scratch, 0, 0)
		end
		buffer.copy(scratch, 0, self._bytes, at, have)
		self._at = at + have
		if self.big_endian then
			swap(scratch, size)
		end
		return read()
	end
end

---------------------------------------------------------------------------------------------
-- text and values: their length as a 32-bit number, then their bytes
---------------------------------------------------------------------------------------------
function StreamPeerBuffer.put_utf8_string(self, text: string)
	self:put_u32(#text)
	putString(self, text)
end

function StreamPeerBuffer.put_string(self, text: string)
	self:put_utf8_string((string.gsub(text, NOT_ASCII, WITHOUT)))
end

-- The next `count` bytes, or as many as the number before them says; nil when there are fewer.
local function counted(self, count: number?, what: string): string?
	if count == nil or count < 0 then
		count = self:get_32()
	end
	local text = if count >= 0 then takeString(self, count) else nil
	if text == nil or #text < count then
		fail(string.format("StreamPeerBuffer.%s: no %d bytes are left", what, count))
		return nil
	end
	return text
end

function StreamPeerBuffer.get_utf8_string(self, count: number?): string
	return counted(self, count, "get_utf8_string") or ""
end

-- One character a byte (Latin-1), up to the first 0.
function StreamPeerBuffer.get_string(self, count: number?): string
	local text = counted(self, count, "get_string") or ""
	text = string.match(text, "^[^%z]*")
	return (string.gsub(text, "[\128-\255]", function(char)
		return utf8.char(string.byte(char))
	end))
end

function StreamPeerBuffer.put_var(self, value, _fullObjects: boolean?)
	self:put_utf8_string(Marshal.encode(value))
end

function StreamPeerBuffer.get_var(self, _allowObjects: boolean?)
	local text = counted(self, nil, "get_var")
	if text == nil then
		return nil
	end
	local ok, value = Marshal.decode(text)
	if not ok then
		fail("StreamPeerBuffer.get_var: the bytes are no value")
		return nil
	end
	return value
end

return { StreamPeer = StreamPeer, StreamPeerBuffer = StreamPeerBuffer }
