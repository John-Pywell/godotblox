--!nonstrict
--!native
-- CharacterBody3D: a body that a script moves, which slides along what it meets.
--
-- Ported from scene/3d/physics/character_body_3d.cpp (Godot 4.5), on the back end's
-- body_test_motion alone. The node's transform is set once, when move_and_slide is over.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local Backend = require("../physics3d/Backend")
local Walker = require("../physics3d/Walker")

local Node3D = Node3DModule.Node3D
local PhysicsBody3D = Physics3D.PhysicsBody3D
local V3 = Types.V3
local newTransform = Types.Transform3D.raw
local isZeroApprox, isEqualApprox = V3.is_zero_approx, V3.is_equal_approx
local vcreate = vector.create
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local band = bit32.band
local acos, max, min, rad = math.acos, math.max, math.min, math.rad
local globalTransform, setGlobal = Node3D._global, Node3D._set_global
local attempt, fail, angleTo = PhysicsBody3D._attempt, Physics3D.fail, Physics3D.angleTo
local alive = Physics3D.alive
local server = Backend.server

local ZERO = vcreate(0, 0, 0)
local CMP_EPSILON = 0.00001
-- An angle this little over the limit still counts as within it.
local ANGLE_THRESHOLD = 0.01
-- Collisions looked at in one move: four between two walls, and two more for the floor.
local MOVE_COLLISIONS = 6
local SNAP_COLLISIONS = 4
local GROUNDED = 0
local ADD_UPWARD_VELOCITY, DO_NOTHING = 1, 2

local function normalized(v)
	local l = magnitude(v)
	return if l == 0 then ZERO else v / l
end

-- The part of v across the unit vector n.
local function slide(v, n)
	return v - n * dot(v, n)
end

local function angleOf(cosine: number): number
	return acos(max(-1, min(1, cosine)))
end

local CharacterBody3D = Class.native("CharacterBody3D", PhysicsBody3D)
CharacterBody3D._body_mode = Backend.KINEMATIC
CharacterBody3D.MOTION_MODE_GROUNDED = GROUNDED
CharacterBody3D.MOTION_MODE_FLOATING = 1
CharacterBody3D.PLATFORM_ON_LEAVE_ADD_VELOCITY = 0
CharacterBody3D.PLATFORM_ON_LEAVE_ADD_UPWARD_VELOCITY = ADD_UPWARD_VELOCITY
CharacterBody3D.PLATFORM_ON_LEAVE_DO_NOTHING = DO_NOTHING

Class.prop(CharacterBody3D, "velocity", ZERO)
Class.prop(CharacterBody3D, "motion_mode", GROUNDED)
Class.prop(CharacterBody3D, "up_direction", vcreate(0, 1, 0), function(self, v)
	if v == ZERO then
		fail("up_direction can't be equal to Vector3.ZERO, consider using Floating motion mode instead.")
	else
		self.up_direction = normalized(v)
	end
end)
Class.prop(CharacterBody3D, "slide_on_ceiling", true)
Class.prop(CharacterBody3D, "max_slides", 6, function(self, v)
	if v < 1 then
		fail('Condition "p_max_slides < 1" is true.')
	else
		self.max_slides = v
	end
end)
Class.prop(CharacterBody3D, "wall_min_slide_angle", rad(15))
Class.prop(CharacterBody3D, "floor_stop_on_slope", true)
Class.prop(CharacterBody3D, "floor_constant_speed", false)
Class.prop(CharacterBody3D, "floor_block_on_wall", true)
Class.prop(CharacterBody3D, "floor_max_angle", rad(45))
Class.prop(CharacterBody3D, "floor_snap_length", 0.1, function(self, v)
	if v < 0 then
		fail('Condition "p_floor_snap_length < 0" is true.')
	else
		self.floor_snap_length = v
	end
end)
Class.prop(CharacterBody3D, "platform_on_leave", 0)
Class.prop(CharacterBody3D, "platform_floor_layers", Physics3D.UINT32_MAX)
Class.prop(CharacterBody3D, "platform_wall_layers", 0)
Class.prop(CharacterBody3D, "safe_margin", 0.001)

function CharacterBody3D.__init(self)
	self._floor, self._wall, self._ceiling = false, false, false
	self._floorNormal, self._wallNormal, self._ceilingNormal = ZERO, ZERO, ZERO
	self._platform = nil -- handle of the body it stands on or is pushed by
	self._platformLayer = 0
	self._platformVelocity, self._platformAngular, self._platformCeiling = ZERO, ZERO, ZERO
	self._lastMotion, self._realVelocity = ZERO, ZERO
	self._previous = ZERO -- where it was before the last move_and_slide
	self._slides = {} -- the collisions of the last move_and_slide
end

function CharacterBody3D._enter_native(self)
	PhysicsBody3D._enter_native(self)
	self._floor, self._wall, self._ceiling = false, false, false
	self._platform = nil
	self._platformVelocity, self._platformAngular = ZERO, ZERO
	self._slides = {}
end

local function setPlatform(self, c)
	self._platform = c.collider
	self._platformLayer = c.collider.layer
	self._platformVelocity, self._platformAngular = c.collider_velocity, c.collider_angular_velocity
end

-- Sorts the collisions of a move into floor, ceiling and wall. What was hit becomes the state of
-- the body for the kinds in `floors` and `others`. Returns what this move hit.
local function classify(self, result, floors: boolean, others: boolean): (boolean, boolean, boolean)
	local floor, wall, ceiling = false, false, false
	local wallDepth, floorDepth = -1, -1
	local wasOnWall, wallBefore = self._wall, self._wallNormal
	local walls, sum, last = 0, ZERO, ZERO
	local up = self.up_direction
	local steepest = self.floor_max_angle + ANGLE_THRESHOLD
	local grounded = self.motion_mode == GROUNDED
	local collisions = result.collisions
	for i = #collisions, 1, -1 do
		local c = collisions[i]
		local normal = c.normal
		if grounded and angleTo(normal, up) <= steepest then
			floor = true
			if floors and c.depth > floorDepth then
				self._floor = true
				self._floorNormal = normal
				floorDepth = c.depth
				setPlatform(self, c)
			end
		elseif grounded and angleTo(normal, -up) <= steepest then
			ceiling = true
			if others then
				self._platformCeiling = c.collider_velocity
				self._ceilingNormal = normal
				self._ceiling = true
			end
		else
			wall = true
			if others and c.depth > wallDepth then
				self._wall = true
				wallDepth = c.depth
				self._wallNormal = normal
				-- Another character does not carry this one along.
				local owner = c.collider.owner
				if not (alive(owner) and owner:is_class("CharacterBody3D")) then
					setPlatform(self, c)
				end
			end
			if not isEqualApprox(normal, last) then
				last = normal
				sum += normal
				walls += 1
			end
		end
	end
	-- Between walls that lean against each other it stands as on a floor.
	if walls > 1 and not floor and grounded then
		sum = normalized(sum)
		if angleTo(sum, up) <= steepest then
			floor, wall = true, false
			if floors then
				self._floor = true
				self._floorNormal = sum
			end
			if others then
				self._wall, self._wallNormal = wasOnWall, wallBefore
			end
		end
	end
	return floor, wall, ceiling
end

local function snapOptions(self)
	return {
		margin = self.safe_margin, recovery = true, max_collisions = SNAP_COLLISIONS, separation_rays = true,
	}
end

-- Puts it on a floor that is no further below than the snap length; the new place.
local function snap(self, at)
	if self._floor then
		return at
	end
	local up, margin = self.up_direction, self.safe_margin
	local result, collided = attempt(self, at, -up * max(self.floor_snap_length, margin), snapOptions(self), false)
	if collided and classify(self, result, true, false) and magnitude(result.travel) > margin then
		-- Only along the up axis: being freed from what it touches may have moved it aside.
		return newTransform(at.basis, at.origin + up * dot(up, result.travel))
	end
	return at
end

local function wouldSnap(self, at, wasOnFloor: boolean, facingUp: boolean): boolean
	if self._floor or not wasOnFloor or facingUp then
		return false
	end
	local length = max(self.floor_snap_length, self.safe_margin)
	local result, collided = attempt(self, at, -self.up_direction * length, snapOptions(self), false)
	return collided and (classify(self, result, false, false))
end

local function moveGrounded(self, at, delta: number, wasOnFloor: boolean)
	local up, margin = self.up_direction, self.safe_margin
	local basis = at.basis
	local motion = self.velocity * delta
	local level = slide(motion, up) -- the part of the motion that was asked for along the floor
	local floorBefore = self._floorNormal

	self._platform = nil
	self._platformVelocity, self._platformAngular, self._platformCeiling = ZERO, ZERO, ZERO
	self._floorNormal, self._wallNormal, self._ceilingNormal = ZERO, ZERO, ZERO

	-- The first attempt does not slide, which keeps motion on a floor stable, unless it is to
	-- slide down slopes.
	local sliding = not self.floor_stop_on_slope
	-- Constant speed can be applied only the first time sliding is enabled.
	local canKeepSpeed = sliding
	local pushedDown = false -- by a ceiling that moves
	local first = true
	local facingUp = dot(self.velocity, up) > 0
	local total = ZERO

	for _ = 1, self.max_slides do
		local options = { margin = margin, recovery = true, max_collisions = MOVE_COLLISIONS }
		local result, collided = attempt(self, at, motion, options, not sliding)
		local travel = result.travel
		at = newTransform(basis, at.origin + travel)
		self._lastMotion = travel

		if collided then
			table.insert(self._slides, result)
			local wasOnWall = self._wall
			local _, hitWall, hitCeiling = classify(self, result, true, true)

			-- A ceiling that comes down gives at least its own speed.
			local ceilingVelocity = self._platformCeiling
			if self._ceiling and ceilingVelocity ~= ZERO and dot(ceilingVelocity, up) < 0 then
				if not self.slide_on_ceiling or dot(motion, up) < 0 or magnitude(self._ceilingNormal + up) < 0.01 then
					pushedDown = true
					local down = up * dot(up, ceilingVelocity)
					local own = up * dot(up, self.velocity)
					if dot(own, up) > 0 or dot(down, down) > dot(own, own) then
						self.velocity = down + slide(self.velocity, up)
					end
				end
			end

			if self._floor and self.floor_stop_on_slope and magnitude(normalized(self.velocity) + up) < 0.01 then
				if magnitude(travel) <= margin + CMP_EPSILON then
					at = newTransform(basis, at.origin - travel)
				end
				self.velocity, self._lastMotion = ZERO, ZERO
				break
			end

			local remainder = result.remainder
			if isZeroApprox(remainder) then
				break
			end

			local slides = true
			if hitWall and dot(level, self._wallNormal) <= 0 then
				local wallNormal = self._wallNormal
				-- Keep on the floor instead of climbing the wall.
				if self.floor_block_on_wall then
					local ahead = normalized(slide(motion, up))
					local forward = normalized(slide(wallNormal, up))
					-- Not along the wall: that motion goes on.
					if angleOf(-dot(forward, ahead)) < 0.5 * math.pi then
						slides = false
						if wasOnFloor and not facingUp then
							-- Take the motion back.
							local length = magnitude(travel)
							if length <= margin + CMP_EPSILON then
								at = newTransform(basis, at.origin - travel)
								travel = ZERO
							elseif length < min(0.1, margin * 20) then
								-- After a larger movement it could no longer reach the wall.
								at = newTransform(basis, at.origin - slide(travel, up))
								motion = slide(motion, up)
								travel = ZERO
							else
								travel = slide(travel, up)
								motion = remainder
							end
							-- Is it on the ground? It may have climbed the wall a little.
							at = snap(self, at)
						else
							motion = remainder
						end
						-- Only sideways from here on.
						motion = slide(motion, forward)
						if facingUp then
							-- Upwards as before, and across as the slope of the wall lets it.
							local along = slide(self.velocity, result.collisions[1].normal)
							self.velocity = up * dot(up, self.velocity) + slide(along, up)
						else
							self.velocity = slide(self.velocity, forward)
						end
						if wasOnFloor and not facingUp and dot(motion, up) > 0 then
							-- Along the corner between the wall and the floor it was on.
							local side = cross(floorBefore, wallNormal)
							if side ~= ZERO then
								motion = side * dot(motion, side)
							end
						end
						-- A second wall stops it, unless it slides down or jumps.
						local stop = wasOnWall and not facingUp
						if not self._floor and dot(motion, up) < 0 then
							local down = slide(motion, wallNormal)
							if dot(down, up) < 0 then
								stop = false
								motion = down
							end
						end
						if stop then
							motion = ZERO
							self.velocity = ZERO
						end
					end
				end
				-- Straight at a wall it does not slide along it.
				if wasOnFloor and self.wall_min_slide_angle > 0 then
					local forward = normalized(slide(self._wallNormal, up))
					if angleOf(-dot(forward, normalized(level))) < self.wall_min_slide_angle then
						motion = up * dot(motion, up)
						self.velocity = up * dot(self.velocity, up)
						slides = false
					end
				end
			end

			if slides then
				if (sliding or not self._floor) and (not self._ceiling or self.slide_on_ceiling or not facingUp) and not pushedDown then
					local normal = result.collisions[1].normal
					local along = slide(remainder, normal)
					if self._floor and not self._wall and not isZeroApprox(level) then
						-- Up or down the slope, in the direction it was going in.
						along = normalized(cross(cross(up, remainder), self._floorNormal)) * magnitude(along)
					end
					motion = if dot(along, self.velocity) > 0 then along else ZERO
					if self.slide_on_ceiling and hitCeiling then
						if facingUp then
							self.velocity = slide(self.velocity, normal)
						else
							self.velocity = up * dot(up, self.velocity)
						end
					end
				else
					motion = remainder
					if hitCeiling and not self.slide_on_ceiling and facingUp then
						self.velocity = slide(self.velocity, up)
						motion = slide(motion, up)
					end
				end
			end

			total += travel
			if wasOnFloor and self.floor_constant_speed and canKeepSpeed and self._floor and not isZeroApprox(motion) then
				motion = normalized(motion) * max(0, magnitude(level) - magnitude(slide(total, up)))
			end
		elseif self.floor_constant_speed and first and wouldSnap(self, at, wasOnFloor, facingUp) then
			-- Going down a slope it leaves the floor and does not collide: along the slope instead.
			canKeepSpeed = false
			sliding = true
			at = newTransform(basis, at.origin - travel)
			motion = normalized(cross(cross(up, motion), floorBefore)) * magnitude(level)
			collided = true
		end

		if not collided or isZeroApprox(motion) then
			break
		end
		canKeepSpeed = not canKeepSpeed and not sliding
		sliding = true
		first = false
	end

	if wasOnFloor and not facingUp then
		at = snap(self, at)
	end
	-- Gravity does not add up on the ground.
	if self._floor and not facingUp then
		self.velocity = slide(self.velocity, up)
	end
	return at
end

local function moveFloating(self, at, delta: number)
	local margin, basis = self.safe_margin, at.basis
	local motion = self.velocity * delta
	self._platform = nil
	self._floorNormal = ZERO
	self._platformVelocity, self._platformAngular = ZERO, ZERO

	local first = true
	for _ = 1, self.max_slides do
		local options = { margin = margin, recovery = true, max_collisions = 1 }
		local result, collided = attempt(self, at, motion, options, false)
		local travel = result.travel
		at = newTransform(basis, at.origin + travel)
		self._lastMotion = travel
		if not collided then
			break
		end
		table.insert(self._slides, result)
		classify(self, result, true, true)
		local remainder, wallNormal = result.remainder, self._wallNormal
		if isZeroApprox(remainder) then
			break
		end
		local least = self.wall_min_slide_angle
		if least ~= 0 and angleOf(-dot(wallNormal, normalized(self.velocity))) < least + ANGLE_THRESHOLD then
			motion = ZERO
			if magnitude(travel) < margin + CMP_EPSILON then
				at = newTransform(basis, at.origin - travel)
			end
		elseif first then
			motion = normalized(slide(remainder, wallNormal)) * (magnitude(motion) - magnitude(travel))
		else
			motion = slide(remainder, wallNormal)
		end
		if dot(motion, self.velocity) <= 0 or isZeroApprox(motion) then
			break
		end
		first = false
	end
	return at
end

function CharacterBody3D.move_and_slide(self): boolean
	local tree = self._tree
	if tree == nil then
		fail('Condition "!is_inside_tree()" is true. Returning: false')
		return false
	end
	local delta = if tree._inPhysics then tree._physicsDelta else tree._processDelta or tree._physicsDelta
	local locks = self._handle.locks or 0
	if band(locks, 7) ~= 0 then
		self.velocity = PhysicsBody3D._without_locked(self, self.velocity)
	end
	local start = globalTransform(self)
	local at = start
	self._previous = at.origin

	-- What it stands on moves: with the velocity of now, not of when it was touched.
	local carried = self._platformVelocity
	local platform = self._platform
	if (self._floor or self._wall) and platform then
		local layers = if self._floor then self.platform_floor_layers else self.platform_wall_layers
		if band(layers, self._platformLayer) == 0 then
			carried = ZERO
		elseif platform.alive and server.object_get_space(platform) then
			local linear, angular = server.body_get_velocity(platform)
			carried = linear
			if angular ~= ZERO then
				local arm = at.origin - server.object_get_transform(platform).origin
				carried += cross(angular, arm - server.body_get_mass_state(platform).center_of_mass)
			end
		else
			carried = ZERO
			self._platform = nil
		end
	end

	self._slides = {}
	local wasOnFloor = self._floor
	self._floor, self._wall, self._ceiling = false, false, false
	self._lastMotion = ZERO

	if not isZeroApprox(carried) then
		local options = { margin = self.safe_margin, recovery = true, max_collisions = 1 }
		if self._platform then
			options.exclude = { [self._platform] = true }
		end
		local result, collided = attempt(self, at, carried * delta, options, false)
		at = newTransform(at.basis, at.origin + result.travel)
		if collided then
			table.insert(self._slides, result)
			classify(self, result, true, true)
		end
	end

	if self.motion_mode == GROUNDED then
		at = moveGrounded(self, at, delta, wasOnFloor)
	else
		at = moveFloating(self, at, delta)
	end
	if at.origin ~= start.origin then
		setGlobal(self, at)
	end
	self._realVelocity = (at.origin - self._previous) / delta

	-- It keeps the velocity of what it has just left.
	local leave = self.platform_on_leave
	if leave ~= DO_NOTHING and not self._floor and not self._wall then
		local up = self.up_direction
		if leave == ADD_UPWARD_VELOCITY and dot(carried, up) < 0 then
			carried = slide(carried, up)
		end
		self.velocity += carried
	end
	return #self._slides > 0
end

function CharacterBody3D.apply_floor_snap(self)
	local at = globalTransform(self)
	local there = snap(self, at)
	if there ~= at then
		setGlobal(self, there)
	end
end

function CharacterBody3D.is_on_floor(self): boolean
	return self._floor
end

function CharacterBody3D.is_on_floor_only(self): boolean
	return self._floor and not self._wall and not self._ceiling
end

function CharacterBody3D.is_on_wall(self): boolean
	return self._wall
end

function CharacterBody3D.is_on_wall_only(self): boolean
	return self._wall and not self._floor and not self._ceiling
end

function CharacterBody3D.is_on_ceiling(self): boolean
	return self._ceiling
end

function CharacterBody3D.is_on_ceiling_only(self): boolean
	return self._ceiling and not self._floor and not self._wall
end

function CharacterBody3D.get_floor_normal(self)
	return self._floorNormal
end

function CharacterBody3D.get_wall_normal(self)
	return self._wallNormal
end

function CharacterBody3D.get_last_motion(self)
	return self._lastMotion
end

function CharacterBody3D.get_position_delta(self)
	return globalTransform(self).origin - self._previous
end

function CharacterBody3D.get_real_velocity(self)
	return self._realVelocity
end

function CharacterBody3D.get_floor_angle(self, up): number
	if up == ZERO then
		fail('Condition "p_up_direction == Vector3()" is true. Returning: 0')
		return 0
	end
	return angleTo(self._floorNormal, up or vcreate(0, 1, 0))
end

function CharacterBody3D.get_platform_velocity(self)
	return self._platformVelocity
end

function CharacterBody3D.get_platform_angular_velocity(self)
	return self._platformAngular
end

function CharacterBody3D.get_slide_collision_count(self): number
	return #self._slides
end

function CharacterBody3D.get_slide_collision(self, i: number)
	local result = self._slides[i + 1]
	if result == nil then
		fail(`Index p_bounce = {i} is out of bounds (motion_results.size() = {#self._slides}).`)
		return nil
	end
	return Physics3D.newCollision(self, result)
end

function CharacterBody3D.get_last_slide_collision(self)
	local count = #self._slides
	return if count > 0 then CharacterBody3D.get_slide_collision(self, count - 1) else nil
end

-- Not Godot's: for a port's own motion on a platform's physics (physics3d/Walker.luau).
CharacterBody3D._drive = Walker.drive

return { CharacterBody3D = CharacterBody3D }
