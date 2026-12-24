#include "webwin.h"
#include <dlfcn.h>
#include <gtk/gtk.h>
#include <stdio.h>
#include <string.h>

// WebKitGTK 6.0's functions, by the types of its headers with every WebKit object as a plain pointer.
static struct {
    GType (*webkit_web_view_get_type)(void);
    void *(*webkit_network_session_new)(const char *, const char *);
    void *(*webkit_network_session_new_ephemeral)(void);
    void *(*webkit_user_content_manager_new)(void);
    gboolean (*webkit_user_content_manager_register_script_message_handler)(void *, const char *, const char *);
    void (*webkit_user_content_manager_add_script)(void *, void *);
    void *(*webkit_user_script_new)(const char *, int, int, const char *const *, const char *const *);
    void *(*webkit_user_script_new_for_world)(const char *, int, int, const char *, const char *const *, const char *const *);
    void (*webkit_user_script_unref)(void *);
    void *(*webkit_settings_new)(void);
    void *(*webkit_website_policies_new_with_policies)(const char *, ...);
    void *(*webkit_settings_get_all_features)(void);
    size_t (*webkit_feature_list_get_length)(void *);
    void *(*webkit_feature_list_get)(void *, size_t);
    void (*webkit_feature_list_unref)(void *);
    const char *(*webkit_feature_get_identifier)(void *);
    void (*webkit_settings_set_feature_enabled)(void *, void *, gboolean);
    void (*webkit_web_view_load_uri)(void *, const char *);
    void (*webkit_web_view_load_html)(void *, const char *, const char *);
    void (*webkit_web_view_reload)(void *);
    const char *(*webkit_web_view_get_uri)(void *);
    void (*webkit_web_view_set_background_color)(void *, const GdkRGBA *);
    void (*webkit_web_view_evaluate_javascript)(void *, const char *, gssize, const char *, const char *, GCancellable *, GAsyncReadyCallback, gpointer);
    void (*webkit_policy_decision_use)(void *);
    void (*webkit_policy_decision_ignore)(void *);
    void *(*webkit_navigation_policy_decision_get_navigation_action)(void *);
    void *(*webkit_navigation_action_get_request)(void *);
    gboolean (*webkit_navigation_action_is_user_gesture)(void *);
    const char *(*webkit_uri_request_get_uri)(void *);
    gboolean (*webkit_response_policy_decision_is_mime_type_supported)(void *);
    void (*webkit_permission_request_deny)(void *);
    void (*webkit_file_chooser_request_cancel)(void *);
    void (*webkit_download_cancel)(void *);
    void *(*webkit_web_view_download_uri)(void *, const char *);
    void (*webkit_download_set_destination)(void *, const char *);
    void *(*webkit_download_get_response)(void *);
    unsigned (*webkit_uri_response_get_status_code)(void *);
    const char *(*webkit_uri_response_get_uri)(void *);
    char *(*jsc_value_to_string)(void *);
} wk;

struct webwin {
    alkuweb_callbacks callbacks;
    GtkWidget *window, *view, *header, *menu, *size_item, *site, *back, *settings, *bottom, *main_button, *secondary_button;
    GtkCssProvider *css;
    char main_style[160], secondary_style[160], background[8];
    GdkPaintable *paintable;
    GCancellable *dialogs; // ends the open ones
    int width, height, closed, fullscreen, large, player;
    char *large_label, *compact_label;
    void *download; // the one the user agreed to
    char *download_path, *download_scheme;
    int download_failed;
    alkuweb_answer download_done;
    void *download_context;
};

// WebKit runs pages in a bubblewrap sandbox and ends the whole program when that cannot start (a system without user
// namespaces), so try it first. The sandbox is never turned off here.
static int sandbox_works(void) {
    const char *off = g_getenv("WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS");
    if (off && !strcmp(off, "1")) return 1; // whoever started the program decided (tests in a container)
    const char *command[] = { "bwrap", "--unshare-user", "--unshare-pid", "--unshare-net", "--ro-bind", "/", "/", "true", NULL };
    int status = 1;
    if (!g_spawn_sync(NULL, (char **)command, NULL, G_SPAWN_SEARCH_PATH | G_SPAWN_STDOUT_TO_DEV_NULL | G_SPAWN_STDERR_TO_DEV_NULL, NULL, NULL, NULL, NULL, &status, NULL)) return 0;
    return status == 0;
}

const char *alkuweb_load(void) {
    static char message[512];
    static int loaded;
    if (loaded) return NULL;
    if (!sandbox_works()) return "sandbox";
    void *library = dlopen("libwebkitgtk-6.0.so.4", RTLD_NOW | RTLD_LOCAL);
    if (!library) { snprintf(message, sizeof message, "%s", dlerror()); return message; }
#define LOAD(name) \
    wk.name = (__typeof__(wk.name))dlsym(library, #name); \
    if (!wk.name) { snprintf(message, sizeof message, "libwebkitgtk-6.0.so.4 has no " #name); return message; }
    LOAD(webkit_web_view_get_type) LOAD(webkit_network_session_new) LOAD(webkit_network_session_new_ephemeral)
    LOAD(webkit_user_content_manager_new) LOAD(webkit_user_content_manager_register_script_message_handler) LOAD(webkit_user_content_manager_add_script)
    LOAD(webkit_user_script_new) LOAD(webkit_user_script_new_for_world) LOAD(webkit_user_script_unref) LOAD(webkit_settings_new) LOAD(webkit_website_policies_new_with_policies)
    LOAD(webkit_settings_get_all_features) LOAD(webkit_feature_list_get_length) LOAD(webkit_feature_list_get) LOAD(webkit_feature_list_unref)
    LOAD(webkit_feature_get_identifier) LOAD(webkit_settings_set_feature_enabled)
    LOAD(webkit_web_view_load_uri) LOAD(webkit_web_view_load_html) LOAD(webkit_web_view_reload) LOAD(webkit_web_view_get_uri)
    LOAD(webkit_web_view_set_background_color) LOAD(webkit_web_view_evaluate_javascript)
    LOAD(webkit_policy_decision_use) LOAD(webkit_policy_decision_ignore) LOAD(webkit_navigation_policy_decision_get_navigation_action)
    LOAD(webkit_navigation_action_get_request) LOAD(webkit_navigation_action_is_user_gesture) LOAD(webkit_uri_request_get_uri)
    LOAD(webkit_response_policy_decision_is_mime_type_supported) LOAD(webkit_permission_request_deny) LOAD(webkit_file_chooser_request_cancel)
    LOAD(webkit_download_cancel) LOAD(webkit_web_view_download_uri) LOAD(webkit_download_set_destination) LOAD(webkit_download_get_response)
    LOAD(webkit_uri_response_get_status_code) LOAD(webkit_uri_response_get_uri) LOAD(jsc_value_to_string)
#undef LOAD
    loaded = 1;
    return NULL;
}

// The page's side: what telegram-web-app.js calls. It only tells the document; frames of other sites have no way to
// this document, and the handler that reaches the app exists in the script world below alone.
static const char page_script[] =
    "(function () { var post = function (event, data) {"
    " document.dispatchEvent(new CustomEvent('alkugram-post', { detail: JSON.stringify([String(event), data === undefined ? '' : String(data)]) })); };"
    " Object.defineProperty(window, 'TelegramWebviewProxy', { value: Object.freeze({ postEvent: post }) }); })();";
static const char world_script[] =
    "(function () { var handler = window.webkit.messageHandlers.alkugram;"
    " document.addEventListener('alkugram-post', function (e) { if (typeof e.detail !== 'string') return; var p; try { p = JSON.parse(e.detail); } catch (x) { return; }"
    " handler.postMessage(JSON.stringify({ origin: window.location.origin, event: String(p[0]), data: String(p[1]) })); }); })();";
#define WORLD "alkugram"

static void tell(webwin *web, const char *name) { if (!web->closed) web->callbacks.event(web->callbacks.context, name); }

static void on_message(void *manager, void *value, webwin *web) {
    (void)manager;
    if (web->closed) return;
    char *text = wk.jsc_value_to_string(value);
    const char *address = wk.webkit_web_view_get_uri(web->view);
    if (text) web->callbacks.message(web->callbacks.context, text, address ? address : "");
    g_free(text);
}

static gboolean on_policy(void *view, void *decision, int type, webwin *web) {
    (void)view;
    if (type == 2) { // a response: what the page cannot show would be a download
        if (wk.webkit_response_policy_decision_is_mime_type_supported(decision)) wk.webkit_policy_decision_use(decision);
        else wk.webkit_policy_decision_ignore(decision);
        return TRUE;
    }
    void *action = wk.webkit_navigation_policy_decision_get_navigation_action(decision);
    const char *uri = wk.webkit_uri_request_get_uri(wk.webkit_navigation_action_get_request(action));
    if (type == 0 && uri && (!g_ascii_strncasecmp(uri, "https://", 8) || !strcmp(uri, "about:blank") || !strcmp(uri, "about:srcdoc") || !g_ascii_strncasecmp(uri, "blob:https://", 13))) {
        wk.webkit_policy_decision_use(decision);
        return TRUE;
    }
    if (uri && !web->closed && wk.webkit_navigation_action_is_user_gesture(action)) web->callbacks.outside(web->callbacks.context, uri);
    wk.webkit_policy_decision_ignore(decision);
    return TRUE;
}

static gboolean deny_permission(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_permission_request_deny(request); return TRUE; }
static gboolean deny_files(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_file_chooser_request_cancel(request); return TRUE; }
static gboolean refuse(void) { return TRUE; }
static void *no_window(void) { return NULL; }
// A page's own downloads never start; the one alkuweb_download asked for does.
static void on_download(void *session, void *download, void *data) { (void)session; (void)data; if (!g_object_get_data(download, "alkugram-asked")) wk.webkit_download_cancel(download); }
static void on_crash(void *view, int reason, webwin *web) { (void)view; (void)reason; tell(web, "crashed"); }
static gboolean on_failed(void *view, int event, const char *uri, GError *error, webwin *web) {
    (void)view; (void)event; (void)uri;
    // 302: a load given up for another one.
    if (error && error->code != 302 && error->code != 102) tell(web, "failed");
    return FALSE;
}

static void on_button(GtkWidget *button, webwin *web) { tell(web, g_object_get_data(G_OBJECT(button), "name")); }
static void on_reload(GtkWidget *button, webwin *web) { (void)button; tell(web, "reload"); if (!web->player) wk.webkit_web_view_reload(web->view); }
static gboolean on_close(GtkWidget *window, webwin *web) { (void)window; if (web->closed) return FALSE; tell(web, "close"); return TRUE; }
static void on_destroy(GtkWidget *window, webwin *web) { (void)window; if (!web->closed) { tell(web, "closed"); web->closed = 1; } web->window = NULL; }

static gboolean on_tick(GtkWidget *view, GdkFrameClock *clock, gpointer data) {
    (void)clock;
    webwin *web = data;
    int width = gtk_widget_get_width(view), height = gtk_widget_get_height(view);
    if (width != web->width || height != web->height) { web->width = width; web->height = height; tell(web, "size"); }
    return G_SOURCE_CONTINUE;
}

static void on_fullscreen(GtkWindow *window, void *spec, webwin *web) {
    (void)spec;
    int now = gtk_window_is_fullscreen(window);
    if (now == web->fullscreen) return;
    web->fullscreen = now;
    tell(web, now ? "fullscreen" : "windowed");
}
// Escape always leaves the full screen: the page does not hear it.
static gboolean on_key(void *keys, guint key, guint code, GdkModifierType state, webwin *web) {
    (void)keys; (void)code; (void)state;
    // A player's full screen is the page's own: WebKit ends it.
    if (key != GDK_KEY_Escape || !web->fullscreen || web->closed || web->player) return FALSE;
    gtk_window_unfullscreen(GTK_WINDOW(web->window));
    return TRUE;
}

static GtkWidget *button(webwin *web, GtkWidget *widget, const char *name) {
    g_object_set_data(G_OBJECT(widget), "name", (gpointer)name);
    g_signal_connect(widget, "clicked", G_CALLBACK(on_button), web);
    return widget;
}

static void restyle(webwin *web) {
    char css[768];
    GdkRGBA c;
    gdk_rgba_parse(&c, web->background);
    const char *ink = 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue < 0.5 ? "#ffffff" : "#000000";
    snprintf(css, sizeof css, ".alkuweb-header-%p, .alkuweb-header-%p button { background: %s; color: %s; box-shadow: none; text-shadow: none; border-color: transparent; }\n.alkuweb-bottom { background: %s; padding: 10px; }\n%s\n%s", (void *)web, (void *)web, web->background, ink, web->background, web->main_style, web->secondary_style);
    gtk_css_provider_load_from_string(web->css, css);
}

static int restricted;
void webwin_restrict(int on) { restricted = on; }

static void restrict_settings(void *settings) {
    g_object_set(settings, "enable-webgl", FALSE, "enable-webaudio", FALSE, "enable-media", FALSE, "enable-mediasource", FALSE, "enable-html5-database", FALSE,
                 "enable-page-cache", FALSE, NULL);
    static const char *const words[] = { "WebGL", "WebGPU", "WebAudio", "WebAssembly", "ServiceWorker", "OffscreenCanvas", "WebXR", "WebRTC", "WebCodecs", "SharedWorker", "Notification", "MathML", "Gamepad", "Speech" };
    void *features = wk.webkit_settings_get_all_features();
    for (size_t i = 0, count = wk.webkit_feature_list_get_length(features); i < count; i++) {
        void *feature = wk.webkit_feature_list_get(features, i);
        const char *id = wk.webkit_feature_get_identifier(feature);
        for (size_t w = 0; w < G_N_ELEMENTS(words); w++) if (strstr(id, words[w])) wk.webkit_settings_set_feature_enabled(settings, feature, FALSE);
    }
    wk.webkit_feature_list_unref(features);
}

static webwin *make(const char *folder, int player, const char *title, const char *reload_label, const char *settings_label, int width, int height, alkuweb_callbacks callbacks) {
    webwin *web = g_new0(webwin, 1);
    web->player = player;
    if (restricted) folder = NULL;
    web->callbacks = callbacks;
    strcpy(web->background, "#ffffff");

    void *session;
    if (folder) {
        char *data = g_build_filename(folder, "data", NULL), *cache = g_build_filename(folder, "cache", NULL);
        g_mkdir_with_parents(data, 0700);
        g_mkdir_with_parents(cache, 0700);
        session = wk.webkit_network_session_new(data, cache);
        g_free(data);
        g_free(cache);
    } else session = wk.webkit_network_session_new_ephemeral();
    g_signal_connect(session, "download-started", G_CALLBACK(on_download), NULL);

    void *manager = wk.webkit_user_content_manager_new();
    wk.webkit_user_content_manager_register_script_message_handler(manager, "alkugram", WORLD);
    g_signal_connect(manager, "script-message-received::alkugram", G_CALLBACK(on_message), web);
    // The top frame only, before the page's own scripts.
    void *world = wk.webkit_user_script_new_for_world(world_script, 1, 0, WORLD, NULL, NULL), *page = wk.webkit_user_script_new(page_script, 1, 0, NULL, NULL);
    wk.webkit_user_content_manager_add_script(manager, world);
    wk.webkit_user_content_manager_add_script(manager, page);
    wk.webkit_user_script_unref(world);
    wk.webkit_user_script_unref(page);

    void *settings = wk.webkit_settings_new();
    g_object_set(settings, "allow-file-access-from-file-urls", FALSE, "allow-universal-access-from-file-urls", FALSE, "allow-top-navigation-to-data-urls", FALSE,
                 "enable-developer-extras", FALSE, "javascript-can-access-clipboard", FALSE, "javascript-can-open-windows-automatically", FALSE,
                 "enable-media-stream", FALSE, "enable-webrtc", FALSE, "enable-encrypted-media", FALSE, "enable-fullscreen", player ? TRUE : FALSE, NULL);
    // The click that opened the window asked for the sound.
    void *policies = player ? wk.webkit_website_policies_new_with_policies("autoplay", 0 /* WEBKIT_AUTOPLAY_ALLOW */, NULL) : NULL;

    if (restricted) restrict_settings(settings);

    web->view = g_object_new(wk.webkit_web_view_get_type(), "network-session", session, "user-content-manager", manager, "settings", settings, policies ? "website-policies" : NULL, policies, NULL);
    g_clear_object(&policies);
    g_object_unref(session);
    g_object_unref(manager);
    g_object_unref(settings);
    g_signal_connect(web->view, "decide-policy", G_CALLBACK(on_policy), web);
    g_signal_connect(web->view, "permission-request", G_CALLBACK(deny_permission), NULL);
    g_signal_connect(web->view, "run-file-chooser", G_CALLBACK(deny_files), NULL);
    g_signal_connect(web->view, "context-menu", G_CALLBACK(refuse), NULL);
    g_signal_connect(web->view, "print", G_CALLBACK(refuse), NULL);
    g_signal_connect(web->view, "create", G_CALLBACK(no_window), NULL);
    g_signal_connect(web->view, "web-process-terminated", G_CALLBACK(on_crash), web);
    g_signal_connect(web->view, "load-failed", G_CALLBACK(on_failed), web);

    web->window = gtk_window_new();
    gtk_window_set_title(GTK_WINDOW(web->window), title);
    gtk_window_set_default_size(GTK_WINDOW(web->window), width, height);
    GtkWidget *header = gtk_header_bar_new();
    char header_class[40];
    snprintf(header_class, sizeof header_class, "alkuweb-header-%p", (void *)web);
    gtk_widget_add_css_class(header, header_class);
    web->back = button(web, gtk_button_new_from_icon_name("go-previous-symbolic"), "back");
    gtk_widget_set_visible(web->back, FALSE);
    gtk_header_bar_pack_start(GTK_HEADER_BAR(header), web->back);
    GtkWidget *reload = gtk_button_new_from_icon_name("view-refresh-symbolic");
    gtk_widget_set_tooltip_text(reload, reload_label);
    g_signal_connect(reload, "clicked", G_CALLBACK(on_reload), web);
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header), reload);
    web->settings = button(web, gtk_button_new_from_icon_name("emblem-system-symbolic"), "settings");
    gtk_widget_set_tooltip_text(web->settings, settings_label);
    gtk_widget_set_visible(web->settings, FALSE);
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header), web->settings);
    gtk_window_set_titlebar(GTK_WINDOW(web->window), header);
    web->header = header;

    GtkWidget *column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_set_vexpand(web->view, TRUE);
    gtk_box_append(GTK_BOX(column), web->view);
    web->bottom = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10);
    gtk_box_set_homogeneous(GTK_BOX(web->bottom), TRUE);
    gtk_widget_add_css_class(web->bottom, "alkuweb-bottom");
    gtk_widget_set_visible(web->bottom, FALSE);
    web->secondary_button = button(web, gtk_button_new(), "secondary");
    web->main_button = button(web, gtk_button_new(), "main");
    GtkWidget *both[2] = { web->secondary_button, web->main_button };
    for (int i = 0; i < 2; i++) {
        gtk_widget_set_visible(both[i], FALSE);
        gtk_widget_set_hexpand(both[i], TRUE);
        gtk_widget_set_size_request(both[i], -1, 40);
        gtk_box_append(GTK_BOX(web->bottom), both[i]);
    }
    char class_name[2][40];
    snprintf(class_name[0], 40, "alkuweb-second-%p", (void *)web);
    snprintf(class_name[1], 40, "alkuweb-main-%p", (void *)web);
    gtk_widget_add_css_class(web->secondary_button, class_name[0]);
    gtk_widget_add_css_class(web->main_button, class_name[1]);
    gtk_box_append(GTK_BOX(column), web->bottom);
    gtk_window_set_child(GTK_WINDOW(web->window), column);
    web->css = gtk_css_provider_new();
    gtk_style_context_add_provider_for_display(gtk_widget_get_display(web->window), GTK_STYLE_PROVIDER(web->css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);

    g_signal_connect(web->window, "close-request", G_CALLBACK(on_close), web);
    g_signal_connect(web->window, "destroy", G_CALLBACK(on_destroy), web);
    g_signal_connect(web->window, "notify::fullscreened", G_CALLBACK(on_fullscreen), web);
    GtkEventController *keys = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
    g_signal_connect(keys, "key-pressed", G_CALLBACK(on_key), web);
    gtk_widget_add_controller(web->window, keys);
    gtk_widget_add_tick_callback(web->view, on_tick, web, NULL);
    gtk_window_present(GTK_WINDOW(web->window));
    return web;
}

webwin *webwin_new(const char *folder, const char *title, const char *reload_label, const char *settings_label, int width, int height, alkuweb_callbacks callbacks) {
    return make(folder, 0, title, reload_label, settings_label, width, height, callbacks);
}
webwin *webwin_new_player(const char *title, const char *reload_label, int width, int height, alkuweb_callbacks callbacks) {
    webwin *web = make(NULL, 1, title, reload_label, "", width, height, callbacks);
    webwin_background(web, "#000000");
    return web;
}

void webwin_open(webwin *web, const char *address) { if (!web->closed) wk.webkit_web_view_load_uri(web->view, address); }
const char *webwin_address(webwin *web) {
    const char *address = web->closed ? NULL : wk.webkit_web_view_get_uri(web->view);
    return address ? address : "";
}

static void on_address(void *view, void *spec, webwin *web) {
    (void)view; (void)spec;
    if (web->closed) return;
    const char *address = webwin_address(web);
    GUri *uri = g_uri_parse(address, G_URI_FLAGS_NONE, NULL);
    // The scheme, the host and the port, nothing a page could write itself: no name before an "@", no path.
    char *site = uri && g_uri_get_host(uri) ? g_uri_join(G_URI_FLAGS_NONE, g_uri_get_scheme(uri), NULL, g_uri_get_host(uri), g_uri_get_port(uri), "", NULL, NULL) : NULL;
    gtk_label_set_text(GTK_LABEL(web->site), site ? site : "");
    g_free(site);
    if (uri) g_uri_unref(uri);
    tell(web, "address");
}

void webwin_show_address(webwin *web) {
    if (web->closed || web->site) return;
    GtkWidget *column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0), *title = gtk_label_new(gtk_window_get_title(GTK_WINDOW(web->window)));
    gtk_widget_add_css_class(title, "title");
    web->site = gtk_label_new("");
    gtk_widget_add_css_class(web->site, "subtitle");
    // The end of a long host is the part that counts.
    gtk_label_set_ellipsize(GTK_LABEL(web->site), PANGO_ELLIPSIZE_START);
    gtk_widget_set_valign(column, GTK_ALIGN_CENTER);
    gtk_box_append(GTK_BOX(column), title);
    gtk_box_append(GTK_BOX(column), web->site);
    gtk_header_bar_set_title_widget(GTK_HEADER_BAR(web->header), column);
    g_signal_connect(web->view, "notify::uri", G_CALLBACK(on_address), web);
}

void webwin_open_html(webwin *web, const char *html, const char *address) { if (!web->closed) wk.webkit_web_view_load_html(web->view, html, address); }
void webwin_run(webwin *web, const char *script) { if (!web->closed) wk.webkit_web_view_evaluate_javascript(web->view, script, -1, NULL, NULL, NULL, NULL, NULL); }
void webwin_size(webwin *web, int *width, int *height) { *width = web->width; *height = web->height; }

void webwin_button(webwin *web, const char *name, int visible, int active, int busy, const char *text, const char *color, const char *text_color) {
    if (web->closed) return;
    if (!strcmp(name, "back")) { gtk_widget_set_visible(web->back, visible); return; }
    if (!strcmp(name, "settings")) { gtk_widget_set_visible(web->settings, visible); return; }
    int is_main = !strcmp(name, "main");
    GtkWidget *widget = is_main ? web->main_button : web->secondary_button;
    if (busy) {
        GtkWidget *spinner = gtk_spinner_new();
        gtk_spinner_start(GTK_SPINNER(spinner));
        gtk_button_set_child(GTK_BUTTON(widget), spinner);
    } else gtk_button_set_label(GTK_BUTTON(widget), text);
    gtk_widget_set_sensitive(widget, active && !busy);
    gtk_widget_set_visible(widget, visible);
    gtk_widget_set_visible(web->bottom, gtk_widget_get_visible(web->main_button) || gtk_widget_get_visible(web->secondary_button));
    snprintf(is_main ? web->main_style : web->secondary_style, 160, "button.alkuweb-%s-%p { background: %s; color: %s; border: none; border-radius: 10px; font-weight: 600; }",
             is_main ? "main" : "second", (void *)web, color ? color : "transparent", text_color ? text_color : "inherit");
    restyle(web);
}

void webwin_background(webwin *web, const char *color) {
    GdkRGBA rgba;
    if (web->closed || strlen(color) != 7 || !gdk_rgba_parse(&rgba, color)) return;
    strcpy(web->background, color);
    wk.webkit_web_view_set_background_color(web->view, &rgba);
    restyle(web);
}

typedef struct { alkuweb_answer answer; void *context; } asked;

static void on_answer(GObject *dialog, GAsyncResult *result, gpointer data) {
    asked *a = data;
    GError *error = NULL;
    int button = gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(dialog), result, &error);
    if (error) { button = -1; g_error_free(error); }
    a->answer(a->context, button);
    g_free(a);
}

void webwin_ask(webwin *web, const char *title, const char *text, const char *const *buttons, int cancel, alkuweb_answer answer, void *context) {
    if (web->closed) { answer(context, -1); return; }
    GtkAlertDialog *dialog = gtk_alert_dialog_new("%s", title);
    gtk_alert_dialog_set_detail(dialog, text);
    gtk_alert_dialog_set_buttons(dialog, buttons);
    // Escape and closing answer -1; no button is pressed by Return alone.
    gtk_alert_dialog_set_cancel_button(dialog, cancel);
    gtk_alert_dialog_set_default_button(dialog, -1);
    if (!web->dialogs) web->dialogs = g_cancellable_new();
    asked *a = g_new0(asked, 1);
    a->answer = answer;
    a->context = context;
    gtk_alert_dialog_choose(dialog, GTK_WINDOW(web->window), web->dialogs, on_answer, a);
    g_object_unref(dialog);
}

void webwin_fullscreen(webwin *web, int on) {
    if (web->closed) return;
    if (on) gtk_window_fullscreen(GTK_WINDOW(web->window)); else gtk_window_unfullscreen(GTK_WINDOW(web->window));
}

static void on_full_item(GtkWidget *item, webwin *web) {
    (void)item;
    gtk_menu_button_popdown(GTK_MENU_BUTTON(web->menu));
    webwin_fullscreen(web, 1);
}
static void on_size_item(GtkWidget *item, webwin *web) {
    (void)item;
    gtk_menu_button_popdown(GTK_MENU_BUTTON(web->menu));
    web->large = !web->large;
    gtk_button_set_label(GTK_BUTTON(web->size_item), web->large ? web->compact_label : web->large_label);
    tell(web, web->large ? "large" : "compact");
}

void webwin_menu(webwin *web, const char *full_label, const char *large_label, const char *compact_label, int large) {
    if (web->closed || web->menu) return;
    web->large = large;
    web->large_label = g_strdup(large_label);
    web->compact_label = g_strdup(compact_label);
    GtkWidget *column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0), *popover = gtk_popover_new(), *full = gtk_button_new_with_label(full_label);
    web->size_item = gtk_button_new_with_label(large ? compact_label : large_label);
    GtkWidget *items[2] = { full, web->size_item };
    for (int i = 0; i < 2; i++) {
        gtk_button_set_has_frame(GTK_BUTTON(items[i]), FALSE);
        gtk_label_set_xalign(GTK_LABEL(gtk_button_get_child(GTK_BUTTON(items[i]))), 0);
        gtk_box_append(GTK_BOX(column), items[i]);
    }
    g_signal_connect(full, "clicked", G_CALLBACK(on_full_item), web);
    g_signal_connect(web->size_item, "clicked", G_CALLBACK(on_size_item), web);
    gtk_popover_set_child(GTK_POPOVER(popover), column);
    web->menu = gtk_menu_button_new();
    gtk_menu_button_set_icon_name(GTK_MENU_BUTTON(web->menu), "view-more-symbolic");
    gtk_menu_button_set_popover(GTK_MENU_BUTTON(web->menu), popover);
    gtk_header_bar_pack_end(GTK_HEADER_BAR(web->header), web->menu);
}

void webwin_resize(webwin *web, int width, int height) { if (!web->closed) gtk_window_set_default_size(GTK_WINDOW(web->window), width, height); }

void webwin_monitor(webwin *web, int *width, int *height) {
    *width = *height = 0;
    GdkSurface *surface = web->closed ? NULL : gtk_native_get_surface(GTK_NATIVE(web->window));
    GdkMonitor *monitor = surface ? gdk_display_get_monitor_at_surface(gdk_surface_get_display(surface), surface) : NULL;
    if (monitor) g_object_ref(monitor); // a list's item comes with a reference
    else if (!web->closed) monitor = g_list_model_get_item(gdk_display_get_monitors(gtk_widget_get_display(web->window)), 0); // a window about to show
    if (!monitor) return;
    GdkRectangle area;
    gdk_monitor_get_geometry(monitor, &area);
    g_object_unref(monitor);
    *width = area.width;
    *height = area.height;
}

static void end_download(webwin *web, int done) {
    alkuweb_answer answer = web->download_done;
    if (!answer) return;
    web->download_done = NULL;
    if (!done) remove(web->download_path);
    g_signal_handlers_disconnect_by_data(web->download, web);
    g_clear_object(&web->download);
    g_clear_pointer(&web->download_path, g_free);
    g_clear_pointer(&web->download_scheme, g_free);
    answer(web->download_context, done);
}
static gboolean on_destination(void *download, const char *name, webwin *web) { (void)name; wk.webkit_download_set_destination(download, web->download_path); return TRUE; }
static void on_download_failed(void *download, GError *error, webwin *web) { (void)download; (void)error; web->download_failed = 1; }
static void on_download_finished(void *download, webwin *web) {
    void *response = wk.webkit_download_get_response(download);
    unsigned status = response ? wk.webkit_uri_response_get_status_code(response) : 0;
    const char *uri = response ? wk.webkit_uri_response_get_uri(response) : NULL;
    // An error's page is no file, and a redirection may not leave https.
    end_download(web, !web->download_failed && status >= 200 && status < 300 && uri && g_str_has_prefix(uri, web->download_scheme));
}

void webwin_download(webwin *web, const char *address, const char *path, alkuweb_answer done, void *context) {
    const char *end = strstr(address, "://");
    if (web->closed || web->download || !end) { done(context, 0); return; }
    web->download_failed = 0;
    web->download_path = g_strdup(path);
    web->download_scheme = g_strndup(address, (gsize)(end + 3 - address));
    web->download_done = done;
    web->download_context = context;
    web->download = wk.webkit_web_view_download_uri(web->view, address);
    g_object_set_data(web->download, "alkugram-asked", web);
    g_signal_connect(web->download, "decide-destination", G_CALLBACK(on_destination), web);
    g_signal_connect(web->download, "failed", G_CALLBACK(on_download_failed), web);
    g_signal_connect(web->download, "finished", G_CALLBACK(on_download_finished), web);
}

static gboolean free_later(gpointer data) { webwin *web = data; g_free(web->large_label); g_free(web->compact_label); g_free(web); return G_SOURCE_REMOVE; }

static void end_dialogs(webwin *web) {
    if (web->dialogs) g_cancellable_cancel(web->dialogs);
    g_clear_object(&web->dialogs);
}

void webwin_hide(webwin *web, int hidden) {
    if (web->closed) return;
    if (hidden) end_dialogs(web);
    gtk_widget_set_visible(web->window, !hidden);
}

void webwin_close(webwin *web) {
    if (!web->css) return;
    end_dialogs(web);
    if (web->download) { wk.webkit_download_cancel(web->download); end_download(web, 0); }
    web->closed = 1;
    gtk_style_context_remove_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(web->css));
    g_clear_object(&web->css);
    g_clear_object(&web->paintable);
    if (web->window) gtk_window_destroy(GTK_WINDOW(web->window));
    // WebKit's last signals may still be on their way.
    g_timeout_add_seconds(5, free_later, web);
}

int webwin_shot(webwin *web, const char *path) {
    if (web->closed) return 0;
    // A paintable knows the widget from its next frame on: the first call only prepares it.
    if (!web->paintable) { web->paintable = gtk_widget_paintable_new(web->window); gtk_widget_queue_draw(web->window); return 0; }
    GdkPaintable *paintable = web->paintable;
    int width = gdk_paintable_get_intrinsic_width(paintable), height = gdk_paintable_get_intrinsic_height(paintable);
    GtkSnapshot *snapshot = gtk_snapshot_new();
    gdk_paintable_snapshot(paintable, snapshot, width, height);
    GskRenderNode *node = gtk_snapshot_free_to_node(snapshot);
    int done = 0;
    if (node) {
        GdkTexture *texture = gsk_renderer_render_texture(gtk_native_get_renderer(GTK_NATIVE(web->window)), node, &GRAPHENE_RECT_INIT(0, 0, width, height));
        done = gdk_texture_save_to_png(texture, path);
        g_object_unref(texture);
        gsk_render_node_unref(node);
    }
    return done;
}
