--!nonstrict
--!native
-- Tooltips (the tooltip part of scene/main/viewport.cpp): the text of the control under the mouse,
-- or of the first one above it that has one, in a small panel by the mouse once it has rested.
--
-- In `viewport._gui`:
--   tooltipFor     the control the mouse rests on, whose tooltip shows or is waited for
--   tooltipAt      where the mouse rests, on the screen
--   tooltipTimer   what is waited for
--   tooltipText    the text that shows
--   tooltipPopup   the panel, until it is freed
--
-- A script's `_get_tooltip(at_position)` takes the place of `tooltip_text`, and what its
-- `_make_custom_tooltip(for_text)` returns that of the label in the panel.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Str = require("../../core/Str")
local Variant = require("../../core/Variant")
local Node = require("../Node")
local Control = require("../Control").Control
local Singletons = require("../Singletons")
local Focus = require("./Focus")
local Gui = require("./Gui")
require("./Popups")

local vcreate = vector.create
local Rect2, Transform2D = Types.Rect2, Types.Transform2D
local filterOf = Focus.filterOf

local STOP = 0
local NO_FOCUS, POPUP, MOUSE_PASSTHROUGH = 4, 5, 7 -- Window.Flags
local REST = 5 -- how far the mouse may move and still rest
local DELAY_SETTING, DELAY = "gui/timers/tooltip_delay_sec", 0.5
local OFFSET_SETTING, OFFSET = "display/mouse_cursor/tooltip_position_offset", vcreate(10, 10, 0)

Control._get_tooltip = false -- a script's
Control._make_custom_tooltip = false -- a script's

function Control.get_tooltip(self, position): string
	local own = self._get_tooltip
	return if own then own(self, position or vcreate(0, 0, 0)) else self.tooltip_text
end

local function labelled(owner, text: string)
	local label = Class.instantiate(Class.byName.Label)
	label:set_theme_type_variation("TooltipLabel")
	label:set_text(text)
	label:set_auto_translate_mode(owner.tooltip_auto_translate_mode)
	return label
end

-- What a control shows in the panel for its text; nil: nothing. (make_custom_tooltip)
function Control._tooltip_contents(self, text: string)
	local own = self._make_custom_tooltip
	return own and own(self, text) or if text ~= "" then labelled(self, text) else nil
end

-- A button also says the keys that press it.
function Class.byName.BaseButton._tooltip_contents(self, text: string)
	local shortcut = self.shortcut
	if not self.shortcut_in_tooltip or not shortcut or not shortcut:has_valid_event() then
		return Control._tooltip_contents(self, text)
	end
	local own = self._make_custom_tooltip
	local made = own and own(self, text)
	if made then
		return made
	end
	local name = shortcut.resource_name
	local keys = `{name} ({shortcut:get_as_text()})`
	return labelled(self, if text == "" or Str.nocasecmp_to(name, text) == 0 then keys else `{keys}\n{self:atr(text)}`)
end

local function shown(gui)
	local popup = gui.tooltipPopup
	return if popup and not rawget(popup, "_freed") then popup else nil
end

local function stopTimer(gui)
	local timer = gui.tooltipTimer
	if timer then
		Variant.sig(timer, "timeout"):disconnect(gui.tooltipReady)
		gui.tooltipTimer = nil
	end
end

-- Returns whether a tooltip was showing. (_gui_cancel_tooltip)
function Gui.cancelTooltip(viewport): boolean
	local gui = rawget(viewport, "_gui")
	if not gui or not gui.tooltipFor and not gui.tooltipPopup then
		return false
	end
	gui.tooltipFor = nil
	gui.tooltipText = ""
	stopTimer(gui)
	local popup = shown(gui)
	if popup then
		popup:queue_free()
	else
		gui.tooltipPopup = nil
	end
	return popup ~= nil
end

-- The tooltip at a point of the viewport for the control there, and the control whose it is.
-- (_gui_get_tooltip)
local function tooltipOf(viewport, control, reference, mouse): (string, any)
	local at = Transform2D.xform(Transform2D.affine_inverse(reference:get_global_transform_with_canvas()), mouse)
	local menu = Class.isInstance(viewport, Class.byName.PopupMenu)
	while true do
		local text = control:get_tooltip(at)
		if menu then
			text = viewport:get_tooltip(mouse)
		end
		local above = control._parent
		if text ~= "" or filterOf(control) == STOP or control.top_level or not above or not above._ctl then
			return Str.strip_edges(text), control
		end
		at = Transform2D.xform(control:get_transform(), at)
		control = above
	end
end

-- (_gui_show_tooltip_at)
local function show(viewport)
	local gui = viewport._gui
	local control = gui.tooltipFor
	local text, owner = tooltipOf(viewport, control, control, gui.at)
	gui.tooltipText = text
	local contents = owner:_tooltip_contents(text)
	if not contents then
		return
	elseif not contents.visible then
		contents:free()
		return
	end

	local panel = Class.instantiate(Class.byName.PopupPanel)
	panel:set_theme_type_variation("TooltipPanel")
	panel:set_flag(NO_FOCUS, true)
	panel:set_flag(POPUP, false)
	panel:set_flag(MOUSE_PASSTHROUGH, true)
	panel:set_wrap_controls(true)
	panel:add_child(contents)
	gui.tooltipPopup = panel
	owner:add_child(panel)

	local host = panel:_host_of()
	local inScreen = viewport ~= host and viewport._in_screen
	local scale = if inScreen then inScreen(viewport):get_scale() else vcreate(1, 1, 0)
	local factor = math.min(scale.x, scale.y)
	panel:set_content_scale_factor(factor)
	local offset = Singletons.ProjectSettings.get_setting(OFFSET_SETTING, OFFSET) * factor
	panel:popup(Rect2.new(gui.tooltipAt + offset, vcreate(0, 0, 0))) -- it grows to its contents and stays on the screen
end

-- The mouse moved over a control, with no button down. (_gui_input_event)
function Gui.tooltipMotion(viewport, over, position)
	local gui = viewport._gui
	if shown(gui) then
		local control = gui.tooltipFor
		if control and tooltipOf(viewport, over, control, position) == gui.tooltipText then
			return
		end
		Gui.cancelTooltip(viewport)
	end
	if not Node.can_process(over) then
		return
	end
	local inScreen = viewport._in_screen
	local at = if inScreen then Transform2D.xform(inScreen(viewport), position) else position
	if over == gui.tooltipFor and vector.magnitude(gui.tooltipAt - at) <= REST then
		return
	end
	stopTimer(gui)
	gui.tooltipFor, gui.tooltipAt = over, at
	gui.tooltipReady = gui.tooltipReady or function()
		gui.tooltipTimer = nil
		show(viewport)
	end
	local timer = viewport._tree:create_timer(
		Singletons.ProjectSettings.get_setting(DELAY_SETTING, DELAY), true, false, true)
	gui.tooltipTimer = timer
	Variant.sig(timer, "timeout"):connect(gui.tooltipReady)
end

return {}
