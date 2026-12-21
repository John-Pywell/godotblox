--!nonstrict
-- Unit tests for TileMap / TileSet / TileSetAtlasSource / TileData: cell API and Godot's ordering,
-- rendering (recording renderer), animation, culling, physics (fake Physics2D), duplicate().
-- Run from the toolkit root:  tools/bin/lune run tests/tilemap/tilemap_test.luau
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Signal = require("../../src/engine/core/Signal")
local Physics2D = require("../../src/engine/scene/Physics2D")
local T = require("../core/testkit")
local TexStub = require("./texstub")

local C = Class.byName
local V = vector.create
local FLIP_H, FLIP_V, TRANSPOSE = 4096, 8192, 16384

local errors = {}
Signal.setErrorHandler(function(msg)
	errors[#errors + 1] = tostring(msg)
end)

local function makeTree()
	local tree = C.SceneTree.new()
	local root = C.Window.new()
	root.name = "root"
	tree.root = root
	Classes.attach(tree, root)
	tree:_set_root(root)
	return tree, root
end

local function cellsOf(tm, layer)
	local out = {}
	local a = tm:get_used_cells(layer or 0)
	for i = 0, a.n - 1 do
		out[#out + 1] = a[i].x .. "," .. a[i].y
	end
	return table.concat(out, " ")
end

-- tile set: 64x64 texture, 16x32 regions; tiles (0,0) and (1,0); tile_size 16x16
local tex = TexStub.make("res://t.png", 64, 64)
local function makeTileSet()
	local ts = C.TileSet.new()
	local src = C.TileSetAtlasSource.new()
	src:set_texture(tex)
	src:set_texture_region_size(V(16, 32))
	src:create_tile(V(0, 0))
	src:create_tile(V(1, 0))
	local td = src:get_tile_data(V(0, 0), 0)
	td:set_texture_origin(V(2, 8))
	ts:add_source(src, 0)
	return ts, src
end

T.section("TileSet / atlas source basics")
do
	local ts, src = makeTileSet()
	T.eq(ts:get_source_count(), 1)
	T.eq(ts:get_source_id(0), 0)
	T.eq(src:get_tiles_count(), 2)
	T.eq(src:get_atlas_grid_size(), V(4, 2), "grid from texture size")
	local r = src:get_tile_texture_region(V(1, 0))
	T.eq(r.position, V(16, 0))
	T.eq(r.size, V(16, 32))
	-- tile outside the texture is refused
	local before = #errors
	src:create_tile(V(4, 0))
	T.eq(src:get_tiles_count(), 2, "no tile outside the atlas")
	T.ok(#errors > before, "error reported")
	-- tiles ids sorted by (x, y)
	src:create_tile(V(0, 1))
	T.eq(src:get_tile_id(1), V(0, 1), "tiles sorted by coords")
	T.eq(src:get_tile_at_coords(V(0, 1)), V(0, 1))
	-- alternatives
	local alt = src:create_alternative_tile(V(1, 0))
	T.eq(alt, 1)
	T.eq(src:get_alternative_tiles_count(V(1, 0)), 2)
	T.ok(src:has_alternative_tile(V(1, 0), 1 + FLIP_H), "transform bits ignored")
	-- _setprop keys in file order
	local s2 = C.TileSetAtlasSource.new()
	s2:set_texture(tex)
	T.ok(s2:_setprop("1:1/0", 0))
	T.ok(s2:_setprop("1:1/next_alternative_id", 5))
	T.ok(s2:_setprop("1:1/3", 3))
	T.ok(s2:_setprop("1:1/3/flip_h", true))
	T.ok(s2:_setprop("1:1/3/z_index", 2))
	T.ok(s2:get_tile_data(V(1, 1), 3).flip_h)
	T.eq(s2:get_tile_data(V(1, 1), 3).z_index, 2)
	T.eq(s2:get_next_alternative_tile_id(V(1, 1)), 5)
	T.no(s2:_setprop("texture_x", 1), "unknown key not handled")
	-- physics layers on TileSet and TileData resize
	ts:add_physics_layer()
	ts:set_physics_layer_collision_layer(0, 5)
	T.eq(ts:get_physics_layer_collision_layer(0), 5)
	T.eq(src:get_tile_data(V(0, 0), 0):get_collision_polygons_count(0), 0)
	local td = src:get_tile_data(V(0, 0), 0)
	td:add_collision_polygon(0)
	td:set_collision_polygon_points(0, 0, Array.from({ V(-8, -8), V(8, -8), V(8, 8), V(-8, 8) }, 4))
	T.eq(td:get_collision_polygons_count(0), 1)
	T.eq(td:get_collision_polygon_points(0, 0).n, 4)
	-- concave polygon is decomposed into convex pieces covering the same area
	td:add_collision_polygon(0)
	td:set_collision_polygon_points(0, 1, Array.from({ V(0, 0), V(10, 0), V(10, 10), V(5, 5), V(0, 10) }, 5))
	T.eq(td:get_collision_polygon_shapes_count(0, 1), 3, "concave -> 3 convex pieces, as Godot 4.5 decompose_polygon_in_convex gives")
end

T.section("cells: set / erase / order / pending erase")
do
	local ts = makeTileSet()
	local tm = C.TileMap.new()
	tm.tile_set = ts
	tm:set_cell(0, V(2, 0), 0, V(0, 0))
	tm:set_cell(0, V(0, 0), 0, V(1, 0))
	tm:set_cell(0, V(-1, 3), 0, V(1, 0), 0)
	T.eq(cellsOf(tm), "2,0 0,0 -1,3", "insertion order")
	T.eq(tm:get_cell_source_id(0, V(0, 0)), 0)
	T.eq(tm:get_cell_atlas_coords(0, V(0, 0)), V(1, 0))
	T.eq(tm:get_cell_alternative_tile(0, V(0, 0)), 0)
	T.eq(tm:get_cell_source_id(0, V(5, 5)), -1)
	T.eq(tm:get_cell_atlas_coords(0, V(5, 5)), V(-1, -1))
	T.eq(tm:get_cell_source_id(-1, V(0, 0)), 0, "negative layer index")
	T.eq(tm:get_cell_source_id(0, V(0.7, 0.2)), 0, "Vector2 coords truncate")
	local ur = tm:get_used_rect()
	T.eq(ur.position, V(-1, 0))
	T.eq(ur.size, V(4, 4))
	-- partially invalid set_cell erases
	tm:set_cell(0, V(-1, 3), 0)
	T.eq(cellsOf(tm), "2,0 0,0")
	-- erased then set again before the deferred cleanup: keeps its position
	tm:erase_cell(0, V(2, 0))
	T.eq(cellsOf(tm), "0,0")
	tm:set_cell(0, V(2, 0), 0, V(0, 0))
	T.eq(cellsOf(tm), "2,0 0,0", "position kept")
	T.eq(tm:get_used_rect().size, V(3, 1))
	-- in the tree, erases are cleaned at the deferred update
	local _tree, root = makeTree()
	root:add_child(tm)
	tm:erase_cell(0, V(2, 0))
	Signal.flushDeferred()
	tm:set_cell(0, V(2, 0), 0, V(0, 0))
	T.eq(cellsOf(tm), "0,0 2,0", "re-added at the end after cleanup")
	-- tile data
	T.eq(tm:get_cell_tile_data(0, V(2, 0)).texture_origin, V(2, 8))
	tm:set_cell(0, V(9, 9), 7, V(0, 0))
	local before = #errors
	T.eq(tm:get_cell_tile_data(0, V(9, 9)), nil, "missing source")
	T.ok(#errors >= before)
	-- conversions
	T.eq(tm:map_to_local(V(-3, 7)), V(-40, 120))
	T.eq(tm:local_to_map(V(15.99, 16)), V(0, 1))
	T.eq(tm:local_to_map(V(-0.01, -16.5)), V(-1, -2))
	-- layers
	tm:add_layer(-1)
	T.eq(tm:get_layers_count(), 2)
	tm:set_layer_z_index(1, 3)
	T.eq(tm:get_layer_z_index(1), 3)
	T.ok(tm:_setprop("layer_2/name", "x"), "layer auto-created")
	T.eq(tm:get_layers_count(), 3)
	T.eq(tm:get_layer_name(2), "x")
	tm:queue_free()
	Signal.flushDeferred()
end

T.section("tile_data decoding (format 3)")
do
	local ts = makeTileSet()
	local tm = C.TileMap.new()
	tm.tile_set = ts
	-- x=-2,y=1 -> (1 << 16) | 0xFFFE ; source 0, atlas (1,0), alt 0 -> 65536 ; atlas_y=0, alt=FLIP_H
	local t = { [0] = 65536 + 65534, 0 + 65536 * 1, 0 + 65536 * FLIP_H, 0, 0, 0 }
	t.n = 6
	T.ok(tm:_setprop("format", 2))
	T.ok(tm:_setprop("layer_0/tile_data", Array.wrap(t)))
	T.eq(cellsOf(tm), "-2,1 0,0")
	T.eq(tm:get_cell_atlas_coords(0, V(-2, 1)), V(1, 0))
	T.eq(tm:get_cell_alternative_tile(0, V(-2, 1)), FLIP_H)
	T.ok(tm:is_cell_flipped_h(0, V(-2, 1)))
	-- old formats are refused like Godot 4.5.1 does
	local before = #errors
	tm:_setprop("format", 1)
	tm:_setprop("layer_0/tile_data", Array.wrap({ [0] = 0, 0, 0, n = 3 }))
	T.ok(#errors > before, "format 1 refused")
	T.eq(cellsOf(tm), "-2,1 0,0", "data unchanged")
	tm:free()
end

-- recording renderer
local function recorder(clip)
	local R = { calls = {}, time = 0 }
	if clip then
		R.clip_x, R.clip_y, R.clip_w, R.clip_h = clip[1], clip[2], clip[3], clip[4]
	end
	function R.texture(self, t, x, y, w, h, sx, sy, sw, sh, fh, fv)
		self.calls[#self.calls + 1] = string.format("tex %g,%g %gx%g src %g,%g %gx%g%s%s", x, y, w, h, sx, sy, sw, sh, fh and " fh" or "", fv and " fv" or "")
	end
	function R.texture_c(self, t, x, y, w, h, sx, sy, sw, sh)
		self.calls[#self.calls + 1] = string.format("texc %g,%g %gx%g src %g,%g", x, y, w, h, sx, sy)
	end
	function R.push(self, a, b, c, d, x, y)
		self.calls[#self.calls + 1] = string.format("push %g %g %g %g %g %g", a, b, c, d, x, y)
	end
	function R.pop(self)
		self.calls[#self.calls + 1] = "pop"
	end
	return R
end

T.section("rendering: placement, origin, flips, transpose")
do
	local ts = makeTileSet()
	local tm = C.TileMap.new()
	tm.tile_set = ts
	tm:set_cell(0, V(0, 0), 0, V(0, 0), 0) -- origin (2, 8), region 16x32
	tm:set_cell(0, V(2, 0), 0, V(0, 0), TRANSPOSE)
	tm:set_cell(0, V(4, 0), 0, V(0, 0), FLIP_H)
	tm:set_cell(0, V(6, 0), 0, V(1, 0), FLIP_V)
	local R = recorder()
	tm:_draw_item(R)
	-- Godot compute_transformed_tile_dest_rect:
	--   (0,0): centre (8,8); pos = -(8,16) - (2,8) = (-10,-24)            -> rect (-2,-16) 16x32
	--   (2,0): centre (40,8); transposed size 32x16; pos = -(16,8) - (8,2) -> rect (16,-2) 32x16
	--   (4,0): centre (72,8); pos.x = -(-10 + 16) = -6                     -> rect (66,-16) flip_h
	--   (6,0): centre (104,8); origin 0: pos (-8,-16); pos.y = -(-16+32) = -16 -> rect (96,-8) flip_v
	T.eq(R.calls[1], "tex -2,-16 16x32 src 0,0 16x32")
	T.eq(R.calls[2], "push 0 1 1 0 0 0")
	T.eq(R.calls[3], "tex -2,16 16x32 src 0,0 16x32", "transposed: drawn in swapped space")
	T.eq(R.calls[4], "pop")
	T.eq(R.calls[5], "tex 66,-16 16x32 src 0,0 16x32 fh")
	T.eq(R.calls[6], "tex 96,-8 16x32 src 16,0 16x32 fv")
	-- exact union is (-2,-16)-(112,24); _get_rect is a conservative bound (cell bounds + overhang)
	local x, y, w, h = tm:_get_rect()
	T.ok(x <= -2 and y <= -16 and x + w >= 112 and y + h >= 24, "_get_rect covers all drawn tiles")
	T.ok(x >= -18 and x + w <= 130, "_get_rect is tight to a cell")
	tm:free()
end

T.section("rendering: prefetch an entire layer just outside the view")
do
	local ts, src = C.TileSet.new(), C.TileSetAtlasSource.new()
	src:set_texture(tex)
	src:set_texture_region_size(V(16,16))
	src:create_tile(V(0,0))
	ts:add_source(src,0)
	local tm = C.TileMap.new()
	tm.tile_set = ts
	tm:set_cell(0,V(19,0),0,V(0,0))
	local R = recorder()
	R.clip_x,R.clip_y,R.clip_w,R.clip_h = 0,0,256,128
	local requests = 0
	function R:is_screen() return true end
	function R:prefetch() requests += 1 return false end
	function R:prelight() end
	tm:_draw_item(R)
	T.eq(requests,1,"prefetch before the first cell enters the view")
	T.eq(#R.calls,0,"no offscreen drawing")
	R.clip_x = -128
	tm:_draw_item(R)
	T.eq(requests,1,"no distant prefetch")
	tm:free()
end

T.section("rendering: Godot draw order and culling")
do
	local ts = makeTileSet()
	local tm = C.TileMap.new()
	tm.tile_set = ts
	for _, c in { V(1, 0), V(0, 1), V(0, 0), V(20, 0), V(0, 20), V(20, 20) } do
		tm:set_cell(0, c, 0, V(1, 0))
	end
	local R = recorder()
	tm:_draw_item(R)
	-- quadrants by y then x descending: (1,0) (0,0) (1,1) (0,1); inside: x then y
	local xs = {}
	for i, call in R.calls do
		xs[i] = string.match(call, "^tex (%-?%d+),(%-?%d+)")
	end
	local order = {}
	for _, call in R.calls do
		local px, py = string.match(call, "^tex (%-?%d+),(%-?%d+)")
		order[#order + 1] = (tonumber(px) // 16) .. "," .. ((tonumber(py) + 8) // 16)
	end
	T.eq(table.concat(order, " "), "20,0 0,0 0,1 1,0 20,20 0,20", "Godot quadrant / cell order")
	local tv = tm._tiles_version
	tm:set_cell(0, V(3, 3), 0, V(1, 0))
	T.ok(tm._tiles_version ~= tv, "_tiles_version bumps on change")
	-- culling: only the cell (20, 0) area
	local R2 = recorder({ 20 * 16, 0, 16, 16 })
	tm:_draw_item(R2)
	T.eq(#R2.calls, 1, "culled to the visible cell")
	T.eq(R2.calls[1], "tex 320,-8 16x32 src 16,0 16x32")
	tm:free()
end

T.section("rendering: animated tiles")
do
	local ts = C.TileSet.new()
	local src = C.TileSetAtlasSource.new()
	src:set_texture(TexStub.make("res://a.png", 128, 16))
	src:set_texture_region_size(V(16, 16))
	T.ok(src:_setprop("0:0/animation_columns", 4))
	T.ok(src:_setprop("0:0/animation_separation", V(1, 0)))
	T.ok(src:_setprop("0:0/animation_speed", 5))
	for f = 0, 3 do
		T.ok(src:_setprop("0:0/animation_frame_" .. f .. "/duration", 1))
	end
	T.ok(src:_setprop("0:0/0", 0))
	ts:add_source(src, 0)
	T.eq(src:get_tile_animation_frames_count(V(0, 0)), 4)
	T.eq(src:get_tile_texture_region(V(0, 0), 2).position, V(64, 0), "frame 2 at (0 + (1+1)*2) * 16")
	local tm = C.TileMap.new()
	tm.tile_set = ts
	tm:set_cell(0, V(0, 0), 0, V(0, 0))
	local R = recorder()
	R.time = 0.45 -- total 0.8s at speed 5: frame 2 covers [0.4, 0.6)
	tm:_draw_item(R)
	T.eq(R.calls[1], "tex 0,0 16x16 src 64,0 16x16")
	R.calls = {}
	R.time = 0.85 -- wraps to 0.05: frame 0
	tm:_draw_item(R)
	T.eq(R.calls[1], "tex 0,0 16x16 src 0,0 16x16")
	T.ok(tm._has_animated, "_has_animated")
	tm:free()
end

T.section("rendering: z offset")
do
	local ts, src = makeTileSet()
	src:get_tile_data(V(0, 0), 0).z_index = 1
	src:get_tile_data(V(1, 0), 0).z_index = 1
	ts:emit_changed()
	local tm = C.TileMap.new()
	tm.tile_set = ts
	tm:set_layer_z_index(0, 2)
	tm:set_cell(0, V(0, 0), 0, V(0, 0))
	tm:_draw_item(recorder())
	T.eq(tm._z_offset, 3, "uniform tile z + layer z")
	tm:free()
end

T.section("physics: one handle per physics layer, merged full cells, transforms")
do
	local created = {}
	local realNew = Physics2D.newStaticPolygons
	Physics2D.newStaticPolygons = function(owner, layer, mask)
		local h = { owner = owner, layer = layer, mask = mask, sets = {}, freed = false }
		function h.set(self, polys, a, b, c, d, x, y)
			self.sets[#self.sets + 1] = { polys = polys, xf = { a, b, c, d, x, y } }
		end
		function h.set_layers(self, l, m)
			self.layer, self.mask = l, m
		end
		function h.set_enabled(self, on)
			self.enabled = on
		end
		function h.free(self)
			self.freed = true
		end
		created[#created + 1] = h
		return h
	end
	local ts, src = makeTileSet()
	ts:add_physics_layer()
	ts:set_physics_layer_collision_layer(0, 5)
	ts:set_physics_layer_collision_mask(0, 3)
	local full = src:get_tile_data(V(0, 0), 0)
	full:add_collision_polygon(0)
	full:set_collision_polygon_points(0, 0, Array.from({ V(-8, -8), V(8, -8), V(8, 8), V(-8, 8) }, 4))
	local tri = src:get_tile_data(V(1, 0), 0)
	tri:add_collision_polygon(0)
	tri:set_collision_polygon_points(0, 0, Array.from({ V(-8, -8), V(8, -8), V(-8, 8) }, 3))
	local tm = C.TileMap.new()
	tm.tile_set = ts
	tm:set_position(V(100, 0))
	for _, c in { V(0, 0), V(1, 0), V(0, 1), V(1, 1) } do
		tm:set_cell(0, c, 0, V(0, 0))
	end
	tm:set_cell(0, V(5, 5), 0, V(1, 0))
	tm:set_cell(0, V(6, 5), 0, V(1, 0), FLIP_H)
	T.eq(#created, 0, "nothing before entering the tree")
	local _tree, root = makeTree()
	root:add_child(tm)
	Signal.flushDeferred()
	T.eq(#created, 1, "one handle")
	local h = created[1]
	T.eq(h.owner, tm)
	T.eq({ h.layer, h.mask }, { 5, 3 })
	T.eq(#h.sets, 1)
	local polys = h.sets[1].polys
	local got = {}
	for _, p in polys do
		got[#got + 1] = table.concat(p, ",")
	end
	table.sort(got)
	T.eq(got, {
		"0,0,32,0,32,32,0,32", -- 2x2 full cells merged
		"112,80,96,80,112,96", -- (6,5) flipped: centre (104,88), points x negated
		"80,80,96,80,80,96", -- (5,5): centre (88,88)
	}, "polygons in map-local space")
	T.eq(h.sets[1].xf, { 1, 0, 0, 1, 100, 0 }, "global affine")
	-- transform change: same polygon table, new affine
	tm:set_position(V(100, 50))
	Signal.flushDeferred()
	T.eq(#h.sets, 2)
	T.ok(h.sets[2].polys == polys, "transform-only update reuses the polygons")
	T.eq(h.sets[2].xf[6], 50)
	-- cell change: rebuilt once (deferred)
	tm:erase_cell(0, V(5, 5))
	tm:erase_cell(0, V(6, 5))
	Signal.flushDeferred()
	T.eq(#h.sets, 3)
	T.eq(#h.sets[3].polys, 1)
	-- layer bits follow the TileSet
	ts:set_physics_layer_collision_mask(0, 9)
	Signal.flushDeferred()
	T.eq(h.mask, 9)
	-- exit tree frees
	root:remove_child(tm)
	T.ok(h.freed, "freed on exit tree")
	tm:free()
	Physics2D.newStaticPolygons = realNew
end

T.section("TileSet.duplicate is independent")
do
	local ts, src = makeTileSet()
	ts:add_physics_layer()
	ts:set_physics_layer_collision_layer(0, 1)
	local dup = ts:duplicate()
	T.eq(dup:get_source_count(), 1)
	dup:set_physics_layer_collision_layer(0, 64)
	T.eq(ts:get_physics_layer_collision_layer(0), 1, "original physics layer unchanged")
	local dsrc = dup:get_source(0)
	T.ok(dsrc ~= src, "sources duplicated")
	T.eq(dsrc:get_tiles_count(), 2)
	dsrc:get_tile_data(V(0, 0), 0).z_index = 7
	T.eq(src:get_tile_data(V(0, 0), 0).z_index, 0, "tile data duplicated")
	T.eq(dsrc:get_tile_data(V(0, 0), 0).texture_origin, V(2, 8))
end

T.finish("tilemap_test")
