# LoomLinux

The Linux projection Loom's Linux host builds on: Pango and HarfBuzz text, Cairo drawing, GdkPixbuf image decoding and a GTK4 window, behind a Swift API with no pointers in it. It plays the part `LoomWindows` plays for the Windows host, so that the raw-pointer code C libraries need stays out of Loom, whose rule is that it adds none.

Loom's manifest depends on it as `../LoomLinux` on Linux only.
