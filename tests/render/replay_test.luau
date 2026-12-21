--!nonstrict
-- What canvas items draw is recorded once and replayed: on a screen display (its quads are
-- counted before Roblox would draw them) an unchanged item runs no `_draw`, rasters no image
-- and allocates nothing.
local Headless = require("../../src/headless/Platform")
Headless.install(require("@lune/process").cwd)
Headless.setQuiet(true)
local Platform = require("../../src/engine/core/Platform")
local gfx = table.clone(Headless.enableRender())
local quads, writes = 0, 0
local firstX, firstR = 0, 0
function gfx.screen(w, h)
	return { screen = true, w = w, h = h }
end
function gfx.clear()
	quads = 0
end
function gfx.lights() end
function gfx.unlit() end
function gfx.quad(_, _, _, _, _, x, _, _, _, _, _, r)
	quads += 1
	if quads == 1 then
		firstX, firstR = x, r
	end
end
local write = gfx.write
function gfx.write(...)
	writes += 1
	return write(...)
end
Platform.render = gfx

local Main = require("../../src/engine/Main")
local Signal = require("../../src/engine/core/Signal")
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local T = require("../core/testkit")
local C = Class.byName
local V = vector.create
local errors = {}
Signal.setErrorHandler(function(err)
	table.insert(errors, tostring(err))
	print(err)
end)
local tree = Main.boot({ mainScene = "", autoloads = false })
local function step(n: number?)
	for _ = 1, n or 1 do
		Main.frame(1 / 60)
	end
end

local RED = Types.Color.new(1, 0, 0, 1)
local calls = 0
local offset = 0
local Probe = Class.define("Probe", C.Node2D)
function Probe._draw(self)
	calls += 1
	self:draw_rect(Types.Rect2.new(V(0, 0, 0), V(20, 10, 0)), RED)
	self:draw_circle(V(40, 10, 0), 8, RED)
	self:draw_line(V(0, 20, 0), V(30, 35, 0), RED, 3)
	self:draw_line(V(0, 40, 0), V(30, 50, 0), RED)
	local box = C.StyleBoxFlat.new()
	box:set_corner_radius_all(4)
	self:draw_style_box(box, Types.Rect2.new(V(60 + offset, 0, 0), V(30, 20, 0)))
	self:draw_colored_polygon(Array.from({ V(0, 60, 0), V(20, 60, 0), V(10, 80, 0) }), RED)
end

T.section("recorded once")
local probe = Class.instantiate(Probe)
probe:set_position(V(100, 100, 0))
tree.root:add_child(probe)
step(3)
T.eq(calls, 1, "one _draw")
T.eq(quads, 6, "a quad per command")
local images = writes
step(30)
T.eq(calls, 1, "no _draw while nothing changes")
T.eq(quads, 6, "drawn every frame")
T.eq(writes, images, "no image is made again")

T.section("moving and tinting")
probe:set_position(V(150, 100, 0))
probe:set_modulate(Types.Color.new(0.5, 1, 1, 1))
step()
T.eq(calls, 1, "moving does not draw again")
T.eq(writes, images, "nor make images again")
T.eq(firstX, 150, "but the picture moves")
T.eq(firstR, 0.5, "and is tinted")

T.section("queue_redraw")
probe:queue_redraw()
probe:queue_redraw()
step(2)
T.eq(calls, 2, "two calls make one redraw")
T.eq(writes, images, "the same shapes keep their images")
offset = 5
probe:queue_redraw()
step()
T.eq(writes, images, "a shape that only moved keeps its image")

T.section("visibility")
probe:hide()
step()
T.eq(quads, 0, "a hidden item draws nothing")
probe:show()
step()
T.eq(quads, 6, "and is back when shown")
T.eq(calls, 4, "with one redraw")

T.section("memory")
step(10)
collectgarbage("count")
local FRAMES, SAMPLES = 200, 10
local SLACK = 4 -- KB: less than one small table a frame
-- KB allocated in FRAMES frames. A collection that runs inside a frame hides what the frame
-- allocated, never the other way round, so the largest of several samples is the truest.
local function garbage(): number
	local most = 0
	for _ = 1, SAMPLES do
		local total, last = 0, gcinfo()
		for _ = 1, FRAMES do
			Main.frame(1 / 60)
			local now = gcinfo()
			total += math.max(0, now - last)
			last = now
		end
		most = math.max(most, total)
	end
	return most
end
local with = garbage()
probe:queue_free()
step(2)
local without = garbage()
T.ok(with <= without + SLACK, `an unchanged item allocates nothing per frame: {with} KB in {FRAMES} frames, {without} KB without it`)

T.eq(#errors, 0, "script errors")
T.finish("replay_test")
