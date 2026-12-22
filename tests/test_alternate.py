"""Exercise the model exporter's optional mesh and local transform metadata."""
import json
import sys
import tempfile
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS))
import godot_api


def test_alternate():
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        (root / "project.godot").write_text("config_version=5\n")
        (root / "sign.tscn").write_text("""[gd_scene format=3]

[sub_resource type="BoxMesh" id="original"]

[sub_resource type="SphereMesh" id="alternate"]

[node name="Sign" type="MeshInstance3D"]
mesh = SubResource("original")
metadata/roblox_mesh = SubResource("alternate")
metadata/roblox_transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 2, 3, 4)

[node name="Unchanged" type="MeshInstance3D" parent="."]
mesh = SubResource("original")
""")
        jobs = root / "jobs.json"
        jobs.write_text(json.dumps({"models": ["sign.tscn"], "out": root.as_posix()}))
        result = godot_api.run_godot(godot_api.find_godot(), root,
            ["-s", str(TOOLS / "models_export.gd"), "--", str(jobs)], timeout=30, home=root / "home")
        assert result.returncode == 0, result.stderr
        scene = (root / "sign.tscn.tscn").read_text()
        assert "roblox_" not in scene and "2, 3, 4)" in scene, scene
        assert 'type="SphereMesh"' in scene and 'type="BoxMesh"' in scene, scene


if __name__ == "__main__":
    test_alternate()
