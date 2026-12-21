--!nonstrict
--!native
-- Window (scene/main/window.cpp) and the part of scene/main/viewport.cpp that shows windows
-- inside another one: the main window shows every other window of the game.
--
-- A window shown in a viewport is drawn above all its canvases, in its own coordinates, and ends
-- at its edges. `viewport._windows` lists them from back to front, `viewport._windowFocus` is the
-- one that takes every event, `viewport._windowOver` the one under the mouse.
--
-- Without a title bar, a border and what the player does with them: a window looks the way a
-- borderless one does. `exclusive` does not keep other windows from getting events.
--
-- A class derived from Window may define
--   _input_from_window(self, event)   an event of the window, before its nodes get it
--   _contents_minimum(self)           the size its contents need, which popup() and wrap_controls ask for
--   _pre_popup(self), _adjusted_rect(self)   steps of popup()
-- and hears of what happens to it in `_on_note`.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Object = require("../Object").Object
local Node = require("../Node")
local CanvasItems = require("../CanvasItem")
local Themes = require("../Theme")
local Singletons = require("../Singletons")
local Rects = require("./Rects")
local Gui = require("./Gui")
local Control = require("../Control").Control

local vcreate = vector.create

local Rect2, Transform2D = Types.Rect2, Types.Transform2D
local toInt = Rects.toInt
local emit, note, defer = Object._emit, Object.notification, Signal.defer
local Viewport, CanvasItem = CanvasItems.Viewport, CanvasItems.CanvasItem
local ZERO = vcreate(0, 0, 0)
local ONE = vcreate(1, 1, 0)
local LAYER = 1024 -- Viewport::SUBWINDOW_CANVAS_LAYER: windows are above every CanvasLayer
local LEFT, INTERNAL = 1, -2
local LOWEST_Z, MOUSE_FILTER_IGNORE, FULL_RECT, INTERNAL_FRONT = -4096, 2, 15, 1
local VISIBILITY_CHANGED, POST_POPUP, THEME_CHANGED = 30, 31, 32
local FOCUS_IN, FOCUS_OUT, SIZE_CHANGED, MOUSE_LEFT = 1004, 1005, 1008, 1011

local Window = Class.native("Window", Viewport)
Window._is_window = true
Window.MODE_WINDOWED = 0
Window.MODE_MINIMIZED = 1
Window.MODE_MAXIMIZED = 2
Window.MODE_FULLSCREEN = 3
Window.MODE_EXCLUSIVE_FULLSCREEN = 4
Window.CONTENT_SCALE_MODE_DISABLED = 0
Window.CONTENT_SCALE_MODE_CANVAS_ITEMS = 1
Window.CONTENT_SCALE_MODE_VIEWPORT = 2
Window.CONTENT_SCALE_ASPECT_KEEP = 1
for _, name in { "close_requested", "focus_entered", "focus_exited", "window_input", "files_dropped", "mouse_entered",
	"mouse_exited", "go_back_requested", "visibility_changed", "about_to_popup", "theme_changed", "dpi_changed",
	"titlebar_changed" } do
	Class.signal(Window, name)
end
Window._isMain = false -- the main window: its size is the screen's, and it is always visible
Window._host = nil -- the viewport it is shown in, while it is
Window._ground = false -- drawn behind the contents
Window._focused = false
Window._hasPicture = false -- whether it was shown when its size was settled last
Window._input_from_window = false
Window._get_contents_minimum_size = false -- a script's
-- What the renderer reads of a canvas: a window shown is a canvas of its host.
Window.layer = LAYER
Window.offset = ZERO
Window.rotation = 0
Window.scale = ONE
Window.follow_viewport_enabled = false
Control._theme_members(Window)

function Window.__init(self)
	self._windowSize = vcreate(100, 100, 0)
	self._size = vcreate(512, 512, 0) -- until the size of the window is settled for the first time
end

Class.prop(Window, "title", "")
Class.prop(Window, "mode", 0)
Class.prop(Window, "content_scale_mode", 2)
Class.prop(Window, "content_scale_aspect", 1)
Class.prop(Window, "content_scale_size", ZERO)
Class.prop(Window, "current_screen", 0)
Class.prop(Window, "exclusive", false)
Class.prop(Window, "transient", false)

local FLAGS = { [0] = "unresizable", "borderless", "always_on_top", "transparent", "unfocusable", "popup_window",
	"extend_to_title", "mouse_passthrough", "sharp_corners", "exclude_from_capture", "popup_wm_hint",
	"minimize_disabled", "maximize_disabled" }
for i = 0, #FLAGS do
	Class.prop(Window, FLAGS[i], false)
end

function Window.set_flag(self, flag: number, on: boolean)
	self[FLAGS[flag]] = on
end

function Window.get_flag(self, flag: number): boolean
	return self[FLAGS[flag]]
end

local function whole(v)
	return vcreate(toInt(v.x), toInt(v.y), 0)
end

---------------------------------------------------------------------------------------------
-- the windows of a viewport
---------------------------------------------------------------------------------------------

-- The viewport that shows a window: the nearest above it that shows windows.
local function hostOf(window)
	local above = window._parent
	while above do
		local viewport = Node.get_viewport(above)
		if viewport._is_window and not viewport._parent or viewport.gui_embed_subwindows then
			return viewport
		end
		above = viewport._parent
	end
	return nil
end

Window._host_of = hostOf

local function order(host)
	for i, window in host._windows do
		window.layer = LAYER + i - 1
	end
end

local function toFront(host, window)
	local list = host._windows
	table.remove(list, table.find(list, window))
	table.insert(list, window)
	order(host)
end

-- A notification for a window and the nodes in it, not for the windows in it.
local function tellAll(node, what: number)
	note(node, what)
	for _, child in table.clone(node._children) do
		if not child._is_window then
			tellAll(child, what)
		end
	end
end

local function focusIn(window)
	window._focused = true
	tellAll(window, FOCUS_IN)
	emit(window, "focus_entered")
end

local function focusOut(window)
	window._focused = false
	tellAll(window, FOCUS_OUT)
	emit(window, "focus_exited")
end

-- Gives the events of a viewport to one of its windows; to its own nodes again when nil.
-- (_sub_window_grab_focus)
local function focusOn(host, window)
	local old = host._windowFocus
	if not window or window.unfocusable then
		if old then
			focusOut(old)
			host._windowFocus = nil
		end
		if window then
			toFront(host, window)
		elseif host._is_window then
			focusIn(host)
		end
		return
	elseif old == window then
		return
	end
	if old then
		focusOut(old)
	elseif host._is_window then
		focusOut(host)
	end
	host._windowFocus = window
	focusIn(window)
	if window._host == host then
		toFront(host, window)
	end
end

local function mouseLeft(window)
	local gui = rawget(window, "_gui")
	if gui and gui.over then
		Gui.leave(window, nil)
	end
	note(window, MOUSE_LEFT)
end

-- What is behind the contents of a window that is not `transparent`.
local function ground(window)
	local behind = window._ground
	if not behind and not window.transparent then
		behind = Class.instantiate(Class.byName.ColorRect)
		behind.z_index, behind.z_as_relative = LOWEST_Z, false
		behind:set_mouse_filter(MOUSE_FILTER_IGNORE)
		behind:set_anchors_preset(FULL_RECT)
		window._ground = behind
		window:add_child(behind, false, INTERNAL_FRONT)
	end
	if behind then
		behind:set_visible(not window.transparent)
		behind:set_color(Singletons.RenderingServer.get_default_clear_color())
	end
end

local function enter(host, window)
	ground(window)
	window._host = host
	host._windows = host._windows or {}
	table.insert(host._windows, window)
	host._layers[window] = true
	order(host)
	if not window.unfocusable then
		focusOn(host, window)
	end
end

-- (get_parent_visible_window)
local function visibleAbove(window)
	local above = window._parent
	while above do
		local viewport = Node.get_viewport(above)
		if viewport._is_window and viewport.visible then
			return viewport
		end
		above = viewport._parent
	end
	return nil
end
Window._visible_above = visibleAbove

local function leave(host, window)
	if host._windowOver == window then
		mouseLeft(window)
		host._windowOver = nil
	end
	local list = host._windows
	table.remove(list, table.find(list, window))
	host._layers[window] = nil
	window._host = nil
	if host._windowFocus == window then
		focusOut(window)
		local above = visibleAbove(window) or host
		host._windowFocus = if table.find(list, above) then above else nil
		if above._is_window then
			focusIn(above)
		end
	end
end

local function covers(window, p): boolean
	local at, size = window.position, window._windowSize
	return p.x >= at.x and p.y >= at.y and p.x < at.x + size.x and p.y < at.y + size.y
end

-- Whether the mouse is over a window of the viewport, which is then told. (_update_mouse_over)
function Gui.overWindow(host, position): boolean
	local list = host._windows
	local over = host._windowOver
	for i = #list, 1, -1 do
		local window = list[i]
		if covers(window, position) then
			local gui = rawget(host, "_gui")
			if gui and gui.over then
				Gui.leave(host, nil)
			end
			if window ~= over then
				if over then
					mouseLeft(over)
				end
				host._windowOver = window
			end
			window._mouse = (position - window.position) / window.content_scale_factor
			Gui.mouseAt(window, window._mouse)
			return true
		end
	end
	if over then
		mouseLeft(over)
		host._windowOver = nil
	end
	return false
end

-- (_window_input)
local function give(window, event)
	event = event:xformed_by(Transform2D.IDENTITY, -window.position)
	local own = window._input_from_window
	if own then
		own(window, event)
	end
	if not rawget(window, "_tree") then
		return
	end
	if event.device ~= INTERNAL then
		emit(window, "window_input", event)
	end
	if rawget(window, "_tree") then
		local scale = window.content_scale_factor
		window:push_input(if scale == 1 then event else event:xformed_by(Transform2D.scaled(Transform2D.IDENTITY, ONE / scale)))
	end
end

-- Gives an event of the viewport to a window in it; false: it is for the viewport's own nodes.
-- (_sub_windows_forward_input)
function Gui.toWindow(host, event): boolean
	local list = host._windows
	local kind = event._kind
	if kind == "button" and event.button_index == LEFT and event:is_pressed() then
		local clicked
		for i = #list, 1, -1 do
			if covers(list[i], event.position) then
				clicked = list[i]
				break
			end
		end
		if clicked then
			focusOn(host, clicked)
		elseif host._windowFocus then
			focusOn(host, nil)
		end
	end
	local focused = host._windowFocus
	if focused then
		give(focused, event)
		return true
	end
	if kind == "button" or kind == "motion" then
		for i = #list, 1, -1 do
			local window = list[i]
			if window.unfocusable and not window.mouse_passthrough and covers(window, event.position) then
				give(window, event)
				return true
			end
		end
	end
	return false
end

---------------------------------------------------------------------------------------------
-- size and position
---------------------------------------------------------------------------------------------
Class.prop(Window, "position", ZERO, function(self, v)
	v = whole(v)
	self.position = v
	self.offset = v
end)

function Window._contents_minimum(self)
	local size = ZERO
	for _, child in self._children do
		if child._ctl then
			size = vector.max(size, whole(child.position) + whole(child:get_combined_minimum_size()))
		end
	end
	return size * self.content_scale_factor -- leastSize multiplies once more, as Godot does
end

function Window.get_contents_minimum_size(self)
	local own = self._get_contents_minimum_size
	return if own then own(self) else self:_contents_minimum()
end

-- (get_clamped_minimum_size)
local function leastSize(self)
	if not self.wrap_controls then
		return self.min_size
	end
	return whole(vector.max(self.min_size, self:get_contents_minimum_size() * self.content_scale_factor))
end

local function clamped(self, size)
	size = vector.max(size, leastSize(self))
	return if self.max_size ~= ZERO then vector.min(size, self.max_size) else size
end

-- (_update_viewport_size)
local function updateViewport(self)
	local size, shown = self._windowSize / self.content_scale_factor, self._host ~= nil
	if size ~= self._size or shown ~= self._hasPicture then
		self._hasPicture = shown
		Viewport._resize(self, size)
	end
	note(self, SIZE_CHANGED)
end

-- (_update_window_size)
local function updateSize(self)
	if self._isMain then
		return
	end
	local size = clamped(self, self._windowSize)
	if self._host then
		size = vector.max(size, ONE)
	end
	self._windowSize = size
	updateViewport(self)
end

-- The main window has the size of the screen; one that is asked for does not change that.
Class.vprop(Window, "size", function(self)
	return if self._isMain then self._askedSize or self._size else self._windowSize
end, function(self, v)
	if self._isMain then
		self._askedSize = v
	else
		self._windowSize = whole(v)
		updateSize(self)
	end
end)
for _, name in { "min_size", "max_size" } do
	Class.prop(Window, name, ZERO, function(self, v)
		v = whole(vector.max(v, ZERO))
		if self[name] ~= v then
			self[name] = v
			updateSize(self)
		end
	end)
end
Class.prop(Window, "content_scale_factor", 1, function(self, v)
	if v > 0 then
		self.content_scale_factor = v
		if not self._isMain then
			self.scale = vcreate(v, v, 0)
			updateViewport(self)
		end
	end
end)

function Window.reset_size(self)
	self:set_size(ZERO)
end

local function updateControls(self)
	if self._controlsChanged and not rawget(self, "_freed") then
		self._controlsChanged = false
		updateSize(self)
	end
end
Window._controlsChanged = false

-- What is in the window needs another size: a window that wraps its controls grows for it.
function Window.child_controls_changed(self)
	if rawget(self, "_tree") and self.visible and not self._controlsChanged and not self._isMain then
		self._controlsChanged = true
		defer(updateControls, self)
	end
end

function Window._child_controls_changed(self)
	if self.wrap_controls then
		Window.child_controls_changed(self)
	end
end

Class.prop(Window, "wrap_controls", false, function(self, v)
	self.wrap_controls = v
	if rawget(self, "_tree") then
		self._controlsChanged = false
		updateSize(self)
	end
end)

-- From the window's coordinates to those of the screen. (get_popup_base_transform)
function Window._in_screen(self)
	if self._isMain then
		return Transform2D.IDENTITY
	end
	return Transform2D.new(0, self.scale, 0, self.position)
end

---------------------------------------------------------------------------------------------
-- showing and hiding
---------------------------------------------------------------------------------------------
Class.prop(Window, "visible", true, function(self, v)
	v = v and true or false
	if self.visible == v then
		return
	elseif not rawget(self, "_tree") then
		self.visible = v
		return
	elseif self._isMain then
		return
	end
	self.visible = v
	self._controlsChanged = false
	if v then
		local host = hostOf(self)
		if host then
			enter(host, self)
		end
	elseif self._host then
		leave(self._host, self)
	end
	updateSize(self)
	if not v then
		self._focused = false
	end
	note(self, VISIBILITY_CHANGED)
	emit(self, "visibility_changed")
	for _, child in table.clone(self._children) do
		if child._is_canvas_item and child.visible then
			CanvasItem._propagate_visibility(child, v)
		end
	end
end)

function Window.show(self)
	self:set_visible(true)
end

function Window.hide(self)
	self:set_visible(false)
end

function Window.is_visible(self): boolean
	return self.visible
end

function Window._pre_popup(_self) end

function Window._adjusted_rect(_self)
	return nil
end

local function empty(rect): boolean
	return rect == nil or rect.position == ZERO and rect.size == ZERO
end

function Window.popup(self, rect)
	if self._isMain then
		return
	end
	emit(self, "about_to_popup")
	self:_pre_popup()
	updateSize(self)
	local host = hostOf(self)
	local screen = if host then host:get_visible_rect().size else self._windowSize
	if not empty(rect) then
		self:set_position(rect.position)
		self:set_size(vector.min(whole(rect.size), Singletons.DisplayServer.screen_get_usable_rect().size))
	end
	local adjusted = self:_adjusted_rect()
	if adjusted then
		self:set_position(adjusted.position)
		self:set_size(adjusted.size)
	end
	self.transient = true
	self:set_visible(true)
	local at, size = self.position, self._windowSize
	if at.x >= screen.x or at.y >= screen.y or at.x + size.x <= 0 or at.y + size.y <= 0 then
		self:set_position((screen - size) / 2)
	end
	note(self, POST_POPUP)
end

local function centred(self, size)
	local screen = hostOf(self):get_visible_rect().size
	size = clamped(self, whole(size))
	self:popup(Rect2.new(whole((screen - size) / 2), size))
end

function Window.popup_centered(self, least)
	centred(self, if least and least ~= ZERO then least else self._windowSize)
end

function Window.popup_centered_ratio(self, ratio: number?)
	centred(self, hostOf(self):get_visible_rect().size * (ratio or 0.8))
end

function Window.popup_centered_clamped(self, size, ratio: number?)
	local most = whole(hostOf(self):get_visible_rect().size * (ratio or 0.75))
	centred(self, vector.min(most, if size and size ~= ZERO then size else self._windowSize))
end

function Window.popup_on_parent(self, rect)
	self:popup(rect)
end

function Window.move_to_center(self)
	local host = not self._isMain and hostOf(self)
	if host then
		self:set_position((host:get_visible_rect().size - self._windowSize) / 2)
	end
end

function Window.grab_focus(self)
	if self._host then
		focusOn(self._host, self)
	end
end

-- The main window keeps the focus of the player's system while a window in it takes the events.
function Window.has_focus(self): boolean
	return self._isMain or self._focused
end

function Window.is_embedded(self): boolean
	return not self._isMain and hostOf(self) ~= nil
end

function Window.is_popup(self): boolean
	return self.popup_window or self.unfocusable
end

function Window.get_window_id(_self): number
	return 0
end

function Window.get_size_with_decorations(self)
	return self:get_size()
end

function Window.get_position_with_decorations(self)
	return self.position
end

function Window.request_attention(_self) end

---------------------------------------------------------------------------------------------
-- tree and theme
---------------------------------------------------------------------------------------------
function Window._enter_native(self)
	if self._parent and self.visible then
		local host = hostOf(self)
		if host then
			enter(host, self)
			updateSize(self)
		end
	end
	if self.visible then
		note(self, VISIBILITY_CHANGED)
		emit(self, "visibility_changed")
	end
	note(self, THEME_CHANGED)
end

function Window._ready_native(self)
	if self.wrap_controls then
		updateControls(self)
	end
end

function Window._exit_native(self)
	if self._host then
		leave(self._host, self)
		updateViewport(self)
	end
end

function Window._on_note(self, what: number)
	if what == THEME_CHANGED then
		Themes.forget(self)
		emit(self, "theme_changed")
		Window._child_controls_changed(self)
	end
end

return { Window = Window, whole = whole }
