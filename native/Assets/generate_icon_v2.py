#!/usr/bin/env python3
"""Render the revised SpeakOrally icon set without replacing the original assets."""

import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps


def squircle(bounds: tuple[int, int, int, int], exponent: float = 4.5) -> list[tuple[int, int]]:
    left, top, right, bottom = bounds
    cx, cy = (left + right) / 2, (top + bottom) / 2
    rx, ry = (right - left) / 2, (bottom - top) / 2
    points = []
    for index in range(512):
        theta = 2 * math.pi * index / 512
        cosine, sine = math.cos(theta), math.sin(theta)
        x = cx + rx * math.copysign(abs(cosine) ** (2 / exponent), cosine)
        y = cy + ry * math.copysign(abs(sine) ** (2 / exponent), sine)
        points.append((round(x), round(y)))
    return points


def draw_master() -> Image.Image:
    scale = 2
    size = 1024 * scale
    canvas = Image.new("RGBA", (size, size))
    tile = tuple(value * scale for value in (75, 66, 949, 940))

    shadow_mask = Image.new("L", (size, size))
    shadow_points = [(x, y + 13 * scale) for x, y in squircle(tile)]
    ImageDraw.Draw(shadow_mask).polygon(shadow_points, fill=72)
    shadow_mask = shadow_mask.filter(ImageFilter.GaussianBlur(17 * scale))
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow.putalpha(shadow_mask)
    canvas.alpha_composite(shadow)

    tile_mask = Image.new("L", (size, size))
    points = squircle(tile)
    ImageDraw.Draw(tile_mask).polygon(points, fill=255)
    ramp = Image.linear_gradient("L").resize((1, size)).resize((size, size))
    tile_image = ImageOps.colorize(ramp, black="#34373a", white="#14171a").convert("RGBA")
    tile_image.putalpha(tile_mask)
    canvas.alpha_composite(tile_image)

    edge = Image.new("RGBA", (size, size))
    ImageDraw.Draw(edge).line(points + [points[0]], fill=(255, 255, 255, 22), width=2 * scale, joint="curve")
    canvas.alpha_composite(edge)

    # A speech shape with an asymmetric four-beat voice signature.
    # The oversized negative-space beats stay distinct at Dock icon sizes.
    mark = ImageDraw.Draw(canvas)
    ivory = (244, 243, 237, 255)
    bubble = tuple(value * scale for value in (248, 310, 776, 648))
    mark.rounded_rectangle(bubble, radius=160 * scale, fill=ivory)
    mark.polygon([(value * scale, y * scale) for value, y in ((350, 606), (326, 735), (493, 646))], fill=ivory)
    dark = (33, 36, 39, 255)
    accent = (220, 114, 96, 255)
    for x, height, color in ((388, 96, dark), (470, 158, dark), (552, 204, accent), (634, 118, dark)):
        half = height * scale / 2
        center_x, center_y = x * scale, 478 * scale
        width = 42 * scale
        mark.rounded_rectangle((center_x - width / 2, center_y - half, center_x + width / 2, center_y + half),
                               radius=width / 2, fill=color)
    return canvas.resize((1024, 1024), Image.Resampling.LANCZOS)


def preview(master: Image.Image, path: Path) -> None:
    sheet = Image.new("RGBA", (860, 400), (245, 245, 243, 255))
    draw = ImageDraw.Draw(sheet)
    draw.rounded_rectangle((34, 34, 410, 365), radius=22, fill=(231, 232, 230, 255))
    draw.rounded_rectangle((450, 34, 826, 365), radius=22, fill=(43, 45, 49, 255))
    for origin in (34, 450):
        for x, size in ((50, 192), (250, 80), (275, 40)):
            icon = master.resize((size, size), Image.Resampling.LANCZOS)
            sheet.alpha_composite(icon, (origin + x, 90 if size == 192 else (112 if size == 80 else 242)))
    font = ImageFont.load_default(size=18)
    draw.text((67, 320), "Light background", font=font, fill=(65, 65, 65, 255))
    draw.text((483, 320), "Dark background", font=font, fill=(220, 220, 220, 255))
    sheet.convert("RGB").save(path, format="PNG")


def main() -> None:
    directory = Path(__file__).resolve().parent
    output = directory / "AppIconV2.iconset"
    output.mkdir(parents=True, exist_ok=True)
    master = draw_master()
    for base, multiplier in ((16, 1), (16, 2), (32, 1), (32, 2), (128, 1),
                             (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)):
        pixels = base * multiplier
        suffix = "@2x" if multiplier == 2 else ""
        master.resize((pixels, pixels), Image.Resampling.LANCZOS).save(
            output / f"icon_{base}x{base}{suffix}.png", format="PNG"
        )
    preview(master, directory / "AppIconV2-preview.png")
    print(f"Generated icon set: {output}")


if __name__ == "__main__":
    main()
