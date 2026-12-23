--!nonstrict
-- ResourceLoader singleton, the scene-data encoder table and PackedScene.
--
-- Generated data modules (`X.tscn.luau`, `X.tres.luau`, `project.godot.luau`) are factories
-- `function(E) ... return {...} end`; they are called with `Enc` (below), which turns the
-- literal encoding documented in tools/tscn2lua.py into runtime values. References to other
-- resources (`X"id"`, `S"id"`) stay symbolic until the file is compiled.
--
-- Property application (`applyProp`): setter if the class declares one, else the optional
-- `_setprop(self, key, value)` hook (return true when handled), else metadata for a
-- "metadata/<name>" key (`get_meta` finds it), else a raw field write:
-- slash keys such as "theme_override_fonts/normal_font" are simply stored under that name.
-- After all properties of a resource are applied its optional `_loaded(self)` hook runs.
--
-- Models (files that Godot imports, and its binary scenes and resources) load from what the
-- build exported of them (tools/models.py): a text scene or resource like any other, whose big
-- arrays are files of their own. `ResourceLoader.loadBlob(path)` gives one as a buffer:
-- from `Platform.loadBlob(path)` where the platform reads the build's files, else from a data
-- module of that path (`return GD.bin("<base64>")`). nil when this build has not got it.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Base64 = require("../core/Base64")
local MeshData = require("../core/MeshData")
local Platform = require("../core/Platform")
local GD = require("../core/GD")
local Slice = require("../core/Slice")
local ObjectModule = require("./Object")
local Node = require("./Node")

local Object = ObjectModule.Object
local Resource = ObjectModule.Resource
local Callable = Signal.Callable
local Color = Types.Color
local Rect2 = Types.Rect2
local Transform2D = Types.Transform2D
local vcreate = vector.create

---------------------------------------------------------------------------------------------
-- encoder table
---------------------------------------------------------------------------------------------
local Ref = { __type = "ResourceRef" }
Ref.__index = Ref
local ObjSpec = { __type = "ObjectSpec" }
ObjSpec.__index = ObjSpec
local NIL = table.freeze({})
-- containers that hold a Ref / ObjSpec somewhere inside (need resolving)
local unresolved = setmetatable({}, { __mode = "k" })
-- large packed arrays decoded once and shared by every instance of a scene
local shared = setmetatable({}, { __mode = "k" })
local SHARE_THRESHOLD = 256

local Enc = {}
Enc.NIL = NIL

function Enc.V2(x, y)
	return vcreate(x, y, 0)
end

function Enc.V3(x, y, z)
	return vcreate(x, y, z)
end

function Enc.V4(a, b, c, d)
	return Types.Vector4.raw(a, b, c, d)
end

function Enc.Q(x, y, z, w)
	return Types.Quaternion.raw(x, y, z, w)
end

function Enc.Plane(a, b, c, d)
	return Types.Plane.raw(vcreate(a, b, c), d)
end

function Enc.Color(r, g, b, a)
	return Color.new(r, g, b, a)
end

function Enc.Rect2(x, y, w, h)
	return Rect2.new(x, y, w, h)
end

function Enc.T2(xx, xy, yx, yy, ox, oy)
	return Transform2D.new(vcreate(xx, xy, 0), vcreate(yx, yy, 0), vcreate(ox, oy, 0))
end

-- Basis and Transform3D are written row by row, Projection column by column, AABB as
-- position then size.
function Enc.raw(name, n)
	if name == "Basis" then
		return Types.Basis.fromRows(n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9])
	elseif name == "Transform3D" then
		local basis = Types.Basis.fromRows(n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9])
		return Types.Transform3D.raw(basis, vcreate(n[10], n[11], n[12]))
	elseif name == "AABB" then
		return Types.AABB.raw(vcreate(n[1], n[2], n[3]), vcreate(n[4], n[5], n[6]))
	elseif name == "Projection" then
		local V4 = Types.Vector4.raw
		return Types.Projection.new(
			V4(n[1], n[2], n[3], n[4]),
			V4(n[5], n[6], n[7], n[8]),
			V4(n[9], n[10], n[11], n[12]),
			V4(n[13], n[14], n[15], n[16])
		)
	end
	error("no encoding for " .. tostring(name))
end

function Enc.ext(id)
	return setmetatable({ id = id, ext = true }, Ref)
end

function Enc.sub(id)
	return setmetatable({ id = id, ext = false }, Ref)
end

local function needsResolve(v): boolean
	if type(v) ~= "table" then
		return false
	end
	local mt = getmetatable(v)
	return mt == Ref or mt == ObjSpec or v == NIL or unresolved[v] == true
end

function Enc.arr(n, list)
	local out = { n = n }
	local flag = false
	for i = 1, n do
		local v = list[i]
		out[i - 1] = v
		if not flag and needsResolve(v) then
			flag = true
		end
	end
	local a = Array.wrap(out)
	if flag then
		unresolved[a] = true
	end
	return a
end

function Enc.dict(n, flat)
	local flag = false
	for i = 1, n * 2 do
		if needsResolve(flat[i]) then
			flag = true
			break
		end
	end
	if flag then
		-- keep the flat list: NIL values must survive until resolution
		local holder = { __flat = flat, n = n }
		unresolved[holder] = true
		return holder
	end
	return Dictionary.fromPairs(n, flat)
end

function Enc.pv2(n, flat)
	local out = { n = n }
	for i = 0, n - 1 do
		out[i] = vcreate(flat[i * 2 + 1], flat[i * 2 + 2], 0)
	end
	return Array.wrap(out)
end

function Enc.pv3(n, flat)
	local out = { n = n }
	for i = 0, n - 1 do
		out[i] = vcreate(flat[i * 3 + 1], flat[i * 3 + 2], flat[i * 3 + 3])
	end
	return Array.wrap(out)
end

function Enc.pcol(n, flat)
	local out = { n = n }
	for i = 0, n - 1 do
		out[i] = Color.new(flat[i * 4 + 1], flat[i * 4 + 2], flat[i * 4 + 3], flat[i * 4 + 4])
	end
	return Array.wrap(out)
end

local function plain(n, list)
	local out = { n = n }
	for i = 1, n do
		out[i - 1] = list[i]
	end
	return Array.wrap(out)
end
Enc.pint = plain
Enc.pfloat = plain

local function packed(n, b64, size, reader, perItem)
	local buf = Base64.decode(b64)
	local out = table.create(n)
	out.n = n
	if perItem == 2 then
		local rf = buffer.readf32
		for i = 0, n - 1 do
			out[i] = vcreate(rf(buf, i * 8), rf(buf, i * 8 + 4), 0)
		end
	else
		for i = 0, n - 1 do
			out[i] = reader(buf, i * size)
		end
	end
	local a = Array.wrap(out)
	if n > SHARE_THRESHOLD then
		shared[a] = true
	end
	return a
end

function Enc.pint_b(n, b64)
	return packed(n, b64, 4, buffer.readi32, 1)
end

function Enc.pint64_b(n, b64)
	return packed(n, b64, 8, function(buf, o)
		return buffer.readu32(buf, o) + buffer.readi32(buf, o + 4) * 4294967296
	end, 1)
end

function Enc.pfloat_b(n, b64)
	return packed(n, b64, 4, buffer.readf32, 1)
end

function Enc.pfloat64_b(n, b64)
	return packed(n, b64, 8, buffer.readf64, 1)
end

function Enc.pv2_b(n, b64)
	return packed(n, b64, 8, nil, 2)
end

-- PackedByteArray: kept as a lazily decoded holder (`Bytes.buffer(holder)`), which the classes that take one
-- know. What scripts see of one, in metadata or a variable of their own, is an array (`store`).
local Bytes = { __type = "PackedBytes" }
Bytes.__index = Bytes

function Enc.pbytes_b(n, b64)
	return setmetatable({ n = n, b64 = b64 }, Bytes)
end

function Bytes.buffer(self): buffer
	local b = self.buf
	if not b then
		b = Base64.decode(self.b64)
		self.buf = b
		self.b64 = nil
	end
	return b
end

-- The bytes of a binary file the build carries along (the arrays of a model's mesh).
function Enc.bin(b64): buffer
	return Base64.decode(b64)
end

function Enc.obj(className, props)
	local o = setmetatable({ class = className, props = props }, ObjSpec)
	return o
end

function Enc.unknown(_text)
	return NIL
end

---------------------------------------------------------------------------------------------
-- ResourceLoader
---------------------------------------------------------------------------------------------
local ResourceLoader = {}

ResourceLoader.THREAD_LOAD_INVALID_RESOURCE = 0
ResourceLoader.THREAD_LOAD_IN_PROGRESS = 1
ResourceLoader.THREAD_LOAD_FAILED = 2
ResourceLoader.THREAD_LOAD_LOADED = 3
ResourceLoader.CACHE_MODE_IGNORE = 0
ResourceLoader.CACHE_MODE_REUSE = 1
ResourceLoader.CACHE_MODE_REPLACE = 2

ResourceLoader.Enc = Enc
ResourceLoader.Ref = Ref
ResourceLoader.Bytes = Bytes
ResourceLoader.NIL = NIL

-- Files Godot imports or keeps in its binary format, which the build exports as text scenes and
-- resources (tools/models.py): they load as those do.
local EXPORTED = { blend = true, glb = true, gltf = true, fbx = true, dae = true, obj = true, scn = true, res = true }

local cache = {} -- path -> resource
local missing = {}
local handlers = {} -- extension -> function(path) -> resource | nil
local loading = {} -- path -> true while a text resource is being built (cycle guard)

-- Other modules register loaders for imported asset types ("png", "wav", ...).
function ResourceLoader.registerExtension(ext: string, fn)
	handlers[ext] = fn
end

local function warnOnce(key: string, msg: string)
	if missing[key] then
		return
	end
	missing[key] = true
	Platform.warn(msg)
end

local applyProp
local loadText

function ResourceLoader.load(path: string, _typeHint: string?, cacheMode: number?)
	if type(path) ~= "string" or path == "" then
		return nil
	end
	local r = cache[path]
	if r ~= nil and cacheMode ~= 0 then
		return r
	end
	local ext = string.lower(string.match(path, "%.([%w_]+)$") or "")
	if ext == "gd" then
		r = GD.loadScript(path)
	elseif ext == "tscn" or ext == "tres" or EXPORTED[ext] then
		r = loadText(path)
	else
		local h = handlers[ext]
		if h then
			r = h(path)
		else
			warnOnce(path, "ResourceLoader: no loader for " .. path)
		end
	end
	if r ~= nil and cacheMode ~= 0 then
		cache[path] = r
	end
	return r
end

function ResourceLoader.exists(path: string, _typeHint: string?): boolean
	if cache[path] ~= nil then
		return true
	end
	if string.sub(path, 1, 6) ~= "res://" then
		return false
	end
	return Platform.fileExists(path)
end

function ResourceLoader.has_cached(path: string): boolean
	return cache[path] ~= nil
end

function ResourceLoader.list_directory(path: string)
	if string.sub(path, -1) ~= "/" then
		path ..= "/"
	end
	local out = Array.new()
	local list = Platform.files[path]
	if list then
		for _, name in list do
			out:append(name)
		end
	end
	return out
end

-- Godot loads on a worker thread: a new request reports THREAD_LOAD_IN_PROGRESS at least until the
-- next idle frame, so a caller polling with `await process_frame` resumes in an idle frame, never
-- inside the physics frame that asked. (A scene arriving in the middle of a physics frame would
-- let that physics step see a moved node at the place it had before.) Godot answers LOADED at once
-- only for a resource still alive in its cache; this cache keeps every resource, while games ask
-- for scenes that they have let go and Godot has freed. So every request waits. Loading itself
-- stays synchronous.
local threadedPending: { [string]: number } = {}

local function processFrames(): number
	local tree = Node._theTree
	return tree and tree._frames or 0
end

function ResourceLoader.load_threaded_request(path: string, _typeHint, _subThreads, _cacheMode): number
	if ResourceLoader.exists(path) then
		threadedPending[path] = processFrames()
		return 0
	end
	return 7 -- ERR_FILE_NOT_FOUND
end

function ResourceLoader.load_threaded_get_status(path: string, _progress): number
	local since = threadedPending[path]
	if since ~= nil then
		if processFrames() == since then
			return 1 -- THREAD_LOAD_IN_PROGRESS
		end
		threadedPending[path] = nil
	end
	if ResourceLoader.load(path) ~= nil then
		return 3
	end
	return 2
end

function ResourceLoader.load_threaded_get(path: string)
	return ResourceLoader.load(path)
end

function ResourceLoader.get_recognized_extensions_for_type(_t)
	return Array.new()
end

function ResourceLoader.get_dependencies(_path)
	return Array.new()
end

function ResourceLoader.get_resource_uid(_path): number
	return -1
end

function ResourceLoader._cache()
	return cache
end

---------------------------------------------------------------------------------------------
-- value resolution
---------------------------------------------------------------------------------------------
-- ctx = { path, data, ext = {id -> resource}, sub = {id -> resource} }
local resolve

local function resolveRef(ctx, ref)
	local id = ref.id
	if ref.ext then
		local r = ctx.ext[id]
		if r == nil then
			local e = ctx.data.ext[id]
			if e == nil then
				warnOnce(ctx.path .. "#ext" .. tostring(id), ctx.path .. ": unknown ExtResource " .. tostring(id))
				return nil
			end
			r = ResourceLoader.load(e[2])
			if r == nil then
				warnOnce(ctx.path .. "#" .. e[2], ctx.path .. ": cannot load " .. tostring(e[2]))
				r = false
			end
			ctx.ext[id] = r
		end
		return r or nil
	end
	local r = ctx.sub[id]
	if r == nil then
		warnOnce(ctx.path .. "#sub" .. tostring(id), ctx.path .. ": unknown SubResource " .. tostring(id))
	end
	return r
end

local objectBuilders = {} -- class name -> function(props Dictionary) -> object (Enc.obj values)
ResourceLoader.objectBuilders = objectBuilders

function resolve(ctx, v)
	if type(v) ~= "table" then
		return v
	end
	if v == NIL then
		return nil
	end
	local mt = getmetatable(v)
	if mt == Ref then
		return resolveRef(ctx, v)
	end
	if mt == ObjSpec then
		local props = resolve(ctx, v.props)
		local b = objectBuilders[v.class]
		if b then
			return b(props)
		end
		local C = Class.byName[v.class]
		if C == nil then
			return nil
		end
		local o = Class.instantiate(C)
		for _, k in props do
			applyProp(o, k, props[k])
		end
		return o
	end
	if not unresolved[v] then
		return v
	end
	if mt == Array then
		local out = { n = v.n }
		for i = 0, v.n - 1 do
			out[i] = resolve(ctx, rawget(v, i))
		end
		return Array.wrap(out)
	end
	local flat = v.__flat
	if flat then
		local d = Dictionary.new()
		for i = 1, v.n do
			d[resolve(ctx, flat[i * 2 - 1])] = resolve(ctx, flat[i * 2])
		end
		return d
	end
	return v
end

ResourceLoader._resolve = resolve

-- The metadata with which the build says where the long arrays of a model's resource are
-- (tools/models_export.gd): {property = res path without "res://"}.
local MOVED = "godotblox_data"
local applyMoved

local function arrayOf(bytes)
	local b = Bytes.buffer(bytes)
	return Variant.ByteArray.duplicate(Variant.ByteArray.wrap(b))
end

-- A property that no setter and no `_setprop` took.
local function store(obj, key: string, value)
	local metadata = string.byte(key, 9) == 47 and string.sub(key, 1, 9) == "metadata/"
	if type(value) == "table" and getmetatable(value) == Bytes and (metadata or obj.__script) then
		value = arrayOf(value)
	end
	if metadata then
		local name = string.sub(key, 10)
		Object.set_meta(obj, name, value)
		if name == MOVED then
			applyMoved(obj, value)
		end
	else
		obj[key] = value
	end
end

function applyProp(obj, key, value)
	local f = obj.__setters[key]
	if f then
		f(obj, value)
		return
	end
	local sp = obj._setprop
	if sp and sp(obj, key, value) then
		return
	end
	store(obj, key, value)
end
ResourceLoader.applyProp = applyProp

-- Gives `obj` the arrays that the build moved out of it. One whose file this build has not got
-- stays empty: a platform that makes something else of it at build time (a shape that is a
-- mesh asset there) finds the name in the object's metadata.
function applyMoved(obj, moved)
	for _, property in moved do
		local data = ResourceLoader.loadBlob("res://" .. moved[property])
		if data then
			applyProp(obj, property, MeshData.array(data))
		end
	end
end

local function classFor(typeName: string, where: string)
	local C = Class.byName[typeName]
	if C == nil then
		local path = GD.index.class_names[typeName]
		if path then
			C = GD.loadScript(path)
		end
	end
	if C == nil then
		warnOnce("class:" .. typeName, where .. ": unknown class " .. typeName)
	end
	return C
end

local function buildSubResources(ctx)
	local data = ctx.data
	for _, s in data.sub do
		local id, typeName, props, order = s[1], s[2], s[3], s[4]
		local C = classFor(typeName, ctx.path) or Resource
		local scriptRef = props.script
		if scriptRef ~= nil then
			local sc = resolve(ctx, scriptRef)
			if sc and rawget(sc, "__script") then
				C = sc
			end
		end
		local obj = Class.instantiate(C)
		obj.resource_path = ctx.path .. "::" .. tostring(id)
		ctx.sub[id] = obj
		if order then
			for _, key in order do
				if key ~= "script" then
					applyProp(obj, key, resolve(ctx, props[key]))
				end
			end
		end
		local loaded = obj._loaded
		if loaded then
			loaded(obj)
		end
	end
end

---------------------------------------------------------------------------------------------
-- PackedScene
---------------------------------------------------------------------------------------------
local PackedScene = Class.native("PackedScene", Resource)
PackedScene.GEN_EDIT_STATE_DISABLED = 0
PackedScene.GEN_EDIT_STATE_INSTANCE = 1
PackedScene.GEN_EDIT_STATE_MAIN = 2
PackedScene.GEN_EDIT_STATE_MAIN_INHERITED = 3
PackedScene._ctx = nil
PackedScene._plan = nil

local function isContainer(v): boolean
	if type(v) ~= "table" then
		return false
	end
	local mt = getmetatable(v)
	return (mt == Array or mt == Variant.ByteArray or mt == Dictionary) and not shared[v]
end

-- The node that a scene holds in the place of an instance it loads later (a node saved with
-- "Load as Placeholder"): it keeps the path of that scene and the properties the scene file
-- gives the instance, and has the groups and the children the file gives it.
local InstancePlaceholder = Class.native("InstancePlaceholder", Node)

InstancePlaceholder.__init = function(self)
	self._path = ""
	self._stored = {} -- name, value (NIL for null), name, value, ... in the file's order
end

function InstancePlaceholder.get_instance_path(self): string
	return self._path
end

function InstancePlaceholder.get_stored_values(self, with_order: boolean?)
	local stored = self._stored
	local out = Dictionary.new()
	local order = { n = 0 }
	for i = 1, #stored, 2 do
		local v = stored[i + 1]
		out[stored[i]] = if v == NIL then nil else v
		order[order.n] = stored[i]
		order.n += 1
	end
	if with_order then
		out[".order"] = Array.wrap(order)
	end
	return out
end

-- The instance, made and put in the placeholder's place among its parent's children (the
-- placeholder stays after it unless `replace`). nil outside the tree, as in Godot.
function InstancePlaceholder.create_instance(self, replace: boolean?, custom_scene)
	local base = Node.get_parent(self)
	if not Node.is_inside_tree(self) or base == nil then
		return nil
	end
	local scene = custom_scene or ResourceLoader.load(self._path)
	if scene == nil or scene.instantiate == nil then
		return nil
	end
	local instance = scene:instantiate()
	if instance == nil then
		return nil
	end
	instance.name = self.name
	Node.set_multiplayer_authority(instance, Node.get_multiplayer_authority(self))
	local at = Node.get_index(self)
	local stored = self._stored
	for i = 1, #stored, 2 do
		local v = stored[i + 1]
		applyProp(instance, stored[i], if v == NIL then nil else v)
	end
	if replace then
		Node.queue_free(self)
		Node.remove_child(base, self)
	end
	Node.add_child(base, instance)
	Node.move_child(base, instance, at)
	return instance
end

local NOTIFICATION_SCENE_INSTANTIATED = 20

local function compile(self)
	local ctx = self._ctx
	local data = ctx.data
	buildSubResources(ctx)
	local plan = { nodes = {}, conns = data.conns or {} }
	local byPath = {} -- node path relative to root -> index
	for i, n in data.nodes do
		local pn = { name = n.name, groups = n.groups, index = n.index }
		plan.nodes[i] = pn
		if n.node_paths then
			-- exported Node references: these properties hold paths until every node exists
			local deferred = {}
			for _, key in n.node_paths do
				deferred[key] = true
			end
			pn.nodePaths = deferred
		end
		local path
		if i == 1 then
			path = "."
		else
			local parent = n.parent or "."
			local pi = byPath[parent]
			if pi then
				pn.parent = pi
			else
				pn.ppath = parent
			end
			path = parent == "." and n.name or (parent .. "/" .. n.name)
		end
		byPath[path] = i
		local props = n.props
		local C
		if n.instance then
			local scene = resolveRef(ctx, { id = n.instance, ext = true })
			if scene == nil or not Class.isInstance(scene, PackedScene) then
				warnOnce(ctx.path .. ":" .. path, ctx.path .. ": node " .. path .. " instances a missing scene")
				C = Class.byName.Node
				pn.class = C
			else
				pn.scene = scene
			end
		elseif n.instance_placeholder then
			C = InstancePlaceholder
			pn.class = C
			pn.placeholder = n.instance_placeholder
		elseif n.type then
			C = classFor(n.type, ctx.path) or Class.byName.Node
			pn.class = C
		else
			pn.override = true
		end
		if props then
			local list = {}
			for _, key in n.order do
				local v = resolve(ctx, props[key])
				if key == "script" then
					if type(v) ~= "table" or not rawget(v, "__script") then continue end
					-- Godot attaches the script in property order. Enemy._init, for
					-- example, snapshots the collision layers already set by the scene.
					if pn.class and #list == 0 then
						pn.class = Class.scriptFor(v, Class.nativeOf(C))
						continue
					end
				end
				local j = #list
				list[j + 1] = key
				list[j + 2] = if v == nil then NIL else v
				list[j + 3] = isContainer(v)
			end
			if #list > 0 then
				pn.props = list
			end
		end
	end
	-- The execution plan now owns the resolved properties. SceneState
	-- only needs the original node names and types. Connections can still
	-- resolve external references via ctx.data.ext and ctx.sub.
	for i,n in data.nodes do data.nodes[i]={name=n.name,type=n.type} end
	data.sub=nil
	self._plan = plan
	return plan
end

-- Pre-compile this scene and its instanced subscenes so a later instantiate()
-- avoids first-time compilation stalls. Optional yieldFn is invoked between
-- scenes so background warming stays within a frame budget.
function PackedScene._warm(self, yieldFn, seen)
	if not self or not self._ctx or self._warmed then
		return
	end
	seen = seen or {}
	if seen[self] then
		return
	end
	seen[self] = true
	local plan = self._plan or compile(self)
	if yieldFn then
		yieldFn()
	end
	for _, pn in plan.nodes do
		local child = pn.scene
		if child and not seen[child] then
			PackedScene._warm(child, yieldFn, seen)
		end
	end
	self._warmed = true
end

local duplicate = Variant.duplicate
local addChild = Node.add_child

-- The node (or, for an Array of paths, the nodes) an exported Node reference names, from the
-- node that holds it. A path that leads nowhere gives nil, as in Godot.
local function nodesAt(node, v)
	if type(v) == "string" then
		if v == "" then
			return nil
		end
		return Node.get_node_or_null(node, v)
	elseif getmetatable(v) == Array then
		local out = { n = v.n }
		for i = 0, v.n - 1 do
			out[i] = nodesAt(node, rawget(v, i))
		end
		return Array.wrap(out)
	end
	return v
end

function PackedScene.instantiate(self, _editState: number?)
	local plan = self._plan or compile(self)
	local pnodes = plan.nodes
	local count = #pnodes
	local nodes = table.create(count)
	local root
	local pending -- {node, property, path ...}: exported Node references, set when all nodes exist
	for i = 1, count do
		Slice.turn()
		local pn = pnodes[i]
		local parent
		if i > 1 then
			local pi = pn.parent
			if pi then
				parent = nodes[pi]
			else
				parent = Node.get_node_or_null(root, pn.ppath)
			end
			if not parent then
				warnOnce(self.resource_path .. "@" .. tostring(i), self.resource_path .. ": parent of node '" .. pn.name .. "' not found")
				nodes[i] = false
				continue
			end
		end
		local node
		local scene = pn.scene
		if scene then
			node = PackedScene.instantiate(scene)
		elseif pn.class then
			node = Class.instantiate(pn.class)
		else
			node = parent and parent._cmap[pn.name]
			if not node then
				warnOnce(self.resource_path .. "@o" .. tostring(i), self.resource_path .. ": overridden node '" .. pn.name .. "' not found")
				nodes[i] = false
				continue
			end
		end
		nodes[i] = node
		if i == 1 then
			root = node
		end
		local props = pn.props
		if pn.placeholder then
			-- (what the file gives the instance waits in the placeholder for it)
			node._path = pn.placeholder
			if props then
				local stored = node._stored
				for j = 1, #props, 3 do
					local v = props[j + 1]
					if v ~= NIL and props[j + 2] then
						v = duplicate(v, true)
					end
					table.insert(stored, props[j])
					table.insert(stored, v)
				end
			end
		elseif props then
			local setters = node.__setters
			local sp = node._setprop
			for j = 1, #props, 3 do
				local key, v = props[j], props[j + 1]
				if key == "script" then
					Object._change_script(node, v)
					setters, sp = node.__setters, node._setprop
					continue
				end
				if v == NIL then
					v = nil
				elseif props[j + 2] then
					v = duplicate(v, true)
				end
				local deferred = pn.nodePaths
				if deferred and deferred[key] then
					pending = pending or {}
					table.insert(pending, node)
					table.insert(pending, key)
					table.insert(pending, v == nil and NIL or v)
					continue
				end
				-- The same PackedScene may have several live instances.
				-- A ViewportTexture resolves relative to its instance root, even
				-- before the sprite has been parented or had its owner assigned.
				if type(v) == "table" and v.__name == "ViewportTexture" then
					local localTexture = Class.instantiate(Class.byName.ViewportTexture)
					localTexture.viewport_path = v.viewport_path
					localTexture._scene_owner = root
					v = localTexture
				end
				local f = setters[key]
				if f then
					f(node, v)
				elseif not (sp and sp(node, key, v)) then
					store(node, key, v)
				end
			end
		end
		if not pn.override then
			node.name = pn.name
			if i > 1 then
				addChild(parent, node)
				node.owner = root
				local index = pn.index
				if index and index < #parent._children - 1 then
					parent:move_child(node, index)
				end
			end
			if node.unique_name_in_owner and node.owner then
				local u = rawget(node.owner, "_uniq")
				if not u then
					u = {}
					node.owner._uniq = u
				end
				u[node.name] = node
			end
		end
		local groups = pn.groups
		if groups then
			for _, g in groups do
				Node.add_to_group(node, g, true)
			end
		end
	end
	if root == nil then
		return nil
	end
	if root.scene_file_path == "" or pnodes[1].scene == nil then
		root.scene_file_path = self.resource_path
	end
	if pending then
		for j = 1, #pending, 3 do
			local node, key, v = pending[j], pending[j + 1], pending[j + 2]
			if v == NIL then
				v = nil
			else
				v = nodesAt(node, v)
			end
			local f = node.__setters[key]
			local sp = node._setprop
			if f then
				f(node, v)
			elseif not (sp and sp(node, key, v)) then
				node[key] = v
			end
		end
	end
	local conns = plan.conns
	for ci = 1, #conns do
		local c = conns[ci]
		local from = c.from == "." and root or Node.get_node_or_null(root, c.from)
		local to = c.to == "." and root or Node.get_node_or_null(root, c.to)
		if from and to then
			local callable = Callable.new(to, c.method)
			local binds = c.binds
			if binds and binds.n > 0 then
				local resolved = resolve(self._ctx, binds)
				callable = callable:bind(table.unpack(Array.to_list(resolved), 1, resolved.n))
			end
			if c.unbinds and c.unbinds > 0 then
				callable = callable:unbind(c.unbinds)
			end
			local s = Variant.sig(from, c.signal)
			if s == nil then
				s = Signal.new(from, c.signal)
				rawset(from, c.signal, s)
			end
			s:connect(callable, bit32.bor(c.flags or 0, 2))
		else
			warnOnce(
				self.resource_path .. "#conn" .. tostring(ci),
				self.resource_path .. ": connection " .. tostring(c.signal) .. " " .. tostring(c.from) .. " -> " .. tostring(c.to) .. " has a missing node"
			)
		end
	end
	local post = root._scene_instantiated
	if post then
		post(root)
	end
	Object.notification(root, NOTIFICATION_SCENE_INSTANTIATED)
	return root
end

function PackedScene.can_instantiate(self): boolean
	return self._ctx ~= nil
end

function PackedScene.get_state(self)
	return self
end

-- SceneState-like introspection used by tools
function PackedScene.get_node_count(self): number
	return #self._ctx.data.nodes
end

function PackedScene.get_node_name(self, i: number): string
	return self._ctx.data.nodes[i + 1].name
end

function PackedScene.get_node_type(self, i: number): string
	return self._ctx.data.nodes[i + 1].type or ""
end

function PackedScene.pack(_self, _node): number
	return 1
end

ResourceLoader.PackedScene = PackedScene

---------------------------------------------------------------------------------------------
-- text resources
---------------------------------------------------------------------------------------------
function loadText(path: string)
	if loading[path] then
		warnOnce("cycle:" .. path, "ResourceLoader: cyclic load of " .. path)
		return nil
	end
	local factory = Platform.loadModule(path)
	if type(factory) ~= "function" then
		warnOnce(path, "ResourceLoader: missing resource " .. path)
		return nil
	end
	local data = factory(Enc)
	local ctx = { path = path, data = data, ext = {}, sub = {} }
	if data.kind == "scene" then
		local ps = Class.instantiate(PackedScene)
		ps.resource_path = path
		ps._ctx = ctx
		return ps
	end
	loading[path] = true
	local ok, result = xpcall(function()
		buildSubResources(ctx)
		local C = classFor(data.type or "Resource", path) or Resource
		local props = data.resource or {}
		if props.script ~= nil then
			local sc = resolve(ctx, props.script)
			if sc and type(sc) == "table" and rawget(sc, "__script") then
				C = sc
			end
		end
		local obj = Class.instantiate(C)
		obj.resource_path = path
		for _, key in data.resource_order or {} do
			if key ~= "script" then
				applyProp(obj, key, resolve(ctx, props[key]))
			end
		end
		local loaded = obj._loaded
		if loaded then
			loaded(obj)
		end
		return obj
	end, function(e)
		return tostring(e) .. "\n" .. debug.traceback(nil, 2)
	end)
	loading[path] = nil
	if not ok then
		Signal.reportError("error while loading " .. path .. ": " .. tostring(result), "")
		return nil
	end
	return result
end

-- Raw data of a text resource / project.godot (already run through the encoder).
function ResourceLoader.loadBlob(path: string): buffer?
	local read = Platform.loadBlob
	local data = if read then read(path) else nil
	if data == nil then
		data = ResourceLoader.loadData(path)
	end
	return if type(data) == "buffer" then data else nil
end

function ResourceLoader.loadData(path: string)
	local factory = Platform.loadModule(path)
	if type(factory) ~= "function" then
		return nil
	end
	return factory(Enc)
end

-- Resolve a value from `loadData` output that has no resource references of its own
-- (project settings: InputEvent objects, dictionaries).
function ResourceLoader.resolveValue(v)
	return resolve({ path = "", data = { ext = {} }, ext = {}, sub = {} }, v)
end

GD.G.load = ResourceLoader.load
GD.G.preload = ResourceLoader.load
GD.G.ResourceLoader = ResourceLoader

return ResourceLoader
