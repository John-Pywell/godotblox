extends "res://case.gd"
## What the TextServer says of fonts, of the textures their glyphs are in, and of shaped texts,
## for scripts that place glyphs themselves.

var server := TextServerManager.get_primary_interface()

func kerned(rid: RID, size: int, pair: String) -> String:
	return v(server.font_get_kerning(rid, size, Vector2i(server.font_get_glyph_index(rid, size, pair.unicode_at(0), 0),
		server.font_get_glyph_index(rid, size, pair.unicode_at(1), 0))))

func fonts() -> void:
	for path in ["res://smooth.ttf", "res://pixel.ttf"]:
		var font: FontFile = load(path)
		var rid: RID = font.get_rids()[0]
		var size := 16 if path == "res://smooth.ttf" else 8
		say("%s: %d rids, in the server %s, name %s and %s" % [path, font.get_rids().size(), server.has(rid), server.font_get_name(rid), font.get_font_name()])
		say("settings %d %d %d %s" % [server.font_get_antialiasing(rid), server.font_get_hinting(rid), server.font_get_subpixel_positioning(rid), server.font_get_keep_rounding_remainders(rid)])
		say("msdf %s mipmaps %s fixed %d scale %d faces %d oversampling %d" % [server.font_is_multichannel_signed_distance_field(rid), server.font_get_generate_mipmaps(rid),
			server.font_get_fixed_size(rid), server.font_get_scale(rid, size), server.font_get_face_count(rid), server.font_get_global_oversampling()])
		say("ascent %d descent %d" % [server.font_get_ascent(rid, size), server.font_get_descent(rid, size)])
		say("chars: a %s, snowman %s, %s" % [server.font_has_char(rid, 97), server.font_has_char(rid, 0x2603), "a" in server.font_get_supported_chars(rid)])
		say("same chars %s" % (server.font_get_supported_chars(rid) == font.get_supported_chars()))
		server.font_render_range(rid, Vector2i(size, 0), 32, 126)
		for pair in ["AV", "To", "ab", "P."]:
			say("kerning %s %s" % [pair, kerned(rid, size, pair)])
		for outline in [0, 4]:
			var key := Vector2i(size, outline)
			for c in "AgH.i":
				var index := server.font_get_glyph_index(rid, size, c.unicode_at(0), 0)
				server.font_render_glyph(rid, key, index)
				var uv := server.font_get_glyph_uv_rect(rid, key, index)
				var texture := server.font_get_glyph_texture_size(rid, key, index)
				say("%s outline %d: at %s size %s, in the texture %s, a texture %s %s %s" % [c, outline, v(server.font_get_glyph_offset(rid, key, index)),
					v(server.font_get_glyph_size(rid, key, index)), v(uv.size), server.font_get_glyph_texture_idx(rid, key, index) >= 0,
					server.font_get_glyph_texture_rid(rid, key, index).is_valid(), Rect2(Vector2(), texture).encloses(uv) and texture.x > 0])
			var blank := server.font_get_glyph_index(rid, size, 32, 0)
			say("space: %s %s %d" % [r(server.font_get_glyph_uv_rect(rid, key, blank)), v(server.font_get_glyph_texture_size(rid, key, blank)), server.font_get_glyph_texture_idx(rid, key, blank)])
			say("textures %s" % (server.font_get_texture_count(rid, key) > 0))
	var both: FontFile = load("res://smooth.ttf").duplicate()
	both.fallbacks = [load("res://pixel.ttf")]
	say("with a fallback: %d rids" % both.get_rids().size())
	var spaced := FontVariation.new()
	spaced.base_font = load("res://smooth.ttf")
	spaced.spacing_glyph = 3
	spaced.spacing_top = 2
	say("a variation: %d rids, spacing %d %d %d, ascent %d" % [spaced.get_rids().size(), server.font_get_spacing(spaced.get_rids()[0], TextServer.SPACING_GLYPH),
		server.font_get_spacing(spaced.get_rids()[0], TextServer.SPACING_SPACE), server.font_get_spacing(spaced.get_rids()[0], TextServer.SPACING_TOP), server.font_get_ascent(spaced.get_rids()[0], 16)])

func texts() -> void:
	var smooth: FontFile = load("res://smooth.ttf")
	var text := "AV fi, one two!"
	var rid := server.create_shaped_text()
	say("empty: ready %s glyphs %d visible %s" % [server.shaped_text_is_ready(rid), server.shaped_text_get_glyph_count(rid), server.shaped_text_has_visible_chars(rid)])
	say("added %s" % server.shaped_text_add_string(rid, text, smooth.get_rids(), 16))
	say("shaped %s, text %s, range %s" % [server.shaped_text_shape(rid), server.shaped_get_text(rid), server.shaped_text_get_range(rid) == Vector2i(0, text.length())])
	say("visible %s, glyphs %d, size %s" % [server.shaped_text_has_visible_chars(rid), server.shaped_text_get_glyph_count(rid), v(server.shaped_text_get_size(rid))])
	say("direction %d %d orientation %d" % [server.shaped_text_get_direction(rid), server.shaped_text_get_inferred_direction(rid), server.shaped_text_get_orientation(rid)])
	for i in [0, 1, 3, 4, 6, 15]:
		say("%d: bounds %s next %d %d before %d %d" % [i, v(server.shaped_text_get_grapheme_bounds(rid, i)), server.shaped_text_next_grapheme_pos(rid, i),
			server.shaped_text_next_character_pos(rid, i), server.shaped_text_prev_grapheme_pos(rid, i), server.shaped_text_prev_character_pos(rid, i)])
	for x in [-5.0, 0.0, 9.0, 30.5, 60.0, 900.0]:
		say("at %.1f: grapheme %d position %d" % [x, server.shaped_text_hit_test_grapheme(rid, x), server.shaped_text_hit_test_position(rid, x)])
	for span in [[0, 1], [1, 6], [3, 4], [4, 5], [5, 3], [2, 2], [0, 15]]:
		var parts := PackedStringArray()
		for piece: Vector2 in server.shaped_text_get_selection(rid, span[0], span[1]):
			parts.append(v(piece))
		say("selected %s: %s" % [span, " ".join(parts)])
	for at in [0, 1, 4, 5, 9, 15]:
		var carets := server.shaped_text_get_carets(rid, at)
		say("caret %d: %s" % [at, r(carets.leading_rect) if carets.has("leading_rect") else "none"])
	say("breaks %s" % [server.shaped_text_get_character_breaks(rid)])
	say("words %s" % [server.shaped_text_get_word_breaks(rid)])
	say("ellipsis %d" % server.shaped_text_get_custom_ellipsis(rid))
	server.shaped_text_set_custom_ellipsis(rid, 33)
	say("ellipsis %d" % server.shaped_text_get_custom_ellipsis(rid))
	var part := server.shaped_text_substr(rid, 3, 6)
	say("part %s, of the whole %s" % [server.shaped_text_get_range(part) == Vector2i(3, 9), server.shaped_text_get_parent(part) == rid])
	say("part: bounds %s" % v(server.shaped_text_get_grapheme_bounds(part, 5)))
	server.free_rid(part)
	server.shaped_text_overrun_trim_to_width(rid, 50, TextServer.OVERRUN_TRIM | TextServer.OVERRUN_ADD_ELLIPSIS)
	say("cut: %s, %d ellipsis glyphs, %d glyphs" % [v(server.shaped_text_get_size(rid)), server.shaped_text_get_ellipsis_glyph_count(rid), server.shaped_text_get_glyph_count(rid)])
	server.shaped_text_clear(rid)
	say("cleared: %d glyphs, range %s" % [server.shaped_text_get_glyph_count(rid), server.shaped_text_get_range(rid) == Vector2i()])
	server.free_rid(rid)
	say("freed: there %s" % server.has(rid))

func words() -> void:
	for text in ["Hello World", "caf\u00e9 \u00c9T\u00c9", "a", ""]:
		say("%s %s %s" % [server.string_to_upper(text), server.string_to_lower(text), server.string_to_title(text)])
		say("breaks %s %s" % [server.string_get_character_breaks(text), server.string_get_word_breaks(text)])
	say("%s %s %s %s" % [server.format_number("12.5"), server.parse_number("12.5"), server.percent_sign(), server.is_valid_identifier("a_1")])
	say("%s %s %s" % [server.is_valid_identifier("1a"), server.is_valid_letter("a".unicode_at(0)), server.is_valid_letter("1".unicode_at(0))])
	say("%s %s" % [server.is_locale_right_to_left("en"), server.is_locale_right_to_left("ar")])

func run() -> void:
	fonts()
	texts()
	words()
