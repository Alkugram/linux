#define _GNU_SOURCE
#include "alkuplugins.h"
#include <dlfcn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// JavaScriptCore's C API by the types of its headers, every object as a plain pointer.
typedef const void *Ref;
typedef Ref (*Callback)(Ref context, void *function, void *self, size_t count, const Ref *arguments, Ref *exception);
static struct {
    void *(*JSGlobalContextCreate)(void *);
    void *(*JSContextGetGlobalObject)(Ref);
    void *(*JSStringCreateWithUTF8CString)(const char *);
    size_t (*JSStringGetMaximumUTF8CStringSize)(void *);
    size_t (*JSStringGetUTF8CString)(void *, char *, size_t);
    void (*JSStringRelease)(void *);
    Ref (*JSEvaluateScript)(Ref, void *, void *, void *, int, Ref *);
    Ref (*JSValueMakeString)(Ref, void *);
    Ref (*JSValueMakeUndefined)(Ref);
    void *(*JSValueToStringCopy)(Ref, Ref, Ref *);
    double (*JSValueToNumber)(Ref, Ref, Ref *);
    bool (*JSValueIsObject)(Ref, Ref);
    bool (*JSValueIsNumber)(Ref, Ref);
    void *(*JSValueToObject)(Ref, Ref, Ref *);
    void (*JSValueProtect)(Ref, Ref);
    bool (*JSObjectIsFunction)(Ref, void *);
    void *(*JSObjectMakeFunctionWithCallback)(Ref, void *, Callback);
    Ref (*JSObjectCallAsFunction)(Ref, void *, void *, size_t, const Ref *, Ref *);
    Ref (*JSObjectGetProperty)(Ref, void *, void *, Ref *);
    int (*jsc_options_set_boolean)(const char *, int);
} js;

static void *context, *dispatch;
static void (*post)(const char *);

const char *alkujs_load(void) {
    static char message[512];
    void *library = dlopen("libjavascriptcoregtk-6.0.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!library) { snprintf(message, sizeof message, "%s", dlerror()); return message; }
#define LOAD(name) \
    js.name = (__typeof__(js.name))dlsym(library, #name); \
    if (!js.name) { snprintf(message, sizeof message, "libjavascriptcoregtk-6.0.so.1 has no " #name); return message; }
    LOAD(JSGlobalContextCreate) LOAD(JSContextGetGlobalObject) LOAD(JSStringCreateWithUTF8CString) LOAD(JSStringGetMaximumUTF8CStringSize)
    LOAD(JSStringGetUTF8CString) LOAD(JSStringRelease) LOAD(JSEvaluateScript) LOAD(JSValueMakeString) LOAD(JSValueMakeUndefined) LOAD(JSValueToStringCopy)
    LOAD(JSValueToNumber) LOAD(JSValueIsObject) LOAD(JSValueIsNumber) LOAD(JSValueToObject) LOAD(JSValueProtect) LOAD(JSObjectIsFunction)
    LOAD(JSObjectMakeFunctionWithCallback) LOAD(JSObjectCallAsFunction) LOAD(JSObjectGetProperty) LOAD(jsc_options_set_boolean)
#undef LOAD
    // An interpreter alone needs no executable memory, which the cage refuses.
    if (!js.jsc_options_set_boolean("useJIT", 0)) { snprintf(message, sizeof message, "JavaScriptCore keeps its JIT on"); return message; }
    // By its new and its old name.
    if (!js.jsc_options_set_boolean("useWasm", 0)) js.jsc_options_set_boolean("useWebAssembly", 0);
    return NULL;
}

static char *utf8(void *string) {
    if (!string) return strdup("");
    size_t size = js.JSStringGetMaximumUTF8CStringSize(string);
    char *text = malloc(size);
    if (text) js.JSStringGetUTF8CString(string, text, size);
    js.JSStringRelease(string);
    return text;
}

static char *error_text(Ref exception) {
    char *text = utf8(js.JSValueToStringCopy(context, exception, NULL)), *result = NULL;
    int line = 0;
    if (js.JSValueIsObject(context, exception)) {
        void *name = js.JSStringCreateWithUTF8CString("line");
        Ref value = js.JSObjectGetProperty(context, js.JSValueToObject(context, exception, NULL), name, NULL);
        js.JSStringRelease(name);
        if (value && js.JSValueIsNumber(context, value)) line = (int)js.JSValueToNumber(context, value, NULL);
    }
    if (line > 0 && asprintf(&result, "%s (line %d)", text ? text : "Error", line) >= 0) { free(text); return result; }
    return text;
}

static Ref post_callback(Ref ctx, void *function, void *self, size_t count, const Ref *arguments, Ref *exception) {
    (void)function; (void)self;
    if (count > 0) {
        char *text = utf8(js.JSValueToStringCopy(ctx, arguments[0], exception));
        if (text && !*exception) post(text);
        free(text);
    }
    return js.JSValueMakeUndefined(ctx);
}

static Ref register_callback(Ref ctx, void *function, void *self, size_t count, const Ref *arguments, Ref *exception) {
    (void)function; (void)self; (void)exception;
    // Once, by the prelude.
    if (!dispatch && count > 0 && js.JSValueIsObject(ctx, arguments[0])) {
        dispatch = js.JSValueToObject(ctx, arguments[0], NULL);
        js.JSValueProtect(ctx, dispatch);
    }
    return js.JSValueMakeUndefined(ctx);
}

static Ref evaluate(const char *source, const char *name, Ref *exception) {
    void *script = js.JSStringCreateWithUTF8CString(source), *url = js.JSStringCreateWithUTF8CString(name);
    Ref value = js.JSEvaluateScript(context, script, NULL, url, 1, exception);
    js.JSStringRelease(script);
    js.JSStringRelease(url);
    return value;
}

static Ref string_value(const char *text) {
    void *string = js.JSStringCreateWithUTF8CString(text);
    Ref value = js.JSValueMakeString(context, string);
    js.JSStringRelease(string);
    return value;
}

char *alkujs_start(const char *prelude, const char *language, void (*handler)(const char *)) {
    post = handler;
    context = js.JSGlobalContextCreate(NULL);
    if (!context) return strdup("no JavaScript context");
    Ref exception = NULL, function = evaluate(prelude, "prelude", &exception);
    if (exception) return error_text(exception);
    Ref arguments[] = { js.JSObjectMakeFunctionWithCallback(context, NULL, post_callback), js.JSObjectMakeFunctionWithCallback(context, NULL, register_callback), string_value(language) };
    js.JSObjectCallAsFunction(context, js.JSValueToObject(context, function, NULL), NULL, 3, arguments, &exception);
    if (exception) return error_text(exception);
    return dispatch ? NULL : strdup("the prelude gave no function");
}

char *alkujs_eval(const char *source, const char *name) {
    Ref exception = NULL;
    evaluate(source, name, &exception);
    return exception ? error_text(exception) : NULL;
}

char *alkujs_call(const char *text) {
    Ref exception = NULL, argument = string_value(text);
    js.JSObjectCallAsFunction(context, dispatch, NULL, 1, &argument, &exception);
    return exception ? error_text(exception) : NULL;
}

void alkujs_free(char *text) { free(text); }
