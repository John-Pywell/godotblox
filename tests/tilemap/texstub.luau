--!nonstrict
-- Test-only texture loader: the headless build has no image decoder. Registers a "png" handler that
-- reads the image size from the PNG header of the original asset (game project, read only) and
-- returns a minimal texture object with get_size() / get_width() / get_height().
local fs = require("@lune/fs")

local TexStub = {}

local function pngSize(bytes: string): (number?, number?)
	if #bytes < 24 or string.sub(bytes, 2, 4) ~= "PNG" then
		return nil, nil
	end
	return string.unpack(">I4I4", bytes, 17)
end

function TexStub.make(path: string, w: number, h: number)
	local size = vector.create(w, h, 0)
	local image = {
		get_size = function()
			return size
		end,
		get_width = function()
			return w
		end,
		get_height = function()
			return h
		end,
	}
	return {
		resource_path = path,
		_stubTexture = true,
		get_size = function()
			return size
		end,
		get_width = function()
			return w
		end,
		get_height = function()
			return h
		end,
		get_image = function()
			return image
		end,
	}
end

-- root = the roblox directory; assets live in its parent (the Godot project)
function TexStub.install(ResourceLoader, root: string)
	local game = string.match(root, "^(.*)/[^/]+$")
	ResourceLoader.registerExtension("png", function(path: string)
		local file = game .. "/" .. string.sub(path, 7)
		if not fs.isFile(file) then
			return nil
		end
		local w, h = pngSize(fs.readFile(file))
		if not w then
			return nil
		end
		return TexStub.make(path, w, h)
	end)
end

return TexStub
