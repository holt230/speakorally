#!/usr/bin/env python3
"""Draw the SpeakOrally macOS icon set. Requires Pillow for regeneration only."""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageOps


def draw_master() -> Image.Image:
    scale = 2
    size = 1024 * scale
    canvas = Image.new("RGBA", (size, size))

    # Keep a little transparent space around the rounded tile, as macOS icons do.
    tile = (80 * scale, 70 * scale, 944 * scale, 934 * scale)
    corner = 210 * scale
    shadow_mask = Image.new("L", (size, size))
    shadow_draw = ImageDraw.Draw(shadow_mask)
    shadow_draw.rounded_rectangle((tile[0], tile[1] + 18 * scale, tile[2], tile[3] + 18 * scale),
                                  radius=corner, fill=75)
    shadow_mask = shadow_mask.filter(ImageFilter.GaussianBlur(19 * scale))
    shadow = Image.new("RGBA", (size, size), (31, 29, 83, 0))
    shadow.putalpha(shadow_mask)
    canvas.alpha_composite(shadow)

    tile_mask = Image.new("L", (size, size))
    ImageDraw.Draw(tile_mask).rounded_rectangle(tile, radius=corner, fill=255)
    ramp = Image.linear_gradient("L").resize((1, size)).resize((size, size))
    gradient = ImageOps.colorize(ramp, black="#7973f0", white="#4547bd").convert("RGBA")
    gradient.putalpha(tile_mask)
    canvas.alpha_composite(gradient)

    # Seven rounded bars echo the waveform symbol already used in the app.
    draw = ImageDraw.Draw(canvas)
    bar_width = 37 * scale
    step = 62 * scale
    center_x = 512 * scale
    center_y = 502 * scale
    heights = (112, 194, 286, 390, 286, 194, 112)
    for index, height in enumerate(heights):
        x = center_x + (index - 3) * step
        half_height = height * scale / 2
        draw.rounded_rectangle((x - bar_width / 2, center_y - half_height,
                                x + bar_width / 2, center_y + half_height),
                               radius=bar_width / 2, fill=(255, 255, 255, 255))
    return canvas.resize((1024, 1024), Image.Resampling.LANCZOS)


def main() -> None:
    output = Path(__file__).resolve().parent / "AppIcon.iconset"
    output.mkdir(parents=True, exist_ok=True)
    master = draw_master()
    sizes = ((16, 1), (16, 2), (32, 1), (32, 2), (128, 1),
             (128, 2), (256, 1), (256, 2), (512, 1), (512, 2))
    for base, multiplier in sizes:
        pixels = base * multiplier
        suffix = "@2x" if multiplier == 2 else ""
        image = master.resize((pixels, pixels), Image.Resampling.LANCZOS)
        image.save(output / f"icon_{base}x{base}{suffix}.png", format="PNG")
    print(f"Generated icon set: {output}")


if __name__ == "__main__":
    main()
