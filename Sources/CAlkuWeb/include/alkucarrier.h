// A web proxy's relay page (TDLib's webProxyCarrier): one page of WebKitGTK in no window, that may open nothing but its own
// folder of its own site and speaks with the app through one object, `TelegramWebProxy`. All calls on the main thread.
#ifndef ALKUCARRIER_H
#define ALKUCARRIER_H

typedef struct alkucarrier alkucarrier;

typedef struct {
    void *context;
    // What the page passed to postMessage: a text, or bytes in base64.
    void (*message)(void *context, int binary, const char *data);
    // "load" (it did not open, or wanted to go elsewhere; code: WebKit's error, a HTTP status or 0) or "terminated".
    void (*failed)(void *context, const char *reason, int code);
} alkucarrier_callbacks;

// NULL when WebKitGTK is missing or too old. `folder`: a private folder for the compiled rules of what may be loaded.
alkucarrier *alkucarrier_new(const char *url, const char *origin, const char *path_prefix, const char *object, const char *folder, alkucarrier_callbacks callbacks);
// In the order of the calls.
void alkucarrier_send(alkucarrier *carrier, int binary, const char *data);
// Nothing is told after this.
void alkucarrier_free(alkucarrier *carrier);
// The rules as WebKit reads them (tests); free it with free().
char *alkucarrier_rules(const char *origin, const char *path_prefix);
// Tests: a page from memory in place of the site's.
extern const char *alkucarrier_test_page;

#endif
