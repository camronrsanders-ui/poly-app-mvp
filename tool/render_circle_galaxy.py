"""Regenerate the two original My Circle backgrounds (requires Pillow/numpy).

The backdrop is decorative only: the fixed seed has no relation to account data.
Run from the repository root: python tool/render_circle_galaxy.py
"""
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

W, H = 800, 1440
rng = np.random.default_rng(746)
y, x = np.mgrid[0:H, 0:W].astype(np.float32)
x /= W
y /= H


def field(columns, rows):
    grid = rng.random((rows, columns), dtype=np.float32)
    return np.asarray(Image.fromarray(grid).resize((W, H), Image.Resampling.BICUBIC))


# A diagonal, warped dust lane, with smaller clouds layered into it.
wide = field(7, 11)
fine = .57 * field(17, 31) + .28 * field(35, 65) + .15 * field(81, 140)
ridge = y - (.27 + .45 * x + .09 * np.sin(4.5 * x) + .1 * (wide - .5))
veil = np.exp(-((ridge - .015) / .151) ** 2)
ribbon = np.exp(-((ridge + .014 * np.sin(x * 15)) / .097) ** 2)
dust_lane = np.exp(-((ridge + .03 + .04 * (fine - .5)) / .031) ** 2)
frame = np.clip((y - .14) / .18, 0, 1) * np.clip((.88 - y) / .19, 0, 1)
cloud = np.clip(.8 * wide + .8 * fine - .16, 0, 1)
azure = frame * (.40 * veil + .36 * ribbon) * cloud * (1 - .40 * dust_lane)
purple = frame * np.exp(-((ridge + .105) / .083) ** 2) * cloud * (.52 + .48*x)
rose = frame * np.exp(-((ridge - .065) / .050) ** 2) * cloud * (.75 - .6*x)
halo = np.exp(-(((x - .49) / .39) ** 2 + ((y - .50) / .20) ** 2)) * frame
grain = rng.normal(0, .55, (H, W))


def paint(light):
    base = np.array([248, 248, 253] if light else [7, 10, 24], dtype=float)
    az = np.array([-78, -56, -4] if light else [35, 71, 132], dtype=float)
    pu = np.array([-32, -65, -8] if light else [89, 45, 127], dtype=float)
    ro = np.array([-14, -43, -14] if light else [82, 37, 61], dtype=float)
    rgb = (
        base + azure[..., None] * az + purple[..., None] * pu
        + rose[..., None] * ro + halo[..., None] * ([0, 1, 2] if light else [2, 6, 15])
        + grain[..., None]
    )
    image = Image.fromarray(np.uint8(np.clip(rgb, 0, 255)))
    draw = ImageDraw.Draw(image, "RGBA")
    stars = np.random.default_rng(401)
    for i in range(1260):
        sx = stars.uniform(.011, .99)
        sy = stars.uniform(.03, .91) if i < 235 else stars.normal(.27 + .45*sx + .09*np.sin(4.5*sx), .103)
        dx, dy = int(sx * W), int(sy * H)
        if dy < 46 or dy >= H * .88:
            continue
        weight = min(1, max(.09, (sy - .11) / .22), max(.1, (.89 - sy) / .20))
        tone = ((59, 78, 138) if light else (190, 216, 255)) if i % 4 else (
            (106, 73, 147) if light else (243, 202, 248)
        )
        large = i < 235 and i % 19 == 0 and weight > .7
        if large:
            for radius, opacity in [(8, 7), (5, 12), (3, 25), (2, 70)]:
                draw.ellipse((dx-radius,dy-radius,dx+radius,dy+radius), fill=(*tone,opacity))
        alpha = stars.integers(50, 159) if i < 235 else stars.integers(20, 107)
        ink = (*tone, int(alpha * weight * (.65 if light else 1)))
        if i < 235 and i % 3 != 0:
            draw.ellipse((dx, dy, dx + 1, dy + 1), fill=ink)
        else:
            draw.point((dx, dy), fill=ink)
    name = "light" if light else "dark"
    image.save(Path(f"assets/circle/galaxy_{name}.webp"), "WEBP", quality=86, method=6)


paint(False)
paint(True)
