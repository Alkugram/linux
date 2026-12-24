#include "alkucarrier.h"
#include "alkuweb.h"
#include <dlfcn.h>
#include <gtk/gtk.h>
#include <stdlib.h>
#include <string.h>

const char *alkucarrier_test_page;

static struct {
    GType (*webkit_web_view_get_type)(void);
    void *(*webkit_network_session_new_ephemeral)(void);
    void *(*webkit_user_content_manager_new)(void);
    gboolean (*webkit_user_content_manager_register_script_message_handler)(void *, const char *, const char *);
    void (*webkit_user_content_manager_add_script)(void *, void *);
    void (*webkit_user_content_manager_add_filter)(void *, void *);
    void *(*webkit_user_script_new)(const char *, int, int, const char *const *, const char *const *);
    void *(*webkit_user_script_new_for_world)(const char *, int, int, const char *, const char *const *, const char *const *);
    void (*webkit_user_script_unref)(void *);
    void *(*webkit_user_content_filter_store_new)(const char *);
    void (*webkit_user_content_filter_store_save)(void *, const char *, GBytes *, GCancellable *, GAsyncReadyCallback, gpointer);
    void *(*webkit_user_content_filter_store_save_finish)(void *, GAsyncResult *, GError **);
    void (*webkit_user_content_filter_unref)(void *);
    void *(*webkit_settings_new)(void);
    void *(*webkit_settings_get_all_features)(void);
    size_t (*webkit_feature_list_get_length)(void *);
    void *(*webkit_feature_list_get)(void *, size_t);
    void (*webkit_feature_list_unref)(void *);
    const char *(*webkit_feature_get_identifier)(void *);
    void (*webkit_settings_set_feature_enabled)(void *, void *, gboolean);
    void (*webkit_web_view_load_uri)(void *, const char *);
    void (*webkit_web_view_load_html)(void *, const char *, const char *);
    const char *(*webkit_web_view_get_uri)(void *);
    void (*webkit_web_view_stop_loading)(void *);
    void (*webkit_web_view_evaluate_javascript)(void *, const char *, gssize, const char *, const char *, GCancellable *, GAsyncReadyCallback, gpointer);
    void *(*webkit_web_view_evaluate_javascript_finish)(void *, GAsyncResult *, GError **);
    void (*webkit_policy_decision_use)(void *);
    void (*webkit_policy_decision_ignore)(void *);
    void *(*webkit_navigation_policy_decision_get_navigation_action)(void *);
    void *(*webkit_navigation_action_get_request)(void *);
    const char *(*webkit_uri_request_get_uri)(void *);
    void *(*webkit_response_policy_decision_get_response)(void *);
    guint (*webkit_uri_response_get_status_code)(void *);
    const char *(*webkit_uri_response_get_mime_type)(void *);
    const char *(*webkit_uri_response_get_uri)(void *);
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
    LOAD(webkit_user_script_new) LOAD(webkit_user_script_new_for_world) LOAD(webkit_user_script_unref)
    LOAD(webkit_user_content_filter_store_new) LOAD(webkit_user_content_filter_store_save) LOAD(webkit_user_content_filter_store_save_finish) LOAD(webkit_user_content_filter_unref)
    LOAD(webkit_settings_new) LOAD(webkit_settings_get_all_features) LOAD(webkit_feature_list_get_length) LOAD(webkit_feature_list_get) LOAD(webkit_feature_list_unref)
    LOAD(webkit_feature_get_identifier) LOAD(webkit_settings_set_feature_enabled)
    LOAD(webkit_web_view_load_uri) LOAD(webkit_web_view_load_html) LOAD(webkit_web_view_get_uri) LOAD(webkit_web_view_stop_loading)
    LOAD(webkit_web_view_evaluate_javascript) LOAD(webkit_web_view_evaluate_javascript_finish)
    LOAD(webkit_policy_decision_use) LOAD(webkit_policy_decision_ignore) LOAD(webkit_navigation_policy_decision_get_navigation_action)
    LOAD(webkit_navigation_action_get_request) LOAD(webkit_uri_request_get_uri) LOAD(webkit_response_policy_decision_get_response)
    LOAD(webkit_uri_response_get_status_code) LOAD(webkit_uri_response_get_mime_type) LOAD(webkit_uri_response_get_uri)
    LOAD(webkit_permission_request_deny) LOAD(webkit_file_chooser_request_cancel) LOAD(webkit_authentication_request_cancel) LOAD(webkit_download_cancel)
    LOAD(jsc_value_to_string) LOAD(jsc_value_to_boolean)
#undef LOAD
    loaded = 1;
    return 1;
}

#define WORLD "alkucarrier"

struct alkucarrier {
    alkucarrier_callbacks callbacks;
    int references; // the owner and each call WebKit has not answered
    int closed, failed, opened;
    void *view;
    char *url, *origin, *prefix;
    GCancellable *calls;
};

static void release(alkucarrier *c) {
    if (--c->references) return;
    g_clear_object(&c->calls);
    memset(c->url, 0, strlen(c->url)); // it opens the proxy
    g_free(c->url);
    g_free(c->origin);
    g_free(c->prefix);
    g_free(c);
}

static void fail(alkucarrier *c, const char *reason, int code) {
    if (c->closed || c->failed) return;
    c->failed = 1;
    wk.webkit_web_view_stop_loading(c->view);
    c->callbacks.failed(c->callbacks.context, reason, code);
}

// The address's part after the carrier's site, or NULL for another site.
static const char *own_path(alkucarrier *c, const char *uri) {
    size_t origin = strlen(c->origin);
    if (!uri || strncmp(uri, c->origin, origin)) return NULL;
    uri += origin;
    if (!strncmp(uri, ":443", 4)) uri += 4;
    return *uri == '/' ? uri : NULL;
}
// Whether an address is of the carrier's site and folder. (WebKit's addresses have no "..".)
static int is_own(alkucarrier *c, const char *uri) {
    const char *path = own_path(c, uri);
    return path && !strncmp(path, c->prefix, strlen(c->prefix));
}

static char *json(const char *text) {
    GString *out = g_string_new("\"");
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (*p == '"' || *p == '\\' || *p < 0x20 || *p == '<') g_string_append_printf(out, "\\u%04x", *p);
        // The two line ends of JavaScript that JSON lets through.
        else if (p[0] == 0xe2 && p[1] == 0x80 && (p[2] == 0xa8 || p[2] == 0xa9)) { g_string_append_printf(out, "\\u20%x", p[2] - 0x80); p += 2; }
        else g_string_append_c(out, (char)*p);
    }
    g_string_append_c(out, '"');
    return g_string_free(out, FALSE);
}

char *alkucarrier_rules(const char *origin, const char *prefix) {
    // Everything is blocked; then the folder of the site is let through, over HTTPS and as a WebSocket.
    GString *address = g_string_new(NULL);
    const char *host = strstr(origin, "://");
    char *place = g_strconcat(host ? host + 3 : origin, NULL), *dot;
    for (dot = place; *dot; dot++) { if (strchr(".-+", *dot)) g_string_append_printf(address, "\\\\%c", *dot); else g_string_append_c(address, *dot); }
    g_free(place);
    g_string_append(address, "(:443)?");
    for (const char *p = prefix; *p; p++) g_string_append_c(address, *p);
    char *made = g_strdup_printf("[{\"trigger\":{\"url-filter\":\".*\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^https://%s\",\"url-filter-is-case-sensitive\":true},\"action\":{\"type\":\"ignore-previous-rules\"}},"
        "{\"trigger\":{\"url-filter\":\"^wss://%s\",\"url-filter-is-case-sensitive\":true},\"action\":{\"type\":\"ignore-previous-rules\"}}]", address->str, address->str);
    g_string_free(address, TRUE);
    char *copy = strdup(made);
    g_free(made);
    return copy;
}

static void on_message(void *manager, void *value, alkucarrier *c) {
    (void)manager;
    if (c->closed || c->failed) return;
    char *text = wk.jsc_value_to_string(value);
    // "b" and base64, or "t" and the text; only while the carrier's own page is the one shown.
    if (text && own_path(c, wk.webkit_web_view_get_uri(c->view)) && (text[0] == 'b' || text[0] == 't')) c->callbacks.message(c->callbacks.context, text[0] == 'b', text + 1);
    g_free(text);
}

static gboolean on_policy(void *view, void *decision, int type, alkucarrier *c) {
    (void)view;
    if (type == 2) {
        void *response = wk.webkit_response_policy_decision_get_response(decision);
        guint status = wk.webkit_uri_response_get_status_code(response);
        const char *kind = wk.webkit_uri_response_get_mime_type(response);
        if (alkucarrier_test_page || (is_own(c, wk.webkit_uri_response_get_uri(response)) && status == 200 && kind && !strcmp(kind, "text/html"))) { wk.webkit_policy_decision_use(decision); return TRUE; }
        wk.webkit_policy_decision_ignore(decision);
        fail(c, "load", (int)status);
        return TRUE;
    }
    // One page is opened, once: no other, no window, no frame.
    const char *uri = wk.webkit_uri_request_get_uri(wk.webkit_navigation_action_get_request(wk.webkit_navigation_policy_decision_get_navigation_action(decision)));
    if (type == 0 && !c->opened && is_own(c, uri)) { c->opened = 1; wk.webkit_policy_decision_use(decision); return TRUE; }
    wk.webkit_policy_decision_ignore(decision);
    fail(c, "load", 0);
    return TRUE;
}

static gboolean deny_permission(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_permission_request_deny(request); return TRUE; }
static gboolean deny_files(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_file_chooser_request_cancel(request); return TRUE; }
static gboolean deny_login(void *view, void *request, void *data) { (void)view; (void)data; wk.webkit_authentication_request_cancel(request); return TRUE; }
static gboolean refuse(void) { return TRUE; } // dialogs, notifications, printing: nobody would see them
static void *no_window(void) { return NULL; }
static void on_download(void *session, void *download, void *data) { (void)session; (void)data; wk.webkit_download_cancel(download); }
static void on_crash(void *view, int reason, alkucarrier *c) { (void)view; (void)reason; fail(c, "terminated", 0); }
static gboolean on_failed(void *view, int event, const char *uri, GError *error, alkucarrier *c) {
    (void)view; (void)event; (void)uri; // the address and the message that repeats it are nobody's to read
    fail(c, "load", error ? error->code : 0);
    return TRUE;
}
static gboolean on_tls(void *view, const char *uri, void *certificate, int errors, alkucarrier *c) { (void)view; (void)uri; (void)certificate; (void)errors; fail(c, "load", 495); return TRUE; }

// The page's side. The object cannot be replaced; the way to the app exists in the script world below alone.
static const char page_script[] =
    "(function () { 'use strict'; if (window.location.origin !== %s) return;"
    " var receive = null, kind = Function.prototype.call.bind(Object.prototype.toString), view = ArrayBuffer.isView, say = document.dispatchEvent.bind(document), Event = CustomEvent, encode = btoa, code = String.fromCharCode;"
    " var send = function (text) { say(new Event('alkucarrier', { detail: text })); };"
    " var bridge = {};"
    " Object.defineProperty(bridge, 'postMessage', { enumerable: true, value: function (value) {"
    "  if (typeof value === 'string') { send('t' + value); return; }"
    "  var bytes; if (view(value)) bytes = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);"
    "  else if (kind(value) === '[object ArrayBuffer]') bytes = new Uint8Array(value);"
    "  else throw new TypeError('postMessage takes a string, an ArrayBuffer or a typed array');"
    "  var text = ''; for (var i = 0; i < bytes.length; i += 32768) text += code.apply(null, bytes.subarray(i, i + 32768));"
    "  send('b' + encode(text)); } });"
    " Object.defineProperty(bridge, 'onmessage', { enumerable: true, get: function () { return receive; }, set: function (f) { receive = typeof f === 'function' ? f : null; } });"
    " Object.defineProperty(window, %s, { value: Object.freeze(bridge) }); })();";
static const char world_script[] =
    "(function () { var handler = window.webkit.messageHandlers.alkucarrier;"
    " document.addEventListener('alkucarrier', function (e) { if (typeof e.detail === 'string') handler.postMessage(e.detail); }); })();";

static void on_rules(GObject *store, GAsyncResult *result, gpointer data) {
    alkucarrier *c = data;
    void *filter = wk.webkit_user_content_filter_store_save_finish(store, result, NULL);
    if (!c->closed) {
        // Without its rules the page is not opened.
        if (!filter) fail(c, "load", 0);
        else {
            void *manager = NULL;
            g_object_get(c->view, "user-content-manager", &manager, NULL);
            wk.webkit_user_content_manager_add_filter(manager, filter);
            g_object_unref(manager);
            if (alkucarrier_test_page) wk.webkit_web_view_load_html(c->view, alkucarrier_test_page, c->url);
            else wk.webkit_web_view_load_uri(c->view, c->url);
        }
    }
    if (filter) wk.webkit_user_content_filter_unref(filter);
    release(c);
}

alkucarrier *alkucarrier_new(const char *url, const char *origin, const char *prefix, const char *object, const char *folder, alkucarrier_callbacks callbacks) {
    if (!load()) return NULL;
    alkucarrier *c = g_new0(alkucarrier, 1);
    c->callbacks = callbacks;
    c->references = 1;
    c->url = g_strdup(url);
    c->origin = g_strdup(origin);
    c->prefix = g_strdup(prefix);
    c->calls = g_cancellable_new();

    void *session = wk.webkit_network_session_new_ephemeral();
    g_signal_connect(session, "download-started", G_CALLBACK(on_download), NULL);
    void *manager = wk.webkit_user_content_manager_new();
    wk.webkit_user_content_manager_register_script_message_handler(manager, "alkucarrier", WORLD);
    g_signal_connect(manager, "script-message-received::alkucarrier", G_CALLBACK(on_message), c);
    char *site = json(origin), *name = json(object), *source = g_strdup_printf(page_script, site, name);
    void *world = wk.webkit_user_script_new_for_world(world_script, 1, 0, WORLD, NULL, NULL), *page = wk.webkit_user_script_new(source, 1, 0, NULL, NULL);
    wk.webkit_user_content_manager_add_script(manager, world);
    wk.webkit_user_content_manager_add_script(manager, page);
    wk.webkit_user_script_unref(world);
    wk.webkit_user_script_unref(page);
    g_free(site); g_free(name); g_free(source);

    void *settings = wk.webkit_settings_new();
    g_object_set(settings, "allow-file-access-from-file-urls", FALSE, "allow-universal-access-from-file-urls", FALSE, "allow-top-navigation-to-data-urls", FALSE,
                 "enable-developer-extras", FALSE, "javascript-can-access-clipboard", FALSE, "javascript-can-open-windows-automatically", FALSE,
                 "enable-media-stream", FALSE, "enable-webrtc", FALSE, "enable-encrypted-media", FALSE, "enable-media", FALSE, "enable-webaudio", FALSE,
                 "enable-webgl", FALSE, "enable-fullscreen", FALSE, "enable-html5-database", FALSE, "enable-write-console-messages-to-stdout", FALSE, NULL);
    // Nobody sees the page, and its timers must run all the same.
    void *features = wk.webkit_settings_get_all_features();
    for (size_t i = 0, count = wk.webkit_feature_list_get_length(features); i < count; i++) {
        void *feature = wk.webkit_feature_list_get(features, i);
        const char *id = wk.webkit_feature_get_identifier(feature);
        if (!strcmp(id, "HiddenPageDOMTimerThrottlingEnabled") || !strcmp(id, "HiddenPageDOMTimerThrottlingAutoIncreases") || !strcmp(id, "PageVisibilityBasedProcessSuppressionEnabled"))
            wk.webkit_settings_set_feature_enabled(settings, feature, FALSE);
    }
    wk.webkit_feature_list_unref(features);

    c->view = g_object_ref_sink(g_object_new(wk.webkit_web_view_get_type(), "network-session", session, "user-content-manager", manager, "settings", settings, NULL));
    g_object_unref(session);
    g_object_unref(manager);
    g_object_unref(settings);
    g_signal_connect(c->view, "decide-policy", G_CALLBACK(on_policy), c);
    g_signal_connect(c->view, "permission-request", G_CALLBACK(deny_permission), NULL);
    g_signal_connect(c->view, "run-file-chooser", G_CALLBACK(deny_files), NULL);
    g_signal_connect(c->view, "authenticate", G_CALLBACK(deny_login), NULL);
    g_signal_connect(c->view, "script-dialog", G_CALLBACK(refuse), NULL);
    g_signal_connect(c->view, "show-notification", G_CALLBACK(refuse), NULL);
    g_signal_connect(c->view, "print", G_CALLBACK(refuse), NULL);
    g_signal_connect(c->view, "create", G_CALLBACK(no_window), NULL);
    g_signal_connect(c->view, "web-process-terminated", G_CALLBACK(on_crash), c);
    g_signal_connect(c->view, "load-failed", G_CALLBACK(on_failed), c);
    g_signal_connect(c->view, "load-failed-with-tls-errors", G_CALLBACK(on_tls), c);

    char *rules = alkucarrier_rules(origin, prefix);
    GBytes *bytes = g_bytes_new(rules, strlen(rules));
    free(rules);
    g_mkdir_with_parents(folder, 0700);
    void *store = wk.webkit_user_content_filter_store_new(folder);
    c->references++;
    wk.webkit_user_content_filter_store_save(store, "carrier", bytes, NULL, on_rules, c);
    g_object_unref(store);
    g_bytes_unref(bytes);
    return c;
}

static void on_delivered(GObject *view, GAsyncResult *result, gpointer data) {
    alkucarrier *c = data;
    void *value = wk.webkit_web_view_evaluate_javascript_finish(view, result, NULL);
    if (!value || !wk.jsc_value_to_boolean(value)) fail(c, "terminated", 0);
    if (value) g_object_unref(value);
    release(c);
}

void alkucarrier_send(alkucarrier *c, int binary, const char *data) {
    if (c->closed || c->failed) return;
    char *text = json(data);
    char *script = g_strconcat("(function (text) { var bridge = window.TelegramWebProxy, receive = bridge && bridge.onmessage; if (typeof receive !== 'function') return false;",
        binary ? " var raw = atob(text), data = new Uint8Array(raw.length); for (var i = 0; i < raw.length; i++) data[i] = raw.charCodeAt(i); data = data.buffer;" : " var data = text;",
        // An error of the page's own is its own.
        " try { receive.call(bridge, { data: data }); } catch (e) { setTimeout(function () { throw e; }, 0); } return true; })(", text, ")", NULL);
    c->references++;
    wk.webkit_web_view_evaluate_javascript(c->view, script, -1, NULL, NULL, c->calls, on_delivered, c);
    g_free(script);
    g_free(text);
}

void alkucarrier_free(alkucarrier *c) {
    if (c->closed) return;
    c->closed = 1;
    g_cancellable_cancel(c->calls);
    void *manager = NULL;
    g_object_get(c->view, "user-content-manager", &manager, NULL);
    g_signal_handlers_disconnect_by_data(manager, c);
    g_object_unref(manager);
    g_signal_handlers_disconnect_by_data(c->view, c);
    wk.webkit_web_view_stop_loading(c->view);
    g_clear_object(&c->view);
    release(c);
}
