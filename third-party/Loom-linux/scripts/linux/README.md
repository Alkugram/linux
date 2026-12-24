# Building Loom on Linux

The scripts here build and test Loom in a Linux container on any machine with Docker (or Podman: `LOOM_CONTAINER=podman`). The image is `swift:6.4-noble` with the GTK4, Cairo, Pango and HarfBuzz development packages, Broadway and Xvfb, Inter and Noto fonts, and copies of glib's pkg-config files without `-pthread`, which SwiftPM refuses. It runs natively on arm64 and x86_64.

The Linux host needs the sibling package `LoomLinux` next to this checkout (`../LoomLinux`); `run.sh` mounts it at `/LoomLinux`.

```sh
scripts/linux/test.sh                       # build everything that builds on Linux, with tests, and run them
scripts/linux/run.sh 'swift build --scratch-path /build/debug-tree'   # any command, in /loom
scripts/linux/run.sh '/build/debug-tree/debug/loomc shot page.loom page-linux.png'
scripts/linux/run.sh 'python3 /loom/scripts/linux/compare.py page-mac.png page-linux.png page-diff.png'
```

`run.sh` builds the image from this folder's `Dockerfile` the first time (its tag follows the Dockerfile's checksum, so a changed Dockerfile builds a new image), mounts the checkout at `/loom` and keeps build products in the Docker volume `loom-linux-build`, mounted at `/build`, so they stay out of the checkout's `.build`, which belongs to the Mac. `LOOM_RUN_ARGS` passes extra `docker run` arguments, such as `-p 8085:8085` for GTK's Broadway backend.

## A window, seen in a browser

GTK's Broadway backend draws windows into a web page, so the Linux host can be used from the Mac without a Linux desktop:

```sh
LOOM_RUN_ARGS="-p 8085:8085" scripts/linux/run.sh 'gtk4-broadwayd --address 0.0.0.0 --port 8085 :5 & sleep 1; GDK_BACKEND=broadway BROADWAY_DISPLAY=:5 /build/debug-tree/debug/loomlinux page.loom'
```

then open <http://localhost:8085>. Broadway paces frames by the browser's replies, so animation there is slower than on a desktop, and it sends wheel steps, not touchpad scrolling. `LOOM_LINUX_FPS=1` prints frames per second; `LOOM_LINUX_DEBUG=1` prints the key, text and scroll events GTK delivers. `loomlinux` also takes `--shot out.png`, `--tap <id>`, `--run <seconds>` and `--bench <frames>` for checks without a browser. The tests run under Xvfb, whose frame clock ticks like a desktop's.

`compare.py` prints the mean channel difference of two PNGs of the same size and the share of pixels that differ by more than 24/255, and writes the two side by side with a third panel that marks those pixels in red. To compare with the Mac's font rather than Inter, copy SF Pro into the container's `~/.fonts` and set `LOOM_TEXT_FONT="System Font"`; never commit the font.

Checked on 2026-12-22, Apple Silicon Mac, Docker Desktop 29.4, on top of `windows-port`: `LoomTests` (529) and `LoomUICoreTests` (333) run with 1 skipped and none failed, and the 39 `LoomUILinuxTests` (render, text, PNG, glass, GPU composition against the software frame, and a window under Xvfb: clicks, animation, text input and composition, styled text, pasted files, spoiler dust, menus in popovers, the edit menu, drops, touchpad scrolling, subclassing) pass, the window tests also at `GDK_SCALE=2`. The build's only warnings are the files `LoomTools`, `LoomAssetWire` and `LoomAssetClient` leave out on non-Apple hosts, as on Windows, and ten concurrency warnings in shared `LoomUI` code.
