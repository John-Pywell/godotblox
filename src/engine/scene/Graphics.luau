--!nonstrict
--!native
local Class = require("../core/Class")
local Resource = require("./Object").Resource
local Loader = require("./ResourceLoader")
local Hooks = require("../core/Hooks")
local Shader = Class.native("Shader", Resource)
local Graphics = {
	materials = require("./graphics/Materials"),
	skies = require("./graphics/Skies"),
	images = require("./graphics/Image"),
	gradients = require("./graphics/Gradients"),
	layered = require("./graphics/LayeredTextures"),
	sprites = require("./graphics/AnimatedSprite"),
	lines = require("./graphics/Lines"),
}
-- Scene materials share the same quad interface on screen and in render targets.
local Renderer = require("../render/Renderer")
local floor = math.floor

-- A material handler that draws every textured quad of an item through `draw`:
--   draw(h, item, tex, x, y, w, d, sx, sy, sw, sh, flipX, flipY)
-- with the material in h.mat and the renderer in h.R (R:texture_rgba, R:push, R:pop, ...).
-- This is how a game ports a shader: Hooks.shaders[path] = Graphics.shaderHandler(draw).
local function handler(draw)
	return {begin=function(h,_,mat,R) h.mat,h.R=mat,R end,texture=draw}
end
Graphics.shaderHandler = handler
-- Handlers for two shaders that need no code: `plain` draws the item as if it had none,
-- `nothing` draws nothing of its rectangles and textures. A handler of one's own that is to
-- draw rectangles (a ColorRect that a shader paints) has `rect(h, item, x, y, w, d, color)`.
Graphics.plain = {}
Graphics.nothing = {texture=function() end, rect=function() end}

-- A handler for a shader that rewrites pixels: `gen(mat, src, rx, ry, w, h, t, buf, rowStart,
-- rowEnd)` fills rows of an RGBA buffer for the source region at time `t`, `keyFn(mat)` names
-- the shader parameters it depends on, `step` is the time between two versions of the picture
-- and `rowsPerChunk` how many rows are made before the time budget is looked at again.
-- One cached image is kept per (source region, shader parameters); its pixel updates are spread
-- over frames within a small per-frame budget so animated shaders never spike a frame.
local shaderBudgetTime, shaderBudgetSpent = -1, 0
local SHADER_BUDGET = 0.0005
local function frameShader(step, name, keyFn, gen, rowsPerChunk)
	return handler(function(h,_,tex,x,y,w,d,sx,sy,sw,sh,fx,fy)
		local R = h.R
		local src, ox, oy = Renderer.resolveSource(tex, sx, sy)
		if src == nil or (src.tex and not src.tex.ready) or sw <= 0 or sh <= 0 then
			return R:texture(tex,x,y,w,d,sx,sy,sw,sh,fx,fy)
		end
		local rx, ry, rw, rh = floor(ox), floor(oy), floor(sw), floor(sh)
		local t = floor(R.time / step) * step
		local mat = h.mat
		local fe = Renderer.frame(src, rx, ry, rw, rh, 0)
		local vkey = `{name}:{keyFn(mat)}`
		local e
		e = Renderer.variant(fe, vkey, function()
			local buf = e._sbuf
			if not buf or buffer.len(buf) ~= math.max(1, rw * rh * 4) then
				buf = buffer.create(math.max(1, rw * rh * 4))
				e._sbuf = buf
			end
			e._st = t
			e._row = rh
			return gen(mat, src, rx, ry, rw, rh, t, buf, 0, rh)
		end)
		if shaderBudgetTime ~= R.time then
			shaderBudgetTime, shaderBudgetSpent = R.time, 0
		end
		if e.img and e._st ~= t and shaderBudgetSpent < SHADER_BUDGET then
			local Gfx = Renderer.gfx()
			if Gfx then
				local buf = e._sbuf
				if not buf or buffer.len(buf) ~= math.max(1, rw * rh * 4) then
					buf = buffer.create(math.max(1, rw * rh * 4))
					e._sbuf = buf
				end
				if e._targetT ~= t then
					e._targetT = t
					e._row = 0
				end
				local t0 = os.clock()
				while e._row < rh do
					local nextRow = math.min(rh, e._row + rowsPerChunk)
					gen(mat, src, rx, ry, rw, rh, t, buf, e._row, nextRow)
					e._row = nextRow
					if os.clock() - t0 + shaderBudgetSpent >= SHADER_BUDGET then break end
				end
				if e._row >= rh then
					Gfx.write(e.img, 0, 0, rw, rh, buf)
					e._st = t
					e.alpha = nil
					e.stamp = (e.stamp or 0) + 1
				end
				shaderBudgetSpent += os.clock() - t0
			end
		end
		-- the shaders write COLOR without reading it: the node's modulate is dropped as in Godot
		local pr, pg, pb, pa = R:set_modulate(1, 1, 1, 1)
		R:push(if fx then -w / rw else w / rw, 0, 0, if fy then -d / rh else d / rh, if fx then x + w else x, if fy then y + d else y)
		R:image(e, 0, 0)
		R:pop()
		R:set_modulate(pr, pg, pb, pa)
		return nil
	end)
end
Graphics.frameShader = frameShader

local canvasMaterial
-- CanvasItemMaterial: blend modes (mix needs nothing; particle animation is drawn by Particles)
local blends = {}
for mode, op in {[1] = 5, [2] = 6, [3] = 4} do -- add, sub, mul as SoftGfx ADD_RGB, SUB_RGB, MULTIPLY
	blends[mode] = {
		begin = function(_, _, _, R) R:blend(op) end,
		finish = function(_, _, _, R) R:blend(1) end,
	}
end
local plain = {}
function canvasMaterial(mat)
	if mat.__name ~= "CanvasItemMaterial" and not (mat.get_class and mat:get_class() == "CanvasItemMaterial") then
		return nil
	end
	return blends[mat.blend_mode or 0] or plain
end
function Graphics.setup()
	Renderer.resolveMaterial = function(mat)
		local shader = mat.shader
		if shader then
			local h = Hooks.shaders[shader.resource_path]
			if h then return h end
			-- shaders embedded in a scene are matched by their source
			local code = shader.code
			if type(code) == "string" then
				for marker, eh in Hooks.embeddedShaders do
					if string.find(code, marker, 1, true) then return eh end
				end
			end
			return nil
		end
		return canvasMaterial(mat)
	end
	Loader.registerExtension("gdshader", function(path)
		local shader = Class.instantiate(Shader)
		shader.resource_path = path
		return shader
	end)
end
return Graphics
