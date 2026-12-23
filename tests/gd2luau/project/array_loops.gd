# Loops through arrays that change on the way, and what is asked of arrays most.
extends RefCounted

var kept: Array[int] = [1, 2]
var asked := 0


func numbers() -> Array:
	asked += 1
	return [1, 2, 3]


func grows() -> Array:
	var list := [1, 2, 3]
	var seen := []
	for value in list:
		seen.append(value)
		if value < 3:
			list.append(value + 10)
	return seen


func shrinks() -> Array:
	var list := [1, 2, 3, 4]
	var seen := []
	for value in list:
		seen.push_back(value)
		list.pop_back()
	return seen


func replaced() -> Array:
	var list := [1, 2]
	var seen := []
	for value in list:
		list = [7, 8, 9]
		seen.append(value)
	return seen


func nested() -> Array:
	var seen := []
	for a in numbers():
		if a == 2:
			continue
		for b in [a, null]:
			if b == null:
				break
			seen.append(b * 10)
	return seen


func lambdas() -> Array:
	var calls: Array[Callable] = []
	for value in kept:
		calls.append(func(): return value * 2)
	var seen := []
	for call in calls:
		seen.append(call.call())
	return seen


func bytes() -> Array:
	var some := PackedByteArray()
	some.append(300)
	some.push_back(5)
	var sum := 0
	for value in some:
		sum += value
	return [sum, some.size(), some.is_empty()]


func empties() -> Array:
	var none := []
	var held := {list = []}
	held.list.append(4)
	return [none.is_empty(), !none.is_empty(), none.is_empty() == false, none.size() + 1, -kept.size(), held.list.size()]


func reads(value: int) -> int:
	return absi(value) + kept.size()


func adds_up() -> int:
	var sum := 0
	for value in kept:
		sum += value
	return sum


# Loops of two turns: one that only computes, and one that calls a loop
func computes() -> int:
	var sum := 0
	for value in kept:
		sum += reads(value)
	return sum


func works() -> int:
	var sum := 0
	for value in kept:
		sum += adds_up()
	return sum


func run() -> Array:
	return [grows(), shrinks(), replaced(), nested(), lambdas(), bytes(), empties(), asked]
