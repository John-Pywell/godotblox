--!nonstrict
--!native
-- Particle emitters share the 2D draw path. Give each emitter its own random
-- sequence so visual effects never change combat or drop rolls.
local Class = require("../core/Class")
local Platform = require("../core/Platform")
local Color = require("../core/Types").Color
local Canvas = require("./CanvasItem")
local Node2D = Canvas.Node2D
local Object = require("./Object").Object
local CPU = Class.native("CPUParticles2D",Node2D)
local GPU = Class.native("GPUParticles2D",Node2D)
CPU._particleBounds = true
GPU._particleBounds = true
local rad,cos,sin,pi,abs = math.rad,math.cos,math.sin,math.pi,math.abs
local camFrame,camX,camY = -1,0,0
local function random(e)
	e._seed = (e._seed*48271)%2147483647
	return e._seed/2147483647
end
local function range(e,lo,hi)
	return lo+(hi-lo)*random(e)
end
local function spawn(e,p,t,m)
	local x,y=0,0
	local shape=m.emission_shape or 0
	local direction=m.direction or e.direction
	local angle=math.atan2(direction.y,direction.x)
	local tint=m.color or e.color
	if shape==3 then
		local rect=m.emission_rect_extents or m.emission_box_extents or e.emission_rect_extents
		x,y=range(e,-rect.x,rect.x),range(e,-rect.y,rect.y)
	elseif shape==1 or shape==2 then
		local r=(m.emission_sphere_radius or 1)*(if shape==1 then math.sqrt(random(e)) else 1)
		local a=random(e)*2*pi
		x,y=r*cos(a),r*sin(a)
	elseif shape>=4 then
		local points=m.emission_points
		if points and points.n and points.n>0 then
			local idx=math.floor(random(e)*points.n)
			local v=points[idx]
			x,y=v.x,v.y
			if shape==5 and m.emission_normals and m.emission_normals[idx] then
				local normal=m.emission_normals[idx]
				angle+=math.atan2(normal.y,normal.x)
			end
			if m.emission_colors and m.emission_colors[idx] then tint=m.emission_colors[idx] end
		end
	end
	local speed=range(e,m.initial_velocity_min or 0,m.initial_velocity_max or 0)
	angle+=rad((m.spread or 45)*range(e,-1,1))
	local vx,vy=speed*cos(angle),speed*sin(angle)
	if not e.local_coords then
		if e._xd then Canvas.CanvasItem._update_global(e) end
		x,y=e._gx+e._ga*x+e._gc*y,e._gy+e._gb*x+e._gd*y
		vx,vy=e._ga*vx+e._gc*vy,e._gb*vx+e._gd*vy
	end
	p.x,p.y,p.vx,p.vy=x,y,vx,vy
	p.time=t
	p.life=math.max(.001,e.lifetime*(1-random(e)*e.lifetime_randomness))
	p.scale=range(e,m.scale_amount_min or m.scale_min or 1,m.scale_amount_max or m.scale_max or 1)
	p.rot=rad(range(e,m.angle_min or 0,m.angle_max or 0))
	p.speed=rad(range(e,m.angular_velocity_min or 0,m.angular_velocity_max or 0))
	p.damping=range(e,m.damping_min or 0,m.damping_max or 0)
	p.color=tint
	-- CanvasItemMaterial particle animation: start frame and cycles per lifetime
	local ao0,ao1=m.anim_offset_min or 0,m.anim_offset_max or 0
	local as0,as1=m.anim_speed_min or 0,m.anim_speed_max or 0
	p.anim=if ao1~=ao0 then range(e,ao0,ao1) else ao0
	p.animSpeed=if as1~=as0 then range(e,as0,as1) else as0
end

local function init(self)
	self._seed=(self._id or 1)%2147483646+1
	self._particles={}
	self._age=0
	self._live=0
	self._drawable=false
end
local function restart(self)
	self._age=0
	self._live=0
	self._offSleep=nil
	self._offAcc=0
	self._offscreen=false
	self.emitting=true
	self:_invalidateBounds()
	self._drawable=true
	table.clear(self._particles)
	self:set_process_internal(true)
end
local function setEmitting(self,v)
	if self.emitting==v then return end
	self.emitting=v
	self._offSleep=nil
	self._offAcc=0
	self._offscreen=false
	if v then
		if self.one_shot or self._live==0 then restart(self) end
		self:set_process_internal(true)
		-- Godot updates a starting emitter at once ("first update before rendering to avoid one
		-- frame delay after emitting starts"), so its first particles show in this frame.
		if self._age==0 and self._tree and self:is_visible_in_tree() then
			self:_internal_process(self:get_process_delta_time())
		end
	end
end
local function tick(e,dt)
	local sl = rawget(e, "_offSleep")
	if sl then
		local tree = e._tree
		if tree and tree._frames < sl and e.emitting then
			e._offAcc = (rawget(e, "_offAcc") or 0) + dt
			return
		end
		dt += (rawget(e, "_offAcc") or 0)
		e._offSleep = nil
		e._offAcc = 0
	end
	-- Skip simulating continuous ambient emitters that are far outside the camera view;
	-- advancing _age lets them catch up seamlessly when the player approaches.
	if not Platform.headless and not e.one_shot and e.emitting and not e._xd then
		local tree = e._tree
		if tree then
			local f = tree._frames
			if camFrame ~= f then
				camFrame = f
				local root = tree.root
				if root then
					local ct = root:get_canvas_transform()
					local sz = root._size
					local a, d = ct.x.x, ct.y.y
					if a ~= 0 and d ~= 0 then
						camX = (sz.x * 0.5 - ct.origin.x) / a
						camY = (sz.y * 0.5 - ct.origin.y) / d
					end
				end
			end
			local dx, dy = abs(e._gx - camX), abs(e._gy - camY)
			if dx > 480 or dy > 320 then
				e._age += dt * e.speed_scale
				e._offscreen = true
				if dx > 600 or dy > 440 then
					e._offSleep = f + 15
					e._offAcc = 0
				end
				return
			end
		end
	end
	e._offscreen = false
	local m=e.process_material or e
	local t=e._age+dt*e.speed_scale
	local lifetime=math.max(.001,e.lifetime)
	local amount=math.clamp(math.floor(e.amount),1,8192)
	local step=lifetime*(1-e.explosiveness)/amount
	local live=0
	for i=1,amount do
		local p=e._particles[i]
		if not p then
			p={next=(i-1+random(e)*e.randomness)*step}
			e._particles[i]=p
		end
		if p.next<=t then
			local at=p.next
			if not e.one_shot then at+=math.floor((t-at)/lifetime)*lifetime end
			p.next=if e.one_shot then math.huge else at+lifetime
			if e.emitting then spawn(e,p,at,m) end
		end
		if p.time and t-p.time<p.life then live+=1 else p.time=nil end
	end
	e._age,e._live=t,live
	if e.one_shot and t>=lifetime then e.emitting=false end
	if not e.emitting and live==0 then
		e:set_process_internal(false)
		e._drawable=false
		e._drawBounds=nil
		Object._emit(e,"finished")
	end
end
local function enter(self)
	Node2D._enter_native(self)
	if self.emitting then
		self:_invalidateBounds()
		self._drawable=true
		self:set_process_internal(true)
		if self.preprocess>0 then tick(self,self.preprocess) end
	end
end
local function draw(e,R)
	if e._live==0 or rawget(e, "_offscreen") then return end
	local m=e.process_material or e
	local tex=e.texture
	local tw,th=1,1
	if tex then tw,th=tex:get_width(),tex:get_height() end
	-- Godot's particle material shrinks the quad to one frame of the sheet
	local mat=e.material
	local hf,vf,loop=1,1,false
	if mat and mat.particles_animation then
		hf,vf=math.max(1,mat.particles_anim_h_frames or 1),math.max(1,mat.particles_anim_v_frames or 1)
		loop=mat.particles_anim_loop
	end
	local frames=hf*vf
	local fw,fh=tw/hf,th/vf
	local gravity=m.gravity or e.gravity
	local curve=m.scale_amount_curve or m.scale_curve
	if curve and curve.curve then curve=curve.curve end
	local ramp=m.color_ramp
	if ramp and ramp.gradient then ramp=ramp.gradient end
	local det=e._ga*e._gd-e._gb*e._gc
	if det==0 then return end
	local left,top=R.clip_x,R.clip_y
	local right,bottom=left+R.clip_w,top+R.clip_h
	for i=1,math.min(#e._particles,e.amount) do
		local p=e._particles[i]
		if not p.time then continue end
		local t=e._age-p.time
		local f=t/p.life
		local dx,dy=p.vx*t,p.vy*t
		if p.damping>0 then
			local speed=math.sqrt(p.vx*p.vx+p.vy*p.vy)
			if speed>0 then
				local tt=math.min(t,speed/p.damping)
				local k=tt*(1-.5*p.damping*tt/speed)
				dx,dy=p.vx*k,p.vy*k
			end
		end
		local x=p.x+dx+.5*gravity.x*t*t
		local y=p.y+dy+.5*gravity.y*t*t
		if not e.local_coords then
			local wx,wy=x-e._gx,y-e._gy
			x,y=(e._gd*wx-e._gc*wy)/det,(e._ga*wy-e._gb*wx)/det
		end
		local scale=p.scale
		if curve and curve.sample_baked then scale*=curve:sample_baked(f) end
		if scale<=0 then continue end
		-- Conservative for any particle rotation. The local clip rect is
		-- captured before a push/pop can invalidate it.
		local reach=(fw+fh)*scale*.5
		if x+reach<left or x-reach>right or y+reach<top or y-reach>bottom then continue end
		local tint=p.color
		if ramp and ramp.sample then
			local c=ramp:sample(f)
			tint=Color.new(c.r*tint.r,c.g*tint.g,c.b*tint.b,c.a*tint.a)
		end
		if tint.a<=0 then continue end
		local w,h=fw*scale,fh*scale
		if tex then
			local a=p.rot+p.speed*t
			local sx,sy=0,0
			if frames>1 then
				local fr=math.floor(((p.anim or 0)+f*(p.animSpeed or 0))*frames)
				fr=if loop then fr%frames else math.clamp(fr,0,frames-1)
				sx,sy=(fr%hf)*fw,math.floor(fr/hf)*fh
			end
			if a~=0 then R:push(cos(a),sin(a),-sin(a),cos(a),x,y) x,y=0,0 end
			R:texture_rgba(tex,x-w/2,y-h/2,w,h,sx,sy,fw,fh,tint.r,tint.g,tint.b,tint.a,false,false)
			if a~=0 then R:pop() end
		else
			R:rect(x-w/2,y-h/2,w,h,tint)
		end
	end
end
for _,C in {CPU,GPU} do
	C._drawable=true
	C.__init=init
	C._enter_native=enter
	C._internal_process=tick
	C._draw_item=draw
	C.restart=restart
	C.is_emitting=function(e) return e.emitting end
	Class.signal(C,"finished")
	Class.prop(C,"emitting",true,setEmitting)
	for key,value in {amount=8,lifetime=1,speed_scale=1,one_shot=false,preprocess=0,randomness=0,
		explosiveness=0,lifetime_randomness=0,local_coords=false,emission_shape=0,emission_sphere_radius=1,
		emission_rect_extents=vector.create(1,1,0),direction=vector.create(1,0,0),spread=45,
		gravity=vector.create(0,980,0),color=Color.new(1,1,1,1),scale_amount_min=1,scale_amount_max=1} do
		Class.prop(C,key,value)
	end
end
return {CPUParticles2D=CPU,GPUParticles2D=GPU}
