# Uses the statics of another script, through its class and through an instance.
extends Statics


func run() -> Array:
	var a := Statics.make("a")
	var b := Statics.make("b")
	Statics.count += 10
	var f := Statics.add
	return [Statics.add(2, 3), a.twice(4), a.id, b.id, Statics.count, count, Statics.names.size(), f.call(1, 1), add(5, 5), another(7).id]
