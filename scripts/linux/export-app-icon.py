#!/usr/bin/env python3
"""Exports AlkuGram for macOS's app icon (Telegram-Mac/Assets.xcassets/AppIcon.appiconset, TELEGRAM_APP_ICON in
common.xcconfig) as the freedesktop hicolor icons of org.alkugram.AlkuGram:

  scripts/linux/export-app-icon.py ~/AlkuGram-macOS

writes Sources/AlkuLoom/Linux/icons/hicolor/<N>x<N>/apps/org.alkugram.AlkuGram.png for N in 16 … 512. The sizes the
Mac set has (16, 32, 64, 128, 256, 512) are copied as they are; 24 and 48 are scaled down from the next larger one
(with Pillow, or macOS's sips). The app adds this folder to the icon theme's search path for its windows;
scripts/linux/install-local.sh installs it into ~/.local/share/icons.
"""
import json, os, shutil, subprocess, sys

SIZES = [16, 24, 32, 48, 64, 128, 256, 512]
NAME = "org.alkugram.AlkuGram"


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(64)
    assert head[:8] == b"\x89PNG\r\n\x1a\n", path
    at = head.index(b"IHDR") + 4
    return int.from_bytes(head[at:at + 4], "big"), int.from_bytes(head[at + 4:at + 8], "big")


def scale(src, dst, size):
    try:
        from PIL import Image
        Image.open(src).convert("RGBA").resize((size, size), Image.LANCZOS).save(dst)
    except ImportError:
        shutil.copyfile(src, dst)
        subprocess.run(["sips", "-z", str(size), str(size), dst], check=True, stdout=subprocess.DEVNULL)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    mac = os.path.expanduser(sys.argv[1])
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    iconset = os.path.join(mac, "Telegram-Mac", "Assets.xcassets", "AppIcon.appiconset")
    meta = json.load(open(os.path.join(iconset, "Contents.json")))
    # Every picture of the set by its pixel size.
    pictures = {}
    for image in meta["images"]:
        if image.get("filename"):
            path = os.path.join(iconset, image["filename"])
            pictures[png_size(path)[0]] = path
    out = os.path.join(root, "Sources", "AlkuLoom", "Linux", "icons", "hicolor")
    for size in SIZES:
        folder = os.path.join(out, "%dx%d" % (size, size), "apps")
        os.makedirs(folder, exist_ok=True)
        dst = os.path.join(folder, NAME + ".png")
        if size in pictures:
            shutil.copyfile(pictures[size], dst)
        else:
            scale(pictures[min(s for s in pictures if s > size)], dst, size)
        print("%3d: %s" % (size, os.path.relpath(dst, root)))


main()
