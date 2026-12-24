"""The build hooks of the test port: a picture that no file of the project has, and what a
shader does to a surface."""


def draw_pictures(save):
    from PIL import Image
    save("drawn/dot.png", Image.new("RGB", (8, 8), (10, 200, 30)))
    half = Image.new("RGBA", (8, 8))
    half.paste((255, 51, 0, 255), (0, 0, 8, 4))
    save("drawn/half.png", half)
    save("drawn/plain.png", Image.new("RGB", (64, 64), (90, 90, 90)))
    lettered = Image.new("RGB", (64, 64), (90, 90, 90))
    lettered.paste((255, 255, 255), (20, 0, 22, 64))  # (a stroke that the middles of blocks of 8 miss)
    save("drawn/lettered.png", lettered)


def shape_surface(material, arrays):
    """As if a shader moved the picture on the tower's stones by half."""
    return {**arrays, 4: arrays[4] + 0.5} if 'resource_name = "Stone"' in material else None
