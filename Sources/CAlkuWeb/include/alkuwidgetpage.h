// The page that shows a bot's widget (docs/widgets.md): one WebKitGTK page with the sandbox's renderer in it and nothing
// else, no network, no files, no way to another address. It sits unseen in the app's drawing area; the app gets its
// pictures and draws them itself, and the pointer reaches the page where the app says it is free. Main thread only.
#ifndef ALKUWIDGETPAGE_H
#define ALKUWIDGETPAGE_H

typedef struct alkuwidgetpage alkuwidgetpage;

typedef struct {
    void *context;
    // What the renderer posted (JSON).
    void (*message)(void *context, const char *json);
    // A new picture: premultiplied BGRA rows without padding, valid during the call.
    void (*picture)(void *context, const unsigned char *pixels, int width, int height);
    // The pointer moved over the page, in the drawing area's points: the app may say now that something covers it there.
    void (*pointer)(void *context, double x, double y);
    // The page is gone or did not open; no more calls.
    void (*failed)(void *context, const char *reason);
} alkuwidgetpage_callbacks;

// `window`: the GtkWindow with the drawing area. `renderer`: the renderer's script. `folder`: a private folder for the
// compiled rule that blocks every address. NULL when WebKitGTK is missing or cannot keep pages apart from the system.
alkuwidgetpage *alkuwidgetpage_new(void *window, const char *renderer, int dark, const char *folder, alkuwidgetpage_callbacks callbacks);
void alkuwidgetpage_send(alkuwidgetpage *page, const char *json);
void alkuwidgetpage_scheme(alkuwidgetpage *page, int dark);
// Where the widget is in the window, in points.
void alkuwidgetpage_place(alkuwidgetpage *page, double x, double y, int width, int height);
// Whether the pointer goes to the page there, or to the app.
void alkuwidgetpage_touchable(alkuwidgetpage *page, int on);
// An unseen page sleeps.
void alkuwidgetpage_visible(alkuwidgetpage *page, int on);
void alkuwidgetpage_free(alkuwidgetpage *page);

#endif
