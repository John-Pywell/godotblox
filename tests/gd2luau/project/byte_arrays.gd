extends RefCounted
## Bytes: read and written in their buffer where the source says what they are, and turned into
## bytes where an array of anything is stored in a variable declared to hold them.

var kept: PackedByteArray = [1, 2, 3]
var made := PackedByteArray([4, 5])
var empty: PackedByteArray


func total(bytes: PackedByteArray) -> int:
	var sum := 0
	for i in bytes.size():
		sum += bytes[i]
	for value in bytes:
		sum += value * 100
	return sum


func from_loose(values: Array) -> PackedByteArray:
	return values


func run() -> Array:
	var bytes := PackedByteArray()
	bytes.resize(4)
	bytes[1] = 7
	bytes[1] += 3
	bytes[2] = bytes[1] * 2
	bytes[-1] = 9
	kept[0] |= 128
	made.append(6)
	empty = [8, 8]
	empty[1] = 260
	var list = [bytes, PackedByteArray([1])]
	list[1][0] += 1
	return [bytes, bytes[-1], kept, made, empty, total([1, 2]), total(from_loose([3])), list[1], bytes is PackedByteArray,
		kept.slice(1)[0]]
