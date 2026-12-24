--!nonstrict
-- Roblox's physics, acted: instances that are plain tables, and a workspace whose assemblies are
-- simulated by the toolkit's headless solver from what the parts say, their sizes, frames,
-- welds, densities and groups, in studs. With it src/roblox/Physics.luau runs as it is, and a
-- wrong scale, turn or corner of a part shows in how things move.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local task = require("@lune/task")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local Class = require("../../src/engine/core/Class")
local Backend = require("../../src/engine/physics3d/Backend")
local Bodies = require("../../src/engine/physics3d/Bodies")
local Dynamics = require("../../src/engine/physics3d/Dynamics")
local Joints = require("../../src/engine/physics3d/Joints")
local Space = require("../../src/engine/physics3d/Space")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local V = vector.create

-- pushed: the parts whose frame or velocity has been set; changed: anything else has been.
local Acted = { pushed = {}, changed = false }

---------------------------------------------------------------------------------------------
-- CFrame, on Transform3D
---------------------------------------------------------------------------------------------
local CFrame = {}
local methods = {}
local getters = {
	Position = function(t) return t.origin end,
	XVector = function(t) return t.basis.x end,
	YVector = function(t) return t.basis.y end,
	ZVector = function(t) return t.basis.z end,
}
local meta = {}
local function frame(t)
	return setmetatable({ t = t }, meta)
end
getters.Rotation = function(t) return frame(Transform3D.raw(t.basis, vector.zero)) end
meta.__index = function(self, key)
	return methods[key] or getters[key](rawget(self, "t"))
end
meta.__mul = function(a, b) return frame(Transform3D.mul(a.t, b.t)) end
meta.__eq = function(a, b) return a.t == b.t end
function methods.Inverse(self) return frame(Transform3D.affine_inverse(self.t)) end
CFrame.identity = frame(Transform3D.IDENTITY)
function CFrame.new(p) return frame(Transform3D.raw(Basis.IDENTITY, p)) end
function CFrame.fromMatrix(p, x, y, z)
	z = z or vector.cross(x, y)
	assert(math.abs(vector.dot(vector.cross(x, y), z) - 1) < 1e-3, "a CFrame that is mirrored or not square")
	return frame(Transform3D.raw(Basis.raw(x, y, z), p))
end

---------------------------------------------------------------------------------------------
-- instances
---------------------------------------------------------------------------------------------
local parts = { Part = true, WedgePart = true, MeshPart = true }
local instance = {}
-- Instances are gone over in the order in which they were made, so that every run is the same.
local serial = 0
local function nextSerial(): number
	serial += 1
	return serial
end
local function inOrder(set)
	local list = {}
	for one in set do
		table.insert(list, one)
	end
	table.sort(list, function(a, b)
		return rawget(a, "serial") < rawget(b, "serial")
	end)
	return list
end
instance.__index = function(self, key)
	if key == "Position" then
		return rawget(self, "values").CFrame.Position
	end
	return rawget(self, "values")[key] or instance[key]
end
instance.__newindex = function(self, key, value)
	local values = rawget(self, "values")
	if key == "Parent" then
		local before = values.Parent
		if before then
			rawget(before, "children")[self] = nil
		end
		if value then
			rawget(value, "children")[self] = true
		end
	elseif key == "Size" then
		assert(math.min(value.x, value.y, value.z) >= 0.049, `a side of {value}`)
	end
	values[key] = value
	if key == "CFrame" or key == "AssemblyLinearVelocity" or key == "AssemblyAngularVelocity" then
		Acted.pushed[self] = true
	else
		Acted.changed = true
	end
end
function instance.Destroy(self)
	self.Parent = nil
	rawget(self, "values").Destroyed = true
	for child in table.clone(rawget(self, "children")) do
		child:Destroy()
	end
end
function instance.SetNetworkOwner() end
function instance.FindFirstChild(self, name)
	for _, child in inOrder(rawget(self, "children")) do
		if child.Name == name then
			return child
		end
	end
	return nil
end
function instance.Clone(self)
	local copy = Acted.Instance.new(self.ClassName)
	for key, value in rawget(self, "values") do
		if key ~= "Parent" and key ~= "Touched" then
			copy[key] = value
		end
	end
	return copy
end

Acted.Instance = {
	new = function(class: string)
		local self = setmetatable({ values = { ClassName = class }, children = {}, serial = nextSerial() }, instance)
		if parts[class] then
			self.CFrame, self.Size, self.Anchored, self.CanCollide = CFrame.identity, V(4, 1, 2), false, true
			self.AssemblyLinearVelocity, self.AssemblyAngularVelocity = vector.zero, vector.zero
			self.CollisionGroup = "Default"
			local listeners = {}
			self.Touched = {
				Connect = function(_, fn) table.insert(listeners, fn) end,
				fire = function(other)
					for _, fn in listeners do fn(other) end
				end,
			}
		end
		return self
	end,
}

---------------------------------------------------------------------------------------------
-- the workspace
---------------------------------------------------------------------------------------------
local groups, collides = {}, {}
local workspace = Acted.Instance.new("Workspace")
workspace.Gravity = 196.2
function instance.IsCollisionGroupRegistered(_, name) return groups[name] ~= nil end
function instance.GetMaxCollisionGroups() return 32 end
function instance.GetRegisteredCollisionGroups()
	local out = { { name = "Default" } }
	for name in groups do table.insert(out, { name = name }) end
	return out
end
function instance.RegisterCollisionGroup(_, name) groups[name] = true end
function instance.CollisionGroupSetCollidable(_, a, b, on)
	collides[a .. "\0" .. b], collides[b .. "\0" .. a] = on, on
end
Acted.workspace, Acted.groups = workspace, groups

local AssetService = {
	CreateEditableMesh = function()
		local mesh = { points = {}, faces = 0 }
		function mesh:AddVertex(p) table.insert(self.points, p) return #self.points end
		function mesh:AddTriangle() self.faces += 1 end
		function mesh:Destroy() end
		return mesh
	end,
	CreateDataModelContentAsync = function(_, content)
		task.wait()
		return "Success", content
	end,
	CreateMeshPartAsync = function(_, content, options)
		task.wait()
		assert(options.CollisionFidelity == "Hull")
		local part = Acted.Instance.new("MeshPart")
		local lo, hi = content.points[1], content.points[1]
		for _, p in content.points do lo, hi = vector.min(lo, p), vector.max(hi, p) end
		part.points = table.clone(content.points) -- (Roblox doesn't move a mesh to the middle of its part)
		part.Size = hi - lo
		return part
	end,
}

local function enum(name)
	return setmetatable({}, { __index = function(_, key) return key end, __tostring = function() return name end })
end

local env
local modules = {}
local engineModule = require

local function load(path: string)
	if modules[path] == nil then
		modules[path] = luau.load(fs.readFile("src/roblox/" .. path .. ".luau"), { debugName = path, environment = env })()
	end
	return modules[path]
end
local simulated = {} -- who hears of each run of the engine
env = setmetatable({
	Instance = Acted.Instance, CFrame = CFrame, workspace = workspace,
	Vector3 = { new = V, zero = vector.zero, one = vector.one, xAxis = V(1, 0, 0), yAxis = V(0, 1, 0), zAxis = V(0, 0, 1) },
	Content = { fromObject = function(o) return o end },
	PhysicalProperties = { new = function(density, friction, bounce, fw, bw)
		return { density = density, friction = friction, bounce = bounce, fw = fw, bw = bw }
	end },
	Enum = setmetatable({}, { __index = function(_, key) return enum(key) end }),
	task = task,
	game = { GetService = function(_, name)
		return if name == "RunService" then {
			IsServer = function() return Acted.server end,
			PostSimulation = { Connect = function(_, heard) table.insert(simulated, heard) end },
		} else AssetService
	end },
	require = function(path: string)
		local own = string.match(path, "^%./(%w+)$")
		if own then
			return load(own)
		elseif string.sub(path, 1, 10) == "../engine/" then
			return engineModule("../../src/" .. string.sub(path, 4))
		end
		error("no module " .. path)
	end,
}, { __index = getfenv() })
Acted.server = true
Acted.load = load

---------------------------------------------------------------------------------------------
-- the engine: a space of the headless solver, built anew when the parts have changed
---------------------------------------------------------------------------------------------
local WEDGE = {
	V(-1, -1, -1), V(1, -1, -1), V(-1, -1, 1), V(1, -1, 1), V(-1, 1, 1), V(1, 1, 1),
}

local function shapeOf(part)
	local class, properties, t = "BoxShape3D", { size = part.Size }, Transform3D.IDENTITY
	if part.ClassName == "WedgePart" or part.points then
		class = "ConvexPolygonShape3D"
		local points = part.points
		if points == nil then
			points = {}
			for i, p in WEDGE do points[i] = p * part.Size / 2 end
		end
		properties = { points = Array.from(table.clone(points)) }
	elseif part.Shape == "Ball" then
		class, properties = "SphereShape3D", { radius = part.Size.x / 2 }
	elseif part.Shape == "Cylinder" then
		class, properties = "CylinderShape3D", { radius = part.Size.y / 2, height = part.Size.x }
		t = Transform3D.raw(Basis.raw(V(0, 1, 0), V(-1, 0, 0), V(0, 0, 1)), vector.zero)
	end
	local shape = Class.instantiate(Class.byName[class])
	for name, value in properties do shape[name] = value end
	return shape, t
end

local space = Space.new()
space._params.linear_damp, space._params.angular_damp = 0, 0
local bodies = {} -- part -> body
Acted.bodies = bodies

local function alive(part)
	return part and not part.Destroyed and part.Parent ~= nil
end

local function descendants(root, out)
	for _, child in inOrder(rawget(root, "children")) do
		if parts[child.ClassName] then table.insert(out, child) end
		descendants(child, out)
	end
	return out
end

local function blocked(a, b, off)
	return collides[a.CollisionGroup .. "\0" .. b.CollisionGroup] == false or (off[a] and off[a][b]) or false
end

-- Every assembly becomes a body; what must not collide is an exception.
local function rebuild()
	for _, body in bodies do Bodies.free(body) end
	table.clear(bodies)
	local all = descendants(workspace, {})
	local welded, off, joints = {}, {}, {}
	local function scan(root)
		for _, child in inOrder(rawget(root, "children")) do
			if child.ClassName == "Weld" then
				welded[child.Part1] = child.Part0
			elseif child.ClassName == "NoCollisionConstraint" then
				local a, b = child.Part0, child.Part1
				off[a], off[b] = off[a] or {}, off[b] or {}
				off[a][b], off[b][a] = true, true
			elseif child.ClassName == "BallSocketConstraint" then
				table.insert(joints, child)
			end
			scan(child)
		end
	end
	scan(workspace)
	local list = {}
	for _, part in all do
		if welded[part] == nil then
			local body = Bodies.newBody(if part.Anchored then Backend.STATIC else Backend.RIGID)
			body.root, body.colliders, body.places = part, {}, {}
			body._t = part.CFrame.t
			for _, piece in all do
				if (piece == part or welded[piece] == part) and piece.CanCollide then
					local shape, t = shapeOf(piece)
					local inBody = Transform3D.mul(Transform3D.affine_inverse(part.CFrame.t), piece.CFrame.t)
					Space.addShape(body, shape, Transform3D.mul(inBody, t), false)
					table.insert(body.colliders, piece)
					table.insert(body.places, frame(inBody))
				end
			end
			local size, material = part.Size, part.CustomPhysicalProperties
			body._mass = size.x * size.y * size.z * (if material then material.density else 1)
			body._inertia = V(size.y ^ 2 + size.z ^ 2, size.x ^ 2 + size.z ^ 2, size.x ^ 2 + size.y ^ 2) * (body._mass / 12)
			body._customCom, body._canSleep, body._maxContacts = vector.zero, false, 16
			local surface = body.colliders[1] and body.colliders[1].CustomPhysicalProperties
			if surface then body._friction, body._bounce = surface.friction, surface.bounce end
			for _, child in inOrder(rawget(part, "children")) do
				if child.ClassName == "AlignOrientation" then body.held = true end
			end
			Bodies.setTransform(body, part.CFrame.t)
			body._linear, body._angular = part.AssemblyLinearVelocity, part.AssemblyAngularVelocity
			Bodies.setSpace(body, space)
			bodies[part] = body
			table.insert(list, body)
		end
	end
	for i, a in list do
		for j = i + 1, #list do
			local b = list[j]
			local x, y = a.colliders[1], b.colliders[1]
			if x and y and blocked(x, y, off) then
				a._exceptions = a._exceptions or {}
				a._exceptions[b] = true
			end
		end
	end
	for _, child in joints do
		local a, b = child.Attachment0, child.Attachment1
		local joint = Joints.create()
		Joints.make(joint, "pin", bodies[a.Parent], a.CFrame.t, bodies[b.Parent], b.CFrame.t)
	end
end

function Acted.step(dt: number)
	if Acted.changed then
		rebuild()
	else
		for _, part in inOrder(Acted.pushed) do
			local body = bodies[part]
			if body then
				if part.CFrame.t ~= body._t then
					Bodies.setTransform(body, part.CFrame.t)
				end
				body._linear, body._angular = part.AssemblyLinearVelocity, part.AssemblyAngularVelocity
				Bodies.wake(body)
			end
		end
	end
	space._params.gravity, space._params.gravity_vector = workspace.Gravity, V(0, -1, 0)
	Dynamics.step(space, dt)
	for _, part in inOrder(bodies) do
		local body = bodies[part]
		if not part.Anchored then
			if body.held then body._angular = vector.zero end
			part.AssemblyLinearVelocity, part.AssemblyAngularVelocity = body._linear, body._angular
			local at = frame(body._t)
			for i, piece in body.colliders do
				piece.CFrame = at * body.places[i]
			end
			part.CFrame = at
			for _, contact in body._contacts do
				for _, piece in body.colliders do
					piece.Touched.fire(contact.collider.colliders[contact.collider_shape + 1])
				end
			end
		end
	end
	table.clear(Acted.pushed)
	Acted.changed = false
	for _, heard in simulated do heard(dt) end
end

return Acted
