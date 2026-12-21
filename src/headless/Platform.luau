--!nonstrict
-- lune backend: loads generated modules from disk, no rendering / audio, in-memory storage.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Platform = require("../engine/core/Platform")

local Headless = {}
Headless.extraResDirs = {} -- more directories searched for generated modules (tests); end with "/"

-- `base .. "/" .. path`, or `path` itself when it is absolute; always ends with "/".
local function join(base: string, path: string): string
	path = string.gsub(path, "\\", "/")
	if not (string.sub(path, 1, 1) == "/" or string.match(path, "^%a:/")) then
		path = base .. "/" .. path
	end
	if string.sub(path, -1) ~= "/" then
		path ..= "/"
	end
	return path
end

-- The configuration of the port directory `root` (its godotblox.json), or {} without one.
function Headless.config(root: string)
	local file = root .. "/godotblox.json"
	if fs.isFile(file) then
		return serde.decode("json", fs.readFile(file))
	end
	return {}
end

-- root = path of a port directory (the folder that holds godotblox.json and generated/).
-- A directory without godotblox.json works too, with every folder at its default place.
function Headless.install(root: string)
	root = string.gsub(root, "\\", "/")
	if string.sub(root, -1) == "/" then
		root = string.sub(root, 1, -2)
	end
	local config = Headless.config(root)
	Headless.root = root
	Headless.portConfig = config
	Platform.name = "lune"
	Platform.headless = true
	local generated = join(root, config.generated or "generated")
	local resDir = generated .. "res/"
	local overrideDir = join(root, config.overrides or "overrides")
	local assetDir = generated .. "assets/"
	local stats = { modules = 0, bytes = 0, seconds = 0 }
	Headless.stats = stats

	-- Lune's filesystem calls yield, which Luau forbids inside a metamethod, and a script can
	-- load from inside one (a class name looked up in the script globals). Headless.prime()
	-- reads the source of every generated module and asset manifest up front; after it, they
	-- load from memory, and a script that needs one goes on within its frame.
	local sources, manifests
	function Headless.prime()
		sources, manifests = {}, {}
		local function collect(rootDir, dir, into)
			for _, name in fs.readDir(rootDir .. dir) do
				local rel = dir .. name
				if string.sub(rel, -5) == ".luau" then
					into[string.sub(rel, 1, -6)] = fs.readFile(rootDir .. rel)
				elseif fs.isDir(rootDir .. rel) then
					collect(rootDir, rel .. "/", into)
				end
			end
		end
		-- the directory searched first is read last, so its modules win
		for i = #Headless.extraResDirs, 1, -1 do
			if fs.isDir(Headless.extraResDirs[i]) then
				collect(Headless.extraResDirs[i], "", sources)
			end
		end
		if fs.isDir(resDir) then
			collect(resDir, "", sources)
		end
		if fs.isDir(overrideDir) then
			collect(overrideDir, "", sources)
		end
		if fs.isDir(assetDir) then
			collect(assetDir, "", manifests)
		end
	end
	function Platform.loadModule(resPath: string)
		if string.sub(resPath, 1, 6) ~= "res://" then
			return nil
		end
		local rel = string.sub(resPath, 7)
		local cached
		local file
		if sources then
			cached = sources[rel]
			if cached == nil then
				return nil
			end
		else
			file = overrideDir .. rel .. ".luau"
			if not fs.isFile(file) then
				file = resDir .. rel .. ".luau"
				if not fs.isFile(file) then
					file = nil
					for _, dir in Headless.extraResDirs do
						if fs.isFile(dir .. rel .. ".luau") then
							file = dir .. rel .. ".luau"
							break
						end
					end
					if file == nil then
						return nil
					end
				end
			end
		end
		local t0 = os.clock()
		local src = cached or fs.readFile(file)
		local bytecode = luau.compile(src, { optimizationLevel = 1, debugLevel = 1 })
		local chunk = luau.load(bytecode, { debugName = rel })
		local result = chunk()
		stats.modules += 1
		stats.bytes += #src
		stats.seconds += os.clock() - t0
		return result
	end

	Platform.clock = os.clock
	Platform.unixTime = function()
		return os.time()
	end
	local quiet = false
	Headless.setQuiet = function(q)
		quiet = q
	end
	Platform.log = function(msg)
		if not quiet then
			print(msg)
		end
	end
	Platform.warn = function(msg)
		print("WARNING: " .. tostring(msg))
	end
	-- generated asset manifests: generated/assets/<name>.luau
	local assetCache = {}
	function Platform.loadAsset(name: string)
		local cached = assetCache[name]
		if cached ~= nil then
			return cached or nil
		end
		local file = assetDir .. name .. ".luau"
		local result = false
		local source
		if manifests then
			source = manifests[name]
		elseif fs.isFile(file) then
			source = fs.readFile(file)
		end
		if source then
			local bytecode = luau.compile(source, { optimizationLevel = 1, debugLevel = 1 })
			result = luau.load(bytecode, { debugName = "assets/" .. name })() or false
		end
		assetCache[name] = result
		return result or nil
	end

	-- what the build exported of the game's models (tools/models.py): the arrays of a mesh or
	-- of another resource, by the res path the model's text names them with
	local modelDir = generated .. "models/"
	local leftOut = {} -- the meshes whose arrays a place doesn't get (tools/blobs.py)
	if fs.isFile(generated .. "blobs/left_out.json") then
		for _, path in serde.decode("json", fs.readFile(generated .. "blobs/left_out.json")) do
			leftOut[path] = true
		end
	end
	function Platform.loadBlob(resPath: string): buffer?
		if string.sub(resPath, 1, 6) ~= "res://" or leftOut[resPath] then
			return nil
		end
		local file = modelDir .. string.sub(resPath, 7) .. ".bin"
		if not fs.isFile(file) then
			return nil
		end
		return buffer.fromstring(fs.readFile(file))
	end

	-- pixels of a project image: the PNG that the build made of a picture in another format,
	-- else the overlay's copy if it has one, else the Godot project's, else a picture that the
	-- model export took out of a model
	local projectDir = join(root, config.project or "..")
	local overlayDir = join(root, config.overlay or "overlay")
	Headless.projectDir = projectDir
	function Platform.loadPixels(resPath: string)
		local file
		local images = Platform.loadAsset("images")
		local converted = images and images[resPath] and images[resPath].file
		if converted then
			file = string.gsub(join(root, converted), "/$", "")
		elseif string.sub(resPath, 1, 6) == "res://" then
			file = overlayDir .. string.sub(resPath, 7)
			if not fs.isFile(file) then
				file = projectDir .. string.sub(resPath, 7)
				if not fs.isFile(file) then
					file = modelDir .. string.sub(resPath, 7)
				end
			end
		elseif string.sub(resPath, 1, 9) == "assets://" then
			file = assetDir .. string.sub(resPath, 10)
		else
			file = resPath
		end
		if not fs.isFile(file) then
			return nil
		end
		local Png = require("./Png")
		local ok, pix, w, h = pcall(Png.decode, fs.readFile(file))
		if not ok then
			Platform.warn("cannot decode " .. resPath .. ": " .. tostring(pix))
			return nil
		end
		return pix, w, h
	end

	-- those that a place holds for scripts (tools/blobs.py), read now: Lune would let a script wait
	-- for a file, and Godot gives it the pixels at once
	local shipped = {}
	local function readAll(folder: string, resFolder: string)
		for _, name in fs.readDir(folder) do
			if fs.isDir(folder .. name) then
				readAll(folder .. name .. "/", resFolder .. name .. "/")
			else
				shipped[resFolder .. string.sub(name, 1, -6)] = fs.readFile(folder .. name) -- (.rgba)
			end
		end
	end
	if fs.isDir(generated .. "pictures") then
		readAll(generated .. "pictures/", "res://")
	end
	function Platform.shippedPixels(resPath: string)
		local pixels = shipped[resPath]
		if pixels == nil then
			return nil
		end
		local info = Platform.loadAsset("images")[resPath]
		return buffer.fromstring(pixels), info[1], info[2]
	end

	local files = {}
	Headless.files = files
	Platform.storageLoad = function()
		return files
	end
	Platform.storageSave = function(_all, _changed) end
	_G.__process = process
end

-- Software rendering (off by default: headless logic runs do not need it).
function Headless.enableRender()
	local SoftGfx = require("../engine/render/SoftGfx")
	Platform.render = SoftGfx
	return SoftGfx
end

-- Write an image of the software renderer as a PNG file.
function Headless.savePng(img, path: string)
	local Png = require("./Png")
	fs.writeFile(path, Png.encode(img.buf, img.w, img.h))
end

return Headless
