# Gallery parity on Linux

Each gallery page was shot at 400×700 points and 2x with `loomc shot` on the Mac and in the Linux container on 2026-12-21, then compared with `scripts/linux/compare.py`. Each cell gives the mean channel difference (0–255) and the share of pixels that differ by more than 24/255. The **SF Pro** column has the Mac's own font installed in the container for the check (never committed or shipped), which separates renderer differences from font differences. The **Inter** column is what Linux draws by default.

How to read it:

- **Layout matches.** With SF Pro, every page that renders has the same layout, wraps and line heights as the Mac (`loomc tree` gives the same frames). What remains is glyph antialiasing, Noto colour emoji in place of Apple's, and the Mac shot's own artifacts below. No page is above 2.3 mean or 1.9% of pixels.
- **Inter moves text.** Inter's metrics differ from SF Pro's by a few per cent, so line widths, wraps and heights change and everything below them shifts. The median page is 4.5 mean and the worst, `layout` and `visuals`, are 22.8 and 20.3.
- **Where Linux is right and the Mac shot is not.** The Mac's `CALayer.render(in:)`, which `loomc shot` uses, ignores `maskedCorners` (corners rounded on only some sides come out rounded on all four) and draws the wallpaper gradient in blocks. Linux draws both as the page asks. This counts against Linux in `visuals` and in the chat recipe outside the gallery.
- **Layer shadows.** The Mac shot draws a layer's shadow with half the blur and on the other side; a Mac on-screen capture of the same page draws it where Linux does. Shadows are small on most pages: slider and switch knobs, cards.
- **Not compared.** Metal content (3D scenes, the 2D canvas) is not in the Mac shot, and `Loom3D`, `Loom2D` and `LoomAudio` are not built on Linux. Those pages are compared only for their native parts. SF Symbols do not exist on Linux and draw as empty boxes or dots. Shots cover the first 700 points of each page; what lies below the fold is not compared. Interaction was checked by hand on a test page, not on each gallery page (see [linux-host.md](linux-host.md)).

| Page | SF Pro | Inter | Notes |
|---|---|---|---|
| ascii-farm | 0.00 / 0.00% | 0.00 / 0.00% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| async | n/a | n/a | Does not render outside the gallery app on the Mac either: needs the `ui` host library. |
| audio-2d | 0.48 / 0.62% | 4.59 / 3.06% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal); no sound (LoomAudio is not built on Linux) |
| audio-3d | 0.40 / 0.53% | 3.29 / 2.36% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal); no sound (LoomAudio is not built on Linux) |
| audio-effects | 1.12 / 1.34% | 7.66 / 5.85% | no sound (LoomAudio is not built on Linux) |
| audio-music | 0.66 / 0.86% | 8.52 / 5.22% | no sound (LoomAudio is not built on Linux) |
| audio-pause | 0.44 / 0.57% | 11.23 / 6.93% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal); no sound (LoomAudio is not built on Linux) |
| charts | 1.40 / 1.34% | 11.91 / 8.91% | |
| controls | n/a | n/a | Does not render outside the gallery app on the Mac either: needs the host view `Switch`. |
| g3d-camera | 0.69 / 0.76% | 6.14 / 5.48% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-flight | 0.21 / 0.32% | 2.56 / 1.77% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-gltf | 0.53 / 0.68% | 5.73 / 4.23% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-joints | 0.51 / 0.61% | 4.03 / 2.70% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-lighting | 0.64 / 0.81% | 8.13 / 5.81% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-materials | 0.27 / 0.43% | 3.31 / 2.89% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-models | 0.45 / 0.54% | 4.28 / 3.11% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-picking | 0.53 / 0.77% | 4.24 / 3.14% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| g3d-stress | 0.50 / 0.61% | 3.28 / 2.27% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| game-breaker | 0.55 / 0.51% | 10.89 / 6.32% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| game-glide | 0.45 / 0.50% | 1.90 / 1.57% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| game-message-finder | 1.18 / 0.71% | 1.49 / 0.91% | |
| game-platformer | 0.70 / 0.56% | 6.31 / 4.60% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| game-shooter | 0.42 / 0.46% | 3.01 / 1.87% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| game-stack | 2.25 / 1.76% | 2.14 / 1.70% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| game-tilt | 0.54 / 0.53% | 1.59 / 1.32% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| gamecore-camera | 0.34 / 0.57% | 2.35 / 2.29% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| gamecore-layers | 1.11 / 1.14% | 10.24 / 7.23% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal); 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| gamecore-loop | 0.50 / 0.68% | 8.30 / 6.24% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| haptics | 0.40 / 0.58% | 3.69 / 2.54% | |
| language | n/a | n/a | Does not render outside the gallery app on the Mac either: needs its components file from the gallery bundle. |
| layout | 0.58 / 0.85% | 22.76 / 13.55% | largest Inter difference: wraps change with the font |
| loom2d-native | 0.86 / 1.06% | 8.91 / 5.79% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| loom2d | 0.38 / 0.48% | 8.86 / 5.88% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| loom3d-native | 0.90 / 1.08% | 6.81 / 5.07% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| loom3d | 0.29 / 0.42% | 2.98 / 2.54% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| media | 2.17 / 1.88% | 9.24 / 6.84% | |
| motion | 1.01 / 1.20% | 10.87 / 7.19% | |
| native2d-controls | 0.95 / 1.00% | 12.55 / 8.14% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| native2d-walls | 0.68 / 0.89% | 5.78 / 3.97% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| native3d-glass | 0.45 / 0.57% | 4.46 / 4.80% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| native3d-panels | 2.06 / 1.84% | 8.14 / 5.31% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal); Noto colour emoji in place of Apple's |
| native3d-viewer | 0.96 / 1.00% | 9.95 / 7.06% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| p2d-joints | 0.52 / 0.70% | 9.18 / 5.95% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| p2d-picking | 0.49 / 0.70% | 6.11 / 4.57% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| p2d-stress | 0.32 / 0.37% | 11.19 / 8.68% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| physics-character-3d | 0.36 / 0.44% | 2.84 / 1.82% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| physics-fields-buoyancy | 0.28 / 0.33% | 3.67 / 2.59% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| physics-fluids-particles | 0.16 / 0.22% | 2.45 / 1.50% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| physics-joint-playground | 0.22 / 0.27% | 2.47 / 1.49% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| physics-ropes-cloth | 0.12 / 0.17% | 2.23 / 1.35% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| physics-soft-bodies | 0.22 / 0.29% | 2.61 / 1.76% | 2D canvas empty on both (Loom2D is not built on Linux; the Mac shot does not draw Metal) |
| physics-soft-cloth-3d | 0.22 / 0.27% | 1.58 / 1.01% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| physics-vehicle-ragdoll-3d | 0.27 / 0.34% | 2.08 / 1.40% | 3D scene empty on both (Loom3D is not built on Linux; the Mac shot does not draw Metal) |
| scoped-actions | 0.04 / 0.04% | 0.23 / 0.18% | |
| state | n/a | n/a | Does not render outside the gallery app on the Mac either: needs the host view `Checkbox`. |
| storage | n/a | n/a | Does not render outside the gallery app on the Mac either: needs the `store` host library. |
| text | n/a | n/a | Does not render outside the gallery app on the Mac either: needs the host view `Quote`. |
| visuals | 0.94 / 1.04% | 20.28 / 14.69% | Mac shot rounds all four corners of the per-corner shape and draws the wallpaper gradient in blocks; Linux matches the page |
