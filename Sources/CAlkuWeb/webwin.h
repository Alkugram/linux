// The window itself, in the process that has it (alkuweb.c puts it in one of its own). The functions are alkuweb.h's.
#ifndef WEBWIN_H
#define WEBWIN_H

#include "alkuweb.h"

typedef struct webwin webwin;

void webwin_restrict(int on);
webwin *webwin_new(const char *folder, const char *title, const char *reload_label, const char *settings_label, int width, int height, alkuweb_callbacks callbacks);
webwin *webwin_new_player(const char *title, const char *reload_label, int width, int height, alkuweb_callbacks callbacks);
void webwin_open(webwin *web, const char *address);
void webwin_show_address(webwin *web);
const char *webwin_address(webwin *web);
void webwin_open_html(webwin *web, const char *html, const char *address);
void webwin_run(webwin *web, const char *script);
void webwin_size(webwin *web, int *width, int *height);
void webwin_button(webwin *web, const char *name, int visible, int active, int busy, const char *text, const char *color, const char *text_color);
void webwin_background(webwin *web, const char *color);
void webwin_ask(webwin *web, const char *title, const char *text, const char *const *buttons, int cancel, alkuweb_answer answer, void *context);
void webwin_fullscreen(webwin *web, int on);
void webwin_menu(webwin *web, const char *full_label, const char *large_label, const char *compact_label, int large);
void webwin_resize(webwin *web, int width, int height);
void webwin_monitor(webwin *web, int *width, int *height);
void webwin_download(webwin *web, const char *address, const char *path, alkuweb_answer done, void *context);
void webwin_hide(webwin *web, int hidden);
void webwin_close(webwin *web);
int webwin_shot(webwin *web, const char *path);

#endif
