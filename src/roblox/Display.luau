--!nonstrict
--!native
-- Retained Roblox UI quads. Logical coordinates stay fractional until Roblox
-- rasterizes them at the player's display resolution. Only dynamic image data,
-- meshes and offscreen targets use the software buffer path.
local Lighting = require("./Lighting")
local Soft = require("../engine/render/SoftGfx")
local Base64 = require("../engine/core/Base64")
local Platform = require("../engine/core/Platform")
local assetService = game:GetService("AssetService")
local V2, U2 = Vector2.new, UDim2.fromScale
local sqrt, atan2, deg, min, max = math.sqrt, math.atan2, math.deg, math.min, math.max
local Gfx = table.clone(Soft)
local textures = {}
local count, previous, current, free = 0,{},{},{}
Gfx._z = { cursor = 0, limit = 400000000, highW = 0, highH = 500000000, rebase = false, rebaseFrame = false, ar = 1, ag = 1, ab = 1 }
function Gfx._z.assign(slot)
	local Z = Gfx._z
	local zi = slot.index
	local cur, lim = Z.cursor, Z.limit
	if not Z.rebaseFrame and zi and zi > cur and zi < lim and zi - cur <= 8192 then
		Z.cursor = zi
		return
	end
	if lim == 400000000 then
		if cur >= Z.highW then
			cur += 1024
			Z.highW = cur
		else
			cur += 1
		end
	else
		if cur >= Z.highH then
			cur += 1024
			Z.highH = cur
		else
			cur += 1
		end
	end
	if cur >= lim then Z.rebase = true end
	Z.cursor = cur
	slot.label.ZIndex = cur
	slot.index = cur
end
-- Textures to bind before their first draw (Gfx.warmTextures): the list, the next one, the bound.
local warmStep, warmList, warmNext, warmActive = nil, {}, 1, {}
-- Hidden labels kept bound to their images (see Gfx.present).
local hidden = 0
local frame = 0
-- Things drawn this frame that do not show yet: unbaked light, unloaded textures, new images.
local unready, calm, loadUntil = 0, 0, 0
local isLoading = function()
	return frame <= loadUntil
end
Gfx.isLoading = isLoading
-- Empties a bake sheet that was given up while it could still be on screen (see shelfSpace).
local startSheets
-- Seconds of this frame spent on baking light, and on composing the reach of lights.
local spent, overlaySpent = 0, 0
-- Work done since the start: bakes of each kind, seconds, and the costliest frame.
local stats = {blocks=0, stateHits=0, sprites=0, overlays=0, masks=0, evicted=0, time=0, blockTime=0, spriteTime=0, peak=0, unready=0}
local canvas
local width,height = 1152,648 -- size of the game's viewport, set in Gfx.screen
local ambient, lights, nLights, ignore = nil,nil,0,false
local pixelated, smooth = Enum.ResamplerMode.Pixelated,Enum.ResamplerMode.Default
local center = V2(.5,.5)
-- Roblox grants a client only so much EditableImage memory, and refuses to create
-- another image beyond it. `held` is what each part of the display has, in bytes.
-- A new image also reaches the screen late, so images let go of are kept, by size, for
-- the next of that size: `spareEdits` holds up to SPARE bytes of them.
local held = {images=0, pages=0, sheets=0, masks=0, overlays=0, spare=0, refused=0}
-- Pixel uploads, counted for the creator's frame log (Main.client).
local uploads = {calls=0, px=0, img=0, blk=0, raw=0, spr=0}
function uploads.write(edit, pos, size, buf, tag)
	local p = size.X*size.Y
	uploads.calls += 1
	uploads.px += p
	if tag then uploads[tag] = (uploads[tag] or 0) + p end
	edit:WritePixelsBuffer(pos, size, buf)
end
local SPARE = 8*1024*1024
local spareEdits, spareOrder = {}, {}
local function dropSpare()
	local edit = table.remove(spareOrder,1)
	if not edit then return false end
	local size = edit.Size
	local list = spareEdits[size.X*4096+size.Y]
	table.remove(list,table.find(list,edit))
	held.spare -= size.X*size.Y*4
	edit:Destroy()
	return true
end
-- A new large image reaches the screen some frames after it is first shown:
-- until then a label bound to it counts as not ready (Gfx.unready).
local fresh = setmetatable({},{__mode="k"})
local LATE_TEXELS,LATE_FRAMES = 128*128,30
local refusedFrame = -1
local function newEdit(w,h,kind)
	local list = spareEdits[w*4096+h]
	local edit = list and table.remove(list)
	if edit then
		table.remove(spareOrder,table.find(spareOrder,edit))
		held.spare -= w*h*4
	else
		if refusedFrame == frame then
			held.refused += 1
			return nil
		end
		edit = assetService:CreateEditableImage({Size=V2(w,h)})
		-- Out of memory: give up spare images until there is room.
		while not edit and dropSpare() do
			edit = assetService:CreateEditableImage({Size=V2(w,h)})
		end
		if edit and w*h>=LATE_TEXELS then fresh[edit] = true end
		if not edit then refusedFrame = frame end
	end
	if edit then held[kind] += w*h*4 else held.refused += 1 end
	return edit
end
local function freeEdit(edit,kind)
	local size = edit.Size
	local bytes = size.X*size.Y*4
	held[kind] -= bytes
	if bytes>SPARE//4 then edit:Destroy() return end
	while held.spare+bytes>SPARE and dropSpare() do end
	local key = size.X*4096+size.Y
	local list = spareEdits[key]
	if not list then list = {} spareEdits[key] = list end
	list[#list+1] = edit
	spareOrder[#spareOrder+1] = edit
	held.spare += bytes
end
-- Show a new image once, invisibly, so that it is on the GPU before anything needs it.
local warmFolder, warming = nil, false
local function warm(edit,w,h)
	if not warming then return end
	if fresh[edit] then fresh[edit] = frame end
	uploads.write(edit,Vector2.zero,V2(w,h),buffer.create(w*h*4))
	if not canvas then return end
	if not warmFolder then
		warmFolder = Instance.new("Folder")
		warmFolder.Name = "Warm"
		warmFolder.Parent = canvas
	end
	local label = Instance.new("ImageLabel")
	label.Size = UDim2.fromOffset(1,1)
	label.BackgroundTransparency = 1
	label.ImageTransparency = .99 -- (a fully transparent label never loads its image)
	label.ImageContent = Content.fromObject(edit)
	label.Parent = warmFolder
end
-- The file the build ships for a picture: a PNG as it is, any other as `<path>.png`
function Gfx.shippedName(path)
	local rel = string.sub(path,7)
	return if string.lower(string.sub(rel,-4)) == ".png" then rel else rel..".png"
end
local function imageUri(path)
	if string.sub(path,1,15) == "assets://fonts/" then return Platform.contentUri("_fonts/"..string.sub(path,16)) end
	return Platform.contentUri(Gfx.shippedName(path))
end
function Gfx.texture(path)
	local tex = textures[path]
	if not tex then
		local info = Platform.loadAsset("images")[path]
		if string.sub(path,1,15)=="assets://fonts/" then
			-- The atlas only supplies subregions. Width and height bound UVs.
			info = {1024,1024}
		end
		if not info then return nil end
		tex = {path=path, w=info[1], h=info[2], ready=true, grid=info.light and Base64.decode(info.light)}
		if info[1]>1024 or info[2]>1024 then
			tex.pages = {}
			tex.pageWidth = info.page or 1024
		else
			tex.uri=imageUri(path)
		end
		textures[path] = tex
	end
	return tex
end
function Gfx.textureImage(tex)
	if not tex.img then
		local pix,w,h = Platform.loadPixels(tex.path)
		if not pix then error("Pixel data unavailable for "..tex.path) end
		tex.img = {w=w,h=h,buf=pix}
	end
	tex.imgUsed = frame
	return tex.img
end
function Gfx.readTexture(tex,x,y,w,h)
	return Soft.read(Gfx.textureImage(tex),x,y,w,h)
end
local function pageUri(t,x,y)
	return Platform.contentUri("_pages/"..Gfx.shippedName(t.path).."."..x.."."..y..".png")
end
function Gfx.texturePage(src,px,py)
	local tex = src and src.tex
	if not (tex and tex.pages) then return nil end
	local id = py*tex.w+px
	local page = tex.pages[id]
	if not page then
		local pw,ph = min(tex.pageWidth,tex.w-px),min(1024,tex.h-py)
		page = {w=pw,h=ph,tex={uri=pageUri(tex,px,py),base=tex,bx=px,by=py,w=pw,h=ph}}
		tex.pages[id] = page
	end
	return if page.tex.uri~="" then page else nil
end
local function loadPixelsUri(uri)
	-- (required here: this file has as many locals as Luau allows)
	local ok,asset = pcall(require("./Editables").patient, function()
		return assetService:CreateEditableImageAsync(Content.fromUri(uri))
	end)
	if not ok then
		if asset ~= "no memory" then error(asset,0) end
		return nil
	end
	local s = asset.Size
	local pixels = asset:ReadPixelsBuffer(Vector2.zero,s)
	asset:Destroy()
	return pixels,s.X,s.Y
end
local pixelWaiters, pixelRequests = {}, {}
function Gfx.requestPixels(tex)
	if tex.img then
		tex.imgUsed = frame
		return tex.img
	end
	if isLoading() or Platform.name~="Roblox" or not (task and task.spawn) then
		local ok, loaded = pcall(Gfx.textureImage, tex)
		return if ok then loaded else nil
	end
	if not pixelRequests[tex] then
		pixelRequests[tex] = true
		task.spawn(pcall, Gfx.textureImage, tex)
	end
	return tex.img -- (pixels that came with the place are there at once)
end
-- Calls `ready` once the pixels of a texture are there (requestPixels gives them then), never before
-- this has returned.
function Gfx.whenPixels(tex, ready)
	task.spawn(function()
		if pcall(Gfx.textureImage, tex) then task.defer(ready) end
	end)
end
local function loadPixelsDirect(path, t)
	if not t or not t.pages then
		local uri = imageUri(path)
		if uri=="" and t then return buffer.create(t.w*t.h*4),t.w,t.h end
		return loadPixelsUri(uri)
	end
	-- Software draw calls (for example a TileMap cache) also need the
	-- full-size sheet. Assemble the same pages used by the GPU, fetching
	-- non-empty pages in parallel when running under Roblox's task scheduler.
	local data=buffer.create(t.w*t.h*4)
	local jobs={}
	for y=0,t.h-1,1024 do
		for x=0,t.w-1,t.pageWidth do
			local uri=pageUri(t,x,y)
			if uri~="" then
				jobs[#jobs+1]={x=x,y=y,uri=uri}
			end
		end
	end
	if #jobs==0 then return data,t.w,t.h end
	if #jobs==1 or not (task and task.spawn) then
		for _,j in jobs do
			local part,w,h=loadPixelsUri(j.uri)
			if not part or w~=min(t.w-j.x,t.pageWidth) or h~=min(t.h-j.y,1024) then return nil end
			for line=0,h-1 do
				buffer.copy(data,((j.y+line)*t.w+j.x)*4,part,line*w*4,w*4)
			end
		end
		return data,t.w,t.h
	end
	local main=coroutine.running()
	local left=#jobs
	local failed,yielded=false,false
	for _,j in jobs do
		task.spawn(function()
			local ok,part,w,h=pcall(loadPixelsUri,j.uri)
			if not ok or not part or w~=min(t.w-j.x,t.pageWidth) or h~=min(t.h-j.y,1024) then
				failed=true
			else
				for line=0,h-1 do
					buffer.copy(data,((j.y+line)*t.w+j.x)*4,part,line*w*4,w*4)
				end
			end
			left-=1
			if left==0 and yielded and main then
				local co=main
				main=nil
				task.spawn(co)
			end
		end)
	end
	if left>0 then
		yielded=true
		coroutine.yield()
	end
	if failed then return nil end
	return data,t.w,t.h
end
function Platform.loadPixels(path)
	local t = textures[path] or Gfx.texture(path)
	if t and t.img then
		t.imgUsed = frame
		return t.img.buf,t.img.w,t.img.h
	end
	local waiters = pixelWaiters[path]
	if waiters and task and task.spawn then
		waiters[#waiters+1] = coroutine.running()
		return coroutine.yield()
	end
	waiters = {}
	pixelWaiters[path] = waiters
	local ok,pix,w,h = true,Platform.shippedPixels(path)
	if not pix then ok,pix,w,h = pcall(loadPixelsDirect,path,t) end
	pixelWaiters[path] = nil
	local err = if not ok then pix else nil
	if not ok then
		pix,w,h = nil,nil,nil
	elseif pix and t and not t.img then
		t.img = {w=w,h=h,buf=pix}
		t.imgUsed = frame
		local bytes = w*h*4
		t.imgBytes = bytes
		Gfx._pixBytes = (Gfx._pixBytes or 0) + bytes
		if Gfx._pixBytes > 24*1024*1024 then
			local list = {}
			for p, tx in textures do
				if tx ~= t and tx.img and (tx.imgUsed or 0) < frame - 180
					and not (Gfx.keepPixels and Gfx.keepPixels(p)) then
					list[#list+1] = tx
				end
			end
			table.sort(list, function(a, b) return (a.imgUsed or 0) < (b.imgUsed or 0) end)
			for _, old in list do
				if Gfx._pixBytes <= 16*1024*1024 then break end
				old.img = nil
				Gfx._pixBytes -= (old.imgBytes or 0)
				old.imgBytes = 0
				pixelRequests[old] = nil
			end
		end
	end
	if task and task.spawn then
		for _,co in waiters do task.spawn(co,pix,w,h) end
	end
	if err then error(err) end
	return pix,w,h
end
-- Prefetch pixel buffers concurrently so tilemaps and layered viewports do
-- not stall sequentially on Roblox's CreateEditableImageAsync round-trips.
function Gfx.prefetchPixels(paths, wait, concurrency)
	if not (task and task.spawn) or not paths then return end
	local todo,seen = {},{}
	for _,path in paths do
		if type(path)=="string" and not seen[path] then
			local t = textures[path] or Gfx.texture(path)
			if t and not t.img then
				seen[path]=true
				todo[#todo+1]=path
			end
		end
	end
	if #todo==0 then return end
	local limit = min(#todo, concurrency or 12)
	local nextIdx,left = 0,#todo
	local main = if wait then coroutine.running() else nil
	local yielded = false
	local function worker()
		while true do
			nextIdx+=1
			local path = todo[nextIdx]
			if not path then break end
			pcall(Platform.loadPixels,path)
			left-=1
		end
		if left==0 and yielded and main then
			local co=main
			main=nil
			task.spawn(co)
		end
	end
	for _=1,limit do task.spawn(worker) end
	if main and left>0 then
		yielded=true
		coroutine.yield()
	end
end
Platform.prefetchPixels = Gfx.prefetchPixels
local function updateImage(img)
	local edit = img.edit
	if not edit then
		edit = newEdit(img.w,img.h,"images")
		-- Out of memory: show nothing this frame rather than stop the game.
		if not edit then return nil end
		img.edit = edit
		img.content = Content.fromObject(edit)
		img.dirty = true
	end
	if img.dirty then
		uploads.write(edit,Vector2.zero,edit.Size,img.buf,"img")
		img.dirty = false
	end
	return img.content
end
-- An image of this back end as Content with its latest pixels, for someone else's label; nil when
-- there is no memory for it. It stays the same until the image is released.
Gfx.content = updateImage

local releaseLight
-- An image released while on screen stays whole for a few frames, so that its successor
-- (Gfx.succeed) can show it in its place until the successor's own label has loaded.
local retiring = {}
local function retire(img)
	retiring[img] = nil
	img.retired,img.standin,img.pose = nil,nil,nil
	if img.edit then freeEdit(img.edit,"images") img.edit,img.content = nil,nil end
	releaseLight(img)
end
function Gfx.release(img)
	if img.edit and canvas and (img.shown or -9)>=frame-1 then
		img.retired = frame
		retiring[img] = true
		return
	end
	retire(img)
end
-- new replaces old (a mesh image that grew): until new shows, draw old as it was last drawn.
function Gfx.succeed(new,old)
	if retiring[old] then new.pred = old end
end
-- Pixels at the top of the screen the picture keeps clear of: Roblox's top bar.
-- The picture keeps as much clear at the bottom, so that its middle is the
-- screen's, where the 3D camera's is (World.luau matches its angle to the
-- picture). The 3D world shows only in the picture, as in the game.
-- (Fields, not locals: this file is near Luau's limit of 200 locals.)
Gfx._topInset = 0
-- Name of the ScreenGui the game is drawn in.
Gfx.guiName = "Game"
-- keepPixels(path) -> boolean: textures whose pixel buffers are read all the time and must
-- not be given up when memory for pixel buffers runs short. Set by the game.
Gfx.keepPixels = nil
function Gfx.setTopInset(px)
	px = math.max(0, math.round(px))
	if px == Gfx._topInset then return end
	Gfx._topInset = px
	if Gfx._resizeScreen then Gfx._resizeScreen() end
end
-- What the strips leave of a screen: the size of a game that fills its window.
function Gfx.room(w,h)
	return w,h-2*min(Gfx._topInset,h*.2)
end
function Gfx.screen(w,h)
	width,height = w,h
	local gui = Instance.new("ScreenGui")
	gui.Name = Gfx.guiName
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ScreenInsets = Enum.ScreenInsets.None
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Global
	gui.DisplayOrder = 10
	local bg = Instance.new("Frame")
	bg.Name = "Letterbox"
	bg.Size = U2(1,1)
	bg.BorderSizePixel = 0
	bg.BackgroundColor3 = Color3.new(0,0,0)
	bg.Parent = gui
	canvas = Instance.new("Frame")
	canvas.Name = "Game"
	canvas.BorderSizePixel = 0
	canvas.ClipsDescendants = true
	canvas.Parent = bg
	-- Cache canvas bounds so per-frame readers (touch controls, overlays, pointer)
	-- do not force a synchronous Roblox GUI layout pass after sprite updates.
	local function updateBounds()
		local size, pos = canvas.AbsoluteSize, canvas.AbsolutePosition
		if size and pos then Gfx._bx, Gfx._by, Gfx._bw, Gfx._bh = pos.X, pos.Y, size.X, size.Y end
	end
	-- Black bars over the screen outside the picture (the Letterbox frame is
	-- see-through while the 3D world is shown).
	local bars = {}
	for i = 1, 4 do
		local bar = Instance.new("Frame")
		bar.Name = "Bar"
		bar.BorderSizePixel = 0
		bar.BackgroundColor3 = Color3.new(0,0,0)
		bar.Parent = bg
		bars[i] = bar
	end
	-- Draw behind CoreGui. The display's aspect ratio and the strips kept
	-- clear (Gfx.setTopInset) limit the game area.
	local function resize()
		local size = bg.AbsoluteSize
		local roomX,roomY = Gfx.room(size.X,size.Y)
		local scale = max(0,min(roomX/width,roomY/height))
		local w,h = math.round(width*scale),math.round(height*scale)
		local x,y = math.floor((size.X-w)/2),math.floor((size.Y-h)/2)
		canvas.Size = UDim2.fromOffset(w,h)
		canvas.Position = UDim2.fromOffset(x,y)
		bars[1].Position,bars[1].Size = UDim2.fromOffset(0,0),UDim2.new(1,0,0,y)
		bars[2].Position,bars[2].Size = UDim2.fromOffset(0,y+h),UDim2.new(1,0,1,-(y+h))
		bars[3].Position,bars[3].Size = UDim2.fromOffset(0,y),UDim2.fromOffset(x,h)
		bars[4].Position,bars[4].Size = UDim2.fromOffset(x+w,y),UDim2.new(1,-(x+w),0,h)
		updateBounds()
	end
	Gfx._resizeScreen = resize
	bg:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)
	canvas:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateBounds)
	canvas:GetPropertyChangedSignal("AbsolutePosition"):Connect(updateBounds)
	gui.Parent = game.Players.LocalPlayer:WaitForChild("PlayerGui")
	Gfx._letterbox = bg
	resize()
	return {screen=true,w=w,h=h}
end
-- Whether something is behind the interface: the 3D world.
function Gfx.setSeeThrough(on)
	local clear = if on then 1 else 0
	if Gfx._letterbox and Gfx._letterbox.BackgroundTransparency ~= clear then
		Gfx._letterbox.BackgroundTransparency,canvas.BackgroundTransparency = clear,clear
	end
end
-- Shows an interface object of someone else's (a ViewportFrame) as the next thing drawn, over a
-- rectangle of the game's viewport. `slot` = {label = the object}, kept by the caller, who hides it.
function Gfx.place(slot,x,y,w,h)
	local label = slot.label
	if label.Parent ~= canvas then label.Parent = canvas end
	Gfx._z.assign(slot)
	if slot.x~=x or slot.y~=y or slot.w~=w or slot.h~=h then
		label.Position,label.Size = U2(x/width,y/height),U2(w/width,h/height)
		slot.x,slot.y,slot.w,slot.h = x,y,w,h
	end
end
function Gfx.pointer(point)
	return (point.X-(Gfx._bx or 0))*width/max(1,Gfx._bw or 0),(point.Y-(Gfx._by or 0))*height/max(1,Gfx._bh or 0)
end
-- Where the game picture sits, in the space input positions arrive in.
function Gfx.bounds()
	if not canvas then return 0,0,0,0 end
	return Gfx._bx or 0,Gfx._by or 0,Gfx._bw or 0,Gfx._bh or 0
end
function Gfx.clear(img,r,g,b,a)
	if img.screen then
		count = 0
		local Z = Gfx._z
		Z.cursor = 0
		Z.limit = 400000000
		Z.rebaseFrame = Z.rebase
		if Z.rebase then
			Z.rebase = false
			Z.highW = 0
			Z.highH = 500000000
		end
		frame += 1
		for img in retiring do
			if max(img.standin or 0,img.retired)<frame-2 then retire(img) end
		end
		calm = if unready==0 then calm+1 else 0
		if calm>=4 then loadUntil = 0 end
		stats.unready,unready = unready,0
		stats.time += spent+overlaySpent
		stats.peak = max(stats.peak,spent+overlaySpent)
		spent,overlaySpent = 0,0
		startSheets()
		canvas.BackgroundColor3 = Color3.new(r,g,b)
	else
		img.dirty = true
		img.rev = (img.rev or 0)+1
		img.tileBounds = nil
		Soft.clear(img,r,g,b,a)
	end
end
-- Translate the world as a group, preserving fractional camera coordinates.
local world
local cameraX,cameraY=0,0
local function moveWorld(x,y)
	if not world then
		world=Instance.new("Frame")
		world.Name="World"
		world.BackgroundTransparency=1
		world.Size=U2(1,1)
		world.Parent=canvas
	end
	if x~=cameraX or y~=cameraY then
		world.Position=U2(x/width,y/height)
		cameraX,cameraY=x,y
	end
end
Gfx.scrollCamera = moveWorld
local group,ox,oy
local gain, bias = 1, 0
-- The world canvas is lit in its own coordinates, (screen - origin)/zoom, so nothing
-- baked there depends on where the camera is. Light that does not change is baked once
-- into the texels it reaches; a light that moves or fades is drawn over those bakes.
local zoomX, zoomY = 1, 1
local worldLit = false
local WHITE, ZERO = {r=1,g=1,b=1}, {r=0,g=0,b=0}
local abs, floor, ceil, clamp, huge = math.abs, math.floor, math.ceil, math.clamp, math.huge
local EPS = 1/160
-- Screen pixels around the view within which the renderer still reports lights. Wider
-- than bakeMargin: a block baked ahead must see every light that reaches it, or it is
-- lit without one and changes when that light comes into range.
Gfx.lightMargin = 256
-- Seconds per frame: `urgent` for terrain on screen that has no bake yet, `bake` for every
-- other bake, `overlay` for composing the reach of lights that change.
-- Once a level has settled after loading, tighten budgets so gameplay stays at 60 fps.
-- `blocks` is for the terrain blocks around the view that need a bake or a relight,
-- done nearest the middle of the screen first (see Gfx.lightStates.queue.bake).
local budget = {urgent=.010, bake=.003, overlay=.002, blocks=.010}
local playBudget = {urgent=.00035, bake=.00012, overlay=.00025, blocks=.0007}
-- Screen pixels past the edges of the view within which terrain is baked ahead (less
-- than lightMargin).
Gfx.bakeMargin = 192
local function curBudget()
	return if isLoading() or not Gfx.fastDynamicLights or Platform.name~="Roblox" then budget else playBudget
end
Gfx.budget = budget
Gfx.fastDynamicLights = false
Gfx.lightStats = stats
Gfx.held = held
Gfx.uploads = uploads

local function useFastLights()
	if not Gfx.fastDynamicLights then return false end
	local a = ambient or WHITE
	return max(a.r, a.g, a.b) >= 0.12 or nLights >= 24
end

-- Every light of the world canvas, by node. `cur` is the light as last reported, `base`
-- the state that bakes contain (nil: in none). A light is baked in again once it has
-- rested for SETTLE frames; one that hangs from a moving body never is. With fast lights,
-- a light that keeps changing colour in place (a pulse, a flicker) is baked once when its
-- shape has held for SETTLE frames, and only the change from that bake is drawn as a glow.
local SETTLE = 45
local epoch = 0
local reg = {}
local baseList, nBase, baseDirty = {}, 0, false
-- Changes of `base`, oldest first. A bake made at epoch e lacks those with before > e.
local events, nEvents, eventFloor = {}, 0, 0
-- What separates each light from its base this frame.
local deltas, nDeltas = {}, 0
-- Lights that are in no bake yet and have not changed since they were first reported.
local freshLights, nFresh = {}, 0
-- The ambient colour that bakes assume. The current one is applied as a tint.
local aref = {r=1,g=1,b=1}
local seenAmbient, ambientRest = {r=1,g=1,b=1}, SETTLE
local shapes = 0
-- Stationary sources can animate their energy and radius. The client shades
-- their sum into the existing terrain pages, including during a level fade.
-- Only lights travelling with a body use separate masks or glows.
local terrainLights, revision = {}, 0
local levelTint = {}

local function signed(s)
	if s.mode==1 then return -s.r,-s.g,-s.bl end
	return s.r,s.g,s.bl
end
-- A light that only pulses keeps its reach.
local function nearGeom(p,q)
	if p.grid~=q.grid then return false end
	local pw,ph = p.x1-p.x0,p.y1-p.y0
	return abs(p.x0+p.x1-q.x0-q.x1)<4 and abs(p.y0+p.y1-q.y0-q.y1)<4
		and abs(pw-q.x1+q.x0)<=.15*pw and abs(ph-q.y1+q.y0)<=.15*ph
end
-- The lights to draw over a bake that holds `from` for it to show `to`: each a reach `g`
-- and a signed colour.
local function difference(out,from,to)
	local n = 0
	if from and to and nearGeom(from,to) then
		local fr,fg,fb = signed(from)
		local tr,tg,tb = signed(to)
		if abs(tr-fr)<EPS and abs(tg-fg)<EPS and abs(tb-fb)<EPS then return 0 end
		local it = out[1] or {}
		out[1] = it
		it.g,it.dr,it.dg,it.db,it.dead = from,tr-fr,tg-fg,tb-fb,false
		return 1
	end
	if from then
		n += 1
		local it = out[n] or {}
		out[n] = it
		local r,g,b = signed(from)
		it.g,it.dr,it.dg,it.db,it.dead = from,-r,-g,-b,false
	end
	if to then
		n += 1
		local it = out[n] or {}
		out[n] = it
		local r,g,b = signed(to)
		it.g,it.dr,it.dg,it.db,it.dead = to,r,g,b,false
	end
	return n
end
-- Bake `rec` in as it is now (`on`), or take it out of the bakes.
local function rebase(rec,on)
	epoch += 1
	local from,to = rec.base,nil
	if on then
		-- The reported state becomes the base. Changes go to a copy from now on.
		to = rec.cur
		rec.cur = table.clone(to)
	end
	local ev = {before=epoch}
	ev.n = difference(ev,from,to)
	local x0,y0,x1,y1 = huge,huge,-huge,-huge
	if from then x0,y0,x1,y1 = from.x0,from.y0,from.x1,from.y1 end
	if to then x0,y0,x1,y1 = min(x0,to.x0),min(y0,to.y0),max(x1,to.x1),max(y1,to.y1) end
	ev.x0,ev.y0,ev.x1,ev.y1 = x0,y0,x1,y1
	rec.base,rec.rest = to,0
	baseDirty = true
	for _,it in rec.items do it.dead = true end
	if ev.n>0 then
		nEvents += 1
		events[nEvents] = ev
		if nEvents>96 then
			eventFloor = events[32].before
			table.move(events,33,nEvents,1)
			for i=nEvents-31,nEvents do events[i] = nil end
			nEvents -= 32
		end
	end
end
local function bases()
	if baseDirty then
		nBase = 0
		for _,rec in reg do
			if rec.base then nBase += 1 baseList[nBase] = rec.base end
		end
		for i=nBase+1,#baseList do baseList[i] = nil end
		baseDirty = false
	end
	return baseList,nBase
end
-- A light that has stayed as it first appeared belongs in the bakes made around it. One
-- that has changed waits until it rests (see track).
local function adoptFresh(x0,y0,x1,y1)
	for i=1,nFresh do
		local rec = freshLights[i]
		local cur = rec.cur
		if not rec.base and cur.on and cur.x0<x1 and cur.x1>x0 and cur.y0<y1 and cur.y1>y0 then rebase(rec,true) end
	end
end
local function track(list,n,x,y)
	local fast = useFastLights() and not isLoading()
	local nTerrain = #terrainLights
	table.clear(terrainLights)
	local level = ambient or WHITE
	local nr,ng,nb = math.round(level.r*255)/255,math.round(level.g*255)/255,math.round(level.b*255)/255
	local ambChanged = levelTint.r~=nr or levelTint.g~=ng or levelTint.b~=nb
	levelTint.r,levelTint.g,levelTint.b = nr,ng,nb
	for i=1,n do
		local l = list[i]
		if not l.grid then continue end
		local key = l.node or l
		local a,b,c,d = l.a/zoomX,l.b/zoomY,l.c/zoomX,l.d/zoomY
		local tx,ty = (l.tx-x)/zoomX,(l.ty-y)/zoomY
		local rec = reg[key]
		local new = not rec
		if new then
			-- Whether a light is mobile depends on what it hangs from, never on when it was first
			-- seen: a lamp first reported after the level loaded is as still as the rest.
			-- A light of an effect that a script spawned (an explosion, a transformation's flash)
			-- is drawn as a glow like a projectile's, never shaded into the terrain a few blocks a
			-- frame: that shows squares while it lasts and leaves them behind when it is gone.
			-- One that then stays exactly as it is for SETTLE frames is baked like a lamp.
			rec = {cur={on=false,r=-1,g=-1,bl=-1},rest=0,still=0,mobile=l.mobile or false,fresh=true,items={},
				effect=Gfx.fastDynamicLights and l.effect or false}
			reg[key] = rec
		end
		rec.seen = frame
		local cur = rec.cur
		cur.src = l.src
		-- A steady light hangs from a physics body but stays put.
		cur.mobile = (rec.mobile or rec.effect) and not l.steady
		cur.projectile = Gfx.fastDynamicLights and (l.projectile or rec.effect)
		local changed = not cur.on
		local geomChg = changed or cur.grid~=l.grid or cur.w~=l.w or cur.h~=l.h or cur.sx~=l.sx or cur.sy~=l.sy
			or abs(cur.tx-tx)>.25 or abs(cur.ty-ty)>.25
			or abs(cur.a-a)*l.w>.25 or abs(cur.b-b)*l.w>.25 or abs(cur.c-c)*l.h>.25 or abs(cur.d-d)*l.h>.25
		local colChg = cur.mode~=l.mode or abs(cur.r-l.r)>EPS or abs(cur.g-l.g)>EPS or abs(cur.bl-l.bl)>EPS
		-- Throttle continuous flicker on stationary lights (torches, lava) to ~15 Hz
		-- while keeping on/off, moving lights, steady-light and ambient fades, and large jumps immediate.
		if (geomChg or colChg) and cur.on and not cur.mobile and not l.steady and not ambChanged
			and cur.grid==l.grid and cur.mode==l.mode and cur.w==l.w and cur.h==l.h and cur.sx==l.sx and cur.sy==l.sy
			and frame-(cur.revFrame or 0)<6
			and abs(cur.r-l.r)<.25 and abs(cur.g-l.g)<.25 and abs(cur.bl-l.bl)<.25
			and abs((cur.tx+(cur.a*cur.w+cur.c*cur.h)*.5)-(tx+(a*l.w+c*l.h)*.5))<.5
			and abs((cur.ty+(cur.b*cur.w+cur.d*cur.h)*.5)-(ty+(b*l.w+d*l.h)*.5))<.5
			and abs(cur.a-a)*l.w<64 and abs(cur.b-b)*l.w<64 and abs(cur.c-c)*l.h<64 and abs(cur.d-d)*l.h<64 then
			geomChg,colChg = false,false
		end
		if geomChg then
			if changed or cur.grid~=l.grid or cur.w~=l.w or cur.h~=l.h or cur.sx~=l.sx or cur.sy~=l.sy
				or abs(cur.a-a)*l.w>.5 or abs(cur.b-b)*l.w>.5 or abs(cur.c-c)*l.h>.5 or abs(cur.d-d)*l.h>.5 then
				cur.mask = nil
			end
			cur.grid,cur.gw,cur.gh,cur.gu,cur.gv = l.grid,l.gw,l.gh,l.gu,l.gv
			cur.w,cur.h,cur.sx,cur.sy = l.w,l.h,l.sx,l.sy
			cur.a,cur.b,cur.c,cur.d,cur.tx,cur.ty = a,b,c,d,tx,ty
			Lighting.finish(cur)
			shapes += 1
			cur.shape = shapes
			changed = true
			rec.still = 0
		else
			rec.still += 1
		end
		if colChg then
			cur.r,cur.g,cur.bl,cur.mode = l.r,l.g,l.bl,l.mode
			changed = true
		end
		cur.on = true
		if changed then
			revision += 1
			cur.revision = revision
			cur.revFrame = frame
			rec.rest = 0
			if not new then rec.fresh = false end
		else
			rec.rest += 1
			if rec.effect and rec.rest>=SETTLE then
				rec.effect = false
				cur.mobile = rec.mobile and not l.steady
				cur.projectile = Gfx.fastDynamicLights and l.projectile
			end
		end
		if Gfx.fastDynamicLights and not cur.mobile then
			-- Terrain is shaded with a copy that catches up with the light only once the
			-- blocks on screen show the last one (Gfx.lightStates.queue.busy). A light that
			-- changes every frame (a phase's lights turning red) would otherwise never
			-- be shaded the same way in every block: they would show it in squares.
			local snap = rec.snap
			if not snap or (snap.revision~=cur.revision and (isLoading() or not Gfx.lightStates.queue.busy)) then
				snap = table.clone(cur)
				rec.snap = snap
				Gfx.lightStates.gen += 1
			end
			terrainLights[#terrainLights+1] = snap
		end
	end
	if #terrainLights~=nTerrain then Gfx.lightStates.gen += 1 end
	-- The renderer reports the lights that reach this rectangle. One of them that is
	-- missing has been switched off; any other is out of sight and assumed unchanged.
	local m = Gfx.lightMargin-2
	local vx0,vy0,vx1,vy1 = (-m-x)/zoomX,(-m-y)/zoomY,(width+m-x)/zoomX,(height+m-y)/zoomY
	nDeltas,nFresh = 0,0
	for key,rec in reg do
		local cur = rec.cur
		if rec.seen~=frame then
			if cur.on then
				local gone = rawget(key,"_tree")==nil
				if gone or (cur.x0<vx1 and cur.x1>vx0 and cur.y0<vy1 and cur.y1>vy0) then
					cur.on = false
					revision += 1
					rec.rest,rec.fresh = if gone then SETTLE else 0,false
				end
			else
				rec.rest += 1
			end
		end
		local on,base = cur.on,rec.base
		if not on and not base then
			reg[key] = nil
			continue
		end
		if on and base and base.shape==cur.shape and base.mode==cur.mode
			and abs(base.r-cur.r)<=EPS and abs(base.g-cur.g)<=EPS and abs(base.bl-cur.bl)<=EPS then
			continue
		end
		local fixed = not rec.mobile and not rec.effect
		if (not on and rawget(key,"_tree")==nil) or (rec.rest>=SETTLE and fixed)
			or (fast and on and not base and fixed and rec.still>=SETTLE) then
			rebase(rec,on)
			if not on then reg[key] = nil end
			continue
		end
		local count = difference(rec.items,base,if on then cur else nil)
		for j=1,count do
			nDeltas += 1
			deltas[nDeltas] = rec.items[j]
		end
		if on and not base and fixed and rec.fresh then
			nFresh += 1
			freshLights[nFresh] = rec
		end
	end
	for i=nDeltas+1,#deltas do deltas[i] = nil end
	for i=nFresh+1,#freshLights do freshLights[i] = nil end
end
-- Bake with the colour that the level is heading for, so that a fade needs no new bake.
local function reference(a,hint)
	local step = max(abs(a.r-seenAmbient.r),abs(a.g-seenAmbient.g),abs(a.b-seenAmbient.b))
	if step>EPS then
		seenAmbient.r,seenAmbient.g,seenAmbient.b = a.r,a.g,a.b
		-- A fade moves in small steps. A jump is another scene: take its colour at once.
		ambientRest = if step>.08 then SETTLE else 0
	else
		ambientRest += 1
	end
	local t = hint or a
	local r,g,b = max(a.r,t.r),max(a.g,t.g),max(a.b,t.b)
	-- A tint can only darken: follow a brighter colour at once, a darker one when it rests.
	if r>aref.r+EPS or g>aref.g+EPS or b>aref.b+EPS
		or ((hint or ambientRest>=SETTLE) and (abs(r-aref.r)>EPS or abs(g-aref.g)>EPS or abs(b-aref.b)>EPS)) then
		aref = {r=r,g=g,b=b}
	end
end
local emit, drawGlow
function Gfx.lights(cm,list,n,isWorld,x,y,environment,zx,zy,hint)
	if worldLit and not isWorld and nDeltas>0 then
		local fast = useFastLights()
		for i=1,nDeltas do
			local it = deltas[i]
			if not it.dead and it.g.mobile and (fast or it.g.projectile) then drawGlow(it) end
		end
	end
	ambient,lights,nLights,ignore=cm,list,n,false
	local Z = Gfx._z
	if cm then Z.ar,Z.ag,Z.ab=cm.r,cm.g,cm.b else Z.ar,Z.ag,Z.ab=1,1,1 end
	gain,bias=1,0
	if isWorld and environment and environment.adjustment_enabled then
		-- Apply brightness first, then contrast around middle grey.
		local contrast=environment.adjustment_contrast or 1
		gain=(environment.adjustment_brightness or 1)*contrast
		bias=(1-contrast)*.5
	end
	Lighting.prepare(list,n,Gfx.requestPixels)
	zoomX,zoomY,worldLit = 1,1,false
	if isWorld then
		moveWorld(x,y)
		group,ox,oy=world,x,y
		-- A rotated or mirrored view (zx false) is lit like any other canvas.
		if zx~=false then
			zoomX,zoomY,worldLit = zx or 1,zy or 1,true
			track(list,n,x,y)
			reference(cm or WHITE,hint)
		end
	else
		group,ox,oy=canvas,0,0
		if count<10000 then count=10000 end
		if Z.cursor<500000000 then
			Z.cursor=500000000
			Z.limit=1900000000
		end
	end
end
function Gfx.unlit(value) ignore=value end

-- Sources whose texels are final: no light is applied to them again.
-- Assigned after labelFor so terrain block emits bypass Gfx.quad's sprite/lighting path.
local raw = false
local emit

-- Godot light textures can be opaque grayscale. Use the same intensity
-- samples as terrain shading for alpha, so black never darkens the scene.
-- Each texture gets one reusable white mask, independent of position, angle
-- and scale. Only the label transform and tint change during flight.
drawGlow = function(it)
	local g = it.g
	local peak = max(it.dr,it.dg,it.db)
	if peak <= .01/.18 or not g.grid or not g.src then return end
	if ox+g.x1*zoomX<=0 or oy+g.y1*zoomY<=0 or ox+g.x0*zoomX>=width or oy+g.y0*zoomY>=height then return end
	local src = g.src.glow
	if not src or src.grid~=g.grid then
		local w,h = min(128,g.gw),min(128,g.gh)
		local img = Soft.create(w,h)
		buffer.fill(img.buf,0,255)
		for y=0,h-1 do
			local row = math.floor((y+.5)*g.gh/h)*g.gw
			for x=0,w-1 do
				local sample = row+math.floor((x+.5)*g.gw/w)
				buffer.writeu8(img.buf,(y*w+x)*4+3,buffer.readu8(g.grid,sample))
			end
		end
		if src then Gfx.release(src.img) end
		src = {img=img,grid=g.grid}
		g.src.glow = src
	end
	raw = true
	local u,v = g.gu*src.img.w/g.gw,g.gv*src.img.h/g.gh
	Gfx.quad(src,g.sx*u,g.sy*v,g.w*u,g.h*v,
		ox+g.tx*zoomX,oy+g.ty*zoomY,g.a*g.w*zoomX,g.b*g.w*zoomY,g.c*g.h*zoomX,g.d*g.h*zoomY,
		max(0,it.dr/peak),max(0,it.dg/peak),max(0,it.db/peak),min(.28,peak*.18),true)
	raw = false
end

-- Terrain is baked in 64-texel blocks, each in a slot of a page that labels show. A
-- block keeps its slot for as long as its image is drawn now and then.
local BLOCK = Lighting.blockSize
local PAGE, MAX_PAGES = 512, 14
local PER = PAGE/BLOCK
local blockSize = V2(BLOCK,BLOCK)
local pages, slots, freeSlots, hand = {}, {}, {}, 0
-- Roblox can present writes to different EditableImages on different
-- frames. Keep the blocks of a changing pool of light on one warmed page.
local changing = {}
local samples, pixels, scratch = table.create(Lighting.samples,0), buffer.create(BLOCK*BLOCK*4), buffer.create(BLOCK*BLOCK*4)
local function addPage(live)
	local edit = newEdit(PAGE,PAGE,"pages")
	if not edit then return false end
	warm(edit,PAGE,PAGE)
	local page = {img={edit=edit,content=Content.fromObject(edit)},live=live}
	pages[#pages+1] = page
	for i=PER*PER-1,0,-1 do
		local slot = {page=page,x=i%PER*BLOCK,y=i//PER*BLOCK,used=0}
		slot.pos = V2(slot.x,slot.y)
		if live then
			changing[#changing+1] = slot
		else
			slots[#slots+1] = slot
			freeSlots[#freeSlots+1] = slot
		end
	end
	return true
end
local function moveToLivePage(slot)
	if slot.page.live then return slot end
	local best
	for _,other in changing do
		if not other.owner then best = other break end
		if other.used<frame-1 and (not best or other.used<best.used) then best = other end
	end
	if not best then return slot end
	if best.owner then
		local old = best.owner
		old.slots[best.index] = nil
		old.done -= 1
		stats.evicted += 1
	end
	best.versions,slot.versions = slot.versions,nil
	best.ar,best.ag,best.ab = slot.ar,slot.ag,slot.ab
	slot.owner,slot.raw = nil,nil
	freeSlots[#freeSlots+1] = slot
	return best
end
local function takeSlot()
	local slot = table.remove(freeSlots)
	if slot then return slot end
	if #pages<MAX_PAGES and addPage() then return table.remove(freeSlots) end
	-- Take the bake of terrain that has been out of sight for a while, else of any that
	-- was not drawn this frame or the last.
	local n = #slots
	for pass=1,2 do
		local limit = if pass==1 then frame-300 else frame-1
		for _=1,n do
			hand = hand%n+1
			slot = slots[hand]
			if slot.used<limit then
				local set = slot.owner
				if set then
					set.slots[slot.index] = nil
					if not slot.raw then set.done -= 1 end
					slot.owner,slot.framePix = nil,nil
					stats.evicted += 1
				end
				return slot
			end
		end
	end
	return nil
end
local sticky = {prev={}, cur={}, np=0, nc=0}
local function releaseSet(set)
	for _,slot in set.slots do
		if slot._lbl and sticky.unstick then sticky.unstick(slot) end
		slot.owner,slot.raw,slot.framePix = nil,nil,nil
		if not slot.page.live then freeSlots[#freeSlots+1] = slot end
	end
	table.clear(set.slots)
	set.done = 0
end
local function discard(img)
	if img.lit then releaseSet(img.lit) img.lit = nil end
	if img.stage then releaseSet(img.stage) img.stage = nil end
end
function releaseLight(img)
	discard(img)
	if img.plain then releaseSet(img.plain) img.plain = nil end
end

-- Skip entirely transparent parts of sparse terrain layers. A regenerated quadrant has
-- new texels: forget everything baked from the old ones.
local function scanBlocks(img)
	local blocks = {}
	-- The atlas copy already knows the outermost occupied cells. Avoid scanning
	-- thousands of transparent pixels around sparse or animated tile layers.
	local bounds = img.tileBounds
	local x0,y0,x1,y1 = 0,0,img.w,img.h
	if bounds then
		x0,y0 = bounds[1]//BLOCK*BLOCK,bounds[2]//BLOCK*BLOCK
		x1,y1 = bounds[3],bounds[4]
	end
	for y=y0,y1-1,BLOCK do
		for x=x0,x1-1,BLOCK do
			local offset = (y*img.w+x)*4
			if Lighting.visible(img.buf,img.w,offset,BLOCK,BLOCK) then
				blocks[#blocks+1] = {x=x,y=y,offset=offset}
			end
		end
	end
	return blocks
end

local function tileBlocks(img)
	local previous = img.previousBlocks
	img.previousBlocks = nil
	if img.ovs then
		for _,ov in img.ovs do ov.shape = nil end
	end
	-- Animated quadrants cycle through at most twelve frames. Remember
	-- only occupied coordinates, never texels or lighting state.
	local key = img.tileFrame
	local layouts = img.frameBlocks
	local blocks = key and layouts and layouts[key]
	if not blocks then
		blocks = scanBlocks(img)
		if key then
			if not layouts then layouts = {} img.frameBlocks = layouts end
			layouts[key] = blocks
		end
	end
	local reuse = previous and #previous==#blocks
	if reuse then
		for i,block in blocks do
			if block.offset~=previous[i].offset then reuse=false break end
		end
	end
	if not reuse then
		discard(img)
		if img.plain then releaseSet(img.plain) img.plain = nil end
	end
	img.blocks = blocks
	return blocks
end

function Gfx.prepareImage(img)
	if img.w%BLOCK==0 and img.h%BLOCK==0 then tileBlocks(img) else updateImage(img) end
end

-- The bake of one image: `e` is the epoch of the lights in it, `list` those lights.
-- An unlit set (`lit` false) holds the texels as they are.
local function setModulate(set,r,g,b)
	-- Bake the hue of the modulate and tint with its strength, so that a layer can fade.
	local s = max(r,g,b)
	if s>0 and s<1 then r,g,b = r/s,g/s,b/s elseif s<=0 then r,g,b = 1,1,1 end
	set.r,set.g,set.b = r,g,b
	set.amb,set.gain,set.bias = aref,gain,bias
end
local function newSet(img,lit,wx,wy,sx,sy,r,g,b)
	local set = {slots={},done=0,lit=lit,gain=gain,bias=bias,wx=wx,wy=wy,sx=sx,sy=sy,r=1,g=1,b=1,n=0,e=0}
	if not lit then return set end
	setModulate(set,r,g,b)
	local x0,y0,x1,y1 = wx,wy,wx+img.w*sx,wy+img.h*sy
	if x1<x0 then x0,x1 = x1,x0 end
	if y1<y0 then y0,y1 = y1,y0 end
	if nFresh>0 then adoptFresh(x0,y0,x1,y1) end
	if Gfx.fastDynamicLights then
		set.list = {}
		return set
	end
	local all,n = bases()
	local list,m = {},0
	for i=1,n do
		local l = all[i]
		if l.x0<x1 and l.x1>x0 and l.y0<y1 and l.y1>y0 then m += 1 list[m] = l end
	end
	set.list,set.n,set.e = list,m,epoch
	return set
end
-- The texels of block `i`, padded with nothing at the edge of a sprite: data, pitch, offset.
local function blockTexels(img,block)
	local data,pitch,offset = img.buf,img.pitch or img.w,block.offset
	if block.w and (block.w<BLOCK or block.h<BLOCK) then
		buffer.fill(scratch,0,0)
		for line=0,block.h-1 do
			buffer.copy(scratch,line*BLOCK*4,data,offset+line*pitch*4,block.w*4)
		end
		data,pitch,offset = scratch,BLOCK,0
	end
	return data,pitch,offset
end
-- A visible block with no bake yet shows its bare texels, tinted, from a slot of the
-- pages, which are already on the GPU: a new image of its own would show blank for a
-- few frames. Its bake replaces it in the same slot.
local function rawBlock(img,set,i)
	local t = os.clock()
	local slot = takeSlot()
	if not slot then return false end
	local data,pitch,offset = blockTexels(img,img.blocks[i])
	for line=0,BLOCK-1 do
		buffer.copy(pixels,line*BLOCK*4,data,offset+line*pitch*4,BLOCK*4)
	end
	uploads.write(slot.page.img.edit,slot.pos,blockSize,pixels,"raw")
	slot.owner,slot.index,slot.used,slot.raw = set,i,frame,true
	set.slots[i] = slot
	local d = os.clock()-t spent += d stats.blockTime += d
	return true
end
-- Compare the actual sources reaching this block, independently of the
-- settle timer used for sprite bakes. A light can leave as well as enter.
-- Save revision numbers, since the light records themselves change in place.
local nearby = {}
local function blockLights(slot,set,x,y)
	local x1,y1 = x+BLOCK*set.sx,y+BLOCK*set.sy
	if x1<x then x,x1 = x1,x end
	if y1<y then y,y1 = y1,y end
	local versions = slot.versions
	local changed = slot.owner~=set or slot.raw or not versions
	local n = 0
	for i=1,set.n do
		local l = set.list[i]
		if l.x0<x1 and l.x1>x and l.y0<y1 and l.y1>y then
			n += 1
			nearby[n] = l
			if not changed and versions[n]~=l.revision then changed = true end
		end
	end
	if not changed and n~=#versions then changed = true end
	-- An unlit block can follow a level fade with a single tint. Where
	-- lights overlap it, add the current ambient before shading instead.
	local a = if n>0 then levelTint else set.amb
	if not changed and (slot.ar~=a.r or slot.ag~=a.g or slot.ab~=a.b) then changed = true end
	return changed,n,a
end
-- The lights reaching a block, by value: a light that goes off and on again gets a new
-- record and revision, but the same key.
-- Shaded blocks by light state, so that a light that switches between a few states
-- costs one upload per block after the first time. Oldest first, bounded.
Gfx.lightStates = {gridIds=setmetatable({}, {__mode="k"}), nGrids=0, parts={},
	fifo={}, head=1, tail=0, MAX=384, queue={}, gen=0}
function Gfx.lightStates.key(n,a)
	local LS = Gfx.lightStates
	local gridIds, keyParts = LS.gridIds, LS.parts
	local k = 0
	for j=1,n do
		local l = nearby[j]
		local gid = gridIds[l.grid]
		if not gid then LS.nGrids += 1 gid = LS.nGrids gridIds[l.grid] = gid end
		k += 1
		keyParts[k] = string.format("%d,%d,%.2f,%.2f,%.4f,%.4f,%.4f,%.4f,%g,%g,%.3f,%.3f,%.3f",
			gid,l.mode or 0,l.tx,l.ty,l.a,l.b,l.c,l.d,l.w,l.h,l.r,l.g,l.bl)
	end
	k += 1
	keyParts[k] = string.format("%.3f,%.3f,%.3f",a.r,a.g,a.b)
	for j=k+1,#keyParts do keyParts[j] = nil end
	return table.concat(keyParts,"|")
end
function Gfx.lightStates.remember(set,i,key,img,slot)
	local LS = Gfx.lightStates
	local states = set.states
	if not states then states = {} set.states = states end
	local per = states[i]
	if not per then per = {} states[i] = per end
	if per[key] then return end
	local copy = buffer.create(BLOCK*BLOCK*4)
	buffer.copy(copy,0,pixels,0,BLOCK*BLOCK*4)
	per[key] = {pix=copy,rev=img.rev,mr=slot.mr,mg=slot.mg,mb=slot.mb,
		grade=slot.grade and table.clone(slot.grade),tr=slot.tr,tg=slot.tg,tb=slot.tb}
	LS.tail += 1
	LS.fifo[LS.tail] = {set,i,key}
	while LS.tail-LS.head+1>LS.MAX do
		local old = LS.fifo[LS.head]
		LS.fifo[LS.head] = nil
		LS.head += 1
		local oStates = old[1].states
		local op = oStates and oStates[old[2]]
		if op then
			op[old[3]] = nil
			if next(op)==nil then oStates[old[2]] = nil end
		end
	end
end
-- `defer`: return "defer" instead of doing work that costs more than a check (see
-- Gfx.lightStates.queue.bake). `force`: the caller holds the budget. `prepare`: shade a relight into
-- the light states only, leaving the block as it shows, and return "ready".
local function bakeBlock(img,set,i,defer,force,prepare)
	local slot = set.slots[i]
	-- Shaded already for the terrain lights as they are (Gfx.lightStates.gen): waits to show.
	if prepare and slot and slot.prepGen==Gfx.lightStates.gen and slot.prepRev==img.rev then return "ready" end
	local refresh = slot and not slot.raw
	if not slot then
		if defer then return "defer" end
		slot = takeSlot()
	end
	if not slot then return false end
	local block = img.blocks[i]
	local x,y = set.wx+block.x*set.sx,set.wy+block.y*set.sy
	local list,n,a = set.list,set.n,set.amb
	local changed
	if set.live then
		if refresh and slot.owner==set and slot.checkedRev==revision and slot.rev==img.rev
			and slot.ar==levelTint.r and slot.ag==levelTint.g and slot.ab==levelTint.b then
			return true
		end
		changed,n,a = blockLights(slot,set,x,y)
		if not changed then
			slot.checkedRev = revision
			if refresh then
				if slot.rev~=img.rev and img.animBlocks and not img.animBlocks[block.offset] then
					slot.rev = img.rev
					return true
				end
				if slot.rev==img.rev or (not force and not defer and spent+overlaySpent>=curBudget().bake) then return true end
			end
		end
		if defer then return "defer" end
		-- Cap live terrain light refreshes during gameplay so animated water/lava,
		-- pulsing torches, and lights entering the margin spread smoothly across frames
		-- without stalling. Level-ambient fades (slot.ar/ag/ab changed) still update together.
		if changed and refresh and not force and not isLoading() and Platform.name=="Roblox"
			and slot.ar==a.r and slot.ag==a.g and slot.ab==a.b
			and (spent+overlaySpent>=curBudget().overlay or (slot.rev~=img.rev and spent+overlaySpent>=curBudget().urgent)) then
			return true
		end
		list = nearby
	else
		if defer then return "defer" end
		slot.versions = nil
	end
	local function commitVersions(targetSlot)
		if not set.live then return end
		local versions = targetSlot.versions or {}
		for j=1,n do versions[j] = nearby[j].revision end
		for j=n+1,#versions do versions[j] = nil end
		targetSlot.versions = versions
		targetSlot.ar,targetSlot.ag,targetSlot.ab = a.r,a.g,a.b
		targetSlot.checkedRev = revision
	end
	slot.raw = nil
	local t = os.clock()
	local tf = img.tileFrame
	if refresh and not changed and slot.lat and tf and tf>=1 and tf<=16 and slot.layoutRev==img.layoutRev then
		local fp = slot.framePix
		local cached = fp and fp[tf]
		if cached then
			uploads.write(slot.page.img.edit,slot.pos,blockSize,cached,"blk")
			slot.owner,slot.index,slot.used = set,i,frame
			set.slots[i] = slot
			slot.rev = img.rev
			commitVersions(slot)
			local d = os.clock()-t
			spent += d
			stats.blockTime += d
			return true
		end
	end
	-- A light state this block has been shaded in before: upload that again.
	local key
	if set.live and tf==nil and changed then
		key = Gfx.lightStates.key(n,a)
		local per = set.states and set.states[i]
		local hit = per and per[key]
		if hit and hit.rev==img.rev then
			-- Shaded on an earlier pass: it shows with the rest, never on its own.
			if prepare then
				slot.prepGen,slot.prepRev = Gfx.lightStates.gen,img.rev
				overlaySpent += os.clock()-t
				return "ready"
			end
			if refresh and n>0 then slot = moveToLivePage(slot) end
			uploads.write(slot.page.img.edit,slot.pos,blockSize,hit.pix,"blk")
			slot.grade = hit.grade and table.clone(hit.grade)
			slot.tr,slot.tg,slot.tb = hit.tr,hit.tg,hit.tb
			slot.mr,slot.mg,slot.mb = hit.mr,hit.mg,hit.mb
			slot.lat,slot.framePix = nil,nil
			slot.owner,slot.index,slot.used = set,i,frame
			set.slots[i] = slot
			slot.rev = img.rev
			commitVersions(slot)
			if not refresh then set.done += 1 end
			stats.stateHits = (stats.stateHits or 0) + 1
			local d = os.clock()-t
			if refresh then overlaySpent += d else spent += d stats.blockTime += d end
			return true
		end
	end
	if prepare then
		if key and not (set.states and set.states[i] and set.states[i][key]) then
			local kk = set.gain
			local uni,pr,pg,pb = Lighting.lattice(list,n,a,x,y,set.sx,set.sy,set.r*kk,set.g*kk,set.b*kk,samples)
			local data,pitch,offset = blockTexels(img,block)
			Lighting.shade(data,pitch,offset,pixels,samples,set.bias*255+.5,uni,block)
			Gfx.lightStates.remember(set,i,key,img,{mr=pr,mg=pg,mb=pb})
			stats.blocks += 1
		end
		if key then slot.prepGen,slot.prepRev = Gfx.lightStates.gen,img.rev end
		overlaySpent += os.clock()-t
		return "ready"
	end
	local k = set.gain
	local uniform,mr,mg,mb,peak
	local grade,scale = samples,1
	if refresh and not changed and slot.lat then
		-- Animated tile frame changed while lights stayed identical: reuse the cached lattice.
		uniform,mr,mg,mb,peak = slot.latUniform,slot.mr,slot.mg,slot.mb,slot.latPeak
		grade = slot.lat
	else
		uniform,mr,mg,mb,peak = Lighting.lattice(list,n,a,x,y,
			set.sx,set.sy,set.r*k,set.g*k,set.b*k,samples)
		if set.live and img.tileFrame~=nil then
			local lat = slot.lat or table.create(#samples)
			table.move(samples,1,#samples,1,lat)
			slot.lat,slot.latUniform,slot.latPeak = lat,uniform,peak
		else
			slot.lat = nil
		end
	end
	if changed and refresh and n>0 and img.tileFrame==nil then
		if slot.grade and slot.rev==img.rev and Lighting.retint(slot,samples,mr,mg,mb) then
			commitVersions(slot)
			overlaySpent += os.clock()-t
			return true
		end
		slot = moveToLivePage(slot)
		scale = Lighting.remember(slot,samples,peak)
		grade = slot.grade
	elseif not (refresh and not changed and slot.lat) then
		slot.grade = nil
	end
	local data,pitch,offset = blockTexels(img,block)
	Lighting.shade(data,pitch,offset,pixels,grade,set.bias*255*scale+.5,uniform,
		if set.live and not img.tileFrame then block else nil)
	uploads.write(slot.page.img.edit,slot.pos,blockSize,pixels,"blk")
	if set.live and tf and tf>=1 and tf<=16 and slot.lat then
		local fp = if refresh and not changed and slot.layoutRev==img.layoutRev and slot.framePix then slot.framePix else {}
		local copy = buffer.create(BLOCK*BLOCK*4)
		buffer.copy(copy,0,pixels,0,BLOCK*BLOCK*4)
		fp[tf] = copy
		slot.framePix = fp
		slot.layoutRev = img.layoutRev
	else
		slot.framePix = nil
	end
	slot.owner,slot.index,slot.used = set,i,frame
	slot.mr,slot.mg,slot.mb = mr*scale,mg*scale,mb*scale
	set.slots[i] = slot
	slot.rev = img.rev
	commitVersions(slot)
	if key then Gfx.lightStates.remember(set,i,key,img,slot) end
	if not refresh then set.done += 1 end
	stats.blocks += 1
	if changed and refresh then
		overlaySpent += os.clock()-t
	else
		local d = os.clock()-t spent += d stats.blockTime += d
	end
	return true
end

-- What a bake of epoch `e` over the rectangle lacks: fills `items`. Returns whether a
-- light has been baked in or out since, which only a new bake puts right.
local items, nItems = {}, 0
local function changes(e,x0,y0,x1,y1,mobileOnly)
	nItems = 0
	if nDeltas==0 and nEvents==0 then return false end
	for i=1,nDeltas do
		local it = deltas[i]
		local g = it.g
		if not it.dead and not g.projectile and (not mobileOnly or g.mobile)
			and g.x0<x1 and g.x1>x0 and g.y0<y1 and g.y1>y0 then
			nItems += 1
			items[nItems] = it
		end
	end
	local stale = false
	for j=nEvents,1,-1 do
		local ev = events[j]
		if ev.before<=e then break end
		if ev.x0<x1 and ev.x1>x0 and ev.y0<y1 and ev.y1>y0 then
			stale = true
			for k=1,ev.n do
				local it = ev[k]
				local g = it.g
				if g.x0<x1 and g.x1>x0 and g.y0<y1 and g.y1>y0 then
					nItems += 1
					items[nItems] = it
				end
			end
		end
	end
	return stale
end
local function touched(e,x0,y0,x1,y1)
	for j=nEvents,1,-1 do
		local ev = events[j]
		if ev.before<=e then break end
		if ev.x0<x1 and ev.x1>x0 and ev.y0<y1 and ev.y1>y0 then return true end
	end
	return false
end
-- Whether a set was baked for other settings than the current ones. A darker modulate
-- of the same hue is a tint.
local function outdated(set,r,g,b)
	return set.gain~=gain or set.bias~=bias or set.amb~=aref
		or r>set.r*1.004 or g>set.g*1.004 or b>set.b*1.004
end

-- WritePixelsBuffer needs a buffer of exactly w*h*4 bytes.
local bakeBuffers = {}
local function bakeBuffer(w,h)
	local key = w*1024+h
	local buf = bakeBuffers[key]
	if not buf then buf = buffer.create(w*h*4) bakeBuffers[key] = buf end
	return buf
end

-- A light that differs from the bakes is drawn over them: the unlit texels it reaches,
-- as opaque as the light is strong there, tinted so that the blend equals the lit texel.
-- The reach of a light is a mask, white with the light's intensity as alpha, one texel
-- per world pixel. Masks are shared by every light of the same texture and size.
local MULTIPLY = Enum.ImageCombineType and Enum.ImageCombineType.Multiply
local MASK_SIDE, MASKS, MASK_TEXELS = 1024, 48, 3*512*1024
local masks, maskList, maskTexels = {}, {}, 0
local function maskFor(g)
	local m = g.mask
	if m==false then return nil end
	if not m then
		local w,h = ceil(g.x1-g.x0),ceil(g.y1-g.y0)
		if not MULTIPLY or w<1 or h<1 or w>MASK_SIDE or h>MASK_SIDE then
			g.mask = false
			return nil
		end
		local byGrid = masks[g.grid]
		if not byGrid then byGrid = {} masks[g.grid] = byGrid end
		local key = `{math.round(g.a*g.w*2)} {math.round(g.b*g.w*2)} {math.round(g.c*g.h*2)} {math.round(g.d*g.h*2)} {g.w} {g.h} {g.sx} {g.sy}`
		m = byGrid[key]
		if not m then
			while #maskList>=MASKS or (maskTexels+w*h>MASK_TEXELS and #maskList>0) do
				-- Drop the mask unused for longest, unless every one is in use.
				local best,at = nil,frame-60
				for i,old in maskList do
					if old.used<at then best,at = i,old.used end
				end
				if not best then return nil end
				local old = table.remove(maskList,best)
				old.table[old.key] = nil
				old.dead = true
				maskTexels -= old.w*old.h
				if old.edit then freeEdit(old.edit,"masks") end
			end
			m = {w=w,h=h,row=0,buf=buffer.create(w*h*4),g=table.clone(g),used=frame,table=byGrid,key=key}
			byGrid[key] = m
			maskList[#maskList+1] = m
			maskTexels += w*h
		end
		g.mask = m
	end
	if m.dead then
		g.mask = nil
		return nil
	end
	m.used = frame
	while not m.edit do
		if overlaySpent>=curBudget().overlay then return nil end
		local t = os.clock()
		local last = min(m.h,m.row+max(1,16384//m.w))
		Lighting.mask(m.g,1,1,m.w,m.buf,m.row,last)
		m.row = last
		if last==m.h then
			local edit = newEdit(m.w,m.h,"masks")
			if not edit then
				g.mask = false
				return nil
			end
			uploads.write(edit,Vector2.zero,V2(m.w,m.h),m.buf)
			m.edit,m.buf = edit,nil
			stats.masks += 1
		end
		overlaySpent += os.clock()-t
	end
	return m
end
-- The part of `img` at world (wx, wy) that the light with reach `g` touches, masked.
-- `bright` doubles the texels, for a light that takes them past what a tint can show.
local overlays, spare, sweep = {}, {}, 0
local OVERLAYS = 160
local function overlayFor(img,g,wx,wy,bright)
	local ovs = img.ovs
	if not ovs then ovs = {} img.ovs = ovs end
	local ov = ovs[g]
	if ov then
		ov.used = frame
		if ov.shape==g.shape and ov.bright==bright then return if ov.w>0 then ov else nil end
	end
	-- A light that moves faster than its reach can be composed keeps the last one.
	local m = if overlaySpent<curBudget().overlay then maskFor(g) else nil
	if not m then return if ov and ov.shape and ov.w>0 then ov else nil end
	local mx,my = math.round(g.x0-wx),math.round(g.y0-wy)
	local x0,y0 = max(0,mx),max(0,my)
	local right,bottom = min(img.w,mx+m.w),min(img.h,my+m.h)
	local bounds = img.tileBounds
	if bounds then
		x0,y0 = max(x0,bounds[1]),max(y0,bounds[2])
		right,bottom = min(right,bounds[3]),min(bottom,bounds[4])
	end
	local w,h = right-x0,bottom-y0
	if not ov then
		if #overlays>=OVERLAYS then return nil end
		ov = {w=0,h=0,g=g,img=img,used=frame}
		ovs[g] = ov
		overlays[#overlays+1] = ov
	end
	ov.shape,ov.bright = g.shape,bright
	if w<=0 or h<=0 then
		ov.w = 0
		return nil
	end
	local t = os.clock()
	local size = 64
	while size<w or size<h do size *= 2 end
	if ov.size~=size then
		if ov.src then
			local list = spare[ov.size]
			list[#list+1] = ov.src
		end
		local list = spare[size]
		if not list then list = {} spare[size] = list end
		local src = table.remove(list)
		if not src then
			local edit = newEdit(size,size,"overlays")
			if not edit then
				ov.w,ov.src,ov.size = 0,nil,nil
				return nil
			end
			src = {img={edit=edit,content=Content.fromObject(edit)}}
		end
		ov.src,ov.size = src,size
	end
	-- Write only the used w x h sub-rectangle instead of the full power-of-2 size x size buffer.
	local buf = ov.pixels
	if not buf or buffer.len(buf)~=w*h*4 then
		buf = buffer.create(w*h*4)
		ov.pixels = buf
	end
	-- A sprite's image is a region (ox, oy) of its whole texture.
	local data,texels = img.buf,img.pitch or img.w
	local sx0,sy0 = x0+(img.ox or 0),y0+(img.oy or 0)
	if bright then
		Lighting.doubled(data,texels,sx0,sy0,w,h,buf,w)
	else
		for line=0,h-1 do
			buffer.copy(buf,line*w*4,data,((sy0+line)*texels+sx0)*4,w*4)
		end
	end
	local edit = ov.src.img.edit
	uploads.write(edit,Vector2.zero,V2(w,h),buf)
	edit:DrawImage(V2(mx-x0,my-y0),m.edit,MULTIPLY)
	ov.x,ov.y,ov.w,ov.h = x0,y0,w,h
	stats.overlays += 1
	overlaySpent += os.clock()-t
	return ov
end
-- Tint and opacity with which unlit texels, blended over texels lit by (lr, lg, lb),
-- add the light (dr, dg, db): opacity*(tint*cap - l) = d, with the least opacity. `cap`
-- is how bright the overlay's texels are: 1, or 2 when they are doubled.
local function blend(lr,lg,lb,dr,dg,db,cap)
	local t = 0
	if dr>0 then if lr<cap then t = max(t,dr/(cap-lr)) end elseif dr<0 then t = max(t,-dr/max(lr,1e-3)) end
	if dg>0 then if lg<cap then t = max(t,dg/(cap-lg)) end elseif dg<0 then t = max(t,-dg/max(lg,1e-3)) end
	if db>0 then if lb<cap then t = max(t,db/(cap-lb)) end elseif db<0 then t = max(t,-db/max(lb,1e-3)) end
	if t>1 then t = 1 end
	if t<1/255 then return 0,0,0,0 end
	return t,clamp((lr+dr/t)/cap,0,1),clamp((lg+dg/t)/cap,0,1),clamp((lb+db/t)/cap,0,1)
end

local OVERBRIGHT = 1+1/32
local queue, queueSet, nQueue = {}, {}, 0
local function enqueue(img,set,first)
	nQueue += 1
	if first and nQueue>1 then
		queue[nQueue],queueSet[nQueue] = queue[1],queueSet[1]
		queue[1],queueSet[1] = img,set
	else
		queue[nQueue],queueSet[nQueue] = img,set
	end
end
-- Terrain blocks in or near the view that need a bake or a relight, gathered while
-- drawing and done at the end of the frame (Q.bake): those on screen first, then those
-- just past its edges, each nearest the middle of the screen first. Relights of blocks on screen are
-- shaded first and shown together, so that a light that changes never shows block by
-- block. While they are shaded, the lights keep the state being shaded (Q.busy), so the
-- relight always completes; `wait` frames is only a bound for a budget too small. (Fields
-- of Gfx: this file is at Luau's limit of 200 locals.)
do
	local Q = Gfx.lightStates.queue
	Q.list,Q.n,Q.pool,Q.wait,Q.busy = {},0,{},60,false
	local function less(p,q) return p.key<q.key end
	function Q.push(img,set,i,key,relight)
		local n = Q.n+1
		Q.n = n
		local c = Q.list[n]
		if not c then
			c = table.remove(Q.pool) or {}
			Q.list[n] = c
		end
		c.img,c.set,c.i,c.key,c.relight = img,set,i,key,relight
	end
	local function valid(c)
		local img,set = c.img,c.set
		return img.blocks and (img.lit==set or img.stage==set or img.plain==set)
	end
	function Q.bake()
		local n, list = Q.n, Q.list
		Q.busy = false
		if n==0 then Q.since = nil return end
		for k=n+1,#list do
			Q.pool[#Q.pool+1] = list[k]
			list[k] = nil
		end
		table.sort(list,less)
		local limit = curBudget().blocks
		local ready, any = true, false
		for k=1,n do
			local c = list[k]
			if c.relight and c.key<1e12 and valid(c) then
				any = true
				if spent+overlaySpent>=limit then ready = false break end
				bakeBlock(c.img,c.set,c.i,false,true,true)
			end
		end
		-- Relights on screen still to be shaded: lights keep the state they are shaded in.
		Q.busy = any and not ready
		if any then
			Q.since = Q.since or frame
			if ready or frame-Q.since>=Q.wait then
				-- Waited long enough: show what is ready, and shade the rest nearest first
				-- with a little more time than usual.
				for k=1,n do
					local c = list[k]
					if c.relight and c.key<1e12 and valid(c) then
						if not ready and spent+overlaySpent>=limit*2 then break end
						bakeBlock(c.img,c.set,c.i,false,true)
					end
				end
				if ready then Q.since = nil end
			end
		else
			Q.since = nil
		end
		for k=1,n do
			if spent+overlaySpent>=limit then break end
			local c = list[k]
			if not (c.relight and c.key<1e12) and valid(c) then
				bakeBlock(c.img,c.set,c.i,false,true)
			end
		end
		for k=1,n do
			local c = list[k]
			c.img,c.set = nil,nil
		end
		Q.n = 0
	end
end
-- Composite moving lights over either a uniform terrain image or baked blocks, of
-- terrain or of a large sprite at rest, through the light's own shape.
local function drawOverlays(img,set,x,y,scaleX,scaleY,r,g,b,alpha,wx,wy,sx,sy,gx,gy)
	local k = gain
	if nItems==0 or abs(sx-1)>1e-3 or abs(sy-1)>1e-3 then return end
	if useFastLights() then return end
	local a = ambient or WHITE
	for i=1,nItems do
		local it = items[i]
		local geo = it.g
		-- Match the blend where the light is strongest on this image.
		local px = clamp((geo.x0+geo.x1)*.5,wx,wx+img.w)
		local py = clamp((geo.y0+geo.y1)*.5,wy,wy+img.h)
		local lr,lg,lb = Lighting.at(set.list,set.n,a,px,py)
		lr,lg,lb = lr*r*k,lg*g*k,lb*b*k
		local dr,dg,db = it.dr*r*k,it.dg*g*k,it.db*b*k
		-- Godot saturates texel*light: past 1, blend in doubled texels.
		local bright = max(lr+dr,lg+dg,lb+db)>OVERBRIGHT and (dr>0 or dg>0 or db>0)
		local t,cr,cg,cb = blend(lr,lg,lb,dr,dg,db,if bright then 2 else 1)
		if t>0 then
			local ov = overlayFor(img,geo,gx,gy,bright)
			if ov then
				if ov.bright~=bright then
					t,cr,cg,cb = blend(lr,lg,lb,dr,dg,db,if ov.bright then 2 else 1)
				end
				if t>0 then
					emit(ov.src,0,0,ov.w,ov.h,x+ov.x*scaleX,y+ov.y*scaleY,ov.w*scaleX,ov.h*scaleY,cr,cg,cb,alpha*t)
				end
			end
		end
	end
end

-- Draw a terrain image or the region of a texture that a large sprite at rest shows.
local function drawBlocks(img,src,x,y,scaleX,scaleY,r,g,b,alpha)
	local blocks = img.blocks or tileBlocks(img)
	local nb = #blocks
	if nb==0 then return end
	local lit = worldLit and not ignore
	local wx,wy,sx,sy = 0,0,1,1
	local gx,gy = 0,0
	local set
	if lit then
		wx,wy,sx,sy = (x-ox)/zoomX,(y-oy)/zoomY,scaleX/zoomX,scaleY/zoomY
		gx,gy = wx,wy
		set = img.lit
		if set and (abs(set.wx-wx)>.01 or abs(set.wy-wy)>.01 or abs(set.sx-sx)>1e-4 or abs(set.sy-sy)>1e-4) then
			-- The image itself moves: light it like a sprite for a while. (A sprite's
			-- image is only drawn while the sprite rests: it has come to rest elsewhere.)
			discard(img)
			if not img.sprite then img.moved = frame end
			set = nil
		end
		if img.moved and frame-img.moved<120 then lit = false end
	end
	local stale = false
	nItems = 0
	if lit then
		local x1,y1 = wx+img.w*sx,wy+img.h*sy
		if x1<wx then wx,x1 = x1,wx end
		if y1<wy then wy,y1 = y1,wy end
		if set and set.e<eventFloor and not Gfx.fastDynamicLights then
			discard(img)
			set = nil
		end
		if not set then
			set = newSet(img,true,gx,gy,sx,sy,r,g,b)
			img.lit = set
		end
		if Gfx.fastDynamicLights then
			-- Keep each visible block in the same slot as lamps switch on,
			-- fade, settle and switch off. Staging a new quadrant at each
			-- change makes adjacent parts of a single light arrive frames apart.
			local list,n = set.list,0
			for _,l in terrainLights do
				if l.x0<x1 and l.x1>wx and l.y0<y1 and l.y1>wy then
					n += 1
					list[n] = l
				end
			end
			for i=n+1,set.n do list[i] = nil end
			set.n,set.live,set.e = n,true,epoch
			if outdated(set,r,g,b) then
				setModulate(set,r,g,b)
				for _,slot in set.slots do slot.versions,slot.grade,slot.checkedRev = nil,nil,nil end
				set.states = nil
			end
			changes(epoch,wx,wy,x1,y1,true)
		else
			stale = changes(set.e,wx,wy,x1,y1)
			if not stale then
				set.e = epoch
				stale = outdated(set,r,g,b)
			end
			if stale and set.done==0 then
				discard(img)
				set = newSet(img,true,gx,gy,sx,sy,r,g,b)
				img.lit = set
				stale = changes(set.e,wx,wy,x1,y1)
			end
		end
		-- Only uniform light can be represented by a single tint. Sampling
		-- the centre of each water quadrant leaves hard 256-pixel seams.
		if Gfx.fastDynamicLights and not img.sprite
			and not (src.anim and not isLoading() and Platform.name=="Roblox")
			and set.n==0 and set.done==0 and not stale
			and img.w<=512 and img.h<=512 then
			local a = ambient or WHITE
			local lr,lg,lb = a.r,a.g,a.b
			local tr,tg,tb = r*lr*gain+bias,g*lg*gain+bias,b*lb*gain+bias
			if src.anim or (tr<=1.04 and tg<=1.04 and tb<=1.04) then
				set.rev = img.rev
				if img.stage then releaseSet(img.stage) img.stage = nil end
				if nb==0 then return end
				local bx0,by0,bx1,by1 = img._tbx0,img._tby0,img._tbx1,img._tby1
				if img._tRev~=img.rev or not bx0 then
					bx0,by0,bx1,by1 = img.w,img.h,0,0
					for i=1,nb do
						local bl = blocks[i]
						local bw,bh = bl.w or BLOCK,bl.h or BLOCK
						if bl.x<bx0 then bx0 = bl.x end
						if bl.y<by0 then by0 = bl.y end
						if bl.x+bw>bx1 then bx1 = bl.x+bw end
						if bl.y+bh>by1 then by1 = bl.y+bh end
					end
					img._tbx0,img._tby0,img._tbx1,img._tby1,img._tRev = bx0,by0,bx1,by1,img.rev
				end
				local cr,cg,cb = clamp(tr,0,1),clamp(tg,0,1),clamp(tb,0,1)
				local tw,th = bx1-bx0,by1-by0
				local qx,qy,qw,qh = x+scaleX*bx0,y+scaleY*by0,scaleX*tw,scaleY*th
				if qx<width and qy<height and qx+qw>0 and qy+qh>0 then
					emit(src,bx0,by0,tw,th,qx,qy,qw,qh,cr,cg,cb,alpha,img)
					-- The moving lantern changes the overlay, not the uniform base.
					drawOverlays(img,set,x,y,scaleX,scaleY,r,g,b,alpha,wx,wy,sx,sy,gx,gy)
				end
				return
			end
		end
		local stage = img.stage
		if stale then
			-- Bake the replacement out of sight and switch every block at once. Until
			-- then the old bake shows what it lacks like any other changed light.
			if stage and (outdated(stage,r,g,b) or touched(stage.e,wx,wy,x1,y1)) then
				releaseSet(stage)
				stage = nil
			end
			if not stage then
				stage = newSet(img,true,gx,gy,sx,sy,r,g,b)
				img.stage = stage
			end
			stage.e = epoch
			if stage.done==nb then
				releaseSet(set)
				set,img.lit,img.stage = stage,stage,nil
				stale = changes(set.e,wx,wy,x1,y1)
			else
				for _,slot in stage.slots do slot.used = frame end
				enqueue(img,stage,false)
			end
		elseif stage then
			releaseSet(stage)
			img.stage = nil
		end
	else
		set = img.plain
		if set and (set.gain~=gain or set.bias~=bias) then
			releaseSet(set)
			set = nil
		end
		if not set then
			set = newSet(img,false,0,0,1,1,1,1,1)
			img.plain = set
		end
	end
	local held = set.slots
	local missing,shown = false,false
	-- A lit bake holds the reference ambient and the hue of its modulate: tint it with
	-- what is left. An unlit set holds the bare texels.
	local qr,qg,qb = r,g,b
	local dar,dag,dab = 0,0,0
	local point = false
	if lit then
		local a = ambient or WHITE
		local ref = set.amb
		qr,qg,qb = min(1,r/set.r),min(1,g/set.g),min(1,b/set.b)
		dar,dag,dab = (a.r-ref.r)*set.r*set.gain,(a.g-ref.g)*set.g*set.gain,(a.b-ref.b)*set.b*set.gain
	else
		point = not ignore and (ambient~=nil or nLights>0)
	end
	local flat = dar==0 and dag==0 and dab==0
	-- What the bake lacks (a light that changes) is composed through masks (below).
	local u0,v0 = img.ox or 0,img.oy or 0
	local bud = curBudget()
	local bUrgent,bBake = bud.urgent,bud.bake
	local bRaw = bUrgent + (if Platform.name=="Roblox" then .0004 else .002)
	local liveCheck = set.live
	local rtR,rtG,rtB = levelTint.r,levelTint.g,levelTint.b
	local imgRev = img.rev
	local posScale = scaleX>0 and scaleY>0
	-- During play, bakes and relights wait for Gfx.lightStates.queue.bake, which does those
	-- nearest the middle of the screen first, and also takes the blocks within the margin
	-- past its edges so that terrain scrolling in is already lit. While loading, everything
	-- on screen at once.
	local defer = not isLoading() and Platform.name=="Roblox"
	local M = Gfx.bakeMargin
	local fx,fy = width*.5,height*.5
	local queue = Gfx.lightStates.queue
	for i=1,nb do
		local block = blocks[i]
		local bw,bh = block.w or BLOCK,block.h or BLOCK
		local px,py,w,h = x+scaleX*block.x,y+scaleY*block.y,scaleX*bw,scaleY*bh
		local x0,y0,x1,y1 = px,py,px+w,py+h
		if not posScale then x0,y0,x1,y1 = min(px,px+w),min(py,py+h),max(px,px+w),max(py,py+h) end
		local visible = x0<width and x1>0 and y0<height and y1>0
		local near = visible or (defer and x0<width+M and x1>-M and y0<height+M and y1>-M)
		local slot = held[i]
		local wanted = false
		-- Keep the last lit pixels on screen while a new water frame
		-- waits its turn. Rewrite the same slot without rebinding labels.
		if near and slot and not slot.raw then
			if liveCheck then
				if slot.owner~=set or slot.checkedRev~=revision or slot.rev~=imgRev
					or slot.ar~=rtR or slot.ag~=rtG or slot.ab~=rtB then
					-- A level's fade relights every block in the same frame.
					local fade = slot.ar~=rtR or slot.ag~=rtG or slot.ab~=rtB
					if bakeBlock(img,set,i,defer and not fade)=="defer" then wanted = true end
					slot = held[i]
				end
			elseif src.anim and slot.rev~=imgRev then
				if defer then
					wanted = true
				elseif spent<bBake then
					bakeBlock(img,set,i)
					slot = held[i]
				end
			end
		end
		if near and (not slot or slot.raw) then
			if defer then
				wanted = true
			elseif visible and spent<bUrgent and bakeBlock(img,set,i) then
				slot = held[i]
			end
		end
		if wanted then
			local dx,dy = (x0+x1)*.5-fx,(y0+y1)*.5-fy
			queue.push(img,set,i,dx*dx+dy*dy+(if visible then 0 else 1e12),slot~=nil and not slot.raw)
		end
		if not slot and visible and (isLoading() or spent<bRaw) and rawBlock(img,set,i) then slot = held[i] end
		if slot and near and slot.page.live then slot.used = frame end
		if slot and slot.raw then
			-- Bare texels until the bake: one colour, the light at the block's centre.
			slot.used = frame
			missing = true
			if visible then
				shown = true
				unready += 1
				local cr,cg,cb = 1,1,1
				if not ignore and (ambient or nLights>0) then
					cr,cg,cb = Lighting.at(lights,nLights,ambient,px+w*.5,py+h*.5)
				end
				emit(slot.page,slot.x,slot.y,bw,bh,px,py,w,h,r*cr*gain+bias,g*cg*gain+bias,b*cb*gain+bias,alpha)
			end
		elseif slot then
			if visible or not slot.page.live then slot.used = frame end
			if visible then
				local tr,tg,tb = qr,qg,qb
				local mr,mg,mb = slot.mr,slot.mg,slot.mb
				if point then
					local cr,cg,cb = Lighting.at(lights,nLights,ambient,px+w*.5,py+h*.5)
					tr,tg,tb = tr*cr,tg*cg,tb*cb
				elseif slot.grade then
					tr,tg,tb = tr*slot.tr,tg*slot.tg,tb*slot.tb
				elseif not flat and not (slot.versions and slot.versions[1]) then
					if mr>0 then tr *= clamp((mr+dar)/mr,0,1) end
					if mg>0 then tg *= clamp((mg+dag)/mg,0,1) end
					if mb>0 then tb *= clamp((mb+dab)/mb,0,1) end
				end
				local page = slot.page
				local sl = slot._lbl
				local pimg = page.img
				if sl and sl.sticky==page and sl.used==frame-1 and sl.group==group
					and sl.r==tr and sl.g==tg and sl.b==tb and sl.alpha==alpha
					and sl.sx==slot.x and sl.sy==slot.y and sl.sw==bw and sl.sh==bh
					and w>0 and h>0 and not pimg.dirty and not fresh[pimg.edit]
					and sl.content==pimg.content
					and abs(sl.x-(px-ox+w*.5))<=1e-4 and abs(sl.y-(py-oy+h*.5))<=1e-4
					and abs(sl.w-w)<=1e-4 and abs(sl.h-h)<=1e-4 then
					count += 1
					local nc = sticky.nc + 1
					sticky.nc = nc
					sticky.cur[nc] = sl
					Gfx._z.assign(sl)
					sl.used = frame
					pimg.shown = frame
				else
					emit(page,slot.x,slot.y,bw,bh,px,py,w,h,tr,tg,tb,alpha,slot)
				end
			end
		else
			missing = true
			if visible then
				-- No bake yet, or none to be had: the original texels in one colour.
				-- Avoid allocating a brand-new 512x512 EditableImage for a TileMap quadrant
				-- during gameplay when rawBlock was over budget; it will bake on the next frame.
				shown = true
				unready += 1
				if img.sprite or img.edit or isLoading() then
					local cr,cg,cb = 1,1,1
					if not ignore and (ambient or nLights>0) then
						cr,cg,cb = Lighting.at(lights,nLights,ambient,px+w*.5,py+h*.5)
					end
					emit(src,u0+block.x,v0+block.y,bw,bh,px,py,w,h,r*cr*gain+bias,g*cg*gain+bias,b*cb*gain+bias,alpha)
				end
			end
		end
	end
	if missing and (shown or not stale) then enqueue(img,set,shown) end
	-- Every block baked: the image itself need not stay on the GPU.
	if not missing and img.edit and not img.sprite and (img.shown or 0)<frame-60 then
		freeEdit(img.edit,"images")
		img.edit,img.content = nil,nil
	end
	drawOverlays(img,set,x,y,scaleX,scaleY,r,g,b,alpha,wx,wy,sx,sy,gx,gy)
end
-- Bake what the frame left unbaked: terrain just outside the view, and replacements.
local function bakeQueued()
	for q=1,nQueue do
		local img,set = queue[q],queueSet[q]
		queue[q],queueSet[q] = nil,nil
		local blocks = img.blocks
		if blocks and spent<curBudget().bake and (img.lit==set or img.stage==set or img.plain==set) then
			for i=1,#blocks do
				local slot = set.slots[i]
				if not slot or slot.raw then
					if spent>=curBudget().bake or not bakeBlock(img,set,i) then break end
				end
			end
		end
	end
	nQueue = 0
	-- Return the images of lights that are gone.
	local n = #overlays
	for _=1,min(n,8) do
		sweep = sweep%n+1
		local ov = overlays[sweep]
		if ov and ov.used<frame-30 then
			if ov.src then
				local list = spare[ov.size]
				if #list<8 then list[#list+1] = ov.src else freeEdit(ov.src.img.edit,"overlays") end
			end
			if ov.img.ovs then ov.img.ovs[ov.g] = nil end
			overlays[sweep] = overlays[n]
			overlays[n] = nil
			n -= 1
		end
	end
end

-- Sprites whose light or modulate exceeds 1 in a channel, and sprites at rest that a
-- light crosses, are baked into shelf-packed sheets. Entries are keyed by region and
-- light, so many identical props under the same light share one.
local OVER, QUANT, SHEET, MAXSIDE = 1+1/32, 64, 1024, 256
local SHEETS = 2
local sheets, sheetCursor = {}, 0
local doomed, lastDoomed = nil, -huge
-- Forget every bake on `sheet`; the space is handed out again from its top left.
local function clearSheet(sheet)
	sheet.gen += 1
	sheet.dynamic.gen = sheet.gen
	local entries = sheet.entries
	for i=1,#entries,2 do
		local owner,key = entries[i],entries[i+1]
		local e = owner[key]
		if e and e.sheet==sheet and e.gen~=sheet.gen then owner[key] = nil end
	end
	table.clear(entries)
end
function startSheets()
	local sheet = doomed
	if not sheet then return end
	doomed = nil
	clearSheet(sheet)
	sheet.x,sheet.y,sheet.row = 0,0,0
	sheetCursor = table.find(sheets,sheet) or sheetCursor
end
local bakeCache, gradeCache = setmetatable({},{__mode="k"}), setmetatable({},{__mode="k"})
local function shelfSpace(w,h)
	local sheet = sheets[sheetCursor]
	if sheet then
		if sheet.x+w>SHEET then sheet.x,sheet.y,sheet.row = 0,sheet.y+sheet.row+1,0 end
		if sheet.y+h<=SHEET then
			local x,y = sheet.x,sheet.y
			sheet.x += w+1
			sheet.row = max(sheet.row,h)
			return sheet,x,y
		end
	end
	sheet = nil
	if #sheets<SHEETS then
		local edit = newEdit(SHEET,SHEET,"sheets")
		if edit then
			warm(edit,SHEET,SHEET)
			local img = {edit=edit,content=Content.fromObject(edit)}
			-- Transient bakes share the pixels, but must not take the loaded
			-- labels of permanent bakes drawn later in the same frame.
			sheet = {img=img,gen=0,used=frame,entries={},dynamic={img=img,gen=0}}
			sheets[#sheets+1] = sheet
			sheetCursor = #sheets
		end
	end
	if not sheet then
		-- Start over on the sheet that nothing has shown for longest. Never take one
		-- that is on screen: its sprites would all have to be baked again.
		local best,at = nil,frame-120
		for i,old in sheets do
			if old.used<at then best,at = i,old.used end
		end
		if not best then
			-- Every sheet holds something on screen, though most of what they hold
			-- is usually left behind elsewhere in the level. Bakes would fail from now
			-- on, and sprites lit above 1 would keep a tint clamped to white, which
			-- drops the level's colour. Give up the sheet the cursor left longest ago
			-- at the start of the next frame, when nothing drawn uses it yet; what is
			-- on screen bakes into it again.
			if not doomed and #sheets>1 and frame-lastDoomed>=120 then
				doomed,lastDoomed = sheets[sheetCursor%#sheets+1],frame
			end
			return nil
		end
		sheetCursor = best
		sheet = sheets[best]
		clearSheet(sheet)
	end
	sheet.x,sheet.y,sheet.row = w+1,0,h
	return sheet,0,0
end
-- Room for a w x h entry with a clear border of one texel, which a tilted label (the
-- wind) or one placed between pixels samples at its edges: what was there before, or
-- the neighbouring entry, would show as a thin line.
local function sheetSpace(w,h)
	local sheet,x,y = shelfSpace(w+2,h+2)
	if not sheet then return nil end
	return sheet,x+1,y+1
end
-- Upload a w x h sprite bake with a 1-texel transparent border in a single WritePixelsBuffer call.
local function writeSheetSprite(edit,x,y,w,h,srcBuf)
	local pw,ph = w+2,h+2
	local padded = bakeBuffer(pw,ph)
	local rowBytes = w*4
	local padStride = pw*4
	buffer.fill(padded,0,0,padStride)
	buffer.fill(padded,(ph-1)*padStride,0,padStride)
	for line = 0,h-1 do
		local dstRow = (line+1)*padStride
		buffer.writeu32(padded,dstRow,0)
		buffer.copy(padded,dstRow+4,srcBuf,line*rowBytes,rowBytes)
		buffer.writeu32(padded,dstRow+4+rowBytes,0)
	end
	uploads.write(edit,V2(x-1,y-1),V2(pw,ph),padded,"spr")
end
-- What a bake of `src` was made from: a texture's version, a cached drawing's redraw
-- stamp, or how often an image was drawn into.
local function versionOf(src)
	return src.ver or src.stamp or (src.img and src.img.rev) or 0
end
local function pixelsOf(src,tex)
	if not tex then return src.img end
	if tex.img or not tex.path then
		if tex.img then tex.imgUsed = frame end
		return tex.img
	end
	if not pixelRequests[tex] then
		-- Load the sheet in the background and keep the clamped tint meanwhile.
		pixelRequests[tex] = true
		if task and task.spawn then task.spawn(pcall,Gfx.textureImage,tex) else pcall(Gfx.textureImage,tex) end
	end
	return tex.img
end
-- Godot saturates every lit texel: rgb' = min(1, texel*light). A tint cannot exceed 1,
-- so a sprite lit above 1 is baked with its light, quantized to 1/quant.
-- The nearest bake of the same region at another light, if one is still on a sheet.
local function nearestBake(colors,qr,qg,qb,quant,ver,bias)
	local best,bestKey,distance = nil,0,math.huge
	for key,e in colors do
		if key%128==quant and e.sheet.gen==e.gen and e.ver==ver and e.bias==bias then
			local q = key//128
			local d = abs(q//1048576-qr)+abs((q//1024)%1024-qg)+abs(q%1024-qb)
			if d<distance then best,bestKey,distance = e,q,d end
		end
	end
	return best,bestKey
end
-- A sprite that moves through light (`moving`) needs a new bake for each step of light
-- and each frame of its animation. When the budget or the sheets cannot take one this
-- frame, it used to show the clamped tint, much darker, for that frame: sprites flashed
-- as they ran past lights. It now shows its nearest bake at another light, or, with
-- none, a small one is baked over the budget.
local SMALL_BAKE = 64*64
-- A sprite on screen that needs a new bake (a new animation frame, a new light) bakes
-- within the urgent budget (`urgent`): its fallback, a tint clamped to 1, changes its
-- colour (a warm light turns a white cloak pink, a bright lamp goes dull) for as
-- long as the bake waits. Other bakes keep to the ordinary budget.
local function bakeBright(src,tex,sx,sy,sw,sh,r,g,b,bias,quant,moving,urgent)
	-- A page of a large texture: bake from the texture, whose pixels load whole.
	if tex and tex.base then tex,sx,sy = tex.base,sx+tex.bx,sy+tex.by end
	if sw>MAXSIDE or sh>MAXSIDE or sx%1~=0 or sy%1~=0 or sw%1~=0 or sh%1~=0 then Gfx.bakeFail="shape" return nil end
	local img = pixelsOf(src,tex)
	if not img or not img.buf or sx<0 or sy<0 or sx+sw>img.w or sy+sh>img.h then Gfx.bakeFail=if not img then "noimg" elseif not img.buf then "nobuf" else "bounds" return nil end
	local qr,qg,qb = min(1023,math.round(r*quant)),min(1023,math.round(g*quant)),min(1023,math.round(b*quant))
	local regions = bakeCache[src]
	if not regions then regions = {} bakeCache[src] = regions end
	local rect = ((sx*4096+sy)*512+sw)*512+sh
	local colors = regions[rect]
	if not colors then colors = {} regions[rect] = colors end
	local key = ((qr*1024+qg)*1024+qb)*128+quant
	local e = colors[key]
	local ver = versionOf(src)
	if e and e.sheet.gen==e.gen and e.ver==ver and e.bias==bias then
		e.sheet.used = frame
		return e.sheet,e.x,e.y,qr/quant,qg/quant,qb/quant
	end
	local nearest,near = nil,0
	if moving then nearest,near = nearestBake(colors,qr,qg,qb,quant,ver,bias) end
	local function substitute(reason)
		Gfx.bakeFail = reason
		if not nearest then return nil end
		nearest.sheet.used = frame
		local nr,ng,nb = near//1048576,(near//1024)%1024,near%1024
		return nearest.sheet,nearest.x,nearest.y,nr/quant,ng/quant,nb/quant
	end
	if spent>=(if urgent then curBudget().urgent else curBudget().bake) and not (moving and not nearest and sw*sh<=SMALL_BAKE and spent<curBudget().urgent*1.5) then return substitute("budget") end
	local t = os.clock()
	local sheet,x,y = sheetSpace(sw,sh)
	if not sheet then return substitute("nosheet") end
	local out = bakeBuffer(sw,sh)
	Lighting.bake(img.buf,img.w,sx,sy,sw,sh,out,qr/quant,qg/quant,qb/quant,bias)
	writeSheetSprite(sheet.img.edit,x,y,sw,sh,out)
	sheet.used = frame
	colors[key] = {sheet=sheet,gen=sheet.gen,x=x,y=y,ver=ver,bias=bias}
	local entries = sheet.entries
	entries[#entries+1] = colors
	entries[#entries+1] = key
	stats.sprites += 1
	local d = os.clock()-t spent += d stats.spriteTime += d
	return sheet,x,y,qr/quant,qg/quant,qb/quant
end

-- Baking is an enhancement. A failure falls back to the plain tint instead
-- of aborting the rest of the frame.
local bakeWarned = false
local function tryBake(f,...)
	local ok,sheet,x,y,r,g,b = pcall(f,...)
	if ok then return sheet,x,y,r,g,b end
	if not bakeWarned then
		bakeWarned = true
		if warn then warn("[godotblox] sprite bake failed: "..tostring(sheet)) else print("sprite bake failed: "..tostring(sheet)) end
	end
	return nil
end

-- A sprite at rest is lit like terrain: its share of the lights that do not change is
-- worked out once, in world space, and kept on the item for as long as it stays put.
-- Under even light that is one colour. Where a light crosses the sprite, Godot lights
-- every texel, so the light is sampled on an 8-texel lattice and baked.
-- A sprite that moves is tinted with the light at its centre, every frame, at no cost
-- in bakes.
local LATTICE, REST_AGAIN = 8, 120
local near = {}
local function resting(sprite,wx,wy,ww,wh)
	local lc = sprite._lc
	if not lc then
		sprite._lc = {x=wx,y=wy,w=ww,h=wh,rest=0,need=1,seen=frame}
		return nil
	end
	if lc.seen==frame then return nil end
	lc.seen = frame
	if abs(lc.x-wx)>.01 or abs(lc.y-wy)>.01 or abs(lc.w-ww)>.01 or abs(lc.h-wh)>.01 then
		lc.x,lc.y,lc.w,lc.h = wx,wy,ww,wh
		-- Something that has moved once is likely to move again.
		lc.rest,lc.need,lc.e,lc.entry = 0,REST_AGAIN,nil,nil
		return nil
	end
	lc.rest += 1
	return if lc.rest>=lc.need then lc else nil
end
-- `r, g, b` is the sprite's modulate times the viewport gain.
local function evaluate(lc,sw,sh,r,g,b)
	local wx,wy,ww,wh = lc.x,lc.y,lc.w,lc.h
	local x0,x1,y0,y1 = min(wx,wx+ww),max(wx,wx+ww),min(wy,wy+wh),max(wy,wy+wh)
	lc.x0,lc.x1,lc.y0,lc.y1 = x0,x1,y0,y1
	local all,n = bases()
	local m = 0
	for i=1,n do
		local l = all[i]
		if l.x0<x1 and l.x1>x0 and l.y0<y1 and l.y1>y0 then m += 1 near[m] = l end
	end
	lc.e,lc.amb,lc.gain,lc.bias,lc.sw,lc.sh = epoch,aref,gain,bias,sw,sh
	lc.r,lc.g,lc.b = r,g,b
	lc.sr,lc.sg,lc.sb = Lighting.at(near,m,ZERO,wx+ww*.5,wy+wh*.5,true)
	lc.kind,lc.entry = 1,nil
	if m==0 or (abs(ww)<12 and abs(wh)<12) or sw>MAXSIDE or sh>MAXSIDE or sw%1~=0 or sh%1~=0 then return end
	local nx,ny = ceil(sw/LATTICE)+1,ceil(sh/LATTICE)+1
	local lat = lc.lat or {}
	local hash,k,even = 0,1,true
	local tr,tg,tb = 0,0,0
	for j=0,ny-1 do
		local v = min(j*LATTICE,sh)/sh
		for i=0,nx-1 do
			local u = min(i*LATTICE,sw)/sw
			local cr,cg,cb = Lighting.at(near,m,aref,wx+ww*u,wy+wh*v)
			local q1,q2,q3 = min(1023,math.round(cr*r*QUANT)),min(1023,math.round(cg*g*QUANT)),min(1023,math.round(cb*b*QUANT))
			if k>1 and (abs(q1-lat[1])>1 or abs(q2-lat[2])>1 or abs(q3-lat[3])>1) then even = false end
			lat[k],lat[k+1],lat[k+2] = q1,q2,q3
			tr += q1
			tg += q2
			tb += q3
			hash = (hash*31+q1*1048576+q2*1024+q3)%2147483647
			k += 3
		end
	end
	if even then return end
	for i=k,#lat do lat[i] = nil end
	local count = nx*ny*QUANT
	lc.kind,lc.lat,lc.nx,lc.n,lc.hash = 2,lat,nx,k-1,hash
	lc.mr,lc.mg,lc.mb = tr/count,tg/count,tb/count
end
local function bakeLattice(lc,src,tex,sx,sy,sw,sh)
	if sx%1~=0 or sy%1~=0 then return nil end
	local img = pixelsOf(src,tex)
	if not img or not img.buf or sx<0 or sy<0 or sx+sw>img.w or sy+sh>img.h then return nil end
	local regions = gradeCache[src]
	if not regions then regions = {} gradeCache[src] = regions end
	local rect = ((sx*4096+sy)*512+sw)*512+sh
	local entries = regions[rect]
	if not entries then entries = {} regions[rect] = entries end
	local e = entries[lc.hash]
	local ver = versionOf(src)
	local lat,n = lc.lat,lc.n
	if e and e.sheet.gen==e.gen and e.ver==ver and e.bias==lc.bias and #e.lattice==n then
		local same = true
		for i=1,n do
			if e.lattice[i]~=lat[i] then same = false break end
		end
		if same then return e end
	end
	-- Only sprites on screen are baked here: the urgent budget (see bakeBright).
	if spent>=curBudget().urgent then return nil end
	local t = os.clock()
	local sheet,bx,by = sheetSpace(sw,sh)
	if not sheet then return nil end
	local out = bakeBuffer(sw,sh)
	Lighting.bakeLattice(img.buf,img.w,sx,sy,sw,sh,out,lat,lc.nx,LATTICE,1/QUANT,lc.bias)
	writeSheetSprite(sheet.img.edit,bx,by,sw,sh,out)
	e = {sheet=sheet,gen=sheet.gen,x=bx,y=by,ver=ver,bias=lc.bias,lattice=table.move(lat,1,n,1,{})}
	entries[lc.hash] = e
	local list = sheet.entries
	list[#list+1] = entries
	list[#list+1] = lc.hash
	stats.sprites += 1
	local d = os.clock()-t spent += d stats.spriteTime += d
	return e
end
-- A large sprite at rest that a light crosses (a building, a tree) is lit like terrain,
-- in blocks, each baked when there is time.
local BIG, GRADE = 128, 1.5/64
local function uneven(lc)
	local wx,wy,ww,wh = lc.x,lc.y,lc.w,lc.h
	local x0,x1,y0,y1 = min(wx,wx+ww),max(wx,wx+ww),min(wy,wy+wh),max(wy,wy+wh)
	local e = lc.be
	if e and e>=eventFloor and not touched(e,x0,y0,x1,y1) then
		lc.be = epoch
		return lc.uneven
	end
	local all,n = bases()
	local m = 0
	for i=1,n do
		local l = all[i]
		if l.x0<x1 and l.x1>x0 and l.y0<y1 and l.y1>y0 then m += 1 near[m] = l end
	end
	local found = false
	if m>0 then
		local fr,fg,fb = Lighting.at(near,m,ZERO,wx,wy,true)
		for j=0,8 do
			for i=0,8 do
				local cr,cg,cb = Lighting.at(near,m,ZERO,wx+ww*i/8,wy+wh*j/8,true)
				if abs(cr-fr)>GRADE or abs(cg-fg)>GRADE or abs(cb-fb)>GRADE then found = true break end
			end
			if found then break end
		end
	end
	lc.be,lc.uneven = epoch,found
	return found
end
local function spriteImage(lc,src,tex,sx,sy,sw,sh)
	if sx%1~=0 or sy%1~=0 or sw%1~=0 or sh%1~=0 then return nil end
	local pix = pixelsOf(src,tex)
	if not pix or not pix.buf or sx<0 or sy<0 or sx+sw>pix.w or sy+sh>pix.h then return nil end
	local images = lc.images
	if not images then images = {} lc.images = images end
	local key = ((sx*16384+sy)*4096+sw)*4096+sh
	local img = images[key]
	local ver = versionOf(src)
	if img and (img.ver~=ver or img.buf~=pix.buf) then
		releaseLight(img)
		img = nil
	end
	if not img then
		local blocks = {}
		for by=0,sh-1,BLOCK do
			for bx=0,sw-1,BLOCK do
				local bw,bh = min(BLOCK,sw-bx),min(BLOCK,sh-by)
				local offset = ((sy+by)*pix.w+sx+bx)*4
				if Lighting.visible(pix.buf,pix.w,offset,bw,bh) then
					blocks[#blocks+1] = {x=bx,y=by,offset=offset,w=bw,h=bh}
				end
			end
		end
		img = {w=sw,h=sh,buf=pix.buf,pitch=pix.w,ox=sx,oy=sy,ver=ver,sprite=true,blocks=blocks}
		images[key] = img
	end
	return img
end

-- Light a sprite at rest. Returns the tint, and the sheet and position of its bake if it
-- has one.
local function restLight(lc,src,tex,sx,sy,sw,sh,r,g,b)
	local e = lc.e
	if e==epoch and lc.amb==aref and lc.cr_src==src
		and lc.cr_sx==sx and lc.cr_sy==sy and lc.cr_sw==sw and lc.cr_sh==sh
		and lc.cr_r==r and lc.cr_g==g and lc.cr_b==b
		and lc.cr_gain==gain and lc.cr_bias==bias then
		local hit = false
		if nDeltas>0 then
			local x0,y0,x1,y1 = lc.x0,lc.y0,lc.x1,lc.y1
			for i=1,nDeltas do
				local dg = deltas[i].g
				if dg.x0<x1 and dg.x1>x0 and dg.y0<y1 and dg.y1>y0 then hit = true break end
			end
		end
		if not hit then
			local a = ambient or WHITE
			if lc.cr_ar==a.r and lc.cr_ag==a.g and lc.cr_ab==a.b
				and lc.cr_ver==(src.ver or src.stamp or (src.img and src.img.rev) or 0) then
				local sh_ = lc.cr_sheet
				if not sh_ then
					return lc.cr_or,lc.cr_og,lc.cr_ob
				elseif sh_.gen==lc.cr_gen then
					sh_.used = frame
					lc.lastBake = frame
					return lc.cr_or,lc.cr_og,lc.cr_ob,sh_,lc.cr_bx,lc.cr_by
				end
			end
		end
	end
	local wx,wy,ww,wh = lc.x,lc.y,lc.w,lc.h
	local stale = e==nil or e<eventFloor
	if stale then
		nItems = 0
	else
		-- Bounds are fixed until movement invalidates lc.e.
		if e==epoch and nDeltas==0 then
			nItems = 0
		else
			stale = changes(e,lc.x0,lc.y0,lc.x1,lc.y1)
		end
		if not stale then
			lc.e = epoch
			stale = lc.sw~=sw or lc.sh~=sh or lc.gain~=gain or lc.bias~=bias or lc.amb~=aref
				or r>lc.r*1.004 or g>lc.g*1.004 or b>lc.b*1.004
		end
	end
	-- A bake waits for its turn: until then the old one shows what it lacks as a tint.
	-- It waits a few frames at most: a busy level must not keep an old light for good
	-- (lights of the level left behind, gone a frame after the sprite was first lit).
	if stale then
		if e==nil or e<eventFloor or (isLoading() and lc.kind~=2) or spent<curBudget().bake
			or frame-(lc.staleFrom or frame)>=6 then
			evaluate(lc,sw,sh,r,g,b)
			changes(lc.e,lc.x0,lc.y0,lc.x1,lc.y1)
			lc.staleFrom = nil
		elseif not lc.staleFrom then
			lc.staleFrom = frame
		end
	else
		lc.staleFrom = nil
	end
	local dr,dg,db = 0,0,0
	if nItems>0 then
		local px,py = wx+ww*.5,wy+wh*.5
		for i=1,nItems do
			local it = items[i]
			local k = Lighting.intensity(it.g,px,py)
			dr += k*it.dr
			dg += k*it.dg
			db += k*it.db
		end
	end
	local a,ref = ambient or WHITE,lc.amb
	local br,bg,bb = lc.r,lc.g,lc.b
	-- Tint can darken a resting sprite's bake but cannot brighten it.
	-- In particular, the second row of fire starts in the dim edge of
	-- the first light. Follow the actual light until the bake catches up.
	if Gfx.fastDynamicLights and max(a.r-ref.r+dr,a.g-ref.g+dg,a.b-ref.b+db)>GRADE then
		return r*max(0,a.r+lc.sr+dr),g*max(0,a.g+lc.sg+dg),b*max(0,a.b+lc.sb+db)
	end
	if lc.kind==2 then
		local entry = lc.entry
		local valid = entry and lc.esrc==src and entry.sheet.gen==entry.gen and entry.ver==versionOf(src)
		if not (valid and lc.esx==sx and lc.esy==sy) then
			local nextEntry = tryBake(bakeLattice,lc,src,tex,sx,sy,sw,sh)
			-- Adjacent atlas frames often change together. Never replace a
			-- lit shoreline with a flat tint just because this frame is busy.
			-- Retry the requested region next frame. Bound the delay so an
			-- exhausted budget cannot freeze a sprite's animation.
			local defer = not nextEntry and valid and lc.sw==sw and lc.sh==sh
				and spent>=curBudget().urgent and frame-(lc.lastBake or 0)<=2
			if not defer then
				entry = nextEntry
				lc.entry,lc.esrc,lc.esx,lc.esy = entry,src,sx,sy
			end
		end
		if entry then
			if lc.esx==sx and lc.esy==sy then lc.lastBake=frame end
			entry.sheet.used = frame
			local tr,tg,tb = min(1,r/br),min(1,g/bg),min(1,b/bb)
			if lc.mr>0 then tr *= clamp((lc.mr+(a.r-ref.r+dr)*br)/lc.mr,0,1) end
			if lc.mg>0 then tg *= clamp((lc.mg+(a.g-ref.g+dg)*bg)/lc.mg,0,1) end
			if lc.mb>0 then tb *= clamp((lc.mb+(a.b-ref.b+db)*bb)/lc.mb,0,1) end
			if nItems==0 and lc.e==epoch and lc.esx==sx and lc.esy==sy then
				lc.cr_src,lc.cr_ver,lc.cr_sx,lc.cr_sy,lc.cr_sw,lc.cr_sh = src,versionOf(src),sx,sy,sw,sh
				lc.cr_r,lc.cr_g,lc.cr_b,lc.cr_ar,lc.cr_ag,lc.cr_ab,lc.cr_gain,lc.cr_bias = r,g,b,a.r,a.g,a.b,gain,bias
				lc.cr_or,lc.cr_og,lc.cr_ob,lc.cr_sheet,lc.cr_gen,lc.cr_bx,lc.cr_by = tr,tg,tb,entry.sheet,entry.sheet.gen,entry.x,entry.y
			end
			return tr,tg,tb,entry.sheet,entry.x,entry.y
		end
	end
	local sr,sg,sb = lc.sr,lc.sg,lc.sb
	if lc.kind==2 then
		-- Light that varies across the sprite, and no bake to show it this frame: its mean
		-- is far closer than the light at the centre, which may miss a lamp at its feet.
		sr,sg,sb = if br>0 then lc.mr/br-ref.r else lc.sr,if bg>0 then lc.mg/bg-ref.g else lc.sg,if bb>0 then lc.mb/bb-ref.b else lc.sb
	end
	local lr,lg,lb = max(0,a.r+sr+dr),max(0,a.g+sg+dg),max(0,a.b+sb+db)
	-- Above 1, bake with the light that stays and tint with the rest.
	local vr,vg,vb = max(0,ref.r+sr)*br,max(0,ref.g+sg)*bg,max(0,ref.b+sb)*bb
	if vr+bias>OVER or vg+bias>OVER or vb+bias>OVER then
		local sheet,bx,by,pr,pg,pb = tryBake(bakeBright,src,tex,sx,sy,sw,sh,vr,vg,vb,bias,QUANT,false,true)
		if sheet then
			local tr = if pr>0 then clamp(r*lr/pr,0,1) else 1
			local tg = if pg>0 then clamp(g*lg/pg,0,1) else 1
			local tb = if pb>0 then clamp(b*lb/pb,0,1) else 1
			if nItems==0 and lc.e==epoch then
				lc.cr_src,lc.cr_ver,lc.cr_sx,lc.cr_sy,lc.cr_sw,lc.cr_sh = src,versionOf(src),sx,sy,sw,sh
				lc.cr_r,lc.cr_g,lc.cr_b,lc.cr_ar,lc.cr_ag,lc.cr_ab,lc.cr_gain,lc.cr_bias = r,g,b,a.r,a.g,a.b,gain,bias
				lc.cr_or,lc.cr_og,lc.cr_ob,lc.cr_sheet,lc.cr_gen,lc.cr_bx,lc.cr_by = tr,tg,tb,sheet,sheet.gen,bx,by
			end
			return tr,tg,tb,sheet,bx,by
		end
	end
	local or_,og_,ob_ = r*lr,g*lg,b*lb
	if nItems==0 and lc.e==epoch and lc.kind~=2 then
		lc.cr_src,lc.cr_ver,lc.cr_sx,lc.cr_sy,lc.cr_sw,lc.cr_sh = src,versionOf(src),sx,sy,sw,sh
		lc.cr_r,lc.cr_g,lc.cr_b,lc.cr_ar,lc.cr_ag,lc.cr_ab,lc.cr_gain,lc.cr_bias = r,g,b,a.r,a.g,a.b,gain,bias
		lc.cr_or,lc.cr_og,lc.cr_ob,lc.cr_sheet = or_,og_,ob_,nil
	end
	return or_,og_,ob_
end

-- Retain labels by texture and occurrence. A particle appearing in the
-- world should not reassign the image and all properties of every HUD glyph.
local function labelFor(index,src)
	local key = if src then src elseif group==world then false else true
	local slot=previous[key]
	if slot then
		local nextSlot=slot.nextSlot
		if nextSlot then nextSlot.tail=slot.tail end
		previous[key]=nextSlot
		slot.nextSlot,slot.tail=nil,nil
		if slot.idle then slot.label.Visible=true slot.idle=nil hidden-=1 end
	else
		slot=table.remove(free)
		if not slot then
			local label=Instance.new("ImageLabel")
			label.Name="Sprite"
			label.BackgroundTransparency=1
			label.BorderSizePixel=0
			label.AnchorPoint=center
			slot={label=label}
		else
			slot.label.Visible=true
		end
	end
	local head=current[key]
	if head then
		head.tail.nextSlot=slot
		head.tail=slot
	else
		current[key]=slot
		slot.tail=slot
	end
	Gfx._z.assign(slot)
	slot.used=frame
	return slot
end
function sticky.unstick(sprite)
	local sl = sprite._lbl
	if sl and sl.sticky and sl.used==frame-1 then
		local oldKey = sl.sticky
		sl.sticky, sl.owner, sprite._lbl = nil, nil, nil
		local phead = previous[oldKey]
		if phead then
			sl.nextSlot = phead
			sl.tail = phead.tail
			phead.tail = nil
		else
			sl.tail = sl
		end
		previous[oldKey] = sl
	end
end
emit = function(src,sx,sy,sw,sh,x,y,w,h,r,g,b,alpha,owner)
	if not src or src.tex then
		raw = true
		Gfx.quad(src,sx,sy,sw,sh,x,y,w,0,0,h,r,g,b,alpha,false)
		raw = false
		return
	end
	local img = src.img
	count += 1
	local sl = if owner then owner._lbl else nil
	local s
	if sl and sl.sticky==src and sl.used==frame-1 then
		s = sl
		local nc = sticky.nc + 1
		sticky.nc = nc
		sticky.cur[nc] = s
	else
		if sl then sticky.unstick(owner) end
		s = previous[src]
		if s then
			local nextSlot = s.nextSlot
			if nextSlot then nextSlot.tail = s.tail end
			previous[src] = nextSlot
			s.nextSlot, s.tail = nil, nil
			if s.idle then s.label.Visible = true s.idle = nil hidden -= 1 end
		else
			s = table.remove(free)
			if not s then
				local lbl = Instance.new("ImageLabel")
				lbl.Name = "Sprite"
				lbl.BackgroundTransparency = 1
				lbl.BorderSizePixel = 0
				lbl.AnchorPoint = center
				s = {label = lbl}
			else
				s.label.Visible = true
			end
		end
		if owner then
			s.owner, s.sticky = owner, src
			owner._lbl = s
			local nc = sticky.nc + 1
			sticky.nc = nc
			sticky.cur[nc] = s
		else
			local head = current[src]
			if head then
				head.tail.nextSlot = s
				head.tail = s
			else
				current[src] = s
				s.tail = s
			end
		end
	end
	local label = s.label
	Gfx._z.assign(s)
	s.used = frame
	if s.group~=group then label.Parent=group s.group=group end
	if img then img.shown = frame end
	if s.src~=src or (img and s.content~=img.content) then
		s.content = updateImage(img)
		s.assigned = frame
		if s.content then label.ImageContent = s.content else label.Image = "" src = nil end
		label.BackgroundTransparency = 1
		s.src,s.r,s.alpha,s.loaded = src,nil,nil,nil
	elseif img and img.dirty then
		updateImage(img)
	end
	if src and img then
		local edit = img.edit
		local born = edit and fresh[edit]
		if born==true then
			fresh[edit] = frame
			unready += 1
		elseif born then
			if frame-born<LATE_FRAMES then unready += 1 else fresh[edit] = nil end
		end
	end
	local cx,cy = x-ox+w*.5,y-oy+h*.5
	if w<0 then sx,sw,w = sx+sw,-sw,-w end
	if h<0 then sy,sh,h = sy+sh,-sh,-h end
	if not s.x or abs(s.x-cx)>1e-4 or abs(s.y-cy)>1e-4 then label.Position=U2(cx/width,cy/height) s.x,s.y=cx,cy end
	if not s.w or abs(s.w-w)>1e-4 or abs(s.h-h)>1e-4 then label.Size=U2(w/width,h/height) s.w,s.h=w,h end
	if s.angle~=0 then label.Rotation=0 s.angle=0 end
	if s.r~=r or s.g~=g or s.b~=b then
		local color = Color3.new(clamp(r,0,1),clamp(g,0,1),clamp(b,0,1))
		if src then label.ImageColor3=color else label.BackgroundColor3=color end
		s.r,s.g,s.b=r,g,b
	end
	if s.alpha~=alpha then
		if src then label.ImageTransparency=1-min(1,alpha) else label.BackgroundTransparency=1-min(1,alpha) end
		s.alpha=alpha
	end
	if src then
		if s.sx~=sx or s.sy~=sy then label.ImageRectOffset=V2(sx,sy) s.sx,s.sy=sx,sy end
		if s.sw~=sw or s.sh~=sh then label.ImageRectSize=V2(sw,sh) s.sw,s.sh=sw,sh end
		if s.linear~=false then label.ResampleMode=pixelated s.linear=false end
	end
end
-- A label shows its image once Roblox reports it loaded on a later frame
-- than the one that assigned it.
local function shown(slot)
	if not slot or slot.assigned==frame then return false end
	if slot.loaded then return true end
	if slot.label.IsLoaded then slot.loaded=true return true end
	return false
end
local HIDDEN = {}
local function pageReady(page)
	return shown(previous[page]) or shown(current[page])
end
local function remember(sprite,src,sx,sy,sw,sh)
	local pose = sprite._displayPose
	if not pose then pose={} sprite._displayPose=pose end
	pose.src,pose.sx,pose.sy,pose.sw,pose.sh = src,sx,sy,sw,sh
	pose.used,pose.ready = frame,frame
end
local function holding(sprite)
	local pose = sprite._displayPose
	return pose and pose.used==frame-1 and frame-pose.ready<=60 and pose
end
-- Roblox never loads the image of a label that is fully transparent or off screen, nor an
-- EditableImage of an empty one. A label bound only so that its image loads is almost
-- transparent; while the loading screen covers the view, size it larger so mobile streams
-- full-resolution mips instead of holding a low-res mip until first visible draw.
local HIDE_ALPHA, ONE_PIXEL = .01, UDim2.fromOffset(1,1)
local function bindHidden(s,label,cx,cy)
	if not s.x or abs(s.x-cx)>1e-4 or abs(s.y-cy)>1e-4 then label.Position=U2(cx/width,cy/height) s.x,s.y=cx,cy end
	local loading = isLoading()
	local tag = if loading then -2 else -1
	if s.w~=tag then label.Size=if loading then UDim2.fromOffset(128,128) else ONE_PIXEL s.w,s.h=tag,tag end
	if s.angle~=0 then label.Rotation=0 s.angle=0 end
	if s.alpha~=HIDE_ALPHA then label.ImageTransparency=1-HIDE_ALPHA s.alpha=HIDE_ALPHA end
end
function Gfx.quad(src,sx,sy,sw,sh,x,y,ux,uy,vx,vy,r,g,b,alpha,linear,mode,sprite)
	if alpha <= 0 or (ux==0 and uy==0) or (vx==0 and vy==0) then return end
	if sprite and sprite~=HIDDEN and not raw and uy==0 and vx==0 and ux>0 and vy>0 and not Gfx.watch and not Gfx.lightTrace then
		local sl = sprite._lbl
		if sl and sl.used==frame-1 and sl.fastSrc==src and sl.group==group
			and sl.fastWorldLit==worldLit and sl.fastIgnore==ignore
			and sl.fastEpoch==epoch and sl.fastGain==gain and sl.fastBias==bias
			and sl.fastAmbR==Gfx._z.ar and sl.fastAmbG==Gfx._z.ag and sl.fastAmbB==Gfx._z.ab
			and sl.fastR0==r and sl.fastG0==g and sl.fastB0==b and sl.alpha==alpha
			and sl.fastSx==sx and sl.fastSy==sy and sl.fastSw==sw and sl.fastSh==sh
			and sl.linear==linear and sl.angle==0
			and abs(sl.x-(x-ox+ux*.5))<=1e-4 and abs(sl.y-(y-oy+vy*.5))<=1e-4
			and abs(sl.w-ux)<=1e-4 and abs(sl.h-vy)<=1e-4 then
			local sk = sl.sticky
			local ok = sk and (sl.fastTex or (sk.img and not sk.img.dirty and not fresh[sk.img.edit] and sl.content==sk.img.content and sk.gen==sl.fastGen))
			if ok and worldLit and not ignore and nDeltas>0 then
				local wx0,wy0,wx1,wy1 = sl.fastWx0,sl.fastWy0,sl.fastWx1,sl.fastWy1
				for i=1,nDeltas do
					local d = deltas[i]
					if not d.dead then
						local dg = d.g
						if dg.x0<wx1 and dg.x1>wx0 and dg.y0<wy1 and dg.y1>wy0 then ok = false break end
					end
				end
			end
			if ok then
				count += 1
				local nc = sticky.nc + 1
				sticky.nc = nc
				sticky.cur[nc] = sl
				Gfx._z.assign(sl)
				sl.used = frame
				sk._stickyLoaded = frame
				if not sl.fastTex then
					sk.used = frame
					if sk.img then sk.img.shown = frame end
				end
				local lc = sprite._lc
				if lc then
					lc.seen = frame
					if lc.lastBake == frame - 1 then lc.lastBake = frame end
				end
				local pose = sprite._displayPose
				if pose then
					pose.used = frame
					if pose.baked then pose.baked = frame else pose.ready = frame end
				end
				return
			end
		end
	end
	local origSrc,origSx,origSy = src,sx,sy
	local tex = src and src.tex
	if worldLit and tex and sprite and sprite~=HIDDEN and (sw>BIG or sh>BIG) and uy==0 and vx==0
		and not raw and not ignore and not linear and (ambient or nLights>0) then
		local lc = resting(sprite,(x-ox)/zoomX,(y-oy)/zoomY,ux/zoomX,vy/zoomY)
		local img = lc and uneven(lc) and spriteImage(lc,src,tex,sx,sy,sw,sh)
		if img then
			sticky.unstick(sprite)
			drawBlocks(img,src,x,y,ux/sw,vy/sh,r,g,b,alpha)
			if not tex.pages then
				-- Keep the texture bound for when the sprite moves again.
				raw = true
				Gfx.quad(src,sx,sy,sw,sh,x,y,ux,uy,vx,vy,1,1,1,alpha,linear,mode,HIDDEN)
				raw = false
			end
			return
		end
	end
	if tex and tex.pages then
		-- Split the region in source space, then apply the same affine basis
		-- to each page fragment. Mirroring and rotation still share one pivot.
		-- A sprite changes pages as a unit: until every page of the new
		-- frame has loaded, bind them hidden and keep the previous frame.
		local pw = tex.pageWidth
		local pass = if sprite and sprite~=HIDDEN then 1 else 2
		while pass<=2 do
			local ready = true
			for py=math.max(0,math.floor(sy/1024)*1024),math.min(tex.h,sy+sh)-1,1024 do
				local top,bottom = max(sy,py),min(sy+sh,py+1024,tex.h)
				local v,dv = (top-sy)/sh,(bottom-top)/sh
				for px=math.max(0,math.floor(sx/pw)*pw),math.min(tex.w,sx+sw)-1,pw do
					local left,right = max(sx,px),min(sx+sw,px+pw,tex.w)
					local u,du = (left-sx)/sw,(right-left)/sw
					local id = py*tex.w+px
					local page = tex.pages[id]
					if not page then
						local w,h = min(pw,tex.w-px),min(1024,tex.h-py)
						page = {w=w,h=h,tex={uri=pageUri(tex,px,py),base=tex,bx=px,by=py,w=w,h=h}}
						tex.pages[id] = page
					end
					-- The published map uses an empty URI for transparent pages.
					-- They need no label and will never report IsLoaded.
					if page.tex.uri=="" then continue end
					if pass==1 then
						if not pageReady(page) then ready=false end
					elseif sprite~=HIDDEN then
						Gfx.quad(page,left-px,top-py,right-left,bottom-top,x+ux*u+vx*v,y+uy*u+vy*v,
							ux*du,uy*du,vx*dv,vy*dv,r,g,b,alpha,linear,mode)
					elseif not pageReady(page) then
						Gfx.quad(page,left-px,top-py,right-left,bottom-top,x+ux*u+vx*v,y+uy*u+vy*v,
							ux*du,uy*du,vx*dv,vy*dv,r,g,b,alpha,linear,mode,HIDDEN)
					end
				end
			end
			if pass==1 then
				local pose = not ready and holding(sprite)
				if pose then
					pose.used = frame
					Gfx.quad(pose.src,pose.sx,pose.sy,pose.sw,pose.sh,x,y,ux,uy,vx,vy,r,g,b,alpha,linear,mode)
					return Gfx.quad(src,sx,sy,sw,sh,x,y,ux,uy,vx,vy,r,g,b,alpha,linear,mode,HIDDEN)
				end
				-- Remember only complete frames. A first appearance draws
				-- whatever has loaded.
				if ready then remember(sprite,src,sx,sy,sw,sh) end
			end
			pass += 1
		end
		return
	end
	if tex and tex.uri=="" then return end
	if not raw and src and src.tile and sw==src.img.w and sh==src.img.h and sw%BLOCK==0 and sh%BLOCK==0
		and uy==0 and vx==0 and ux>0 and vy>0 and not linear and (sw>BLOCK or sh>BLOCK) then
		return drawBlocks(src.img,src,x,y,ux/sw,vy/sh,r,g,b,alpha)
	end
	-- Until the label of an image that replaced another (Gfx.succeed) has loaded, the image it
	-- replaced is drawn underneath as it was last drawn. (A label hidden by its transparency
	-- never loads an EditableImage, so the new one is drawn as usual on top.)
	local img = not tex and src and src.img
	if img and sprite~=HIDDEN then
		local q = img.pose
		if not q then q = {} img.pose = q end
		q.frame,q.src,q.sx,q.sy,q.sw,q.sh,q.x,q.y,q.ux,q.uy,q.vx,q.vy = frame,src,sx,sy,sw,sh,x,y,ux,uy,vx,vy
		q.r,q.g,q.b,q.alpha,q.linear,q.mode = r,g,b,alpha,linear,mode
		local pred = img.pred
		if pred then
			local p = pred.pose
			if not img.ready and retiring[pred] and frame-pred.retired<=10 and p and p.frame>=frame-1 then
				pred.standin = frame
				Gfx.quad(p.src,p.sx,p.sy,p.sw,p.sh,p.x,p.y,p.ux,p.uy,p.vx,p.vy,p.r,p.g,p.b,p.alpha,p.linear,p.mode)
			else
				img.pred = nil
			end
		end
	end
	-- Studio diagnostics: Gfx.watch = {match=pattern, log={}} records how matching sprites are bound
	local watch = Gfx.watch
	local watched = watch and (tex and (watch.match == "*" or string.find(tostring(tex.path), watch.match, 1, true)) and tex.path
		or src and src.img and src.img.watch and "mesh/" .. src.img.watch)
	-- Light and the viewport adjustment. A sprite at rest in the world keeps its share of
	-- the lights that do not change; anything else takes the light at its centre.
	local stickyOwner = if sprite~=HIDDEN then sprite else nil
	local cx,cy = x-ox+(ux+vx)*.5,y-oy+(uy+vy)*.5
	local r0,g0,b0 = r,g,b
	local add = 0
	-- Studio diagnostics: Gfx.lightTrace = {nodes={[node]=name}, log={}} records how the
	-- given sprites are lit in each frame.
	local trace = Gfx.lightTrace
	local traced = trace and not raw and sprite and trace.nodes[sprite]
	local path = "tint"
	if traced then Gfx.bakeFail = nil end
	if not raw then
		local lit = not ignore and (ambient or nLights>0)
		r,g,b,add = r*gain,g*gain,b*gain,bias
		local sheet,bx,by = nil,0,0
		if lit then
			local lc = nil
			if worldLit and src and sprite and sprite~=HIDDEN then
				if uy==0 and vx==0 then
					lc = resting(sprite,(x-ox)/zoomX,(y-oy)/zoomY,ux/zoomX,vy/zoomY)
				elseif abs(uy)<=abs(ux)*.3 and abs(vx)<=abs(vy)*.3 then
					-- Tilted a little about the middle of its base (plants in the wind): lit as
					-- it stands upright, so that it keeps its light as it sways.
					local w = if ux<0 then -sqrt(ux*ux+uy*uy) else sqrt(ux*ux+uy*uy)
					local h = if vy<0 then -sqrt(vx*vx+vy*vy) else sqrt(vx*vx+vy*vy)
					local baseX,baseY = x+ux*.5+vx,y+uy*.5+vy
					lc = resting(sprite,(baseX-w*.5-ox)/zoomX,(baseY-h-oy)/zoomY,w/zoomX,h/zoomY)
				end
			end
			if lc then
				r,g,b,sheet,bx,by = restLight(lc,src,tex,sx,sy,sw,sh,r,g,b)
				-- a baked rest light holds the viewport offset too
				if sheet then add = 0 end
				if traced then path = if sheet then "rest-baked" else "rest:"..tostring(Gfx.bakeFail) end
			else
				local cr,cg,cb = Lighting.at(lights,nLights,ambient,cx+ox,cy+oy)
				r,g,b = r*cr,g*cg,b*cb
			end
		end
		-- The default contrast (gain 1.05, offset -.025) alone stays below the
		-- threshold, so ordinary sprites keep the cheap tint. Light on something that
		-- moves changes all the time: bake it in coarse steps.
		local bright = false
		local moveOver = if Gfx.fastDynamicLights then 1.15 else OVER
		if src and not sheet and (r+add>moveOver or g+add>moveOver or b+add>moveOver) then
			sheet,bx,by = tryBake(bakeBright,src,tex,sx,sy,sw,sh,r,g,b,add,if worldLit and lit then (if Gfx.fastDynamicLights then 8 else 16) else QUANT,worldLit and lit,
				sprite~=nil and sprite~=HIDDEN)
			bright = sheet~=nil
			if traced then path = if bright then "bake"..(if Gfx.bakeFail then "~"..Gfx.bakeFail else "") else "clamped:"..tostring(Gfx.bakeFail) end
			if sheet and worldLit and lit then sheet = sheet.dynamic end
		end
		-- A tilted part of a texture would show the edges of its neighbours there: draw
		-- it from a copy with a clear border instead, tinted as before.
		if src and tex and not sheet and (uy~=0 or vx~=0) and (sw<tex.w or sh<tex.h) then
			local pb = if sprite and sprite~=HIDDEN then sprite._padBake else nil
			if pb and pb.src==src and pb.sx==sx and pb.sy==sy and pb.sw==sw and pb.sh==sh and pb.sheet.gen==pb.gen then
				sheet,bx,by = pb.sheet,pb.bx,pb.by
				sheet.used = frame
			else
				sheet,bx,by = tryBake(bakeBright,src,tex,sx,sy,sw,sh,1,1,1,0,QUANT,false,sprite~=nil and sprite~=HIDDEN)
				if sheet and sprite and sprite~=HIDDEN then
					sprite._padBake = {src=src,sx=sx,sy=sy,sw=sw,sh=sh,sheet=sheet,gen=sheet.gen,bx=bx,by=by}
				end
			end
		end
		if sheet and worldLit and lit then
			-- A flash can push a whole level over the tint limit together.
			-- Warm each new label while showing the previous bake or the
			-- original image with clamped tint. A fresh sheet needs GPU time too.
			local born = fresh[sheet.img.edit]
			-- A sheet that showed this sprite last frame is already on the GPU: a new
			-- entry in it shows at once, so nothing to warm.
			local last = sprite and sprite~=HIDDEN and holding(sprite)
			local same = last and last.baked==frame-1 and last.sheet==sheet and sheet.gen==last.gen
			if not same and ((born and (born==true or frame-born<LATE_FRAMES)) or not (shown(previous[sheet]) or sheet._stickyLoaded==frame-1)) then
				local pose = last
				local keep = pose and pose.baked==frame-1 and pose.sheet~=sheet and pose.sw==sw and pose.sh==sh
					and pose.sheet.gen==pose.gen and (shown(previous[pose.sheet]) or pose.sheet._stickyLoaded==frame-1)
				if keep or (bright and (shown(previous[src]) or src._stickyLoaded==frame-1)) then
					if born==true then fresh[sheet.img.edit] = frame end
					raw = true
					Gfx.quad(sheet,bx,by,sw,sh,x,y,ux,uy,vx,vy,1,1,1,alpha,linear,mode,HIDDEN)
					raw = false
					if keep then
						sheet,bx,by = pose.sheet,pose.bx,pose.by
						r,g,b,add = 1,1,1,0
					else
						sheet = nil
					end
					if traced then path ..= if keep then "/held" else "/clamped-fresh" end
				end
			end
		end
		if sheet then
			if bright then r,g,b,add = 1,1,1,0 end
			if sprite and sprite~=HIDDEN then
				remember(sprite,src,sx,sy,sw,sh)
				local pose = sprite._displayPose
				pose.sheet,pose.gen,pose.bx,pose.by,pose.baked = sheet,sheet.gen,bx,by,frame
			end
			src,tex,sx,sy = sheet,nil,bx,by
			sprite = nil
		end
	end
	r,g,b = r+add,g+add,b+add
	if traced then
		local log = trace.log
		log[#log+1] = string.format("%d %s %s %.3f %.3f %.3f", frame, traced, path, r, g, b)
	end
	count += 1
	local s
	do
		local key = if src then src elseif group==world then false else true
		local sl = if stickyOwner and src then stickyOwner._lbl else nil
		if sl and sl.sticky==src and sl.used==frame-1 then
			s = sl
			local nc = sticky.nc + 1
			sticky.nc = nc
			sticky.cur[nc] = s
			src._stickyLoaded = frame
			if not watched and uy==0 and vx==0 and ux>0 and vy>0 and s.group==group
				and s.r==r and s.g==g and s.b==b and s.alpha==alpha and s.angle==0
				and s.sx==sx and s.sy==sy and s.sw==sw and s.sh==sh and s.linear==linear
				and s.x and s.w and abs(s.x-cx)<=1e-4 and abs(s.y-cy)<=1e-4 and abs(s.w-ux)<=1e-4 and abs(s.h-vy)<=1e-4
				and (tex or (src.img and not src.img.dirty and not fresh[src.img.edit] and s.content==src.img.content)) then
				Gfx._z.assign(s)
				s.used = frame
				if not tex and src.img then src.img.shown = frame end
				if sprite and tex then
					local pose = sprite._displayPose
					if pose then
						pose.src,pose.sx,pose.sy,pose.sw,pose.sh,pose.used,pose.ready = src,sx,sy,sw,sh,frame,frame
					else
						sprite._displayPose = {src=src,sx=sx,sy=sy,sw=sw,sh=sh,used=frame,ready=frame}
					end
				end
				local flc = stickyOwner and stickyOwner._lc
				local canFast = (worldLit or nLights==0) and not raw and (not tex or (s.loaded and sw<=BIG and sh<=BIG and r<=1.01 and g<=1.01 and b<=1.01)) and (not origSrc or not origSrc.tile) and not (flc and flc.entry and (flc.esx~=origSx or flc.esy~=origSy))
					-- Only a sprite whose light is up to date may skip lighting next frame.
					and not (flc and (flc.staleFrom or flc.e~=epoch or flc.rest<flc.need))
				if canFast and worldLit and not ignore then
					local fwx,fwy = (x-ox)/zoomX,(y-oy)/zoomY
					local fwx1,fwy1 = fwx+ux/zoomX,fwy+vy/zoomY
					for i=1,nDeltas do
						local d = deltas[i]
						if not d.dead then
							local dg = d.g
							if dg.x0<fwx1 and dg.x1>fwx and dg.y0<fwy1 and dg.y1>fwy then canFast = false break end
						end
					end
					if canFast then
						s.fastWx0,s.fastWy0,s.fastWx1,s.fastWy1 = fwx,fwy,fwx1,fwy1
					end
				end
				if canFast then
					s.fastSrc,s.fastSx,s.fastSy,s.fastSw,s.fastSh = origSrc,origSx,origSy,sw,sh
					s.fastR0,s.fastG0,s.fastB0 = r0,g0,b0
					s.fastWorldLit,s.fastIgnore,s.fastEpoch = worldLit,ignore,epoch
					s.fastGain,s.fastBias = gain,bias
					s.fastAmbR,s.fastAmbG,s.fastAmbB = Gfx._z.ar,Gfx._z.ag,Gfx._z.ab
					s.fastTex,s.fastGen = tex~=nil,src.gen
				else
					s.fastSrc = nil
				end
				return
			end
		else
			if sl then sticky.unstick(stickyOwner) end
			s = previous[key]
			if s then
				local nextSlot = s.nextSlot
				if nextSlot then nextSlot.tail = s.tail end
				previous[key] = nextSlot
				s.nextSlot, s.tail = nil, nil
				if s.idle then s.label.Visible = true s.idle = nil hidden -= 1 end
			else
				s = table.remove(free)
				if not s then
					local lbl = Instance.new("ImageLabel")
					lbl.Name = "Sprite"
					lbl.BackgroundTransparency = 1
					lbl.BorderSizePixel = 0
					lbl.AnchorPoint = center
					s = {label = lbl}
				else
					s.label.Visible = true
				end
			end
			if stickyOwner and src and s.src==src and (not tex or s.loaded) then
				if sl and sl.owner==stickyOwner then sl.owner = nil end
				s.owner, s.sticky = stickyOwner, src
				stickyOwner._lbl = s
				local nc = sticky.nc + 1
				sticky.nc = nc
				sticky.cur[nc] = s
				src._stickyLoaded = frame
			else
				local head = current[key]
				if head then
					head.tail.nextSlot = s
					head.tail = s
				else
					current[key] = s
					s.tail = s
				end
			end
		end
		Gfx._z.assign(s)
		s.used = frame
		s.fastSrc = nil
	end
	if watched then
		local rebind = s.src~=src or (src and src.img and s.content~=src.img.content)
		local counts = watch.counts
		if counts then
			-- summary: draws and blank rebinds (an unloaded label shows nothing this frame) per image
			local c = counts[watched]
			if not c then c = {0,0} counts[watched] = c end
			c[1] += 1
			-- (a sprite with an earlier frame keeps showing that one while the new image loads)
			if rebind and sprite~=HIDDEN and not s.label.IsLoaded and not (sprite and tex and holding(sprite))
				and not (img and img.pred and img.pred.standin==frame) then c[2] += 1 end
		else
			local log = watch.log
			log[#log+1] = string.format("%d %s %s%s%s%s", frame, string.match(watched, "[^/]+$") or "?", if tex then "T" else "B",
				if rebind then " rebind" else "",
				if s.label.IsLoaded then "" else " unloaded", if sprite==HIDDEN then " hidden" else "")
		end
	end
	local label = s.label
	if s.group~=group then label.Parent=group s.group=group end
	if src and not tex and src.img then src.img.shown = frame end
	if s.src~=src or (src and src.img and s.content~=src.img.content) then
		if src then
			if tex then
				label.Image = tex.uri
				s.assigned = frame
			else
				s.content = updateImage(src.img)
				s.assigned = frame
				if s.content then label.ImageContent = s.content else label.Image = "" src = nil end
			end
			label.BackgroundTransparency = 1
		else
			label.Image=""
		end
		s.src,s.r,s.alpha,s.loaded = src,nil,nil,nil
	elseif src and src.img and src.img.dirty then updateImage(src.img) end
	if src and sprite~=HIDDEN then
		if tex then
			if not s.loaded then
				if label.IsLoaded then s.loaded=true elseif not (sprite and holding(sprite)) then unready += 1 end
			end
		else
			local edit = src.img and src.img.edit
			local born = edit and fresh[edit]
			if born==true then
				fresh[edit] = frame
				unready += 1
			elseif born then
				if frame-born<LATE_FRAMES then unready += 1 else fresh[edit] = nil end
			end
		end
	end

	if img and not img.ready and img.pred and shown(s) then img.ready = true end
	if sprite==HIDDEN then
		-- Bound only so that the image loads.
		bindHidden(s,label,cx,cy)
		return
	end
	if sprite and tex then
		if s.loaded and s.assigned~=frame then
			local pose = sprite._displayPose
			if pose then
				pose.src,pose.sx,pose.sy,pose.sw,pose.sh,pose.used,pose.ready = src,sx,sy,sw,sh,frame,frame
			else
				sprite._displayPose = {src=src,sx=sx,sy=sy,sw=sw,sh=sh,used=frame,ready=frame}
			end
		else
			local pose = holding(sprite)
			if shown(s) then
				remember(sprite,src,sx,sy,sw,sh)
			elseif pose and pose.baked==frame-1 and pose.sheet.gen==pose.gen then
				-- The sprite was drawn from its bake until now. Keep that on screen
				-- while the label of its texture loads.
				bindHidden(s,label,cx,cy)
				pose.used,pose.baked=frame,frame
				raw=true
				Gfx.quad(pose.sheet,pose.bx,pose.by,pose.sw,pose.sh,x,y,ux,uy,vx,vy,1,1,1,alpha,linear,mode)
				raw=false
				return
			elseif pose and pose.src~=src then
				-- Keep the new label bound while it loads. Draw the last
				-- complete frame at the sprite's current position meanwhile.
				bindHidden(s,label,cx,cy)
				pose.used=frame
				return Gfx.quad(pose.src,pose.sx,pose.sy,pose.sw,pose.sh,x,y,ux,uy,vx,vy,r0,g0,b0,alpha,linear,mode)
			end
		end
	end
	local w,h,angle
	if uy==0 and vx==0 then
		w,h,angle = abs(ux),abs(vy),0
		if ux<0 then sx,sw = sx+sw,-sw end
		if vy<0 then sy,sh = sy+sh,-sh end
	else
		w,h,angle = sqrt(ux*ux+uy*uy),sqrt(vx*vx+vy*vy),deg(atan2(uy,ux))
		if ux*vy-uy*vx<0 then sy,sh = sy+sh,-sh end
	end
	if not s.x or abs(s.x-cx)>1e-4 or abs(s.y-cy)>1e-4 then label.Position=U2(cx/width,cy/height) s.x,s.y=cx,cy end
	if not s.w or abs(s.w-w)>1e-4 or abs(s.h-h)>1e-4 then label.Size=U2(w/width,h/height) s.w,s.h=w,h end
	if s.angle~=angle then label.Rotation=angle s.angle=angle end
	if s.r~=r or s.g~=g or s.b~=b then
		local color = Color3.new(clamp(r,0,1),clamp(g,0,1),clamp(b,0,1))
		if src then label.ImageColor3=color else label.BackgroundColor3=color end
		s.r,s.g,s.b=r,g,b
	end
	if s.alpha~=alpha then
		if src then label.ImageTransparency=1-min(1,alpha) else label.BackgroundTransparency=1-min(1,alpha) end
		s.alpha=alpha
	end
	if src then
		if s.sx~=sx or s.sy~=sy then label.ImageRectOffset=V2(sx,sy) s.sx,s.sy=sx,sy end
		if s.sw~=sw or s.sh~=sh then label.ImageRectSize=V2(sw,sh) s.sw,s.sh=sw,sh end
		if s.linear~=linear then label.ResampleMode=if linear then smooth else pixelated s.linear=linear end
	end
end
-- A label draws its texture only a few frames after it is bound to it, even when the
-- texture has been fetched: the first draw of a sprite would show nothing. Bind each texture
-- of the level to labels of its own (two: effects come in pairs), hidden, under the loading
-- screen. A label that has loaded stays bound and is used by the first draws of its texture.
local WARM_AT_ONCE, WARM_TRIES, WARM_COPIES = 64, 10, 2
function Gfx.warmTextures(sources)
	local expanded = {}
	for _, src in sources do
		local tex = src and src.tex
		if tex and tex.pages then
			for py = 0, tex.h - 1, 1024 do
				for px = 0, tex.w - 1, tex.pageWidth do
					local page = Gfx.texturePage(src, px, py)
					if page then expanded[#expanded+1] = page end
				end
			end
		elseif src then
			expanded[#expanded+1] = src
		end
	end
	warmList, warmNext = expanded, 1
end
local function chain(slot)
	local n,loaded = 0,0
	while slot do
		n += 1
		if slot.label.IsLoaded then loaded += 1 end
		slot = slot.nextSlot
	end
	return n,loaded
end
-- The game's viewport has another size: every label is a fraction of it, and goes elsewhere.
function Gfx.resize(img,w,h)
	width,height = w,h
	img.w,img.h = w,h
	cameraX,cameraY = nil,nil
	local function forget(slot)
		while slot do
			slot.x,slot.w = nil,nil
			slot = slot.nextSlot
		end
	end
	for _,slots in {previous,current} do
		for _,slot in slots do forget(slot) end
	end
	for _,slots in {free,sticky.prev,sticky.cur} do
		for _,slot in slots do slot.x,slot.w = nil,nil end
	end
	Gfx._resizeScreen()
end
-- Runs once everything of the frame is drawn, so it takes only labels that nothing drew:
-- those it bound before (drawn again until they load) and new ones.
warmStep = function()
	if not canvas then return end
	local loading = isLoading()
	local maxActive = if loading then WARM_AT_ONCE else 4
	local t0 = os.clock()
	while #warmActive<maxActive and warmList[warmNext] do
		local src = warmList[warmNext]
		warmNext += 1
		local _,used = chain(current[src])
		local _,spare = chain(previous[src])
		if used+spare<WARM_COPIES then warmActive[#warmActive+1] = {src,0} end
		if not loading and os.clock()-t0 >= .0003 then break end
	end
	local g,x0,y0 = group,ox,oy
	group,ox,oy,raw = canvas,0,0,true
	local n,kept = #warmActive,0
	for i=1,n do
		local e = warmActive[i]
		if not loading and os.clock()-t0 >= .0004 then
			kept += 1
			warmActive[kept] = e
			continue
		end
		local src = e[1]
		local _,used = chain(current[src])
		local spare,spareLoaded = chain(previous[src])
		if used+spareLoaded<WARM_COPIES and e[2]<WARM_TRIES then
			for _=1,max(spare,WARM_COPIES-used) do
				Gfx.quad(src,0,0,src.w or src.tex.w,src.h or src.tex.h,width*.5,height*.5,1,0,0,1,1,1,1,1,false,nil,HIDDEN)
			end
			e[2] += 1
			kept += 1
			warmActive[kept] = e
		end
	end
	for i=kept+1,n do warmActive[i] = nil end
	group,ox,oy,raw = g,x0,y0,false
end
-- Roblox draws a label blank for a frame after its image changes, even when
-- the texture is cached. Never rebind a label that may be needed again soon:
-- keep every label of a texture bound and hidden until RETAIN_LABELS hidden
-- labels exist, then release the least recently used ones.
local RETAIN_LABELS = 800
local function release(slot)
	slot.label.Image=""
	slot.label.Parent=nil
	slot.group=nil
	slot.src,slot.r,slot.alpha,slot.content,slot.idle,slot.assigned,slot.loaded=nil,nil,nil,nil,nil,nil,nil
	free[#free+1]=slot
end
-- Have every page of light on the GPU before the first level needs them, and warm
-- the pages and sheets made later too.
-- How many things drawn in the last finished frame were not yet showing as they should.
function Gfx.unready()
	return stats.unready
end
-- Whether the last n finished frames all showed as they should.
function Gfx.settled(n)
	return calm>=n
end
-- Start counting again: what is about to be drawn has not been seen yet.
function Gfx.unsettle()
	calm = 0
	loadUntil = frame + 45
end
function Gfx.endLoading()
	loadUntil = 0
end
function Gfx.prewarm()
	warming = true
	if Gfx.fastDynamicLights and #pages==0 and addPage(true) then
		-- Load the labels too. Rebinding a label during a fade can draw
		-- nothing for a frame even though the page itself is ready.
		Gfx.lights(nil,{},0,false,0,0)
		for _,slot in changing do
			emit(slot.page,slot.x,slot.y,1,1,0,0,1,1,1,1,1,HIDE_ALPHA)
		end
		Gfx.present()
	end
-- Prewarm sprite bake sheets at startup so gameplay never stalls on CreateEditableImage.
	while #sheets<SHEETS do
		local edit = newEdit(SHEET,SHEET,"sheets")
		if not edit then break end
		warm(edit,SHEET,SHEET)
		local img = {edit=edit,content=Content.fromObject(edit)}
		sheets[#sheets+1] = {img=img,gen=0,used=-1000,x=0,y=0,row=0,entries={},dynamic={img=img,gen=0}}
	end
	while #pages<MAX_PAGES and addPage() do end
end
function Gfx.present()
	if warmActive[1] or warmList[warmNext] then warmStep() end
	Gfx.lightStates.queue.bake()
	bakeQueued()
	do
		local ps, cs, np, nc = sticky.prev, sticky.cur, sticky.np, sticky.nc
		for i = 1, np do
			local slot = ps[i]
			ps[i] = nil
			if slot.sticky and slot.used ~= frame then
				local ow = slot.owner
				if ow and ow._lbl == slot then ow._lbl = nil end
				slot.owner = nil
				local skey = slot.sticky
				slot.sticky = nil
				if type(skey) ~= "table" or not skey.dead then
					slot.label.Visible = false
					slot.idle = true
					hidden += 1
					local head = current[skey]
					if head then
						head.tail.nextSlot = slot
						head.tail = slot
					else
						current[skey] = slot
						slot.tail = slot
					end
				else
					slot.label.Visible = false
					release(slot)
				end
			end
		end
		sticky.prev, sticky.cur, sticky.np, sticky.nc = cs, ps, nc, 0
	end
	for key,first in previous do
		-- Unused slots of this key. Append them after any slots this frame
		-- used, so the next frame reuses the same labels first.
		if type(key)~="table" or not key.dead then
			-- Active slots are always ahead of already-idle slots; mark only the newly
			-- unused prefix idle, then splice the entire chain in O(1).
			local slot=first
			while slot and not slot.idle do
				slot.label.Visible=false
				slot.idle=true
				hidden+=1
				slot=slot.nextSlot
			end
			local tail=first.tail or first
			first.tail=nil
			local head=current[key]
			if head then
				head.tail.nextSlot=first
				head.tail=tail
			else
				current[key]=first
				first.tail=tail
			end
		else
			local slot=first
			while slot do
				local nextSlot=slot.nextSlot
				slot.nextSlot,slot.tail=nil,nil
				if slot.idle then hidden-=1 end
				slot.label.Visible=false
				release(slot)
				slot=nextSlot
			end
		end
	end
	table.clear(previous)
	previous,current=current,previous
	if hidden>RETAIN_LABELS then
		-- Release the hidden labels unused for longest.
		local list={}
		for _,head in previous do
			local slot=head
			while slot do
				if slot.idle then list[#list+1]=slot end
				slot=slot.nextSlot
			end
		end
		table.sort(list,function(a,b) return a.used<b.used end)
		local drop={}
		local cap = min(24, hidden-RETAIN_LABELS*3//4)
		for i=1,cap do drop[list[i]]=true end
		for key,head in previous do
			local first,last=nil,nil
			local slot=head
			while slot do
				local nextSlot=slot.nextSlot
				slot.nextSlot=nil
				if drop[slot] then
					hidden-=1
					release(slot)
				else
					if last then last.nextSlot=slot else first=slot end
					last=slot
				end
				slot=nextSlot
			end
			if first then first.tail=last previous[key]=first else previous[key]=nil end
		end
	end
end
-- Bind every page under the opaque startup screen. Reuse these exact labels
-- on the first real frame: even cached images take a render to bind.
function Gfx.primeImages(sources)
	Gfx.lights(nil,{},0,false,0,0)
	for _,src in sources do
		Gfx.quad(src,0,0,src.w,src.h,0,0,64,0,0,16,1,1,1,1,false)
	end
	local labels={}
	for _,slot in current do table.insert(labels,slot.label) end
	Gfx.present()
	return labels
end
local function source(img)
	if not img.source then img.source = {img=img} end
	return img.source
end
function Gfx.write(dst,...)
	dst.dirty=true
	dst.rev=(dst.rev or 0)+1
	Soft.write(dst,...)
end
function Gfx.blit(dst,img,x,y,mode)
	if not dst.screen then dst.dirty=true dst.rev=(dst.rev or 0)+1 return Soft.blit(dst,img,x,y,mode) end
	Gfx.quad(source(img),0,0,img.w,img.h,x,y,img.w,0,0,img.h,1,1,1,1,false,mode)
end
function Gfx.blitPart(dst,img,sx,sy,w,h,x,y,mode)
	if not dst.screen then dst.dirty=true dst.rev=(dst.rev or 0)+1 return Soft.blitPart(dst,img,sx,sy,w,h,x,y,mode) end
	Gfx.quad(source(img),sx,sy,w,h,x,y,w,0,0,h,1,1,1,1,false,mode)
end
function Gfx.blitAffine(dst,img,a,b,c,d,x,y,mode,linear,...)
	if not dst.screen then dst.dirty=true dst.rev=(dst.rev or 0)+1 return Soft.blitAffine(dst,img,a,b,c,d,x,y,mode,linear,...) end
	Gfx.quad(source(img),0,0,img.w,img.h,x,y,a*img.w,b*img.w,c*img.h,d*img.h,1,1,1,1,linear,mode)
end
return Gfx
