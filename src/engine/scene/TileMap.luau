--!nonstrict
--!native
-- TileSet, TileSetSource, TileSetAtlasSource, TileData and the TileMap node.
-- Ported from Godot 4.5: scene/resources/2d/tile_set.cpp, scene/2d/tile_map.cpp,
-- scene/2d/tile_map_layer.cpp (TileMap's layers are internal records here, not TileMapLayer nodes).
--
-- Scene loading
--   TileSet             keys "sources/N", "physics_layer_N/...", "navigation_layer_N/layers",
--                       "terrain_set_N/...", "custom_data_layer_N/...", "occlusion_layer_N/..." and the
--                       Godot-3 "N/<what>" compatibility keys arrive through `_setprop`.
--   TileSetAtlasSource  "X:Y/<prop>" and "X:Y/A[/<tiledata prop>]" arrive through `_setprop` and are
--                       applied immediately, in file order, exactly like TileSetAtlasSource::_set.
--   TileMap             "format", "cell_quadrant_size" and "layer_N/<prop>" through `_setprop`;
--                       "layer_N/tile_data" (PackedInt32Array as Array) is decoded straight into the
--                       cell store, all three data formats (TileMap::_set_tile_map_data_using_...).
--
-- Cell store (per layer, memory-lean: no table per cell)
--   cells live in 16x16 storage quadrants: Q = { qx, qy, n, cells = buffer of 256 u16 } keyed by
--   (qy + 2^20) * 2^21 + (qx + 2^20); a u16 is 0 (empty), PENDING (erased, see below) or an index
--   into the TileMap's palette of distinct (source, atlas x, atlas y, alternative) tuples.
--   Godot keeps cells in a HashMap, which iterates in insertion order: `L.order` (buffer of i32
--   pairs) records that order for get_used_cells(). Like Godot, erase_cell only marks the cell
--   (PENDING, reads as empty); it is removed from the order at the next deferred internal update,
--   so a cell erased and set again in the same frame keeps its position.
--
-- Rendering (`_draw_item`): Godot's draw order for non-y-sorted layers: rendering quadrants of
--   rendering_quadrant_size (16) cells sorted by the local position of the quadrant coords (y up,
--   then x DESCENDING), inside a quadrant cells sorted by (x, y); layers in index order. Every
--   distinct palette entry has a precomputed draw template (TileMapLayer::draw_tile +
--   compute_transformed_tile_dest_rect, without the 1e-5 FP_ADJUST GPU seam fix). Only the visible
--   quadrant range (R.clip_*) is walked. Transposed tiles are drawn through R:push(0,1,1,0,0,0) with
--   swapped flips. Animated tiles pick the frame from R.time (TILE_ANIMATION_MODE_DEFAULT; random
--   start times are not reproduced). For a renderer cache: `_tiles_version` changes whenever cells,
--   layers or the tile set change; `_has_animated` tells whether any used tile animates.
--   Tile / layer z_index: a single z offset common to every drawn tile is exposed as `_z_offset`
--   (renderer hook, see report); mixed z inside one map is drawn lower-z first within the item.
--   Layer y-sort, tile materials and modulate other than white (drawn with texture_c, no flips)
--   are approximations.
--
-- Physics: one Physics2D.newStaticPolygons handle per TileSet physics layer while in the tree,
--   holding the convex pieces of every cell's collision polygons in TileMap-local coordinates
--   (cell flips / transpose applied like TileData::get_collision_polygon_shape). Cells whose shape
--   is exactly the full cell square are merged into larger rectangles. Godot 4.5 unions each
--   16x16-cell physics quadrant's polygons and splits the union into convex pieces (Clipper2 +
--   polypartition); the union, so every outer surface, is identical, but the internal pieces are
--   not, so a body pushed out from *inside* a wall may leave by a different side. Rebuilt once,
--   deferred, after any change.

local Class = require("../core/Class")
local PolyPartition = require("../core/PolyPartition")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")
local CanvasItemModule = require("./CanvasItem")

local Object = ObjectModule.Object
local Resource = ObjectModule.Resource
local CanvasItem = CanvasItemModule.CanvasItem
local Node2D = CanvasItemModule.Node2D
local Color = Types.Color
local Rect2 = Types.Rect2
local vcreate = vector.create
local vfloor = vector.floor
local floor, abs, min, max = math.floor, math.abs, math.min, math.max
local band, rshift, bor, lshift = bit32.band, bit32.rshift, bit32.bor, bit32.lshift
local readu16, writeu16 = buffer.readu16, buffer.writeu16
local readi32, writei32 = buffer.readi32, buffer.writei32

local WHITE = Color.new(1, 1, 1, 1)
local V0 = vcreate(0, 0, 0)
local INVALID_COORDS = vcreate(-1, -1, 0)
local FLIP_H, FLIP_V, TRANSPOSE = 4096, 8192, 16384
local PENDING = 65535
local QS = 16 -- storage quadrant = Godot's default rendering_quadrant_size

local function warn(msg: string)
	Signal.reportError(msg, "")
end

local function emitChanged(obj)
	local s = rawget(obj, "changed")
	if s then
		s:emit()
	end
end

local function trunc(x: number): number
	if x >= 0 then
		return floor(x)
	end
	return -floor(-x)
end

local function f32(x: number): number
	return vcreate(x, 0, 0).x
end

local function textureSize(tex)
	if tex == nil then
		return nil
	end
	local f = tex.get_size
	if type(f) == "function" then
		local ok, s = pcall(f, tex)
		if ok and type(s) == "vector" and s.x > 0 then
			return s
		end
	end
	return nil
end

local function intKey(s: string): number?
	if string.match(s, "^%-?%d+$") then
		return tonumber(s)
	end
	return nil
end

---------------------------------------------------------------------------------------------
-- convex decomposition: Geometry2D::decompose_polygon_in_convex (polypartition HM)
---------------------------------------------------------------------------------------------
local function decompose(points) -- points: Array of vectors -> list of flat convex lists
	local n = points.n
	local flat = table.create(n * 2)
	for i = 0, n - 1 do
		local v = points[i]
		flat[i * 2 + 1] = v.x
		flat[i * 2 + 2] = v.y
	end
	return PolyPartition.decompose(flat)
end

---------------------------------------------------------------------------------------------
-- TileData (tile_set.cpp: TileData)
---------------------------------------------------------------------------------------------
-- Properties are plain stored fields (no setters: "z_index", "modulate" ... must not become
-- setter names engine-wide). Changes through the set_* methods notify the owning TileSet.
local TileData = Class.native("TileData", Object)
Class.signal(TileData, "changed")
Class.prop(TileData, "flip_h", false)
Class.prop(TileData, "flip_v", false)
Class.prop(TileData, "transpose", false)
Class.prop(TileData, "texture_origin", V0)
Class.prop(TileData, "modulate", WHITE)
Class.prop(TileData, "material", nil)
Class.prop(TileData, "z_index", 0)
Class.prop(TileData, "y_sort_origin", 0)
Class.prop(TileData, "terrain_set", -1)
Class.prop(TileData, "terrain", -1)
Class.prop(TileData, "probability", 1)
TileData._tileset = nil -- owning TileSet (set when its atlas source is added to one)
TileData._source = nil
TileData._allow_transform = true

function TileData.__init(self)
	self._phys = {} -- [layer + 1] = false | { lv = vector, av = number, polys = { {points = Array, shapes = {flat...}, one_way, margin} } }
end

local function tdChanged(self)
	local src = self._source
	if src then
		src:_changed()
	end
	emitChanged(self)
end

for _, name in { "flip_h", "flip_v", "transpose", "texture_origin", "modulate", "material", "z_index", "y_sort_origin", "probability" } do
	TileData["set_" .. name] = function(self, v)
		self[name] = v
		tdChanged(self)
	end
end
function TileData.set_terrain_set(self, v)
	if v < -1 then
		return
	end
	self.terrain_set = v
	tdChanged(self)
end
function TileData.set_terrain(self, v)
	self.terrain = v
	tdChanged(self)
end
function TileData.set_allow_transform(self, v)
	self._allow_transform = v
end
function TileData.is_allowing_transform(self): boolean
	return self._allow_transform
end
function TileData.get_flip_h(self)
	return self.flip_h
end
function TileData.get_flip_v(self)
	return self.flip_v
end
function TileData.get_transpose(self)
	return self.transpose
end

-- resize the per-layer data to the TileSet's layer counts (notify_tile_data_properties_should_change)
function TileData._sync(self)
	local ts = self._tileset
	if not ts then
		return
	end
	local phys = self._phys
	local count = #ts._phys
	for i = #phys, count + 1, -1 do
		phys[i] = nil
	end
	for i = #phys + 1, count do
		phys[i] = false
	end
	local nav = self._nav
	if nav then
		for i = #nav, #ts._nav + 1, -1 do
			nav[i] = nil
		end
	end
end

local function physLayer(self, li: number, create: boolean)
	local phys = self._phys
	local pl = phys[li + 1]
	if pl == nil then
		if not create then
			return nil
		end
		if self._tileset then
			return nil -- layer does not exist in the TileSet
		end
		for i = #phys + 1, li + 1 do
			phys[i] = false
		end
		pl = false
	end
	if pl == false then
		if not create then
			return nil
		end
		pl = { lv = V0, av = 0, polys = {} }
		phys[li + 1] = pl
	end
	return pl
end

local function newPoly()
	return { points = Array.new(), shapes = {}, one_way = false, margin = 1 }
end

function TileData.get_collision_polygons_count(self, layer: number): number
	local phys = self._phys
	if layer < 0 or layer >= #phys then
		warn("TileData.get_collision_polygons_count: layer index out of range")
		return 0
	end
	local pl = phys[layer + 1]
	return pl and #pl.polys or 0
end

function TileData.set_collision_polygons_count(self, layer: number, count: number)
	if layer < 0 or layer >= #self._phys or count < 0 then
		warn("TileData.set_collision_polygons_count: index out of range")
		return
	end
	local pl = physLayer(self, layer, true)
	local polys = pl.polys
	for i = #polys, count + 1, -1 do
		polys[i] = nil
	end
	for i = #polys + 1, count do
		polys[i] = newPoly()
	end
	tdChanged(self)
end

function TileData.add_collision_polygon(self, layer: number)
	if layer < 0 or layer >= #self._phys then
		warn("TileData.add_collision_polygon: layer index out of range")
		return
	end
	local pl = physLayer(self, layer, true)
	pl.polys[#pl.polys + 1] = newPoly()
	tdChanged(self)
end

function TileData.remove_collision_polygon(self, layer: number, index: number)
	local pl = self._phys[layer + 1]
	if not pl or index < 0 or index >= #pl.polys then
		warn("TileData.remove_collision_polygon: index out of range")
		return
	end
	table.remove(pl.polys, index + 1)
	tdChanged(self)
end

local function getPoly(self, layer: number, index: number)
	local pl = self._phys[layer + 1]
	if not pl then
		return nil
	end
	return pl.polys[index + 1]
end

function TileData.set_collision_polygon_points(self, layer: number, index: number, points)
	local p = getPoly(self, layer, index)
	if not p then
		warn("TileData.set_collision_polygon_points: index out of range")
		return
	end
	local n = points and points.n or 0
	if n ~= 0 and n < 3 then
		warn("Invalid polygon. Needs either 0 or more than 3 points.")
		return
	end
	if n == 0 then
		p.shapes = {}
	else
		p.shapes = decompose(points)
	end
	p.points = points
	tdChanged(self)
end

function TileData.get_collision_polygon_points(self, layer: number, index: number)
	local p = getPoly(self, layer, index)
	if not p then
		warn("TileData.get_collision_polygon_points: index out of range")
		return Array.new()
	end
	local src = p.points
	local t = table.create(src.n)
	for i = 0, src.n - 1 do
		t[i] = src[i]
	end
	t.n = src.n
	return Array.wrap(t)
end

function TileData.set_collision_polygon_one_way(self, layer: number, index: number, v: boolean)
	local p = getPoly(self, layer, index)
	if p then
		p.one_way = v
		tdChanged(self)
	end
end

function TileData.is_collision_polygon_one_way(self, layer: number, index: number): boolean
	local p = getPoly(self, layer, index)
	return p and p.one_way or false
end

function TileData.set_collision_polygon_one_way_margin(self, layer: number, index: number, v: number)
	local p = getPoly(self, layer, index)
	if p then
		p.margin = v
		tdChanged(self)
	end
end

function TileData.get_collision_polygon_one_way_margin(self, layer: number, index: number): number
	local p = getPoly(self, layer, index)
	return p and p.margin or 0
end

function TileData.get_collision_polygon_shapes_count(self, layer: number, index: number): number
	local p = getPoly(self, layer, index)
	return p and #p.shapes or 0
end

function TileData.set_constant_linear_velocity(self, layer: number, v)
	local pl = physLayer(self, layer, true)
	if pl then
		pl.lv = v
		tdChanged(self)
	end
end

function TileData.get_constant_linear_velocity(self, layer: number)
	local pl = self._phys[layer + 1]
	return pl and pl.lv or V0
end

function TileData.set_constant_angular_velocity(self, layer: number, v: number)
	local pl = physLayer(self, layer, true)
	if pl then
		pl.av = v
		tdChanged(self)
	end
end

function TileData.get_constant_angular_velocity(self, layer: number): number
	local pl = self._phys[layer + 1]
	return pl and pl.av or 0
end

-- TileData::get_transformed_vertices
function TileData.get_transformed_vertices(_self, verts, flipH: boolean, flipV: boolean, transpose: boolean)
	local t = table.create(verts.n)
	for i = 0, verts.n - 1 do
		local v = verts[i]
		local x, y = v.x, v.y
		if transpose then
			x, y = y, x
		end
		if flipH then
			x = -x
		end
		if flipV then
			y = -y
		end
		t[i] = vcreate(x, y, 0)
	end
	t.n = verts.n
	return Array.wrap(t)
end

function TileData.set_navigation_polygon(self, layer: number, poly)
	self._nav = self._nav or {}
	self._nav[layer + 1] = poly
	tdChanged(self)
end

function TileData.get_navigation_polygon(self, layer: number, _flipH, _flipV, _transpose)
	return self._nav and self._nav[layer + 1] or nil
end

function TileData.set_occluder(self, layer: number, poly)
	self._occl = self._occl or {}
	self._occl[layer + 1] = poly
end

function TileData.get_occluder(self, layer: number)
	return self._occl and self._occl[layer + 1] or nil
end

local PEERING = {
	right_side = 0, right_corner = 1, bottom_right_side = 2, bottom_right_corner = 3, bottom_side = 4,
	bottom_corner = 5, bottom_left_side = 6, bottom_left_corner = 7, left_side = 8, left_corner = 9,
	top_left_side = 10, top_left_corner = 11, top_side = 12, top_corner = 13, top_right_side = 14,
	top_right_corner = 15,
}

function TileData.set_terrain_peering_bit(self, bit: number, terrain: number)
	self._peering = self._peering or {}
	self._peering[bit] = terrain
	tdChanged(self)
end

function TileData.get_terrain_peering_bit(self, bit: number): number
	local p = self._peering
	return p and p[bit] or -1
end

function TileData.is_valid_terrain_peering_bit(_self, _bit): boolean
	return true
end

function TileData.set_custom_data_by_layer_id(self, layer: number, v)
	self._custom = self._custom or {}
	self._custom[layer + 1] = v
	tdChanged(self)
end

function TileData.get_custom_data_by_layer_id(self, layer: number)
	local c = self._custom
	return c and c[layer + 1] or nil
end

local function customLayerIndex(self, name: string): number
	local ts = self._tileset
	if not ts then
		return -1
	end
	for i, l in ts._custom do
		if l.name == name then
			return i - 1
		end
	end
	return -1
end

function TileData.set_custom_data(self, name: string, v)
	local i = customLayerIndex(self, name)
	if i < 0 then
		warn("TileSet has no layer with name: " .. tostring(name))
		return
	end
	TileData.set_custom_data_by_layer_id(self, i, v)
end

function TileData.get_custom_data(self, name: string)
	local i = customLayerIndex(self, name)
	if i < 0 then
		warn("TileSet has no layer with name: " .. tostring(name))
		return nil
	end
	return TileData.get_custom_data_by_layer_id(self, i)
end

function TileData.has_custom_data(self, name: string): boolean
	return customLayerIndex(self, name) >= 0
end

-- TileData::_set for keys below "X:Y/A/"; returns whether the key was valid.
function TileData._setkey(self, key: string, v): boolean
	if key == "texture_offset" then
		self.texture_origin = v
		return true
	end
	local c0, rest = string.match(key, "^([^/]+)/?(.*)$")
	if rest == "" then
		if self.__props[key] then
			self[key] = v
			return true
		end
		local cd = string.match(key, "^custom_data_(%d+)$")
		if cd then
			local li = tonumber(cd)
			local ts = self._tileset
			if ts and li >= #ts._custom then
				return false
			end
			self._custom = self._custom or {}
			self._custom[li + 1] = v
			return true
		end
		return false
	end
	local pl = string.match(c0, "^physics_layer_(%d+)$")
	if pl then
		local li = tonumber(pl)
		local c1, c2 = string.match(rest, "^([^/]+)/?(.*)$")
		if c2 == "" then
			local layer = physLayer(self, li, true)
			if not layer then
				return false
			end
			if c1 == "linear_velocity" then
				layer.lv = v
				return true
			elseif c1 == "angular_velocity" then
				layer.av = v
				return true
			elseif c1 == "polygons_count" then
				local polys = layer.polys
				for i = #polys, v + 1, -1 do
					polys[i] = nil
				end
				for i = #polys + 1, v do
					polys[i] = newPoly()
				end
				return true
			end
			return false
		end
		local pi = string.match(c1, "^polygon_(%d+)$")
		if pi and (c2 == "points" or c2 == "one_way" or c2 == "one_way_margin") then
			local layer = physLayer(self, li, true)
			if not layer then
				return false
			end
			local index = tonumber(pi)
			local polys = layer.polys
			for i = #polys + 1, index + 1 do
				polys[i] = newPoly()
			end
			local p = polys[index + 1]
			if c2 == "points" then
				local n = v and v.n or 0
				if n ~= 0 and n < 3 then
					return true
				end
				p.points = v or Array.new()
				p.shapes = n > 0 and decompose(v) or {}
			elseif c2 == "one_way" then
				p.one_way = v
			else
				p.margin = v
			end
			return true
		end
		return false
	end
	local nl = string.match(c0, "^navigation_layer_(%d+)$")
	if nl and rest == "polygon" then
		local li = tonumber(nl)
		local ts = self._tileset
		if ts and li >= #ts._nav then
			return false
		end
		self._nav = self._nav or {}
		self._nav[li + 1] = v
		return true
	end
	local ol = string.match(c0, "^occlusion_layer_(%d+)$")
	if ol then
		self._occl = self._occl or {}
		self._occl[key] = v
		return true
	end
	if c0 == "terrains_peering_bit" then
		local bit = PEERING[rest]
		if bit == nil then
			return false
		end
		self._peering = self._peering or {}
		self._peering[bit] = v
		return true
	end
	return false
end

local function copyTileData(td)
	local c = Class.instantiate(TileData)
	for k, v in td do
		if k ~= "_id" and k ~= "_phys" and k ~= "changed" and type(v) ~= "table" then
			rawset(c, k, v)
		elseif k == "texture_origin" or k == "modulate" or k == "material" then
			rawset(c, k, v)
		end
	end
	local phys = {}
	for i, pl in td._phys do
		if pl then
			local polys = {}
			for j, p in pl.polys do
				polys[j] = { points = p.points, shapes = p.shapes, one_way = p.one_way, margin = p.margin }
			end
			phys[i] = { lv = pl.lv, av = pl.av, polys = polys }
		else
			phys[i] = false
		end
	end
	c._phys = phys
	if td._nav then
		c._nav = table.clone(td._nav)
	end
	if td._occl then
		c._occl = table.clone(td._occl)
	end
	if td._peering then
		c._peering = table.clone(td._peering)
	end
	if td._custom then
		c._custom = table.clone(td._custom)
	end
	c._source = nil
	c._tileset = nil
	return c
end

function TileData.duplicate(self)
	return copyTileData(self)
end

---------------------------------------------------------------------------------------------
-- TileSetSource / TileSetAtlasSource (tile_set.cpp: TileSetAtlasSource)
---------------------------------------------------------------------------------------------
local TileSetSource = Class.native("TileSetSource", Resource)
TileSetSource._tileset = nil

function TileSetSource._changed(self)
	local ts = self._tileset
	if ts then
		ts:_changed()
	end
	emitChanged(self)
end

local TileSetAtlasSource = Class.native("TileSetAtlasSource", TileSetSource)
TileSetAtlasSource.TILE_ANIMATION_MODE_DEFAULT = 0
TileSetAtlasSource.TILE_ANIMATION_MODE_RANDOM_START_TIMES = 1
TileSetAtlasSource.TILE_ANIMATION_MODE_MAX = 2
TileSetAtlasSource.TRANSFORM_FLIP_H = FLIP_H
TileSetAtlasSource.TRANSFORM_FLIP_V = FLIP_V
TileSetAtlasSource.TRANSFORM_TRANSPOSE = TRANSPOSE

-- tile key: ax * 65536 + ay (atlas coords are >= 0); sorting keys sorts by (x, y) like Vector2i
local function tkey(x: number, y: number): number
	return x * 65536 + y
end

function TileSetAtlasSource.__init(self)
	self._tiles = {} -- key -> tile record
	self._ids = {} -- sorted keys (tiles_ids)
	self._cover = {} -- key -> owner tile key (_coords_mapping_cache)
end

Class.prop(TileSetAtlasSource, "texture", nil, function(self, v)
	self.texture = v
	self:_changed()
end)
Class.prop(TileSetAtlasSource, "margins", V0, function(self, v)
	if v.x < 0 or v.y < 0 then
		v = vcreate(max(v.x, 0), max(v.y, 0), 0)
	end
	self.margins = v
	self:_changed()
end)
Class.prop(TileSetAtlasSource, "separation", V0, function(self, v)
	if v.x < 0 or v.y < 0 then
		v = vcreate(max(v.x, 0), max(v.y, 0), 0)
	end
	self.separation = v
	self:_changed()
end)
Class.prop(TileSetAtlasSource, "texture_region_size", vcreate(16, 16, 0), function(self, v)
	if v.x <= 0 or v.y <= 0 then
		v = vcreate(max(v.x, 1), max(v.y, 1), 0)
	end
	self.texture_region_size = v
	self:_changed()
end)
Class.prop(TileSetAtlasSource, "use_texture_padding", true, function(self, v)
	if self.use_texture_padding == v then
		return
	end
	self.use_texture_padding = v
	self:_changed()
end)

function TileSetAtlasSource.get_atlas_grid_size(self)
	local size = textureSize(self.texture)
	if size == nil then
		return V0
	end
	local trs, m, sep = self.texture_region_size, self.margins, self.separation
	local vx, vy = size.x - m.x, size.y - m.y
	if vx >= trs.x and vy >= trs.y then
		vx -= trs.x
		vy -= trs.y
		return vcreate(1 + vx // (trs.x + sep.x), 1 + vy // (trs.y + sep.y), 0)
	end
	return V0
end

local function frameCoords(t, frame: number): (number, number)
	local cols = t.cols
	local fx, fy
	if cols > 0 then
		fx, fy = frame % cols, frame // cols
	else
		fx, fy = frame, 0
	end
	return t.x + (t.sx + t.sepx) * fx, t.y + (t.sy + t.sepy) * fy
end

-- has_room_for_tile; the texture bound check is skipped while the texture size is unknown
-- (headless runs have no image loader: tiles must still exist there).
local function hasRoom(self, x, y, sx, sy, cols, sepx, sepy, frames, ignored): boolean
	if x < 0 or y < 0 or sx <= 0 or sy <= 0 or frames <= 0 then
		return false
	end
	local gs = textureSize(self.texture) and TileSetAtlasSource.get_atlas_grid_size(self) or nil
	local cover = self._cover
	local probe = { x = x, y = y, sx = sx, sy = sy, cols = cols, sepx = sepx, sepy = sepy }
	for f = 0, frames - 1 do
		local fx, fy = frameCoords(probe, f)
		for i = 0, sx - 1 do
			for j = 0, sy - 1 do
				local cx, cy = fx + i, fy + j
				local owner = cover[tkey(cx, cy)]
				if owner ~= nil and owner ~= ignored then
					return false
				end
				if gs and (cx >= gs.x or cy >= gs.y) then
					return false
				end
			end
		end
	end
	return true
end

local function coverTile(self, t, set: boolean)
	local cover = self._cover
	local k = tkey(t.x, t.y)
	for f = 0, #t.durs - 1 do
		local fx, fy = frameCoords(t, f)
		for i = 0, t.sx - 1 do
			for j = 0, t.sy - 1 do
				cover[tkey(fx + i, fy + j)] = set and k or nil
			end
		end
	end
end

local function insertSorted(list, v)
	local lo, hi = 1, #list
	while lo <= hi do
		local mid = (lo + hi) // 2
		if list[mid] < v then
			lo = mid + 1
		else
			hi = mid - 1
		end
	end
	table.insert(list, lo, v)
end

local function removeValue(list, v)
	local i = table.find(list, v)
	if i then
		table.remove(list, i)
	end
end

local function newTileData(self, allowTransform: boolean)
	local td = Class.instantiate(TileData)
	td._allow_transform = allowTransform
	td._source = self
	td._tileset = self._tileset
	td:_sync()
	return td
end

function TileSetAtlasSource.create_tile(self, coords, size)
	local x, y = trunc(coords.x), trunc(coords.y)
	local sx, sy = 1, 1
	if size then
		sx, sy = trunc(size.x), trunc(size.y)
	end
	if x < 0 or y < 0 or sx <= 0 or sy <= 0 then
		warn("TileSetAtlasSource.create_tile: invalid coordinates or size")
		return
	end
	if not hasRoom(self, x, y, sx, sy, 0, 0, 0, 1, nil) then
		warn("Cannot create tile. The tile is outside the texture or tiles are already present in the space the tile would cover.")
		return
	end
	local k = tkey(x, y)
	local t = {
		x = x, y = y, sx = sx, sy = sy, cols = 0, sepx = 0, sepy = 0, speed = 1, mode = 0,
		durs = { 1 }, alts = { [0] = newTileData(self, false) }, altIds = { 0 }, nextAlt = 1,
	}
	self._tiles[k] = t
	insertSorted(self._ids, k)
	coverTile(self, t, true)
	self:_changed()
end

function TileSetAtlasSource.remove_tile(self, coords)
	local k = tkey(coords.x, coords.y)
	local t = self._tiles[k]
	if not t then
		warn("TileSetAtlasSource has no tile at " .. tostring(coords))
		return
	end
	coverTile(self, t, false)
	self._tiles[k] = nil
	removeValue(self._ids, k)
	self:_changed()
end

local function tileAt(self, coords)
	if coords.x < 0 or coords.y < 0 then
		return nil
	end
	return self._tiles[tkey(coords.x, coords.y)]
end

local function needTile(self, coords, what: string)
	local t = tileAt(self, coords)
	if not t then
		warn("TileSetAtlasSource has no tile at " .. tostring(coords) .. " (" .. what .. ")")
	end
	return t
end

function TileSetAtlasSource.has_tile(self, coords): boolean
	return tileAt(self, coords) ~= nil
end

function TileSetAtlasSource.get_tile_at_coords(self, coords)
	local k = self._cover[tkey(coords.x, coords.y)]
	if k == nil or coords.x < 0 or coords.y < 0 then
		return INVALID_COORDS
	end
	return vcreate(k // 65536, k % 65536, 0)
end

function TileSetAtlasSource.get_tiles_count(self): number
	return #self._ids
end

function TileSetAtlasSource.get_tile_id(self, index: number)
	local k = self._ids[index + 1]
	if k == nil then
		warn("TileSetAtlasSource.get_tile_id: index out of range")
		return INVALID_COORDS
	end
	return vcreate(k // 65536, k % 65536, 0)
end

function TileSetAtlasSource.get_tile_size_in_atlas(self, coords)
	local t = needTile(self, coords, "get_tile_size_in_atlas")
	if not t then
		return INVALID_COORDS
	end
	return vcreate(t.sx, t.sy, 0)
end

function TileSetAtlasSource.move_tile_in_atlas(self, coords, newCoords, newSize)
	local t = needTile(self, coords, "move_tile_in_atlas")
	if not t then
		return
	end
	newCoords = newCoords or coords
	local nx, ny = newCoords.x, newCoords.y
	if nx == -1 and ny == -1 then
		nx, ny = t.x, t.y
	end
	local sx, sy = t.sx, t.sy
	if newSize and not (newSize.x == -1 and newSize.y == -1) then
		sx, sy = newSize.x, newSize.y
	end
	if nx == t.x and ny == t.y and sx == t.sx and sy == t.sy then
		return
	end
	local oldKey = tkey(t.x, t.y)
	if not hasRoom(self, nx, ny, sx, sy, t.cols, t.sepx, t.sepy, #t.durs, oldKey) then
		warn("Cannot move tile at position " .. tostring(coords) .. ": not enough room")
		return
	end
	coverTile(self, t, false)
	self._tiles[oldKey] = nil
	removeValue(self._ids, oldKey)
	t.x, t.y, t.sx, t.sy = nx, ny, sx, sy
	local k = tkey(nx, ny)
	self._tiles[k] = t
	insertSorted(self._ids, k)
	coverTile(self, t, true)
	self:_changed()
end

function TileSetAtlasSource.set_tile_animation_columns(self, coords, cols: number)
	local t = needTile(self, coords, "set_tile_animation_columns")
	if not t or cols < 0 then
		return
	end
	if not hasRoom(self, t.x, t.y, t.sx, t.sy, cols, t.sepx, t.sepy, #t.durs, tkey(t.x, t.y)) then
		warn("Cannot set animation columns count, tiles are already present in the space the tile would cover.")
		return
	end
	coverTile(self, t, false)
	t.cols = cols
	coverTile(self, t, true)
	self:_changed()
end

function TileSetAtlasSource.get_tile_animation_columns(self, coords): number
	local t = needTile(self, coords, "get_tile_animation_columns")
	return t and t.cols or 1
end

function TileSetAtlasSource.set_tile_animation_separation(self, coords, sep)
	local t = needTile(self, coords, "set_tile_animation_separation")
	if not t then
		return
	end
	if not hasRoom(self, t.x, t.y, t.sx, t.sy, t.cols, sep.x, sep.y, #t.durs, tkey(t.x, t.y)) then
		warn("Cannot set animation separation, tiles are already present in the space the tile would cover.")
		return
	end
	coverTile(self, t, false)
	t.sepx, t.sepy = sep.x, sep.y
	coverTile(self, t, true)
	self:_changed()
end

function TileSetAtlasSource.get_tile_animation_separation(self, coords)
	local t = needTile(self, coords, "get_tile_animation_separation")
	return t and vcreate(t.sepx, t.sepy, 0) or V0
end

function TileSetAtlasSource.set_tile_animation_speed(self, coords, speed: number)
	local t = needTile(self, coords, "set_tile_animation_speed")
	if not t or speed <= 0 then
		return
	end
	t.speed = f32(speed)
	self:_changed()
end

function TileSetAtlasSource.get_tile_animation_speed(self, coords): number
	local t = needTile(self, coords, "get_tile_animation_speed")
	return t and t.speed or 1
end

function TileSetAtlasSource.set_tile_animation_mode(self, coords, mode: number)
	local t = needTile(self, coords, "set_tile_animation_mode")
	if t then
		t.mode = mode
		self:_changed()
	end
end

function TileSetAtlasSource.get_tile_animation_mode(self, coords): number
	local t = needTile(self, coords, "get_tile_animation_mode")
	return t and t.mode or 0
end

function TileSetAtlasSource.set_tile_animation_frames_count(self, coords, count: number)
	local t = needTile(self, coords, "set_tile_animation_frames_count")
	if not t or count < 1 then
		return
	end
	local old = #t.durs
	if count == old then
		return
	end
	if not hasRoom(self, t.x, t.y, t.sx, t.sy, t.cols, t.sepx, t.sepy, count, tkey(t.x, t.y)) then
		warn("Cannot set animation columns count, tiles are already present in the space the tile would cover.")
		return
	end
	coverTile(self, t, false)
	for i = old, count + 1, -1 do
		t.durs[i] = nil
	end
	for i = old + 1, count do
		t.durs[i] = 1
	end
	coverTile(self, t, true)
	self:_changed()
end

function TileSetAtlasSource.get_tile_animation_frames_count(self, coords): number
	local t = needTile(self, coords, "get_tile_animation_frames_count")
	return t and #t.durs or 1
end

function TileSetAtlasSource.set_tile_animation_frame_duration(self, coords, frame: number, d: number)
	local t = needTile(self, coords, "set_tile_animation_frame_duration")
	if not t or frame < 0 or frame >= #t.durs or d <= 0 then
		return
	end
	t.durs[frame + 1] = f32(d)
	self:_changed()
end

function TileSetAtlasSource.get_tile_animation_frame_duration(self, coords, frame: number): number
	local t = needTile(self, coords, "get_tile_animation_frame_duration")
	if not t then
		return 1
	end
	return t.durs[frame + 1] or 0
end

function TileSetAtlasSource.get_tile_animation_total_duration(self, coords): number
	local t = needTile(self, coords, "get_tile_animation_total_duration")
	if not t then
		return 1
	end
	local s = 0
	for _, d in t.durs do
		s = f32(s + d)
	end
	return s
end

-- returns x, y, w, h of a frame's region (get_tile_texture_region)
local function regionOf(self, t, frame: number)
	local trs, sep, m = self.texture_region_size, self.separation, self.margins
	local w = trs.x * t.sx + sep.x * (t.sx - 1)
	local h = trs.y * t.sy + sep.y * (t.sy - 1)
	local fx, fy = frameCoords(t, frame)
	return m.x + fx * (trs.x + sep.x), m.y + fy * (trs.y + sep.y), w, h
end

function TileSetAtlasSource.get_tile_texture_region(self, coords, frame: number?)
	frame = frame or 0
	local t = needTile(self, coords, "get_tile_texture_region")
	if not t or frame < 0 or frame >= #t.durs then
		return Rect2.new(0, 0, 0, 0)
	end
	return Rect2.new(regionOf(self, t, frame))
end

function TileSetAtlasSource.get_runtime_texture(self)
	return self.texture
end

function TileSetAtlasSource.get_runtime_tile_texture_region(self, coords, frame: number?)
	frame = frame or 0
	local t = needTile(self, coords, "get_runtime_tile_texture_region")
	if not t or frame < 0 or frame >= #t.durs then
		return Rect2.new(0, 0, 0, 0)
	end
	local x, y, w, h = regionOf(self, t, frame)
	if self.use_texture_padding then
		local fx, fy = frameCoords(t, frame)
		local trs = self.texture_region_size
		x, y = fx * (trs.x + 2) + 1, fy * (trs.y + 2) + 1
	end
	return Rect2.new(x, y, w, h)
end

local function alternativeNoTransform(a: number): number
	return band(a, bit32.bnot(FLIP_H + FLIP_V + TRANSPOSE))
end
TileSetAtlasSource.alternative_no_transform = function(a)
	return alternativeNoTransform(a)
end

function TileSetAtlasSource.has_alternative_tile(self, coords, alt: number): boolean
	local t = needTile(self, coords, "has_alternative_tile")
	if not t or alt < 0 then
		return false
	end
	return t.alts[alternativeNoTransform(alt)] ~= nil
end

function TileSetAtlasSource.create_alternative_tile(self, coords, override: number?): number
	local t = needTile(self, coords, "create_alternative_tile")
	if not t then
		return -1
	end
	override = override or -1
	if override >= 0 and t.alts[override] then
		warn("Cannot create alternative tile. Another alternative exists with id " .. override)
		return -1
	end
	local id = override >= 0 and override or t.nextAlt
	t.alts[id] = newTileData(self, true)
	insertSorted(t.altIds, id)
	while t.alts[t.nextAlt] do
		t.nextAlt = (t.nextAlt % 1073741823) + 1
	end
	self:_changed()
	return id
end

function TileSetAtlasSource.remove_alternative_tile(self, coords, alt: number)
	local t = needTile(self, coords, "remove_alternative_tile")
	if not t or not t.alts[alt] then
		return
	end
	alt = alternativeNoTransform(alt)
	if alt == 0 then
		warn("Cannot remove the alternative with id 0, the base tile alternative cannot be removed.")
		return
	end
	t.alts[alt] = nil
	removeValue(t.altIds, alt)
	self:_changed()
end

function TileSetAtlasSource.get_alternative_tiles_count(self, coords): number
	local t = needTile(self, coords, "get_alternative_tiles_count")
	return t and #t.altIds or -1
end

function TileSetAtlasSource.get_alternative_tile_id(self, coords, index: number): number
	local t = needTile(self, coords, "get_alternative_tile_id")
	if not t then
		return -1
	end
	return t.altIds[alternativeNoTransform(index) + 1] or -1
end

function TileSetAtlasSource.get_next_alternative_tile_id(self, coords): number
	local t = needTile(self, coords, "get_next_alternative_tile_id")
	return t and t.nextAlt or -1
end

function TileSetAtlasSource.get_tile_data(self, coords, alt: number)
	local t = needTile(self, coords, "get_tile_data")
	if not t then
		return nil
	end
	local td = t.alts[alternativeNoTransform(alt)]
	if not td then
		warn("TileSetAtlasSource has no alternative with id " .. tostring(alt) .. " for tile coords " .. tostring(coords))
	end
	return td
end

function TileSetAtlasSource.has_tiles_outside_texture(self): boolean
	local gs = textureSize(self.texture) and self:get_atlas_grid_size()
	if not gs then
		return false
	end
	for _, t in self._tiles do
		if t.x + t.sx > gs.x or t.y + t.sy > gs.y then
			return true
		end
	end
	return false
end

function TileSetAtlasSource.clear_tiles_outside_texture(self)
	local gs = textureSize(self.texture) and self:get_atlas_grid_size()
	if not gs then
		return
	end
	for _, k in table.clone(self._ids) do
		local t = self._tiles[k]
		if t.x + t.sx > gs.x or t.y + t.sy > gs.y then
			self:remove_tile(vcreate(t.x, t.y, 0))
		end
	end
end

-- TileSetAtlasSource::_set: "X:Y/..." keys, applied in file order
function TileSetAtlasSource._setprop(self, key: string, v): boolean
	local xs, ys, rest = string.match(key, "^(%-?%d+):(%-?%d+)/?(.*)$")
	if not xs then
		return false
	end
	local x, y = tonumber(xs), tonumber(ys)
	local coords = vcreate(x, y, 0)
	local t = tileAt(self, coords)
	if not t then
		TileSetAtlasSource.create_tile(self, coords)
		t = tileAt(self, coords)
	end
	if rest == "" then
		return true
	end
	local c1, c2 = string.match(rest, "^([^/]+)/?(.*)$")
	if not t then
		return true -- Godot: the setters below fail (no tile); the key is consumed
	end
	if c1 == "size_in_atlas" then
		TileSetAtlasSource.move_tile_in_atlas(self, coords, coords, v)
	elseif c1 == "next_alternative_id" then
		t.nextAlt = v
	elseif c1 == "animation_columns" then
		TileSetAtlasSource.set_tile_animation_columns(self, coords, v)
	elseif c1 == "animation_separation" then
		TileSetAtlasSource.set_tile_animation_separation(self, coords, v)
	elseif c1 == "animation_speed" then
		TileSetAtlasSource.set_tile_animation_speed(self, coords, v)
	elseif c1 == "animation_mode" then
		TileSetAtlasSource.set_tile_animation_mode(self, coords, v)
	elseif c1 == "animation_frames_count" then
		TileSetAtlasSource.set_tile_animation_frames_count(self, coords, v)
	elseif string.sub(c1, 1, 16) == "animation_frame_" then
		local frame = intKey(string.sub(c1, 17))
		if frame and c2 == "duration" then
			if frame >= #t.durs then
				TileSetAtlasSource.set_tile_animation_frames_count(self, coords, frame + 1)
			end
			TileSetAtlasSource.set_tile_animation_frame_duration(self, coords, frame, v)
		end
	else
		local alt = intKey(c1)
		if alt and alt ~= -1 then
			local td = t.alts[alt]
			if not td then
				TileSetAtlasSource.create_alternative_tile(self, coords, alt)
				td = t.alts[alt]
				if not td then
					return true
				end
			end
			if c2 ~= "" then
				TileData._setkey(td, c2, v)
			end
		end
	end
	return true
end

function TileSetAtlasSource._set_tile_set(self, ts)
	self._tileset = ts
	for _, t in self._tiles do
		for _, td in t.alts do
			td._tileset = ts
			td._source = self
			td:_sync()
		end
	end
end

function TileSetAtlasSource._each_tile_data(self, fn)
	for _, t in self._tiles do
		for _, td in t.alts do
			fn(td)
		end
	end
end

function TileSetAtlasSource._duplicated(copy, orig)
	copy._tileset = nil
	copy.changed = nil
	local tiles = {}
	for k, t in orig._tiles do
		local nt = table.clone(t)
		nt.durs = table.clone(t.durs)
		nt.altIds = table.clone(t.altIds)
		local alts = {}
		for id, td in t.alts do
			local c = copyTileData(td)
			c._source = copy
			alts[id] = c
		end
		nt.alts = alts
		tiles[k] = nt
	end
	copy._tiles = tiles
	copy._ids = table.clone(orig._ids)
	copy._cover = table.clone(orig._cover)
end

---------------------------------------------------------------------------------------------
-- TileSet (tile_set.cpp: TileSet)
---------------------------------------------------------------------------------------------
local TileSet = Class.native("TileSet", Resource)
TileSet.TILE_SHAPE_SQUARE = 0
TileSet.TILE_SHAPE_ISOMETRIC = 1
TileSet.TILE_SHAPE_HALF_OFFSET_SQUARE = 2
TileSet.TILE_SHAPE_HEXAGON = 3
TileSet.INVALID_SOURCE = -1
Class.prop(TileSet, "tile_size", vcreate(16, 16, 0))
Class.prop(TileSet, "tile_shape", 0)
Class.prop(TileSet, "tile_layout", 0)
Class.prop(TileSet, "tile_offset_axis", 0)
Class.prop(TileSet, "uv_clipping", false)
TileSet._version = 0
TileSet._next_source_id = 0

function TileSet.__init(self)
	self._sources = {} -- id -> source
	self._ids = {} -- sorted source ids
	self._phys = {} -- { layer, mask, priority, material }
	self._nav = {} -- layers bitmask per navigation layer
	self._custom = {} -- { name, type }
	self._terrain = {} -- terrain sets (raw)
	self._occl = {} -- occlusion layers (raw)
	self._users = setmetatable({}, { __mode = "k" }) -- TileMaps using this TileSet
end

function TileSet._changed(self)
	self._version += 1
	for user in self._users do
		user:_tileset_changed(self)
	end
	emitChanged(self)
end
TileSet.emit_changed = TileSet._changed

function TileSet.set_tile_size(self, v)
	if v.x < 1 or v.y < 1 then
		warn("TileSet.set_tile_size: invalid size")
		return
	end
	self.tile_size = vcreate(trunc(v.x), trunc(v.y), 0)
	self:_changed()
end

function TileSet.set_tile_shape(self, v)
	self.tile_shape = v
	self:_changed()
end

function TileSet.get_next_source_id(self): number
	return self._next_source_id
end

local function computeNextSourceId(self)
	while self._sources[self._next_source_id] do
		self._next_source_id = (self._next_source_id + 1) % 1073741824
	end
end

function TileSet.add_source(self, source, override: number?): number
	override = override or -1
	if source == nil then
		warn("TileSet.add_source: null source")
		return -1
	end
	if override >= 0 and self._sources[override] then
		warn("Cannot create TileSet atlas source. Another atlas source exists with id " .. override)
		return -1
	end
	if override < -1 then
		warn("Provided source ID " .. override .. " is not valid. Negative source IDs are not allowed.")
		return -1
	end
	local id = override >= 0 and override or self._next_source_id
	self._sources[id] = source
	insertSorted(self._ids, id)
	local old = source._tileset
	if old and old ~= self then
		old:remove_source_ptr(source)
	end
	if source._set_tile_set then
		source:_set_tile_set(self)
	else
		source._tileset = self
	end
	computeNextSourceId(self)
	self:_changed()
	return id
end

function TileSet.remove_source(self, id: number)
	local s = self._sources[id]
	if not s then
		warn("Cannot remove TileSet atlas source. No tileset atlas source with id " .. tostring(id))
		return
	end
	if s._set_tile_set then
		s:_set_tile_set(nil)
	else
		s._tileset = nil
	end
	self._sources[id] = nil
	removeValue(self._ids, id)
	self:_changed()
end

function TileSet.remove_source_ptr(self, source)
	for id, s in self._sources do
		if s == source then
			TileSet.remove_source(self, id)
			return
		end
	end
end

function TileSet.set_source_id(self, id: number, newId: number)
	if newId < 0 or not self._sources[id] or id == newId then
		return
	end
	if self._sources[newId] then
		warn("Cannot change TileSet atlas source ID. Another atlas source exists with id " .. newId)
		return
	end
	self._sources[newId] = self._sources[id]
	self._sources[id] = nil
	removeValue(self._ids, id)
	insertSorted(self._ids, newId)
	computeNextSourceId(self)
	self:_changed()
end

function TileSet.has_source(self, id: number): boolean
	return self._sources[id] ~= nil
end

function TileSet.get_source(self, id: number)
	local s = self._sources[id]
	if not s then
		warn("No TileSet atlas source with id " .. tostring(id))
	end
	return s
end

function TileSet.get_source_count(self): number
	return #self._ids
end

function TileSet.get_source_id(self, index: number): number
	local id = self._ids[index + 1]
	if id == nil then
		warn("TileSet.get_source_id: index out of range")
		return -1
	end
	return id
end

local function eachTileData(self, fn)
	for _, s in self._sources do
		if s._each_tile_data then
			s:_each_tile_data(fn)
		end
	end
end

-- physics layers
function TileSet.get_physics_layers_count(self): number
	return #self._phys
end

function TileSet.add_physics_layer(self, index: number?)
	index = index or -1
	if index < 0 then
		index = #self._phys
	end
	if index > #self._phys then
		warn("TileSet.add_physics_layer: index out of range")
		return
	end
	table.insert(self._phys, index + 1, { layer = 1, mask = 1, priority = 1, material = nil })
	eachTileData(self, function(td)
		table.insert(td._phys, index + 1, false)
	end)
	self:_changed()
end

function TileSet.move_physics_layer(self, from: number, to: number)
	local list = self._phys
	if from < 0 or from >= #list or to < 0 or to > #list then
		return
	end
	local function mv(l)
		table.insert(l, to + 1, l[from + 1])
		table.remove(l, to < from and from + 2 or from + 1)
	end
	mv(list)
	eachTileData(self, function(td)
		mv(td._phys)
	end)
	self:_changed()
end

function TileSet.remove_physics_layer(self, index: number)
	if index < 0 or index >= #self._phys then
		return
	end
	table.remove(self._phys, index + 1)
	eachTileData(self, function(td)
		table.remove(td._phys, index + 1)
	end)
	self:_changed()
end

local function physAt(self, i: number, what: string)
	local l = self._phys[i + 1]
	if not l then
		warn("TileSet." .. what .. ": physics layer index " .. tostring(i) .. " out of range")
	end
	return l
end

function TileSet.set_physics_layer_collision_layer(self, i: number, v: number)
	local l = physAt(self, i, "set_physics_layer_collision_layer")
	if l then
		l.layer = v
		self:_changed()
	end
end

function TileSet.get_physics_layer_collision_layer(self, i: number): number
	local l = physAt(self, i, "get_physics_layer_collision_layer")
	return l and l.layer or 0
end

function TileSet.set_physics_layer_collision_mask(self, i: number, v: number)
	local l = physAt(self, i, "set_physics_layer_collision_mask")
	if l then
		l.mask = v
		self:_changed()
	end
end

function TileSet.get_physics_layer_collision_mask(self, i: number): number
	local l = physAt(self, i, "get_physics_layer_collision_mask")
	return l and l.mask or 0
end

function TileSet.set_physics_layer_collision_priority(self, i: number, v: number)
	local l = physAt(self, i, "set_physics_layer_collision_priority")
	if l then
		l.priority = v
		self:_changed()
	end
end

function TileSet.get_physics_layer_collision_priority(self, i: number): number
	local l = physAt(self, i, "get_physics_layer_collision_priority")
	return l and l.priority or 0
end

function TileSet.set_physics_layer_physics_material(self, i: number, m)
	local l = physAt(self, i, "set_physics_layer_physics_material")
	if l then
		l.material = m
	end
end

function TileSet.get_physics_layer_physics_material(self, i: number)
	local l = physAt(self, i, "get_physics_layer_physics_material")
	return l and l.material or nil
end

-- navigation / custom data / terrains / occlusion (data only)
function TileSet.get_navigation_layers_count(self): number
	return #self._nav
end

function TileSet.add_navigation_layer(self, index: number?)
	index = index or -1
	if index < 0 then
		index = #self._nav
	end
	table.insert(self._nav, index + 1, 1)
	self:_changed()
end

function TileSet.set_navigation_layer_layers(self, i: number, v: number)
	if self._nav[i + 1] == nil then
		return
	end
	self._nav[i + 1] = v
	self:_changed()
end

function TileSet.get_navigation_layer_layers(self, i: number): number
	return self._nav[i + 1] or 0
end

function TileSet.get_custom_data_layers_count(self): number
	return #self._custom
end

function TileSet.add_custom_data_layer(self, index: number?)
	index = index or -1
	if index < 0 then
		index = #self._custom
	end
	table.insert(self._custom, index + 1, { name = "", type = 0 })
	self:_changed()
end

function TileSet.get_custom_data_layer_by_name(self, name: string): number
	for i, l in self._custom do
		if l.name == name then
			return i - 1
		end
	end
	return -1
end

function TileSet.set_custom_data_layer_name(self, i: number, name: string)
	local l = self._custom[i + 1]
	if l then
		l.name = name
	end
end

function TileSet.get_custom_data_layer_name(self, i: number): string
	local l = self._custom[i + 1]
	return l and l.name or ""
end

function TileSet.set_custom_data_layer_type(self, i: number, t: number)
	local l = self._custom[i + 1]
	if l then
		l.type = t
	end
end

function TileSet.get_custom_data_layer_type(self, i: number): number
	local l = self._custom[i + 1]
	return l and l.type or 0
end

function TileSet.get_terrain_sets_count(self): number
	return #self._terrain
end

function TileSet.get_terrain_set_mode(self, i: number): number
	local s = self._terrain[i + 1]
	return s and s.mode or 0
end

function TileSet.get_terrains_count(self, i: number): number
	local s = self._terrain[i + 1]
	return s and #s.terrains or 0
end

function TileSet.get_terrain_name(self, set: number, i: number): string
	local s = self._terrain[set + 1]
	local t = s and s.terrains[i + 1]
	return t and t.name or ""
end

function TileSet.get_terrain_color(self, set: number, i: number)
	local s = self._terrain[set + 1]
	local t = s and s.terrains[i + 1]
	return t and t.color or WHITE
end

function TileSet.get_occlusion_layers_count(self): number
	return #self._occl
end

-- proxies are not used by the game: identity mapping
function TileSet.map_tile_proxy(_self, source: number, coords, alt: number)
	return Array.from({ source, coords, alt }, 3)
end

-- square tiles only (the game uses no other tile shape)
function TileSet.map_to_local(self, pos)
	local ts = self.tile_size
	return (vcreate(trunc(pos.x), trunc(pos.y), 0) + vcreate(0.5, 0.5, 0)) * ts
end

function TileSet.local_to_map(self, pos)
	local ts = self.tile_size
	-- float32 like Godot (Vector2 math), z kept 0
	return vfloor(vcreate(pos.x / ts.x + 0.00005, pos.y / ts.y + 0.00005, 0))
end

local NEIGHBOR_OFFSETS = {
	[0] = vcreate(1, 0, 0), -- right side
	[4] = vcreate(0, 1, 0), -- bottom side
	[8] = vcreate(-1, 0, 0), -- left side
	[12] = vcreate(0, -1, 0), -- top side
	[3] = vcreate(1, 1, 0), -- bottom right corner
	[7] = vcreate(-1, 1, 0), -- bottom left corner
	[11] = vcreate(-1, -1, 0), -- top left corner
	[15] = vcreate(1, -1, 0), -- top right corner
}

function TileSet.is_existing_neighbor(self, n: number): boolean
	return self.tile_shape == 0 and NEIGHBOR_OFFSETS[n] ~= nil
end

function TileSet.get_neighbor_cell(_self, coords, n: number)
	local o = NEIGHBOR_OFFSETS[n]
	local c = vcreate(trunc(coords.x), trunc(coords.y), 0)
	if not o then
		return c
	end
	return c + o
end

function TileSet.get_surrounding_cells(_self, coords)
	local c = vcreate(trunc(coords.x), trunc(coords.y), 0)
	return Array.from({ c + NEIGHBOR_OFFSETS[0], c + NEIGHBOR_OFFSETS[4], c + NEIGHBOR_OFFSETS[8], c + NEIGHBOR_OFFSETS[12] }, 4)
end

-- Godot 3 TileSet compatibility (TileSet::_set "N/..." keys + _compatibility_conversion)
local function compatConvert(self)
	local data = self._compat
	if not data then
		return
	end
	self._compatMap = self._compatMap or {}
	self._compatSizes = self._compatSizes or {}
	local ids = {}
	for id in data do
		ids[#ids + 1] = id
	end
	table.sort(ids)
	for _, id in ids do
		local ctd = data[id]
		local atlas = Class.instantiate(TileSetAtlasSource)
		local sourceId = TileSet.add_source(self, atlas)
		atlas:set_texture(ctd.texture)
		if ctd.tile_mode == 0 then
			local region = ctd.region or Rect2.new(0, 0, 0, 0)
			atlas:set_margins(region.position)
			atlas:set_texture_region_size(region.size)
			local coords = V0
			local map = {}
			for flags = 0, 7 do
				local fh, fv, tr = band(flags, 1) ~= 0, band(flags, 2) ~= 0, band(flags, 4) ~= 0
				local alt = 0
				if not atlas:has_tile(coords) then
					atlas:create_tile(coords)
				else
					alt = atlas:create_alternative_tile(coords)
				end
				map[flags] = { sourceId, coords, alt }
				local td = atlas:get_tile_data(coords, alt)
				if td then
					td.flip_h, td.flip_v, td.transpose = fh, fv, tr
					td.material = ctd.material
					td.modulate = ctd.modulate or WHITE
					td.z_index = ctd.z_index or 0
					local shapes = ctd.shapes
					if shapes and #shapes > 0 then
						if #self._phys < 1 then
							TileSet.add_physics_layer(self)
						end
						for _, csd in shapes do
							local shape = csd.shape
							-- only ConvexPolygonShape2D is converted (the 3.x editor default)
							local pts = shape and type(shape) == "table" and shape.is_class and shape:is_class("ConvexPolygonShape2D") and shape.points
							if pts and (csd.coords == nil or csd.coords == coords) then
								local half = region.size / 2
								local t = table.create(pts.n)
								for i = 0, pts.n - 1 do
									local p = pts[i]
									local xf = csd.transform
									if xf then
										p = xf.x * p.x + xf.y * p.y + xf.origin
									end
									p -= half
									-- Godot's xform: flips scale the basis, transpose swaps its columns,
									-- so the point is transposed first, then flipped
									local x, y = p.x, p.y
									if tr then
										x, y = y, x
									end
									if fh then
										x = -x
									end
									if fv then
										y = -y
									end
									t[i] = vcreate(x, y, 0)
								end
								t.n = pts.n
								local count = td:get_collision_polygons_count(0)
								td:set_collision_polygons_count(0, count + 1)
								td:set_collision_polygon_one_way(0, count, csd.one_way or false)
								td:set_collision_polygon_one_way_margin(0, count, csd.one_way_margin or 1)
								td:set_collision_polygon_points(0, count, Array.wrap(t))
							end
						end
					end
				end
			end
			self._compatMap[id] = map
			local sk = region.size.x * 65536 + region.size.y
			self._compatSizes[sk] = (self._compatSizes[sk] or 0) + 1
		elseif ctd.tile_mode == 1 then
			warn("Could not convert 3.x autotiles to 4.x. This operation cannot be done automatically, autotiles must be re-created using the terrain system.")
		else
			warn("TileSet: Godot 3 atlas tiles are not converted by this runtime")
		end
	end
	local best, bestCount = nil, 0
	for sk, cnt in self._compatSizes do
		if cnt > bestCount then
			best, bestCount = sk, cnt
		end
	end
	if best then
		TileSet.set_tile_size(self, vcreate(best // 65536, best % 65536, 0))
	end
	self._compat = nil
end

function TileSet.compatibility_tilemap_map(self, id: number, _coords, fh: boolean, fv: boolean, tr: boolean)
	local map = self._compatMap and self._compatMap[id]
	if not map then
		return nil
	end
	return map[(fh and 1 or 0) + (fv and 2 or 0) + (tr and 4 or 0)]
end

function TileSet._setprop(self, key: string, v): boolean
	local c0, c1, c2 = string.match(key, "^([^/]+)/?([^/]*)/?(.*)$")
	if not c0 then
		return false
	end
	local num = intKey(c0)
	if num ~= nil then
		-- Godot 3 compatibility data
		self._compat = self._compat or {}
		local ctd = self._compat[num]
		if not ctd then
			ctd = { tile_mode = 0, modulate = WHITE, z_index = 0 }
			self._compat[num] = ctd
		end
		local what = c2 ~= "" and (c1 .. "/" .. c2) or c1
		if what == "name" or what == "texture" or what == "tex_offset" or what == "material" or what == "modulate" or what == "region" or what == "tile_mode" then
			ctd[what] = v
		elseif what == "shapes" then
			local list = {}
			if v then
				for i = 0, v.n - 1 do
					local d = v[i]
					local csd = { one_way = false, one_way_margin = 1 }
					for _, k in d do
						local val = d[k]
						if k == "autotile_coord" then
							csd.coords = val
						elseif k == "one_way" then
							csd.one_way = val
						elseif k == "one_way_margin" then
							csd.one_way_margin = val
						elseif k == "shape" then
							csd.shape = val
						elseif k == "shape_transform" then
							csd.transform = val
						end
					end
					list[#list + 1] = csd
				end
			end
			ctd.shapes = list
		elseif what == "z_index" then
			ctd.z_index = v
			compatConvert(self)
		elseif string.sub(what, 1, 8) == "autotile" or what == "occluder" or what == "navigation" or what == "shape" or what == "shape_offset" or what == "shape_transform" or what == "shape_one_way" or what == "shape_one_way_margin" or what == "occluder_offset" or what == "navigation_offset" then
			ctd[what] = v
		else
			return false
		end
		return true
	end
	local idx = string.match(c0, "^physics_layer_(%d+)$")
	if idx and c2 == "" then
		local i = tonumber(idx)
		if c1 == "collision_layer" or c1 == "collision_mask" or c1 == "collision_priority" or c1 == "physics_material" then
			while i >= #self._phys do
				TileSet.add_physics_layer(self)
			end
			local l = self._phys[i + 1]
			if c1 == "collision_layer" then
				l.layer = v
			elseif c1 == "collision_mask" then
				l.mask = v
			elseif c1 == "collision_priority" then
				l.priority = v
			else
				l.material = v
			end
			self:_changed()
			return true
		end
		return false
	end
	idx = string.match(c0, "^navigation_layer_(%d+)$")
	if idx and c1 == "layers" then
		local i = tonumber(idx)
		while i >= #self._nav do
			TileSet.add_navigation_layer(self)
		end
		self._nav[i + 1] = v
		return true
	end
	idx = string.match(c0, "^custom_data_layer_(%d+)$")
	if idx then
		local i = tonumber(idx)
		while i >= #self._custom do
			TileSet.add_custom_data_layer(self)
		end
		if c1 == "name" then
			self._custom[i + 1].name = v
		elseif c1 == "type" then
			self._custom[i + 1].type = v
		else
			return false
		end
		return true
	end
	idx = string.match(c0, "^terrain_set_(%d+)$")
	if idx then
		local i = tonumber(idx)
		while i >= #self._terrain do
			self._terrain[#self._terrain + 1] = { mode = 0, terrains = {} }
		end
		local set = self._terrain[i + 1]
		if c1 == "mode" then
			set.mode = v
			return true
		end
		local ti = string.match(c1, "^terrain_(%d+)$")
		if ti then
			local j = tonumber(ti)
			while j >= #set.terrains do
				set.terrains[#set.terrains + 1] = { name = "", color = WHITE }
			end
			if c2 == "name" then
				set.terrains[j + 1].name = v
			elseif c2 == "color" then
				set.terrains[j + 1].color = v
			else
				return false
			end
			return true
		end
		return false
	end
	idx = string.match(c0, "^occlusion_layer_(%d+)$")
	if idx then
		local i = tonumber(idx)
		while i >= #self._occl do
			self._occl[#self._occl + 1] = {}
		end
		self._occl[i + 1][c1] = v
		return true
	end
	if c0 == "sources" then
		local id = intKey(c1)
		if id ~= nil and c2 == "" then
			if self._sources[id] then
				TileSet.remove_source(self, id)
			end
			TileSet.add_source(self, v, id)
			return true
		end
		return false
	end
	if c0 == "tile_proxies" or string.match(c0, "^pattern_%d+$") then
		self[key] = v
		return true
	end
	return false
end

-- Resource.duplicate(): sources are PROPERTY_USAGE_ALWAYS_DUPLICATE (copied, not shared)
function TileSet._duplicated(copy, orig)
	copy._users = setmetatable({}, { __mode = "k" })
	copy.changed = nil
	copy._version = 0
	local phys = {}
	for i, l in orig._phys do
		phys[i] = table.clone(l)
	end
	copy._phys = phys
	copy._nav = table.clone(orig._nav)
	copy._custom = {}
	for i, l in orig._custom do
		copy._custom[i] = table.clone(l)
	end
	copy._terrain = orig._terrain
	copy._occl = orig._occl
	copy._sources = {}
	copy._ids = {}
	copy._next_source_id = 0
	for _, id in orig._ids do
		local s = orig._sources[id]
		local dup = s.duplicate and s:duplicate() or s
		dup._tileset = nil
		TileSet.add_source(copy, dup, id)
	end
end

---------------------------------------------------------------------------------------------
-- TileMap (tile_map.cpp / tile_map_layer.cpp)
---------------------------------------------------------------------------------------------
local TileMap = Class.native("TileMap", Node2D)
TileMap.VISIBILITY_MODE_DEFAULT = 0
TileMap.VISIBILITY_MODE_FORCE_HIDE = 2
TileMap.VISIBILITY_MODE_FORCE_SHOW = 1
Class.signal(TileMap, "changed")
TileMap._drawable = true
TileMap._tiles_version = 0
TileMap._has_animated = false
TileMap._z_offset = 0
TileMap._format = 2 -- TILE_MAP_DATA_FORMAT_3
TileMap._merge_full_cells = true -- physics: merge full-cell squares into rectangles

local function newLayer(index: number)
	return {
		name = "Layer" .. index, enabled = true, modulate = WHITE, ysort = false, ysortOrigin = 0, z = 0,
		nav = true, quads = {}, order = buffer.create(64), orderN = 0, pending = 0, rect = nil,
	}
end

function TileMap.__init(self)
	self._layers = { newLayer(0) }
	-- palette: index -> source, atlas x, atlas y, alternative; key -> index
	self._palSrc, self._palAx, self._palAy, self._palAlt = {}, {}, {}, {}
	self._palIdx = {}
	self._palN = 0
	self._tpl = nil -- draw templates (rebuilt lazily)
end

local function bumpVersion(self)
	self._tiles_version += 1
	self._tpl = nil
	self._rectCache = nil
end

local queuePhysics, queueCleanup

function TileMap._tileset_changed(self, _ts)
	bumpVersion(self)
	self._physPal = nil
	queuePhysics(self)
	Object._emit(self, "changed")
end

Class.prop(TileMap, "tile_set", nil, function(self, ts)
	local old = self.tile_set
	if old == ts then
		return
	end
	if old then
		old._users[self] = nil
	end
	self.tile_set = ts
	if ts then
		ts._users[self] = true
	end
	TileMap._tileset_changed(self, ts)
end)
function TileMap.set_tileset(self, ts)
	TileMap.set_tile_set(self, ts)
end
function TileMap.get_tileset(self)
	return self.tile_set
end

Class.prop(TileMap, "rendering_quadrant_size", 16, function(self, v)
	if v < 1 then
		warn("TileMapQuadrant size cannot be smaller than 1.")
		return
	end
	self.rendering_quadrant_size = v
	bumpVersion(self)
	Object._emit(self, "changed")
end)
Class.prop(TileMap, "collision_animatable", false)
Class.prop(TileMap, "collision_visibility_mode", 0)
Class.prop(TileMap, "navigation_visibility_mode", 0)

-- palette ------------------------------------------------------------------------------------
local function palKey(src: number, ax: number, ay: number, alt: number)
	if src >= 0 and src < 32 and ax >= 0 and ax < 65536 and ay >= 0 and ay < 65536 and alt >= 0 and alt < 65536 then
		return ((src * 65536 + ax) * 65536 + ay) * 65536 + alt
	end
	return src .. ":" .. ax .. ":" .. ay .. ":" .. alt
end

local function palette(self, src: number, ax: number, ay: number, alt: number): number
	local k = palKey(src, ax, ay, alt)
	local i = self._palIdx[k]
	if i then
		return i
	end
	i = self._palN + 1
	if i >= PENDING then
		error("TileMap: more than 65534 distinct tiles in one TileMap")
	end
	self._palN = i
	self._palSrc[i], self._palAx[i], self._palAy[i], self._palAlt[i] = src, ax, ay, alt
	self._palIdx[k] = i
	self._tpl = nil
	return i
end

-- cell store ---------------------------------------------------------------------------------
local QOFF = 1048576 -- 2^20
local function qkey(qx: number, qy: number): number
	return (qy + QOFF) * 2097152 + (qx + QOFF)
end

local function getRaw(L, x: number, y: number): number
	local qx, qy = x // QS, y // QS
	local Q = L.quads[qkey(qx, qy)]
	if not Q then
		return 0
	end
	return readu16(Q.cells, ((y - qy * QS) * QS + (x - qx * QS)) * 2)
end

local function orderAppend(L, x: number, y: number)
	local n = L.orderN
	local buf = L.order
	if (n + 1) * 8 > buffer.len(buf) then
		local nb = buffer.create(buffer.len(buf) * 2)
		buffer.copy(nb, 0, buf, 0, n * 8)
		L.order = nb
		buf = nb
	end
	writei32(buf, n * 8, x)
	writei32(buf, n * 8 + 4, y)
	L.orderN = n + 1
end

-- Store palette index `pi` (0 = erase) at (x, y). Returns true when something changed.
local function setRaw(self, L, x: number, y: number, pi: number): boolean
	local qx, qy = x // QS, y // QS
	local qk = qkey(qx, qy)
	local Q = L.quads[qk]
	local off = ((y - qy * QS) * QS + (x - qx * QS)) * 2
	local cur = Q and readu16(Q.cells, off) or 0
	if pi == 0 then
		if cur == 0 or cur == PENDING then
			return false
		end
		writeu16(Q.cells, off, PENDING)
		L.pending += 1
		queueCleanup(self)
	else
		if cur == pi then
			return false
		end
		if not Q then
			Q = { qx = qx, qy = qy, n = 0, cells = buffer.create(QS * QS * 2) }
			L.quads[qk] = Q
		end
		if cur == 0 then
			orderAppend(L, x, y)
			Q.n += 1
		elseif cur == PENDING then
			L.pending -= 1
		end
		writeu16(Q.cells, off, pi)
	end
	L.rect = nil
	return true
end

-- remove cells marked PENDING (end of TileMapLayer::_internal_update)
local function cleanupLayer(L)
	if L.pending == 0 then
		return
	end
	local buf, n = L.order, L.orderN
	local quads = L.quads
	local w = 0
	for i = 0, n - 1 do
		local x, y = readi32(buf, i * 8), readi32(buf, i * 8 + 4)
		local qx, qy = x // QS, y // QS
		local qk = qkey(qx, qy)
		local Q = quads[qk]
		local off = ((y - qy * QS) * QS + (x - qx * QS)) * 2
		if readu16(Q.cells, off) == PENDING then
			writeu16(Q.cells, off, 0)
			Q.n -= 1
			if Q.n == 0 then
				quads[qk] = nil
			end
		else
			if w ~= i then
				writei32(buf, w * 8, x)
				writei32(buf, w * 8 + 4, y)
			end
			w += 1
		end
	end
	L.orderN = w
	L.pending = 0
end

local function cleanupAll(self)
	self._cleanupQueued = false
	for _, L in self._layers do
		cleanupLayer(L)
	end
end

function queueCleanup(self)
	if self._cleanupQueued or not self._tree then
		return
	end
	self._cleanupQueued = true
	Signal.defer(cleanupAll, self)
end

local function cellChanged(self)
	bumpVersion(self)
	queuePhysics(self)
end

-- layer access -------------------------------------------------------------------------------
local function layerAt(self, layer: number, what: string)
	local layers = self._layers
	if layer < 0 then
		layer = #layers + layer
	end
	local L = layers[layer + 1]
	if not L then
		warn("TileMap." .. what .. ": layer index " .. tostring(layer) .. " out of range")
	end
	return L
end

local function cellXY(coords): (number, number)
	local x, y = coords.x, coords.y
	if x ~= x // 1 then
		x = trunc(x)
	end
	if y ~= y // 1 then
		y = trunc(y)
	end
	return x, y
end

function TileMap.get_layers_count(self): number
	return #self._layers
end

function TileMap.add_layer(self, to: number)
	local layers = self._layers
	if to < 0 then
		to = #layers + to + 1
	end
	if to < 0 or to > #layers then
		warn("TileMap.add_layer: index out of range")
		return
	end
	table.insert(layers, to + 1, newLayer(to))
	cellChanged(self)
	Object._emit(self, "changed")
end

function TileMap.move_layer(self, layer: number, to: number)
	local layers = self._layers
	if layer < 0 or layer >= #layers or to < 0 or to > #layers then
		warn("TileMap.move_layer: index out of range")
		return
	end
	local L = layers[layer + 1]
	table.insert(layers, to + 1, L)
	table.remove(layers, to < layer and layer + 2 or layer + 1)
	cellChanged(self)
	Object._emit(self, "changed")
end

function TileMap.remove_layer(self, layer: number)
	local layers = self._layers
	if layer < 0 or layer >= #layers then
		warn("TileMap.remove_layer: index out of range")
		return
	end
	table.remove(layers, layer + 1)
	cellChanged(self)
	Object._emit(self, "changed")
end

local LAYER_FIELDS = {
	name = "name", enabled = "enabled", modulate = "modulate", y_sort_enabled = "ysort",
	y_sort_origin = "ysortOrigin", z_index = "z", navigation_enabled = "nav",
}

for prop, field in LAYER_FIELDS do
	local getterName = (prop == "enabled" or prop == "y_sort_enabled" or prop == "navigation_enabled") and ("is_layer_" .. prop) or ("get_layer_" .. prop)
	TileMap["set_layer_" .. prop] = function(self, layer: number, v)
		local L = layerAt(self, layer, "set_layer_" .. prop)
		if not L then
			return
		end
		if prop == "enabled" or prop == "y_sort_enabled" or prop == "navigation_enabled" then
			v = v and true or false
		end
		L[field] = v
		cellChanged(self)
	end
	TileMap[getterName] = function(self, layer: number)
		local L = layerAt(self, layer, getterName)
		if not L then
			return nil
		end
		return L[field]
	end
end

-- tile_data decoding (TileMap::_set_tile_map_data_using_compatibility_format)
-- Godot 4.5.1 refuses formats 0 and 1 here: its `#ifndef DISABLE_DEPRECATED` guard is inverted, so
-- regular builds fail with the message below and load no cells. ACCEPT_OLD_FORMATS = true decodes
-- them as Godot 4.0-4.2 did (flags in bits 29-31, mapped through the TileSet's compatibility map).
local ACCEPT_OLD_FORMATS = false

local function setTileData(self, layerIndex: number, data)
	local L = self._layers[layerIndex + 1]
	local format = self._format
	if format ~= 2 and not ACCEPT_OLD_FORMATS then
		warn("Old TileMap data format detected despite DISABLE_DEPRECATED being set compilation time.")
		return
	end
	local stride = format >= 1 and 3 or 2
	local c = data and data.n or 0
	if c % stride ~= 0 then
		warn(string.format("Corrupted tile data. Got size: %d. Expected modulo: %d", c, stride))
		return
	end
	-- layers[p_layer]->clear()
	for _, Q in L.quads do
		local cells = Q.cells
		for off = 0, QS * QS * 2 - 2, 2 do
			local v = readu16(cells, off)
			if v ~= 0 and v ~= PENDING then
				writeu16(cells, off, PENDING)
				L.pending += 1
			end
		end
	end
	if L.pending > 0 then
		queueCleanup(self)
	end
	L.rect = nil
	local ts = self.tile_set
	for i = 0, c - 1, stride do
		local a = rawget(data, i)
		local b = rawget(data, i + 1)
		local x = band(a, 0xFFFF)
		if x >= 32768 then
			x -= 65536
		end
		local y = rshift(a, 16)
		if y >= 32768 then
			y -= 65536
		end
		local src, ax, ay, alt
		if format == 2 then
			local d = rawget(data, i + 2)
			src, ax, ay, alt = band(b, 0xFFFF), rshift(b, 16), band(d, 0xFFFF), rshift(d, 16)
		else
			local v = band(b, 0xFFFFFFFF)
			local fh = band(v, 0x20000000) ~= 0
			local fv = band(v, 0x40000000) ~= 0
			local tr = band(v, 0x80000000) ~= 0
			v = band(v, 0x1FFFFFFF)
			local cx, cy = 0, 0
			if format == 1 then
				local d = rawget(data, i + 2)
				cx, cy = band(d, 0xFFFF), rshift(d, 16)
				if cx >= 32768 then
					cx -= 65536
				end
				if cy >= 32768 then
					cy -= 65536
				end
			end
			if ts then
				local m = ts:compatibility_tilemap_map(v, vcreate(cx, cy, 0), fh, fv, tr)
				if m then
					src, ax, ay, alt = m[1], m[2].x, m[2].y, m[3]
				else
					warn(string.format("No valid tile in Tileset for: tile:%d coords:(%d, %d)", v, cx, cy))
				end
			else
				src, ax, ay, alt = v, cx, cy, (fh and 1 or 0) + (fv and 2 or 0) + (tr and 4 or 0)
			end
		end
		if src then
			setRaw(self, L, x, y, palette(self, src, ax, ay, alt))
		end
	end
	cellChanged(self)
end

-- TileMap::_set for "format", "cell_quadrant_size", "layer_N/<prop>"
function TileMap._setprop(self, key: string, v): boolean
	if key == "format" then
		if type(v) == "number" then
			self._format = v
			return true
		end
		return false
	elseif key == "cell_quadrant_size" then
		TileMap.set_rendering_quadrant_size(self, v)
		return true
	end
	local idx, prop = string.match(key, "^layer_(%d+)/(.+)$")
	if not idx then
		return false
	end
	local i = tonumber(idx)
	if prop ~= "tile_data" and LAYER_FIELDS[prop] == nil then
		return false
	end
	local layers = self._layers
	while i >= #layers do
		layers[#layers + 1] = newLayer(#layers)
	end
	if prop == "tile_data" then
		setTileData(self, i, v)
		Object._emit(self, "changed")
	else
		TileMap["set_layer_" .. prop](self, i, v)
	end
	return true
end

-- cells API ----------------------------------------------------------------------------------
function TileMap.set_cell(self, layer: number, coords, source: number?, atlas, alt: number?)
	local L = layerAt(self, layer, "set_cell")
	if not L then
		return
	end
	local x, y = cellXY(coords)
	source = source or -1
	local ax, ay = -1, -1
	if atlas then
		ax, ay = cellXY(atlas)
	end
	if alt == nil then
		alt = 0
	end
	local invalidAtlas = ax == -1 and ay == -1
	if (source == -1 or invalidAtlas or alt == -1) and not (source == -1 and invalidAtlas and alt == -1) then
		source = -1
	end
	local pi = 0
	if source ~= -1 then
		pi = palette(self, source, ax, ay, alt)
	end
	if setRaw(self, L, x, y, pi) then
		cellChanged(self)
	end
end

function TileMap.erase_cell(self, layer: number, coords)
	local L = layerAt(self, layer, "erase_cell")
	if not L then
		return
	end
	local x, y = cellXY(coords)
	if setRaw(self, L, x, y, 0) then
		cellChanged(self)
	end
end

local function cellPal(self, layer: number, coords, what: string): number
	local L = layerAt(self, layer, what)
	if not L then
		return -1
	end
	local x, y = cellXY(coords)
	local v = getRaw(L, x, y)
	if v == 0 or v == PENDING then
		return 0
	end
	return v
end

function TileMap.get_cell_source_id(self, layer: number, coords, _useProxies): number
	local p = cellPal(self, layer, coords, "get_cell_source_id")
	if p <= 0 then
		return -1
	end
	return self._palSrc[p]
end

function TileMap.get_cell_atlas_coords(self, layer: number, coords, _useProxies)
	local p = cellPal(self, layer, coords, "get_cell_atlas_coords")
	if p <= 0 then
		return INVALID_COORDS
	end
	return vcreate(self._palAx[p], self._palAy[p], 0)
end

function TileMap.get_cell_alternative_tile(self, layer: number, coords, _useProxies): number
	local p = cellPal(self, layer, coords, "get_cell_alternative_tile")
	if p <= 0 then
		return -1
	end
	return self._palAlt[p]
end

local function palTileData(self, p: number)
	local ts = self.tile_set
	if not ts then
		return nil
	end
	local src = ts._sources[self._palSrc[p]]
	if not src then
		warn("No TileSet atlas source with id " .. tostring(self._palSrc[p]))
		return nil
	end
	if not src.get_tile_data then
		return nil
	end
	return src:get_tile_data(vcreate(self._palAx[p], self._palAy[p], 0), self._palAlt[p])
end

function TileMap.get_cell_tile_data(self, layer: number, coords, _useProxies)
	local p = cellPal(self, layer, coords, "get_cell_tile_data")
	if p <= 0 then
		return nil
	end
	return palTileData(self, p)
end

function TileMap.is_cell_flipped_h(self, layer: number, coords, useProxies): boolean
	return band(TileMap.get_cell_alternative_tile(self, layer, coords, useProxies), FLIP_H) ~= 0
end

function TileMap.is_cell_flipped_v(self, layer: number, coords, useProxies): boolean
	return band(TileMap.get_cell_alternative_tile(self, layer, coords, useProxies), FLIP_V) ~= 0
end

function TileMap.is_cell_transposed(self, layer: number, coords, useProxies): boolean
	return band(TileMap.get_cell_alternative_tile(self, layer, coords, useProxies), TRANSPOSE) ~= 0
end

-- iterate the layer's cells in Godot's (insertion) order, skipping erased ones
local function eachCell(L, fn)
	local buf, n = L.order, L.orderN
	local quads = L.quads
	for i = 0, n - 1 do
		local x, y = readi32(buf, i * 8), readi32(buf, i * 8 + 4)
		if L.pending == 0 then
			fn(x, y, getRaw(L, x, y))
		else
			local v = getRaw(L, x, y)
			if v ~= PENDING then
				fn(x, y, v)
			end
		end
	end
	return quads
end

function TileMap.get_used_cells(self, layer: number)
	local L = layerAt(self, layer, "get_used_cells")
	if not L then
		return Array.new()
	end
	local buf, n = L.order, L.orderN
	local t = table.create(n)
	local c = 0
	local pending = L.pending
	for i = 0, n - 1 do
		local x, y = readi32(buf, i * 8), readi32(buf, i * 8 + 4)
		if pending == 0 or getRaw(L, x, y) ~= PENDING then
			t[c] = vcreate(x, y, 0)
			c += 1
		end
	end
	t.n = c
	return Array.wrap(t)
end

function TileMap.get_used_cells_by_id(self, layer: number, source: number?, atlas, alt: number?)
	local L = layerAt(self, layer, "get_used_cells_by_id")
	local out = Array.new()
	if not L then
		return out
	end
	source = source or -1
	alt = alt or -1
	local ax, ay = -1, -1
	if atlas then
		ax, ay = cellXY(atlas)
	end
	local anyAtlas = ax == -1 and ay == -1
	local PS, PX, PY, PA = self._palSrc, self._palAx, self._palAy, self._palAlt
	local t = {}
	local c = 0
	eachCell(L, function(x, y, p)
		if (source == -1 or PS[p] == source) and (anyAtlas or (PX[p] == ax and PY[p] == ay)) and (alt == -1 or PA[p] == alt) then
			t[c] = vcreate(x, y, 0)
			c += 1
		end
	end)
	t.n = c
	return Array.wrap(t)
end

local function layerUsedRect(L): (number, number, number, number)
	local r = L.rect
	if r then
		return r[1], r[2], r[3], r[4]
	end
	local x0, y0, x1, y1
	local buf, n = L.order, L.orderN
	local pending = L.pending
	for i = 0, n - 1 do
		local x, y = readi32(buf, i * 8), readi32(buf, i * 8 + 4)
		if pending == 0 or getRaw(L, x, y) ~= PENDING then
			if x0 == nil then
				x0, y0, x1, y1 = x, y, x, y
			else
				if x < x0 then
					x0 = x
				elseif x > x1 then
					x1 = x
				end
				if y < y0 then
					y0 = y
				elseif y > y1 then
					y1 = y
				end
			end
		end
	end
	if x0 == nil then
		r = { 0, 0, 0, 0 }
	else
		r = { x0, y0, x1 - x0 + 1, y1 - y0 + 1 }
	end
	L.rect = r
	return r[1], r[2], r[3], r[4]
end

function TileMap.get_used_rect(self)
	local first = true
	local x0, y0, x1, y1 = 0, 0, 0, 0
	for _, L in self._layers do
		local x, y, w, h = layerUsedRect(L)
		if not (x == 0 and y == 0 and w == 0 and h == 0) then
			if first then
				x0, y0, x1, y1 = x, y, x + w, y + h
				first = false
			else
				x0, y0 = min(x0, x), min(y0, y)
				x1, y1 = max(x1, x + w), max(y1, y + h)
			end
		end
	end
	return Rect2.new(x0, y0, x1 - x0, y1 - y0)
end

function TileMap.clear_layer(self, layer: number)
	local L = layerAt(self, layer, "clear_layer")
	if not L then
		return
	end
	local changed = false
	eachCell(L, function(x, y)
		if setRaw(self, L, x, y, 0) then
			changed = true
		end
	end)
	L.rect = nil
	if changed then
		cellChanged(self)
	end
end

function TileMap.clear(self)
	for i = 0, #self._layers - 1 do
		TileMap.clear_layer(self, i)
	end
end

function TileMap.fix_invalid_tiles(self)
	local ts = self.tile_set
	if not ts then
		warn("Cannot call fix_invalid_tiles() on a TileMap without a valid TileSet.")
		return
	end
	for _, L in self._layers do
		local bad = {}
		eachCell(L, function(x, y, p)
			local src = ts._sources[self._palSrc[p]]
			local coords = vcreate(self._palAx[p], self._palAy[p], 0)
			if not src or not src:has_tile(coords) or not src:has_alternative_tile(coords, self._palAlt[p]) then
				bad[#bad + 1] = x
				bad[#bad + 1] = y
			end
		end)
		for i = 1, #bad, 2 do
			setRaw(self, L, bad[i], bad[i + 1], 0)
		end
		if #bad > 0 then
			cellChanged(self)
		end
	end
end

function TileMap.update_internals(self)
	cleanupAll(self)
	if self._physQueued then
		self:_flush_physics()
	end
end

function TileMap.notify_runtime_tile_data_update(_self, _layer) end

function TileMap.force_update(self, _layer)
	TileMap.update_internals(self)
end

function TileMap.map_to_local(self, pos)
	local ts = self.tile_set
	if not ts then
		warn("TileMap.map_to_local: no TileSet")
		return V0
	end
	return TileSet.map_to_local(ts, pos)
end

function TileMap.local_to_map(self, pos)
	local ts = self.tile_set
	if not ts then
		warn("TileMap.local_to_map: no TileSet")
		return V0
	end
	return TileSet.local_to_map(ts, pos)
end

function TileMap.get_neighbor_cell(self, coords, n: number)
	local ts = self.tile_set
	if not ts then
		return V0
	end
	return TileSet.get_neighbor_cell(ts, coords, n)
end

function TileMap.is_existing_neighbor(self, n: number): boolean
	local ts = self.tile_set
	return ts ~= nil and TileSet.is_existing_neighbor(ts, n)
end

function TileMap.get_surrounding_cells(self, coords)
	local ts = self.tile_set
	if not ts then
		return Array.new()
	end
	return TileSet.get_surrounding_cells(ts, coords)
end

function TileMap.get_coords_for_body_rid(_self, _rid)
	return V0
end

function TileMap.get_layer_for_body_rid(_self, _rid): number
	return -1
end

---------------------------------------------------------------------------------------------
-- rendering
---------------------------------------------------------------------------------------------
-- template per palette entry: false (nothing drawn) or
-- { tex, ox, oy, w, h, sx, sy, sw, sh, fh, fv, tr, anim, mod, z }
--   ox, oy: top-left of the drawn rect relative to the cell centre; w, h: drawn (transposed) size
--   anim = { total = seconds, starts = {...}, ends = {...}, sxs = {...}, sys = {...} }
local function buildTemplate(self, ts, p: number)
	local src = ts._sources[self._palSrc[p]]
	if not src or not src._tiles then
		return false
	end
	local ax, ay, alt = self._palAx[p], self._palAy[p], self._palAlt[p]
	if ax < 0 or ay < 0 then
		return false
	end
	local t = src._tiles[tkey(ax, ay)]
	if not t then
		return false
	end
	local td = t.alts[alternativeNoTransform(alt)]
	if not td then
		return false
	end
	local tex = src.texture
	if tex == nil then
		return false
	end
	local gs = textureSize(tex) and src:get_atlas_grid_size()
	if gs and (ax >= gs.x or ay >= gs.y) then
		return false
	end
	local rx, ry, rw, rh = regionOf(src, t, 0)
	-- compute_transformed_tile_dest_rect
	local ttr, tfh, tfv = td.transpose, td.flip_h, td.flip_v
	local org = td.texture_origin
	local ctr = band(alt, TRANSPOSE) ~= 0
	local cfh = band(alt, FLIP_H) ~= 0
	local cfv = band(alt, FLIP_V) ~= 0
	local ftr = ttr ~= ctr
	local ffh = cfh ~= (if ctr then tfv else tfh)
	local ffv = cfv ~= (if ctr then tfh else tfv)
	local tw, th = rw, rh
	if ftr then
		tw, th = rh, rw
	end
	local px, py = -0.5 * tw, -0.5 * th
	if ctr then
		px -= org.y
		py -= org.x
	else
		px -= org.x
		py -= org.y
	end
	if cfh then
		px = -(px + tw)
	end
	if cfv then
		py = -(py + th)
	end
	local tpl = { tex, px, py, tw, th, rx, ry, rw, rh, ffh, ffv, ftr, false, false, td.z_index }
	local mod = td.modulate
	if mod and (mod.r ~= 1 or mod.g ~= 1 or mod.b ~= 1 or mod.a ~= 1) then
		tpl[14] = mod
	end
	local frames = #t.durs
	if frames > 1 then
		local speed = t.speed
		local starts, ends, sxs, sys = {}, {}, {}, {}
		local acc = 0
		for f = 1, frames do
			local d = t.durs[f]
			starts[f] = acc / speed
			ends[f] = (acc + d) / speed
			acc += d
			local fx, fy = regionOf(src, t, f - 1)
			sxs[f], sys[f] = fx, fy
		end
		tpl[13] = { total = acc / speed, starts = starts, ends = ends, sxs = sxs, sys = sys }
	end
	return tpl
end

local function templates(self)
	local tpl = self._tpl
	if tpl then
		return tpl
	end
	tpl = {}
	local ts = self.tile_set
	local minL, minT, maxR, maxB = 0, 0, 0, 0
	local anim = false
	local cycle,compatible = nil,true
	local animSeqs = nil
	local zmin, zmax = nil, nil
	if ts then
		for p = 1, self._palN do
			local t = buildTemplate(self, ts, p)
			tpl[p] = t
			if t then
				minL, minT = min(minL, t[2]), min(minT, t[3])
				maxR, maxB = max(maxR, t[2] + t[4]), max(maxB, t[3] + t[5])
				if t[13] then
					anim = true
					local seq = t[13]
					if not cycle then
						cycle = seq
					elseif compatible then
						local same = #seq.ends == #cycle.ends
						if same then
							for frame, stop in seq.ends do
								if cycle.ends[frame] ~= stop then same = false break end
							end
						end
						if not same then
							if not animSeqs then animSeqs = { cycle } end
							animSeqs[#animSeqs + 1] = seq
						end
					end
					if #seq.ends > 12 then
						compatible = false
					end
				end
				if t[1]._dyn then compatible=false end
				local z = t[15]
				zmin = zmin and min(zmin, z) or z
				zmax = zmax and max(zmax, z) or z
			end
		end
	end
	if compatible and animSeqs then
		-- Merge harmonic animation cycles (e.g. tiles of 1.33 s and 4.00 s) into one
		-- combined cycle if every period divides the longest period and total frames <= 12.
		local maxT = 0
		for _, seq in animSeqs do
			if seq.total > maxT then maxT = seq.total end
		end
		local ok = maxT > 0
		if ok then
			for _, seq in animSeqs do
				local ratio = maxT / seq.total
				if math.abs(ratio - math.floor(ratio + 0.5)) > 1e-2 then
					ok = false
					break
				end
			end
		end
		if ok then
			local pts = {}
			for _, seq in animSeqs do
				local reps = math.max(1, math.floor(maxT / seq.total + 0.5))
				for r = 0, reps - 1 do
					local base = r * seq.total
					for _, stop in seq.ends do
						local tStop = base + stop
						if tStop > maxT - 1e-3 then tStop = maxT end
						pts[#pts + 1] = tStop
					end
				end
			end
			table.sort(pts)
			local merged = {}
			for _, tStop in pts do
				if #merged == 0 or tStop - merged[#merged] > 1e-3 then
					merged[#merged + 1] = tStop
				end
			end
			if #merged >= 1 and #merged <= 12 then
				cycle = { ends = merged, total = maxT }
			else
				compatible = false
			end
		else
			compatible = false
		end
	elseif compatible and cycle and #cycle.ends > 8 then
		compatible = false
	end
	tpl.minL, tpl.minT, tpl.maxR, tpl.maxB = minL, minT, maxR, maxB
	tpl.zmin, tpl.zmax = zmin or 0, zmax or 0
	self._tpl = tpl
	self._has_animated = anim
	tpl.cycle,tpl.cacheable = cycle,compatible
	-- uniform z offset (tile z + layer z) when it is the same for everything drawn
	local layers = self._layers
	local lz = nil
	local uniform = true
	for _, L in layers do
		if L.enabled then
			if lz == nil then
				lz = L.z
			elseif lz ~= L.z then
				uniform = false
			end
		end
	end
	if uniform and tpl.zmin == tpl.zmax then
		self._z_offset = (lz or 0) + tpl.zmin
	else
		self._z_offset = 0
	end
	return tpl
end

function TileMap._get_rect(self)
	local rc = self._rectCache
	if rc then
		return rc[1], rc[2], rc[3], rc[4]
	end
	local ts = self.tile_set
	if not ts then
		return 0, 0, 0, 0
	end
	local tpl = templates(self)
	local tsz = ts.tile_size
	local x0, y0, x1, y1
	for _, L in self._layers do
		if L.enabled then
			local x, y, w, h = layerUsedRect(L)
			if w > 0 then
				if x0 == nil then
					x0, y0, x1, y1 = x, y, x + w - 1, y + h - 1
				else
					x0, y0 = min(x0, x), min(y0, y)
					x1, y1 = max(x1, x + w - 1), max(y1, y + h - 1)
				end
			end
		end
	end
	if x0 == nil then
		rc = { 0, 0, 0, 0 }
	else
		local lx = (x0 + 0.5) * tsz.x + tpl.minL
		local ty = (y0 + 0.5) * tsz.y + tpl.minT
		local rx = (x1 + 0.5) * tsz.x + tpl.maxR
		local by = (y1 + 0.5) * tsz.y + tpl.maxB
		rc = { lx, ty, rx - lx, by - ty }
	end
	self._rectCache = rc
	return rc[1], rc[2], rc[3], rc[4]
end

local function drawTile(R, t, cx: number, cy: number, time: number)
	local sx, sy = t[6], t[7]
	local anim = t[13]
	if anim then
		local tt = time % anim.total
		local starts, ends = anim.starts, anim.ends
		for f = 1, #starts do
			if tt >= starts[f] and tt < ends[f] then
				sx, sy = anim.sxs[f], anim.sys[f]
				break
			end
		end
	end
	local dx, dy = cx + t[2], cy + t[3]
	local mod = t[14]
	if t[12] then
		R:push(0, 1, 1, 0, 0, 0)
		if mod then
			R:texture_rgba(t[1], dy, dx, t[5], t[4], sx, sy, t[8], t[9], mod.r, mod.g, mod.b, mod.a, t[11], t[10])
		else
			R:texture(t[1], dy, dx, t[5], t[4], sx, sy, t[8], t[9], t[11], t[10])
		end
		R:pop()
	elseif mod then
		R:texture_rgba(t[1], dx, dy, t[4], t[5], sx, sy, t[8], t[9], mod.r, mod.g, mod.b, mod.a, t[10], t[11])
	else
		R:texture(t[1], dx, dy, t[4], t[5], sx, sy, t[8], t[9], t[10], t[11])
	end
end

-- Detect animation on frame one too so returning to it redraws the same slot.
local function animatedQuadrant(Q,tpl)
	if not tpl.cycle then return false end
	if Q.animFor~=tpl then
		local cells,found = Q.cells,false
		for i=0,QS*QS*2-2,2 do
			local t = tpl[readu16(cells,i)]
			if t and t[13] then found=true break end
		end
		Q.animFor,Q.anim = tpl,found
	end
	return Q.anim
end

local animRedrawTime, animRedrawCount = -1, 0

-- Reuse one image per quadrant. Stagger updates over successive screen frames.
local function cachedQuadrant(R,Q,tpl,tsx,tsy,time,frame,warm)
	local w,h = QS*tsx,QS*tsy
	local ox,oy = Q.qx*w,Q.qy*h
	local inPlace = animatedQuadrant(Q,tpl)
	local e = R:cache(Q, 1, w, h, tpl)
	local needDraw = e.dirty
	if not needDraw and inPlace and e.animFrame ~= frame then
		if animRedrawTime ~= time then
			animRedrawTime, animRedrawCount = time, 0
		end
		if animRedrawCount < 1 then
			animRedrawCount += 1
			needDraw = true
		end
	end
	if needDraw then
		-- A new animation frame may reuse the previous light pages if
		-- the occupied blocks still match. Structural edits may not.
		local animOnly = inPlace and not e.dirty and e.img ~= nil
		local previous = animOnly and e.img.blocks
		local blitted = R.blit_quadrant and R:blit_quadrant(e, Q, tpl, tsx, tsy, time, animOnly)
		if blitted == "pending" then
			return
		end
		if not blitted then
			R:target_begin(e,0,0)
			local cells = Q.cells
			for ix=0,QS-1 do
				for iy=0,QS-1 do
					local v = readu16(cells,(iy*QS+ix)*2)
					local t = tpl[v]
					if t then drawTile(R,t,(ix+.5)*tsx,(iy+.5)*tsy,time) end
				end
			end
			R:target_end(e)
		end
		e.tile = true
		e.anim = inPlace
		e.animFrame = frame
		-- Frame indices repeat only within the current tile layout.
		if not previous then
			e.img.frameBlocks = nil
			e.img.layoutRev = (e.img.layoutRev or 0) + 1
		end
		e.img.tileFrame = if inPlace then frame else nil
		e.img.previousBlocks = previous
		e.img.blocks = nil
	end
	if warm then R:prepareImage(e.img) else R:image(e,ox,oy) end
end

function TileMap._draw_item(self, R)
	local ts = self.tile_set
	if not ts then
		return
	end
	local tpl = templates(self)
	local tsx, tsy = ts.tile_size.x, ts.tile_size.y
	local time = R.time or 0
	-- visible cell range (cells whose drawn rect can intersect the clip rect)
	local cx0, cy0, cx1, cy1 = -math.huge, -math.huge, math.huge, math.huge
	-- read the clip rect before any R:push (push / pop invalidate it)
	local clipX = R.clip_x
	if clipX then
		local clipY, clipW, clipH = R.clip_y, R.clip_w, R.clip_h
		cx0 = floor((clipX - tpl.maxR) / tsx - 0.5)
		cx1 = floor((clipX + clipW - tpl.minL) / tsx - 0.5) + 1
		cy0 = floor((clipY - tpl.maxB) / tsy - 0.5)
		cy1 = floor((clipY + clipH - tpl.minT) / tsy - 0.5) + 1
	end
	local zpasses = (tpl.zmin ~= tpl.zmax) and 2 or 1
	local cache = R.is_screen and R:is_screen() and tpl.cacheable and zpasses==1
		and tsx*QS<=1024 and tsy*QS<=1024 and tpl.minL>=-tsx*.5 and tpl.maxR<=tsx*.5
		and tpl.minT>=-tsy*.5 and tpl.maxB<=tsy*.5
	local frame = 1
	if cache and tpl.cycle then
		local ends = tpl.cycle.ends
		local t = time%tpl.cycle.total
		for i,stop in ends do
			if t<stop then frame=i break end
		end

	end
	for _, L in self._layers do
		if not L.enabled then
			continue
		end
		local lx0, ly0, lw, lh = layerUsedRect(L)
		if lw == 0 then
			continue
		end
		local x0, y0 = max(cx0, lx0), max(cy0, ly0)
		local x1, y1 = min(cx1, lx0 + lw - 1), min(cy1, ly0 + lh - 1)
		local outside = x0 > x1 or y0 > y1
		if outside and (not cache or not clipX or x0 > x1 + 4 or y0 > y1 + 4) then
			continue
		end
		local quads = L.quads
		local qx0, qy0, qx1, qy1 = x0 // QS, y0 // QS, x1 // QS, y1 // QS
		-- Look a few cells past the screen during movement. Preloading is
		-- bounded across all layers and uses the same eviction and edit keys.
		-- A quadrant that is already built is handed over to be lit ahead of time.
		if cache and clipX then
			local left,right=(cx0-4)//QS,(cx1+4)//QS
			local top,bottom=(cy0-4)//QS,(cy1+4)//QS
			if outside or left<qx0 or right>qx1 or top<qy0 or bottom>qy1 then
				for qy=top,bottom do
					for qx=left,right do
						if not outside and qx>=qx0 and qx<=qx1 and qy>=qy0 and qy<=qy1 then continue end
						local Q=quads[qkey(qx,qy)]
						if not Q then continue end
						local slot = 1
						if R:prefetch(Q,slot,QS*tsx,QS*tsy,tpl) then
							cachedQuadrant(R,Q,tpl,tsx,tsy,time,frame,true)
						else
							R:prelight(Q,slot,tpl,qx*QS*tsx,qy*QS*tsy)
						end
					end
				end
			end
		end
		if outside then continue end
		for pass = 1, zpasses do
			-- with mixed tile z: pass 1 draws the lowest z, pass 2 the rest (approximation)
			for qy = qy0, qy1 do
				for qx = qx1, qx0, -1 do
					local Q = quads[qkey(qx, qy)]
					if Q then
						if cache then
							cachedQuadrant(R,Q,tpl,tsx,tsy,time,frame)
							continue
						end
						local cells = Q.cells
						local bx, by = qx * QS, qy * QS
						local ix0, ix1 = max(x0 - bx, 0), min(x1 - bx, QS - 1)
						local iy0, iy1 = max(y0 - by, 0), min(y1 - by, QS - 1)
						for ix = ix0, ix1 do
							local ccx = (bx + ix + 0.5) * tsx
							for iy = iy0, iy1 do
								local v = readu16(cells, (iy * QS + ix) * 2)
								if v ~= 0 and v ~= PENDING then
									local t = tpl[v]
									if t and (zpasses == 1 or ((t[15] == tpl.zmin) == (pass == 1))) then
										drawTile(R, t, ccx, (by + iy + 0.5) * tsy, time)
									end
								end
							end
						end
					end
				end
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- physics
---------------------------------------------------------------------------------------------
-- per palette entry and physics layer: list of flat convex lists in cell-local coordinates
-- (cell flips applied), or false; `full` marks entries that are exactly the full cell square.
local function physShapes(self, ts, p: number, li: number)
	local cache = self._physPal
	if not cache then
		cache = {}
		self._physPal = cache
	end
	local key = p * 64 + li
	local e = cache[key]
	if e ~= nil then
		return e
	end
	e = false
	local td = palTileData(self, p)
	if td then
		local pl = td._phys[li]
		if pl and #pl.polys > 0 then
			local alt = self._palAlt[p]
			local fh, fv, tr = band(alt, FLIP_H) ~= 0, band(alt, FLIP_V) ~= 0, band(alt, TRANSPOSE) ~= 0
			local list = {}
			for _, poly in pl.polys do
				for _, shape in poly.shapes do
					local out = table.create(#shape)
					for i = 1, #shape, 2 do
						local x, y = shape[i], shape[i + 1]
						if tr then
							x, y = y, x
						end
						if fh then
							x = -x
						end
						if fv then
							y = -y
						end
						out[i], out[i + 1] = x, y
					end
					list[#list + 1] = out
				end
			end
			if #list > 0 then
				e = list
				-- full cell square?
				if #list == 1 and #list[1] == 8 then
					local hx, hy = ts.tile_size.x / 2, ts.tile_size.y / 2
					local s = list[1]
					local okc = true
					local seen = 0
					for i = 1, 8, 2 do
						local x, y = s[i], s[i + 1]
						if abs(abs(x) - hx) > 1e-4 or abs(abs(y) - hy) > 1e-4 then
							okc = false
							break
						end
						seen = bor(seen, lshift(1, (x > 0 and 1 or 0) + (y > 0 and 2 or 0)))
					end
					if okc and seen == 15 then
						list.full = true
					end
				end
			end
		end
	end
	cache[key] = e
	return e
end

local function collectPolygons(self, ts, li: number)
	local polys = {}
	local tsx, tsy = ts.tile_size.x, ts.tile_size.y
	local merge = self._merge_full_cells
	local rows = merge and {} or nil -- y -> list of x of full cells
	for _, L in self._layers do
		if L.enabled then
			eachCell(L, function(x, y, p)
				local shapes = physShapes(self, ts, p, li)
				if not shapes then
					return
				end
				if merge and shapes.full then
					local r = rows[y]
					if not r then
						r = {}
						rows[y] = r
					end
					r[#r + 1] = x
					return
				end
				local cx, cy = (x + 0.5) * tsx, (y + 0.5) * tsy
				for _, s in ipairs(shapes) do
					local out = table.create(#s)
					for i = 1, #s, 2 do
						out[i] = s[i] + cx
						out[i + 1] = s[i + 1] + cy
					end
					polys[#polys + 1] = out
				end
			end)
		end
	end
	if merge then
		-- row runs, then merge identical runs of consecutive rows into rectangles
		local ys = {}
		for y, r in rows do
			ys[#ys + 1] = y
			table.sort(r)
		end
		table.sort(ys)
		local open = {} -- run key -> rect {x0, y0, x1, y1}
		local function flush(rect)
			local lx, ty = rect[1] * tsx, rect[2] * tsy
			local rx, by = (rect[3] + 1) * tsx, (rect[4] + 1) * tsy
			polys[#polys + 1] = { lx, ty, rx, ty, rx, by, lx, by }
		end
		for _, y in ys do
			local r = rows[y]
			local nextOpen = {}
			local i = 1
			while i <= #r do
				local x0 = r[i]
				local x1 = x0
				while i < #r and (r[i + 1] == x1 + 1 or r[i + 1] == x1) do
					i += 1
					x1 = r[i]
				end
				i += 1
				local k = x0 * 2097152 + x1
				local rect = open[k]
				if rect and rect[4] == y - 1 then
					rect[4] = y
					open[k] = nil
				else
					rect = { x0, y, x1, y }
				end
				nextOpen[k] = rect
			end
			for _, rect in open do
				flush(rect)
			end
			open = nextOpen
		end
		for _, rect in open do
			flush(rect)
		end
	end
	return polys
end

local function physicsModule()
	local ok, P = pcall(require, "./Physics2D")
	if ok and type(P) == "table" and type(P.newStaticPolygons) == "function" then
		return P
	end
	return nil
end

local function freeHandles(self)
	local hs = self._physHandles
	if hs then
		for i, h in hs do
			if h then
				h:free()
			end
			hs[i] = nil
		end
	end
	self._physPolys = nil
end

function TileMap._flush_physics(self)
	self._physQueued = false
	if self._freed then
		return
	end
	local mode = self._physDirty
	self._physDirty = nil
	if not self._tree then
		freeHandles(self)
		return
	end
	local P = physicsModule()
	if not P then
		return
	end
	local ts = self.tile_set
	local count = ts and #ts._phys or 0
	local hs = self._physHandles
	if not hs then
		hs = {}
		self._physHandles = hs
	end
	for i = #hs, count + 1, -1 do
		if hs[i] then
			hs[i]:free()
		end
		hs[i] = nil
	end
	if count == 0 then
		self._physPolys = nil
		return
	end
	if self._xd then
		CanvasItem._update_global(self)
	end
	local a, b, c, d, x, y = self._ga, self._gb, self._gc, self._gd, self._gx, self._gy
	local cache = self._physPolys
	if mode == "full" or not cache then
		cache = {}
		self._physPolys = cache
		for li = 1, count do
			cache[li] = collectPolygons(self, ts, li)
		end
	end
	for li = 1, count do
		local polys = cache[li]
		local l = ts._phys[li]
		local h = hs[li]
		if not h then
			if #polys > 0 then
				h = P.newStaticPolygons(self, l.layer, l.mask)
				hs[li] = h
			end
		else
			h:set_layers(l.layer, l.mask)
		end
		if h then
			h:set(polys, a, b, c, d, x, y)
		end
	end
end

local function flushPhysics(self)
	TileMap._flush_physics(self)
end

function queuePhysics(self, transformOnly: boolean?)
	if not transformOnly or self._physDirty == nil then
		self._physDirty = transformOnly and "xform" or "full"
	end
	if not transformOnly then
		self._physDirty = "full"
	end
	if self._physQueued or not self._tree then
		return
	end
	self._physQueued = true
	Signal.defer(flushPhysics, self)
end

function TileMap._xform_changed(self)
	if self._physHandles and next(self._physHandles) then
		queuePhysics(self, true)
	end
end

function TileMap._enter_native(self)
	CanvasItem._enter_native(self)
	local ts = self.tile_set
	if ts then
		ts._users[self] = true
	end
	queuePhysics(self)
	for _, L in self._layers do
		if L.pending > 0 then
			queueCleanup(self)
			break
		end
	end
end

function TileMap._exit_native(self)
	cleanupAll(self)
	freeHandles(self)
	CanvasItem._exit_native(self)
end

function TileMap._predelete(self)
	freeHandles(self)
	local ts = self.tile_set
	if ts then
		ts._users[self] = nil
	end
	local base = Node2D._predelete
	if base then
		base(self)
	end
end

return {
	TileData = TileData,
	TileSetSource = TileSetSource,
	TileSetAtlasSource = TileSetAtlasSource,
	TileSet = TileSet,
	TileMap = TileMap,
}
