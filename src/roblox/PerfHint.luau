--!nonstrict
-- When the game runs slowly, tell the player to lower Roblox's graphics quality.
-- Roblox's top quality levels draw extra full-screen passes over the empty 3D world
-- behind the game, which on a weak GPU costs more than the game itself, and a game
-- cannot change the setting. This file decides when to say so and uses no Roblox API
-- (tests/roblox/perf_hint_test.luau); the client entry script draws the message.
local PerfHint = {}
-- Frames a second below which the game counts as slow.
PerfHint.LIMIT = 55
-- Slow means WINDOWS spans of WINDOW seconds in a row that each averaged below LIMIT:
-- one long frame (a scene loading) spoils a single span only.
PerfHint.WINDOW = 2
PerfHint.WINDOWS = 3
-- Seconds between two messages, and how long one stays up.
PerfHint.EVERY = 180
PerfHint.SHOW = 12

-- By language of the player's locale ("fr" of "fr-fr"); Chinese by script.
local TEXT = {
	en = "Low frame rate. In the Roblox menu, open Settings, set Graphics Mode to Manual and Graphics Quality to the lowest.",
	fr = "Jeu ralenti. Dans le menu Roblox, ouvrez Paramètres, mettez le mode graphique sur Manuel et la qualité graphique au minimum.",
	de = "Niedrige Bildrate. Öffne im Roblox-Menü die Einstellungen, stelle den Grafikmodus auf Manuell und die Grafikqualität auf die niedrigste Stufe.",
	es = "El juego va lento. En el menú de Roblox, abre Configuración, pon el modo de gráficos en Manual y la calidad gráfica al mínimo.",
	pt = "O jogo está lento. No menu do Roblox, abra Configurações, defina o modo gráfico como Manual e a qualidade gráfica no mínimo.",
	ja = "動作が重くなっています。Robloxメニューの設定で、グラフィックモードを手動にして、グラフィック品質を最低にしてください。",
	zh = "帧率过低。请在 Roblox 菜单的设置中，将图形模式设为手动，并将图形质量调到最低。",
	["zh-hant"] = "幀率過低。請在 Roblox 選單的設定中，將圖形模式設為手動，並將圖形品質調到最低。",
	ru = "Низкая частота кадров. В меню Roblox откройте настройки, выберите ручной режим графики и самое низкое качество графики.",
	tr = "Kare hızı düşük. Roblox menüsünde Ayarlar'ı aç, Grafik Modu'nu Manuel yap ve Grafik Kalitesi'ni en düşüğe getir.",
}

-- The message for a locale id such as "en-us", "pt_BR" or "zh-tw" (English when unknown).
function PerfHint.text(locale)
	local id = string.lower((string.gsub(locale or "", "_", "-")))
	local base = string.match(id, "^%a+") or "en"
	if base == "zh" and (string.find(id, "hant", 1, true) or string.match(id, "^zh%-tw") or string.match(id, "^zh%-hk") or string.match(id, "^zh%-mo")) then
		base = "zh-hant"
	end
	return TEXT[base] or TEXT.en
end

function PerfHint.new()
	return { time = 0, frames = 0, span = 0, slow = 0, last = -math.huge }
end

-- Call once for every frame Roblox draws, with the seconds since the one before.
-- `countable` is false while the frame rate says nothing about the game: a scene is
-- loading, or the window is not in front. `lowest()` tells whether the player's
-- graphics quality is already the lowest. Returns true when the message is due.
function PerfHint.frame(self, dt, countable, lowest)
	self.time += dt
	if not countable then
		self.frames, self.span, self.slow = 0, 0, 0
		return false
	end
	self.frames += 1
	self.span += dt
	if self.span < PerfHint.WINDOW then return false end
	local fps = self.frames / self.span
	self.frames, self.span = 0, 0
	if fps >= PerfHint.LIMIT then
		self.slow = 0
		return false
	end
	self.slow += 1
	if self.slow < PerfHint.WINDOWS or self.time - self.last < PerfHint.EVERY then return false end
	self.slow = 0
	if lowest() then return false end
	self.last = self.time
	return true
end

return PerfHint
