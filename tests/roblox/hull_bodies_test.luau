--!nonstrict
-- The bodies of src/roblox/Physics.luau while Roblox is still making their hulls: each piece is a box till its
-- own hull is there, and only that piece is changed then. (Lune knows the instances and moves nothing.)
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local T = require("../core/testkit")
local Types = require("../../src/engine/core/Types")
local Instance, CFrame, Vector3 = roblox.Instance, roblox.CFrame, roblox.Vector3
local V, Transform3D = vector.create, Types.Transform3D

local function plainVector(v)
	return if type(v) == "vector" then Vector3.new(v.x, v.y, v.z) else v
end
-- (an instance of Lune's that takes the engine's vectors, and remembers the parts it stands for)
local made, real = 0, setmetatable({}, { __mode = "k" })
local function wrap(object)
	local proxy = {}
	real[proxy] = object
	local fields = {}
	return setmetatable(proxy, {
		__index = function(_, key)
			if key == "ClassName" then
				return object.ClassName
			elseif key == "Destroy" then
				return function()
					fields.Destroyed = true
				end
			end
			return fields[key]
		end,
		__newindex = function(_, key, value)
			fields[key] = value
		end,
	})
end
local hulls = {} -- key -> { ready functions }
local shaped = {}
local environment
environment = {
	game = { GetService = function(_, name: string)
		return if name == "RunService" then {
			IsServer = function()
				return false
			end,
			PostSimulation = { Connect = function() end },
		} else {}
	end },
	workspace = wrap(Instance.new("Folder")),
	Instance = { new = function(class: string)
		made += 1
		return wrap(Instance.new(class))
	end },
	CFrame = setmetatable({ new = function(p, ...)
		return CFrame.new(plainVector(p), ...)
	end, fromMatrix = function(p, x, y, z)
		return CFrame.fromMatrix(plainVector(p), plainVector(x), plainVector(y), plainVector(z))
	end }, { __index = CFrame }),
	Vector3 = Vector3, Enum = roblox.Enum, PhysicalProperties = roblox.PhysicalProperties,
	require = function(path: string)
		if path == "./CollisionGroups" then
			return { finder = function()
				return function()
					return "group", true
				end
			end }
		elseif path == "./Hulls" then
			return { get = function(key, _points, ready)
				if shaped[key] then
					made += 1
					return wrap(Instance.new("MeshPart"))
				end
				hulls[key] = hulls[key] or {}
				table.insert(hulls[key], ready)
				return nil
			end }
		elseif path == "./PhysicsJoints" then
			return {}
		end
		return (require)("../../src/" .. string.gsub(path, "^%.%./", ""))
	end,
}
local Physics = luau.load(fs.readFile("src/roblox/Physics.luau"), { debugName = "Physics", environment = environment })()
local driver = Physics.driver(wrap(Instance.new("Folder")), { scale = 4 })

local PIECES = 24
local function solid()
	local pieces = {}
	for i = 1, PIECES do
		pieces[i] = { kind = "hull", key = "hull " .. i, t = Transform3D.IDENTITY, lo = V(0, 0, 0), hi = V(1, 1, 1),
			points = { V(0, 0, 0), V(1, 0, 0), V(0, 1, 0), V(0, 0, 1) } }
	end
	return driver.solid({ t = Transform3D.IDENTITY, pieces = pieces, friction = 0.5, bounce = 0, layer = 1, object = {},
		linear = V(0, 0, 0), angular = V(0, 0, 0) })
end

T.section("hulls that come one after the other")
local a, b = solid(), solid()
driver.ignore(a, b, true)
T.eq(#a.parts, PIECES)
T.eq(a.parts[1][1].ClassName, "Part", "a box stands in")
local called, before = 0, made
for i = 1, PIECES do
	local key = "hull " .. i
	local first = a.parts[i][1]
	shaped[key] = true
	local ready = hulls[key]
	hulls[key] = {}
	T.eq(#ready, 2, "each body waits once for each hull")
	for _, fn in ready do
		called += 1
		fn()
	end
	T.eq(a.parts[i][1].ClassName, "MeshPart", "the piece has its shape")
	T.eq(first.Destroyed, true)
	T.eq(if i < PIECES then a.parts[i + 1][1].ClassName else "Part", "Part", "the others are as they were")
end
T.eq(called, 2 * PIECES)
for key, left in hulls do
	T.eq(#left, 0, key .. " is asked for no more")
end
local pairsApart = a.ignored[b]
T.eq(#pairsApart, PIECES * PIECES, "the two still leave each other out")
T.eq(pairsApart, b.ignored[a])
for _, one in pairsApart do
	if one.Part0.Destroyed or one.Part1.Destroyed then
		T.ok(false, "a pair with a part that is gone")
		break
	end
end
-- (a part for each shape that came, and its pairs)
T.ok(made - before <= 2 * PIECES + 2 * PIECES * PIECES, `{made - before} instances made`)
driver.free(a)
T.eq(#a.parts, 0)
local late = solid()
shaped = {}
T.eq(#late.parts, PIECES)
T.finish("hull_bodies_test")
