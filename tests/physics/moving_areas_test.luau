--!nonstrict
-- Both areas move every tick. The first query must resolve the pair in
-- both directions, including changes that only affect one direction.
local Space = require("../../src/engine/physics/Space")
local Solver = require("../../src/engine/physics/Solver")
local function area(name)
	local obj = Space.newObject(Space.AREA,{name=name})
	local shape = Solver.newShape()
	Solver.setCircle(shape,5)
	Space.addShape(obj,shape)
	Space.setMonitoring(obj,true)
	Space.setMonitorable(obj,true)
	Space.enter(obj)
	return obj
end
local a,b = area("a"),area("b")
local events = {}
Space.onAreaEvent = function(co,isArea,added,other)
	assert(isArea and other~=co)
	table.insert(events,co.node.name..(if added then "+" else "-"))
end
local function move(i,x,y,expected)
	table.clear(events)
	Space.setTransform(a,1,0,0,1,i,i)
	Space.setTransform(b,1,0,0,1,i+x,i+y)
	Space.step(1/60)
	Space.flushQueries()
	local got = table.concat(events,",")
	assert(got==expected,("tick %d expected %s got %s"):format(i,expected,got))
end
move(1,6,0,"b+,a+")
move(2,6,0,"")
move(3,9,9,"b-,a-") -- separated circles with overlapping bounds
move(4,4,3,"b+,a+")
Space.setMask(a,0)
move(5,5,3,"a-")
Space.setMask(a,1)
move(6,5,3,"a+")
move(7,200,0,"b-,a-")
Space.setMonitorable(a,false)
move(8,2,2,"a+")
move(9,200,0,"a-")
print("PASS moving area pairs, asymmetric masks, separation and signal order")
