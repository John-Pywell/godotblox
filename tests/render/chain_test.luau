--!nonstrict
-- A thrown chain (a diagonal Line2D drawn as a strip on screen) keeps one image while it grows
-- and shrinks, and only the part in use is drawn: a new image shows late, and the spare part
-- would show the end of a longer chain.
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
local Main=require("../../src/engine/Main")
local Signal=require("../../src/engine/core/Signal")
local Class=require("../../src/engine/core/Class")
local C=Class.byName
local V=vector.create
local failures={}
Signal.setErrorHandler(function(err) table.insert(failures,err) end)
local tree=Main.boot({mainScene="",autoloads=false})
local chain=C.Line2D.new()
chain.width=5
chain:set_position(V(20,20,0))
chain:add_point(V(0,0,0))
chain:add_point(V(1,1,0))
tree.root:add_child(chain)
local function at(len)
	chain:set_point_position(1,V(len*.8,len*.6,0))
	Main.frame(1/60)
	assert(#failures==0,failures[1])
	assert(#draws==1,`{#draws} draws at length {len}`)
	local d=draws[1]
	-- the drawn part of the image: its length along the chain, and the image itself
	return d[4],math.sqrt(d[8]*d[8]+d[9]*d[9]),d[1].img or d[1]
end
local _,_,img=at(10)
for len=12,300,13 do
	local sw,drawn,now=at(len)
	assert(now==img,`chain got a new image at length {len}`)
	assert(math.abs(drawn-len)<=3 and sw<=len+3,`chain drawn {drawn} long at length {len}`)
end
for len=300,8,-17 do
	local sw,drawn,now=at(len)
	assert(now==img,`chain got a new image at length {len}`)
	assert(math.abs(drawn-len)<=3 and sw<=len+3,`pulled-in chain drawn {drawn} long at length {len}`)
end
print("PASS a thrown and pulled-in chain keeps its image and draws only its length")
