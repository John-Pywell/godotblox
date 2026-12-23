--!nonstrict
-- Hooks: the places where one game adjusts the runtime. Every field is optional; without them
-- the runtime follows Godot. A game fills them in from its own module before `Main.boot`:
--
--   local Hooks = require("@engine/core/Hooks")
--   Hooks.shaders["res://fx/wave.gdshader"] = Graphics.shaderHandler(function(h, item, tex, ...) end)
--   Hooks.pauseOnlyProcess = function(node) return node.__path == "res://ui/PauseCursor.gd" end
--
-- A hook that takes a node is asked once per node where the runtime can cache the answer (noted
-- below), so it must depend only on what the node is, not on its current state, unless the
-- description says otherwise. `node.__path` is the res:// path of the node's script.

local Hooks = {}

---------------------------------------------------------------------------------------------
-- Rendering
---------------------------------------------------------------------------------------------
-- Luau ports of the game's shaders: the path of a .gdshader file -> material handler
-- (see scene/Graphics.luau: shaderHandler, frameShader). A ShaderMaterial whose shader has no
-- handler draws its texture unchanged.
Hooks.shaders = {}

-- The same for shaders embedded in a scene, which have no path: a string that occurs in the
-- shader's source -> material handler.
Hooks.embeddedShaders = {}

-- The same in the 3D world, where a platform without shaders draws a picture with a tint: the
-- path of a .gdshader file -> function(material, look, node) that fills in what a surface with
-- this material looks like (render3d/Looks.luau lists the fields). It is asked once for each
-- change of the material. `node` tells nodes with the same material apart: it is a node that has
-- shader values of its own (`set_instance_shader_parameter`), else nil.
Hooks.looks = {}

-- The same for shaders whose code a script holds: a string that occurs in it -> the function.
Hooks.embeddedLooks = {}

-- surroundings(environment) -> {ambient = vector, sky = string, sun = number} | nil, for a sky that a shader draws; asked
-- every frame. `ambient`: the light that comes from everywhere, as an sRGB colour, where the environment
-- takes it from the sky. `sky`: what the names of six pictures of the project begin with ("art/evening"
-- for art/evening_bk.png, _dn, _ft, _lf, _rt and _up), which the hook `draw_pictures` of the build made with
-- `cube` of tools/assets_skies.py. A sky that changes with the time of day is a few of them.
-- `sun`: the share of the sun's light that the scene gets (all of it without).
Hooks.surroundings = nil

-- hidden() -> boolean: nothing of the game is seen now (a loading screen covers it), so that long tasks
-- (the WorkerThreadPool's) may slow the frames down. Asked after a frame that has such tasks left.
Hooks.hidden = nil

-- layeredViewport(viewport) -> boolean. A SubViewport whose picture depends only on the
-- texture, visibility and modulate of its direct children (a sprite sheet composed of layers).
-- It is redrawn when one of those changes instead of every frame. Cached per viewport.
Hooks.layeredViewport = nil

-- solidBarRows[texture path] = { {r, g, b}, ... } (0-255, one entry per pixel row from the
-- second row down). A TextureProgressBar texture made of solid rows inside a one-pixel
-- transparent border is drawn as rectangles of these colours, which stay sharp when the
-- display scales the bar down.
Hooks.solidBarRows = {}

-- fallbackFont: the res:// path of the font used for a font the asset build has no pages for.
-- Default: the `default` font of the font index, else its first font.
Hooks.fallbackFont = nil

-- Lights. A display that bakes still lights into what they reach (the Roblox display) has to
-- know which lights move or come and go. All three are cached per light.
--   projectile(node) -> boolean   `node` is a short-lived fast body; lights below it are
--                                 treated as moving and are never baked.
--   placedScene(path) -> boolean  whether the scene file at `path` is level content, placed
--                                 when the level was made. A light of any other scene is an
--                                 effect that a script spawned. Default: every scene is placed.
--   steadyLight(light) -> boolean a light that is never treated as an effect, whichever scene
--                                 it came from.
Hooks.projectile = nil
Hooks.placedScene = nil
Hooks.steadyLight = nil

---------------------------------------------------------------------------------------------
-- Scene tree
---------------------------------------------------------------------------------------------
-- pauseOnlyProcess(node) -> boolean. A node whose `_process` does something only while the
-- tree is paused (a menu cursor); it is left out of the per-frame list while the game runs.
-- Cached when the process list is built.
Hooks.pauseOnlyProcess = nil

-- selectiveInput = { node = function(node) -> boolean, event = function(event) -> boolean }.
-- Nodes for which `node` is true have input callbacks that react only to events for which
-- `event` is true; they are not called for any other event. Saves the dispatch of every mouse
-- motion to hundreds of buttons. `node` is cached when the input list is built.
Hooks.selectiveInput = nil

-- distanceThrottle = { group = "enemy", rayCasts = true, midX, midY, farX, farY }.
-- Nodes of `group` run `_process` / `_physics_process` (and, with rayCasts, every RayCast2D
-- updates) every third frame when further than (midX, midY) pixels from the centre of the
-- camera and every sixth frame beyond (farX, farY). Off by default: it changes behaviour.
-- Must be set before the nodes join the group.
Hooks.distanceThrottle = nil

---------------------------------------------------------------------------------------------
-- Animation
---------------------------------------------------------------------------------------------
-- A looping animation whose tracks only change how a node looks (frame, position, scale,
-- rotation, modulate, visible, ...) is not evaluated while its node is beyond a margin around
-- the screen; its time still advances. Not in headless runs.
--
-- distantTrack(kind, path, methods) -> boolean names further tracks that such a loop may
-- have and still be left alone far from the screen, because nothing of them is heard or seen
-- there (the margin is then wider, past the reach of 2D sounds). kind is "audio", "method"
-- (methods: the names its keys call) or "value" (a property not in the list above).
-- Cached per animation.
Hooks.distantTrack = nil

-- visualLoopStep = n: on screen, those loops are evaluated every n-th frame instead of
-- every frame (3: 20 times a second). For games whose loops are sprite frames at a low rate;
-- a loop that moves something smoothly would stutter.
Hooks.visualLoopStep = nil

---------------------------------------------------------------------------------------------
-- Physics
---------------------------------------------------------------------------------------------
-- idleArea(node) -> boolean. Asked every time the area would be evaluated: true while the
-- Area2D's script ignores what the area overlaps (and the area is not monitorable). Its
-- overlaps are then worked out only when something asks for them.
Hooks.idleArea = nil

-- areaSkipsTerrain(area) -> boolean. An Area2D that only reacts to moving bodies and never to
-- the static collision polygons of tile maps. Asked when the area enters the tree.
Hooks.areaSkipsTerrain = nil

-- terrain(owner) -> boolean. Whether the static collision polygons built for `owner` (a tile
-- map layer) are terrain in the sense of areaSkipsTerrain. Default: all are.
Hooks.terrain = nil

---------------------------------------------------------------------------------------------
-- Input
---------------------------------------------------------------------------------------------
-- keys[the platform's name of a key] = Godot's name of the key it stands in for. For a key that
-- the platform keeps for itself, as Roblox does Escape: Hooks.keys.M = "Escape". While the player
-- types into a LineEdit or a TextEdit the key is itself. (The texts that name the key: texts.csv
-- of the port directory.)
Hooks.keys = {}

---------------------------------------------------------------------------------------------
-- Audio
---------------------------------------------------------------------------------------------
-- music(path) -> boolean. Whether the stream at a res:// path is music. Music starts on the
-- device even while silent (a back end may otherwise wait until a voice is audible, and a
-- track that fades in has to keep time), and a track played once ends when the device says
-- it has, not when the simulated clock does.
Hooks.music = nil

return Hooks
