--!nonstrict
-- Particles as Roblox's ParticleEmitters: the part of the driver of the 3D stage (World.luau) that
-- engine/render3d/Particles.luau uses. What a value means is said in engine/render3d/Stage.luau.
--
--     Emitters.add(driver, options)      options: {part() -> an unseen part, home(part, view),
--                                        file(texture) -> uri or nil}
--
-- What an emitter cannot do: a picture that scripts paint (it takes only assets), texels with sharp
-- edges, more than 30 frames of a sheet a second, a life of more than 20 seconds, or be seen in a
-- ViewportFrame.

local Emitters = {
	-- The pictures of a plain particle, both on every client: white all over, and a white disc.
	square = "rbxasset://textures/sky/white.png",
	disc = "rbxasset://textures/whiteCircle.png",
}

local THINNEST = 0.001 -- a part cannot be thinner (studs)
local LONGEST_LIFE = 20 -- seconds
local MOST_FRAMES = 30 -- of a sheet, a second
local WIDEST = 180 -- degrees to either side

local clamp, max, min, log = math.clamp, math.max, math.min, math.log

-- ParticleEmitter.Squash that makes the square of `Size` this much higher than wide, with the same
-- area: a Squash of 1 doubles the height and halves the width.
local function squashOf(tall: number): number
	return log(tall, 2) / 2
end

local function range(values)
	return NumberRange.new(min(values[1], values[2]), max(values[1], values[2]))
end

local function rgb(v): Color3
	return Color3.new(clamp(v.x, 0, 1), clamp(v.y, 0, 1), clamp(v.z, 0, 1))
end

function Emitters.add(driver, options)
	local emitters = setmetatable({}, { __mode = "k" }) -- part -> its emitter

	function driver.nozzle(view)
		local part = options.part()
		local emitter = Instance.new("ParticleEmitter")
		emitter.Enabled = false
		emitter.Rate = 0
		emitter.EmissionDirection = Enum.NormalId.Top
		emitter.Shape = Enum.ParticleEmitterShape.Box
		emitter.ShapeStyle = Enum.ParticleEmitterShapeStyle.Volume
		emitter.Parent = part
		emitters[part] = emitter
		options.home(part, view)
		return part
	end

	function driver.sprays(look): boolean
		return look.texture == nil or options.file(look.texture) ~= nil
	end

	function driver.spray(part, values)
		local emitter = emitters[part]
		local box = values.box
		part.Size = Vector3.new(max(box.x, THINNEST), max(box.y, THINNEST), max(box.z, THINNEST))
		emitter.Texture = if values.texture then options.file(values.texture) elseif values.round then Emitters.disc else Emitters.square
		emitter.Lifetime = NumberRange.new(min(values.lifetime[1], LONGEST_LIFE), min(values.lifetime[2], LONGEST_LIFE))
		emitter.Speed = range(values.speed)
		emitter.SpreadAngle = Vector2.new(min(values.spread[1], WIDEST), min(values.spread[2], WIDEST))
		local pull = values.acceleration
		emitter.Acceleration = Vector3.new(pull.x, pull.y, pull.z)
		emitter.Drag = values.drag / log(2) -- (Roblox: how often the speed is halved a second)
		emitter.Rotation = range(values.angle)
		emitter.RotSpeed = range(values.spin)
		emitter.LockedToPart = values.stays
		emitter.LightEmission = if values.add then 1 else 0
		emitter.LightInfluence = if values.lit then 1 else 0
		emitter.Orientation = if values.upright then Enum.ParticleOrientation.FacingCameraWorldUp else Enum.ParticleOrientation.FacingCamera

		local sizes, colors, clear = {}, {}, {}
		for i, key in values.sizes do
			sizes[i] = NumberSequenceKeypoint.new(key[1], key[2], min(key[3], key[2]))
		end
		for i, key in values.colors do
			colors[i] = ColorSequenceKeypoint.new(key[1], rgb(key[2]))
		end
		for i, key in values.alphas do
			clear[i] = NumberSequenceKeypoint.new(key[1], 1 - key[2])
		end
		emitter.Size = NumberSequence.new(sizes)
		emitter.Color = ColorSequence.new(colors)
		emitter.Transparency = NumberSequence.new(clear)
		emitter.Squash = NumberSequence.new(squashOf(values.tall))

		local frames = values.frames
		if frames then
			emitter.FlipbookLayout = Enum.ParticleFlipbookLayout.Custom
			emitter.FlipbookSizeX, emitter.FlipbookSizeY = frames.columns, frames.rows
			emitter.FlipbookMode = if frames.once then Enum.ParticleFlipbookMode.OneShot else Enum.ParticleFlipbookMode.Loop
			emitter.FlipbookFramerate = NumberRange.new(clamp(frames.rate[1], 0, MOST_FRAMES), clamp(frames.rate[2], 0, MOST_FRAMES))
			emitter.FlipbookStartRandom = frames.any
			emitter.FlipbookBlendFrames = false
		else
			emitter.FlipbookLayout = Enum.ParticleFlipbookLayout.None
		end
	end

	function driver.rate(part, count: number)
		local emitter = emitters[part]
		emitter.Rate = count
		emitter.Enabled = count > 0
	end

	function driver.emit(part, count: number)
		emitters[part]:Emit(count)
	end

	function driver.pace(part, factor: number)
		emitters[part].TimeScale = clamp(factor, 0, 1)
	end

	function driver.clear(part)
		emitters[part]:Clear()
	end
end

return Emitters
