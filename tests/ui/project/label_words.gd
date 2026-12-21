extends "res://case.gd"
## Texts that are translated: when, for which modes, and what scripts are told.

class Watched extends Label:
	var case

	func _notification(what: int) -> void:
		if what == NOTIFICATION_TRANSLATION_CHANGED:
			case.say("%s translation changed" % name)

func shown(l: Label) -> String:
	return "%s %d %s" % [l.text, l.get_total_character_count(), v(l.get_combined_minimum_size())]

func make(item_name: String, mode: Node.AutoTranslateMode) -> Watched:
	var l := Watched.new()
	l.case = self
	l.name = item_name
	l.auto_translate_mode = mode
	l.text = "GREETING"
	return l

func run() -> void:
	var a := make("a", AUTO_TRANSLATE_MODE_INHERIT)
	say("outside " + shown(a))
	add_child(a)
	say("inside " + shown(a))
	var off := Node.new()
	off.auto_translate_mode = AUTO_TRANSLATE_MODE_DISABLED
	add_child(off)
	var b := make("b", AUTO_TRANSLATE_MODE_INHERIT)
	var c := make("c", AUTO_TRANSLATE_MODE_ALWAYS)
	var d := make("d", AUTO_TRANSLATE_MODE_DISABLED)
	say("add")
	off.add_child(b)
	off.add_child(c)
	add_child(d)
	for l: Label in [a, b, c, d]:
		say(shown(l) + " %s %s" % [l.can_auto_translate(), l.atr("SAVE")])
	say("french")
	TranslationServer.set_locale("fr")
	for l: Label in [a, b, c, d]:
		say(shown(l) + " %s" % l.atr("SAVE"))
	await frames(2)
	say("sizes %s %s" % [v(a.size), v(d.size)])
	say("modes")
	d.auto_translate_mode = AUTO_TRANSLATE_MODE_INHERIT
	off.auto_translate_mode = AUTO_TRANSLATE_MODE_INHERIT
	c.auto_translate_mode = AUTO_TRANSLATE_MODE_DISABLED
	for l: Label in [a, b, c, d]:
		say(shown(l))
	a.text = "SAVE"
	say(shown(a) + " " + tr("SAVE") + " " + atr("SAVE") + " " + atr_n("SAVE", "TWO", 2))
	a.text = "not a key"
	say(shown(a))
	TranslationServer.set_locale("en")
	say(shown(b))
	off.free()
	d.free()
	a.free()
