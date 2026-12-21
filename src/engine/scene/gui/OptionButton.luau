--!nonstrict
--!native
-- OptionButton (scene/gui/option_button.cpp): a button that shows the chosen one of its items and
-- opens a PopupMenu with all of them.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Variant = require("../../core/Variant")
local Object = require("../Object").Object
local Themes = require("../Theme")
local Rects = require("./Rects")
local Button = require("./Buttons").Button
local PopupMenu = require("./PopupMenu").PopupMenu

local vcreate = vector.create
local max, abs = math.max, math.abs
local emit, defer = Object._emit, Signal.defer
local toInt = Rects.toInt
local WHITE = Types.Color.new(1, 1, 1, 1)
local THEME_CHANGED, TRANSLATION_CHANGED = 45, 2010
local INHERIT, ALWAYS = 0, 1 -- AutoTranslateMode
local NONE = -1
local LEFT, ON_PRESS, INTERNAL_FRONT = 0, 0, 1
local DRAW_NORMAL, DRAW_PRESSED, DRAW_HOVER, DRAW_DISABLED = 0, 1, 2, 3

local Option = Class.native("OptionButton", Button)
Class.signal(Option, "item_selected")
Class.signal(Option, "item_focused")
Themes.bind(Option, { arrow = "icon", arrow_margin = "constant", modulate_arrow = "constant" })
Option.alignment = LEFT
Option.action_mode = ON_PRESS
Option.toggle_mode = true
Option._current = NONE
Option._waiting = NONE -- a choice of the scene file, made before the items are there
Option._filled = false
Option._sizePending = false

local function hasArrow(items): boolean
	return items.arrow ~= Themes.db.fallback_icon
end

-- The size that is enough for every item.
local function measure(self)
	if rawget(self, "_freed") then
		return
	end
	self._sizePending = false
	if self.fit_to_longest_item then
		local size = Themes.items(self).normal:get_minimum_size()
		for _, item in self._menu._items do
			size = vector.max(size, self:_size_for(item.words, item.icon))
		end
		self._longest = size
	end
	self:update_minimum_size()
end

local function measureLater(self)
	if not self._sizePending then
		self._sizePending = true
		defer(measure, self)
	end
end

local function place(self)
	local items = Themes.items(self)
	self._marginRight = if hasArrow(items) then items.arrow:get_width() else 0
end

function Option.__init(self)
	local menu = Class.instantiate(PopupMenu)
	self._menu = menu
	self:add_child(menu, false, INTERNAL_FRONT)
	Variant.sig(menu, "index_pressed"):connect(Variant.callable(self, "_item_pressed"))
	Variant.sig(menu, "id_focused"):connect(Variant.callable(self, "_item_focused"))
	Variant.sig(menu, "popup_hide"):connect(Variant.callable(self, "_menu_hidden"))
	self:set_process_shortcut_input(true)
	place(self)
	measure(self)
end

Class.prop(Option, "fit_to_longest_item", true, function(self, v)
	if self.fit_to_longest_item ~= v then
		self.fit_to_longest_item = v
		measure(self)
	end
end)
Class.prop(Option, "allow_reselect", false)
Class.prop(Option, "disable_shortcuts", false)
Option.is_fit_to_longest_item = Option.get_fit_to_longest_item

---------------------------------------------------------------------------------------------
-- the choice
---------------------------------------------------------------------------------------------
local function choose(self, index: number, send: boolean)
	if index == self._current and not self.allow_reselect then
		return
	end
	local menu = self._menu
	if index ~= NONE and not menu._items[index + 1] then
		menu:get_item_text(index) -- says that there is no such item
		return
	end
	for i in menu._items do
		menu:set_item_checked(i - 1, i - 1 == index)
	end
	self._current = index
	self:set_text(if index == NONE then "" else menu:get_item_text(index))
	self:set_icon(if index == NONE then nil else menu:get_item_icon(index))
	if send and rawget(self, "_tree") then
		emit(self, "item_selected", index)
	end
end

function Option._item_pressed(self, index: number)
	choose(self, index, true)
end

function Option._item_focused(self, id: number)
	emit(self, "item_focused", self._menu:get_item_index(id))
end

function Option._menu_hidden(self)
	self:set_pressed(false)
end

function Option.select(self, index: number)
	choose(self, index, false)
end

function Option.get_selected(self): number
	return self._current
end

function Option._select_int(self, index: number)
	if index < NONE then
		return
	elseif index >= self._menu:get_item_count() then
		if not self._filled then
			self._waiting = index
		end
		return
	end
	choose(self, index, false)
end
Class.vprop(Option, "selected", Option.get_selected, Option._select_int)

function Option.get_selected_id(self): number
	return Option.get_item_id(self, self._current)
end

function Option.get_selected_metadata(self)
	return if self._current < 0 then nil else self._menu:get_item_metadata(self._current)
end

-- The text of the button is that of the item, translated the way the item is.
function Option._translated(self, text: string): string
	local item = self._menu._items[self._current + 1]
	local mode = if item then item.mode else INHERIT
	if mode == INHERIT then
		return self:atr(text)
	end
	return if mode == ALWAYS then self:tr(text) else text
end

---------------------------------------------------------------------------------------------
-- items
---------------------------------------------------------------------------------------------
function Option.get_popup(self)
	return self._menu
end

function Option.get_selectable_item(self, last: boolean?): number
	local items = self._menu._items
	local n = #items
	for i = 1, n do
		local index = if last then n + 1 - i else i
		if not items[index].disabled and not items[index].separator then
			return index - 1
		end
	end
	return NONE
end

function Option.has_selectable_items(self): boolean
	return Option.get_selectable_item(self) ~= NONE
end

-- The first item that can be chosen is.
local function added(self, first: boolean)
	if first then
		choose(self, self._menu:get_item_count() - 1, false)
	end
	measureLater(self)
end

function Option.add_item(self, text: string, id: number?)
	local first = not self:has_selectable_items()
	self._menu:add_radio_check_item(text, id)
	added(self, first)
end

function Option.add_icon_item(self, icon, text: string, id: number?)
	local first = not self:has_selectable_items()
	self._menu:add_icon_radio_check_item(icon, text, id)
	added(self, first)
end

for _, name in { "add_separator", "get_item_text", "get_item_icon", "get_item_index", "get_item_metadata", "get_item_tooltip",
	"get_item_auto_translate_mode", "is_item_disabled", "is_item_separator", "set_item_id", "set_item_metadata",
	"set_item_tooltip", "set_item_disabled" } do
	Option[name] = function(self, ...)
		return self._menu[name](self._menu, ...)
	end
end

function Option.get_item_id(self, index: number): number
	return if index == NONE then NONE else self._menu:get_item_id(index)
end

function Option.set_item_text(self, index: number, text: string)
	self._menu:set_item_text(index, text)
	if index == self._current then
		self:set_text(text)
	end
	measureLater(self)
end

function Option.set_item_icon(self, index: number, icon)
	self._menu:set_item_icon(index, icon)
	if index == self._current then
		self:set_icon(icon)
	end
	measureLater(self)
end

function Option.set_item_auto_translate_mode(self, index: number, mode: number)
	if index < 0 then
		index += self._menu:get_item_count()
	end
	self._menu:set_item_auto_translate_mode(index, mode)
	if index == self._current then
		self:set_text(self._menu:get_item_text(index))
	end
	measureLater(self)
end

Class.vprop(Option, "item_count", function(self): number
	return self._menu:get_item_count()
end, function(self, count: number)
	local menu = self._menu
	local before = menu:get_item_count()
	if count < 0 or count == before then
		return
	end
	if self._current > count - 1 then
		choose(self, count - 1, false)
	end
	menu:set_item_count(count)
	for i = before, count - 1 do
		menu:set_item_as_radio_checkable(i, true)
	end
	if not self._filled then
		self._filled = true
		self._current = self._waiting
	end
	measure(self)
end)

function Option.remove_item(self, index: number)
	self._menu:remove_item(index)
	if index == self._current then
		choose(self, NONE, false)
	end
	measureLater(self)
end

function Option.clear(self)
	self._menu:clear()
	self:set_text("")
	self:set_icon(nil)
	self._current = NONE
	measure(self)
end

-- "popup/item_0/text" and the like, in scene files and through set() and get()
function Option._setprop(self, key: string, value): boolean
	local own, digits = string.match(key, "^popup/(item_(%d+)/.+)$")
	if not own then
		return Button._setprop(self, key, value)
	end
	local set = self._menu:_setprop(own, value)
	local index = tonumber(digits)
	if index == self._current then
		self._current = NONE
		choose(self, index, false)
	end
	measureLater(self)
	return set
end

function Option._getprop(self, key: string)
	local own = string.match(key, "^popup/(item_%d+/.+)$")
	return if own then self._menu:_getprop(own) else Button._getprop(self, key)
end

---------------------------------------------------------------------------------------------
-- the button
---------------------------------------------------------------------------------------------
function Option.show_popup(self)
	if not rawget(self, "_tree") then
		return
	end
	local menu = self._menu
	local index = self._current
	if index == NONE or menu:is_item_disabled(index) then
		index = NONE
		for i, item in menu._items do
			if not item.disabled then
				index = i - 1
				break
			end
		end
	end
	if index ~= NONE then
		if self._byMouse then
			menu:scroll_to_item(index)
		else -- the keys go on from the chosen item
			menu:set_focused_item(index)
		end
	end
	local rect = self:get_screen_rect()
	menu:popup(Types.Rect2.new(rect.position + vcreate(0, rect.size.y, 0), vcreate(rect.size.x, 0, 0)))
end

function Option._pressed_native(self)
	if self._menu.visible then
		self._menu:hide()
	else
		self:show_popup()
	end
end

function Option._shortcut_native(self, event)
	if self.disable_shortcuts then
		return
	end
	if event:is_pressed() and not event:is_echo() and not self.disabled and self:is_visible_in_tree()
		and self._menu:activate_item_by_event(event, false) then
		self:accept_event()
		return
	end
	Button._shortcut_native(self, event)
end

function Option.get_minimum_size(self)
	local size = if self.fit_to_longest_item then self._longest else Button.get_minimum_size(self)
	local items = Themes.items(self)
	if not hasArrow(items) then
		return size
	end
	local padding, arrow = self:_largest_style(), items.arrow:get_size()
	local content = size - padding
	return padding + vcreate(content.x + arrow.x + max(0, items.h_separation), max(content.y, arrow.y), 0)
end

local function arrowColor(self, items)
	if items.modulate_arrow == 0 then
		return WHITE
	end
	local mode = self:get_draw_mode()
	if mode == DRAW_NORMAL then
		return if self:has_focus() then items.font_focus_color else items.font_color
	elseif mode == DRAW_PRESSED then
		return items.font_pressed_color
	elseif mode == DRAW_HOVER then
		return items.font_hover_color
	end
	return if mode == DRAW_DISABLED then items.font_disabled_color else items.font_hover_pressed_color
end

function Option._draw_native(self)
	Button._draw_native(self)
	local items = Themes.items(self)
	if hasArrow(items) then
		local arrow, size = items.arrow, self.size
		local y = toInt(abs((size.y - arrow:get_height()) / 2))
		arrow:draw(self._id, vcreate(size.x - arrow:get_width() - items.arrow_margin, y, 0), arrowColor(self, items))
	end
end

function Option._on_note(self, what: number)
	Button._on_note(self, what)
	if what == THEME_CHANGED or what == TRANSLATION_CHANGED then
		if what == TRANSLATION_CHANGED then
			self._menu:_retranslate() -- the menu itself is told after its parent
		end
		place(self)
		measure(self)
	end
end

function Option._visibility_changed(self)
	Button._visibility_changed(self)
	if not self:is_visible_in_tree() then
		self._menu:hide()
	end
end

return { OptionButton = Option }
