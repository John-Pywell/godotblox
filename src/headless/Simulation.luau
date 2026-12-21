--!nonstrict
-- A physics engine for Delegated.luau where there is no platform with one: the driver's side of
-- it, played by the headless solver in a space of its own. With it the way that rigid bodies
-- take on a platform (what is handed over, what is near, what comes back) runs and is tested in
-- plain Luau.
--
--     Backend.install(Delegated.new(Simulation.new()))
local Types = require("../engine/core/Types")
local Array = require("../engine/core/Array")
local Class = require("../engine/core/Class")
local Backend = require("../engine/physics3d/Backend")
local Bodies = require("../engine/physics3d/Bodies")
local Dynamics = require("../engine/physics3d/Dynamics")
local Joints = require("../engine/physics3d/Joints")
local Space = require("../engine/physics3d/Space")

local Transform3D = Types.Transform3D
local ZERO = vector.create(0, 0, 0)
-- How thick a triangle of a mesh is made, behind its face (metres).
local THICKNESS = 0.1

local Simulation = {}

local function shape(class: string, properties)
	local resource = Class.instantiate(Class.byName[class])
	for name, value in properties do
		resource[name] = value
	end
	return resource
end

local function add(body, resource, t)
	Space.addShape(body, resource, t or Transform3D.IDENTITY, false)
end

local build = {
	box = function(body, piece)
		add(body, shape("BoxShape3D", { size = piece.size }), piece.t)
	end,
	ball = function(body, piece)
		add(body, shape("SphereShape3D", { radius = piece.radius }), piece.t)
	end,
	cylinder = function(body, piece)
		add(body, shape("CylinderShape3D", { radius = piece.radius, height = piece.height }), piece.t)
	end,
	hull = function(body, piece)
		add(body, shape("ConvexPolygonShape3D", { points = Array.from(table.clone(piece.points)) }), piece.t)
	end,
	triangle = function(body, piece)
		local back = piece.normal * THICKNESS
		local corners = { piece.a, piece.b, piece.c, piece.a - back, piece.b - back, piece.c - back }
		add(body, shape("ConvexPolygonShape3D", { points = Array.from(corners) }))
	end,
}

function Simulation.new()
	local space = Space.new()
	space._params.linear_damp, space._params.angular_damp = 0, 0
	local driver = { solids = 0, bodies = 0, joints = 0, space = space }

	local function make(mode: number, spec)
		local body = Bodies.newBody(mode)
		for _, piece in spec.pieces do
			build[piece.kind](body, piece)
		end
		body._layer, body._mask = spec.layer, spec.mask or 0
		body._friction, body._bounce = spec.friction, spec.bounce
		body._linear, body._angular = spec.linear or ZERO, spec.angular or ZERO
		body._ccd = spec.fast or false
		body.stands = spec.object
		Bodies.setTransform(body, spec.t)
		return body
	end

	function driver.gravity(v)
		local g = vector.magnitude(v)
		space._params.gravity, space._params.gravity_vector = g, if g > 0 then v / g else ZERO
		for _, body in space._active do
			Bodies.wake(body)
		end
	end

	function driver.body(spec)
		driver.bodies += 1
		local mode = if spec.inertia then Backend.RIGID else Backend.RIGID_LINEAR
		local body = make(mode, spec)
		body.counted, body.moving = "bodies", mode
		body._mass, body._customCom = spec.mass, spec.com
		body._canSleep = false
		if spec.inertia then
			-- (Along axes of its own the headless solver takes them from the shapes.)
			body._inertia = if spec.axes == Types.Basis.IDENTITY then spec.inertia else ZERO
		end
		if spec.touches then
			body._maxContacts = 16
		end
		Bodies.setSpace(body, space)
		return body
	end

	function driver.solid(spec)
		driver.solids += 1
		local body = make(Backend.STATIC, spec)
		body.counted = "solids"
		Bodies.setSpace(body, space)
		return body
	end

	function driver.move(body, t, linear, angular)
		Bodies.setTransform(body, t)
		body._linear, body._angular = linear, angular
	end

	function driver.place(body, t)
		Bodies.setTransform(body, t)
	end

	function driver.push(body, linear, angular)
		body._linear, body._angular = linear, angular
		Bodies.wake(body)
	end

	function driver.still(body, on: boolean)
		Bodies.setMode(body, if on then Backend.STATIC else body.moving)
	end

	-- (for tests)
	function driver.held(body): boolean
		return body._mode == Backend.STATIC
	end

	function driver.read(body)
		return body._t, body._linear, body._angular
	end

	function driver.touched(body)
		local met = body.met
		body.met = nil
		return met
	end

	function driver.surface(body, friction: number, bounce: number)
		body._friction, body._bounce = friction, bounce
	end

	function driver.filter(body, layer: number, mask: number)
		body._layer, body._mask = layer, mask
		Space.repair(body)
	end

	function driver.ignore(a, b, on: boolean)
		a._exceptions = a._exceptions or setmetatable({}, { __mode = "k" })
		b._exceptions = b._exceptions or setmetatable({}, { __mode = "k" })
		a._exceptions[b], b._exceptions[a] = on or nil, on or nil
	end

	function driver.join(kind: string, a, ta, b, tb, params)
		driver.joints += 1
		local joint = Joints.create()
		Joints.make(joint, kind, a, ta, b, tb)
		for name, value in params do
			Joints.set(joint, name, value)
		end
		return joint
	end

	function driver.free(handle)
		if handle.kind == "joint" then
			driver.joints -= 1
			Joints.free(handle)
		else
			driver[handle.counted] -= 1
			Bodies.free(handle)
		end
	end

	local pending = nil -- seconds to run for

	function driver.finish(dt: number)
		pending = dt
	end

	function driver.run()
		local dt = pending
		if dt == nil then
			return
		end
		pending = nil
		Dynamics.step(space, dt)
		for _, body in space._active do
			for _, contact in body._contacts do
				body.met = body.met or {}
				body.met[contact.collider.stands] = true
			end
		end
	end

	return driver
end

return Simulation
