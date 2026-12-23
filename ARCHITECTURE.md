# godotblox: architecture

godotblox ports a Godot 4.5 game to Roblox **mechanically**. The game's own code and scenes are
not rewritten by hand: they are converted, and run on a Luau runtime that behaves like Godot.

1. `tools/gd2luau/` transpiles every `.gd` script to Luau.
2. `tools/tscn2lua.py` converts every `.tscn` / `.tres` file and `project.godot` to Luau data
   modules.
3. `src/engine/` is a hand-written Godot-compatible runtime in Luau: scene tree, signals,
   2D and 3D physics, animation, tweens, tile maps, audio, UI, 2D rendering, multiplayer, and the data
   of a 3D scene (transforms, meshes, materials, curves).
4. `src/roblox/` is what is specific to Roblox: the display back end, input devices, the
   player's saved files, the network between a server and its players, lobbies across servers.
5. `tools/assets.py` and `tools/models.py` turn the game's images, sounds, fonts and 3D models
   into what the runtime loads.
6. `tools/place.py` assembles the runtime, the generated game and the port's own Luau into a
   place file.

The same runtime and generated code also run **headless** under Lune (`src/headless/`), with no
Roblox involved: for tests, for comparing behaviour with Godot, and with a software framebuffer
for comparing pictures. Audio playback needs Studio.

## Two directories

The toolkit (this repository) holds nothing about any one game. Everything that belongs to a
game is in its **port directory**, by convention `<game>/roblox/`, with godotblox as a
submodule below it:

```
<game>/                      the Godot project (project.godot, scripts, scenes, assets)
  roblox/                    the port directory
    godotblox.json           configuration (README.md lists every key)
    .luaurc                  require aliases for Lune
    .gdignore                keeps Godot's importer out of this folder
    godotblox/               this repository
    src/                     the port's own Luau: Main.client.luau, Main.server.luau, modules
    overrides/               hand-written replacements for generated modules, by res path
    overlay/                 files that replace or add to the project's, by res path
    hooks.py                 optional: build hooks (named by "hooks" in godotblox.json)
    generated/               build output: res/ (scripts, scenes, lists), assets/ (manifests)
    build/                   build output: the place file
```

```
godotblox/
  src/engine/core/      language runtime: Class, Types, Array, Dictionary, Signal, Co, Variant, Str, ...
  src/engine/scene/     Object, Node, SceneTree, Node2D, physics, animation, tile map, ... (native classes)
  src/engine/render/    canvas traversal, draw commands, software compositor
  src/engine/render3d/  the 3D world as a list of parts with looks
  src/engine/physics/   2D collision space
  src/engine/physics3d/ the interface to a simulation of 3D physics, the headless one, and the one
                        that leaves rigid bodies to a platform's engine
  src/engine/gen/       class data taken from Godot (constants, property defaults, signals)
  src/headless/         Lune platform adapter, PNG reader, runner, in-memory network, an engine for
                        Delegated.luau
  src/roblox/           client and server of a place, interface, 3D world, physics, input devices,
                        profile storage, network, lobbies
  templates/            Main.client.luau, Main.server.luau, Main.headless.luau to start a port from
  tools/                the Python pipeline, Studio bridge;  tools/bin = lune and luau binaries
  tests/                headless tests of the runtime (Lune)
  examples/minimal/     a tiny Godot project with its port directory
```

Every tool takes `--port <dir>`; `tools/project.py` finds and reads `godotblox.json` and is the
only place that knows the layout.

## The build

`python tools/build.py --port <dir>` runs, in order:

| step | tool | writes (under `generated/`) |
|---|---|---|
| models | `models.py` | `models/**` (what Godot exported of each model file: its scene as text, its mesh arrays, pictures and other long arrays as files), `res/**/<model>.luau` |
| scripts | `gd2luau/gd2luau.py` | `res/**/*.gd.luau`, `res/_index.luau` (class names, autoloads), `res/_report.json` |
| scenes | `tscn2lua.py` | `res/**/*.tscn.luau`, `*.tres.luau`, `res/project.godot.luau` |
| file list | `gen_files.py` | `res/_files.luau` (the project tree, for `DirAccess` and `FileAccess.file_exists`) |
| class data | `gen_natives.py` | `res/_natives.luau` (the Godot classes this game uses) |
| assets | `assets.py all` | `assets/images.luau`, `assets/audio.luau`, `assets/fonts/*` |
| place | `place.py` | `build/<Name>.rbxlx` |

The file list of a game is what `git ls-files` reports in the Godot project (tracked and
untracked, not ignored), without hidden folders, folders that hold a `.gdignore`, the port
directory and whatever `exclude` names in `godotblox.json`. `overlay/` files then replace or
add to it by path.

Class data needs Godot itself once: `tools/godot_api.py` runs Godot 4.5 headless in a scratch
folder to dump `extension_api.json`, property defaults and the built-in font, and caches them in
`.cache/`.

Models need Godot on the game's project, the one place where the tools run it there: only
Godot's importer knows what a `.glb` or `.blend` file is to the game. `models.py` has it save
every model that is new or changed as a text scene, with its mesh arrays, pictures and other
long arrays in files beside it (`docs/ASSETS.md`, "Models"), and nothing in the project is
written.

A port takes part in the build through its hooks module, a Python file with any of
`patch_script(rel, source)` (GDScript before it is transpiled), `adapt(path, source)` (a
generated module before it goes into the place), `place(place)` (the place before it is
written), `verify(xml)` (the finished file), `font_uses(uses, defs, need)` (fonts and sizes that
scenes do not show), `parity_project(directory)` (see `tools/dev/parity.py`).

## Module rules

* Runtime modules use **relative string requires** (`require("./Types")`,
  `require("../core/Class")`). They work unchanged under Lune (files) and in Roblox (the place
  builder rewrites them to `script.Parent...`). No `init.luau` files.
* A port's own Luau reaches the runtime through aliases: `@engine/...`, `@roblox/...`,
  `@headless/...` (Lune only), `@game/...` for its own `src/` modules, and `@place/Index`,
  `@place/Config`, `@place/ContentMap` for the modules the place builder generates. Under Lune
  the port's `.luaurc` maps them to folders; the place builder maps them to instances.
* No Roblox globals (`game`, `Instance`, `Vector2`, `Color3`, `task`, ...) outside `src/roblox/`
  and a port's entry scripts. Engine code uses only the Luau standard library (`math`, `string`,
  `table`, `buffer`, `bit32`, `utf8`, `vector`, `coroutine`, `os.clock`, `debug.traceback`).
  Everything that depends on the platform goes through `core/Platform.luau`.
* Files start with `--!nonstrict`. Tabs for indentation.
* Generated modules (`generated/res/**`) return `function(GD) ... end` factories and never
  `require` anything; the loader passes the runtime table `GD`.
* What one game needs differently from Godot's behaviour (shader ports, performance shortcuts
  that depend on how the game is built) is set through `core/Hooks.luau`, never written into
  the runtime.

## The place

With `name` of `godotblox.json` written as `<Name>`:

```
ReplicatedStorage.<Name>
    engine, roblox       the runtime
    game                 the port's src/ modules
    res                  generated scripts, scenes and resources, as modules m0, m1, ...
    assets               generated asset manifests and font tables
    Index                "res/<path>" and "assets/<name>" -> module name
    Config               name, content folder, autoloads to skip
    ContentMap           content path -> uploaded asset id (false in a Studio build)
    Meshes, Surfaces     of a game with models: what the 3D world is copied from
ServerStorage.<Name>                              the port's src/server/ modules
ServerScriptService.<Name>Server                  the port's src/Main.server.luau
StarterPlayer.StarterPlayerScripts.<Name>Client   the port's src/Main.client.luau
```

`Client.luau` and `Server.luau` of `src/roblox/` run a place. The game runs in each player's
client, and the server keeps the player's `user://` files in a DataStore (`Profiles.luau`). That
is all of a game for one player; a multiplayer game runs on the server too (see "Multiplayer").
There is no Roblox character, camera script or movement. A 2D game is drawn as interface elements
over an empty world, a 3D game's world is behind them.

## Value representation

| Godot | Luau |
|---|---|
| `null` | `nil` |
| `int`, `float` | `number` (indistinguishable at run time; the transpiler handles integer division and the like statically) |
| `String`, `StringName`, `NodePath` | `string` |
| `Vector2`, `Vector2i` | native `vector` (`vector.create(x, y, 0)`, fields `.x .y`, float32 like Godot). Helper functions in `Types.V2` (`V2.length(v)`, `V2.normalized(v)`, ...) |
| `Color` | `Types.Color` table `{r,g,b,a}` (immutable by convention) |
| `Rect2(i)` | `Types.Rect2` table `{position, size, ["end"]}` (immutable by convention) |
| `Transform2D` | `Types.Transform2D` table `{x, y, origin}` (immutable by convention) |
| `Vector3`, `Vector3i` | native `vector` (`vector.create(x, y, z)`, fields `.x .y .z`, float32). Helper functions in `Types.V3` |
| `Vector4(i)` | `Types.Vector4` table `{x, y, z, w}` |
| `Basis` | `Types.Basis` table of columns `{x, y, z}` (vectors) |
| `Transform3D` | `Types.Transform3D` table `{basis, origin}` |
| `Quaternion` | `Types.Quaternion` table `{x, y, z, w}` |
| `AABB` | `Types.AABB` table `{position, size, ["end"]}` |
| `Plane` | `Types.Plane` table `{normal, d}`, with `x`, `y`, `z` readable |
| `Projection` | `Types.Projection` table `{x, y, z, w}` of `Vector4` columns |
| `Array`, all `Packed*Array` but the next | `Array`, **0-based inside the Lua table**: elements at `t[0]..t[n-1]`, length in `t.n`. Never use `#`. Build with `Array.new()`, `Array.from(luaList)`, iterate `for i = 0, a.n - 1` or `for _, v in a do`. |
| `PackedByteArray` | `ByteArray`, which reads like an `Array` (`t[i]`, `t.n`, its methods) and keeps the bytes in a buffer, `t._b`, at one byte each. The transpiler reads and writes the buffer itself where a script declares the type. |
| `Dictionary` | `Dictionary` proxy (insertion ordered). `d[k]`, `d[k] = v`, `for _, key in d do`, methods `d:has(k)`, `d:get(k, default)`, `d:keys()`... Engine code can use `Dictionary.rawget(d, k)` / `Dictionary.rawkeys(d)` (1-based Lua list of keys). |
| `Callable` | raw Luau function (lambdas) **or** `Signal.Callable` table. Always invoke with `Callable.invoke(c, ...)` (= `Variant.call`). |
| `Signal` | `Signal` object: `:connect(callable, flags)`, `:disconnect`, `:is_connected`, `:emit(...)` |
| Object / Node / Resource | instance of a class from `Class` (see below) |

Truthiness follows GDScript: use `Variant.truthy(x)` wherever a script-provided value is tested
(0, "", empty Array/Dictionary, zero vector, nil, freed objects are falsy).

The 3D types are in `core/Types3D.luau`, re-exported by `Types`. Every table type above is
immutable, with metatables for `*`, `==`, unary minus and (Quaternion, Vector4) `+ - /`; a
method is called on the value (`basis:inverse()`), a field write makes a new value
(`Variant.setf`, `T.with(value, field, new)`). A value equal to its type's default (the identity
for Basis, Transform3D, Quaternion and Projection) is false as a condition.

A Vector2 and a Vector3 are both a `vector`. The transpiler knows which one a typed value is,
the elements of a typed array included (`Array[Vector3]`, `PackedVector3Array`, and what a
function or an engine method is declared to return); at run time a vector is taken as a Vector3
when its `z` is not 0: `str`, `typeof`, `var_to_str` and the dispatchers in `M` (`M.length(v)`)
decide that way, and a dispatcher also takes Vector3 for a method only Vector3 has, for a vector
argument with a non-zero `z`, and for `rotated(axis, angle)`. A call with an argument the
transpiler knows to be a Vector3 (`side.cross(Vector3.UP)`) goes through `M3`, whose dispatchers
take a vector receiver as a Vector3 whatever its `z`.

Value types held in tables are Dictionary keys by value: `Dictionary` replaces such a key by
one canonical instance per value.

`var_to_str` writes Godot's text format (`Variant.var_to_str`).

## Class system (`core/Class.luau`)

```lua
local Class = require("../core/Class")
local Node2D = Class.native("Node2D", CanvasItem)      -- registered in Class.byName
Class.prop(Node2D, "position", V2.ZERO, function(self, v) self.position = v; self:_xform_dirty() end)
Class.vprop(Node2D, "global_position", getter, setter)   -- virtual (computed) property
Class.signal(Node2D, "some_signal")                      -- declares a native signal
function Node2D.__init(self) self._cache = {} end        -- per-instance mutable state only
function Node2D.translate(self, v) ... end
return Node2D
```

* Classes are flattened at `Class.finalize` (first instantiation or when a subclass is defined):
  every inherited member is copied into the class table, so `obj:method()` is one lookup.
  **Therefore a class must be completely defined inside its own module before any subclass is
  defined or any instance created** (no patching afterwards).
* Immutable defaults live on the class table (`Class.prop` default); `__init` only creates
  per-instance mutable state. This keeps instancing thousands of nodes cheap.
* **Property access model**
  * stored properties are read with a raw field read: `node.position`
  * properties that need side effects are written through their setter:
    `node:set_position(v)` or `Variant.setp(node, "position", v)`, never `node.position = v`
    from outside the setter. The setter itself stores with `self.position = v`.
  * virtual properties are read with `node:get_global_position()` or `Variant.getp(node, name)`.
  * `Class.prop` / `Class.vprop` generate the `set_<name>` / `get_<name>` methods.
  The transpiler scans `src/engine/**` for `Class.prop(` / `Class.vprop(` / `Class.signal(` /
  `Class.native(` to learn which names need setter, getter or signal treatment, so **always
  declare them with these helpers using literal strings on a single line**.
* Signals declared with `Class.signal` are created lazily: engine code emits with
  `local s = rawget(self, "timeout"); if s then s:emit() end` (helper: `Object._emit(self, name, ...)`),
  scripts obtain them through `Variant.sig(obj, name)`.
* `Class.instantiate(C, ...)` = construct + `_init(...)`; `Class.construct(C)` skips `_init`.
  `Class.isInstance(obj, C)`, `Class.inherits(C, Base)`, `Class.nativeName(C)`.
* Freed objects keep their table but get `_freed = true`. Every object has a numeric `_id`.
* A Godot class that the runtime does not implement still exists, as a stub with Godot's
  constants, property defaults and signals (`scene/Natives.luau`, from `gen/NativeData.luau` or
  the game's `res/_natives.luau`). Scripts can create it, set its properties and connect its
  signals; it does nothing.

## Transpiled scripts

```lua
return function(GD)
local G, M, T = GD.G, GD.M, GD.truthy
local C = GD.class("res://actors/actor.gd", "Actor", "CharacterBody2D")
GD.members(C, {"hp", "speed"})            -- declared member names
GD.signals(C, {"died"})
C.MAX_HP = 10                              -- consts / enums
function C.__init(self) self.hp = 10 end   -- member initialisers
function C.__onready(self) self.sprite = self:get_node("Sprite") end
function C._ready(self) ... end
return C
end
```

* `G` = global namespace: builtin functions (`G.abs`, `G.str`, `G.randf`, `G.load`...), builtin
  types (`G.Vector2`, `G.Color`...), engine singletons used statically with dot-calls
  (`G.Input.is_action_pressed("x")`, `G.OS`, `G.Engine`, `G.Time`, `G.AudioServer`, ...), global
  constants (`G.PI`, `G.KEY_A`...), script classes by `class_name` (lazy-loaded) and autoload
  singleton instances.
* `M` = method dispatch for receivers of unknown type: `M.length(x)` works whether `x` is a
  string, a vector or an object with a `length` method.
* Static functions are `C.f(args)` with no `self`; static variables are fields of the class
  table, written after the functions (`C.count = 0`) and read and written as `C.count`.
* A member with `set`/`get` accessors gets `C.__setters.x` / `C.__getters.x`, which
  `Variant.setp` / `getp` call; inside the accessors the member is read and written directly,
  as in Godot, and its initialiser does not call the setter.
* Inner classes are emitted after the outer class, each in a `do ... end` block, registered as
  `res://file.gd::Inner` and stored on the outer class (`C0.Inner = C`). They see the outer
  class's constants, enums and inner classes.
* `@rpc(...)` annotations become one `GD.rpcs(C, {name = {mode, sync, transfer, channel}})` per
  class, with Godot's defaults (`"authority"`, `"call_remote"`, `"reliable"`, 0). The table is
  stored on the class under `__rpcs`, merged over the parent class's.
* A lambda is a Luau closure. GDScript gives it copies of the locals around it, taken when it is
  made and fresh in every call, where a closure shares them, so a local that changes after the
  lambda is made is handed to it (`(function(x) return function() ... end end)(x)`) and one the
  lambda assigns gets `local x = x` in its body. Lambdas that could not tell have neither.
* `object["name"]` is `object.name`. Where the receiver may be an object or a dictionary, a key
  that some class has an accessor for, or that is not known, goes through `Variant.idx` and
  `Variant.seti`, which read and write an object as `get` and `set` do.
* Coroutines: functions containing `await` are wrapped in `GD.co(function() ... end)`;
  `await x` becomes `GD.await(x)` (see `core/Co.luau`).
* The transpiler infers types over the whole program in several passes, so that a call on a
  value of known type is a direct call. Where it cannot tell an integer division from a float
  one it reports the place in `res/_report.json`.

## Scene data modules (`X.tscn.luau`, `X.tres.luau`)

The header of `tools/tscn2lua.py` has the exact format; the loader is
`scene/ResourceLoader.luau`. A hand-written module in the port's `overrides/` folder, at the
same res path, takes the place of a generated one.

## Main loop

* The game runs at a fixed 60 frames a second, as Godot does on a 60 Hz display: each frame is
  one physics step (`_physics_process(1/60)`) and one idle frame (`_process(1/60)`); deferred
  calls and `queue_free` are flushed after each step, as in Godot. The client template keeps
  that rate whatever the display's.
* `Main.boot` loads the project settings, creates the autoloads and the main scene and gives the
  root viewport the project's base size (`display/window/size/viewport_width` and `_height`).
  `Main.frame(dt)` runs one frame. `opts.beforeTree(root, autoloads)` is called when everything
  exists but nothing has entered the tree: the place for a port to adjust the game's singletons.
* Roblox stops a script that runs for 10 seconds without a pause, so long work comes in pieces
  (`core/Slice.luau`). A boot or a frame that runs for longer than `TURN` (`Place.luau`) pauses for
  Roblox and goes on where it was; no other frame begins in between. It can pause between two nodes,
  and at the top of a script's loop that calls something: the transpiler writes the offer there.
* Threads and the WorkerThreadPool run on the one thread there is, after the frame
  (`scene/Threads.luau`). Where the platform sets `Platform.sliced` they get what a frame has left of
  its time, tasks of high priority more, and go on after the next. Headless runs do them to the end,
  so that a run repeats.

## Multiplayer

Godot's high-level multiplayer runs as the game wrote it: `MultiplayerAPI`, `@rpc` methods,
authority, `MultiplayerSpawner`, `MultiplayerSynchronizer` and `SceneReplicationConfig`
(`scene/Multiplayer.luau`, `scene/Replication.luau`; their headers say how entries travel and
what is left out). What a game changes is the peer it creates: a `RobloxMultiplayerPeer` where
Godot would use ENet or Steam. That peer works over any link the platform gives through
`Platform.net`:

* On Roblox (`src/roblox/Net.luau`) a link is a RemoteEvent for what must arrive and an
  UnreliableRemoteEvent for what may be lost. The server of the place is the session's server,
  peer 1, and every player's client links to it; clients reach each other through it.
* Headless (`src/headless/Loopback.luau`) it is a network in memory, one server and any number
  of clients in one process: how the tests run a session.
* Headless with a whole game (`src/headless/LiveSession.luau`) the server and each client are a
  process of their own. Session.luau, Net.luau and Api.luau of `src/roblox` run as they do on
  Roblox, against stand-ins for its services and remotes that talk over a local WebSocket.

So on Roblox no player hosts. The same generated game boots on the server and on every client
(`Session.server`, `Session.client` in `src/roblox/Session.luau`, before `Main.boot`), and the
server is a host with no player of its own: `OS.has_feature("dedicated_server")` is true there,
and the game has to allow for a host that nobody plays on.

Every server of an experience is one lobby (`src/roblox/Lobbies.luau`). Friends reach it the
way Roblox offers; anyone else joins by the lobby's id or finds it on a public list that the
servers share through memory stores, and is teleported to its server. The game's scripts use
this through the `Roblox` singleton (`Engine.get_singleton("Roblox")`), as they use Steam
through GodotSteam's `Steam`: the header of `src/roblox/Api.luau` lists its methods and
signals. `Lobbies` and `Api` hold the logic and call no Roblox API, so the tests run several
servers against one simulated store (`tests/roblox/`).

## Rendering

* The base size defines world and UI coordinates. `render/Renderer.luau` walks the canvas items
  every frame and turns them into draw commands for the back end in `Platform.render`.
* The Roblox back end (`src/roblox/Display.luau`) keeps one ImageLabel per drawn image and
  scales each image, glyph and rectangle to the display, preserving fractional positions,
  scaling and rotation. A sprite keeps showing its last loaded frame while a new sheet loads.
* A project that stretches its picture (`display/window/stretch/mode`) keeps its base size on any
  screen. Without that the root viewport has the size of the player's screen, and changes with it
  (`Main.resize`).
* The headless back end is a software framebuffer, used for pixel comparisons with Godot
  (`tools/dev/render_ref.py`) and for offscreen composition (SubViewport, canvas groups).
* What scripts draw (`_draw`, the `draw` signal, `draw_*`) is recorded when Godot would redraw
  the item and replayed every frame until the next redraw (`scene/CanvasDraw.luau`). An
  unchanged drawing runs no script and makes no image again.
* Items take their texture filter from their viewport: the root's is the project's
  `textures/canvas_textures/default_texture_filter`, a SubViewport's is its own property.
* 2D lights: the Roblox back end lights the world canvas in world coordinates, so a bake never
  depends on the camera. Light that does not change is baked once: cached tile quadrants and
  large resting sprites in 64-pixel blocks held in shared EditableImage pages, interpolating
  light every eight texels; smaller resting sprites that a light crosses into shelf-packed
  sheets. A light that moves, fades or pulses is not baked. It is drawn over the bakes as the
  unlit texels it reaches, masked by the light's shape and blended so that the result equals
  the lit texel; once it has rested for 45 frames it is baked in out of sight and swapped in
  whole. Sprites that move take the light at their centre each frame. Baking runs within a
  per-frame budget (`Display.budget`). `CanvasModulate` fades tint the bakes against the colour
  they fade to. Which lights count as moving is something a game can tell the runtime
  (`Hooks.projectile`, `Hooks.placedScene`, `Hooks.steadyLight`).
* A `WorldEnvironment`'s brightness and contrast adjust terrain and sprite colours.
* Shaders are not translated. A `ShaderMaterial` draws its texture unchanged unless the port
  registers a Luau version of the shader in `Hooks.shaders`.

## The 3D world

Roblox runs no shaders of a game's and draws no triangles that a script hands over each frame: its
world is made of parts. So `render3d/Stage.luau` turns the visible nodes (meshes, multimeshes,
labels, lights, cameras) into parts, one for each surface, and after each frame tells a **driver**
only what changed. The driver of Roblox is `src/roblox/World.luau`; `src/headless/StageRecorder.luau`
is one that keeps what it is told, for tests and for counting what a level needs.

* **Geometry.** The build writes each surface of a model as a mesh file (`tools/assets_meshes.py`),
  and the place holds a MeshPart of each, which the driver copies. A shape that scripts or resources
  make (a BoxMesh, an ArrayMesh, the glyphs of a Label3D) becomes an EditableMesh, shared by the
  nodes with the same mesh.
* **Skeletons.** A surface on a skeleton is a mesh file with bones, one for each bind of the skin.
  After each update of a skeleton the stage works out where the binds take the bones, and the
  driver poses the Bone instances of the part. A bone has no scale: what a scaled bone holds is
  carried to its place in its own size, and what one holds that is scaled to nothing (how games
  hide the head of a first-person body) is cut out of a copy of the mesh. A skinned mesh from
  Studio's content folder goes through an EditableMesh first: Studio's renderer crashes on one
  made straight from the file. An uploaded mesh does not.
* **Looks.** What a material looks like is put in the few terms such a platform has: a picture, a
  tint, a glow, how alpha is used (`render3d/Looks.luau`). A shader is a program that nothing can be
  read off, so the game says what it looks like (`Hooks.looks`). A look also has the size that a
  texel should have on the surface: the build makes coarser copies of the pictures for that.
* **Painted surfaces** (`render3d/Baked.luau`). What a shader puts over a surface from a mask (dirt,
  burns, snow) has no counterpart, but where the mask is in the mesh's second layout the game can
  work it and the texture into one picture in that layout: a look with `bake` is drawn with UV2,
  and the game's `refresh` paints the picture while something shows it. Only the rows that it
  painted are sent on. A mesh whose corners a vertex shader moves (`bend` in a look) is made anew
  for each version of it, in the background, while the last one stands in for it.
* **Crowds** (`render3d/Crowds.luau`). A MultiMesh shows a part for each visible instance. One whose
  shader moves its instances is a look with `crowd`: the game's code says each frame which of them show
  and where, and a pool of parts follows it.
* **Particles** (`render3d/Particles.luau`). A CPUParticles3D or GPUParticles3D whose particles are
  pictures that face the camera, or little plain balls, is drawn by emitters of the platform: what the node
  and its material say is put under one set of names (`Recipe.luau`) and turned into the few terms
  an emitter has (`Spray.luau`: the comment at the top of `Stage.luau` lists them). A steady one is told its
  rate once; a burst is told how many to let out, when Godot would. Other meshes, and few particles
  with forces that no emitter has, are worked out one by one (`Swarm.luau`, the steps of
  Godot's CPUParticles3D, compared with it in `tests/render3d/swarm_test.luau`) and shown as a part each,
  `Particles.most` at once. A node without particles costs nothing.
* **Decals** (`render3d/Decals.luau`) are one flat picture each, laid on what a ray along the axis of the
  decal meets among the collision shapes, or in the middle of the decal's box if it meets nothing.
* **Pictures of viewports** (`render3d/Panels.luau`). A material whose `albedo_texture` or
  `emission_texture` is the texture of a SubViewport is shown by a panel, a flat rectangle where the
  picture lies on the surface (a SurfaceGui in Roblox). The 2D renderer draws the viewport off the
  screen, by its `render_target_update_mode`: a viewport that is updated once costs nothing until
  the next time, one that is always updated is drawn by scripts every frame, so give it few pixels.
* **Skies.** Roblox shows a cube of six pictures. The build draws them for the environments of the scene
  files, as Godot's sky materials do (`tools/assets_skies.py`), and an environment finds its own by its
  settings (`render3d/Skies.luau`, `src/roblox/Sky.luau`). Their average colour is the light that
  comes from the sky. A game draws the pictures of a sky shader itself (`Hooks.surroundings`).
* **Sprites.** A Sprite3D or AnimatedSprite3D is a rectangle with a material (`scene/Sprite3D.luau`). What
  scripts draw takes the platform a moment to make, so a node shows its old parts until the new ones
  are ready, and each picture of an animation is made once.
* **Ranges.** `visibility_range_*` hides and fades nodes by their distance to the camera as Godot does
  (`render3d/Ranges.luau`); `visibility_parent` has no effect. A world in which nothing happens costs
  next to nothing: `tests/render3d/ranges_test.luau` measures 4000 still nodes.
* **Views.** The world of the root viewport is behind the interface. A SubViewport with a world of
  its own is a ViewportFrame, shown where the interface draws its texture. The picture of a
  viewport whose camera looks into the main world is the main world: nothing is drawn for it.
* Nothing 3D is made on the server, or headless without a driver.

## User interface

* The controls are ported from Godot's source: layout and containers (`scene/Control.luau`,
  `scene/gui/Containers.luau`), theme items (`scene/Theme.luau`), focus and the mouse
  (`scene/gui/Focus.luau`, `Gui.luau`), and a module under `scene/gui/` for each family of
  controls. Ranges, buttons, `LineEdit`, `SpinBox`, `TextEdit`, `OptionButton` and
  `ScrollContainer` do what they do in Godot with the mouse, the keys and code.
* Text is shaped and broken into lines by `scene/text/Shaped.luau` with the metrics and glyph
  pictures of `scene/text/Faces.luau`, which the asset build makes. `Font`, `TextLine`,
  `TextParagraph`, `TextServer` and every control with text work on these two.
* Tooltips (`scene/gui/Tooltips.luau`) are popups that take no events: the viewport shows one
  when the mouse has rested on a control for `gui/timers/tooltip_delay_sec`.
* `Window`, `Popup`, `PopupPanel` and `PopupMenu` (`scene/gui/Windows.luau`, `Popups.luau`,
  `PopupMenu.luau`) are shown inside the main window, as Godot does with embedded subwindows:
  drawn above all canvases and cut off at their edges. The focused one takes every event.
* A `Label3D` (`scene/Label3D.luau`) is a mesh of glyphs with materials like any other mesh of
  the 3D world, and also plain rectangles (`label._sheets`) for a back end that draws glyphs in
  its own way.

## 3D physics

Two layers with one interface between them, `src/engine/physics3d/Backend.luau`:

* The **class layer** is what scripts see: `scene/Physics3D.luau` (collision objects, shape
  owners, static and animatable bodies, `move_and_collide`), `Shapes3D`, `PhysicsQueries3D`,
  `SpringArm3D`, `CharacterBody3D`, `Area3D`, `RigidBody3D`, `Vehicle3D`, `Joints3D`, `PhysicalBone3D` and
  `PhysicsServer3D`. It holds Godot's properties, defaults, signals, order of calls and rules. It
  does no geometry and no integration, and does not know which back end runs.
* A **back end** has the bodies: where they are, what they touch, how they move. The headless one
  is `physics3d/Headless.luau` with the modules it requires, pure Luau after Godot Physics
  (`modules/godot_physics_3d`): `Space`, `Broadphase`, `Shapes`, `Gjk`, `Solver`, `MeshTree`
  (queries and contacts), `Bodies` and `Common` (what the back ends share), `Dynamics`, `Joints` and
  `Vehicle` (steps). On a platform with an engine of its own `physics3d/Delegated.luau` is the back
  end, which reaches that engine through a driver (below). The logic of two simulations never
  shares a file.

### Writing a back end

A back end is a table of the 57 functions below, given to `Backend.install(functions)` before
`Main.boot`. When nothing was installed, the first use of 3D physics installs the headless one.
The comment at the top of `Backend.luau` is the full contract: every argument, result and name of
a parameter. What follows is the shape of it.

```
spaces    space_create()  space_free(space)  space_set_active(space, on)
          space_set_param(space, name, value)  step(dt)  flush()
objects   body_create(mode)  area_create()  object_free(object)
          object_set_space(object, space?)  object_get_space(object)
          object_set_transform(object, t)  object_get_transform(object)
          object_set_layer(object, bits)  object_set_mask(object, bits)
          object_set_ray_pickable(object, on)
          object_add_shape(object, shape, t, disabled)  object_set_shape(object, index, shape)
          object_set_shape_transform(object, index, t)  object_set_shape_disabled(object, index, on)
          object_remove_shape(object, index)  shape_changed(shape)
bodies    body_set_mode(body, mode)  body_set_param(body, name, value)
          body_set_axis_lock(body, axis, on)
          body_add_exception(body, other)  body_remove_exception(body, other)
          body_set_velocity(body, linear?, angular?)  body_get_velocity(body)
          body_set_sleeping(body, on)  body_is_sleeping(body)
          body_apply_impulse(body, impulse, offset?)  body_apply_torque_impulse(body, impulse)
          body_apply_force(body, force, offset?)  body_apply_torque(body, torque)
          body_set_constant_force(body, force, torque)
          body_get_mass_state(body)  body_get_surroundings(body)  body_get_contacts(body)
          body_set_state_callback(body, fn?)  body_test_motion(body, from, motion, options)
areas     area_set_param(area, name, value)  area_set_monitorable(area, on)
          area_set_monitor(area, onBody?, onArea?)
queries   intersect_ray(space, from, to, filter, inside, backFaces, pickable)
          intersect_point(space, point, filter, max)
          intersect_shape(space, shape, t, margin, filter, max)
          cast_motion(space, shape, t, motion, margin, filter)
          collide_shape(space, shape, t, margin, filter, max)
          rest_info(space, shape, t, motion, margin, filter)
joints    joint_create()  joint_make(joint, type, bodyA, transformA, bodyB?, transformB)
          joint_set_param(joint, name, value)  joint_clear(joint)  joint_free(joint)
vehicles  vehicle_set(body, vehicle?)  vehicle_update(body, dt)
```

* **Values.** Vectors are native vectors and transforms `Types.Transform3D`, in Godot's space and
  units (metres, kilograms, seconds, radians, y up, -z forward). A back end converts at its own
  edge. A shape is the Shape3D resource; the back end reads its properties when it needs them.
* **Handles.** Bodies, areas, spaces and joints are made with `Backend.handle(kind)`, and scripts
  see them as RIDs. The back end keeps its own state on them under names that begin with `_`; the
  other names are the class layer's.
* **What is only told.** `Backend.install` wraps the setters and keeps what they were given on
  the handle (`values`, `mode`, `layer`, `mask`, `shapes`, `active`), so that a back end never
  answers for it and can read it there. The wrapper calls the back end's own function after it
  has noted the value; for `body_create`, `area_create` and `space_create` it notes the defaults
  afterwards, so those three cannot read them yet. A body starts with Godot's defaults without
  `body_set_param` having been called.
* **The frame.** `flush()`; transforms of moved nodes; every `_physics_process`; transforms again;
  `step(dt)`. The callbacks of a step (`body_set_state_callback`, `area_set_monitor`) run in the
  next `flush()` and at no other time, bodies before areas. Scripts run in them: they may free,
  move or make objects, so a back end walks a copy of its list and checks `alive`.
* **A kinematic body** goes where `object_set_transform` says in the next step, and has during it
  the velocity that takes it there, which is what carries bodies standing on it. Before the step
  queries find it where it was. Everything else moves at once.
* **Motion tests.** `CharacterBody3D`, `move_and_collide`, `test_move` and
  `PhysicsServer3D.body_test_motion` are all `body_test_motion`. It has to agree with the headless
  one closely, with its margin, its push out of overlaps and its normals: floors, slopes, steps
  and snapping are decided from it. When the platform's own sweeps cannot, the body's surroundings
  can be given to a port of `Space.testMotion`.
* **What may be left out.** A platform with a solver of its own ignores the solver's settings, and
  uses of a joint's parameters what it has a use for. A car needs no wheels of the platform's:
  `vehicle_update` in `physics3d/Vehicle.luau` works with one ray for each wheel and impulses on
  the body, from its transform, velocities, mass and inertia.
* **Trying it.** `tests/physics3d` holds the class layer and the headless back end to what
  Godot 4.5.1 recorded, with Godot Physics and with Jolt. The scenarios
  (`tests/physics3d/project/*.gd`) know no back end: another one, installed before the harness
  boots, runs through the same ones.

### Rigid bodies on a platform's engine

`Delegated.luau` has the platform's engine move rigid bodies (cars, props, ragdolls) and hold
joints. Queries, motion tests, areas, the wheels of cars and what scripts are told stay in the
Luau they are in without a platform, so they agree with Godot on every machine.

* **A step.** Forces, gravity, damping and impulses of a body become the velocity it is given.
  The engine has no gravity of its own: it runs for as long as a frame takes, not for the steps
  in it, and a car on its springs would never come to rest. The engine runs between `step` and the
  next `flush`, which reads places and velocities back. What a script sets in between stands.
  Contacts are found by the headless narrow phase where the bodies are then.
* **What is there.** `Nearby.luau` gives the engine only the shapes near a body it moves, and of a
  mesh only groups of a few triangles; `Pieces.luau` cuts shapes into boxes, balls, cylinders,
  hulls and triangles. All of it goes again a few seconds after nothing is near.
* **Sleep.** A body that sleeps is held where it is, and nothing is kept around it. When an awake
  one comes near, the engine gets it back before they meet.
* **Characters.** A `CharacterBody3D` stays with Godot's motion tests unless the port says
  otherwise: with `Walker.drive(node, velocity, arrived)` (`Walker.luau`) from an override of the
  script that moves it, the engine carries the body, which is stopped by what it meets and pushes
  nothing. `PhysicsServer3D` has nothing like it; the function `body_drive` is only in this back
  end.
* **The driver** is a table of functions; the comment of `Delegated.luau` is its contract.
  `src/roblox/Physics.luau` is Roblox's: an assembly with a root part that has the mass and the
  inertia, massless shapes welded to it, thin wedges for triangles, constraints for joints
  (`PhysicsJoints.luau`), collision groups for pairs of layer and mask (`CollisionGroups.luau`).
  `src/headless/Simulation.luau` plays an engine with the headless solver, for tests and
  `run_headless.py --delegated`.
* **Machines.** Every machine moves the bodies of its own game, as in Godot; none of it is
  replicated by Roblox, and which machine decides is the game's own networking.

To be verified in Studio, since tests only have stand-ins for Roblox's instances:

* parts under a server's Camera do not reach clients, and those of a client stay with it;
* a collision group that the server registers while the game runs reaches clients;
* which way wedges lie, and the sign of a hinge's angle (`HINGE_SIGN` in `PhysicsJoints.luau`);
* hulls through `CreateMeshPartAsync` collide as the hull of their points;
* `Touched` fires between a massless welded part and an anchored one;
* anchoring a body and letting it go again keeps no velocity but the one it is given;
* a SurfaceAppearance made from an EditableImage shows what is written to the image later.

## Known limits

* The 3D world on Roblox has only been checked against Lune's instances, not in Studio. Not drawn:
  the size of scaled bones, and reflections. 3D navigation is a stub. What the 3D classes tell a back end
  is listed at the top of `scene/Node3D.luau`, `scene/MeshInstance3D.luau`,
  `scene/Skeleton3D.luau`, `scene/graphics/Materials.luau` and `scene/Label3D.luau`.
* Fog on Roblox grows evenly with the distance, close to Godot's exponential one and to its depth
  mode (`render3d/Fog.luau`); height fog, `fog_sky_affect` and `fog_sun_scatter` do nothing.
* Rigid bodies on Roblox's engine have mostly been tested against stand-ins for its instances. In
  Studio, a server's cars have been seen to settle and sleep; joints and driving have not been
  checked. All of a game's worlds are one there: bodies of a SubViewport with a world of its own
  would meet those of the main one. Roblox has room for about 30 pairs of collision layer and mask
  among bodies that touch; further ones collide with everything.
  In 3D physics there are no soft bodies, no
  custom shapes and no wind (an area's wind is data), `Shape3D.get_debug_mesh` has the lines without the sides, and
  `PhysicsServer3D.get_process_info` is always 0. `physics/3d/physics_engine` is not read. A
  query that meets a body made through `PhysicsServer3D` gives the `collider_id` that was attached
  to it, but `collider` is null.
* The headless back end follows Godot Physics, and where Jolt gives something else a game can
  see the difference. Rigid bodies have no gyroscopic torque; `continuous_cd` holds a fast body
  back only along the furthest points of its shape; meshes do not collide with meshes or height
  maps. Joints hold their bodies and keep their limits, and the motors of hinge and 6dof joints
  turn, but softness, restitution, damping and relaxation of limits, and the springs and linear
  motors of a 6dof joint, are data only.
* `AnimationPlayer` plays capture tracks as continuous ones and ignores bezier and
  animation-playback tracks, does not make sounds quieter while their animation fades, and does
  not read compressed tracks. There is no `AnimationTree`. The
  PhysicalBoneSimulator3D that Godot puts inside each skeleton is not among its internal children.
* `Geometry2D` has no boolean operations or offsets of polygons (`clip_polygons`, `offset_polygon`
  and the like), no `triangulate_delaunay`, `bresenham_line` or `make_atlas`; `Geometry3D` has no
  `tetrahedralize_delaunay`.
* The 3D value types are complete for Vector3(i), Basis, Transform3D, Quaternion, AABB and
  Plane; Vector4 has only `abs`, `dot`, `is_equal_approx`, `length`, `length_squared`, `lerp`
  and `normalized`, and Projection only its constructors, `*`, `==` and `str`. A missing method
  of a value type is an error when it is called.
* `ArrayMesh` surfaces stored in a text scene (`_surfaces` in a .tscn) are not read; those of a
  model file and of a text resource (.tres) are, through the model export. A hull made with `create_convex_shape(clean, true)`
  and the levels of `ImporterMesh.generate_lods` come from other algorithms than Godot's; the
  module headers say what differs.
* A Vector3 whose `z` is 0 is a Vector2 to anything that sees only the value (an untyped
  `str(v)` prints `(x, y)`, an untyped `a.cross(b)` gives a number). The transpiler lists the
  calls whose result depends on it under `vector_kind_unknown` in `_report.json`: giving the
  receiver a type in the GDScript source settles each. Vector2i, Vector3i and Vector4i are the float types with whole
  components, and `var_to_str` writes them as Vector2, Vector3 and Vector4. A float with no
  fraction is an int to `str` and `var_to_str` unless the transpiler knows it is a float.
  Division of a Vector2i or Vector3i by a number does not truncate, and `str` prints them with
  decimals (`(1.0, 2.0, 3.0)` for Godot's `(1, 2, 3)`).
* Multiplayer: packet-level access to a peer, authentication callbacks, channels, the
  visibility of spawned nodes and `spawn_limit` are missing. The Roblox side (`Net`, `Session`,
  `LobbyServices`) is tested with stand-ins only, not yet in a running experience.
* A class of Godot's that the runtime does not implement still exists, with its constants,
  property defaults and signals (`scene/Natives.luau`): its properties can be set and read, and
  a method of it that nothing implements warns once and returns the default of its return type.
* A Decal does not bend round edges, reaches past the end of what it lies on, stays where it is when what it
  lies on moves, and has no normal or ORM picture, `cull_mask` or fading with distance.
* The picture of a SubViewport shows on flat rectangles (a quad, a plane, one side of a box) in the main
  world, not on round shapes, instances of a MultiMesh, skinned meshes or in a ViewportFrame: they
  have the plain colour of the material. It has at most 1024 pixels along a side, cannot be added to
  what is behind it, and shows no 3D world.
* A sky is a still picture: settings that only a script gives it have none (a warning names them), and the sun in
  it stays where its scene file puts it. Tonemapping, fog and `sky_custom_fov` leave it as it is.
* `fixed_size`, `no_depth_test` and `render_priority` of materials, sprites and labels have no effect.
* 3D particles have no trails, sub-emitters, attractors, collisions, turbulence, inherited velocity
  or `emit_particle`, and a GPUParticles3D has none of the velocities that a CPUParticles3D lacks. In
  a ParticleEmitter, `preprocess` does nothing, curves of the speed and of the turning count with one
  value, every particle has the same hue, damping slows by a share of the speed (over a life it comes
  as far), points and wide rings are eight places, the picture must be a file, and no particle lives
  longer than 20 seconds. ViewportFrames show no emitters: there each particle is a part.
* `FastNoiseLite` ignores domain warp, and there is no `get_seamless_image_3d` or
  `NoiseTexture3D`.
* `RegEx` knows what most patterns need of PCRE2; the header of `core/Regex.luau` lists what it
  refuses. A group that repeats many thousand times over in one match runs out of stack, which is an
  error and no match.
* `StreamPeerBuffer.put_var` writes the runtime's own format, as `var_to_bytes` does. Of the other
  stream peers there are stubs. `ResourceSaver.save` writes nothing and gives an error.
* Text runs from left to right; a character is one glyph, apart from the font's standard
  ligatures, so a letter and a combining mark take the room of two. A character no font of the
  game has is drawn as `?`.
* `TabContainer`, `TabBar`, `Tree`, `ItemList`, `MenuButton`, `ColorPicker`, `GraphEdit`,
  `CodeEdit` and the dialogs are stubs. A `RichTextLabel` shows its BBCode text; the calls that build a text (`push_*`, `add_image`,
  `newline`, `pop`), that count or measure its lines and paragraphs, and its selection are not
  there. Controls do not drag and drop data.
* Windows have no title bar, no border and nothing the player could move or resize them with, and
  `exclusive` does not keep other windows from getting events. A `PopupMenu` has no submenus.
* `LineEdit` and `TextEdit` have no input methods, no context menu and no dragging of a selected
  text. `TextEdit` has one caret, and no gutters, minimap, syntax highlighting, search, hidden
  lines, block caret or marks for tabs and spaces. Copied text stays inside the game where the
  platform has no clipboard.
* Keys given to a `SubViewport` with `push_input` go to the control that has the focus in the
  main window.
* `TextServer` does not change fonts (`font_set_*`; the `Font` does that) or make glyphs, and the
  place of a glyph in its texture is not Godot's. A size no atlas was built for is drawn from
  another size, with a warning that names what to add to `godotblox.json`.
* A theme item read in the frame it was set in is the new one, where Godot may still give the old.
* Drawing into another item by its RID (`Texture2D.draw`, `StyleBox.draw`, `Font.draw_string`
  with a `get_canvas_item()`) works only while that item is being drawn. `draw_multimesh`,
  `draw_animation_slice` and `clip_uv` do nothing. A material of an item applies to its
  untinted `draw_texture*` calls only.
* Shear, shaders that read the screen, some blend modes, some particle parameters and audio
  effects differ from Godot.
* An `AudioStreamPlayer3D` is heard with Godot's volume and pan of two loudspeakers. Its attenuation
  filter, doppler tracking and the buses and reverbs of areas are kept and do nothing.
