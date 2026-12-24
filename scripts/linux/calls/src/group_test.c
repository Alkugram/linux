// Group calls without Telegram's servers. First alone, with an answer of a server nobody runs: what the join request
// takes, the own picture, requested videos, teardown. Then three participants through test_server.cpp: the microphone
// (closed until unmuted), levels, hearing and seeing each other, volume. Usage: alkucalls-group-test [log file prefix]
// or alkucalls-group-test devices (real devices: prints when the microphone should be closed and open)
#include "alkucalls.h"
#include "test_server.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static volatile int payloads, frames, own_frames, networks, levels, stopped, late, unknowns;
static volatile float own;
static volatile uint32_t source;
static char payload[65536];

static void on_payload(void *c, uint32_t s, const char *json) { (void)c; late += stopped; source = s; snprintf(payload, sizeof payload, "%s", json); payloads++; }
static void on_network(void *c, int connected) { (void)c; late += stopped; networks += connected; }
static void on_levels(void *c, const alkucalls_group_level *l, int count) {
    (void)c; late += stopped; levels++;
    for (int i = 0; i < count; i++) if (l[i].source == 0) own = l[i].level;
}
static void on_unknown(void *c, int request, const uint32_t *s, int count) { (void)c; (void)request; (void)s; (void)count; unknowns++; }
static void on_camera(void *c, const uint8_t *p, int w, int h, int stride) { (void)c; (void)p; (void)w; (void)h; (void)stride; own_frames++; }
static void on_frame(void *c, const uint8_t *p, int w, int h, int stride) { (void)c; (void)p; (void)w; (void)h; (void)stride; late += stopped; frames++; }

static const char *answer =
    "{\"transport\":{\"ufrag\":\"abcd\",\"pwd\":\"abcdefghijklmnopqrstuvwx\",\"fingerprints\":[{\"hash\":\"sha-256\",\"setup\":\"active\","
    "\"fingerprint\":\"00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF\"}],"
    "\"candidates\":[{\"port\":\"9\",\"protocol\":\"udp\",\"network\":\"1\",\"generation\":\"0\",\"id\":\"1\",\"component\":\"1\","
    "\"foundation\":\"1\",\"priority\":\"2130706431\",\"ip\":\"127.0.0.1\",\"type\":\"host\"}]},"
    "\"video\":{\"endpoint\":\"mine\",\"server_sources\":[77],\"payload-types\":[{\"id\":104,\"name\":\"H264\",\"clockrate\":90000,"
    "\"parameters\":{\"level-asymmetry-allowed\":\"1\",\"packetization-mode\":\"1\",\"profile-level-id\":\"42e01f\"},"
    "\"rtcp-fbs\":[{\"type\":\"goog-remb\"},{\"type\":\"transport-cc\"},{\"type\":\"ccm fir\"},{\"type\":\"nack\"},{\"type\":\"nack pli\"}]},"
    "{\"id\":105,\"name\":\"rtx\",\"clockrate\":90000,\"parameters\":{\"apt\":\"104\"}}],"
    "\"rtp-hdrexts\":[{\"id\":2,\"uri\":\"http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time\"},"
    "{\"id\":3,\"uri\":\"http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01\"},"
    "{\"id\":13,\"uri\":\"urn:3gpp:video-orientation\"}]}}";

static int check(const char *what, int ok) { printf("  %s: %s\n", ok ? "ok" : "FAILED", what); return !ok; }

static int run(int custom, const char *log) {
    payloads = frames = own_frames = networks = levels = stopped = late = 0; own = 0; source = 0; payload[0] = 0;
    printf("%s engine\n", custom ? "tgcalls'" : "PeerConnection");
    alkucalls_group_config config;
    memset(&config, 0, sizeof config);
    char path[512];
    if (log) { snprintf(path, sizeof path, "%s.%d.log", log, custom); config.log_path = path; }
    config.custom = custom; config.test_tone = 440; config.noise_suppression = 0;
    config.payload = on_payload; config.network = on_network; config.levels = on_levels; config.unknown = on_unknown;
    alkucalls_group *group = alkucalls_group_create(&config);
    int failed = check("created", group != 0);
    if (!group) return 1;
    alkucalls_group_emit_payload(group);
    for (int i = 0; i < 100 && !payloads; i++) usleep(50000);
    failed += check("the join parameters come", payloads == 1 && source != 0);
    failed += check("they have the transport", strstr(payload, "\"ufrag\"") && strstr(payload, "\"pwd\"") && strstr(payload, "\"sha-256\"") && strstr(payload, "\"passive\""));
    failed += check("and the video sources", strstr(payload, "\"ssrc-groups\"") && strstr(payload, "\"SIM\"") && strstr(payload, "\"FID\""));
    alkucalls_group_join(group, answer);
    sleep(1);
    failed += check("the microphone is closed after joining", !alkucalls_group_test_microphone(group));
    failed += check("levels are reported", levels > 3);
    failed += check("the own level is 0 while muted", own == 0);
    alkucalls_group_set_audio_devices(group, "", "");
    usleep(300000);
    failed += check("changing devices while muted leaves it closed", !alkucalls_group_test_microphone(group));

    alkucalls_camera *camera = alkucalls_camera_open("test", 0, on_camera, 0);
    alkucalls_group_output *mine = alkucalls_group_output_open(group, "mine", 0, on_frame);
    alkucalls_group_set_camera(group, camera);
    alkucalls_group_output *again = alkucalls_group_output_open(group, "mine", 0, on_frame);
    uint32_t sim[] = { 101, 102, 103 }, fid[] = { 101, 201 }, fid2[] = { 102, 202 }, fid3[] = { 103, 203 };
    alkucalls_group_sources sources[] = { { "SIM", sim, 3 }, { "FID", fid, 2 }, { "FID", fid2, 2 }, { "FID", fid3, 2 } };
    alkucalls_group_video video = { 55, 1234567890123, "theirs", sources, 4, ALKUCALLS_QUALITY_THUMBNAIL, ALKUCALLS_QUALITY_FULL };
    alkucalls_group_output *theirs = alkucalls_group_output_open(group, "theirs", 0, on_frame);
    alkucalls_group_request_videos(group, &video, 1);
    alkucalls_group_set_volume(group, 55, 1.5);
    sleep(2);
    printf("  frames for the own endpoint %d, from the camera %d\n", frames, own_frames);
    failed += check("the own picture comes", frames + own_frames > 10);
    alkucalls_group_request_videos(group, 0, 0);
    alkucalls_group_output_close(theirs); alkucalls_group_output_close(mine); alkucalls_group_output_close(again);
    int before = frames;
    usleep(300000);
    failed += check("closed outputs stay silent", frames == before);
    failed += check("no server, not connected", networks == 0);
    alkucalls_group_set_camera(group, 0);
    alkucalls_group_set_muted(group, 0);
    alkucalls_group_stop(group);
    stopped = 1;
    alkucalls_camera_close(camera);
    sleep(2);
    failed += check("nothing is called after the stop", late == 0);
    printf("%s engine: %s\n", custom ? "tgcalls'" : "PeerConnection", failed ? "FAIL" : "PASS");
    return failed;
}

typedef struct {
    const char *name;
    alkucalls_group *group;
    volatile uint32_t source;
    char payload[16384];
    volatile int ready, connected, frames, width, height;
    volatile float heard[3]; // the others' levels as they speak, by participant
} person;
static person people[3];
static const double tones[3] = { 440, 1000, 2500 };

static void their_payload(void *c, uint32_t s, const char *json) { person *p = c; p->source = s; snprintf(p->payload, sizeof p->payload, "%s", json); p->ready = 1; }
static void their_network(void *c, int connected) { ((person *)c)->connected = connected; }
static void their_levels(void *c, const alkucalls_group_level *l, int count) {
    person *p = c;
    for (int i = 0; i < count; i++) for (int j = 0; j < 3; j++)
        if (l[i].source == (p == &people[j] ? 0 : people[j].source)) p->heard[j] = l[i].level;
}
static void their_unknown(void *c, int request, const uint32_t *s, int count) {
    int64_t users[64];
    unknowns++;
    for (int i = 0; i < count && i < 64; i++) users[i] = 1000 + i;
    alkucalls_group_describe(((person *)c)->group, request, s, users, count > 64 ? 64 : count);
}
static void their_frame(void *c, const uint8_t *b, int w, int h, int stride) { person *p = c; (void)b; (void)stride; p->frames++; p->width = w; p->height = h; }

// The first two on `custom`, the third on the other engine, as in a real call.
static int run_server(int custom, const char *log) {
    int failed = 0;
    printf("three participants, the first two on %s\n", custom ? "tgcalls' engine" : "PeerConnection");
    memset(people, 0, sizeof people);
    unknowns = 0;
    test_server *server = test_server_create();
    static const char *names[] = { "first", "second", "third" };
    for (int i = 0; i < 3; i++) {
        person *p = &people[i];
        p->name = names[i];
        alkucalls_group_config config;
        memset(&config, 0, sizeof config);
        char path[512];
        if (log) { snprintf(path, sizeof path, "%s.%d.%s.log", log, custom, p->name); config.log_path = path; }
        config.custom = i == 2 ? !custom : custom; config.test_tone = tones[i]; config.context = p;
        config.payload = their_payload; config.network = their_network; config.levels = their_levels; config.unknown = their_unknown;
        p->group = alkucalls_group_create(&config);
        alkucalls_group_emit_payload(p->group);
        for (int j = 0; j < 100 && !p->ready; j++) usleep(50000);
        char *response = test_server_join(server, p->source, p->payload, p->name);
        alkucalls_group_join(p->group, response);
        free(response);
    }
    for (int i = 0; i < 200 && !(people[0].connected && people[1].connected && people[2].connected); i++) usleep(100000);
    failed += check("all connect", people[0].connected && people[1].connected && people[2].connected);
    sleep(2);
    int closed = 1, silent = 1;
    for (int i = 0; i < 3; i++) { closed &= !alkucalls_group_test_microphone(people[i].group); silent &= !test_server_packets(server, people[i].source); }
    failed += check("connected but not unmuted: every microphone is closed", closed);
    failed += check("and no sound was sent", silent);
    alkucalls_group_set_muted(people[0].group, 0); alkucalls_group_set_muted(people[1].group, 0);
    sleep(5);
    failed += check("unmuting opens the microphone", alkucalls_group_test_microphone(people[0].group) && alkucalls_group_test_microphone(people[1].group));
    failed += check("but not the third one's", !alkucalls_group_test_microphone(people[2].group));
    printf("  packets sent: %d %d %d\n", test_server_packets(server, people[0].source), test_server_packets(server, people[1].source), test_server_packets(server, people[2].source));
    for (int i = 0; i < 3; i++) {
        double level[3];
        for (int j = 0; j < 3; j++) level[j] = alkucalls_group_test_level(people[i].group, tones[j]);
        printf("  %s hears %.3f %.3f %.3f, levels %.2f %.2f %.2f\n", people[i].name, level[0], level[1], level[2], people[i].heard[0], people[i].heard[1], people[i].heard[2]);
        for (int j = 0; j < 3; j++) {
            int expected = j != i && j != 2;
            char text[96];
            snprintf(text, sizeof text, "the %s %s the %s", people[i].name, expected ? "hears" : "doesn't hear", people[j].name);
            failed += check(text, expected ? level[j] > 0.05 : level[j] < 0.02);
        }
    }
    failed += check("levels: the first's own and the second's", people[0].heard[0] > 0.01f && people[0].heard[1] > 0.01f);
    failed += check("a silent one has none", people[0].heard[2] == 0);
    alkucalls_group_set_volume(people[2].group, people[0].source, 0);
    sleep(2);
    failed += check("volume 0 silences only that one", alkucalls_group_test_level(people[2].group, tones[0]) < 0.01 && alkucalls_group_test_level(people[2].group, tones[1]) > 0.05);
    alkucalls_group_set_volume(people[2].group, people[0].source, 1);
    alkucalls_group_set_muted(people[1].group, 1);
    sleep(2);
    int before = test_server_packets(server, people[1].source);
    sleep(1);
    failed += check("muting closes the microphone", !alkucalls_group_test_microphone(people[1].group));
    failed += check("sends nothing any more", test_server_packets(server, people[1].source) == before);
    failed += check("is not heard, and volume 1 is back", alkucalls_group_test_level(people[2].group, tones[1]) < 0.01 && alkucalls_group_test_level(people[2].group, tones[0]) > 0.05);
    printf("  own level of the muted one %.3f\n", people[1].heard[1]);
    failed += check("own level 0", people[1].heard[1] == 0);
    alkucalls_group_set_audio_devices(people[1].group, "", "");
    usleep(300000);
    failed += check("changing devices while muted leaves it closed", !alkucalls_group_test_microphone(people[1].group));

    alkucalls_camera *camera = alkucalls_camera_open("test", 0, on_camera, 0);
    alkucalls_group_set_camera(people[0].group, camera);
    uint32_t video[6];
    test_server_video(people[0].payload, video);
    alkucalls_group_output *outputs[3] = { 0 };
    for (int i = 1; i < 3; i++) {
        alkucalls_group_sources sources[] = { { "SIM", video, 3 }, { "FID", (uint32_t[]){ video[0], video[3] }, 2 },
            { "FID", (uint32_t[]){ video[1], video[4] }, 2 }, { "FID", (uint32_t[]){ video[2], video[5] }, 2 } };
        alkucalls_group_video request = { people[0].source, 1000, "first", sources, 4, ALKUCALLS_QUALITY_THUMBNAIL, ALKUCALLS_QUALITY_FULL };
        outputs[i] = alkucalls_group_output_open(people[i].group, "first", &people[i], their_frame);
        alkucalls_group_request_videos(people[i].group, &request, 1);
    }
    sleep(8);
    printf("  video packets sent, by layer: %d %d %d\n", test_server_packets(server, video[0]), test_server_packets(server, video[1]), test_server_packets(server, video[2]));
    for (int i = 1; i < 3; i++) {
        printf("  %s sees %d frames of %dx%d\n", people[i].name, people[i].frames, people[i].width, people[i].height);
        failed += check(i == 1 ? "the second sees the first's camera" : "the third sees it", people[i].frames > 20);
    }
    alkucalls_group_set_camera(people[0].group, 0);
    sleep(1);
    int seen = people[1].frames;
    sleep(1);
    failed += check("turning it off ends it", people[1].frames - seen < 3);
    printf("  asked who is heard %d times\n", unknowns);
    for (int i = 1; i < 3; i++) alkucalls_group_output_close(outputs[i]);
    for (int i = 0; i < 3; i++) alkucalls_group_stop(people[i].group);
    alkucalls_camera_close(camera);
    sleep(2);
    test_server_destroy(server);
    printf("%s\n", failed ? "FAIL" : "PASS");
    return failed;
}

// A stand-in for TDLib's encryption: every byte after the prefix changes, and a key at the end says whose it is.
typedef struct { int key; volatile int encrypted, decrypted, refused, unnamed; } cipher;
static int crypt_frame(void *c, int encrypt, int64_t user, int prefix, const uint8_t *data, int size, uint8_t *out, int capacity) {
    cipher *k = *(cipher **)((char *)c + sizeof(person));
    if (encrypt) {
        if (size + 5 > capacity) return 0;
        for (int i = 0; i < size; i++) out[i] = i < prefix ? data[i] : data[i] ^ 0x5a ^ k->key;
        for (int i = 0; i < 4; i++) out[size + i] = prefix >> (8 * i);
        out[size + 4] = k->key;
        k->encrypted++;
        return size + 5;
    }
    if (!user) k->unnamed++;
    if (size < 5 || data[size - 1] != k->key) { k->refused++; return 0; }
    size -= 5;
    prefix = data[size] | data[size + 1] << 8 | data[size + 2] << 16;
    for (int i = 0; i < size; i++) out[i] = i < prefix ? data[i] : data[i] ^ 0x5a ^ k->key;
    k->decrypted++;
    return size;
}
typedef struct { person person; cipher *cipher; } keyed;

// A conference call: two with the same key, a third with another one, who gets the same packets and hears nothing.
static int run_conference(int custom, const char *log) {
    int failed = 0;
    printf("a conference call on %s\n", custom ? "tgcalls' engine" : "PeerConnection");
    static keyed all[3];
    static cipher ciphers[3];
    memset(all, 0, sizeof all); memset(ciphers, 0, sizeof ciphers);
    unknowns = 0;
    test_server *server = test_server_create();
    for (int i = 0; i < 3; i++) {
        person *p = &all[i].person;
        all[i].cipher = &ciphers[i];
        ciphers[i].key = i == 2 ? 9 : 7;
        alkucalls_group_config config;
        memset(&config, 0, sizeof config);
        char path[512];
        if (log) { snprintf(path, sizeof path, "%s.%d.conference%d.log", log, custom, i); config.log_path = path; }
        config.custom = custom; config.test_tone = tones[i]; config.context = p;
        config.payload = their_payload; config.network = their_network; config.unknown = their_unknown;
        p->group = alkucalls_group_create_encrypted(&config, crypt_frame);
        alkucalls_group_emit_payload(p->group);
        for (int j = 0; j < 100 && !p->ready; j++) usleep(50000);
        char *response = test_server_join(server, p->source, p->payload, i ? i == 1 ? "b" : "c" : "a");
        alkucalls_group_join(p->group, response);
        free(response);
    }
    for (int i = 0; i < 200 && !(all[0].person.connected && all[1].person.connected && all[2].person.connected); i++) usleep(100000);
    failed += check("all connect", all[0].person.connected && all[1].person.connected && all[2].person.connected);
    alkucalls_group_set_muted(all[0].person.group, 0);
    alkucalls_camera *camera = alkucalls_camera_open("test", 0, on_camera, 0);
    alkucalls_group_set_camera(all[0].person.group, camera);
    uint32_t video[6];
    test_server_video(all[0].person.payload, video);
    alkucalls_group_output *outputs[3] = { 0 };
    for (int i = 1; i < 3; i++) {
        alkucalls_group_sources sources[] = { { "FID", (uint32_t[]){ video[0], video[3] }, 2 } };
        alkucalls_group_video request = { all[0].person.source, 1000, "a", sources, 1, ALKUCALLS_QUALITY_THUMBNAIL, ALKUCALLS_QUALITY_FULL };
        outputs[i] = alkucalls_group_output_open(all[i].person.group, "a", &all[i].person, their_frame);
        alkucalls_group_request_videos(all[i].person.group, &request, 1);
    }
    sleep(9);
    double same = alkucalls_group_test_level(all[1].person.group, tones[0]), other = alkucalls_group_test_level(all[2].person.group, tones[0]);
    printf("  encrypted %d; the second read %d and hears %.3f, sees %d; the third refused %d, hears %.3f, sees %d; without a name %d\n", ciphers[0].encrypted,
           ciphers[1].decrypted, same, all[1].person.frames, ciphers[2].refused, other, all[2].person.frames, ciphers[1].unnamed);
    failed += check("the one with the key hears", same > 0.05 && ciphers[1].decrypted > 100);
    failed += check("and sees", all[1].person.frames > 20);
    failed += check("the one with another key gets it and neither hears nor sees", ciphers[2].refused > 100 && other < 0.02 && all[2].person.frames == 0);
    failed += check("every frame names who sent it", ciphers[1].unnamed == 0);
    alkucalls_group_set_camera(all[0].person.group, 0);
    for (int i = 1; i < 3; i++) alkucalls_group_output_close(outputs[i]);
    for (int i = 0; i < 3; i++) alkucalls_group_stop(all[i].person.group);
    int before = ciphers[0].encrypted + ciphers[1].decrypted + ciphers[2].refused;
    alkucalls_camera_close(camera);
    sleep(2);
    failed += check("nothing is asked after the stop", before == ciphers[0].encrypted + ciphers[1].decrypted + ciphers[2].refused);
    test_server_destroy(server);
    printf("%s\n", failed ? "FAIL" : "PASS");
    return failed;
}

static int run_devices(int custom) {
    test_server *server = test_server_create();
    memset(people, 0, sizeof people);
    for (int i = 0; i < 2; i++) {
        person *p = &people[i];
        alkucalls_group_config config;
        memset(&config, 0, sizeof config);
        config.custom = custom; config.input_device = config.output_device = ""; config.context = p;
        config.test_tone = i ? 1000 : 0;
        config.payload = their_payload; config.network = their_network; config.levels = their_levels; config.unknown = their_unknown;
        p->group = alkucalls_group_create(&config);
        alkucalls_group_emit_payload(p->group);
        for (int j = 0; j < 100 && !p->ready; j++) usleep(50000);
        char *response = test_server_join(server, p->source, p->payload, i ? "b" : "a");
        alkucalls_group_join(p->group, response);
        free(response);
    }
    for (int i = 0; i < 200 && !(people[0].connected && people[1].connected); i++) usleep(100000);
    alkucalls_group_set_muted(people[1].group, 0);
    sleep(2);
    printf("closed\n"); sleep(3);
    alkucalls_group_set_muted(people[0].group, 0);
    sleep(2); printf("open\n"); sleep(3);
    double heard = alkucalls_group_test_level(people[1].group, 440);
    alkucalls_group_set_muted(people[0].group, 1);
    sleep(1); printf("closed\n"); sleep(3);
    printf("the other hears the microphone (440 Hz) at %.3f\n", heard);
    alkucalls_group_stop(people[0].group); alkucalls_group_stop(people[1].group);
    sleep(2);
    printf("end\n");
    return heard <= 0.02;
}

int main(int argc, char **argv) {
    setvbuf(stdout, 0, _IOLBF, 0);
    if (alkucalls_group_abi() != ALKUCALLS_GROUP_ABI) return 2;
    if (argc > 2 && !strcmp(argv[1], "devices")) return run_devices(atoi(argv[2]));
    if (argc > 2 && !strcmp(argv[1], "conference")) return run_conference(atoi(argv[2]), argc > 3 ? argv[3] : 0);
    const char *log = argc > 1 ? argv[1] : 0;
    if (argc > 2) return run_server(atoi(argv[2]), log);
    return run(0, log) + run(1, log) + run_server(0, log) + run_server(1, log) + run_conference(0, log) + run_conference(1, log);
}
