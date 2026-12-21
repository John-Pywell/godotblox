--!nonstrict
-- The interface between Godot's 3D physics classes and what simulates them.
--
-- The classes (scene/Physics3D.luau and what it is made of) hold Godot's properties, signals
-- and rules, and never do geometry or integration. Everything of that kind they ask of
-- `Backend.server`, a table of the functions below, which a back end fills in with
-- `Backend.install(functions)`, before the scene tree is attached. A run that installs nothing
-- gets the headless back end (Headless.luau), which is pure Luau and serves the tests and any
-- run without a platform's own physics.
--
-- This comment is the contract. `?` marks an argument or a result that can be nil. Vectors are
-- native `vector`s, transforms are Types.Transform3D, both in Godot's space and units; a
-- transform or a list that is handed over is not kept and changed by either side. Indices of
-- shapes and faces count from 0, Lua lists from 1. Collision layers and masks are numbers of 32
-- bits.
--
-- HANDLES. A back end makes its bodies, areas, spaces and joints with `Backend.handle(kind)`,
-- kind "body", "area", "space" or "joint", and may hang what it likes on them under names that
-- start with `_`. The handle is what scripts see as the RID. Names without a `_` belong to the
-- class layer, and two of them matter to a back end: `owner`, the node of a body or area (nil
-- for one a script made through PhysicsServer3D), and `alive`, false once it was freed. A back
-- end is never asked for what it was only told, a mass or a list of shapes: Backend.install
-- keeps that on the handles.
--
-- SHAPES. A shape is the Shape3D resource itself. A back end reads its properties (`size`,
-- `radius`, `height`, `points`, `data`, `backface_collision`, `plane`, `length`,
-- `slide_on_slope`, `map_width`, `map_depth`, `map_data`) when it first needs them, may keep
-- what it derives from them on the resource, and drops it at `shape_changed`. The array of a
-- shape that came with an exported model can be empty: its metadata `godotblox_data`
-- (`shape:get_meta("godotblox_data", "")`) then names the file that has the array, and a
-- platform that has built the mesh in advance finds its own copy by it.
--
-- WHEN. In a physics frame, in this order:
--   flush()            before anything else: what the last step did is told
--   ...                transforms of nodes that moved (object_set_transform), then every
--                      _physics_process, which makes queries, body_test_motion, forces
--   step(dt)           at the end of the frame, after the transforms of what scripts moved
-- Neither is called while the tree is paused, but in place of step(dt), if there is one,
--   rest()             nothing may move until the next flush() or step(dt)
-- The callbacks of the back end are called at no other time than inside flush().
--
-- SPACES
--   space_create(): space
--   space_free(space)
--   space_set_active(space, on)         a space that is not active is not stepped
--   space_set_param(space, name, value)
--       "gravity" (number), "gravity_vector" (unit vector), "linear_damp", "angular_damp": what
--       bodies are under where no area overrides it. "sleep_linear", "sleep_angular" (speeds),
--       "time_to_sleep", and the solver's "solver_iterations", "contact_recycle_radius",
--       "contact_max_separation", "contact_max_allowed_penetration", "contact_bias", which a
--       back end that has a solver of its own ignores.
--   step(dt)                            simulates every active space for dt seconds
--   flush()                             calls the callbacks for what the last step did: first
--                                       body_set_state_callback's, then area_set_monitor's
--
-- BODIES AND AREAS (object: either)
--   body_create(mode): body             mode: STATIC, KINEMATIC, RIGID, RIGID_LINEAR (a rigid
--   area_create(): area                 body that does not turn)
--   object_free(object)
--   object_set_space(object, space?)    nil takes it out: it is in no query and no step
--   object_get_space(object): space?
--   object_set_transform(object, t)
--       A static body, an area and a rigid body are there at once. A KINEMATIC body goes there
--       in the next step, and has during it the velocity that takes it there: queries made
--       before the step find it where it was. Out of a space, and for the first time after it
--       has become kinematic, it is there at once. A rigid body keeps no scale.
--   object_get_transform(object): t     where the last step left it
--   object_set_layer(object, bits)   object_set_mask(object, bits)
--   object_set_ray_pickable(object, on)
--   object_add_shape(object, shape, t, disabled)     at the end of its shapes
--   object_set_shape(object, index, shape)
--   object_set_shape_transform(object, index, t)
--   object_set_shape_disabled(object, index, on)
--   object_remove_shape(object, index)  those after it move down one
--   shape_changed(shape)                the properties of a shape resource have changed
--
-- BODIES
--   body_set_mode(body, mode)           clears its velocities when it stops being rigid
--   body_set_param(body, name, value)
--       "mass", "inertia" (vector; what of it is 0 comes from the shapes), "center_of_mass"
--       (vector in the body's space; nil = from the shapes), "friction", "bounce" (negative: a rough or absorbent
--       material, whose size counts but which wins over the other body's), "gravity_scale",
--       "linear_damp", "angular_damp", "linear_damp_mode", "angular_damp_mode" (0: added to the
--       space's, 1: instead of it), "priority" (of being pushed out of), "continuous_cd",
--       "can_sleep", "max_contacts" (how many body_get_contacts gives), "custom_integrator" (the
--       back end applies neither gravity, damping nor forces: the script does)
--   body_set_axis_lock(body, axis, on)  axis: 1, 2, 4 linear x, y, z; 8, 16, 32 angular x, y, z
--   body_add_exception(body, other)   body_remove_exception(body, other)
--       the two ignore each other, whichever of them it was called on
--   body_set_velocity(body, linear?, angular?)       nil leaves it. Wakes the body. On a static
--       or kinematic body it is the constant velocity it gives to what touches it.
--   body_get_velocity(body): linear, angular
--   body_drive(body, velocity, onArrived)   only of a back end on a platform's engine: that
--       engine moves the kinematic body until the next flush, with this velocity as far as other
--       bodies let it. onArrived(t, velocity) says in that flush where it is and how it moved. To
--       go on it is called in every frame, in the physics part or after it
--   body_set_sleeping(body, on)   body_is_sleeping(body): boolean
--   body_apply_impulse(body, impulse, offset?)       offset from the body's origin, in the
--   body_apply_force(body, force, offset?)           world's directions; nil: at its centre of
--   body_apply_torque(body, torque)                  mass. A force lasts for the next step.
--   body_apply_torque_impulse(body, impulse)         None of these four wakes the body.
--   body_set_constant_force(body, force, torque)     acts every step until it is set again
--   body_get_mass_state(body): table    {inverse_mass, center_of_mass (from the origin, in the
--       world's directions), center_of_mass_local, inverse_inertia (vector along the principal
--       axes), principal_inertia_axes (Basis), inverse_inertia_tensor (Basis)}
--   body_get_surroundings(body): gravity, linearDamp, angularDamp      of the last step: the
--       sum of the space's, the areas' and the body's own
--   body_get_contacts(body): list       of the last step, at most "max_contacts" of
--       {position, normal (away from the other body), depth, impulse, local_shape, velocity (of
--       this body there), collider (handle), collider_shape, collider_position,
--       collider_velocity}, positions in the world
--   body_set_state_callback(body, fn?)  fn(body) in flush() after every step in which the body
--       was simulated or moved (rigid and kinematic ones), and after the step in which it fell
--       asleep
--   body_test_motion(body, from, motion, options): result?
--       What CharacterBody3D and move_and_collide are built on: the body, as if it were at the
--       transform `from`, is first pushed out of what it overlaps, then moved by `motion` as far
--       as it can go. Nothing is changed, and neither areas nor bodies that ignore each other
--       (both have to scan the other's layer: the body's mask and the other's layer decide)
--       count. options:
--           margin            distance kept from surfaces, at least TEST_MOTION_MARGIN
--           max_collisions    1..32
--           separation_rays   SeparationRayShape3D counts in the motion, not only when freeing
--           recovery          being pushed out counts as a collision
--           exclude           set of handles, exclude[handle] = true
--       The result always has `travel` (the push and the free part of the motion) and
--       `remainder` (the rest of the motion). When something was hit also `collided` = true,
--       `safe` and `unsafe` (parts of the motion that are free and that touch), `depth` (of the
--       first), and `collisions`, a list with the deepest first of {position, normal (away from
--       the other body), depth, local_shape, collider (handle), collider_shape,
--       collider_velocity (at the position), collider_angular_velocity}.
--
-- AREAS
--   area_set_param(area, name, value)   "gravity_mode", "gravity", "gravity_vector" (a unit
--       direction, or the attracting point in the area's space), "gravity_is_point",
--       "gravity_point_unit_distance", "linear_damp_mode", "linear_damp", "angular_damp_mode",
--       "angular_damp", "priority"; modes are Area3D.SpaceOverride
--   area_set_monitorable(area, on)      whether other areas see it; not from the start
--   area_set_monitor(area, onBody?, onArea?)
--       on...(added, other, otherShape, ownShape) in flush() for each pair of shapes that began
--       (added = true) or stopped to overlap in the last step. nil: does not look for them. What
--       overlaps when it begins to look is told as added. An object that leaves the space is
--       told as removed. Which pairs count: the area's mask against the other's layer.
--
-- QUERIES. `filter` is {mask, bodies, areas (booleans), exclude (set of handles)?}. Each may be
-- made at any time outside flush() and step().
--   intersect_ray(space, from, to, filter, inside, backFaces, pickable):
--           object?, position, normal, shape, face
--       The first thing on the segment. `inside`: a solid shape that holds `from` is hit there,
--       with normal zero; without it such a shape is passed over. `backFaces`: a triangle mesh
--       with backface_collision is hit from behind too. `pickable`: only what mouse picking
--       finds. face: the triangle hit, in the order of the array of a ConcavePolygonShape3D, or
--       -1.
--   intersect_point(space, point, filter, max): list of {object, shape}
--   intersect_shape(space, shape, t, margin, filter, max): list of {object, shape}
--   cast_motion(space, shape, t, motion, margin, filter): safe, unsafe
--       the parts of the motion up to which the shape is free, and from which it touches; 1, 1
--       when nothing is in the way. What it overlaps at the start does not count.
--   collide_shape(space, shape, t, margin, filter, max): list of points, in pairs: one on (or
--       in) the shape and one on the other
--   rest_info(space, shape, t, motion, margin, filter): contact?
--       the deepest contact, {object, shape, point, normal, linear_velocity}
--
-- JOINTS
--   joint_create(): joint               one that holds nothing yet
--   joint_make(joint, type, bodyA, transformA, bodyB?, transformB)
--       type: "pin", "hinge" (turns round z), "slider" (moves along x), "cone_twist" (x is the
--       axis of the cone), "6dof". Makes it a joint of this type instead of what it was, with no
--       parameters: they all follow through joint_set_param. transformA and transformB: the
--       frame of the joint in the space of each body, transformB in the world without bodyB.
--       Distances, and the angle of a slider, are those of B against A; the angles and motors
--       of a hinge and of a 6dof joint are A's against B. Wakes the bodies, as joint_clear and
--       joint_free do.
--   joint_set_param(joint, name, value)     name as the property of the joint's class:
--       "params/bias", "angular_limit/upper", "linear_limit_x/enabled" ...; and "priority". A
--       back end uses what it has a use for. Upper below lower: free. Wakes nothing.
--   joint_clear(joint)                  back to one that holds nothing
--   joint_free(joint)
--       The class layer makes the two bodies ignore each other with body_add_exception. A body
--       that is freed takes its joints out of use.
--
-- VEHICLES
--   vehicle_set(body, vehicle?)         makes a rigid body a car, or nil no longer. `vehicle` is
--       a table the class layer keeps up to date, {wheels = list}, each wheel
--         in   connection (vector, body space), direction, axle (unit vectors, body space),
--              radius, rest_length, travel, stiffness, damping_compression, damping_relaxation,
--              friction_slip, roll_influence, max_force, engine_force (> 0: along the body's z
--              for an axle along x), brake (the most impulse per step), steering (radians),
--              steers (whether steering turns the wheel)
--         out  in_contact, contact_body (handle?), contact_point, contact_normal (world; without
--              a contact: the end of the ray, and against the direction), skid (1 = full grip),
--              rpm, length (of the suspension), rotation (radians), transform (of the wheel, in
--              the body's space)
--       Wheels come and go from the list. The tables are the class layer's own: a back end keeps
--       what it needs of its own on a wheel under names that start with `_`.
--   vehicle_update(body, dt)            called inside the body's state callback, after the
--       body's _integrate_forces, so after each step in which it was awake: works out every
--       wheel where the body is now, pushes the body for the next step, and fills in what is
--       marked "out". It keeps a car that stands on its wheels awake.

local Rid = require("../core/Rid")

local Backend = {}

Backend.STATIC, Backend.KINEMATIC, Backend.RIGID, Backend.RIGID_LINEAR = 0, 1, 2, 3
-- The least margin of a motion test.
Backend.TEST_MOTION_MARGIN = 0.0001

Backend.handle = Rid.new
Backend.isHandle = Rid.is

-- The functions of the installed back end; one table for the whole run.
Backend.server = {}
Backend.installed = false
-- Every body and area there is, as a set.
Backend.objects = {}

---------------------------------------------------------------------------------------------
-- What the class layer has asked for stays on the handles, so that no back end has to answer
-- it: `values` (what the ..._set_param functions gave, by name), `mode` of a body, `layer`,
-- `mask` and `shapes` (list of {shape, t, disabled}) of bodies and areas, `active` of a space.
---------------------------------------------------------------------------------------------
local ZERO = vector.create(0, 0, 0)

local BODY = {
	mass = 1, inertia = ZERO, friction = 1, bounce = 0, gravity_scale = 1, linear_damp = 0, angular_damp = 0,
	linear_damp_mode = 0, angular_damp_mode = 0, priority = 1, continuous_cd = false, can_sleep = true,
	max_contacts = 0, custom_integrator = false,
}
-- (What Area3D leaves alone, its gravity among it, is as the servers of Godot begin.)
local AREA = {
	gravity_mode = 0, gravity = 9.80665, gravity_vector = vector.create(0, -1, 0), gravity_is_point = false,
	gravity_point_unit_distance = 0, linear_damp_mode = 0, linear_damp = 0.1, angular_damp_mode = 0,
	angular_damp = 0.1, priority = 0,
}

local function newObject(handle, values)
	handle.values = table.clone(values)
	handle.layer, handle.mask, handle.shapes = 1, 1, {}
	Backend.objects[handle] = true
	return handle
end

-- Functions that note what is asked, by the name of the one that is then called.
local noted = {}

function noted.object_free(object)
	Backend.objects[object] = nil
end

local function noteValue(handle, name: string, value)
	handle.values[name] = value
end
noted.body_set_param, noted.area_set_param, noted.space_set_param = noteValue, noteValue, noteValue

function noted.space_set_active(space, on: boolean)
	space.active = on
end

function noted.body_set_mode(body, mode: number)
	body.mode = mode
end

function noted.object_set_layer(object, bits: number)
	object.layer = bits
end

function noted.object_set_mask(object, bits: number)
	object.mask = bits
end

function noted.object_add_shape(object, shape, t, disabled: boolean)
	table.insert(object.shapes, { shape = shape, t = t, disabled = disabled })
end

function noted.object_set_shape(object, index: number, shape)
	object.shapes[index + 1].shape = shape
end

function noted.object_set_shape_transform(object, index: number, t)
	object.shapes[index + 1].t = t
end

function noted.object_set_shape_disabled(object, index: number, on: boolean)
	object.shapes[index + 1].disabled = on
end

function noted.object_remove_shape(object, index: number)
	table.remove(object.shapes, index + 1)
end

function Backend.install(functions)
	local server = Backend.server
	table.clear(server)
	table.clear(Backend.objects)
	for name, fn in functions do
		local note = noted[name]
		server[name] = if note
			then function(handle, a, b, c)
				note(handle, a, b, c)
				return fn(handle, a, b, c)
			end
			else fn
	end
	function server.body_create(mode: number)
		local body = newObject(functions.body_create(mode), BODY)
		body.mode = mode
		return body
	end
	function server.area_create()
		return newObject(functions.area_create(), AREA)
	end
	function server.space_create()
		local space = functions.space_create()
		space.values, space.active = {}, false
		return space
	end
	Backend.installed = true
end

return Backend
