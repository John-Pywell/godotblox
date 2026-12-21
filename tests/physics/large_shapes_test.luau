--!nonstrict
local Space=require("../../src/engine/physics/Space")
local Solver=require("../../src/engine/physics/Solver")
local objects={}
for i=-12,12 do
	local o=Space.newObject(Space.BODY,{},Space.STATIC)
	local shape=Solver.newShape()
	Solver.setRect(shape,256,144)
	Space.addShape(o,shape)
	Space.setTransform(o,1,0,0,1,i*512,0)
	Space.enter(o)
	table.insert(objects,o)
end
local function verify()
	Space.sync()
	for i=-24,24 do
		for _,width in {0,1,32,515} do
			local x=i*256
			local hits={}
			local n=Space.cull(x,-5,x+width,5,hits)
			local expected={}
			for _,o in objects do
				local s=o.shapes[1]
				if o.inSpace and not s.disabled and s.minx<=x+width and s.maxx>=x and s.miny<=5 and s.maxy>=-5 then
					expected[s]=true
				end
			end
			for j=1,n do
				assert(expected[hits[j]],"stale or duplicate shape")
				expected[hits[j]]=nil
			end
			assert(not next(expected),"missing shape")
		end
	end
end
verify()
-- Move within the same coarse cells, then cross an edge by one pixel.
for _,x in {127,255,256,257,255,0} do
	Space.setTransform(objects[13],1,0,0,1,x,0)
	verify()
end
Space.setTransform(objects[13],1,0,0,1,512,-96)
Space.setTransform(objects[10],1,0,0,1,0,544)
Space.leave(objects[18])
Space.setShapeDisabled(objects[3].shapes[1],true)
verify()
Space.setShapeDisabled(objects[3].shapes[1],false)
Space.enter(objects[18])
verify()
Space.reset()
assert(Space.cull(0,0,1,1,{})==0)
print("PASS large shape queries, boundaries, movement, disable, re-entry and reset")
