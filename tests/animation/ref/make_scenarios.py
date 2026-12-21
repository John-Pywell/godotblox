"""Writes tests/animation/ref/scenarios.json: playback scenarios replayed by Godot 4.5.1
(gen_anim_ref.gd, in a scratch project) and by tests/animation/ref_test.luau.

Value tags: {"V2":[x,y]} Vector2, {"C":[r,g,b,a]} Color, {"R2":[x,y,w,h]} Rect2, {"i":n} int.
Scene: Main{T: Node2D, S: Sprite2D (hframes 8), R: receiver, AP: AnimationPlayer}.
Ops run at the start of a frame (driver node with process_priority -1000); ["frame"] ends the
frame's ops. A snapshot is recorded at the start of every frame.
"""
import json
import os


def V2(x, y):
    return {"V2": [x, y]}


def C(r, g, b, a=1.0):
    return {"C": [r, g, b, a]}


def R2(x, y, w, h):
    return {"R2": [x, y, w, h]}


def I(n):
    return {"i": n}


def val(path, times, values, interp=1, update=0, trans=None, loop_wrap=True):
    return {
        "type": "value", "path": path, "interp": interp, "update": update, "loop_wrap": loop_wrap,
        "times": times, "trans": trans or [1.0] * len(times), "values": values,
    }


def meth(path, times, calls):
    return {
        "type": "method", "path": path, "times": times, "trans": [1.0] * len(times),
        "values": [{"method": c[0], "args": list(c[1:])} for c in calls],
    }


def anim(length, tracks, loop=0):
    return {"length": length, "loop_mode": loop, "tracks": tracks}


def frames(n):
    return [["frame"]] * n


scen = []


def S(name, anims, steps, player=None, on_finished=None):
    scen.append({"name": name, "anims": anims, "player": player or {}, "on_finished": on_finished or {},
                 "steps": steps})


# a general-purpose one-shot animation
A_MAIN = anim(1.0, [
    val("T:position", [0, 1], [V2(0, 0), V2(100, 50)]),
    val("T:rotation", [0, 1], [0.0, 2.0], trans=[2.0, 1.0]),
    val("T:modulate", [0, 0.5], [C(1, 1, 1, 1), C(0.2, 0.4, 0.6, 0)]),
    val("S:frame", [0, 1], [I(0), I(7)]),
    val("T:visible", [0, 1], [False, True]),
    val("T:z_index", [0, 1], [I(-3), I(4)]),
    meth("R", [0, 0.25, 0.5, 1.0], [("mark", "k0"), ("mark", "k25"), ("mark", "k50"), ("mark", "k100")]),
])

A_SHORT = anim(0.2, [
    val("T:position:x", [0, 0.2], [10.0, 30.0]),
    meth("R", [0, 0.1, 0.2], [("mark", "s0"), ("mark", "s10"), ("mark", "s20")]),
])

A_OTHER = anim(0.3, [
    val("T:position:y", [0, 0.3], [-5.0, 25.0]),
    val("S:frame", [0, 0.15], [I(2), I(5)], update=1),
    meth("R", [0.0, 0.15, 0.3], [("mark", "o0"), ("mark", "o15"), ("mark", "o30")]),
])

S("linear_basic", {"a": A_MAIN}, [["play", "a"]] + frames(70))

S("cubic_nearest_trans", {"a": anim(1.0, [
    val("T:position:x", [0, 0.2, 0.5, 1.0], [0.0, 10.0, -5.0, 20.0], interp=2),
    val("T:position:y", [0, 0.3, 0.6], [1.0, 2.0, 3.0], interp=0),
    val("T:rotation", [0, 0.4, 0.8, 1.0], [0.0, 1.5, -1.0, 0.5], interp=2, trans=[0.5, -2.0, 1.0, 1.0]),
    val("T:scale", [0, 0.25, 0.5, 0.75, 1.0], [V2(1, 1), V2(2, 0.5), V2(3, 3), V2(0.5, 1), V2(1, 1)],
        trans=[-0.5, 0.3, 4.0, 0.0, 1.0]),
    val("T:modulate", [0, 0.3, 1.0], [C(1, 0, 0, 1), C(0, 1, 0, 0.5), C(0, 0, 1, 1)], interp=2),
    val("S:region_rect", [0, 1], [R2(0, 0, 10, 10), R2(5, 6, 20, 40)]),
])}, [["play", "a"]] + frames(66))

S("angle_interp", {"a": anim(1.0, [
    val("T:rotation", [0, 0.5, 1.0], [0.1, 6.0, 3.0], interp=3),
    val("T:position:x", [0, 0.5, 1.0], [0.2, 5.9, 1.0], interp=4),
])}, [["play", "a"]] + frames(64))

S("discrete_method", {"a": anim(0.5, [
    val("S:frame", [0, 0.1, 0.25, 0.5], [I(1), I(2), I(3), I(4)], update=1),
    meth("R", [0, 0.1, 0.25, 0.5], [("mark", "m0"), ("mark", "m10"), ("mark", "m25"), ("mark", "m50")]),
    val("T:position:x", [0.05, 0.45], [3.0, 7.0]),
])}, [["play", "a"]] + frames(40))

LOOPY = [
    val("T:position:x", [0, 0.4], [0.0, 10.0]),
    val("T:rotation", [0.1, 0.3], [1.0, 2.0], loop_wrap=False),
    val("T:position:y", [0.1, 0.3], [1.0, 2.0], interp=2),
    val("S:frame", [0, 0.25], [I(1), I(6)], update=1),
    meth("R", [0, 0.25, 0.5], [("mark", "L0"), ("mark", "L25"), ("mark", "L50")]),
]
S("loop_linear", {"a": anim(0.5, LOOPY, loop=1)}, [["play", "a"]] + frames(75))
S("loop_pingpong", {"a": anim(0.5, LOOPY, loop=2)}, [["play", "a"]] + frames(75))
S("loop_linear_backwards", {"a": anim(0.5, LOOPY, loop=1)}, [["play_backwards", "a"]] + frames(75))
S("loop_pingpong_speed3", {"a": anim(0.5, LOOPY, loop=2)}, [["set", "speed_scale", 3.0], ["play", "a"]] + frames(40))
S("loop_seek_beyond", {"a": anim(0.5, LOOPY, loop=1)},
  [["play", "a"]] + frames(3) + [["seek", 1.7, True]] + frames(3) + [["seek", -0.2]] + frames(3))

S("speed2", {"a": A_MAIN}, [["set", "speed_scale", 2.0], ["play", "a"]] + frames(40))
S("speed_negative_mid", {"a": A_MAIN}, [["play", "a"]] + frames(20) + [["set", "speed_scale", -1.5]] + frames(30))
S("play_backwards", {"a": A_MAIN}, [["play_backwards", "a"]] + frames(70))
S("custom_speed", {"a": A_MAIN}, [["play", "a", -1, 2.5]] + frames(30) + [["play", "a", -1, -1.0, True]] + frames(10))

S("seek_variants", {"a": A_MAIN}, [["play", "a"]] + frames(5) + [["seek", 0.8]] + frames(2)
  + [["seek", 0.2, True]] + frames(2) + [["seek", 0.5, True, True]] + frames(3)
  + [["seek", 1.0, True]] + frames(5) + [["seek", 0.25, True]] + frames(3))
S("seek_not_playing", {"a": A_MAIN, "b": A_SHORT}, [["seek", 0.5, True]] + frames(2)
  + [["set", "assigned_animation", "a"], ["seek", 0.5, True]] + frames(2) + [["seek", 0.1, True]] + frames(2))

S("queue", {"a": A_SHORT, "b": A_OTHER, "c": A_SHORT},
  [["play", "a"], ["queue", "b"], ["queue", "c"]] + frames(50) + [["queue", "a"]] + frames(20))
S("next", {"a": A_SHORT, "b": A_OTHER}, [["next", "a", "b"], ["play", "a"]] + frames(40))
S("finished_handler_plays", {"a": A_SHORT, "b": A_OTHER}, [["play", "a"]] + frames(50), on_finished={"a": "b"})
S("finished_handler_replays_self", {"a": A_SHORT}, [["play", "a"]] + frames(30), on_finished={"a": "a"})

PLAYER_CALLS = {
    "a": anim(0.3, [
        meth("R", [0, 0.1, 0.1], [("mark", "a0"), ("play_anim", "pa", "b"), ("mark", "a10")]),
        val("T:position:x", [0, 0.3], [0.0, 3.0]),
        meth("R", [0.1, 0.2], [("mark", "a10b"), ("mark", "a20")]),
    ]),
    "b": anim(0.2, [
        meth("R", [0, 0.1], [("mark", "b0"), ("mark", "b10")]),
        val("T:position:y", [0, 0.2], [0.0, 2.0]),
    ]),
}
S("method_play_deferred", PLAYER_CALLS, [["play", "a"]] + frames(40))
S("method_play_immediate", PLAYER_CALLS, [["play", "a"]] + frames(40), player={"callback_mode_method": 1})

STOPPER = {"a": anim(0.4, [
    meth("R", [0.1, 0.2], [("stop_anim", "st"), ("mark", "after")]),
    val("T:position:x", [0, 0.4], [0.0, 4.0]),
    meth("R", [0.1], [("mark", "other_track")]),
])}
S("method_stop_deferred", STOPPER, [["play", "a"]] + frames(30))
S("method_stop_immediate", STOPPER, [["play", "a"]] + frames(30), player={"callback_mode_method": 1})

PAUSER = {"a": anim(0.4, [
    meth("R", [0.1, 0.25], [("pause_anim", "pz"), ("mark", "after")]),
    val("T:position:x", [0, 0.4], [0.0, 4.0]),
])}
# (pause() from an IMMEDIATE method key crashes Godot 4.5.1 itself: index out of bounds in
# _blend_process after the caches were cleared, so only the deferred variant is compared)
S("method_pause_deferred", PAUSER, [["play", "a"]] + frames(12) + [["play", "a"]] + frames(25))

# (stop(true) / pause() from an IMMEDIATE method key also crash Godot 4.5.1: only stop() is safe)
S("method_replay_self_immediate", {"a": anim(0.3, [
    meth("R", [0.1, 0.3], [("play_anim", "same", "a"), ("mark", "end")]),
    val("T:position:x", [0, 0.3], [0.0, 3.0]),
])}, [["play", "a"]] + frames(30) + [["play", "a"]] + frames(5), player={"callback_mode_method": 1})

S("replay_pause_stop", {"a": A_MAIN, "b": A_SHORT},
  [["play", "a"]] + frames(10) + [["play", "a"]] + frames(5) + [["stop"]] + frames(2) + [["play", "a"]] + frames(5)
  + [["pause"]] + frames(3) + [["play"]] + frames(5) + [["stop", True]] + frames(2) + [["play", "a"]] + frames(3)
  + [["play", "b"]] + frames(3) + [["pause"], ["play", "a"]] + frames(3))

S("sub_paths", {"a": anim(0.5, [
    val("T:position:y", [0, 0.5], [0.0, 9.0]),
    val("T:modulate:a", [0, 0.5], [1.0, 0.0]),
    val("T:scale:x", [0, 0.25], [1.0, 3.0], update=1),
    val("T:modulate:g", [0, 0.5], [0.0, 1.0], interp=0),
])}, [["play", "a"]] + frames(40))

S("reset_present", {
    "RESET": anim(0.001, [
        val("T:modulate", [0], [C(1, 1, 1, 1)]),
        val("T:position:x", [0], [50.0]),
        val("S:frame", [0], [I(3)]),
    ]),
    "a": anim(0.5, [
        val("T:modulate", [0.1, 0.5], [C(1, 0, 0, 1), C(0, 0, 1, 0)]),
        val("T:position:x", [0, 0.5], [0.0, 10.0]),
        val("S:frame", [0, 0.5], [I(0), I(5)]),
    ]),
}, [["play", "a"]] + frames(20) + [["stop"]] + frames(2) + [["play", "RESET"]] + frames(3))

S("physics_mode", {"a": A_SHORT, "b": A_OTHER}, [["play", "a"], ["queue", "b"]] + frames(40),
  player={"callback_mode_process": 0})
S("manual_mode", {"a": A_MAIN}, [["play", "a"]] + frames(3) + [["advance", 0.1]] + frames(1) + [["advance", 0.0]]
  + [["advance", 0.35], ["advance", 0.4]] + frames(1) + [["advance", -0.3]] + frames(1) + [["advance", 0.6]] + frames(2),
  player={"callback_mode_process": 2})
S("advance_while_idle", {"a": A_MAIN}, [["play", "a"]] + frames(2) + [["advance", 0.3]] + frames(2) + [["advance", 1.0]] + frames(3))
S("autoplay", {"a": A_SHORT}, frames(20), player={"autoplay": "a"})
S("autoplay_physics_immediate", {"a": A_SHORT}, frames(20),
  player={"autoplay": "a", "callback_mode_process": 0, "callback_mode_method": 1})

S("current_assigned_setters", {"a": A_MAIN, "b": A_SHORT},
  [["set", "current_animation", "a"]] + frames(5) + [["set", "assigned_animation", "b"]] + frames(5)
  + [["stop"]] + frames(1) + [["set", "assigned_animation", "a"]] + frames(3) + [["set", "current_animation", "b"]]
  + frames(3) + [["set", "current_animation", "a"]] + frames(3) + [["set", "current_animation", ""]] + frames(2))

S("discrete_force_continuous", {"a": anim(0.5, [
    val("S:frame", [0, 0.2, 0.4], [I(1), I(4), I(2)], update=1),
    val("T:position:x", [0, 0.25], [1.0, 2.0], update=1),
])}, [["play", "a"]] + frames(35), player={"callback_mode_discrete": 2})

S("discrete_dominant_mixed", {"a": anim(0.5, [
    val("T:position:x", [0, 0.5], [0.0, 5.0]),
    val("T:position:x", [0.1, 0.3], [100.0, 200.0], update=1),
])}, [["play", "a"]] + frames(35), player={"callback_mode_discrete": 0})
S("discrete_recessive_mixed", {"a": anim(0.5, [
    val("T:position:x", [0, 0.5], [0.0, 5.0]),
    val("T:position:x", [0.1, 0.3], [100.0, 200.0], update=1),
])}, [["play", "a"]] + frames(35))

S("section", {"a": A_MAIN}, [["play_section", "a", 0.2, 0.6]] + frames(30))
S("inactive", {"a": A_MAIN}, [["play", "a"]] + frames(3) + [["set", "active", False]] + frames(3)
  + [["seek", 0.5, True]] + frames(1) + [["set", "active", True]] + frames(3))
S("queue_clear_and_play_while_queued", {"a": A_SHORT, "b": A_OTHER, "c": A_MAIN},
  [["play", "a"], ["queue", "b"], ["clear_queue"]] + frames(16) + [["play", "a"], ["queue", "b"], ["play", "c"]] + frames(5))

S("setv_method_args", {"a": anim(0.3, [
    meth("R", [0.0, 0.1, 0.2], [("setv", 1.5), ("setv", -2.0), ("setv", 7.25)]),
])}, [["play", "a"]] + frames(25))

S("finished_handler_stops", {"a": A_SHORT}, [["play", "a"]] + frames(20), on_finished={"a": "!stop"})
S("finished_handler_stop_keep", {"a": A_SHORT}, [["play", "a"]] + frames(20), on_finished={"a": "!stop_keep"})
SEEKER = {"a": anim(0.5, [
    meth("R", [0.1, 0.3], [("seek_anim", "sk", 0.35), ("mark", "m30")]),
    val("T:position:x", [0, 0.5], [0.0, 5.0]),
    val("S:frame", [0, 0.2, 0.4], [I(1), I(2), I(3)], update=1),
    meth("R", [0.4], [("mark", "m40")]),
])}
S("method_seek_deferred", SEEKER, [["play", "a"]] + frames(35))
# (seek(t, true) from an IMMEDIATE method key: the nested process re-runs the outer instance's
# method keys, so Godot 4.5.1 recurses until the stack overflows; not compared)
S("loop_from_end_custom_speed", {"a": anim(0.5, LOOPY, loop=1)}, [["play", "a", -1, -2.0, True]] + frames(30)
  + [["play", "a", -1, 1.0, False]] + frames(5))
S("queue_while_stopped_then_queue_more", {"a": A_SHORT, "b": A_OTHER},
  [["queue", "a"], ["queue", "b"], ["queue", "a"]] + frames(60))

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "scenarios.json")
with open(out, "w", encoding="utf8") as f:
    json.dump(scen, f, indent=1)
print("wrote", len(scen), "scenarios to", out)
