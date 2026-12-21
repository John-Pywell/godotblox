--!nonstrict
-- Profile: packing the user:// file system for storage, and versioned saves.
local Profile = require("../../src/roblox/Profile")

local every = {}
for i = 0, 255 do
	every[i + 1] = string.char(i)
end
local files = {
	["user://saves/slot 1.save"] = table.concat(every),
	["user://saves/slot-2.save"] = "",
	["user://settings.dat"] = "\0\1\255",
}
local packed = assert(Profile.pack(files))
for name, stored in packed do
	assert(files[name] ~= nil and not string.find(stored, "[^%w+/=]"), "stored as base64")
end
local back = Profile.unpack(packed)
for name, content in files do
	assert(back[name] == content, name)
end
for name in back do
	assert(files[name] ~= nil, name)
end

-- Only user:// paths without "..", with a bounded name, size and count, are stored.
assert(not Profile.pack(nil))
assert(not Profile.pack({ ["user://../other"] = "x" }))
assert(not Profile.pack({ ["res://file"] = "x" }))
assert(not Profile.pack({ ["user://a?b"] = "x" }))
assert(not Profile.pack({ ["user://" .. string.rep("n", 256)] = "x" }))
assert(not Profile.pack({ ["user://file"] = 5 }))
assert(not Profile.pack({ ["user://file"] = string.rep("x", 2800001) }))
assert(Profile.pack({ ["user://file"] = string.rep("x", 2000000) }))
local many = {}
for i = 1, 257 do
	many["user://f" .. i] = "x"
end
assert(not Profile.pack(many))
many["user://f257"] = nil
assert(Profile.pack(many))

-- A save applies only to the version its session read, and keeps the record's other fields.
local first = assert(Profile.save(nil, 0, packed))
assert(first.version == 1 and first.files == packed)
assert(Profile.save(first, 0, {}) == nil, "a stale session must not overwrite a newer save")
first.extra = "kept"
local second = assert(Profile.save(first, 1, {}))
assert(second.version == 2 and next(second.files) == nil and second.extra == "kept")
assert(first.version == 1 and first.files == packed, "the stored record is not changed in place")
assert(Profile.save(nil, 1, packed) == nil)

print("PASS profile: binary round trip, path and size limits, versioned saves")
