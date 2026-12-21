--!nonstrict
--!native
-- Control geometry follows scene/gui/control.cpp. Offsets are relative to the
-- parent's anchor rectangle, including when a scene is instanced under a Control.
local Class = require("../core/Class")
local Types = require("../core/Types")
local Hooks = require("../core/Hooks")
local CanvasItem = require("./CanvasItem").CanvasItem
local Object = require("./Object").Object
local V = vector.create
local ZERO = V(0,0,0)
local Control = Class.native("Control", CanvasItem)
Control._ctl = true
local function parentSize(self)
	local p = self._parent
	if p and p._ctl then return p.size end
	local vp = self._tree and self:get_viewport()
	return vp and vp._size or Class.byName.Viewport._size
end
local function layout(self)
	local p = parentSize(self)
	local x = self.offset_left + p.x*self.anchor_left
	local y = self.offset_top + p.y*self.anchor_top
	local w = self.offset_right + p.x*self.anchor_right - x
	local h = self.offset_bottom + p.y*self.anchor_bottom - y
	local minimum = self.custom_minimum_size
	if w < minimum.x then
		x += (w - minimum.x) * (self.grow_horizontal == 0 and 1 or self.grow_horizontal == 2 and 0.5 or 0)
		w = minimum.x
	end
	if h < minimum.y then
		y += (h - minimum.y) * (self.grow_vertical == 0 and 1 or self.grow_vertical == 2 and 0.5 or 0)
		h = minimum.y
	end
	self.position = V(x,y,0)
	CanvasItem._mark_dirty(self)
	local size = V(w,h,0)
	if self.size ~= size then
		self.size = size
		if self._tree then
			Object._emit(self,"resized")
			self:queue_redraw()
		end
		for _,child in self._children do
			if child._ctl then layout(child) end
		end
	end
end
for _,side in {"left","top","right","bottom"} do
	for _,prefix in {"anchor_","offset_"} do
		local field = prefix .. side
		Class.prop(Control,field,0,function(self,v)
			self[field] = v
			layout(self)
		end)
	end
end
Class.prop(Control,"custom_minimum_size",ZERO,function(self,v)
	self.custom_minimum_size = v
	layout(self)
end)
Class.prop(Control,"position",ZERO,function(self,v)
	local d = v - self.position
	self.offset_left += d.x
	self.offset_top += d.y
	self.offset_right += d.x
	self.offset_bottom += d.y
	layout(self)
end)
Class.prop(Control,"size",ZERO,function(self,v)
	local p = parentSize(self)
	self.offset_right = self.position.x + v.x - p.x*self.anchor_right
	self.offset_bottom = self.position.y + v.y - p.y*self.anchor_bottom
	layout(self)
end)
for key,default in {scale=V(1,1,0),rotation=0,pivot_offset=ZERO} do
	Class.prop(Control,key,default,function(self,v)
		self[key] = v
		CanvasItem._mark_dirty(self)
	end)
end
Class.vprop(Control, "rotation_degrees", function(self) return math.deg(self.rotation) end,
	function(self,v) self:set_rotation(math.rad(v)) end)
Class.vprop(Control, "global_position", function(self)
	if self._xd then CanvasItem._update_global(self) end
	return V(self._gx,self._gy,0)
end,function(self,v)
	local p = self._parent
	if p and p._is_canvas_item and not self.top_level then
		local x,y = CanvasItem._to_local_xy(p,v.x,v.y)
		v = V(x,y,0)
	end
	local pivot = self.pivot_offset
	local t = Types.Transform2D.new(self.rotation,self.scale,0,ZERO)
	self:set_position(v - pivot + t.x*pivot.x + t.y*pivot.y)
end)
function Control._parented(self)
	CanvasItem._parented(self)
	layout(self)
end
function Control._enter_native(self)
	CanvasItem._enter_native(self)
	layout(self)
end
function Control.get_rect(self) return Types.Rect2.new(self.position,self.size) end
function Control.get_global_rect(self) return Types.Rect2.new(self:get_global_position(),self.size) end
function Control.get_minimum_size(self) return self.custom_minimum_size end
Control.get_combined_minimum_size = Control.get_minimum_size
function Control.reset_size(self) self:set_size(self:get_minimum_size()) end
function Control.grab_focus(self)
	local vp = self:get_viewport()
	if not vp then return end
	local prev = vp._focusOwner
	if prev == self then return end
	vp._focusOwner = self
	if prev and not prev._freed then
		Object._emit(prev, "focus_exited")
	end
	Object._emit(self, "focus_entered")
	Object._emit(vp, "gui_focus_changed", self)
end
function Control.has_focus(self)
	local vp = self:get_viewport()
	return vp and vp._focusOwner == self or false
end
function Control.release_focus(self)
	local vp = self:get_viewport()
	if vp and vp._focusOwner == self then
		vp._focusOwner = nil
		Object._emit(self, "focus_exited")
	end
end
for kind,default in {font=false, font_size=16, constant=0, color=Types.Color.new(1,1,1,1), stylebox=false} do
	local prefix = "theme_override_"..kind.."s/"
	Control["get_theme_"..kind] = function(self,key)
		return self[prefix..key] or default or nil
	end
	Control["add_theme_"..kind.."_override"] = function(self,key,value)
		self[prefix..key] = value
		self._layout = nil
	end
	Control["remove_theme_"..kind.."_override"] = function(self,key)
		self[prefix..key] = nil
		self._layout = nil
	end
	Control["has_theme_"..kind.."_override"] = function(self,key)
		return self[prefix..key] ~= nil
	end
end

-- Inventory and shop grids share the same layout. Wait until the end of
-- the current batch so changing categories only needs one layout pass.
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Container = Class.native("Container",Control)
local Grid = Class.native("GridContainer",Container)
local Scroll = Class.native("ScrollContainer",Container)

local function scrollTo(self,x,y)
	local maxX,maxY=0,0
	for _,c in self._children do
		if c._ctl and c.visible then
			maxX=math.max(maxX,c.size.x-self.size.x)
			maxY=math.max(maxY,c.size.y-self.size.y)
		end
	end
	self.scroll_horizontal=math.clamp(math.floor(x),0,maxX)
	self.scroll_vertical=math.clamp(math.floor(y),0,maxY)
	local offset=V(-self.scroll_horizontal,-self.scroll_vertical,0)
	-- Only Control children scroll: a Node2D child (a cursor sprite) is placed by its script.
	for _,c in self._children do
		if c._ctl and c.position~=offset then c:set_position(offset) end
	end
end
Class.prop(Scroll,"scroll_vertical",0,function(self,v) scrollTo(self,self.scroll_horizontal,v) end)
Class.prop(Scroll,"scroll_horizontal",0,function(self,v) scrollTo(self,v,self.scroll_vertical) end)
function Scroll.__init(self) self.clip_contents=true end
function Scroll.ensure_control_visible(self,control)
	local p=control
	local origin=ZERO
	while p and p~=self do
		origin+=p.position
		p=p._parent
	end
	if not p then return end
	local function adjust(start,length,window)
		if start<0 then return start end
		return math.max(0,start+length-window)
	end
	scrollTo(self,self.scroll_horizontal+adjust(origin.x,control.size.x,self.size.x),
		self.scroll_vertical+adjust(origin.y,control.size.y,self.size.y))
end
local function arrange(self)
	self._arrangePending=false
	if self._freed or not self._tree then return end
	local columns=self.columns
	local dx=self["theme_override_constants/h_separation"] or 4
	local dy=self["theme_override_constants/v_separation"] or 4
	local controls,widths,heights={},{},{}
	for _,child in self._children do
		if not child._ctl or not child.visible or child.top_level or child._qfree then continue end
		local col,row=#controls%columns+1,#controls//columns+1
		local size=child:get_combined_minimum_size()
		widths[col]=math.max(widths[col] or 0,size.x)
		heights[row]=math.max(heights[row] or 0,size.y)
		controls[#controls+1]=child
	end
	local x,y,w=0,0,0
	for i,child in controls do
		local col,row=(i-1)%columns+1,(i-1)//columns+1
		if col==1 and row>1 then
			x=0
			y+=heights[row-1]+dy
		end
		local pos,size=V(x,y,0),V(widths[col],heights[row],0)
		if child.position~=pos then child:set_position(pos) end
		if child.size~=size then child:set_size(size) end
		w=math.max(w,x+size.x)
		x+=size.x+dx
	end
	self:set_size(V(w,y+(heights[#heights] or 0),0))
	local p=self._parent
	if p and p.ensure_control_visible then scrollTo(p,p.scroll_horizontal,p.scroll_vertical) end
end
local function queueSort(self)
	if self._arrangePending then return end
	self._arrangePending=true
	Signal.defer(arrange,self)
end
Class.prop(Grid,"columns",1,function(self,v)
	self.columns=math.max(1,math.floor(v))
	queueSort(self)
end)
function Grid.__init(self)
	Variant.sig(self,"child_order_changed"):connect(function() queueSort(self) end)
end
function Grid._enter_native(self)
	Control._enter_native(self)
	queueSort(self)
end
Grid.queue_sort=queueSort

-- BoxContainer::_resort and Container::fit_child_in_rect (scene/gui). The
-- ending credits are a label in a VBoxContainer that is hidden and shown, so
-- a child's visibility change sorts again, as Godot's Container does.
local Box = Class.native("BoxContainer",Container)
local HBox = Class.native("HBoxContainer",Box)
local VBox = Class.native("VBoxContainer",Box)
local SIZE_FILL,SIZE_EXPAND,SIZE_SHRINK_CENTER,SIZE_SHRINK_END = 1,2,4,8
local function fitChild(child,x,y,w,h)
	local minimum=child:get_combined_minimum_size()
	local hf,vf=child.size_flags_horizontal,child.size_flags_vertical
	local rx,ry,rw,rh=x,y,w,h
	if bit32.band(hf,SIZE_FILL)==0 then
		rw=minimum.x
		if bit32.band(hf,SIZE_SHRINK_END)~=0 then rx+=w-minimum.x
		elseif bit32.band(hf,SIZE_SHRINK_CENTER)~=0 then rx+=math.floor((w-minimum.x)/2) end
	end
	if bit32.band(vf,SIZE_FILL)==0 then
		rh=minimum.y
		if bit32.band(vf,SIZE_SHRINK_END)~=0 then ry+=h-minimum.y
		elseif bit32.band(vf,SIZE_SHRINK_CENTER)~=0 then ry+=math.floor((h-minimum.y)/2) end
	end
	local pos,size=V(rx,ry,0),V(rw,rh,0)
	if child.position~=pos then child:set_position(pos) end
	if child.size~=size then child:set_size(size) end
end
local boxQueue
local function boxArrange(self)
	self._arrangePending=false
	if self._freed or not self._tree then return end
	local vertical=self.vertical
	local sep=self["theme_override_constants/separation"] or 4
	local total=if vertical then self.size.y else self.size.x
	local cross=if vertical then self.size.x else self.size.y
	local items,stretchMin,stretchAvail,ratioTotal={},0,0,0
	for _,child in self._children do
		if not child._ctl or child._qfree then continue end
		if not rawget(child,"_boxWatched") then
			child._boxWatched=true
			Variant.sig(child,"visibility_changed"):connect(function()
				local p=child._parent
				if p and p._boxSort then boxQueue(p) end
			end)
		end
		if not child.visible or child.top_level then continue end
		local m=child:get_combined_minimum_size()
		local minimum=math.floor(if vertical then m.y else m.x)
		local flags=if vertical then child.size_flags_vertical else child.size_flags_horizontal
		local item={child=child,min=minimum,final=minimum,stretch=bit32.band(flags,SIZE_EXPAND)~=0}
		stretchMin+=minimum
		if item.stretch then
			stretchAvail+=minimum
			ratioTotal+=child.size_flags_stretch_ratio
		end
		items[#items+1]=item
	end
	if #items==0 then return end
	local stretchDiff=math.max(0,math.floor(total)-(#items-1)*sep-stretchMin)
	stretchAvail+=stretchDiff
	local stretched=false
	while ratioTotal>0 do
		stretched=true
		local refit,err=true,0
		for _,item in items do
			if not item.stretch then continue end
			local ratio=item.child.size_flags_stretch_ratio
			local desired=stretchAvail*ratio/ratioTotal
			local whole=if desired<0 then math.ceil(desired) else math.floor(desired)
			err+=desired-whole
			if desired<item.min then
				item.stretch=false
				ratioTotal-=ratio
				refit=false
				stretchAvail-=item.min
				item.final=item.min
				break
			end
			item.final=whole
			if err>=1 then
				item.final+=1
				err-=1
			end
		end
		if refit then break end
	end
	local ofs=0
	if not stretched then
		if self.alignment==1 then ofs=stretchDiff//2
		elseif self.alignment==2 then ofs=stretchDiff end
	end
	for i,item in items do
		if i>1 then ofs+=sep end
		local from,to=ofs,ofs+item.final
		if item.stretch and i==#items then to=math.floor(total) end
		if vertical then fitChild(item.child,0,from,cross,to-from)
		else fitChild(item.child,from,0,to-from,cross) end
		ofs=to
	end
end
boxQueue=function(self)
	if self._arrangePending then return end
	self._arrangePending=true
	Signal.defer(boxArrange,self)
end
Box._boxSort=true
for _,key in {"alignment","vertical"} do
	Class.prop(Box,key,Box[key] or (if key=="alignment" then 0 else false),function(self,v)
		self[key]=v
		boxQueue(self)
	end)
end
VBox.vertical = true
function Box.__init(self)
	Variant.sig(self,"child_order_changed"):connect(function() boxQueue(self) end)
	Variant.sig(self,"resized"):connect(function() boxQueue(self) end)
end
function Box._enter_native(self)
	Control._enter_native(self)
	boxQueue(self)
end
Box.queue_sort=boxQueue

local ColorRect = Class.native("ColorRect",Control)
ColorRect._drawable = true
function ColorRect._draw_item(self,R)
	R:rect(0,0,self.size.x,self.size.y,self.color)
end
local TextureRect = Class.native("TextureRect",Control)
TextureRect._drawable = true
function TextureRect._draw_item(self,R)
	local t = self.texture
	if not t then return end
	local w,h = t:get_width(),t:get_height()
	local x,y = self.size.x,self.size.y
	local mode = self.stretch_mode
	local dx,dy = 0,0
	if mode == 2 or mode == 3 then
		if mode == 3 then dx,dy = (x-w)*.5,(y-h)*.5 end
		x,y = w,h
	elseif mode >= 4 and w*h > 0 then
		local factor = (mode == 6 and math.max or math.min)(x/w,y/h)
		if mode ~= 4 then dx,dy = (x-w*factor)*.5,(y-h*factor)*.5 end
		x,y = w*factor,h*factor
	end
	R:texture(t,dx,dy,x,y,0,0,w,h,self.flip_h,self.flip_v)
end

-- The two game window skins use stretch mode. Preserve the four corners
-- at source size and stretch only the middle rows and columns.
local NinePatch = Class.native("NinePatchRect",Control)
NinePatch._drawable=true
function NinePatch._draw_item(self,R)
	local tex=self.texture
	if not tex then return end
	local region=self.region_rect
	local x,y=region.position.x,region.position.y
	local w,h=region.size.x,region.size.y
	if w<=0 or h<=0 then x,y,w,h=0,0,tex:get_width(),tex:get_height() end
	local left,right=self.patch_margin_left,self.patch_margin_right
	local top,bottom=self.patch_margin_top,self.patch_margin_bottom
	local dw,dh=math.max(self.size.x,left+right),math.max(self.size.y,top+bottom)
	local sx,dx={0,left,w-right,w},{0,left,dw-right,dw}
	local sy,dy={0,top,h-bottom,h},{0,top,dh-bottom,dh}
	for j=1,3 do
		local sh,th=sy[j+1]-sy[j],dy[j+1]-dy[j]
		if sh<=0 or th<=0 then continue end
		for i=1,3 do
			if i==2 and j==2 and not self.draw_center then continue end
			local sw,tw=sx[i+1]-sx[i],dx[i+1]-dx[i]
			if sw>0 and tw>0 then
				R:texture(tex,dx[i],dy[j],tw,th,x+sx[i],y+sy[j],sw,sh,false,false)
			end
		end
	end
end

local Range = Class.native("Range",Control)
Class.prop(Range,"value",0,function(self,v)
	if not self.allow_lesser then v = math.max(v,self.min_value) end
	if not self.allow_greater then v = math.min(v,self.max_value) end
	if v ~= self.value then
		self.value = v
		if self._tree then Object._emit(self,"value_changed",v) end
	end
end)
Class.vprop(Range, "ratio", function(self)
	local diff = self.max_value - self.min_value
	return diff > 0 and math.clamp((self.value-self.min_value)/diff,0,1) or 0
end,function(self,v) self:set_value(self.min_value + v*(self.max_value-self.min_value)) end)
local Bar = Class.native("TextureProgressBar",Range)
Bar._drawable = true
-- A display that downsamples both axes of a texture squeezed horizontally blends the solid
-- rows of a thin bar with its transparent border. Textures listed in Hooks.solidBarRows are
-- drawn as one rectangle per row instead, inside the one-pixel border, preserving the crop.
local function barTexture(R,t,tint,ratio,mode,offset)
	if not t or ratio <= 0 then return end
	local w,h = t:get_width(),t:get_height()
	local x,y = 0,0
	if mode == 2 or mode == 3 then
		if mode == 3 then y = h*(1-ratio) end
		h *= ratio
	else
		if mode == 1 then x = w*(1-ratio) end
		w *= ratio
	end
	local rows = Hooks.solidBarRows[t.resource_path]
	if rows and mode == 0 then
		local width = math.min(w,t:get_width()-1)-1
		if width > 0 then
			for i,rgb in rows do
				R:rect(offset.x+1,offset.y+i,width,1,Types.Color.new(
					rgb[1]/255*tint.r,rgb[2]/255*tint.g,rgb[3]/255*tint.b,tint.a))
			end
		end
		return
	end
	R:texture_c(t,x+offset.x,y+offset.y,w,h,x,y,w,h,tint)
end
function Bar._draw_item(self,R)
	barTexture(R,self.texture_under,self.tint_under,1,0,ZERO)
	barTexture(R,self.texture_progress,self.tint_progress,self:get_ratio(),self.fill_mode,self.texture_progress_offset or ZERO)
	barTexture(R,self.texture_over,self.tint_over,1,0,ZERO)
end
return {Control=Control,Range=Range,Bar=Bar}
