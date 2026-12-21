extends "res://case.gd"
## Label3D: its box, its triangles, and the mesh of glyphs it gives the renderer.

func p3(p: Vector3) -> String:
	return "(%.6f, %.6f, %.6f)" % [p.x, p.y, p.z]

func shown(label: Label3D, what: String) -> void:
	var box := label.get_aabb()
	say("%s: box %s %s" % [what, p3(box.position), p3(box.size)])
	var mesh := label.get_base()
	for i in RenderingServer.mesh_get_surface_count(mesh):
		var arrays := RenderingServer.mesh_surface_get_arrays(mesh, i)
		var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
		var parts := PackedStringArray()
		for k in range(0, points.size(), 4):
			parts.append("%s%s" % [p3(points[k]), p3(points[k + 2])])
		var c: Color = colors[0]
		say("  surface %d: %d indices %d, color %.2f %.2f %.2f %.2f" % [i, points.size(), arrays[Mesh.ARRAY_INDEX].size(), c.r, c.g, c.b, c.a])
		say("  " + " ".join(parts))
	var triangles := label.generate_triangle_mesh()
	say("  triangles %s" % ("none" if triangles == null else " ".join(Array(triangles.get_faces()).map(p3))))

func make(text: String) -> Label3D:
	var label := Label3D.new()
	label.text = text
	label.font_size = 16
	label.outline_size = 0
	return label

func run() -> void:
	var smooth: FontFile = load("res://smooth.ttf")
	var pixel: FontFile = load("res://pixel.ttf")
	var bare := Label3D.new()
	for property in ["text", "font_size", "outline_size", "horizontal_alignment", "vertical_alignment",
		"autowrap_mode", "autowrap_trim_flags", "justification_flags", "uppercase", "render_priority", "outline_render_priority", "billboard", "alpha_cut",
		"texture_filter", "shaded", "double_sided", "no_depth_test", "fixed_size", "cast_shadow", "gi_mode", "alpha_antialiasing_mode"]:
		say("%s %s" % [property, bare.get(property)])
	say("%.1f %.1f" % [bare.line_spacing, bare.width])
	say("%.4f %.2f %.2f %.2f %s %s %s" % [bare.pixel_size, bare.alpha_scissor_threshold, bare.alpha_hash_scale, bare.alpha_antialiasing_edge, v(bare.offset), bare.modulate == Color.WHITE, bare.outline_modulate == Color.BLACK])
	say("%s %s" % [bare.get_draw_flag(Label3D.FLAG_DOUBLE_SIDED), bare.font == null])
	add_child(bare)
	await frames(1)
	shown(bare, "empty")
	bare.free()

	var label := make("Hi all")
	shown(label, "outside the tree")
	add_child(label)
	shown(label, "in the tree")
	await frames(1)
	shown(label, "a frame later")
	label.text = "Fi g"
	shown(label, "text set")
	await frames(1)
	shown(label, "text shown")
	label.modulate = Color(1, 0.5, 0.25, 0.5)
	await frames(1)
	shown(label, "coloured")
	label.outline_size = 4
	await frames(1)
	shown(label, "outlined")
	label.outline_modulate = Color(0.2, 0.4, 0.6)
	label.modulate = Color.RED
	await frames(1)
	shown(label, "outline coloured")
	label.outline_modulate = Color(0.2, 0.4, 0.6, 0)
	await frames(1)
	shown(label, "outline unseen")
	label.outline_modulate = Color.BLACK
	label.alpha_cut = Label3D.ALPHA_CUT_DISCARD
	label.pixel_size = 0.02
	label.outline_render_priority = -3
	label.render_priority = 2
	await frames(1)
	shown(label, "cut out")
	label.outline_size = 0
	label.alpha_cut = Label3D.ALPHA_CUT_DISABLED

	label.text = "one two three\nfour"
	label.line_spacing = 3
	label.offset = Vector2(10, -5)
	label.width = 60
	for wrap in [TextServer.AUTOWRAP_OFF, TextServer.AUTOWRAP_WORD_SMART]:
		label.autowrap_mode = wrap
		for alignment in 4:
			label.horizontal_alignment = alignment
			label.vertical_alignment = (alignment + 1) % 4
			await frames(1)
			shown(label, "wrap %d aligned %d" % [wrap, alignment])
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_FILL
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.text = "a b\na wider line\nc d"
	label.width = 0
	await frames(1)
	shown(label, "stretched to the widest")
	label.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	label.width = 30
	label.autowrap_trim_flags = 0
	await frames(1)
	shown(label, "narrow")

	label.font = pixel
	label.font_size = 8
	label.pixel_size = 0.25
	label.text = "Big B"
	label.uppercase = true
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.offset = Vector2()
	await frames(1)
	shown(label, "pixels")
	for mode in [BaseMaterial3D.BILLBOARD_ENABLED, BaseMaterial3D.BILLBOARD_FIXED_Y]:
		label.billboard = mode
		await frames(1)
		var box := label.get_aabb()
		say("billboard %d: %s %s" % [mode, p3(box.position), p3(box.size)])
	label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	label.uppercase = false
	label.line_spacing = 0

	say("- translated")
	TranslationServer.set_locale("fr")
	label.text = "SAVE"
	await frames(1)
	shown(label, "French")
	TranslationServer.set_locale("en")
	await frames(1)
	shown(label, "English")
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text = "GREETING"
	await frames(1)
	shown(label, "as it is")
	label.text = ""
	await frames(1)
	shown(label, "nothing")
	label.free()
