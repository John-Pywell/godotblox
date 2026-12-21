--!nonstrict
-- JSON text <-> engine values, ported from core/io/json.cpp (Godot 4.5):
--   * stringify: Godot's number formatting (ints as integers, floats through String::num with
--     14 / 17 significant digits), `sort_keys` with StringLikeVariantOrder, indentation,
--     String::json_escape, non-JSON values written as their quoted `str()`.
--   * parse: Godot's tokenizer (built_in_strtod for numbers, so every number is a float and
--     values match Godot bit for bit), error messages and 0-based error lines.
-- The runtime cannot tell int from float: an integral number is written as an int.
-- Checked against real Godot output by tests/files/json_test.luau (ref/json_ref.json).

local Array = require("./Array")
local ByteArray = require("./ByteArray")
local Dictionary = require("./Dictionary")
local Variant = require("./Variant")
local Types = require("./Types")

local Json = {}

local sbyte, ssub, sfind, sformat, schar = string.byte, string.sub, string.find, string.format, string.char
local floor, abs, log10, huge = math.floor, math.abs, math.log10, math.huge
local concat = table.concat
local rawkeys, dget = Dictionary.rawkeys, Dictionary.rawget

Json.OK = 0
Json.ERR_PARSE_ERROR = 43
Json.ERR_OUT_OF_MEMORY = 6
local MAX_RECURSION_DEPTH = 1024

---------------------------------------------------------------------------------------------
-- number formatting (core/string/ustring.cpp String::num)
---------------------------------------------------------------------------------------------
-- `printf("%.<decimals>f", x)` as Godot's Windows build prints it: at most 17 significant
-- digits are produced, the rest are zeros (the Microsoft CRT behaviour).
local function fixed(x: number, decimals: number): string
	local ax = abs(x)
	local intDigits = ax >= 1 and floor(log10(ax)) + 1 or 0
	local leadZeros = 0
	if ax < 1 and ax > 0 then
		leadZeros = -floor(log10(ax)) - 1
	end
	if intDigits + decimals - leadZeros <= 17 then
		return sformat("%." .. decimals .. "f", x)
	end
	-- 17 significant digits, correctly rounded, then laid out as a fixed-point number
	local e = sformat("%.16e", ax)
	local m1, m2, ex = string.match(e, "^(%d)%.(%d+)e([-+]%d+)$")
	local digits = m1 .. m2
	local exp10 = tonumber(ex) -- value = 0.d1d2... * 10^(exp10 + 1)
	local point = exp10 + 1 -- digits before the decimal point
	local intPart, fracPart
	if point <= 0 then
		intPart = "0"
		fracPart = string.rep("0", -point) .. digits
	elseif point >= #digits then
		intPart = digits .. string.rep("0", point - #digits)
		fracPart = ""
	else
		intPart = ssub(digits, 1, point)
		fracPart = ssub(digits, point + 1)
	end
	if #fracPart > decimals then
		-- the 17-digit cut already rounded; any further digits would be beyond the requested
		-- precision only when the number is tiny, where the correctly rounded path is used
		fracPart = ssub(fracPart, 1, decimals)
	else
		fracPart ..= string.rep("0", decimals - #fracPart)
	end
	local s = decimals > 0 and (intPart .. "." .. fracPart) or intPart
	if x < 0 then
		s = "-" .. s
	end
	return s
end

-- String::num(p_num, p_decimals)
local function num(x: number, decimals: number): string
	if x ~= x then
		return "nan"
	end
	if x == huge then
		return "inf"
	end
	if x == -huge then
		return "-inf"
	end
	if decimals > 32 then
		decimals = 32
	end
	local s = fixed(x, decimals)
	-- destroy trailing zeroes, except one after the period
	if sfind(s, ".", 1, true) then
		local stripped = string.gsub(s, "0+$", "")
		if ssub(stripped, -1) == "." then
			stripped ..= "0"
		end
		s = stripped
	end
	return s
end
Json.num = num

local TWO63 = 9223372036854775808

-- the runtime's int/float distinction: integral finite values (not -0) are ints
local function isInt(x: number): boolean
	return x == floor(x) and x >= -TWO63 and x < TWO63 and (x ~= 0 or 1 / x > 0)
end
Json.isInt = isInt

local function numberToJson(x: number, fullPrecision: boolean?): string
	if isInt(x) then
		return sformat("%d", x)
	end
	if x == 0 then
		return "0.0"
	end
	local magnitude = log10(abs(x))
	local total = fullPrecision and 17 or 14
	local precision = total - floor(magnitude)
	if precision < 1 then
		precision = 1
	end
	return num(x, precision)
end
Json.numberToJson = numberToJson

---------------------------------------------------------------------------------------------
-- stringify
---------------------------------------------------------------------------------------------
local ESC = {
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
	["\v"] = "\\v",
	['"'] = '\\"',
}

-- String::json_escape
local function jsonEscape(s: string): string
	if sfind(s, '[\\\b\f\n\r\t\v"]') then
		return (string.gsub(s, '[\\\b\f\n\r\t\v"]', ESC))
	end
	return s
end
Json.escape = jsonEscape

-- String(value) for values JSON has no syntax for
local function varStr(v): string
	if type(v) == "vector" and v.z ~= 0 then
		-- a vector with a z component is a Vector3
		return "(" .. Types.numstr(v.x, true, true) .. ", " .. Types.numstr(v.y, true, true) .. ", " .. Types.numstr(v.z, true, true) .. ")"
	end
	return Variant.str(v)
end

-- Variant type order used when keys of different types are compared
local function keyLess(a, b): boolean
	local ta, tb = type(a), type(b)
	if ta == "string" and tb == "string" then
		return a < b
	end
	local ia, ib = Variant.typeof(a), Variant.typeof(b)
	if ia ~= ib then
		if (ia == 2 or ia == 3) and (ib == 2 or ib == 3) then
			-- int vs float are different Variant types: int sorts first
			return ia < ib
		end
		return ia < ib
	end
	if ta == "number" then
		return a < b
	elseif ta == "boolean" then
		return (not a) and b
	end
	return Variant.str(a) < Variant.str(b)
end

local function addIndent(out, n: number, indent: string, cur: number)
	for _ = 1, cur do
		n += 1
		out[n] = indent
	end
	return n
end

local stringifyValue

function stringifyValue(out, n: number, v, indent: string, cur: number, sortKeys: boolean, markers, full: boolean?): number
	local t = type(v)
	if t == "nil" then
		n += 1
		out[n] = "null"
		return n
	elseif t == "boolean" then
		n += 1
		out[n] = v and "true" or "false"
		return n
	elseif t == "number" then
		n += 1
		out[n] = numberToJson(v, full)
		return n
	elseif t == "string" then
		n += 1
		out[n] = '"' .. jsonEscape(v) .. '"'
		return n
	end
	if cur > MAX_RECURSION_DEPTH then
		n += 1
		out[n] = "..."
		return n
	end
	local nl = indent == "" and "" or "\n"
	local mt = t == "table" and getmetatable(v) or nil
	if mt == ByteArray then
		return stringifyValue(out, n, ByteArray.plain(v), indent, cur, sortKeys, markers, full)
	elseif mt == Array then
		if markers[v] then
			n += 1
			out[n] = '"[...]"'
			return n
		end
		local count = v.n
		if count == 0 then
			n += 1
			out[n] = "[]"
			return n
		end
		markers[v] = true
		n += 1
		out[n] = "[" .. nl
		for i = 0, count - 1 do
			if i > 0 then
				n += 1
				out[n] = "," .. nl
			end
			n = addIndent(out, n, indent, cur + 1)
			n = stringifyValue(out, n, rawget(v, i), indent, cur + 1, sortKeys, markers, full)
		end
		n += 1
		out[n] = nl
		n = addIndent(out, n, indent, cur)
		n += 1
		out[n] = "]"
		markers[v] = nil
		return n
	elseif mt == Dictionary then
		if markers[v] then
			n += 1
			out[n] = '"{...}"'
			return n
		end
		markers[v] = true
		n += 1
		out[n] = "{" .. nl
		local keys = rawkeys(v)
		if sortKeys then
			keys = table.clone(keys)
			table.sort(keys, keyLess)
		end
		local colon = indent == "" and ":" or ": "
		for i, k in keys do
			if i > 1 then
				n += 1
				out[n] = "," .. nl
			end
			n = addIndent(out, n, indent, cur + 1)
			local ks = type(k) == "string" and k or varStr(k)
			n += 1
			out[n] = '"' .. jsonEscape(ks) .. '"' .. colon
			n = stringifyValue(out, n, dget(v, k), indent, cur + 1, sortKeys, markers, full)
		end
		n += 1
		out[n] = nl
		n = addIndent(out, n, indent, cur)
		n += 1
		out[n] = "}"
		markers[v] = nil
		return n
	end
	n += 1
	out[n] = '"' .. jsonEscape(varStr(v)) .. '"'
	return n
end

-- JSON.stringify(data, indent = "", sort_keys = true, full_precision = false)
function Json.stringify(v, indent: string?, sortKeys: boolean?, fullPrecision: boolean?): string
	local out = {}
	local n = stringifyValue(out, 0, v, indent or "", 0, sortKeys ~= false, {}, fullPrecision == true)
	return concat(out, "", 1, n)
end

---------------------------------------------------------------------------------------------
-- parse
---------------------------------------------------------------------------------------------
local TK_CURLY_OPEN, TK_CURLY_CLOSE, TK_BRACKET_OPEN, TK_BRACKET_CLOSE = 0, 1, 2, 3
local TK_IDENTIFIER, TK_STRING, TK_NUMBER, TK_COLON, TK_COMMA, TK_EOF = 4, 5, 6, 7, 8, 9
local TK_NAME = { [0] = "'{'", "'}'", "'['", "']'", "identifier", "string", "number", "':'", "','", "EOF" }

local POW10 = { 10., 100., 1.0e4, 1.0e8, 1.0e16, 1.0e32, 1.0e64, 1.0e128, 1.0e256 }

-- built_in_strtod (core/string/ustring.cpp) over the bytes of `s` starting at `i`.
-- Returns value, index after the number (== i when nothing was consumed).
local function strtod(s: string, i: number): (number, number)
	local p = i
	local c = sbyte(s, p)
	while c == 32 or c == 9 or c == 10 do
		p += 1
		c = sbyte(s, p)
	end
	local sign = false
	if c == 45 then
		sign = true
		p += 1
	elseif c == 43 then
		p += 1
	end
	local start = p
	local decPt = -1
	local mantSize = 0
	while true do
		c = sbyte(s, p)
		if not (c and c >= 48 and c <= 57) then
			if c ~= 46 or decPt >= 0 then
				break
			end
			decPt = mantSize
		end
		p += 1
		mantSize += 1
	end
	local pExp = p
	p = start
	if decPt < 0 then
		decPt = mantSize
	else
		mantSize -= 1
	end
	local fracExp
	if mantSize > 18 then
		fracExp = decPt - 18
		mantSize = 18
	else
		fracExp = decPt - mantSize
	end
	if mantSize == 0 then
		return sign and -0.0 or 0.0, i
	end
	local frac1, frac2 = 0, 0
	while mantSize > 9 do
		c = sbyte(s, p)
		p += 1
		if c == 46 then
			c = sbyte(s, p)
			p += 1
		end
		frac1 = 10 * frac1 + (c - 48)
		mantSize -= 1
	end
	while mantSize > 0 do
		c = sbyte(s, p)
		p += 1
		if c == 46 then
			c = sbyte(s, p)
			p += 1
		end
		frac2 = 10 * frac2 + (c - 48)
		mantSize -= 1
	end
	local fraction = 1.0e9 * frac1 + frac2
	p = pExp
	local exp = 0
	c = sbyte(s, p)
	local expSign = false
	if c == 69 or c == 101 then
		local q = p + 1
		c = sbyte(s, q)
		if c == 45 then
			expSign = true
			q += 1
		elseif c == 43 then
			q += 1
		end
		c = sbyte(s, q)
		if not (c and c >= 48 and c <= 57) then
			-- "1e" / "1e+": the exponent is not part of the number
			if sign then
				return -fraction * 1, pExp
			end
			return fraction, pExp
		end
		while c and c >= 48 and c <= 57 do
			exp = exp * 10 + (c - 48)
			q += 1
			c = sbyte(s, q)
		end
		p = q
	end
	if expSign then
		exp = fracExp - exp
	else
		exp = fracExp + exp
	end
	if exp < 0 then
		expSign = true
		exp = -exp
	else
		expSign = false
	end
	if exp > 511 then
		exp = 511
	end
	local dblExp = 1.0
	local d = 1
	while exp ~= 0 do
		if exp % 2 == 1 then
			dblExp *= POW10[d]
		end
		exp = exp // 2
		d += 1
	end
	if expSign then
		fraction /= dblExp
	else
		fraction *= dblExp
	end
	if sign then
		return -fraction, p
	end
	return fraction, p
end
Json.strtod = strtod

local function isHex(c): boolean
	return c ~= nil and ((c >= 48 and c <= 57) or (c >= 97 and c <= 102) or (c >= 65 and c <= 70))
end

local function hexVal(c: number): number
	if c <= 57 then
		return c - 48
	elseif c >= 97 then
		return c - 87
	end
	return c - 55
end

-- parser state (module-level: parsing is not re-entrant)
local S: string = ""
local LEN = 0
local idx = 1 -- 1-based byte index
local line = 0
local errStr = ""
local tokType = 0
local tokValue = nil

local function read4hex(at: number): number?
	local v = 0
	for j = 0, 3 do
		local c = sbyte(S, at + j)
		if c == nil or c == 0 then
			errStr = "Unterminated string"
			return nil
		end
		if not isHex(c) then
			errStr = "Malformed hex constant in string"
			return nil
		end
		v = v * 16 + hexVal(c)
	end
	return v
end

local function readString(): boolean
	-- idx is just after the opening quote
	local parts = {}
	local np = 0
	local i = idx
	while true do
		local j = sfind(S, '[\\"\n%z]', i)
		if j == nil then
			errStr = "Unterminated string"
			return false
		end
		if j > i then
			np += 1
			parts[np] = ssub(S, i, j - 1)
		end
		local c = sbyte(S, j)
		if c == 34 then
			idx = j + 1
			break
		elseif c == 10 then
			line += 1
			np += 1
			parts[np] = "\n"
			i = j + 1
		elseif c == 0 then
			errStr = "Unterminated string"
			return false
		else
			-- escape
			local nx = sbyte(S, j + 1)
			if nx == nil or nx == 0 then
				errStr = "Unterminated string"
				return false
			end
			local res
			i = j + 2
			if nx == 98 then
				res = "\b"
			elseif nx == 116 then
				res = "\t"
			elseif nx == 110 then
				res = "\n"
			elseif nx == 102 then
				res = "\f"
			elseif nx == 114 then
				res = "\r"
			elseif nx == 34 or nx == 92 or nx == 47 then
				res = schar(nx)
			elseif nx == 117 then
				local v = read4hex(j + 2)
				if v == nil then
					return false
				end
				i = j + 6
				if v >= 0xD800 and v <= 0xDBFF then
					if sbyte(S, i) ~= 92 or sbyte(S, i + 1) ~= 117 then
						errStr = "Invalid UTF-16 sequence in string, unpaired lead surrogate"
						return false
					end
					local trail = read4hex(i + 2)
					if trail == nil then
						return false
					end
					if trail >= 0xDC00 and trail <= 0xDFFF then
						v = (v - 0xD800) * 0x400 + (trail - 0xDC00) + 0x10000
						i += 6
					else
						errStr = "Invalid UTF-16 sequence in string, unpaired lead surrogate"
						return false
					end
				elseif v >= 0xDC00 and v <= 0xDFFF then
					errStr = "Invalid UTF-16 sequence in string, unpaired trail surrogate"
					return false
				end
				res = utf8.char(v)
			else
				errStr = "Invalid escape sequence"
				return false
			end
			np += 1
			parts[np] = res
		end
	end
	tokType = TK_STRING
	tokValue = np == 1 and parts[1] or concat(parts, "", 1, np)
	return true
end

-- JSON::_get_token
local function getToken(): boolean
	while LEN > 0 do
		local c = sbyte(S, idx)
		if c == nil or c == 0 then
			tokType = TK_EOF
			return true
		elseif c == 10 then
			line += 1
			idx += 1
		elseif c == 123 then
			tokType = TK_CURLY_OPEN
			idx += 1
			return true
		elseif c == 125 then
			tokType = TK_CURLY_CLOSE
			idx += 1
			return true
		elseif c == 91 then
			tokType = TK_BRACKET_OPEN
			idx += 1
			return true
		elseif c == 93 then
			tokType = TK_BRACKET_CLOSE
			idx += 1
			return true
		elseif c == 58 then
			tokType = TK_COLON
			idx += 1
			return true
		elseif c == 44 then
			tokType = TK_COMMA
			idx += 1
			return true
		elseif c == 34 then
			idx += 1
			return readString()
		elseif c <= 32 then
			idx += 1
		elseif c == 45 or (c >= 48 and c <= 57) then
			local v, nxt = strtod(S, idx)
			idx = nxt
			tokType = TK_NUMBER
			tokValue = v
			return true
		elseif (c >= 65 and c <= 90) or (c >= 97 and c <= 122) then
			local _, e = sfind(S, "^%a+", idx)
			tokType = TK_IDENTIFIER
			tokValue = ssub(S, idx, e)
			idx = e + 1
			return true
		else
			errStr = "Unexpected character"
			return false
		end
	end
	errStr = "Unknown error getting token"
	return false
end

local parseValue

local function parseArray(depth: number)
	local arr = { n = 0 }
	local count = 0
	local needComma = false
	while idx <= LEN do
		if not getToken() then
			return nil, false
		end
		if tokType == TK_BRACKET_CLOSE then
			arr.n = count
			return setmetatable(arr, Array), true
		end
		if needComma then
			if tokType ~= TK_COMMA then
				errStr = "Expected ','"
				return nil, false
			end
			needComma = false
		else
			local v, ok = parseValue(depth)
			if not ok then
				return nil, false
			end
			arr[count] = v
			count += 1
			needComma = true
		end
	end
	errStr = "Expected ']'"
	return nil, false
end

local function parseObject(depth: number)
	local flat = {}
	local count = 0
	local needComma = false
	while idx <= LEN do
		if not getToken() then
			return nil, false
		end
		if tokType == TK_CURLY_CLOSE then
			return Dictionary.fromPairs(count, flat), true
		end
		if needComma then
			if tokType ~= TK_COMMA then
				errStr = "Expected '}' or ','"
				return nil, false
			end
			needComma = false
			continue
		end
		if tokType ~= TK_STRING then
			errStr = "Expected key"
			return nil, false
		end
		local key = tokValue
		if not getToken() then
			return nil, false
		end
		if tokType ~= TK_COLON then
			errStr = "Expected ':'"
			return nil, false
		end
		if idx > LEN then
			break
		end
		if not getToken() then
			return nil, false
		end
		local v, ok = parseValue(depth)
		if not ok then
			return nil, false
		end
		count += 1
		flat[count * 2 - 1] = key
		flat[count * 2] = v
		needComma = true
	end
	errStr = "Expected '}'"
	return nil, false
end

-- JSON::_parse_value: the current token starts the value
function parseValue(depth: number)
	if depth > MAX_RECURSION_DEPTH then
		errStr = "JSON structure is too deep"
		return nil, false
	end
	local t = tokType
	if t == TK_CURLY_OPEN then
		return parseObject(depth + 1)
	elseif t == TK_BRACKET_OPEN then
		return parseArray(depth + 1)
	elseif t == TK_IDENTIFIER then
		local id = tokValue
		if id == "true" then
			return true, true
		elseif id == "false" then
			return false, true
		elseif id == "null" then
			return nil, true
		end
		errStr = "Expected 'true', 'false', or 'null', got '" .. id .. "'"
		return nil, false
	elseif t == TK_NUMBER or t == TK_STRING then
		return tokValue, true
	end
	errStr = "Expected value, got '" .. TK_NAME[t] .. "'"
	return nil, false
end

-- JSON::_parse_string. Returns err, value, errorMessage, errorLine.
function Json.parse(text: string)
	S = text
	LEN = #text
	idx = 1
	line = 0
	errStr = ""
	tokValue = nil
	local result
	local err = Json.OK
	if not getToken() then
		err = Json.ERR_PARSE_ERROR
	else
		local v, ok = parseValue(0)
		if not ok then
			err = errStr == "JSON structure is too deep" and Json.ERR_OUT_OF_MEMORY or Json.ERR_PARSE_ERROR
		else
			result = v
			if idx <= LEN then
				if not getToken() or tokType ~= TK_EOF then
					errStr = "Expected 'EOF'"
					result = nil
					err = Json.ERR_PARSE_ERROR
				end
			end
		end
	end
	local msg, ln = errStr, line
	S = ""
	tokValue = nil
	return err, result, msg, ln
end

return Json
