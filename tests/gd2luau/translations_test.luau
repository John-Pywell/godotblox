--!nonstrict
-- The game's text by language: tests/gd2luau/project/text/words.csv through
-- tools/gen_translations.py, read by TranslationServer and tr().
local T = require("../core/testkit")
local H = require("./harness")
local Singletons = require("../../src/engine/scene/Singletons")
local Platform = require("../../src/engine/core/Platform")
local Array = require("../../src/engine/core/Array")
Singletons.install()
local TranslationServer = Singletons.TranslationServer

T.section("the CSV as Godot's importer reads it")
T.eq(TranslationServer.get_loaded_locales(), Array.from({ "en", "fr" }), "a column for each language; _notes is none")
T.eq(TranslationServer.get_locale(), "en", "the language at the start is the fallback's")
T.eq(TranslationServer.translate("GREETING"), "Hello, world", "a comma inside quotes")
T.eq(TranslationServer.translate("QUOTED"), 'She said "hi"', "doubled quotes")
T.eq(TranslationServer.translate("TWO_LINES"), "one\ntwo", "an escaped line break")
T.eq(TranslationServer.translate("SPREAD"), "first\nsecond", "a line break inside quotes")
T.eq(TranslationServer.translate("EMPTY"), "EMPTY", "a key with no text shows as the key")
T.eq(TranslationServer.translate("NO_SUCH_KEY"), "NO_SUCH_KEY", "and so does a key that is not there")
T.eq(TranslationServer.translate("## a heading: no key"), "## a heading: no key", "a row with no key is not a text")
T.eq(TranslationServer.translate(""), "", "nothing translates to nothing")

T.eq(TranslationServer.translate("KEY"), "M", "the port's own text takes the place of the game's (port/texts.csv)")
T.eq(TranslationServer.translate("NOT_THE_GAMES"), "NOT_THE_GAMES", "and adds none")

T.section("another language")
local changes = 0
local tree = { root = { propagate_notification = function(_self, what)
	if what == 2010 then
		changes += 1
	end
end } }
Singletons.Engine._tree = tree
TranslationServer.set_locale("fr")
T.eq(changes, 1, "the tree is told the language changed")
T.eq(TranslationServer.get_locale(), "fr")
T.eq(TranslationServer.translate("GREETING"), "Bonjour")
T.eq(TranslationServer.translate("TWO_LINES"), "un\ndeux")
T.eq(TranslationServer.translate("KEY"), "Échap", "a language the port has no text in keeps the game's")
T.eq(TranslationServer.translate("ONLY_ENGLISH"), "Only here", "a text the language lacks comes from the fallback")
T.eq(TranslationServer.translate("QUOTED"), 'She said "hi"', "an empty text too")
TranslationServer.set_locale("fr")
T.eq(changes, 1, "setting the same language again tells no one")
TranslationServer.set_locale("fr-CA")
T.eq(TranslationServer.get_locale(), "fr_CA", "a locale is spelled with an underscore")
T.eq(TranslationServer.translate("GREETING"), "Bonjour", "a region falls back on its language")
TranslationServer.set_locale("de")
T.eq(TranslationServer.translate("GREETING"), "Hello, world", "a language with no text falls back")
Singletons.Engine._tree = nil

T.section("from a script")
TranslationServer.set_locale("fr")
local Translated = H.script("translated")
T.eq(Translated.new():greeting(), "Bonjour", "tr()")
T.eq(Translated.lines(), "un\ndeux", "TranslationServer.translate() in a static function")

T.section("the language of the machine")
TranslationServer._reset()
Platform.locale = "fr_FR"
T.eq(TranslationServer.get_locale(), "fr_FR", "the first language is the platform's")
T.eq(TranslationServer.translate("GREETING"), "Bonjour")
Platform.locale = nil
TranslationServer._reset()

T.finish("translations_test")
