"""Pictures of the 3D world whose coarser sizes or whole have no visible pixel (tools/assets_surfaces.py, tools/place.py)."""
import base64
import json
import re
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace

TOOLS = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS))
from PIL import Image
import assets_surfaces
import place
import texture_packs


class Copier:
    def __init__(self, *_):
        pass

    def copy(self, *_):
        pass

    def report(self):
        pass


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())


def table_of(folder, pictures):
    """What the build notes for {name: picture} that a scene has on surfaces."""
    for name, picture in pictures.items():
        picture.save(folder / name)
    size = {f"res://{name}": {"w": p.width, "h": p.height} for name, p in pictures.items()}
    write(folder / "gen/images.json", json.dumps(size))
    port = SimpleNamespace(config={"surfaces": {"also": list(pictures)}}, models=folder / "none", dir=folder,
                           source=lambda rel: folder / rel)
    assets = SimpleNamespace(PORT=port, GEN=folder / "gen", HEADER="-- %s\n", game_files=lambda: [],
                             DevCopier=Copier, write_if_changed=write, dump_json=json.dumps, lua_str=json.dumps)
    assets_surfaces.run(SimpleNamespace(), assets)
    return json.loads((folder / "gen/surfaces.json").read_text())


def test_thin_lines_stay():
    line = Image.new("RGBA", (32, 32), (0, 0, 0, 0))
    line.paste((255, 0, 0, 255), (0, 0, 32, 1))  # no block has its middle here
    with tempfile.TemporaryDirectory() as folder:
        table = table_of(Path(folder), {"line.png": line, "empty.png": Image.new("RGBA", (32, 32))})
        files = table["res://line.png"]["files"]
        assert len(files) == 4 and set(files) == {"line.png"}, files
        assert len(set(table["res://empty.png"]["files"])) == 4, table["res://empty.png"]
        table = table_of(Path(folder), {"line.png": line, "wall.png": Image.new("RGBA", (32, 32), (9, 9, 9, 255))})
        assert table["res://line.png"]["holes"] and "holes" not in table["res://wall.png"], table


def test_long_paths_get_short_names():
    wall = Image.new("RGBA", (32, 32), (9, 9, 9, 255))
    long = "\u0416" * 46 + ".png"  # (96 bytes, 50 letters)
    with tempfile.TemporaryDirectory() as folder:
        table = table_of(Path(folder), {long: wall, "wall.png": wall})
        first = table[f"res://{long}"]["files"][0]
        assert table["res://wall.png"]["files"][0] == "wall.png", table
        assert first.startswith("_surfaces/") and Image.open(Path(folder) / "gen" / first).size == (32, 32), first


def test_empty_pictures_have_no_appearance():
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        write(folder / "meshes.json", json.dumps({"meshes": {}, "studs_per_metre": 1, "bones": {}}))
        write(folder / "surfaces.json", json.dumps({"res://a.png": {"files": ["a.png", "clear.png"]},
                                                    "res://b.png": {"files": ["b.png", "clear.png"], "holes": True}}))
        write(folder / "map.json", json.dumps({"a.png": "12", "b.png": "13", "clear.png": {"transparent": True}}))
        write(folder / "texture-packs.json", json.dumps({"12": "34", "13": "35", "13 holes": "36"}))
        root = place.Node("Folder", "root")
        assert place.add_models(root, SimpleNamespace(assets=folder, content="x"), folder / "map.json")
        nodes = root.children[1].children
        assert [node.name for node in nodes] == ["a.png", "b.png", "b.png holes"], nodes
        for node, pack in zip(nodes, (34, 35, 36)):
            assert f'name="TexturePackContent"><uri>rbxassetid://{pack}<' in node.props, node.props
            data = base64.b64decode(re.search(r'"AttributesSerialize">([^<]+)<', node.props)[1])
            uri = f"rbxassetid://{pack}".encode()
            assert data == b"\1\0\0\0\4\0\0\0Pack\2" + bytes([len(uri), 0, 0, 0]) + uri, data
            assert ("AlphaMode" in node.props) == (pack == 36), node.props
        port = SimpleNamespace(assets=folder)
        assert texture_packs.pictures_on_models(port, json.loads((folder / "map.json").read_text())) == ["12", "13", "13 holes"]


def test_packs_are_recorded():
    with tempfile.TemporaryDirectory() as folder:
        assets = Path(folder) / "map.json"
        write(Path(folder) / "texture-packs.json", json.dumps({"1": "101"}))
        asked, waits = [], []

        def studio(pictures):  # (refuses the first call, and picture 3 once more)
            asked.append(pictures)
            return {p: "10" + p for p in pictures if len(asked) > 1 and (p != "3" or len(asked) > 2)}

        assert texture_packs.record(assets, ["1", "2", "3"], studio, waits.append) == 0
        assert asked == [["2", "3"], ["2", "3"], ["3"]] and waits == [texture_packs.RATE_WAIT], (asked, waits)
        assert texture_packs.read_packs(assets) == {"1": "101", "2": "102", "3": "103"}
        asked.clear()
        assert texture_packs.record(assets, ["4"], lambda pictures: asked.append(pictures) or {}, waits.append) == 1
        assert len(asked) == texture_packs.REFUSALS


if __name__ == "__main__":
    test_thin_lines_stay()
    test_long_paths_get_short_names()
    test_empty_pictures_have_no_appearance()
    test_packs_are_recorded()
    print("test_surfaces: passed")
