--!nonstrict
-- Replays tests/physics/ref/scenarios.json in the engine and compares every record with the
-- Godot 4.5.1 output in tests/physics/ref/physics_ref.json (regenerate with
-- `python tests/make_refs.py physics`). The scenario interpreter mirrors gen_physics_ref.gd.
-- Run from the toolkit root:  tools/bin/lune run tests/physics/physics_ref_test.luau [scenario] [-v]
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")

local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local Variant = require("../../src/engine/core/Variant")
local T = require("../core/testkit")

local C = Class.byName
local V = vector.create
local setp = Variant.setp

local TOL = 1e-3
-- per-scenario tolerance overrides (documented deviations, see below)
local SCEN_TOL = {}

local only, verbose, dump = nil, false, nil
for i, a in process.args do
	if a == "-v" then
		verbose = true
	elseif a == "-o" then
		dump = process.args[i + 1]
	elseif process.args[i - 1] == "-o" then
		continue
	else
		only = a
	end
end

local function v2(a)
	return V(a[1], a[2], 0)
end

local function conv(v)
	if type(v) == "table" and #v == 2 and type(v[1]) == "number" then
		return v2(v)
	end
	return v
end

local function nm(o)
	if o == nil then
		return ""
	end
	return o.name
end

local function makeShape(s)
	local k = s.kind
	if k == "rect" then
		local r = C.RectangleShape2D.new()
		setp(r, "size", v2(s.size))
		return r
	elseif k == "circle" then
		local c = C.CircleShape2D.new()
		setp(c, "radius", s.r)
		return c
	elseif k == "capsule" then
		local c = C.CapsuleShape2D.new()
		setp(c, "radius", s.r)
		setp(c, "height", s.h)
		return c
	elseif k == "segment" then
		local g = C.SegmentShape2D.new()
		g.a = v2(s.a)
		g.b = v2(s.b)
		return g
	elseif k == "convex" then
		local p = C.ConvexPolygonShape2D.new()
		local pts = {}
		for i, q in s.points do
			pts[i] = v2(q)
		end
		setp(p, "points", Array.from(pts))
		return p
	end
	error("shape kind " .. tostring(k))
end

local function makeTree()
	local tree = C.SceneTree.new()
	local root = C.Window.new()
	root.name = "root"
	tree.root = root
	Classes.attach(tree, root)
	tree:_set_root(root)
	return tree, root
end

-- Node.queue_free currently never deletes (it sets _qfree before SceneTree._queue_delete, which
-- then skips the node); queue through the tree directly so that deletion happens at Godot's time.
local function queueFree(n)
	local tree = n._tree
	if tree and not n._qfree then
		tree:_queue_delete(n)
	else
		n:queue_free()
	end
end

local function runScenario(tree, root, sc)
	local D = { nodes = {}, frame = 0, records = {}, done = false }
	local function rec(r)
		if not D.done then
			D.records[#D.records + 1] = r
		end
	end
	local function excl(st)
		local out = Array.new()
		if st.exclude then
			for _, n in st.exclude do
				out:append(D.nodes[n]:get_rid())
			end
		end
		return out
	end
	local function shapeParams(st)
		local p = C.PhysicsShapeQueryParameters2D.new()
		p.shape = makeShape(st.shape)
		p.transform = Types.Transform2D.new(st.rot or 0, v2(st.at))
		p.motion = v2(st.motion or { 0, 0 })
		p.collision_mask = st.mask or 0xFFFFFFFF
		p.collide_with_areas = st.areas or false
		p.exclude = excl(st)
		return p
	end
	local driver = C.Node2D.new()
	driver.name = "Driver"
	local function runStep(st, delta)
		local op = st.op
		local n = st.node and D.nodes[st.node]
		local dss = driver:get_world_2d().direct_space_state
		local f = D.frame
		if op == "slide" then
			if st.vel then
				n.velocity = v2(st.vel)
			end
			if st.gravity then
				n.velocity = V(n.velocity.x, n.velocity.y + st.gravity * delta, 0)
			end
			if st.xvel then
				n.velocity = V(st.xvel, n.velocity.y, 0)
			end
			n:move_and_slide()
			local gp = n:get_global_position()
			local fnv, wn, rv = n:get_floor_normal(), n:get_wall_normal(), n:get_real_velocity()
			rec({ f, "slide", nm(n), gp.x, gp.y, n.velocity.x, n.velocity.y, n:is_on_floor() and 1 or 0, n:is_on_wall() and 1 or 0, n:is_on_ceiling() and 1 or 0, n:get_slide_collision_count(), fnv.x, fnv.y, wn.x, wn.y, rv.x, rv.y })
		elseif op == "setvel" then
			n.velocity = v2(st.vel)
		elseif op == "collide" then
			if st.at then
				setp(n, "global_position", v2(st.at))
			end
			local c = n:move_and_collide(v2(st.motion), st.test or false)
			local gp = n:get_global_position()
			if c then
				local p, q, t, r = c:get_position(), c:get_normal(), c:get_travel(), c:get_remainder()
				rec({ f, "collide", nm(n), 1, gp.x, gp.y, p.x, p.y, q.x, q.y, t.x, t.y, r.x, r.y, c:get_depth(), nm(c:get_collider()), c:get_collider_shape_index() })
			else
				rec({ f, "collide", nm(n), 0, gp.x, gp.y })
			end
		elseif op == "setpos" then
			setp(n, "position", v2(st.pos))
		elseif op == "move" then
			setp(n, "position", n.position + v2(st.d))
		elseif op == "ray" then
			local q = C.PhysicsRayQueryParameters2D.create(v2(st.from_pt), v2(st.to_pt), st.mask or 0xFFFFFFFF, excl(st))
			q.collide_with_areas = st.areas or false
			q.hit_from_inside = st.inside or false
			local r = dss:intersect_ray(q)
			if r:is_empty() then
				rec({ f, "ray", st.label, 0 })
			else
				local keys = {}
				local ka = r:keys()
				for i = 0, ka.n - 1 do
					keys[i + 1] = ka[i]
				end
				rec({ f, "ray", st.label, 1, r.position.x, r.position.y, r.normal.x, r.normal.y, nm(r.collider), r.shape, r.collider_id == r.collider:get_instance_id() and 1 or 0, keys })
			end
		elseif op == "point" or op == "shape" then
			local res
			if op == "point" then
				local p = C.PhysicsPointQueryParameters2D.new()
				p.position = v2(st.at)
				p.collide_with_areas = st.areas or false
				res = dss:intersect_point(p)
			else
				res = dss:intersect_shape(shapeParams(st))
			end
			local names = {}
			for i = 0, res.n - 1 do
				local d = res[i]
				names[#names + 1] = nm(d.collider) .. ":" .. tostring(d.shape)
			end
			table.sort(names)
			rec({ f, op, st.label, names })
		elseif op == "cast" then
			local r = dss:cast_motion(shapeParams(st))
			rec({ f, "cast", st.label, r[0], r[1] })
		elseif op == "rest" then
			local r = dss:get_rest_info(shapeParams(st))
			if r:is_empty() then
				rec({ f, "rest", st.label, 0 })
			else
				local who = ""
				for _, node in D.nodes do
					if node._id == r.collider_id then
						who = node.name
					end
				end
				rec({ f, "rest", st.label, 1, r.point.x, r.point.y, r.normal.x, r.normal.y, who, r.shape })
			end
		elseif op == "raycast" then
			if st.force then
				n:force_raycast_update()
			end
			if n:is_colliding() then
				local p, q = n:get_collision_point(), n:get_collision_normal()
				rec({ f, "raycast", nm(n), 1, p.x, p.y, q.x, q.y, nm(n:get_collider()), n:get_collider_shape() })
			else
				rec({ f, "raycast", nm(n), 0 })
			end
		elseif op == "pos" then
			local gp = n:get_global_position()
			local lv = V(0, 0, 0)
			if Class.isInstance(n, C.RigidBody2D) then
				lv = n.linear_velocity
			end
			rec({ f, "pos", nm(n), gp.x, gp.y, n.rotation, lv.x, lv.y })
		elseif op == "deferred" then
			n:set_deferred(st.prop, conv(st.value))
		elseif op == "set" then
			setp(n, st.prop, conv(st.value))
		elseif op == "deferred_impulse" then
			n:call_deferred("apply_central_impulse", v2(st.impulse))
		elseif op == "free" then
			queueFree(n)
		else
			error("op " .. tostring(op))
		end
	end
	driver._physics_process = function(_self, delta)
		D.frame += 1
		if D.frame > sc.frames then
			D.done = true
			return
		end
		for _, st in sc.steps do
			local f0 = st.from or 1
			local f1 = st.to or f0
			if D.frame >= f0 and D.frame <= f1 then
				runStep(st, delta)
			end
		end
	end
	root:add_child(driver)
	for _, nd in sc.nodes do
		local n = C[nd.type].new()
		n.name = nd.name
		setp(n, "position", v2(nd.pos or { 0, 0 }))
		setp(n, "rotation", nd.rot or 0)
		if nd.layer then
			setp(n, "collision_layer", nd.layer)
		end
		if nd.mask then
			setp(n, "collision_mask", nd.mask)
		end
		if nd.props then
			for k, v in nd.props do
				setp(n, k, conv(v))
			end
		end
		if nd.material then
			local m = C.PhysicsMaterial.new()
			m.bounce = nd.material.bounce or 0
			m.friction = nd.material.friction or 1
			setp(n, "physics_material_override", m)
		end
		for _, s in nd.shapes or {} do
			local cs
			if s.kind == "polygon" then
				cs = C.CollisionPolygon2D.new()
				local pts = {}
				for i, q in s.points do
					pts[i] = v2(q)
				end
				setp(cs, "build_mode", s.mode or 0)
				setp(cs, "polygon", Array.from(pts))
			else
				cs = C.CollisionShape2D.new()
				setp(cs, "shape", makeShape(s))
				setp(cs, "one_way_collision", s.oneway or false)
				setp(cs, "disabled", s.disabled or false)
			end
			setp(cs, "position", v2(s.pos or { 0, 0 }))
			setp(cs, "rotation", s.rot or 0)
			n:add_child(cs)
		end
		D.nodes[nd.name] = n
		driver:add_child(n)
		if Class.isInstance(n, C.Area2D) then
			local aname = n.name
			for _, sig in { "body_entered", "body_exited", "area_entered", "area_exited" } do
				Variant.sig(n, sig):connect(function(o)
					rec({ D.frame, "sig", aname, sig, nm(o), -1, -1 })
				end)
			end
			for _, sig in { "body_shape_entered", "body_shape_exited", "area_shape_entered", "area_shape_exited" } do
				Variant.sig(n, sig):connect(function(_rid, o, a, b)
					rec({ D.frame, "sig", aname, sig, nm(o), a, b })
				end)
			end
		end
	end
	local guard = 0
	while not D.done and guard < 10000 do
		tree:_physics_step()
		guard += 1
	end
	queueFree(driver)
	for _ = 1, 3 do
		tree:_physics_step()
	end
	local st = require("../../src/engine/physics/Space").stats()
	T.eq(st.entries + st.big, 0, sc.name .. ": space empty after cleanup")
	return D.records
end

-- comparison -------------------------------------------------------------------------------------
-- Field tolerances. The server computes in doubles, Godot in float32: single queries agree to ~1e-4,
-- multi-frame sliding accumulates float32 noise (contact normals of nearly-resting contacts are
-- derived from 0.08 px deep contact pairs in Godot and are noisy at ~1e-4 there). real_velocity is
-- position delta * 60, so its tolerance is 60x the position tolerance.
local FIELD_TOL = {
	-- rigid bodies (bounce, resting box, CCD impact): positions within 2e-3 over 120 frames
	pos = { [4] = 5e-3, [5] = 5e-3, [6] = 1e-3, [7] = 0.02, [8] = 0.02 },
	slide = { [4] = 1e-2, [5] = 1e-2, [6] = 1e-2, [7] = 1e-2, [12] = 5e-3, [13] = 5e-3, [14] = 5e-3, [15] = 5e-3, [16] = 0.6, [17] = 0.6 },
}

local function cmp(a, b, tol)
	local ta = type(a)
	if ta ~= type(b) then
		return false
	end
	if ta == "number" then
		return math.abs(a - b) <= tol * math.max(1, math.abs(b) / 1000)
	elseif ta == "table" then
		if #a ~= #b then
			return false
		end
		for i = 1, #a do
			if not cmp(a[i], b[i], tol) then
				return false
			end
		end
		return true
	end
	return a == b
end

-- Area events delivered in the same flush are ordered by Godot's broadphase (BVH pair order),
-- which is not reproducible: sort runs of "sig" records of one frame by (area, other); the
-- order of the signals for one (area, other) pair is kept.
local function canonical(list)
	local out = table.clone(list)
	local i = 1
	while i <= #out do
		local r = out[i]
		if r[2] == "sig" then
			local j = i
			while j + 1 <= #out and out[j + 1][2] == "sig" and out[j + 1][1] == r[1] do
				j += 1
			end
			local run = {}
			for k = i, j do
				run[#run + 1] = { k = k, r = out[k] }
			end
			table.sort(run, function(x, y)
				local kx, ky = x.r[3] .. "|" .. x.r[5], y.r[3] .. "|" .. y.r[5]
				if kx ~= ky then
					return kx < ky
				end
				return x.k < y.k
			end)
			for k = i, j do
				out[k] = run[k - i + 1].r
			end
			i = j + 1
		else
			i += 1
		end
	end
	return out
end

local function show(r)
	return T.show(r)
end

local ref = serde.decode("json", fs.readFile("tests/physics/ref/physics_ref.json"))
local scen = serde.decode("json", fs.readFile("tests/physics/ref/scenarios.json")).scenarios

local tree, root = makeTree()
local maxErr = {}
local dumped = {}
for _, sc in scen do
	if only == nil or only == sc.name then
		T.section(sc.name)
		local raw = runScenario(tree, root, sc)
		dumped[sc.name] = raw
		local mine = canonical(raw)
		local theirs = canonical(ref[sc.name])
		local tol = SCEN_TOL[sc.name] or TOL
		local n = math.max(#mine, #theirs)
		local bad = 0
		local worst = 0
		for i = 1, n do
			local a, b = mine[i], theirs[i]
			if a and b and type(a[2]) == "string" then
				for k = 1, #b do
					if type(a[k]) == "number" and type(b[k]) == "number" then
						worst = math.max(worst, math.abs(a[k] - b[k]))
					end
				end
			end
			local ok = a ~= nil and b ~= nil and #a == #b
			if ok then
				local ft = FIELD_TOL[b[2]]
				for k = 1, #b do
					if not cmp(a[k], b[k], ft and ft[k] or tol) then
						ok = false
						break
					end
				end
			end
			if not ok then
				bad += 1
				if bad <= (verbose and 50 or 6) then
					print("  mismatch #" .. i .. "\n    mine:  " .. (a and show(a) or "nil") .. "\n    godot: " .. (b and show(b) or "nil"))
				end
			end
		end
		maxErr[sc.name] = worst
		if verbose then
			-- per (record kind, field) maximum difference
			local per = {}
			for i = 1, math.min(#mine, #theirs) do
				local a, b = mine[i], theirs[i]
				if a[2] == b[2] then
					for k = 4, #b do
						if type(a[k]) == "number" and type(b[k]) == "number" then
							local key = b[2] .. "#" .. k
							local d = math.abs(a[k] - b[k])
							if d > (per[key] or 0) then
								per[key] = d
								per[key .. "@"] = i
							end
						end
					end
				end
			end
			for key, d in per do
				if type(d) == "number" and not string.find(key, "@") and d > 1e-4 then
					print(string.format("    field %-10s max %.4g at record %d", key, d, per[key .. "@"]))
				end
			end
		end
		T.ok(bad == 0, string.format("%s: %d records, %d mismatches (max abs diff %.3g)", sc.name, n, bad, worst))
	end
end
if dump then
	fs.writeFile(dump, serde.encode("json", dumped))
end
for k, v in maxErr do
	print(string.format("  %-16s max abs diff %.3g", k, v))
end
T.finish("physics_ref_test")
