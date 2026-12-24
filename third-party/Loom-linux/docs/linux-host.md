# A Linux host for Loom

A Linux host draws and runs Loom documents in a GTK4 window, so that a page looks on Linux as it does on the Mac. This page is the plan: how the host maps onto the modules `ports` already shares, what it needs from them that is not there yet, and what is still open. It follows the rules of [porting.md](porting.md).

## Where things stand

- **Base.** `linux-renderer` is stacked on `windows-port`, which builds `LoomUI` over Loom's own `LoomCoreLayer`. The code that is not about WinRT is gated with `LOOM_OWN_LAYERS`, a condition the manifest defines for every host without AppKit, instead of `os(Windows)`.
- **Builds and tests.** The portable modules, `LoomPlatform`, all of `LoomUI`, `LoomUILinux`, `LoomTools`' portable half and `loomc` build on Linux. `LoomTests`, `LoomUICoreTests` and `LoomUILinuxTests` pass, the window tests a second time on a 2x surface (`GDK_SCALE=2`). How to run them is in [scripts/linux/README.md](../scripts/linux/README.md).
- **Static documents draw.** `loomc shot` writes PNGs on Linux. Text is Pango and HarfBuzz; layers are drawn by `LoomCoreLayer.render(in:)` into a `LoomDrawing`, which `LoomUILinux` replays into Cairo.
- **Parity, measured.** Page by page in [linux-gallery.md](linux-gallery.md). 58 gallery pages were shot on the Mac and on Linux at 2x and compared pixel by pixel (`scripts/linux/compare.py`). Six do not render on the Mac either outside the gallery app, since they need its host libraries. Of the other 52, with the Mac's own SF Pro installed in the container for the check, every page is within a mean channel difference of 2.3/255 and has under 2% of pixels off by more than 24/255; layout, wraps and line heights are the same, and what is left is glyph antialiasing and Noto colour emoji in place of Apple's. With Inter, the font Linux draws by default, wraps and widths differ and pages are within a mean of 23/255 (`layout` and `visuals` are the worst). SF Symbols do not exist on Linux and draw as empty boxes or dots.
- **A window.** `loomlinux page.loom` opens a page in a GTK4 window. `LoomLinuxWindow` routes pointer, wheel and touchpad scroll (with phases; Loom glides after a touchpad scroll on its own, as on the Mac), keys and IM text input, including composition to `LoomUI` as the Windows host does, and a `GdkFrameClock` tick callback advances animations and frame links and redraws while anything moves. Frames are composited on the GPU (see below). Checked headless in tests under Xvfb (clicks, text input, an animated width drawn frame by frame at about 60 frames a second) and by hand through GTK's Broadway backend in a browser (clicks, toggle, typing and editing keys, wheel scrolling, animation).
- **Popups, menus, drops.** Each menu level opens in its own surface over the window, a `GtkPopover` without arrow, styling or autohide, so menus can extend past the window on X11 and Wayland alike; the work area is the monitor's size around the anchor, since Wayland does not say where a window sits. Text fields get the Undo, Cut, Copy, Paste, Delete, Select All menu. Files and text dragged onto a window reach `onDrop` and text fields.
- **Glass and backdrops.** Backdrop blur samples only what lies under the layer, with the Mac's radius; glass is drawn as blur, saturation and a white (light) or black (dark) lift with a hairline rim, fitted to a Mac on-screen capture of the same page. Relative to what is behind it, glass changes colour within about 10/255 of the Mac in light and dark. Materials that blend with what is behind the window (`behindWindow`) blur the page under them instead.
- **Composited on the GPU, as Core Animation does.** Each frame, `LoomLinuxScene` turns the presentation tree into GSK render nodes, which GTK draws with OpenGL or Vulkan. What a layer shows (a `LoomDrawing` such as text, or a bitmap) is rasterised once into a texture and kept while the layer's `contents` stay the same object. Everything else is a node the GPU draws each frame: 3D transforms, opacity groups, rounded clips, masks, background colours, borders, gradients, shape layers' fills and strokes as GSK paths, shadows, layer blur and backdrop blur with saturation. Backdrops sample only what lies under the layer, with its edges stretched, as on the Mac. Measured in the container (Mesa, GskGLRenderer): on all 52 gallery pages the GPU frame is within a mean of 1/255 of the software frame, and building a frame's tree takes 1 ms on the CPU for the charts page (86 ms to draw it in software) and 0.2 ms for a page of glass (32 ms). `LOOM_LINUX_RENDERER=software` draws frames whole with Cairo as before; `loomc shot` and `snapshot()` still use that path.
- **Not done yet.** Accessibility (no AT-SPI tree), pointer lock (GTK4 has no API for it), window placement and frame autosave. Touchpad scrolling, IME composition and drag and drop are tested by feeding events to the window, not with a real touchpad, input method or drag source. `Loom2D`, `Loom3D` and `LoomAudio` are not built on Linux, so `Scene3D` and the 2D canvas draw empty.

## What the Windows port actually does

`porting.md` describes `LoomUIWindows` as a host that builds on `LoomUICore`. On `windows-port` (139 commits on top of `ports`, last 2026-12-11) the Windows host goes further: it builds **`LoomUI` itself** on Windows.

| Layer | On the Mac | On `windows-port` |
|---|---|---|
| View and window types | `LoomPlatform` names AppKit's | `LoomPlatform/Windows`: `LoomCoreView` and `LoomCoreWindow`, written over Loom's own `LoomCoreLayer`, with frames, subviews, responders, tooltips, drops. About 1,200 lines, and none of them calls Windows |
| The renderer: documents to layers, controls, lists, scrolling, text fields, menus, overlays | `LoomUI` over Core Animation | The same `LoomUI` files over `LoomCALayer` = `LoomCoreLayer`: about 10,000 changed lines in shared files and 37 `+Windows` halves (about 3,800 lines). The halves import no Windows module |
| Text shaping and fonts | Core Text, in `LoomUICore` | DirectWrite, in `LoomUICore` (`Font+DirectWrite`, `TextLine+DirectWrite`, `TextShaper+DirectWrite`, `StyledText+Windows`) |
| Compositing, window, input, clock | Core Animation, AppKit | `LoomUIWindows`: Windows.UI.Composition visuals per `LoomCoreLayer` (`VisualBacking`, about 1,200 lines), replay of `LoomDrawing`s into a canvas, the window, keys, text input, touchpad gestures, a frame clock on the compositor's frames. About 4,600 lines |

The renderer, the part that turns a laid-out document into layers with Loom's look, is about 60,000 lines of `LoomUI`. A host that wants the Mac's look runs that code; it does not write it again.

## The plan for Linux

The Linux host is shaped like the Windows one, with GTK, Cairo and Pango in place of WinRT, Composition and DirectWrite.

| Piece | Where | What it does |
|---|---|---|
| Views and windows | `LoomPlatform`'s non-Apple half, shared with Windows | `LoomCoreView`, `LoomCoreWindow` as `windows-port` has them. They are already free of Windows calls; they need a gate that is not `os(Windows)` |
| The renderer | `LoomUI`, shared | The `+Windows` halves that are not about Windows become the halves of every host without AppKit; Linux adds a half only where it differs |
| Text | `LoomUICore` | `LoomFont`, `LoomTextLine`, `LoomTextShaper` and `LoomStyledText` over Pango and HarfBuzz, behind the same names Core Text and DirectWrite fill |
| Images, clipboard | `LoomUICore` | Decoding with GdkPixbuf or libpng into `LoomCoreImage`; the clipboard through GDK |
| Compositor | `LoomUILinux` | `LoomLinuxScene`: the presentation tree to GSK render nodes each frame, with a texture per `contents` object kept across frames, drawn by GTK on the GPU. Animations come from `LoomUICore`'s model sampled at the frame time, as on Windows. The software path (`render(in:)` to a `LoomDrawing` replayed into Cairo) stays for shots and as a fallback |
| Window and input | `LoomUILinux` | A `GtkWindow` with one `GtkDrawingArea` that paints the composited surface. Pointer (`GtkGestureClick`, `GtkEventControllerMotion`), scroll with phases (`GtkEventControllerScroll`, its begin and end mapped to `LoomInputPhase`), keys (`GtkEventControllerKey`) and text input (`GtkIMContext`) feed `LoomUICore`'s plain-value models. Scale from `gtk_widget_get_scale_factor` |
| Frame clock | `LoomUILinux` | `GdkFrameClock` tick callbacks drive `LoomUI`'s frame clock |
| PNG | `LoomUILinux` | The compositor draws into an image surface without a window, which is how the headless checks compare with the Mac |
| Demo | `loomlinux` executable | Opens a document in a window, or with `--png` writes a shot |

The C libraries are not Loom's. As `LoomWindows` does for WinRT, a sibling package, `LoomLinux` (at `../LoomLinux`), holds the system library targets (`CPango`, `CPixbuf`, `CGtk`) and every pointer and C call behind a plain Swift API: `FontSystem`, `TextLayout` and `TextLine` with the same shape the DirectWrite projection has, a Cairo `Canvas`, `ImageCodec`, and the GTK window. Loom itself gains no unsafe code ([unsafe.md](unsafe.md)), and only the manifest's Linux block names the package.

The first compositor drew the whole tree each frame in software: `LoomCoreLayer.render(in:)` records a `LoomDrawing`, and `LoomDrawingReplay` replays it into Cairo, the same replay Windows uses for drawn contents. Windows now go through `LoomLinuxScene` and GSK instead, which keeps a texture per layer's contents and lets the GPU composite; the replay is still how a layer's drawn contents become a texture.

### Order of work

1. Static documents to PNG: the compositor and Pango text, enough of `LoomUI` to render stacks, text, rectangles, corners, colours and images, compared with `loomc shot` on the Mac.
2. A GTK window over the same compositor, input, scrolling and animation; seen through GTK's Broadway backend in a browser.
3. The gallery, screen by screen, with a list of what renders and what does not.

## What is missing upstream

- **A gate for "no AppKit, Loom's own layers".** `windows-port` gated that code with `os(Windows)` in 104 shared files. `linux-renderer` replaces it with `LOOM_OWN_LAYERS`, which the manifest defines for the targets that use it on Windows and on Linux, and keeps `os(Windows)` only in files that import WinRT. The text files were renamed from `+DirectWrite` to `+Shaped`, `LoomDirectWriteFont` to `LoomShapedFont` (with the old name kept as an alias on Windows) and `Weight.directWrite` to `numericWeight`; the families come from `LoomFontFamilies`. This touches files the Windows port owns, so it should land there, or on `ports`, before Linux does.
- **A text seam.** `LoomUICore`'s text layout calls `LoomFont`, `LoomTextLine`, `LoomTextShaper` and `LoomStyledText` directly, so their implementations have to live in `LoomUICore`, not in a host module. Windows put DirectWrite there; Linux would put Pango there. The alternative is a protocol the host fills, which costs a dynamic call per glyph run on the Mac too.
- **`LoomUI` off Apple.** On `ports`, `LoomUI` still names Core Animation (task 7). Everything above depends on `windows-port`'s work to build `LoomUI` over `LoomCoreLayer`, which is not on `ports` yet.

## Open questions

1. **Base branch.** Decided: stacked on `windows-port`, rebased as it moves. The gate change above would be easiest to keep if it went into `windows-port` itself.
2. **Fonts.** The Mac draws SF Pro, which may not be redistributed. Linux draws Inter by default (`LOOM_TEXT_FONT`, `LOOM_MONOSPACED_FONT` and `LOOM_SERIF_FONT` pick others), whose metrics are close but not equal, so widths, wraps and line heights differ by a few per cent. The parity checks above install SF Pro from the Mac into the container only to separate font differences from renderer differences; it is never committed or shipped.
3. **SF Symbols.** Pages that use symbols need a replacement set on Linux, or symbols drawn from Loom's own vector data.
4. **Blur and materials.** In windows, backdrops are blurred on the GPU. Shots still blur them on the CPU, a three-box Gaussian over the pixels under the layer. Materials that the Mac blends with the desktop behind the window blur the page instead, since a Cairo surface cannot see behind the window.
5. **GPU.** Done for windows: GSK render nodes, drawn by GTK with OpenGL or Vulkan. The scene is rebuilt each frame from the layer tree, which is cheap, since only changed contents are rasterised again. When Loom's own LoomCoreAnimation lands, the same builder should read its layers instead of `LoomCoreLayer`.
6. **Layer shadows.** Settled: a Mac on-screen capture draws a layer's shadow where Linux does (below the layer for a positive `y`, rows 594 to 885 against Linux's 596 to 883 for the same page). The Mac's `loomc shot` is what differs, since `CALayer.render(in:)` draws shadows half as wide and on the other side.
7. **Shared warnings.** On Linux, as on Windows, corelibs Dispatch takes `@Sendable` closures, and `LoomUI` gets ten concurrency warnings in `Flatten`, `Layers`, `LoomView`, `FrameCommit` and `ImagePipeline`. They are in shared code and left for its owners.
