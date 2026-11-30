#!/usr/bin/env python3
"""Render BatteryNag vector SVGs into PNGs, Retina MenuBarIcon, and macOS AppIcon.icns."""

from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "BatteryNag"
APP_ICON_SVG = SRC / "AppIcon.svg"
MENUBAR_ICON_SVG = SRC / "MenuBarIcon.svg"


def render_svg(svg_path: Path, out_path: Path, size: int) -> None:
    if shutil.which("rsvg-convert"):
        subprocess.run(
            ["rsvg-convert", "-w", str(size), "-h", str(size), str(svg_path), "-o", str(out_path)],
            check=True,
        )
    elif shutil.which("magick"):
        subprocess.run(
            ["magick", "-background", "none", "-density", "384", str(svg_path), "-resize", f"{size}x{size}", str(out_path)],
            check=True,
        )
    else:
        raise RuntimeError("Neither rsvg-convert nor magick is installed")


def main() -> None:
    # 1. Master raster PNGs for repo & README
    render_svg(APP_ICON_SVG, ROOT / "icon.png", 1024)
    render_svg(APP_ICON_SVG, ROOT / "icon-512.png", 512)

    # 2. High-DPI Retina monochrome template menubar icon (rendered at 4x for 18x18pt)
    render_svg(MENUBAR_ICON_SVG, SRC / "MenuBarIcon.png", 72)

    # 3. Complete macOS .iconset -> BatteryNag/AppIcon.icns
    iconset_specs = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]

    with tempfile.TemporaryDirectory() as tmp:
        iconset_dir = Path(tmp) / "AppIcon.iconset"
        iconset_dir.mkdir()
        for filename, px in iconset_specs:
            render_svg(APP_ICON_SVG, iconset_dir / filename, px)

        subprocess.run(
            ["iconutil", "-c", "icns", str(iconset_dir), "-o", str(SRC / "AppIcon.icns")],
            check=True,
        )

    print("Done! Built icon.png, icon-512.png, BatteryNag/AppIcon.icns, and BatteryNag/MenuBarIcon.png from SVGs.")


if __name__ == "__main__":
    main()
