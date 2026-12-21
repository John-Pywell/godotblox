--!nonstrict
-- Theme and ThemeDB, and the lookup of theme items by controls and windows
-- (scene/resources/theme.cpp, scene/theme/theme_db.cpp and theme_owner.cpp).
--
-- An item is looked up in the themes of the control and of the controls and windows above it,
-- then in the project's theme, then in Godot's default theme, which gen/ThemeData.luau holds as
-- data: its style boxes and icons are made when they are first used.

local Class = require("../core/Class")
local ThemeData = require("../gen/ThemeData")
local Types = require("../core/Types")
local GD = require("../core/GD")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Platform = require("../core/Platform")
local Object = require("./Object").Object
local Resource = require("./Object").Resource
local Loader = require("./ResourceLoader")
local Fonts = require("./Fonts")
local StyleBoxes = require("./StyleBoxes")
local Images = require("./graphics/Image")
local Faces = require("./text/Faces")

local emit = Object._emit

-- Theme.DataType, and what each kind is called in methods and in resource files
local KINDS = { [0] = "color", "constant", "font", "font_size", "icon", "stylebox" }
local SECTIONS = { colors = "color", constants = "constant", fonts = "font", font_sizes = "font_size", icons = "icon",
	styles = "stylebox" }
local SECTION_OF = {}
for section, kind in SECTIONS do
	SECTION_OF[kind] = section
end
local RESOURCES = { font = true, icon = true, stylebox = true }

local M = { KINDS = KINDS, SECTIONS = SECTIONS, SECTION_OF = SECTION_OF, RESOURCES = RESOURCES }

local BLACK = Types.Color.new(0, 0, 0, 1)

---------------------------------------------------------------------------------------------
-- Theme
---------------------------------------------------------------------------------------------
local Theme = Class.native("Theme", Resource)
Theme.DATA_TYPE_COLOR = 0
Theme.DATA_TYPE_CONSTANT = 1
Theme.DATA_TYPE_FONT = 2
Theme.DATA_TYPE_FONT_SIZE = 3
Theme.DATA_TYPE_ICON = 4
Theme.DATA_TYPE_STYLEBOX = 5
Theme.DATA_TYPE_MAX = 6

function Theme.__init(self)
	local maps = {}
	for _, kind in KINDS do
		maps[kind] = {} -- type -> item name -> value
	end
	self._maps = maps
	self._bases = {} -- type variation -> the type it varies
	self._watched = {} -- resource -> how many items hold it
	self._changed = function()
		emit(self, "changed")
	end
end

local function watch(self, resource)
	local count = self._watched[resource]
	self._watched[resource] = (count or 0) + 1
	if not count then
		Variant.sig(resource, "changed"):connect(self._changed)
	end
end

local function unwatch(self, resource)
	local count = self._watched[resource] - 1
	if count == 0 then
		self._watched[resource] = nil
		Variant.sig(resource, "changed"):disconnect(self._changed)
	else
		self._watched[resource] = count
	end
end

-- The item's own value: nil when the theme has none.
local function own(self, kind: string, name: string, type: string)
	local items = self._maps[kind][type]
	local value = items and items[name]
	if value ~= nil and self._make then
		value = self._make(kind, value)
	end
	if value ~= nil and kind == "font_size" and value <= 0 then
		return nil
	end
	return value
end

-- The value the item has for a control that asks for it: a type that is not a variation has
-- every font and font size once the theme has default ones.
local function find(self, kind: string, name: string, type: string)
	local value = own(self, kind, name, type)
	if value == nil and not self._bases[type] then
		if kind == "font" then
			value = self.default_font
		elseif kind == "font_size" and self.default_font_size > 0 then
			value = self.default_font_size
		end
	end
	return value
end

-- What stands for an item that no theme has.
local function fallback(kind: string)
	local db = M.db
	if kind == "color" then
		return BLACK
	elseif kind == "constant" then
		return 0
	elseif kind == "font" then
		return db.fallback_font
	elseif kind == "font_size" then
		return db.fallback_font_size
	elseif kind == "icon" then
		return db.fallback_icon
	end
	return db.fallback_stylebox
end

Class.prop(Theme, "default_base_scale", 0, function(self, v)
	if self.default_base_scale ~= v then
		self.default_base_scale = v
		emit(self, "changed")
	end
end)
Class.prop(Theme, "default_font", nil, function(self, v)
	local old = self.default_font
	if old == v then
		return
	end
	if old then
		unwatch(self, old)
	end
	self.default_font = v
	if v then
		watch(self, v)
	end
	emit(self, "changed")
end)
Class.prop(Theme, "default_font_size", -1, function(self, v)
	if self.default_font_size ~= v then
		self.default_font_size = v
		emit(self, "changed")
	end
end)

function Theme.has_default_base_scale(self): boolean
	return self.default_base_scale > 0
end

function Theme.has_default_font(self): boolean
	return self.default_font ~= nil
end

function Theme.has_default_font_size(self): boolean
	return self.default_font_size > 0
end

local function names(items)
	local list = {}
	for name in items do
		list[#list + 1] = name
	end
	table.sort(list)
	return Array.from(list, #list)
end

for _, kind in KINDS do
	local resource = RESOURCES[kind]
	Theme["set_" .. kind] = function(self, name: string, type: string, value)
		local map = self._maps[kind]
		local items = map[type]
		if not items then
			items = {}
			map[type] = items
		end
		if resource then
			if items[name] then
				unwatch(self, items[name])
			end
			if value then
				watch(self, value)
			end
		end
		items[name] = value
		emit(self, "changed")
	end
	Theme["get_" .. kind] = function(self, name: string, type: string)
		local value = own(self, kind, name, type)
		if value == nil then
			if kind == "font" then
				value = self.default_font
			elseif kind == "font_size" and self.default_font_size > 0 then
				value = self.default_font_size
			end
		end
		if value == nil then
			return fallback(kind)
		end
		return value
	end
	Theme["has_" .. kind] = function(self, name: string, type: string): boolean
		return own(self, kind, name, type) ~= nil or (kind == "font" and self.default_font ~= nil)
			or (kind == "font_size" and self.default_font_size > 0)
	end
	Theme["clear_" .. kind] = function(self, name: string, type: string)
		local items = self._maps[kind][type]
		if not items or items[name] == nil then
			Platform.warn("Cannot clear the " .. kind .. " '" .. name .. "' because it does not exist.")
			return
		end
		if resource then
			unwatch(self, items[name])
		end
		items[name] = nil
		emit(self, "changed")
	end
	Theme["rename_" .. kind] = function(self, old: string, new: string, type: string)
		local items = self._maps[kind][type]
		if not items or items[old] == nil or items[new] ~= nil then
			Platform.warn("Cannot rename the " .. kind .. " '" .. old .. "' to '" .. new .. "'.")
			return
		end
		items[new], items[old] = items[old], nil
		emit(self, "changed")
	end
	Theme["get_" .. kind .. "_list"] = function(self, type: string)
		return names(self._maps[kind][type] or {})
	end
	Theme["get_" .. kind .. "_type_list"] = function(self)
		return names(self._maps[kind])
	end
end

function Theme.set_theme_item(self, kind: number, name: string, type: string, value)
	Theme["set_" .. KINDS[kind]](self, name, type, value)
end

function Theme.get_theme_item(self, kind: number, name: string, type: string)
	return Theme["get_" .. KINDS[kind]](self, name, type)
end

function Theme.has_theme_item(self, kind: number, name: string, type: string): boolean
	return find(self, KINDS[kind], name, type) ~= nil
end

function Theme.clear_theme_item(self, kind: number, name: string, type: string)
	Theme["clear_" .. KINDS[kind]](self, name, type)
end

function Theme.rename_theme_item(self, kind: number, old: string, new: string, type: string)
	Theme["rename_" .. KINDS[kind]](self, old, new, type)
end

function Theme.get_theme_item_list(self, kind: number, type: string)
	return names(self._maps[KINDS[kind]][type] or {})
end

function Theme.get_theme_item_type_list(self, kind: number)
	return names(self._maps[KINDS[kind]])
end

function Theme.get_type_list(self)
	local types = {}
	for _, map in self._maps do
		for type in map do
			types[type] = true
		end
	end
	return names(types)
end

function Theme.add_type(self, type: string)
	for _, map in self._maps do
		map[type] = map[type] or {}
	end
	emit(self, "changed")
end

function Theme.remove_type(self, type: string)
	for kind, map in self._maps do
		if RESOURCES[kind] then
			for _, resource in map[type] or {} do
				unwatch(self, resource)
			end
		end
		map[type] = nil
	end
	self._bases[type] = nil
	emit(self, "changed")
end

function Theme.set_type_variation(self, type: string, base: string)
	if type == "" or base == "" or Class.byName[type] then
		Platform.warn("'" .. type .. "' cannot be a variation of the theme type '" .. base .. "'.")
		return
	end
	self._bases[type] = base
	emit(self, "changed")
end

function Theme.clear_type_variation(self, type: string)
	self._bases[type] = nil
	emit(self, "changed")
end

function Theme.is_type_variation(self, type: string, base: string): boolean
	return self._bases[type] == base
end

function Theme.get_type_variation_base(self, type: string): string
	return self._bases[type] or ""
end

function Theme.get_type_variation_list(self, base: string)
	local found = {}
	local function add(of: string)
		for type, itsBase in self._bases do
			if itsBase == of and not found[type] then
				found[type] = true
				add(type)
			end
		end
	end
	add(base)
	return names(found)
end

function Theme.merge_with(self, other)
	if other == nil then
		return
	end
	for _, kind in KINDS do
		for type, items in other._maps[kind] do
			for name in items do
				Theme["set_" .. kind](self, name, type, own(other, kind, name, type))
			end
		end
	end
	for type, base in other._bases do
		self._bases[type] = base
	end
	if other.default_font then
		Theme.set_default_font(self, other.default_font)
	end
	if other.default_font_size > 0 then
		Theme.set_default_font_size(self, other.default_font_size)
	end
	if other.default_base_scale > 0 then
		Theme.set_default_base_scale(self, other.default_base_scale)
	end
end

function Theme.clear(self)
	for resource in self._watched do
		Variant.sig(resource, "changed"):disconnect(self._changed)
	end
	Theme.__init(self) -- (the defaults stay)
	emit(self, "changed")
end

function Theme._duplicated(copy, original)
	Theme.__init(copy)
	copy.default_font = nil
	Theme.merge_with(copy, original)
end

-- Items of a resource file: "Label/colors/font_color", and "MyLabel/base_type".
function Theme._setprop(self, key: string, value): boolean
	local type, section, name = string.match(key, "^([^/]*)/([^/]+)/?(.*)$")
	local kind = section and SECTIONS[section]
	if kind then
		Theme["set_" .. kind](self, name, type, value)
		return true
	elseif section == "base_type" then
		if value ~= "" then
			Theme.set_type_variation(self, type, value)
		end
		return true
	end
	return false
end

function Theme._getprop(self, key: string)
	local type, section, name = string.match(key, "^([^/]*)/([^/]+)/?(.*)$")
	local kind = section and SECTIONS[section]
	if kind then
		return own(self, kind, name, type)
	elseif section == "base_type" then
		return self._bases[type]
	end
	return nil
end

M.Theme = Theme

---------------------------------------------------------------------------------------------
-- the default theme
---------------------------------------------------------------------------------------------
-- One icon of ThemeData: runs of "count.colour" over a palette, in base 36.
local function makeIcon(entry)
	local width, height, palette, runs = entry[1], entry[2], entry[3], entry[4]
	local texture = Class.instantiate(Images.ImageTexture)
	if width == 0 then
		return texture
	end
	local colors, n = {}, 0
	for hex in string.gmatch(palette, "%x+") do
		colors[n] = bit32.byteswap(tonumber(hex, 16) :: number)
		n += 1
	end
	local pixels = buffer.create(width * height * 4)
	local at = 0
	for run in string.gmatch(runs, "%S+") do
		local count, index = string.match(run, "^(%w+)%.(%w+)$")
		local color = colors[tonumber(index or run, 36)]
		for _ = 1, if count then tonumber(count, 36) else 1 do
			buffer.writeu32(pixels, at, color)
			at += 4
		end
	end
	Images.ImageTexture.set_image(texture, Images.Image._from_buffer(width, height, pixels))
	return texture
end

local function makeBox(entry)
	local box = Class.instantiate(StyleBoxes[entry[1]] or Class.byName[entry[1]])
	for name, value in entry[2] do
		box[name] = value
	end
	return box
end

local function makeDefault(font)
	local data = ThemeData(Types.Color.new, vector.create)
	local theme = Class.instantiate(Theme)
	for type, entry in data.types do
		if entry[1] ~= "" then
			theme._bases[type] = entry[1]
		end
		theme._maps.color[type] = entry[2]
		theme._maps.constant[type] = entry[3]
		theme._maps.font_size[type] = entry[4]
		theme._maps.stylebox[type] = entry[5]
		theme._maps.icon[type] = entry[6]
	end
	-- Style boxes and icons are numbers until something asks for them.
	local boxes, icons = {}, {}
	theme._make = function(kind: string, value)
		if type(value) ~= "number" then
			return value
		elseif kind == "stylebox" then
			local box = boxes[value]
			if not box then
				box = makeBox(data.boxes[value])
				boxes[value] = box
			end
			return box
		elseif kind == "icon" then
			local icon = icons[value]
			if not icon then
				icon = makeIcon(data.icons[value])
				icons[value] = icon
			end
			return icon
		end
		return value
	end
	theme.default_font = font
	theme.default_font_size = 16
	theme.default_base_scale = 1
	return theme
end

---------------------------------------------------------------------------------------------
-- ThemeDB
---------------------------------------------------------------------------------------------
local ThemeDB = Class.native("ThemeDB", Object)
Class.signal(ThemeDB, "fallback_changed")
for name, default in { fallback_base_scale = 1, fallback_font = false, fallback_font_size = 16, fallback_icon = false,
	fallback_stylebox = false } do
	Class.prop(ThemeDB, name, default or nil, function(self, v)
		if self[name] ~= v then
			self[name] = v
			emit(self, "fallback_changed")
		end
	end)
end

-- (scripts call the methods of a singleton without it)
function ThemeDB.get_default_theme(self)
	self = self or M.db
	local theme = self._default
	if not theme then
		theme = makeDefault(self._font)
		self._default = theme
	end
	return theme
end

function ThemeDB.get_project_theme(self)
	return (self or M.db)._project
end

-- The last ones asked, in order.
local function globals(self)
	local list = self._globals
	if not list then
		list = { ThemeDB.get_default_theme(self) }
		if self._project then
			table.insert(list, 1, self._project)
		end
		for _, theme in list do
			Variant.sig(theme, "changed"):connect(function()
				M._themeShared, M.defaults = nil, {}
			end)
		end
		self._globals = list
	end
	return list
end

function M.setup()
	local db = Class.instantiate(ThemeDB)
	local path = Faces.defaultPath()
	local font = path and string.sub(path, 1, 6) == "res://" and Loader.load(path)
	if not font then
		font = Class.instantiate(Fonts.FontFile)
		font.resource_path = path or ""
		font:_loaded()
	end
	db.fallback_font = font
	db._font = font
	db.fallback_icon = Class.instantiate(Images.ImageTexture)
	db.fallback_stylebox = Class.instantiate(Class.byName.StyleBoxEmpty)
	M.db = db
	M.defaults = {}
	GD.G.ThemeDB = db
	local settings = GD.G.ProjectSettings
	local custom = settings and settings.get_setting("gui/theme/custom", "")
	if custom and custom ~= "" then
		db._project = Loader.load(custom)
	end
end

---------------------------------------------------------------------------------------------
-- lookup
---------------------------------------------------------------------------------------------
-- class name -> the names of it and of the classes above it
local chains = {}

local function chainOf(name: string)
	local chain = chains[name]
	if not chain then
		chain = {}
		local class = Class.byName[name]
		while class do
			chain[#chain + 1] = class.__name
			class = class.__parent
		end
		if #chain == 0 then
			chain[1] = name
		end
		chains[name] = chain
	end
	return chain
end

-- The nearest node with a theme, from `node` on up: only controls and windows pass a theme on.
local function ownerOf(node)
	while node and (node._ctl or node._is_window) do
		if node.theme then
			return node
		end
		node = node._parent
	end
	return nil
end

-- The theme types to look in, for an item `node` asks for of `type` (its own type when "").
local function typesOf(node, type: string)
	local class = Class.nativeName(Class.classOf(node))
	local variation = node.theme_type_variation
	if type ~= "" and type ~= class and type ~= variation then
		return chainOf(type)
	end
	if variation == "" then
		return chainOf(class)
	end
	-- the first theme that knows the variation says what it is based on
	local owner = ownerOf(node)
	local themes = globals(M.db)
	local index = 0
	while true do
		local theme
		if owner then
			theme = owner.theme
			owner = ownerOf(owner._parent)
		else
			index += 1
			theme = themes[index]
			if not theme then
				return chainOf(class)
			end
		end
		if theme._bases[variation] then
			local chain = {}
			local name = variation
			while name and name ~= class and #chain < 32 do
				chain[#chain + 1] = name
				name = theme._bases[name]
			end
			return table.move(chainOf(class), 1, #chainOf(class), #chain + 1, chain)
		end
	end
end

local function search(node, kind: string, name: string, types)
	local owner = ownerOf(node)
	while owner do
		for _, type in types do
			local value = find(owner.theme, kind, name, type)
			if value ~= nil then
				return value
			end
		end
		owner = ownerOf(owner._parent)
	end
	for _, theme in globals(M.db) do
		for _, type in types do
			local value = find(theme, kind, name, type)
			if value ~= nil then
				return value
			end
		end
	end
	return nil
end

-- What nodes below `owner`, the nearest one with a theme, have in common, until M.forget(owner).
local function sharedOf(owner)
	local holder = owner or M
	local shared = rawget(holder, "_themeShared")
	if not shared then
		shared = { items = {}, found = {} }
		holder._themeShared = shared
	end
	return shared
end

-- The value of a theme item for `node`, whose own overrides are the caller's business. It is
-- looked for once per type below one theme: a change of a theme shows with the
-- NOTIFICATION_THEME_CHANGED that follows it, as in Godot.
function M.lookup(node, kind: string, name: string, type: string)
	local key = type
	local variation = node.theme_type_variation
	if type == "" or type == variation then
		key = Class.nativeName(Class.classOf(node))
		if variation ~= "" then
			key ..= "/" .. variation
		end
	end
	local found = sharedOf(ownerOf(node)).found
	local byKind = found[key]
	if not byKind then
		byKind = {}
		found[key] = byKind
	end
	local byName = byKind[kind]
	if not byName then
		byName = {}
		byKind[kind] = byName
	end
	local value = byName[name]
	if value == nil then
		value = search(node, kind, name, typesOf(node, type))
		if value == nil then
			value = fallback(kind)
		end
		byName[name] = value
	end
	return value
end

function M.has(node, kind: string, name: string, type: string): boolean
	return search(node, kind, name, typesOf(node, type)) ~= nil
end

-- The font of what has no theme of its own: the project's for a class, or the default font.
function M.fontOf(class: string)
	for _, theme in globals(M.db) do
		if theme:has_font("font", class) then
			return theme:get_font("font", class)
		end
	end
	return ThemeDB.get_default_theme(M.db):get_font("font", "")
end

function M.defaultOf(node, field: string)
	local owner = ownerOf(node)
	while owner do
		local value = owner.theme[field]
		if value and (field == "default_font" or value > 0) then
			return value
		end
		owner = ownerOf(owner._parent)
	end
	for _, theme in globals(M.db) do
		local value = theme[field]
		if value and (field == "default_font" or value > 0) then
			return value
		end
	end
	return nil
end

---------------------------------------------------------------------------------------------
-- the items a native class draws itself with
---------------------------------------------------------------------------------------------
-- M.bind(C, { field = "kind", field = "kind:item", field = "kind:item:Type" }): what
-- `M.items(node)` holds for a node of class C, besides what C inherits. The item is the
-- field's name when it is not given.
function M.bind(C, fields)
	local all = {}
	for _, entry in C._themeFields or {} do
		all[#all + 1] = entry
	end
	for field, what in fields do
		local kind, item, type = string.match(what, "^([%w_]+):?([%w_]*):?([%w_]*)$")
		all[#all + 1] = { field, kind, if item == "" then field else item, type }
	end
	C._themeFields = all
end

local function collect(node, into)
	for _, entry in node._themeFields do
		into[entry[1]] = M.lookup(node, entry[2], entry[3], entry[4])
	end
	return into
end

-- The items of a node: of its class in the default themes until it is first in a tree (as in
-- Godot, where a control learns of its overrides and themes with NOTIFICATION_THEME_CHANGED),
-- then its own. `items._derived` is for what a class works out from them. Nodes of one class below one theme share a table as long as they override
-- nothing.
function M.items(node)
	local items = rawget(node, "_themeItems")
	if items then
		return items
	end
	local class = Class.nativeName(Class.classOf(node))
	local variation = node.theme_type_variation
	if not rawget(node, "_themed") then
		items = M.defaults[class]
		if not items then
			items = {}
			for _, entry in node._themeFields do
				local types = chainOf(if entry[4] == "" then class else entry[4])
				local value
				for _, theme in globals(M.db) do
					for _, type in types do
						value = find(theme, entry[2], entry[3], type)
						if value ~= nil then
							break
						end
					end
					if value ~= nil then
						break
					end
				end
				items[entry[1]] = if value == nil then fallback(entry[2]) else value
			end
			M.defaults[class] = items
		end
		node._themeItems = items
		return items
	end
	local shared = sharedOf(ownerOf(node)).items
	local key = if variation == "" then class else class .. "/" .. variation
	items = shared[key]
	if not items then
		items = collect(node, {})
		shared[key] = items
	end
	local overrides = rawget(node, "_overrides")
	if overrides then
		local copied = false
		for _, entry in node._themeFields do
			local byName = overrides[entry[2]]
			local value = byName and byName[entry[3]]
			if value ~= nil and (entry[4] == "" or entry[4] == class or entry[4] == variation) then
				if not copied then
					items = table.clone(items)
					items._derived = nil
					copied = true
				end
				items[entry[1]] = value
			end
		end
	end
	node._themeItems = items
	return items
end

-- NOTIFICATION_THEME_CHANGED reached `node`: what it knew no longer holds.
function M.forget(node)
	node._themed = true
	node._themeItems = nil
	node._themeShared = nil
end

return M
