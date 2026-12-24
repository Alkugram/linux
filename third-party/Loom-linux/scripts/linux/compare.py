import sys
from PIL import Image, ImageChops

def main(mac_path, linux_path, diff_path=None, threshold=24):
    mac = Image.open(mac_path).convert("RGB")
    linux = Image.open(linux_path).convert("RGB")
    if mac.size != linux.size:
        print(f"size differs: mac {mac.size}, linux {linux.size}")
        width, height = min(mac.width, linux.width), min(mac.height, linux.height)
        mac, linux = mac.crop((0, 0, width, height)), linux.crop((0, 0, width, height))
    diff = ImageChops.difference(mac, linux)
    pixels = list(diff.getdata())
    total = len(pixels)
    channel = [max(p) for p in pixels]
    mean = sum(channel) / total
    over = sum(1 for c in channel if c > threshold)
    print(f"{mac_path} vs {linux_path}: {mac.size[0]}x{mac.size[1]}, mean channel difference {mean:.2f}, pixels over {threshold}: {over / total * 100:.2f}%")
    if diff_path:
        mask = Image.eval(diff.convert("L"), lambda v: 255 if v > threshold else 0)
        overlay = Image.blend(mac, linux, 0.5).convert("RGB")
        red = Image.new("RGB", mac.size, (255, 0, 0))
        overlay.paste(red, mask=mask)
        side = Image.new("RGB", (mac.width * 3, mac.height), (255, 255, 255))
        side.paste(mac, (0, 0))
        side.paste(linux, (mac.width, 0))
        side.paste(overlay, (mac.width * 2, 0))
        side.save(diff_path)

if __name__ == "__main__":
    main(*sys.argv[1:4]) if len(sys.argv) > 3 else main(*sys.argv[1:3])
