--!nonstrict
-- Crypto (random bytes) and HashingContext (MD5, SHA-1 and SHA-256 of bytes given in pieces).
local Class = require("../core/Class")
local Array = require("../core/Array")
local Marshal = require("../core/Marshal")
local Random = require("../core/Random")
local Str = require("../core/Str")
local ObjectModule = require("./Object")

local RefCounted = ObjectModule.RefCounted

-- Godot's Error.OK and ERR_UNAVAILABLE.
local OK = 0
local ERR_UNAVAILABLE = 2
local BYTE_VALUES = 256

---------------------------------------------------------------------------------------------
-- Crypto
---------------------------------------------------------------------------------------------
local Crypto = Class.native("Crypto", RefCounted)

-- A generator of its own, seeded from the clock: the bytes are unpredictable to a player but
-- are not from a cryptographic source, which the platforms do not offer to scripts.
local source

-- generate_random_bytes(size) -> PackedByteArray
function Crypto.generate_random_bytes(_self, size: number)
	if source == nil then
		source = Random.new()
		Random.randomize(source)
	end
	local out = table.create(size)
	for i = 0, size - 1 do
		out[i] = Random.rand(source) % BYTE_VALUES
	end
	out.n = math.max(size, 0)
	return Array.wrap(out)
end

---------------------------------------------------------------------------------------------
-- HashingContext
---------------------------------------------------------------------------------------------
local HashingContext = Class.native("HashingContext", RefCounted)
HashingContext.HASH_MD5 = 0
HashingContext.HASH_SHA1 = 1
HashingContext.HASH_SHA256 = 2

local HASHES = {
	[HashingContext.HASH_MD5] = Str.md5_buffer,
	[HashingContext.HASH_SHA1] = Str.sha1_buffer,
	[HashingContext.HASH_SHA256] = Str.sha256_buffer,
}

function HashingContext.start(self, kind: number): number
	if HASHES[kind] == nil then
		return ERR_UNAVAILABLE
	end
	self._kind = kind
	self._chunks = {}
	return OK
end

-- update(chunk: PackedByteArray)
function HashingContext.update(self, chunk): number
	local chunks = self._chunks
	if chunks == nil then
		return ERR_UNAVAILABLE
	end
	table.insert(chunks, Marshal.bytesToString(chunk))
	return OK
end

-- finish() -> PackedByteArray: the hash of everything given since start().
function HashingContext.finish(self)
	local chunks = self._chunks
	if chunks == nil then
		return Array.new()
	end
	self._chunks = nil
	return HASHES[self._kind](table.concat(chunks))
end

return { Crypto = Crypto, HashingContext = HashingContext }
