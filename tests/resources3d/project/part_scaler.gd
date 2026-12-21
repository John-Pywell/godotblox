extends AnimationPlayer
# Changes the values of the tracks before they are blended.

var heard := []


func _post_process_key_value(animation: Animation, track: int, value: Variant, object_id: int, sub_index: int) -> Variant:
	heard.append([animation.track_get_type(track), track, object_id != 0, sub_index])
	if animation.track_get_type(track) == Animation.TYPE_POSITION_3D:
		return value * 10.0
	if animation.track_get_type(track) == Animation.TYPE_BLEND_SHAPE:
		return value * 0.5
	return value
