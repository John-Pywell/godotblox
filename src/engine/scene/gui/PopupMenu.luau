--!nonstrict
--!native
-- PopupMenu (scene/gui/popup_menu.cpp): a window with a list of items to choose from, with the
-- mouse, the keys and the gamepad.
--
-- An item is a table: text, words (the text, translated), id, check (0 none, 1 box, 2 radio),
-- checked, disabled, separator, icon, iconWidth, iconColor, accelerator, shortcut, global,
-- shortcutOff, echo, indent, metadata, tooltip, mode (AutoTranslateMode), language, direction,
-- states, state, and what drawing leaves in it: line and keys (TextLine), y and height.
--
-- Not here: submenus, and the menus of the operating system.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Variant = require("../../core/Variant")
local Platform = require("../../core/Platform")
local Keys = require("../../core/Keys")
local Object = require("../Object").Object
local Singletons = require("../Singletons")
local Fonts = require("../Fonts")
local Themes = require("../Theme")
local Popups = require("./Popups")
local Rects = require("./Rects")
local Containers = require("./Containers")
local Scroll = require("./Scroll")
local Control = require("../Control").Control

local vcreate = vector.create
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local Rect2, Color, Transform2D = Types.Rect2, Types.Color, Types.Transform2D
local emit = Object._emit
local toInt = Rects.toInt
local Popup = Popups.Popup
local ZERO = vcreate(0, 0, 0)
local WHITE = Color.new(1, 1, 1, 1)
local VISIBILITY_CHANGED, POST_POPUP, THEME_CHANGED, SIZE_CHANGED, TRANSLATION_CHANGED = 30, 31, 32, 1008, 2010
local LEFT, INTERNAL_FRONT, FULL_RECT, EXPAND_FILL = 1, 1, 15, 3
local INHERIT, ALWAYS = 0, 1 -- AutoTranslateMode
local BOX, RADIO = 1, 2
local CLICK_TIME = 400 -- ms: a button let go sooner after it opened the menu chooses nothing
local SEARCH_TIME = 2000 -- ms between typed letters that belong together
local REPEAT_DELAY, REPEAT_RATE = 0.5, 0.05 -- seconds, of a gamepad's direction held down

local Menu = Class.native("PopupMenu", Popup)
for _, name in { "id_pressed", "id_focused", "index_pressed", "menu_changed" } do
	Class.signal(Menu, name)
end
Themes.bind(Menu, {
	panel = "stylebox", hover = "stylebox", separator = "stylebox", labeled_separator_left = "stylebox",
	labeled_separator_right = "stylebox",
	v_separation = "constant", h_separation = "constant", indent = "constant", item_start_padding = "constant",
	item_end_padding = "constant", icon_max_width = "constant", outline_size = "constant", separator_outline_size = "constant",
	checked = "icon", checked_disabled = "icon", unchecked = "icon", unchecked_disabled = "icon", radio_checked = "icon",
	radio_checked_disabled = "icon", radio_unchecked = "icon", radio_unchecked_disabled = "icon",
	font = "font", font_size = "font_size", font_separator = "font", font_separator_size = "font_size",
	font_color = "color", font_hover_color = "color", font_disabled_color = "color", font_accelerator_color = "color",
	font_outline_color = "color", font_separator_color = "color", font_separator_outline_color = "color",
})
Menu.transparent = true
Menu._over = -1 -- the item under the mouse or chosen with the keys
Menu._scrolling = false -- a press on the scroll bar
Menu._mask = 0 -- the mouse buttons that were down when it opened
Menu._heldOpen = false -- it was opened with a button that is still down
Menu._openedAt = 0
Menu._repeat = REPEAT_DELAY
Menu._typed, Menu._typedAt = "", 0

Class.prop(Menu, "hide_on_item_selection", true)
Class.prop(Menu, "hide_on_checkable_item_selection", true)
Class.prop(Menu, "hide_on_state_item_selection", false)
Class.prop(Menu, "submenu_popup_delay", 0.3)
Class.prop(Menu, "allow_search", true)
Class.prop(Menu, "prefer_native_menu", false)
Class.prop(Menu, "system_menu_id", 0)
Menu.is_hide_on_item_selection = Menu.get_hide_on_item_selection
Menu.is_hide_on_checkable_item_selection = Menu.get_hide_on_checkable_item_selection
Menu.is_hide_on_state_item_selection = Menu.get_hide_on_state_item_selection
Menu.is_prefer_native_menu = Menu.get_prefer_native_menu

function Menu.is_native_menu(_self): boolean
	return false
end

local drawItems

function Menu.__init(self)
	self._items = {}
	local panel = Popups.addPanel(self, Containers.PanelContainer)
	local scroll = Class.instantiate(Scroll.ScrollContainer)
	scroll:set_anchors_and_offsets_preset(FULL_RECT)
	panel:add_child(scroll, false, INTERNAL_FRONT)
	local list = Class.instantiate(Control)
	list:set_anchors_and_offsets_preset(FULL_RECT)
	list.size_flags_horizontal, list.size_flags_vertical = EXPAND_FILL, EXPAND_FILL
	list._draw_native = function()
		drawItems(self)
	end
	scroll:add_child(list, false, INTERNAL_FRONT)
	self._scroll, self._list = scroll, list
end

---------------------------------------------------------------------------------------------
-- items
---------------------------------------------------------------------------------------------
local function translated(self, item, text: string): string
	if item.mode == INHERIT then
		return self:atr(text)
	end
	return if item.mode == ALWAYS then self:tr(text) else text
end

-- An item changed: how it looks, and with `sized` how much room it takes.
local function changed(self, sized: boolean?)
	self._list:queue_redraw()
	if sized then
		self:child_controls_changed()
	end
	emit(self, "menu_changed")
end

function Menu._shortcut_changed(self)
	for _, item in self._items do
		item.dirty = true
	end
	self._list:queue_redraw()
end

local function usesOf(self, shortcut): number
	local uses = 0
	for _, item in self._items do
		uses += if item.shortcut == shortcut then 1 else 0
	end
	return uses
end

local function useShortcut(self, item, shortcut)
	local call = Variant.callable(self, "_shortcut_changed")
	local old = item.shortcut
	if old == shortcut then
		return
	end
	if old and usesOf(self, old) == 1 then
		Variant.sig(old, "changed"):disconnect(call)
	end
	item.shortcut = shortcut
	if shortcut and usesOf(self, shortcut) == 1 then
		Variant.sig(shortcut, "changed"):connect(call)
	end
	item.dirty = true
end

local function newItem(id: number)
	return {
		text = "", words = "", id = id, check = 0, checked = false, disabled = false, separator = false,
		iconWidth = 0, iconColor = WHITE, accelerator = 0, global = false, shortcutOff = false, echo = false,
		indent = 0, tooltip = "", mode = INHERIT, language = "", direction = 3, states = 0, state = 0,
		y = 0, height = 0, dirty = true,
		line = Class.instantiate(Fonts.TextLine), keys = Class.instantiate(Fonts.TextLine),
	}
end

local function add(self, text: string, id: number?, accelerator: number?, check: number?, icon)
	local items = self._items
	local item = newItem(if id == nil or id == -1 then #items else id)
	item.text, item.words = text, self:atr(text)
	item.accelerator, item.check, item.icon = accelerator or 0, check or 0, icon
	items[#items + 1] = item
	changed(self, true)
	return item
end

function Menu.add_item(self, text, id, accelerator)
	add(self, text, id, accelerator)
end
function Menu.add_icon_item(self, icon, text, id, accelerator)
	add(self, text, id, accelerator, 0, icon)
end
function Menu.add_check_item(self, text, id, accelerator)
	add(self, text, id, accelerator, BOX)
end
function Menu.add_icon_check_item(self, icon, text, id, accelerator)
	add(self, text, id, accelerator, BOX, icon)
end
function Menu.add_radio_check_item(self, text, id, accelerator)
	add(self, text, id, accelerator, RADIO)
end
function Menu.add_icon_radio_check_item(self, icon, text, id, accelerator)
	add(self, text, id, accelerator, RADIO, icon)
end
function Menu.add_multistate_item(self, text, states, state, id, accelerator)
	local item = add(self, text, id, accelerator)
	item.states, item.state = states, state or 0
end

local function addShortcut(self, shortcut, id, global, echo, check, icon)
	local item = add(self, shortcut:get_name(), id, 0, check, icon)
	item.global, item.echo = global == true, echo == true
	useShortcut(self, item, shortcut)
end
function Menu.add_shortcut(self, shortcut, id, global, echo)
	addShortcut(self, shortcut, id, global, echo, 0)
end
function Menu.add_icon_shortcut(self, icon, shortcut, id, global, echo)
	addShortcut(self, shortcut, id, global, echo, 0, icon)
end
function Menu.add_check_shortcut(self, shortcut, id, global)
	addShortcut(self, shortcut, id, global, false, BOX)
end
function Menu.add_icon_check_shortcut(self, icon, shortcut, id, global)
	addShortcut(self, shortcut, id, global, false, BOX, icon)
end
function Menu.add_radio_check_shortcut(self, shortcut, id, global)
	addShortcut(self, shortcut, id, global, false, RADIO)
end
function Menu.add_icon_radio_check_shortcut(self, icon, shortcut, id, global)
	addShortcut(self, shortcut, id, global, false, RADIO, icon)
end

function Menu.add_separator(self, text: string?, id: number?)
	local item = newItem(id or -1)
	item.separator = true
	item.text, item.words = text or "", self:atr(text or "")
	table.insert(self._items, item)
	changed(self)
end

function Menu.clear(self)
	for _, item in self._items do
		useShortcut(self, item, nil)
	end
	table.clear(self._items)
	self._over = -1
	changed(self, true)
end

-- The item with an index; one that does not exist is an error.
local function at(self, index: number)
	local item = self._items[index + 1]
	if not item then
		Platform.warn(`PopupMenu: there is no item {index}, it has {#self._items}`)
	end
	return item
end

function Menu.remove_item(self, index: number)
	local item = at(self, index)
	if item then
		useShortcut(self, item, nil)
		table.remove(self._items, index + 1)
		changed(self, true)
	end
end

Class.vprop(Menu, "item_count", function(self): number
	return #self._items
end, function(self, count: number)
	local items = self._items
	local before = #items
	if count < 0 or count == before then
		return
	end
	for i = before, count + 1, -1 do
		useShortcut(self, items[i], nil)
		items[i] = nil
	end
	for i = before + 1, count do
		items[i] = newItem(i - 1)
	end
	changed(self, true)
end)

-- An index below 0 counts from the end when an item is changed.
local function fromEnd(self, index: number): number
	return if index < 0 then index + #self._items else index
end

-- set_item_<name>(index, value) and its getter. sized: whether the item may take other room.
local function field(name: string, key: string, missing, getter: string, sized: boolean?, alter)
	Menu["set_item_" .. name] = function(self, index: number, value)
		local item = at(self, fromEnd(self, index))
		if item and item[key] ~= value then
			item[key] = value
			if alter then
				alter(self, item)
			end
			changed(self, sized)
		end
	end
	Menu[getter] = function(self, index: number)
		local item = at(self, index)
		if item then
			return item[key]
		end
		return missing
	end
end
local function retranslate(self, item)
	item.words = translated(self, item, item.text)
	item.dirty = true
end
function Menu._retranslate(self)
	for _, item in self._items do
		retranslate(self, item)
	end
end
local function reshape(_self, item)
	item.dirty = true
end
field("text", "text", "", "get_item_text", true, retranslate)
field("auto_translate_mode", "mode", 0, "get_item_auto_translate_mode", false, retranslate)
field("text_direction", "direction", 3, "get_item_text_direction", false, reshape)
field("language", "language", "", "get_item_language", false, reshape)
field("icon", "icon", nil, "get_item_icon", true)
field("icon_max_width", "iconWidth", 0, "get_item_icon_max_width", true)
field("icon_modulate", "iconColor", WHITE, "get_item_icon_modulate")
field("checked", "checked", false, "is_item_checked", true)
field("id", "id", 0, "get_item_id", true)
field("accelerator", "accelerator", 0, "get_item_accelerator", true, reshape)
field("metadata", "metadata", nil, "get_item_metadata", true)
field("disabled", "disabled", false, "is_item_disabled", true)
field("as_separator", "separator", false, "is_item_separator")
field("tooltip", "tooltip", "", "get_item_tooltip")
field("indent", "indent", 0, "get_item_indent", true)
field("multistate", "state", -1, "get_item_multistate")
field("multistate_max", "states", -1, "get_item_multistate_max")
field("shortcut_disabled", "shortcutOff", false, "is_item_shortcut_disabled")

for name, kind in { checkable = BOX, radio_checkable = RADIO } do
	Menu["set_item_as_" .. name] = function(self, index: number, on: boolean)
		local item = at(self, fromEnd(self, index))
		if item then
			item.check = if on then kind else 0
			changed(self)
		end
	end
end

local function checkOf(self, index: number): number
	local item = at(self, index)
	return if item then item.check else 0
end
function Menu.is_item_checkable(self, index: number): boolean
	return checkOf(self, index) ~= 0
end
function Menu.is_item_radio_checkable(self, index: number): boolean
	return checkOf(self, index) == RADIO
end

function Menu.toggle_item_checked(self, index: number)
	Menu.set_item_checked(self, index, not Menu.is_item_checked(self, index))
end

function Menu.toggle_item_multistate(self, index: number)
	local item = at(self, index)
	if item and item.states > 0 then
		item.state += 1
		if item.state >= item.states then
			item.state = 0
		end
		changed(self)
	end
end

function Menu.set_item_shortcut(self, index: number, shortcut, global: boolean?)
	local item = at(self, fromEnd(self, index))
	if item then
		useShortcut(self, item, shortcut)
		item.global = global == true
		changed(self)
	end
end

function Menu.get_item_shortcut(self, index: number)
	local item = at(self, index)
	return item and item.shortcut
end

function Menu.get_item_index(self, id: number): number
	for i, item in self._items do
		if item.id == id then
			return i - 1
		end
	end
	return -1
end

-- "item_0/text" and the like, in scene files and through set() and get()
local SCENE_FIELDS = {
	text = { "set_item_text", "get_item_text" }, icon = { "set_item_icon", "get_item_icon" },
	checked = { "set_item_checked", "is_item_checked" }, id = { "set_item_id", "get_item_id" },
	disabled = { "set_item_disabled", "is_item_disabled" }, separator = { "set_item_as_separator", "is_item_separator" },
}
local function sceneField(key: string): (number?, string)
	local index, name = string.match(key, "^item_(%d+)/([%w_]+)$")
	return tonumber(index), name :: any
end

function Menu._setprop(self, key: string, value): boolean
	local index, name = sceneField(key)
	if name == "checkable" then
		if value == RADIO then
			Menu.set_item_as_radio_checkable(self, index, true)
		else
			Menu.set_item_as_checkable(self, index, value == BOX)
		end
		return true
	elseif SCENE_FIELDS[name] then
		self[SCENE_FIELDS[name][1]](self, index, value)
		return true
	end
	return Popup._setprop(self, key, value)
end

function Menu._getprop(self, key: string)
	local index, name = sceneField(key)
	if name == "checkable" then
		return checkOf(self, index :: number)
	elseif SCENE_FIELDS[name] then
		return self[SCENE_FIELDS[name][2]](self, index)
	end
	return Popup._getprop(self, key)
end

---------------------------------------------------------------------------------------------
-- how large the items are
---------------------------------------------------------------------------------------------
local function hasKeys(item): boolean
	return item.accelerator ~= 0 or item.shortcut ~= nil and item.shortcut:has_valid_event()
end

local function shape(item, items)
	if not item.dirty then
		return
	end
	item.dirty = false
	local font = if item.separator then items.font_separator else items.font
	local size = if item.separator then items.font_separator_size else items.font_size
	item.line:clear()
	item.line:add_string(item.words, font, size)
	local keys = ""
	if item.shortcut then
		keys = item.shortcut:get_as_text()
	elseif item.accelerator ~= 0 then
		keys = Keys.keycodeGetString(item.accelerator)
	end
	item.keys:clear()
	item.keys:add_string(keys, font, size)
end

local function iconSize(item, items)
	local icon = item.icon
	if not icon then
		return ZERO
	end
	local size = icon:get_size()
	local most = items.icon_max_width
	if item.iconWidth > 0 and (most <= 0 or item.iconWidth < most) then
		most = item.iconWidth
	end
	if most > 0 and size.x > most then
		return vcreate(most, size.y * most / size.x, 0)
	end
	return size
end

-- (_get_item_height)
local function heightOf(item, items): number
	local icon = toInt(iconSize(item, items).y)
	local text = toInt(item.line:get_size().y)
	if item.separator then
		local line = max(items.separator:get_minimum_size().y, items.labeled_separator_left:get_minimum_size().y,
			items.labeled_separator_right:get_minimum_size().y)
		return max(toInt(line), text, icon)
	end
	if item.check ~= 0 then
		icon = max(icon, items.checked:get_height(), items.radio_checked:get_height())
	end
	if text == 0 then
		text = toInt(items.font:get_height(items.font_size))
	end
	return max(text, icon)
end

function Menu._contents_minimum(self)
	local items = Themes.items(self)
	local widest, icons, keys, checks = 0, 0, 0, false
	local height = 0
	for _, item in self._items do
		shape(item, items)
		icons = max(icons, iconSize(item, items).x)
		checks = checks or item.check ~= 0 and not item.separator
		widest = max(widest, item.indent * items.indent + item.line:get_size().x)
		if hasKeys(item) then
			keys = max(keys, toInt(items.h_separation * 2 + item.keys:get_size().x))
		end
		height += heightOf(item, items) + items.v_separation
	end
	local width = self._scroll:get_v_scroll_bar():get_size().x + widest + icons + keys + items.item_start_padding + items.item_end_padding
	if checks then
		width += max(items.checked:get_width(), items.radio_checked:get_width()) + items.h_separation
	end
	local size = items.panel:get_minimum_size() + Popups.room(self) + vcreate(width, height, 0)
	local host = rawget(self, "_tree") and self:_host_of()
	local h = if host then min(size.y, host:get_visible_rect().size.y) else size.y
	return vcreate(size.x, ceil(h), 0)
end

---------------------------------------------------------------------------------------------
-- drawing
---------------------------------------------------------------------------------------------
local function drawLine(line, id, x: number, y: number, outline: number, outlineColor, color)
	local position = vcreate(x, y, 0)
	if outline > 0 and outlineColor.a > 0 then
		line:draw_outline(id, position, outline, outlineColor)
	end
	line:draw(id, position, color)
end

local function drawSeparator(item, items, id, x: number, y: number, width: number, h: number)
	local function rule(box, from: number, to: number)
		local high = toInt(box:get_minimum_size().y)
		box:draw(id, Rect2.new(from, y + floor((h - high) / 2), to - from, high))
	end
	local icon, text = iconSize(item, items), item.line:get_size()
	if item.words == "" and not item.icon then
		rule(items.separator, x, x + width)
		return
	end
	local content = toInt(text.x + items.h_separation * 2)
	if item.icon then
		content = toInt(content + icon.x + items.h_separation)
	end
	local centre, half = toInt(width / 2), toInt(content / 2)
	if centre - half > x then
		rule(items.labeled_separator_left, x, centre - half)
	end
	if centre + half < width then
		rule(items.labeled_separator_right, centre + half, width)
	end
	local left = toInt((width - text.x) / 2)
	if item.icon then
		left = toInt(left - (icon.x + items.h_separation) / 2)
		item.icon:draw_rect(id, Rect2.new(x + left, y + floor((h - icon.y) / 2), icon.x, icon.y), false, item.iconColor)
		left = toInt(left + icon.x + items.h_separation)
	end
	if item.words ~= "" then
		drawLine(item.line, id, left, y + floor((h - text.y) / 2), items.separator_outline_size, items.font_separator_outline_color,
			items.font_separator_color)
	end
end

local CHECKS = { "checked", "unchecked", "radio_checked", "radio_unchecked", "checked_disabled", "unchecked_disabled",
	"radio_checked_disabled", "radio_unchecked_disabled" }

function drawItems(self)
	local items = Themes.items(self)
	local list = self._list
	local id, width = list._id, list.size.x
	local total, icons, checks = 0, 0, false
	for _, item in self._items do
		shape(item, items)
		total += heightOf(item, items) + items.v_separation
		if not item.separator then
			icons = max(icons, iconSize(item, items).x)
			checks = checks or item.check ~= 0
		end
	end
	list:set_custom_minimum_size(vcreate(0, total, 0))
	if icons > 0 then
		icons += items.h_separation
	end
	local checkRoom = 0
	if checks then
		for _, name in CHECKS do
			checkRoom = max(checkRoom, items[name]:get_width())
		end
		checkRoom += items.h_separation
	end
	local y = 0
	for i, item in self._items do
		y += if i > 1 then items.v_separation else items.v_separation / 2
		local h = heightOf(item, items)
		local over = i - 1 == self._over
		if over then
			items.hover:draw(id, Rect2.new(0, y - toInt(items.v_separation / 2), width, h + items.v_separation))
		end
		local x = item.indent * items.indent
		if item.separator then
			drawSeparator(item, items, id, x, y, width, h)
		else
			x += items.item_start_padding
			if item.check ~= 0 then
				local name = (if item.check == RADIO then "radio_" else "") .. (if item.checked then "checked" else "unchecked")
					.. (if item.disabled then "_disabled" else "")
				local icon = items[name]
				icon:draw(id, vcreate(x, y + floor((h - icon:get_height()) / 2), 0), item.iconColor)
			end
			if item.icon then
				local size = iconSize(item, items)
				item.icon:draw_rect(id, Rect2.new(x + checkRoom, y + floor((h - size.y) / 2), size.x, size.y), false, item.iconColor)
			end
			local color = items.font_color
			if item.disabled then
				color = items.font_disabled_color
			elseif over then
				color = items.font_hover_color
			end
			drawLine(item.line, id, x + icons + checkRoom, y + floor((h - item.line:get_size().y) / 2), items.outline_size,
				items.font_outline_color, color)
		end
		if hasKeys(item) then
			local size = item.keys:get_size()
			drawLine(item.keys, id, width - size.x - items.item_end_padding, y + floor((h - size.y) / 2), items.outline_size,
				items.font_outline_color, if over then items.font_hover_color else items.font_accelerator_color)
		end
		item.y, item.height = y, h
		y += h
	end
end

---------------------------------------------------------------------------------------------
-- the item the player is at
---------------------------------------------------------------------------------------------
function Menu.scroll_to_item(self, index: number)
	local item = at(self, index)
	if not item then
		return
	end
	local scroll = self._scroll
	local above, height = toInt(item.y) - scroll:get_v_scroll(), toInt(scroll.size.y)
	if above < 0 then
		scroll:set_v_scroll(toInt(item.y))
	elseif above + item.height > height then
		scroll:set_v_scroll(toInt(item.y + item.height - height))
	end
end

function Menu.set_focused_item(self, index: number)
	if index ~= -1 and not at(self, index) or self._over == index then
		return
	end
	self._over = index
	if index ~= -1 then
		Menu.scroll_to_item(self, index)
	end
	self._list:queue_redraw()
end

function Menu.get_focused_item(self): number
	return self._over
end

local function focusItem(self, index: number)
	self._over = index
	emit(self, "id_focused", self._items[index + 1].id)
	Menu.scroll_to_item(self, index)
	self._list:queue_redraw()
end

-- To the next item that can be chosen, in a circle; step: 1 or -1.
local function moveFocus(self, step: number): boolean
	local items = self._items
	local n = #items
	local from = self._over + step
	if from >= n then
		from = 0
	elseif from < 0 then
		from = n - 1
	end
	for i = 0, n - 1 do
		local index = (from + i * step) % n
		local item = items[index + 1]
		if not item.separator and not item.disabled then
			focusItem(self, index)
			return true
		end
	end
	return false
end

-- The item at a position in the window, -1 for none. (_get_mouse_over)
local function itemAt(self, position): number
	local scroll, list = self._scroll, self._list
	local inverse = Transform2D.affine_inverse(scroll:get_global_transform_with_canvas())
	local p = Transform2D.xform(inverse, position / self.content_scale_factor)
	local shown = Rect2.intersection(Rect2.new(ZERO, scroll.size), Rect2.new(list.position, list.size))
	if not Rect2.has_point(shown, p) then
		return -1
	end
	local items = Themes.items(self)
	local y, bottom = p.y - list.position.y, 0
	for i, item in self._items do
		bottom += items.v_separation + heightOf(item, items)
		if bottom > y then
			return i - 1
		end
	end
	return -1
end

local function mouseOver(self, position)
	local index = itemAt(self, position)
	local item = self._items[index + 1]
	if not item or item.separator or item.disabled then
		index = -1
	end
	if index ~= self._over then
		self._over = index
		self._list:queue_redraw()
	end
end

function Menu.activate_item(self, index: number)
	local item = at(self, index)
	if not item or item.separator then
		return
	end
	local hides = self.hide_on_item_selection
	if item.check ~= 0 then
		hides = self.hide_on_checkable_item_selection
	elseif item.states > 0 then
		hides = self.hide_on_state_item_selection
	end
	if hides then
		self:hide()
	end
	emit(self, "id_pressed", if item.id >= 0 then item.id else index)
	emit(self, "index_pressed", index)
end

-- Whether a key is the shortcut of an item, which is then activated.
function Menu.activate_item_by_event(self, event, globalOnly: boolean?): boolean
	local code = if event._kind == "key" then event:get_keycode_with_modifiers() else 0
	for i, item in self._items do
		if item.disabled or item.shortcutOff or not item.echo and event:is_echo() then
			continue
		end
		local shortcut = item.shortcut
		if shortcut and shortcut:matches_event(event) and (item.global or not globalOnly)
			or code ~= 0 and item.accelerator == code then
			Menu.activate_item(self, i - 1)
			return true
		end
	end
	return false
end

---------------------------------------------------------------------------------------------
-- input
---------------------------------------------------------------------------------------------

-- The part of the panel where items are, in the window's coordinates.
local function clickable(self)
	local rect = self._panel:get_global_rect()
	local box = Themes.items(self).panel
	local bar = self._scroll:get_v_scroll_bar()
	local size = rect.size - vcreate(box:get_margin(0) + box:get_margin(2), box:get_margin(1) + box:get_margin(3), 0)
	if bar:is_visible_in_tree() then
		size -= vcreate(toInt(bar:get_size().x), 0, 0)
	end
	local scale = self.content_scale_factor
	return Rect2.new((rect.position + vcreate(box:get_margin(0), box:get_margin(1), 0)) * scale, size * scale)
end

-- Whether the event is a press of a direction, of the keys or the gamepad.
local function directed(self, event, action: string, step: number): boolean
	if not event:is_action(action, true) or not event:is_pressed() then
		return false
	end
	if event._kind == "joybutton" or event._kind == "joyaxis" then
		if not Class.byName.Input.is_action_just_pressed_by_event(action, event, true) then
			return true
		end
		self:set_process_internal(true)
	end
	if moveFocus(self, step) then
		self:set_input_as_handled()
	end
	return true
end

local function keyed(self, event)
	if directed(self, event, "ui_down", 1) or directed(self, event, "ui_up", -1) then
		return
	end
	local item = self._items[self._over + 1]
	if event:is_action("ui_accept", true) and event:is_pressed() and item and not item.separator then
		Menu.activate_item(self, self._over)
		self:set_input_as_handled()
	end
end

-- (the button that opened the menu chooses an item too, when it is let go over one)
local function clicked(self, event)
	local button = event.button_index
	local bit = if button > 0 then bit32.lshift(1, button - 1) else 0
	if button ~= LEFT and bit32.band(self._mask, bit) == 0 then
		return
	end
	local area = clickable(self)
	if event:is_pressed() then
		self._heldOpen = false
		self._scrolling = event.position.x > area.position.x + area.size.x
		if self.popup_window and Popups.onShadow(self, event) then
			self:_close()
		elseif Rect2.has_point(area, event.position) then
			mouseOver(self, event.position)
		end
		return
	end
	if self._scrolling then
		self._scrolling = false
		return
	end
	local held = self._heldOpen
	self._heldOpen = false
	self._mask = 0
	if not Rect2.has_point(area, event.position) or held and Singletons.Time.get_ticks_msec() - self._openedAt < CLICK_TIME then
		return
	end
	local index = itemAt(self, event.position)
	if index < 0 then
		if not held then
			self:hide()
		end
		return
	end
	local item = self._items[index + 1]
	if not item.separator and not item.disabled then
		Menu.activate_item(self, index)
	end
end

-- Typed letters look for an item that begins with them, from the one after the chosen one on.
local function searched(self, event)
	local now = Singletons.Time.get_ticks_msec()
	local letter = utf8.char(event.unicode)
	if now - self._typedAt > SEARCH_TIME then
		self._typed = ""
	end
	self._typedAt = now
	if letter ~= self._typed then
		self._typed ..= letter
	end
	local typed = string.lower(self._typed)
	local items, over = self._items, self._over
	local n = #items
	for i = 1, if over <= 0 then n - 1 - over else n - 1 do
		local index = (over + i) % n
		if string.sub(string.lower(items[index + 1].text), 1, #typed) == typed then
			focusItem(self, index)
			self:set_input_as_handled()
			return
		end
	end
end

function Menu._input_from_window(self, event)
	local kind = event._kind
	if kind == "button" then
		clicked(self, event)
	elseif kind == "motion" then
		local velocity = event.velocity
		local still = math.abs(velocity.x) < 0.00001 and math.abs(velocity.y) < 0.00001
		if not still and (self._over ~= -1 or Rect2.has_point(clickable(self), event.position)) then
			mouseOver(self, event.position)
		end
	elseif #self._items > 0 then
		keyed(self, event)
		if self.allow_search and kind == "key" and event.unicode ~= 0 and event:is_pressed() then
			searched(self, event)
		end
	end
	Popup._input_from_window(self, event)
end

-- A direction of the gamepad that is held down goes on from item to item.
function Menu._internal_process(self, delta: number)
	local Input = Class.byName.Input
	if not self._focused then
		return
	elseif Input.is_action_just_released("ui_up") or Input.is_action_just_released("ui_down") then
		self._repeat = REPEAT_DELAY
		self:set_process_internal(false)
		return
	end
	self._repeat -= delta
	if self._repeat > 0 or #self._items == 0 then
		return
	end
	for action, step in { ui_down = 1, ui_up = -1 } do
		if Input.is_action_pressed(action) then
			self._repeat += REPEAT_RATE
			moveFocus(self, step)
		end
	end
end

function Menu.get_tooltip(self, position): string
	local item = self._items[itemAt(self, position) + 1]
	return if item then item.tooltip else ""
end

---------------------------------------------------------------------------------------------
-- the window
---------------------------------------------------------------------------------------------
function Menu._pre_popup(self)
	local parent = self._parent
	local scale = 1
	if parent and parent._is_canvas_item then
		local by = Transform2D.get_scale(parent:get_global_transform_with_canvas())
		scale = min(by.x, by.y)
	end
	self:set_content_scale_factor(scale)
	local least = self:get_contents_minimum_size() * scale
	self:set_min_size(vcreate(least.x, ceil(least.y), 0))
	self:reset_size()
end

function Menu.popup(self, rect)
	self._openedAt = Singletons.Time.get_ticks_msec()
	Popup.popup(self, rect)
end

Menu._adjusted_rect = Popups.adjustedRect

function Menu._on_note(self, what: number)
	Popup._on_note(self, what)
	if what == THEME_CHANGED or what == TRANSLATION_CHANGED then
		if what == THEME_CHANGED then
			self._panel:add_theme_stylebox_override("panel", Themes.items(self).panel)
			if self.visible then
				Popups.makeRoom(self)
			end
		end
		self:_retranslate()
		changed(self, true)
	elseif what == SIZE_CHANGED then
		Popups.sizeChanged(self)
	elseif what == POST_POPUP then
		self._openedAt = Singletons.Time.get_ticks_msec()
		self._mask = Class.byName.Input.get_mouse_button_mask()
		self._heldOpen = self._mask ~= 0
	elseif what == VISIBILITY_CHANGED then
		if not self.visible then
			if self._over >= 0 then
				self._over = -1
				self._list:queue_redraw()
			end
			self:set_process_internal(false)
		end
		if Popups.shownOrHidden(self) then
			Popups.makeRoom(self)
		end
	end
end

return { PopupMenu = Menu }
