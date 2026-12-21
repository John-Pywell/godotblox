--!nonstrict
-- Compresses files for tools/blobs.py: blobs_pack.luau <jobs.json>, a list of {source, target}.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

local LEVEL = 12 -- of zstd: much smaller than the default's, still seconds for a whole game

local args = process.args
for _, job in serde.decode("json", fs.readFile(args[#args])) do
	fs.writeFile(job[2], serde.compress("zstd", fs.readFile(job[1]), LEVEL))
end
