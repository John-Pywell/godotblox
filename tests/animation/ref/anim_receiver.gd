extends Node
# Target of the method tracks in scenarios.json.

var drv
var ap: AnimationPlayer
var v = 0.0

func mark(tag):
	drv.ev.append("C:mark:" + str(tag))

func play_anim(tag, n):
	drv.ev.append("C:play_anim:" + str(tag))
	ap.play(n)

func stop_anim(tag):
	drv.ev.append("C:stop_anim:" + str(tag))
	ap.stop()

func stop_keep(tag):
	drv.ev.append("C:stop_keep:" + str(tag))
	ap.stop(true)

func pause_anim(tag):
	drv.ev.append("C:pause_anim:" + str(tag))
	ap.pause()

func seek_anim(tag, t):
	drv.ev.append("C:seek_anim:" + str(tag))
	ap.seek(t, true)

func setv(x):
	v = x
