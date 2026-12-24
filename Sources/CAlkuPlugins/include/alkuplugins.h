#ifndef ALKUPLUGINS_H
#define ALKUPLUGINS_H

#include <stddef.h>

/// JavaScriptCore of libjavascriptcoregtk-6.0 (WebKitGTK 6.0), opened at run time: one interpreter in this process, without JIT and
/// WebAssembly. The plugin's code reaches the outside only through `post(text)`.

/// Opens the library: NULL, or why it cannot.
const char *alkujs_load(void);
/// Makes the interpreter and gives it `post`, which is the first argument of the function `prelude` evaluates to; the second one
/// takes the function that `alkujs_call` calls. NULL, or a malloc'd error.
char *alkujs_start(const char *prelude, const char *language, void (*post)(const char *text));
/// Runs a script: NULL, or a malloc'd error ("TypeError: … (line 3)").
char *alkujs_eval(const char *source, const char *name);
/// Calls the function the prelude gave with one string.
char *alkujs_call(const char *text);
void alkujs_free(char *text);

/// The cage of a plugin's process. The order: alkubox_enter, load what is needed, alkubox_watch, alkubox_lock, then the plugin.

/// What the process ends with when the cage ends it.
enum { ALKUBOX_HUNG = 75, ALKUBOX_MEMORY = 76, ALKUBOX_NO_CAGE = 77, ALKUBOX_NO_ENGINE = 78 };

/// Keeps standard input, standard error and `output` (a copy of standard output, returned), closes every other file, empties the
/// environment but for the language and the time zone.
int alkubox_enter(void);
/// Starts the thread that ends the process when a call takes too long, when it takes more than `memory` bytes, or when the client is gone.
int alkubox_watch(size_t memory);
/// Allows this process nothing from here on but its memory, its clock, and reading and writing the files it has. 0 when it holds.
int alkubox_lock(void);
/// A call into the plugin begins (it may take `milliseconds`) and ends; 0 while the process waits for the client.
void alkubox_begin(int milliseconds);
void alkubox_end(void);
/// Tries what the cage must refuse; the names of what went through, separated by spaces ("" when the cage holds).
const char *alkubox_probe(void);

#endif
