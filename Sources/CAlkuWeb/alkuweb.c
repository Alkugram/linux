#define _GNU_SOURCE
#include "webwin.h"
#include <errno.h>
#include <fcntl.h>
#include <gio/gio.h>
#include <glib-unix.h>
#include <gtk/gtk.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

// Both ends of the pair of sockets speak in GVariants "(sasai)" after their length: a name, texts, numbers. A text that is
// NULL is "\x01".
#define NONE "\x01"
#define LIMIT (64u << 20)
#define CHANNEL 3

typedef struct {
    int fd;
    GByteArray *in, *out;
    guint reads, writes;
    void (*got)(void *owner, const char *name, const char *const *texts, gsize text_count, const gint32 *numbers, gsize count);
    void (*ended)(void *owner);
    void *owner;
} channel;

static void channel_stop(channel *c) {
    if (c->reads) g_source_remove(c->reads);
    if (c->writes) g_source_remove(c->writes);
    c->reads = c->writes = 0;
    if (c->fd >= 0) close(c->fd);
    c->fd = -1;
}

static gboolean on_writable(int fd, GIOCondition condition, gpointer data);

// Sends what the socket takes now, the rest when it can: nobody waits for the other process.
static void channel_push(channel *c) {
    while (c->fd >= 0 && c->out->len) {
        ssize_t sent = send(c->fd, c->out->data, c->out->len, MSG_DONTWAIT | MSG_NOSIGNAL);
        if (sent < 0 && errno == EINTR) continue;
        if (sent <= 0) break;
        g_byte_array_remove_range(c->out, 0, (guint)sent);
    }
    // A process that does not read any more is told by the reading end when it is gone.
    if (c->fd >= 0 && c->out->len && !c->writes) c->writes = g_unix_fd_add(c->fd, G_IO_OUT, on_writable, c);
}

static gboolean on_writable(int fd, GIOCondition condition, gpointer data) {
    (void)fd;
    channel *c = data;
    c->writes = 0;
    if (!(condition & (G_IO_HUP | G_IO_ERR))) channel_push(c);
    return G_SOURCE_REMOVE;
}

static void say(channel *c, const char *name, const char *const *texts, int text_count, const gint32 *numbers, int count) {
    if (c->fd < 0 || c->out->len > LIMIT) return;
    GVariantBuilder strings;
    g_variant_builder_init(&strings, G_VARIANT_TYPE("as"));
    for (int i = 0; i < text_count; i++) {
        char *valid = texts[i] ? g_utf8_make_valid(texts[i], -1) : NULL;
        g_variant_builder_add(&strings, "s", valid ? valid : NONE);
        g_free(valid);
    }
    GVariant *message = g_variant_ref_sink(g_variant_new("(sas@ai)", name, &strings, g_variant_new_fixed_array(G_VARIANT_TYPE_INT32, numbers, (gsize)count, sizeof(gint32))));
    guint32 size = (guint32)g_variant_get_size(message);
    if (size <= LIMIT) {
        g_byte_array_append(c->out, (const guint8 *)&size, sizeof size);
        g_byte_array_append(c->out, g_variant_get_data(message), size);
    }
    g_variant_unref(message);
    channel_push(c);
}
#define SAY(c, name, ...) say(c, name, (const char *const[]){ __VA_ARGS__ }, (int)(sizeof((const char *const[]){ __VA_ARGS__ }) / sizeof(char *)), NULL, 0)
#define SAYN(c, name, ...) say(c, name, NULL, 0, (const gint32[]){ __VA_ARGS__ }, (int)(sizeof((const gint32[]){ __VA_ARGS__ }) / sizeof(gint32)))

// The next whole message, 0 without one.
static int channel_next(channel *c) {
    guint32 size;
    if (c->in->len < sizeof size) return 0;
    memcpy(&size, c->in->data, sizeof size);
    if (size > LIMIT) return -1;
    if (c->in->len < sizeof size + size) return 0;
    void *copy = g_memdup2(c->in->data + sizeof size, size);
    g_byte_array_remove_range(c->in, 0, (guint)sizeof size + size);
    GVariant *message = g_variant_ref_sink(g_variant_new_from_data(G_VARIANT_TYPE("(sasai)"), copy, size, FALSE, g_free, copy));
    GVariant *strings = g_variant_get_child_value(message, 1), *integers = g_variant_get_child_value(message, 2);
    const char *name;
    g_variant_get_child(message, 0, "&s", &name);
    gsize text_count, count;
    const char **texts = g_variant_get_strv(strings, &text_count);
    for (gsize i = 0; i < text_count; i++) if (!strcmp(texts[i], NONE)) texts[i] = NULL;
    const gint32 *numbers = g_variant_get_fixed_array(integers, &count, sizeof(gint32));
    c->got(c->owner, name, texts, text_count, numbers, count);
    g_free(texts);
    g_variant_unref(strings);
    g_variant_unref(integers);
    g_variant_unref(message);
    return 1;
}

// Takes what has come; 0 when the other end is gone.
static int channel_fill(channel *c) {
    guint8 bytes[65536];
    for (;;) {
        ssize_t got = recv(c->fd, bytes, sizeof bytes, MSG_DONTWAIT);
        if (got > 0) { g_byte_array_append(c->in, bytes, (guint)got); if (c->in->len > 2 * LIMIT) return 0; continue; }
        if (got < 0 && errno == EINTR) continue;
        return got < 0 && (errno == EAGAIN || errno == EWOULDBLOCK);
    }
}

static gboolean on_readable(int fd, GIOCondition condition, gpointer data) {
    (void)fd; (void)condition;
    channel *c = data;
    int alive = channel_fill(c), more = 0;
    while (c->fd >= 0 && (more = channel_next(c)) > 0) {}
    if (c->fd < 0) return G_SOURCE_REMOVE; // a message ended it, and its sources with it
    if (alive && more == 0) return G_SOURCE_CONTINUE;
    c->reads = 0;
    channel_stop(c);
    c->ended(c->owner);
    return G_SOURCE_REMOVE;
}

static void channel_start(channel *c, int fd) {
    c->fd = fd;
    c->in = g_byte_array_new();
    c->out = g_byte_array_new();
    g_unix_set_fd_nonblocking(fd, TRUE, NULL);
    c->reads = g_unix_fd_add(fd, G_IO_IN | G_IO_HUP | G_IO_ERR, on_readable, c);
}

// MARK: The app's side

typedef struct { int id; alkuweb_answer answer; void *context; } waiting;

struct alkuweb {
    alkuweb_callbacks callbacks;
    channel channel;
    GPid process;
    int closed, width, height, monitor_width, monitor_height, last;
    char *address;
    GArray *waits; // dialogs and the download, by number
    int downloading, shot; // the download's number; what the last picture answered, -1 while it is asked for
};

static int restricted;
void alkuweb_restrict(int on) { restricted = on; }

static void answer(alkuweb *web, int id, int value) {
    for (guint i = 0; i < web->waits->len; i++) {
        waiting w = g_array_index(web->waits, waiting, i);
        if (w.id != id) continue;
        g_array_remove_index(web->waits, i);
        if (web->downloading == id) web->downloading = 0;
        w.answer(w.context, value);
        return;
    }
}

// Whatever still waits hears that nothing came of it.
static void answer_all(alkuweb *web) {
    while (web->waits->len) {
        int id = g_array_index(web->waits, waiting, 0).id;
        answer(web, id, id == web->downloading ? 0 : -1);
    }
}

static void from_window(void *owner, const char *name, const char *const *t, gsize texts, const gint32 *n, gsize numbers) {
    alkuweb *web = owner;
    if (web->closed) return;
    if (!strcmp(name, "size") && numbers == 4) {
        web->width = n[0]; web->height = n[1]; web->monitor_width = n[2]; web->monitor_height = n[3];
    } else if (!strcmp(name, "address") && texts == 1) {
        g_free(web->address);
        web->address = g_strdup(t[0] ? t[0] : "");
    } else if (!strcmp(name, "message") && texts == 2 && t[0] && t[1]) web->callbacks.message(web->callbacks.context, t[0], t[1]);
    else if (!strcmp(name, "event") && texts == 1 && t[0]) web->callbacks.event(web->callbacks.context, t[0]);
    else if (!strcmp(name, "outside") && texts == 1 && t[0]) web->callbacks.outside(web->callbacks.context, t[0]);
    else if (!strcmp(name, "answer") && numbers == 2) answer(web, n[0], n[1]);
    else if (!strcmp(name, "shot") && numbers == 1) web->shot = n[0];
}

static void window_gone(void *owner) {
    alkuweb *web = owner;
    if (web->closed) return;
    answer_all(web);
    if (!web->closed) web->callbacks.event(web->callbacks.context, "crashed");
}

static void reaped(GPid process, int status, gpointer data) {
    (void)data;
    if (WIFSIGNALED(status)) g_printerr("alkugram: a web window's process ended with signal %d\n", WTERMSIG(status));
    else if (WEXITSTATUS(status)) g_printerr("alkugram: a web window's process ended with status %d\n", WEXITSTATUS(status));
    g_spawn_close_pid(process);
}

// The new process may take the focus as a window of this one: the desktop's word for the click that opened it.
static char **environment(void) {
    char **values = g_get_environ();
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return values;
    GdkAppLaunchContext *context = gdk_display_get_app_launch_context(display);
    GAppInfo *info = g_app_info_create_from_commandline("alkugram", "AlkuGram", G_APP_INFO_CREATE_SUPPORTS_STARTUP_NOTIFICATION, NULL);
    char *token = info ? g_app_launch_context_get_startup_notify_id(G_APP_LAUNCH_CONTEXT(context), info, NULL) : NULL;
    if (token) {
        values = g_environ_setenv(values, "XDG_ACTIVATION_TOKEN", token, TRUE);
        values = g_environ_setenv(values, "DESKTOP_STARTUP_ID", token, TRUE);
    }
    g_free(token);
    g_clear_object(&info);
    g_object_unref(context);
    return values;
}

static alkuweb *start(const char *kind, const char *const *texts, int text_count, int width, int height, alkuweb_callbacks callbacks) {
    alkuweb *web = g_new0(alkuweb, 1);
    web->callbacks = callbacks;
    web->address = g_strdup("");
    web->waits = g_array_new(FALSE, FALSE, sizeof(waiting));
    web->channel.fd = -1;
    web->channel.got = from_window;
    web->channel.ended = window_gone;
    web->channel.owner = web;
    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends)) { g_idle_add_once((GSourceOnceFunc)window_gone, web); return web; }
    const char *command[] = { "/proc/self/exe", "--web-window", NULL };
    char **values = environment();
    int target = CHANNEL;
    GError *error = NULL;
    // Of this process's files it gets its end of the pair and the three usual ones, nothing of the account's.
    gboolean ran = g_spawn_async_with_pipes_and_fds(NULL, command, (const char *const *)values, G_SPAWN_DO_NOT_REAP_CHILD, NULL, NULL, -1, -1, -1,
                                                    &ends[1], &target, 1, &web->process, NULL, NULL, NULL, &error);
    g_strfreev(values);
    close(ends[1]);
    if (!ran) {
        g_printerr("alkugram: web window: %s\n", error->message);
        g_error_free(error);
        close(ends[0]);
        g_idle_add_once((GSourceOnceFunc)window_gone, web);
        return web;
    }
    g_child_watch_add(web->process, reaped, NULL);
    channel_start(&web->channel, ends[0]);
    SAYN(&web->channel, "restrict", restricted);
    const gint32 size[] = { width, height };
    say(&web->channel, kind, texts, text_count, size, 2);
    return web;
}

alkuweb *alkuweb_new(const char *folder, const char *title, const char *reload_label, const char *settings_label, int width, int height, alkuweb_callbacks callbacks) {
    return start("new", (const char *const[]){ folder, title, reload_label, settings_label }, 4, width, height, callbacks);
}
alkuweb *alkuweb_new_player(const char *title, const char *reload_label, int width, int height, alkuweb_callbacks callbacks) {
    return start("player", (const char *const[]){ title, reload_label }, 2, width, height, callbacks);
}
void alkuweb_open(alkuweb *web, const char *address) { SAY(&web->channel, "open", address); }
void alkuweb_show_address(alkuweb *web) { SAY(&web->channel, "show-address", NULL); }
const char *alkuweb_address(alkuweb *web) { return web->address; }
void alkuweb_open_html(alkuweb *web, const char *html, const char *address) { SAY(&web->channel, "html", html, address); }
void alkuweb_run(alkuweb *web, const char *script) { SAY(&web->channel, "run", script); }
void alkuweb_size(alkuweb *web, int *width, int *height) { *width = web->width; *height = web->height; }
void alkuweb_button(alkuweb *web, const char *name, int visible, int active, int busy, const char *text, const char *color, const char *text_color) {
    say(&web->channel, "button", (const char *const[]){ name, text, color, text_color }, 4, (const gint32[]){ visible, active, busy }, 3);
}
void alkuweb_background(alkuweb *web, const char *color) { SAY(&web->channel, "background", color); }
void alkuweb_fullscreen(alkuweb *web, int on) { SAYN(&web->channel, "fullscreen", on); }
void alkuweb_menu(alkuweb *web, const char *full_label, const char *large_label, const char *compact_label, int large) {
    say(&web->channel, "menu", (const char *const[]){ full_label, large_label, compact_label }, 3, &large, 1);
}
void alkuweb_resize(alkuweb *web, int width, int height) { SAYN(&web->channel, "resize", width, height); }
void alkuweb_hide(alkuweb *web, int hidden) { SAYN(&web->channel, "hide", hidden); }

void alkuweb_monitor(alkuweb *web, int *width, int *height) {
    *width = web->monitor_width;
    *height = web->monitor_height;
    GdkDisplay *display = gdk_display_get_default();
    if (*width || !display) return;
    // Its window is still on its way.
    GdkMonitor *monitor = g_list_model_get_item(gdk_display_get_monitors(display), 0);
    if (!monitor) return;
    GdkRectangle area;
    gdk_monitor_get_geometry(monitor, &area);
    g_object_unref(monitor);
    *width = area.width;
    *height = area.height;
}

static int wait_for(alkuweb *web, alkuweb_answer done, void *context) {
    waiting w = { ++web->last, done, context };
    g_array_append_val(web->waits, w);
    return w.id;
}

void alkuweb_ask(alkuweb *web, const char *title, const char *text, const char *const *buttons, int cancel, alkuweb_answer done, void *context) {
    if (web->closed || web->channel.fd < 0) { done(context, -1); return; }
    int count = (int)g_strv_length((char **)buttons);
    const char **texts = g_new0(const char *, (gsize)count + 2);
    texts[0] = title;
    texts[1] = text;
    for (int i = 0; i < count; i++) texts[i + 2] = buttons[i];
    say(&web->channel, "ask", texts, count + 2, (const gint32[]){ wait_for(web, done, context), cancel }, 2);
    g_free(texts);
}

void alkuweb_download(alkuweb *web, const char *address, const char *path, alkuweb_answer done, void *context) {
    if (web->closed || web->channel.fd < 0 || web->downloading) { done(context, 0); return; }
    web->downloading = wait_for(web, done, context);
    say(&web->channel, "download", (const char *const[]){ address, path }, 2, &web->downloading, 1);
}

static gboolean free_later(gpointer data) {
    alkuweb *web = data;
    channel_stop(&web->channel); // the process ends with it, if it has not yet
    if (web->channel.in) g_byte_array_unref(web->channel.in);
    if (web->channel.out) g_byte_array_unref(web->channel.out);
    g_array_unref(web->waits);
    g_free(web->address);
    g_free(web);
    return G_SOURCE_REMOVE;
}

void alkuweb_close(alkuweb *web) {
    if (web->closed) return;
    SAY(&web->channel, "close", NULL);
    answer_all(web);
    web->closed = 1;
    g_timeout_add_seconds(5, free_later, web);
}

int alkuweb_shot(alkuweb *web, const char *path) {
    if (web->closed) return 0;
    web->shot = -1;
    SAY(&web->channel, "shot", path);
    // Checks alone take pictures: they may wait.
    for (gint64 end = g_get_monotonic_time() + 5 * G_USEC_PER_SEC; web->shot < 0 && web->channel.fd >= 0 && g_get_monotonic_time() < end;) g_main_context_iteration(NULL, FALSE) || (g_usleep(2000), 0);
    return web->shot > 0;
}
int alkuweb_process(alkuweb *web) { return web->process; }

const char *alkuweb_check(void) {
    static char problem[512];
    static int there;
    if (there) return NULL;
    const char *command[] = { "/proc/self/exe", "--web-check", NULL };
    char *out = NULL;
    int status = 1;
    if (!g_spawn_sync(NULL, (char **)command, NULL, G_SPAWN_DEFAULT, NULL, NULL, &out, NULL, &status, NULL)) return "the program could not be started again";
    there = status == 0;
    g_strlcpy(problem, out && *out ? g_strchomp(out) : "the check ended early", sizeof problem);
    g_free(out);
    return there ? NULL : problem;
}

// MARK: The window's side: one window, one process

static channel served;
static webwin *window;
static int leaving;

static gboolean leave(gpointer data) { (void)data; leaving = 1; return G_SOURCE_REMOVE; }

static void tell_address(void) { if (window) SAY(&served, "address", webwin_address(window)); }

static void window_message(void *context, const char *json, const char *address) { (void)context; SAY(&served, "message", json, address); }
static void window_outside(void *context, const char *address) { (void)context; SAY(&served, "outside", address); }
static void window_event(void *context, const char *name) {
    (void)context;
    if (!strcmp(name, "size")) {
        gint32 n[4] = { 0 };
        webwin_size(window, &n[0], &n[1]);
        webwin_monitor(window, &n[2], &n[3]);
        say(&served, "size", NULL, 0, n, 4);
    }
    tell_address();
    SAY(&served, "event", name);
}
static void window_answer(void *context, int value) { SAYN(&served, "answer", GPOINTER_TO_INT(context), value); }

static void app_gone(void *owner) {
    (void)owner;
    if (window) webwin_close(window);
    window = NULL;
    leaving = 1;
}

static void from_app(void *owner, const char *name, const char *const *t, gsize texts, const gint32 *n, gsize numbers) {
    (void)owner;
    alkuweb_callbacks callbacks = { NULL, window_message, window_event, window_outside };
#define IS(word, t_count, n_count) (!strcmp(name, word) && texts == (t_count) && numbers == (n_count))
    if (IS("restrict", 0, 1)) webwin_restrict(n[0]);
    else if (IS("new", 4, 2) && !window) window = webwin_new(t[0], t[1], t[2], t[3], n[0], n[1], callbacks);
    else if (IS("player", 2, 2) && !window) window = webwin_new_player(t[0], t[1], n[0], n[1], callbacks);
    if (!window) return;
    if (IS("open", 1, 0)) webwin_open(window, t[0]);
    else if (IS("show-address", 1, 0)) webwin_show_address(window);
    else if (IS("html", 2, 0)) webwin_open_html(window, t[0], t[1]);
    else if (IS("run", 1, 0)) webwin_run(window, t[0]);
    else if (IS("button", 4, 3)) webwin_button(window, t[0], n[0], n[1], n[2], t[1], t[2], t[3]);
    else if (IS("background", 1, 0)) webwin_background(window, t[0]);
    else if (IS("fullscreen", 0, 1)) webwin_fullscreen(window, n[0]);
    else if (IS("menu", 3, 1)) webwin_menu(window, t[0], t[1], t[2], n[0]);
    else if (IS("resize", 0, 2)) webwin_resize(window, n[0], n[1]);
    else if (IS("hide", 0, 1)) webwin_hide(window, n[0]);
    else if (!strcmp(name, "ask") && texts >= 2 && numbers == 2) {
        const char **buttons = g_new0(const char *, texts - 1);
        for (gsize i = 2; i < texts; i++) buttons[i - 2] = t[i];
        webwin_ask(window, t[0], t[1], buttons, n[1], window_answer, GINT_TO_POINTER(n[0]));
        g_free(buttons);
    } else if (IS("download", 2, 1)) webwin_download(window, t[0], t[1], window_answer, GINT_TO_POINTER(n[0]));
    else if (IS("shot", 1, 0)) SAYN(&served, "shot", webwin_shot(window, t[0]));
    else if (IS("close", 1, 0)) {
        webwin_close(window);
        window = NULL;
        // What the page stored is on its way to the disk.
        g_timeout_add_seconds(3, leave, NULL);
    }
}

void alkuweb_serve(int check, void (*ready)(void)) {
    if (check) {
        const char *problem = alkuweb_load();
        if (problem) { fputs(problem, stdout); fflush(stdout); }
        _exit(problem ? 1 : 0);
    }
    fcntl(CHANNEL, F_SETFD, FD_CLOEXEC);
    if (!gtk_init_check()) _exit(1);
    ready();
    if (alkuweb_load()) _exit(1);
    served.got = from_app;
    served.ended = app_gone;
    channel_start(&served, CHANNEL);
    while (!leaving) g_main_context_iteration(NULL, TRUE);
    fflush(NULL);
    _exit(0);
}
