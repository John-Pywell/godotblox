--!nonstrict
-- A driver of the 3D stage (engine/render3d/Stage.luau) that draws nothing and keeps what it
-- was told, for tests and for counting what a level needs.
--
--     local recorder = require("@headless/StageRecorder").new()
--     Stage.install(recorder.driver)
--     recorder.parts      { [part] = true }; part: source, container, look, alpha, shadow, density,
--                         shown, frame, size, tint, bones and rests (their frames and rest places)
--                         and of a panel region, glows, image, imageSize, pictures (how many it was told)
--     recorder.nozzles    { [part] = true } of what lets out particles: container, shown, frame, values,
--                         rate, pace, sent (all that were let out at once), cleared (how often)
--     recorder.lights     the same of lights: kind, container, values, frame
--     recorder.sources    { [source] = true } of what was built and not dropped
--     recorder.calls      { [function] = how often }; recorder.moves: parts moved in all
--     recorder.shownViews { [world3d] = {x, y, w, h, alpha} } that the interface showed
--     recorder.camera, recorder.environment, recorder.sun     as of the last frame

local Recorder = {}

function Recorder.new()
	local self = { parts = {}, nozzles = {}, lights = {}, sources = {}, cameras = {}, views = {}, shownViews = {}, calls = {}, moves = 0, files = {}, stages = {} }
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
	function driver.without(name: string, gone, covered)
		return { name = name, gone = gone, covered = covered }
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
		self.stages[world] = { world = world, main = main }
		return self.stages[world]
	end
	function driver.unstage(world)
		for part in self.parts do
			assert(part.container ~= self.stages[world], "something is left in it")
		end
		self.stages[world] = nil
	end
	function driver.part(source, container)
		assert(source.shape == nil or self.sources[source], "a part of a dropped source")
		local part = { source = source, container = container, shown = true }
		self.parts[part] = true
		return part
	end
	function driver.free(part)
		assert(self.parts[part] or self.nozzles[part], "freed twice")
		self.parts[part], self.nozzles[part] = nil, nil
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
			assert(self.parts[parts[i]] or self.nozzles[parts[i]], "moved a part that is gone")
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
	function driver.tint(part, color, alpha: number)
		part.tint, part.alpha = color, alpha
	end
	function driver.nozzle(container)
		local part = { container = container, shown = true, rate = 0, pace = 1, sent = 0, cleared = 0 }
		self.nozzles[part] = true
		return part
	end
	function driver.sprays(_look): boolean
		return not self.noSprays
	end
	function driver.spray(part, values)
		part.values = values
	end
	function driver.rate(part, count: number)
		part.rate = count
	end
	function driver.emit(part, count: number)
		assert(self.nozzles[part] and part.frame, "particles out of nowhere")
		part.sent += count
	end
	function driver.pace(part, factor: number)
		part.pace = factor
	end
	function driver.clear(part)
		part.cleared += 1
	end
	function driver.panel(container)
		local part = { container = container, shown = true, pictures = 0 }
		self.parts[part] = true
		return part
	end
	function driver.panelLook(part, look, alpha: number, region, glows: boolean)
		part.look, part.alpha, part.region, part.glows = look, alpha, region, glows
	end
	function driver.picture(part, image, w: number, h: number)
		part.image, part.imageSize = image, vector.create(w, h)
		part.pictures += 1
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
