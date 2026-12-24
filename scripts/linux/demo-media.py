#!/usr/bin/env python3
"""Writes invented clips for demo-mode shots of playing media (run in the build container, which has python3-pil):

  scripts/linux/run.sh 'python3 scripts/linux/demo-media.py /build/media-demo'
  ALKUGRAM_RUN_ARGS="-e ALKUGRAM_DEMO_MEDIA=/build/media-demo" scripts/linux/run.sh 'scripts/linux/shot.sh … --demo …'

gif.mp4, video.mp4 and round.mp4 are animated GIFs (FFmpeg reads them by their content), sticker.tgs a gzipped
Lottie animation (a square turning and changing colour), voice.ogg a WAV tone. Nothing here comes from Telegram.
"""
import gzip, json, math, os, struct, sys, wave

from PIL import Image, ImageDraw, ImageFont

out = sys.argv[1] if len(sys.argv) > 1 else "/build/media-demo"
os.makedirs(out, exist_ok=True)


def gif(name, w, h, frames, draw):
    images = []
    for i in range(frames):
        im = Image.new("RGB", (w, h))
        draw(ImageDraw.Draw(im), i / frames, w, h)
        images.append(im)
    images[0].save(os.path.join(out, name), format="GIF", save_all=True, append_images=images[1:], duration=40, loop=0)


def bubbles(d, t, w, h):
    for y in range(0, h, 4):
        d.rectangle([0, y, w, y + 4], fill=(110 + int(80 * y / h), 60, 190 - int(40 * y / h)))
    for k, (cx, cy, r) in enumerate([(0.25, 0.4, 0.12), (0.6, 0.6, 0.18), (0.82, 0.3, 0.08)]):
        x = (cx + 0.15 * math.sin(2 * math.pi * (t + k / 3))) * w
        y = (cy + 0.1 * math.cos(2 * math.pi * (t + k / 5))) * h
        d.ellipse([x - r * w, y - r * w, x + r * w, y + r * w], fill=(230, 200, 250))


def landscape(d, t, w, h):
    d.rectangle([0, 0, w, h], fill=(150, 200, 240))
    sx = (0.1 + 0.8 * t) * w
    d.ellipse([sx - 20, 40, sx + 20, 80], fill=(255, 240, 200))
    d.polygon([(0, h), (w * 0.3, h * 0.45), (w * 0.6, h), (0, h)], fill=(80, 100, 130))
    d.polygon([(w * 0.4, h), (w * 0.75, h * 0.5), (w, h * 0.8), (w, h)], fill=(70, 110, 90))


def face(d, t, w, h):
    d.rectangle([0, 0, w, h], fill=(230, 160, 110))
    d.ellipse([w * 0.3, h * 0.25, w * 0.7, h * 0.75], fill=(240, 200, 170))
    blink = abs(math.sin(2 * math.pi * t)) < 0.15
    for ex in (0.43, 0.57):
        if blink:
            d.line([w * ex - 6, h * 0.46, w * ex + 6, h * 0.46], fill=(50, 35, 30), width=3)
        else:
            d.ellipse([w * ex - 5, h * 0.46 - 5, w * ex + 5, h * 0.46 + 5], fill=(50, 35, 30))
    d.arc([w * 0.42, h * 0.52, w * 0.58, h * 0.64], 20, 160, fill=(170, 80, 70), width=3)


gif("gif.mp4", 320, 180, 30, bubbles)
gif("video.mp4", 480, 270, 75, landscape)


def counted(d, t, w, h):
    """Half a minute that says where it is."""
    landscape(d, t, w, h)
    d.rectangle([20, 20, 170, 70], fill=(30, 40, 60))
    d.text((34, 26), f"{t * 30:04.1f}", fill=(255, 255, 255), font=ImageFont.load_default(36))


# DemoVideos.swift makes a video in three qualities of these two.
gif("long.mp4", 640, 360, 750, counted)


def counting_face(d, t, w, h):
    """The face for fourteen seconds, with the second it is at, to see that it keeps to its sound."""
    face(d, (t * 7) % 1, w, h)
    d.text((w / 2 - 14, h - 56), f"{int(t * 14)}", fill=(255, 255, 255), font=ImageFont.load_default(28))


gif("round.mp4", 240, 240, 350, counting_face)

# A Lottie square turning a full circle and changing colour over 60 frames at 30 fps.
lottie = {
    "v": "5.5.2", "fr": 30, "ip": 0, "op": 60, "w": 512, "h": 512, "nm": "demo", "ddd": 0, "assets": [],
    "layers": [{
        "ddd": 0, "ind": 1, "ty": 4, "nm": "square", "sr": 1, "ip": 0, "op": 60, "st": 0, "bm": 0,
        "ks": {
            "o": {"a": 0, "k": 100}, "p": {"a": 0, "k": [256, 256, 0]}, "a": {"a": 0, "k": [0, 0, 0]},
            "s": {"a": 0, "k": [100, 100, 100]},
            "r": {"a": 1, "k": [{"t": 0, "s": [0], "i": {"x": [0.5], "y": [0.5]}, "o": {"x": [0.5], "y": [0.5]}}, {"t": 60, "s": [360]}]},
        },
        "shapes": [{"ty": "gr", "nm": "g", "it": [
            {"ty": "rc", "nm": "r", "d": 1, "s": {"a": 0, "k": [260, 260]}, "p": {"a": 0, "k": [0, 0]}, "r": {"a": 0, "k": 48}},
            {"ty": "fl", "nm": "f", "o": {"a": 0, "k": 100}, "r": 1,
             "c": {"a": 1, "k": [{"t": 0, "s": [1, 0.55, 0.1, 1], "i": {"x": [0.5], "y": [0.5]}, "o": {"x": [0.5], "y": [0.5]}},
                                 {"t": 30, "s": [0.3, 0.5, 1, 1], "i": {"x": [0.5], "y": [0.5]}, "o": {"x": [0.5], "y": [0.5]}},
                                 {"t": 60, "s": [1, 0.55, 0.1, 1]}]}},
            {"ty": "tr", "p": {"a": 0, "k": [0, 0]}, "a": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [100, 100]},
             "r": {"a": 0, "k": 0}, "o": {"a": 0, "k": 100}},
        ]}],
    }],
}
with gzip.open(os.path.join(out, "sticker.tgs"), "wt") as f:
    json.dump(lottie, f)

# Five seconds of a soft 440 Hz tone, 48 kHz mono.
with wave.open(os.path.join(out, "voice.ogg"), "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
    w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * 440 * i / 48000))) for i in range(48000 * 5)))
# Half a minute for long.mp4: a beep each second.
with wave.open(os.path.join(out, "long.wav"), "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
    w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * 660 * i / 48000)) if i % 48000 < 4800 else 0) for i in range(48000 * 30)))
print("wrote", sorted(os.listdir(out)))
