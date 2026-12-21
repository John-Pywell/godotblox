--!nonstrict
-- Label3D: its box, its triangles and its mesh of glyphs, against Godot; and what it tells a
-- back end.
require("../../src/headless/Platform").enableRender() -- glyphs have textures only where something is drawn
local H = require("./harness")
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local world = require("../../src/engine/scene/Node3D").world
local T = H.T

H.compare("label3d")

T.section("for a back end")
local told = {}
local before = world.changed
world.changed = function(node, what)
	table.insert(told, what)
end
local label = Class.byName.Label3D.new()
label:set_text("Hi")
label:set_font_size(16)
label:set_outline_size(4)
H.tree.root:add_child(label)
Main.frame(1 / 60)
table.clear(told)
local sheets = label._sheets
T.eq(#sheets, 2, "outlines and letters are two sheets")
T.eq(sheets[1].outline, 4, "outlines come first")
T.eq(sheets[2].count, 2, "a quad for each letter")
T.ok(sheets[2].texture and sheets[2].texture:get_width() >= sheets[2].quads[5] + sheets[2].quads[7], "in the texture")
local mesh = label:get_base()
T.ok(mesh == label:get_base(), "the mesh is kept")
local material = mesh:surface_get_material(1)
T.ok(material.albedo_texture == sheets[2].texture, "the material has the texture")
T.eq(material.transparency, 1, "blended")
T.eq(material.shading_mode, 0, "unshaded")
T.eq(material.cull_mode, 2, "seen from both sides")
T.eq(mesh:surface_get_material(0).render_priority, -1, "the outline is drawn first")
label:set_modulate(Types.Color.new(1, 0, 0, 1))
label:set_modulate(Types.Color.new(0, 1, 0, 1))
Main.frame(1 / 60)
T.eq(table.concat(told, " "), "text_colors", "told once, that colours changed")
T.eq(sheets[2].color, Types.Color.new(0, 1, 0, 1), "in the same sheets")
label:set_text("Ho")
label:set_shaded(true)
label:set_alpha_cut(1)
Main.frame(1 / 60)
T.eq(table.concat(told, " "), "text_colors text", "told once, that the glyphs changed")
material = label:get_base():surface_get_material(1)
T.eq(material.transparency, 2, "cut out")
T.eq(material.shading_mode, 1, "shaded")
label:free()
world.changed = before

H.finish("label3d_test")
