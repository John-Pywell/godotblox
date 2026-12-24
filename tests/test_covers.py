"""Which triangles the others cover (tools/assets_meshes.py, "see_through")."""
import sys
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS))
import numpy as np
import assets_meshes


def quad(a, b, c, d):
    """Two triangles, clockwise seen from their front."""
    return [[a, b, c], [a, c, d]]


def box(size):
    """A closed box round the origin, seen from outside."""
    faces = []
    for axis in range(3):
        for side in (-1, 1):
            corners = []
            for u, v in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                at = np.zeros(3)
                at[axis], at[(axis + 1) % 3], at[(axis + 2) % 3] = side * size, u * size, v * size
                corners.append(at)
            faces += quad(*(corners[::-1] if side > 0 else corners))
    return faces


def test_covers():
    plate = quad(*(np.array(p, float) for p in ((-0.4, -0.4, 0), (-0.4, 0.4, 0), (0.4, 0.4, 0), (0.4, -0.4, 0))))
    alone = assets_meshes.covers_of(np.array(box(1.0)))
    assert (alone < 0.01).all(), alone
    inside = assets_meshes.covers_of(np.array(box(1.0) + plate))
    assert (inside[:12] < 0.01).all() and (inside[12:] > 0.99).all(), inside


if __name__ == "__main__":
    test_covers()
    print("test_covers: passed")
