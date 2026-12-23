--!nonstrict
-- Run the retained Roblox backend under Lune, including atlas writes.
local fs=require("@lune/fs")
local luau=require("@lune/luau")
local B64=require("../../src/engine/core/Base64")
local Soft=require("../../src/engine/render/SoftGfx")
local Lighting=require("../../src/roblox/Lighting")
local function noop() end
local event={Connect=noop}
local function tuple(x,y,z) return {x,y,z,X=x,Y=y} end

return function(platform)
	local labels,edits,frames={},{},{}
	local function new(kind)
		local obj={Visible=true,IsLoaded=true,AbsoluteSize=vector.create(1024,576,0),GetPropertyChangedSignal=function() return event end}
		if kind=="Frame" then table.insert(frames,obj) end
		if kind=="ImageLabel" then
			if platform.delay then obj.IsLoaded=false end
			-- A new image is not loaded yet, even on a recycled label.
			local fields=obj
			obj=setmetatable({},{__index=fields,__newindex=function(_,k,v)
				if k=="Image" and v~=fields.Image and platform.delay then fields.IsLoaded=false end
				-- Image and ImageContent are one property in Roblox.
				if k=="Image" then fields.ImageContent=nil elseif k=="ImageContent" then fields.Image="" end
				fields[k]=v
			end})
			table.insert(labels,obj)
		end
		return obj
	end
	local guiService={GetGuiInset=function() return vector.create(0,57,0),vector.zero end,GetPropertyChangedSignal=function() return event end}
	function guiService:CreateEditableImage(options)
		local size=options.Size
		local img=Soft.create(size.X,size.Y)
		img.Size,img.writes=size,0
		function img:WritePixelsBuffer(pos,area,pixels)
			-- Roblox rejects a buffer of any other length.
			assert(buffer.len(pixels)==area.X*area.Y*4,"WritePixelsBuffer: buffer length must be w*h*4")
			Soft.write(self,pos.X,pos.Y,area.X,area.Y,pixels)
			self.writes+=1
		end
		-- Multiply scales every channel, alpha included, and ignores the source alpha.
		function img:DrawImage(pos,src,combine)
			assert(combine==4,"DrawImage: only Multiply is mocked")
			self.draws=(self.draws or 0)+1
			for y=math.max(0,pos.Y),math.min(self.h,pos.Y+src.h)-1 do
				for x=math.max(0,pos.X),math.min(self.w,pos.X+src.w)-1 do
					local p,q=(y*self.w+x)*4,((y-pos.Y)*src.w+x-pos.X)*4
					for c=0,3 do
						buffer.writeu8(self.buf,p+c,math.ceil(buffer.readu8(self.buf,p+c)*buffer.readu8(src.buf,q+c)/255))
					end
				end
			end
		end
		img.Destroy=noop
		table.insert(edits,img)
		return img
	end
	local env={task=platform.task,game={GetService=function() return guiService end,Players={LocalPlayer={WaitForChild=noop}}},
		Instance={new=new},Color3={new=tuple},Vector2={new=tuple,zero=tuple(0,0)},UDim2={new=tuple,fromScale=tuple,fromOffset=tuple},
		Content={fromObject=function(obj) return obj end},
		Enum={ResamplerMode={Pixelated=1,Default=2},ScreenInsets={},ZIndexBehavior={},ImageCombineType={Multiply=4}},
		require=function(name)
			if name:find("Base64") then return B64 end
			if name:find("Platform") then return platform end
			if name:find("Lighting") then return Lighting end
			if name:find("SoftGfx") then return Soft end
			error(name)
		end}
	local loader=platform.loadPixels
	local gfx=luau.load(fs.readFile("src/roblox/Display.luau"),{environment=env,injectGlobals=true})()
	platform.loadPixels=loader or platform.loadPixels
	return gfx,labels,edits,frames
end
