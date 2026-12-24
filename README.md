# godotblox

Tools and a runtime for porting a Godot 4.5 game to Roblox without rewriting it.

A build reads the Godot project and produces a Roblox place:

- the game's GDScript is transpiled to Luau (`tools/gd2luau`);
- its scenes, resources and project settings are converted to Luau data (`tools/tscn2lua.py`);
- its images, sounds and fonts are prepared for Roblox (`tools/assets.py`);
- all of it runs on a Godot-compatible runtime written in Luau (`src/engine`), drawn and
  controlled through Roblox (`src/roblox`).

Nothing of the result is edited by hand, so the place can be built again from the Godot project
at any time: godotblox works like an export target. The same runtime runs without Roblox under
[Lune](https://lune-org.github.io/docs), which is how the tests run and how a port is compared
with Godot itself.

**State.** The runtime covers 2D games for one player: the game runs in each player's client and
the server stores that player's files. It was extracted from the finished Roblox port of a 2D
action game of about 650 scripts and 770 scenes. Being added for 3D and multiplayer games:
Godot's multiplayer API over Roblox's own networking, with lobbies across servers; the 3D world
drawn with Roblox's parts and lights; and 3D physics, whose rigid bodies Roblox moves. These are
tested headless, not yet in a running experience. `ARCHITECTURE.md` ("Known limits") lists what is missing.

## Requirements

- Python 3.12 with `pillow`, `numpy`, `freetype-py`, `fonttools` and `brotli`
  (`python -m pip install pillow numpy freetype-py fonttools brotli`)
- Git (the tools list a project's files with it)
- Godot 4.5, the console executable: for class data, the default font, a game's 3D models and
  reference data. Set `GODOTBLOX_GODOT` if it is not on `PATH` or in a usual install folder. Use
  an official build: class data is read from the executable, so what a modified engine adds
  would be taken for Godot's
- Lune 0.11.2 and Luau 0.750: `python tools/fetch_bin.py` downloads them into `tools/bin`
- Roblox Studio, to open and run the place

Godot runs on scratch projects that the tools create. It runs on a game's own project for one
thing, to read the game's 3D models (`tools/models.py`), with a temporary user data folder and
without writing to the project.

## Try the example

`examples/minimal` is a small Godot project; `examples/minimal/roblox` is its port directory.

```
python tools/fetch_bin.py
python tools/build.py --port examples/minimal/roblox
python tools/run_headless.py --port examples/minimal/roblox 60
```

The build writes `examples/minimal/roblox/build/Minimal.rbxlx` and copies the game's assets
into Studio's content folder (`--no-copy` leaves Studio alone). The headless run boots the game
for 60 frames and prints what its scripts print:

```
minimal: ready, coin at (40.0, 90.0), worth 10
minimal: score 10
minimal: score 20
minimal: a quarter of a second later
minimal: score 30
minimal: done
60 frames in 0.00s (0.03 ms/frame), 6 nodes, 0 distinct errors (0 total)
```

Open the place file in Studio and press Play to see it there.

## Port a game

Everything that belongs to one game lives in its **port directory**, by convention
`<game>/roblox/`, next to the Godot project it ports. The toolkit is a submodule inside it:

```
cd <game>
mkdir roblox
git submodule add <url of this repository> roblox/godotblox
```

Then create, in `roblox/`:

- `.gdignore` (empty), so that Godot's importer skips the folder.
- `godotblox.json`:

  ```json
  { "name": "MyGame" }
  ```

- `.luaurc`, the require aliases for Lune:

  ```json
  {
  	"languageMode": "nonstrict",
  	"aliases": {
  		"engine": "./godotblox/src/engine",
  		"roblox": "./godotblox/src/roblox",
  		"headless": "./godotblox/src/headless",
  		"game": "./src"
  	}
  }
  ```

- `src/Main.client.luau` and `src/Main.server.luau`, copied from `godotblox/templates/`. They
  start the toolkit's client and server (`src/roblox/Client.luau`, `Server.luau`) with the
  options of the game: whether it is multiplayer, and its hooks. Copy `Main.headless.luau` too
  once the port has Luau of its own (hooks) that a headless run needs.
- `.gitignore` with `generated/` and `build/`.

Build and run:

```
python roblox/godotblox/tools/fetch_bin.py
python roblox/godotblox/tools/build.py --port roblox
python roblox/godotblox/tools/run_headless.py --port roblox 600 --quiet
```

Every tool takes `--port <dir>`. Without it the tools use the `GODOTBLOX_PORT` environment
variable, and without that the nearest `godotblox.json` at or above the current directory.

The first headless run usually prints script errors for what the runtime does not have yet.
`python godotblox/tools/dev/survey.py` and `generated/res/_report.json` show what the game
uses; `docs/ENGINE_GUIDE.md` is the guide to adding it.

### The port directory

| path | what |
|---|---|
| `godotblox.json` | configuration (below) |
| `src/` | the port's own Luau. `Main.client.luau` and `Main.server.luau` become the client and server scripts; other modules are required as `@game/<path>`; modules under `src/server/` go to ServerStorage and are required as `@game/server/<path>` |
| `overrides/` | hand-written replacements for generated modules, at the same res path (`overrides/ui/menu.gd.luau` replaces the transpiled `res://ui/menu.gd`) |
| `texts.csv` | texts that differ on Roblox (the name of a key), in the form of the game's translation CSV files: they take the place of the texts with the same keys |
| `overlay/` | files that replace, or add to, the Godot project's, at the same res path: a substitute for a file that must not ship, a script patched for Roblox |
| `tests/` | the port's own tests (`*_test.luau`, run by `run_tests.py --port`), `tests/render/*.tscn` for `dev/render_ref.py` |
| `parity/probe.gd` | the probe of `dev/parity.py` |
| `generated/`, `build/` | build output |

### `godotblox.json`

| key | default | meaning |
|---|---|---|
| `name` | required | Name of the game in the place: an identifier. The place file is `build/<name>.rbxlx`; the instances are `ReplicatedStorage.<name>`, `<name>Client`, `<name>Server` |
| `project` | `".."` | The Godot project folder, relative to the port directory |
| `content` | `name` in lower case | Folder under Studio's `content/` that holds the development copies of the assets: `rbxasset://<content>/...` |
| `exclude` | `["addons/"]` | res-relative folders (ending in `/`) and files that are not part of the port |
| `include` | `[]` | Exceptions to `exclude` |
| `files` | git if the project is in a repository | `"git"`: the files Git tracks or would track. `"all"`: every file in the project folder |
| `data` | what the first export preset adds (`include_filter`) | Wildcards of the files that scripts read with `FileAccess`, such as `"*.json"`: their content goes into the build |
| `skip_autoloads` | `[]` | Autoloads of `project.godot` that are not created (platform services, say) |
| `skip_class_scan` | `[]` | Scripts that are mostly text (translation tables): their words are not taken for class names |
| `hooks` | none | A Python module of build hooks, relative to the port directory (below) |
| `src`, `overrides`, `overlay`, `generated`, `build` | same names | Where those folders are, relative to the port directory |
| `assets.light_textures` | `[]` | Folders and files of 2D light textures (`docs/ASSETS.md`) |
| `assets.page_width` | `{}` | Page width for images larger than 1,024 pixels, by folder or file |
| `meshes.mirrored` | `[]` | Models that the game shows mirrored (a negative scale), as files, folders or single meshes (`"models/car.blend.mesh1"`): a part cannot be, so they get mirrored files as well (`docs/ASSETS.md`) |
| `meshes.data_colors` | `[]` | Wildcards for the names of materials whose vertex colours are numbers for a shader and not to be seen (`"window_*"`) |
| `meshes.see_through` | `{}` | Models with bones that the game shows see-through, and the height in metres from which they then do without the triangles that others cover, as the far side of a head of hair (`{"models/man.blend": 1.45}`, `docs/ASSETS.md`) |
| `meshes.drawn` | `[]` | Models, as files or folders, whose meshes no script reads the arrays of: the place leaves those out (`docs/ASSETS.md`) |
| `meshes.read` | `[]` | Wildcards for materials' names: meshes of `meshes.drawn` that are read after all (`"water_*"`) |
| `images.read` | `[]` | Pictures, as files or folders, whose pixels scripts read (`Texture2D.get_image`, `Image.load`): the place holds them (`docs/ASSETS.md`) |
| `images.replace` | `{}` | A picture of the project -> a file of the port that stands in for it on Roblox, wherever the game shows those pixels, a model's pictures included (e.g. a sign whose text Roblox would refuse, `docs/ASSETS.md`) |
| `roblox.text_chat`, `roblox.voice_chat` | `false` | Roblox's own text chat (its window, and bubbles over the players) and voice chat, coming from where the game says its players are (the `Roblox` singleton's `speaker_at`, `src/roblox/Chat.luau`). Voice also needs voice chat turned on in the experience's settings |
| `fonts.use` | `[]` | Fonts, sizes, outlines and rendering settings that scripts set: `[{"font": "res://ui/body.ttf", "sizes": [15, 30], "outlines": [4], "antialiasing": 0}]` (`docs/ASSETS.md`, Fonts) |
| `fonts.extra`, `fonts.single_phase`, `fonts.system_fallback` | none | Fonts that the scan of the scenes does not find (`docs/ASSETS.md`, Fonts) |
| `parity.probe`, `parity.exclude`, `parity.ignore`, `parity.frames` | see `tools/dev/parity.py` | Comparison with Godot |

Hidden files and folders, folders that contain a `.gdignore`, and the port directory itself are
never part of the port.

### Build hooks

The module named by `hooks` may define any of these functions. `port` (a `project.Port`) is set
as a global of the module before it runs.

| function | called |
|---|---|
| `patch_script(rel, source) -> source` | with every GDScript file before it is transpiled |
| `adapt(path, source) -> source` | with every generated res module before it goes into the place (`path`: `"levels/town.tscn"`, `"player.gd"`, `"_index"`) |
| `place(place)` | with the whole place before it is written: add services, properties and modules, or take generated modules out to deliver them another way (`class Place` in `tools/place.py`) |
| `verify(xml)` | with the finished place file; raise to refuse it |
| `font_uses(uses, defs, need)` | by the font build, to ask for fonts and sizes that scripts choose at run time |
| `draw_pictures(save)` | before the images are built: `save("rooms/bar.png", picture)` adds a PIL image that the port's Luau then loads as `res://rooms/bar.png`; `save("rooms/bar.png")` keeps the one of an earlier build (`port.drawn / "rooms/bar.png"`) |
| `parity_project(directory)` | by `dev/parity.py` on its offline copy of the game |

### Runtime hooks

What a game needs the runtime to do differently is set from the port's Luau, in the fields of
`@engine/core/Hooks`: ports of the game's shaders, which lights move, which nodes can skip
per-frame work. `docs/ENGINE_GUIDE.md` ("Hooks") lists them. Without hooks the runtime follows
Godot.

### Environment variables

| variable | meaning |
|---|---|
| `GODOTBLOX_PORT` | The port directory, when `--port` is not given |
| `GODOTBLOX_GODOT` | The Godot 4.5 console executable |
| `GODOTBLOX_API` | An existing `extension_api.json` to use instead of dumping one |
| `GODOTBLOX_STUDIO_CONTENT` | Studio's `content` folder, when it is not found automatically |
| `GODOTBLOX_INTERPRETED` | `1`: build a place without native code generation, so that frame times in Studio match desktop players |
| `GODOTBLOX_STUDIO_NAME` | For the Studio bridge, with several Studio windows open: the start of the name of the one to use |
| `GODOTBLOX_BRIDGE_IMAGE` | Where the Studio bridge saves an image a tool returns |

## Tools

| tool | does |
|---|---|
| `build.py` | the whole build: models, scripts, scenes, file list, class data, assets, place (`--no-assets`, `--no-place`, `--no-copy`, `--assets MAP`) |
| `models.py` | 3D model files to Luau data, through Godot (`docs/ASSETS.md`, "Models") |
| `gd2luau/gd2luau.py` | GDScript to Luau |
| `tscn2lua.py` | `.tscn`, `.tres`, `project.godot` to Luau data |
| `gen_files.py` | the project's file tree as a module |
| `gen_natives.py` | constants, property defaults and signals of Godot's classes |
| `godot_api.py` | finds Godot; dumps and caches `extension_api.json`, class instances and the default font |
| `assets.py` | images, audio, fonts (`docs/ASSETS.md`) |
| `cloud_assets.py` | the list of files a published build needs as Roblox assets |
| `check_pictures.py` | reads the text and codes in the pictures to upload, and flags what leads off Roblox |
| `upload_assets.py`, `upload_meshes.py` | upload the pictures and sounds (Open Cloud) and the meshes (Studio), into an asset map |
| `texture_packs.py` | record the TexturePacks that Roblox draws the pictures on models from (Studio) |
| `blobs.py` | compresses the long arrays of the models for the place (`docs/ASSETS.md`) |
| `place.py` | the place file |
| `run_headless.py` | runs a port under Lune (`--scene`, `--render`, `--shot`, `--strict`, ...) |
| `check_luau.py` | compiles every Luau file: of the toolkit, or with `--port` of a port too |
| `run_tests.py` | runs the tests: of the toolkit, or with `--port` of a port |
| `fetch_bin.py` | downloads the pinned Lune and Luau binaries |
| `studio_bridge.py`, `studio_run.py`, `studio_sync.py` | talk to a running Roblox Studio: run Luau, start and stop Play, replace a module's source, run a test module in a play session |
| `studio_install.py` | puts a built game into the place that is open in Studio, such as an experience of your own |
| `dev/survey.py` | what a game's scenes and resources use |
| `dev/stand_ins.py` | what a game's scripts and scenes use of Godot that the runtime has only as a stand-in |
| `dev/render_ref.py` | draws test scenes in Godot and in the port and compares the pixels |
| `dev/parity.py` | runs a probe script in Godot and in the port and compares what it reports |

## Checks

```
python tools/check_luau.py     # every Luau file compiles
python tools/run_tests.py      # the runtime's tests, under Lune
python tests/make_refs.py      # record the tests' reference data again in Godot
```

The tests compare the runtime with data recorded from Godot 4.5.1: animation playback, A*
paths, input maps and input sequences, key names, JSON, physics, the 2D and 3D value types and
how they print, and more. They need no game.

## Documents

- `ARCHITECTURE.md`: how the pieces fit, value representation, class system, generated code
- `docs/ENGINE_GUIDE.md`: working on the runtime: rules, commands, hooks, rendering interface
- `docs/ASSETS.md`: images, audio, fonts and 3D models: formats and configuration
