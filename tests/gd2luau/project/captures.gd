# What a lambda sees of the locals around it: Godot copies them when the lambda is made, and
# every call starts from those copies again. Arrays, dictionaries and objects are shared.
extends RefCounted

signal pinged(value)

class Box:
	var value := 0


func assigned_after() -> Array:
	var x := 1
	var read := func(): return x
	x = 2
	return [x, read.call()]


func assigned_before() -> Array:
	var x := 1
	if x == 1:
		x = 5
	var read := func(): return x
	return [x, read.call()]


func assigned_inside() -> Array:
	var x := 1
	var bump := func():
		x += 10
		return x
	return [bump.call(), bump.call(), x]


func assigned_on_both_sides() -> Array:
	var x := 1
	var bump := func():
		x += 10
		return x
	x = 2
	return [bump.call(), x, bump.call()]


func counter_loop() -> Array:
	var calls: Array = []
	for i in 3:
		calls.append(func(): return i)
	return calls.map(func(c): return c.call())


func changed_loop_variable() -> Array:
	var calls: Array = []
	for i in 3:
		calls.append(func(): return i)
		i += 10
		calls.append(func(): return i)
	return calls.map(func(c): return c.call())


# The assignment stands before the lambda, and still changes the local after it was made: in
# the next round.
func running_total() -> Array:
	var calls: Array = []
	var total := 0
	for i in 3:
		total += i + 1
		calls.append(func(): return total)
	return calls.map(func(c): return c.call())


func while_loop() -> Array:
	var calls: Array = []
	var n := 0
	while n < 3:
		n += 1
		var square := n
		square *= n
		calls.append(func(): return [n, square])
	return calls.map(func(c): return c.call())


# An assignment in a loop that is over, or in one that starts anew with the local.
func other_loops() -> Array:
	var calls: Array = []
	var sum := 0
	for i in 4:
		sum += i
	for i in 2:
		var own := i
		for j in 2:
			own += j
		calls.append(func(): return [sum, own])
	return calls.map(func(c): return c.call())


func shared_containers() -> Array:
	var list := [1]
	var map := {"a": 1}
	var box := Box.new()
	var change := func():
		list.append(2)
		map["b"] = 2
		box.value += 5
	change.call()
	change.call()
	return [list, map, box.value]


func replaced_containers() -> Array:
	var list := [1]
	var read := func(): return list
	list.append(2)
	list = [9]
	return [read.call(), list]


func parts_of_values() -> Array:
	var v := Vector2(1, 2)
	var read := func(): return v
	var write := func():
		v.x += 5
		return v
	v.y = 7
	v.x = 3
	return [read.call(), write.call(), write.call(), v]


# A callable that names itself holds what the variable was before.
func names_itself() -> bool:
	var f: Callable
	f = func(): return f.is_null()
	return f.call()


func nested() -> Array:
	var x := 1
	var outer := func():
		x += 1
		var inner := func():
			x += 100
			return x
		x += 1
		return [inner.call(), inner.call(), x]
	x = 50
	return [outer.call(), outer.call(), x]


# Only the inner lambda uses the local: the outer one holds a copy for it.
func passed_through() -> Array:
	var x := 1
	var outer := func():
		return (func(): return x)
	x = 2
	return [outer.call().call(), x]


# A lambda of a lambda's own locals.
func inner_locals() -> Array:
	var make := func(start):
		var calls: Array = []
		for step in 2:
			start += step + 1
			calls.append(func(): return start)
		start = -1
		return calls.map(func(c): return c.call())
	return [make.call(10), make.call(20)]


func parameters(a: int, b := 3) -> Array:
	var read := func(): return [a, b]
	a = 100
	b += 1
	return [read.call(), a, b]


func match_binding(value) -> Array:
	var read: Callable
	match value:
		var got:
			read = func(): return got
	return [read.call()]


func through_signal() -> Array:
	var heard: Array = []
	var last := 0
	pinged.connect(func(value):
		last += value
		heard.append(last))
	pinged.emit(2)
	pinged.emit(3)
	return [heard, last]


func in_a_condition() -> Array:
	var n := 0
	var seen: Array = []
	while [1, 2, 3].any(func(e): return e > n) and seen.size() < 9:
		n += 1
		seen.append(n)
	return seen


# Which of several branches assigns is not known: the copy holds either way.
func maybe_assigned(late: bool) -> Array:
	var word := "early"
	var read := func(): return word
	if late:
		word += " and late"
	return [read.call(), word]


func several() -> Array:
	var a := 1
	var b := 1
	var c := 1
	var f := func(k):
		b += k
		return [a, b, c]
	a = 2
	return [f.call(1), f.call(1), a, b, c]


# Each lambda has its own: what one assigns is no change to the other's.
func siblings() -> Array:
	var x := 1
	var read := func(): return x
	var bump := func():
		x += 1
		return x
	return [bump.call(), read.call(), x]


# A lambda made in a loop, which makes one itself after it changed its copy.
func made_in_a_loop() -> Array:
	var out: Array = []
	var x := 1
	for i in 2:
		var outer := func():
			x += 1
			return func(): return x
		out.append(outer.call().call())
	return out


func cases() -> Dictionary:
	return {
		"assigned_after": assigned_after(),
		"assigned_before": assigned_before(),
		"assigned_inside": assigned_inside(),
		"assigned_on_both_sides": assigned_on_both_sides(),
		"counter_loop": counter_loop(),
		"changed_loop_variable": changed_loop_variable(),
		"running_total": running_total(),
		"while_loop": while_loop(),
		"other_loops": other_loops(),
		"shared_containers": shared_containers(),
		"replaced_containers": replaced_containers(),
		"parts_of_values": parts_of_values(),
		"names_itself": names_itself(),
		"nested": nested(),
		"passed_through": passed_through(),
		"inner_locals": inner_locals(),
		"parameters": parameters(1),
		"match_binding": match_binding("this"),
		"through_signal": through_signal(),
		"in_a_condition": in_a_condition(),
		"maybe_assigned": [maybe_assigned(true), maybe_assigned(false)],
		"several": several(),
		"siblings": siblings(),
		"made_in_a_loop": made_in_a_loop(),
	}
