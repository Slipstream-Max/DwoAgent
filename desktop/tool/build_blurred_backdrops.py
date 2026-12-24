# /// script
# requires-python = ">=3.10"
# dependencies = ["pillow==13.0.0"]
# ///
"""Rebuild fixed shell artwork with: uv run tool/build_blurred_backdrops.py."""

from pathlib import Path

from PIL import Image, ImageFilter


def main() -> None:
    images = Path(__file__).resolve().parents[1] / "assets" / "images"
    width = 1024
    sigma = 20 * width / 1192
    for theme in ("light", "dark"):
        source = images / f"login-bg-{theme}.webp"
        output = images / f"login-bg-{theme}-blurred.webp"
        with Image.open(source) as original:
            image = original.convert("RGB")
            height = round(image.height * width / image.width)
            image = image.resize((width, height), Image.Resampling.LANCZOS)
            image = image.filter(ImageFilter.GaussianBlur(sigma))
            image.save(output, format="WEBP", lossless=True, method=6)
        print(f"{output.name}: {width}x{height}, {output.stat().st_size} bytes")


if __name__ == "__main__":
    main()
