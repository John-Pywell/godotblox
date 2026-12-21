--!nonstrict
-- A profile is the player's whole user:// file system: saves, settings, virtual directories.
-- File contents can contain arbitrary bytes. Store them in base64 for DataStore.
local B64 = require("../engine/core/Base64")
local Profile = {}
function Profile.pack(files)
	if type(files)~="table" then return nil end
	local size, count = 0,0
	local stored = {}
	for name,content in files do
		if type(name)~="string" or type(content)~="string" or #name>256 or
			not string.match(name,"^user://[%w_%-./ ]+$") or string.find(name,"..",1,true) then return nil end
		count+=1
		size+=#content+#name
		if size>2800000 or count>256 then return nil end
		stored[name]=B64.encodeString(content)
	end
	return stored
end
function Profile.unpack(files)
	local out={}
	for name,data in files do out[name]=B64.decodeString(data) end
	return out
end
-- The record to store for a save made by a session that read version `version`: nil when
-- the stored record is newer (another session saved since), which leaves it untouched. For
-- use inside DataStore:UpdateAsync. Other fields of the record are kept.
function Profile.save(old,version,files)
	if (old and old.version or 0)~=version then return nil end
	local record=table.clone(old or {})
	record.version,record.files=version+1,files
	return record
end
return Profile
