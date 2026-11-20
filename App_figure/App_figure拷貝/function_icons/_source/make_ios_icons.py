import json, os, sys
import numpy as np
from PIL import Image, ImageFilter

src, out = sys.argv[1], sys.argv[2]
BG = np.array([63, 58, 57], float)
OR = np.array([243, 152, 0], float)

im = np.asarray(Image.open(src).convert("RGB"), float)
# orange coverage per pixel: projection of (px - BG) onto (OR - BG)
d = OR - BG
cov = np.clip(((im - BG) @ d) / (d @ d), 0, 1)
# reject grey frame pixels (low saturation)
sat = im.max(2) - im.min(2)
cov[sat < 40] = 0
ys, xs = np.nonzero(cov > 0.05)
cov = cov[ys.min():ys.max() + 1, xs.min():xs.max() + 1]

# upscale mask to master resolution and sharpen edges
M = 1024
logo_w = int(M * 0.72)
h, w = cov.shape
scale = logo_w / max(w, h)
mask = Image.fromarray((cov * 255).astype(np.uint8)).resize(
    (round(w * scale), round(h * scale)), Image.LANCZOS)
mask = mask.filter(ImageFilter.GaussianBlur(scale * 0.55))
m = np.asarray(mask, float) / 255
m = np.clip((m - 0.6) * 10 + 0.5, 0, 1)          # steep edge for crisp shapes
m = m * m * (3 - 2 * m)                           # smoothstep anti-alias
mask = Image.fromarray((m * 255).astype(np.uint8))

master = Image.new("RGB", (M, M), tuple(BG.astype(int)))
orange = Image.new("RGB", mask.size, tuple(OR.astype(int)))
master.paste(orange, ((M - mask.width) // 2, (M - mask.height) // 2), mask)

os.makedirs(out, exist_ok=True)
appiconset = os.path.join(out, "AppIcon.appiconset")
os.makedirs(appiconset, exist_ok=True)

# (idiom, point size, scale)
specs = [
    ("iphone", 20, 2), ("iphone", 20, 3), ("iphone", 29, 2), ("iphone", 29, 3),
    ("iphone", 38, 2), ("iphone", 38, 3), ("iphone", 40, 2), ("iphone", 40, 3),
    ("iphone", 60, 2), ("iphone", 60, 3), ("iphone", 64, 2), ("iphone", 64, 3),
    ("iphone", 68, 2), ("ipad", 76, 2), ("ipad", 83.5, 2),
    ("ios-marketing", 1024, 1),
]
images = []
written = set()
for idiom, pt, sc in specs:
    px = round(pt * sc)
    name = f"Icon-{px}.png"
    if name not in written:
        master.resize((px, px), Image.LANCZOS).save(os.path.join(appiconset, name))
        written.add(name)
    ptstr = f"{pt:g}"
    images.append({"filename": name, "idiom": idiom,
                   "scale": f"{sc}x", "size": f"{ptstr}x{ptstr}"})
# modern Xcode (14+) single-size entry is the 1024 one; keep legacy sizes too
with open(os.path.join(appiconset, "Contents.json"), "w") as f:
    json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)

master.save(os.path.join(out, "AppIcon-1024.png"))
print("sizes:", sorted(int(n[5:-4]) for n in written))



