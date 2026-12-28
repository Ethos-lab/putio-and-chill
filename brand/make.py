#!/usr/bin/env python3
"""Arcana's artwork: the hand of cards ("the draw") and the wordmark, written to every place that needs them.

    python3 brand/make.py        (needs rsvg-convert: brew install librsvg)

Writes the SVGs in this folder, the app icons, the Apple TV icon layers and the Top Shelf images. The wordmark's outline
is wordmark-path.txt (traced from the approved artwork); the cards are the numbers below, in the artwork's own units.
"""
import json, pathlib, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
HERE = ROOT / "brand"
INK, AMBER, CREAM, CARD, TEAL, BROWN = "#032926", "#E8A147", "#FFF6E4", "#F5EAD8", "#17846F", "#984D1B"
WORD = (HERE / "wordmark-path.txt").read_text().strip()
WORD_BOX = (13.2, 14.7, 407.5, 84.7)          # x, y, width, height of the letters
MARK_BOX = (79.3, 106.9, 332.8, 231.4)        # of the three cards with the gap around the middle one
CX, CY, CW, CH, CR, GAP = 245.7, 213.2, 117.2, 188.5, 14.3, 11.9
DX, DY, TILT = 76.3, 18.3, 27


def rect(grow, fill):
    return (f'<rect x="{CX - CW / 2 - grow}" y="{CY - CH / 2 - grow}" width="{CW + 2 * grow}" height="{CH + 2 * grow}" '
            f'rx="{CR + grow}" fill="{fill}"/>')


def sides(left, right):
    side = lambda s, fill: f'<g transform="translate({s * DX} {DY}) rotate({s * TILT} {CX} {CY})">{rect(0, fill)}</g>'
    return side(-1, left) + side(1, right)


def middle(card, play, gap):
    # The gap is the background's color, so it also covers the side cards when the layers shift on Apple TV.
    x, y, w, h, r = 211.2, 166.3, 86.2, 93.9, 5.9
    triangle = (f'<path d="M{x + r} {y + r * 1.62} L{x + w - r * 2.1} {y + h / 2} L{x + r} {y + h - r * 1.62} Z" fill="{play}" '
                f'stroke="{play}" stroke-width="{2 * r}" stroke-linejoin="round"/>')
    return rect(GAP, gap) + rect(0, card) + triangle


def place(art, box, x, y, height):
    """`art` scaled to `height` with its box's center at x, y."""
    s = height / box[3]
    return f'<g transform="translate({x} {y}) scale({s}) translate({-(box[0] + box[2] / 2)} {-(box[1] + box[3] / 2)})">{art}</g>'


def word(fill):
    return f'<path transform="translate(.5 .5)" fill="{fill}" d="{WORD}"/>'


def svg(w, h, body, background=None):
    fill = f'<rect width="{w}" height="{h}" fill="{background}"/>' if background else ""
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">{fill}{body}</svg>\n'


def png(path, source, scale=1, opaque=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["rsvg-convert", "-z", str(scale), "-o", str(path)], input=source.encode(), check=True)
    if opaque:  # App Store icons can't have an alpha channel.
        from PIL import Image
        Image.open(path).convert("RGB").save(path, optimize=True)


def contents(path, value):
    path.mkdir(parents=True, exist_ok=True)
    (path / "Contents.json").write_text(json.dumps(value | {"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")


ICON_CARDS = sides(TEAL, AMBER) + middle(CARD, AMBER, INK)

# The files to hand to someone: icon, logo on amber, wordmark.
icon = svg(1024, 1024, place(ICON_CARDS, MARK_BOX, 512, 520, 512), INK)
(HERE / "arcana-icon.svg").write_text(icon)
(HERE / "arcana-mark.svg").write_text(svg(340, 238, place(ICON_CARDS, MARK_BOX, 170, 119, 231.4)))
logo = place(sides(BROWN, CREAM) + middle(INK, CREAM, AMBER), MARK_BOX, 245, 215, 231) + place(word(INK), WORD_BOX, 700, 215, 100)
(HERE / "arcana-logo.svg").write_text(svg(980, 430, logo, AMBER))
x, y, w, h = WORD_BOX
letters = svg(round(w + 4), round(h + 4), f'<g transform="translate({2 - x} {2 - y})">{word("#000000")}</g>')
(HERE / "arcana-wordmark.svg").write_text(letters)

png(ROOT / "App/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png", icon, opaque=True)

# The wordmark in the apps: a template image, so each screen colors it.
shared = ROOT / "App/SharedUI/Brand.xcassets"
contents(shared, {})
contents(shared / "Wordmark.imageset", {"images": [{"filename": "wordmark.svg", "idiom": "universal"}],
         "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}})
(shared / "Wordmark.imageset/wordmark.svg").write_text(letters)

# Apple TV: background, side cards and middle card are separate layers, so the hand fans a little as the icon tilts.
tv = ROOT / "App/tvOS/Assets.xcassets/App Icon & Top Shelf Image.brandassets"
for stack, w, h, scales in (("App Icon", 400, 240, (1, 2)), ("App Icon - App Store", 1280, 768, (1,))):
    at = lambda art: place(art, MARK_BOX, w / 2, h * .51, h * .6)
    layers = {"Front": (at(middle(CARD, AMBER, INK)), None), "Middle": (at(sides(TEAL, AMBER)), None), "Back": ("", INK)}
    contents(tv / f"{stack}.imagestack", {"layers": [{"filename": f"{name}.imagestacklayer"} for name in layers]})
    for name, (art, background) in layers.items():
        layer = tv / f"{stack}.imagestack/{name}.imagestacklayer"
        contents(layer, {})
        contents(layer / "Content.imageset", {"images": [
            {"filename": f"{name.lower()}@{s}x.png", "idiom": "tv", "scale": f"{s}x"} for s in scales]})
        for s in scales:
            png(layer / f"Content.imageset/{name.lower()}@{s}x.png", svg(w, h, art, background), s, opaque=background is not None)

for name, w in (("Top Shelf Image", 1920), ("Top Shelf Image Wide", 2320)):
    art = (place(sides(BROWN, CREAM) + middle(INK, CREAM, AMBER), MARK_BOX, w / 2 - 406, 360, 330)
           + place(word(INK), WORD_BOX, w / 2 + 282, 360, 150))
    for s in (1, 2):
        png(tv / f"{name}.imageset/shelf@{s}x.png", svg(w, 720, art, AMBER), s, opaque=True)
print("done")
