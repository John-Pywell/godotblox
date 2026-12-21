extends Node2D
## draw_texture, draw_texture_rect and draw_texture_rect_region: scaled, mirrored, tiled, transposed.

const COIN := preload("res://coin.png")

func _draw():
	draw_texture(COIN, Vector2(4, 4))
	draw_texture(COIN, Vector2(24.5, 4.5), Color(1, 0.5, 0.5))
	draw_texture(COIN, Vector2(44, 4), Color(1, 1, 1, 0.4))
	draw_texture_rect(COIN, Rect2(64, 4, 40, 24), false)
	draw_texture_rect(COIN, Rect2(110, 4, -32, 24), false)
	draw_texture_rect(COIN, Rect2(150, 4, 24, -24), false)
	draw_texture_rect(COIN, Rect2(180, 4, 20, 30), false, Color(0.5, 1, 1), true)
	draw_texture_rect(COIN, Rect2(4, 40, 56, 40), true)
	draw_texture_rect(COIN, Rect2(70, 40, 40, 30), true, Color(1, 0.8, 0.4, 0.7))
	draw_texture_rect_region(COIN, Rect2(124, 40, 16, 32), Rect2(0, 0, 8, 16))
	draw_texture_rect_region(COIN, Rect2(150, 40, 32, 32), Rect2(4, 4, 8, 8))
	draw_texture_rect_region(COIN, Rect2(190, 40, 32, 32), Rect2(8, 0, -8, 16))
	draw_texture_rect_region(COIN, Rect2(230, 40, 32, 16), Rect2(0, 0, 16, 8), Color.WHITE, true)
	var atlas := AtlasTexture.new()
	atlas.atlas = COIN
	atlas.region = Rect2(2, 2, 10, 12)
	draw_texture(atlas, Vector2(270, 4))
	draw_texture_rect(atlas, Rect2(286, 4, 20, 24), false)
	draw_texture_rect_region(atlas, Rect2(286, 40, 20, 20), Rect2(2, 2, 5, 5))
	draw_set_transform(Vector2(40, 120), 0.5, Vector2(2, 2))
	draw_texture(COIN, Vector2(-8, -8))
	draw_set_transform(Vector2(100, 120), PI * 0.5, Vector2(2, 2))
	draw_texture(COIN, Vector2(-8, -8), Color(0.6, 0.7, 1))
	draw_set_transform(Vector2(150, 100))
	draw_colored_polygon(PackedVector2Array([Vector2(0, 0), Vector2(40, 6), Vector2(34, 50), Vector2(-6, 40)]), Color.WHITE,
			PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]), COIN)
	draw_polygon(PackedVector2Array([Vector2(60, 0), Vector2(100, 0), Vector2(100, 40), Vector2(60, 40)]),
			PackedColorArray([Color.RED, Color.WHITE, Color.BLUE, Color.WHITE]),
			PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]), COIN)
