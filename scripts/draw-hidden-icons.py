#!/usr/bin/env python3
"""Draws the pictures of the hidden chats and Lockdown pages, where the Mac has SF Symbols (Apple's, for its systems only),
and adds them to Sources/AlkuLoom/Icons/icons.json. Own drawings, white masks tinted by the app. Needs rsvg-convert."""
import json, os, subprocess
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sources", "AlkuLoom", "Icons")
line = 'fill="none" stroke="#fff" stroke-linecap="round" stroke-linejoin="round"'
shapes = {
    "eye": '<mask id="m"><rect width="24" height="24" fill="#fff"/><path d="M3 2.6 21.6 21.2" stroke="#000" stroke-width="5.4" stroke-linecap="round"/><circle cx="12" cy="12" r="3.9" fill="#000"/></mask>'
           '<path mask="url(#m)" d="M12 5.2c5.2 0 9 3.8 10.6 6.8C21 15 17.2 18.8 12 18.800S3 15 1.4 12C3 9 6.8 5.2 12 5.200z" fill="#fff"/>'
           '<mask id="n"><rect width="24" height="24" fill="#fff"/><path d="M3 2.6 21.6 21.2" stroke="#000" stroke-width="5.4" stroke-linecap="round"/></mask><circle mask="url(#n)" cx="12" cy="12" r="2.3" fill="#fff"/>'
           '<path d="M3.8 3.6 20.4 20.4" stroke="#fff" stroke-width="2" stroke-linecap="round"/>',
    "key": '<circle cx="8" cy="8.6" r="4.3" fill="none" stroke="#fff" stroke-width="3.4"/><path d="M11.6 12.2 19.4 20M16.2 16.800l2.6-2.6" fill="none" stroke="#fff" stroke-width="2.9" stroke-linecap="round"/>',
    "lock": '<rect x="4.6" y="10.4" width="14.8" height="10.8" rx="2.8" fill="#fff"/><path d="M7.9 11V7.400a4.1 4.1 0 0 1 8.2 0V11" fill="none" stroke="#fff" stroke-width="2.3"/>',
    "phone": '<path d="M1.8 14.600c-.5-1.9.3-3.5 1.9-4.500C5.9 8.7 8.9 8 12 8s6.1.7 8.3 2.100c1.6 1 2.4 2.6 1.9 4.500l-.3 1c-.2.8-1 1.3-1.8 1.100l-3-.700c-.7-.2-1.2-.8-1.3-1.500l-.2-1.700c-2.3-.7-4.9-.7-7.2 0l-.2 1.700c-.1.7-.6 1.3-1.3 1.500l-3 .700c-.8.2-1.6-.3-1.8-1.100z" fill="#fff"/>',
    "plus": f'<path d="M12 4.600v14.800M4.6 12h14.8" {line} stroke-width="2.4"/>',
    "computer": f'<rect x="4.4" y="5" width="15.2" height="10.6" rx="1.8" {line} stroke-width="2"/><path d="M2.4 19.200h19.2" {line} stroke-width="2.4"/>',
    "stack": '<path d="M12 2.8 21.4 7.6 12 12.4 2.6 7.600z" fill="#fff"/><path d="M3.4 12.2 12 16.600l8.6-4.400M3.4 16.6 12 21l8.6-4.4" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    "warning": '<path fill-rule="evenodd" d="M10.2 3.900a2.1 2.1 0 0 1 3.6 0l8 13.900a2.1 2.1 0 0 1-1.8 3.100H4a2.1 2.1 0 0 1-1.8-3.100zM12 8.200c-.8 0-1.4.6-1.3 1.400l.3 4.200c.1 1.3 1.9 1.3 2 0l.3-4.200c.1-.8-.5-1.4-1.3-1.400zm0 8.200a1.3 1.3 0 1 0 0 2.6 1.3 1.3 0 0 0 0-2.600z" fill="#fff"/>',
    "link": f'<path d="M10 14a4.2 4.2 0 0 0 6 0l3.3-3.300a4.2 4.2 0 0 0-6-6L12 6M14 10a4.2 4.2 0 0 0-6 0l-3.3 3.300a4.2 4.2 0 0 0 6 6L12 18" {line} stroke-width="2.2"/>',
    "photo": f'<rect x="3" y="4.6" width="18" height="14.8" rx="2.8" {line} stroke-width="2"/><path d="m4 17 5-5 3.6 3.600L15 13.400l5 4.4" {line} stroke-width="2"/><circle cx="15.6" cy="9" r="1.6" fill="#fff"/>',
    "file": '<path fill-rule="evenodd" d="M7 2.400h6.600V8c0 .8.6 1.4 1.4 1.400h4.600v10a2.2 2.2 0 0 1-2.2 2.200H7a2.2 2.2 0 0 1-2.2-2.200V4.600A2.2 2.2 0 0 1 7 2.400zM15.2 2.800l4 4.900h-4z" fill="#fff"/>',
}
book = os.path.join(out, "icons.json")
data = json.load(open(book))
def save(name, svg, size, tint):
    for scale, suffix in ((1, ""), (2, "@2x")):
        side = str(size * scale)
        subprocess.run(["rsvg-convert", "-w", side, "-h", side, "-o", os.path.join(out, f"{name}{suffix}.png")], input=svg.encode(), check=True)
    data["icons"][name] = {"asset": "scripts/draw-hidden-icons.py", "file": name + ".png", "size": [size, size], "source": "own drawing", "tint": tint}
def svg(body): return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">{body}</svg>'
for name in ("key", "eye", "phone", "lock"): save("hidden.fact." + name, svg(shapes[name]), 16, "white")
for name in ("plus", "lock"): save("hidden.action." + name, svg(shapes[name]), 14, "accent")
for name in ("eye", "key", "computer", "stack", "phone", "lock", "link", "photo", "file"): save("hidden.about." + name, svg(shapes[name]), 24, "accent")
save("hidden.about.warning", svg(shapes["warning"].replace("#fff", "#FF9500")), 24, None)
box = f'<rect width="24" height="24" rx="6" fill="#5856D6"/><g transform="translate(5 5) scale(.5833)">{shapes["eye"]}</g>'
save("icon.privacy.hiddenChats", svg(box), 24, None)
with open(book, "w") as f:
    json.dump(data, f, ensure_ascii=False, indent=1)
