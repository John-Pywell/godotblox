extends Node2D
## The antialiased shapes.

const INK := Color(0.9, 0.85, 0.3)

func _draw():
	draw_rect(Rect2(6, 6, 20, 12), INK, true, -1.0, true)
	draw_rect(Rect2(36.3, 6.6, 20.5, 11.2), Color(0.3, 0.7, 1, 0.5), true, -1.0, true)
	draw_rect(Rect2(70, 6, 20, 12), INK, false, 1.0, true)
	draw_rect(Rect2(100, 6, 20, 12), INK, false, 3.0, true)
	draw_line(Vector2(6, 30), Vector2(40, 30), INK, 1.0, true)
	draw_line(Vector2(6, 36), Vector2(40, 48), INK, 1.0, true)
	draw_line(Vector2(50, 30), Vector2(84, 48), INK, 4.0, true)
	draw_line(Vector2(94, 28), Vector2(98, 48), Color(1, 1, 1, 0.5), 0.5, true)
	draw_circle(Vector2(124, 38), 10, INK, true, -1.0, true)
	draw_circle(Vector2(150.5, 38.5), 6.5, INK, true, -1.0, true)
	draw_circle(Vector2(176, 38), 10, INK, false, 2.0, true)
	draw_arc(Vector2(210, 38), 12, 0.3, 4.0, 20, INK, 3.0, true)
	draw_polyline(PackedVector2Array([Vector2(236, 28), Vector2(256, 32), Vector2(246, 48), Vector2(272, 46)]), INK, 3.0, true)
	draw_polyline(PackedVector2Array([Vector2(282, 28), Vector2(304, 32), Vector2(290, 48), Vector2(282, 28)]), INK, 2.0, true)
	draw_set_transform(Vector2(60, 110), 0.3, Vector2(3, 3))
	draw_rect(Rect2(-12, -8, 24, 16), Color(0.4, 0.9, 0.6), true, -1.0, true)
	draw_circle(Vector2(30, 0), 9, INK, true, -1.0, true)
