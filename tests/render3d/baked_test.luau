--!nonstrict
-- Pictures in a mesh's second layout (src/engine/render3d/Baked.luau): which texels a surface covers and where
-- they are on its first texture, and how the stage draws a look that has one.
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local Recorder = require("../../src/headless/StageRecorder")
local T = require("../core/testkit")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Hooks = require("../../src/engine/core/Hooks")
local Array = require("../../src/engine/core/Array")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")
local Baked = require("../../src/engine/render3d/Baked")

local errors = {}
Signal.setErrorHandler(function(message, trace)
	table.insert(errors, tostring(message))
	print(message, trace)
end)
local recorder = Recorder.new()
Stage.install(recorder.driver)
local window = Main.boot({ autoloads = false, mainScene = "" }).root
local V = vector.create
local VERTEX, NORMAL, UV, UV2, INDEX, MAX = 0, 1, 4, 5, 12, 13

local function make(name: string)
	return Class.instantiate(Class.byName[name])
end

-- An upright square of 2 m by 1 m. Its first layout is the whole texture, its second one the left half.
local function square()
	local arrays = Array.new()
	arrays:resize(MAX)
	arrays[VERTEX] = Array.from({ V(0, 0, 0), V(2, 0, 0), V(2, 1, 0), V(0, 1, 0) })
	arrays[NORMAL] = Array.from({ V(0, 0, 1), V(0, 0, 1), V(0, 0, 1), V(0, 0, 1) })
	arrays[UV] = Array.from({ V(0, 1, 0), V(1, 1, 0), V(1, 0, 0), V(0, 0, 0) })
	arrays[UV2] = Array.from({ V(0, 1, 0), V(0.5, 1, 0), V(0.5, 0, 0), V(0, 0, 0) })
	arrays[INDEX] = Array.from({ 0, 2, 1, 0, 3, 2 })
	return arrays
end

T.section("the texels of a surface")
do
	local places, us, vs, count = Baked.texels(square(), 16, 8)
	local found = {}
	for i = 0, count - 1 do
		found[buffer.readu32(places, i * 4)] = V(buffer.readf32(us, i * 4), buffer.readf32(vs, i * 4), 0)
	end
	local all = true
	for y = 0, 7 do
		for x = 0, 7 do
			local at = found[y * 16 + x]
			all = all and at ~= nil and vector.magnitude(at - V((x + 0.5) / 8, (y + 0.5) / 8, 0)) < 1e-4
		end
	end
	T.ok(all, "each texel on it has the middle of its place on the first texture")
	T.ok(found[8] ~= nil, "and so does the row just past its edge")
	T.ok(found[9] == nil and found[15] == nil, "but none further off")
	T.eq(count, 72)
	local pauses = 0
	local co = coroutine.create(function()
		return Baked.texels(square(), 128, 64, function()
			pauses += 1
			coroutine.yield()
		end)
	end)
	local _, again, others, _, number
	repeat
		_, again, others, _, number = coroutine.resume(co)
	until coroutine.status(co) == "dead"
	places, us, _, count = Baked.texels(square(), 128, 64)
	T.eq(number, count, "the same with pauses")
	T.ok(buffer.tostring(again) == buffer.tostring(places) and buffer.tostring(others) == buffer.tostring(us))
	T.ok(pauses > 4, "several of them")
end

T.section("sizes and keys")
do
	local w, h = Baked.size(square(), 0.1)
	T.eq(w, 40, "2 m in half the picture, at 10 cm a texel")
	T.eq(h, 10)
	local other = square()
	T.eq(Baked.key(square()), Baked.key(other))
	other[VERTEX][1] = V(3, 0, 0)
	T.eq(Baked.key(square()), Baked.key(other), "the shape says nothing about the layouts")
	other[UV2][1] = V(0.6, 1, 0)
	T.ok(Baked.key(square()) ~= Baked.key(other))
	local flat = square()
	flat[UV2] = Array.from({ V(0, 0, 0), V(0, 0, 0), V(0, 0, 0), V(0, 0, 0) })
	w, h = Baked.size(flat, 0.1)
	T.eq(w * h, 1, "no layout")
	T.eq(select(4, Baked.texels(flat, 8, 8)), 0)
end

T.section("the pixels of a texture")
do
	local image = Class.byName.Image.create(4, 2, false, 5)
	image:set_pixel(1, 0, Types.Color.new(1, 0, 0, 1))
	local pixels, w, h = Baked.pixels(Class.byName.ImageTexture.create_from_image(image), function() end)
	T.eq(w, 4)
	T.eq(h, 2)
	T.eq(buffer.readu32(pixels, 4), 0xFF0000FF)
end

T.section("on the stage")
do
	local covered, washed = {}, false
	local bake = { cover = function(_self, arrays) table.insert(covered, arrays) end }
	local picture = Baked.texture(16, 8, function() end)
	T.eq(picture:get_width(), 16)
	Hooks.looks["res://dirt.gdshader"] = function(material, look)
		look.texture = picture
		if material:get_shader_parameter("dirty") and not washed then
			look.bake = bake
		end
	end
	local shader = make("Shader")
	shader.resource_path = "res://dirt.gdshader"
	local material = make("ShaderMaterial")
	material:set_shader(shader)
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, square())
	local node = make("MeshInstance3D")
	node:set_mesh(mesh)
	node:set_material_override(material)
	window:add_child(node)
	local function widest(): number
		Main.frame(1 / 60)
		local most = 0
		for part in recorder.parts do
			for _, uv in part.source.shape.uvs do
				most = math.max(most, uv.x)
			end
		end
		return most
	end
	T.eq(widest(), 1, "the first layout")
	T.eq(#covered, 0)
	material:set_shader_parameter("dirty", true)
	T.eq(widest(), 0.5, "the second one")
	T.ok(#covered > 0 and covered[1][UV2] ~= nil, "told which surface it covers")
	washed = true
	T.eq(widest(), 0.5, "the material hasn't changed")
	Stage.touch(material)
	T.eq(widest(), 1, "looked at anew")
	node:free()
	Main.frame(1 / 60)
end

T.section("a mesh whose corners are moved")
do
	local bend = { version = 1, rise = 1 }
	function bend.arrays(self, arrays)
		local out = table.clone(arrays)
		out[VERTEX] = Array.from({ V(0, 0, 0), V(2, 0, 0), V(2, 1 + self.rise, 0), V(0, 1, 0) })
		return out
	end
	Hooks.looks["res://bent.gdshader"] = function(_material, look)
		look.bend = bend
	end
	local shader = make("Shader")
	shader.resource_path = "res://bent.gdshader"
	local material = make("ShaderMaterial")
	material:set_shader(shader)
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, square())
	local node = make("MeshInstance3D")
	node:set_mesh(mesh)
	node:set_material_override(material)
	window:add_child(node)
	local function height(): number
		Main.frame(1 / 60)
		Main.frame(1 / 60)
		local count, tall = 0, 0
		for part in recorder.parts do
			count += 1
			tall = part.source.shape.size.y
			T.ok(part.source.shape.patient, "it may take its time")
		end
		T.eq(count, 1)
		return tall
	end
	T.eq(height(), 2)
	bend.rise = 2
	T.eq(height(), 2, "the same version")
	bend.version = 2
	Stage.touch(material)
	T.eq(height(), 3, "another one")
	T.eq(mesh:_arrays(0)[VERTEX][2].y, 1, "the mesh itself is as it was")
	node:free()
	Main.frame(1 / 60)
end

T.section("a picture that is a table of numbers")
do
	local Image, ImageTexture = Class.byName.Image, Class.byName.ImageTexture
	local bytes = buffer.create(32)
	buffer.writef32(bytes, 16, -2.5)
	local image = Image.create_from_data(2, 1, false, Image.FORMAT_RGBAF, bytes)
	local texture = ImageTexture.create_from_image(image)
	T.eq(buffer.readf32(texture._floats, 16), -2.5, "below 0 too")
	image:set_pixel(0, 0, Types.Color.new(1, 0, 0, 1))
	texture:update(image)
	T.ok(texture._floats == nil, "drawn on, it is a picture again")
end

T.eq(#errors, 0, "no script errors")
Stage.uninstall()
T.finish("baked_test")
