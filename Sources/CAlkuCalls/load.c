#include "alkucalls_load.h"
#include <dlfcn.h>
#include <stdio.h>

const char *alkucalls_load(const char *path, alkucalls_api *api) {
    static char message[512];
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        snprintf(message, sizeof message, "%s", dlerror());
        return message;
    }
    int (*abi)(void) = (int (*)(void))dlsym(library, "alkucalls_abi");
    if (!abi || abi() != ALKUCALLS_ABI) {
        snprintf(message, sizeof message, "%s: another version of the call engine (%d, wanted %d)", path, abi ? abi() : 0, ALKUCALLS_ABI);
        dlclose(library);
        return message;
    }
#define LOAD(name) \
    api->name = (__typeof__(api->name))dlsym(library, "alkucalls_" #name); \
    if (!api->name) { snprintf(message, sizeof message, "%s: no alkucalls_" #name, path); return message; }
    LOAD(max_layer) LOAD(version_count) LOAD(version) LOAD(audio_devices) LOAD(cameras)
    LOAD(camera_open) LOAD(camera_switch) LOAD(camera_set_active) LOAD(camera_close)
    LOAD(create) LOAD(receive_signaling) LOAD(set_muted) LOAD(set_camera) LOAD(set_audio_devices)
    LOAD(set_output_volume) LOAD(stop) LOAD(test_level)
#undef LOAD
    return 0;
}

const char *alkucalls_load_group(const char *path, alkucalls_group_api *api) {
    static char message[512];
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        snprintf(message, sizeof message, "%s", dlerror());
        return message;
    }
    int (*abi)(void) = (int (*)(void))dlsym(library, "alkucalls_group_abi");
    if (!abi || abi() != ALKUCALLS_GROUP_ABI) {
        snprintf(message, sizeof message, "%s: no group calls in this version (%d, wanted %d)", path, abi ? abi() : 0, ALKUCALLS_GROUP_ABI);
        dlclose(library);
        return message;
    }
#define LOAD(name) \
    api->name = (__typeof__(api->name))dlsym(library, "alkucalls_group_" #name); \
    if (!api->name) { snprintf(message, sizeof message, "%s: no alkucalls_group_" #name, path); return message; }
    LOAD(create) LOAD(emit_payload) LOAD(join) LOAD(describe) LOAD(set_muted) LOAD(set_noise_suppression) LOAD(set_camera) LOAD(set_audio_devices)
    LOAD(set_volume) LOAD(request_videos) LOAD(output_open) LOAD(output_close) LOAD(stop) LOAD(test_microphone) LOAD(test_level)
#undef LOAD
    api->create_encrypted = (__typeof__(api->create_encrypted))dlsym(library, "alkucalls_group_create_encrypted");
    return 0;
}
