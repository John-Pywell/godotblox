--!nonstrict
--!native
-- Popup and PopupPanel (scene/gui/popup.cpp): windows that go away when another one gets the
-- events, with a click outside them for one, or with ui_cancel.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Variant = require("../../core/Variant")
local Object = require("../Object").Object
local Themes = require("../Theme")
local Windows = require("./Windows")

local vcreate = vector.create
local max, min = math.max, math.min
local Rect2 = Types.Rect2
local emit, defer = Object._emit, Signal.defer
local Window, whole = Windows.Window, Windows.whole
local ZERO = vcreate(0, 0, 0)
local VISIBILITY_CHANGED, THEME_CHANGED, SIZE_CHANGED = 30, 32, 1008
local LEFT, FULL_RECT, INTERNAL_FRONT = 1, 15, 1

---------------------------------------------------------------------------------------------
-- Popup
---------------------------------------------------------------------------------------------
local Popup = Class.native("Popup", Window)
Class.signal(Popup, "popup_hide")
Popup.wrap_controls = true
Popup.visible = false
Popup.transient = true
Popup.borderless = true
Popup.unresizable = true
Popup.minimize_disabled = true
Popup.maximize_disabled = true
Popup.popup_window = true
Popup.popup_wm_hint = true
Popup._up = false -- shown, and not on its way out

local function hide(self)
	if not rawget(self, "_freed") then
		self:hide()
	end
end

local function unwatch(self)
	for _, above in self._watched or {} do
		if not rawget(above, "_freed") then
			Variant.sig(above, "focus_entered"):disconnect(Variant.callable(self, "_parent_focused"))
		end
	end
	self._watched = nil
end

-- The windows it was opened from: it goes away when one of them gets the events.
local function watch(self)
	unwatch(self)
	local all = {}
	local above = Window._visible_above(self)
	while above do
		all[#all + 1] = above
		Variant.sig(above, "focus_entered"):connect(Variant.callable(self, "_parent_focused"))
		above = Window._visible_above(above)
	end
	self._watched = all
end

function Popup._close(self)
	self._up = false
	unwatch(self)
	defer(hide, self)
end

function Popup._parent_focused(self)
	if self._up and self.popup_window then
		self:_close()
	end
end

function Popup._input_from_window(self, event)
	if self.popup_window and event:is_action_pressed("ui_cancel", false, true) then
		self:_close()
	end
end

function Popup._on_note(self, what: number)
	Window._on_note(self, what)
	if what == VISIBILITY_CHANGED then
		if self.visible then
			watch(self)
			self._up = true
		else
			unwatch(self)
			emit(self, "popup_hide")
			self._up = false
		end
	end
end

function Popup._exit_native(self)
	unwatch(self)
	Window._exit_native(self)
end

-- Its rectangle, moved and cut to be inside the window that shows it. (_popup_adjust_rect)
function Popup._adjusted_rect(self)
	local host = self:_host_of()
	if not host then
		return nil
	end
	local screen = host:get_visible_rect().size
	local at, size = self.position, self:get_size()
	at = vector.max(vector.min(at, screen - size), ZERO)
	size = vector.min(size, screen)
	if self.max_size.x > 0 or self.max_size.y > 0 then
		size = vector.min(size, self.max_size)
	end
	return Rect2.new(at, whole(size))
end

---------------------------------------------------------------------------------------------
-- a panel that fills a popup, but for the room its shadow needs
---------------------------------------------------------------------------------------------
local M = { Popup = Popup }

-- The shadow is drawn inside the window: the panel keeps that far from its edges.
local function makeRoom(self)
	local panel, box = self._panel, Themes.items(self).panel
	local size = box.shadow_size or 0
	if size == 0 then
		panel:set_offsets_preset(FULL_RECT)
		return
	end
	local offset = box.shadow_offset
	panel:set_offset(0, max(0, size - offset.x))
	panel:set_offset(2, min(0, -size - offset.x))
	panel:set_offset(1, max(0, size - offset.y))
	panel:set_offset(3, min(0, -size - offset.y))
end
M.makeRoom = makeRoom

-- How much larger than its panel the window is.
local function room(self)
	local panel = self._panel
	return vcreate(panel.offset_left - panel.offset_right, panel.offset_top - panel.offset_bottom, 0)
end
M.room = room

function M.addPanel(self, class)
	local panel = Class.instantiate(class)
	self._panel = panel
	self:add_child(panel, false, INTERNAL_FRONT)
	panel:set_anchors_and_offsets_preset(FULL_RECT)
	return panel
end

-- The rectangle for the panel, widened by the shadow; the panel's is kept for when it hides.
function M.adjustedRect(self)
	local rect = Popup._adjusted_rect(self)
	if not rect then
		return nil
	end
	self._panelRect = rect
	makeRoom(self)
	local panel, scale = self._panel, self.content_scale_factor
	return Rect2.new(rect.position - vcreate(panel.offset_left, panel.offset_top, 0) * scale, rect.size + room(self) * scale)
end

-- Hidden, the window has the size of its panel. Returns whether popup() did not show it.
function M.shownOrHidden(self): boolean
	if self.visible then
		return self._panelRect == nil
	end
	self._panel:set_offsets_preset(FULL_RECT)
	local rect = self._panelRect
	if rect then
		self:set_position(rect.position)
		self:set_size(rect.size)
		self._panelRect = nil
	end
	return false
end

function M.sizeChanged(self)
	local rect = self._panelRect
	if rect and self.visible and rect.size + room(self) ~= self:get_size() then
		self._panelRect = nil
	end
end

-- Whether a press of the mouse is on the window but beside its panel: on the shadow.
function M.onShadow(self, event): boolean
	local scale = self.content_scale_factor
	local rect = self._panel:get_global_rect()
	return not Rect2.has_point(Rect2.new(rect.position * scale, rect.size * scale), event.position)
end

---------------------------------------------------------------------------------------------
-- PopupPanel
---------------------------------------------------------------------------------------------
local Panel = Class.native("PopupPanel", Popup)
Themes.bind(Panel, { panel = "stylebox" })
Panel.transparent = true

function Panel.__init(self)
	M.addPanel(self, Class.byName.Panel)
end

local function isContent(self, child): boolean
	return child._ctl and child ~= self._panel and not child.top_level
end

function Panel._contents_minimum(self)
	local size = ZERO
	for _, child in self._children do
		if isContent(self, child) then
			size = vector.max(size, child:get_combined_minimum_size())
		end
	end
	return size + room(self) + Themes.items(self).panel:get_minimum_size()
end

-- (_update_child_rects)
local function placeContents(self)
	local box, panel = Themes.items(self).panel, self._panel
	local at = box:get_offset() + vcreate(panel.offset_left, panel.offset_top, 0)
	local size = self:get_size() / self.content_scale_factor - box:get_minimum_size() - room(self)
	for _, child in self._children do
		if isContent(self, child) then
			child:set_position(at)
			child:set_size(size)
		end
	end
end

function Panel._adjusted_rect(self)
	local rect = M.adjustedRect(self)
	if rect then
		placeContents(self)
	end
	return rect
end

function Panel._input_from_window(self, event)
	if not self.popup_window then
		return
	end
	if event._kind == "button" and event.pressed and event.button_index == LEFT and M.onShadow(self, event) then
		self:_close()
	end
	Popup._input_from_window(self, event)
end

function Panel._on_note(self, what: number)
	Popup._on_note(self, what)
	if what == THEME_CHANGED then
		self._panel:add_theme_stylebox_override("panel", Themes.items(self).panel)
		if self.visible then
			makeRoom(self)
		end
		placeContents(self)
	elseif what == VISIBILITY_CHANGED then
		if M.shownOrHidden(self) then
			makeRoom(self)
		end
		placeContents(self)
	elseif what == SIZE_CHANGED then
		placeContents(self)
		M.sizeChanged(self)
	end
end

M.PopupPanel = Panel
return M
