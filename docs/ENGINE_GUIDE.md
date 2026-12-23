# Engine developer guide

Read this before changing the runtime in `src/engine/`. A port runs the game's *unmodified
logic* (GDScript transpiled to Luau) on a hand-written Godot-4.5-compatible 2D runtime.
"Compatible" means: the same class names, property names, method names, signals, defaults, call
order and numeric behaviour as Godot 4.5. Read `ARCHITECTURE.md` first (value representation,
class system); this file has the practical rules.

## Ground rules

* **Reference implementation**: the Godot 4.5-stable C++ source. Port behaviour from it rather
  than from memory, and name the C++ file you ported from in a comment at the top of each
  section. Keep Godot's quirks (ordering, epsilons, clamps): game scripts depend on them.
* The runtime knows no game. No game name, path, node name, group or asset in `src/`. What one
  game needs differently goes through `core/Hooks.luau` (below), and a behaviour that deviates
  from Godot for speed is off unless a hook turns it on.
* Engine code is plain Luau: only the Luau standard library (`math`, `string`, `table`,
  `buffer`, `bit32`, `utf8`, `vector`, `coroutine`, `os.clock`, `debug.traceback`). No Roblox
  globals, no Lune modules, no `require` other than relative string requires
  (`require("../core/Class")`). Everything platform-specific goes through `core/Platform.luau`.
* Files start with `--!nonstrict`, tabs for indentation, no `init.luau`.
* Never instantiate a class at module load time (classes are finalised at first instantiation
  and must be complete by then). Module-level code only defines classes.
* Performance matters: on most players' machines the runtime runs in the Luau *interpreter*, 60
  times a second, with thousands of nodes. Avoid per-frame allocations and closures in hot
  paths, cache `self.x` in locals, prefer numeric loops over iterators, do not create
  `Rect2`/`Transform2D` tables where plain numbers do, and keep work proportional to what moved,
  not to scene size.
* Never edit `generated/**` by hand, and never run Godot on a game project (see "Reference data
  from real Godot").
* Verify before you report: compile check, the tests, and a headless boot of a game (below).

## Commands

From the toolkit folder. `<port>` is a game's port directory; without `--port` the tools use
`GODOTBLOX_PORT`, or the `godotblox.json` at or above the current directory.

```
python tools/fetch_bin.py                       # once: lune and luau into tools/bin
python tools/check_luau.py                      # compile-check the runtime, templates, tests, examples
python tools/check_luau.py --port <port>        # ... and a port's own and generated Luau
python tools/run_tests.py [filter ...]          # the runtime's tests (tests/**/*_test.luau)
python tools/run_tests.py --port <port>         # a port's own tests (<port>/tests/**/*_test.luau)
python tools/build.py --port <port>             # transpile, convert, assets, place file
python tools/run_headless.py --port <port> 120  # boot the game under Lune for 120 frames:
                                                # prints script errors (deduplicated) and timing
python tools/run_headless.py --port <port> 60 --scene res://levels/town.tscn --shot town.png
tools/bin/lune run tests/<area>/<x>_test.luau   # one test
```

Tests live in `tests/<area>/`, use `tests/core/testkit.luau` (`T.section`, `T.eq`, `T.near`,
`T.ok`, `T.finish(name)`; exit code 1 on failure) and `require` engine modules by relative path.
A test passes when it exits with 0. A test that needs classes calls the boot helpers first:

```lua
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load(); Natives.install()          -- every class exists after this
local Class = require("../../src/engine/core/Class")
local node = Class.byName.Node2D.new()
```

A scene tree for tests: `local tree = Class.byName.SceneTree.new(); local root =
Class.byName.Window.new(); root.name = "root"; tree.root = root; Classes.attach(tree, root);
tree:_set_root(root)`; then `root:add_child(x)` and `tree:_iterate(1/60)` per frame. The tests
of the toolkit need no game: one that needs project settings or fonts supplies them itself
(`tests/input/common.luau`, the synthetic font in `tests/core/port_fixes_test.luau`).

A whole game as several machines, without Roblox: a test of the port's own starts one process for
the server and one for each player. Each makes its session in the `prepare` option of
`Runner.run` (`LiveSession.server(port, {max_players = n})`, `LiveSession.client(port, {user = 11,
name = "Ann"})`), calls `session.pump()` in its `frame` option, where it also does what its player
does, and sets `live = true` so that the frames leave time for the sockets. The headers of
`src/headless/LiveSession.luau` and `Runner.luau` have the details.

## Hooks (`core/Hooks.luau`)

The one place where a game adjusts the runtime. Every field is optional and documented in the
file; a port fills them in from a module of its own that its `Main.client.luau` and
`Main.headless.luau` require before `Main.boot`:

| hook | for |
|---|---|
| `shaders`, `embeddedShaders` | Luau versions of the game's shaders, by file path or by a string of the source |
| `looks`, `embeddedLooks`, `surroundings` | what the shaders of the 3D world look like, and the light and the pictures of a sky that a shader draws |
| `layeredViewport`, `solidBarRows`, `fallbackFont` | drawing shortcuts and substitutions |
| `projectile`, `placedScene`, `steadyLight` | which lights the Roblox display may bake |
| `pauseOnlyProcess`, `selectiveInput`, `distanceThrottle` | leaving nodes out of per-frame work |
| `distantTrack`, `visualLoopStep` | how looping animations are evaluated far from, and on, the screen |
| `idleArea`, `areaSkipsTerrain`, `terrain` | physics work that a game's scripts never look at |
| `music` | which streams are music |
| `keys` | keys that stand in for ones the platform keeps for itself (Roblox: Escape) |

Related, outside that file: `OS._features` (feature tags for `OS.has_feature`),
`Main.interleave` (30 Hz logic for parts of a game that can afford it), `Devices.setTouchLayer`
(a game's own touch controls) and `Display.keepPixels` in `src/roblox/`.

A shader port is a material handler. For a shader that moves or tints quads:

```lua
local Hooks = require("@engine/core/Hooks")
local Graphics = require("@engine/scene/Graphics")
-- draw(h, item, tex, x, y, w, d, sx, sy, sw, sh, flipX, flipY): h.mat is the ShaderMaterial,
-- h.R the renderer (R:texture_rgba, R:push, R:pop, ...)
Hooks.shaders["res://fx/wave.gdshader"] = Graphics.shaderHandler(function(h, _item, tex, x, y, w, d, sx, sy, sw, sh, fx, fy)
	local lift = math.sin(h.R.time * 4) * (h.mat:get_shader_parameter("height") or 2)
	h.R:texture(tex, x, y + lift, w, d, sx, sy, sw, sh, fx, fy)
end)
```

For a shader that rewrites pixels, `Graphics.frameShader(step, name, keyFn, gen, rowsPerChunk)`
keeps one cached image per source region and parameter set and spreads its pixel updates over
frames (see the comment above it in `scene/Graphics.luau`).

## Writing a native class

```lua
local Class = require("../core/Class")
local CanvasItem = require("./CanvasItem")            -- module returns {CanvasItem=, Node2D=, ...}
local Node2D = CanvasItem.Node2D

local Sprite2D = Class.native("Sprite2D", Node2D)     -- same name and parent as in Godot
Sprite2D.SOME_CONSTANT = 1
Class.signal(Sprite2D, "frame_changed")
Class.prop(Sprite2D, "centered", true)                -- stored property, default on the class
Class.prop(Sprite2D, "frame", 0, function(self, v)    -- stored property with side effects
	self.frame = v                                    -- the setter stores the raw field itself
	Object._emit(self, "frame_changed")               -- emit only if someone ever asked for it
end)
Class.vprop(Sprite2D, "frame_coords", getter, setter) -- computed property (no stored field)
function Sprite2D.__init(self) self._cache = {} end   -- per-instance mutable state only
function Sprite2D.get_rect(self) ... end
```

* `tools/gen_natives.py` takes class data from the Godot API: constants, signals and the default
  of every property. `--bundled` writes `src/engine/gen/NativeData.luau` (the classes the runtime
  declares plus the common ones); a build writes `<port>/generated/res/_natives.luau` (those
  plus every class the game touches), which the runtime prefers. `Natives.install()` creates
  **stub classes** for anything not hand-written and adds every property, constant and signal a
  hand-written class did not declare itself. So: declare by hand only what needs behaviour
  (setters, getters, methods); plain data properties already exist with Godot's defaults, and
  Array/Dictionary-typed ones get a fresh container per instance. Property defaults of classes
  below `Node3D` are not taken.
* **Property access model**. The transpiler relies on it:
  * reads of stored properties are raw field reads (`node.position`); scripts are compiled to that
  * a property that has a setter is written by scripts through `setp(obj, "name", v)` /
    `obj:set_name(v)`, never by a raw write. **The transpiler learns which names have setters /
    getters by scanning `src/engine/**` for `Class.prop(X, "name", default, setter)` and
    `Class.vprop(X, "name", ...)` written with literal strings on one line** — always use that form.
    A name that has a setter in *any* class is routed through `setp` everywhere, so do not give
    hot, plain-data properties a setter without need.
  * virtual properties are read through `getp(obj, "name")` / `obj:get_name()`.
  * inside the engine, write fields directly only when you intend to skip the side effects.
* Internal fields and methods are prefixed with `_` (scripts never declare underscore names, except
  Godot virtuals such as `_ready`). Do not use these names for internals: `_process`,
  `_physics_process`, `_input`, `_ready`, `_init`, `_enter_tree`, `_exit_tree`, `_draw`,
  `_notification`, `_period`, `_disable`, `_play_anim`, any `_on_*`.
* Signals: `Class.signal(C, "name")` declares; they are created lazily. Emit with
  `Object._emit(self, "name", ...)` (= `local s = rawget(self, "name"); if s then s:emit(...) end`).
  Engine code that needs a signal object uses `Variant.sig(obj, "name")`.
* Calling script callbacks from the engine: use `Signal.safeCall(f, obj, ...)` so a script error is
  reported and never unwinds engine state. Callables (`Signal.Callable` tables or raw functions) are
  invoked with `Signal.Callable.invoke(c, ...)`.
* Deferred calls: `Signal.defer(callable_or_function, ...)`; flushed by the main loop.
* An object's id that scripts get to see comes from `Class.idOf(obj)`, not from `obj._id`: it is
  what lets `instance_from_id` find the object.
* Freed objects: `obj._freed == true`. Check it before using stored node references.

### Node lifecycle hooks (classes are flat: call the parent's hook explicitly)

| hook | when |
|---|---|
| `C._enter_native(self)` | node entered the tree (before the script's `_enter_tree`); `self._tree` is set |
| `C._post_enter_native(self)` | each time the node and its children have entered the tree (Godot's `NOTIFICATION_POST_ENTER_TREE`) |
| `C._ready_native(self)` | once, right before the script's `_ready` (children are ready) |
| `C._exit_native(self)` | leaving the tree (after the script's `_exit_tree`) |
| `C._parented(self)` / `C._unparented(self)` | after `add_child` / before `remove_child` |
| `C._predelete(self)` | from `free()` |
| `C._internal_process(self, delta)` | every idle frame while `Node.set_process_internal(self, true)` |
| `C._internal_physics_process(self, delta)` | every physics tick while `set_physics_process_internal(self, true)` |
| `C._moved_in_parent(self)` | after `move_child` |
| `C._transform_notified(self)` | of a Node3D: with `NOTIFICATION_TRANSFORM_CHANGED`, before the script hears it |

Example: `function Area2D._enter_native(self) CollisionObject2D._enter_native(self) ... end`.
Processing order is tree order, internal and script processing interleaved per node (like Godot).
Useful node internals: `_parent`, `_children` (1-based Lua array), `_cmap` (name -> child),
`_tree`, `_idx`, `_depth`; `Node.get_viewport(self)`.

### Transforms (scene/CanvasItem.luau)

`Node2D` stores `position` (vector), `rotation`, `scale` (vector), `skew` raw and caches the global
affine in `_ga,_gb,_gc,_gd,_gx,_gy` (`x' = _ga*x + _gc*y + _gx`, `y' = _gb*x + _gd*y + _gy`),
valid when `_xd == false`. Read it with:

```lua
if node._xd then CanvasItem._update_global(node) end
local x, y = node._gx, node._gy
```

`CanvasItem._to_local_xy(node, gx, gy) -> lx, ly`. A class can set `C._xform_changed =
function(self)`: called once whenever the node's global transform goes from clean to dirty (use it
to queue the node in a "moved" list and re-read the transform later; do not compute there).

## Resources and scene loading (scene/ResourceLoader.luau)

* `ResourceLoader.load(path)`; scenes are `PackedScene` (`:instantiate()`), `.tres` files become
  instances of their class. Loaders for imported assets are registered with
  `ResourceLoader.registerExtension("png", function(path) return resource end)`.
* Properties from scene files are applied in file order with `applyProp`: the class's setter if
  it has one, else an optional `C._setprop(self, key, value) -> handled: boolean` hook, else a raw
  field write. Keys with slashes (`"theme_override_fonts/normal_font"`, `"tracks/0/keys"`,
  `"0:0/0/physics_layer_0/polygon_0/points"`) simply become raw fields under that exact name unless
  `_setprop` handles them. After all properties of a **resource** are set, its optional
  `C._loaded(self)` hook runs — the usual place to turn raw keyed fields into real structures.
* Value encodings in scene data: see `ARCHITECTURE.md`; packed arrays arrive as `Array` (0-based,
  `.n`), `PackedVector2Array` as an `Array` of vectors, `PackedByteArray` as a lazy holder
  (`ResourceLoader.Bytes.buffer(holder)` -> `buffer`; a script's own variable gets a `ByteArray`), embedded `Object(...)` values via
  `ResourceLoader.objectBuilders[className] = function(propsDictionary) return obj end`.
* A project converted from Godot 3 may still hold `format=2` scenes, in which some property
  names are the old ones (`AnimationPlayer` `anims/<name>`, `RectangleShape2D.extents`,
  `TileMap.cell_size`, `AnimatedTexture.fps` ...). Godot 4 loads them through compatibility
  setters (`_set` implementations in the C++ source), and so does the runtime: port those too
  when you add a class.

## Main loop (scene/SceneTree.luau)

Per rendered frame: 0..8 fixed physics steps (60 Hz) then one idle frame. Per physics step:
`tree._physics:flush_queries()` -> moved nodes -> `physics_frame` signal -> `_physics_process` of
nodes -> deferred calls -> physics timers and tweens -> moved nodes -> delete queue ->
`tree._physics:step(dt)` -> deferred calls. Idle: `process_frame` signal -> deferred calls ->
moved nodes -> `_process` of nodes -> deferred calls -> moved nodes -> timers and tweens -> moved
nodes -> delete queue. "Moved nodes" is `tree._flush_transforms()`: the Node3Ds that asked for
`NOTIFICATION_TRANSFORM_CHANGED` hear it. Between two nodes a long frame may pause
(`Slice.turn()`, `core/Slice.luau`): an engine loop over nodes that can take long offers the same, and
a coroutine of a script is resumed with `Slice.resume` or `Co.resume`, which hand a pause on. Calls made with `Signal.deferToGroup` (a skeleton's
update) run right before and right after the nodes are processed.
The physics module installs `tree._physics = { flush_queries = function(self) end, step =
function(self, dt) end }` from its `attach(tree, root)` export. `Physics3D.luau` attaches after it
and puts the 3D flush and step in front of the 2D ones.

Module exports recognised by `scene/Classes.luau`: `setup(project)`, `attach(tree, root)`,
`beginFrame(tree, dt)`, `endFrame(tree, dt)`.

## 3D physics (physics3d/Backend.luau)

ARCHITECTURE.md, "3D physics", has the two layers and how to write a back end. For work on them:

* A scene class asks `Backend.server` for anything that is geometry or motion, and requires no
  other module of `physics3d/` for it (`Physics3D.needBackend` names `Headless.luau`, for a run
  that installed nothing). What the interface lacks is added to the comment
  of `Backend.luau`, to every back end, and to the list in ARCHITECTURE.md.
* A body's node follows its handle in the state callback (`Physics3D.setCallback(handle,
  "onState", fn)`; `"onForces"` is the callback PhysicsServer3D gives scripts). Set the
  transform there without telling the back end again, as `RigidBody3D.luau` does.
* Helpers that other classes use: `Physics3D.idOf`, `setException`, `setAxisLock`, `newSpace`;
  `Joints` of `Joints3D.luau` makes the joints of nodes, physical bones and the server;
  `Forces` and `stateOf` of `RigidBody3D.luau` are its impulses and its
  PhysicsDirectBodyState3D.
* A test is a scenario, `tests/physics3d/project/<name>.gd`, which writes values into `out`.
  `python tests/make_refs.py physics3d` plays it in Godot twice, with Godot Physics and with Jolt
  Physics, and `<name>_test.luau` runs the same script here (`harness.luau`). A value has to be
  Godot Physics' or Jolt's; how many may be Jolt's alone is part of the test. The same scenarios
  run on `Delegated.luau`, with `Simulation.luau` as the engine (`delegated_test.luau`) and through
  Roblox's driver on acted instances (`acted_roblox.luau`, `roblox_test.luau`), where a number of
  values may differ (`differing`). Where simulations
  part for good, such as a body swinging on a joint, the test gives that value a tolerance of
  its own instead of loosening the others.

## Rendering interface (render/Renderer.luau)

The project's base viewport size is the logical canvas. The Roblox display draws quads at
display resolution; the headless renderer uses a software framebuffer of the base size. The
renderer walks the canvas in Godot's order (z index, y-sort, tree order, `show_behind_parent`,
canvas layers), and calls `_draw_item` on drawable items. A drawable class sets `C._drawable = true` and implements

```lua
function C._draw_item(self, R) ... end     -- emit primitives in the item's LOCAL coordinates
```

The renderer has already applied the item's global + canvas transform, its final modulate
(`modulate` chain x `self_modulate`), its texture filter (nearest / linear) and lighting;
`_draw_item` only describes geometry. Primitives are drawn in the order they are emitted:

```lua
R:texture(tex, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV)  -- region (sx,sy,sw,sh) of Texture2D `tex`
                                                              -- into local rect (dx,dy,dw,dh)
R:texture_c(tex, dx, dy, dw, dh, sx, sy, sw, sh, color)       -- same, tinted by a Color
R:texture_rgba(tex, dx, dy, dw, dh, sx, sy, sw, sh, r, g, b, a, flipH, flipV)  -- same, tint as numbers
R:rect(x, y, w, h, color)                                     -- filled rectangle
R:polygon(points, color, slot)                                -- filled polygon, points = {x1,y1,x2,y2,...}
R:mesh(verts, indices, colors, uvs, tex, wrap, slot)          -- triangles: verts {x1,y1,...}; indices
                                                              -- 1-based, 3 per triangle (nil = 1,2,3,4,5,6..);
                                                              -- colors {r,g,b,a,...} per vertex, a Color, or nil;
                                                              -- uvs {u,v,...} in texels of `tex` (or both nil)
R:push(a, b, c, d, tx, ty) ... R:pop()                        -- extra local transform (x axis (a,b), y axis (c,d))
R:transform() -> a, b, c, d, tx, ty                           -- local -> target pixels
R:modulate() -> r, g, b, a                                    -- final modulate of the item
R.clip_x, R.clip_y, R.clip_w, R.clip_h                        -- visible rectangle in local coordinates (cull with it)
R.time                                                        -- seconds, for animated content
R:group_begin() ... R:group_end()                             -- bracket MANY overlapping translucent
                                                              -- primitives of one item (particles)
```

`R:polygon` and `R:mesh` rasterise into an image cached on the item under `slot` (a string; use
different slots for different shapes of one item) and redo it only when the points, colours,
transform or modulate change - so do not rebuild point tables needlessly, and keep per-frame
shapes small. Several `R:texture` calls are cheap (each is one image blit; tinted or flipped
frames are cached automatically).

Expensive static content (tile chunks, text blocks) should be pre-rendered once:

```lua
local e = R:cache(self, slot, w, h, key)     -- image cache slot of this item; `key` = any value
if e.dirty then                              -- that changes when the content must be redrawn
    R:target_begin(e, ox, oy)                -- primitives now draw into the image; local point
    ...                                      -- (ox, oy) is its top-left corner
    R:target_end(e)
end
R:image(e, ox, oy)                           -- draw it with its top-left at local (ox, oy)
```

Texture2D classes used with `R:texture` provide `_rsrc` (a renderer source, see
`Renderer.fileSource / imageSource / pixelSource`, `Renderer.touchSource(src)` after changing the
pixels) or `_source(self)`; dynamic textures (animated, atlas) set `_dyn = true` and implement
`_resolve(self, time) -> baseTexture, offsetX, offsetY`. See scene/Sprite.luau.

### Drawing that is recorded (scene/CanvasDraw.luau)

`_draw_item` runs every frame. A class whose picture changes rarely (a control) records it
instead: give it `C._draw_native(self)`, which runs at each redraw before the script's
`_draw`, and call `self:queue_redraw()` in the setters that change the picture. Inside it use
the recording functions of the module (local coordinates, tint as a `Color`):

```lua
Draw.rect(x, y, w, h, color)
Draw.textureRegion(tex, x, y, w, h, sx, sy, sw, sh, color, transpose)
Draw.ninePatch(tex, x, y, w, h, sx, sy, sw, sh, left, top, right, bottom, modeH, modeV, centre, color)
Draw.line(x0, y0, x1, y1, color, width, antialiased)     -- width < 0: one pixel at any scale
Draw.triangles(x, y, verts, count, indices, nIndices, cols, color)
style:draw(self._id, rect)                               -- any StyleBox
```

The header of the module describes the recorded list. A shape keeps its image as long as its
geometry does, so record shapes relative to a point that moves with them.

Keep `_draw_item` cheap and allocation-free: precompute layouts when properties change, not per
frame. To prove a drawable class is right, write a small scene that uses it into a port's
`tests/render/` folder and run `python tools/dev/render_ref.py --port <port>`: Godot and the
software renderer draw it, and the tool reports the pixels that differ
(`examples/minimal/roblox/tests/render/coins.tscn` is such a scene).

## Controls, windows and texts (scene/gui, scene/text)

A control is a native class with these on top (`scene/gui/OptionButton.luau` is a short example):

| member | what it is |
|---|---|
| `Themes.bind(C, { font = "font", normal = "stylebox", ... })` | the theme items of the class; `Themes.items(self)` returns them, looked up again only after a change |
| `C.get_minimum_size(self)` | the class's own minimum size; call `update_minimum_size` when it changes |
| `C._draw_native(self)` | records the picture (see above) |
| `C._gui_native(self, event)` | an event for the control, in its coordinates, after its `gui_input` signal and the script's `_gui_input` unless they accepted it |
| `C._on_note(self, what)` | each notification, before the script's `_notification` |

* **Text.** `Shaped.new()`, then `Shaped.add(s, text, font, size)`: glyphs with widths in
  `s.glyphs`. `lineBreaks` gives the places to break at and `substr` the row between two, whose
  characters keep the numbers they have in the whole text. `caret`, `hit`, `nextCharacter`,
  `previousCharacter`, `closestCharacter` and `wordBreaks` are for a control that edits text.
  `s.separators` replaces the characters that end a word. Shape when the text changes, not
  while drawing.
* **Windows.** A class derived from `Window` defines `_input_from_window(self, event)`,
  `_contents_minimum(self)`, `_pre_popup(self)` and `_adjusted_rect(self)` where it needs them;
  the header of `scene/gui/Windows.luau` says when each is called. The main window has
  `_isMain`; `node:get_window()` finds the window a node is in.
* **Label3D for a back end.** `Node3D.world.changed(label, "text")` says that the glyphs or how
  they are drawn changed, `"text_colors"` that only their colours did. The back end draws
  either `label:get_base()`, a mesh with materials, or the rectangles in `label._sheets`; the
  header of `scene/Label3D.luau` lists their fields.
* **RIDs** are numbers, 0 is the empty one. `rid.is_valid()` and `rid.get_id()` work on any
  number of unknown type.

## Reference data from real Godot

The preferred way to prove fidelity for anything numeric (physics, animation sampling, path
finding, text layout, string formatting) is to record what Godot does and compare in a test.

* `tools/godot_api.py` finds Godot: `GODOTBLOX_GODOT` (the console executable), else the usual
  install folders and `PATH`. It must be version 4.5.
* **Never run Godot on a game project**: a game's autoloads write the player's saves and may use
  the network. Reference drivers run in a new, empty project in a temporary folder, with Godot's
  user data folder redirected into it (`godot_api.run_godot`).
* `python tests/make_refs.py [suite ...]` records every reference file under `tests/*/ref` from
  the GDScript drivers next to them. Add a driver and a suite there for a new area. Floats are
  stored as their IEEE bits and strings as hex (`enc.gd`, decoded by `tests/files/refdec.luau`),
  so that a comparison is exact.
* The value types (`tests/math`) are recorded case by case: `ref/gen_math_ref.gd` evaluates each
  method, static function, constructor and operator on edge and seeded random inputs (through
  `Expression`, so the case says what it computes), and `math_ref_test.luau` runs the same case on
  the runtime. To cover a new method, add a line to the generator's `spec()` and record again.
* `python tools/dev/render_ref.py --port <port>` draws a port's test scenes
  (`<port>/tests/render/*.tscn`) in Godot and in the software renderer and compares the pixels.
  Scripts next to the scenes are `res://rt/<name>.gd` to them.
* Suite `ui` runs the cases of `tests/ui/project/*.gd` in Godot and keeps what they say
  (`case.gd`: `say(...)`) in `tests/ui/ref`; `tests/ui/harness.luau` runs the same scripts,
  transpiled, in the runtime and compares line by line.
* `python tools/dev/parity.py --port <port> all` runs a probe script of the port in Godot (on
  an offline copy of the game) and in the headless port, and compares what it prints.

## What a game uses

* `<port>/generated/res/_report.json` (written by the transpiler) lists every native method,
  property and signal the scripts reference statically (keys `native_method`,
  `native_prop_read`, `native_prop_write`, `singleton_member`, `used_native`, ...). Scripts also
  call natives dynamically, so search the GDScript sources for the API of your area as well.
  Its key `vector_kind_unknown` lists the calls of a method that Vector2 and Vector3 both have
  with different results (`cross`, `angle_to`, ...) on a receiver whose type the script does not
  say: such a call takes a Vector3 whose `z` is 0 for a Vector2, until the source types it.
* `python tools/dev/survey.py --port <port>` counts what the scenes and resources use: node
  types and the properties each receives, sub-resource types, animation track types and
  properties, signal connections, groups, shader parameters.
* `python tools/dev/stand_ins.py --port <port> [--sites N]` lists what the scripts and scenes use
  of the engine that has no more than a stand-in (`scene/Natives.luau`).
* Implementing the rest of the commonly used API of a class from the Godot source is welcome as
  long as it is correct.
