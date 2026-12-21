--!nonstrict
-- Godot 4.5 `String` API as plain functions taking the string first:
--     Str.length(s), Str.substr(s, from, len), Str.split(s, ",") ...
-- plus the static helpers (`String.num(...)` -> Str.num(...)) and the globals char() / ord().
--
-- Godot strings are sequences of Unicode code points, Luau strings are UTF-8 bytes. Every
-- index / length in this module is a CODE POINT index, exactly like Godot. Each function has a
-- byte fast path for pure ASCII (`utf8.len(s) == #s`). For invalid UTF-8 (binary data),
-- indexing falls back to bytes.
--
-- Semantics follow core/string/ustring.cpp of Godot 4.5-stable (argument defaults, -1 for
-- "not found", the quirks of split / rsplit / get_slice / to_int / naturalcasecmp_to ...).
-- Where Godot prints an error and returns a fallback value, only the fallback is returned.
--
-- Case mapping (to_upper / to_lower / *n variants / capitalize ...) uses Godot's own simple
-- 1:1 table (core/string/ucaps.h, 1477 lower->upper and 1460 upper->lower pairs: ASCII,
-- Latin-1, Latin Extended A/B/Additional, IPA, Greek, Cyrillic, Armenian, Georgian, Cherokee,
-- Glagolitic, Coptic, fullwidth Latin, Deseret ...). Like Godot it is locale independent:
-- Turkish `i` -> `I`, `ı` -> `I`, `İ` -> `i`; `ß` has no upper case.
--
-- NOTE `repeat` is a Luau keyword: the function is `Str["repeat"](s, count)`.

local Variant = require("./Variant")
local Array = require("./Array")
local Dictionary = require("./Dictionary")

local Str = {}

local sfind, ssub, sbyte, srep, sfmt = string.find, string.sub, string.byte, string.rep, string.format
local sgsub, smatch, sgmatch = string.gsub, string.match, string.gmatch
local slower, supper, sreverse = string.lower, string.upper, string.reverse
local ulen, uoffset, uchar, ucodepoint = utf8.len, utf8.offset, utf8.char, utf8.codepoint
local floor, abs, huge = math.floor, math.abs, math.huge
local concat = table.concat
local band, bor, bxor, bnot = bit32.band, bit32.bor, bit32.bxor, bit32.bnot
local lrotate, rrotate, rshift, byteswap = bit32.lrotate, bit32.rrotate, bit32.rshift, bit32.byteswap

local CHAR_PATTERN = utf8.charpattern -- one UTF-8 encoded code point
local REPLACEMENT = "\239\191\189" -- U+FFFD
local INT64_MAX = 2 ^ 63 -- closest double to 9223372036854775807

local function newArray(t, n: number)
	t.n = n
	return Array.wrap(t)
end

---------------------------------------------------------------------------------------------
-- Case mapping tables (generated from Godot's core/string/ucaps.h; runs of
-- {first code point, count, step, delta}).
---------------------------------------------------------------------------------------------
-- https://godotengine.org
-- Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md).
-- Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.
--
-- Permission is hereby granted, free of charge, to any person obtaining
-- a copy of this software and associated documentation files (the
-- "Software"), to deal in the Software without restriction, including
-- without limitation the rights to use, copy, modify, merge, publish,
-- distribute, sublicense, and/or sell copies of the Software, and to
-- permit persons to whom the Software is furnished to do so, subject to
-- the following conditions:
--
-- The above copyright notice and this permission notice shall be
-- included in all copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
-- EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
-- MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
-- IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
-- CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
-- TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
-- SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
local LOWER_TO_UPPER = {
	97,26,1,-32, 181,1,1,743, 224,23,1,-32, 248,7,1,-32, 255,1,1,121, 257,24,2,-1, 305,1,1,-232, 307,3,2,-1, 314,8,2,-1,
	331,23,2,-1, 378,3,2,-1, 383,1,1,-300, 384,1,1,195, 387,2,2,-1, 392,1,1,-1, 396,1,1,-1, 402,1,1,-1, 405,1,1,97,
	409,1,1,-1, 410,1,1,163, 411,1,1,42561, 414,1,1,130, 417,3,2,-1, 424,1,1,-1, 429,1,1,-1, 432,1,1,-1, 436,2,2,-1,
	441,1,1,-1, 445,1,1,-1, 447,1,1,56, 453,1,1,-1, 454,1,1,-2, 456,1,1,-1, 457,1,1,-2, 459,1,1,-1, 460,1,1,-2,
	462,8,2,-1, 477,1,1,-79, 479,9,2,-1, 498,1,1,-1, 499,1,1,-2, 501,1,1,-1, 505,20,2,-1, 547,9,2,-1, 572,1,1,-1,
	575,2,1,10815, 578,1,1,-1, 583,5,2,-1, 592,1,1,10783, 593,1,1,10780, 594,1,1,10782, 595,1,1,-210, 596,1,1,-206,
	598,2,1,-205, 601,1,1,-202, 603,1,1,-203, 604,1,1,42319, 608,1,1,-205, 609,1,1,42315, 611,1,1,-207, 612,1,1,42343,
	613,1,1,42280, 614,1,1,42308, 616,1,1,-209, 617,1,1,-211, 618,1,1,42308, 619,1,1,10743, 620,1,1,42305, 623,1,1,-211,
	625,1,1,10749, 626,1,1,-213, 629,1,1,-214, 637,1,1,10727, 640,1,1,-218, 642,1,1,42307, 643,1,1,-218, 647,1,1,42282,
	648,1,1,-218, 649,1,1,-69, 650,2,1,-217, 652,1,1,-71, 658,1,1,-219, 669,1,1,42261, 670,1,1,42258, 837,1,1,84,
	881,2,2,-1, 887,1,1,-1, 891,3,1,130, 940,1,1,-38, 941,3,1,-37, 945,17,1,-32, 962,1,1,-31, 963,9,1,-32, 972,1,1,-64,
	973,2,1,-63, 976,1,1,-62, 977,1,1,-57, 981,1,1,-47, 982,1,1,-54, 983,1,1,-8, 985,12,2,-1, 1008,1,1,-86,
	1009,1,1,-80, 1010,1,1,7, 1011,1,1,-116, 1013,1,1,-96, 1016,1,1,-1, 1019,1,1,-1, 1072,32,1,-32, 1104,16,1,-80,
	1121,17,2,-1, 1163,27,2,-1, 1218,7,2,-1, 1231,1,1,-15, 1233,48,2,-1, 1377,38,1,-48, 4304,43,1,3008, 4349,3,1,3008,
	5112,6,1,-8, 7296,1,1,-6254, 7297,1,1,-6253, 7298,1,1,-6244, 7299,2,1,-6242, 7301,1,1,-6243, 7302,1,1,-6236,
	7303,1,1,-6181, 7304,1,1,35266, 7306,1,1,-1, 7545,1,1,35332, 7549,1,1,3814, 7566,1,1,35384, 7681,75,2,-1,
	7835,1,1,-59, 7841,48,2,-1, 7936,8,1,8, 7952,6,1,8, 7968,8,1,8, 7984,8,1,8, 8000,6,1,8, 8017,4,2,8, 8032,8,1,8,
	8048,2,1,74, 8050,4,1,86, 8054,2,1,100, 8056,2,1,128, 8058,2,1,112, 8060,2,1,126, 8064,8,1,8, 8080,8,1,8,
	8096,8,1,8, 8112,2,1,8, 8115,1,1,9, 8126,1,1,-7205, 8131,1,1,9, 8144,2,1,8, 8160,2,1,8, 8165,1,1,7, 8179,1,1,9,
	8526,1,1,-28, 8560,16,1,-16, 8580,1,1,-1, 9424,26,1,-26, 11312,48,1,-48, 11361,1,1,-1, 11365,1,1,-10795,
	11366,1,1,-10792, 11368,3,2,-1, 11379,1,1,-1, 11382,1,1,-1, 11393,50,2,-1, 11500,2,2,-1, 11507,1,1,-1,
	11520,38,1,-7264, 11559,1,1,-7264, 11565,1,1,-7264, 42561,23,2,-1, 42625,14,2,-1, 42787,7,2,-1, 42803,31,2,-1,
	42874,2,2,-1, 42879,5,2,-1, 42892,1,1,-1, 42897,2,2,-1, 42900,1,1,48, 42903,10,2,-1, 42933,8,2,-1, 42952,2,2,-1,
	42957,1,1,-1, 42961,1,1,-1, 42967,3,2,-1, 42998,1,1,-1, 43859,1,1,-928, 43888,80,1,-38864, 65345,26,1,-32,
	66600,40,1,-40, 66776,36,1,-40, 66967,11,1,-39, 66979,15,1,-39, 66995,7,1,-39, 67003,2,1,-39, 68800,51,1,-64,
	68976,22,1,-32, 71872,32,1,-32, 93792,32,1,-32, 125218,34,1,-34,
}

local UPPER_TO_LOWER = {
	65,26,1,32, 192,23,1,32, 216,7,1,32, 256,24,2,1, 304,1,1,-199, 306,3,2,1, 313,8,2,1, 330,23,2,1, 376,1,1,-121,
	377,3,2,1, 385,1,1,210, 386,2,2,1, 390,1,1,206, 391,1,1,1, 393,2,1,205, 395,1,1,1, 398,1,1,79, 399,1,1,202,
	400,1,1,203, 401,1,1,1, 403,1,1,205, 404,1,1,207, 406,1,1,211, 407,1,1,209, 408,1,1,1, 412,1,1,211, 413,1,1,213,
	415,1,1,214, 416,3,2,1, 422,1,1,218, 423,1,1,1, 425,1,1,218, 428,1,1,1, 430,1,1,218, 431,1,1,1, 433,2,1,217,
	435,2,2,1, 439,1,1,219, 440,1,1,1, 444,1,1,1, 452,1,1,2, 453,1,1,1, 455,1,1,2, 456,1,1,1, 458,1,1,2, 459,9,2,1,
	478,9,2,1, 497,1,1,2, 498,2,2,1, 502,1,1,-97, 503,1,1,-56, 504,20,2,1, 544,1,1,-130, 546,9,2,1, 570,1,1,10795,
	571,1,1,1, 573,1,1,-163, 574,1,1,10792, 577,1,1,1, 579,1,1,-195, 580,1,1,69, 581,1,1,71, 582,5,2,1, 880,2,2,1,
	886,1,1,1, 895,1,1,116, 902,1,1,38, 904,3,1,37, 908,1,1,64, 910,2,1,63, 913,17,1,32, 931,9,1,32, 975,1,1,8,
	984,12,2,1, 1012,1,1,-60, 1015,1,1,1, 1017,1,1,-7, 1018,1,1,1, 1021,3,1,-130, 1024,16,1,80, 1040,32,1,32,
	1120,17,2,1, 1162,27,2,1, 1216,1,1,15, 1217,7,2,1, 1232,48,2,1, 1329,38,1,48, 4256,38,1,7264, 4295,1,1,7264,
	4301,1,1,7264, 5024,80,1,38864, 5104,6,1,8, 7305,1,1,1, 7312,43,1,-3008, 7357,3,1,-3008, 7680,75,2,1,
	7838,1,1,-7615, 7840,48,2,1, 7944,8,1,-8, 7960,6,1,-8, 7976,8,1,-8, 7992,8,1,-8, 8008,6,1,-8, 8025,4,2,-8,
	8040,8,1,-8, 8072,8,1,-8, 8088,8,1,-8, 8104,8,1,-8, 8120,2,1,-8, 8122,2,1,-74, 8124,1,1,-9, 8136,4,1,-86,
	8140,1,1,-9, 8152,2,1,-8, 8154,2,1,-100, 8168,2,1,-8, 8170,2,1,-112, 8172,1,1,-7, 8184,2,1,-128, 8186,2,1,-126,
	8188,1,1,-9, 8486,1,1,-7517, 8490,1,1,-8383, 8491,1,1,-8262, 8498,1,1,28, 8544,16,1,16, 8579,1,1,1, 9398,26,1,26,
	11264,48,1,48, 11360,1,1,1, 11362,1,1,-10743, 11363,1,1,-3814, 11364,1,1,-10727, 11367,3,2,1, 11373,1,1,-10780,
	11374,1,1,-10749, 11375,1,1,-10783, 11376,1,1,-10782, 11378,1,1,1, 11381,1,1,1, 11390,2,1,-10815, 11392,50,2,1,
	11499,2,2,1, 11506,1,1,1, 42560,23,2,1, 42624,14,2,1, 42786,7,2,1, 42802,31,2,1, 42873,2,2,1, 42877,1,1,-35332,
	42878,5,2,1, 42891,1,1,1, 42893,1,1,-42280, 42896,2,2,1, 42902,10,2,1, 42922,1,1,-42308, 42923,1,1,-42319,
	42924,1,1,-42315, 42925,1,1,-42305, 42926,1,1,-42308, 42928,1,1,-42258, 42929,1,1,-42282, 42930,1,1,-42261,
	42931,1,1,928, 42932,8,2,1, 42948,1,1,-48, 42949,1,1,-42307, 42950,1,1,-35384, 42951,2,2,1, 42955,1,1,-42343,
	42956,1,1,1, 42960,1,1,1, 42966,3,2,1, 42972,1,1,-42561, 42997,1,1,1, 65313,26,1,32, 66560,40,1,40, 66736,36,1,40,
	66928,11,1,39, 66940,15,1,39, 66956,7,1,39, 66964,2,1,39, 68736,51,1,64, 68944,22,1,32, 71840,32,1,32,
	93760,32,1,32, 125184,34,1,34,
}

local upperCp, lowerCp = {}, {} -- code point -> code point
local upperCh, lowerCh = {}, {} -- UTF-8 character -> UTF-8 character

local function fillCase(runs, cpMap, chMap)
	for i = 1, #runs, 4 do
		local first, count, step, delta = runs[i], runs[i + 1], runs[i + 2], runs[i + 3]
		for k = 0, count - 1 do
			local c = first + k * step
			cpMap[c] = c + delta
			chMap[uchar(c)] = uchar(c + delta)
		end
	end
end
fillCase(LOWER_TO_UPPER, upperCp, upperCh)
fillCase(UPPER_TO_LOWER, lowerCp, lowerCh)

-- Unicode 16.0 Uppercase/Lowercase differ from possession of a case mapping.
-- These are the ranges in Godot 4.5 char_range.inc that differ from ucaps.h.
-- Titlecase characters map in both directions but do not create word boundaries.
local caseOverride = {}
local function classify(ranges, kind)
	for i = 1, #ranges, 2 do
		for cp = ranges[i], ranges[i + 1] do
			caseOverride[cp] = kind
		end
	end
end
classify({
	0x1C5,0x1C5, 0x1C8,0x1C8, 0x1CB,0x1CB, 0x1F2,0x1F2, 0x1F88,0x1F8F, 0x1F98,0x1F9F, 0x1FA8,0x1FAF,
	0x1FBC,0x1FBC, 0x1FCC,0x1FCC, 0x1FFC,0x1FFC,
}, 0)
classify({
	0x3D2,0x3D4, 0x2102,0x2102, 0x2107,0x2107, 0x210B,0x210D, 0x2110,0x2112, 0x2115,0x2115, 0x2119,0x211D,
	0x2124,0x2124, 0x2128,0x2128, 0x212C,0x212D, 0x2130,0x2131, 0x2133,0x2133, 0x213E,0x213F, 0x2145,0x2145,
	0x1D400,0x1D419, 0x1D434,0x1D44D, 0x1D468,0x1D481, 0x1D49C,0x1D49C, 0x1D49E,0x1D49F, 0x1D4A2,0x1D4A2, 0x1D4A5,0x1D4A6,
	0x1D4A9,0x1D4AC, 0x1D4AE,0x1D4B5, 0x1D4D0,0x1D4E9, 0x1D504,0x1D505, 0x1D507,0x1D50A, 0x1D50D,0x1D514, 0x1D516,0x1D51C,
	0x1D538,0x1D539, 0x1D53B,0x1D53E, 0x1D540,0x1D544, 0x1D546,0x1D546, 0x1D54A,0x1D550, 0x1D56C,0x1D585, 0x1D5A0,0x1D5B9,
	0x1D5D4,0x1D5ED, 0x1D608,0x1D621, 0x1D63C,0x1D655, 0x1D670,0x1D689, 0x1D6A8,0x1D6C0, 0x1D6E2,0x1D6FA, 0x1D71C,0x1D734,
	0x1D756,0x1D76E, 0x1D790,0x1D7A8, 0x1D7CA,0x1D7CA, 0x1F130,0x1F149, 0x1F150,0x1F169, 0x1F170,0x1F189,
}, 1)
classify({
	0xAA,0xAA, 0xBA,0xBA, 0xDF,0xDF, 0x138,0x138, 0x149,0x149, 0x18D,0x18D, 0x1AA,0x1AB,
	0x1BA,0x1BA, 0x1BE,0x1BE, 0x1F0,0x1F0, 0x221,0x221, 0x234,0x239, 0x255,0x255, 0x258,0x258,
	0x25A,0x25A, 0x25D,0x25F, 0x262,0x262, 0x267,0x267, 0x26D,0x26E, 0x270,0x270, 0x273,0x274,
	0x276,0x27C, 0x27E,0x27F, 0x281,0x281, 0x284,0x286, 0x28D,0x291, 0x293,0x293, 0x295,0x29C,
	0x29F,0x2B8, 0x2C0,0x2C1, 0x2E0,0x2E4, 0x37A,0x37A, 0x390,0x390, 0x3B0,0x3B0, 0x3FC,0x3FC,
	0x560,0x560, 0x587,0x588, 0x10FC,0x10FC, 0x1D00,0x1D78, 0x1D7A,0x1D7C, 0x1D7E,0x1D8D, 0x1D8F,0x1DBF,
	0x1E96,0x1E9A, 0x1E9C,0x1E9D, 0x1E9F,0x1E9F, 0x1F50,0x1F50, 0x1F52,0x1F52, 0x1F54,0x1F54, 0x1F56,0x1F56,
	0x1FB2,0x1FB2, 0x1FB4,0x1FB4, 0x1FB6,0x1FB7, 0x1FC2,0x1FC2, 0x1FC4,0x1FC4, 0x1FC6,0x1FC7, 0x1FD2,0x1FD3,
	0x1FD6,0x1FD7, 0x1FE2,0x1FE4, 0x1FE6,0x1FE7, 0x1FF2,0x1FF2, 0x1FF4,0x1FF4, 0x1FF6,0x1FF7, 0x2071,0x2071,
	0x207F,0x207F, 0x2090,0x209C, 0x210A,0x210A, 0x210E,0x210F, 0x2113,0x2113, 0x212F,0x212F, 0x2134,0x2134,
	0x2139,0x2139, 0x213C,0x213D, 0x2146,0x2149, 0x2C71,0x2C71, 0x2C74,0x2C74, 0x2C77,0x2C7D, 0x2CE4,0x2CE4,
	0xA69C,0xA69D, 0xA730,0xA731, 0xA770,0xA778, 0xA78E,0xA78E, 0xA795,0xA795, 0xA7AF,0xA7AF, 0xA7D3,0xA7D3,
	0xA7D5,0xA7D5, 0xA7F2,0xA7F4, 0xA7F8,0xA7FA, 0xAB30,0xAB52, 0xAB54,0xAB5A, 0xAB5C,0xAB69, 0xFB00,0xFB06,
	0xFB13,0xFB17, 0x10780,0x10780, 0x10783,0x10785, 0x10787,0x107B0, 0x107B2,0x107BA, 0x1D41A,0x1D433, 0x1D44E,0x1D454,
	0x1D456,0x1D467, 0x1D482,0x1D49B, 0x1D4B6,0x1D4B9, 0x1D4BB,0x1D4BB, 0x1D4BD,0x1D4C3, 0x1D4C5,0x1D4CF, 0x1D4EA,0x1D503,
	0x1D51E,0x1D537, 0x1D552,0x1D56B, 0x1D586,0x1D59F, 0x1D5BA,0x1D5D3, 0x1D5EE,0x1D607, 0x1D622,0x1D63B, 0x1D656,0x1D66F,
	0x1D68A,0x1D6A5, 0x1D6C2,0x1D6DA, 0x1D6DC,0x1D6E1, 0x1D6FC,0x1D714, 0x1D716,0x1D71B, 0x1D736,0x1D74E, 0x1D750,0x1D755,
	0x1D770,0x1D788, 0x1D78A,0x1D78F, 0x1D7AA,0x1D7C2, 0x1D7C4,0x1D7C9, 0x1D7CB,0x1D7CB, 0x1DF00,0x1DF09, 0x1DF0B,0x1DF1E,
	0x1DF25,0x1DF2A, 0x1E030,0x1E06D,
}, -1)

local function isUpperCp(c: number): boolean
	local kind = caseOverride[c]
	return if kind == nil then lowerCp[c] ~= nil else kind == 1
end

local function isLowerCp(c: number): boolean
	local kind = caseOverride[c]
	return if kind == nil then upperCp[c] ~= nil else kind == -1
end

local function isWhitespaceCp(c: number): boolean
	return c == 32 or (c >= 9 and c <= 13) or c == 0x85 or c == 0xA0 or c == 0x1680 or (c >= 0x2000 and c <= 0x200B)
		or c == 0x2028 or c == 0x2029 or c == 0x202F or c == 0x205F or c == 0x3000
end

local UPPER_PATTERN = "[a-z\194-\244][\128-\191]*"
local LOWER_PATTERN = "[A-Z\194-\244][\128-\191]*"

local function toUpper(s: string): string
	if ulen(s) == #s then
		return supper(s)
	end
	return (sgsub(s, UPPER_PATTERN, upperCh))
end

local function toLower(s: string): string
	if ulen(s) == #s then
		return slower(s)
	end
	return (sgsub(s, LOWER_PATTERN, lowerCh))
end

---------------------------------------------------------------------------------------------
-- Internal helpers
---------------------------------------------------------------------------------------------
-- Code points of `s` as a Lua list (bytes when `s` is ASCII or not valid UTF-8).
local function codepoints(s: string)
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		local out = table.create(n)
		for i = 1, n do
			out[i] = sbyte(s, i)
		end
		return out, n
	end
	local out = table.create(cn)
	local i = 0
	for _, cp in utf8.codes(s) do
		i += 1
		out[i] = cp
	end
	return out, cn
end

local function encodeCp(c: number): string
	if c < 0 or c > 0x10FFFF or (c >= 0xD800 and c <= 0xDFFF) then
		return REPLACEMENT
	end
	return uchar(c)
end

local function encode(cps, n: number): string
	local parts = table.create(n)
	for i = 1, n do
		parts[i] = encodeCp(cps[i])
	end
	return concat(parts)
end

-- Number of code points before byte position `pos` (1-based).
local function cpIndex(s: string, pos: number): number
	local cn = ulen(s)
	if cn == nil or cn == #s then
		return pos - 1
	end
	return ulen(s, 1, pos - 1)
end

-- Non-overlapping plain-text replacement, left to right.
local function replacePlain(s: string, what: string, with: string): string
	local p = sfind(s, what, 1, true)
	if not p then
		return s
	end
	local m = #what
	local parts, n, last = {}, 0, 1
	repeat
		parts[n + 1] = ssub(s, last, p - 1)
		parts[n + 2] = with
		n += 2
		last = p + m
		p = sfind(s, what, last, true)
	until not p
	parts[n + 1] = ssub(s, last)
	return concat(parts)
end

local function replaceFirst(s: string, what: string, with: string): string
	if what == "" then
		return s
	end
	local p = sfind(s, what, 1, true)
	if not p then
		return s
	end
	return ssub(s, 1, p - 1) .. with .. ssub(s, p + #what)
end

local function countPlain(s: string, what: string): number
	local c, pos, m = 0, 1, #what
	while true do
		local p = sfind(s, what, pos, true)
		if not p then
			return c
		end
		c += 1
		pos = p + m
	end
end

-- Last occurrence of `what` starting at a 0-based byte offset <= limit (nil when none).
local function rfindBytes(s: string, what: string, limit: number): number?
	local n, m = #s, #what
	if m == 1 then
		local b = sbyte(what)
		for i = limit + 1, 1, -1 do
			if sbyte(s, i) == b then
				return i - 1
			end
		end
		return nil
	end
	local p = sfind(sreverse(s), sreverse(what), n - limit - m + 1, true)
	if p then
		return n - p - m + 1
	end
	return nil
end

-- 1-based byte position of the last '/' or '\' (nil when none).
local function lastSeparator(s: string): number?
	return (sfind(s, "[/\\][^/\\]*$"))
end

local tostr = Variant.str1

---------------------------------------------------------------------------------------------
-- Length, slicing
---------------------------------------------------------------------------------------------
function Str.length(s: string): number
	return ulen(s) or #s
end

function Str.is_empty(s: string): boolean
	return s == ""
end

-- substr(from, len = -1)
function Str.substr(s: string, from: number, len: number?): string
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		local l = len
		if l == nil or l == -1 then
			l = n - from
		end
		if from < 0 or from >= n or l <= 0 then
			return ""
		end
		return ssub(s, from + 1, from + l)
	end
	local l = len
	if l == nil or l == -1 then
		l = cn - from
	end
	if from < 0 or from >= cn or l <= 0 then
		return ""
	end
	local b = uoffset(s, from + 1)
	if from + l >= cn then
		return ssub(s, b)
	end
	return ssub(s, b, uoffset(s, l + 1, b) - 1)
end

function Str.left(s: string, len: number): string
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		if len < 0 then
			len = n + len
		end
		if len <= 0 then
			return ""
		elseif len >= n then
			return s
		end
		return ssub(s, 1, len)
	end
	if len < 0 then
		len = cn + len
	end
	if len <= 0 then
		return ""
	elseif len >= cn then
		return s
	end
	return ssub(s, 1, uoffset(s, len + 1) - 1)
end

function Str.right(s: string, len: number): string
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		if len < 0 then
			len = n + len
		end
		if len <= 0 then
			return ""
		elseif len >= n then
			return s
		end
		return ssub(s, n - len + 1)
	end
	if len < 0 then
		len = cn + len
	end
	if len <= 0 then
		return ""
	elseif len >= cn then
		return s
	end
	return ssub(s, uoffset(s, -len))
end

-- Unicode code point at index `at` (0 when out of range, where Godot reports an error).
function Str.unicode_at(s: string, at: number): number
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		if at < 0 or at >= n then
			return 0
		end
		return sbyte(s, at + 1)
	end
	if at < 0 or at >= cn then
		return 0
	end
	return ucodepoint(s, uoffset(s, at + 1))
end

---------------------------------------------------------------------------------------------
-- Searching
---------------------------------------------------------------------------------------------
-- find(what, from = 0): index of the first occurrence at or after `from`, -1 if none.
-- An empty `what` or a negative `from` never matches.
function Str.find(s: string, what: string, from: number?): number
	local f = from or 0
	if f < 0 or what == "" then
		return -1
	end
	local cn = ulen(s)
	if cn == nil or cn == #s then
		local p = sfind(s, what, f + 1, true)
		if p then
			return p - 1
		end
		return -1
	end
	if f >= cn then
		return -1
	end
	local b = f == 0 and 1 or uoffset(s, f + 1)
	local p = sfind(s, what, b, true)
	if not p then
		return -1
	end
	return f + ulen(s, b, p - 1)
end

function Str.findn(s: string, what: string, from: number?): number
	return Str.find(toLower(s), toLower(what), from)
end

-- rfind(what, from = -1): index of the last occurrence starting at or before `from`
-- (anywhere when `from` is negative), -1 if none.
function Str.rfind(s: string, what: string, from: number?): number
	local n, m = #s, #what
	if m == 0 or m > n then
		return -1
	end
	local limit = n - m
	local cn = ulen(s)
	if cn == nil or cn == n then
		if from ~= nil and from >= 0 and from < limit then
			limit = from
		end
		return rfindBytes(s, what, limit) or -1
	end
	if from ~= nil and from >= 0 and from < cn then
		local fb = uoffset(s, from + 1) - 1
		if fb < limit then
			limit = fb
		end
	end
	local r = rfindBytes(s, what, limit)
	if not r then
		return -1
	end
	return ulen(s, 1, r)
end

function Str.rfindn(s: string, what: string, from: number?): number
	return Str.rfind(toLower(s), toLower(what), from)
end

-- NOTE: like Godot, "abc".contains("") is false.
function Str.contains(s: string, what: string): boolean
	return what ~= "" and sfind(s, what, 1, true) ~= nil
end

function Str.containsn(s: string, what: string): boolean
	return what ~= "" and sfind(toLower(s), toLower(what), 1, true) ~= nil
end

function Str.begins_with(s: string, text: string): boolean
	return ssub(s, 1, #text) == text
end

function Str.ends_with(s: string, text: string): boolean
	return text == "" or ssub(s, -#text) == text
end

local function isSubsequence(s: string, text: string, fold: boolean): boolean
	if s == "" then
		return true
	end
	local a, na = codepoints(s)
	local b, nb = codepoints(text)
	if na > nb then
		return false
	end
	local i = 1
	for j = 1, nb do
		local x, y = a[i], b[j]
		if fold then
			x = lowerCp[x] or x
			y = lowerCp[y] or y
		end
		if x == y then
			i += 1
			if i > na then
				return true
			end
		end
	end
	return false
end

function Str.is_subsequence_of(s: string, text: string): boolean
	return isSubsequence(s, text, false)
end

function Str.is_subsequence_ofn(s: string, text: string): boolean
	return isSubsequence(s, text, true)
end

local function countImpl(s: string, what: string, from: number?, to: number?): number
	if what == "" then
		return 0
	end
	local f, t = from or 0, to or 0
	local len = Str.length(s)
	if len < Str.length(what) or f < 0 or t < 0 then
		return 0
	end
	if t == 0 then
		t = len
	elseif f >= t then
		return 0
	end
	if not (f == 0 and t == len) then
		s = Str.substr(s, f, t - f)
	end
	return countPlain(s, what)
end

-- count(what, from = 0, to = 0): non-overlapping occurrences between `from` and `to`
-- (`to` == 0 means the end of the string).
function Str.count(s: string, what: string, from: number?, to: number?): number
	return countImpl(s, what, from, to)
end

function Str.countn(s: string, what: string, from: number?, to: number?): number
	return countImpl(toLower(s), toLower(what), from, to)
end

-- Glob matching: `*` matches any run of characters, `?` any single character except '.'.
local function wildcard(p, np: number, s, ns: number, get, fold: boolean): boolean
	local pi, si = 1, 1
	local star, mark = 0, 0
	while si <= ns do
		local pc = pi <= np and get(p, pi) or nil
		local sc = get(s, si)
		local ok
		if pc == 42 then -- '*'
			star = pi
			mark = si
			pi += 1
			continue
		elseif pc == 63 then -- '?'
			ok = sc ~= 46
		elseif pc == nil then
			ok = false
		elseif fold then
			ok = (upperCp[pc] or pc) == (upperCp[sc] or sc)
		else
			ok = pc == sc
		end
		if ok then
			pi += 1
			si += 1
		elseif star ~= 0 then
			pi = star + 1
			mark += 1
			si = mark
		else
			return false
		end
	end
	while pi <= np and get(p, pi) == 42 do
		pi += 1
	end
	return pi > np
end

local function listGet(t, i: number)
	return t[i]
end

local function isByteString(s: string): boolean
	local cn = ulen(s)
	return cn == nil or cn == #s
end

local function matchImpl(s: string, expr: string, fold: boolean): boolean
	if expr == "" or s == "" then
		return false
	end
	if isByteString(s) and isByteString(expr) then
		return wildcard(expr, #expr, s, #s, sbyte, fold)
	end
	local p, np = codepoints(expr)
	local t, nt = codepoints(s)
	return wildcard(p, np, t, nt, listGet, fold)
end

function Str.match(s: string, expr: string): boolean
	return matchImpl(s, expr, false)
end

function Str.matchn(s: string, expr: string): boolean
	return matchImpl(s, expr, true)
end

---------------------------------------------------------------------------------------------
-- Editing
---------------------------------------------------------------------------------------------
function Str.replace(s: string, what: string, forwhat: string): string
	if what == "" or s == "" then
		return s
	end
	return replacePlain(s, what, forwhat)
end

function Str.replacen(s: string, what: string, forwhat: string): string
	if what == "" or s == "" then
		return s
	end
	local ls, lw = toLower(s), toLower(what)
	local p = sfind(ls, lw, 1, true)
	if not p then
		return s
	end
	local lm = #lw
	local parts, n = {}, 0
	if isByteString(s) then
		-- lower-casing kept every byte offset
		local last = 1
		repeat
			parts[n + 1] = ssub(s, last, p - 1)
			parts[n + 2] = forwhat
			n += 2
			last = p + lm
			p = sfind(ls, lw, last, true)
		until not p
		parts[n + 1] = ssub(s, last)
		return concat(parts)
	end
	-- Case mapping is 1:1 in code points but not in bytes: walk both strings in step.
	local wn = ulen(lw)
	local lpos, spos = 1, 1
	repeat
		local sb = uoffset(s, ulen(ls, lpos, p - 1) + 1, spos)
		parts[n + 1] = ssub(s, spos, sb - 1)
		parts[n + 2] = forwhat
		n += 2
		spos = uoffset(s, wn + 1, sb)
		lpos = p + lm
		p = sfind(ls, lw, lpos, true)
	until not p
	parts[n + 1] = ssub(s, spos)
	return concat(parts)
end

-- replace_char(key, with): both are code points (4.5).
function Str.replace_char(s: string, key: number, with: number): string
	if key == 0 or with == 0 or s == "" then
		return s
	end
	return replacePlain(s, encodeCp(key), encodeCp(with))
end

-- replace_chars(keys, with): every character contained in `keys` is replaced by the code
-- point `with` (4.5).
function Str.replace_chars(s: string, keys: string, with: number): string
	if keys == "" or with == 0 or s == "" then
		return s
	end
	local w = encodeCp(with)
	return (sgsub(s, CHAR_PATTERN, function(c)
		if sfind(keys, c, 1, true) then
			return w
		end
		return nil
	end))
end

function Str.remove_char(s: string, what: number): string
	if what == 0 or s == "" then
		return s
	end
	return replacePlain(s, encodeCp(what), "")
end

function Str.remove_chars(s: string, chars: string): string
	if chars == "" or s == "" then
		return s
	end
	return (sgsub(s, CHAR_PATTERN, function(c)
		if sfind(chars, c, 1, true) then
			return ""
		end
		return nil
	end))
end

function Str.insert(s: string, position: number, what: string): string
	if what == "" or position < 0 then
		return s
	end
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		if position >= n then
			return s .. what
		end
		return ssub(s, 1, position) .. what .. ssub(s, position + 1)
	end
	if position >= cn then
		return s .. what
	end
	local b = uoffset(s, position + 1)
	return ssub(s, 1, b - 1) .. what .. ssub(s, b)
end

-- erase(position, chars = 1): returns a new string (Godot 4.x).
function Str.erase(s: string, position: number, chars: number?): string
	local c = chars or 1
	if position < 0 or c < 0 then
		return ""
	end
	return Str.left(s, position) .. Str.substr(s, position + c)
end

function Str.reverse(s: string): string
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		return sreverse(s)
	end
	local parts = table.create(cn)
	local i = cn
	for c in sgmatch(s, CHAR_PATTERN) do
		parts[i] = c
		i -= 1
	end
	return concat(parts)
end

Str["repeat"] = function(s: string, count: number): string
	if count <= 0 then
		return ""
	end
	return srep(s, count)
end

function Str.to_upper(s: string): string
	return toUpper(s)
end

function Str.to_lower(s: string): string
	return toLower(s)
end

-- Splits camelCase / PascalCase / digit boundaries with spaces, turns whitespace, '_' and
-- hyphens into spaces and lower-cases everything (String::_separate_compound_words).
local function separateCompoundWords(s: string): string
	if s == "" then
		return s
	end
	local cps, n = codepoints(s)
	local out = table.create(n + 8)
	local on = 1
	local first = cps[1]
	out[1] = first
	local prevUpper, prevLower = isUpperCp(first), isLowerCp(first)
	local prevDigit = first >= 48 and first <= 57
	for i = 2, n do
		local c = cps[i]
		local currUpper, currLower = isUpperCp(c), isLowerCp(c)
		local currDigit = c >= 48 and c <= 57
		local nextLower = i < n and isLowerCp(cps[i + 1])
		if
			(prevLower and currUpper) -- aA
			or ((prevUpper or prevDigit) and currUpper and nextLower) -- AAa, 2Aa
			or (prevDigit and currLower and nextLower) -- 2aa
			or ((prevUpper or prevLower) and currDigit) -- A2, a2
		then
			on += 1
			out[on] = 32
		end
		on += 1
		out[on] = c
		prevUpper, prevLower, prevDigit = currUpper, currLower, currDigit
	end
	for i = 1, on do
		local c = out[i]
		if c == 95 or c == 45 or c == 0x2010 or c == 0x2011 or isWhitespaceCp(c) then
			out[i] = 32
		else
			out[i] = lowerCp[c] or c
		end
	end
	return encode(out, on)
end

local FIRST_CHAR = "^" .. CHAR_PATTERN

local function upperFirst(word: string): string
	return (sgsub(word, FIRST_CHAR, upperCh, 1))
end

function Str.capitalize(s: string): string
	local parts, n = {}, 0
	for word in sgmatch(Str.strip_edges(separateCompoundWords(s)), "[^ ]+") do
		n += 1
		parts[n] = upperFirst(word)
	end
	return concat(parts, " ")
end

function Str.to_camel_case(s: string): string
	local parts, n = {}, 0
	for word in sgmatch(Str.strip_edges(separateCompoundWords(s)), "[^ ]+") do
		n += 1
		if n == 1 then
			parts[n] = (sgsub(word, FIRST_CHAR, lowerCh, 1))
		else
			parts[n] = upperFirst(word)
		end
	end
	return concat(parts)
end

function Str.to_pascal_case(s: string): string
	local parts, n = {}, 0
	for word in sgmatch(Str.strip_edges(separateCompoundWords(s)), "[^ ]+") do
		n += 1
		parts[n] = upperFirst(word)
	end
	return concat(parts)
end

function Str.to_snake_case(s: string): string
	return (sgsub(separateCompoundWords(s), " ", "_"))
end

function Str.to_kebab_case(s: string): string
	return (sgsub(separateCompoundWords(s), " ", "-"))
end

---------------------------------------------------------------------------------------------
-- Stripping / padding
---------------------------------------------------------------------------------------------
-- strip_edges(left = true, right = true): removes characters with a code <= 32.
function Str.strip_edges(s: string, left: boolean?, right: boolean?): string
	local n = #s
	local b, e = 1, n
	if left ~= false then
		local p = sfind(s, "[^%z\1-\32]")
		if not p then
			return ""
		end
		b = p
	end
	if right ~= false then
		while e >= b and sbyte(s, e) <= 32 do
			e -= 1
		end
	end
	if b == 1 and e == n then
		return s
	end
	return ssub(s, b, e)
end

-- Removes every character with a code < 32 (space is kept).
function Str.strip_escapes(s: string): string
	return (sgsub(s, "[%z\1-\31]", ""))
end

function Str.lstrip(s: string, chars: string): string
	local n = #s
	local i = 1
	while i <= n do
		local j = i
		if sbyte(s, i) >= 0xC0 then
			-- multi-byte character: extend over its continuation bytes
			while j < n do
				local c = sbyte(s, j + 1)
				if c < 0x80 or c >= 0xC0 then
					break
				end
				j += 1
			end
		end
		if not sfind(chars, ssub(s, i, j), 1, true) then
			break
		end
		i = j + 1
	end
	if i == 1 then
		return s
	end
	return ssub(s, i)
end

function Str.rstrip(s: string, chars: string): string
	local n = #s
	local e = n
	while e >= 1 do
		local b = e
		-- step back to the first byte of the character ending at `e`
		while b > 1 do
			local c = sbyte(s, b)
			if c < 0x80 or c >= 0xC0 then
				break
			end
			b -= 1
		end
		if not sfind(chars, ssub(s, b, e), 1, true) then
			break
		end
		e = b - 1
	end
	if e == n then
		return s
	end
	return ssub(s, 1, e)
end

function Str.trim_prefix(s: string, prefix: string): string
	local m = #prefix
	if m > 0 and ssub(s, 1, m) == prefix then
		return ssub(s, m + 1)
	end
	return s
end

function Str.trim_suffix(s: string, suffix: string): string
	local m = #suffix
	if m > 0 and ssub(s, -m) == suffix then
		return ssub(s, 1, #s - m)
	end
	return s
end

-- repeat(count): the string `count` times over ("repeat" is a Luau keyword: scripts reach
-- this as Str["repeat"]).
Str["repeat"] = function(s: string, count: number): string
	if count <= 0 then
		return ""
	end
	return string.rep(s, count)
end

function Str.lpad(s: string, minLength: number, character: string?): string
	local padding = minLength - Str.length(s)
	if padding > 0 then
		return srep(character or " ", padding) .. s
	end
	return s
end

function Str.rpad(s: string, minLength: number, character: string?): string
	local padding = minLength - Str.length(s)
	if padding > 0 then
		return s .. srep(character or " ", padding)
	end
	return s
end

-- Formats the number in the string to have exactly `digits` decimals.
function Str.pad_decimals(s: string, digits: number): string
	local c = Str.find(s, ".")
	if c == -1 then
		if digits <= 0 then
			return s
		end
		s ..= "."
		c = Str.length(s) - 1
	elseif digits <= 0 then
		return Str.substr(s, 0, c)
	end
	local len = Str.length(s)
	if len - (c + 1) > digits then
		return Str.substr(s, 0, c + digits + 1)
	end
	return s .. srep("0", digits - len + (c + 1))
end

-- Left-pads the integer part of the number in the string with zeros up to `digits` digits.
function Str.pad_zeros(s: string, digits: number): string
	local stop = Str.find(s, ".")
	if stop == -1 then
		stop = Str.length(s)
	end
	if stop == 0 then
		return s
	end
	local head = Str.left(s, stop)
	local p = sfind(head, "%d")
	local begin = p and cpIndex(head, p) or stop
	local zeros = digits - (stop - begin)
	if zeros <= 0 then
		return s
	end
	return Str.insert(s, begin, srep("0", zeros))
end

-- Removes the indentation shared with the first non-empty line.
function Str.dedent(s: string): string
	local parts, pn = {}, 0
	local indent = ""
	local hasIndent, hasText = false, false
	local lineStart, indentStop = 1, -1
	for i = 1, #s do
		local c = sbyte(s, i)
		if c == 10 then
			if hasText then
				pn += 1
				parts[pn] = ssub(s, indentStop, i - 1)
			end
			pn += 1
			parts[pn] = "\n"
			hasText = false
			lineStart = i + 1
			indentStop = -1
		elseif not hasText then
			if c > 32 then
				hasText = true
				if not hasIndent then
					hasIndent = true
					indent = ssub(s, lineStart, i - 1)
					indentStop = i
				end
			end
			if hasIndent and indentStop < 0 then
				local j = i - lineStart
				if j >= #indent or c ~= sbyte(indent, j + 1) then
					indentStop = i
				end
			end
		end
	end
	if hasText then
		pn += 1
		parts[pn] = ssub(s, indentStop)
	end
	return concat(parts)
end

-- Prefixes every non-empty line with `prefix`.
function Str.indent(s: string, prefix: string): string
	local parts, pn = {}, 0
	local lineStart = 1
	while true do
		local nl = sfind(s, "\n", lineStart, true)
		if not nl then
			break
		end
		if nl == lineStart then
			pn += 1
			parts[pn] = "\n"
		else
			parts[pn + 1] = prefix
			parts[pn + 2] = ssub(s, lineStart, nl)
			pn += 2
		end
		lineStart = nl + 1
	end
	if lineStart ~= #s + 1 then
		parts[pn + 1] = prefix
		parts[pn + 2] = ssub(s, lineStart)
	end
	return concat(parts)
end

---------------------------------------------------------------------------------------------
-- Splitting / joining
---------------------------------------------------------------------------------------------
-- split(delimiter = "", allow_empty = true, maxsplit = 0) -> PackedStringArray
function Str.split(s: string, delimiter: string?, allowEmpty: boolean?, maxsplit: number?)
	local delim = delimiter or ""
	local keepEmpty = allowEmpty ~= false
	local max = maxsplit or 0
	local out, n = {}, 0
	if s == "" then
		if keepEmpty then
			out[0] = ""
			n = 1
		end
		return newArray(out, n)
	end
	local len = #s
	if delim == "" then
		-- one entry per character
		if isByteString(s) then
			for i = 1, len do
				if max > 0 and n == max then
					out[n] = ssub(s, i)
					n += 1
					break
				end
				out[n] = ssub(s, i, i)
				n += 1
			end
		else
			local pos = 1
			while pos <= len do
				if max > 0 and n == max then
					out[n] = ssub(s, pos)
					n += 1
					break
				end
				local nextPos = uoffset(s, 2, pos)
				out[n] = ssub(s, pos, nextPos - 1)
				n += 1
				pos = nextPos
			end
		end
		return newArray(out, n)
	end
	local m = #delim
	local from = 1
	while true do
		local e = sfind(s, delim, from, true) or (len + 1)
		if keepEmpty or e > from then
			if max > 0 and n == max then
				out[n] = ssub(s, from)
				n += 1
				break
			end
			out[n] = ssub(s, from, e - 1)
			n += 1
		end
		if e > len then
			break
		end
		from = e + m
	end
	return newArray(out, n)
end

-- rsplit(delimiter = "", allow_empty = true, maxsplit = 0): like split() but splits from the
-- right, which matters for `maxsplit` and for overlapping delimiters.
function Str.rsplit(s: string, delimiter: string?, allowEmpty: boolean?, maxsplit: number?)
	local delim = delimiter or ""
	local keepEmpty = allowEmpty ~= false
	local max = maxsplit or 0
	local len, m = #s, #delim
	local rev, n = {}, 0 -- pieces from right to left (1-based)
	local remaining = len
	local rs, rd
	local bytes = m == 0 and isByteString(s)
	while true do
		if remaining < m or (max > 0 and max == n) then
			if keepEmpty or remaining > 0 then
				n += 1
				rev[n] = ssub(s, 1, remaining)
			end
			break
		end
		local leftEdge -- 0-based byte offset of the delimiter (or of the last character)
		if m == 0 then
			if remaining == 0 then
				leftEdge = -1
			elseif bytes then
				leftEdge = remaining - 1
			else
				leftEdge = uoffset(s, -1, remaining + 1) - 1
			end
			if leftEdge == 0 then
				leftEdge = -1
			end
		elseif m == 1 then
			leftEdge = rfindBytes(s, delim, remaining - 1) or -1
		else
			if not rs then
				rs, rd = sreverse(s), sreverse(delim)
			end
			local p = sfind(rs, rd, len - remaining + 1, true)
			leftEdge = p and (len - p - m + 1) or -1
		end
		if leftEdge < 0 then
			n += 1
			rev[n] = ssub(s, 1, remaining)
			break
		end
		local start = leftEdge + m
		if keepEmpty or start < remaining then
			n += 1
			rev[n] = ssub(s, start + 1, remaining)
		end
		remaining = leftEdge
	end
	local out = {}
	for i = 1, n do
		out[n - i] = rev[i]
	end
	return newArray(out, n)
end

-- split_floats(delimiter, allow_empty = true) -> PackedFloat64Array
function Str.split_floats(s: string, delimiter: string, allowEmpty: boolean?)
	local keepEmpty = allowEmpty ~= false
	local out, n = {}, 0
	local len, m = #s, #delimiter
	local from = 1
	while true do
		local e = (m > 0 and sfind(s, delimiter, from, true)) or (len + 1)
		if keepEmpty or e > from then
			out[n] = Str.to_float(ssub(s, from, e - 1))
			n += 1
		end
		if e > len then
			break
		end
		from = e + m
	end
	return newArray(out, n)
end

-- NOTE: when the delimiter does not occur at all the whole string is returned for ANY slice
-- index, like Godot.
function Str.get_slice(s: string, delimiter: string, slice: number): string
	if s == "" or delimiter == "" or slice < 0 then
		return ""
	end
	local p = sfind(s, delimiter, 1, true)
	if not p then
		return s
	end
	local m = #delimiter
	local from, i = 1, 0
	while true do
		if i == slice then
			return ssub(s, from, (p or (#s + 1)) - 1)
		end
		if not p then
			return ""
		end
		from = p + m
		i += 1
		p = sfind(s, delimiter, from, true)
	end
end

-- get_slicec(delimiter, slice): `delimiter` is a code point.
function Str.get_slicec(s: string, delimiter: number, slice: number): string
	if s == "" or slice < 0 then
		return ""
	end
	local d = encodeCp(delimiter)
	local m = #d
	local from, i = 1, 0
	while true do
		local p = sfind(s, d, from, true)
		if i == slice then
			return ssub(s, from, (p or (#s + 1)) - 1)
		end
		if not p then
			return ""
		end
		from = p + m
		i += 1
	end
end

function Str.get_slice_count(s: string, delimiter: string): number
	if s == "" or delimiter == "" then
		return 0
	end
	return countPlain(s, delimiter) + 1
end

-- separator.join(parts): `parts` is an Array (or a plain 1-based Lua list).
function Str.join(separator: string, parts): string
	local n = parts.n
	local list
	if n == nil then
		n = #parts
		list = table.create(n)
		for i = 1, n do
			local v = parts[i]
			list[i] = type(v) == "string" and v or tostr(v)
		end
	else
		list = table.create(n)
		for i = 1, n do
			local v = parts[i - 1]
			list[i] = type(v) == "string" and v or tostr(v)
		end
	end
	return concat(list, separator)
end

-- format(values, placeholder = "{_}"): `values` is an Array (positional values or
-- [key, value] pairs) or a Dictionary. Replacements are applied one after the other, so a
-- value that contains a later placeholder gets substituted too (as in Godot).
function Str.format(s: string, values, placeholder: string?): string
	local ph = placeholder or "{_}"
	local mt = getmetatable(values)
	if mt == Array then
		local indexed = sfind(ph, "_", 1, true) ~= nil
		for i = 0, values.n - 1 do
			local v = values[i]
			if getmetatable(v) == Array then
				if v.n == 2 then
					s = Str.replace(s, replacePlain(ph, "_", tostr(v[0])), tostr(v[1]))
				end
			elseif indexed then
				s = Str.replace(s, replacePlain(ph, "_", sfmt("%d", i)), tostr(v))
			else
				s = replaceFirst(s, ph, tostr(v))
			end
		end
	elseif mt == Dictionary then
		local get = Dictionary.rawget
		local keys = Dictionary.rawkeys(values)
		local u = sfind(ph, "_", 1, true)
		if u and not sfind(ph, "_", u + 1, true) then
			local pre = ssub(ph, 1, u - 1)
			local suf = ssub(ph, u + 1)
			local preLen, sufLen = #pre, #suf
			if preLen > 0 and not sfind(s, pre, 1, true) then
				return s
			end
			if sufLen > 0 and not sfind(s, suf, 1, true) then
				return s
			end
			-- Fast path for large dictionaries (e.g. Lang.data): scan the short string
			-- for actual placeholder tokens before touching dictionary entries.
			if #keys > 16 and preLen > 0 and sufLen > 0 then
				local found = {}
				local pos = 1
				while true do
					local a = sfind(s, pre, pos, true)
					if not a then
						break
					end
					local b = sfind(s, suf, a + preLen, true)
					if not b then
						break
					end
					local name = ssub(s, a + preLen, b - 1)
					if get(values, name) ~= nil then
						found[name] = name
					else
						local num = tonumber(name)
						if num ~= nil and get(values, num) ~= nil then
							found[name] = num
						end
					end
					pos = a + preLen
				end
				local singleName, singleKey = next(found)
				if singleName ~= nil and next(found, singleName) == nil then
					local repl = tostr(get(values, singleKey))
					if not sfind(repl, pre, 1, true) then
						return replacePlain(s, pre .. singleName .. suf, repl)
					end
				end
			end
			for _, k in keys do
				local tok = pre .. tostr(k) .. suf
				if sfind(s, tok, 1, true) then
					s = replacePlain(s, tok, tostr(get(values, k)))
					if preLen > 0 and not sfind(s, pre, 1, true) then
						break
					end
				end
			end
		else
			for _, k in keys do
				local tok = replacePlain(ph, "_", tostr(k))
				if tok == "" or sfind(s, tok, 1, true) then
					s = Str.replace(s, tok, tostr(get(values, k)))
				end
			end
		end
	end
	return s
end

function Str.bigrams(s: string)
	local out, n = {}, 0
	if isByteString(s) then
		for i = 1, #s - 1 do
			out[n] = ssub(s, i, i + 1)
			n += 1
		end
	else
		local prev
		for c in sgmatch(s, CHAR_PATTERN) do
			if prev then
				out[n] = prev .. c
				n += 1
			end
			prev = c
		end
	end
	return newArray(out, n)
end

---------------------------------------------------------------------------------------------
-- Numbers
---------------------------------------------------------------------------------------------
-- Collects every digit found before the first '.', ignoring any other character; a '-' met
-- before the first non-zero digit flips the sign ("12abc" -> 12, "a1b2" -> 12, "abc" -> 0).
function Str.to_int(s: string): number
	if #s <= 15 and sfind(s, "^%d+$") then
		return tonumber(s) :: number
	end
	local dot = sfind(s, ".", 1, true)
	local stop = dot and dot - 1 or #s
	local integer, positive = 0, true
	for i = 1, stop do
		local c = sbyte(s, i)
		if c >= 48 and c <= 57 then
			integer = integer * 10 + (c - 48)
		elseif c == 45 and integer == 0 then
			positive = not positive
		end
	end
	if integer == 0 then
		return 0
	elseif integer > INT64_MAX then
		integer = INT64_MAX
	end
	return positive and integer or -integer
end

-- Godot's built_in_strtod keeps the first 18 mantissa digits, including
-- leading zeros, in two groups of at most nine. It scales the result only
-- after parsing a complete exponent (or when there is no exponent marker).
local POW10 = { 10, 100, 1e4, 1e8, 1e16, 1e32, 1e64, 1e128, 1e256 }

function Str.to_float(s: string): number
	local _, stop, sign, whole, frac = sfind(s, "^[ \t\n]*([+-]?)(%d*)%.?(%d*)")
	local digits = ssub(whole, 1, 18) .. ssub(frac, 1, math.max(0, 18 - #whole))
	local n = #digits
	if n == 0 then
		return if sign == "-" then -0.0 else 0
	end
	local v
	if n > 9 then
		v = tonumber(ssub(digits, 1, n - 9)) * 1e9 + tonumber(ssub(digits, n - 8))
	else
		v = tonumber(digits)
	end
	if sign == "-" then
		v = -v
	end
	local exponent = #whole - n
	local marker = sbyte(s, stop + 1)
	if marker == 69 or marker == 101 then
		local e = smatch(s, "^[+-]?%d+", stop + 2)
		if not e then
			return v
		end
		exponent += tonumber(e)
	end
	if exponent ~= 0 then
		local power, scale = math.min(abs(exponent), 511), 1
		local i = 1
		while power ~= 0 do
			if band(power, 1) ~= 0 then
				scale *= POW10[i]
			end
			power = rshift(power, 1)
			i += 1
		end
		return if exponent < 0 then v / scale else v * scale
	end
	return v
end

function Str.is_valid_int(s: string): boolean
	return sfind(s, "^[+-]?%d+$") ~= nil
end

function Str.is_valid_float(s: string): boolean
	local len = #s
	if len == 0 then
		return false
	end
	local from = 1
	local c0 = sbyte(s, 1)
	if c0 == 43 or c0 == 45 then
		from = 2
	end
	local exponentFound, periodFound, signFound = false, false, false
	local exponentValuesFound, numbersFound = false, false
	for i = from, len do
		local c = sbyte(s, i)
		if c >= 48 and c <= 57 then
			if exponentFound then
				exponentValuesFound = true
			else
				numbersFound = true
			end
		elseif numbersFound and not exponentFound and (c == 101 or c == 69) then
			exponentFound = true
		elseif not periodFound and not exponentFound and c == 46 then
			periodFound = true
		elseif (c == 45 or c == 43) and exponentFound and not exponentValuesFound and not signFound then
			signFound = true
		else
			return false
		end
	end
	return numbersFound
end

function Str.is_valid_hex_number(s: string, withPrefix: boolean?): boolean
	local len = #s
	if len == 0 then
		return false
	end
	local from = 1
	local c0 = sbyte(s, 1)
	if len ~= 1 and (c0 == 43 or c0 == 45) then
		from = 2
	end
	if withPrefix then
		if len < 3 or ssub(s, from, from + 1) ~= "0x" then
			return false
		end
		from += 2
	end
	if from == len + 1 then
		return false
	end
	return sfind(s, "^%x+$", from) ~= nil
end

function Str.is_valid_ascii_identifier(s: string): boolean
	return sfind(s, "^[A-Za-z_][A-Za-z0-9_]*$") ~= nil
end
Str.is_valid_identifier = Str.is_valid_ascii_identifier

-- Unicode 16.0 XID ranges from Godot 4.5 char_range.inc. Each pair is
-- (gap from the previous end + 1, inclusive span minus 1). Expand the
-- endpoints once, then binary-search without allocating per code point.
local function xidRanges(data)
	local start = 0
	for i = 1, #data, 2 do
		local lo = start + data[i]
		local hi = lo + data[i + 1]
		data[i], data[i + 1] = lo, hi
		start = hi + 1
	end
	return data
end

local XID_START = xidRanges({
	65,25, 4,0, 1,25, 47,0, 10,0, 4,0, 5,22, 1,30, 1,457, 4,11, 14,4, 7,0, 1,0, 129,4, 1,1, 3,2, 1,0,
	6,0, 1,2, 1,0, 1,19, 1,82, 1,138, 8,165, 1,37, 2,0, 6,40, 71,26, 4,3, 45,42, 35,1, 1,98, 1,0, 15,1,
	7,1, 10,2, 2,0, 16,0, 1,29, 29,88, 11,0, 24,32, 9,1, 4,0, 5,21, 4,0, 9,0, 3,0, 23,24, 7,10, 5,23,
	1,5, 17,41, 58,53, 3,0, 18,0, 7,9, 15,15, 4,7, 2,1, 2,21, 1,6, 1,0, 3,3, 3,0, 16,0, 13,1, 1,2,
	14,1, 10,0, 8,5, 4,1, 2,21, 1,6, 1,1, 1,1, 1,1, 31,3, 1,0, 19,2, 16,8, 1,2, 1,21, 1,6, 1,1,
	1,4, 3,0, 18,0, 15,1, 23,0, 11,7, 2,1, 2,21, 1,6, 1,1, 1,4, 3,0, 30,1, 1,2, 15,0, 17,0, 1,5,
	3,2, 1,3, 3,1, 1,0, 1,1, 3,1, 3,2, 3,11, 22,0, 52,7, 1,2, 1,22, 1,15, 3,0, 26,2, 2,0, 2,1,
	30,0, 4,7, 1,2, 1,22, 1,9, 1,4, 3,0, 31,1, 1,1, 15,1, 17,8, 1,2, 1,40, 2,0, 16,0, 5,2, 8,2,
	24,5, 5,17, 3,23, 1,8, 1,0, 2,6, 58,47, 1,0, 13,6, 58,1, 1,0, 1,4, 1,23, 1,0, 1,9, 1,0, 10,0,
	2,4, 1,0, 21,3, 32,0, 63,7, 1,35, 27,4, 115,42, 20,0, 16,5, 4,3, 3,0, 3,1, 7,2, 4,12, 12,0, 17,37,
	1,0, 5,0, 2,42, 1,332, 1,3, 2,6, 1,0, 1,3, 2,40, 1,3, 2,32, 1,3, 2,6, 1,0, 1,3, 2,14, 1,56,
	1,3, 2,66, 37,15, 16,85, 2,5, 3,619, 2,16, 1,25, 5,74, 3,10, 7,17, 13,18, 14,17, 14,12, 1,2, 15,51, 35,0,
	4,0, 67,88, 7,40, 1,0, 5,69, 10,30, 49,29, 2,4, 11,43, 4,25, 54,22, 9,52, 82,0, 93,46, 17,7, 54,29, 13,1,
	10,43, 26,35, 41,2, 10,35, 2,10, 5,42, 2,2, 41,3, 1,5, 1,1, 3,0, 5,191, 64,277, 2,5, 2,37, 2,5, 2,7,
	1,0, 1,0, 1,0, 1,30, 2,52, 1,6, 1,0, 3,2, 1,6, 3,3, 2,5, 4,12, 5,2, 1,6, 116,0, 13,0, 16,12,
	101,0, 4,0, 2,9, 1,0, 2,5, 6,0, 1,0, 1,0, 1,15, 2,3, 5,4, 4,0, 17,40, 2679,228, 6,3, 3,1, 12,37,
	1,0, 5,0, 2,55, 7,0, 16,22, 9,6, 1,6, 1,6, 1,6, 1,6, 1,6, 1,6, 1,6, 550,2, 25,8, 7,4, 2,4,
	4,85, 6,2, 1,89, 1,3, 5,42, 1,93, 17,31, 48,15, 512,6591, 64,22156, 67,45, 2,268, 3,15, 10,1, 20,46, 16,30, 2,79,
	39,8, 2,102, 2,66, 2,1, 1,0, 1,7, 21,15, 1,2, 1,3, 1,22, 29,51, 14,49, 62,5, 3,0, 1,1, 11,27, 10,22,
	25,28, 7,46, 28,0, 16,4, 1,9, 10,4, 1,40, 23,2, 1,7, 20,22, 3,0, 3,49, 1,0, 3,1, 2,4, 2,0, 1,0,
	24,2, 2,10, 7,2, 12,5, 2,5, 2,5, 9,6, 1,6, 1,42, 1,13, 6,114, 29,11171, 12,22, 4,48, 8452,365, 2,105, 38,6,
	12,4, 5,0, 1,9, 1,12, 1,4, 1,0, 1,1, 1,1, 1,107, 33,138, 6,217, 18,63, 2,53, 40,9, 119,0, 1,0, 3,0,
	1,0, 1,0, 1,0, 1,125, 36,25, 6,25, 11,55, 2,30, 3,5, 2,5, 2,5, 2,2, 35,11, 1,25, 1,18, 1,1, 1,14,
	2,13, 34,122, 69,52, 267,28, 3,48, 47,31, 13,29, 5,37, 10,29, 2,35, 4,7, 1,4, 42,157, 18,35, 4,35, 4,39, 8,51,
	12,10, 1,14, 1,6, 1,1, 1,10, 1,14, 1,6, 1,1, 3,51, 12,310, 9,21, 10,7, 24,5, 1,41, 1,8, 69,5, 2,0,
	1,43, 1,1, 3,0, 2,22, 10,22, 9,30, 65,18, 1,1, 10,21, 10,25, 70,55, 6,1, 64,0, 15,3, 1,2, 1,28, 42,28,
	3,28, 35,7, 1,27, 27,53, 10,21, 10,18, 13,17, 110,72, 55,50, 13,50, 13,35, 38,27, 9,22, 250,41, 6,1, 16,2, 59,28,
	10,0, 8,21, 42,17, 46,20, 27,22, 12,52, 57,1, 2,0, 13,44, 32,24, 26,35, 29,0, 2,0, 8,34, 3,0, 12,47, 14,3,
	21,0, 1,0, 35,17, 1,24, 19,1, 63,6, 1,0, 1,3, 1,14, 1,9, 7,46, 38,7, 2,1, 2,21, 1,6, 1,1, 1,4,
	3,0, 18,0, 12,4, 30,9, 1,0, 2,0, 1,37, 1,0, 25,0, 1,0, 44,52, 18,3, 20,2, 30,47, 20,1, 1,0, 184,46,
	41,3, 36,47, 20,0, 59,42, 13,0, 71,26, 37,6, 185,43, 116,63, 31,7, 2,0, 2,7, 1,1, 1,23, 15,0, 1,0, 94,7,
	2,38, 16,0, 1,0, 28,0, 10,39, 7,0, 21,0, 11,45, 19,0, 18,72, 199,32, 31,8, 1,36, 17,0, 49,29, 112,6, 1,1,
	1,37, 21,0, 25,5, 1,1, 1,31, 14,0, 327,18, 15,0, 1,12, 1,33, 124,0, 79,921, 102,110, 17,195, 2636,96, 15,1071, 17,5,
	25,3994, 5,582, 6841,29, 1762,568, 7,30, 17,78, 17,29, 18,47, 16,3, 31,20, 5,18, 432,44, 211,63, 128,74, 5,0, 66,12, 64,1,
	1,0, 28,6135, 8,1237, 41,9, 8935,3, 1,6, 1,1, 1,290, 15,0, 29,2, 2,0, 14,3, 8,395, 2308,106, 5,12, 3,8, 7,9,
	5990,84, 1,70, 1,1, 2,0, 2,1, 2,3, 1,11, 1,0, 1,6, 1,64, 1,3, 2,7, 1,6, 1,27, 1,3, 1,4, 1,0,
	3,6, 1,339, 2,24, 1,24, 1,30, 1,24, 1,30, 1,24, 1,30, 1,24, 1,30, 1,24, 1,7, 1844,30, 6,5, 261,61, 146,44,
	10,6, 16,0, 321,29, 18,43, 484,27, 228,29, 2,0, 495,6, 1,3, 1,1, 1,14, 1,196, 59,67, 7,0, 1204,3, 1,26, 1,1,
	1,0, 2,0, 1,9, 1,3, 1,0, 1,0, 6,0, 4,0, 1,0, 1,0, 1,2, 1,1, 1,0, 2,0, 1,0, 1,0, 1,0,
	1,0, 1,1, 1,0, 2,3, 1,6, 1,3, 1,3, 1,0, 1,9, 1,16, 5,2, 1,4, 1,16, 4420,42719, 32,4153, 6,221, 2,5761,
	14,7472, 15,621, 2466,541, 1506,4938, 5,4191,
})
local XID_CONTINUE_ONLY = xidRanges({
	48,9, 125,0, 584,111, 23,0, 251,4, 265,44, 1,0, 1,1, 1,1, 1,0, 72,10, 48,30, 6,0, 101,6, 2,5, 2,1, 1,3,
	2,9, 23,0, 30,26, 91,10, 15,9, 33,8, 9,0, 24,3, 1,8, 1,2, 1,4, 43,2, 59,8, 42,23, 1,32, 54,2, 1,17,
	1,6, 10,1, 2,9, 17,2, 56,0, 1,6, 2,1, 2,2, 9,0, 10,1, 2,9, 14,0, 2,2, 56,0, 1,4, 4,1, 2,2,
	3,0, 20,11, 3,0, 11,2, 56,0, 1,7, 1,2, 1,2, 20,1, 2,9, 10,5, 1,2, 56,0, 1,6, 2,1, 2,2, 7,2,
	10,1, 2,9, 18,0, 59,4, 3,2, 1,3, 9,0, 14,9, 16,4, 55,0, 1,6, 1,2, 1,3, 7,1, 11,1, 2,9, 17,2,
	56,0, 1,6, 1,2, 1,3, 7,1, 11,1, 2,9, 3,0, 12,3, 55,1, 1,6, 1,2, 1,3, 9,0, 10,1, 2,9, 17,2,
	70,0, 4,5, 1,0, 1,7, 6,9, 2,1, 61,0, 1,7, 12,7, 1,9, 87,0, 1,9, 11,6, 1,9, 62,1, 6,9, 11,0,
	1,0, 1,0, 4,1, 49,19, 1,1, 5,10, 1,35, 9,0, 100,19, 1,9, 12,3, 4,2, 1,2, 2,6, 3,3, 13,11, 1,14,
	703,2, 9,8, 928,3, 28,2, 29,1, 30,1, 64,31, 9,0, 2,9, 33,2, 1,10, 143,0, 118,11, 4,11, 10,9, 128,10, 60,4,
	57,9, 1,28, 2,10, 6,9, 22,13, 1,15, 49,4, 47,16, 11,9, 17,8, 12,2, 30,12, 2,9, 44,13, 48,19, 8,9, 6,9,
	118,2, 1,20, 4,0, 6,0, 2,2, 198,63, 524,1, 49,1, 19,0, 123,12, 4,0, 3,11, 3070,2, 141,0, 96,31, 554,5, 105,1,
	96,0, 29988,9, 69,0, 4,9, 32,1, 80,1, 272,0, 3,0, 4,0, 23,4, 4,0, 83,1, 50,17, 10,9, 6,17, 13,10, 28,7,
	25,12, 44,3, 47,13, 15,9, 11,0, 10,9, 47,13, 12,0, 8,1, 2,9, 33,2, 50,0, 1,2, 2,1, 5,1, 1,0, 41,4,
	5,1, 236,7, 1,1, 2,9, 20260,0, 737,15, 16,15, 3,1, 24,2, 192,9, 37,0, 37,0, 56,1, 605,0, 226,0, 149,4, 293,9,
	1367,2, 1,1, 5,3, 40,2, 4,0, 165,1, 573,3, 8,9, 6,9, 31,4, 317,1, 79,3, 70,10, 49,3, 122,2, 53,14, 31,10,
	2,1, 10,3, 45,10, 7,0, 45,9, 6,2, 36,13, 1,9, 5,1, 44,0, 12,2, 48,13, 8,3, 1,11, 82,11, 6,0, 2,0,
	157,11, 5,9, 6,3, 55,1, 1,6, 2,1, 2,2, 9,0, 10,1, 2,6, 3,4, 67,8, 1,0, 2,0, 1,3, 1,4, 1,0,
	14,1, 82,17, 9,9, 4,0, 81,19, 12,9, 213,6, 2,8, 27,1, 82,16, 15,9, 81,12, 8,9, 6,19, 57,14, 4,9, 242,14,
	165,9, 70,5, 1,1, 2,3, 1,0, 1,1, 12,9, 119,6, 2,6, 3,0, 28,9, 40,6, 1,3, 8,0, 9,10, 46,15, 342,9,
	53,7, 1,7, 16,9, 56,21, 1,13, 122,5, 3,0, 1,1, 1,6, 1,0, 8,9, 48,4, 1,1, 1,4, 8,9, 329,3, 9,1,
	1,0, 48,6, 3,4, 13,10, 5349,0, 6,14, 11464,27, 2342,9, 86,9, 38,4, 59,6, 25,9, 534,9, 469,0, 1,54, 7,3, 81,0,
	11,1, 19627,1, 4177,9, 518,45, 2,22, 542,4, 3,5, 8,7, 2,6, 30,3, 148,2, 1417,49, 512,54, 4,49, 8,0, 14,0, 22,4,
	1,14, 1360,6, 1,16, 2,6, 1,1, 1,4, 100,0, 160,6, 9,9, 356,0, 61,13, 498,13, 244,1, 1,9, 725,6, 109,6, 5,9,
	4758,9, 787718,239,
})

local function inRanges(cp, ranges): boolean
	local lo, hi = 0, #ranges / 2 - 1
	while lo <= hi do
		local mid = floor((lo + hi) / 2)
		if cp < ranges[2 * mid + 1] then
			hi = mid - 1
		elseif cp > ranges[2 * mid + 2] then
			lo = mid + 1
		else
			return true
		end
	end
	return false
end

function Str.is_valid_unicode_identifier(s: string): boolean
	local len = ulen(s)
	if not len then
		return false
	elseif len == #s then
		return Str.is_valid_ascii_identifier(s)
	end
	for i, cp in utf8.codes(s) do
		if not inRanges(cp, XID_START) and (i == 1 or not inRanges(cp, XID_CONTINUE_ONLY)) then
			return false
		end
	end
	return true
end

function Str.is_valid_html_color(s: string): boolean
	if ssub(s, 1, 1) == "#" then
		s = ssub(s, 2)
	end
	local len = #s
	if not (len == 3 or len == 4 or len == 6 or len == 8) then
		return false
	end
	return sfind(s, "^%x+$") ~= nil
end

-- Accepts an optional '-' and an optional "0x" prefix; returns 0 on any invalid character.
function Str.hex_to_int(s: string): number
	local len = #s
	if len == 0 then
		return 0
	end
	local i = 1
	local negative = sbyte(s, 1) == 45
	if negative then
		i = 2
	end
	if len > 2 and sbyte(s, i) == 48 and (sbyte(s, i + 1) == 120 or sbyte(s, i + 1) == 88) then
		i += 2
	end
	local value = 0
	for k = i, len do
		local c = sbyte(s, k)
		local d
		if c >= 48 and c <= 57 then
			d = c - 48
		elseif c >= 97 and c <= 102 then
			d = c - 87
		elseif c >= 65 and c <= 70 then
			d = c - 55
		else
			return 0
		end
		value = value * 16 + d
	end
	if value == 0 then
		return 0
	elseif value > INT64_MAX then
		value = INT64_MAX
	end
	return negative and -value or value
end

function Str.bin_to_int(s: string): number
	local len = #s
	if len == 0 then
		return 0
	end
	local i = 1
	local negative = sbyte(s, 1) == 45
	if negative then
		i = 2
	end
	if len > 2 and sbyte(s, i) == 48 and (sbyte(s, i + 1) == 98 or sbyte(s, i + 1) == 66) then
		i += 2
	end
	local value = 0
	for k = i, len do
		local c = sbyte(s, k)
		if c ~= 48 and c ~= 49 then
			return 0
		end
		value = value * 2 + (c - 48)
	end
	if value == 0 then
		return 0
	elseif value > INT64_MAX then
		value = INT64_MAX
	end
	return negative and -value or value
end

-- hex_decode() -> PackedByteArray (empty on malformed input)
function Str.hex_decode(s: string)
	local len = #s
	local out = {}
	if len % 2 ~= 0 or sfind(s, "%X") then
		return newArray(out, 0)
	end
	for i = 1, len, 2 do
		out[(i - 1) / 2] = tonumber(ssub(s, i, i + 1), 16)
	end
	return newArray(out, len / 2)
end

---------------------------------------------------------------------------------------------
-- Comparison
---------------------------------------------------------------------------------------------
-- Code point order equals UTF-8 byte order, so plain string comparison is exact.
function Str.casecmp_to(s: string, to: string): number
	if s == to then
		return 0
	elseif s < to then
		return -1
	end
	return 1
end

function Str.nocasecmp_to(s: string, to: string): number
	local a, b = toUpper(s), toUpper(to)
	if a == b then
		return 0
	elseif a < b then
		return -1
	end
	return 1
end

-- Port of naturalcasecmp_to_base(): `get(x, i)` reads the i-th code point (nil past the end).
local function naturalCmp(a, b, get, i: number, j: number, fold: boolean): number
	-- names starting with '.' sort first
	while true do
		local ca, cb = get(a, i) or 0, get(b, j) or 0
		if ca ~= 46 and cb ~= 46 then
			break
		end
		i += 1
		if ca ~= 46 then
			return 1
		end
		j += 1
		if cb ~= 46 then
			return -1
		end
		if (get(b, j) or 0) == 0 then
			return 1
		end
		if (get(a, i) or 0) == 0 then
			return -1
		end
	end
	while true do
		local ca = get(a, i) or 0
		if ca == 0 then
			break
		end
		local cb = get(b, j) or 0
		local aDigit = ca >= 48 and ca <= 57
		local bDigit = cb >= 48 and cb <= 57
		if cb == 0 then
			return 1
		elseif aDigit then
			if not bDigit then
				return -1
			end
			-- compare the two numbers: more significant digits wins, then digit by digit
			local as, bs = i, j
			while true do
				local c = get(a, i) or 0
				if c < 48 or c > 57 then
					break
				end
				i += 1
			end
			while true do
				local c = get(b, j) or 0
				if c < 48 or c > 57 then
					break
				end
				j += 1
			end
			while get(a, as) == 48 do
				as += 1
			end
			while get(b, bs) == 48 do
				bs += 1
			end
			local al, bl = i - as, j - bs
			if al < bl then
				return -1
			elseif al > bl then
				return 1
			end
			while as ~= i and bs ~= j do
				local x, y = get(a, as), get(b, bs)
				if x < y then
					return -1
				elseif x > y then
					return 1
				end
				as += 1
				bs += 1
			end
		elseif bDigit then
			return 1
		else
			if fold then
				ca = upperCp[ca] or ca
				cb = upperCp[cb] or cb
			end
			if ca < cb then
				return -1
			elseif ca > cb then
				return 1
			end
			i += 1
			j += 1
		end
	end
	if (get(b, j) or 0) ~= 0 then
		return -1
	end
	return 0
end

local function naturalCompare(s: string, to: string, fold: boolean, fileMode: boolean): number
	local a, b, get = s, to, sbyte
	if not (isByteString(s) and isByteString(to)) then
		a, b, get = codepoints(s), codepoints(to), listGet
	end
	local i, j = 1, 1
	if fileMode then
		-- leading '_' sorts before everything except '.'
		while true do
			local x, y = get(a, i) or 0, get(b, j) or 0
			if not ((x == 95 and y ~= 0) or (x ~= 0 and y == 95)) then
				break
			end
			if x ~= 95 then
				return x == 46 and -1 or 1
			elseif y ~= 95 then
				return y == 46 and 1 or -1
			end
			i += 1
			j += 1
		end
	end
	return naturalCmp(a, b, get, i, j, fold)
end

function Str.naturalcasecmp_to(s: string, to: string): number
	return naturalCompare(s, to, false, false)
end

function Str.naturalnocasecmp_to(s: string, to: string): number
	return naturalCompare(s, to, true, false)
end

function Str.filecasecmp_to(s: string, to: string): number
	return naturalCompare(s, to, false, true)
end

function Str.filenocasecmp_to(s: string, to: string): number
	return naturalCompare(s, to, true, true)
end

-- Sorensen-Dice coefficient over character bigrams (a 32-bit float in Godot, hence the
-- rounding through a vector component).
function Str.similarity(s: string, text: string): number
	if s == text then
		return 1
	end
	local a, na = codepoints(s)
	local b, nb = codepoints(text)
	if na < 2 or nb < 2 then
		return 0
	end
	local inter = 0
	for i = 1, na - 1 do
		local i0, i1 = a[i], a[i + 1]
		for j = 1, nb - 1 do
			if i0 == b[j] and i1 == b[j + 1] then
				inter += 1
				break
			end
		end
	end
	return vector.create((2 * inter) / (na - 1 + nb - 1), 0, 0).x
end

---------------------------------------------------------------------------------------------
-- Hashing
---------------------------------------------------------------------------------------------
-- Godot's String.hash(): 32-bit djb2 over the code points.
function Str.hash(s: string): number
	local h = 5381
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		for i = 1, n do
			h = (h * 33 + sbyte(s, i)) % 4294967296
		end
	else
		for _, cp in utf8.codes(s) do
			h = (h * 33 + cp) % 4294967296
		end
	end
	return h
end

-- Message padded to a multiple of 64 bytes with its bit length appended.
local function padMessage(s: string, bigEndian: boolean)
	local len = #s
	local total = len + 9
	total += (64 - total % 64) % 64
	local buf = buffer.create(total)
	buffer.writestring(buf, 0, s)
	buffer.writeu8(buf, len, 0x80)
	local lo = (len * 8) % 4294967296
	local hi = floor(len / 536870912)
	if bigEndian then
		buffer.writeu32(buf, total - 8, byteswap(hi))
		buffer.writeu32(buf, total - 4, byteswap(lo))
	else
		buffer.writeu32(buf, total - 8, lo)
		buffer.writeu32(buf, total - 4, hi)
	end
	return buf, total
end

local MD5_K = table.create(64)
for i = 1, 64 do
	MD5_K[i] = floor(abs(math.sin(i)) * 4294967296)
end
local MD5_S = {
	7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
	5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
	4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
	6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
}

-- Digests are returned as a list of 32-bit words in output byte order (big-endian words).
local function md5(s: string)
	local buf, total = padMessage(s, false)
	local readu32 = buffer.readu32
	local a0, b0, c0, d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
	local m = table.create(16)
	for off = 0, total - 1, 64 do
		for i = 0, 15 do
			m[i + 1] = readu32(buf, off + i * 4)
		end
		local a, b, c, d = a0, b0, c0, d0
		for i = 0, 63 do
			local f, g
			if i < 16 then
				f = bor(band(b, c), band(bnot(b), d))
				g = i
			elseif i < 32 then
				f = bor(band(d, b), band(bnot(d), c))
				g = (5 * i + 1) % 16
			elseif i < 48 then
				f = bxor(b, c, d)
				g = (3 * i + 5) % 16
			else
				f = bxor(c, bor(b, bnot(d)))
				g = (7 * i) % 16
			end
			f = (f + a + MD5_K[i + 1] + m[g + 1]) % 4294967296
			a = d
			d = c
			c = b
			b = (b + lrotate(f, MD5_S[i + 1])) % 4294967296
		end
		a0 = (a0 + a) % 4294967296
		b0 = (b0 + b) % 4294967296
		c0 = (c0 + c) % 4294967296
		d0 = (d0 + d) % 4294967296
	end
	return { byteswap(a0), byteswap(b0), byteswap(c0), byteswap(d0) }
end

local function sha1(s: string)
	local buf, total = padMessage(s, true)
	local readu32 = buffer.readu32
	local h0, h1, h2, h3, h4 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0
	local w = table.create(80)
	for off = 0, total - 1, 64 do
		for i = 0, 15 do
			w[i + 1] = byteswap(readu32(buf, off + i * 4))
		end
		for i = 17, 80 do
			w[i] = lrotate(bxor(w[i - 3], w[i - 8], w[i - 14], w[i - 16]), 1)
		end
		local a, b, c, d, e = h0, h1, h2, h3, h4
		for i = 1, 80 do
			local f, k
			if i <= 20 then
				f = bor(band(b, c), band(bnot(b), d))
				k = 0x5a827999
			elseif i <= 40 then
				f = bxor(b, c, d)
				k = 0x6ed9eba1
			elseif i <= 60 then
				f = bor(band(b, c), band(b, d), band(c, d))
				k = 0x8f1bbcdc
			else
				f = bxor(b, c, d)
				k = 0xca62c1d6
			end
			local temp = (lrotate(a, 5) + f + e + k + w[i]) % 4294967296
			e = d
			d = c
			c = lrotate(b, 30)
			b = a
			a = temp
		end
		h0 = (h0 + a) % 4294967296
		h1 = (h1 + b) % 4294967296
		h2 = (h2 + c) % 4294967296
		h3 = (h3 + d) % 4294967296
		h4 = (h4 + e) % 4294967296
	end
	return { h0, h1, h2, h3, h4 }
end

local SHA256_K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function sha256(s: string)
	local buf, total = padMessage(s, true)
	local readu32 = buffer.readu32
	local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
	local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
	local w = table.create(64)
	for off = 0, total - 1, 64 do
		for i = 0, 15 do
			w[i + 1] = byteswap(readu32(buf, off + i * 4))
		end
		for i = 17, 64 do
			local x, y = w[i - 15], w[i - 2]
			local s0 = bxor(rrotate(x, 7), rrotate(x, 18), rshift(x, 3))
			local s1 = bxor(rrotate(y, 17), rrotate(y, 19), rshift(y, 10))
			w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % 4294967296
		end
		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for i = 1, 64 do
			local s1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
			local ch = bxor(band(e, f), band(bnot(e), g))
			local t1 = h + s1 + ch + SHA256_K[i] + w[i]
			local s0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
			local maj = bxor(band(a, b), band(a, c), band(b, c))
			h = g
			g = f
			f = e
			e = (d + t1) % 4294967296
			d = c
			c = b
			b = a
			a = (t1 + s0 + maj) % 4294967296
		end
		h0 = (h0 + a) % 4294967296
		h1 = (h1 + b) % 4294967296
		h2 = (h2 + c) % 4294967296
		h3 = (h3 + d) % 4294967296
		h4 = (h4 + e) % 4294967296
		h5 = (h5 + f) % 4294967296
		h6 = (h6 + g) % 4294967296
		h7 = (h7 + h) % 4294967296
	end
	return { h0, h1, h2, h3, h4, h5, h6, h7 }
end

local function wordsToHex(words): string
	local parts = table.create(#words)
	for i, word in words do
		parts[i] = sfmt("%08x", word)
	end
	return concat(parts)
end

local function wordsToBytes(words)
	local out, n = {}, 0
	for _, word in words do
		out[n] = rshift(word, 24)
		out[n + 1] = band(rshift(word, 16), 0xFF)
		out[n + 2] = band(rshift(word, 8), 0xFF)
		out[n + 3] = band(word, 0xFF)
		n += 4
	end
	return newArray(out, n)
end

-- Hashes of the UTF-8 encoding of the string, as lower-case hexadecimal text ...
function Str.md5_text(s: string): string
	return wordsToHex(md5(s))
end

function Str.sha1_text(s: string): string
	return wordsToHex(sha1(s))
end

function Str.sha256_text(s: string): string
	return wordsToHex(sha256(s))
end

-- ... or as a PackedByteArray.
function Str.md5_buffer(s: string)
	return wordsToBytes(md5(s))
end

function Str.sha1_buffer(s: string)
	return wordsToBytes(sha1(s))
end

function Str.sha256_buffer(s: string)
	return wordsToBytes(sha256(s))
end

---------------------------------------------------------------------------------------------
-- Escaping
---------------------------------------------------------------------------------------------
local C_ESCAPES = {
	["\\"] = "\\\\", ["\a"] = "\\a", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r",
	["\t"] = "\\t", ["\v"] = "\\v", ["'"] = "\\'", ['"'] = '\\"',
}

function Str.c_escape(s: string): string
	return (sgsub(s, "[\\\a\b\f\n\r\t\v'\"]", C_ESCAPES))
end

-- Godot applies these replacements one after the other (so "\\\\n" becomes a backslash
-- followed by a newline); the same order is kept here.
local C_UNESCAPES = {
	{ "\\a", "\a" }, { "\\b", "\b" }, { "\\f", "\f" }, { "\\n", "\n" }, { "\\r", "\r" }, { "\\t", "\t" },
	{ "\\v", "\v" }, { "\\'", "'" }, { '\\"', '"' }, { "\\\\", "\\" },
}

function Str.c_unescape(s: string): string
	if not sfind(s, "\\", 1, true) then
		return s
	end
	for _, pair in C_UNESCAPES do
		s = replacePlain(s, pair[1], pair[2])
	end
	return s
end

local JSON_ESCAPES = {
	["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
	["\v"] = "\\v", ['"'] = '\\"',
}

function Str.json_escape(s: string): string
	return (sgsub(s, '[\\\b\f\n\r\t\v"]', JSON_ESCAPES))
end

local XML_ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" }
local XML_ESCAPES_QUOTES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ["'"] = "&apos;", ['"'] = "&quot;" }

-- xml_escape(escape_quotes = false)
function Str.xml_escape(s: string, escapeQuotes: boolean?): string
	if escapeQuotes then
		return (sgsub(s, "[&<>'\"]", XML_ESCAPES_QUOTES))
	end
	return (sgsub(s, "[&<>]", XML_ESCAPES))
end

local XML_ENTITIES = { gt = ">", lt = "<", amp = "&", quot = '"', apos = "'" }

-- Handles &lt; &gt; &amp; &quot; &apos; and numeric entities (&#65; &#x41;). Anything
-- malformed is left untouched.
function Str.xml_unescape(s: string): string
	if not sfind(s, "&", 1, true) then
		return s
	end
	return (sgsub(s, "&(#?)(%w*);", function(hash, body)
		if hash == "" then
			return XML_ENTITIES[body]
		end
		local code
		if sbyte(body, 1) == 120 then -- 'x'
			if #body > 1 and not sfind(body, "%X", 2) then
				code = tonumber(ssub(body, 2), 16)
			end
		elseif body ~= "" and not sfind(body, "%D") then
			code = tonumber(body)
		end
		-- must be non-zero and fit in 32 bits; values that are not valid code points
		-- (which Godot stores as is) become U+FFFD
		if code == nil or code == 0 or code > 0xFFFFFFFF then
			return nil
		end
		return encodeCp(code)
	end))
end

-- Percent-encodes every byte except A-Z a-z 0-9 '_' '.' '-' '~'.
function Str.uri_encode(s: string): string
	return (sgsub(s, "[^A-Za-z0-9_%.~%-]", function(c)
		return sfmt("%%%02X", sbyte(c))
	end))
end

-- URI escapes represent UTF-8 bytes. String::utf8 skips an initial BOM and
-- replaces malformed sequences. Most inputs need only one validation pass.
local function uriText(bytes: string): string
	if ssub(bytes, 1, 3) == "\239\187\191" then
		bytes = ssub(bytes, 4)
	end
	local _, bad = ulen(bytes)
	if not bad then
		return bytes
	end
	local out, start = {}, 1
	while bad do
		table.insert(out, ssub(bytes, start, bad - 1))
		table.insert(out, REPLACEMENT)
		local lead, second, third, fourth = sbyte(bytes, bad, bad + 3)
		start = bad + 1
		-- When a different character interrupts a valid prefix, replace
		-- the entire prefix. At end of input Godot replaces each byte.
		if lead >= 0xE0 and lead <= 0xF7 and third then
			local lo = if lead == 0xE0 then 0xA0 elseif lead == 0xF0 then 0x90 else 0x80
			local hi = if lead == 0xED then 0x9F elseif lead == 0xF4 then 0x8F else 0xBF
			if second >= lo and second <= hi then
				if third < 0x80 or third > 0xBF then
					start += 1
				elseif lead >= 0xF0 and fourth and (fourth < 0x80 or fourth > 0xBF) then
					start += 2
				end
			end
		end
		_, bad = ulen(bytes, start)
	end
	table.insert(out, ssub(bytes, start))
	return concat(out)
end

-- Port of Godot's decoder, quirks included: only upper-case hex digits are recognised and a
-- '%' followed by one valid and one invalid digit is dropped.
local function uriDecode(s: string, plusIsSpace: boolean): string
	if not sfind(s, "[%%+]") then
		return uriText(s)
	end
	local n = #s
	local parts, pn = {}, 0
	local i = 1
	while i <= n do
		local c = sbyte(s, i)
		if c == 37 and i + 2 <= n then
			local o1 = sbyte(s, i + 1)
			if (o1 >= 48 and o1 <= 57) or (o1 >= 65 and o1 <= 90) then
				local o2 = sbyte(s, i + 2)
				if (o2 >= 48 and o2 <= 57) or (o2 >= 65 and o2 <= 90) then
					-- strtol(): the longest valid hexadecimal prefix of the two characters
					local v = tonumber(ssub(s, i + 1, i + 2), 16) or tonumber(ssub(s, i + 1, i + 1), 16) or 0
					if v == 0 then
						break -- String::utf8 stops at the first NUL.
					end
					pn += 1
					parts[pn] = string.char(v)
					i += 2
				end
			else
				pn += 1
				parts[pn] = "%"
			end
		elseif c == 43 and plusIsSpace then
			pn += 1
			parts[pn] = " "
		else
			-- copy the run up to the next special character
			local stop = sfind(s, "[%%+]", i + 1) or (n + 1)
			pn += 1
			parts[pn] = ssub(s, i, stop - 1)
			i = stop - 1
		end
		i += 1
	end
	return uriText(concat(parts))
end

function Str.uri_decode(s: string): string
	return uriDecode(s, true)
end

-- Same as uri_decode() but '+' is kept as is.
function Str.uri_file_decode(s: string): string
	return uriDecode(s, false)
end

---------------------------------------------------------------------------------------------
-- Paths
---------------------------------------------------------------------------------------------
function Str.get_file(s: string): string
	return smatch(s, "[^/\\]*$") :: string
end

function Str.get_extension(s: string): string
	return smatch(s, "%.([^%./\\]*)$") or ""
end

function Str.get_basename(s: string): string
	local p = sfind(s, "%.[^%./\\]*$")
	if p then
		return ssub(s, 1, p - 1)
	end
	return s
end

function Str.get_base_dir(s: string): string
	local stop = 0 -- length of the "root" part (scheme, drive, share or leading slash)
	local p = sfind(s, "://", 1, true)
	if p then
		stop = p + 2
	end
	if stop == 0 then
		p = sfind(s, ":/", 1, true) or sfind(s, ":\\", 1, true)
		if p then
			stop = p + 1
		end
	end
	if stop == 0 then
		local head = ssub(s, 1, 2)
		if head == "//" or head == "\\\\" then
			local basePos = sfind(s, "/", 3, true) or sfind(s, "\\", 3, true)
			local init = basePos and basePos + 1 or 1
			local servPos = sfind(s, "/", init, true) or sfind(s, "\\", init, true)
			if servPos then
				stop = servPos
			end
		end
	end
	if stop == 0 and sbyte(s, 1) == 47 then
		stop = 1
	end
	local base, rest = "", s
	if stop ~= 0 then
		base = ssub(s, 1, stop)
		rest = ssub(s, stop + 1)
	end
	local sep = lastSeparator(rest)
	if not sep then
		return base
	end
	return base .. ssub(rest, 1, sep - 1)
end

function Str.path_join(s: string, path: string): string
	if s == "" then
		return path
	end
	if sbyte(s, -1) == 47 or sbyte(path, 1) == 47 then
		return s .. path
	end
	return s .. "/" .. path
end

function Str.simplify_path(s: string): string
	local drive = ""
	local found = false
	local p = sfind(s, "://", 1, true)
	if p and p > 1 and not sfind(ssub(s, 1, p - 1), "[^A-Za-z0-9]") then
		-- special path (res://, user://) or protocol
		found = true
		drive = ssub(s, 1, p + 2)
		s = ssub(s, p + 3)
	end
	if not found then
		local head = ssub(s, 1, 2)
		local first = ssub(s, 1, 1)
		if head == "//" or head == "\\\\" then
			drive = head
			s = ssub(s, 3)
		elseif first == "/" or first == "\\" then
			drive = first
			s = ssub(s, 2)
		else
			-- Windows drive (C:/ or C:\)
			local q = sfind(s, ":/", 1, true) or sfind(s, ":\\", 1, true)
			local slash = sfind(s, "/", 1, true)
			if q and slash and q < slash then
				drive = ssub(s, 1, q + 1)
				s = ssub(s, q + 2)
			end
		end
	end
	local dirs, n = {}, 0
	for d in sgmatch(s, "[^/\\]+") do
		n += 1
		dirs[n] = d
	end
	local i = 1
	while i <= n do
		local d = dirs[i]
		if d == "." then
			table.remove(dirs, i)
			n -= 1
		elseif d == ".." and i ~= 1 and dirs[i - 1] ~= ".." then
			table.remove(dirs, i)
			table.remove(dirs, i - 1)
			n -= 2
			i -= 1
		else
			i += 1
		end
	end
	return drive .. concat(dirs, "/")
end

function Str.is_absolute_path(s: string): boolean
	local n = #s
	if n == 0 then
		return false
	end
	local c = sbyte(s, 1)
	if c == 47 or c == 92 then
		return true
	end
	return n > 1 and (sfind(s, ":/", 1, true) ~= nil or sfind(s, ":\\", 1, true) ~= nil)
end

function Str.is_relative_path(s: string): boolean
	return not Str.is_absolute_path(s)
end

-- Replaces the characters that are not allowed in node names ( . : @ / " % ) with '_'.
function Str.validate_node_name(s: string): string
	return (sgsub(s, '[%.:@/"%%]', "_"))
end

local INVALID_FILENAME = '[:/\\%?%*"|%%<>]'

function Str.validate_filename(s: string): string
	return (sgsub(Str.strip_edges(s), INVALID_FILENAME, "_"))
end

function Str.is_valid_filename(s: string): boolean
	if s == "" or Str.strip_edges(s) ~= s then
		return false
	end
	return not sfind(s, INVALID_FILENAME)
end

function Str.is_valid_ip_address(s: string): boolean
	if sfind(s, ":", 1, true) then
		local parts = Str.split(s, ":")
		for i = 0, parts.n - 1 do
			local part = parts[i]
			if part ~= "" then
				if Str.is_valid_hex_number(part, false) then
					local v = Str.hex_to_int(part)
					if v < 0 or v > 0xFFFF then
						return false
					end
				elseif not Str.is_valid_ip_address(part) then
					return false
				end
			end
		end
		return true
	end
	local parts = Str.split(s, ".")
	if parts.n ~= 4 then
		return false
	end
	for i = 0, 3 do
		local part = parts[i]
		if not Str.is_valid_int(part) then
			return false
		end
		local v = Str.to_int(part)
		if v < 0 or v > 255 then
			return false
		end
	end
	return true
end

---------------------------------------------------------------------------------------------
-- Buffers (PackedByteArray = Array of byte values)
---------------------------------------------------------------------------------------------
function Str.to_utf8_buffer(s: string)
	local n = #s
	local out = table.create(n)
	for i = 1, n do
		out[i - 1] = sbyte(s, i)
	end
	return newArray(out, n)
end

-- One byte per character; characters above U+007F become a space (0x20), like Godot.
function Str.to_ascii_buffer(s: string)
	local n = #s
	local cn = ulen(s)
	if cn == nil or cn == n then
		return Str.to_utf8_buffer(s)
	end
	local out = table.create(cn)
	local i = 0
	for _, cp in utf8.codes(s) do
		out[i] = cp <= 0x7F and cp or 0x20
		i += 1
	end
	return newArray(out, cn)
end

-- UTF-16 (little-endian, no BOM)
function Str.to_utf16_buffer(s: string)
	local cps, n = codepoints(s)
	local out, k = {}, 0
	for i = 1, n do
		local c = cps[i]
		if c >= 0x10000 then
			c -= 0x10000
			local hi, lo = 0xD800 + rshift(c, 10), 0xDC00 + band(c, 0x3FF)
			out[k] = band(hi, 0xFF)
			out[k + 1] = rshift(hi, 8)
			out[k + 2] = band(lo, 0xFF)
			out[k + 3] = rshift(lo, 8)
			k += 4
		else
			out[k] = band(c, 0xFF)
			out[k + 1] = rshift(c, 8)
			k += 2
		end
	end
	return newArray(out, k)
end

-- UTF-32 (little-endian, no BOM)
function Str.to_utf32_buffer(s: string)
	local cps, n = codepoints(s)
	local out, k = {}, 0
	for i = 1, n do
		local c = cps[i]
		out[k] = band(c, 0xFF)
		out[k + 1] = band(rshift(c, 8), 0xFF)
		out[k + 2] = band(rshift(c, 16), 0xFF)
		out[k + 3] = rshift(c, 24)
		k += 4
	end
	return newArray(out, k)
end

---------------------------------------------------------------------------------------------
-- Static helpers: String.num(...), String.chr(...), and the globals char() / ord().
-- They do not take a string receiver, so Dispatch skips the names listed in Str.__static.
---------------------------------------------------------------------------------------------
-- String.num(number, decimals = -1): fixed notation, trailing zeros removed but one decimal
-- kept ("3.0"); without `decimals` about 14 significant digits are printed.
function Str.num(x: number, decimals: number?): string
	if x ~= x then
		return "nan"
	elseif x == huge then
		return "inf"
	elseif x == -huge then
		return "-inf"
	end
	local d = decimals or -1
	if d < 0 then
		d = 14
		local a = abs(x)
		if a > 10 then
			d -= floor(math.log10(a))
		end
	end
	if d > 32 then
		d = 32
	end
	local buf
	if d < 0 then
		buf = sfmt("%f", x)
	else
		buf = sfmt("%." .. sfmt("%d", d) .. "f", x)
	end
	if sfind(buf, ".", 1, true) then
		buf = sgsub(buf, "0+$", "")
		if sbyte(buf, -1) == 46 then
			buf ..= "0"
		end
	end
	return buf
end

local DIGITS_LOWER = "0123456789abcdefghijklmnopqrstuvwxyz"
local DIGITS_UPPER = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"

local function numBase(n: number, base: number, capitalize: boolean?): string
	local digits = capitalize and DIGITS_UPPER or DIGITS_LOWER
	-- Divide in two 32-bit limbs so neither the remainder nor the quotient
	-- loses low digits. Negative inputs here are unsigned two's complements.
	local hi = floor(n / 4294967296)
	local lo = n - hi * 4294967296
	hi %= 4294967296
	local parts = {}
	local k = 0
	repeat
		local combined = (hi % base) * 4294967296 + lo
		local d = combined % base
		k += 1
		parts[k] = ssub(digits, d + 1, d + 1)
		hi = floor(hi / base)
		lo = (combined - d) / base
	until hi == 0 and lo == 0
	return sreverse(concat(parts))
end

-- String.num_int64(number, base = 10, capitalize_hex = false)
function Str.num_int64(x: number, base: number?, capitalizeHex: boolean?): string
	local b = floor(base or 10)
	if not (b >= 2 and b <= 36 and abs(x) < huge) then
		return ""
	end
	local n = x >= 0 and floor(x) or -floor(-x)
	if b == 10 then
		return sfmt("%d", n)
	end
	if n < 0 then
		return "-" .. numBase(-n, b, capitalizeHex)
	end
	return numBase(n, b, capitalizeHex)
end

-- String.num_uint64(number, base = 10, capitalize_hex = false)
function Str.num_uint64(x: number, base: number?, capitalizeHex: boolean?): string
	local b = floor(base or 10)
	if not (b >= 2 and b <= 36 and abs(x) < huge) then
		return ""
	end
	local n = x >= 0 and floor(x) or -floor(-x)
	return numBase(n, b, capitalizeHex)
end

-- String.chr(code) / char(code): the character for a Unicode code point.
function Str.chr(code: number): string
	if code == 0 then
		return ""
	end
	return encodeCp(code)
end
Str.char = Str.chr

-- ord(char): the code point of a one-character string.
function Str.ord(s: string): number
	if Str.length(s) ~= 1 then
		error("Expected a string of length 1 (a character).", 2)
	end
	return Str.unicode_at(s, 0)
end

local SIZE_SUFFIXES = { "KiB", "MiB", "GiB", "TiB", "PiB", "EiB" }

-- String.humanize_size(size): "1.50 KiB", "12 B" ...
function Str.humanize_size(size: number): string
	size = if size < 0 then math.ceil(size) else floor(size)
	if size < 0 then
		size += 2 ^ 64
	end
	local magnitude = 0
	local div = 1
	while size > div * 1024 and magnitude < 6 do
		div *= 1024
		magnitude += 1
	end
	if magnitude == 0 then
		return Str.num_uint64(size) .. " B"
	end
	local whole = floor(size / div)
	local digits = whole < 100 and 2 or (whole < 1024 and 1 or 0)
	return Str.pad_decimals(Str.num(size / div), digits) .. " " .. SIZE_SUFFIXES[magnitude]
end

Str.__static = {
	num = true, num_int64 = true, num_uint64 = true, chr = true, char = true, ord = true, humanize_size = true,
}

return Str
