#!/usr/bin/env python3
"""Draws the AY-IME app icon (1024×1024, opaque) for iOS; see moon.py."""
import sys

from PIL import Image

from moon import draw


def main(out: str) -> None:
    draw(2048).resize((1024, 1024), Image.LANCZOS).save(out, optimize=True)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "icon.png")
