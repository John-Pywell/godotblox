--!nonstrict
--!native
-- Moves the rigid bodies of the 3D physics with Roblox's: the driver of
-- engine/physics3d/Delegated.luau, which says what each function is for.
--
--     Backend.install(Delegated.new(Physics.driver(root, { scale = studs per metre })))
--
-- A body is an assembly: an unseen root part that has all of the mass, sized so that its inertia
-- is the body's, and the shapes, massless, welded to it. What the engine doesn't move is anchored
-- parts. Nothing of this is seen or found by a script's rays; it is this machine's own, and none
-- of it is replicated: parts that a client makes never are, and a server's are under a Camera,
-- whose contents stay with the machine that made them.

local RunService = game:GetService("RunService")
local CollisionGroups = require("./CollisionGroups")
local Hulls = require("./Hulls")
local PhysicsJoints = require("./PhysicsJoints")
local Platform = require("../engine/core/Platform")
local Types = require("../engine/core/Types")
local Backend = require("../engine/physics3d/Backend")
local Delegated = require("../engine/physics3d/Delegated")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local newTransform = Transform3D.raw
local clamp, max, min, abs, sqrt = math.clamp, math.max, math.min, math.abs, math.sqrt
local magnitude, cross, dot = vector.magnitude, vector.cross, vector.dot

-- No side of a part is shorter (studs), and none of a root part longer than this many times that.
local THINNEST = 0.05
local ROOT_LEAST, ROOT_MOST = 0.2, 400
-- The densities that Roblox takes.
local LEAST_DENSITY, MOST_DENSITY = 0.0001, 100
-- How thick a triangle of a mesh is, behind its face (metres): what gets no further than this
-- into it in a step of the engine is pushed out again.
local THICKNESS = 0.1
-- Wedges that are kept to be used again.
local SPARE = 3000
-- How far down a part falls before Roblox destroys it: never, in a game whose own rules decide.
local BOTTOM = -1e6
-- The turn from Godot's cylinder, which stands along y, to Roblox's, which lies along x.
local UPRIGHT = CFrame.fromMatrix(Vector3.zero, Vector3.yAxis, -Vector3.xAxis, Vector3.zAxis)

local Physics = {}

-- How much a surface's friction counts against another's: the smaller one wins, nearly, as in
-- Godot the smaller of the two is used.
local function frictionWeight(friction: number): number
	return clamp(1 / (friction + 0.1) ^ 2, 0.01, 100)
end

local function material(density: number, friction: number, bounce: number): PhysicalProperties
	friction, bounce = clamp(abs(friction), 0, 2), clamp(bounce, 0, 1)
	-- (the livelier of two surfaces decides)
	return PhysicalProperties.new(density, friction, bounce, frictionWeight(friction), max(bounce * 10, 0.01))
end

function Physics.driver(folder: Instance, options)
	local scale: number = options and options.scale or 4
	local driver = {}
	local groupOf = CollisionGroups.finder(folder)
	local objectOf = setmetatable({}, { __mode = "k" }) -- part -> the body or area handle it is of
	local waiting = {} -- handles whose collision group is not there yet

	local home = Instance.new(if RunService:IsServer() then "Camera" else "Folder")
	home.Name = "Physics"
	home.Parent = workspace
	pcall(function()
		workspace.FallenPartsDestroyHeight = BOTTOM
	end)
	-- (Bodies are pushed with the gravity of the game: Delegated.luau.)
	workspace.Gravity = 0

	-- Between a transform in metres and a CFrame in studs.
	local function toFrame(t): CFrame
		local b = t.basis
		return CFrame.fromMatrix(t.origin * scale, b.x, b.y, b.z)
	end
	local function fromFrame(frame: CFrame)
		return newTransform(Basis.raw(frame.XVector, frame.YVector, frame.ZVector), frame.Position / scale)
	end

	local function plain(part: BasePart)
		part.Transparency = 1
		part.CanQuery = false
		part.CastShadow = false
		part.TopSurface, part.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
		return part
	end

	local spare = {}
	local function wedge(): BasePart
		local part = table.remove(spare)
		if part == nil then
			part = plain(Instance.new("WedgePart"))
			part.Anchored = true
		end
		return part
	end

	-- What a triangle is made of: two wedges back to back on its longest side, whose thickness
	-- is behind the face.
	local function triangle(a, b, c, normal, out)
		a, b, c = a * scale, b * scale, c * scale
		local ab, ac, bc = b - a, c - a, c - b
		local abd, acd, bcd = dot(ab, ab), dot(ac, ac), dot(bc, bc)
		if abd > acd and abd > bcd then
			c, a = a, c
		elseif acd > bcd and acd > abd then
			a, b = b, a
		end
		ab, ac, bc = b - a, c - a, c - b
		local right = vector.normalize(cross(ac, ab))
		local up, back = vector.normalize(cross(bc, right)), vector.normalize(bc)
		local height = abs(dot(ab, up))
		local thick = THICKNESS * scale
		local behind = normal * (-thick / 2)
		for side = 1, 2 do
			local along, edge = if side == 1 then ab else ac, if side == 1 then a + b else a + c
			local length = abs(dot(along, back))
			if length > THINNEST / 10 or side == 1 and abs(dot(ac, back)) <= THINNEST / 10 then
				local part = wedge()
				part.Size = Vector3.new(thick, max(height, THINNEST), max(length, THINNEST))
				local sign = if side == 1 then 1 else -1
				table.insert(out, { part, CFrame.fromMatrix(edge / 2 + behind, right * sign, up, back * sign) })
			end
		end
	end

	-- The parts of a piece and where they are in the body: a list of {part, frame}. `again` is
	-- called, once, when a piece that had to be made do with (always one part) has got its real shape.
	local function partsOf(piece, out, again)
		local kind = piece.kind
		if kind == "triangle" then
			triangle(piece.a, piece.b, piece.c, piece.normal, out)
			return
		end
		local frame = toFrame(piece.t)
		if kind == "hull" then
			local middle, size = (piece.lo + piece.hi) * (scale / 2), (piece.hi - piece.lo) * scale
			-- (Roblox leaves a mesh where its points are and does not move it to the middle of its part)
			local points = table.create(#piece.points)
			for i, point in piece.points do
				points[i] = point * scale - middle
			end
			local part = Hulls.get(piece.key, points, again)
			if part == nil then
				part = Instance.new("Part")
				part.Size = vector.max(size, vector.one * THINNEST)
			end
			table.insert(out, { plain(part), frame * CFrame.new(middle) })
			return
		end
		local part = Instance.new("Part")
		if kind == "ball" then
			part.Shape = Enum.PartType.Ball
			part.Size = vector.one * (piece.radius * 2 * scale)
		elseif kind == "cylinder" then
			part.Shape = Enum.PartType.Cylinder
			local across = piece.radius * 2 * scale
			part.Size = Vector3.new(piece.height * scale, across, across)
			frame *= UPRIGHT
		else
			part.Size = vector.max(piece.size * scale, vector.one * THINNEST)
		end
		table.insert(out, { plain(part), frame })
	end

	local function group(handle, held): boolean
		local name, there = groupOf(handle.layer, handle.mask)
		held[1].CollisionGroup = name
		return there
	end

	local function setGroup(handle)
		local late = false
		for _, held in handle.parts do
			late = not group(handle, held) or late
		end
		waiting[handle] = if late then true else nil
	end

	local function dress(handle)
		local surface = material(1, handle.friction, handle.bounce)
		for _, held in handle.parts do
			held[1].CustomPhysicalProperties = surface
		end
	end

	local function discard(handle)
		for _, held in handle.parts do
			local part = held[1]
			objectOf[part] = nil
			if part.ClassName == "WedgePart" and #spare < SPARE then
				part.Parent = nil
				part.CanTouch = false
				table.insert(spare, part)
			else
				part:Destroy()
			end
		end
		handle.parts = {}
	end

	local function apart(a: BasePart, b: BasePart)
		local one = Instance.new("NoCollisionConstraint")
		one.Part0, one.Part1 = a, b
		one.Parent = a
		return one
	end

	-- Gives a body or a solid the parts of its pieces; `place` puts one of them where it belongs.
	local function pieces(handle, spec, place)
		-- A piece that had to be made do with has got its real shape: it alone is changed, for a body may
		-- have dozens that come one after the other, and many bodies share each.
		local function reshape(piece, index: number)
			if handle.gone then
				return
			end
			local fresh = {}
			partsOf(piece, fresh, function() end)
			local old, held = handle.parts[index][1], fresh[1]
			local part = held[1]
			handle.parts[index] = held
			objectOf[part], objectOf[old] = spec.object, nil
			part.CanTouch = true
			part.CustomPhysicalProperties = material(1, handle.friction, handle.bounce)
			if not group(handle, held) then
				waiting[handle] = true
			end
			place(held)
			for other, list in handle.ignored do
				for i = #list, 1, -1 do
					if list[i].Part0 == old or list[i].Part1 == old then
						list[i]:Destroy()
						table.remove(list, i)
					end
				end
				for _, theirs in other.parts do
					table.insert(list, apart(part, theirs[1]))
				end
			end
			old:Destroy()
		end
		for _, piece in spec.pieces do
			local index = #handle.parts + 1
			partsOf(piece, handle.parts, function()
				reshape(piece, index)
			end)
		end
		for _, held in handle.parts do
			objectOf[held[1]] = spec.object
			held[1].CanTouch = true
		end
		dress(handle)
		setGroup(handle)
		for _, held in handle.parts do
			place(held)
		end
	end

	------------------------------------------------------------------------------------------
	-- bodies
	------------------------------------------------------------------------------------------
	-- The sides of a box of this mass that has the inertia.
	local function boxOf(mass: number, inertia)
		local x, y, z = inertia.x, inertia.y, inertia.z
		local function side(square: number): number
			return clamp(sqrt(max(square, 0) * 6 / mass) * scale, ROOT_LEAST, ROOT_MOST)
		end
		return Vector3.new(side(y + z - x), side(x + z - y), side(x + y - z))
	end

	-- A server moves its bodies itself: no player's machine ever knows of them.
	local function keep(root: BasePart)
		if RunService:IsServer() then
			pcall(function()
				root:SetNetworkOwner(nil)
			end)
		end
	end

	function driver.body(spec)
		local handle = {
			parts = {}, layer = spec.layer, mask = spec.mask, friction = spec.friction, bounce = spec.bounce,
			ignored = {}, met = nil,
		}
		-- The root's axes are the body's principal ones; there may be a mirror among those.
		local axes = spec.axes
		if Basis.determinant(axes) < 0 then
			axes = Basis.raw(axes.x, axes.y, -axes.z)
		end
		local offset = CFrame.fromMatrix(spec.com * scale, axes.x, axes.y, axes.z)
		handle.offset, handle.inverse = offset, offset:Inverse()
		local root = plain(Instance.new("Part"))
		root.Name = "Body"
		root.Size = if spec.inertia then boxOf(spec.mass, spec.inertia) else vector.one * scale
		root.CanCollide, root.CanTouch = false, false
		root.RootPriority = 127
		local size = root.Size
		root.CustomPhysicalProperties = PhysicalProperties.new(
			clamp(spec.mass / (size.X * size.Y * size.Z), LEAST_DENSITY, MOST_DENSITY), 0, 0, 0, 0)
		root.CFrame = toFrame(spec.t) * offset
		handle.root = root
		if spec.inertia == nil then
			local hold, at = Instance.new("AlignOrientation"), Instance.new("Attachment")
			at.Parent = root
			hold.Mode = Enum.OrientationAlignmentMode.OneAttachment
			hold.RigidityEnabled = true
			hold.Attachment0 = at
			hold.CFrame = root.CFrame.Rotation
			hold.Parent = root
			handle.hold = hold
		end
		pieces(handle, spec, function(held)
			local part, frame = held[1], held[2]
			part.Anchored = false
			part.Massless = true
			local inRoot = handle.inverse * frame
			part.CFrame = root.CFrame * inRoot
			local weld = Instance.new("Weld")
			weld.Part0, weld.Part1 = root, part
			weld.C0 = inRoot
			weld.Parent = part
			part.Parent = root
			if spec.touches then
				part.Touched:Connect(function(other)
					local object = objectOf[other]
					if object then
						handle.met = handle.met or {}
						handle.met[object] = true
					end
				end)
			end
		end)
		root.Parent = home
		keep(root)
		return handle
	end

	function driver.place(handle, t)
		handle.root.CFrame = toFrame(t) * handle.offset
		if handle.hold then
			handle.hold.CFrame = handle.root.CFrame.Rotation
		end
	end

	function driver.push(handle, linear, angular)
		handle.root.AssemblyLinearVelocity = linear * scale
		handle.root.AssemblyAngularVelocity = angular
	end

	function driver.still(handle, on: boolean)
		handle.root.Anchored = on
		if not on then
			keep(handle.root)
		end
	end

	function driver.read(handle)
		local root = handle.root
		local frame = root.CFrame
		if frame ~= handle.frame then
			handle.frame, handle.t = frame, fromFrame(frame * handle.inverse)
		end
		return handle.t, root.AssemblyLinearVelocity / scale, root.AssemblyAngularVelocity
	end

	function driver.touched(handle)
		local met = handle.met
		handle.met = nil
		return met
	end

	------------------------------------------------------------------------------------------
	-- what stands
	------------------------------------------------------------------------------------------
	local function setFlow(part: BasePart, middle, linear, angular)
		part.AssemblyLinearVelocity = (linear * scale + cross(angular, part.Position - middle)) :: any
		part.AssemblyAngularVelocity = angular
	end

	function driver.solid(spec)
		local handle = {
			parts = {}, layer = spec.layer, mask = 0, friction = spec.friction, bounce = spec.bounce,
			ignored = {}, linear = spec.linear, angular = spec.angular, frame = toFrame(spec.t),
		}
		if #spec.pieces == 0 then
			-- Something for a joint to hold on to.
			local part = plain(Instance.new("Part"))
			part.Size = vector.one * THINNEST
			part.CanCollide, part.CanTouch = false, false
			part.Anchored = true
			part.CFrame = handle.frame
			part.Parent = home
			handle.parts = { { part, CFrame.identity } }
			handle.root = part
			return handle
		end
		pieces(handle, spec, function(held)
			local part = held[1]
			part.Anchored = true
			part.CFrame = handle.frame * held[2]
			if magnitude(handle.linear) > 0 or magnitude(handle.angular) > 0 then
				setFlow(part, handle.frame.Position, handle.linear, handle.angular)
			end
			part.Parent = home
		end)
		return handle
	end

	function driver.move(handle, t, linear, angular)
		local frame = toFrame(t)
		local flows = linear ~= handle.linear or angular ~= handle.angular
		if frame == handle.frame and not flows then
			return
		end
		handle.frame, handle.linear, handle.angular = frame, linear, angular
		for _, held in handle.parts do
			held[1].CFrame = frame * held[2]
			if flows then
				setFlow(held[1], frame.Position, linear, angular)
			end
		end
	end

	------------------------------------------------------------------------------------------
	-- both
	------------------------------------------------------------------------------------------
	function driver.surface(handle, friction: number, bounce: number)
		handle.friction, handle.bounce = friction, bounce
		dress(handle)
	end

	function driver.filter(handle, layer: number, mask: number)
		handle.layer, handle.mask = layer, mask
		setGroup(handle)
	end

	-- (Both ends list the other, so that parts made later are left out too.)
	function driver.ignore(a, b, on: boolean)
		local before = a.ignored[b]
		if type(before) == "table" then
			for _, one in before do
				one:Destroy()
			end
		end
		a.ignored[b], b.ignored[a] = nil, nil
		if not on then
			return
		end
		local list = {}
		for _, mine in a.parts do
			for _, theirs in b.parts do
				table.insert(list, apart(mine[1], theirs[1]))
			end
		end
		a.ignored[b], b.ignored[a] = list, list
	end

	local world = nil

	function driver.join(kind: string, a, ta, b, tb, params)
		if b == nil then
			if world == nil then
				world = driver.solid({ t = Transform3D.IDENTITY, pieces = {}, friction = 0, bounce = 0, layer = 0,
					linear = vector.zero, angular = vector.zero })
			end
			b = world
		end
		local function inPart(handle, t): CFrame
			return if handle.inverse then handle.inverse * toFrame(t) else toFrame(t)
		end
		local joint = PhysicsJoints.make(kind, a.root, inPart(a, ta), b.root, inPart(b, tb), params, scale)
		return { joint = joint }
	end

	function driver.free(handle)
		if handle.parts == nil then
			if handle.joint then
				handle.joint.destroy()
			end
			return
		end
		handle.gone = true
		waiting[handle] = nil
		for other in table.clone(handle.ignored) do
			driver.ignore(handle, other, false)
		end
		discard(handle)
		if handle.root then
			handle.root:Destroy()
		end
	end

	local runs = 0
	RunService.PostSimulation:Connect(function()
		runs += 1
	end)

	function driver.runs(): number
		return runs
	end

	function driver.finish(_dt: number)
		for handle in table.clone(waiting) do
			setGroup(handle)
		end
	end

	return driver
end

-- Gives the game Roblox's physics, before it boots. `folder` is the place's, where a server
-- hears what groups its clients need.
function Physics.install(folder: Instance)
	if RunService:IsServer() then
		CollisionGroups.serve(folder)
	end
	local meshes = Platform.loadAsset("meshes")
	Backend.install(Delegated.new(Physics.driver(folder, { scale = meshes and meshes.studsPerMetre })))
end

return Physics
