extends SceneTree
# Reference data for RegEx: patterns with subjects, and what searching and replacing give.
# Run by tests/make_refs.py, which passes the output path as the argument.

# [pattern, subjects...]
const SEARCHES := [
	["_?[0-9]+$", "rocks_02", "rocks12", "rocks", "a_1b_22", "7\n", "7\n\n"],
	["", "", "ab"], ["a", "", "banana"], ["a*", "baaac"], ["a*?", "baaac"], ["a+?", "baaac"], ["a??b", "aab"],
	["(a|ab)(c|bcd)(d*)", "abcd"], ["(a|ab)(?:c|bcd)(d*)$", "abcd"], ["x|y||z", "zyx"],
	["(a+|b+)*c", "aabbac", "aabb"], ["(a*)*", "aab"], ["(a*)+", "b"], ["(a|b)*?c", "ababc"], ["(?:a|(b))*", "aba"],
	["(a){2}", "aaaaa"], ["(ab){2,}", "ababab"], ["(ab){1,2}?", "ababab"], ["a{,2}", "aaaa"], ["a{2", "a{2"], ["a{ 1, 2 }b", "aab"],
	["a{0}b", "ab"], ["(a){0}b", "ab"], ["(?:a?){3}a", "aaa"], ["(?:){3}b", "b"], ["(a?)*?b", "aab"], ["(a?){2,3}b", "ab"],
	["a++a", "aaa"], ["a++b", "aab"], ["a*+", "aa"], ["(?>a+|b)b", "aab", "ab"], ["(?>a|ab)c", "abc"], ["a?+a", "a", "aa"], ["a{1,2}+a", "aa", "aaa"],
	["(?=(\\w+))\\w", "word"], ["\\w+(?=;)", "one;two"], ["foo(?!bar)", "foobar foobaz"], ["(?<=\\$)\\d+", "$12 13"],
	["(?<!a)b", "ab bb"], ["(?<=ab|c)d", "abd cd bd"], ["(?<=^|,)x", "x,x"], ["(?!(a))b\\1?", "b"], ["(?<=a{1,3})b", "aaab"], ["(?<=(a+))b", "aaab"],
	["(?<=a*?)b", "ab"], ["(?=a*)", "ba"], ["(?:(?=(a+))a)+", "aaa"], ["(?<=(?=b)b)c", "bc"], ["(?<=\\d(?=b))b", "1b"],
	["^a", "a\na"], ["(?m)^a", "a\na\nb\na"], ["(?m)^", "a\nb\n"], ["(?m)$", "a\nb\n"], ["$", "a\nb\n"], ["a\\Z", "a\n", "a"], ["a\\z", "a\n", "a"],
	["\\Aa", "aa"], ["\\Ga", "aab"], ["\\bw", "w ww"], ["\\Bw", "w ww"], ["\\w+\\b", "né a"], [".", "a\n\r\u2028b"], ["(?s).", "\na"], ["\\N", "\nb"],
	["\\R", "\r\n\n\r\u2028x"], ["\\R\\n", "\r\n"], ["foo\\Kbar", "foobar"], ["(?:\\Ka)+", "aaa"], ["a\\K", "aa"], ["(?=ab\\K)", "ab"],
	["(\\w)\\1", "aabbc"], ["(a)?\\1b", "ab", "aab"], ["(a)|b\\1", "b"], ["(?i)(a)\\1", "aA"], ["(a)(?i)\\1", "aA"], ["(\\w)(\\w)\\g{-1}", "abb"],
	["(\\w)\\g1", "aa"], ["(a)\\g{1}1", "aa1"], ["(?<n>a|b)\\k<n>", "abb"], ["(?'n'a)\\k'n'", "aa"], ["(?P<n>a)(?P=n)", "aa"], ["(?<n>a)\\k{n}\\g{n}", "aaa"],
	["(\\2b|(a))+", "aab"], ["(\\1a|b)+", "bba"], ["\\g{+1}|(a)", "a"], ["(?:(\\w)|\\1!)+", "ab!b!"],
	["(?<year>\\d+)-(?<month>\\d+)?", "2020-12", "2020-"], ["(?<b>x)|(?<a>y)", "y", "x"], ["(?<n>a)|(?<n>b)", "b", "a"], ["(?:(?<n>a)|(?<n>b))\\k<n>", "bb", "ab"],
	["[abc]+", "xcabx"], ["[^abc]+", "abxyé\nc"], ["[]a]+", "a]"], ["[^]a]", "a]b"], ["[a-]+", "a-b"], ["[-a]+", "a-b"], ["[a\\-c]+", "abc-"],
	["[\\w.]+", "a.b c"], ["[\\W]", "a é"], ["[^\\W\\d]+", "1ab2"], ["[[:alpha:]_]+", "1a_b"], ["[[:^digit:]]+", "1ab"], ["[[:punct:]]+", "a.,!b"],
	["[[:upper:][:digit:]]+", "aB1"], ["(?i)[[:upper:]]+", "aB1"], ["[\\x41-\\x{43}]+", "zABCD"], ["[\\b]", "a\bb"], ["[\\101]", "A"], ["[a[]+", "[a]"], ["[[:a]+", ":[a"],
	["[à-ü]+", "xéèz"], ["[^é]", "éa"], ["[\\h]", "a\u00a0"], ["[^a-zÀ-ž]", "aÀĀž!"], ["[^\u0400-\u04ff\u0100-\u0200]+", "ā\u0300\u0250я\u0500"],
	["[^\u0400-\u04ff\u0410-\u0420]", "\u0450\u0500"], ["(?i)[[:^lower:]]+", "aB1c"], ["(?i)[^[:lower:]]+", "aB1c"],
	["(a+)*ab", "aab"], ["(?>(a))b|ac", "ac"], ["(?!(a))x|a", "a"], ["(\\w)\\1", "aA"],
	["é+", "caféé"], ["(?i)É", "é"], ["(?i)straße", "STRAßE"], ["🏠.", "a🏠b"], ["\\x{1F3E0}", "🏠"], ["\\w", "é1"], ["\\s+", "a \t\n\u000c\r\u00a0"],
	["\\d\\D", "12a"], ["\\h+\\H", "\t \u3000x"], ["\\v\\V", "\n\u2029x"], ["\\S+", " ab "], ["\\W+", "a -b"],
	["(?i)ab", "AB aB"], ["(?i:a)b", "Ab AB"], ["a(?i)b|c", "aB C"], ["(a(?i)b)c", "aBc aBC"], ["(?i)a(?-i)b", "Ab AB"], ["(?i-s:a.)", "A\n AB"], ["(?i)(?^:a)b", "aB AB"],
	["(?x) a b # note\n c", "abc"], ["(?x)a\\ b[ c]", "a b "], ["(?x)a +", "aaa"], ["a(?#note)b", "ab"], ["(?U)a+", "aaa"], ["(?U)a+?", "aaa"], ["(?n)(a)(?<b>b)", "ab"],
	["\\Qa.b*\\E+", "a.b**"], ["\\Qa.b", "a.b"], ["a\\Eb", "ab"], ["\\Q\\Ea", "a"], ["\\.\\*\\\\", ".*\\"], ["\\x61\\t\\n\\r\\f\\e\\a\\0", "a\t\n\r\u000c\u001b\u0007"],
	["\\141\\012", "a\n"], ["\\o{141}", "a"], ["\\cA", "\u0001"], ["\\c[", "\u001b"], ["\\x4", "\u0004"], ["(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)\\10", "abcdefghijj"], ["\\60", "0"], ["\\075", "="],
	["]", "]"], ["}", "}"], ["{", "{"], ["{a", "{a"], ["a{,}", "a{,}"], ["a{1,x}", "a{1,x}"], ["\\-\\_", "-_"],
	["(?:a+)+b", "aaaaaaaab"], ["(x+x+)+y", "xxxxxxxy", "xxxxxx"], ["((a)|(b))+", "ab"], ["((a)|b)+", "ab"], ["(?:(a)|b)*\\1", "abaa"], ["(a(b)?)+", "aba"], ["(?:(a)(b)?)+$", "aba"],
	["^(?:(\\w+)\\s*=\\s*(\"[^\"]*\"|\\S+))$", "name = \"a b\"", "x=1", "x="], ["\\[(\\/?)(\\w+)[^\\]]*\\]", "[b]bold[/b] [color=red]x"], ["(\\d+)\\.(\\d+)(?:\\.(\\d+))?", "v1.20 2.3.4"],
	["((?:[^()]|\\([^()]*\\))*)", "a(b)c)"], ["(?=.*\\d)(?=.*[a-z])\\w{4,}", "abc1 zzzz"], ["(a(?=b)|b)*", "abab"], ["(?!a|b)\\w", "abc"], ["(?:(?!--).)*", "ab--c"],
]
# Patterns that are not valid ones, and some that look like it.
const COMPILED := [
	"(", ")", "a)", "(a", "[a", "[]", "[^]", "*", "+a", "?", "a**", "a+*", "a{2}{3}", "a{3,2}", "a{65536}", "a{65535}", "{2}", "(?", "(?<", "(?<n", "(?<1>a)", "(?<>a)", "(?z)", "(?i",
	"\\", "[\\", "\\1", "(a)\\2", "\\8", "\\k<n>", "\\k", "\\g", "\\g0", "\\g{0}", "\\g{a}", "\\y", "\\i", "\\M", "[\\y]", "[b-a]", "[\\d-z]", "[a-\\d]", "[a-[:digit:]]", "[[:digit:]-z]", "[\\d-]", "[[:nope:]]",
	"(?<=a+)b", "(?<=a{1,300})b", "(?<=a{1,200})b", "\\x{}", "\\x{zz}", "\\x{41", "\\o{9}", "^*", "$+", "\\b+", "(?=a)*b", "(?<=a)+b", "a|*", "(|a)", "()", "(?:)", "(?i)", "(?i)*", "\\K+", "\\A?", "\\R+", "\\N{2}",
	"(*foo)", "(?#a", "\\c", "\\cé", "\\é", "é*", "(?P=n)", "(?P<n>a)(?P=n)", "\\G*", "[z-\\x{100}]", "a{1}?", "a{1}+", "a{1}+?", "a*??", "\\Qa\\E*", "\\E*", "(?-i)", "(?i-m)", "(?^i)",
]
# [pattern, replacement, subject, all?, from?, end?]
const REPLACEMENTS := [
	["_?[0-9]+$", "", "rocks_02"], ["a", "b", "aaa"], ["a", "b", "aaa", true], ["a*", "-", "baac", true], ["a*", "-", "baac"], ["", "-", "ab", true], ["x*", "-", "", true],
	["(\\w)(\\w)", "$2$1", "abcde", true], ["(\\w)", "<$0>", "ab", true], ["(\\w)", "<${1}0>", "ab", true], ["(?<n>\\w)", "$n-${n}_$$", "ab", true], ["a(b)?", "[$1]", "a ab", true],
	["(a)", "$2", "a"], ["(a)", "$nope", "a"], ["a", "$", "a"], ["a", "a$ b", "a"], ["a", "${1", "a"], ["a", "\\1\\n", "a"], ["(a)", "$1x", "a"], ["(a)", "$01", "a"], ["(a)", "$10", "a"], ["b", "$", "a"], ["b", "$9", "a"],
	["(?<n>a)|(?<n>b)", "[$n]", "ab", true], ["a", "b", "aaa", true, 1], ["a", "b", "aaaa", true, 1, 3], ["a", "b", "aaa", false, 1], ["a", "b", "aaa", true, 3], ["a", "b", "aaa", true, 4], ["a", "b", "aaa", true, 0, 9],
	["^", "> ", "a\nb"], ["(?m)^", "> ", "a\nb", true], ["$", ".", "a\n", true], ["é", "e", "été", true], ["\\s+", " ", "a  b \t c", true], ["(?<=a)b", "x", "abab", true], ["a\\Kb", "x", "abab", true], ["a|", "x", "ba", true], ["a??", "x", "aa", true],
	["a", "$&!", "ba"], ["a", "$a_1", "a"], ["(?<_a>a)", "${_a}$_a", "a"], ["a", "${}", "a"], ["a", "${1a}", "a"], ["\\b", "|", "ab cd", true], ["b", "($`-$'-$_)", "abcb", true], ["b", "($`$'$_)", "abcd", true, 1, 3], ["b", "$+", "abc"], ["b", "$*", "abc"], ["b", "${&}", "abc"], ["b", "$<n>", "abc"], ["\\Bb", "x", "bbb", true, 1],
	["(?:)\\Kb", "x", "abb", true], ["(?=b)|b", "x", "abb", true], ["\\[.*?\\]", "", "[b]x[/b]", true],
]
# [pattern, subject, from, end]
const PARTS := [
	["a", "banana", 2, -1], ["a", "banana", 6, -1], ["a", "banana", 7, -1], ["a$", "banana", 0, 4], ["a", "banana", 0, 1], ["\\bn", "banana", 2, -1], ["(?<=a)n", "banana", 2, -1], ["^n", "banana", 2, -1],
	["\\Gn", "banana", 2, -1], ["a(?=n)", "banana", 1, 2], ["a\\b", "banana", 1, 2], ["$", "banana", 0, 3], ["", "ab", 2, -1], ["", "ab", 3, -1], ["a", "banana", 0, 0], ["a", "banana", 0, 100], ["b*", "abb", 1, 2], ["a", "banana", 4, 2],
	["(?m)^", "a\nb", 0, 2], ["$", "a\nb", 0, 2],
]


func _init() -> void:
	var searches := []
	for entry: Array in SEARCHES:
		var expression := RegEx.create_from_string(entry[0], false)
		for subject: String in entry.slice(1):
			searches.append({pattern = entry[0], subject = subject, valid = expression.is_valid(), matches = matches(expression, subject, 0, -1)})
	var parts := []
	for entry: Array in PARTS:
		var expression := RegEx.create_from_string(entry[0])
		var first := expression.search(entry[1], entry[2], entry[3])
		parts.append({call = entry, matches = matches(expression, entry[1], entry[2], entry[3]), first = first.get_start() if first else null})
	var compiled := []
	for pattern: String in COMPILED:
		var expression := RegEx.new()
		var error := expression.compile(pattern, false)
		compiled.append({pattern = pattern, error = error, valid = expression.is_valid(), kept = expression.get_pattern(),
			groups = expression.get_group_count() if expression.is_valid() else 0})
	var names := []
	for pattern in ["(?<b>.)(.)(?<a>.)(?<b>.)", "(?<ab>.)(?<a>.)(?<B>.)(?<_>.)(?<a1>.)", "(.)", "(?P<x>(?'y'.))"]:
		var expression := RegEx.create_from_string(pattern)
		names.append({pattern = pattern, names = Array(expression.get_names()), groups = expression.get_group_count()})
	var replaced := []
	for entry: Array in REPLACEMENTS:
		replaced.append({call = entry, gave = RegEx.create_from_string(entry[0]).callv("sub", [entry[2], entry[1]] + entry.slice(3))})
	var file := FileAccess.open(OS.get_cmdline_user_args()[-1], FileAccess.WRITE)
	var text := JSON.stringify({searches = searches, parts = parts, compiled = compiled, names = names, replaced = replaced, empty = empty()})
	for code in range(1, 32): # (JSON.stringify leaves most control characters as they are)
		text = text.replace(char(code), "\\u%04x" % code)
	file.store_string(text)
	file.close()
	quit()


func matches(expression: RegEx, subject: String, from: int, end: int) -> Array:
	var out := []
	if !expression.is_valid():
		return out
	for found in expression.search_all(subject, from, end):
		var spans := []
		for group in found.get_group_count() + 1:
			spans.append([found.get_start(group), found.get_end(group)])
		out.append({spans = spans, strings = Array(found.strings), names = found.names, subject = found.subject == subject})
	return out


# A match that no search made, and groups that are not there.
func empty() -> Dictionary:
	var made := RegExMatch.new()
	var found := RegEx.create_from_string("(?<n>a)|(b)").search("b")
	return {made = [made.get_group_count(), made.get_string(), made.get_start(), made.get_end(), Array(made.strings), made.names, made.subject],
		found = [found.get_string(5), found.get_start(5), found.get_end(5), found.get_string("n"), found.get_start("n"), found.get_string("z"), found.get_string(1), found.get_start(1), found.get_string(2.0)]}
