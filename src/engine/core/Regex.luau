--!nonstrict
--!native
-- Regular expressions as PCRE2 reads them, for Godot's RegEx (scene/RegEx.luau).
--
-- compile() reads a pattern into a tree and turns that into functions: each part of a pattern
-- becomes a function(at) that matches there, calls the function of what follows, and gives where
-- the whole match ends, or nil. A part with several ways to match tries them in PCRE's order
-- until what follows can match too, and puts back what it changed when none can. A repeat of a
-- single character is a plain loop; other repeats go one call deeper for each time around.
--
-- Subjects are lists of code points, places in them 0-based as in Godot. Godot compiles
-- patterns without PCRE's Unicode options: \w, \d, \s, \b and matching without case know the
-- ASCII letters only.
--
-- Not there, and an error when compiled: recursion and calls of groups, conditions, (?|...),
-- verbs such as (*SKIP), callouts, \p, \X and \C.

local Regex = {}

local byte, char = string.byte, string.char
local INF = math.huge
local NEWLINE, RETURN, BACKSPACE, SPACE, HYPHEN = 10, 13, 8, 32, 45
local LAST_ASCII, LAST_PRINTABLE = 127, 126
-- What the two cases of an ASCII letter differ by, and what \c changes in its character.
local CASE_BIT, CONTROL_BIT = 32, 64
-- The characters below this are looked up in a table, the others in a list of ranges.
local LOW = 256
-- How far back PCRE lets a lookbehind of varying length reach.
local MAX_LOOKBEHIND = 255
local MAX_REPEAT = 65535

---------------------------------------------------------------------------------------------
-- Sets of characters: { low = { [code] = true }, high = { from, to, from, to, ... } }
---------------------------------------------------------------------------------------------
local function newSet()
	return { low = {}, high = {} }
end

local function addRange(set, from: number, to: number)
	for c = from, math.min(to, LOW - 1) do
		set.low[c] = true
	end
	if to >= LOW then
		table.insert(set.high, math.max(from, LOW))
		table.insert(set.high, to)
	end
end

local function setOf(...: number)
	local set, ranges = newSet(), { ... }
	for i = 1, #ranges, 2 do
		addRange(set, ranges[i], ranges[i + 1])
	end
	return set
end

local function inverse(set)
	local out = newSet()
	for c = 0, LOW - 1 do
		if not set.low[c] then
			out.low[c] = true
		end
	end
	local ranges = {}
	for i = 1, #set.high, 2 do
		table.insert(ranges, { set.high[i], set.high[i + 1] })
	end
	table.sort(ranges, function(a, b)
		return a[1] < b[1]
	end)
	local from = LOW
	for _, range in ranges do
		if range[1] > from then
			table.insert(out.high, from)
			table.insert(out.high, range[1] - 1)
		end
		from = math.max(from, range[2] + 1)
	end
	table.insert(out.high, from)
	table.insert(out.high, INF)
	return out
end

local function union(into, set)
	for c in set.low do
		into.low[c] = true
	end
	table.move(set.high, 1, #set.high, #into.high + 1, into.high)
end

-- The set with both cases of its ASCII letters.
local function withoutCase(set)
	for c = byte("A"), byte("Z") do
		if set.low[c] or set.low[c + CASE_BIT] then
			set.low[c], set.low[c + CASE_BIT] = true, true
		end
	end
	return set
end

local DIGIT = setOf(48, 57)
local WORD = setOf(48, 57, 65, 90, 95, 95, 97, 122)
local WHITE = setOf(9, 13, 32, 32)
-- \h and \v: spaces along a line, and what ends one
local ACROSS = setOf(9, 9, 32, 32, 0xA0, 0xA0, 0x1680, 0x1680, 0x180E, 0x180E, 0x2000, 0x200A, 0x202F, 0x202F, 0x205F, 0x205F, 0x3000, 0x3000)
local DOWN = setOf(10, 13, 0x85, 0x85, 0x2028, 0x2029)
local ANYTHING = inverse(newSet())
local NOT_LINE_END = inverse(setOf(NEWLINE, NEWLINE))

local ESCAPED_SETS = {
	d = DIGIT, D = inverse(DIGIT), w = WORD, W = inverse(WORD), s = WHITE, S = inverse(WHITE),
	h = ACROSS, H = inverse(ACROSS), v = DOWN, V = inverse(DOWN),
}
local NAMED_SETS = {
	alnum = setOf(48, 57, 65, 90, 97, 122), alpha = setOf(65, 90, 97, 122), ascii = setOf(0, 127), blank = setOf(9, 9, 32, 32),
	cntrl = setOf(0, 31, 127, 127), digit = DIGIT, graph = setOf(33, 126), lower = setOf(97, 122), print = setOf(32, 126),
	punct = setOf(33, 47, 58, 64, 91, 96, 123, 126), space = WHITE, upper = setOf(65, 90), word = WORD,
	xdigit = setOf(48, 57, 65, 70, 97, 102),
}
local ESCAPED_CODES = { a = 7, e = 27, f = 12, n = NEWLINE, r = RETURN, t = 9 }

local function isWord(c: number?): boolean
	return c ~= nil and WORD.low[c] == true
end

---------------------------------------------------------------------------------------------
-- The parser: a pattern into a tree of { kind = ... }
---------------------------------------------------------------------------------------------
-- Its state: codes, at (1-based), flags (the letters of (?i) that are on), groups (how many
-- capture so far), total (how many do in all), looks (how many lookaheads and lookbehinds it is
-- in), names and references (as they were found).
local parseAlternatives

local function complain(state, message: string)
	error({ message = message, at = math.min(state.at - 1, #state.codes) }, 0)
end

-- A code point as ASCII text: "" for none, "?" for one that is not ASCII.
local function letter(c: number?): string
	return if c == nil then "" elseif c <= LAST_ASCII then char(c) else "?"
end

local function peek(state, ahead: number?): string
	return letter(state.codes[state.at + (ahead or 0)])
end

local function sees(state, text: string): boolean
	for i = 1, #text do
		if state.codes[state.at + i - 1] ~= byte(text, i) then
			return false
		end
	end
	return true
end

local function accept(state, text: string): boolean
	if sees(state, text) then
		state.at += #text
		return true
	end
	return false
end

-- Passes over the characters that a Lua pattern for one character matches, at most `most` of
-- them, and gives them.
local function take(state, pattern: string, most: number?): string
	local out = {}
	while #out < (most or INF) do
		local c = state.codes[state.at]
		if c == nil or c > LAST_ASCII or not string.find(char(c), pattern) then
			break
		end
		table.insert(out, char(c))
		state.at += 1
	end
	return table.concat(out)
end

local function readName(state, closing: string): string
	local name = take(state, "[%w_]")
	if name == "" then
		complain(state, "subpattern name expected")
	elseif string.find(name, "^%d") then
		complain(state, "subpattern name must start with a non-digit")
	elseif not accept(state, closing) then
		complain(state, "syntax error in subpattern name (missing terminator?)")
	end
	return name
end

-- The digits of \x{...} or \o{...} after the brace.
local function readBracedCode(state, digit: string, base: number): number?
	local digits = take(state, digit)
	if digits == "" or not accept(state, "}") then
		complain(state, "no number between the braces of an escape (closing brace missing?)")
	end
	return tonumber(digits, base)
end

-- An escape that is one character, or nil. `state.at` is after the backslash.
local function escapedCode(state): number?
	local c = peek(state)
	if c == "" then
		complain(state, "\\ at end of pattern")
	elseif ESCAPED_CODES[c] then
		state.at += 1
		return ESCAPED_CODES[c]
	elseif accept(state, "x{") then
		return readBracedCode(state, "%x", 16)
	elseif accept(state, "x") then
		return tonumber(take(state, "%x", 2), 16) or 0
	elseif accept(state, "o{") then
		return readBracedCode(state, "[0-7]", 8)
	elseif c == "0" then
		return tonumber(take(state, "[0-7]", 3), 8)
	elseif accept(state, "c") then
		local code = state.codes[state.at]
		if code == nil or code < SPACE or code > LAST_PRINTABLE then
			complain(state, "\\c must be followed by a printable ASCII character")
		end
		state.at += 1
		return bit32.bxor(byte(string.upper(char(code))), CONTROL_BIT)
	elseif not string.find(c, "%w") then
		state.at += 1
		return state.codes[state.at - 1]
	end
	return nil
end

-- A [:name:] at `state.at`, or nil.
local function readNamedSet(state)
	local start = state.at
	if not accept(state, "[:") then
		return nil
	end
	local negated = accept(state, "^")
	local name = take(state, "%a")
	if not accept(state, ":]") then
		state.at = start
		return nil
	end
	local set = NAMED_SETS[name]
	if set == nil then
		complain(state, "unknown POSIX class name")
	end
	if state.flags.i and (name == "lower" or name == "upper") then
		set = NAMED_SETS.alpha
	end
	return if negated then inverse(set) else set
end

-- The next character or set between brackets: a code point, or nil and a set.
local function readClassItem(state): (number?, any)
	local set = readNamedSet(state)
	if set then
		return nil, set
	elseif not accept(state, "\\") then
		state.at += 1
		return state.codes[state.at - 1], nil
	end
	local c = peek(state)
	if ESCAPED_SETS[c] then
		state.at += 1
		return nil, ESCAPED_SETS[c]
	elseif accept(state, "b") then
		return BACKSPACE, nil
	elseif string.find(c, "[1-7]") then
		return tonumber(take(state, "[0-7]", 3), 8), nil
	end
	local code = escapedCode(state)
	if code == nil then
		complain(state, "unrecognized character follows \\ in a character class")
	end
	return code, nil
end

-- What is between brackets. `state.at` is after the "[".
local function parseClass(state)
	local set = newSet()
	local negated = accept(state, "^")
	local first = true
	while first or not accept(state, "]") do
		if state.at > #state.codes then
			complain(state, "missing terminating ] for character class")
		end
		first = false
		local from, class = readClassItem(state)
		-- (a hyphen that is the last one of the class is itself)
		local isRange = peek(state) == "-" and peek(state, 1) ~= "]" and peek(state, 1) ~= ""
		if class then
			union(set, class)
			if isRange then
				complain(state, "invalid range in character class")
			end
		else
			local to = from
			if isRange then
				state.at += 1
				to, class = readClassItem(state)
				if class then
					complain(state, "invalid range in character class")
				elseif to < from then
					complain(state, "range out of order in character class")
				end
			end
			addRange(set, from, to)
		end
	end
	if state.flags.i then
		withoutCase(set)
	end
	return { kind = "set", set = if negated then inverse(set) else set }
end

local function literal(state, code: number)
	if state.flags.i and string.find(letter(code), "%a") then
		return { kind = "set", set = withoutCase(setOf(code, code)) }
	end
	return { kind = "char", code = code }
end

local function reference(state, target: number | string)
	local node = { kind = "reference", target = target, i = state.flags.i }
	table.insert(state.references, { node = node, at = state.at })
	return node
end

-- After the "\g" of a reference by number or name.
local function parseReference(state)
	local braced = accept(state, "{")
	if braced and string.find(peek(state), "[%a_]") then
		return reference(state, readName(state, "}"))
	end
	local sign = take(state, "[+-]", 1)
	local number = tonumber(take(state, "%d")) or 0
	if number == 0 or (braced and not accept(state, "}")) then
		complain(state, "a numbered reference must not be zero")
	end
	if sign == "-" then
		number = state.groups + 1 - number
	elseif sign == "+" then
		number = state.groups + number
	end
	return reference(state, number)
end

-- What closes the name after \k.
local NAME_ENDS = { ["<"] = ">", ["'"] = "'", ["{"] = "}" }

-- After the backslash of an escape outside a class.
local function parseEscape(state)
	local c = peek(state)
	if ESCAPED_SETS[c] then
		state.at += 1
		return { kind = "set", set = ESCAPED_SETS[c] }
	elseif accept(state, "N") then
		return { kind = "set", set = NOT_LINE_END }
	elseif accept(state, "R") then
		-- \r\n as a whole, or one line end
		local pair = { kind = "sequence", { kind = "char", code = RETURN }, { kind = "char", code = NEWLINE } }
		return { kind = "atomic", { kind = "alternatives", pair, { kind = "set", set = DOWN } } }
	elseif c == "b" or c == "B" then
		state.at += 1
		return { kind = "boundary", wanted = c == "b" }
	elseif c == "K" and state.looks > 0 then
		complain(state, "\\K is not allowed in lookarounds")
	elseif c == "A" or c == "z" or c == "Z" or c == "G" or c == "K" then
		state.at += 1
		return { kind = c }
	elseif string.find(c, "[1-9]") then
		-- a group's number, unless it is a long one that no group has: then a character in octal
		local start = state.at
		local number = tonumber(take(state, "%d")) :: number
		if number < 10 or number <= state.total then
			return reference(state, number)
		end
		state.at = start
		local octal = tonumber(take(state, "[0-7]", 3), 8)
		if octal == nil then
			complain(state, "reference to non-existent subpattern")
		end
		return literal(state, octal :: number)
	elseif c == "g" and string.find(peek(state, 1), "[{%d%-+]") then
		state.at += 1
		return parseReference(state)
	elseif c == "k" then
		local closing = NAME_ENDS[peek(state, 1)]
		if closing == nil then
			complain(state, "\\k is not followed by a braced, angle-bracketed, or quoted name")
		end
		state.at += 2
		return reference(state, readName(state, closing))
	end
	local code = escapedCode(state)
	if code == nil then
		complain(state, "unrecognized character follows \\")
	end
	return literal(state, code :: number)
end

-- The options at `state.at`, in a copy of the flags: "i-s" turns i on and s off.
local function readFlags(state)
	local flags = if accept(state, "^") then {} else table.clone(state.flags)
	local on = true
	while true do
		local c = peek(state)
		if c == "-" then
			on = false
		elseif string.find(c, "[imsxUnJ]") then
			flags[c] = on
		else
			return flags
		end
		state.at += 1
	end
end

-- The groups that begin with "(?" and more, and their nodes.
local PLAIN_GROUPS = {
	{ ":", { kind = "group" } },
	{ ">", { kind = "atomic" } },
	{ "=", { kind = "look", ahead = true, wanted = true } },
	{ "!", { kind = "look", ahead = true, wanted = false } },
	{ "<=", { kind = "look", ahead = false, wanted = true } },
	{ "<!", { kind = "look", ahead = false, wanted = false } },
}

-- After the "(" of a group; nil for one that matches nothing by itself.
local function parseGroup(state)
	local outer = state.flags
	-- The node with what is in the group, whose options end with it.
	local function holding(node)
		local depth = if node.kind == "look" then 1 else 0
		state.looks += depth
		node[1] = parseAlternatives(state)
		state.looks -= depth
		if not accept(state, ")") then
			complain(state, "missing closing parenthesis")
		end
		state.flags = outer
		return node
	end
	local function capture(name: string?)
		state.groups += 1
		if name then
			table.insert(state.names, { name = name, index = state.groups })
		end
		return holding({ kind = "capture", index = state.groups })
	end
	if sees(state, "*") then
		complain(state, "(*VERB) not recognized or malformed")
	elseif not accept(state, "?") then
		return if state.flags.n then holding({ kind = "group" }) else capture()
	elseif accept(state, "#") then
		while peek(state) ~= ")" do
			if peek(state) == "" then
				complain(state, "missing ) after (?# comment")
			end
			state.at += 1
		end
		state.at += 1
		return nil
	end
	for _, group in PLAIN_GROUPS do
		if accept(state, group[1]) then
			return holding(table.clone(group[2]))
		end
	end
	if accept(state, "P=") then
		return reference(state, readName(state, ")"))
	elseif accept(state, "P<") or accept(state, "<") then
		return capture(readName(state, ">"))
	elseif accept(state, "'") then
		return capture(readName(state, "'"))
	end
	local flags = readFlags(state)
	if accept(state, ":") then
		state.flags = flags
		return holding({ kind = "group" })
	elseif accept(state, ")") then
		state.flags = flags -- (until the end of the group that it is in)
		return nil
	end
	complain(state, "unrecognized character after (? or (?-")
	return nil
end

-- A {n}, {n,}, {,m} or {n,m} at `state.at`, or nil (then the brace is a plain character).
local function readBraces(state): (number?, number?)
	local start = state.at
	state.at += 1
	take(state, " ")
	local low = take(state, "%d")
	take(state, " ")
	local high = low
	if accept(state, ",") then
		take(state, " ")
		high = take(state, "%d")
		take(state, " ")
	end
	if not accept(state, "}") or (low == "" and high == "") then
		state.at = start
		return nil, nil
	end
	local least, most = tonumber(low) or 0, tonumber(high) or INF
	if least > MAX_REPEAT or (most ~= INF and most > MAX_REPEAT) then
		complain(state, "number too big in {} quantifier")
	elseif most < least then
		complain(state, "numbers out of order in {} quantifier")
	end
	return least, most
end

-- Passes over what the x flag ignores.
local function skipIgnored(state)
	while state.flags.x do
		local c = peek(state)
		if string.find(c, "%s") then
			state.at += 1
		elseif c == "#" then
			while peek(state) ~= "" and peek(state) ~= "\n" do
				state.at += 1
			end
		else
			return
		end
	end
end

local QUANTIFIABLE = { set = true, char = true, reference = true, capture = true, group = true, atomic = true, look = true }

-- How often the quantifier at `state.at` repeats what is before it, or nil without one.
local function readQuantifier(state): (number?, number?)
	if accept(state, "*") then
		return 0, INF
	elseif accept(state, "+") then
		return 1, INF
	elseif accept(state, "?") then
		return 0, 1
	elseif sees(state, "{") then
		return readBraces(state)
	end
	return nil, nil
end

-- The node with the quantifier that follows it, if any.
local function quantified(state, node)
	skipIgnored(state)
	local least, most = readQuantifier(state)
	if least == nil then
		return node
	elseif not QUANTIFIABLE[node.kind] then
		complain(state, "quantifier does not follow a repeatable item")
	end
	skipIgnored(state)
	local repeated = { kind = "repeat", least = least, most = most, lazy = state.flags.U == true, node }
	if accept(state, "+") then
		repeated.lazy = false
		return { kind = "atomic", repeated }
	elseif accept(state, "?") then
		repeated.lazy = not repeated.lazy
	end
	return repeated
end

-- The next character, class, group or escape; nil for what matches nothing by itself.
local function parseItem(state)
	local code = state.codes[state.at]
	local c = letter(code)
	if readQuantifier(state) ~= nil then
		complain(state, "quantifier does not follow a repeatable item")
	end
	state.at += 1
	if c == "\\" then
		return parseEscape(state)
	elseif c == "[" then
		return parseClass(state)
	elseif c == "(" then
		return parseGroup(state)
	elseif c == "." then
		return { kind = "set", set = if state.flags.s then ANYTHING else NOT_LINE_END }
	elseif c == "^" then
		return { kind = if state.flags.m then "lineStart" else "A" }
	elseif c == "$" then
		return { kind = if state.flags.m then "lineEnd" else "Z" }
	end
	return literal(state, code)
end

local function parseSequence(state)
	local sequence = { kind = "sequence" }
	while true do
		skipIgnored(state)
		local c = peek(state)
		if c == "" or c == "|" or c == ")" then
			return sequence
		elseif accept(state, "\\E") then
			continue
		elseif accept(state, "\\Q") then
			-- text as it is, up to \E; a quantifier after that is for its last character
			while peek(state) ~= "" and not sees(state, "\\E") do
				table.insert(sequence, literal(state, state.codes[state.at]))
				state.at += 1
			end
			if accept(state, "\\E") and #sequence > 0 then
				table.insert(sequence, quantified(state, table.remove(sequence)))
			end
			continue
		end
		local item = parseItem(state)
		if item then
			table.insert(sequence, quantified(state, item))
		end
	end
end

function parseAlternatives(state)
	local node = { kind = "alternatives", parseSequence(state) }
	while accept(state, "|") do
		table.insert(node, parseSequence(state))
	end
	return if #node == 1 then node[1] else node
end

-- How many groups of a pattern capture, which decides what \10 and up are.
local function countGroups(codes: { number }): number
	local count, i = 0, 1
	local inClass = false
	while i <= #codes do
		local c = letter(codes[i])
		if c == "\\" then
			i += 1
		elseif inClass then
			inClass = c ~= "]"
		elseif c == "[" then
			inClass = true
		elseif c == "(" then
			local start = letter(codes[i + 1]) .. letter(codes[i + 2]) .. letter(codes[i + 3])
			local named = string.find(start, "^%?'") or string.find(start, "^%?P<") or string.find(start, "^%?<[^=!]")
			if named or not string.find(start, "^[?*]") then
				count += 1
			end
		end
		i += 1
	end
	return count
end

---------------------------------------------------------------------------------------------
-- The compiler: a tree into functions
---------------------------------------------------------------------------------------------
-- What the functions of a pattern work on is their `run`: codes (a list, 1-based), stop (how
-- many of them count), from (where the search began), first (where the match starts, which \K
-- moves), starts and ends (what the groups matched, by number; -1 for nothing), and opens
-- (where the groups under way began).

-- The shortest and the longest that a node can match.
local function lengths(node): (number, number)
	local kind = node.kind
	if kind == "char" or kind == "set" then
		return 1, 1
	elseif kind == "sequence" then
		local least, most = 0, 0
		for _, part in ipairs(node) do
			local a, b = lengths(part)
			least += a
			most += b
		end
		return least, most
	elseif kind == "alternatives" then
		local least, most = INF, 0
		for _, part in ipairs(node) do
			local a, b = lengths(part)
			least, most = math.min(least, a), math.max(most, b)
		end
		return least, most
	elseif kind == "repeat" then
		local a, b = lengths(node[1])
		return a * node.least, if b == 0 or node.most == 0 then 0 else b * node.most
	elseif kind == "capture" or kind == "group" or kind == "atomic" then
		return lengths(node[1])
	elseif kind == "reference" then
		return 0, INF
	end
	return 0, 0
end

-- A test of one code point, for the nodes that match exactly one; nil for the others.
local function tester(node)
	if node.kind == "char" then
		local code = node.code
		return function(c: number): boolean
			return c == code
		end
	elseif node.kind ~= "set" then
		return nil
	end
	local low, high = node.set.low, node.set.high
	return function(c: number): boolean
		if c < LOW then
			return low[c] == true
		end
		for i = 1, #high, 2 do
			if c >= high[i] and c <= high[i + 1] then
				return true
			end
		end
		return false
	end
end

local function isSameWithoutCase(a: number, b: number): boolean
	return a == b or (a <= LAST_ASCII and b <= LAST_ASCII and string.lower(char(a)) == string.lower(char(b)))
end

local function finish(at: number): number?
	return at
end

-- function(node, after, run) -> the node's function(at), by kind; `after` is what follows.
local BUILDERS = {}

local function build(node, after, run)
	return BUILDERS[node.kind](node, after, run)
end

local function buildOne(node, after, run)
	local fits = tester(node)
	return function(at: number): number?
		if at < run.stop and fits(run.codes[at + 1]) then
			return after(at + 1)
		end
		return nil
	end
end
BUILDERS.char, BUILDERS.set = buildOne, buildOne

function BUILDERS.sequence(node, after, run)
	for i = #node, 1, -1 do
		after = build(node[i], after, run)
	end
	return after
end

function BUILDERS.alternatives(node, after, run)
	local ways = {}
	for i, way in ipairs(node) do
		ways[i] = build(way, after, run)
	end
	return function(at: number): number?
		for _, way in ways do
			local stop = way(at)
			if stop then
				return stop
			end
		end
		return nil
	end
end

function BUILDERS.group(node, after, run)
	return build(node[1], after, run)
end

function BUILDERS.capture(node, after, run)
	local index = node.index
	local inside = build(node[1], function(at: number): number?
		local from, to = run.starts[index], run.ends[index]
		run.starts[index], run.ends[index] = run.opens[index], at
		local stop = after(at)
		if stop == nil then
			run.starts[index], run.ends[index] = from, to
		end
		return stop
	end, run)
	return function(at: number): number?
		local open = run.opens[index]
		run.opens[index] = at
		local stop = inside(at)
		if stop == nil then
			run.opens[index] = open
		end
		return stop
	end
end

-- What matches in one way only, whatever follows: function(at, found) with what follows, which
-- gets the groups put back when that cannot match.
local function buildAlone(inside, after, run)
	return function(at: number): number?
		local starts, ends = table.clone(run.starts), table.clone(run.ends)
		local stop = inside(at)
		stop = stop and after(stop)
		if stop == nil then
			run.starts, run.ends = starts, ends
		end
		return stop
	end
end

function BUILDERS.atomic(node, after, run)
	return buildAlone(build(node[1], finish, run), after, run)
end

-- What matches before a place: function(at) -> at, or nil.
local function buildBehind(node, run)
	local least, most = lengths(node)
	if most > MAX_LOOKBEHIND then
		error({ message = "length of lookbehind assertion is not limited", at = 0 }, 0)
	end
	local target = 0
	local inside = build(node, function(at: number): number?
		return if at == target then at else nil
	end, run)
	return function(at: number): number?
		local found = nil
		target = at
		for back = least, math.min(most, at) do
			found = inside(at - back)
			if found then
				break
			end
		end
		return found
	end
end

function BUILDERS.look(node, after, run)
	local inside = if node.ahead then build(node[1], finish, run) else buildBehind(node[1], run)
	if node.wanted then
		return buildAlone(function(at: number): number?
			return if inside(at) then at else nil
		end, after, run)
	end
	return function(at: number): number?
		local starts, ends = table.clone(run.starts), table.clone(run.ends)
		if inside(at) then
			run.starts, run.ends = starts, ends
			return nil
		end
		return after(at)
	end
end

function BUILDERS.reference(node, after, run)
	local fold = node.i
	return function(at: number): number?
		local from, to = -1, -1
		for _, index in node.indices do
			from, to = run.starts[index], run.ends[index]
			if from >= 0 then
				break
			end
		end
		if from < 0 or at + to - from > run.stop then
			return nil
		end
		local codes = run.codes
		for i = 1, to - from do
			local a, b = codes[from + i], codes[at + i]
			if a ~= b and not (fold and isSameWithoutCase(a, b)) then
				return nil
			end
		end
		return after(at + to - from)
	end
end

-- One character over and over: as few as will do, or as many.
local function buildFew(fits, least: number, most: number, after, run)
	return function(at: number): number?
		local codes, limit, count = run.codes, math.min(most, run.stop - at), 0
		while true do
			if count >= least then
				local stop = after(at + count)
				if stop then
					return stop
				end
			end
			if count >= limit or not fits(codes[at + count + 1]) then
				return nil
			end
			count += 1
		end
	end
end

local function buildMany(fits, least: number, most: number, after, run)
	return function(at: number): number?
		local codes, limit, count = run.codes, math.min(most, run.stop - at), 0
		while count < limit and fits(codes[at + count + 1]) do
			count += 1
		end
		for taken = count, least, -1 do
			local stop = after(at + taken)
			if stop then
				return stop
			end
		end
		return nil
	end
end

BUILDERS["repeat"] = function(node, after, run)
	local least, most, lazy = node.least, node.most, node.lazy
	local fits = tester(node[1])
	if fits then
		return (if lazy then buildFew else buildMany)(fits, least, most, after, run)
	end
	-- How often the group has matched, and where the time under way began. Whoever calls what
	-- follows or what is inside puts them back afterwards: both may come through here again.
	local count, began = 0, -1
	local inside
	local function again(at: number): number?
		local times, from = count, began
		-- (a time that matched nothing is the last)
		local more = times < most and not (times >= least and at == from)
		for try = 1, 2 do
			local stop = nil
			if (try == 1) ~= lazy then
				if more then
					count, began = times + 1, at
					stop = inside(at)
				end
			elseif times >= least then
				stop = after(at)
			end
			if stop then
				return stop
			end
			count, began = times, from
		end
		return nil
	end
	inside = build(node[1], again, run)
	return function(at: number): number?
		count, began = 0, -1
		return again(at)
	end
end

-- The places: function(at, codes, run) -> whether it is one.
local PLACES = {
	A = function(at)
		return at == 0
	end,
	G = function(at, _codes, run)
		return at == run.from
	end,
	z = function(at, _codes, run)
		return at == run.stop
	end,
	Z = function(at, codes, run)
		return at == run.stop or (at == run.stop - 1 and codes[at + 1] == NEWLINE)
	end,
	lineStart = function(at, codes, run)
		return at == 0 or (codes[at] == NEWLINE and at < run.stop)
	end,
	lineEnd = function(at, codes, run)
		return at == run.stop or codes[at + 1] == NEWLINE
	end,
}
for kind, isThere in PLACES do
	BUILDERS[kind] = function(_node, after, run)
		return function(at: number): number?
			if isThere(at, run.codes, run) then
				return after(at)
			end
			return nil
		end
	end
end

function BUILDERS.boundary(node, after, run)
	local wanted = node.wanted
	return function(at: number): number?
		local before = isWord(run.codes[at])
		local behind = at < run.stop and isWord(run.codes[at + 1])
		if (before ~= behind) == wanted then
			return after(at)
		end
		return nil
	end
end

-- \K: the match starts here.
function BUILDERS.K(_node, after, run)
	return function(at: number): number?
		local first = run.first
		run.first = at
		local stop = after(at)
		if stop == nil then
			run.first = first
		end
		return stop
	end
end

-- Gives each reference the numbers of the groups that it can mean.
local function resolve(state)
	for _, use in state.references do
		local target, indices = use.node.target, {}
		if type(target) == "number" then
			if target >= 1 and target <= state.groups then
				indices[1] = target
			end
		else
			for _, entry in state.names do
				if entry.name == target then
					table.insert(indices, entry.index)
				end
			end
		end
		if #indices == 0 then
			state.at = use.at
			complain(state, "reference to non-existent subpattern")
		end
		use.node.indices = indices
	end
end

---------------------------------------------------------------------------------------------
-- The interface
---------------------------------------------------------------------------------------------
-- A string's code points; its bytes when it is not UTF-8.
function Regex.codes(text: string): { number }
	local codes = table.create(#text)
	if utf8.len(text) == nil then
		for i = 1, #text do
			codes[i] = byte(text, i)
		end
		return codes
	end
	for _, code in utf8.codes(text) do
		table.insert(codes, code)
	end
	return codes
end

-- compile(pattern) -> the compiled pattern, or nil, what is wrong and after how many characters.
-- Its `groups` is how many of its groups capture, its `names` are { name =, index = } by name.
function Regex.compile(pattern: string)
	local codes = Regex.codes(pattern)
	local state = { codes = codes, at = 1, flags = {}, groups = 0, looks = 0, names = {}, references = {}, total = countGroups(codes) }
	local run = { codes = {}, stop = 0, from = 0, first = 0, starts = {}, ends = {}, opens = {}, refused = -1 }
	local ok, match = pcall(function()
		local tree = parseAlternatives(state)
		if state.at <= #codes then
			complain(state, "unmatched closing parenthesis")
		end
		resolve(state)
		return build(tree, function(at: number): number?
			return if at == run.refused then nil else at
		end, run)
	end)
	if not ok then
		if type(match) ~= "table" then
			error(match, 0)
		end
		return nil, match.message, match.at
	end
	table.sort(state.names, function(a, b)
		return if a.name == b.name then a.index < b.index else a.name < b.name
	end)
	return { match = match, run = run, groups = state.groups, names = state.names }
end

-- The first match in the first `stop` of the code points that starts at `from` or later: where
-- each group starts and where it ends, as two lists by group number (0 is the whole match, -1
-- the place of a group that matched nothing); nil without a match. With `more`, only a match
-- at `from` counts, and only one that is not empty.
function Regex.find(compiled, codes: { number }, stop: number, from: number, more: boolean?)
	local run, match, groups = compiled.run, compiled.match, compiled.groups
	run.codes, run.stop, run.from = codes, stop, from
	run.refused = if more then from else -1
	for at = from, if more then from else stop do
		run.starts, run.ends, run.first = table.create(groups, -1), table.create(groups, -1), at
		local after = match(at)
		if after then
			run.starts[0], run.ends[0] = run.first, after
			return run.starts, run.ends
		end
	end
	return nil, nil
end

return Regex
