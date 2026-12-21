extends RefCounted
## Text looked up by key (text/words.csv).


func greeting() -> String:
	return tr("GREETING")


static func lines() -> String:
	return TranslationServer.translate("TWO_LINES")
