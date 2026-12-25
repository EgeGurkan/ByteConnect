"""Draws the Byte Connect icon and writes every size the client needs. Run: python assets/make_icons.py"""
import re
from pathlib import Path
from PIL import Image, ImageDraw

HERE = Path(__file__).parent
CLIENT = HERE.parent / "client"
S = 1024
TOP, BOTTOM = (40, 140, 255), (0, 90, 214)
TRAY = (16, 20, 24, 32, 40, 48, 64)
WHITE, BLUE = (255, 255, 255, 255), (0, 104, 230, 255)


def glyph(scale=1.0, hole=BLUE):
    """A screen with the two arrows of a connection. Few and thick shapes, so it is readable at 16 pixels."""
    im = Image.new("RGBA", (S, S))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((150, 200, 874, 690), 80, fill=WHITE)
    d.rounded_rectangle((450, 680, 574, 790), 10, fill=WHITE)
    d.rounded_rectangle((310, 770, 714, 850), 40, fill=WHITE)
    d.rectangle((290, 335, 640, 395), fill=hole)
    d.polygon([(620, 270), (745, 365), (620, 460)], fill=hole)
    d.rectangle((384, 495, 734, 555), fill=hole)
    d.polygon([(404, 430), (279, 525), (404, 620)], fill=hole)
    if scale != 1.0:
        n = round(S * scale)
        big = im.resize((n, n), Image.LANCZOS)
        im = Image.new("RGBA", (S, S))
        o = (S - n) // 2
        if o >= 0:
            im.alpha_composite(big, (o, o))
        else:
            im = big.crop((-o, -o, -o + S, -o + S))
    return im


def background():
    g = Image.new("RGBA", (S, S))
    d = ImageDraw.Draw(g)
    for y in range(S):
        d.line((0, y, S, y), fill=tuple(round(a + (b - a) * y / S) for a, b in zip(TOP, BOTTOM)) + (255,))
    return g


def masked(shape):
    m = Image.new("L", (S, S))
    d = ImageDraw.Draw(m)
    d.ellipse((0, 0, S - 1, S - 1), fill=255) if shape == "round" else d.rounded_rectangle((0, 0, S - 1, S - 1), 220, fill=255)
    im = background()
    im.alpha_composite(glyph(0.8 if shape == "round" else 0.92))
    im.putalpha(m)
    return im


def tray(size):
    """The notification area shows 16 to 32 pixels, too few for arrows. Two plain lines on a screen,
    and every edge of them on a whole pixel."""
    k = 8
    n = size * k
    px = lambda v: round(v * size / 16) * k
    im = background().resize((n, n), Image.LANCZOS)
    d = ImageDraw.Draw(im)
    box = lambda x0, y0, x1, y1, r, c: d.rounded_rectangle((px(x0), px(y0), px(x1) - 1, px(y1) - 1), r * k, fill=c)
    box(2, 2, 14, 12, size / 16, WHITE)
    line = px(6) - px(4)
    for y in (4, 8):
        d.rectangle((px(4), px(y), px(12) - 1, px(y) + line - 1), fill=BLUE)
    box(5, 13, 11, 14, 0, WHITE)
    m = Image.new("L", (n, n))
    ImageDraw.Draw(m).rounded_rectangle((0, 0, n - 1, n - 1), n * 0.2, fill=255)
    im.putalpha(m)
    return im.resize((size, size), Image.BOX)


def save(im, path, size):
    path.parent.mkdir(parents=True, exist_ok=True)
    im.resize((size, size), Image.LANCZOS).save(path)


def main():
    icon, round_icon = masked("square"), masked("round")
    save(icon, HERE / "icon.png", 512)
    save(icon, CLIENT / "flutter/assets/icon.png", 256)
    res = CLIENT / "res"
    save(icon, res / "icon.png", 1024)
    save(icon, res / "mac-icon.png", 1024)
    for name, size in (("32x32", 32), ("64x64", 64), ("128x128", 128), ("128x128@2x", 256)):
        save(icon, res / f"{name}.png", size)

    frames = [icon.resize((s, s), Image.LANCZOS) for s in (256, 128, 64, 48, 32, 24, 20, 16)]
    for s in TRAY:
        tray(s).save(res / f"tray-{s}.png")
    for p in (res / "icon.ico", CLIENT / "flutter/windows/runner/resources/app_icon.ico"):
        frames[0].save(p, format="ICO", sizes=[f.size for f in frames], append_images=frames[1:])

    android = CLIENT / "flutter/android/app/src/main/res"
    for dpi, k in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2), ("xxhdpi", 3), ("xxxhdpi", 4)):
        d = android / f"mipmap-{dpi}"
        save(icon, d / "ic_launcher.png", round(48 * k))
        save(round_icon, d / "ic_launcher_round.png", round(48 * k))
        save(glyph(0.6), d / "ic_launcher_foreground.png", round(108 * k))
        # The status bar of Android uses only the shape, so the arrows are holes.
        save(glyph(1.2, (0, 0, 0, 0)), d / "ic_stat_logo.png", round(24 * k))
    xml = android / "values/ic_launcher_background.xml"
    xml.write_text(re.sub(r"#[0-9a-fA-F]{6}", "#0A73F0", xml.read_text("utf-8")), "utf-8")


if __name__ == "__main__":
    main()
