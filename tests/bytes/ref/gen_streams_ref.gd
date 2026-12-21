extends SceneTree
# Reference data for StreamPeerBuffer: runs of calls, with what each one gave and what the stream
# was like after it. Run by tests/make_refs.py, which passes the output path as the argument.

const BIG := 9007199254740991 # (the largest whole number that a double holds with all before it)

var calls := []
var stream: StreamPeerBuffer


func _init() -> void:
	var out := []
	for big in [false, true]:
		out.append(run([
			["set_big_endian", big], ["is_big_endian_enabled"], ["get_size"],
			["put_u8", 200], ["put_8", -3], ["put_u16", 0x1234], ["put_16", -300], ["put_u32", 0x89ABCDEF], ["put_32", -70000],
			["put_u64", BIG], ["put_64", -BIG], ["put_half", 1.5], ["put_float", 0.1], ["put_double", 0.1],
			["put_u8", 300], ["put_u16", 70000], ["put_u8", -1],
			["get_available_bytes"], ["get_u8"], ["seek", 0],
			["get_u8"], ["get_8"], ["get_u16"], ["get_16"], ["get_u32"], ["get_32"],
			["get_u64"], ["get_64"], ["get_half"], ["get_float"], ["get_double"],
			["get_u8"], ["get_u16"], ["get_u8"], ["get_u8"], ["get_available_bytes"],
			["seek", 2], ["get_32"], ["seek", 3], ["get_u16"], ["seek", 0], ["get_64"], ["get_16"],
		]))
		out.append(run([
			["set_big_endian", big],
			["put_utf8_string", "häuser 🏠"], ["put_string", "abc"], ["put_string", "aéb"], ["put_utf8_string", ""],
			["seek", 0], ["get_utf8_string"], ["get_string"], ["get_string"], ["get_utf8_string"], ["get_available_bytes"],
			["seek", 4], ["get_string", 6], ["seek", 4], ["get_utf8_string", 3], ["seek", 4], ["get_utf8_string", 0],
			["seek", 0], ["get_string", 9], ["seek", 0], ["get_utf8_string", -1], ["seek", 0], ["get_utf8_string", 1000], ["get_position"],
			["clear"], ["put_32", -5], ["seek", 0], ["get_string"], ["put_32", 50], ["seek", 4], ["get_utf8_string"],
		]))
	out.append(run([
		["put_data", bytes([1, 2, 3, 4, 5])], ["put_partial_data", bytes([6, 7])], ["put_data", bytes([])],
		["put_partial_data", bytes([])],
		["get_partial_data", 3], ["seek", 1], ["get_data", 3], ["get_partial_data", 2], ["get_partial_data", 9], ["get_partial_data", 9],
		["get_data", 0], ["get_partial_data", 0], ["seek", 4], ["get_data", 9],
		["seek", 7], ["seek", 8], ["get_position"], ["seek", 2], ["seek", -1], ["get_position"],
		["put_u8", 99], ["put_data", bytes([50, 51])], ["get_u8"],
		["resize", 4], ["get_available_bytes"], ["get_u8"], ["get_partial_data", 1],
		["resize", 2], ["seek", 2],
		["put_u16", 513], ["seek", 1],
		["set_data_array", bytes([9, 8, 7])], ["get_position"], ["get_u8"], ["put_u8", 5], ["get_data_array"],
		["clear"], ["get_size"], ["get_position"], ["put_u8", 1], ["get_u8"],
	]))
	# more than the stream had room for, a byte at a time
	var many := []
	for i in 300:
		many.append(["put_u8", i * 7 % 256])
	many.append_array([["seek", 298], ["put_u32", 1], ["get_size"]])
	out.append(run(many, false))

	stream = StreamPeerBuffer.new()
	stream.data_array = bytes([1, 2, 3])
	stream.seek(2)
	var copy := stream.duplicate()
	copy.put_u8(50)
	var kept := stream.data_array
	kept.append(4)
	var file := FileAccess.open(OS.get_cmdline_user_args()[-1], FileAccess.WRITE)
	file.store_string(JSON.stringify({runs = out, duplicate = {original = Array(stream.data_array), copy = Array(copy.data_array),
		position = copy.get_position()}}, "", false, true))
	file.close()
	quit()


func bytes(list: Array) -> PackedByteArray:
	return PackedByteArray(list)


func run(list: Array, each := true) -> Array:
	stream = StreamPeerBuffer.new()
	var steps := []
	for call: Array in list:
		var gave: Variant = stream.callv(call[0], call.slice(1))
		var step := {call = [call[0]] + call.slice(1).map(plain), gave = plain(gave)}
		if each:
			step.position = stream.get_position()
			step.bytes = Array(stream.data_array)
		steps.append(step)
	steps[-1].bytes = Array(stream.data_array)
	return steps


func plain(value: Variant) -> Variant:
	if value is PackedByteArray:
		return {bytes = Array(value)}
	if value is Array:
		return value.map(plain)
	return value
