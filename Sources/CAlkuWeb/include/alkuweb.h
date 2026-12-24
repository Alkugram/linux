// The window of a bot's mini app: a GTK 4 window with a WebKitGTK 6 page (docs/bots.md). Each window lives in a process of
// its own (`alkugram --web-window`): whatever a page, the engine or the desktop does to it, the app goes on and hears
// "crashed". WebKit is opened at run time, so the app starts without it. All calls on the main thread.
#ifndef ALKUWEB_H
#define ALKUWEB_H

#include "alkuwidgetpage.h"

typedef struct alkuweb alkuweb;

typedef struct {
    void *context;
    // {"origin","event","data"} from the top frame's script, and the address the window shows.
    void (*message)(void *context, const char *json, const char *address);
    // "main", "secondary", "back", "settings", "reload", "close", "size", "fullscreen", "windowed", "large", "compact", "closed", "failed", "crashed".
    void (*event)(void *context, const char *name);
    // The page wants another window, or an address that is not https.
    void (*outside)(void *context, const char *address);
} alkuweb_callbacks;

typedef void (*alkuweb_answer)(void *context, int button);

// Opens WebKitGTK; NULL when it is there, or why not ("sandbox": pages could not be kept apart from the system).
const char *alkuweb_load(void);
// The same without opening it here: asks a process of the app's own, once it is there not again.
const char *alkuweb_check(void);
// The whole program of `alkugram --web-window` and `--web-check`: never returns. `ready` is called after GTK started.
void alkuweb_serve(int check, void (*ready)(void)) __attribute__((noreturn));
// Lockdown Mode: windows made from now on keep nothing, and have no WebGL, WebGPU, WebAudio, media, WebAssembly or service workers.
void alkuweb_restrict(int on);
// folder: where cookies, storage and cache of this app live; NULL keeps nothing.
alkuweb *alkuweb_new(const char *folder, const char *title, const char *reload_label, const char *settings_label, int width, int height, alkuweb_callbacks callbacks);
// A window for one embedded player (ExternalVideo+Host.swift): it keeps nothing, may play with sound at once and fill the screen.
alkuweb *alkuweb_new_player(const char *title, const char *reload_label, int width, int height, alkuweb_callbacks callbacks);
void alkuweb_open(alkuweb *web, const char *address);
// The site of the page under the title from now on, and the event "address" whenever the page goes to another address
// (payment pages: whoever types a card number has to see whose page it is).
void alkuweb_show_address(alkuweb *web);
// The page's address; "" without one. Valid until the next call.
const char *alkuweb_address(alkuweb *web);
// Demo mode and tests: a page from memory that believes it is at `address`.
void alkuweb_open_html(alkuweb *web, const char *html, const char *address);
void alkuweb_run(alkuweb *web, const char *script);
void alkuweb_size(alkuweb *web, int *width, int *height);
// color, text_color: "#rrggbb" or NULL.
void alkuweb_button(alkuweb *web, const char *name, int visible, int active, int busy, const char *text, const char *color, const char *text_color);
void alkuweb_background(alkuweb *web, const char *color);
// A dialog of the app's own over the window; the answer is the button's index, -1 when closed.
void alkuweb_ask(alkuweb *web, const char *title, const char *text, const char *const *buttons, int cancel, alkuweb_answer answer, void *context);
// Escape brings the window back.
void alkuweb_fullscreen(alkuweb *web, int on);
// The "…" button of the title bar: Full Screen, and Browser Window / Compact Window (the events "large" and "compact").
void alkuweb_menu(alkuweb *web, const char *full_label, const char *large_label, const char *compact_label, int large);
// The window's size from now on; a full-screen window takes it when it comes back.
void alkuweb_resize(alkuweb *web, int width, int height);
// The monitor the window is on; 0 without one.
void alkuweb_monitor(alkuweb *web, int *width, int *height);
// Fetches an address with the page's cookies into a new file; answers 1, or 0 when it failed or the window closed. One at a time.
void alkuweb_download(alkuweb *web, const char *address, const char *path, alkuweb_answer done, void *context);
// Takes the window off the screen and ends its dialogs (answer -1), or brings it back.
void alkuweb_hide(alkuweb *web, int hidden);
void alkuweb_close(alkuweb *web);
// Writes the window as a PNG (checks). Call it twice, a frame or more apart.
int alkuweb_shot(alkuweb *web, const char *path);
// The window's process (tests).
int alkuweb_process(alkuweb *web);

#endif
