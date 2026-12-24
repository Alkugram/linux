#!/usr/bin/env python3
"""Films the X screen as it is drawn, for looking at motions (docs/motion.md).

  screen-film.py <prefix> <start file> <seconds> <x> <y> <width> <height> [pictures a second]

Waits for the start file (the step `mark:<file>` of --do makes it) and writes <prefix>-<number>-<milliseconds>.ppm for every
picture that differs from the one before.
"""
import ctypes, os, sys, time

prefix, start = sys.argv[1:3]
seconds = float(sys.argv[3])
x, y, w, h = map(int, sys.argv[4:8])
rate = float(sys.argv[8]) if len(sys.argv) > 8 else 30


class Image(ctypes.Structure):
    _fields_ = [("width", ctypes.c_int), ("height", ctypes.c_int), ("xoffset", ctypes.c_int), ("format", ctypes.c_int), ("data", ctypes.c_void_p),
                ("byte_order", ctypes.c_int), ("unit", ctypes.c_int), ("bit_order", ctypes.c_int), ("pad", ctypes.c_int), ("depth", ctypes.c_int),
                ("bytes_per_line", ctypes.c_int), ("bits_per_pixel", ctypes.c_int)]


X = ctypes.CDLL("libX11.so.6")
X.XOpenDisplay.restype = ctypes.c_void_p
X.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
X.XDefaultRootWindow.restype = ctypes.c_ulong
X.XGetImage.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_int, ctypes.c_uint, ctypes.c_uint, ctypes.c_ulong, ctypes.c_int]
X.XGetImage.restype = ctypes.POINTER(Image)
X.XDestroyImage.argtypes = [ctypes.POINTER(Image)]
for _ in range(1200):
    if os.path.exists(start):
        break
    time.sleep(0.05)
else:
    sys.exit("screen-film: no start")
os.remove(start)
display = X.XOpenDisplay(None)
root = X.XDefaultRootWindow(display)
began, kept, last = time.time(), [], None
while time.time() - began < seconds:
    due = time.time() + 1 / rate
    image = X.XGetImage(display, root, x, y, w, h, 0xFFFFFFFF, 2)
    if image:
        data = ctypes.string_at(image.contents.data, image.contents.bytes_per_line * h)
        X.XDestroyImage(image)
        if data != last:
            kept.append((int((time.time() - began) * 1000), data))
            last = data
    time.sleep(max(0, due - time.time()))
for number, (at, data) in enumerate(kept):
    rgb = bytearray(w * h * 3)
    rgb[0::3], rgb[1::3], rgb[2::3] = data[2::4], data[1::4], data[0::4]
    with open(f"{prefix}-{number:03d}-{at:05d}.ppm", "wb") as f:
        f.write(b"P6 %d %d 255\n" % (w, h) + bytes(rgb))
print(f"screen-film: {prefix.split('/')[-1]}: {len(kept)} pictures")
