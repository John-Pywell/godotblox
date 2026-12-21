extends SceneTree
const Enc = preload("res://enc.gd")

func corpus() -> Array:
	return [
		null, true, false, 0, 1, -1, 42, 255, 65536, 9007199254740992, 9007199254740993, 9223372036854775807, -9223372036854775807,
		0.0, -0.0, 1.0, -1.0, 0.1, 0.2, 0.5, 1.5, -2.25, 3.14159265358979, PI, TAU, 1e20, 1e21, 1e-7, 1.5e-10, 123456.789,
		1.0 / 3.0, 2.0 / 3.0 * 1000.0, 1e300, -1e300, 1e15 + 0.5, 100.0, 12345678901234.5, 0.000123, 99999.99999, 1e14, 1e16, 4.436975, -4.436975, 1.05,
		INF, -INF, NAN,
		"", "hello", "quote\"back\\slash", "tab\tnl\ncr\r", "\b\f\v", "/slash", "unicode é 中文 😀", "\u0001ctrl\u001f", "multi\n\nline",
		&"sname", NodePath("a/b:c"),
		Vector2(1, 2), Vector2(0.5, -1.25), Vector2i(3, 4), Vector3(1, 2.5, 3), Color(1, 0, 0.5, 1), Color(0.1, 0.2, 0.3, 0.4), Rect2(1, 2, 3, 4), Transform2D.IDENTITY,
		[], [1, 2, 3], [1, "a", [2, [3]], {}], [1.5, null, true, "x"], [[]], [{}],
		PackedStringArray(["a", "b"]), PackedInt32Array([1, -2]), PackedFloat32Array([0.5, 1.25]), PackedByteArray([1, 2, 255]), PackedVector2Array([Vector2(1, 2)]),
		{}, {"b": 1, "a": 2, "c": {"z": 1, "y": [1, 2]}}, {"B": 1, "a": 2, "_": 3, "Z": 4, "aa": 5, "a b": 6, "é": 7, "1": 8, "10": 9, "9": 10},
		{1: "int key", 2.5: "float key", "s": "str", true: "bool key", Vector2(1, 2): "vec key"},
		{3: "c", 1: "a", 2: "b"}, {"k": {"k": {"k": [1, {"deep": true}]}}},
		{"fullscreen": true, "fps": 60, "volume_db": -4.436975, "brightness": 1.00, "contrast": 1.05, "quality": "fancy", "bindings": [], "language": "English", "shake_multiplier": 1.0},
	]

func parse_corpus() -> Array:
	return [
		"", " ", "null", "true", "false", "0", "1", "-1", "1.0", "1.5", "-0", "-0.0", "1e3", "1E3", "1e+3", "2.5e-3", "123456789012345678901234567890", "0.1", "3.14159265358979323846",
		"01", "1.", ".5", "-", "+1", "1e", "0x10", "1_000", "1 2", "[1 2]", "[1,]", "[,1]", "{\"a\":1,}", "{\"a\" 1}", "{1:2}", "{\"a\":1 \"b\":2}",
		"\"abc\"", "\"a\\\"b\"", "\"\\u00e9\\u4e2d\"", "\"\\ud83d\\ude00\"", "\"\\ud83d\"", "\"\\ude00\"", "\"\\x\"", "\"\\/\\b\\f\\n\\r\\t\"", "\"unterminated", "\"raw é 中\"", "\"tab\tin\"",
		"[]", "{}", "[1,2,3]", "[1,[2,[3,[4]]]]", "{\"b\":1,\"a\":2}", "{\"a\":{\"b\":{\"c\":[true,false,null]}}}", "{\"a\":1,\"a\":2}",
		"\n\n[1,\n2,\nx]", "{\n\"a\": tru\n}", "{\n  \"a\": 1\n}\n\n", "[1]\n\nfoo", "[1] ]", "Null", "nul", "[\"a\"\n,\n\"b\"]", "\t{ \"x\" : [ 1 , 2 ] }\t",
		"{\"fps\": 60, \"brightness\": 1.0, \"keys\": [], \"nested\": {\"x\": -4.436975}}",
		"[1e400, -1e400, 1e-400]", "[9007199254740993, 9223372036854775807, 18446744073709551616]",
	]

func _initialize():
	var out = {"stringify": [], "parse": []}
	for v in corpus():
		var e = {"value": Enc.enc(v)}
		e["plain"] = Enc.h(JSON.stringify(v))
		e["tab"] = Enc.h(JSON.stringify(v, "\t"))
		e["two_unsorted"] = Enc.h(JSON.stringify(v, "  ", false))
		e["full"] = Enc.h(JSON.stringify(v, "", true, true))
		e["str"] = Enc.h(str(v))
		out["stringify"].append(e)
	for text in parse_corpus():
		var j = JSON.new()
		var err = j.parse(text)
		out["parse"].append({"text": Enc.h(text), "err": err, "line": j.get_error_line(), "msg": Enc.h(j.get_error_message()), "data": Enc.enc(j.data)})
	var f = FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	f.store_string(JSON.stringify(out, "\t", false))
	f.close()
	quit()
