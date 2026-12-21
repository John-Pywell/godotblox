--!nonstrict
-- Base64 <-> buffer.

local Base64 = {}

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local decodeTable = table.create(256, 0)
for i = 1, 64 do
	decodeTable[string.byte(ALPHABET, i) + 1] = i - 1
end
-- url-safe variants
decodeTable[string.byte("-") + 1] = 62
decodeTable[string.byte("_") + 1] = 63

local encodeTable = table.create(64)
for i = 1, 64 do
	encodeTable[i] = string.byte(ALPHABET, i)
end

local sbyte = string.byte
local writeu8, readu8 = buffer.writeu8, buffer.readu8
local lshift, rshift, band, bor = bit32.lshift, bit32.rshift, bit32.band, bit32.bor

-- Decode a base64 string (padding optional, no whitespace) into a new buffer.
function Base64.decode(s: string): buffer
	local len = #s
	while len > 0 and sbyte(s, len) == 61 do
		len -= 1
	end
	local full = len // 4
	local rem = len % 4
	local outLen = full * 3 + (rem == 2 and 1 or rem == 3 and 2 or 0)
	local out = buffer.create(outLen)
	local dt = decodeTable
	local o = 0
	local i = 1
	for _ = 1, full do
		local a, b, c, d = sbyte(s, i, i + 3)
		local v = dt[a + 1] * 262144 + dt[b + 1] * 4096 + dt[c + 1] * 64 + dt[d + 1]
		writeu8(out, o, rshift(v, 16))
		writeu8(out, o + 1, band(rshift(v, 8), 255))
		writeu8(out, o + 2, band(v, 255))
		o += 3
		i += 4
	end
	if rem == 2 then
		local a, b = sbyte(s, i, i + 1)
		local v = dt[a + 1] * 64 + dt[b + 1]
		writeu8(out, o, rshift(v, 4))
	elseif rem == 3 then
		local a, b, c = sbyte(s, i, i + 2)
		local v = dt[a + 1] * 4096 + dt[b + 1] * 64 + dt[c + 1]
		writeu8(out, o, rshift(v, 10))
		writeu8(out, o + 1, band(rshift(v, 2), 255))
	end
	return out
end

-- Encode `len` bytes of a buffer (default: all) as base64 with padding.
function Base64.encode(buf: buffer, len: number?): string
	local n = len or buffer.len(buf)
	local outLen = ((n + 2) // 3) * 4
	local out = buffer.create(outLen)
	local et = encodeTable
	local o = 0
	local i = 0
	while i + 2 < n do
		local v = lshift(readu8(buf, i), 16) + lshift(readu8(buf, i + 1), 8) + readu8(buf, i + 2)
		writeu8(out, o, et[rshift(v, 18) + 1])
		writeu8(out, o + 1, et[band(rshift(v, 12), 63) + 1])
		writeu8(out, o + 2, et[band(rshift(v, 6), 63) + 1])
		writeu8(out, o + 3, et[band(v, 63) + 1])
		o += 4
		i += 3
	end
	local rem = n - i
	if rem == 1 then
		local v = lshift(readu8(buf, i), 16)
		writeu8(out, o, et[rshift(v, 18) + 1])
		writeu8(out, o + 1, et[band(rshift(v, 12), 63) + 1])
		writeu8(out, o + 2, 61)
		writeu8(out, o + 3, 61)
	elseif rem == 2 then
		local v = bor(lshift(readu8(buf, i), 16), lshift(readu8(buf, i + 1), 8))
		writeu8(out, o, et[rshift(v, 18) + 1])
		writeu8(out, o + 1, et[band(rshift(v, 12), 63) + 1])
		writeu8(out, o + 2, et[band(rshift(v, 6), 63) + 1])
		writeu8(out, o + 3, 61)
	end
	return buffer.tostring(out)
end

function Base64.encodeString(s: string): string
	return Base64.encode(buffer.fromstring(s))
end

function Base64.decodeString(s: string): string
	return buffer.tostring(Base64.decode(s))
end

return Base64
