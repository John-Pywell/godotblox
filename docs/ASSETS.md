# Asset pipeline

`tools/assets.py` reads a game's images, sounds and fonts and writes what the runtime needs to
use them: metadata modules under `<port>/generated/assets/`, and copies of the files where a
Studio build can load them. `tools/models.py` does the same for 3D models, through Godot (see
"Models").

```
python -m pip install pillow numpy freetype-py fonttools brotli
python tools/assets.py all    --port <port>
python tools/assets.py images --port <port>
python tools/assets.py audio  --port <port>
python tools/assets.py fonts  --port <port>
python tools/assets.py meshes --port <port>
python tools/assets.py surfaces --port <port>
python tools/assets.py skies  --port <port>
```

`tools/build.py` runs `all`. The tool reads the port's file list (see `ARCHITECTURE.md`, "The
build"): add new files to Git, or set `"files": "all"` in `godotblox.json`. It never uploads
anything and never starts Studio.

- **Development copies.** A Studio build loads `res://art/x.png` as
  `rbxasset://<content>/art/x.png`, where `<content>` is the `content` key of `godotblox.json`.
  The tool copies images, processed sounds and font pages into `<Studio>/content/<content>/`.
  Studio is found as the newest `RobloxStudioBeta.exe` with a sibling `content` folder under
  `%LOCALAPPDATA%\Roblox\Versions\` (on macOS inside `RobloxStudio.app`); override the folder
  with `--content PATH` or `GODOTBLOX_STUDIO_CONTENT`. `--no-copy` builds without touching
  Studio. Run again after a Studio update, which starts a new content folder. `--prune` deletes
  copies under `<content>` that no longer have a source.
- Generated files are replaced only when their bytes change. The copier compares size and
  modification time, then hashes files of equal size with differing times.
- A file that the port's `overlay/` folder has at the same res path is used instead of the
  project's.
- `--godot PATH`, or `GODOTBLOX_GODOT`, names the Godot 4.5 console executable that draws SVG
  files and that the font build uses (below). `--no-preview` skips the example pictures of each font.

## Images

`images.json` and `images.luau` list every PNG by its res:// path. JSON uses `w`, `h`, `opaque`
and optional `mask`; Luau uses `{w, h, opaque, mask}` with slot 4 absent for opaque images.
`oversize.json` lists the images wider or higher than 1,024 pixels.

- `opaque` means alpha 255 everywhere.
- `mask` is base64 over a continuous bit stream. Block `(bx, by)` has bit number
  `by * ceil(w / 8) + bx`. Read byte `floor(bit / 8)` from zero and test `1 << (bit % 8)`. A set
  bit means at least one pixel in the clipped 8×8 block has positive alpha. Rows share bytes and
  only the final byte can have unused high bits. An empty block is safe to skip; a set bit does
  not imply a solid block.
- `premult = true` records the import setting `process/premult_alpha`. The copy keeps the
  original RGB values.
- An image larger than 1,024 pixels in either direction cannot be one Roblox image. It is cut,
  without loss, into pages of 1,024 by 1,024 under `_pages/<res path>.<x>.<y>.png`. `page`
  records a narrower page width where `assets.page_width` in `godotblox.json` asks for one
  (`{"art/title/": 700}`: a folder or a file, and the width), for pictures whose pages are
  shown one at a time.
- A texture in another format (jpg, webp, svg, ...) that a scene, a script or an exported model
  names is converted to PNG in `images/`, and `file` says where. Godot draws the SVG files, at
  the scale of their import settings.
- `light`: for the textures of 2D lights, named by folder or file in `assets.light_textures`,
  a 48 by 48 base64 grid of the texture's brightness, which the runtime samples to light a
  moving sprite at its centre.

## Meshes

`tools/assets_meshes.py` writes every surface of the exported models (see "Models") as a file in
Roblox's own mesh format, `_meshes/<hash>.mesh`, and `meshes.json` and `meshes.luau` say which
files a surface has and where they go: `["<model>.mesh<N>#<surface>"] = {{file, middle x, y, z,
size x, y, z, density, mirrored file}, ...}` in metres (density: texture coordinates per metre). The head of the tool lists what it changes on the way: units
(`studs_per_metre` of `godotblox.json`, 4 unless set), winding, colours, the texture transform of
the material, and the splitting of surfaces that are too big for one part. A surface on
a skeleton becomes a file with bones; `bones` of the manifest has, for each file, the binds that
move them and where they rest. Materials whose vertex colours are numbers for a shader of the game
are named in `{"meshes": {"data_colors": ["window_*"]}}`. Texture coordinates and colours that a
shader of the game works out for each vertex are worked out by the hook `shape_surface(material, arrays)`. Models that the game shows mirrored (a negative scale) have to be
named in `{"meshes": {"mirrored": ["models/lamp.blend"]}}`; a mirrored file is added to the
entries of their surfaces. Roblox draws a see-through mesh without regard to which of its triangles is in
front: `{"meshes": {"see_through": {"models/man.blend": 1.45}}}` names models with bones that then do
without the triangles that others cover, from that height on (metres); `covered` of the manifest lists them.

## Surfaces

`tools/assets_surfaces.py` finds the pictures that are on models and other things in the 3D world and
writes each in several sizes, `_surfaces/<hash>.png`; `surfaces.json` and `surfaces.luau` list
them. The place gets a SurfaceAppearance for each file. Name what only a script puts on
something, or what the hook `draw_pictures` draws for one, in `{"surfaces": {"also": ["art/posters/"]}}`; any other picture is loaded when it is
first seen, in its own size.

A look that asks for blocks of texels (`texel`) gets the size that comes closest. If the game's shader falls
back to finer blocks where a block's colour is far from the picture's own, say from which distance
between linear colours in `{"surfaces": {"seam": 0.3}}`: lettering and faces then stay as sharp as in Godot.

## Skies

`tools/assets_skies.py` draws the sky of each Environment in the scene files: a colour, a
PanoramaSkyMaterial, a ProceduralSkyMaterial or a PhysicalSkyMaterial, with the first
DirectionalLight3D of the file as its sun. The six faces are `_skies/<hash>.png`; `skies.json` and
`skies.luau` list them by the settings of the sky, with their average colour. A sky that a script gives
settings that no file has is not there: a warning names them. For a sky shader, draw six pictures
in the hook `draw_pictures` (`art/evening_ft.png`, `_bk`, `_lf`, `_rt`, `_up`, `_dn`; `cube` in
`tools/assets_skies.py` makes them from a function of the direction) and name them in
`Hooks.surroundings`.

## Published builds

A published game cannot read Studio's content folder: every image, page, sound, font page and
mesh has to be a Roblox asset. `python tools/cloud_assets.py --port <port>` lists the content
paths a build reads and writes `build/asset-map.template.json`, a map from each path to `null`.
The upload tools fill in an asset map of the same form:

1. `python tools/check_pictures.py --port <port>` reads the text and the codes in every picture.
   Roblox moderates the account that uploads, not only the file: one picture with a web address
   on a sign, a QR code, a phone number, or a drink, a smoke or a drug shown or named can suspend
   it. The check reads text and codes only, so look through the pictures by eye too. It lists what
   it finds; a flagged
   picture is changed in the game, replaced on Roblox only by a copy of the port's
   (`"images": {"replace": {"<the project's picture>": "<the port's file>"}}`: every picture of
   the game with the same pixels, a model's included, is the copy in the build), or, once seen
   to be harmless, listed in the port's `godotblox.json` as `"uploads": {"reviewed": [...]}`;
   `"held": [...]` keeps back pictures (names or patterns) that the check passed.
2. `python tools/upload_assets.py --port <port> --map map.json` uploads the pictures and sounds
   through Open Cloud, with an API key that may write assets (`ROBLOX_API_KEY`, or the file
   `~/.roblox-api-key`). It sends only pictures the check passed, one at a time with a pause, and
   stops at the first request Roblox refuses. Roblox reviews most of them afterwards: run it again
   later with `--recheck` to record the verdicts, and to see the files of any upload it rejected.
3. `python tools/upload_meshes.py --port <port> --map map.json` uploads the meshes from a Studio
   open in Edit mode (Open Cloud takes no meshes in Roblox's own form), bones and all.

4. `python tools/texture_packs.py --port <port> --map map.json` records the TexturePack of each
   picture on a model in `texture-packs.json` beside the map, from a Studio open in Edit mode.
   Roblox draws a SurfaceAppearance from this asset. Without a recorded one Studio uploads a new
   pack for every such picture each time it opens the place, which Roblox refuses for thousands
   (429), and a published place may not show a picture whose pack is missing. How alpha is used is part
   of a pack, so a picture that is not opaque has one more, for open transparent places. Roblox accepts some
   hundreds in a row; the tool waits when it refuses, and stops when it goes on refusing.

A build without an asset map makes its pictures from the content folder as EditableImages, for which
a client has little memory, so they are at most 128 pixels large: judge the sharpness of textures in a
place with the map and its packs. If the log says "reaching memory budget limits" more than now and
then, parts are missing from what is drawn, and neither its looks nor its frame times count.

Both upload tools skip what the map already names and upload a file's bytes once, so they can be
stopped and run again. Build with
`python tools/place.py --port <port> --assets map.json`; the place then carries the map as its
`ContentMap` module and loads nothing from the content folder. The header of
`tools/cloud_assets.py` shows what an entry can be: an id, a region of a longer sound, or a mark
that an image has no visible pixel. The build fails when the map lacks a path that the game
uses.

Font pages change whenever the set of glyphs does. `cloud_assets.py --record-fonts map.json`
writes the hash of every uploaded page to `<port>/font-pages.json`, and a later build with an
asset map stops if a page no longer matches what was uploaded.

## Audio

`audio.json` and `audio.luau` list every WAV, Ogg Vorbis and MP3 file by its res:// path. `file` is
the file to play or copy, relative to the port directory when it was processed (below).
`length`, `loop_begin` and `loop_end` are seconds to six decimals; `loop` enables looping and
`loop_end = 0` means the end of the stream. `channels`, `rate` in Hz, `bytes` and optional notes
describe the file.

### Import rules

- The Ogg reader extracts the Vorbis identification header and walks the page lacing tables. It
  divides the last non-negative granule position of the stream by the sample rate, and reads
  loop, offset and beat options from the `.import` file. Ogg files are used as they are.
- A WAV file whose import settings trim or normalise it is processed the way Godot does and
  written to `generated/assets/audio/<res path>`; any other is used as it is.
- The implementation follows
  [Godot's AudioStreamWAV loader](https://github.com/godotengine/godot/blob/4.5.1-stable/scene/resources/audio_stream_wav.cpp).
  Decode interleaved channels to float32. Unsigned 8-bit PCM has midpoint 128. Wider PCM uses
  the high signed 16 bits divided by 32768. IEEE float32 and float64 are accepted. Apply an
  optional rate cap, then normalise by the largest absolute sample across all channels when it
  is not zero.
- Trim after normalisation when no embedded loop is active. A frame is audible when the mean of
  absolute channel amplitudes strictly exceeds −50 dB, about 0.00316228. With first and last
  audible indices `first < last`, keep `[first, last)`. At frame `i`, multiply by
  `(last - i - 1) / 500` if `last - i < 500`. The last retained frame becomes zero. For input
  that is silent throughout the loader starts with `first = 0` and
  `last = floor(frames / channels) - 1`. A single frame above the threshold leaves the stream
  untrimmed.
- Resolve WAV loop overrides in frames after trimming. Negative indices count from the end, −1
  being the final frame. Apply mono averaging if requested, then clamp and truncate the scaled
  samples to PCM8 or PCM16. An embedded `smpl` loop takes effect in automatic mode. Only forward
  loops are handled.

## Fonts

Roblox cannot load a game's font files, so text is drawn from glyph atlases. The font build
finds every combination of font and pixel size that the game uses, rasterises the glyphs with
FreeType using the settings Godot uses, and writes atlas pages (PNG) and a Luau module of
metrics for each combination.

`scene/text/Faces.luau` puts a font and a size together at run time, `scene/text/Shaped.luau`
sets text in them, and `Font`, `TextLine`, `TextParagraph` and `TextServer`
(`scene/Fonts.luau`, `scene/TextServer.luau`) offer that to scripts.

### Which fonts and sizes

- Every `RichTextLabel` in a scene, with its `theme_override_fonts`, `theme_override_font_sizes`
  and outline and shadow sizes. `usage.json` lists each node found and the font and size it
  resolved to.
- A label without a font override uses the project's default font: `gui/theme/custom_font` of
  `project.godot` if set, else the font built into Godot, at `gui/theme/default_font_size`
  (16 unless set). The built-in font is taken from Godot itself (`tools/godot_api.py` dumps
  it once and caches it), so that step needs Godot, and the Python package `brotli`, because
  Godot stores that font as WOFF2. Without either the build warns, and such labels show
  nothing.
- A font whose path a script holds is built at one size: a pixel font (every corner of its
  glyphs on one grid) at the size of its grid, another font at the default size.
- The sizes and rendering settings that scripts give a font, and fonts of a `Theme` resource or a
  `LabelSettings`, are not found by the scan. Name them in `godotblox.json`:

  ```json
  "fonts": {
    "use": [{"font": "res://ui/title.ttf", "sizes": [16, 32], "outlines": [4]},
            {"font": "res://ui/body.ttf", "sizes": [15, 22, 30],
             "antialiasing": 0, "hinting": 0, "subpixel_positioning": 0}],
    "extra": ["res://ui/title.ttf@32", "res://ui/body.tres@12"],
    "single_phase": ["res://ui/title.ttf@16"],
    "system_fallback": [[12, ["res://ui/body.ttf@9", "?res://ui/cjk.ttf@10"]],
                        [999, ["res://ui/cjk.ttf@35"]]]
  }
  ```

  An entry of `use` names a font (`"default"` for the project's default font), the sizes it is
  drawn at, the outline sizes, and the rendering settings a script gives it (`antialiasing`,
  `hinting`, `subpixel_positioning`, `force_autohinter`, `keep_rounding_remainders`,
  `disable_embedded_bitmaps`; without them the font's import settings hold). The runtime picks the
  atlas that has the settings the script's `FontFile` has. `extra` are further combinations to build. `single_phase` are combinations that a script only
  measures (`get_string_size`) and never draws: one subpixel position is enough for them.
- **A size without an atlas.** What text measures at such a size is still exact: it comes from
  the font's metrics in its own units (`units_<font>.luau`). Its picture is an atlas of another
  size, scaled. A pixel font at a whole multiple of its grid is drawn from the grid's atlas with
  every pixel repeated, which is what Godot draws, so a pixel font needs no `use` entry for its
  multiples. Any other size without an atlas is drawn from the nearest one, and the runtime warns
  once with what to add to `use`. The same holds for an outline that was not built.
- A game whose scripts choose fonts by rules of their own (a font per language, say) describes
  them in its hooks module: `font_uses(uses, defs, need)` gets the scanned nodes and the font
  definitions and calls `need(font key, size, outlines=(), user=None)` for each further
  combination.
- **System fallback.** When a font lacks a character, Godot asks the operating system for a
  font that has it. Roblox has no such fonts, so `system_fallback` names the game's own fonts
  that stand in: for a text size up to the first number of an entry, the listed combinations
  are tried in order. A leading `?` marks a combination that is built with only the characters
  the ones before it lack. Without the key, a missing character is drawn as `?`.
- Characters: printable ASCII, Latin-1 and Latin Extended-A, plus every other character that
  occurs in the game's scripts, scenes and resources (escaped ones included). Text that arrives
  at run time from elsewhere may need characters the atlases do not have.

### Rendering settings

Each font is rasterised with its own import settings (antialiasing, hinting, subpixel
positioning, embedded bitmaps, rounding remainders, oversampling), read from the `.import` file
of a font file or from the `FontFile` resource; the project settings under `gui/theme/` supply
what those leave to the default.

Monochrome (not antialiased) glyphs are sensitive to the FreeType version: Godot 4.5.1 uses
2.13.3 and a Python wheel may carry another, so curves and half-pixel ties can come out
differently. When Godot is available, `tools/assets_godot.py` therefore lets Godot rasterise
the monochrome glyphs, in a temporary headless project inside the output folder that holds
nothing but the font data. `--godot off` uses FreeType throughout. Where a `FontFile` resource
carries Godot's own glyph cache, the build compares its rasters with it and reports
differences.

### Lookup and fallback

Start with `fonts/index.luau`:

```lua
local entry = index.fonts["res://ui/body.tres"]
local name = entry.sizes[16]                   -- "body_16"
local pageUri = index.page_prefix .. index.modules[name].pages[1]
```

- `index.default` is the key of the project's default font (`godot://default_font` for the font
  built into Godot) and `index.default_size` its size.
- Sub-resources of scenes and resources are keyed `res://file::<sub-resource id>`.
- For a `FontVariation`, keep its `spacing` and follow `base`. A file entry has `chain` (its
  own fallback list, depth first), `empty_primary`, `sizes` and the ordered
  `system_fallback[size]`. Module names omit the `.luau` extension.
- Each module already holds the glyphs of its whole resource chain. When `glyphs[cp]` is absent,
  probe the listed stand-in modules **once, in order**, without following their own lists. A
  glyph that is present with page zero is a valid blank.

### Drawing and spacing

`glyphs[codepoint]` stores `{page, x, y, w, h, offset_x, offset_y, advance}` with optional keyed
fields `a` and `f`. Use Unicode code points, for example through `utf8.codes`. Page indices are
**one-based** into the module's `pages`. Source pixel coordinates are **zero-based**. White RGB
carries tintable coverage in alpha. A page is at most 1,024×1,024 with a transparent pixel
between rectangles. `antialiased` reports intermediate alpha anywhere on the face, strokes
included.

1. Apply any matching `ligatures` in the given longest-first order. Each pair maps a string to
   its output code point. For adjacent characters in a run, look up
   `kerning[left * 65536 + right]` for pairs in the Basic Multilingual Plane and add the amount
   to the **left** advance. The table covers the characters of the atlas. A missing pair means
   zero.
2. Slot 8 gives a rounded integer advance for simple layout. For accurate measurement start
   with `glyph.a or glyph[8]` and add kerning. For subpixel faces keep this fractional pen
   position. Otherwise round to the nearest integer with ties away from zero. If
   `keep_rounding_remainders` is true, add the previous rounding error before rounding and carry
   the new error forward. Reset before blanks and at new shaping runs. Narrow no-break space
   U+202F uses half the ordinary space width if the face lacks it.
3. Apply variation spacing to the primary face except at the final glyph. Non-zero space
   spacing takes precedence over glyph spacing on blanks. `f` identifies a later face of the
   chain by one-based index when present. For an empty primary (a font file with no data of its
   own, which draws everything from its fallbacks), visible glyphs come from the fallback and do
   not take the primary's spacing.
4. With integer positions, draw a non-zero page at `(pen_x + offset_x, baseline_y + offset_y)`.
   Y increases downwards. Outlines use `outlines[size][cp]` with the same first seven fields and
   no advance. For subpixel rendering, let `n` be the length of `subpixel_offsets`,
   `p = floor(pen_x * n + 0.5)`, `x0 = floor(p / n)` and `q = p % n`. Use the rectangle in
   `variants[outlineSize][q][cp]` if present, with 0 for the fill. Otherwise add
   `subpixel_offsets[q + 1]` to `x0` and use the base rectangle. Apply that rectangle's offsets
   at the resulting integer position. A missing offsets table means a single base raster.
5. `line_height = ascent + descent` in source pixels. The baseline is at the line top plus
   ascent. Add top and bottom spacing to the respective metrics on runs of the primary face. Use
   the largest ascent and descent actually needed on a line of mixed faces. Line and paragraph
   separation, alignment, wrapping, shadow offsets and scaling belong to the control
   (`scene/Text.luau`). For shadows, composite the shadow's stroke and fill at the configured
   offset, then the main stroke and fill at the pen.

See [Godot's text server](https://github.com/godotengine/godot/blob/4.5.1-stable/modules/text_server_adv/text_server_adv.cpp)
and `layout_line` / `render_previews` in `tools/assets_fonts.py`. The preview pictures under
`generated/assets/fonts/_preview/` show each module: white for glyphs of the requested font,
amber for stand-ins, red blocks for characters that nothing covers.

## Models

`tools/models.py` makes the runtime's modules of the files that Godot imports as scenes or
meshes (`.blend .glb .gltf .fbx .dae .obj`), of scenes and resources in Godot's binary format
(`.scn .res`), and of text resources (`.tres`) that store the surfaces of a mesh (Godot packs
them in a form of its own; `tools/tscn2lua.py` leaves these files to the model export).
`tools/build.py` runs it before everything else.

```
python tools/models.py --port <port>                 # the models that are new or changed
python tools/models.py --port <port> models/car.glb  # these, changed or not
python tools/models.py --port <port> --force         # all of them
```

The runtime reads none of these formats; Godot reads them at build time. The tool starts Godot
headless on the game's project with `tools/models_export.gd`, which loads each model as the game
does and saves it as a text scene or resource. So `load("res://models/car.glb")` gives the
runtime what Godot's importer made of the file under the project's import settings: the same
nodes, materials, skins, animations and collision shapes, and meshes with the arrays that
`Mesh.surface_get_arrays` returns in Godot (generated normals, tangents and second UVs
included). A model is always built from the file in the game's project; nothing is edited by
hand in between.

What is big in a model is not written as text but into files beside it:

- **Meshes.** Each `ArrayMesh` is saved without surfaces, with metadata `godotblox_mesh`:
  `{data, blend_shapes, surfaces = [{primitive, format, vertices, indices, aabb, name,
  material}]}`. Its arrays are in `<rel>.mesh<N>.bin`.
- **Pictures.** A texture that holds its own picture (what the importer makes of an image
  inside the model) becomes a texture of the path `res://<rel>.image<N>.png`, and the picture is
  that PNG file, uncompressed. To the game it is a file like the project's own images: the image
  build lists it (`Port.pictures`) and reads it (`Port.source`). Equal pictures of one model are
  one file.
- **Other long arrays.** A packed array of numbers, vectors or colours of 2 kB or more that a
  resource holds as a property (the faces of a `ConcavePolygonShape3D`, the vertices of an
  occluder) is saved empty, and the resource's metadata `godotblox_data` names its file:
  `{<property> = "<rel>.data<N>"}`.

| under `<port>/generated/` | is |
|---|---|
| `models/<rel>.tscn` or `.tres` | the model as Godot saved it |
| `models/<rel>.mesh<N>.bin` | the arrays of mesh N |
| `models/<rel>.image<N>.png` | picture N |
| `models/<rel>.data<N>.bin` | long array N |
| `models/<rel>.done.json` | `{kind, meshes, images, arrays, warnings}`, or `{error}` |
| `models/_stamps.json` | for each model, a hash of what it was exported from |
| `models/_seen.json` | sizes and times of the files this machine has hashed |
| `res/<rel>.luau` | the scene or resource, in `tscn2lua.py`'s format |

The formats of the `.bin` files are in `tools/models_export.gd`; `core/MeshData.luau` reads
them.

- **When Godot runs.** A model is exported again when the content of its file, of its `.import`
  file, of a file it names (the `mtllib` of an `.obj`, the buffers of a `.gltf`) or of
  `models_export.gd` changed. A build with nothing new does not start Godot, and neither does a
  build on another checkout that has the `models/` folder of an earlier one. A model whose
  textures alone changed needs no export: its materials name the image files.
- **What Godot needs.** The project's `.godot/imported` folder: open the project in the editor
  once, or run `godot --headless --import` in it. A `.blend` file is imported only on a machine
  that has Blender. Without Godot the tool says so and builds with the exports it has. The
  export reads Godot's import and not the file: a model that changed since Godot last imported
  it is reported as an error and keeps its earlier export until the project is imported again.
- **What starts.** Godot runs the export as it runs any script of the project, so the project's
  autoloads start. Its user data folder is a temporary one: nothing the game saved is read or
  written, and nothing in the project is written.
- **Reading.** The runtime creates each mesh with its surfaces described and reads the arrays
  of a mesh the first time one of them is asked for (`ArrayMesh._imported` in
  `scene/Mesh.luau`). A scene that only places a model never reads them. Other long arrays are
  read when their resource is loaded. Both come from `ResourceLoader.loadBlob`: a headless run
  reads the `.bin` files where they are (`Platform.loadBlob`); a resource
  whose blob the build has not got keeps an empty array and its metadata.
- **In a place.** `tools/blobs.py` compresses each file (zstd) into `generated/blobs/`, and
  `tools/place.py` puts them into the folder `Blobs`: StringValues of base64, a long one going on
  in the value's children. Every player downloads them all, so leave out what no script reads:
  `meshes.drawn` names the models whose meshes are only drawn, and `meshes.read` the materials of
  those among them that a script reads after all. Reading the arrays of a mesh that was left out
  is an error, in a headless run too.
- **Pictures that scripts read** (`Texture2D.get_image`, `Image.load`) go into the place the same
  way, as pixels, for Roblox gives a client the pixels of an image only after a wait and a server
  never. List them in `images.read` of `godotblox.json` (files, or folders ending in `/`). A script
  that reads another gets a warning that names it, waits on a client, and reads nothing on a server.
- Levels of detail and shadow meshes of an imported mesh are left out.

## Limits

- Complex-script shaping, language-specific OpenType substitutions, line breaking across
  scripts and the metrics of real system fonts are approximated: a character is one glyph.
- Text from right to left is not shaped.
- Compositing in the game, audio playback and the behaviour of uploaded assets can only be
  checked in Studio.
