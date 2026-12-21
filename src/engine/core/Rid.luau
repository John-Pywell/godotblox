--!nonstrict
-- RIDs: what Godot's servers name their objects by. Here a server's handle is a table of this
-- kind with what it needs on it, or an object of its own (a shape is the resource itself).

local Rid = {}
Rid.__index = Rid
local nextId = 1

function Rid.is_valid(self): boolean
	return self._id ~= 0
end

function Rid.get_id(self): number
	return self._id
end

function Rid.__tostring(self): string
	return "RID(" .. self._id .. ")"
end

-- A new one. `alive` turns false when it is freed.
function Rid.new(kind: string)
	local id = nextId
	nextId += 1
	return setmetatable({ kind = kind, alive = true, _id = id }, Rid)
end

function Rid.is(value): boolean
	return type(value) == "table" and getmetatable(value) == Rid
end

-- RID(): names nothing.
Rid.EMPTY = setmetatable({ kind = "", alive = false, _id = 0 }, Rid)

return Rid
