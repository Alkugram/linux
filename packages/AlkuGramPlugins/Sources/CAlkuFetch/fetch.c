#define _GNU_SOURCE
#include "alkufetch.h"
#include <arpa/inet.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

// libcurl's stable interface by its numbers (curl/curl.h).
enum {
    URL = 10002, WRITEDATA = 10001, WRITEFUNCTION = 20011, HEADERDATA = 10029, HEADERFUNCTION = 20079, HTTPHEADER = 10023, CUSTOMREQUEST = 10036,
    POSTFIELDS = 10015, POSTFIELDSIZE_LARGE = 30120, TIMEOUT_MS = 155, FOLLOWLOCATION = 52, MAXREDIRS = 68, PROTOCOLS = 181, REDIR_PROTOCOLS = 182,
    NOSIGNAL = 99, PROXY = 10004, NOBODY = 44, USERAGENT = 10018, ACCEPT_ENCODING = 10102, OPENSOCKETFUNCTION = 20163, OPENSOCKETDATA = 10164,
    NOPROGRESS = 43, XFERINFODATA = 10057, XFERINFOFUNCTION = 20219, POST = 47, NOPROXY = 10177,
    INFO_URL = 0x100001, INFO_STATUS = 0x200002, HTTP_OR_HTTPS = 3,
};
struct curl_address { int family, type, protocol; unsigned length; struct sockaddr address; };

static struct {
    int (*curl_global_init)(long);
    void *(*curl_easy_init)(void);
    int (*curl_easy_setopt)(void *, int, ...);
    int (*curl_easy_perform)(void *);
    int (*curl_easy_getinfo)(void *, int, ...);
    void (*curl_easy_cleanup)(void *);
    const char *(*curl_easy_strerror)(int);
    void *(*curl_slist_append)(void *, const char *);
    void (*curl_slist_free_all)(void *);
} curl;
static char load_error[256];

static void load(void) {
    void *library = dlopen("libcurl.so.4", RTLD_NOW | RTLD_LOCAL);
    if (!library) library = dlopen("libcurl-gnutls.so.4", RTLD_NOW | RTLD_LOCAL);
    if (!library) { snprintf(load_error, sizeof load_error, "libcurl is not installed (package libcurl4)"); return; }
#define LOAD(name) if (!(curl.name = (__typeof__(curl.name))dlsym(library, #name))) { snprintf(load_error, sizeof load_error, "libcurl has no " #name); return; }
    LOAD(curl_global_init) LOAD(curl_easy_init) LOAD(curl_easy_setopt) LOAD(curl_easy_perform) LOAD(curl_easy_getinfo) LOAD(curl_easy_cleanup)
    LOAD(curl_easy_strerror) LOAD(curl_slist_append) LOAD(curl_slist_free_all)
#undef LOAD
    curl.curl_global_init(3);
}

static int public_v4(uint32_t a) {
    static const struct { uint32_t net; int bits; } closed[] = {
        { 0x00000000, 8 }, { 0x0a000000, 8 }, { 0x64400000, 10 }, { 0x7f000000, 8 }, { 0xa9fe0000, 16 }, { 0xac100000, 12 }, { 0xc0000000, 24 },
        { 0xc0000200, 24 }, { 0xc0a80000, 16 }, { 0xc6120000, 15 }, { 0xc6336400, 24 }, { 0xcb007100, 24 }, { 0xe0000000, 3 },
    };
    for (size_t i = 0; i < sizeof closed / sizeof *closed; i++) if ((a ^ closed[i].net) >> (32 - closed[i].bits) == 0) return 0;
    return 1;
}

int alkufetch_is_public(const struct sockaddr *address) {
    if (address->sa_family == AF_INET) return public_v4(ntohl(((const struct sockaddr_in *)address)->sin_addr.s_addr));
    if (address->sa_family != AF_INET6) return 0;
    const uint8_t *b = ((const struct sockaddr_in6 *)address)->sin6_addr.s6_addr;
    uint32_t last = (uint32_t)b[12] << 24 | (uint32_t)b[13] << 16 | (uint32_t)b[14] << 8 | b[15];
    static const uint8_t mapped[12] = { [10] = 0xff, [11] = 0xff }, translated[12] = { 0, 0x64, 0xff, 0x9b };
    if (!memcmp(b, mapped, 12) || !memcmp(b, translated, 12)) return public_v4(last);
    if ((b[0] & 0xe0) != 0x20) return 0;                                 // only 2000::/3 is given out
    if (b[0] == 0x20 && b[1] == 0x02) return 0;                          // 6to4 and Teredo carry an address inside
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] < 0x02) return 0;
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) return 0;
    return 1;
}

struct buffer { char *data; size_t length, limit; int over; };
struct state { const alkufetch_request *request; struct buffer body, headers; int refused; };

static size_t append(struct buffer *b, const char *data, size_t length) {
    if (b->length + length > b->limit) { b->over = 1; return 0; }
    char *grown = realloc(b->data, b->length + length + 1);
    if (!grown) return 0;
    b->data = grown;
    memcpy(b->data + b->length, data, length);
    b->length += length;
    b->data[b->length] = 0;
    return length;
}
static size_t got_body(char *data, size_t size, size_t count, void *user) { return append(&((struct state *)user)->body, data, size * count); }
static size_t got_header(char *data, size_t size, size_t count, void *user) {
    struct state *state = user;
    // Each answer of a chain of redirects starts anew.
    if (size * count > 5 && !memcmp(data, "HTTP/", 5)) state->headers.length = 0;
    return append(&state->headers, data, size * count);
}
static int open_socket(void *user, int purpose, struct curl_address *address) {
    (void)purpose;
    struct state *state = user;
    // The proxy is the user's own choice and may be on this computer; what lies behind it is its business.
    if (!state->request->allow_local && !state->request->proxy && !alkufetch_is_public(&address->address)) { state->refused = 1; return -1; }
    return socket(address->family, address->type | SOCK_CLOEXEC, address->protocol);
}
static int progress(void *user, int64_t a, int64_t b, int64_t c, int64_t d) {
    (void)a; (void)b; (void)c; (void)d;
    const int *cancelled = ((struct state *)user)->request->cancelled;
    return cancelled && __atomic_load_n(cancelled, __ATOMIC_RELAXED);
}

void alkufetch_run(const alkufetch_request *request, alkufetch_answer *answer) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    memset(answer, 0, sizeof *answer);
    pthread_once(&once, load);
    void *handle = *load_error ? NULL : curl.curl_easy_init();
    if (!handle) { answer->error = strdup(*load_error ? load_error : "libcurl does not start"); return; }
    struct state state = { .request = request, .body = { .limit = request->limit }, .headers = { .limit = 256 << 10 } };
    void *headers = NULL;
    for (const char *const *h = request->headers; h && *h; h++) headers = curl.curl_slist_append(headers, *h);
#define SET(option, value) curl.curl_easy_setopt(handle, option, value)
    int ready = SET(URL, request->url) == 0 && SET(PROTOCOLS, (long)HTTP_OR_HTTPS) == 0 && SET(REDIR_PROTOCOLS, (long)HTTP_OR_HTTPS) == 0
        && SET(OPENSOCKETFUNCTION, open_socket) == 0 && SET(OPENSOCKETDATA, &state) == 0 && SET(PROXY, request->proxy ? request->proxy : "") == 0
        && SET(NOPROXY, "") == 0; // not the environment's exceptions
    SET(NOSIGNAL, 1L); SET(FOLLOWLOCATION, request->no_redirects ? 0L : 1L); SET(MAXREDIRS, 10L); SET(TIMEOUT_MS, request->timeout_ms);
    SET(HTTPHEADER, headers); SET(USERAGENT, "Mozilla/5.0"); SET(ACCEPT_ENCODING, "");
    SET(WRITEFUNCTION, got_body); SET(WRITEDATA, &state); SET(HEADERFUNCTION, got_header); SET(HEADERDATA, &state);
    SET(NOPROGRESS, 0L); SET(XFERINFOFUNCTION, progress); SET(XFERINFODATA, &state);
    if (request->body) { SET(POST, 1L); SET(POSTFIELDSIZE_LARGE, (int64_t)request->body_length); SET(POSTFIELDS, request->body); }
    if (!strcmp(request->method, "HEAD")) SET(NOBODY, 1L); else SET(CUSTOMREQUEST, request->method);
#undef SET
    int code = ready ? curl.curl_easy_perform(handle) : -1;
    if (!ready) answer->error = strdup("libcurl refuses the request");
    else if (state.refused && code) answer->error = strdup("Addresses of this computer and its network are closed to plugins");
    else if (state.body.over || state.headers.over) answer->error = strdup("Response too large");
    else if (code) answer->error = strdup(curl.curl_easy_strerror(code));
    else {
        char *url = NULL;
        curl.curl_easy_getinfo(handle, INFO_STATUS, &answer->status);
        curl.curl_easy_getinfo(handle, INFO_URL, &url);
        answer->url = strdup(url ? url : request->url);
        answer->body = state.body.data; answer->body_length = state.body.length;
        answer->headers = state.headers.data;
        state.body.data = state.headers.data = NULL;
    }
    free(state.body.data); free(state.headers.data);
    curl.curl_slist_free_all(headers);
    curl.curl_easy_cleanup(handle);
}

void alkufetch_free(alkufetch_answer *answer) {
    free(answer->error); free(answer->url); free(answer->headers); free(answer->body);
    memset(answer, 0, sizeof *answer);
}

int alkufetch_pipe(int ends[2]) { return pipe2(ends, O_CLOEXEC); }
