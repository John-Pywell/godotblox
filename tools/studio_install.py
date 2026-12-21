"""Put a built game into the place that is open in Studio, such as an experience of your own.

    python tools/studio_install.py [--port DIR] [--clear]

Studio must be in Edit mode. What an earlier install put there is replaced; everything else in the
place stays, except that --clear takes out what Studio's Baseplate template comes with (its ground,
its spawn point and its Lighting effects), which would show in the game. The place is neither
saved nor published. The assets are the development copies in Studio's content folder, which
players of a published place don't have (tools/cloud_assets.py).
"""
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
import studio_bridge as bridge  # noqa: E402
from assets import find_content_dir  # noqa: E402

MARK = "godotblox"  # the attribute of what an install put into the place
FILE = "_place.rbxmx"
INSIDE = ("StarterPlayerScripts", "StarterCharacterScripts")  # always there: what they hold goes into them
TEMPLATE = {"Workspace": ["Baseplate", "SpawnLocation"],
            "Lighting": ["Sky", "SunRays", "Atmosphere", "Bloom", "DepthOfField"]}

INSTALL = """
local MARK = %s
local function clear(service)
	for _, child in service:GetChildren() do
		if child:GetAttribute(MARK) then child:Destroy() end
	end
end
local loaded = game:GetObjects(%s)[1]
local count = 0
for _, held in loaded:GetChildren() do
	local service = game:FindFirstChildWhichIsA(held.Name, true) or game:GetService(held.Name)
	clear(service)
	for _, child in held:GetChildren() do
		child:SetAttribute(MARK, true)
		child.Parent = service
		count += 1
	end
end
loaded:Destroy()
local failed = {}
local function set(service, name, value)
	local ok, why = pcall(function() game:GetService(service)[name] = value end)
	if not ok then table.insert(failed, service .. "." .. name .. ": " .. why) end
end
%s
for service, names in game:GetService("HttpService"):JSONDecode(%s) do
	for _, name in names do
		local child = game:GetService(service):FindFirstChild(name)
		if child and not child:GetAttribute(MARK) then child:Destroy() end
	end
end
-- (the undo history would keep every install in memory)
game:GetService("ChangeHistoryService"):ResetWaypoints()
return `installed {count} instances into {game.Name}` .. (if #failed > 0 then "\\nnot set: " .. table.concat(failed, "; ") else "")
"""


def split(place: Path):
    """(a model with a folder for every service, Luau that sets the services' own properties)."""
    root = ET.Element("roblox", version="4")
    top = ET.SubElement(root, "Item", {"class": "Folder", "referent": "Install"})
    ET.SubElement(ET.SubElement(top, "Properties"), "string", name="Name").text = "Install"
    sets = []

    def service(item):
        name = item.get("class")
        held = ET.SubElement(top, "Item", {"class": "Folder", "referent": "Install" + name})
        ET.SubElement(ET.SubElement(held, "Properties"), "string", name="Name").text = name
        for prop in item.find("Properties"):
            key = prop.get("name")
            if prop.tag in ("bool", "token", "float") and key != "Name":
                sets.append(f"set({json.dumps(name)}, {json.dumps(key)}, {prop.text})")
        for child in item.findall("Item"):
            if child.get("class") in INSIDE:
                service(child)
            else:
                held.append(child)

    for item in ET.parse(place).getroot().findall("Item"):
        service(item)
    return root, "\n".join(sets)


def main(argv=None) -> int:
    port, rest = project.split_argv(sys.argv[1:] if argv is None else argv)
    if set(rest) - {"--clear"}:
        print(__doc__)
        return 2
    port = project.load(port)
    model, sets = split(port.build / f"{port.name}.rbxlx")
    file = find_content_dir() / port.content / FILE
    ET.ElementTree(model).write(file, encoding="utf-8")
    try:
        bridge.show(bridge.call("execute_luau", {"datamodel_type": "Edit", "code": INSTALL % (
            json.dumps(MARK), json.dumps(f"rbxasset://{port.content}/{FILE}"), sets,
            json.dumps(json.dumps(TEMPLATE if "--clear" in rest else {})))}, timeout=100))
    finally:
        file.unlink()
    return 0


if __name__ == "__main__":
    sys.exit(main())
