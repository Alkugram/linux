#include "alkudesktop.h"
#include <dlfcn.h>
#include <gtk/gtk.h>
#include <string.h>

// Xlib's, as far as they are used here (its headers are not needed to run GTK).
typedef unsigned long XID_;
typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    void *display;
    XID_ window;
    unsigned long message_type;
    int format;
    long data[5];
} client_message;
typedef union { client_message client; long pad[24]; } any_event;

static struct {
    int tried;
    XID_ (*xid)(GdkSurface *);
    void *(*display)(GdkDisplay *);
    XID_ (*root)(void *);
    unsigned long (*atom)(void *, const char *, int);
    int (*send)(void *, XID_, int, long, any_event *);
    int (*move)(void *, XID_, int, int);
    int (*translate)(void *, XID_, XID_, int, int, int *, int *, XID_ *);
    int (*flush)(void *);
    int (*property)(void *, XID_, unsigned long, long, long, int, unsigned long, unsigned long *, int *, unsigned long *, unsigned long *, unsigned char **);
    int (*release)(void *);
} x11;

/// The surface on X11, or NULL.
static GdkSurface *surface_on_x11(void *window, void **display) {
    GdkSurface *surface = window ? gtk_native_get_surface(GTK_NATIVE(window)) : NULL;
    if (!surface || !gdk_surface_get_mapped(surface)) return NULL;
    if (strcmp(G_OBJECT_TYPE_NAME(gdk_surface_get_display(surface)), "GdkX11Display")) return NULL;
    if (!x11.tried) {
        x11.tried = 1;
        void *lib = dlopen("libX11.so.6", RTLD_LAZY);
        *(void **)&x11.xid = dlsym(RTLD_DEFAULT, "gdk_x11_surface_get_xid");
        *(void **)&x11.display = dlsym(RTLD_DEFAULT, "gdk_x11_display_get_xdisplay");
        if (lib) {
            *(void **)&x11.root = dlsym(lib, "XDefaultRootWindow");
            *(void **)&x11.atom = dlsym(lib, "XInternAtom");
            *(void **)&x11.send = dlsym(lib, "XSendEvent");
            *(void **)&x11.move = dlsym(lib, "XMoveWindow");
            *(void **)&x11.translate = dlsym(lib, "XTranslateCoordinates");
            *(void **)&x11.flush = dlsym(lib, "XFlush");
            *(void **)&x11.property = dlsym(lib, "XGetWindowProperty");
            *(void **)&x11.release = dlsym(lib, "XFree");
        }
    }
    if (!x11.xid || !x11.display || !x11.root || !x11.atom || !x11.send || !x11.move || !x11.translate || !x11.flush || !x11.property || !x11.release) return NULL;
    *display = x11.display(gdk_surface_get_display(surface));
    return surface;
}

static void state(void *display, XID_ window, const char *first, const char *second) {
    any_event event;
    memset(&event, 0, sizeof event);
    event.client.type = 33; // ClientMessage
    event.client.window = window;
    event.client.message_type = x11.atom(display, "_NET_WM_STATE", 0);
    event.client.format = 32;
    event.client.data[0] = 1; // add
    event.client.data[1] = (long)x11.atom(display, first, 0);
    event.client.data[2] = second ? (long)x11.atom(display, second, 0) : 0;
    event.client.data[3] = 1; // an ordinary program
    x11.send(display, x11.root(display), 0, 1L << 20 | 1L << 19, &event); // SubstructureRedirect, SubstructureNotify
}

/// Whether a window manager says that it can keep windows above (_NET_SUPPORTED).
static int manager_can(void *display) {
    unsigned long type = 0, count = 0, left = 0, above = x11.atom(display, "_NET_WM_STATE_ABOVE", 0);
    int format = 0, found = 0;
    unsigned char *data = NULL;
    if (x11.property(display, x11.root(display), x11.atom(display, "_NET_SUPPORTED", 0), 0, 4096, 0, 4 /* XA_ATOM */, &type, &format, &count, &left, &data) == 0 && data) {
        if (format == 32) for (unsigned long i = 0; i < count; i++) if (((unsigned long *)data)[i] == above) found = 1;
        x11.release(data);
    }
    return found;
}

int alkudesktop_keep_above(void *window) {
    void *display;
    GdkSurface *surface = surface_on_x11(window, &display);
    if (!surface || !manager_can(display)) return -1;
    XID_ id = x11.xid(surface);
    state(display, id, "_NET_WM_STATE_ABOVE", "_NET_WM_STATE_STICKY");
    state(display, id, "_NET_WM_STATE_SKIP_TASKBAR", "_NET_WM_STATE_SKIP_PAGER");
    x11.flush(display);
    return 0;
}

int alkudesktop_place(void *window, int *x, int *y) {
    void *display;
    GdkSurface *surface = surface_on_x11(window, &display);
    if (!surface) return -1;
    int px = 0, py = 0, scale = gdk_surface_get_scale_factor(surface);
    XID_ child;
    if (!x11.translate(display, x11.xid(surface), x11.root(display), 0, 0, &px, &py, &child)) return -1;
    *x = px / scale;
    *y = py / scale;
    return 0;
}

int alkudesktop_move(void *window, int x, int y) {
    void *display;
    GdkSurface *surface = surface_on_x11(window, &display);
    if (!surface) return -1;
    int scale = gdk_surface_get_scale_factor(surface);
    x11.move(display, x11.xid(surface), x * scale, y * scale);
    x11.flush(display);
    return 0;
}

int alkudesktop_screen(void *window, int *x, int *y, int *width, int *height) {
    GdkSurface *surface = window ? gtk_native_get_surface(GTK_NATIVE(window)) : NULL;
    GdkMonitor *monitor = surface ? gdk_display_get_monitor_at_surface(gdk_surface_get_display(surface), surface) : NULL;
    if (!monitor) return -1;
    GdkRectangle r;
    gdk_monitor_get_geometry(monitor, &r);
    *x = r.x; *y = r.y; *width = r.width; *height = r.height;
    return 0;
}

int alkudesktop_drag(void *window, int edge, double x, double y) {
    GdkSurface *surface = window ? gtk_native_get_surface(GTK_NATIVE(window)) : NULL;
    if (!surface || !GDK_IS_TOPLEVEL(surface) || !gdk_surface_get_mapped(surface)) return -1;
    GdkSeat *seat = gdk_display_get_default_seat(gdk_surface_get_display(surface));
    GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!pointer) return -1;
    if (edge < 0) gdk_toplevel_begin_move(GDK_TOPLEVEL(surface), pointer, 1, x, y, GDK_CURRENT_TIME);
    else gdk_toplevel_begin_resize(GDK_TOPLEVEL(surface), (GdkSurfaceEdge)edge, pointer, 1, x, y, GDK_CURRENT_TIME);
    return 0;
}

static void (*animations_changed)(void);
static void on_animations(GObject *settings, GParamSpec *spec, gpointer data) {
    (void)settings; (void)spec; (void)data;
    if (animations_changed) animations_changed();
}

int alkudesktop_animations(void (*changed)(void)) {
    GtkSettings *settings = gtk_settings_get_default();
    if (!settings) return -1;
    if (changed && !animations_changed) g_signal_connect(settings, "notify::gtk-enable-animations", G_CALLBACK(on_animations), NULL);
    if (changed) animations_changed = changed;
    gboolean on = TRUE;
    g_object_get(settings, "gtk-enable-animations", &on, NULL);
    return on ? 1 : 0;
}

int alkudesktop_unseen(void) {
    GListModel *windows = gtk_window_get_toplevels();
    for (guint i = 0; i < g_list_model_get_n_items(windows); i++) {
        GtkWidget *window = g_list_model_get_item(windows, i);
        g_object_unref(window); // the list holds it
        if (!gtk_widget_get_mapped(window)) continue;
        GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(window));
        if (!surface || !GDK_IS_TOPLEVEL(surface)) continue;
        GdkToplevelState state = gdk_toplevel_get_state(GDK_TOPLEVEL(surface)), away = GDK_TOPLEVEL_STATE_MINIMIZED;
#if GTK_CHECK_VERSION(4, 12, 0)
        away |= GDK_TOPLEVEL_STATE_SUSPENDED;
#endif
        if (!(state & away)) return 0;
    }
    return 1;
}
