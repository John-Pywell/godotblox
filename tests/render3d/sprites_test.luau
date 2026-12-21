--!nonstrict
-- Sprite3D and AnimatedSprite3D: the rectangles that Godot makes (ref/sprite_ref.json, tests/make_refs.py), and
-- what of them the 3D stage shows.
-- Run from the toolkit root: tools/bin/lune run tests/render3d/sprites_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local kit = require("./kit")()
local T = require("../core/testkit")
local Types = require("../../src/engine/core/Types")
local V, Rect2, Color = vector.create, Types.Rect2, Types.Color
local make, add, frames, shown, near = kit.make, kit.add, kit.frames, kit.shown, kit.near
local recorder = kit.recorder
local ref = serde.decode("json", fs.readFile("tests/render3d/ref/sprite_ref.json"))

local Image = require("../../src/engine/core/Class").byName.Image
local function picture(w: number, h: number)
	return make("ImageTexture").create_from_image(Image.create(w, h, false, 5))
end
local image = picture(64, 32)
local atlas = make("AtlasTexture", { atlas = image, region = Rect2.new(8, 4, 20, 10) })
local rim = make("AtlasTexture", { atlas = image, region = Rect2.new(8, 4, 20, 10), margin = Rect2.new(3, 2, 10, 5) })

local function film()
	local reel = make("SpriteFrames")
	reel:add_frame("default", image)
	reel:add_frame("default", rim)
	return reel
end

T.section("the rectangles")
do
	local function same(list, numbers, name: string)
		local flat = {}
		for _, v in list do
			table.insert(flat, v.x)
			table.insert(flat, v.y)
			if #numbers % 3 == 0 and #list * 3 == #numbers then
				table.insert(flat, v.z)
			end
		end
		local off = if #flat == #numbers then 0 else math.huge
		for i, n in flat do
			off = math.max(off, math.abs(n - (numbers[i] or 0)))
		end
		T.ok(off < 2e-5, `{name} ({off})`)
	end
	local moved = V(5, 7, 0)
	local part = Rect2.new(8, 8, 24, 16)
	local made = {
		["plain"] = { texture = image },
		["moved"] = { texture = image, offset = moved, centered = false, pixel_size = 0.02 },
		["flipped"] = { texture = image, flip_h = true, flip_v = true },
		["flipped up"] = { texture = image, flip_v = true },
		["along x"] = { texture = image, axis = 0, offset = moved },
		["along y"] = { texture = image, axis = 1, offset = moved },
		["region"] = { texture = image, region_enabled = true, region_rect = part },
		["sheet of a region"] = { texture = image, region_enabled = true, region_rect = part, hframes = 2 },
		["sheet"] = { texture = image, hframes = 4, vframes = 2 },
		["atlas"] = { texture = atlas },
		["atlas with a rim"] = { texture = rim, offset = V(1, 1, 0) },
		["part of an atlas"] = { texture = rim, region_enabled = true, region_rect = Rect2.new(2, 1, 12, 9) },
		["billboard"] = { texture = image, billboard = 1, offset = moved },
		["billboard around y"] = { texture = image, billboard = 2, offset = moved },
		["film"] = {},
	}
	local nodes = {}
	for name, settings in made do
		local node = add(if name == "film" then "AnimatedSprite3D" else "Sprite3D", settings)
		nodes[name] = node
	end
	nodes.sheet:set_frame(6)
	nodes["sheet of a region"]:set_frame(1)
	nodes.film:set_sprite_frames(film())
	nodes.film:set_frame(1)
	frames(1)
	for name, node in nodes do
		local want = ref[name]
		local box, rect = node:get_aabb(), node:get_item_rect()
		same({ box.position, box.size }, want.box, name .. ": box")
		same({ rect.position, rect.size }, want.rect, name .. ": rect")
		local arrays = node:get_base():surface_get_arrays(0)
		local points, uvs, faces = {}, {}, {}
		for i = 0, 3 do
			points[i + 1], uvs[i + 1] = arrays[0][i], arrays[4][i]
		end
		same(points, want.points, name .. ": points")
		same(uvs, want.uvs, name .. ": texture coordinates")
		same({ arrays[1][0] }, want.normal, name .. ": normal")
		local list = node:generate_triangle_mesh():get_faces()
		for i = 0, list.n - 1 do
			faces[i + 1] = list[i]
		end
		same(faces, want.faces, name .. ": triangles")
	end
	local plain = make("Sprite3D")
	for name, value in ref.defaults do
		T.eq(plain[name], if type(value) == "number" then plain[name] + 0 * value else value, name)
		if type(value) == "number" then
			T.ok(near(plain[name], value, 1e-6), "default of " .. name)
		end
	end
	local node, turns = make("Sprite3D", { texture = image, hframes = 4, vframes = 3 }), {}
	node:set_frame(6)
	for _, change in { { "hframes", 5 }, { "hframes", 2 }, { "frame", 5 }, { "vframes", 2 }, { "hframes", 3 }, { "vframes", 1 }, { "frame", 2 }, { "hframes", 2 } } do
		node["set_" .. change[1]](node, change[2])
		table.insert(turns, node.frame)
	end
	T.eq(table.concat(turns, " "), table.concat(ref.turns, " "), "frames of a sheet with other columns")
end
kit.clean()

T.section("a sprite")
do
	local node = add("Sprite3D", { texture = image, position = V(1, 2, 3) })
	frames(1)
	T.eq(#shown(), 1)
	local part = shown()[1]
	T.ok(near(part.size, V(0.64, 0.32, 0) * kit.STUDS))
	T.ok(near(part.frame.position, V(1, 2, 3) * kit.STUDS))
	T.ok(part.look.texture == image and part.look.mode == "blend" and part.look.unshaded and part.look.doubleSided)
	node:set_modulate(Color.new(1, 0.5, 0, 0.5))
	frames(1)
	T.eq(shown()[1], part, "its colour needs no other part")
	T.ok(near(part.look.color, V(1, 0.5, 0)) and part.alpha == 0.5)
	local child = add("Sprite3D", { texture = atlas, modulate = Color.new(0.5, 1, 1, 1), position = V(5, 0, 0) }, node)
	frames(1)
	local function ofChild()
		return if shown()[1] == part then shown()[2] else shown()[1]
	end
	T.ok(near(ofChild().look.color, V(0.5, 0.5, 0)), "with the colour of the one above")
	T.ok(ofChild().look.texture == image, "the picture of the whole atlas")
	node:set_modulate(Color.new(0, 1, 1, 1))
	frames(1)
	T.ok(near(ofChild().look.color, V(0, 1, 1)), "which has changed")
	child:free()
	node:set_shaded(true)
	node:set_alpha_cut(1)
	node:set_double_sided(false)
	node:set_texture_filter(0)
	frames(1)
	local look = shown()[1].look
	T.ok(not look.unshaded and look.mode == "cut" and not look.doubleSided and look.nearest)
	node:set_draw_flag(0, false)
	frames(1)
	T.eq(shown()[1].look.mode, "solid", "not transparent")
	node:set_texture(nil)
	frames(1)
	T.eq(#shown(), 0)
	node:set_texture(picture(10, 10))
	frames(1)
	T.ok(near(shown()[1].size, V(0.1, 0.1, 0) * kit.STUDS))
	node:free()
	-- one that turns to the camera
	local camera = add("Camera3D")
	camera:make_current()
	camera:look_at_from_position(V(5, 0, 0), V(0, 0, 0))
	add("Sprite3D", { texture = image, billboard = 1, scale = V(2, 2, 2) })
	frames(1)
	T.ok(near(shown()[1].frame.back, V(1, 0, 0)))
	T.ok(near(shown()[1].size, V(1.28, 0.64, 0) * kit.STUDS), "as big as its node says")
end
kit.clean()

T.section("a film")
do
	recorder.slow = true
	local function finish()
		for source in recorder.sources do
			if not source.ready then
				source.ready = true
				require("../../src/engine/render3d/Stage").sourceReady(source)
			end
		end
	end
	local reel = film()
	reel:set_animation_speed("default", 10)
	local node = add("AnimatedSprite3D", { sprite_frames = reel })
	local seen = {}
	node:connect("frame_changed", function()
		table.insert(seen, node.frame)
	end)
	frames(1)
	T.eq(#shown(), 0, "its first picture is not made yet")
	finish()
	frames(1)
	T.eq(#shown(), 1)
	local first = shown()[1]
	node:play()
	frames(7)
	T.eq(node.frame, 1)
	T.eq(#shown(), 1)
	T.eq(shown()[1], first, "the old picture stays until there is the new one")
	finish()
	frames(1)
	T.eq(#shown(), 1)
	T.ok(near(shown()[1].size, V(0.2, 0.1, 0) * kit.STUDS))
	local built = recorder.calls.build
	frames(60)
	T.eq(recorder.calls.build, built, "each picture is made once")
	T.eq(table.concat(seen, " "), "1 0 1 0 1 0 1 0 1 0 1", "how it plays")
	T.eq(#shown(), 1)
	node:stop()
	frames(1)
	T.ok(node.frame == 0 and near(shown()[1].size, V(0.64, 0.32, 0) * kit.STUDS))
	-- one that cannot be made
	node:set_pixel_size(1)
	frames(1)
	T.eq(#shown(), 1)
	for source in recorder.sources do
		if not source.ready then
			source.empty = true
		end
	end
	finish()
	frames(1)
	T.eq(#shown(), 0, "nothing is shown of what cannot be made")
	-- it goes while its picture is made
	node:set_pixel_size(2)
	frames(1)
	recorder.slow = false
end
kit.clean()

T.section("the picture of a viewport")
do
	local view = add("SubViewport", { size = V(200, 100, 0) })
	local node = add("Sprite3D", { texture = view:get_texture() })
	frames(2)
	T.eq(#shown(), 1)
	T.ok(near(shown()[1].size, V(2, 1, 0) * kit.STUDS))
	T.ok(shown()[1].image ~= nil)
	view:set_size(V(100, 100, 0))
	frames(3)
	T.ok(near(shown()[1].size, V(1, 1, 0) * kit.STUDS), "its size has changed")
	node:free()
end
kit.clean()
kit.finish("sprites_test")
