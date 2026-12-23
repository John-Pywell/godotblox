--!nonstrict
-- Pictures laid on the 3D world: decals (src/engine/render3d/Decals.luau) and the pictures of
-- SubViewports (Panels.luau), with a driver that records.
local kit = require("./kit")()
local T = require("../core/testkit")
local Platform = require("../../src/engine/core/Platform")
local Types = require("../../src/engine/core/Types")
local Renderer = require("../../src/engine/render/Renderer")
local Panels = require("../../src/engine/render3d/Panels")
local V, Color, Transform3D, Basis, STUDS = vector.create, Types.Color, Types.Transform3D, Types.Basis, kit.STUDS
local make, add, frames, shown, near = kit.make, kit.add, kit.frames, kit.shown, kit.near
local recorder = kit.recorder
local warnings = {}
Platform.warn = function(text)
	table.insert(warnings, text)
end

local function paint(color)
	local image = make("Image").create(2, 2, false, 5)
	image:fill(color)
	return make("ImageTexture").create_from_image(image)
end
local function ground(tilt: number, height: number)
	local body = add("StaticBody3D", { transform = Transform3D.raw(Basis.from_euler(V(0, 0, tilt)), V(0, height, 0)) })
	add("CollisionShape3D", { shape = make("BoxShape3D", { size = V(20, 1, 20) }), position = V(0, -0.5, 0) }, body)
	return body
end

T.section("a decal")
do
	ground(0, 0.5)
	local decal = add("Decal", { size = V(2, 4, 3), position = V(1, 0, 2), modulate = Color.new(1, 0.5, 0, 0.5) })
	frames(2)
	T.eq(#shown(), 0, "without a picture there is nothing to see")
	decal:set_texture_albedo(paint(Color.new(1, 0, 0, 1)))
	frames(5)
	local part = shown()[1]
	T.eq(#shown(), 1)
	T.ok(near(part.size, V(2, 0, 3) * STUDS))
	T.ok(near(part.frame.position, V(1, 0.51, 2) * STUDS), "on what is there")
	T.ok(near(part.frame.up, V(0, 1, 0)) and near(part.frame.right, V(1, 0, 0)), "read from above")
	T.ok(near(part.alpha, 0.5 * (1 - 0.5 / 2) ^ 0.3), "it fades towards the end of the box")
	T.ok(near(part.tint, V(1, 0.5, 0)))
	local looks, moves = recorder.calls.look, recorder.moves
	decal:set_modulate(Color.new(1, 1, 1, 0.25))
	frames(1)
	T.eq(recorder.calls.look, looks, "another colour is told alone")
	T.ok(near(part.tint, V(1, 1, 1)))
	frames(5)
	moves = recorder.moves
	frames(5)
	T.eq(recorder.moves, moves, "what rests costs nothing")
	decal:set_position(V(1, 3, 2))
	frames(5)
	T.ok(near(part.frame.position, V(1, 3, 2) * STUDS, 0.05), "nothing in reach: in the middle of the box")
	decal:set_visible(false)
	frames(1)
	T.eq(#shown(), 0)
	kit.clean()

	ground(0.5, 0)
	add("Decal", { size = V(2, 4, 2), texture_albedo = paint(Color.new(1, 0, 0, 1)) })
	frames(5)
	part = shown()[1]
	T.ok(near(part.frame.up, V(-math.sin(0.5), math.cos(0.5), 0)), "tilted as what it lies on")
	T.ok(near(part.size.x, 2 / math.cos(0.5) * STUDS), "thrown along its own axis")
	kit.clean()
end

T.section("the picture of a viewport")
do
	local view = add("SubViewport", { size = V(64, 32, 0), render_target_update_mode = 1 })
	add("ColorRect", { color = Color.new(0, 1, 0, 1), size = V(64, 32, 0) }, view)
	local material = make("StandardMaterial3D", { albedo_texture = view:get_texture(), shading_mode = 0 })
	local node = add("MeshInstance3D", { mesh = make("QuadMesh", { size = V(2, 1, 0) }), material_override = material, position = V(0, 1, 0) })
	frames(3)
	local panel = shown()[1]
	T.eq(#shown(), 1, "the panel is all there is")
	T.ok(near(panel.size, V(2, 1, 0) * STUDS))
	T.ok(near(panel.frame.position, V(0, 1, 0) * STUDS))
	T.ok(near(panel.frame.back, V(0, 0, 1)) and near(panel.frame.up, V(0, 1, 0)), "upright, facing where the quad does")
	T.eq(table.concat(panel.region, " "), "0 0 1 1")
	T.eq(panel.imageSize, V(64, 32, 0))
	local pixels = Renderer.gfx().read(panel.image, 0, 0, 1, 1)
	T.eq(buffer.readu32(pixels, 0), 0xFF00FF00, "drawn")
	local pictures = panel.pictures
	frames(20)
	T.eq(panel.pictures, pictures, "a picture that stands still is not told again")
	view:set_render_target_update_mode(1)
	frames(2)
	T.eq(panel.pictures, pictures + 1)
	view:set_size(V(128, 32, 0))
	frames(2)
	T.eq(panel.imageSize, V(128, 32, 0))
	node:set_rotation(V(0, math.pi / 2, 0))
	frames(1)
	T.ok(near(panel.frame.back, V(1, 0, 0)))
	material:set_albedo_color(Color.new(0.5, 0.5, 0.5, 1))
	frames(1)
	T.ok(near(panel.look.color, V(0.5, 0.5, 0.5)))

	material:set_albedo_texture(nil)
	frames(1)
	T.eq(#shown(), 1)
	T.ok(shown()[1].source ~= nil, "the quad itself when it has the picture no more")
	material:set_emission_enabled(true)
	material:set_emission_texture(view:get_texture())
	frames(1)
	T.eq(#shown(), 1)
	T.eq(shown()[1].glows, true, "as its glow")

	material:set_emission_enabled(false)
	material:set_albedo_texture(view:get_texture())
	frames(2)
	local lit = shown()[1]
	T.eq(lit.glows, false)
	material:set_emission_enabled(true)
	frames(1)
	T.eq(#shown(), 1)
	T.eq(shown()[1], lit, "the same panel when it lights up")
	T.eq(lit.glows, "too", "lit, and shining with the same picture")
	material:set_albedo_texture(nil)

	-- one side of a box
	node:set_mesh(make("BoxMesh", { size = V(3, 1, 0.1) }))
	material:set_uv1_scale(V(3, 2, 1))
	frames(1)
	T.eq(#warnings, 0)
	T.eq(#shown(), 2, "the box, and the picture on it")
	local box = if shown()[1].source then shown()[1] else shown()[2]
	T.ok(box.look.glowTexture == nil, "the box is plain")
	-- a shape without a flat side that has the picture
	node:set_mesh(make("SphereMesh"))
	frames(1)
	T.eq(#shown(), 1)
	T.eq(#warnings, 1)
	kit.clean()
end

T.section("a viewport drawn once, before a picture of its has loaded")
do
	local gfx = Renderer.gfx()
	local held = { gfx.requestPixels, gfx.textureImage }
	gfx.requestPixels = function(tex)
		return tex.img
	end
	gfx.textureImage = gfx.requestPixels
	local picture = paint(Color.new(1, 0, 0, 1))
	local source = Renderer.resolveSource(picture, 0, 0)
	local loaded = source.img
	source.img, source.tex = nil, { ready = true, w = 2, h = 2 }
	local view = add("SubViewport", { size = V(2, 2, 0), render_target_update_mode = 1 })
	add("Sprite2D", { texture = picture, centered = false }, view)
	local material = make("StandardMaterial3D", { albedo_texture = view:get_texture(), shading_mode = 0 })
	add("MeshInstance3D", { mesh = make("QuadMesh", { size = V(1, 1, 0) }), material_override = material, position = V(0, 1, 0) })
	frames(5)
	local panel = shown()[1]
	T.ok(buffer.readu32(gfx.read(panel.image, 0, 0, 1, 1), 0) ~= 0xFF0000FF, "is without it")
	T.eq(view.render_target_update_mode, 0, "and says it is drawn")
	local pictures = panel.pictures
	frames(5)
	T.eq(panel.pictures, pictures, "it isn't drawn again for nothing")
	source.tex.img = loaded
	frames(2)
	T.eq(buffer.readu32(gfx.read(panel.image, 0, 0, 1, 1), 0), 0xFF0000FF, "is drawn again once it's there")
	pictures = panel.pictures
	frames(5)
	T.eq(panel.pictures, pictures, "once")
	gfx.requestPixels, gfx.textureImage = held[1], held[2]
	kit.clean()
end

T.section("how a picture lies on a surface")
do
	local look = { uvScale = V(1, 1, 1), uvOffset = V(0, 0, 0) }
	local face = Panels.faceOf(make("QuadMesh", { size = V(4, 2, 0) }):_arrays(0), 3, look)
	T.ok(face.whole and near(face.back, V(0, 0, 1)) and near(face.size, V(4, 2, 0)))
	face = Panels.faceOf(make("QuadMesh", { size = V(4, 2, 0) }):_arrays(0), 3, { uvScale = V(-0.5, 1, 1), uvOffset = V(1, 0, 0) })
	T.ok(near(face.right, V(1, 0, 0)))
	T.eq(table.concat(face.region, " "), "1 0 -0.5 1", "mirrored, one half of it")
	face = Panels.faceOf(make("PlaneMesh", { size = V(4, 2, 0) }):_arrays(0), 3, look)
	T.ok(near(face.back, V(0, 1, 0)) and near(face.up, V(0, 0, -1)))
	T.eq(Panels.faceOf(make("QuadMesh"):_arrays(0), 3, { uvScale = V(2, 1, 1), uvOffset = V(0, 0, 0) }), nil, "a picture that repeats")
end
kit.finish("surfaces_test")
