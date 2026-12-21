--!nonstrict
--!native
-- Container and the containers that only arrange their children: BoxContainer, GridContainer,
-- MarginContainer, PanelContainer, CenterContainer, FlowContainer and AspectRatioContainer
-- (scene/gui/*_container.cpp).
--
-- A container arranges its children in `_sort(self)`, once per message queue flush however much
-- has changed: NOTIFICATION_SORT_CHILDREN calls it.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Signal = require("../../core/Signal")
local Object = require("../Object").Object
local Themes = require("../Theme")
local Rects = require("./Rects")
local Control = require("../Control").Control

local vcreate = vector.create
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local band = bit32.band
local Rect2 = Types.Rect2
local emit, note = Object._emit, Object.notification
local toInt = Rects.toInt
local ZERO = vcreate(0, 0, 0)
-- Godot shares out space in 32-bit floats: what is left over for a last pixel depends on it.
local function f32(x: number): number
	return vcreate(x, 0, 0).x
end
local FILL, EXPAND, SHRINK_CENTER, SHRINK_END = 1, 2, 4, 8
local RESIZED, THEME_CHANGED, PRE_SORT, SORT, TRANSLATION_CHANGED = 40, 45, 50, 51, 2010
local combinedMinimum, updateMinimum, setRect = Control.get_combined_minimum_size, Control.update_minimum_size, Control._set_rect

---------------------------------------------------------------------------------------------
-- Container
---------------------------------------------------------------------------------------------
local Container = Class.native("Container", Control)
Container._is_container = true
Container.mouse_filter = 1 -- MOUSE_FILTER_PASS
Class.signal(Container, "pre_sort_children")
Class.signal(Container, "sort_children")
Container.NOTIFICATION_PRE_SORT_CHILDREN = PRE_SORT
Container.NOTIFICATION_SORT_CHILDREN = SORT
Container._sortPending = false

local function sortChildren(self)
	if rawget(self, "_freed") or not rawget(self, "_tree") then
		self._sortPending = false
		return
	end
	note(self, PRE_SORT)
	emit(self, "pre_sort_children")
	note(self, SORT)
	emit(self, "sort_children")
	self._sortPending = false
end

local function queueSort(self)
	if rawget(self, "_tree") and not self._sortPending then
		self._sortPending = true
		Signal.defer(sortChildren, self)
	end
end
Container.queue_sort = queueSort

-- A child came, went, moved, was shown or hidden, or needs another minimum size.
function Container._child_minsize_changed(self)
	updateMinimum(self)
	queueSort(self)
end

function Container._on_note(self, what: number)
	Control._on_note(self, what)
	if what == RESIZED or what == THEME_CHANGED then
		queueSort(self)
	elseif what == SORT then
		local sort = self._sort
		if sort then
			sort(self)
		end
	end
end

function Container._visibility_changed(self)
	Control._visibility_changed(self)
	if self:is_visible_in_tree() then
		queueSort(self)
	end
end

-- The children a container arranges, or that count for its minimum size.
local function arranged(child): boolean
	return child._ctl and not child.top_level and child:is_visible_in_tree()
end

local function counted(child): boolean
	return child._ctl and not child.top_level and child.visible
end

local function fit(child, x: number, y: number, w: number, h: number)
	local minimum = combinedMinimum(child)
	local flags = child.size_flags_horizontal
	if band(flags, FILL) == 0 then
		if band(flags, SHRINK_END) ~= 0 then
			x += w - minimum.x
		elseif band(flags, SHRINK_CENTER) ~= 0 then
			x += floor((w - minimum.x) / 2)
		end
		w = minimum.x
	end
	flags = child.size_flags_vertical
	if band(flags, FILL) == 0 then
		if band(flags, SHRINK_END) ~= 0 then
			y += h - minimum.y
		elseif band(flags, SHRINK_CENTER) ~= 0 then
			y += floor((h - minimum.y) / 2)
		end
		h = minimum.y
	end
	setRect(child, x, y, w, h)
	if child.rotation ~= 0 then
		child:set_rotation(0)
	end
	local scale = child.scale
	if scale.x ~= 1 or scale.y ~= 1 then
		child:set_scale(vcreate(1, 1, 0))
	end
end

function Container.fit_child_in_rect(_self, child, rect)
	fit(child, rect.position.x, rect.position.y, rect.size.x, rect.size.y)
end

-- The largest minimum size among the children.
local function largest(self)
	local size = ZERO
	for _, child in self._children do
		if counted(child) then
			size = vector.max(size, combinedMinimum(child))
		end
	end
	return size
end

local function sortedProp(C, name: string, default, sized: boolean?)
	Class.prop(C, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			queueSort(self)
			if sized then
				updateMinimum(self)
			end
		end
	end)
end

---------------------------------------------------------------------------------------------
-- BoxContainer
---------------------------------------------------------------------------------------------
local Box = Class.native("BoxContainer", Container)
local HBox = Class.native("HBoxContainer", Box)
local VBox = Class.native("VBoxContainer", Box)
Themes.bind(Box, { separation = "constant" })
HBox._themeFields, VBox._themeFields = Box._themeFields, Box._themeFields

function Box.get_minimum_size(self)
	local vertical = self.vertical
	local separation = Themes.items(self).separation
	local along, across, first = 0, 0, true
	for _, child in self._children do
		if counted(child) then
			local minimum = combinedMinimum(child)
			local x, y = toInt(minimum.x), toInt(minimum.y)
			along += (if vertical then y else x) + (if first then 0 else separation)
			across = max(across, if vertical then x else y)
			first = false
		end
	end
	return if vertical then vcreate(across, along, 0) else vcreate(along, across, 0)
end

function Box._sort(self)
	local vertical = self.vertical
	local separation = Themes.items(self).separation
	local size = self.size
	local total = toInt(if vertical then size.y else size.x)
	local across = toInt(if vertical then size.x else size.y)
	local children, minimums, finals, stretches = {}, {}, {}, {}
	local n, stretchMin, available, ratios = 0, 0, 0, 0
	for _, child in self._children do
		if arranged(child) then
			local minimum = combinedMinimum(child)
			local length = toInt(if vertical then minimum.y else minimum.x)
			n += 1
			children[n], minimums[n], finals[n] = child, length, length
			stretchMin += length
			local flags = if vertical then child.size_flags_vertical else child.size_flags_horizontal
			stretches[n] = band(flags, EXPAND) ~= 0
			if stretches[n] then
				available += length
				ratios = f32(ratios + child.size_flags_stretch_ratio)
			end
		end
	end
	if n == 0 then
		return
	end
	local spare = max(total - (n - 1) * separation - stretchMin, 0)
	available += spare
	-- hand the space to the children that stretch, dropping those whose share is too small
	local stretched = false
	while ratios > 0 do
		stretched = true
		local done, leftover = true, 0
		for i = 1, n do
			if stretches[i] then
				local ratio = children[i].size_flags_stretch_ratio
				local share = f32(f32(available * ratio) / ratios)
				leftover = f32(leftover + f32(share - toInt(share)))
				if share < minimums[i] then
					stretches[i] = false
					ratios = f32(ratios - ratio)
					available -= minimums[i]
					finals[i] = minimums[i]
					done = false
					break
				end
				finals[i] = toInt(share)
				if leftover >= 1 then
					finals[i] += 1
					leftover -= 1
				end
			end
		end
		if done then
			break
		end
	end
	local at = 0
	if not stretched then
		at = if self.alignment == 1 then spare // 2 elseif self.alignment == 2 then spare else 0
	end
	for i = 1, n do
		if i > 1 then
			at += separation
		end
		local to = if stretches[i] and i == n then total else at + finals[i]
		if vertical then
			fit(children[i], 0, at, across, to - at)
		else
			fit(children[i], at, 0, to - at, across)
		end
		at = to
	end
end

-- These two arrange at once, as in Godot.
Class.prop(Box, "alignment", 0, function(self, v)
	if self.alignment ~= v then
		self.alignment = v
		Box._sort(self)
	end
end)
Class.prop(Box, "vertical", false, function(self, v)
	self.vertical = v
	updateMinimum(self)
	Box._sort(self)
end)
VBox.vertical = true
Box.is_vertical = Box.get_vertical

function Box.add_spacer(self, atBegin: boolean?)
	local spacer = Class.instantiate(Control)
	spacer.mouse_filter = 1
	if self.vertical then
		spacer.size_flags_vertical = 3
	else
		spacer.size_flags_horizontal = 3
	end
	self:add_child(spacer)
	if atBegin then
		self:move_child(spacer, 0)
	end
	return spacer
end

function Box._on_note(self, what: number)
	Container._on_note(self, what)
	if what == TRANSLATION_CHANGED then
		queueSort(self)
	end
end

---------------------------------------------------------------------------------------------
-- GridContainer
---------------------------------------------------------------------------------------------
local Grid = Class.native("GridContainer", Container)
Themes.bind(Grid, { h_separation = "constant", v_separation = "constant" })
sortedProp(Grid, "columns", 1, true)

local function gridMinimums(self, takes)
	local columns = self.columns
	local widths, heights, expandColumn, expandRow = {}, {}, {}, {}
	local count = 0
	for _, child in self._children do
		if takes(child) then
			local column, row = count % columns, count // columns
			count += 1
			local minimum = combinedMinimum(child)
			widths[column] = max(widths[column] or 0, toInt(minimum.x))
			heights[row] = max(heights[row] or 0, toInt(minimum.y))
			if band(child.size_flags_horizontal, EXPAND) ~= 0 then
				expandColumn[column] = true
			end
			if band(child.size_flags_vertical, EXPAND) ~= 0 then
				expandRow[row] = true
			end
		end
	end
	return widths, heights, expandColumn, expandRow, count
end

function Grid.get_minimum_size(self)
	local widths, heights, _, _, count = gridMinimums(self, counted)
	if count == 0 then
		return ZERO
	end
	local items = Themes.items(self)
	local w, h = 0, 0
	for _, width in widths do
		w += width
	end
	for _, height in heights do
		h += height
	end
	w += items.h_separation * (min(count, self.columns) - 1)
	h += items.v_separation * ((count - 1) // self.columns)
	return vcreate(w, h, 0)
end

-- Along one axis: how long each expanding track is, and before which track the pixels that are
-- left over go, one each. Tracks whose minimum is more than their share stop expanding.
local function shareTracks(space: number, minimums, expanding, limit: number, used: number): (number, number)
	for i, length in minimums do
		if not expanding[i] then
			space -= length
		end
	end
	local count = 0
	for _ in expanding do
		count += 1
	end
	while count > 0 do
		local widest, fits
		for i = 0, limit - 1 do
			if expanding[i] then
				widest = widest or i
				if (minimums[i] or 0) > (minimums[widest] or 0) then
					widest = i
				end
			end
		end
		fits = space / count >= (minimums[widest] or 0)
		if fits then
			break
		end
		expanding[widest] = nil
		count -= 1
		space -= minimums[widest]
	end
	if count == 0 then
		return 0, 0
	end
	local each = toInt(space / count)
	local left = toInt(space - count * each)
	local before = 0
	for i = 0, used - 1 do
		if left == 0 then
			break
		end
		if expanding[i] then
			before = i + 1
			left -= 1
		end
	end
	return each, before
end

function Grid._sort(self)
	local items = Themes.items(self)
	local dx, dy = items.h_separation, items.v_separation
	local columns = self.columns
	local widths, heights, expandColumn, expandRow, count = gridMinimums(self, arranged)
	local usedColumns, usedRows = min(count, columns), ceil(count / columns)
	for i = count, columns - 1 do
		expandColumn[i] = true
	end
	local size = self.size
	local columnShare, columnPixels = shareTracks(size.x - dx * max(usedColumns - 1, 0), widths, expandColumn, columns, usedColumns)
	local rowShare, rowPixels = shareTracks(size.y - dy * max(usedRows - 1, 0), heights, expandRow, usedRows, usedRows)
	local x, y, index = 0, 0, 0
	for _, child in self._children do
		if arranged(child) then
			local column, row = index % columns, index // columns
			index += 1
			if column == 0 then
				x = 0
				if row > 0 then
					y += (if expandRow[row - 1] then rowShare else heights[row - 1]) + dy
					if expandRow[row - 1] and row - 1 < rowPixels then
						y += 1
					end
				end
			end
			local w = if expandColumn[column] then columnShare else widths[column]
			local h = if expandRow[row] then rowShare else heights[row]
			if expandColumn[column] and column < columnPixels then
				w += 1
			end
			if expandRow[row] and row < rowPixels then
				h += 1
			end
			fit(child, x, y, w, h)
			x += w + dx
		end
	end
end

---------------------------------------------------------------------------------------------
-- MarginContainer, PanelContainer, CenterContainer
---------------------------------------------------------------------------------------------
local Margin = Class.native("MarginContainer", Container)
Themes.bind(Margin, { margin_left = "constant", margin_top = "constant", margin_right = "constant", margin_bottom = "constant" })

function Margin.get_minimum_size(self)
	local items = Themes.items(self)
	return largest(self) + vcreate(items.margin_left + items.margin_right, items.margin_top + items.margin_bottom, 0)
end

function Margin.get_margin_size(self, side: number): number
	return Themes.items(self)["margin_" .. ({ [0] = "left", "top", "right", "bottom" })[side]]
end

function Margin._sort(self)
	local items = Themes.items(self)
	local left, top = items.margin_left, items.margin_top
	local w = toInt(self.size.x - left - items.margin_right)
	local h = toInt(self.size.y - top - items.margin_bottom)
	for _, child in self._children do
		if arranged(child) then
			fit(child, left, top, w, h)
		end
	end
end

local PanelContainer = Class.native("PanelContainer", Container)
PanelContainer.mouse_filter = 0 -- MOUSE_FILTER_STOP
Themes.bind(PanelContainer, { panel = "stylebox" })

function PanelContainer.get_minimum_size(self)
	return largest(self) + Themes.items(self).panel:get_minimum_size()
end

function PanelContainer._sort(self)
	local panel = Themes.items(self).panel
	local size, at = self.size - panel:get_minimum_size(), panel:get_offset()
	for _, child in self._children do
		if arranged(child) then
			fit(child, at.x, at.y, size.x, size.y)
		end
	end
end

function PanelContainer._draw_native(self)
	Themes.items(self).panel:draw(self._id, Rect2.new(ZERO, self.size))
end

local Center = Class.native("CenterContainer", Container)
sortedProp(Center, "use_top_left", false, true)
Center.is_using_top_left = Center.get_use_top_left

function Center.get_minimum_size(self)
	return if self.use_top_left then ZERO else largest(self)
end

function Center._sort(self)
	local size = if self.use_top_left then ZERO else self.size
	for _, child in self._children do
		if arranged(child) then
			local minimum = combinedMinimum(child)
			fit(child, floor((size.x - minimum.x) / 2), floor((size.y - minimum.y) / 2), minimum.x, minimum.y)
		end
	end
end

---------------------------------------------------------------------------------------------
-- FlowContainer
---------------------------------------------------------------------------------------------
local Flow = Class.native("FlowContainer", Container)
local HFlow = Class.native("HFlowContainer", Flow)
local VFlow = Class.native("VFlowContainer", Flow)
Themes.bind(Flow, { h_separation = "constant", v_separation = "constant" })
HFlow._themeFields, VFlow._themeFields = Flow._themeFields, Flow._themeFields
Flow._across, Flow._lines, Flow._firstLine = 0, 0, 0

function Flow.get_minimum_size(self)
	local size = largest(self)
	local any = false
	for _, child in self._children do
		any = any or counted(child)
	end
	if not any then
		return ZERO
	end
	return if self.vertical then vcreate(self._across, toInt(size.y), 0) else vcreate(toInt(size.x), self._across, 0)
end

-- What the last line that is not full is moved by, against `alignment` of the others.
local function wrapOffset(alignment: number, last: number, applies: boolean, spare: number, before: number): number
	if applies and last ~= 0 and last ~= alignment + 1 then
		if alignment == 0 then
			return if last == 3 then spare - before else (spare - before) * 0.5
		elseif alignment == 1 then
			return if last == 3 then spare - before * 0.5 else before * 0.5
		end
		return if last == 1 then before else before + (spare - before) * 0.5
	end
	return if alignment == 0 then 0 elseif alignment == 1 then spare * 0.5 else spare
end

function Flow._sort(self)
	if not self:is_visible_in_tree() then
		return
	end
	local vertical = self.vertical
	local items = Themes.items(self)
	local gap = if vertical then items.v_separation else items.h_separation -- between children of a line
	local lineGap = if vertical then items.h_separation else items.v_separation
	local size = self.size
	local length = toInt(if vertical then size.y else size.x)
	local lines, line = {}, { n = 0, thick = 0, ratios = 0, filled = false }
	local along, lastLength = 0, 0
	for _, child in self._children do
		if arranged(child) then
			local minimum = combinedMinimum(child)
			local mx, my = toInt(minimum.x), toInt(minimum.y)
			local own, thick = if vertical then my else mx, if vertical then mx else my
			if line.n > 0 then
				along += gap
			end
			if along + own > length then
				line.spare, line.filled = length - (along - gap), true
				lines[#lines + 1] = line
				line = { n = 0, thick = 0, ratios = 0, filled = false }
				along = 0
			end
			line.thick = max(line.thick, thick)
			local flags = if vertical then child.size_flags_vertical else child.size_flags_horizontal
			if band(flags, EXPAND) ~= 0 then
				line.ratios += child.size_flags_stretch_ratio
			end
			along += own
			lastLength = own
			line.n += 1
			line[line.n] = { child, mx, my }
		end
	end
	line.spare, line.filled = length - along, line.n > 0 and along + lastLength > length
	lines[#lines + 1] = line
	local at = 0
	for i, current in lines do
		along = 0
		if math.abs(current.ratios) < 0.00001 then
			along = toInt(wrapOffset(self.alignment, self.last_wrap_alignment, i > 1 and not current.filled, current.spare,
				if i > 1 then lines[i - 1].spare else 0))
		end
		for k = 1, current.n do
			local child, w, h = current[k][1], current[k][2], current[k][3]
			local fh, fv = child.size_flags_horizontal, child.size_flags_vertical
			if vertical then
				if band(fh, FILL + SHRINK_CENTER + SHRINK_END) ~= 0 then
					w = current.thick
				end
				if band(fv, EXPAND) ~= 0 then
					h += toInt(current.spare * child.size_flags_stretch_ratio / current.ratios)
				end
			else
				if band(fv, FILL + SHRINK_CENTER + SHRINK_END) ~= 0 then
					h = current.thick
				end
				if band(fh, EXPAND) ~= 0 then
					w += toInt(current.spare * child.size_flags_stretch_ratio / current.ratios)
				end
			end
			local x, y = if vertical then at else along, if vertical then along else at
			if self.reverse_fill then
				if vertical then
					x = size.x - x - w
				else
					y = size.y - y - h
				end
			end
			fit(child, x, y, w, h)
			along += (if vertical then h else w) + gap
		end
		if i < #lines then
			at += current.thick + lineGap
		end
	end
	self._across = at + lines[#lines].thick
	self._lines, self._firstLine = #lines, lines[1].n
	updateMinimum(self)
end

for name, default in { alignment = 0, last_wrap_alignment = 0, reverse_fill = false } do
	Class.prop(Flow, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			if rawget(self, "_tree") then
				Flow._sort(self)
			end
		end
	end)
end
Class.prop(Flow, "vertical", false, function(self, v)
	self.vertical = v
	updateMinimum(self)
	if rawget(self, "_tree") then
		Flow._sort(self)
	end
end)
VFlow.vertical = true
Flow.is_vertical, Flow.is_reverse_fill = Flow.get_vertical, Flow.get_reverse_fill

function Flow.get_line_count(self): number
	return self._lines
end

function Flow.get_line_max_child_count(self): number
	return self._firstLine
end

---------------------------------------------------------------------------------------------
-- AspectRatioContainer
---------------------------------------------------------------------------------------------
local Aspect = Class.native("AspectRatioContainer", Container)
sortedProp(Aspect, "ratio", 1)
sortedProp(Aspect, "stretch_mode", 2)
sortedProp(Aspect, "alignment_horizontal", 1)
sortedProp(Aspect, "alignment_vertical", 1)
Aspect.get_minimum_size = largest

function Aspect._sort(self)
	local size, ratio, mode = self.size, self.ratio, self.stretch_mode
	local byWidth, byHeight = size.x / ratio, size.y
	local scale = if mode == 0 then byWidth elseif mode == 1 then byHeight elseif mode == 2 then min(byWidth, byHeight)
		else max(byWidth, byHeight)
	for _, child in self._children do
		if arranged(child) then
			local minimum = combinedMinimum(child)
			local w, h = max(ratio * scale, minimum.x), max(scale, minimum.y)
			fit(child, (size.x - w) * self.alignment_horizontal / 2, (size.y - h) * self.alignment_vertical / 2, w, h)
		end
	end
end

return { Container = Container, PanelContainer = PanelContainer, fit = fit, arranged = arranged, counted = counted }
