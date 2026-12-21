# Variables whose first value fixes their type, beside others of the same names; and dictionary
# entries that are called what a property of an engine class is.
extends RefCounted

class Other:
	extends RefCounted
	var shown = 1


var shown := {}
var count := 2
var share := 1.5
var title := "a"


func change_another(thing) -> void:
	thing.shown = true


func columns_shown() -> Array:
	change_another(Other.new())
	shown = {"columns": ["a", "b"], "amount": 3}
	var out := []
	for column in shown.columns:
		out.append(column)
	return out


# The receiver's type isn't known, and GridContainer.columns is a number
func columns_of(thing) -> Array:
	var grid := GridContainer.new()
	grid.columns = 4
	var out := [grid.columns]
	grid.free()
	for column in thing.columns:
		out.append(column)
	return out


func whole() -> Array:
	var given = 7.9
	count = given
	share = count
	title += str(count / 2)
	return [count, share / 2, title]
