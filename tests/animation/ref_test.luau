--!nonstrict
-- Replays tests/animation/ref/scenarios.json against this runtime and compares the event stream
-- (signals, method-track calls, per-frame snapshots) with Godot 4.5.1's trace in
-- tests/animation/ref/anim_ref.json (made by ref/gen_anim_ref.gd; see ref/make_scenarios.py).
-- Run from the toolkit root:  tools/bin/lune run tests/animation/ref_test.luau [scenario-name]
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
local Dictionary = require("../../src/engine/core/Dictionary")
local Variant = require("../../src/engine/core/Variant")
local T = require("../core/testkit")

local C = Class.byName
local getp, setp = Variant.getp, Variant.setp
local V = vector.create

local scenarios = serde.decode("json", fs.readFile("tests/animation/ref/scenarios.json"))
local refs = serde.decode("json", fs.readFile("tests/animation/ref/anim_ref.json"))
local only = process.args[1]

local function dec(v)
	if type(v) == "table" then
		if v.V2 then
			return V(v.V2[1], v.V2[2], 0)
		elseif v.C then
			return Types.Color.new(v.C[1], v.C[2], v.C[3], v.C[4])
		elseif v.R2 then
			return Types.Rect2.new(v.R2[1], v.R2[2], v.R2[3], v.R2[4])
		elseif v.i then
			return v.i
		elseif v[1] ~= nil or next(v) == nil then
			local out = {}
			for i, x in v do
				out[i] = dec(x)
			end
			return Array.from(out, #v)
		end
		local flat = {}
		for k, x in v do
			flat[#flat + 1] = k
			flat[#flat + 1] = dec(x)
		end
		return Dictionary.fromPairs(#flat // 2, flat)
	end
	return v
end

local function f32list(t)
	local out = {}
	for i, x in t do
		out[i] = x
	end
	return Array.from(out, #t)
end

local function buildAnim(d)
	local a = C.Animation.new()
	setp(a, "length", d.length)
	a.loop_mode = d.loop_mode
	for i, t in d.tracks do
		local p = "tracks/" .. (i - 1) .. "/"
		a:_setprop(p .. "type", t.type)
		a:_setprop(p .. "imported", false)
		a:_setprop(p .. "enabled", true)
		a:_setprop(p .. "path", t.path)
		local vals = {}
		for k, x in t.values do
			vals[k] = dec(x)
		end
		local values = Array.from(vals, #t.values)
		if t.type == "value" then
			a:_setprop(p .. "interp", t.interp)
			a:_setprop(p .. "loop_wrap", t.loop_wrap)
			a:_setprop(p .. "keys", Dictionary.fromPairs(4, { "times", f32list(t.times), "transitions", f32list(t.trans), "update", t.update, "values", values }))
		else
			a:_setprop(p .. "interp", 1)
			a:_setprop(p .. "loop_wrap", true)
			a:_setprop(p .. "keys", Dictionary.fromPairs(3, { "times", f32list(t.times), "transitions", f32list(t.trans), "values", values }))
		end
	end
	return a
end

-- driver state
local ev
local main, Tn, Sn, Rn, ap
local cur, pc, si = nil, 1, 0
local results = {}
local done = false

local function sig(name, ...)
	local s = "S:" .. name
	for i = 1, select("#", ...) do
		s ..= ":" .. tostring((select(i, ...)))
	end
	table.insert(ev, s)
end

local function makeReceiver()
	local r = C.Node.new()
	r.name = "R"
	r.v = 0
	r.mark = function(_, tag)
		table.insert(ev, "C:mark:" .. tostring(tag))
	end
	r.play_anim = function(_, tag, n)
		table.insert(ev, "C:play_anim:" .. tostring(tag))
		ap:play(n)
	end
	r.stop_anim = function(_, tag)
		table.insert(ev, "C:stop_anim:" .. tostring(tag))
		ap:stop()
	end
	r.stop_keep = function(_, tag)
		table.insert(ev, "C:stop_keep:" .. tostring(tag))
		ap:stop(true)
	end
	r.pause_anim = function(_, tag)
		table.insert(ev, "C:pause_anim:" .. tostring(tag))
		ap:pause()
	end
	r.seek_anim = function(_, tag, t)
		table.insert(ev, "C:seek_anim:" .. tostring(tag))
		ap:seek(t, true)
	end
	r.setv = function(self, x)
		self.v = x
	end
	return r
end

local function start(driver, sc)
	ev = {}
	pc = 1
	main = C.Node.new()
	main.name = "Main"
	Tn = C.Node2D.new()
	Tn.name = "T"
	main:add_child(Tn)
	Sn = C.Sprite2D.new()
	Sn.name = "S"
	Sn.hframes = 8
	main:add_child(Sn)
	Rn = makeReceiver()
	main:add_child(Rn)
	ap = C.AnimationPlayer.new()
	ap.name = "AP"
	local lib = C.AnimationLibrary.new()
	local names = {}
	for n in sc.anims do
		names[#names + 1] = n
	end
	table.sort(names)
	for _, n in names do
		lib:add_animation(n, buildAnim(sc.anims[n]))
	end
	ap:add_animation_library("", lib)
	for k, v in sc.player do
		setp(ap, k, v)
	end
	local fin = sc.on_finished
	ap:connect("animation_started", function(n)
		sig("animation_started", n)
	end)
	ap:connect("animation_finished", function(n)
		sig("animation_finished", n)
		local act = fin[n]
		if act == "!stop" then
			ap:stop()
		elseif act == "!stop_keep" then
			ap:stop(true)
		elseif act then
			ap:play(act)
		end
	end)
	ap:connect("animation_changed", function(a, b)
		sig("animation_changed", a, b)
	end)
	ap:connect("current_animation_changed", function(n)
		sig("current_animation_changed", n)
	end)
	main:add_child(ap)
	driver:add_child(main)
end

local function snap()
	local p, s, m, rr = getp(Tn, "position"), getp(Tn, "scale"), getp(Tn, "modulate"), getp(Sn, "region_rect")
	local asg = getp(ap, "assigned_animation")
	table.insert(ev, {
		p = { p.x, p.y },
		r = getp(Tn, "rotation"),
		s = { s.x, s.y },
		m = { m.r, m.g, m.b, m.a },
		vis = getp(Tn, "visible"),
		z = getp(Tn, "z_index"),
		f = getp(Sn, "frame"),
		rr = { rr.position.x, rr.position.y, rr.size.x, rr.size.y },
		v = Rn.v,
		play = ap:is_playing(),
		cur = getp(ap, "current_animation"),
		asg = asg,
		pos = (ap:has_section() or asg ~= "") and getp(ap, "current_animation_position") or 0,
		spd = ap:get_playing_speed(),
	})
end

local function runOp(op)
	local o = op[1]
	if o == "play" then
		ap:play(op[2] or "", op[3] or -1, op[4] or 1, op[5] or false)
	elseif o == "play_backwards" then
		ap:play_backwards(op[2])
	elseif o == "play_section" then
		ap:play_section(op[2], op[3], op[4])
	elseif o == "advance" then
		ap:advance(op[2])
	elseif o == "seek" then
		ap:seek(op[2], op[3] or false, op[4] or false)
	elseif o == "stop" then
		ap:stop(op[2] or false)
	elseif o == "pause" then
		ap:pause()
	elseif o == "queue" then
		ap:queue(op[2])
	elseif o == "clear_queue" then
		ap:clear_queue()
	elseif o == "next" then
		ap:animation_set_next(op[2], op[3])
	elseif o == "set" then
		setp(ap, op[2], dec(op[3]))
	else
		error("bad op " .. tostring(o))
	end
end

local function driverProcess(self, _delta)
	if cur ~= nil then
		snap()
	end
	while true do
		if cur == nil then
			repeat
				si += 1
			until si > #scenarios or only == nil or scenarios[si].name == only
			if si > #scenarios then
				done = true
				self:set_process(false)
				return
			end
			cur = scenarios[si]
			start(self, cur)
		end
		if pc > #cur.steps then
			results[#results + 1] = { name = cur.name, ev = ev }
			main:free()
			cur = nil
			continue
		end
		local op = cur.steps[pc]
		pc += 1
		if op[1] == "frame" then
			return
		end
		runOp(op)
	end
end

local tree = C.SceneTree.new()
local root = C.Window.new()
root.name = "root"
tree.root = root
Classes.attach(tree, root)
tree:_set_root(root)
local driver = C.Node.new()
driver.name = "Driver"
driver._process = driverProcess
root:add_child(driver)
driver:set_process_priority(-1000)
local guard = 0
while not done and guard < 100000 do
	tree:_iterate(1 / 60)
	guard += 1
end

---------------------------------------------------------------------------------------------
-- compare
---------------------------------------------------------------------------------------------
local refByName = {}
for _, r in refs do
	refByName[r.name] = r.ev
end

local function show(x)
	if type(x) == "table" then
		local keys = {}
		for k in x do
			keys[#keys + 1] = k
		end
		table.sort(keys)
		local parts = {}
		for _, k in keys do
			local v = x[k]
			if type(v) == "table" then
				local q = {}
				for i, y in v do
					q[i] = string.format("%.6g", y)
				end
				v = "[" .. table.concat(q, ",") .. "]"
			elseif type(v) == "number" then
				v = string.format("%.7g", v)
			end
			parts[#parts + 1] = k .. "=" .. tostring(v)
		end
		return "{" .. table.concat(parts, " ") .. "}"
	end
	return tostring(x)
end

local function numEq(a, b)
	if type(a) ~= "number" or type(b) ~= "number" then
		return a == b
	end
	return math.abs(a - b) <= 1e-5 * math.max(1, math.abs(b))
end

local function snapDiff(a, b)
	local bad = {}
	for k, rv in b do
		local mv = a[k]
		if type(rv) == "table" then
			local ok = type(mv) == "table" and #mv == #rv
			if ok then
				for i = 1, #rv do
					if not numEq(mv[i], rv[i]) then
						ok = false
					end
				end
			end
			if not ok then
				bad[#bad + 1] = k
			end
		elseif not numEq(mv, rv) then
			bad[#bad + 1] = k
		end
	end
	table.sort(bad)
	return bad
end

local total, failedScen = 0, 0
for _, res in results do
	local refEv = refByName[res.name]
	total += 1
	T.section(res.name)
	if refEv == nil then
		T.ok(false, "no reference trace")
		continue
	end
	local mine = res.ev
	local n = math.max(#mine, #refEv)
	local frame = 0
	local firstBad = nil
	for i = 1, n do
		local a, b = mine[i], refEv[i]
		if type(b) == "table" then
			frame += 1
		end
		local ok
		if type(a) == "table" and type(b) == "table" then
			local bad = snapDiff(a, b)
			ok = #bad == 0
			if not ok then
				firstBad = firstBad or { i = i, frame = frame, what = table.concat(bad, ","), a = a, b = b }
			end
		else
			ok = a == b
			if not ok then
				firstBad = firstBad or { i = i, frame = frame, what = "event", a = a, b = b }
			end
		end
		if firstBad then
			break
		end
	end
	if firstBad then
		failedScen += 1
		local ctx = {}
		for j = math.max(1, firstBad.i - 6), math.min(n, firstBad.i + 2) do
			local a, b = mine[j], refEv[j]
			local mark = j == firstBad.i and ">>" or "  "
			if type(a) == "table" and type(b) == "table" then
				local bad = snapDiff(a, b)
				if #bad > 0 then
					local q = {}
					for _, k in bad do
						q[#q + 1] = k .. " mine=" .. show({ [k] = a[k] }) .. " godot=" .. show({ [k] = b[k] })
					end
					ctx[#ctx + 1] = mark .. " #" .. j .. " snap diff: " .. table.concat(q, "; ")
				else
					ctx[#ctx + 1] = mark .. " #" .. j .. " snap ok (pos=" .. tostring(b.pos) .. ")"
				end
			else
				ctx[#ctx + 1] = mark .. " #" .. j .. " mine=" .. show(a) .. "  godot=" .. show(b)
			end
		end
		T.ok(false, "first difference at event " .. firstBad.i .. " (frame " .. firstBad.frame .. ", " .. firstBad.what .. ")\n" .. table.concat(ctx, "\n"))
	else
		T.ok(true)
	end
end
print(string.format("%d scenarios replayed, %d differ from Godot", total, failedScen))
T.finish("animation ref_test")
