// The C API of the call engine, libalkucalls.so (tgcalls on WebRTC; built by scripts/linux/build-calls.sh). The app
// never links it: alkucalls_load.h opens it at run time, so the app builds and runs without it.
// Callbacks come on the engine's own threads.
#ifndef ALKUCALLS_H
#define ALKUCALLS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#define ALKUCALLS_ABI 1

typedef struct alkucalls_call alkucalls_call;
typedef struct alkucalls_camera alkucalls_camera;

enum { ALKUCALLS_CONNECTING = 0, ALKUCALLS_CONNECTED = 1, ALKUCALLS_FAILED = 2, ALKUCALLS_RECONNECTING = 3 };
enum { ALKUCALLS_VIDEO_INACTIVE = 0, ALKUCALLS_VIDEO_PAUSED = 1, ALKUCALLS_VIDEO_ACTIVE = 2 };

// One STUN or TURN server, or one Telegram reflector (login "reflector", password the peer tag in hex, turn on).
typedef struct {
    uint8_t id;
    const char *host;
    uint16_t port;
    const char *login;
    const char *password;
    int turn;
    int tcp;
} alkucalls_server;

// A picture of `width` x `height` in Cairo's ARGB32 layout (B, G, R, A bytes), upright. Valid during the callback only.
typedef void (*alkucalls_frame)(void *context, const uint8_t *bgra, int width, int height, int stride);

typedef struct {
    const char *version;           // one of alkucalls_version()
    const uint8_t *key;            // 256 bytes
    int outgoing;
    int allow_p2p;
    const char *custom_parameters; // JSON from the server, or null
    const char *log_path;          // or null
    double connect_timeout, packet_timeout;
    const alkucalls_server *servers;
    int server_count;
    const char *input_device;      // an id from alkucalls_audio_devices, "" for the default
    const char *output_device;
    double test_tone;              // above 0: no sound card; the microphone is a tone of this many hertz
    alkucalls_camera *camera;      // or null
    void *context;
    void (*state)(void *context, int state);
    void (*signal_bars)(void *context, int bars);
    void (*audio_level)(void *context, float level);
    void (*remote_media)(void *context, int audio_active, int video);
    void (*remote_battery_low)(void *context, int low);
    void (*signaling)(void *context, const uint8_t *data, int length);
    alkucalls_frame frame;         // the other side's video
} alkucalls_config;

int alkucalls_abi(void);
int alkucalls_max_layer(void);
int alkucalls_version_count(void);
const char *alkucalls_version(int index);

// Lists devices: `found` is called for each before the function returns.
typedef void (*alkucalls_device)(void *context, const char *id, const char *name);
void alkucalls_audio_devices(int input, void *context, alkucalls_device found);
void alkucalls_cameras(void *context, alkucalls_device found);

// A camera (V4L2) for the call's own video, shown through `frame`. "test" is a moving picture without a camera.
alkucalls_camera *alkucalls_camera_open(const char *device, void *context, alkucalls_frame frame, void (*failed)(void *context));
void alkucalls_camera_switch(alkucalls_camera *camera, const char *device);
void alkucalls_camera_set_active(alkucalls_camera *camera, int active);
void alkucalls_camera_close(alkucalls_camera *camera);

alkucalls_call *alkucalls_create(const alkucalls_config *config); // null: an unknown version
void alkucalls_receive_signaling(alkucalls_call *call, const uint8_t *data, int length);
void alkucalls_set_muted(alkucalls_call *call, int muted);
void alkucalls_set_camera(alkucalls_call *call, alkucalls_camera *camera); // null turns video off
void alkucalls_set_audio_devices(alkucalls_call *call, const char *input, const char *output);
void alkucalls_set_output_volume(alkucalls_call *call, float volume);
// Ends the call and frees it. Returns when no callback can come any more.
void alkucalls_stop(alkucalls_call *call);

// For tests with `test_tone`: how strong a tone of `hertz` was in the last second of what the call played (0 to 1).
double alkucalls_test_level(alkucalls_call *call, double hertz);

// Group calls (video chats). Their functions are optional: a library built before them still serves the calls above.
#define ALKUCALLS_GROUP_ABI 1

typedef struct alkucalls_group alkucalls_group;
typedef struct alkucalls_group_output alkucalls_group_output;

enum { ALKUCALLS_QUALITY_THUMBNAIL = 0, ALKUCALLS_QUALITY_MEDIUM = 1, ALKUCALLS_QUALITY_FULL = 2 };

// Who is heard, by audio source. Source 0 is the user's own microphone.
typedef struct {
    uint32_t source;
    float level;
    int voice;
} alkucalls_group_level;

typedef struct {
    const char *semantics;         // "SIM" or "FID"
    const uint32_t *sources;
    int count;
} alkucalls_group_sources;

// One participant's camera or screen to receive.
typedef struct {
    uint32_t audio_source;
    int64_t user;
    const char *endpoint;
    const alkucalls_group_sources *groups;
    int group_count;
    int min_quality, max_quality;
} alkucalls_group_video;

typedef struct {
    int custom;                    // 1: tgcalls' own engine; 0: the one on WebRTC's PeerConnection (the Mac's default)
    const char *log_path;          // or null
    const char *input_device;
    const char *output_device;
    int noise_suppression;
    double test_tone;              // as in alkucalls_config
    void *context;
    // What the server's join request takes: the own audio source and the parameters as JSON.
    void (*payload)(void *context, uint32_t source, const char *json);
    void (*network)(void *context, int connected);
    void (*levels)(void *context, const alkucalls_group_level *levels, int count);
    // Someone unknown is heard: answer with alkucalls_group_describe.
    void (*unknown)(void *context, int request, const uint32_t *sources, int count);
} alkucalls_group_config;

int alkucalls_group_abi(void);
// Starts muted. The microphone is closed until alkucalls_group_set_muted(group, 0) and closes again on mute; the
// system's own mute switch of the microphone is never touched.
alkucalls_group *alkucalls_group_create(const alkucalls_group_config *config);
// A conference call: every audio and video frame goes through `crypt` before it is sent and after it came, on the
// engine's threads. `prefix` bytes at the start stay readable for the server (encrypting only); `user` is who sent the
// frame (receiving only). Writes the result to `out` and returns its size; 0 or less drops the frame. Not in libraries
// built before it.
typedef int (*alkucalls_group_crypt)(void *context, int encrypt, int64_t user, int prefix, const uint8_t *data, int size, uint8_t *out, int capacity);
alkucalls_group *alkucalls_group_create_encrypted(const alkucalls_group_config *config, alkucalls_group_crypt crypt);
void alkucalls_group_emit_payload(alkucalls_group *group);
// The server's answer to the join request.
void alkucalls_group_join(alkucalls_group *group, const char *response);
void alkucalls_group_describe(alkucalls_group *group, int request, const uint32_t *sources, const int64_t *users, int count);
void alkucalls_group_set_muted(alkucalls_group *group, int muted);
void alkucalls_group_set_noise_suppression(alkucalls_group *group, int on);
void alkucalls_group_set_camera(alkucalls_group *group, alkucalls_camera *camera); // null turns video off
void alkucalls_group_set_audio_devices(alkucalls_group *group, const char *input, const char *output);
void alkucalls_group_set_volume(alkucalls_group *group, uint32_t source, double volume); // 1: as sent
void alkucalls_group_request_videos(alkucalls_group *group, const alkucalls_group_video *videos, int count);
// Shows the video of an endpoint, now or once it comes.
alkucalls_group_output *alkucalls_group_output_open(alkucalls_group *group, const char *endpoint, void *context, alkucalls_frame frame);
void alkucalls_group_output_close(alkucalls_group_output *output);
void alkucalls_group_stop(alkucalls_group *group); // as alkucalls_stop
// For tests: whether the microphone is open, and as alkucalls_test_level.
int alkucalls_group_test_microphone(alkucalls_group *group);
double alkucalls_group_test_level(alkucalls_group *group, double hertz);

#ifdef __cplusplus
}
#endif
#endif
