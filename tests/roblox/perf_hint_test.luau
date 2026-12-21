local PerfHint = require("../../src/roblox/PerfHint")

local function no() return false end
local function yes() return true end
-- Runs `seconds` at `fps` and returns how many times the message came due.
local function run(hint, fps, seconds, countable, lowest)
	local shown = 0
	for _ = 1, math.floor(fps * seconds + .5) do
		if PerfHint.frame(hint, 1 / fps, countable ~= false, lowest or no) then shown += 1 end
	end
	return shown
end

-- 60 and 56 fps never ask.
local hint = PerfHint.new()
assert(run(hint, 60, 600) == 0)
assert(run(hint, 56, 600) == 0)

-- A steady 50 fps asks after about six seconds, then once every three minutes.
hint = PerfHint.new()
assert(run(hint, 50, 5) == 0)
assert(run(hint, 50, 2) == 1)
assert(run(hint, 50, 170) == 0)
assert(run(hint, 50, 12) == 1)
-- Never more often than that: a span ends a little after the three minutes.
local hour = run(hint, 50, 3600)
assert(hour == 19 or hour == 20, hour)

-- A short dip does not ask, nor does one long frame between good ones.
hint = PerfHint.new()
for _ = 1, 50 do
	assert(run(hint, 40, 3) == 0)
	assert(run(hint, 60, 9) == 0)
end
for _ = 1, 50 do
	assert(not PerfHint.frame(hint, .8, true, no))
	assert(run(hint, 60, 5) == 0)
end

-- Frames that do not count (loading, window behind another) never ask and start the count again.
hint = PerfHint.new()
assert(run(hint, 15, 600, false) == 0)
assert(run(hint, 50, 5) == 0)
assert(run(hint, 15, 1, false) == 0)
assert(run(hint, 50, 5) == 0)
assert(run(hint, 50, 2) == 1)

-- Already on the lowest quality: nothing, however slow. Raising it again asks at once.
hint = PerfHint.new()
assert(run(hint, 30, 3600, true, yes) == 0)
assert(run(hint, 30, 7) == 1)
-- Lowering it during the wait keeps the game quiet after the wait too.
assert(run(hint, 30, 600, true, yes) == 0)

for _, locale in { "en-us", "fr-fr", "de-de", "es-es", "pt-br", "ja-jp", "zh-cn", "zh-tw", "ru-ru", "tr-tr" } do
	assert(#PerfHint.text(locale) > 20)
	assert(locale == "en-us" or PerfHint.text(locale) ~= PerfHint.text("en-us"), locale)
end
assert(PerfHint.text("zh-tw") ~= PerfHint.text("zh-cn"))
assert(PerfHint.text("tlh") == PerfHint.text("en-us"))
assert(PerfHint.text(nil) == PerfHint.text("en-us"))
print("PASS perf hint: threshold, three-minute spacing, dips, uncounted frames, lowest quality, languages")
