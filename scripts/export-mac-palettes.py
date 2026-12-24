#!/usr/bin/env python3
"""Reads Telegram for macOS's built-in palettes from ColorPalette.swift and writes one JSON file per palette:
{"name", "isDark", "parent", "colors": {field: "#rrggbbaa"}}. Run on the Mac:
  scripts/export-mac-palettes.py ~/AlkuGram-macOS/packages/ColorPalette/Sources/ColorPalette/ColorPalette.swift Sources/AlkuTheme/Palettes
"""
import json, re, sys, os

src, out = sys.argv[1], sys.argv[2]
text = open(src).read()
wanted = {"whitePalette": "day", "dayClassicPalette": "dayClassic", "nightAccentPalette": "nightAccent",
          "darkPalette": "dark", "monochromePalette": "monochrome", "monochromeDarkPalette": "monochromeDark"}
os.makedirs(out, exist_ok=True)
for var, file in wanted.items():
    start = text.index(f"public let {var} = ColorPalette(")
    i = text.index("(", start)
    depth = 0
    for j in range(i, len(text)):
        if text[j] == "(": depth += 1
        elif text[j] == ")":
            depth -= 1
            if depth == 0: break
    body = text[i + 1:j]
    colors = {}
    for m in re.finditer(r"(\w+)\s*:\s*NSColor\(\s*0x([0-9a-fA-F]{6})\s*(?:,\s*([0-9.]+))?\s*\)", body):
        name, hexv, alpha = m.group(1), m.group(2).lower(), m.group(3)
        a = round(float(alpha) * 255) if alpha else 255
        colors[name] = f"#{hexv}{a:02x}"
    # Gradients, written `bubbleBackground_outgoing: [NSColor(0x5097CB), NSColor(0x4889BF)]`.
    gradients = {}
    for m in re.finditer(r"(\w+)\s*:\s*\[((?:\s*NSColor\([^)]*\)\s*,?)+)\]", body):
        stops = []
        for c in re.finditer(r"NSColor\(\s*0x([0-9a-fA-F]{6})\s*(?:,\s*([0-9.]+))?\s*\)", m.group(2)):
            a = round(float(c.group(2)) * 255) if c.group(2) else 255
            stops.append(f"#{c.group(1).lower()}{a:02x}")
        gradients[m.group(1)] = stops
    def field(key, default=None):
        m = re.search(rf"\b{key}\s*:\s*([^,\n]+)", body)
        return m.group(1).strip() if m else default
    data = {"name": field("name", "").strip('"'), "isDark": field("isDark", "false") == "true",
            "parent": field("parent", ".day").lstrip("."), "colors": colors, "gradients": gradients}
    with open(os.path.join(out, file + ".json"), "w") as f:
        json.dump(data, f, indent=1, sort_keys=True)
    print(file, data["name"], data["parent"], data["isDark"], len(colors), "colors", sorted(gradients))
