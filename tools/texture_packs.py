"""Record the TexturePack of each picture that is on a model, so that a place need not make them.

    python tools/texture_packs.py [--port DIR] --map MAP.json [--limit N]

Roblox draws a SurfaceAppearance from a TexturePack, an asset that Studio makes of its maps and
uploads as the user signed in to it. The place holds its id in a property that scripts do not see.
An appearance without one gets a new upload each time the place is opened in Studio, all at once,
which Roblox refuses for thousands of pictures (429); a published place may show none then.

So this makes the appearances of the pictures in the asset map (cloud_assets.py) in Studio, a few
at a time, waits for their packs and writes the ids to texture-packs.json beside the map:
{id of the uploaded picture: id of its pack}. How the alpha of a picture is used is part of a pack, so a
picture that is not opaque has a second one, "<id> holes", with which its transparent places are open; in
the first the colour of the part shows there. tools/place.py puts them into the place. Studio has
to be open in Edit mode, with a place whose contents do not matter: nothing of this is left in it.

A picture whose pack is recorded is skipped, so the work can be stopped and run again.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
import studio_bridge as bridge  # noqa: E402
from fsutil import write_text  # noqa: E402

# Pictures sent to Studio in one call, and the seconds in which their packs are awaited.
BATCH, PATIENCE = 60, 60
# What the name of an appearance ends with whose picture has open places (src/roblox/World.luau knows it too).
HOLES = " holes"
# Seconds to wait after a batch without any pack, doubled each time, and how many such batches end the run.
RATE_WAIT, REFUSALS = 60, 5

MAKE = """
local HttpService = game:GetService("HttpService")
local Serialization = game:GetService("SerializationService")
local pictures = HttpService:JSONDecode(%s)
-- An instance as Studio saves it, unpacked: chunks of LZ4, in which what was there before is only referred to.
local function unpacked(chunk, size)
	local out, at, to = buffer.create(size), 0, 0
	local function length(n)
		if n == 15 then
			repeat
				local more = buffer.readu8(chunk, at)
				at += 1
				n += more
			until more < 255
		end
		return n
	end
	while at < buffer.len(chunk) do
		local token = buffer.readu8(chunk, at)
		at += 1
		local plain = length(token // 16)
		buffer.copy(out, to, chunk, at, plain)
		at += plain
		to += plain
		if at >= buffer.len(chunk) then
			break
		end
		local back = buffer.readu16(chunk, at)
		at += 2
		for _ = 1, length(token %% 16) + 4 do
			buffer.writeu8(out, to, buffer.readu8(out, to - back))
			to += 1
		end
	end
	return out
end
local HEAD, CHUNK = 32, 16
local function packOf(skin)
	local held = Serialization:SerializeInstancesAsync({ skin })
	local at = HEAD
	while at < buffer.len(held) do
		local small, size = buffer.readu32(held, at + 4), buffer.readu32(held, at + 8)
		local data = buffer.create(if small > 0 then small else size)
		buffer.copy(data, 0, held, at + CHUNK, buffer.len(data))
		at += CHUNK + buffer.len(data)
		assert(small < 4 or buffer.readu32(data, 0) ~= 0xFD2FB528, "a chunk of Zstandard, not LZ4")
		local text = buffer.tostring(if small > 0 then unpacked(data, size) else data)
		if string.find(text, "TexturePackContent", 1, true) then
			return string.match(text, "rbxassetid://(%%d+)")
		end
	end
	return nil
end
local folder = Instance.new("Folder")
folder.Name = "TexturePacks"
local waiting, packs = {}, {}
for _, picture in pictures do
	local skin = Instance.new("SurfaceAppearance")
	skin.ColorMapContent = Content.fromUri("rbxassetid://" .. string.match(picture, "%%d+"))
	if string.find(picture, " ", 1, true) then
		skin.AlphaMode = Enum.AlphaMode.Transparency
	end
	skin.Parent = folder
	waiting[picture] = skin
end
folder.Parent = game:GetService("ServerStorage")
local last = os.clock() + %d
while next(waiting) and os.clock() < last do
	task.wait(1)
	for picture, skin in waiting do
		local pack = packOf(skin)
		if pack then
			packs[picture] = pack
			waiting[picture] = nil
		end
	end
end
folder:Destroy()
return HttpService:JSONEncode(packs)
"""


def packs_path(assets: Path) -> Path:
    """Where the packs of an asset map are recorded."""
    return Path(assets).with_name("texture-packs.json")


def read_packs(assets: Path) -> dict[str, str]:
    path = packs_path(assets)
    packs = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}
    if not all(key.removesuffix(HOLES).isdecimal() and isinstance(pack, str) and pack.isdecimal() for key, pack in packs.items()):
        raise ValueError(f"{path} must hold ids of pictures with the ids of their packs")
    return packs


def pictures_on_models(port: project.Port, ids: dict) -> list[str]:
    """The uploaded pictures that the place has SurfaceAppearances for, as the packs are named."""
    surfaces = json.loads((port.assets / "surfaces.json").read_text(encoding="utf-8"))
    held = {ids.get(file) for entry in surfaces.values() for file in entry["files"] if isinstance(ids.get(file), str)}
    holed = {ids.get(file) for entry in surfaces.values() if entry.get("holes") for file in entry["files"]
             if isinstance(ids.get(file), str)}
    held = sorted(held - {""}, key=int)
    return held + [picture + HOLES for picture in held if picture in holed]


def make(pictures: list[str]) -> dict[str, str]:
    """The packs that Studio got for these pictures within PATIENCE."""
    code = MAKE % ("[==[" + json.dumps(pictures) + "]==]", PATIENCE)
    result = bridge.call("execute_luau", {"code": code, "datamodel_type": "Edit"}, timeout=PATIENCE * 3)
    text = bridge.text_of(result)
    if result.get("error") or result.get("result", {}).get("isError"):
        raise RuntimeError(text)
    return dict(json.loads(text) or {})


def record(assets: Path, wanted: list[str], make=make, wait=time.sleep) -> int:
    """Records the packs of the wanted pictures. -> how many are still without one."""
    packs = read_packs(assets)
    left = [picture for picture in wanted if picture not in packs]
    refusals = 0
    while left and refusals < REFUSALS:
        batch, rest = left[:BATCH], left[BATCH:]
        made = make(batch)
        # (those that got none are tried again last)
        left = rest + [picture for picture in batch if picture not in made]
        if made:
            refusals = 0
            packs.update(made)
            write_text(packs_path(assets), json.dumps(dict(sorted(packs.items(), key=lambda item: (int(item[0].split()[0]), item[0]))), indent=0) + "\n")
        else:
            refusals += 1
        print(f"  {len(made)} of {len(batch)} packs made; {len(left)} pictures to go", flush=True)
        if not made and left and refusals < REFUSALS:
            wait(RATE_WAIT * 2 ** (refusals - 1))
    return len(left)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--map", type=Path, required=True, help="the asset map (see cloud_assets.py)")
    ap.add_argument("--limit", type=int, help="record at most so many")
    args = ap.parse_args(argv)
    ids = json.loads(args.map.read_text(encoding="utf-8"))
    recorded = read_packs(args.map)
    wanted = [picture for picture in pictures_on_models(project.load(args.port), ids) if picture not in recorded]
    left = record(args.map, wanted[:args.limit])
    print(f"{left} pictures are without a pack")
    return 1 if left else 0


if __name__ == "__main__":
    sys.exit(main())
