# Multi-line lambdas inside brackets, statement lambdas, precedence of `as` and the ternary.
extends RefCounted

var log: Array = []


func apply(f: Callable, x):
	return f.call(x)


func both(f: Callable, g: Callable, x):
	return [f.call(x), g.call(x)]


# The lambda's block ends at the bracket on the line of its last statement.
func closed_on_last_line() -> int:
	return apply(func(x):
		var y = x * 2
		return y + 1, 20)


# The block ends at a line indented like the line of `func`; a comma passes another argument.
func closed_by_dedent() -> Array:
	return both(func(x):
		if x > 0:
			return "positive"
		return "not positive"
	, func(x):
		return x * 10
	, 3)


# Nested lambdas, both closed by brackets on one line.
func nested() -> int:
	var total := [0]
	var run := func(f: Callable): f.call()
	run.call(func():
		run.call(func():
			total[0] += 5
			total[0] += 1))
	return total[0]


# A lambda that is a statement's value, followed by more statements.
func statement_lambda() -> int:
	var add := func(a: int, b: int) -> int:
		var s := a + b
		return s
	var twice := func(v: int) -> int:
		return v * 2
	return twice.call(add.call(2, 3))


# A parenthesised lambda called at once.
func called_at_once() -> String:
	var parts: Array = []
	(func():
		parts.append("a")
		parts.append("b")).call()
	return "".join(parts)


# Inline lambdas with several statements.
func inline_statements() -> Array:
	var out: Array = []
	var f := func(v): out.append(v); out.append(v + 1)
	f.call(7)
	[1, 2].map(func(v): out.append(v * 100); return v)
	return out


# `as` applies to what precedes it, inside a ternary.
func cast_in_ternary(flag: bool):
	var v = 5
	return v as int if flag else -1


# A ternary whose branches are lambdas.
func ternary_lambda(flag: bool) -> int:
	var f: Callable = (func(): return 1) if flag else (func(): return 2)
	return f.call()


# A logical not where an operand is expected.
func not_after_operator(a: bool, b: bool) -> bool:
	return a != !b
