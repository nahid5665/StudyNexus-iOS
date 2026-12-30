"""Render the StudyNexus iOS app icon from the upstream BrandMark path geometry.

The Android launcher PNG is the same three SVG paths drawn at 2x on a 1024 canvas
(brand-mark source coordinate space -> pixel = 2 * coordinate).
"""
from PIL import Image, ImageDraw
import math
import os

SIZE = 1024
SUPERSAMPLE = 4

BG = "#161615"      # Warm Carbon canvas
INK = "#ECEAE4"     # Warm Carbon textPrimary
SLASH = "#DF7443"   # Warm Carbon accent

PATHS = {
    "top": "M 356 124 H 188 A 80 80 0 0 0 188 284 H 246 L 190 228 H 188 A 24 24 0 0 1 188 180 H 356 Z",
    "slash": "M 206 228 H 250 L 306 284 H 262 Z",
    "bottom": "M 266 228 H 324 A 80 80 0 0 1 324 388 H 156 V 332 H 324 A 24 24 0 0 0 324 284 H 322 Z",
}


def tokenize(path):
    tokens = []
    num = ""
    cmd = None
    i = 0
    while i < len(path):
        ch = path[i]
        if ch.isalpha():
            if num:
                tokens.append(float(num)); num = ""
            tokens.append(ch)
            cmd = ch
        elif ch in " ,":
            if num:
                tokens.append(float(num)); num = ""
        elif ch == "-":
            if num:
                tokens.append(float(num)); num = ""
            num = "-"
        else:
            num += ch
        i += 1
    if num:
        tokens.append(float(num))
    return tokens


def arc_points(x1, y1, rx, ry, phi_deg, large_arc, sweep, x2, y2, steps=48):
    """SVG endpoint arc -> list of points (circular arcs only here, but generic)."""
    phi = math.radians(phi_deg)
    cosphi, sinphi = math.cos(phi), math.sin(phi)
    dx, dy = (x1 - x2) / 2.0, (y1 - y2) / 2.0
    x1p = cosphi * dx + sinphi * dy
    y1p = -sinphi * dx + cosphi * dy
    rx, ry = abs(rx), abs(ry)
    lam = (x1p ** 2) / (rx ** 2) + (y1p ** 2) / (ry ** 2)
    if lam > 1:
        rx *= math.sqrt(lam); ry *= math.sqrt(lam)
    num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    factor = math.sqrt(max(0.0, num / den)) if den != 0 else 0.0
    if large_arc == sweep:
        factor = -factor
    cxp = factor * (rx * y1p / ry)
    cyp = factor * (-ry * x1p / rx)
    cx = cosphi * cxp - sinphi * cyp + (x1 + x2) / 2.0
    cy = sinphi * cxp + cosphi * cyp + (y1 + y2) / 2.0

    def angle(ux, uy, vx, vy):
        dot = ux * vx + uy * vy
        mag = math.hypot(ux, uy) * math.hypot(vx, vy)
        a = math.acos(max(-1.0, min(1.0, dot / mag))) if mag else 0.0
        if ux * vy - uy * vx < 0:
            a = -a
        return a

    theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    dtheta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if not sweep and dtheta > 0:
        dtheta -= 2 * math.pi
    elif sweep and dtheta < 0:
        dtheta += 2 * math.pi
    pts = []
    for k in range(1, steps + 1):
        t = theta1 + dtheta * k / steps
        xp = rx * math.cos(t)
        yp = ry * math.sin(t)
        pts.append((cosphi * xp - sinphi * yp + cx, sinphi * xp + cosphi * yp + cy))
    return pts


def flatten(path):
    toks = tokenize(path)
    i = 0
    cmd = None
    cur = (0.0, 0.0)
    start = None
    subpaths = []
    pts = []
    def flush():
        nonlocal pts
        if pts:
            subpaths.append(pts)
            pts = []
    while i < len(toks):
        t = toks[i]
        if isinstance(t, str):
            cmd = t; i += 1
            if cmd == "Z":
                flush(); cur = start
                continue
        if cmd == "M":
            flush()
            cur = (toks[i], toks[i + 1]); i += 2
            start = cur
            pts = [cur]
            cmd = "L"
        elif cmd == "L":
            cur = (toks[i], toks[i + 1]); i += 2
            pts.append(cur)
        elif cmd == "H":
            cur = (toks[i], cur[1]); i += 1
            pts.append(cur)
        elif cmd == "V":
            cur = (cur[0], toks[i]); i += 1
            pts.append(cur)
        elif cmd == "A":
            rx, ry, rot, large, sweep, x, y = toks[i:i + 7]; i += 7
            pts.extend(arc_points(cur[0], cur[1], rx, ry, rot, int(large), int(sweep), x, y))
            cur = (x, y)
        else:
            raise ValueError("unsupported cmd %r" % cmd)
    flush()
    return subpaths


def draw_path(draw, path, color, scale, offset=(0, 0), ss=1):
    for poly in flatten(path):
        pts = [((x * scale + offset[0]) * ss, (y * scale + offset[1]) * ss) for x, y in poly]
        if len(pts) >= 3:
            draw.polygon(pts, fill=color)


def main():
    scale = 2.0  # brand source coordinates -> 1024 px, identical framing to the Android launcher PNG
    ss = SUPERSAMPLE
    img = Image.new("RGB", (SIZE * ss, SIZE * ss), BG)
    d = ImageDraw.Draw(img)
    draw_path(d, PATHS["top"], INK, scale, ss=ss)
    draw_path(d, PATHS["bottom"], INK, scale, ss=ss)
    draw_path(d, PATHS["slash"], SLASH, scale, ss=ss)
    img = img.resize((SIZE, SIZE), Image.LANCZOS)
    out = os.path.join(os.path.dirname(__file__), "..", "StudyNexus", "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
    out = os.path.abspath(out)
    img.save(out, "PNG", optimize=True)
    print("wrote", out, img.size)


if __name__ == "__main__":
    main()
