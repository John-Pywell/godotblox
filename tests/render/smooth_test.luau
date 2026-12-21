--!nonstrict
-- Capture the GPU command stream before Roblox rasterization.
local Headless=require("../../src/headless/Platform")
Headless.install(require("@lune/process").cwd)
Headless.setQuiet(true)
local Platform=require("../../src/engine/core/Platform")
local gfx=table.clone(Headless.enableRender())
local draws={}
function gfx.screen(w,h) return {screen=true,w=w,h=h} end
function gfx.clear() table.clear(draws) end
function gfx.lights() end
function gfx.unlit() end
function gfx.quad(...) table.insert(draws,{...}) end
Platform.render=gfx
-- The test is laid out for a 512x288 viewport.
local loadModule=Platform.loadModule
function Platform.loadModule(path)
	if path=="res://project.godot" then
		return function()
			return {kind="project",path=path,autoload_order={},sections={
				display={["window/size/viewport_width"]=512,["window/size/viewport_height"]=288}}}
		end
	end
	return loadModule(path)
end
local Main=require("../../src/engine/Main")
local Signal=require("../../src/engine/core/Signal")
local Class=require("../../src/engine/core/Class")
local C=Class.byName
local V=vector.create
local failures={}
Signal.setErrorHandler(function(err) table.insert(failures,err) end)
local tree=Main.boot({mainScene="",autoloads=false})
local parent=C.Node2D.new()
parent.y_sort_enabled=true
tree.root:add_child(parent)
local function add(x,y)
	local s=C.Sprite2D.new()
	local texture=C.CompressedTexture2D.new()
	texture._w,texture._h=12,16
	texture._rsrc={w=12,h=16,tex={ready=true,path="test"}}
	s:set_texture(texture)
	s:set_position(V(x,y,0))
	s:set_centered(false)
	parent:add_child(s)
	return s
end
local a=add(12.375,24.125)
local b=add(1800,35)
for i=1,20 do add(1000+i*100,12) end
local function step(n)
	for _=1,n or 1 do Main.frame(1/60) end
	assert(#failures==0,failures[1])
end
step()
assert(#draws==1 and draws[1][6]==12.375 and draws[1][7]==24.125,"fractional coordinates lost")
-- A far-away sprite that moves without entering the visible region
-- should not invalidate every other sibling's visibility calculation.
local retained=parent._drawChildren
b:set_position(V(1700,40,0))
step()
assert(retained and retained==parent._drawChildren and #draws==1)
a:set_rotation(.123)
a:set_scale(V(1.3,1.4,0))
b:set_position(V(30,10,0))
step()
assert(#draws==2 and draws[1][6]==30,"moving into view or y sort")
assert(math.abs(draws[2][9]-12*1.3*math.sin(.123))<.001,"basis was rounded")
a:hide()
b:set_position(V(1500,10,0))
step()
assert(#draws==0)
b:set_offset(V(-1440,0,0))
step()
assert(#draws==1 and draws[1][6]==60,"changing geometry did not invalidate bounds")
b:set_flip_h(true)
step()
assert(draws[1][8]==-12)
parent:remove_child(b)
step()
assert(#draws==0,"detached sprite still visible")
-- Showing an unbounded child must bring a pruned container back into view.
local hidden=C.Node2D.new()
local marker=C.ColorRect.new()
marker:set_size(V(10,10,0))
marker:hide()
hidden:add_child(marker)
parent:add_child(hidden)
step()
assert(#draws==0)
marker:show()
step()
assert(#draws==1,"visible child missing from pruned ancestor")
parent:remove_child(hidden)
local mask=C.ColorRect.new()
mask.clip_children=1
mask:set_size(V(40,40,0))
tree.root:add_child(mask)
step()
assert(#draws==0,"clip-only shape became a visible rectangle")
local p=C.CPUParticles2D.new()
p.amount=4
p.one_shot=true
p.lifetime=.3
p.explosiveness=1
p.gravity=V(0,0,0)
p:set_position(V(10,20,0))
parent:add_child(p)
step()
assert(#draws==4)
step(23)
assert(#draws==0 and not p.emitting)
p:restart()
step()
assert(#draws==4)
parent:remove_child(p)
local scroll=C.ScrollContainer.new()
scroll:set_size(V(70,36,0))
scroll.vertical_scroll_mode = 3 -- it scrolls, without a bar that would be drawn too
local grid=C.GridContainer.new()
grid:set_columns(2)
scroll:add_child(grid)
tree.root:add_child(scroll)
local icons={}
for i=1,5 do
	local icon=C.TextureRect.new()
	icon:set_custom_minimum_size(V(32,32,0))
	icon.texture=a.texture
	grid:add_child(icon)
	icons[i]=icon
end
step()
assert(icons[2].position.x==36 and icons[5].position.y==72,"grid packing")
assert(#draws==2,"out-of-view items are visible")
scroll:ensure_control_visible(icons[5])
step()
assert(scroll:get_v_scroll()==68 and grid.position.y==-68 and #draws==1,"selected item did not scroll into view")
scroll:set_scroll_vertical(12)
step()
assert(#draws==4 and draws[1][7]==0 and draws[1][11]==20,"partial rows must be clipped")
scroll:set_scroll_vertical(500)
step()
assert(scroll:get_v_scroll()==68)
icons[5]:queue_free()
step(2)
assert(scroll:get_v_scroll()==32,"scroll limit after removing an item")
tree.root:remove_child(scroll)
local panel=C.NinePatchRect.new()
panel:set_size(V(90,60,0))
panel.texture=a.texture
panel.patch_margin_top,panel.patch_margin_bottom=3,4
panel.patch_margin_left,panel.patch_margin_right=2,5
tree.root:add_child(panel)
step()
assert(#draws==9 and draws[1][8]==2 and draws[1][11]==3,"nine-patch corner")
assert(draws[5][8]==83 and draws[5][11]==53 and draws[5][4]==5 and draws[5][5]==9,"nine-patch center")
panel:set_draw_center(false)
step()
assert(#draws==8)
print("PASS smooth sprite transforms, culling, sorting, masking, particles, scrolling and nine-patch panels")
