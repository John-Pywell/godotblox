--!nonstrict
--!native
-- Where the keyboard focus can go: the next, the previous and the neighbouring controls of a
-- control (scene/gui/control.cpp), and what a control's mouse_filter and focus_mode come to under
-- the *_behavior_recursive settings of those above it.

local Types = require("../../core/Types")
local Platform = require("../../core/Platform")

local vcreate = vector.create
local abs, max, min = math.abs, math.max, math.min
local Rect2 = Types.Rect2

local NONE, CLICK, ALL = 0, 1, 2
local IGNORE = 2
local INHERITED, ENABLED = 0, 2
local EPSILON = 0.00001
local SEARCH = 512 -- how many hidden neighbours are followed at most

local Focus = {}

-- No control has a *_behavior_recursive setting of its own as long as this is false.
Focus.recursive = false

-- Whether the setting `name` of the control, or of the nearest parent control with one, allows it.
local function enabled(control, name: string): boolean
	while control and control._ctl do
		local setting = control[name]
		if setting ~= INHERITED then
			return setting == ENABLED
		end
		control = control._parent
	end
	return true
end

function Focus.filterOf(control): number
	if Focus.recursive and not enabled(control, "mouse_behavior_recursive") then
		return IGNORE
	end
	return control.mouse_filter
end

local function modeOf(control): number
	if Focus.recursive and not enabled(control, "focus_behavior_recursive") then
		return NONE
	end
	return control.focus_mode
end
Focus.modeOf = modeOf

-- Whether a click gives the control the focus.
local function focusable(control): boolean
	local mode = modeOf(control)
	return (mode == ALL or mode == CLICK) and control:is_visible_in_tree()
end
Focus.focusable = focusable

-- A child that the search goes into.
local function shown(node): boolean
	return node._ctl and not node.top_level and node:is_visible_in_tree()
end

local function parentControl(control)
	local parent = control._parent
	return if parent and parent._ctl then parent else nil
end

-- The control named by a path the user set.
local function named(control, path, what: string)
	local node = control:get_node_or_null(path)
	if not node or not node._ctl then
		Platform.warn(`{what} focus node path is invalid: '{path}'.`)
		return nil
	end
	return node
end

-- The first control after `control` that is not inside it, below the same topmost control.
local function after(control)
	while not control.top_level do
		local parent = parentControl(control)
		if not parent then
			return nil
		end
		local children = parent._children
		for i = control._idx + 1, #children do
			if shown(children[i]) then
				return children[i]
			end
		end
		control = parent
	end
	return nil
end

-- The last control inside `control`, or itself.
local function lastIn(control)
	local children = control._children
	for i = #children, 1, -1 do
		if shown(children[i]) then
			return lastIn(children[i])
		end
	end
	return control
end

-- The next control among the topmost ones of a window, in a circle. step: 1 or -1.
local function aroundWindow(top, at: number, step: number)
	local window = top._parent
	if not window or not window._is_window then
		return nil, at
	end
	local children = window._children
	local n = #children
	for i = 1, n do
		local index = (at - 1 + i * step) % n + 1
		if shown(children[index]) then
			return children[index], index
		end
	end
	return nil, at
end

function Focus.next(control)
	local path = control.focus_next
	if path ~= "" then
		local target = named(control, path, "Next")
		if not target then
			return nil
		elseif focusable(target) then
			return target
		end
	end
	local from, at = control, nil
	while true do
		local target
		for _, child in from._children do
			if shown(child) then
				target = child
				break
			end
		end
		target = target or after(from)
		if not target then
			local top = control
			while top and not top.top_level and not rawget(top, "_guiViewport") do
				top = parentControl(top)
			end
			if top then
				local found
				found, at = aroundWindow(top, at or top._idx, 1)
				target = found or top
			end
		end
		if not target then
			return nil
		elseif modeOf(target) == ALL then
			return target
		elseif target == from or target == control then
			return nil
		end
		from = target
	end
end

function Focus.previous(control)
	local path = control.focus_previous
	if path ~= "" then
		local target = named(control, path, "Previous")
		if not target then
			return nil
		elseif focusable(target) then
			return target
		end
	end
	local from, at = control, nil
	while true do
		local target
		if from.top_level or not parentControl(from) then
			local found
			found, at = aroundWindow(from, at or from._idx, -1)
			target = lastIn(found or from)
		else
			local children = from._parent._children
			for i = from._idx - 1, 1, -1 do
				if shown(children[i]) then
					target = lastIn(children[i])
					break
				end
			end
			target = target or from._parent
		end
		if modeOf(target) == ALL then
			return target
		elseif target == from or target == control then
			return nil
		end
		from = target
	end
end

---------------------------------------------------------------------------------------------
-- neighbours
---------------------------------------------------------------------------------------------
local SIDES = { [0] = "left", "top", "right", "bottom" }
local DIRECTIONS = { [0] = vcreate(-1, 0, 0), vcreate(0, -1, 0), vcreate(1, 0, 0), vcreate(0, 1, 0) }

local function dot(a, b): number
	return a.x * b.x + a.y * b.y
end

local function cross(a, b): number
	return a.x * b.y - a.y * b.x
end

-- How far a rectangle reaches in a direction: its nearer and its farther end.
local function reach(direction, rect): (number, number)
	local a, b = dot(direction, rect.position), dot(direction, rect.position + rect.size)
	return min(a, b), max(a, b)
end

local function centre(rect)
	return rect.position + rect.size * 0.5
end

-- Looks in `node` for the control nearest to search.rect among those that reach farther than
-- search.least in search.direction. search: { control, direction, rect, least, distance, best }.
-- (_window_find_focus_neighbor)
local function nearest(node, search, clip)
	if node._is_viewport then
		return
	end
	if node._ctl then
		local rect = node:get_global_rect()
		local around = node._is_container and node:is_ancestor_of(search.control)
		if node ~= search.control and modeOf(node) == ALL and clip:intersects(rect) and not around then
			rect = rect:intersection(clip)
			local _, far = reach(search.direction, rect)
			if far > search.least + EPSILON then
				local between = centre(rect) - centre(search.rect)
				local dx = abs(between.x) - 0.5 * rect.size.x - 0.5 * search.rect.size.x
				local dy = abs(between.y) - 0.5 * rect.size.y - 0.5 * search.rect.size.y
				local distance = (if dx > 0 then dx * dx else 0) + (if dy > 0 then dy * dy else 0)
				if distance < search.distance or not search.best then
					search.distance, search.best = distance, node
				elseif distance == search.distance then
					-- of two as near as each other, the one that lies straighter ahead
					local other = centre(search.best:get_global_rect()) - centre(search.rect)
					if abs(cross(search.direction, between)) < abs(cross(search.direction, other)) then
						search.best = node
					end
				end
			end
		end
		if node._scrolls and not (around and node.follow_focus) then
			-- only what a scrolling container shows of its content counts
			clip = clip:intersection(node:get_global_rect())
			if not clip:has_area() then
				return
			end
		end
	end
	for _, child in node._children do
		if child._ctl and (rawget(child, "_guiViewport") or not child:is_visible_in_tree()
			or (child._scrolls and child:is_ancestor_of(search.control)))
		then
			continue
		end
		nearest(child, search, clip)
	end
end

local EVERYWHERE = Rect2.new(-1e7, -1e7, 2e7, 2e7)

-- side: 0 left, 1 top, 2 right, 3 bottom. (_get_focus_neighbor)
function Focus.neighbour(control, side: number, followed: number?)
	local count = followed or 0
	if count >= SEARCH then
		return nil
	end
	local path = control["focus_neighbor_" .. SIDES[side]]
	if path ~= "" then
		local target = named(control, path, "Neighbor")
		if target and not focusable(target) then
			return Focus.neighbour(target, side, count + 1)
		end
		return target
	end
	local direction = DIRECTIONS[side]
	local rect = control:get_global_rect()
	local _, far = reach(direction, rect)
	local search = { control = control, direction = direction, rect = rect, least = far, distance = 1e14, best = nil }
	local found
	local base = control
	while base do
		if base._scrolls then
			local own = base:get_global_rect()
			local follow = base.follow_focus
			if search.best and not follow and not own:intersects(found) then
				search.best = nil
			end
			if not search.best then
				local near, ownFar = reach(direction, own)
				if follow or ownFar > search.least then
					nearest(base, search, EVERYWHERE)
				end
				if not search.best then
					search.least = ownFar
				else
					found = search.best:get_global_rect()
					if follow then
						local a, b = reach(direction, found)
						if b > ownFar then
							found = Rect2.new(found.position + direction * (ownFar - b), found.size)
						elseif a < near then
							found = Rect2.new(found.position + direction * (near - a), found.size)
						end
					end
				end
			end
		end
		if rawget(base, "_guiViewport") then
			break
		end
		base = base._parent
	end
	if not search.best and base then
		nearest(base, search, EVERYWHERE)
	end
	return search.best
end

---------------------------------------------------------------------------------------------
-- actions
---------------------------------------------------------------------------------------------
local ACTIONS = {
	{ "ui_focus_next", Focus.next },
	{ "ui_focus_prev", Focus.previous },
	{ "ui_up", Focus.neighbour, 1 },
	{ "ui_left", Focus.neighbour, 0 },
	{ "ui_right", Focus.neighbour, 2 },
	{ "ui_down", Focus.neighbour, 3 },
}

-- The control an event moves the focus to from `from`. The last action that matches decides.
-- input: the Input singleton, which knows whether a stick was only just pushed.
function Focus.byAction(from, event, input)
	local target
	local stick = event._kind == "joyaxis"
	for _, entry in ACTIONS do
		local name, find = entry[1], entry[2]
		local matches
		if stick then
			matches = event:is_action_pressed(name) and input.is_action_just_pressed_by_event(name, event)
		else
			matches = event:is_action_pressed(name, true, true)
		end
		if matches then
			target = find(from, entry[3])
		end
	end
	return target
end

return Focus
