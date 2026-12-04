"""Turn frames.bin from the preview tool into PNGs, close to what the Metal shader draws."""
import struct, sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter

src, prefix = sys.argv[1], sys.argv[2]
CW, CH = 8, 16
font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 13)
raw = open(src, "rb").read()
o, n = 0, 0
while o < len(raw):
    cols, rows = struct.unpack_from("<ii", raw, o); o += 8
    cells = raw[o:o + cols * rows * 4]; o += cols * rows * 4
    glow = raw[o:o + cols * rows * 4]; o += cols * rows * 4
    W, H = cols * CW, rows * CH
    # background gradient
    img = Image.new("RGB", (W, H))
    px = img.load()
    for y in range(H):
        t = min(max(y / H / 0.9, 0), 1); t = t * t * (3 - 2 * t)
        c = [a + (b - a) * t for a, b in zip((0.016, 0.026, 0.050), (0.004, 0.006, 0.012))]
        for x in range(0, W):
            px[x, y] = tuple(int(v * 255) for v in c)
    g = Image.frombytes("RGBA", (cols, rows), glow).convert("RGB").resize((W, H), Image.BILINEAR)
    g = g.point(lambda v: int(v * 0.34))
    img = Image.eval(Image.merge("RGB", [Image.eval(a, lambda v: v) for a in img.split()]), lambda v: v)
    from PIL import ImageChops
    img = ImageChops.add(img, g)
    d = ImageDraw.Draw(img)
    for r in range(rows):
        for c in range(cols):
            i = (r * cols + c) * 4
            gi = cells[i + 3]
            if gi:
                d.text((c * CW, r * CH + 1), chr(gi + 32), font=font, fill=(cells[i], cells[i + 1], cells[i + 2]))
    img.save(f"{prefix}{n}.png"); n += 1
    print(f"{prefix}{n-1}.png")
