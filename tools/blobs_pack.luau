--!nonstrict
-- Compresses files for tools/blobs.py: blobs_pack.luau <jobs.json>, a list of {source, target}.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

local LEVEL = 12 -- of zstd: much smaller than the default's, still seconds for a whole game

-- A frame's header is four bytes that name the format, one of flags, and one for the window;
-- then, if the flags say so, the length of the content. Roblox reads only frames that have it,
-- and Lune writes none.
local FLAGS_AT = 5
local LENGTH_IN_4_BYTES = 0x80
local LENGTH_AT = 7

local function sized(frame: string, length: number): string
	local flags = string.byte(frame, FLAGS_AT)
	assert(bit32.band(flags, 0xE3) == 0, "blobs_pack: a frame of another kind")
	return string.sub(frame, 1, FLAGS_AT - 1) .. string.char(flags + LENGTH_IN_4_BYTES) .. string.sub(frame, FLAGS_AT + 1, LENGTH_AT - 1)
		.. string.pack("<I4", length) .. string.sub(frame, LENGTH_AT)
end

local args = process.args
for _, job in serde.decode("json", fs.readFile(args[#args])) do
	local content = fs.readFile(job[1])
	fs.writeFile(job[2], sized(serde.compress("zstd", content, LEVEL), #content))
end
