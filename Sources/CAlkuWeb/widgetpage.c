#include "alkuwidgetpage.h"
#include "alkuweb.h"
#include <dlfcn.h>
#include <gtk/gtk.h>
#include <stdlib.h>
#include <string.h>

static struct {
    GType (*webkit_web_view_get_type)(void);
    void *(*webkit_network_session_new_ephemeral)(void);
    void *(*webkit_user_content_manager_new)(void);
    gboolean (*webkit_user_content_manager_register_script_message_handler)(void *, const char *, const char *);
    void (*webkit_user_content_manager_add_script)(void *, void *);
    void (*webkit_user_content_manager_add_filter)(void *, void *);
    void *(*webkit_user_script_new)(const char *, int, int, const char *const *, const char *const *);
    void (*webkit_user_script_unref)(void *);
    void *(*webkit_user_content_filter_store_new)(const char *);
    void (*webkit_user_content_filter_store_save)(void *, const char *, GBytes *, GCancellable *, GAsyncReadyCallback, gpointer);
    void *(*webkit_user_content_filter_store_save_finish)(void *, GAsyncResult *, GError **);
    void *(*webkit_settings_new)(void);
    void (*webkit_web_view_load_html)(void *, const char *, const char *);
    void (*webkit_web_view_stop_loading)(void *);
    void (*webkit_web_view_set_background_color)(void *, const GdkRGBA *);
    void (*webkit_web_view_evaluate_javascript)(void *, const char *, gssize, const char *, const char *, GCancellable *, GAsyncReadyCallback, gpointer);
    void *(*webkit_web_view_evaluate_javascript_finish)(void *, GAsyncResult *, GError **);
    void (*webkit_web_view_get_snapshot)(void *, int, int, GCancellable *, GAsyncReadyCallback, gpointer);
    GdkTexture *(*webkit_web_view_get_snapshot_finish)(void *, GAsyncResult *, GError **);
    void (*webkit_policy_decision_use)(void *);
    void (*webkit_policy_decision_ignore)(void *);
    void (*webkit_permission_request_deny)(void *);
    void (*webkit_file_chooser_request_cancel)(void *);
    void (*webkit_authentication_request_cancel)(void *);
    void (*webkit_download_cancel)(void *);
    char *(*jsc_value_to_string)(void *);
    gboolean (*jsc_value_to_boolean)(void *);
} wk;

static int load(void) {
    static int loaded;
    if (loaded) return 1;
    if (alkuweb_load()) return 0;
    void *library = dlopen("libwebkitgtk-6.0.so.4", RTLD_NOW | RTLD_LOCAL);
    if (!library) return 0;
#define LOAD(name) wk.name = (__typeof__(wk.name))dlsym(library, #name); if (!wk.name) return 0;
    LOAD(webkit_web_view_get_type) LOAD(webkit_network_session_new_ephemeral) LOAD(webkit_user_content_manager_new)
    LOAD(webkit_user_content_manager_register_script_message_handler) LOAD(webkit_user_content_manager_add_script) LOAD(webkit_user_content_manager_add_filter)
    LOAD(webkit_user_script_new) LOAD(webkit_user_script_unref) LOAD(webkit_user_content_filter_store_new) LOAD(webkit_user_content_filter_store_save)
    LOAD(webkit_user_content_filter_store_save_finish) LOAD(webkit_settings_new) LOAD(webkit_web_view_load_html)
    LOAD(webkit_web_view_stop_loading) LOAD(webkit_web_view_set_background_color) LOAD(webkit_web_view_evaluate_javascript) LOAD(webkit_web_view_evaluate_javascript_finish)
    LOAD(webkit_web_view_get_snapshot) LOAD(webkit_web_view_get_snapshot_finish) LOAD(webkit_policy_decision_use) LOAD(webkit_policy_decision_ignore)
    LOAD(webkit_permission_request_deny) LOAD(webkit_file_chooser_request_cancel) LOAD(webkit_authentication_request_cancel) LOAD(webkit_download_cancel)
    LOAD(jsc_value_to_string) LOAD(jsc_value_to_boolean)
#undef LOAD
    loaded = 1;
    return 1;
}

struct alkuwidgetpage {
    alkuwidgetpage_callbacks callbacks;
    int references; // the owner and each call WebKit has not answered
    int closed, failed, opened, visible;
    GtkWidget *area, *view;
    char *document;
    int dark, x, y, width, height;
    // Pictures: taken while something may move, about 30 a second.
    gint64 hot;
    guint timer;
    int taking, asking;
    guchar *pixels;
    int pixel_width, pixel_height;
};

static void *block_all; // the compiled rule, kept for every page
static const char rules[] = "[{\"trigger\":{\"url-filter\":\".*\"},\"action\":{\"type\":\"block\"}}]";

static void release(alkuwidgetpage *p) {
    if (--p->references) return;
    g_free(p->document);
    g_free(p->pixels);
    g_free(p);
}

static void fail(alkuwidgetpage *p, const char *reason) {
    if (p->closed || p->failed) return;
    p->failed = 1;
    p->callbacks.failed(p->callbacks.context, reason);
}

// MARK: Pictures

static void on_picture(GObject *view, GAsyncResult *result, gpointer data) {
    alkuwidgetpage *p = data;
    GdkTexture *texture = wk.webkit_web_view_get_snapshot_finish(view, result, NULL);
    p->taking = 0;
    if (texture && !p->closed && !p->failed) {
        int width = gdk_texture_get_width(texture), height = gdk_texture_get_height(texture);
        gsize size = (gsize)width * height * 4;
        guchar *pixels = g_malloc(size);
        gdk_texture_download(texture, pixels, (gsize)width * 4);
        if (width != p->pixel_width || height != p->pixel_height || memcmp(pixels, p->pixels, size)) {
            g_free(p->pixels);
            p->pixels = pixels;
            p->pixel_width = width;
            p->pixel_height = height;
            p->callbacks.picture(p->callbacks.context, pixels, width, height);
        } else g_free(pixels);
    }
    if (texture) g_object_unref(texture);
    release(p);
}

static void wake(alkuwidgetpage *p);
static void on_moving(GObject *view, GAsyncResult *result, gpointer data) {
    alkuwidgetpage *p = data;
    void *value = wk.webkit_web_view_evaluate_javascript_finish(view, result, NULL);
    p->asking = 0;
    if (value && wk.jsc_value_to_boolean(value)) wake(p);
    if (value) g_object_unref(value);
    release(p);
}

static gboolean on_timer(gpointer data) {
    alkuwidgetpage *p = data;
    if (p->closed || p->failed || !p->visible) { p->timer = 0; return G_SOURCE_REMOVE; }
    if (!p->taking) {
        p->taking = 1;
        p->references++;
        // The seen part, on a clear background.
        wk.webkit_web_view_get_snapshot(p->view, 0, 2, NULL, on_picture, p);
    }
    if (g_get_monotonic_time() < p->hot) return G_SOURCE_CONTINUE;
    p->timer = 0;
    // Still for a while: only an animation of the page's own goes on without word from the widget.
    if (!p->asking) {
        p->asking = 1;
        p->references++;
        wk.webkit_web_view_evaluate_javascript(p->view, "document.getAnimations().some(function (a) { return a.playState === 'running'; })", -1, NULL, NULL, NULL, on_moving, p);
    }
    return G_SOURCE_REMOVE;
}

static void wake(alkuwidgetpage *p) {
    if (p->closed || p->failed || !p->visible) return;
    p->hot = g_get_monotonic_time() + 400000;
    if (!p->timer) p->timer = g_timeout_add(33, on_timer, p);
}

// MARK: The page

static void on_message(void *manager, void *value, alkuwidgetpage *p) {
    (void)manager;
    if (p->closed || p->failed) return;
    char *text = wk.jsc_value_to_string(value);
    if (text) p->callbacks.message(p->callbacks.context, text);
    g_free(text);
}

static gboolean on_policy(void *view, void *decision, int type, alkuwidgetpage *p) {
    (void)view;
    // The document is opened once, from memory; nothing else is ever opened.
    if (type == 0 && !p->opened) { p->opened = 1; wk.webkit_policy_decision_use(decision); }
    else if (type == 2 && p->opened == 1) { p->opened = 2; wk.webkit_policy_decision_use(decision); }
    else wk.webkit_policy_decision_ignore(decision);
    return TRUE;
}

static gboolean deny_permission(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_permission_request_deny(request); return TRUE; }
static gboolean deny_files(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_file_chooser_request_cancel(request); return TRUE; }
static gboolean deny_login(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_authentication_request_cancel(request); return TRUE; }
static gboolean refuse(void) { return TRUE; }
static void *no_window(void) { return NULL; }
static void on_download(void *session, void *download, void *data) { (void)session; (void)data; wk.webkit_download_cancel(download); }
static void on_crash(void *view, int reason, alkuwidgetpage *p) { (void)view; (void)reason; fail(p, "terminated"); }
static gboolean on_load_failed(void *view, int event, const char *uri, GError *error, alkuwidgetpage *p) { (void)view; (void)event; (void)uri; (void)error; fail(p, "load"); return TRUE; }
static gboolean on_pointer(GtkEventController *controller, GdkEvent *event, alkuwidgetpage *p) {
    (void)controller;
    GdkEventType type = gdk_event_get_event_type(event);
    double x, y, left = 0, top = 0;
    if (type == GDK_MOTION_NOTIFY && gdk_event_get_position(event, &x, &y)) {
        GtkNative *native = gtk_widget_get_native(p->area);
        graphene_point_t at;
        if (native) gtk_native_get_surface_transform(native, &left, &top);
        if (native && gtk_widget_compute_point(GTK_WIDGET(native), p->area, &GRAPHENE_POINT_INIT((float)(x - left), (float)(y - top)), &at)) p->callbacks.pointer(p->callbacks.context, at.x, at.y);
    }
    if (p->closed) return TRUE;
    // GTK looks for what is under the pointer only when it moves: a press right after is not for a covered page.
    if (type == GDK_BUTTON_PRESS && !gtk_widget_get_can_target(p->view)) return TRUE;
    wake(p);
    return FALSE;
}

// RendererWebView.hardeningScript: the renderer uses none of these.
static const char hardening[] =
    "(function () { for (const k of ['fetch', 'XMLHttpRequest', 'WebSocket', 'WebTransport', 'EventSource', 'RTCPeerConnection', 'webkitRTCPeerConnection', 'Worker', 'SharedWorker', 'importScripts', 'open']) {"
    " try { Object.defineProperty(window, k, { value: undefined, writable: false, configurable: false }); } catch (e) {} }"
    " try { Object.defineProperty(navigator, 'sendBeacon', { value: undefined, writable: false, configurable: false }); } catch (e) {} })();";

// A script that stands inside <script>…</script>.
static char *embedded(const char *script) {
    GString *out = g_string_sized_new(strlen(script) + 64);
    for (const char *s = script; *s; s++) {
        if (!g_ascii_strncasecmp(s, "</script", 8)) { g_string_append(out, "<\\/"); s++; }
        else if (!strncmp(s, "<!--", 4)) { g_string_append(out, "<\\!"); s++; }
        else g_string_append_c(out, *s);
    }
    return g_string_free(out, FALSE);
}

static void open_document(alkuwidgetpage *p) {
    void *manager = NULL;
    g_object_get(p->view, "user-content-manager", &manager, NULL);
    wk.webkit_user_content_manager_add_filter(manager, block_all);
    g_object_unref(manager);
    // An origin of its own.
    char *uuid = g_uuid_string_random(), *base = g_strdup_printf("tgwidget://w-%s/", uuid);
    wk.webkit_web_view_load_html(p->view, p->document, base);
    g_free(base);
    g_free(uuid);
    g_clear_pointer(&p->document, g_free);
}

static void on_rules(GObject *store, GAsyncResult *result, gpointer data) {
    alkuwidgetpage *p = data;
    void *filter = wk.webkit_user_content_filter_store_save_finish(store, result, NULL);
    if (filter && !block_all) block_all = filter;
    if (!p->closed) {
        // Without its rule the page is not opened.
        if (block_all) open_document(p); else fail(p, "load");
    }
    release(p);
}

static GtkWidget *drawing_area(GtkWidget *widget) {
    if (!widget || GTK_IS_DRAWING_AREA(widget)) return widget;
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child)) {
        GtkWidget *found = drawing_area(child);
        if (found) return found;
    }
    return NULL;
}

alkuwidgetpage *alkuwidgetpage_new(void *window, const char *renderer, int dark, const char *folder, alkuwidgetpage_callbacks callbacks) {
    GtkWidget *area = drawing_area(gtk_window_get_child(GTK_WINDOW(window)));
    if (!area || !load()) return NULL;
    alkuwidgetpage *p = g_new0(alkuwidgetpage, 1);
    p->callbacks = callbacks;
    p->references = 1;
    p->area = area;
    p->dark = dark;
    p->visible = 1;

    char *script = embedded(renderer), *one = g_uuid_string_random(), *two = g_uuid_string_random(), *nonce = g_strconcat(one, two, NULL);
    p->document = g_strdup_printf("<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'nonce-%s'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:;"
        " connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; form-action 'none'; base-uri 'none'\">"
        "<meta http-equiv=\"x-dns-prefetch-control\" content=\"off\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        "<style id=\"alku-scheme\">@layer tw-ua{:where(html){color-scheme:%s}}</style><script nonce=\"%s\">%s</script></head><body></body></html>", nonce, dark ? "dark" : "light", nonce, script);
    g_free(script); g_free(one); g_free(two); g_free(nonce);

    void *session = wk.webkit_network_session_new_ephemeral();
    g_signal_connect(session, "download-started", G_CALLBACK(on_download), NULL);
    void *manager = wk.webkit_user_content_manager_new();
    wk.webkit_user_content_manager_register_script_message_handler(manager, "tw", NULL);
    g_signal_connect(manager, "script-message-received::tw", G_CALLBACK(on_message), p);
    void *first = wk.webkit_user_script_new(hardening, 0, 0, NULL, NULL);
    wk.webkit_user_content_manager_add_script(manager, first);
    wk.webkit_user_script_unref(first);

    void *settings = wk.webkit_settings_new();
    g_object_set(settings, "allow-file-access-from-file-urls", FALSE, "allow-universal-access-from-file-urls", FALSE, "allow-top-navigation-to-data-urls", FALSE,
                 "enable-developer-extras", FALSE, "javascript-can-access-clipboard", FALSE, "javascript-can-open-windows-automatically", FALSE,
                 "enable-media-stream", FALSE, "enable-webrtc", FALSE, "enable-encrypted-media", FALSE, "enable-webaudio", FALSE, "enable-webgl", FALSE,
                 "enable-fullscreen", FALSE, "enable-html5-database", FALSE, "enable-html5-local-storage", FALSE, "enable-page-cache", FALSE,
                 "enable-back-forward-navigation-gestures", FALSE, "enable-write-console-messages-to-stdout", FALSE, NULL);

    p->view = g_object_ref_sink(g_object_new(wk.webkit_web_view_get_type(), "network-session", session, "user-content-manager", manager, "settings", settings, NULL));
    g_object_unref(session);
    g_object_unref(manager);
    g_object_unref(settings);
    GdkRGBA clear = { 0, 0, 0, 0 };
    wk.webkit_web_view_set_background_color(p->view, &clear);
    g_signal_connect(p->view, "decide-policy", G_CALLBACK(on_policy), p);
    g_signal_connect(p->view, "permission-request", G_CALLBACK(deny_permission), NULL);
    g_signal_connect(p->view, "run-file-chooser", G_CALLBACK(deny_files), NULL);
    g_signal_connect(p->view, "authenticate", G_CALLBACK(deny_login), NULL);
    g_signal_connect(p->view, "script-dialog", G_CALLBACK(refuse), NULL);
    g_signal_connect(p->view, "show-notification", G_CALLBACK(refuse), NULL);
    g_signal_connect(p->view, "context-menu", G_CALLBACK(refuse), NULL);
    g_signal_connect(p->view, "print", G_CALLBACK(refuse), NULL);
    g_signal_connect(p->view, "create", G_CALLBACK(no_window), NULL);
    g_signal_connect(p->view, "web-process-terminated", G_CALLBACK(on_crash), p);
    g_signal_connect(p->view, "load-failed", G_CALLBACK(on_load_failed), p);

    // Widgets have no keyboard, the wheel scrolls the chat, and the other buttons are the chat's.
    gtk_widget_set_can_focus(p->view, FALSE);
    gtk_widget_set_focusable(p->view, FALSE);
    gtk_widget_set_can_target(p->view, FALSE);
    GListModel *controllers = gtk_widget_observe_controllers(p->view);
    for (guint i = 0; i < g_list_model_get_n_items(controllers); i++) {
        GtkEventController *controller = g_list_model_get_item(controllers, i);
        if (GTK_IS_EVENT_CONTROLLER_SCROLL(controller) || GTK_IS_EVENT_CONTROLLER_KEY(controller)) gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_NONE);
        else if (GTK_IS_GESTURE_CLICK(controller)) gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(controller), GDK_BUTTON_PRIMARY);
        g_object_unref(controller);
    }
    g_object_unref(controllers);
    GtkEventController *pointer = gtk_event_controller_legacy_new();
    gtk_event_controller_set_propagation_phase(pointer, GTK_PHASE_CAPTURE);
    g_signal_connect(pointer, "event", G_CALLBACK(on_pointer), p);
    gtk_widget_add_controller(p->view, pointer);
    // A drawing area draws none of its children: the page lives there, laid out, and is not seen.
    gtk_widget_set_parent(p->view, area);

    if (block_all) open_document(p);
    else {
        g_mkdir_with_parents(folder, 0700);
        void *store = wk.webkit_user_content_filter_store_new(folder);
        GBytes *bytes = g_bytes_new_static(rules, sizeof rules - 1);
        p->references++;
        wk.webkit_user_content_filter_store_save(store, "nothing", bytes, NULL, on_rules, p);
        g_object_unref(store);
        g_bytes_unref(bytes);
    }
    return p;
}

void alkuwidgetpage_send(alkuwidgetpage *p, const char *json) {
    if (p->closed || p->failed) return;
    GString *script = g_string_new("__twReceive(\"");
    for (const unsigned char *s = (const unsigned char *)json; *s; s++) {
        if (*s == '"' || *s == '\\') { g_string_append_c(script, '\\'); g_string_append_c(script, (char)*s); }
        else if (*s < 0x20 || *s == '<') g_string_append_printf(script, "\\u%04x", *s);
        else if (s[0] == 0xe2 && s[1] == 0x80 && (s[2] == 0xa8 || s[2] == 0xa9)) { g_string_append_printf(script, "\\u20%x", s[2] - 0x80); s += 2; }
        else g_string_append_c(script, (char)*s);
    }
    g_string_append(script, "\");undefined");
    wk.webkit_web_view_evaluate_javascript(p->view, script->str, (gssize)script->len, NULL, NULL, NULL, NULL, NULL);
    g_string_free(script, TRUE);
    wake(p);
}

void alkuwidgetpage_scheme(alkuwidgetpage *p, int dark) {
    if (p->closed || p->failed || p->dark == dark) return;
    p->dark = dark;
    wk.webkit_web_view_evaluate_javascript(p->view, dark ? "document.getElementById('alku-scheme').textContent='@layer tw-ua{:where(html){color-scheme:dark}}';undefined"
        : "document.getElementById('alku-scheme').textContent='@layer tw-ua{:where(html){color-scheme:light}}';undefined", -1, NULL, NULL, NULL, NULL, NULL);
    wake(p);
}

void alkuwidgetpage_place(alkuwidgetpage *p, double x, double y, int width, int height) {
    if (p->closed || width < 1 || height < 1) return;
    int left = (int)(x + 0.5), top = (int)(y + (y < 0 ? -0.5 : 0.5));
    if (left == p->x && top == p->y && width == p->width && height == p->height) return;
    int resized = width != p->width || height != p->height, unused;
    p->x = left; p->y = top; p->width = width; p->height = height;
    gtk_widget_measure(p->view, GTK_ORIENTATION_HORIZONTAL, -1, &unused, &unused, NULL, NULL);
    gtk_widget_measure(p->view, GTK_ORIENTATION_VERTICAL, width, &unused, &unused, NULL, NULL);
    GtkAllocation place = { left, top, width, height };
    gtk_widget_size_allocate(p->view, &place, -1);
    if (resized) wake(p);
}

void alkuwidgetpage_touchable(alkuwidgetpage *p, int on) { if (!p->closed && gtk_widget_get_can_target(p->view) != on) gtk_widget_set_can_target(p->view, on); }

void alkuwidgetpage_visible(alkuwidgetpage *p, int on) {
    if (p->closed || p->visible == on) return;
    p->visible = on;
    gtk_widget_set_visible(p->view, on);
    if (!on) return;
    // A widget that was hidden has lost its place.
    int width = p->width, height = p->height;
    p->width = p->height = 0;
    alkuwidgetpage_place(p, p->x, p->y, width, height);
    wake(p);
}

void alkuwidgetpage_free(alkuwidgetpage *p) {
    if (p->closed) return;
    p->closed = 1;
    if (p->timer) g_source_remove(p->timer);
    void *manager = NULL;
    g_object_get(p->view, "user-content-manager", &manager, NULL);
    g_signal_handlers_disconnect_by_data(manager, p);
    g_object_unref(manager);
    g_signal_handlers_disconnect_by_data(p->view, p);
    wk.webkit_web_view_stop_loading(p->view);
    if (gtk_widget_get_parent(p->view)) gtk_widget_unparent(p->view);
    g_clear_object(&p->view);
    release(p);
}
