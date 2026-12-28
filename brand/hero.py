"""Puts the Arcana name and colors around the devices in the README's images, from the ones before the new name:
python3 brand/hero.py <hero.jpg> <ipad-pair.jpg>"""
import io
import subprocess, sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = Path(__file__).parent
W, H, S = 2000, 1000, 4
INK, AMBER, CREAM = (3, 41, 38), (232, 161, 71), (255, 246, 228)

def svg(name, height, color=None):
    data = (HERE / name).read_text()
    png = subprocess.run(["rsvg-convert", "-h", str(height)], input=data.encode(), capture_output=True, check=True).stdout
    image = Image.open(io.BytesIO(png)).convert("RGBA")
    if color:
        flat = Image.new("RGBA", image.size, color + (255,)); flat.putalpha(image.getchannel("A")); image = flat
    return image

def font(size, weight):
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    f.set_variation_by_axes([{"Width": 100, "Optical Size": 28, "GRAD": 400, "Weight": weight}.get(a["name"].decode() if isinstance(a["name"], bytes) else a["name"], a["default"]) for a in f.get_variation_axes()])
    return f

def rename(image, x0, y0, x1, y1, size):
    """The iPad's status bar names the app: fades the old name out between the rows above and below it, writes the new."""
    for x in range(x0, x1):
        top, bottom = image.getpixel((x, y0 - 1)), image.getpixel((x, y1))
        for y in range(y0, y1):
            t = (y - y0 + 1) / (y1 - y0 + 1)
            image.putpixel((x, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    ImageDraw.Draw(image).text((x0 + 2, (y0 + y1) / 2), "Arcana", font=font(size, 650), fill=(245, 245, 245), anchor="lm")

pair = Image.open(sys.argv[2]).convert("RGB")
for x in (233, 1198):
    rename(pair, x, 96, x + 74, 113, 13)
pair.save(HERE.parent / "docs/images/ipad-pair.jpg", quality=92)

old = Image.open(sys.argv[1]).convert("RGB")
assert old.size == (W, H)
rename(old, 903, 481, 943, 491, 7)

mask = Image.new("L", (W * S, H * S), 0)
m = ImageDraw.Draw(mask)
def box(x0, y0, x1, y1, r): m.rounded_rectangle([v * S for v in (x0, y0, x1, y1)], r * S, fill=255)
box(1076, 74, 1979, 590, 18); box(1500, 585, 1555, 632, 0); box(1362, 629, 1700, 643, 7)
box(817, 463, 1279, 1100, 38); box(1618, 416, 1928, 1200, 68)
mask = mask.resize((W, H), Image.LANCZOS)

page = Image.new("RGB", (W, H), INK)
glow = Image.new("L", (W, H), 0)
ImageDraw.Draw(glow).ellipse((1050, -250, 2350, 900), fill=90)
page.paste(Image.new("RGB", (W, H), AMBER), mask=glow.filter(ImageFilter.GaussianBlur(220)))
shadow = Image.new("L", (W, H), 0); shadow.paste(mask, (0, 14))
page.paste(Image.new("RGB", (W, H), (0, 14, 12)), mask=shadow.filter(ImageFilter.GaussianBlur(26)).point(lambda v: v * 6 // 10))
page.paste(old, mask=mask)

mark = svg("arcana-mark.svg", 210); page.paste(mark, (84, 190), mark)
word = svg("arcana-wordmark.svg", 132, CREAM); page.paste(word, (84, 452), word)
t = ImageDraw.Draw(page)
t.text((86, 655), "Your movies and shows, beautifully.", font=font(39, 600), fill=CREAM, anchor="lm")
t.text((86, 718), "Browse · Get · Watch · Download", font=font(34, 400), fill=(160, 178, 170), anchor="lm")
x = 86
for label in ("iPhone", "iPad", "Mac", "Apple TV"):
    f = font(28, 600); w = t.textlength(label, font=f) + 42
    t.rounded_rectangle((x, 774, x + w, 826), 26, fill=(12, 58, 54), outline=(52, 98, 92))
    t.text((x + w / 2, 800), label, font=f, fill=CREAM, anchor="mm"); x += w + 14
page.save(HERE.parent / "docs/images/hero.jpg", quality=92)
