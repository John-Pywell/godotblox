--!nonstrict
-- Pictures that scripts draw, on a flat rectangle in the 3D world: the part of the driver of the 3D
-- stage (World.luau) that engine/render3d/Panels.luau uses. An unseen part carries a SurfaceGui with
-- the picture as an EditableImage, which costs nothing while nobody writes to it.
--
--     Panels.add(driver, options)      options: {part() -> an unseen part, home(part, view),
--                                      content(image) -> Content or nil, of an image of Display.luau}
--
-- A SurfaceGui cannot add its light to what is behind it (blend_mode "add" shows as "mix").

local Platform = require("../engine/core/Platform")

local Panels = {}

local BIGGEST = 1024 -- pixels along a side of an EditableImage
local BRIGHTEST = 1000 -- SurfaceGui.Brightness

local abs, max, min, clamp = math.abs, math.max, math.min, math.clamp

local function rgb(v): Color3
	return Color3.new(clamp(v.x, 0, 1), clamp(v.y, 0, 1), clamp(v.z, 0, 1))
end

function Panels.add(driver, options)
	local held = setmetatable({}, { __mode = "k" }) -- part -> {front, behind, region, w, h, content}
	local warned = false

	-- One side of a panel. The Back of a part is where its `back` axis points.
	local function side(part, face)
		local gui = Instance.new("SurfaceGui")
		gui.Face = face
		gui.Active = false
		gui.ClipsDescendants = true
		gui.MaxDistance = 0 -- (no limit)
		gui.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
		local label = Instance.new("ImageLabel")
		label.Size = UDim2.fromScale(1, 1)
		label.BorderSizePixel = 0
		label.BackgroundColor3 = Color3.new(0, 0, 0)
		label.BackgroundTransparency = 1
		label.Parent = gui
		gui.Parent = part
		return { gui = gui, label = label }
	end

	-- Which pixels a side shows; one seen from behind is mirrored.
	local function crop(one, panel, mirrored: boolean)
		local r, w, h = panel.region, panel.w, panel.h
		local u, across = r[1], r[3]
		if mirrored then
			u, across = u + across, -across
		end
		one.label.ImageRectOffset = Vector2.new(u * w, r[2] * h)
		one.label.ImageRectSize = Vector2.new(across * w, r[4] * h)
		one.gui.CanvasSize = Vector2.new(max(abs(across) * w, 1), max(r[4] * h, 1))
	end

	local function refresh(panel)
		if panel.w and panel.region then
			crop(panel.front, panel, false)
			if panel.behind then
				crop(panel.behind, panel, true)
			end
		end
	end

	function driver.panel(view)
		local part = options.part()
		held[part] = { front = side(part, Enum.NormalId.Back) }
		options.home(part, view)
		return part
	end

	local function wear(one, look, alpha: number, glows)
		local gui, label = one.gui, one.label
		local energy = if glows then min(look.glowEnergy, BRIGHTEST) else 0
		if glows == "too" then
			-- A gui shows its picture times Brightness * (1 - LightInfluence + LightInfluence * light):
			-- here energy + light.
			gui.Brightness = 1 + energy
			gui.LightInfluence = if look.unshaded then 0 else 1 / (1 + energy)
		else
			gui.Brightness = if glows then energy else 1
			gui.LightInfluence = if glows or look.unshaded then 0 else 1
		end
		label.ImageColor3 = rgb(if glows == true then look.glow else look.color)
		label.ImageTransparency = 1 - alpha
		-- (an opaque surface shows black where nothing was drawn)
		label.BackgroundTransparency = if look.mode == "solid" and glows ~= true then 0 else 1
		label.ResampleMode = if look.nearest then Enum.ResamplerMode.Pixelated else Enum.ResamplerMode.Default
	end

	function driver.panelLook(part, look, alpha: number, region, glows)
		local panel = held[part]
		panel.region = region
		if look.doubleSided and panel.behind == nil then
			panel.behind = side(part, Enum.NormalId.Front)
			panel.behind.label.ImageContent = panel.content or panel.behind.label.ImageContent
		elseif panel.behind and not look.doubleSided then
			panel.behind.gui:Destroy()
			panel.behind = nil
		end
		wear(panel.front, look, alpha, glows)
		if panel.behind then
			wear(panel.behind, look, alpha, glows)
		end
		refresh(panel)
	end

	function driver.picture(part, image, w: number, h: number)
		if w > BIGGEST or h > BIGGEST then
			if not warned then
				warned = true
				Platform.warn(`World: a picture of {w} x {h} on a surface is too big (at most {BIGGEST} x {BIGGEST})`)
			end
			return
		end
		local panel = held[part]
		local content = options.content(image)
		if content == nil then
			return -- no memory left for one
		end
		panel.w, panel.h = w, h
		if panel.content ~= content then
			panel.content = content
			panel.front.label.ImageContent = content
			if panel.behind then
				panel.behind.label.ImageContent = content
			end
		end
		refresh(panel)
	end
end

return Panels
