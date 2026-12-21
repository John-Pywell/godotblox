--!nonstrict
-- A driver of the 3D stage (engine/render3d/Stage.luau) that draws nothing and keeps what it
-- was told, for tests and for counting what a level needs.
--
--     local recorder = require("@headless/StageRecorder").new()
--     Stage.install(recorder.driver)
--     recorder.parts      { [part] = true }; part: source, container, look, alpha, shadow, density,
--                         shown, frame, size, bones and rests (their frames and rest places)
--     recorder.lights     the same of lights: kind, container, values, frame
--     recorder.sources    { [source] = true } of what was built and not dropped
--     recorder.calls      { [function] = how often }; recorder.moves: parts moved in all
--     recorder.shownViews { [world3d] = {x, y, w, h, alpha} } that the interface showed
--     recorder.camera, recorder.environment, recorder.sun     as of the last frame

local Recorder = {}

function Recorder.new()
	local self = { parts = {}, lights = {}, sources = {}, cameras = {}, views = {}, shownViews = {}, calls = {}, moves = 0, files = {} }
	local driver = {}
	self.driver = driver

	function driver.file(name: string)
		local source = self.files[name]
		if source == nil then
			source = { name = name }
			self.files[name] = source
		end
		return source
	end
	function driver.without(name: string, gone)
		return { name = name, gone = gone }
	end
	function driver.build(shape)
		local source = { shape = shape, ready = not self.slow }
		self.sources[source] = true
		return source
	end
	function driver.drop(source)
		assert(self.sources[source], "dropped twice")
		self.sources[source] = nil
	end
	function driver.stage(world, main: boolean)
		return { world = world, main = main }
	end
	function driver.part(source, container)
		assert(source.shape == nil or self.sources[source], "a part of a dropped source")
		local part = { source = source, container = container, shown = true }
		self.parts[part] = true
		return part
	end
	function driver.free(part)
		assert(self.parts[part], "freed twice")
		self.parts[part] = nil
	end
	function driver.show(part, on: boolean)
		part.shown = on
	end
	function driver.look(part, look, alpha: number, shadow: boolean, density: number)
		part.look, part.alpha, part.shadow, part.density = look, alpha, shadow, density
	end
	function driver.frame(position, right, up, back)
		return { position = position, right = right, up = up, back = back }
	end
	function driver.move(parts, frames, count: number)
		for i = 1, count do
			assert(self.parts[parts[i]], "moved a part that is gone")
			parts[i].frame = frames[i]
		end
		self.moves += count
	end
	function driver.pose(part, rests, frames, count: number)
		part.rests, part.bones = table.move(rests, 1, count, 1, {}), table.move(frames, 1, count, 1, {})
	end
	function driver.resize(part, size)
		part.size = size
	end
	function driver.light(kind: string, container)
		local light = { kind = kind, container = container }
		self.lights[light] = true
		return light
	end
	function driver.setLight(light, values)
		light.values = values
	end
	function driver.moveLight(light, frame)
		light.frame = frame
	end
	function driver.freeLight(light)
		self.lights[light] = nil
	end
	function driver.camera(world, camera, transform)
		self.cameras[world] = camera and { camera = camera, transform = transform }
	end
	function driver.environment(_world, environment, sun)
		self.environment, self.sun = environment, sun
	end
	function driver.view(world, x: number, y: number, w: number, h: number, alpha: number)
		self.views[world] = { x = x, y = y, w = w, h = h, alpha = alpha }
	end
	function driver.finish()
		self.shownViews, self.views = self.views, {}
	end

	for name, fn in driver do
		self.calls[name] = 0
		driver[name] = function(...)
			self.calls[name] += 1
			return fn(...)
		end
	end
	return self
end

return Recorder
