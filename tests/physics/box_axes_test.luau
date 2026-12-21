--!nonstrict
-- Compare the tile fast path with projecting the same polygon on every edge.
local S = require("../../src/engine/physics/Solver")
local body,tile = S.newShape(),S.newShape()
S.setRect(body,5,7)
S.setConvex(tile,{0,0,16,0,16,16,0,16})
assert(tile.axisBox)
local function contacts(x,y,dx,dy,margin)
	local values = {}
	local function record(ax,ay,bx,by)
		table.insert(values,ax)
		table.insert(values,ay)
		table.insert(values,bx)
		table.insert(values,by)
	end
	local hit = S.solve(body,1,0,0,1,x,y,dx,dy,tile,1,0,0,1,0,0,0,0,record,margin,0)
	local f = S.castFraction(body,1,0,0,1,x,y,dx,dy,tile,1,0,0,1,0,0)
	return hit,f,values
end
local n=0
for _,x in {-8,-5.08,-5,-4.99,0,8,16,21,24} do
	for _,y in {-9,-7.08,-7,0,8,16,23,24} do
		for _,dx in {-4,0,2} do
			for _,dy in {-2,0,3} do
				for _,margin in {0,.08} do
					tile.axisBox = false
					local a,f,u = contacts(x,y,dx,dy,margin)
					tile.axisBox = true
					local b,g,v = contacts(x,y,dx,dy,margin)
					assert(a==b and f==g and #u==#v)
					for i,value in u do assert(value==v[i],"contact changed") end
					n+=1
				end
			end
		end
	end
end
S.setConvex(tile,{0,0,16,2,16,16,0,16})
assert(not tile.axisBox,"slope treated as rectangle")
print("PASS",n,"tile casts and contact manifolds")
