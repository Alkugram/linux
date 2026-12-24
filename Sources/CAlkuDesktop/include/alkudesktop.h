#ifndef ALKUDESKTOP_H
#define ALKUDESKTOP_H

/// What a small window over the others needs from the desktop and GTK 4 has no call for. A `window` is a GtkWindow that is on the
/// screen. Everything X11 is looked up at run time in what GTK has loaded, so nothing new is linked.

/// Keeps a window above the others and on every workspace, out of the task bar (_NET_WM_STATE, asked of the window manager).
/// Returns 0 when asked, -1 where a program cannot (Wayland has no protocol for it, or there is no window manager to ask).
int alkudesktop_keep_above(void *window);
/// Its place on the screen, in GTK's points; -1 where a program is not told (Wayland).
int alkudesktop_place(void *window, int *x, int *y);
int alkudesktop_move(void *window, int x, int y);
/// The screen its middle is on.
int alkudesktop_screen(void *window, int *x, int *y, int *width, int *height);

/// The desktop takes over the window with the button that is down at x, y of it: moves it (edge -1), or resizes it by an edge
/// (GdkSurfaceEdge: 0 to 7 from the upper left to the lower right). Works on X11 and Wayland. Returns 0 when it was asked.
int alkudesktop_drag(void *window, int edge, double x, double y);

/// The desktop's "animations" switch (gtk-enable-animations): 1 on, 0 off, -1 without a display. `changed` is told of every change.
int alkudesktop_animations(void (*changed)(void));

/// 1 while none of the program's windows can be seen: closed to the tray, minimized, or wholly out of sight where the desktop
/// tells it (GDK_TOPLEVEL_STATE_SUSPENDED: other workspaces, covered windows on Wayland, a locked screen).
int alkudesktop_unseen(void);
#endif
