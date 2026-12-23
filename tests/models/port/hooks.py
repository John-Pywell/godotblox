"""The build hooks of the test port: a picture that no file of the project has, and what a
shader does to a surface."""


def draw_pictures(save):
    from PIL import Image
    save("drawn/dot.png", Image.new("RGB", (8, 8), (10, 200, 30)))
    half = Image.new("RGBA", (8, 8))
    half.paste((255, 51, 0, 255), (0, 0, 8, 4))
    save("drawn/half.png", half)


def shape_surface(material, arrays):
    """As if a shader moved the picture on the tower's stones by half."""
    return {**arrays, 4: arrays[4] + 0.5} if 'resource_name = "Stone"' in material else None
