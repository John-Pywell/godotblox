--!nonstrict
--!native
-- How a viewport's input reaches its controls (the gui part of scene/main/viewport.cpp): which
-- control is under the mouse, which one holds it while a button is down, which one has the
-- keyboard focus, and what each of them is told.
--
-- The state is in `viewport._gui`, made for the first control that needs it:
--   over        the control under the mouse
--   chain       the controls the mouse counts as over, from the outermost to `over`: a control
--               passes the mouse on to those above it unless its mouse_filter is STOP
--   focus       the control a mouse button went down on; it gets the mouse until every button
--   mask        (a bit each) is up again
--   touches     finger -> the control it went down on
--   roots       the controls with no control above them, from back to front (sorted when dirty)
--   sending     controls are being told about the mouse coming and going
--
-- A control handles an event in `_gui_native(self, event)`, after its `gui_input` signal and the
-- script's `_gui_input`; the position in the event is in the control's own coordinates.
-- Dragging data from one control to another (_get_drag_data and what belongs to it) does not
-- exist here, and neither does a mouse cursor that follows mouse_default_cursor_shape.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Object = require("../Object").Object
local Node = require("../Node")
local CanvasItem = require("../CanvasItem").CanvasItem
local Focus = require("./Focus")

local vcreate = vector.create
local band, bor, bnot, lshift = bit32.band, bit32.bor, bit32.bnot, bit32.lshift
local Transform2D = Types.Transform2D
local safeCall, defer = Signal.safeCall, Signal.defer
local emit, note = Object._emit, Object.notification
local updateGlobal = CanvasItem._update_global
local filterOf = Focus.filterOf

local STOP, IGNORE = 0, 2
local LEFT, WHEEL_UP, WHEEL_RIGHT = 1, 4, 7
local INTERNAL = -2 -- InputEvent.DEVICE_ID_INTERNAL: events the engine makes up, unseen by scripts
local MOUSE_ENTER, MOUSE_EXIT, MOUSE_ENTER_SELF, MOUSE_EXIT_SELF, FOCUS_ENTER, FOCUS_EXIT = 41, 42, 60, 61, 43, 44

local Gui = {}

local function stateOf(viewport)
	local gui = rawget(viewport, "_gui")
	if not gui then
		gui = { chain = {}, touches = {}, mask = 0, roots = {}, dirty = true, sending = false, at = vcreate(0, 0, 0) }
		viewport._gui = gui
	end
	return gui
end

---------------------------------------------------------------------------------------------
-- controls and positions
---------------------------------------------------------------------------------------------
-- Whether a point, in the control's coordinates, belongs to it.
local controlHasPoint
local function hasPoint(control, x: number, y: number): boolean
	local own = control._has_point
	if own then
		return own(control, vcreate(x, y, 0)) and true or false
	end
	if control.has_point ~= controlHasPoint then
		return control:has_point(vcreate(x, y, 0))
	end
	local size = control.size
	return x >= 0 and y >= 0 and x < size.x and y < size.y
end

local function parentItem(item)
	local parent = item._parent
	return if parent and parent._is_canvas_item then parent else nil
end

-- (_gui_find_control_at_pos) x, y: in the canvas the item is on.
local function findIn(item, x: number, y: number)
	if rawget(item, "visible") == false then
		return nil
	end
	if item._xd then
		updateGlobal(item)
	end
	local a, b, c, d = item._ga, item._gb, item._gc, item._gd
	local det = a * d - b * c
	if det == 0 then
		return nil
	end
	local control = rawget(item, "_ctl")
	local inside = false
	if control then
		local dx, dy = x - item._gx, y - item._gy
		inside = hasPoint(item, (d * dx - c * dy) / det, (a * dy - b * dx) / det)
	end
	if inside or not control or not item.clip_contents then
		local children = item._children
		for i = #children, 1, -1 do
			local child = children[i]
			if child and child._is_canvas_item and not child.top_level then
				local found = findIn(child, x, y)
				if found then
					return found
				end
			end
		end
	end
	return if inside and filterOf(item) ~= IGNORE then item else nil
end

local function layerOf(control): number
	local layer = control._layer
	return if layer then layer.layer else 0
end

local function behind(a, b): boolean
	local la, lb = layerOf(a), layerOf(b)
	if la == lb then
		return b:is_greater_than(a)
	end
	return la < lb
end

-- The control that a position in the viewport belongs to.
local function find(viewport, position)
	local gui = stateOf(viewport)
	local roots = gui.roots
	if gui.dirty then
		gui.dirty = false
		table.clear(roots)
		for control in viewport._guiRoots do
			table.insert(roots, control)
		end
		table.sort(roots, behind)
	end
	for i = #roots, 1, -1 do
		local control = roots[i]
		if control:is_visible_in_tree() then
			local p = Transform2D.xform(Transform2D.affine_inverse(control:get_canvas_transform()), position)
			local found = findIn(control, p.x, p.y)
			if found then
				return found
			end
		end
	end
	return nil
end
Gui.find = find

-- A control became one of the viewport's roots or stopped being one, or their order changed.
function Gui.rootsChanged(viewport)
	local gui = rawget(viewport, "_gui")
	if gui then
		gui.dirty = true
	end
end

---------------------------------------------------------------------------------------------
-- giving a control an event
---------------------------------------------------------------------------------------------
local function handled(control): boolean
	local viewport = rawget(control, "_tree") and control:get_viewport()
	return not viewport or viewport._inputHandled
end

-- (_call_gui_input)
local function give(control, event)
	if event.device ~= INTERNAL then
		emit(control, "gui_input", event)
		if handled(control) then
			return
		end
		local own = control._gui_input
		if own then
			safeCall(own, control, event)
		end
	end
	local native = control._gui_native
	if native and not handled(control) then
		safeCall(native, control, event)
	end
end
Gui.give = give

-- A copy of an event at another position; motion turns and stretches with `transform`.
local function moved(event, position, transform)
	local copy = table.clone(event)
	copy.position = position
	if event._kind == "motion" or event._kind == "drag" then
		copy.relative = Transform2D.basis_xform(transform, event.relative)
		copy.velocity = Transform2D.basis_xform(transform, event.velocity)
	end
	return copy
end

-- A copy of an event of the viewport for a control.
local function localEvent(control, event)
	local transform = Transform2D.affine_inverse(control:get_global_transform_with_canvas())
	return moved(event, Transform2D.xform(transform, event.position), transform)
end

-- Gives a mouse or touch event to a control and, as far as it is passed on, to those above it.
-- (_gui_call_input)
local function send(viewport, control, event)
	local wheel = event._kind == "button" and event.button_index >= WHEEL_UP and event.button_index <= WHEEL_RIGHT
	local item = control
	while item do
		if item._ctl then
			if filterOf(item) ~= IGNORE then
				give(item, event)
			end
			if not rawget(item, "_tree") or item.top_level then
				return
			end
			if filterOf(item) == STOP and not (wheel and item.mouse_force_pass_scroll_events) then
				viewport:set_input_as_handled()
				return
			end
		end
		if viewport._inputHandled or item.top_level then
			return
		end
		local above = parentItem(item)
		if above then
			local transform = item:get_transform()
			event = moved(event, Transform2D.xform(transform, event.position), transform)
		end
		item = above
	end
end

---------------------------------------------------------------------------------------------
-- the mouse coming and going
---------------------------------------------------------------------------------------------
-- The mouse leaves the controls of the chain, down to `untilControl`. (_drop_mouse_over)
local function leave(viewport, untilControl)
	local gui = stateOf(viewport)
	if gui.sending then
		defer(leave, viewport, untilControl)
		return
	end
	Gui.cancelTooltip(viewport)
	gui.sending = true
	local over = gui.over
	if over and rawget(over, "_tree") then
		note(over, MOUSE_EXIT_SELF)
	end
	gui.over = nil
	local chain = gui.chain
	local keep = if untilControl then table.find(chain, untilControl) or 0 else 0
	for i = #chain, keep + 1, -1 do
		local control = chain[i]
		if rawget(control, "_tree") then
			note(control, MOUSE_EXIT)
		end
	end
	for i = #chain, keep + 1, -1 do
		chain[i] = nil
	end
	gui.sending = false
end

-- Works out what is under the mouse, and tells the controls it left and came to. A window shown
-- in the viewport is above its controls (Gui.overWindow, in Windows.luau).
-- (_update_mouse_over)
local function mouseAt(viewport, position)
	if viewport._windows and Gui.overWindow(viewport, position) then
		return
	end
	local gui = stateOf(viewport)
	gui.at = position
	local over = find(viewport, position)
	local chain = gui.chain
	if over == gui.over and (over or #chain == 0) then
		return
	end
	local common
	local new = {}
	local item = over
	while item do
		if item._ctl then
			local filter = filterOf(item)
			if filter ~= IGNORE then
				if table.find(chain, item) then
					common = item
					break
				end
				table.insert(new, item)
			end
			if filter == STOP then
				break
			end
		end
		if item.top_level then
			break
		end
		item = parentItem(item)
	end
	if gui.over or #chain > 0 then
		leave(viewport, common)
	end
	if over then
		gui.over = over
		gui.sending = true
		for i = #new, 1, -1 do
			table.insert(gui.chain, new[i])
			note(new[i], MOUSE_ENTER)
		end
		if gui.over then
			note(gui.over, MOUSE_ENTER_SELF)
		end
		gui.sending = false
	end
end

Gui.leave, Gui.mouseAt = leave, mouseAt

-- The mouse is where it was, but a control changed whether it passes the mouse on.
-- (_gui_update_mouse_over)
local function refresh(viewport)
	local gui = rawget(viewport, "_gui")
	if not gui or not gui.over or #gui.chain == 0 then
		return
	end
	if gui.sending then
		defer(refresh, viewport)
		return
	end
	local chain = gui.chain
	local new, enter, exit = {}, {}, {}
	local item = gui.over
	local removing, reachedTop = false, false
	while item do
		if item._ctl then
			local found = table.find(chain, item)
			local filter = filterOf(item)
			if found and (removing or filter == IGNORE) then
				table.insert(exit, found)
			end
			if found == 1 then
				if removing then
					break
				end
				reachedTop = true
			end
			if not removing and filter ~= IGNORE then
				table.insert(new, item)
				if not found then
					table.insert(enter, item)
				end
			end
			if filter == STOP then
				if reachedTop then
					break
				end
				removing = true
			end
		end
		if item.top_level then
			if reachedTop then
				break
			end
			removing = true
		end
		item = parentItem(item)
	end
	if #exit == 0 and #enter == 0 then
		return
	end
	gui.sending = true
	if exit[1] == #chain then
		note(gui.over, MOUSE_EXIT_SELF)
		gui.over = nil
	end
	for _, index in exit do
		note(chain[index], MOUSE_EXIT)
	end
	gui.chain = {}
	for i = #new, 1, -1 do
		table.insert(gui.chain, new[i])
	end
	for i = #enter, 1, -1 do
		note(enter[i], MOUSE_ENTER)
	end
	gui.sending = false
end
Gui.refresh = refresh

---------------------------------------------------------------------------------------------
-- events
---------------------------------------------------------------------------------------------
local function maskOf(button: number): number
	return if button > 0 then lshift(1, button - 1) else 0
end

-- A click gives the keyboard focus to the first control from the clicked one up that takes it.
local function focusByClick(viewport, gui, control)
	local item = control
	while item do
		if item._ctl then
			if Focus.focusable(item) then
				if viewport._focusOwner ~= item and table.find(gui.chain, item) then
					item:grab_focus()
				end
				return
			end
			if filterOf(item) == STOP then
				return
			end
		end
		if item.top_level then
			return
		end
		item = parentItem(item)
	end
end

local function buttonEvent(viewport, gui, event)
	local bit = maskOf(event.button_index)
	if event:is_pressed() then
		if gui.mask == 0 or band(gui.mask, bit) ~= 0 then
			gui.focus = find(viewport, event.position)
			if not gui.focus then
				return
			end
		end -- else another button is down already, and its control keeps the mouse
		gui.mask = bor(gui.mask, bit)
		local control = gui.focus
		if not control then
			return
		end
		local given = localEvent(control, event)
		if event.button_index == LEFT then
			focusByClick(viewport, gui, control)
		end
		control = gui.focus -- the change of focus may have hidden it
		if control and Node.can_process(control) then
			send(viewport, control, given)
		end
		Gui.cancelTooltip(viewport)
	else
		gui.mask = band(gui.mask, bnot(bit))
		local control = gui.focus
		if not control then
			return
		end
		local given = localEvent(control, event)
		if gui.mask == 0 then
			gui.focus = nil
		end
		if Node.can_process(control) then
			send(viewport, control, given)
		end
	end
end

local function motionEvent(viewport, gui, event)
	local over = gui.focus or find(viewport, event.position)
	if not over then
		return
	end
	local given = localEvent(over, event)
	if event.button_mask == 0 then
		Gui.tooltipMotion(viewport, over, event.position)
	end
	if Node.can_process(over) then
		send(viewport, over, given)
	end
end

local function touchEvent(viewport, gui, event)
	local finger = event.index
	local control
	if event._kind == "drag" then
		control = gui.touches[finger] or find(viewport, event.position)
	elseif event.pressed then
		control = find(viewport, event.position)
		gui.touches[finger] = control
	else
		control = gui.touches[finger]
		gui.touches[finger] = nil
	end
	if control and Node.can_process(control) then
		send(viewport, control, localEvent(control, event))
	end
end

-- Keys and gamepad: the control with the focus first, then the actions that move the focus.
local function actionEvent(viewport, event)
	if event:is_action_pressed("ui_cancel") and Gui.cancelTooltip(viewport) then
		viewport:set_input_as_handled()
		return
	end
	local owner = viewport._focusOwner
	if owner and not owner:is_visible_in_tree() then
		owner:release_focus()
		owner = viewport._focusOwner
	end
	if owner then
		if Node.can_process(owner) then
			give(owner, event)
		end
		if viewport._inputHandled then
			return
		end
		owner = viewport._focusOwner
	end
	if not event:is_pressed() then
		return
	end
	local from = owner
	if not from then
		for _, child in viewport._children do
			if child._ctl and not child.top_level and child:is_visible_in_tree() then
				from = child
				break
			end
		end
	end
	local target = from and Focus.byAction(from, event, Class.byName.Input)
	if target then
		target:grab_focus()
		viewport:set_input_as_handled()
	end
end

local function hasControls(viewport): boolean
	return next(viewport._guiRoots) ~= nil or viewport._windows ~= false
end

-- Before the scripts' _input: a mouse event moves the mouse.
function Gui.before(viewport, event)
	local kind = event._kind
	if (kind == "motion" or kind == "button") and hasControls(viewport) then
		mouseAt(viewport, event.position)
	end
end

-- After the scripts' _input: the interface's turn. (_gui_input_event)
function Gui.input(viewport, event)
	if viewport.gui_disable_input or not hasControls(viewport) then
		return
	end
	local gui = stateOf(viewport)
	local kind = event._kind
	if kind == "motion" then
		motionEvent(viewport, gui, event)
	elseif kind == "button" then
		buttonEvent(viewport, gui, event)
	elseif kind == "touch" or kind == "drag" then
		touchEvent(viewport, gui, event)
	elseif event:is_action_type() then
		actionEvent(viewport, event)
	end
end

-- A script handled the event in _input: a button that went up is up all the same.
-- (_gui_cleanup_internal_state)
function Gui.skipped(viewport, event)
	local gui = rawget(viewport, "_gui")
	if gui and event._kind == "button" and not event:is_pressed() then
		gui.mask = band(gui.mask, bnot(maskOf(event.button_index)))
	end
end

---------------------------------------------------------------------------------------------
-- controls that go away
---------------------------------------------------------------------------------------------
-- The control that holds the mouse is told that its buttons are up. (_drop_mouse_focus)
function Gui.dropMouse(viewport)
	local gui = rawget(viewport, "_gui")
	if not gui then
		return
	end
	local control, mask = gui.focus, gui.mask
	gui.focus, gui.mask = nil, 0
	if not control then
		return
	end
	for index = 1, 3 do
		if band(mask, maskOf(index)) ~= 0 then
			local event = Class.instantiate(Class.byName.InputEventMouseButton)
			event.position = control:get_local_mouse_position()
			event.global_position = event.position
			event.button_index = index
			event.device = INTERNAL
			give(control, event)
		end
	end
end

local function forget(viewport, gui, control)
	if gui.over == control or table.find(gui.chain, control) then
		local parent = control._parent
		leave(viewport, if parent and parent._ctl then parent else nil)
	end
	if gui.tooltipFor == control then
		Gui.cancelTooltip(viewport)
	end
end

-- The control is no longer visible. (_gui_hide_control)
function Gui.hidden(viewport, control)
	local gui = rawget(viewport, "_gui")
	if gui and gui.focus == control then
		Gui.dropMouse(viewport)
	end
	if viewport._focusOwner == control then
		viewport:gui_release_focus()
	end
	if gui then
		forget(viewport, gui, control)
	end
end

-- The control leaves the tree. (_gui_remove_control)
function Gui.removed(viewport, control)
	if viewport._focusOwner == control then
		viewport:gui_release_focus()
	end
	local gui = rawget(viewport, "_gui")
	if gui then
		if gui.focus == control then
			gui.focus, gui.mask = nil, 0
		end
		for finger, touched in gui.touches do
			if touched == control then
				gui.touches[finger] = nil
			end
		end
		forget(viewport, gui, control)
	end
end

---------------------------------------------------------------------------------------------
-- focus
---------------------------------------------------------------------------------------------
function Gui.grabFocus(viewport, control)
	if viewport._focusOwner == control then
		return
	end
	viewport:gui_release_focus()
	if rawget(control, "_tree") and control:get_viewport() == viewport then
		viewport._focusOwner = control
		emit(viewport, "gui_focus_changed", control)
		note(control, FOCUS_ENTER)
		control:queue_redraw()
	end
end

local function releaseFocus(viewport)
	local control = viewport._focusOwner
	if control then
		viewport._focusOwner = nil
		note(control, FOCUS_EXIT)
		control:queue_redraw()
	end
end

---------------------------------------------------------------------------------------------
-- tooltips
---------------------------------------------------------------------------------------------
-- Returns whether a tooltip was showing.
function Gui.cancelTooltip(_viewport): boolean
	return false
end

function Gui.tooltipMotion(_viewport, _over, _position) end

---------------------------------------------------------------------------------------------
-- the viewport's part of the interface
---------------------------------------------------------------------------------------------
function Gui.install(Control)
	controlHasPoint = Control.has_point
	local Viewport = Class.byName.Viewport
	Viewport.gui_release_focus = releaseFocus

	function Viewport.gui_get_focus_owner(self)
		return self._focusOwner
	end

	function Viewport.gui_get_hovered_control(self)
		local gui = rawget(self, "_gui")
		return if gui then gui.over else nil
	end

	-- The mouse counts as over the viewport from the start.
	function Viewport.notify_mouse_entered(_self) end

	function Viewport.notify_mouse_exited(self)
		local gui = rawget(self, "_gui")
		if gui and gui.over then
			leave(self, nil)
		end
	end
end

return Gui
