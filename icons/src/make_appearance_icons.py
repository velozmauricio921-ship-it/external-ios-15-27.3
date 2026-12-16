# Builds the dark and tinted Home Screen icons from icons/AppIcon1024.png.
# Run: python3 icons/src/make_appearance_icons.py (needs Pillow).
import os
from PIL import Image, ImageEnhance, ImageOps

HERE = os.path.dirname(os.path.abspath(__file__))
ICONS = os.path.dirname(HERE)
SIZE = (1024, 1024)


def compact(image):
    return image.quantize(
        colors=256,
        method=Image.Quantize.FASTOCTREE,
        dither=Image.Dither.FLOYDSTEINBERG,
    ).convert("RGB")


source = Image.open(os.path.join(HERE, "BAIJ-STORE-original.png")).convert("RGB")
if source.size != SIZE:
    source = source.resize(SIZE, Image.Resampling.LANCZOS)

compact(source).save(os.path.join(ICONS, "AppIcon1024.png"), optimize=True)
compact(ImageEnhance.Brightness(source).enhance(0.72)).save(
    os.path.join(ICONS, "AppIcon1024-dark.png"), optimize=True)
compact(ImageOps.grayscale(source).convert("RGB")).save(
    os.path.join(ICONS, "AppIcon1024-tinted.png"), optimize=True)

