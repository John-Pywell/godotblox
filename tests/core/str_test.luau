--!nonstrict
-- Tests for src/engine/core/Str.luau. Run: lune run tests/core/str_test.luau
--
-- Expected values marked [godot] are taken from Godot 4.5's own unit tests
-- (tests/core/string/test_string.h); the others were derived from core/string/ustring.cpp.

local T = require("./testkit")
local _Variant = require("../../src/engine/core/Variant") -- wires Variant into Array / Dictionary
local Str = require("../../src/engine/core/Str")
local Array = require("../../src/engine/core/Array")
local ByteArray = require("../../src/engine/core/ByteArray")
local Dictionary = require("../../src/engine/core/Dictionary")

local eq, ok, no, near, arr = T.eq, T.ok, T.no, T.near, T.arr

local JA = "日本語テキスト" -- 7 characters, 21 bytes
local RU = "привет мир" -- 10 characters, 19 bytes
local EMOJI = "a😀b" -- astral character in the middle

---------------------------------------------------------------------------------------------
T.section("length / is_empty")
eq(Str.length(""), 0)
eq(Str.length("abc"), 3)
eq(Str.length("日本語"), 3)
eq(Str.length("你好世界"), 4)
eq(Str.length("привет"), 6)
eq(Str.length("héllo wörld"), 11)
eq(Str.length("한국어"), 3)
eq(Str.length(EMOJI), 3)
eq(Str.length(JA), 7)
eq(Str.length(RU), 10)
eq(Str.length("a\0b"), 3)
eq(Str.length("\255abc"), 4, "invalid UTF-8 falls back to bytes")
ok(Str.is_empty(""))
no(Str.is_empty(" "))
no(Str.is_empty("日"))

---------------------------------------------------------------------------------------------
T.section("substr")
eq(Str.substr("Killer Baby", 3, 4), "ler ", "[godot]")
eq(Str.substr("Killer Baby", 3), "ler Baby", "[godot]")
eq(Str.substr("abc", 0), "abc")
eq(Str.substr("abc", 0, -1), "abc")
eq(Str.substr("abc", 1, 1), "b")
eq(Str.substr("abc", 1, 100), "bc")
eq(Str.substr("abc", 3), "")
eq(Str.substr("abc", 4), "")
eq(Str.substr("abc", -1), "")
eq(Str.substr("abc", 1, 0), "")
eq(Str.substr("abc", 1, -5), "")
eq(Str.substr("", 0), "")
eq(Str.substr(JA, 2, 3), "語テキ")
eq(Str.substr(JA, 0, 2), "日本")
eq(Str.substr(JA, 5), "スト")
eq(Str.substr(JA, 6, 10), "ト")
eq(Str.substr(JA, 7), "")
eq(Str.substr(JA, 0, -1), JA)
eq(Str.substr(JA, -1, 2), "")
eq(Str.substr(RU, 7), "мир")
eq(Str.substr(RU, 0, 6), "привет")
eq(Str.substr(RU, 6, 1), " ")
eq(Str.substr(EMOJI, 1, 1), "😀")
eq(Str.substr(EMOJI, 2), "b")
eq(Str.substr("你好世界", 1, 2), "好世")

---------------------------------------------------------------------------------------------
T.section("left / right")
eq(Str.right("aaaTestbbb", 6), "estbbb", "[godot]")
eq(Str.right("aaaTestbbb", -6), "tbbb", "[godot]")
eq(Str.left("aaaTestbbb", 6), "aaaTes", "[godot]")
eq(Str.left("aaaTestbbb", -6), "aaaT", "[godot]")
eq(Str.left("abc", 0), "")
eq(Str.left("abc", 3), "abc")
eq(Str.left("abc", 10), "abc")
eq(Str.left("abc", -3), "")
eq(Str.left("abc", -10), "")
eq(Str.right("abc", 0), "")
eq(Str.right("abc", 10), "abc")
eq(Str.right("abc", -10), "")
eq(Str.right("abc", 1), "c")
eq(Str.left(JA, 2), "日本")
eq(Str.left(JA, 7), JA)
eq(Str.left(JA, 100), JA)
eq(Str.left(JA, -2), "日本語テキ")
eq(Str.left(JA, -7), "")
eq(Str.right(JA, 2), "スト")
eq(Str.right(JA, -2), "語テキスト")
eq(Str.right(JA, 7), JA)
eq(Str.left("привет", 3), "при")
eq(Str.left("привет", -2), "прив")
eq(Str.right("привет", 3), "вет")
eq(Str.right("привет", -2), "ивет")
eq(Str.left(EMOJI, 2), "a😀")
eq(Str.right(EMOJI, 2), "😀b")

---------------------------------------------------------------------------------------------
T.section("unicode_at")
eq(Str.unicode_at("Kugar Sane", 1), 117, "[godot]")
eq(Str.unicode_at("abc", 0), 97)
eq(Str.unicode_at("日本語", 0), 0x65E5)
eq(Str.unicode_at("日本語", 1), 0x672C)
eq(Str.unicode_at("привет", 5), 0x442)
eq(Str.unicode_at(EMOJI, 1), 0x1F600)
eq(Str.unicode_at("abc", 3), 0, "out of range (Godot reports an error)")
eq(Str.unicode_at("abc", -1), 0)
eq(Str.unicode_at("日本語", 3), 0)

---------------------------------------------------------------------------------------------
T.section("find")
do
	local s = "Pretty Woman Woman" -- [godot]
	eq(Str.find(s, "tty"), 3)
	eq(Str.find(s, "Revenge of the Monster Truck"), -1)
	eq(Str.find(s, "Wo", 9), 13)
	eq(Str.find(s, ""), -1)
	eq(Str.find(s, "Pretty Woman Woman"), 0)
	eq(Str.find(s, "WOMAN"), -1)
	eq(Str.find(s, "", 9), -1)
	eq(Str.find("racecar", "r"), 0)
	eq(Str.find("racecar", "r", 1), 6)
	eq(Str.find("racecar", "e"), 3)
	eq(Str.find("racecar", "e", 4), -1)
end
eq(Str.find("abc", "c", 2), 2)
eq(Str.find("abc", "c", 3), -1)
eq(Str.find("abc", "a", -1), -1, "negative from never matches")
eq(Str.find("aaa", "aa", 1), 1)
eq(Str.find("abc", "abcd"), -1)
eq(Str.find("", "a"), -1)
eq(Str.find("", ""), -1)
eq(Str.find("a.b", "."), 1, "no pattern magic")
eq(Str.find("a%b", "%"), 1)
eq(Str.find(JA, "テ"), 3)
eq(Str.find(JA, "キスト"), 4)
eq(Str.find(JA, "日"), 0)
eq(Str.find(JA, "本", 1), 1)
eq(Str.find(JA, "本", 2), -1)
eq(Str.find(JA, "日", 7), -1)
eq(Str.find(JA, "ト", 6), 6)
eq(Str.find(JA, "x"), -1)
eq(Str.find(RU, "мир"), 7)
eq(Str.find(RU, "и"), 2)
eq(Str.find(RU, "и", 3), 8)
eq(Str.find(RU, "р", 2), 9)
eq(Str.find(RU, " "), 6)
eq(Str.find("aбв", "в"), 2)
eq(Str.find("你好世界你好", "你好", 1), 4)
eq(Str.find(EMOJI, "b"), 2)

---------------------------------------------------------------------------------------------
T.section("findn")
do
	local s = "Pretty Whale Whale" -- [godot]
	eq(Str.findn(s, "WHA"), 7)
	eq(Str.findn(s, "WHA", 9), 13)
	eq(Str.findn(s, "Revenge of the Monster SawFish"), -1)
	eq(Str.findn(s, ""), -1)
	eq(Str.findn(s, "wha"), 7)
	eq(Str.findn(s, "Wha"), 7)
	eq(Str.findn(s, "", 3), -1)
end
eq(Str.findn("ПРИВЕТ МИР", "мир"), 7)
eq(Str.findn("привет мир", "МИР"), 7)
eq(Str.findn("ÀÉÎ", "éî"), 1)
eq(Str.findn("Straße", "STRASSE"), -1, "no multi-character case folding")

---------------------------------------------------------------------------------------------
T.section("rfind / rfindn")
do
	local s = "Pretty Woman Woman" -- [godot]
	eq(Str.rfind(s, ""), -1)
	eq(Str.rfind(s, "foo"), -1)
	eq(Str.rfind(s, "Pretty Woman Woman"), 0)
	eq(Str.rfind(s, "man"), 15)
	eq(Str.rfind(s, "WOMAN"), -1)
	eq(Str.rfind(s, "", 15), -1)
	eq(Str.rfind(s, "Woman", 12), 7)
	eq(Str.rfind(s, "Woman", 13), 13)
	eq(Str.rfind(s, "Woman", 6), -1)
	eq(Str.rfind(s, "Woman", 100), 13)
	eq(Str.rfind(s, "Woman", -1), 13)
	eq(Str.rfind("racecar", "r"), 6)
	eq(Str.rfind("racecar", "r", 5), 0)
	eq(Str.rfind("racecar", "e"), 3)
	eq(Str.rfind("racecar", "e", 2), -1)
	local w = "Pretty Whale Whale" -- [godot]
	eq(Str.rfindn(w, "WHA"), 13)
	eq(Str.rfindn(w, ""), -1)
	eq(Str.rfindn(w, "wha"), 13)
	eq(Str.rfindn(w, "Wha"), 13)
	eq(Str.rfindn(w, "", 13), -1)
end
eq(Str.rfind("abcabc", "bc"), 4)
eq(Str.rfind("abcabc", "bc", 3), 1)
eq(Str.rfind("abcabc", "bc", 0), -1)
eq(Str.rfind("abcabc", "abc", -5), 3)
eq(Str.rfind("abc", "abcd"), -1)
eq(Str.rfind("", "a"), -1)
eq(Str.rfind("aaaa", "aa"), 2)
eq(Str.rfind("日本語日本", "日本"), 3)
eq(Str.rfind("日本語日本", "日本", 2), 0)
eq(Str.rfind("日本語日本", "日本", 3), 3)
eq(Str.rfind("日本語日本", "日本", 100), 3)
eq(Str.rfind("日本語日本", "語", 1), -1)
eq(Str.rfind("日本語日本", "語"), 2)
eq(Str.rfind("привет привет", "при"), 7)
eq(Str.rfind("привет привет", "при", 6), 0)
eq(Str.rfind("привет привет", "т"), 12)
eq(Str.rfindn("ПРИВЕТ привет", "ПРИВЕТ"), 7)

---------------------------------------------------------------------------------------------
T.section("contains / begins_with / ends_with")
do
	local s = "C:\\Godot\\project\\string_test.tscn" -- [godot]
	ok(Str.contains(s, ":\\"))
	ok(Str.contains(s, "Godot"))
	ok(Str.contains(s, "project\\string_test"))
	ok(Str.contains(s, "\\string_test.tscn"))
	no(Str.contains(s, "://"))
	no(Str.contains(s, "Godoh"))
	no(Str.contains(s, "project\\string test"))
	no(Str.contains(s, "\\char_test.tscn"))
	ok(Str.containsn(s, "Godot"))
	ok(Str.containsn(s, "godot"))
	ok(Str.containsn(s, "Project\\string_test"))
	ok(Str.containsn(s, "\\string_Test.tscn"))
	no(Str.containsn(s, "Godoh"))
	no(Str.containsn(s, "godoh"))
	no(Str.containsn(s, "project\\string test"))
	no(Str.containsn(s, "\\char_test.tscn"))
end
no(Str.contains("abc", ""), "empty needle is never contained")
no(Str.containsn("abc", ""))
ok(Str.contains(JA, "語テ"))
no(Str.contains(JA, "語キ"))
ok(Str.containsn("ПРИВЕТ", "рив"))
-- [godot]
ok(Str.begins_with("res://foobar", "res://"))
ok(Str.begins_with("abc", "abc"))
ok(Str.begins_with("abc", ""))
ok(Str.begins_with("", ""))
no(Str.begins_with("res", "res://"))
no(Str.begins_with("abcdef", "foo"))
no(Str.begins_with("abc", "ax"))
no(Str.begins_with("", "abc"))
ok(Str.ends_with("res://foobar", "foobar"))
ok(Str.ends_with("abc", "abc"))
ok(Str.ends_with("abc", ""))
ok(Str.ends_with("", ""))
no(Str.ends_with("res", "res://"))
no(Str.ends_with("abcdef", "foo"))
no(Str.ends_with("abc", "ax"))
no(Str.ends_with("", "abc"))
ok(Str.begins_with(JA, "日本"))
no(Str.begins_with(JA, "本"))
ok(Str.ends_with(JA, "スト"))
ok(Str.ends_with("привет", "вет"))
no(Str.ends_with("привет", "при"))

---------------------------------------------------------------------------------------------
T.section("is_subsequence_of")
ok(Str.is_subsequence_of("sub", "is subsequence of"), "[godot]")
no(Str.is_subsequence_of("Sub", "is subsequence of"), "[godot]")
ok(Str.is_subsequence_ofn("Sub", "is subsequence of"), "[godot]")
ok(Str.is_subsequence_of("", "abc"))
ok(Str.is_subsequence_of("", ""))
no(Str.is_subsequence_of("abc", ""))
no(Str.is_subsequence_of("abcd", "abc"))
ok(Str.is_subsequence_of("ace", "abcde"))
no(Str.is_subsequence_of("aec", "abcde"))
ok(Str.is_subsequence_of("日語", "日本語"))
no(Str.is_subsequence_of("語日", "日本語"))
ok(Str.is_subsequence_ofn("ПВТ", "привет"))

---------------------------------------------------------------------------------------------
T.section("count / countn")
-- [godot]
eq(Str.count("", "Test"), 0)
eq(Str.count("Test", ""), 0)
eq(Str.count("Test", "test"), 0)
eq(Str.count("Test", "TEST"), 0)
eq(Str.count("TEST", "TEST"), 1)
eq(Str.count("Test", "Test"), 1)
eq(Str.count("aTest", "Test"), 1)
eq(Str.count("Testa", "Test"), 1)
eq(Str.count("TestTestTest", "Test"), 3)
eq(Str.count("TestTestTest", "TestTest"), 1)
eq(Str.count("TestGodotTestGodotTestGodot", "Test"), 3)
eq(Str.count("TestTestTestTest", "Test", 4, 8), 1)
eq(Str.count("TestTestTestTest", "Test", 4, 12), 2)
eq(Str.count("TestTestTestTest", "Test", 4, 16), 3)
eq(Str.count("TestTestTestTest", "Test", 4), 3)
eq(Str.countn("Test", "test"), 1)
eq(Str.countn("Test", "TEST"), 1)
eq(Str.countn("testTest-Testatest", "tEst"), 4)
eq(Str.countn("testTest-TeStatest", "tEsT", 4, 16), 2)
-- derived
eq(Str.count("ababab", "aba"), 1, "non-overlapping")
eq(Str.count("abcabc", "a", 4, 2), 0, "from >= to")
eq(Str.count("abcabc", "a", -1), 0)
eq(Str.count("abcabc", "a", 0, -1), 0)
eq(Str.count("ab", "abc"), 0)
eq(Str.count("абабаб", "аб"), 3)
eq(Str.count("абабаб", "аб", 2), 2)
eq(Str.count("абабаб", "аб", 1, 4), 1)
eq(Str.count("日本日本日本", "日本"), 3)
eq(Str.countn("ПРИВЕТ привет", "Привет"), 2)

---------------------------------------------------------------------------------------------
T.section("match / matchn")
ok(Str.match("img1.png", "*.png"), "[godot]")
no(Str.match("img1.jpeg", "*.png"), "[godot]")
no(Str.match("img1.Png", "*.png"), "[godot]")
ok(Str.matchn("img1.Png", "*.png"), "[godot]")
ok(Str.match("img1.png", "img?.png"))
no(Str.match("a.b", "a?b"), "'?' does not match a period")
ok(Str.match("a.b", "a*b"))
no(Str.match("", "*"), "empty string never matches")
no(Str.match("abc", ""), "empty pattern never matches")
ok(Str.match("abc", "*"))
ok(Str.match("abc", "abc"))
no(Str.match("abc", "abcd"))
no(Str.match("abcd", "abc"))
ok(Str.match("abc", "a*c"))
ok(Str.match("abc", "a**c"))
no(Str.match("abc", "a*d"))
ok(Str.match("abcabc", "*abc"))
ok(Str.match("abxcdxef", "ab*cd*ef"))
no(Str.match("abc", "???d"))
ok(Str.match("abc", "???"))
no(Str.match("abc", "??"))
ok(Str.match("abc", "abc*"))
ok(Str.matchn("ABC", "a?c"))
no(Str.match("ABC", "a?c"))
ok(Str.match("日本語.txt", "日*.txt"))
ok(Str.match("日本語", "日?語"))
no(Str.match("日本語", "日?"))
ok(Str.matchn("ПРИВЕТ.txt", "привет.*"))

---------------------------------------------------------------------------------------------
T.section("replace / replacen")
do
	local s = "Happy Birthday, Anna!" -- [godot]
	eq(Str.replace(s, "Birthday", "Halloween"), "Happy Halloween, Anna!")
	eq(Str.replacen(s, "Y", "Y"), "HappY BirthdaY, Anna!")
end
eq(Str.replace("aaa", "aa", "b"), "ba")
eq(Str.replace("abc", "", "x"), "abc")
eq(Str.replace("", "a", "x"), "")
eq(Str.replace("abc", "b", ""), "ac")
eq(Str.replace("a.b.c", ".", "%1"), "a%1b%1c", "no pattern or capture magic")
eq(Str.replace("a%b", "%", "%%"), "a%%b")
eq(Str.replace("abc", "x", "y"), "abc")
eq(Str.replace("日本語日本語", "本", "x"), "日x語日x語")
eq(Str.replace("привет", "в", "ВВ"), "приВВет")
eq(Str.replace(JA, "テキスト", "text"), "日本語text")
eq(Str.replacen("Hello HELLO hello", "hello", "x"), "x x x")
eq(Str.replacen("abc", "", "x"), "abc")
eq(Str.replacen("abc", "X", "y"), "abc")
eq(Str.replacen("ПРИВЕТ привет", "привет", "x"), "x x")
eq(Str.replacen("ÀB àb", "àb", "1"), "1 1")
-- KELVIN SIGN (3 bytes) lower-cases to "k" (1 byte), Ⱥ (2 bytes) to ⱥ (3 bytes): the
-- lowered string has different byte offsets than the original.
eq(Str.replacen("a\u{212A}b\u{212A}c", "k", "x"), "axbxc")
eq(Str.replacen("\u{23A}z\u{23A}z", "Z", "-"), "\u{23A}-\u{23A}-")
eq(Str.replacen("日本\u{23A}語ABC", "abc", "x"), "日本\u{23A}語x")
eq(Str.replace_char("Banana", 110, 120), "Baxaxa", "[godot]")
eq(Str.replace_char("Banana", 0, 120), "Banana", "[godot]")
eq(Str.replace_char("Banana", 110, 0), "Banana", "[godot]")
eq(Str.replace_chars("Banana", "Bn", 120), "xaxaxa", "[godot]")
eq(Str.replace_chars("Banana", "", 120), "Banana", "[godot]")
eq(Str.replace_chars("Banana", "Bn", 0), "Banana", "[godot]")
eq(Str.replace_chars("日本語", "本語", 0x4EBA), "日人人")
eq(Str.remove_char("Banana", 97), "Bnn", "[godot]")
eq(Str.remove_char("Banana", 0), "Banana", "[godot]")
eq(Str.remove_char("Banana", 120), "Banana", "[godot]")
eq(Str.remove_chars("Banana", "Ba"), "nn", "[godot]")
eq(Str.remove_chars("Banana", ""), "Banana", "[godot]")
eq(Str.remove_chars("Banana", "xy"), "Banana", "[godot]")
eq(Str.remove_chars("привет", "ие"), "првт")

---------------------------------------------------------------------------------------------
T.section("insert / erase")
do
	-- [godot]
	local s = "Who is Frederic?"
	eq(Str.insert(s, Str.find(s, "?"), " Chopin"), "Who is Frederic Chopin?")
	eq(Str.insert("foobar", 0, "X"), "Xfoobar")
	eq(Str.insert("foobar", -100, "X"), "foobar")
	eq(Str.insert("foobar", 6, "X"), "foobarX")
	eq(Str.insert("foobar", 100, "X"), "foobarX")
	eq(Str.insert("foobar", 2, ""), "foobar")
	eq(Str.insert("", 0, "abc"), "abc")
	eq(Str.insert("", 100, "abc"), "abc")
	eq(Str.insert("", -100, "abc"), "")
	eq(Str.insert("", 0, ""), "")
	local j = "Josephine is such a cute girl!"
	eq(Str.erase(j, Str.find(j, "cute "), Str.length("cute ")), "Josephine is such a girl!")
end
eq(Str.insert("日本語", 1, "x"), "日x本語")
eq(Str.insert("日本語", 3, "x"), "日本語x")
eq(Str.insert("日本語", 99, "x"), "日本語x")
eq(Str.insert("привет", 3, "日"), "при日вет")
eq(Str.erase("abc", 1), "ac")
eq(Str.erase("abc", 0, 2), "c")
eq(Str.erase("abc", 1, 100), "a")
eq(Str.erase("abc", 1, 0), "abc")
eq(Str.erase("abc", 5), "abc")
eq(Str.erase("abc", -1), "", "negative position (Godot reports an error)")
eq(Str.erase("abc", 1, -1), "")
eq(Str.erase("日本語", 1, 1), "日語")
eq(Str.erase("日本語", 0, 2), "語")
eq(Str.erase("привет", 2, 2), "прет")

---------------------------------------------------------------------------------------------
T.section("reverse / repeat")
eq(Str.reverse("Abcd"), "dcbA", "[godot]")
eq(Str.reverse(""), "")
eq(Str.reverse("a"), "a")
eq(Str.reverse("日本語"), "語本日")
eq(Str.reverse("привет"), "тевирп")
eq(Str.reverse(EMOJI), "b😀a")
eq(Str.reverse("aбc"), "cбa")
eq(Str["repeat"]("ab", 4), "abababab", "[godot]")
eq(Str["repeat"]("ab", 0), "")
eq(Str["repeat"]("ab", -1), "")
eq(Str["repeat"]("ab", 1), "ab")
eq(Str["repeat"]("日", 3), "日日日")
eq(Str["repeat"]("", 5), "")

---------------------------------------------------------------------------------------------
T.section("to_upper / to_lower")
eq(Str.to_upper("MoMoNgA"), "MOMONGA", "[godot]")
eq(Str.to_lower("MoMoNgA"), "momonga", "[godot]")
eq(
	Str.to_lower("АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"),
	"абвгдеёжзийклмнопрстуфхцчшщъыьэюя",
	"[godot]"
)
eq(Str.to_upper("абвгдеёжзийклмнопрстуфхцчшщъыьэюя"), "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ")
eq(Str.to_upper("λέξη"), "ΛΈΞΗ")
eq(Str.to_lower("ΛΈΞΗ"), "λέξη")
eq(Str.to_upper("àéîõü ñ ç"), "ÀÉÎÕÜ Ñ Ç")
eq(Str.to_lower("ÀÉÎÕÜ Ñ Ç"), "àéîõü ñ ç")
eq(Str.to_upper("straße"), "STRAßE", "ß has no single-character upper case")
eq(Str.to_upper("ÿ"), "Ÿ")
eq(Str.to_upper("日本語abc"), "日本語ABC")
eq(Str.to_lower("日本語ABC"), "日本語abc")
eq(Str.to_upper("բառ"), "ԲԱՌ")
eq(Str.to_lower("İ"), "i", "locale independent")
eq(Str.to_upper("ı"), "I")
eq(Str.to_upper("i"), "I")
eq(Str.to_upper(""), "")
eq(Str.to_lower("123 !?"), "123 !?")

---------------------------------------------------------------------------------------------
T.section("capitalize")
-- Unicode case properties can differ from the existence of a case mapping.
eq(Str.capitalize("Σςϒ"), "Σς ϒ")
eq(Str.to_snake_case("ʰUpper"), "ʰ_upper")
eq(Str.to_snake_case("éǅ2ı2_Σ?"), "éǆ2ı_2_σ?")
eq(Str.to_camel_case("éǅ2ı2_Σ?"), "éǆ2ı2Σ?")
eq(Str.to_pascal_case("éǅ2ı2_Σ?"), "Éǆ2ı2Σ?")
do
	-- [godot]
	local cases = {
		{ "2D", "2d" },
		{ "2d", "2d" },
		{ "2db", "2 Db" },
		{ "HTML5 Html5 html5 html_5", "Html 5 Html 5 Html 5 Html 5" },
		{ "Node2D Node2d NODE2D NODE_2D node_2d", "Node 2d Node 2d Node 2d Node 2d Node 2d" },
		{ "Node2DPosition", "Node 2d Position" },
		{ "Number2Digits", "Number 2 Digits" },
		{ "bytes2var", "Bytes 2 Var" },
		{ "linear2db", "Linear 2 Db" },
		{ "vector3", "Vector 3" },
		{ "sha256", "Sha 256" },
		{ "PascalCase", "Pascal Case" },
		{ "PascalPascalCase", "Pascal Pascal Case" },
		{ "snake_case", "Snake Case" },
		{ "snake_snake_case", "Snake Snake Case" },
		{ "kebab-case", "Kebab Case" },
		{ "kebab-kebab-case", "Kebab Kebab Case" },
		{ "sha256sum", "Sha 256 Sum" },
		{ "cat2dog", "Cat 2 Dog" },
		{ "function(name)", "Function(name)" },
		{ "snake_case_function(snake_case_arg)", "Snake Case Function(snake Case Arg)" },
		{ "snake_case_function( snake_case_arg )", "Snake Case Function( Snake Case Arg )" },
		{ "kebab-case-function( kebab-case-arg )", "Kebab Case Function( Kebab Case Arg )" },
		{ "kebab_case_function( kebab_case_arg )", "Kebab Case Function( Kebab Case Arg )" },
		{ "словоСлово_слово слово", "Слово Слово Слово Слово" },
		{ "λέξηΛέξη_λέξη λέξη", "Λέξη Λέξη Λέξη Λέξη" },
		{ "բառԲառ_բառ բառ", "Բառ Բառ Բառ Բառ" },
	}
	for _, c in cases do
		eq(Str.capitalize(c[1]), c[2], "capitalize " .. c[1])
	end
end
eq(Str.capitalize("move_local_x"), "Move Local X", "docs example")
eq(Str.capitalize("sceneFile_path"), "Scene File Path", "docs example")
eq(Str.capitalize("2D, FPS, PNG"), "2d, Fps, Png", "docs example")
eq(Str.capitalize(""), "")
eq(Str.capitalize("  hello   world  "), "Hello World")

---------------------------------------------------------------------------------------------
T.section("to_camel_case / to_pascal_case / to_snake_case / to_kebab_case")
do
	-- [godot] input, camelCase, PascalCase, snake_case, kebab-case
	local cases = {
		{ "2D", "2d", "2d", "2d", "2d" },
		{ "2d", "2d", "2d", "2d", "2d" },
		{ "2db", "2Db", "2Db", "2_db", "2-db" },
		{ "Vector3", "vector3", "Vector3", "vector_3", "vector-3" },
		{ "sha256", "sha256", "Sha256", "sha_256", "sha-256" },
		{ "Node2D", "node2d", "Node2d", "node_2d", "node-2d" },
		{ "RichTextLabel", "richTextLabel", "RichTextLabel", "rich_text_label", "rich-text-label" },
		{ "HTML5", "html5", "Html5", "html_5", "html-5" },
		{ "Node2DPosition", "node2dPosition", "Node2dPosition", "node_2d_position", "node-2d-position" },
		{ "Number2Digits", "number2Digits", "Number2Digits", "number_2_digits", "number-2-digits" },
		{ "get_property_list", "getPropertyList", "GetPropertyList", "get_property_list", "get-property-list" },
		{ "get_camera_2d", "getCamera2d", "GetCamera2d", "get_camera_2d", "get-camera-2d" },
		{ "_physics_process", "physicsProcess", "PhysicsProcess", "_physics_process", "-physics-process" },
		{ "bytes2var", "bytes2Var", "Bytes2Var", "bytes_2_var", "bytes-2-var" },
		{ "linear2db", "linear2Db", "Linear2Db", "linear_2_db", "linear-2-db" },
		{ "sha256sum", "sha256Sum", "Sha256Sum", "sha_256_sum", "sha-256-sum" },
		{ "camelCase", "camelCase", "CamelCase", "camel_case", "camel-case" },
		{ "PascalCase", "pascalCase", "PascalCase", "pascal_case", "pascal-case" },
		{ "snake_case", "snakeCase", "SnakeCase", "snake_case", "snake-case" },
		{ "kebab-case", "kebabCase", "KebabCase", "kebab_case", "kebab-case" },
		{ "Test TEST test", "testTestTest", "TestTestTest", "test_test_test", "test-test-test" },
		{
			"словоСлово_слово слово",
			"словоСловоСловоСлово",
			"СловоСловоСловоСлово",
			"слово_слово_слово_слово",
			"слово-слово-слово-слово",
		},
		{ "λέξηΛέξη_λέξη λέξη", "λέξηΛέξηΛέξηΛέξη", "ΛέξηΛέξηΛέξηΛέξη", "λέξη_λέξη_λέξη_λέξη", "λέξη-λέξη-λέξη-λέξη" },
		{ "բառԲառ_բառ բառ", "բառԲառԲառԲառ", "ԲառԲառԲառԲառ", "բառ_բառ_բառ_բառ", "բառ-բառ-բառ-բառ" },
	}
	for _, c in cases do
		eq(Str.to_camel_case(c[1]), c[2], "to_camel_case " .. c[1])
		eq(Str.to_pascal_case(c[1]), c[3], "to_pascal_case " .. c[1])
		eq(Str.to_snake_case(c[1]), c[4], "to_snake_case " .. c[1])
		eq(Str.to_kebab_case(c[1]), c[5], "to_kebab_case " .. c[1])
	end
end
eq(Str.to_snake_case("HTTPRequest2D"), "http_request_2d")
eq(Str.to_snake_case(""), "")
eq(Str.to_camel_case(""), "")
eq(Str.to_pascal_case("this_is_a_test"), "ThisIsATest")

---------------------------------------------------------------------------------------------
T.section("strip_edges / strip_escapes / lstrip / rstrip")
do
	local s = "\t Test Test   " -- [godot]
	eq(Str.strip_edges(s, true, false), "Test Test   ")
	eq(Str.strip_edges(s, false, true), "\t Test Test")
	eq(Str.strip_edges(s, true, true), "Test Test")
	eq(Str.strip_edges(s), "Test Test")
	eq(Str.strip_escapes("\t\tTest Test\r\n Test"), "Test Test Test")
end
eq(Str.strip_edges(""), "")
eq(Str.strip_edges("   "), "")
eq(Str.strip_edges(" \t\n", false, true), "")
eq(Str.strip_edges(" \t\n", true, false), "")
eq(Str.strip_edges("abc"), "abc")
eq(Str.strip_edges("\n\t x \r\n"), "x")
eq(Str.strip_edges(" x ", false, false), " x ")
eq(Str.strip_edges("\0 x \1"), "x", "every character <= 32 is stripped")
eq(Str.strip_edges("  日本語  "), "日本語")
eq(Str.strip_edges("\t привет мир \n"), "привет мир")
eq(Str.strip_edges("\u{A0}x\u{A0}"), "\u{A0}x\u{A0}", "non-breaking space is not stripped")
eq(Str.strip_escapes("a\0b\31c d"), "abc d")
eq(Str.strip_escapes("日\n本\t語"), "日本語")
do
	-- [godot]
	eq(Str.lstrip("abc", ""), "abc")
	eq(Str.rstrip("abc", ""), "abc")
	eq(Str.lstrip("abc", "a"), "bc")
	eq(Str.rstrip("abc", "c"), "ab")
	eq(Str.lstrip("bababbababccc", "ab"), "ccc")
	eq(Str.rstrip("aaabcbcbcbbcbbc", "cb"), "aaa")
	eq(Str.lstrip("", ""), "")
	eq(Str.rstrip("", ""), "")
	eq(Str.lstrip("abcabcabc", "bca"), "")
	eq(Str.rstrip("abcabcabc", "bca"), "")
	eq(Str.lstrip("abc", "c"), "abc")
	eq(Str.lstrip("abca", "a"), "bca")
	eq(Str.rstrip("abc", "a"), "abc")
	eq(Str.rstrip("abca", "a"), "abc")
	-- "¿" (U+00BF) shares its first UTF-8 byte with "µ" and its second with "ÿ"
	eq(Str.lstrip("¿", "µÿ"), "¿")
	eq(Str.rstrip("¿", "µÿ"), "¿")
	eq(Str.lstrip("µ¿ÿ", "µÿ"), "¿ÿ")
	eq(Str.rstrip("µ¿ÿ", "µÿ"), "µ¿")
	eq(Str.lstrip("abc", "qwjkl"), "abc")
	eq(Str.rstrip("abc", "qwjkl"), "abc")
	eq(Str.lstrip("abc", "qwajkl"), "bc")
	eq(Str.rstrip("abc", "qwcjkl"), "ab")
	eq(Str.lstrip("bababbababccc", "qwabjkl"), "ccc")
	eq(Str.rstrip("aaabcbcbcbbcbbc", "qwcbjkl"), "aaa")
	eq(Str.lstrip("", "qwjkl"), "")
	eq(Str.rstrip("", "qwjkl"), "")
	eq(Str.lstrip("abcabcabc", "qwbcajkl"), "")
	eq(Str.rstrip("abcabcabc", "qwbcajkl"), "")
	eq(Str.lstrip("µ¿ÿ", "qwaµÿjkl"), "¿ÿ")
	eq(Str.rstrip("µ¿ÿ", "qwaµÿjkl"), "µ¿")
end
eq(Str.lstrip("日日本語", "日"), "本語")
eq(Str.rstrip("日本語語", "語"), "日本")
eq(Str.lstrip("  x  ", " "), "x  ")
eq(Str.rstrip("  x  ", " "), "  x")

---------------------------------------------------------------------------------------------
T.section("trim_prefix / trim_suffix")
do
	local s = "aaaTestbbb" -- [godot]
	eq(Str.trim_prefix(s, "aaa"), "Testbbb")
	eq(Str.trim_prefix(s, "Test"), s)
	eq(Str.trim_prefix(s, ""), s)
	eq(Str.trim_prefix(s, "aaaTestbbb"), "")
	eq(Str.trim_prefix(s, "bbb"), s)
	eq(Str.trim_prefix(s, "AAA"), s)
	eq(Str.trim_suffix(s, "bbb"), "aaaTest")
	eq(Str.trim_suffix(s, "Test"), s)
	eq(Str.trim_suffix(s, ""), s)
	eq(Str.trim_suffix(s, "aaaTestbbb"), "")
	eq(Str.trim_suffix(s, "aaa"), s)
	eq(Str.trim_suffix(s, "BBB"), s)
end
eq(Str.trim_prefix("res://日本語", "res://"), "日本語")
eq(Str.trim_prefix(JA, "日本"), "語テキスト")
eq(Str.trim_suffix(JA, "スト"), "日本語テキ")
eq(Str.trim_suffix("ab", "abc"), "ab")
eq(Str.trim_prefix("ab", "abc"), "ab")

---------------------------------------------------------------------------------------------
T.section("lpad / rpad / pad_decimals / pad_zeros")
eq(Str.lpad("test", 10, "x"), "xxxxxxtest", "[godot]")
eq(Str.rpad("test", 10, "x"), "testxxxxxx", "[godot]")
eq(Str.pad_decimals("10.10", 4), "10.1000", "[godot]")
eq(Str.pad_decimals("10.10", 1), "10.1", "[godot]")
eq(Str.pad_zeros("10.10", 4), "0010.10", "[godot]")
eq(Str.pad_zeros("10.10", 1), "10.10", "[godot]")
eq(Str.lpad("test", 2), "test")
eq(Str.lpad("5", 3), "  5")
eq(Str.rpad("5", 3), "5  ")
eq(Str.rpad("5", 3, "0"), "500")
eq(Str.lpad("", 2, "-"), "--")
eq(Str.lpad("日本", 4, "*"), "**日本", "pads to a number of characters, not bytes")
eq(Str.rpad("привет", 8, "!"), "привет!!")
eq(Str.lpad("日本", 4, "語"), "語語日本")
eq(Str.lpad("日本", 2, "*"), "日本")
eq(Str.pad_decimals("10", 2), "10.00")
eq(Str.pad_decimals("10", 0), "10")
eq(Str.pad_decimals("10.5", 0), "10")
eq(Str.pad_decimals("3.14159", 2), "3.14")
eq(Str.pad_decimals("-1.5", 3), "-1.500")
eq(Str.pad_decimals("1.5", 1), "1.5")
eq(Str.pad_zeros("5", 3), "005")
eq(Str.pad_zeros("-5", 3), "-005")
eq(Str.pad_zeros("12345", 3), "12345")
eq(Str.pad_zeros("abc", 5), "abc00000")
eq(Str.pad_zeros(".5", 3), ".5")
eq(Str.pad_zeros("", 3), "")
eq(Str.pad_zeros("7.25", 2), "07.25")

---------------------------------------------------------------------------------------------
T.section("dedent / indent")
eq(Str.dedent("      aaa\n    bbb"), "aaa\nbbb", "[godot]")
eq(Str.indent("", "\t"), "", "[godot]")
eq(Str.indent("aaa\nbbb", "\t"), "\taaa\n\tbbb", "[godot]")
eq(Str.indent("\tcontains\n\tindent", "\t"), "\t\tcontains\n\t\tindent", "[godot]")
eq(Str.indent("empty\n\nline", "\t"), "\tempty\n\n\tline")
eq(Str.indent("a\n\nb\n", "  "), "  a\n\n  b\n")
eq(Str.indent("日本\n語", "> "), "> 日本\n> 語")
eq(Str.indent("\n", "x"), "\n")
eq(Str.dedent("\t\tfoo\n\t\t\tbar\n\t\tbaz"), "foo\n\tbar\nbaz")
eq(Str.dedent("  a\n\n  b"), "a\n\nb")
eq(Str.dedent("abc"), "abc")
eq(Str.dedent(""), "")
eq(Str.dedent("  日本\n  語"), "日本\n語")

---------------------------------------------------------------------------------------------
T.section("split")
eq(Str.split("Mars,Jupiter,Saturn,Uranus", ",", true, 2), arr("Mars", "Jupiter", "Saturn,Uranus"), "[godot]")
eq(Str.split("test", "", true, 0), arr("t", "e", "s", "t"), "[godot]")
eq(Str.split("", "", true, 0), arr(""), "[godot]")
eq(Str.split("", "", false, 0), arr(), "[godot]")
eq(Str.split("a,b,c", ","), arr("a", "b", "c"))
eq(Str.split("a,,b", ","), arr("a", "", "b"))
eq(Str.split("a,,b", ",", false), arr("a", "b"))
eq(Str.split("", ","), arr(""))
eq(Str.split("", ",", false), arr())
eq(Str.split("abc"), arr("a", "b", "c"), "default delimiter splits characters")
eq(Str.split("abc", "x"), arr("abc"))
eq(Str.split(",a,", ","), arr("", "a", ""))
eq(Str.split(",a,", ",", false), arr("a"))
eq(Str.split("a,b,c,d", ",", true, 1), arr("a", "b,c,d"))
eq(Str.split("a,b,c,d", ",", true, 10), arr("a", "b", "c", "d"))
eq(Str.split(",a,,b,c", ",", false, 1), arr("a", "b,c"), "maxsplit counts kept pieces only")
eq(Str.split(",a,,b", ",", false, 1), arr("a", "b"))
eq(Str.split("abc", "", true, 1), arr("a", "bc"))
eq(Str.split("a::b::c", "::"), arr("a", "b", "c"))
eq(Str.split("a.b.c", "."), arr("a", "b", "c"), "no pattern magic")
eq(Str.split("日本語", ""), arr("日", "本", "語"))
eq(Str.split("日本語", "", true, 1), arr("日", "本語"))
eq(Str.split("日,本,語", ","), arr("日", "本", "語"))
eq(Str.split("один, два, три", ", "), arr("один", "два", "три"))
eq(Str.split("日本語日本語", "本"), arr("日", "語日", "語"))
eq(Str.split("你好。世界。", "。"), arr("你好", "世界", ""))
eq(Str.split(EMOJI, ""), arr("a", "😀", "b"))
ok(Array.is(Str.split("a b", " ")), "split returns an Array")
eq(Str.split("a b", " ").n, 2)

---------------------------------------------------------------------------------------------
T.section("rsplit")
eq(Str.rsplit("Mars,Jupiter,Saturn,Uranus", ",", true, 2), arr("Mars,Jupiter", "Saturn", "Uranus"), "[godot]")
eq(Str.rsplit("One,Two,Three,Four", ",", true, 1), arr("One,Two,Three", "Four"), "docs example")
eq(Str.rsplit("a,b,c", ","), arr("a", "b", "c"))
eq(Str.rsplit("a,,b", ","), arr("a", "", "b"))
eq(Str.rsplit("a,,b", ",", false), arr("a", "b"))
eq(Str.rsplit(",a,", ","), arr("", "a", ""))
eq(Str.rsplit(",a,", ",", false), arr("a"))
eq(Str.rsplit("abc", ","), arr("abc"))
eq(Str.rsplit("abc", ""), arr("a", "b", "c"))
eq(Str.rsplit("abc", "", true, 1), arr("ab", "c"))
eq(Str.rsplit("", ","), arr(""))
eq(Str.rsplit("", ",", false), arr())
eq(Str.rsplit("a::b::c", "::", true, 1), arr("a::b", "c"))
eq(Str.rsplit("a::b::c", "::"), arr("a", "b", "c"))
eq(Str.rsplit("aaa", "aa"), arr("a", ""), "matches are taken from the right")
eq(Str.rsplit("日本語", ""), arr("日", "本", "語"))
eq(Str.rsplit("日,本,語", ",", true, 1), arr("日,本", "語"))
eq(Str.rsplit("один, два, три", ", ", true, 1), arr("один, два", "три"))

---------------------------------------------------------------------------------------------
T.section("split_floats")
do
	local a = Str.split_floats("1.2;2.3 4.5", ";") -- [godot]
	eq(a.n, 2)
	near(a[0], 1.2)
	near(a[1], 2.3)
	eq(Str.split_floats(" -2.0        5", " "), arr(0, -2, 0, 0, 0, 0, 0, 0, 0, 5), "[godot]")
end
eq(Str.split_floats("1,2.5,,3", ","), arr(1, 2.5, 0, 3))
eq(Str.split_floats("1,2.5,,3", ",", false), arr(1, 2.5, 3))
eq(Str.split_floats("", ","), arr(0))
eq(Str.split_floats("", ",", false), arr())
eq(Str.split_floats("1e2;abc;-.5", ";"), arr(100, 0, -0.5))

---------------------------------------------------------------------------------------------
T.section("get_slice / get_slice_count / get_slicec")
do
	local s = "Mars,Jupiter,Saturn,Uranus" -- [godot]
	eq(Str.get_slice(s, ",", 0), "Mars")
	eq(Str.get_slice(s, ",", 1), "Jupiter")
	eq(Str.get_slice(s, ",", 2), "Saturn")
	eq(Str.get_slice(s, ",", 3), "Uranus")
	eq(Str.get_slice(s, ",", 4), "")
	eq(Str.get_slice(s, ",", -1), "")
	eq(Str.get_slice_count(s, ","), 4)
end
eq(Str.get_slice("abc", ",", 0), "abc")
eq(Str.get_slice("abc", ",", 3), "abc", "without any delimiter the whole string is returned for every index")
eq(Str.get_slice("", ",", 0), "")
eq(Str.get_slice("a,b", "", 0), "")
eq(Str.get_slice("a::b::c", "::", 2), "c")
eq(Str.get_slice("a,,b", ",", 1), "")
eq(Str.get_slice("日本,語", ",", 1), "語")
eq(Str.get_slice("я/ты/он", "/", 1), "ты")
eq(Str.get_slice_count("abc", ","), 1)
eq(Str.get_slice_count("", ","), 0)
eq(Str.get_slice_count("abc", ""), 0)
eq(Str.get_slice_count(",", ","), 2)
eq(Str.get_slice_count("日,本,語", ","), 3)
eq(Str.get_slicec("a,b,c", 44, 1), "b")
eq(Str.get_slicec("a,b,c", 44, 2), "c")
eq(Str.get_slicec("a,b,c", 44, 3), "")
eq(Str.get_slicec("abc", 44, 0), "abc")
eq(Str.get_slicec("abc", 44, 1), "", "unlike get_slice")
eq(Str.get_slicec("日。本", 0x3002, 1), "本")

---------------------------------------------------------------------------------------------
T.section("join")
do
	-- [godot]
	eq(Str.join(", ", arr()), "")
	eq(Str.join("", arr()), "")
	eq(Str.join(", ", arr("One")), "One")
	eq(Str.join("", arr("One")), "One")
	eq(Str.join(", ", arr("One", "B", "C")), "One, B, C")
	eq(Str.join("", arr("One", "B", "C")), "OneBC")
	eq(Str.join(", ", arr("One", "B", "C", "")), "One, B, C, ")
	eq(Str.join("", arr("One", "B", "C", "")), "OneBC")
end
eq(Str.join("、", arr("日", "本", "語")), "日、本、語")
eq(Str.join("-", arr(1, 2.5, "x", true)), "1-2.5-x-true", "non-strings are converted like str()")
eq(Str.join("/", { "a", "b" }), "a/b", "plain Lua lists are accepted too")
eq(Str.join(",", Str.split("a,b,c", ",")), "a,b,c")

---------------------------------------------------------------------------------------------
T.section("format")
do
	-- [godot]
	local d = Dictionary.new()
	d.red = 10
	d.green = 20
	d.blue = "bla"
	d.alpha = 0.4
	eq(
		Str.format('red="$red" green="$green" blue="$blue" alpha="$alpha"', d, "$_"),
		'red="10" green="20" blue="bla" alpha="0.4"'
	)
end
eq(Str.format("Hi, {0} v{1}!", arr("Godette", "3.0")), "Hi, Godette v3.0!")
eq(Str.format("{0} {1} {0}", arr("a", "b")), "a b a")
eq(Str.format("{} is {}", arr("x", 5), "{}"), "x is 5", "placeholder without '_': first occurrence each time")
eq(Str.format("Hi, {name} v{version}!", arr(arr("version", "3.0"), arr("name", "Godette"))), "Hi, Godette v3.0!")
eq(Str.format("{a} {b}", arr(arr("a", 1), arr("b", 2, 3))), "1 {b}", "pairs must have exactly two elements")
eq(Str.format("{0}", arr()), "{0}")
eq(Str.format("no placeholders", arr("x")), "no placeholders")
do
	local d = Dictionary.new()
	d.name = "Bob"
	d.age = 5
	eq(Str.format("{name} is {age}", d), "Bob is 5")
	eq(Str.format("{name} {missing}", d), "Bob {missing}")
	local u = Dictionary.new()
	u["имя"] = "Иван"
	u["都市"] = "東京"
	eq(Str.format("{имя} живёт в {都市}", u), "Иван живёт в 東京")
	local n = Dictionary.new()
	n[1] = "one"
	eq(Str.format("{1}!", n), "one!")
	-- replacements are sequential: a value may introduce a later key
	local c = Dictionary.new()
	c.a = "{b}"
	c.b = "x"
	eq(Str.format("{a}", c), "x")
end
eq(Str.format("{0}", "not a container"), "{0}", "invalid values leave the string untouched")

---------------------------------------------------------------------------------------------
T.section("bigrams")
eq(Str.bigrams("abcd"), arr("ab", "bc", "cd"), "[godot]")
eq(Str.bigrams("a"), arr())
eq(Str.bigrams(""), arr())
eq(Str.bigrams("日本語"), arr("日本", "本語"))
eq(Str.bigrams("aбв"), arr("aб", "бв"))

---------------------------------------------------------------------------------------------
T.section("to_int")
do
	-- [godot]
	local inputs = { "1237461283", "- 22", "0", " - 1123412", "", "10_000_000", "-1_2_3_4", "10__000", "  1  2  34 ", "-0", "007", "--45", "---46", "-7-2" }
	local outputs = { 1237461283, -22, 0, -1123412, 0, 10000000, -1234, 10000, 1234, 0, 7, 45, -46, -72 }
	for i, s in inputs do
		eq(Str.to_int(s), outputs[i], "to_int " .. s)
	end
	eq(Str.to_int("0b1011"), 1011)
	eq(Str.to_int("0B1011"), 1011)
	eq(Str.to_int("0x1012"), 1012)
	eq(Str.to_int("0X1012"), 1012)
	eq(Str.to_int("999999999999999999999999999999999999999999999999999999999"), 2 ^ 63, "clamped to INT64_MAX")
	eq(Str.to_int("-999999999999999999999999999999999999999999999999999999999"), -(2 ^ 63), "clamped to INT64_MIN")
end
eq(Str.to_int("123.45"), 123)
eq(Str.to_int("-5.9"), -5)
eq(Str.to_int("abc"), 0)
eq(Str.to_int("12abc"), 12)
eq(Str.to_int("a1b2"), 12)
eq(Str.to_int("1e3"), 13, "the exponent letter is just skipped")
eq(Str.to_int(".5"), 0)
eq(Str.to_int("42"), 42)
eq(Str.to_int("9007199254740993"), 9007199254740992, "beyond 2^53: nearest double")
eq(Str.to_int("日本12語"), 12)

---------------------------------------------------------------------------------------------
T.section("to_float")
do
	-- [godot]
	local inputs = { "-12348298412.2", "0.05", "2.0002", " -0.0001", "0", "000", "123", "0.0", "000.000", "000.007", "234__", "3..14" }
	local outputs = { -12348298412.2, 0.05, 2.0002, -0.0001, 0.0, 0.0, 123.0, 0.0, 0.0, 0.007, 234.0, 3.0 }
	for i, s in inputs do
		near(Str.to_float(s), outputs[i], 1e-12, "to_float " .. s)
	end
	for _, s in { "qwerty", "qwerty123", "0xffff", "0b1010", "--3.13", "__345" } do
		eq(Str.to_float(s) == 0, true, "to_float " .. s)
	end
	eq(Str.to_float("1e308"), 1e308)
	eq(Str.to_float("-1e308"), -1e308)
	eq(Str.to_float("1e309"), math.huge)
	eq(Str.to_float("1e511"), math.huge)
	eq(Str.to_float("-1e309"), -math.huge)
	eq(Str.to_float("1e512"), math.huge)
	eq(Str.to_float("-1e512"), -math.huge)
end
eq(Str.to_float("1e3"), 1000)
eq(Str.to_float("1.5e-3"), 0.0015)
eq(Str.to_float("1E2"), 100)
eq(Str.to_float(".5"), 0.5)
eq(Str.to_float("5."), 5)
eq(Str.to_float("+3.5"), 3.5)
eq(Str.to_float("-.5"), -0.5)
eq(Str.to_float("12xy3"), 12)
eq(Str.to_float("1e"), 1, "exponent without digits is ignored")
eq(Str.to_float("1e+"), 1)
eq(Str.to_float("\t\n 7"), 7)
eq(Str.to_float("."), 0)
eq(Str.to_float(""), 0)
eq(Str.to_float("- 1"), -0.0)
eq(Str.to_float("3.14e+"), 314, "incomplete exponent returns the unscaled mantissa")
eq(Str.to_float(" .2E"), 2)
eq(Str.to_float("000000000000000000002.125"), 0)
eq(Str.to_float("0.000000000000000001"), 0)
eq(Str.to_float("1e-309"), 0)
eq(Str.to_float("3.25abc"), 3.25)
eq(Str.to_float("inf"), 0)
eq(Str.to_float("nan"), 0)

---------------------------------------------------------------------------------------------
T.section("is_valid_*")
do
	-- [godot]
	local data = { "-30", "100", "10.1", "10,1", "1e2", "1e-2", "1e2e3", "0xAB", "AB", "Test1", "1Test", "Test*1", "文字", "1E2", "1E-2" }
	local isint = { true, true, false, false, false, false, false, false, false, false, false, false, false, false, false }
	local ishex = { true, true, false, false, true, false, true, false, true, false, false, false, false, true, false }
	local ishexp = { false, false, false, false, false, false, false, true, false, false, false, false, false, false, false }
	local isflt = { true, true, true, false, true, true, false, false, false, false, false, false, false, true, true }
	local isaid = { false, false, false, false, false, false, false, false, true, true, false, false, false, false, false }
	local isuid = { false, false, false, false, false, false, false, false, true, true, false, false, true, false, false }
	for i, s in data do
		eq(Str.is_valid_int(s), isint[i], "is_valid_int " .. s)
		eq(Str.is_valid_hex_number(s, false), ishex[i], "is_valid_hex_number " .. s)
		eq(Str.is_valid_hex_number(s, true), ishexp[i], "is_valid_hex_number(prefix) " .. s)
		eq(Str.is_valid_float(s), isflt[i], "is_valid_float " .. s)
		eq(Str.is_valid_ascii_identifier(s), isaid[i], "is_valid_ascii_identifier " .. s)
		eq(Str.is_valid_identifier(s), isaid[i], "is_valid_identifier " .. s)
		eq(Str.is_valid_unicode_identifier(s), isuid[i], "is_valid_unicode_identifier " .. s)
	end
end
ok(Str.is_valid_int("+5"))
no(Str.is_valid_int(""))
no(Str.is_valid_int("-"))
no(Str.is_valid_int(" 5"))
no(Str.is_valid_int("5 "))
ok(Str.is_valid_float("5"))
ok(Str.is_valid_float("5."))
ok(Str.is_valid_float(".5"))
ok(Str.is_valid_float("+.5"))
ok(Str.is_valid_float("1e"), "trailing exponent letter is accepted")
no(Str.is_valid_float(""))
no(Str.is_valid_float("."))
no(Str.is_valid_float("-"))
no(Str.is_valid_float("e5"))
no(Str.is_valid_float("1.2.3"))
no(Str.is_valid_float("1e5.5"))
no(Str.is_valid_float("1e--5"))
no(Str.is_valid_float(" 1"))
no(Str.is_valid_float("abc"))
ok(Str.is_valid_hex_number("ff"))
ok(Str.is_valid_hex_number("-0xFF", true))
no(Str.is_valid_hex_number("0x", true))
no(Str.is_valid_hex_number("", false))
no(Str.is_valid_hex_number("-", false))
no(Str.is_valid_hex_number("0XFF", true), "only a lower-case x prefix")
ok(Str.is_valid_identifier("_foo1"))
ok(Str.is_valid_unicode_identifier("猫_9"))
ok(Str.is_valid_unicode_identifier("день1"))
ok(Str.is_valid_unicode_identifier("e\u{301}"))
no(Str.is_valid_unicode_identifier("\u{301}e"))
no(Str.is_valid_unicode_identifier("name😀"))
no(Str.is_valid_unicode_identifier("　"))
no(Str.is_valid_unicode_identifier(""))
no(Str.is_valid_identifier("猫_9"))
no(Str.is_valid_identifier(""))
no(Str.is_valid_identifier("foo bar"))
no(Str.is_valid_identifier("1foo"))
ok(Str.is_valid_html_color("#fff"))
ok(Str.is_valid_html_color("ff00ff"))
ok(Str.is_valid_html_color("#ff00ff80"))
no(Str.is_valid_html_color("#ff00f"))
no(Str.is_valid_html_color("red"))
ok(Str.is_valid_filename("test.tscn"), "[godot]")
no(Str.is_valid_filename("test://.xscn"), "[godot]")
no(Str.is_valid_filename("?tes*t.scn"), "[godot]")
no(Str.is_valid_filename(""))
no(Str.is_valid_filename(" a"))
-- [godot]
ok(Str.is_valid_ip_address("192.168.0.1"))
no(Str.is_valid_ip_address("192.368.0.1"))
ok(Str.is_valid_ip_address("2001:0db8:85a3:0000:0000:8a2e:0370:7334"))
no(Str.is_valid_ip_address("2001:0db8:85j3:0000:0000:8a2e:0370:7334"))
no(Str.is_valid_ip_address("2001:0db8:85f345:0000:0000:8a2e:0370:7334"))
ok(Str.is_valid_ip_address("2001:0db8::0:8a2e:370:7334"))
ok(Str.is_valid_ip_address("::ffff:192.168.0.1"))
no(Str.is_valid_ip_address("1.2.3"))
no(Str.is_valid_ip_address("a.b.c.d"))

---------------------------------------------------------------------------------------------
T.section("hex_to_int / bin_to_int / hex_decode")
do
	-- [godot]
	local inputs = { "0xFFAE", "22", "0", "AADDAD", "0x7FFFFFFFFFFFFFFF", "-0xf", "", "000", "000f", "0xaA", "-ff", "-", "0XFFAE" }
	local outputs = { 0xFFAE, 0x22, 0, 0xAADDAD, 2 ^ 63, -0xf, 0, 0, 0xf, 0xaa, -0xff, 0, 0xFFAE }
	for i, s in inputs do
		eq(Str.hex_to_int(s), outputs[i], "hex_to_int " .. s)
	end
	for _, s in { "qwerty", "QWERTY", "0xqwerty", "0x00qwerty", "qwerty00", "0x", "0x__", "__", "x12", "+", " ff", "ff ", "f f", "+ff", "--0x78" } do
		eq(Str.hex_to_int(s), 0, "hex_to_int " .. s)
	end
	eq(Str.hex_to_int("0xFFFFFFFFFFFFFFFFFFFFFFF"), 2 ^ 63, "clamped to INT64_MAX")
	eq(Str.hex_to_int("-0xFFFFFFFFFFFFFFFFFFFFFFF"), -(2 ^ 63), "clamped to INT64_MIN")
	local bins = { "", "0", "0b0", "0b1", "0b", "1", "0b1010", "-0b11", "-1010", "0b0111111111111111111111111111111111111111111111111111111111111111", "0B1010" }
	local bouts = { 0, 0, 0, 1, 0, 1, 10, -3, -10, 2 ^ 63, 10 }
	for i, s in bins do
		eq(Str.bin_to_int(s), bouts[i], "bin_to_int " .. s)
	end
	for _, s in { "qwerty", "QWERTY", "0bqwerty", "0b00qwerty", "qwerty00", "0x__", "0b__", "__", "b12", "+", "-", "0x12ab", " 11", "11 ", "1 1", "--0b11" } do
		eq(Str.bin_to_int(s), 0, "bin_to_int " .. s)
	end
	eq(Str.bin_to_int("0b" .. string.rep("1", 80)), 2 ^ 63)
	eq(Str.bin_to_int("-0b" .. string.rep("1", 80)), -(2 ^ 63))
end
eq(Str.hex_to_int("ff"), 255)
eq(Str.hex_to_int("-0"), 0)
eq(Str.bin_to_int("101"), 5)
eq(Str.hex_decode("48656c6C6F"), arr(72, 101, 108, 108, 111))
eq(Str.hex_decode(""), arr())
eq(Str.hex_decode("abc"), arr(), "odd length")
eq(Str.hex_decode("zz"), arr())

---------------------------------------------------------------------------------------------
T.section("casecmp_to / nocasecmp_to")
ok(Str.casecmp_to("MoMoNgA", "momonga") ~= 0, "[godot]")
eq(Str.nocasecmp_to("MoMoNgA", "momonga"), 0, "[godot]")
eq(Str.casecmp_to("a", "b"), -1)
eq(Str.casecmp_to("b", "a"), 1)
eq(Str.casecmp_to("abc", "abc"), 0)
eq(Str.casecmp_to("", ""), 0)
eq(Str.casecmp_to("", "a"), -1)
eq(Str.casecmp_to("a", ""), 1)
eq(Str.casecmp_to("abc", "abcd"), -1)
eq(Str.casecmp_to("abd", "abc"), 1)
eq(Str.casecmp_to("Z", "a"), -1)
eq(Str.nocasecmp_to("Z", "a"), 1)
eq(Str.nocasecmp_to("a", "B"), -1)
eq(Str.casecmp_to("あ", "い"), -1)
eq(Str.casecmp_to("z", "あ"), -1)
eq(Str.casecmp_to("日本", "日本語"), -1)
eq(Str.casecmp_to("\u{FFFF}", "\u{10000}"), -1, "code point order")
eq(Str.nocasecmp_to("ПРИВЕТ", "привет"), 0)
eq(Str.nocasecmp_to("привет", "ПРИВЕТ!"), -1)

---------------------------------------------------------------------------------------------
T.section("naturalcasecmp_to / naturalnocasecmp_to / filecasecmp_to")
ok(Str.nocasecmp_to("img2.png", "img10.png") > 0, "[godot]")
ok(Str.naturalnocasecmp_to("img2.png", "img10.png") < 0, "[godot]")
ok(Str.filenocasecmp_to("_img2.png", "img10.png") < 0, "[godot] sorts before letters")
ok(Str.filenocasecmp_to("_img2.png", ".img10.png") > 0, "[godot] sorts after a period")
ok(Str.filenocasecmp_to("img2.png", "img3.png") < 0, "[godot]")
eq(Str.naturalcasecmp_to("img2.png", "img10.png"), -1)
eq(Str.naturalcasecmp_to("img10.png", "img2.png"), 1)
eq(Str.naturalcasecmp_to("1", "2"), -1)
eq(Str.naturalcasecmp_to("10", "9"), 1)
eq(Str.naturalcasecmp_to("a1", "a01"), 0, "leading zeros are ignored")
eq(Str.naturalcasecmp_to("a007b", "a7c"), -1)
eq(Str.naturalcasecmp_to("abc", "abc"), 0)
eq(Str.naturalcasecmp_to("", ""), 0)
eq(Str.naturalcasecmp_to("", "a"), -1)
eq(Str.naturalcasecmp_to("a", ""), 1)
eq(Str.naturalcasecmp_to("a2", "ab"), -1, "digits sort before other characters")
eq(Str.naturalcasecmp_to("ab", "a2"), 1)
eq(Str.naturalcasecmp_to("a", "A"), 1)
eq(Str.naturalnocasecmp_to("a", "A"), 0)
eq(Str.naturalnocasecmp_to("File10", "file9"), 1)
eq(Str.naturalcasecmp_to(".a", "a"), -1, "a leading period sorts first")
eq(Str.naturalcasecmp_to("a", ".a"), 1)
eq(Str.naturalcasecmp_to(".a", ".a"), 0)
eq(Str.naturalcasecmp_to("第2章", "第10章"), -1)
eq(Str.naturalcasecmp_to("глава10", "глава9"), 1)
eq(Str.naturalnocasecmp_to("ГЛАВА2", "глава10"), -1)
eq(Str.filecasecmp_to("_a", "a"), -1)
eq(Str.filecasecmp_to("a", "_a"), 1)
eq(Str.filecasecmp_to("_a", "_b"), -1)
eq(Str.filecasecmp_to("a2", "a10"), -1)

---------------------------------------------------------------------------------------------
T.section("similarity")
ok(Str.similarity("Test", "West") > Str.similarity("Test", "Toad"), "[godot]")
eq(Str.similarity("Test", "West"), 0.6666666865348816, "32-bit float like Godot")
eq(Str.similarity("abc", "abc"), 1)
eq(Str.similarity("", ""), 1)
eq(Str.similarity("a", "b"), 0)
eq(Str.similarity("ab", "cd"), 0)
eq(Str.similarity("日本語", "日本人"), 0.5)
eq(Str.similarity("привет", "привет"), 1)

---------------------------------------------------------------------------------------------
T.section("hash")
eq(Str.hash(""), 5381)
eq(Str.hash("a"), 177670)
eq(Str.hash("Test"), 2089606213)
eq(Str.hash("West"), 2089714024)
eq(Str.hash("hello world"), 894552257)
eq(Str.hash("Godot"), 222454306)
eq(Str.hash("日本語"), 222690644, "hashes code points, not bytes")
eq(Str.hash("привет"), 1052855717)
eq(Str.hash(EMOJI), 197723624)
ok(Str.hash("Test") == Str.hash("Test"), "[godot]")
ok(Str.hash("Test") ~= Str.hash("West"), "[godot]")

---------------------------------------------------------------------------------------------
T.section("md5 / sha1 / sha256")
do
	-- reference digests computed with Python's hashlib
	local vectors = {
		{ "", "d41d8cd98f00b204e9800998ecf8427e", "da39a3ee5e6b4b0d3255bfef95601890afd80709", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
		{ "a", "0cc175b9c0f1b6a831c399e269772661", "86f7e437faa5a7fce15d1ddcb9eaeaea377667b8", "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb" },
		{ "abc", "900150983cd24fb0d6963f7d28e17f72", "a9993e364706816aba3e25717850c26c9cd0d89d", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
		{ "Godot", "4a336d087aeb0390da10ee2ea7cb87f8", "a1e91f39b9fce6a9998b14bdbe2aa2b39dc2d201", "2a02b2443f7985d89d09001086ae3dcfa6eb0f55c6ef170715d42328e16e6cb8" },
		{ "hello world", "5eb63bbbe01eeed093cb22bb8f5acdc3", "2aae6c35c94fcfb415dbe95f408b9ce91ee846ed", "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9" },
		{ JA, "291a033f45232d75458716bcc03d90a0", "6601987c00d1704a2ff441f8e255f419e89b21b6", "8ad066c6ca423017415d5bb0ae118c6a8ec6c1da0e02a3257afbd7813e1119fa" },
		{ RU, "0d171f26ea8de897e8aeb0c261b70c7f", "e83ce120d45715e221066ec07efb3e2c4bb7572d", "527c01ee137e87eaba739dc590ea562e9114057d3f7aba84ff429ba8ccf3b6ad" },
		{ string.rep("a", 55), "ef1772b6dff9a122358552954ad0df65", "c1c8bbdc22796e28c0e15163d20899b65621d65a", "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318" },
		{ string.rep("a", 56), "3b0c8ac703f828b04c6c197006d17218", "c2db330f6083854c99d4b5bfb6e8f29f201be699", "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a" },
		{ string.rep("a", 57), "652b906d60af96844ebd21b674f35e93", "f08f24908d682555111be7ff6f004e78283d989a", "f13b2d724659eb3bf47f2dd6af1accc87b81f09f59f2b75e5c0bed6589dfe8c6" },
		{ string.rep("a", 63), "b06521f39153d618550606be297466d5", "03f09f5b158a7a8cdad920bddc29b81c18a551f5", "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34" },
		{ string.rep("a", 64), "014842d480b571495a4a0363793f7367", "0098ba824b5c16427bd7a1122a5a442a25ec644d", "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb" },
		{ string.rep("a", 65), "c743a45e0d2e6a95cb859adae0248435", "11655326c708d70319be2610e8a57d9a5b959d3b", "635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0" },
		{ string.rep("a", 119), "8a7bd0732ed6a28ce75f6dabc90e1613", "ee971065aaa017e0632a8ca6c77bb3bf8b1dfc56", "31eba51c313a5c08226adf18d4a359cfdfd8d2e816b13f4af952f7ea6584dcfb" },
		{ string.rep("a", 120), "5f61c0ccad4cac44c75ff505e1f1e537", "f34c1488385346a55709ba056ddd08280dd4c6d6", "2f3d335432c70b580af0e8e1b3674a7c020d683aa5f73aaaedfdc55af904c21c" },
		{ string.rep("ab", 500), "d680e0fe66a627955231364403c30efb", "addbf38e756a7e6327701b9358d15d9fb84c285d", "bd224a350e0aa49ca9e089f136c4dc8fc22c785afb474b5abe0e94d0e9f60aee" },
	}
	for _, v in vectors do
		local label = #v[1] > 24 and (#v[1] .. " bytes") or v[1]
		eq(Str.md5_text(v[1]), v[2], "md5 " .. label)
		eq(Str.sha1_text(v[1]), v[3], "sha1 " .. label)
		eq(Str.sha256_text(v[1]), v[4], "sha256 " .. label)
	end
	-- [godot] buffers
	eq(
		Str.sha1_buffer("Godot"),
		arr(0xA1, 0xE9, 0x1F, 0x39, 0xB9, 0xFC, 0xE6, 0xA9, 0x99, 0x8B, 0x14, 0xBD, 0xBE, 0x2A, 0xA2, 0xB3, 0x9D, 0xC2, 0xD2, 0x01)
	)
	eq(
		Str.sha256_buffer("Godot"),
		arr(
			0x2A, 0x02, 0xB2, 0x44, 0x3F, 0x79, 0x85, 0xD8, 0x9D, 0x09, 0x00, 0x10, 0x86, 0xAE, 0x3D, 0xCF,
			0xA6, 0xEB, 0x0F, 0x55, 0xC6, 0xEF, 0x17, 0x07, 0x15, 0xD4, 0x23, 0x28, 0xE1, 0x6E, 0x6C, 0xB8
		)
	)
	eq(
		Str.md5_buffer("Godot"),
		arr(0x4A, 0x33, 0x6D, 0x08, 0x7A, 0xEB, 0x03, 0x90, 0xDA, 0x10, 0xEE, 0x2E, 0xA7, 0xCB, 0x87, 0xF8)
	)
end

---------------------------------------------------------------------------------------------
T.section("c_escape / c_unescape / json_escape")
do
	local s = "\\1\a2\b\f3\n45\r6\t7\v8'9?0\"" -- [godot]
	eq(Str.c_unescape(Str.c_escape(s)), s)
end
eq(Str.c_escape('a\nb\t"c"\\'), 'a\\nb\\t\\"c\\"\\\\')
eq(Str.c_escape("it's"), "it\\'s")
eq(Str.c_escape("日本\n語"), "日本\\n語")
eq(Str.c_escape("plain"), "plain")
eq(Str.c_unescape("a\\nb\\tc"), "a\nb\tc")
eq(Str.c_unescape('\\"x\\"'), '"x"')
eq(Str.c_unescape("a\\\\1"), "a\\1")
-- Godot applies the replacements one after the other, so an escaped backslash followed by
-- a letter is mis-read: these two results are Godot's actual (quirky) output.
eq(Str.c_unescape("\\\\n"), "\\\n")
eq(Str.c_unescape("a\\\\b"), "a\\\b")
eq(Str.c_unescape("no escapes"), "no escapes")
eq(Str.json_escape('a"b\\c\n'), 'a\\"b\\\\c\\n')
eq(Str.json_escape("tab\there"), "tab\\there")
eq(Str.json_escape("it's / fine"), "it's / fine")
eq(Str.json_escape("日本語"), "日本語")

---------------------------------------------------------------------------------------------
T.section("xml_escape / xml_unescape")
do
	local s = "\"Test\" <test@test&'test'>" -- [godot]
	eq(Str.xml_unescape(Str.xml_escape(s, true)), s)
	eq(Str.xml_unescape(Str.xml_escape(s, false)), s)
	eq(Str.xml_unescape("&quot;&amp;&apos;&lt;&gt;"), "\"&'<>")
	eq(Str.xml_unescape("&#x41;&#66;"), "AB")
	eq(Str.xml_unescape("&#0;&x#0;More text"), "&#0;&x#0;More text")
	eq(Str.length(Str.xml_unescape("&#xFFFFFFFF;")), 1)
	eq(Str.length(Str.xml_unescape("&#4294967295;")), 1)
	eq(Str.xml_unescape("&#xFFFFFFFFF;"), "&#xFFFFFFFFF;")
	eq(Str.xml_unescape("&#4294967296;"), "&#4294967296;")
	eq(Str.xml_unescape("&#66"), "&#66")
	eq(Str.xml_unescape("&#x41"), "&#x41")
	eq(Str.xml_unescape("&#x41SomeIrrelevantText;"), "&#x41SomeIrrelevantText;")
	eq(Str.xml_unescape("&#66SomeIrrelevantText;"), "&#66SomeIrrelevantText;")
end
eq(Str.xml_escape('<a href="x">&\''), '&lt;a href="x"&gt;&amp;\'')
eq(Str.xml_escape('<a href="x">&\'', true), "&lt;a href=&quot;x&quot;&gt;&amp;&apos;")
eq(Str.xml_escape("日本語 & co"), "日本語 &amp; co")
eq(Str.xml_unescape("&#26085;&#x672C;&#x8a9e;"), "日本語")
eq(Str.xml_unescape("a &amp;&amp; b"), "a && b")
eq(Str.xml_unescape("&unknown; &amp"), "&unknown; &amp")
eq(Str.xml_unescape("&#x;&#;"), "&#x;&#;")
eq(Str.xml_unescape("&#x0041;"), "A")
eq(Str.xml_unescape("&amp;lt;"), "&lt;", "single pass")

---------------------------------------------------------------------------------------------
T.section("uri_encode / uri_decode")
do
	-- [godot]
	local s = "Godot Engine:'docs'"
	local t = "Godot%20Engine%3A%27docs%27"
	local x1 = "T%C4%93%C5%A1t"
	local x3 = "Tēšt"
	eq(Str.uri_decode(x1), x3)
	eq(Str.uri_decode(x1 .. x3), x3 .. x3)
	eq(Str.uri_encode(x3), x1)
	eq(Str.uri_encode(s), t)
	eq(Str.uri_decode(t), s)
	eq(Str.uri_file_decode("file+name"), "file+name")
	eq(Str.uri_decode("file+name"), "file name")
end
eq(Str.uri_encode("a b&c=d/é"), "a%20b%26c%3Dd%2F%C3%A9")
eq(Str.uri_encode("a-b_c.d~e"), "a-b_c.d~e")
eq(Str.uri_encode("日本"), "%E6%97%A5%E6%9C%AC")
eq(Str.uri_encode(""), "")
eq(Str.uri_decode("%E6%97%A5%E6%9C%AC"), "日本")
eq(Str.uri_decode("%41%42"), "AB")
eq(Str.uri_decode("%EF%BB%BFtext"), "text")
eq(Str.uri_decode("ab%00cd"), "ab")
eq(Str.uri_decode("%FFx"), "�x")
eq(Str.uri_decode("%E2%82%41"), "�A")
eq(Str.uri_decode("%E2%82"), "��")
eq(Str.uri_decode("%C0%80"), "��")
eq(Str.uri_decode("%F0%9F%99%81"), "🙁")
eq(Str.uri_decode("100%"), "100%")
eq(Str.uri_decode("%4"), "%4")
eq(Str.uri_decode("%zz"), "%zz")
eq(Str.uri_decode("%4a"), "4a", "lower-case hex digits are not decoded and the '%' is dropped (Godot quirk)")
eq(Str.uri_decode("a%20b+c"), "a b c")
eq(Str.uri_file_decode("a%20b+c"), "a b+c")

---------------------------------------------------------------------------------------------
T.section("paths")
do
	-- [godot]
	local path = { "C:\\Godot\\project\\test.tscn", "/Godot/project/test.xscn", "../Godot/project/test.scn", "Godot\\test.doc", "C:\\test.", "res://test", "user://test", "/.test" }
	local base_dir = { "C:\\Godot\\project", "/Godot/project", "../Godot/project", "Godot", "C:\\", "res://", "user://", "/" }
	local base_name = { "C:\\Godot\\project\\test", "/Godot/project/test", "../Godot/project/test", "Godot\\test", "C:\\test", "res://test", "user://test", "/" }
	local ext = { "tscn", "xscn", "scn", "doc", "", "", "", "test" }
	local file = { "test.tscn", "test.xscn", "test.scn", "test.doc", "test.", "test", "test", ".test" }
	local simplified = { "C:/Godot/project/test.tscn", "/Godot/project/test.xscn", "../Godot/project/test.scn", "Godot/test.doc", "C:/test.", "res://test", "user://test", "/.test" }
	local absolute = { true, true, false, false, true, true, true, true }
	for i, p in path do
		eq(Str.get_base_dir(p), base_dir[i], "get_base_dir " .. p)
		eq(Str.get_basename(p), base_name[i], "get_basename " .. p)
		eq(Str.get_extension(p), ext[i], "get_extension " .. p)
		eq(Str.get_file(p), file[i], "get_file " .. p)
		eq(Str.is_absolute_path(p), absolute[i], "is_absolute_path " .. p)
		eq(Str.is_relative_path(p), not absolute[i], "is_relative_path " .. p)
		eq(Str.simplify_path(p), simplified[i], "simplify_path " .. p)
		local sp = Str.simplify_path(p)
		eq(Str.path_join(Str.get_base_dir(sp), file[i]), sp, "base_dir.path_join(file) " .. p)
	end
	eq(Str.simplify_path("res://folder/../folder/../texture.png"), "res://texture.png")
	eq(Str.simplify_path("res://folder/sub/../../texture.png"), "res://texture.png")
	eq(Str.simplify_path("res://../../texture.png"), "res://../../texture.png")
end
eq(Str.get_file("res://scenes/level.tscn"), "level.tscn")
eq(Str.get_file("level.tscn"), "level.tscn")
eq(Str.get_file("res://scenes/"), "")
eq(Str.get_file("res://データ/日本語.txt"), "日本語.txt")
eq(Str.get_extension("res://a.b/c"), "", "a period in a directory name is not an extension")
eq(Str.get_extension("archive.tar.gz"), "gz")
eq(Str.get_extension("noext"), "")
eq(Str.get_extension("res://データ/日本語.txt"), "txt")
eq(Str.get_basename("archive.tar.gz"), "archive.tar")
eq(Str.get_basename("res://a.b/c"), "res://a.b/c")
eq(Str.get_basename("res://データ/日本語.txt"), "res://データ/日本語")
eq(Str.get_base_dir("res://scenes/level.tscn"), "res://scenes")
eq(Str.get_base_dir("res://level.tscn"), "res://")
eq(Str.get_base_dir("level.tscn"), "")
eq(Str.get_base_dir("/usr/lib/x.so"), "/usr/lib")
eq(Str.get_base_dir("//server/share/dir/file.txt"), "//server/share/dir")
eq(Str.get_base_dir("res://データ/日本語.txt"), "res://データ")
eq(Str.path_join("res://scenes", "level.tscn"), "res://scenes/level.tscn")
eq(Str.path_join("res://scenes/", "level.tscn"), "res://scenes/level.tscn")
eq(Str.path_join("res://scenes", "/level.tscn"), "res://scenes/level.tscn")
eq(Str.path_join("", "level.tscn"), "level.tscn")
eq(Str.path_join("a", ""), "a/")
eq(Str.path_join("データ", "日本語.txt"), "データ/日本語.txt")
eq(Str.simplify_path("./a/./b//c/../d"), "a/b/d")
eq(Str.simplify_path("a/../.."), "..")
eq(Str.simplify_path("/a/b/../c/"), "/a/c")
eq(Str.simplify_path("res://a//b/./c"), "res://a/b/c")
eq(Str.simplify_path("C:/a/../b"), "C:/b")
eq(Str.simplify_path("//server/share/../x"), "//server/x")
eq(Str.simplify_path(""), "")
ok(Str.is_absolute_path("/"))
ok(Str.is_absolute_path("\\"))
no(Str.is_absolute_path(""))
no(Str.is_absolute_path("a"))
ok(Str.is_absolute_path("res://x"))
no(Str.is_absolute_path("dir/file"))
ok(Str.is_relative_path("dir/file"))
ok(Str.is_relative_path(""))

---------------------------------------------------------------------------------------------
T.section("validate_node_name / validate_filename")
-- [godot]
eq(Str.validate_node_name("12345"), "12345")
eq(Str.validate_node_name("Name with spaces"), "Name with spaces")
eq(Str.validate_node_name("Name with kana ゴドツ"), "Name with kana ゴドツ")
eq(Str.validate_node_name("Name with invalid characters :.@%removed!"), "Name with invalid characters ____removed!")
eq(Str.validate_node_name('a/b"c'), "a_b_c")
eq(Str.validate_filename(' a:b/c\\d?e*f"g|h%i<j>k '), "a_b_c_d_e_f_g_h_i_j_k")
eq(Str.validate_filename("日本語.txt"), "日本語.txt")

---------------------------------------------------------------------------------------------
T.section("buffers")
eq(Str.to_utf8_buffer("abc"), arr(97, 98, 99))
eq(Str.to_utf8_buffer(""), arr())
eq(Str.to_utf8_buffer("é日"), arr(0xC3, 0xA9, 0xE6, 0x97, 0xA5))
eq(Str.to_ascii_buffer("abc"), arr(97, 98, 99))
eq(Str.to_ascii_buffer("aé日b"), arr(97, 0x20, 0x20, 98), "non-ASCII characters become a space")
eq(Str.to_utf16_buffer("a日😀"), arr(0x61, 0x00, 0xE5, 0x65, 0x3D, 0xD8, 0x00, 0xDE))
eq(Str.to_utf32_buffer("a日"), arr(0x61, 0, 0, 0, 0xE5, 0x65, 0, 0))
eq(Str.to_utf8_buffer(JA):get_string_from_utf8(), JA, "round trip through get_string_from_utf8")
ok(ByteArray.is(Str.to_utf8_buffer("x")))

---------------------------------------------------------------------------------------------
T.section("static: num")
-- [godot]
eq(Str.num(0), "0.0")
eq(Str.num(-0.0), "-0.0")
eq(Str.num(3.141593), "3.141593")
eq(Str.num(3.141593, 3), "3.142")
eq(Str.num(42.100023, 4), "42.1")
eq(Str.num(0.0000012345432123454321, -1), "0.00000123454321")
eq(Str.num(0.0000012345432123454321), "0.00000123454321")
eq(Str.num(-0.0000012345432123454321), "-0.00000123454321")
eq(Str.num(-10000.0000012345432123454321), "-10000.0000012345")
eq(Str.num(0.0000000000012345432123454321), "0.00000000000123")
eq(Str.num(0.0000000000012345432123454321, 3), "0.0")
eq(Str.num(0.0000056789876567898765), "0.00000567898766")
eq(Str.num(10000.000005678999999999), "10000.000005679")
eq(Str.num(42.12999999, 6), "42.13")
eq(#Str.num(0.00000123456789987654321123456789987654321, 32), 34)
eq(#Str.num(0.00000123456789987654321123456789987654321, 42), 34)
eq(#Str.num(10000.00000123456789987654321123456789987654321, 42), 38)
-- derived
eq(Str.num(3), "3.0")
eq(Str.num(-7), "-7.0")
eq(Str.num(1.5), "1.5")
eq(Str.num(3.14159, 2), "3.14")
eq(Str.num(2.6, 0), "3", "zero decimals: no period at all")
eq(Str.num(-2.4, 0), "-2")
eq(Str.num(123456789012345680, 2), "123456789012345680.0")
eq(Str.num(1e20), "100000000000000000000.0")
eq(Str.num(0 / 0), "nan")
eq(Str.num(math.huge), "inf")
eq(Str.num(-math.huge), "-inf")

---------------------------------------------------------------------------------------------
T.section("static: num_int64 / num_uint64 / chr / char / ord / humanize_size")
-- [godot]
eq(Str.num_int64(3141593), "3141593")
eq(Str.num_int64(-3141593), "-3141593")
eq(Str.num_int64(0xA141593, 16), "a141593")
eq(Str.num_int64(0xA141593, 16, true), "A141593")
eq(Str.num_int64(3141593, 1), "")
eq(Str.num_int64(3141593, 37), "")
eq(Str.num_uint64(4294967295), "4294967295")
eq(Str.num_uint64(0xF141593, 16), "f141593")
eq(Str.num_uint64(0xF141593, 16, true), "F141593")
eq(Str.num_uint64(4294967295, 1), "")
eq(Str.num_uint64(4294967295, 37), "")
eq(Str.chr(72), "H")
eq(Str.unicode_at(Str.chr(0x3012), 0), 0x3012)
eq(Str.unicode_at(Str.chr(0xd812), 0), 0xfffd, "unpaired surrogate")
eq(Str.unicode_at(Str.chr(0x20d812), 0), 0xfffd, "outside the Unicode range")
eq(Str.humanize_size(1000), "1000 B")
eq(Str.humanize_size(1025), "1.00 KiB")
eq(Str.humanize_size(1025300), "1001.2 KiB")
eq(Str.humanize_size(100523550), "95.86 MiB")
eq(Str.humanize_size(5345555000), "4.97 GiB")
-- derived
eq(Str.num_int64(0), "0")
eq(Str.num_int64(255, 2), "11111111")
eq(Str.num_int64(-255, 16), "-ff")
eq(Str.num_int64(35, 36), "z")
eq(Str.num_int64(35, 36, true), "Z")
eq(Str.num_int64(3.9), "3", "truncated like an int parameter")
eq(Str.num_int64(-3.9), "-3")
eq(Str.num_int64(2 ^ 53), "9007199254740992")
eq(Str.num_uint64(0, 2), "0")
eq(Str.num_uint64(-1, 16), "ffffffffffffffff")
eq(Str.num_uint64(-2, 10), "18446744073709551614")
eq(Str.num_int64(2 ^ 62, 36), "z1ci99jj7474")
eq(Str.num_int64(2 ^ 60, 3), "21200101122222021102111220121112212101")
eq(Str.num_int64(-(2 ^ 63), 16), "-8000000000000000")
eq(Str.chr(0), "")
eq(Str.chr(65), "A")
eq(Str.chr(0x65E5), "日")
eq(Str.chr(0x1F600), "😀")
eq(Str.char(0x44F), "я")
eq(Str.ord("A"), 65)
eq(Str.ord("日"), 0x65E5)
eq(Str.ord("😀"), 0x1F600)
T.raises(function()
	return Str.ord("ab")
end, "length 1")
T.raises(function()
	return Str.ord("")
end, "length 1")
eq(Str.humanize_size(0), "0 B")
eq(Str.humanize_size(-1), "16.00 EiB")
eq(Str.humanize_size(1024), "1024 B", "strictly greater than 1024 switches unit")
eq(Str.humanize_size(1536), "1.50 KiB")
eq(Str.humanize_size(1024 * 1024 * 150), "150.0 MiB")
eq(Str.humanize_size(1024 ^ 4 * 3), "3.00 TiB")

---------------------------------------------------------------------------------------------
T.section("module shape")
ok(type(Str.__static) == "table")
for name in Str.__static do
	ok(type(Str[name]) == "function", "static " .. name)
end
do
	-- every method requested by the port brief exists
	local required = {
		"length", "is_empty", "substr", "left", "right", "find", "findn", "rfind", "rfindn", "contains", "containsn",
		"begins_with", "ends_with", "is_subsequence_of", "count", "countn", "replace", "replacen", "insert", "erase",
		"reverse", "repeat", "to_upper", "to_lower", "capitalize", "to_snake_case", "to_camel_case", "to_pascal_case",
		"strip_edges", "lstrip", "rstrip", "trim_prefix", "trim_suffix", "strip_escapes", "split", "rsplit",
		"split_floats", "get_slice", "get_slice_count", "join", "format", "pad_zeros", "pad_decimals", "lpad", "rpad",
		"to_int", "to_float", "is_valid_int", "is_valid_float", "is_valid_identifier", "is_valid_hex_number",
		"hex_to_int", "bin_to_int", "casecmp_to", "nocasecmp_to", "naturalcasecmp_to", "naturalnocasecmp_to",
		"similarity", "unicode_at", "hash", "md5_text", "sha256_text", "c_escape", "c_unescape", "json_escape",
		"xml_escape", "xml_unescape", "uri_encode", "uri_decode", "get_file", "get_basename", "get_extension",
		"get_base_dir", "path_join", "simplify_path", "is_absolute_path", "is_relative_path", "validate_node_name",
		"validate_filename", "dedent", "indent", "to_utf8_buffer", "to_ascii_buffer", "bigrams", "match", "matchn",
		"num", "num_int64", "chr", "humanize_size", "char", "ord",
	}
	for _, name in required do
		ok(type(Str[name]) == "function", "Str." .. name .. " exists")
	end
end

T.finish("str_test")
