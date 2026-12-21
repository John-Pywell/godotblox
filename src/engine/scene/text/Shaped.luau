--!nonstrict
-- One shaped piece of text: Godot's shaped text buffer (modules/text_server_adv/
-- text_server_adv.cpp and servers/text_server.cpp), for text that runs from left to right.
--
--     local s = Shaped.new()
--     Shaped.add(s, "text", font, 16)
--     Shaped.width(s)
--
-- Positions count characters from 0. `s.glyphs` is a list from 1 of
--     start, stop      the characters it stands for
--     face, glyph      see Faces.luau; glyph is nil where nothing is drawn
--     advance, xoff    in pixels
--     times            how often it repeats
--     soft, hard       a line may / must end behind it
--     space, tab, punct, hyphen (a soft hyphen), virtual (it stands for no character)
-- `s.separators`, a set of characters, can take the place of what ends a word besides spaces.
-- Text from right to left, vertical text and OpenType features other than kerning and standard
-- ligatures are not shaped.

local Faces = require("./Faces")
local Unicode = require("./Unicode")

local floor, ceil, round, max = math.floor, math.ceil, math.round, math.max
local isLinebreak, isWhitespace, isBlank, isControl, isPunct, scriptOf, joins =
	Unicode.isLinebreak, Unicode.isWhitespace, Unicode.isBlank, Unicode.isControl, Unicode.isPunct, Unicode.script, Unicode.joins

local Shaped = {}

-- TextServer.LineBreakFlag
local MANDATORY, WORD, GRAPHEME, ADAPTIVE, TRIM_EDGES, TRIM_INDENT, TRIM_START, TRIM_END = 1, 2, 4, 8, 16, 32, 64, 128
local has = function(flags: number, bit: number): boolean
	return bit32.band(flags, bit) ~= 0
end
Shaped.has = has

function Shaped.new()
	return { start = 0, stop = 0, text = {}, spans = {}, glyphs = {}, width = 0, ascent = 0, descent = 0, valid = true, broken = false, version = Faces.version,
		trimmed = false, trimPos = -1, ellipsisPos = -1 }
end

local function invalidate(s)
	s.valid = false
	s.broken = false
	s.breaks = nil
end

function Shaped.clear(s)
	s.start, s.stop = 0, 0
	s.text, s.spans = {}, {}
	invalidate(s)
end

function Shaped.add(s, text: string, font, size: number, meta): boolean
	if size <= 0 then
		return false
	end
	if text == "" then
		return true
	end
	local chars = s.text
	local from = #chars
	for _, cp in utf8.codes(text) do
		chars[#chars + 1] = cp
	end
	table.insert(s.spans, { start = from, stop = #chars, font = font, size = size, meta = meta })
	s.stop = #chars
	invalidate(s)
	return true
end

---------------------------------------------------------------------------------------------
-- shaping
---------------------------------------------------------------------------------------------

-- Characters from..to-1 (from 0) of one script and font. (TextServerAdvanced::_shape_run)
local function shapeRun(s, from: number, to: number, span)
	local chars, glyphs = s.text, s.glyphs
	local font, size = span.font, span.size
	local face = Faces.of(font, size)
	local spacingGlyph = font and font.spacing_glyph or 0
	local spacingSpace = font and font.spacing_space or 0
	local lastRun = to == s.stop
	local fractional, keep = face.fractional, face.keep
	local kerning = face.kerning
	local remainder = 0
	local otherSource, otherRemainder = nil, 0
	local ascent, descent = face.asc + (font and font.spacing_top or 0), face.desc + (font and font.spacing_bottom or 0)
	if face.empty then
		ascent, descent = 0, 0
	end
	local i = from
	local current = nil -- glyph at i when the last step has looked it up
	while i < to do
		local cp = chars[i + 1]
		local count = 1
		local g = current or face:glyph(cp)
		current = nil
		if g and face.ligatures and g.own then
			local options = face.ligatures[cp]
			if options then
				for _, option in options do
					local n = #option
					if i + n <= to then
						local same = true
						for k = 2, n do
							if chars[i + k] ~= option[k] then
								same = false
								break
							end
						end
						if same then
							local joined = face:glyph(option.cp)
							if joined and joined.own then
								g, count = joined, n
							end
							break
						end
					end
				end
			end
		end
		if isBlank(cp) or isLinebreak(cp) then
			remainder = 0
			otherRemainder = 0
		end
		local advance, xoff = 0, 0
		if not g and not isControl(cp) then
			g = face:glyph(63) -- a question mark for a character that no font has
		elseif g and isControl(cp) and (cp == 0xAD or cp >= 0x200B) then
			g = nil
		end
		if g then
			local exact = g.advance
			local nextCp = chars[i + count + 1]
			if nextCp and i + count < to then
				local following = face:glyph(nextCp)
				current = following
				if following and following.source == g.source and g.cp < 65536 and nextCp < 65536 then
					if g.own or g.source == 1 then
						exact += kerning[g.cp * 65536 + nextCp] or 0
					elseif g.data.kerning and type(g.source) == "table" then
						exact += (g.data.kerning[g.cp * 65536 + nextCp] or 0) * g.scale
					end
				end
			end
			if fractional then
				advance = exact
			elseif g.own or face.empty then
				local full = remainder + exact
				advance = round(full)
				if keep then
					remainder = full - advance
				end
			else
				if g.source ~= otherSource then
					otherSource, otherRemainder = g.source, 0
				end
				local full = otherRemainder + exact
				advance = round(full)
				if keep then
					otherRemainder = full - advance
				end
			end
			if not g.own then
				ascent, descent = max(ascent, g.asc), max(descent, g.desc)
			end
		end
		if not (lastRun and i + count >= to) and (not g or g.own) then
			if spacingSpace ~= 0 and isWhitespace(cp) then
				advance += spacingSpace
			else
				advance += spacingGlyph
			end
		end
		glyphs[#glyphs + 1] = { start = i + s.start, stop = i + count + s.start, face = face, font = font, size = size, glyph = g, advance = advance, xoff = xoff, times = 1, span = span }
		s.width += advance
		i += count
	end
	s.ascent = max(s.ascent, ascent)
	s.descent = max(s.descent, descent)
end

local function shape(s)
	s.glyphs = {}
	s.width, s.ascent, s.descent = 0, 0, 0
	s.trimmed, s.trimPos, s.ellipsisPos, s.ellipsis = false, -1, -1, nil
	s.valid = true
	s.broken = false
	s.version = Faces.version
	local chars = s.text
	local n = #chars
	if n == 0 then
		return
	end
	local spanIndex = 1
	local from = 0
	local script = 0
	for i = 0, n do
		local span = s.spans[spanIndex]
		local own = if i < n then scriptOf(chars[i + 1]) else 0
		local cut = i == n or i == span.stop
		if own ~= 0 and script ~= 0 and own ~= script then
			cut = true
		end
		if cut and i > from then
			shapeRun(s, from, i, span)
			from = i
		end
		if i < n and i == span.stop then
			spanIndex += 1
		end
		if own ~= 0 then
			script = own
		end
	end
end

local function ready(s)
	if not s.valid or s.version ~= Faces.version then
		if s.parent then
			ready(s.parent)
			Shaped.cut(s, s.parent, s.start, s.stop - s.start)
		else
			shape(s)
		end
	end
end
Shaped.ready = ready
function Shaped.isReady(s): boolean
	return s.valid and s.version == Faces.version
end

-- Marks the glyphs a line may or must end behind, and puts an empty glyph where it may end
-- without a space. (_shaped_text_update_breaks)
local function markBreaks(s)
	ready(s)
	if s.broken then
		return
	end
	s.broken = true
	local chars, from = s.text, s.start
	local separators = s.separators
	local breaks = Unicode.lineBreaks(chars)
	local out = {}
	for _, gl in s.glyphs do
		out[#out + 1] = gl
		local c = chars[gl.start - from + 1]
		if c == 0x09 or c == 0x0B then
			gl.tab = true
		elseif c == 0xAD then
			gl.hyphen = true
		end
		if isWhitespace(c) then
			gl.space = true
		end
		if separators then
			gl.punct = separators[c]
		else
			gl.punct = isPunct(c) and c ~= 0x5F
		end
		local at = breaks[gl.stop - from]
		if at ~= nil then
			if at and isLinebreak(c) then
				gl.hard = true
			elseif isWhitespace(c) or c == 0xAD then
				gl.soft = true
			elseif gl.stop ~= s.stop then
				out[#out + 1] = { start = gl.start, stop = gl.stop, face = gl.face, font = gl.font, size = gl.size, advance = 0, xoff = 0, times = 1, span = gl.span,
					soft = true, space = true, virtual = true, punct = gl.punct }
			end
		end
	end
	s.glyphs = out
end
Shaped.markBreaks = markBreaks

-- Makes `s` the part of `source` from character `from` on. (_shape_substr)
function Shaped.cut(s, source, from: number, count: number)
	ready(source)
	s.parent = source
	s.start, s.stop = from, from + count
	s.valid = true
	s.version = Faces.version
	s.broken = source.broken
	s.trimmed, s.trimPos, s.ellipsisPos, s.ellipsis = false, -1, -1, nil
	s.width, s.ascent, s.descent = 0, 0, 0
	s.spans = source.spans
	s.text = table.create(count)
	for i = 1, count do
		s.text[i] = source.text[from - source.start + i]
	end
	local glyphs = {}
	for _, gl in source.glyphs do
		if gl.start >= from and gl.stop <= from + count then
			local copy = table.clone(gl)
			if gl.hyphen and gl.stop == from + count then
				local dash = gl.face:glyph(0xAD)
				if dash then
					copy.glyph = dash
					copy.advance = dash.whole
				end
			end
			glyphs[#glyphs + 1] = copy
			local face, font, g = gl.face, gl.font, gl.glyph
			s.width += copy.advance * copy.times
			if g and not g.own then
				s.ascent, s.descent = max(s.ascent, g.asc), max(s.descent, g.desc)
			elseif not face.empty then
				s.ascent = max(s.ascent, face.asc + (font and font.spacing_top or 0))
				s.descent = max(s.descent, face.desc + (font and font.spacing_bottom or 0))
			end
		end
	end
	s.glyphs = glyphs
	return s
end

function Shaped.substr(source, from: number, count: number)
	return Shaped.cut(Shaped.new(), source, from, count)
end

---------------------------------------------------------------------------------------------
-- lines
---------------------------------------------------------------------------------------------

local function edge(gl): boolean
	return not gl.hyphen and (gl.space or gl.hard or gl.soft) == true
end

-- Where the lines of a text begin and end when it is set `width` wide: {start, stop, start,
-- stop, ...}. (TextServer::shaped_text_get_line_breaks)
function Shaped.lineBreaks(s, width: number, start: number, flags: number): { number }
	local lines = {}
	markBreaks(s)
	if has(flags, TRIM_EDGES) then
		flags = bit32.bor(flags, TRIM_START, TRIM_END)
	end
	local trimStart, trimEnd = has(flags, TRIM_START), has(flags, TRIM_END)
	local mandatory, word, grapheme, adaptive = has(flags, MANDATORY), has(flags, WORD), has(flags, GRAPHEME), has(flags, ADAPTIVE)
	local gl = s.glyphs
	local size = #gl
	local line, lineStart = 0, max(start, s.start)
	local lastEnd = lineStart
	local first, safe = 1, 0 -- first glyph of the line, last glyph it can end with
	local words = 0
	local trimNext = false
	local indentEnd, indent = 0, 0
	if has(flags, TRIM_INDENT) then
		for i = 1, size do
			if gl[i].tab or gl[i].space then
				if indent + gl[i].advance * gl[i].times > width then
					indent = 0
				end
				indent += gl[i].advance * gl[i].times
				indentEnd = gl[i].stop
			else
				break
			end
		end
		indent = math.min(indent, 0.6 * width)
	end
	local room = width
	local i = 1
	-- Ends the line at glyph `at` and continues behind it.
	local function finish(at: number, hard: boolean)
		if trimStart or trimEnd then
			local a, b = first, at
			while trimStart and trimNext and a < b and (hard or not gl[a].hyphen) and (gl[a].space or gl[a].hard or gl[a].soft) do
				a += 1
			end
			while trimEnd and a < b and (hard or not gl[b].hyphen) and (gl[b].space or gl[b].hard or gl[b].soft) do
				b -= 1
			end
			trimNext = true
			if lastEnd <= gl[a].start then
				lines[#lines + 1] = gl[a].start
				lines[#lines + 1] = gl[b].stop
				if width > indent and i - 1 > indentEnd then
					room = width - indent
				end
				lastEnd = if hard then gl[at].stop else gl[b].stop
			end
		elseif lastEnd <= lineStart then
			lines[#lines + 1] = lineStart
			lines[#lines + 1] = gl[at].stop
			if width > indent and i - 1 > indentEnd then
				room = width - indent
			end
			lastEnd = gl[at].stop
		end
		lineStart = gl[at].stop
		first = at + 1
		while first <= size and gl[first].stop == lineStart do
			first += 1
		end
		safe = 0
		line = 0
	end
	while i <= size do
		local g = gl[i]
		if g.start < start then
			first = i + 1
			i += 1
			continue
		end
		local advance = 0
		local j = i
		while j <= size and gl[j].stop == g.stop and gl[j].start == g.start do
			advance += gl[j].advance * gl[j].times
			j += 1
		end
		if room > 0 and line + advance > room and safe > 0 then
			local at = safe
			finish(at, false)
			i = at + 1
			words = 0
			continue
		end
		if mandatory and g.hard then
			finish(i, true)
			i += 1
			continue
		end
		if word then
			if g.soft then
				if g.hyphen then
					local dash = g.face:glyph(0xAD)
					local w = if dash then dash.whole else 0
					if line + advance + w <= width then
						safe = i
						words += 1
					end
				else
					safe = i
					words += 1
				end
			end
			if adaptive and words == 0 then
				safe = i
			end
		end
		if grapheme then
			safe = i
		end
		line += g.advance * g.times
		i += 1
	end
	if size > 0 then
		if #lines == 0 or (lines[#lines] < s.stop and first <= size) then
			if trimStart then
				local a = if first <= size then first else size
				if lastEnd <= gl[a].start then
					while trimNext and a < size and (gl[a].space or gl[a].hard or gl[a].soft) do
						a += 1
					end
					lines[#lines + 1] = gl[a].start
				else
					lines[#lines + 1] = lastEnd
				end
			else
				lines[#lines + 1] = max(lastEnd, lineStart)
			end
			lines[#lines + 1] = s.stop
		end
	else
		lines[1], lines[2] = 0, 0
	end
	return lines
end

-- (shaped_text_get_word_breaks) with the flags Godot asks for by default: words end at spaces
-- and punctuation.
function Shaped.wordBreaks(s): { number }
	markBreaks(s)
	local words = {}
	local from = s.start
	local gl = s.glyphs
	for i, g in gl do
		if (g.space or g.punct) and not g.virtual then
			local upTo = if i == 1 then g.start else gl[i - 1].stop
			if from < upTo then
				words[#words + 1] = from
				words[#words + 1] = upTo
			end
			from = g.stop
		end
	end
	if #gl > 0 and from ~= s.stop then
		words[#words + 1] = from
		words[#words + 1] = s.stop
	end
	return words
end

-- (_shaped_text_tab_align)
function Shaped.tabAlign(s, stops)
	markBreaks(s)
	local n = stops and stops.n or 0
	for i = 0, n - 1 do
		if stops[i] <= 0 then
			return
		end
	end
	if n == 0 then
		return
	end
	local index, off = 0, 0
	for _, g in s.glyphs do
		if g.tab then
			local to = 0
			while to <= off do
				to += stops[index]
				index = (index + 1) % n
			end
			local before = g.advance
			g.advance = to - off
			s.width += g.advance - before
			off = 0
			continue
		end
		off += g.advance * g.times
	end
end

-- TextServer.JustificationFlag
local JUSTIFY_WORDS, JUSTIFY_TRIM, JUSTIFY_AFTER_TAB, JUSTIFY_ELLIPSIS = 2, 4, 8, 16

-- (_shaped_text_fit_to_width)
function Shaped.fit(s, width: number, flags: number)
	markBreaks(s)
	s.narrowest = false
	local gl = s.glyphs
	local from, to = 1, #gl
	if has(flags, JUSTIFY_AFTER_TAB) then
		for i = to, 1, -1 do
			if gl[i].tab then
				from = i
				break
			end
		end
	end
	local current
	if has(flags, JUSTIFY_ELLIPSIS) then
		if s.trimPos < 0 then
			return
		end
		to = math.min(s.trimPos + 1, #gl)
		current = s.trimmedWidth
	else
		current = s.width
	end
	if has(flags, JUSTIFY_TRIM) then
		while from < to and edge(gl[from]) do
			current -= gl[from].advance * gl[from].times
			gl[from].advance = 0
			from += 1
		end
		while from < to and edge(gl[to]) do
			current -= gl[to].advance * gl[to].times
			gl[to].advance = 0
			to -= 1
		end
	else
		while from < to and not gl[from].hyphen and (gl[from].hard or gl[from].soft) do
			from += 1
		end
		while from < to and not gl[to].hyphen and (gl[to].hard or gl[to].soft) do
			to -= 1
		end
	end
	local spaces = 0
	for i = from, to do
		if gl[i].space and not gl[i].hyphen and not gl[i].punct then
			spaces += 1
		end
	end
	if spaces > 0 and has(flags, JUSTIFY_WORDS) then
		local each = (width - current) / spaces
		for i = from, to do
			local g = gl[i]
			if g.space and not g.hyphen and not g.punct then
				local before = g.advance
				g.advance = max(before + each, if g.virtual then 0 else 0.1 * g.size)
				current += g.advance - before
			end
		end
	end
	if floor(width) < floor(current) then
		s.narrowest = true
	end
	if not has(flags, JUSTIFY_ELLIPSIS) then
		s.width = current
	end
end

-- TextServer.TextOverrunFlag
local TRIM, TRIM_WORD, ADD_ELLIPSIS, FORCE_ELLIPSIS, JUSTIFIED = 1, 2, 4, 8, 16
-- TextServer.OverrunBehavior -> flags
Shaped.overrun = {
	[0] = 0,
	[1] = TRIM,
	[2] = TRIM + TRIM_WORD,
	[3] = TRIM + ADD_ELLIPSIS,
	[4] = TRIM + TRIM_WORD + ADD_ELLIPSIS,
	[5] = TRIM + ADD_ELLIPSIS + FORCE_ELLIPSIS,
	[6] = TRIM + TRIM_WORD + ADD_ELLIPSIS + FORCE_ELLIPSIS,
}

-- Cuts the text to a width and works out its ellipsis. (_shaped_text_overrun_trim_to_width)
function Shaped.trim(s, width: number, flags: number, ellipsisChar: number?)
	markBreaks(s)
	s.trimmed = false
	s.ellipsis = nil
	local add, perWord, force = has(flags, ADD_ELLIPSIS), has(flags, TRIM_WORD), has(flags, FORCE_ELLIPSIS)
	local gl = s.glyphs
	local size = #gl
	if not has(flags, TRIM) or size == 0 or width <= 0 or not (s.width > width or force) then
		s.trimPos, s.ellipsisPos = -1, -1
		return
	end
	if has(flags, JUSTIFIED) and not s.narrowest then
		return
	end
	local last = gl[size]
	local face = last.face
	local dot, dots, dotSpacing = nil, 3, 0
	if add or force then
		dot = face:glyph(ellipsisChar or 0x2026)
		if dot then
			dots = 1
		else
			dot = face:glyph(0x2E)
		end
		if dot and dot.own and last.font then
			dotSpacing = last.font.spacing_glyph or 0
		end
	end
	local blank = face:glyph(32)
	local dotAdvance = if dot then dot.whole else 0
	local blankAdvance = if blank then blank.whole else 0
	local ellipsisWidth = 0
	if add and blank then
		-- the width of an ellipsis counts in whole pixels
		ellipsisWidth = floor(dots * dotAdvance + dotSpacing + (if perWord then blankAdvance else 0))
	end
	local total = s.width
	local withoutEllipsis = total
	local trimPos, ellipsisPos = 0, if force then 0 else -1 -- numbers of glyphs that stay
	local cut, cutWithout = -1, -1
	if force and total + ellipsisWidth <= width then
		trimPos, ellipsisPos = -1, size
	else
		for i = size - 1, 0, -1 do
			local g = gl[i + 1]
			total -= g.advance * g.times
			local enough = i >= 6
			if not enough and cutWithout ~= -1 then
				trimPos, ellipsisPos = cutWithout, -1
				total = withoutEllipsis
				break
			end
			if not force and total <= width and cutWithout == -1 then
				if not (perWord and enough) or g.soft then
					cutWithout = i
					withoutEllipsis = total
				end
			end
			if total + (if (enough and add) or force then ellipsisWidth else 0) <= width then
				if not (perWord and enough) or g.soft then
					cut = i
				end
				if cut ~= -1 then
					trimPos = cut
					if add and (enough or force) and total - ellipsisWidth <= width then
						ellipsisPos = trimPos
					end
					break
				end
			end
		end
	end
	s.trimPos, s.ellipsisPos = trimPos, ellipsisPos
	if trimPos == 0 and force and add then
		s.ellipsisPos = 0
	end
	if (trimPos >= 0 and s.width > width) or force then
		if add and (ellipsisPos > 0 or force) then
			s.ellipsis = {}
			if perWord and ellipsisPos > 0 then
				table.insert(s.ellipsis, { glyph = blank, face = face, font = last.font, size = last.size, advance = blankAdvance, xoff = 0, times = 1, space = true, soft = true, virtual = true, start = -1, stop = -1 })
			end
			if dot then
				table.insert(s.ellipsis, { glyph = dot, face = face, font = last.font, size = last.size, advance = dotAdvance, xoff = 0, times = dots, punct = true, virtual = true, start = -1, stop = -1 })
			end
		end
		s.trimmed = true
		s.trimmedWidth = total + (if ellipsisPos ~= -1 then ellipsisWidth else 0)
	end
end

---------------------------------------------------------------------------------------------
-- measures and drawing
---------------------------------------------------------------------------------------------

function Shaped.width(s): number
	ready(s)
	return ceil(if s.trimmed then s.trimmedWidth else s.width) + 0
end

function Shaped.size(s): (number, number)
	ready(s)
	return ceil(if s.trimmed then s.trimmedWidth else s.width) + 0, ceil(s.ascent + s.descent)
end

-- Draws the text with its baseline starting at (x, y). clipLeft and clipRight bound the glyphs
-- that are drawn, counted from x; 0 or less means no bound. (TextServer::shaped_text_draw)
function Shaped.draw(s, x: number, y: number, clipLeft: number, clipRight: number, color, outline: number)
	local off = 0
	local draw = Faces.draw
	local trimPos = s.trimPos
	for i, g in s.glyphs do
		if trimPos >= 0 and i > trimPos then
			break
		end
		for _ = 1, g.times do
			if clipRight > 0 and off + g.advance > clipRight then
				return
			end
			if clipLeft > 0 and off < clipLeft then
				off += g.advance
				continue
			end
			if g.glyph then
				draw(g.glyph, x + off + g.xoff, y, color, outline)
			end
			off += g.advance
		end
	end
	if s.ellipsisPos >= 0 and s.ellipsis then
		for _, g in s.ellipsis do
			for _ = 1, g.times do
				draw(g.glyph, x + off, y, color, outline)
				off += g.advance
			end
		end
	end
end

-- The character position nearest to a place on the line. (shaped_text_hit_test_position)
function Shaped.hit(s, x: number): number
	ready(s)
	local gl = s.glyphs
	local size = #gl
	if size == 0 then
		return 0
	elseif floor(x) <= 0 then
		return gl[1].start
	elseif ceil(x) >= Shaped.width(s) then
		return gl[size].stop
	end
	local off = 0
	for _, g in gl do
		local advance = g.advance * g.times
		if x >= off and x < off + advance then
			if g.virtual then
				return g.start
			end
			local count = g.stop - g.start
			local each = advance / count
			return g.start + math.clamp(floor((x - off) / each + 0.5), 0, count)
		end
		off += advance
	end
	return -1
end

-- Where the caret stands before a character position, the width of the character behind it, and
-- whether that is between characters of one glyph. (shaped_text_get_carets)
function Shaped.caret(s, position: number): (number, number, boolean)
	ready(s)
	local off = 0
	local x, w = 0, 0
	for _, g in s.glyphs do
		local advance = g.advance * g.times
		if not g.virtual and position >= g.start and position <= g.stop then
			local each = advance / (g.stop - g.start)
			x, w = off + each * (position - g.start), each
			if position < g.stop then
				return x, w, position > g.start
			end
		end
		off += advance
	end
	return x, w, false
end

-- The place behind the character that starts at or reaches over `position`, the one before the
-- character that ends there, and the one nearest to it: a letter and the marks upon it count as
-- one character. (shaped_text_next_character_pos and its neighbours)
function Shaped.nextCharacter(s, position: number): number
	local text, from, last = s.text, s.start, s.stop
	if position >= last then
		return position
	end
	position += 1
	while position < last and joins(text[position - from], text[position - from + 1]) do
		position += 1
	end
	return position
end

function Shaped.previousCharacter(s, position: number): number
	local text, from = s.text, s.start
	position = max(position - 1, from)
	while position > from and joins(text[position - from], text[position - from + 1]) do
		position -= 1
	end
	return position
end

function Shaped.closestCharacter(s, position: number): number
	local text, from = s.text, s.start
	if position <= from or position >= s.stop or not joins(text[position - from], text[position - from + 1]) then
		return position
	end
	local before, behind = Shaped.previousCharacter(s, position + 1), Shaped.nextCharacter(s, position)
	return if behind - position < position - before then behind else before
end

-- Whether the text has characters with a glyph, which a space also has. (shaped_text_has_visible_chars)
function Shaped.visible(s): boolean
	ready(s)
	for _, g in s.glyphs do
		if g.glyph and not g.virtual then
			return true
		end
	end
	return false
end

return Shaped
