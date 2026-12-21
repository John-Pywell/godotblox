"""The build hooks of the test port: a picture that no file of the project has."""


def draw_pictures(save):
    from PIL import Image
    save("drawn/dot.png", Image.new("RGB", (8, 8), (10, 200, 30)))
