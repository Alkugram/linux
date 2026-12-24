// Opens libalkucalls.so at run time.
#ifndef ALKUCALLS_LOAD_H
#define ALKUCALLS_LOAD_H
#include "alkucalls.h"

typedef struct {
    __typeof__(&alkucalls_max_layer) max_layer;
    __typeof__(&alkucalls_version_count) version_count;
    __typeof__(&alkucalls_version) version;
    __typeof__(&alkucalls_audio_devices) audio_devices;
    __typeof__(&alkucalls_cameras) cameras;
    __typeof__(&alkucalls_camera_open) camera_open;
    __typeof__(&alkucalls_camera_switch) camera_switch;
    __typeof__(&alkucalls_camera_set_active) camera_set_active;
    __typeof__(&alkucalls_camera_close) camera_close;
    __typeof__(&alkucalls_create) create;
    __typeof__(&alkucalls_receive_signaling) receive_signaling;
    __typeof__(&alkucalls_set_muted) set_muted;
    __typeof__(&alkucalls_set_camera) set_camera;
    __typeof__(&alkucalls_set_audio_devices) set_audio_devices;
    __typeof__(&alkucalls_set_output_volume) set_output_volume;
    __typeof__(&alkucalls_stop) stop;
    __typeof__(&alkucalls_test_level) test_level;
} alkucalls_api;

// Fills `api` from the library at `path` (a file name is searched for as dlopen does). Returns null when it worked,
// otherwise why not (valid until the next call). The library stays loaded.
const char *alkucalls_load(const char *path, alkucalls_api *api);

typedef struct {
    __typeof__(&alkucalls_group_create) create;
    __typeof__(&alkucalls_group_emit_payload) emit_payload;
    __typeof__(&alkucalls_group_join) join;
    __typeof__(&alkucalls_group_describe) describe;
    __typeof__(&alkucalls_group_set_muted) set_muted;
    __typeof__(&alkucalls_group_set_noise_suppression) set_noise_suppression;
    __typeof__(&alkucalls_group_set_camera) set_camera;
    __typeof__(&alkucalls_group_set_audio_devices) set_audio_devices;
    __typeof__(&alkucalls_group_set_volume) set_volume;
    __typeof__(&alkucalls_group_request_videos) request_videos;
    __typeof__(&alkucalls_group_output_open) output_open;
    __typeof__(&alkucalls_group_output_close) output_close;
    __typeof__(&alkucalls_group_stop) stop;
    __typeof__(&alkucalls_group_test_microphone) test_microphone;
    __typeof__(&alkucalls_group_test_level) test_level;
    __typeof__(&alkucalls_group_create_encrypted) create_encrypted; // null in an older library
} alkucalls_group_api;

// The group calls of a library that alkucalls_load opened.
const char *alkucalls_load_group(const char *path, alkucalls_group_api *api);
#endif
