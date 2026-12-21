--!nonstrict
-- RegEx and RegExMatch (modules/regex/regex.cpp, Godot 4.5). The expressions themselves are in
-- core/Regex.luau, whose header says what of PCRE2 it knows.
--
-- As in Godot, search_all() looks for the next match where the last one ended (a character
-- further on when that one was empty), and sub() works as pcre2_substitute() does: after an
-- empty match it looks for a longer one at the same place first.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Regex = require("../core/Regex")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")

local RefCounted = ObjectModule.RefCounted

local OK, FAILED = 0, 1

local function fail(message: string)
	Signal.reportError(message, "")
end

-- The characters from..to (0-based, `to` not included) of a list of code points.
local function slice(codes: { number }, from: number, to: number): string
	local parts = table.create(to - from)
	for i = from + 1, to do
		parts[i - from] = utf8.char(codes[i])
	end
	return table.concat(parts)
end

---------------------------------------------------------------------------------------------
-- RegExMatch
---------------------------------------------------------------------------------------------
local RegExMatch = Class.native("RegExMatch", RefCounted)

function RegExMatch.__init(self)
	self._codes = {}
	self._starts, self._ends = {}, {}
	self._groups = -1 -- (of a match that no search made: get_group_count() gives 0)
	self._names = Dictionary.new()
	self._subject = ""
end

Class.vprop(RegExMatch, "subject", function(self): string
	return self._subject
end)

Class.vprop(RegExMatch, "names", function(self)
	return self._names:duplicate()
end)

-- A group's number from its number or name, nil for one that is not there.
local function find(self, group: (number | string)?): number?
	if type(group) == "string" then
		return self._names:get(group)
	end
	local index = math.modf(group or 0)
	return if index >= 0 and index <= self._groups then index else nil
end

function RegExMatch.get_string(self, group: (number | string)?): string
	local index = find(self, group)
	if index == nil or self._starts[index] < 0 then
		return ""
	end
	return slice(self._codes, self._starts[index], self._ends[index])
end

Class.vprop(RegExMatch, "strings", function(self)
	local out = Array.new()
	for i = 0, self._groups do
		out:append(RegExMatch.get_string(self, i))
	end
	return out
end)

function RegExMatch.get_group_count(self): number
	return math.max(self._groups, 0)
end

function RegExMatch.get_start(self, group: (number | string)?): number
	local index = find(self, group)
	return if index then self._starts[index] else -1
end

function RegExMatch.get_end(self, group: (number | string)?): number
	local index = find(self, group)
	return if index then self._ends[index] else -1
end

---------------------------------------------------------------------------------------------
-- RegEx
---------------------------------------------------------------------------------------------
local RegEx = Class.native("RegEx", RefCounted)

function RegEx.__init(self)
	self._pattern = ""
	self._compiled = nil
end

function RegEx.compile(self, pattern: string, showError: boolean?): number
	local compiled, message, at = Regex.compile(pattern)
	self._pattern, self._compiled = pattern, compiled
	if compiled == nil then
		if showError ~= false then
			fail(string.format("RegEx.compile: %d: %s", at :: number, message :: string))
		end
		return FAILED
	end
	return OK
end

function RegEx.create_from_string(pattern: string, showError: boolean?)
	local expression = RegEx.new()
	expression:compile(pattern, showError)
	return expression
end

function RegEx.clear(self)
	self._compiled = nil
end

function RegEx.is_valid(self): boolean
	return self._compiled ~= nil
end

function RegEx.get_pattern(self): string
	return self._pattern
end

local function compiledOf(self, what: string)
	if self._compiled == nil then
		fail(`RegEx.{what}: there is no compiled pattern`)
	end
	return self._compiled
end

function RegEx.get_group_count(self): number
	local compiled = compiledOf(self, "get_group_count")
	return if compiled then compiled.groups else 0
end

function RegEx.get_names(self)
	local out = Array.new()
	local compiled = compiledOf(self, "get_names")
	for _, entry in if compiled then compiled.names else {} do
		if not out:has(entry.name) then
			out:append(entry.name)
		end
	end
	return out
end

-- Regex.find, which gives no match (and an error is shown) where a repeated group goes round so
-- often that the calls run out of stack; PCRE has limits of the same kind.
local function findIn(compiled, codes: { number }, stop: number, from: number, more: boolean?)
	local ok, starts, ends = pcall(Regex.find, compiled, codes, stop, from, more)
	if not ok then
		fail("RegEx: " .. tostring(starts))
		return nil, nil
	end
	return starts, ends
end

-- Where a search of `codes` stops, by its `finish` argument (-1 is the end).
local function stopOf(codes: { number }, finish: number?): number
	return if finish and finish >= 0 then math.min(finish, #codes) else #codes
end

-- The matches from `from` on: each of them, or the first alone.
local function searchIn(self, subject: string, from: number, finish: number?, all: boolean)
	local found = {}
	local compiled = compiledOf(self, "search")
	if compiled == nil then
		return found
	elseif from < 0 then
		fail("RegEx: the search offset must not be below 0")
		return found
	end
	local codes = Regex.codes(subject)
	local stop = stopOf(codes, finish)
	while from <= stop do
		local starts, ends = findIn(compiled, codes, stop, from)
		if starts == nil then
			break
		end
		local match = RegExMatch.new()
		match._subject, match._codes = subject, codes
		match._starts, match._ends, match._groups = starts, ends, compiled.groups
		for _, entry in compiled.names do
			if starts[entry.index] >= 0 and not match._names:has(entry.name) then
				match._names:set(entry.name, entry.index)
			end
		end
		table.insert(found, match)
		if not all then
			break
		end
		from = if starts[0] == ends[0] then ends[0] + 1 else ends[0]
	end
	return found
end

function RegEx.search(self, subject: string, from: number?, finish: number?)
	return searchIn(self, subject, from or 0, finish, false)[1]
end

function RegEx.search_all(self, subject: string, from: number?, finish: number?)
	return Array.from(searchIn(self, subject, from or 0, finish, true))
end

-- A replacement as a list of texts, groups ({ number } or { name }) and places ({ place = }).
-- After a "$": 1, {1}, name, {name} or <name> is what a group matched, & the whole match, ` what
-- is before it, ' what is after it, _ all of the subject, and $ a dollar. nil for anything else.
local function readReplacement(text: string)
	local parts = {}
	local at = 1
	while true do
		local dollar = string.find(text, "$", at, true)
		if dollar == nil then
			table.insert(parts, string.sub(text, at))
			return parts
		end
		table.insert(parts, string.sub(text, at, dollar - 1))
		local symbol = string.match(text, "^[$&`'_]", dollar + 1)
		if symbol then
			table.insert(parts, if symbol == "$" then "$" elseif symbol == "&" then { 0 } else { place = symbol })
			at = dollar + 2
		else
			local inside = string.match(text, "^{([%w_]+)}", dollar + 1) or string.match(text, "^<([%w_]+)>", dollar + 1)
			local name = inside or string.match(text, "^%d+", dollar + 1) or string.match(text, "^%a[%w_]*", dollar + 1)
			if name == nil or string.find(name, "^%d+[%a_]") then
				return nil
			end
			table.insert(parts, { tonumber(name) or name })
			at = dollar + 1 + #name + (if inside then 2 else 0)
		end
	end
end

function RegEx.sub(self, subject: string, replacement: string, all: boolean?, from: number?, finish: number?): string
	local compiled = compiledOf(self, "sub")
	if compiled == nil then
		return ""
	end
	local at = from or 0
	if at < 0 then
		fail("RegEx.sub: the offset must not be below 0")
		return ""
	end
	local codes = Regex.codes(subject)
	local stop = stopOf(codes, finish)
	local parts = readReplacement(replacement)
	if at > stop then
		fail("RegEx.sub: the offset is past the end")
		return ""
	end

	-- The numbers of the groups a part can mean.
	local function groupsOf(part): { number }
		if type(part[1]) == "number" then
			return if part[1] <= compiled.groups then { part[1] } else {}
		end
		local indices = {}
		for _, entry in compiled.names do
			if entry.name == part[1] then
				table.insert(indices, entry.index)
			end
		end
		return indices
	end

	local out = {}
	local copied = 0
	local more = false -- whether the last match was empty: only a longer one counts there
	while at <= stop do
		local starts, ends = findIn(compiled, codes, stop, at, more)
		if starts then
			if parts == nil then
				fail("RegEx.sub: the replacement is not a valid one")
				return ""
			end
			table.insert(out, slice(codes, copied, starts[0]))
			for _, part in parts do
				if type(part) == "string" then
					table.insert(out, part)
				elseif part.place then
					local from = if part.place == "'" then ends[0] else 0
					table.insert(out, slice(codes, from, if part.place == "`" then starts[0] else stop))
				else
					local indices = groupsOf(part)
					if #indices == 0 then
						fail("RegEx.sub: the replacement names a group that the pattern lacks")
					end
					for _, index in indices do
						if starts[index] >= 0 then
							table.insert(out, slice(codes, starts[index], ends[index]))
							break
						end
					end
				end
			end
			at, copied = ends[0], ends[0]
			more = starts[0] == ends[0]
			if not all then
				break
			end
		elseif more then
			at += 1
			more = false
		else
			break
		end
	end
	table.insert(out, slice(codes, copied, #codes))
	return table.concat(out)
end

return { RegEx = RegEx, RegExMatch = RegExMatch }
