--!nonstrict
-- Godot's joints as Roblox's constraints, for Physics.luau. The frames of a joint are
-- Attachments, whose x axis is what every constraint turns round or slides along.
--
-- A 6dof joint is a ball socket when none of its three directions is free, and nothing holds
-- otherwise: Roblox has no constraint with six limits. Springs, softness and bias aren't used.

local PhysicsJoints = {}

-- Whether a hinge of Roblox counts its angle the way Godot does (A against B).
local HINGE_SIGN = -1

local deg, clamp, max, abs = math.deg, math.clamp, math.max, math.abs

-- x along Godot's z, for a hinge.
local ROUND_Z = CFrame.fromMatrix(Vector3.zero, Vector3.zAxis, Vector3.xAxis, Vector3.yAxis)

local make = {}

function make.pin(_params)
	return Instance.new("BallSocketConstraint")
end

-- A limit that is the same both ways, in degrees; nil when there is none.
local function span(value: number?): number?
	if value == nil or value >= math.pi then
		return nil
	end
	return clamp(deg(value), 0, 180)
end

local function socket(swing: number?, twistLow: number?, twistHigh: number?)
	local joint = Instance.new("BallSocketConstraint")
	if swing then
		joint.LimitsEnabled = true
		joint.UpperAngle = swing
		if twistLow and twistHigh then
			joint.TwistLimitsEnabled = true
			joint.TwistLowerAngle, joint.TwistUpperAngle = twistLow, twistHigh
		end
	end
	return joint
end

function make.cone_twist(params)
	local twist = span(params.twist_span)
	return socket(span(params.swing_span) or 180, twist and -twist, twist)
end

function make.hinge(params, scale: number)
	local joint = Instance.new("HingeConstraint")
	if params["angular_limit/enable"] then
		local a, b = deg(params["angular_limit/lower"]) * HINGE_SIGN, deg(params["angular_limit/upper"]) * HINGE_SIGN
		joint.LimitsEnabled = true
		joint.LowerAngle, joint.UpperAngle = math.min(a, b), max(a, b)
	end
	if params["motor/enable"] then
		joint.ActuatorType = Enum.ActuatorType.Motor
		joint.AngularVelocity = params["motor/target_velocity"] * HINGE_SIGN
		-- (an impulse a step, as a torque)
		joint.MotorMaxTorque = params["motor/max_impulse"] * 60 * scale * scale
	end
	return joint, ROUND_Z
end

function make.slider(params, scale: number)
	local joint = Instance.new("PrismaticConstraint")
	local low, high = params["linear_limit/lower_distance"], params["linear_limit/upper_distance"]
	if low <= high then
		joint.LimitsEnabled = true
		joint.LowerLimit, joint.UpperLimit = low * scale, high * scale
	end
	return joint
end

make["6dof"] = function(params, scale: number)
	for _, axis in { "x", "y", "z" } do
		local low, high = params[`linear_limit_{axis}/lower_distance`], params[`linear_limit_{axis}/upper_distance`]
		if not params[`linear_limit_{axis}/enabled`] or low > high then
			return nil
		end
	end
	local function range(axis: string): (number, number)
		local low, high = params[`angular_limit_{axis}/lower_angle`], params[`angular_limit_{axis}/upper_angle`]
		if not params[`angular_limit_{axis}/enabled`] or low > high then
			return -180, 180
		end
		return deg(low), deg(high)
	end
	local yLow, yHigh = range("y")
	local zLow, zHigh = range("z")
	local xLow, xHigh = range("x")
	-- A cone as wide as the widest of the two ranges across it.
	local swing = clamp(max(abs(yLow), abs(yHigh), abs(zLow), abs(zHigh)), 0, 180)
	return socket(swing, -xHigh, -xLow)
end

-- The constraint between two parts, in the parts' own frames; nil when Roblox has none for it.
function PhysicsJoints.make(kind: string, partA: BasePart, frameA: CFrame, partB: BasePart, frameB: CFrame, params, scale: number)
	local joint, turn = make[kind](params, scale)
	if joint == nil then
		return nil
	end
	local a, b = Instance.new("Attachment"), Instance.new("Attachment")
	a.CFrame, b.CFrame = if turn then frameA * turn else frameA, if turn then frameB * turn else frameB
	a.Parent, b.Parent = partA, partB
	joint.Attachment0, joint.Attachment1 = a, b
	joint.Parent = partA
	return {
		destroy = function()
			joint:Destroy()
			a:Destroy()
			b:Destroy()
		end,
	}
end

return PhysicsJoints
