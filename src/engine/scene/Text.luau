--!nonstrict
-- Font metrics and atlas regions come from the Godot import settings. Layout is
-- cached independently of the label transform and of dialogue character reveal.
local Class = require("../core/Class")
local Platform = require("../core/Platform")
local Hooks = require("../core/Hooks")
local Types = require("../core/Types")
local Color = Types.Color
local Resource = require("./Object").Resource
local Loader = require("./ResourceLoader")
local Control = require("./Control").Control
local Renderer = require("../render/Renderer")
local Font = Class.native("Font",Resource)
local FontFile = Class.native("FontFile",Font)
local Variation = Class.native("FontVariation",Font)
local Rich = Class.native("RichTextLabel",Control)
local fonts, atlases, pages = nil, {}, {}
local white = Color.new(1,1,1,1)
local function atlas(name)
	local cached = atlases[name]
	if not cached then
		cached = assert(Platform.loadAsset("fonts/" .. name),name)
		atlases[name] = cached
	end
	return cached
end
-- The font that stands in for one the asset build made no pages for: Hooks.fallbackFont,
-- else the default font of the index, else its first font. false when there is no font at all.
local fallback
local function fallbackFont()
	if fallback == nil then
		local index = Platform.loadAsset("fonts/index")
		local path = Hooks.fallbackFont or (index and index.default)
		local desc = path and fonts[path]
		if not (desc and desc.sizes) then
			desc = nil
			local first
			for p,d in fonts do
				if d.sizes and (first == nil or p < first) then first,desc = p,d end
			end
		end
		if not desc then
			Platform.warn("the asset build has no font pages: text is measured as empty and not drawn (see docs/ASSETS.md, Fonts)")
		end
		fallback = desc or false
	end
	return fallback
end
-- Metrics of a font without glyphs, for a game that has no font pages.
local blanks = {}
local function blank(size)
	local data = blanks[size]
	if not data then
		data = {name="none",size=size,ascent=math.ceil(size*.8),descent=math.floor(size*.2),line_height=size,
			antialiased=false,subpixel=false,keep_rounding_remainders=false,
			faces={},pages={},glyphs={},kerning={},ligatures={}}
		blanks[size] = data
	end
	return data
end
local function fontData(font,size)
	if not fonts then
		local index = Platform.loadAsset("fonts/index")
		fonts = index and index.fonts or {}
	end
	local base = font
	while base and base.base_font do base = base.base_font end
	local desc = base and fonts[base.resource_path]
	if not desc or not desc.sizes then desc = fallbackFont() end
	if not desc then return blank(size),nil end
	local n = desc.sizes[size]
	if not n then
		local dist = math.huge
		for px,k in desc.sizes do
			if math.abs(px-size) < dist then n,dist = k,math.abs(px-size) end
		end
	end
	local data = atlas(n)
	local fallback = desc.system_fallback and desc.system_fallback[data.size]
	return data,fallback
end
local function glyph(data,fallback,cp)
	local g = data.glyphs[cp]
	if g then return g,data end
	if fallback then
		for _,name in fallback do
			local f = atlas(name)
			if f.glyphs[cp] then return f.glyphs[cp],f end
		end
	end
	return data.glyphs[63],data
end
local function page(data,id)
	local name = data.pages[id]
	local tex = pages[name]
	if not tex then
		local source = Renderer.fileSource("assets://fonts/" .. name)
		if not source then return nil end
		tex = {_rsrc=source}
		pages[name] = tex
	end
	return tex
end
-- Godot adds a font's extra spacing to the glyphs of the font's own file: its
-- space spacing to a space if it has any, its glyph spacing to every other
-- glyph and to a space that has none. A font file with no data of its own
-- (`empty_primary` in the font index) draws every glyph from
-- its fallbacks, which keep their own spacing. Only a space stays with the
-- font, and the extra spacing is then its whole width. (Measured in Godot
-- 4.5.1. Godot also leaves the last glyph of a paragraph without extra
-- spacing, which this does not follow.)
local function spacing(font)
	if not font then return 0,0,true end
	if not fonts then
		local index = Platform.loadAsset("fonts/index")
		fonts = index and index.fonts or {}
	end
	local base = font
	while base.base_font do base = base.base_font end
	local desc = fonts[base.resource_path]
	return font.spacing_space or 0,font.spacing_glyph or 0,not (desc and desc.empty_primary)
end
local function advanceOf(g,cp,space,extra,own)
	if cp == 32 and space ~= 0 then return if own then g[8]+space else space end
	if own then return g[8]+extra end
	return if cp == 32 and extra ~= 0 then extra else g[8]
end
function Font.get_string_size(self,text,_,width,size)
	local data,fallback = fontData(self,size or 16)
	local space,extra,own = spacing(self)
	local x = 0
	for _,cp in utf8.codes(text) do
		local g = glyph(data,fallback,cp)
		if g then x += advanceOf(g,cp,space,extra,own) end
	end
	if width and width >= 0 then x = math.min(width,x) end
	return vector.create(x,data.line_height+(self.spacing_top or 0)+(self.spacing_bottom or 0),0)
end
function Font.get_height(self,size)
	return self:get_string_size("",0,-1,size).y
end

local function runs(self)
	local raw = self.text or ""
	if not self.bbcode_enabled then return raw,{},self.horizontal_alignment end
	local result,colors,stack,images = {},{},{},{}
	local from,idx,alignment = 1,0,self.horizontal_alignment
	local function append(part)
		table.insert(result,part)
		idx += utf8.len(part) or 0
	end
	while true do
		local a,b,tag = string.find(raw,"%[([^%]\n]+)%]",from)
		if not a then append(string.sub(raw,from)) break end
		append(string.sub(raw,from,a-1))
		local color = string.match(tag,"^color=(.+)$")
		local width = tonumber(string.match(tag,"^img=(%d+),center$"))
		if width then
			local start,stop = string.find(raw,"[/img]",b+1,true)
			if start then
				local path = string.sub(raw,b+1,start-1)
				if width>0 and string.match(path,"^res://[%w_/.-]+%.png$") then
					images[idx+1] = {path=path,width=width}
					append("\u{FFFC}") -- one inline object for character reveal and wrapping
				end
				b = stop
			end
		elseif color then
			table.insert(stack,Color.new(color))
			colors[idx+1] = stack[#stack]
		elseif tag == "/color" then
			table.remove(stack)
			colors[idx+1] = stack[#stack] or false
		elseif tag == "center" then alignment = 1
		elseif tag == "right" then alignment = 2
		elseif tag == "br" then append("\n")
		elseif tag == "lb" then append("[")
		elseif tag == "rb" then append("]")
		elseif not (string.sub(tag,1,1)=="/" or tag=="b" or tag=="i" or tag=="u" or tag=="left" or string.find(tag,"=")) then
			append(string.sub(raw,a,b))
		end
		from = b+1
	end
	return table.concat(result),colors,alignment,images
end
function Rich.get_parsed_text(self)
	local text = runs(self)
	return text
end
function Rich.get_total_character_count(self)
	return utf8.len(self:get_parsed_text()) or 0
end
Class.prop(Rich,"text","",function(self,value)
	if self.text==(value or "") then return end
	self.text = value or ""
	self._layout = nil
end)
Class.prop(Rich,"visible_characters",-1,function(self,n)
	self.visible_characters = n
	self.visible_ratio = if n < 0 then 1 else math.min(1,n/math.max(1,self:get_total_character_count()))
end)
Class.prop(Rich,"visible_ratio",1,function(self,v)
	self.visible_ratio = v
	self.visible_characters = if v >= 1 then -1 else math.floor(v*self:get_total_character_count())
end)
function Rich.clear(self) self:set_text("") end
function Rich.append_text(self,t) self:set_text(self.text..t) end
Rich.add_text = Rich.append_text
local function shape(self,width)
	local text,colors,alignment,images = runs(self)
	local font = self:get_theme_font("normal_font")
	local data,fallback = fontData(font,self:get_theme_font_size("normal_font_size"))
	local top,bottom = 0,0
	local space,extra,own = spacing(font)
	-- Like glyph spacing, Godot applies a variation's top/bottom spacing only to lines shaped from its own glyphs.
	if font and own then top,bottom = font.spacing_top or 0,font.spacing_bottom or 0 end
	local lineHeight = data.line_height+top+bottom
	local step = lineHeight + self:get_theme_constant("line_separation")
	local index,x,y,first,brk,longest = 0,0,0,1,0,0
	local list = {}
	local default = self["theme_override_colors/default_color"] or white
	local color = default
	local function finish(last,length)
		local shift = alignment==1 and math.floor((width-length)/2) or alignment==2 and width-length or 0
		for j=first,last do
			local c = list[j]
			c.x += shift
			c.y = y + top + data.ascent
		end
		longest = math.max(longest,length)
		y += step
		first,brk,x = last+1,0,0
	end
	for _,cp in utf8.codes(text) do
		index += 1
		if colors[index] ~= nil then color = colors[index] or default end
		if cp == 10 then
			-- Godot 4.5's paragraph height is its text height + (lines-1)*line_separation +
			-- paragraph_separation: the last line of a paragraph takes paragraph_separation
			-- in place of line_separation, not both.
			finish(#list,x)
			y += self:get_theme_constant("paragraph_separation") - self:get_theme_constant("line_separation")
		else
			local image = images and images[index]
			local g,f,advance
			if image then
				local tex = Loader.load(image.path)
				if not tex then continue end
				image.texture = tex
				advance = image.width
				image.height = math.round(advance*tex:get_height()/tex:get_width())
				image.offset = math.floor((lineHeight-image.height)/2)-top-data.ascent
			else
				g,f = glyph(data,fallback,cp)
				if not g then continue end
				advance = advanceOf(g,cp,space,extra,own)
			end
			if width>0 and self.autowrap_mode~=0 and x+advance>width and #list>=first and cp~=32 then
				if brk>=first and self.autowrap_mode~=1 then
					local cut = brk
					local endx = list[cut].x
					local origin = list[cut+1] and list[cut+1].x or x
					local remain = x-origin
					finish(cut,endx)
					for j=first,#list do list[j].x -= origin end
					x = remain
				else
					finish(#list,x)
				end
			end
			list[#list+1] = {g=g,f=f,cp=cp,x=x,index=index,color=color,image=image}
			if cp==32 then brk = #list end
			x += advance
		end
	end
	-- A newline belongs to the line it ends, so the empty line after a final newline has no
	-- glyphs and no height in Godot: "WRITING\n" centres as one line (the ending credits).
	local trailing = #list < first and string.sub(text,-1) == "\n"
	finish(#list,x)
	local h = y-step+(if trailing then 0 else lineHeight)
	-- get_content_height keeps the last paragraph's separation only when line_separation >= 0.
	if self:get_theme_constant("line_separation") >= 0 then h += self:get_theme_constant("paragraph_separation") end
	-- Godot 4.5 aligns only text that fits (text_rect.size.y > total_height); taller text stays
	-- top-aligned and overflows at the bottom, so its first line is never cut off at the top
	-- (text that ends in a line break is two lines, which may not fit a one-line box).
	local dy = 0
	if self.size.y > h then
		dy = self.vertical_alignment==1 and math.floor((self.size.y-h)/2) or self.vertical_alignment==2 and self.size.y-h or 0
	end
	if dy~=0 then for _,c in list do c.y+=dy end end
	return {list=list,text=self.text,size=self.size,align=self.horizontal_alignment,valign=self.vertical_alignment,w=longest,h=h}
end

-- The VScrollBar of a label whose script asked for it. Godot 4.5 draws it at the label's right
-- edge, full height, as wide as the theme's VScrollBar "scroll" stylebox, while the text
-- overflows, and then shapes the text that much narrower (measured in Godot 4.5.1: with a 4 px
-- stylebox, centred text moves 2 px left).
local function barStyle(self,name)
	local theme = self.theme
	if not theme then return nil end
	local ok,style = pcall(function() return theme["VScrollBar/styles/"..name] end)
	return if ok and type(style)=="table" then style else nil
end
-- StyleBox::get_margin: the content margin, or StyleBoxFlat's border width when it is unset.
local function styleMargin(style,side)
	if not style then return 0 end
	local m = style["content_margin_"..side]
	if type(m)=="number" and m>=0 then return m end
	return style["border_width_"..side] or 0
end
local function barWidth(self)
	if not self._vscroll or self.scroll_active==false then return 0 end
	local bg,grabber = barStyle(self,"scroll"),barStyle(self,"grabber")
	if not bg then return 0 end
	return math.max(styleMargin(bg,"left")+styleMargin(bg,"right"),styleMargin(grabber,"left")+styleMargin(grabber,"right"))
end
local function layout(self)
	local current = self._layout
	local bar = self._vscroll~=nil
	if current and current.text == self.text and current.size == self.size and current.align == self.horizontal_alignment and current.valign == self.vertical_alignment and current.scroll == bar then return current end
	current = shape(self,self.size.x)
	local w = barWidth(self)
	if w>0 and current.h>self.size.y then
		current = shape(self,self.size.x-w)
		current.bar = w
	end
	current.scroll = bar
	self._layout = current
	return current
end
function Rich.get_content_height(self) return layout(self).h end
function Rich.get_content_width(self) return layout(self).w end
-- Labels with a scroll bar, for the mouse (Rich._gui_input).
local scrollers = setmetatable({},{__mode="k"})
-- Credits scroll this Range directly. Allocate it only for labels that
-- actually request scrolling, and keep the glyph layout in content space.
function Rich.get_v_scroll_bar(self)
	local bar=self._vscroll
	if not bar then
		bar=Class.instantiate(Class.byName.VScrollBar)
		bar.name="_VScrollBar"
		bar.visible=false
		self:add_child(bar)
		self._vscroll=bar
		scrollers[self]=true
	end
	bar.max_value=math.max(0,layout(self).h-self.size.y)
	if bar.value>bar.max_value then bar:set_value(bar.max_value) end
	return bar
end
local function drawRun(self,R,list,outline,override,ox,oy)
	local limit=self.visible_characters
	if self._vscroll then oy-=math.floor(self._vscroll.value) end
	-- Keep the clipped region of each ordinary glyph with the layout.
	-- Shadow and outline runs have their own bearings and offsets.
	local normal=outline==0 and ox==0 and oy==0 and not override
	for _,c in list do
		if limit>=0 and c.index>limit then break end
		if c.image then
			if not override then
				local img = c.image
				local tex = img.texture
				local x,y = c.x,c.y+img.offset+oy
				local l,t = math.max(0,x),math.max(0,y)
				local w,h = math.min(self.size.x,x+img.width)-l,math.min(self.size.y,y+img.height)-t
				if w>0 and h>0 then
					local sx,sy = tex:get_width()/img.width,tex:get_height()/img.height
					R:texture_c(tex,l,t,w,h,(l-x)*sx,(t-y)*sy,w*sx,h*sy,white)
				end
			end
			continue
		end
		if normal and c.page then
			R:texture_c(c.page,c.left,c.top,c.w,c.h,c.u,c.v,c.w,c.h,c.color)
			continue
		end
		local g = c.g
		if outline>0 then
			local outlines = c.f.outlines and c.f.outlines[outline]
			g = outlines and outlines[c.cp]
		end
		if not g or g[1]==0 then continue end
		local x,y = c.x+g[6]+ox,c.y+g[7]+oy
		local x0,y0 = math.max(0,x),math.max(0,y)
		local x1,y1 = math.min(self.size.x,x+g[4]),math.min(self.size.y,y+g[5])
		if x1>x0 and y1>y0 then
			local tex = page(c.f,g[1])
			if not tex then continue end
			local w,h,u,v=x1-x0,y1-y0,g[2]+x0-x,g[3]+y0-y
			if normal then
				c.page,c.left,c.top,c.w,c.h,c.u,c.v=tex,x0,y0,w,h,u,v
			end
			R:texture_c(tex,x0,y0,w,h,u,v,w,h,override or c.color)
		end
	end
end
-- ScrollBar geometry in the label's space (Godot 4.5 ScrollBar::get_grabber_size/_offset with
-- max = content height and page = label height; this port's bar runs 0..content-page).
local function grabber(self)
	local info = layout(self)
	local w = info.bar
	if not w then return nil end
	local bg,grab = barStyle(self,"scroll"),barStyle(self,"grabber")
	local h,content = self.size.y,info.h
	local minSize = styleMargin(grab,"top")+styleMargin(grab,"bottom")
	local area = h-styleMargin(bg,"top")-styleMargin(bg,"bottom")-minSize
	local value = self._vscroll and self._vscroll.value or 0
	return self.size.x-w,w,area*math.clamp(value/content,0,1)+styleMargin(bg,"top"),self.size.y/content*area+minSize,area,content
end
local function drawFlat(R,style,x,y,w,h)
	if not style then return end
	local l,t,r,b = style.border_width_left or 0,style.border_width_top or 0,style.border_width_right or 0,style.border_width_bottom or 0
	if style.draw_center~=false and style.bg_color then R:rect(x+l,y+t,w-l-r,h-t-b,style.bg_color) end
	local border = style.border_color
	if border and border.a>0 then
		if t>0 then R:rect(x,y,w,t,border) end
		if b>0 then R:rect(x,y+h-b,w,b,border) end
		if l>0 then R:rect(x,y+t,l,h-t-b,border) end
		if r>0 then R:rect(x+w-r,y+t,r,h-t-b,border) end
	end
end
local function drawBar(self,R)
	local x,w,top,size = grabber(self)
	if not x then return end
	drawFlat(R,barStyle(self,"scroll"),x,0,w,self.size.y)
	drawFlat(R,barStyle(self,if self._dragging then "grabber_pressed" else "grabber"),x,top,w,size)
end
local function scrollBy(self,amount)
	local bar = self:get_v_scroll_bar()
	-- Range rounds to its step of 1.
	bar:set_value(math.round(bar.value+amount))
end
-- The GUI stage of Godot's input for these labels, which nothing else in the port has: the
-- wheel over the text scrolls page*factor/16 (RichTextLabel::gui_input), over the bar page/4,
-- and the bar's track and grabber work as in ScrollBar::gui_input. Returns true when used.
local dragging
local function hit(label,event)
	if label._freed or not label._tree or not label:is_visible_in_tree() then return nil end
	local p = Types.Transform2D.xform(Types.Transform2D.affine_inverse(label:get_global_transform_with_canvas()),event.position)
	if p.x<0 or p.y<0 or p.x>=label.size.x or p.y>=label.size.y then return nil end
	return p
end
function Rich._gui_input(tree,event)
	local MouseButton,MouseMotion = Class.byName.InputEventMouseButton,Class.byName.InputEventMouseMotion
	if dragging then
		local label = dragging.label
		if label._freed or not label._tree or not label:is_visible_in_tree() then
			label._dragging,dragging = nil,nil
		elseif Class.isInstance(event,MouseMotion) then
			local p = Types.Transform2D.xform(Types.Transform2D.affine_inverse(label:get_global_transform_with_canvas()),event.position)
			local _,_,_,_,area,content = grabber(label)
			if area and area>0 then
				local bar = label:get_v_scroll_bar()
				bar:set_value(math.round((dragging.ratio+(p.y-dragging.at)/area)*content))
			end
			return true
		elseif Class.isInstance(event,MouseButton) and event.button_index==1 and not event.pressed then
			label._dragging,dragging = nil,nil
			return true
		end
	end
	if not Class.isInstance(event,MouseButton) or not event.pressed then return false end
	for label in scrollers do
		if label._tree~=tree then continue end
		local p = hit(label,event)
		if not p then continue end
		local x,_,top,size,_,content = grabber(label)
		if not x then continue end
		local onBar = p.x>=x
		local index = event.button_index
		if index==4 or index==5 then
			local sign = if index==4 then -1 else 1
			scrollBy(label,sign*(if onBar then label.size.y/4 else label.size.y*(event.factor or 1)/16))
			return true
		elseif index==1 and onBar then
			if p.y<top then
				scrollBy(label,-label.size.y)
			elseif p.y<top+size then
				label._dragging = true
				dragging = {label=label,at=p.y,ratio=label._vscroll.value/content}
			else
				scrollBy(label,label.size.y)
			end
			return true
		end
	end
	return false
end
require("./SceneTree")._gui_input_hook = Rich._gui_input
Rich._drawable = true
function Rich._draw_item(self,R)
	if self.text=="" or self.size.x<=0 or self.size.y<=0 then return end
	local list = layout(self).list
	if self._vscroll then self:get_v_scroll_bar() end
	local shadow = self["theme_override_colors/font_shadow_color"]
	if shadow and shadow.a>0 then
		-- Godot draws the shadow's stroke (the default theme's shadow_outline_size is 1),
		-- then its fill, both at the shadow offset.
		local ox = self["theme_override_constants/shadow_offset_x"] or 1
		local oy = self["theme_override_constants/shadow_offset_y"] or 1
		local stroke = self["theme_override_constants/shadow_outline_size"] or 1
		if stroke>0 then drawRun(self,R,list,stroke,shadow,ox,oy) end
		drawRun(self,R,list,0,shadow,ox,oy)
	end
	local outline = self:get_theme_constant("outline_size")
	if outline>0 then drawRun(self,R,list,outline,self:get_theme_color("font_outline_color"),0,0) end
	drawRun(self,R,list,0,nil,0,0)
	drawBar(self,R)
end
local function setup()
	Loader.registerExtension("ttf",function(path)
		local f = Class.instantiate(FontFile)
		f.resource_path = path
		return f
	end)
end
return {setup=setup,Font=Font,FontFile=FontFile,FontVariation=Variation,RichTextLabel=Rich}
