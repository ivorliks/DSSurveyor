"""Data Surpass function icon set for the iPhone app.
Glyphs are drawn on a 48x48 grid; {c} = ink colour, {a} = accent fill (ink at low opacity)."""
import json, math, os, sys
import resvg_py
from PIL import Image, ImageDraw

OUT = sys.argv[1]
ORANGE, DARK = "#F39800", "#3F3A39"


def gear(cx, cy, r_out, r_in, n):
    pts = []
    for i in range(n):
        a0 = 2 * math.pi * i / n
        step = 2 * math.pi / n
        for frac, r in ((0.0, r_in), (0.12, r_out), (0.38, r_out), (0.5, r_in)):
            a = a0 + frac * step
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
        a = a0 + step
        pts.append((cx + r_in * math.cos(a), cy + r_in * math.sin(a)))
    return "M" + " L".join(f"{x:.2f} {y:.2f}" for x, y in pts) + " Z"


def sq(x, y, s=5):
    return f'<rect x="{x - s / 2}" y="{y - s / 2}" width="{s}" height="{s}" fill="{{c}}" stroke="none"/>'


G = {
    # --- survey / CAD functions ---
    "point": '<circle cx="24" cy="24" r="12"/><path d="M24 4V14M24 34V44M4 24H14M34 24H44"/>'
             '<circle cx="24" cy="24" r="4" fill="{c}" stroke="none"/>',
    "measure": '<path d="M24 22V44"/><path d="M12 22a12 9 0 0 1 24 0z" fill="{a}"/>'
               '<path d="M16 9a11 11 0 0 1 16 0M12 4.5a17 17 0 0 1 24 0"/>',
    "station_setup": '<rect x="15" y="6" width="18" height="7" rx="2" fill="{a}"/>'
                     '<path d="M24 13L11 44M24 13V44M24 13L37 44M15.5 32H32.5"/>',
    "stakeout": '<path d="M24 4V22M17 15L24 22L31 15"/><ellipse cx="24" cy="35" rx="18" ry="8"/>'
                '<ellipse cx="24" cy="35" rx="6" ry="2.6" fill="{c}" stroke="none"/>',
    "area": '<path d="M8 15L30 6L42 26L27 42L6 34Z" fill="{a}"/>'
            + sq(8, 15) + sq(30, 6) + sq(42, 26) + sq(27, 42) + sq(6, 34),
    "contour": '<g transform="rotate(-20 24 24)"><ellipse cx="24" cy="24" rx="20" ry="14"/>'
               '<ellipse cx="25" cy="24" rx="12" ry="8"/>'
               '<ellipse cx="26" cy="24" rx="4.5" ry="3" fill="{c}" stroke="none"/></g>',
    "inverse": '<path d="M9 39L39 9" stroke-dasharray="4 5"/><path d="M9 39H39V9" stroke-width="1.6" stroke-dasharray="2 3"/>'
               + sq(9, 39, 7) + sq(39, 9, 7),
    "label_point": '<path d="M6 22L21 7a3 3 0 0 1 2-1H39a3 3 0 0 1 3 3V25a3 3 0 0 1-1 2L26 42a3 3 0 0 1-4 0L6 26a3 3 0 0 1 0-4Z" fill="{a}"/>'
                   '<circle cx="34" cy="14" r="3"/>',
    "profile": '<path d="M5 5V43H44" stroke-width="2"/>'
               '<path d="M10 34L17 24L24 29L31 14L38 20L43 12" fill="none"/>'
               '<path d="M10 34L17 24L24 29L31 14L38 20L43 12V43H10Z" fill="{a}" stroke="none"/>',
    "coordinate": '<circle cx="24" cy="24" r="19"/><ellipse cx="24" cy="24" rx="8" ry="19"/>'
                  '<path d="M5 24H43M8 14H40M8 34H40" stroke-width="2"/>',
    "ref_line": '<path d="M7 40L41 8"/><path d="M30 35L21.5 26" stroke-dasharray="3 3.5" stroke-width="2"/>'
                + sq(7, 40, 7) + sq(41, 8, 7) + '<circle cx="31" cy="36" r="4" fill="{c}" stroke="none"/>',
    "road": '<path d="M5 44L18 5M43 44L30 5"/><path d="M24 44V38M24 31V26M24 20V16M24 11V8" stroke-width="2.4"/>',
    "map": '<path d="M4 11L16 6L32 12L44 7V37L32 42L16 36L4 41Z" fill="{a}"/><path d="M16 6V36M32 12V42"/>',
    # --- GNSS / connection ---
    "satellite": '<g transform="rotate(-45 24 24)"><rect x="18" y="17" width="12" height="14" rx="2" fill="{a}"/>'
                 '<rect x="2" y="19" width="12" height="10" rx="1"/><rect x="34" y="19" width="12" height="10" rx="1"/>'
                 '<path d="M14 24H18M30 24H34M24 31V36"/></g>'
                 '<path d="M8 31a10 10 0 0 0 9 9M5 36a16 16 0 0 0 7 7" stroke-width="2.4"/>',
    "receiver": '<path d="M7 29a17 15 0 0 1 34 0z" fill="{a}"/><rect x="5" y="29" width="38" height="8" rx="3"/>'
                '<path d="M24 37V44M16 44H32"/><circle cx="24" cy="21" r="2.5" fill="{c}" stroke="none"/>',
    "ntrip": '<path d="M24 20L16 44M24 20L32 44M18.5 36H29.5"/><circle cx="24" cy="18" r="3.2" fill="{c}" stroke="none"/>'
             '<path d="M19 13A7 7 0 0 0 19 23M29 13A7 7 0 0 1 29 23M14.8 8.8A13 13 0 0 0 14.8 27.2M33.2 8.8A13 13 0 0 1 33.2 27.2"/>',
    "signal": '<rect x="6" y="32" width="6" height="10" rx="1" fill="{c}" stroke="none"/>'
              '<rect x="16" y="24" width="6" height="18" rx="1" fill="{c}" stroke="none"/>'
              '<rect x="26" y="15" width="6" height="27" rx="1" fill="{c}" stroke="none"/>'
              '<rect x="36" y="6" width="6" height="36" rx="1" fill="{a}"/>',
    "bluetooth": '<path d="M14 16L34 32L24 41V7L34 16L14 32"/>',
    "connect": '<g transform="rotate(-45 24 24)"><rect x="3" y="16" width="24" height="16" rx="8"/>'
               '<rect x="21" y="16" width="24" height="16" rx="8"/></g>',
    "disconnect": '<g transform="rotate(-45 24 24)"><path d="M17 16H11a8 8 0 0 0 0 16H17M31 16H37a8 8 0 0 1 0 16H31"/></g>'
                  '<path d="M20 8L22 14M28 40L26 34M8 22L14 23M40 26L34 25" stroke-width="2.2"/>',
    "serial_port": '<path d="M5 14H43L38 34H10Z" fill="{a}"/>'
                   + "".join(f'<circle cx="{x}" cy="21" r="1.8" fill="{{c}}" stroke="none"/>' for x in (13, 18.5, 24, 29.5, 35))
                   + "".join(f'<circle cx="{x}" cy="27.5" r="1.8" fill="{{c}}" stroke="none"/>' for x in (16, 21.5, 27, 32))
                   + '<path d="M24 34V44"/>',
    # --- data / files ---
    "file": '<path d="M4 13a3 3 0 0 1 3-3H18l4 5H41a3 3 0 0 1 3 3V37a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3Z" fill="{a}"/>',
    "data_logger": '<path d="M9 4H29L37 12V44H9Z"/><path d="M29 4V12H37"/><path d="M15 20H31M15 27H31M15 34H23" stroke-width="2.4"/>'
                   '<circle cx="36" cy="37" r="7.5" fill="{a}"/><circle cx="36" cy="37" r="3.2" fill="{c}" stroke="none"/>',
    "download": '<path d="M24 5V29M14 19L24 29L34 19"/><path d="M6 30V41H42V30"/>',
    "upgrade": '<circle cx="24" cy="24" r="19" fill="{a}"/><path d="M24 34V14M15 23L24 14L33 23"/>',
    "converter": '<path d="M40 22A16 16 0 0 0 10 16"/><path d="M9 8V16H17"/>'
                 '<path d="M8 26A16 16 0 0 0 38 32"/><path d="M39 40V32H31"/>',
    "processing": f'<path d="{gear(19, 29, 15, 11, 8)}" fill="{{a}}"/><circle cx="19" cy="29" r="4.5"/>'
                  f'<path d="{gear(36, 12, 9.5, 6.8, 6)}"/><circle cx="36" cy="12" r="2.6"/>',
    # --- system ---
    "settings": f'<path d="{gear(24, 24, 20, 15, 8)}" fill="{{a}}"/><circle cx="24" cy="24" r="6"/>',
    "units": '<rect x="4" y="29" width="40" height="13" rx="2" fill="{a}"/>'
             '<path d="M11 29V35M17 29V33M23 29V35M29 29V33M35 29V35" stroke-width="2"/>'
             '<path d="M42 22H8L30 6"/><path d="M20 22A12 12 0 0 0 17.7 14.9" stroke-width="2"/>',
    "level": '<rect x="3" y="15" width="42" height="18" rx="9" fill="{a}"/><path d="M17 15V33M31 15V33" stroke-width="2"/>'
             '<circle cx="24" cy="24" r="4.5" fill="{c}" stroke="none"/>',
    "planner": '<rect x="5" y="9" width="38" height="34" rx="4"/><path d="M5 18H43M15 5V13M33 5V13"/>'
               + "".join(f'<rect x="{x}" y="{y}" width="5" height="5" rx="1" fill="{{c}}" stroke="none"/>'
                         for x, y in ((11, 24), (21.5, 24), (32, 24), (11, 33), (21.5, 33))),
    "warning": '<path d="M24 5L45 41H3Z" fill="{a}"/><path d="M24 17V29"/><circle cx="24" cy="35" r="2.2" fill="{c}" stroke="none"/>',
    "info": '<circle cx="24" cy="24" r="19" fill="{a}"/><path d="M24 21V34"/><circle cx="24" cy="14.5" r="2.4" fill="{c}" stroke="none"/>',
}


def svg_glyph(name, color, bg="none", accent_op=0.3, size=48):
    # {a} = light accent fill: ink colour at reduced fill opacity
    body = G[name].replace("{a}", f'{color}" fill-opacity="{accent_op}').replace("{c}", color)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 48 48">'
            f'<g fill="none" stroke="{color}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round">{body}</g></svg>')


def svg_tile(name, size=64):
    g = svg_glyph(name, ORANGE, bg=DARK)
    inner = g[g.index("<g "):g.rindex("</svg>")]
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 64 64">'
            f'<rect width="64" height="64" rx="14" fill="{DARK}"/>'
            f'<g transform="translate(13 13) scale(0.791667)">{inner}</g></svg>')


def render(svg, px):
    import io
    data = bytes(resvg_py.svg_to_bytes(svg_string=svg, width=px, height=px))
    return Image.open(io.BytesIO(data)).convert("RGBA")


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    mode = "wb" if isinstance(data, bytes) else "w"
    with open(path, mode, **({} if mode == "wb" else {"encoding": "utf-8"})) as f:
        f.write(data)


def imageset(dirpath, files, props=None):
    images = [{"filename": f, "idiom": "universal", **({"scale": s} if s else {})} for f, s in files]
    j = {"images": images, "info": {"author": "xcode", "version": 1}}
    if props:
        j["properties"] = props
    write(os.path.join(dirpath, "Contents.json"), json.dumps(j, indent=2))


xc = os.path.join(OUT, "FunctionIcons.xcassets")
write(os.path.join(xc, "Contents.json"), json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2))
tiles = []
for name in G:
    tile, glyph_o, glyph_t = svg_tile(name), svg_glyph(name, ORANGE), svg_glyph(name, "#000000")
    write(f"{OUT}/svg/tile/{name}.svg", tile)
    write(f"{OUT}/svg/glyph/{name}.svg", glyph_o)
    # PNG: tiles at 60pt, glyphs at 30pt (@1x/@2x/@3x)
    for s in (1, 2, 3):
        sfx = "" if s == 1 else f"@{s}x"
        render(tile, 60 * s).save(f"{OUT}/png/tile/{name}{sfx}.png") if os.makedirs(f"{OUT}/png/tile", exist_ok=True) is None else None
        render(glyph_o, 30 * s).save(f"{OUT}/png/glyph/{name}{sfx}.png") if os.makedirs(f"{OUT}/png/glyph", exist_ok=True) is None else None
    # Xcode: tile = PNG 1x/2x/3x; glyph = single vector SVG, template (tints with app colour)
    d = os.path.join(xc, f"tile_{name}.imageset")
    os.makedirs(d, exist_ok=True)
    for s in (1, 2, 3):
        render(tile, 60 * s).save(os.path.join(d, f"tile_{name}@{s}x.png"))
    imageset(d, [(f"tile_{name}@{s}x.png", f"{s}x") for s in (1, 2, 3)])
    d = os.path.join(xc, f"icon_{name}.imageset")
    write(os.path.join(d, f"icon_{name}.svg"), glyph_t)
    imageset(d, [(f"icon_{name}.svg", None)],
             {"preserves-vector-representation": True, "template-rendering-intent": "template"})
    tiles.append((name, render(tile, 120), render(glyph_o, 60)))

# overview sheet
cols, cw, ch = 6, 190, 240
rows = (len(tiles) + cols - 1) // cols
sheet = Image.new("RGB", (cols * cw, rows * ch), (246, 244, 242))
dr = ImageDraw.Draw(sheet)
for i, (n, t, g) in enumerate(tiles):
    x, y = (i % cols) * cw, (i // cols) * ch
    sheet.paste(t, (x + 35, y + 14), t)
    sheet.paste(g, (x + 65, y + 142), g)
    dr.text((x + cw // 2, y + 218), n, fill=(60, 58, 57), anchor="mm")
sheet.save(os.path.join(OUT, "overview.png"))
print(len(tiles), "icons")
