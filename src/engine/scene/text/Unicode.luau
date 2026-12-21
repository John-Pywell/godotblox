--!nonstrict
-- The character properties that text layout needs, and where a line may break (Unicode Standard
-- Annex #14, the rules that Godot's text server takes from ICU).
--
-- Covered are the scripts written from left to right that need no dictionary: characters of the
-- basic multilingual plane by the ranges below, emoji and other supplementary characters as
-- ideographs. Thai, Lao, Khmer and Burmese, which ICU breaks with dictionaries, count as letters.

local Unicode = {}

function Unicode.isLinebreak(c: number): boolean
	return (c >= 0x0A and c <= 0x0D) or c == 0x85 or c == 0x2028 or c == 0x2029
end

function Unicode.isWhitespace(c: number): boolean
	return c == 0x20 or (c >= 0x09 and c <= 0x0D) or c == 0x85 or c == 0xA0
		or (c >= 0x1680 and (c == 0x1680 or (c >= 0x2000 and c <= 0x200A) or c == 0x2028 or c == 0x2029 or c == 0x202F or c == 0x205F or c == 0x3000))
end

-- A tab or a space separator (ICU's u_isblank).
function Unicode.isBlank(c: number): boolean
	return c == 0x20 or c == 0x09 or c == 0xA0
		or (c >= 0x1680 and (c == 0x1680 or (c >= 0x2000 and c <= 0x200A) or c == 0x202F or c == 0x205F or c == 0x3000))
end

-- Characters that are never drawn and take no space of their own.
function Unicode.isControl(c: number): boolean
	return c < 0x20 or (c >= 0x7F and c < 0xA0) or c == 0xAD or (c >= 0x200B and c <= 0x200F) or (c >= 0x2028 and c <= 0x202E)
		or (c >= 0x2060 and c <= 0x206F) or c == 0xFEFF or (c >= 0xFE00 and c <= 0xFE0F)
end

-- General category P (ICU's u_ispunct).
function Unicode.isPunct(c: number): boolean
	if c < 0x80 then
		return (c >= 0x21 and c <= 0x2F and c ~= 0x24 and c ~= 0x2B) or c == 0x3A or c == 0x3B or c == 0x3F or c == 0x40
			or (c >= 0x5B and c <= 0x5D) or c == 0x5F or c == 0x7B or c == 0x7D
	end
	return c == 0xA1 or c == 0xA7 or c == 0xAB or c == 0xB6 or c == 0xB7 or c == 0xBB or c == 0xBF
		or (c >= 0x2010 and c <= 0x2027) or (c >= 0x2030 and c <= 0x205E and c ~= 0x2044 and c ~= 0x2052)
		or (c >= 0x3001 and c <= 0x3003) or (c >= 0x3008 and c <= 0x3011) or (c >= 0x3014 and c <= 0x301F) or c == 0x30FB
		or (c >= 0xFF01 and c <= 0xFF0F and c ~= 0xFF04 and c ~= 0xFF0B) or c == 0xFF1A or c == 0xFF1B or c == 0xFF1F or c == 0xFF20
		or (c >= 0xFF3B and c <= 0xFF3D) or c == 0xFF3F or c == 0xFF5B or c == 0xFF5D or (c >= 0xFF5F and c <= 0xFF65)
end

-- A number for the script of a character, 0 for characters shared by all scripts. Text is
-- shaped in runs of one script.
-- Whether two neighbouring characters are one to the reader: a letter and a mark upon it, or the
-- parts of an emoji.
function Unicode.joins(before: number, c: number): boolean
	if c < 0x300 then
		return before == 13 and c == 10
	end
	return c <= 0x36F or c >= 0x1AB0 and c <= 0x1AFF or c >= 0x1DC0 and c <= 0x1DFF or c == 0x200D or c >= 0x20D0 and c <= 0x20FF
		or c >= 0xFE00 and c <= 0xFE0F or c >= 0xFE20 and c <= 0xFE2F or c >= 0x1F3FB and c <= 0x1F3FF
		or before == 0x200D and c >= 0x2190
end

function Unicode.script(c: number): number
	if c < 0x41 or (c > 0x5A and c < 0x61) or (c > 0x7A and c < 0xC0 and c ~= 0xAA and c ~= 0xBA) then
		return 0
	elseif c < 0x2C0 then
		return if c == 0xD7 or c == 0xF7 then 0 else 1 -- Latin
	elseif c < 0x370 then
		return 0
	elseif c < 0x400 then
		return 2 -- Greek
	elseif c < 0x530 then
		return 3 -- Cyrillic
	elseif c < 0x1E00 then
		return 100 + c // 0x80
	elseif c < 0x1F00 then
		return 1
	elseif c < 0x2000 then
		return 2
	elseif c < 0x2E80 then
		return 0
	elseif c >= 0x3041 and c <= 0x309F then
		return 5 -- Hiragana
	elseif c >= 0x30A1 and c <= 0x30FF and c ~= 0x30FB and c ~= 0x30FC then
		return 6 -- Katakana
	elseif c >= 0xAC00 and c < 0xD7B0 then
		return 7 -- Hangul
	elseif (c >= 0x3400 and c < 0xA000 and not (c >= 0x4DC0 and c < 0x4E00)) or (c >= 0x2E80 and c < 0x3000) or (c >= 0xF900 and c < 0xFB00) or (c >= 0x20000 and c < 0x32000) then
		return 4 -- Han
	elseif c >= 0xFB00 and c < 0xFB07 then
		return 1
	end
	return 0
end

---------------------------------------------------------------------------------------------
-- line breaking
---------------------------------------------------------------------------------------------
local classes = {}
local function set(class: string, ...)
	for _, c in { ... } do
		if type(c) == "table" then
			for i = c[1], c[2] do
				classes[i] = class
			end
		else
			classes[c] = class
		end
	end
end
set("CM", { 0x00, 0x08 }, { 0x0E, 0x1F }, { 0x7F, 0x84 }, { 0x86, 0x9F }, { 0x300, 0x34E }, { 0x350, 0x35B }, { 0x363, 0x36F }, { 0x483, 0x489 },
	{ 0x200E, 0x200F }, { 0x202A, 0x202E }, { 0x2066, 0x206F }, { 0x20D0, 0x20F0 }, { 0x3099, 0x309A }, { 0xFE00, 0xFE0F }, 0x200C)
set("BK", 0x0A, 0x0B, 0x0C, 0x85, 0x2028, 0x2029)
set("CR", 0x0D)
set("SP", 0x20)
set("ZW", 0x200B)
set("ZWJ", 0x200D)
set("WJ", 0x2060, 0xFEFF)
set("GL", 0xA0, 0x202F, 0x2007, 0x2011, 0x34F, 0x180E, { 0x35C, 0x362 })
set("BA", 0x09, 0x7C, 0xAD, 0x1680, { 0x2000, 0x2006 }, { 0x2008, 0x200A }, 0x2010, 0x2012, 0x2013, 0x2027, 0x2056, { 0x2058, 0x205B }, { 0x205D, 0x205F }, 0x3000)
set("HY", 0x2D)
set("B2", 0x2014)
set("BB", 0xB4, 0x1FFD, 0x2C8, 0x2CC, 0x2DF)
set("EX", 0x21, 0x3F, 0xFF01, 0xFF1F)
set("IS", 0x2C, 0x2E, 0x3A, 0x3B, 0x37E, 0x589, 0x2044)
set("SY", 0x2F)
set("OP", 0x28, 0x5B, 0x7B, 0xA1, 0xBF, 0x201A, 0x201E, 0x2045, 0x207D, 0x208D, 0x2329, 0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x3016, 0x3018, 0x301A, 0x301D,
	0xFF08, 0xFF3B, 0xFF5B, 0xFF5F, 0xFF62)
set("CL", 0x7D, 0x2046, 0x207E, 0x208E, 0x232A, 0x3001, 0x3002, 0x3009, 0x300B, 0x300D, 0x300F, 0x3011, 0x3015, 0x3017, 0x3019, 0x301B, 0x301E, 0x301F,
	0xFF09, 0xFF0C, 0xFF0E, 0xFF3D, 0xFF5D, 0xFF60, 0xFF61, 0xFF63, 0xFF64)
set("CP", 0x29, 0x5D)
set("QU", 0x22, 0x27, 0xAB, 0xBB, 0x2018, 0x2019, 0x201B, 0x201C, 0x201D, 0x201F, 0x2039, 0x203A, { 0x275B, 0x2760 })
set("NU", { 0x30, 0x39 }, { 0x660, 0x669 }, { 0x6F0, 0x6F9 })
set("PR", 0x24, 0x2B, 0x5C, 0xA3, 0xA4, 0xA5, 0xB1, { 0x20A0, 0x20A6 }, { 0x20A8, 0x20B5 }, { 0x20B7, 0x20BA }, 0x2116, 0x2212, 0x2213, 0xFF04, 0xFFE1, 0xFFE5, 0xFFE6)
set("PO", 0x25, 0xA2, 0xB0, { 0x2030, 0x2037 }, 0x20A7, 0x20B6, 0x2103, 0x2109, 0xFF05, 0xFFE0)
set("IN", 0x2024, 0x2025, 0x2026, 0x22EF, 0xFE19)
set("NS", 0x17D6, 0x203C, 0x203D, 0x2047, 0x2048, 0x2049, 0x3005, 0x301C, 0x303B, 0x303C, 0x309B, 0x309C, 0x309D, 0x309E, 0x30A0, 0x30FB, 0x30FD, 0x30FE,
	0xFF1A, 0xFF1B, 0xFF65, 0xFF9E, 0xFF9F,
	-- small kana and the long mark (class CJ, which ICU's default rules treat as NS)
	0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063, 0x3083, 0x3085, 0x3087, 0x308E, 0x3095, 0x3096,
	0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30C3, 0x30E3, 0x30E5, 0x30E7, 0x30EE, 0x30F5, 0x30F6, 0x30FC)
set("CB", 0xFFFC)
set("HL", { 0x5D0, 0x5EA })
set("JL", { 0x1100, 0x115F })
set("JV", { 0x1160, 0x11A7 })
set("JT", { 0x11A8, 0x11FF })

local initialQuote = { [0xAB] = true, [0x2018] = true, [0x201B] = true, [0x201C] = true, [0x201F] = true, [0x2039] = true }
local finalQuote = { [0xBB] = true, [0x2019] = true, [0x201D] = true, [0x203A] = true }

local function classOf(c: number): string
	local class = classes[c]
	if class then
		return class
	elseif c < 0x2E80 then
		if (c >= 0x2614 and c <= 0x2615) or (c >= 0x231A and c <= 0x231B) or c == 0x23F0 or c == 0x23F3 or (c >= 0x2600 and c <= 0x2603) or c == 0x2618 or (c >= 0x261A and c <= 0x261F)
			or (c >= 0x2639 and c <= 0x263B) or c == 0x2668 or c == 0x267F or (c >= 0x26BD and c <= 0x26C8) or c == 0x2764 then
			return "ID"
		end
		return "AL"
	elseif c >= 0xAC00 and c < 0xD7A4 then
		return if (c - 0xAC00) % 28 == 0 then "H2" else "H3"
	elseif c < 0xA4D0 or (c >= 0xF900 and c < 0xFB00) or (c >= 0xFE30 and c < 0xFE50) or (c >= 0xFF00 and c < 0xFFE8) then
		return if (c >= 0x4DC0 and c < 0x4E00) then "AL" else "ID"
	elseif c >= 0x1F1E6 and c <= 0x1F1FF then
		return "RI"
	elseif c >= 0x1F3FB and c <= 0x1F3FF then
		return "EM"
	elseif (c >= 0x1F000 and c < 0x1FB00) or (c >= 0x20000 and c < 0x32000) then
		return "ID"
	elseif c >= 0xE0000 and c < 0xE0200 then
		return "CM"
	end
	return "AL"
end

local function wide(c: number): boolean -- East Asian fullwidth, wide or halfwidth
	return (c >= 0x1100 and c < 0x1160) or (c >= 0x2E80 and c < 0xA4D0) or (c >= 0xAC00 and c < 0xD7A4) or (c >= 0xF900 and c < 0xFB00)
		or (c >= 0xFE30 and c < 0xFE70) or (c >= 0xFF00 and c < 0xFFEF) or (c >= 0x1F300 and c < 0x1F650) or (c >= 0x20000 and c < 0x32000)
end

local letter = { AL = true, HL = true }
local ideograph = { ID = true, EB = true, EM = true }
local hangul = { JL = true, JV = true, JT = true, H2 = true, H3 = true }

-- breaks[i] is true where a line has to end after the first i characters, false where it may.
-- The end of the text counts as a place where it may.
function Unicode.lineBreaks(text: { number }): { [number]: boolean }
	local breaks = {}
	local n = #text
	if n == 0 then
		return breaks
	end
	local class = table.create(n)
	local base = table.create(n) -- the character a combining mark belongs to
	for i = 1, n do
		local c = classOf(text[i])
		base[i] = i
		if c == "CM" or c == "ZWJ" then
			local before = class[i - 1]
			if before and before ~= "BK" and before ~= "CR" and before ~= "SP" and before ~= "ZW" then
				class[i] = before
				base[i] = base[i - 1]
				continue
			end
			c = "AL"
		end
		class[i] = c
	end
	-- What may not be parted, for the characters at i and i + 1.
	local ri = 0
	for i = 1, n do
		local a = class[i]
		if a == "RI" and base[i] == i then
			ri += 1
		elseif a ~= "RI" then
			ri = 0
		end
		if i == n then
			breaks[n] = a == "BK" or a == "CR"
			break
		end
		local b = class[i + 1]
		local ca, cb = text[base[i]], text[i + 1]
		if a == "BK" or a == "CR" then
			if not (a == "CR" and cb == 0x0A) then
				breaks[i] = true
			end
			continue
		end
		if b == "BK" or b == "CR" or b == "SP" or b == "ZW" then -- LB6, LB7
			continue
		end
		if a == "ZW" then
			breaks[i] = false
			continue
		end
		if base[i + 1] ~= i + 1 or text[i] == 0x200D then -- LB8a, LB9
			continue
		end
		if a == "WJ" or b == "WJ" or a == "GL" then
			continue
		end
		if b == "GL" and a ~= "SP" and a ~= "BA" and a ~= "HY" then
			continue
		end
		if b == "CL" or b == "CP" or b == "EX" or b == "SY" then -- LB13
			continue
		end
		-- the last character that is not a space
		local p = i
		while p > 1 and class[p] == "SP" do
			p -= 1
		end
		local before = class[p]
		if before == "ZW" then
			breaks[i] = false
			continue
		end
		if before == "OP" then -- LB14
			continue
		end
		if before == "QU" and initialQuote[text[base[p]]] then -- LB15a
			local q = class[base[p] - 1]
			if q == nil or q == "BK" or q == "CR" or q == "OP" or q == "QU" or q == "GL" or q == "SP" or q == "ZW" then
				continue
			end
		end
		if b == "QU" and finalQuote[cb] then -- LB15b
			local j = i + 2
			while j <= n and base[j] == i + 1 do
				j += 1
			end
			local q = class[j]
			if q == nil or q == "SP" or q == "GL" or q == "WJ" or q == "CL" or q == "QU" or q == "CP" or q == "EX" or q == "IS" or q == "SY" or q == "BK" or q == "CR" or q == "ZW" then
				continue
			end
		end
		if b == "IS" then -- LB15c, LB15d
			if a == "SP" and class[i + 2] == "NU" then
				breaks[i] = false
			end
			continue
		end
		if b == "NS" and (before == "CL" or before == "CP") then
			continue
		end
		if b == "B2" and before == "B2" then
			continue
		end
		if a == "SP" then -- LB18
			breaks[i] = false
			continue
		end
		if b == "QU" and not initialQuote[cb] or a == "QU" and not finalQuote[ca] then -- LB19
			continue
		end
		if b == "QU" and (not wide(ca) or i + 2 > n or not wide(text[i + 2])) then -- LB19a
			continue
		end
		if a == "QU" and (not wide(cb) or base[i] == 1 or not wide(text[base[i] - 1])) then
			continue
		end
		if a == "CB" or b == "CB" then
			breaks[i] = false
			continue
		end
		if (a == "HY" or ca == 0x2010) and letter[b] then -- LB20a
			local q = class[base[i] - 1]
			if q == nil or q == "BK" or q == "CR" or q == "SP" or q == "ZW" or q == "CB" or q == "GL" then
				continue
			end
		end
		if b == "BA" or b == "HY" or b == "NS" or a == "BB" then -- LB21
			continue
		end
		if (a == "HY" or a == "BA") and class[base[i] - 1] == "HL" and b ~= "HL" then
			continue
		end
		if a == "SY" and b == "HL" then
			continue
		end
		if b == "IN" then
			continue
		end
		if letter[a] and b == "NU" or a == "NU" and letter[b] then
			continue
		end
		if a == "PR" and ideograph[b] or ideograph[a] and b == "PO" then
			continue
		end
		if (a == "PR" or a == "PO") and letter[b] or letter[a] and (b == "PR" or b == "PO") then
			continue
		end
		-- LB25: a number with its signs
		if b == "NU" and (a == "PR" or a == "PO" or a == "HY" or a == "IS" or a == "NU") then
			continue
		end
		if (a == "PR" or a == "PO") and b == "OP" then
			local q = class[i + 2]
			if q == "NU" or q == "IS" and class[i + 3] == "NU" then
				continue
			end
		end
		if b == "NU" or b == "PO" or b == "PR" then
			local j = base[i]
			if b ~= "NU" and (class[j] == "CL" or class[j] == "CP") then
				j -= 1
			end
			while j > 1 and (class[j] == "SY" or class[j] == "IS") do
				j -= 1
			end
			if class[j] == "NU" then
				continue
			end
		end
		if a == "JL" and (b == "JL" or b == "JV" or b == "H2" or b == "H3") or (a == "JV" or a == "H2") and (b == "JV" or b == "JT") or (a == "JT" or a == "H3") and b == "JT" then
			continue
		end
		if hangul[a] and b == "PO" or a == "PR" and hangul[b] then
			continue
		end
		if letter[b] and (letter[a] or a == "IS") then -- LB28, LB29
			continue
		end
		if (letter[a] or a == "NU") and b == "OP" and not wide(cb) or a == "CP" and not wide(ca) and (letter[b] or b == "NU") then
			continue
		end
		if a == "RI" and b == "RI" and ri % 2 == 1 then
			continue
		end
		if b == "EM" and a == "ID" then
			continue
		end
		breaks[i] = false
	end
	return breaks
end

return Unicode
