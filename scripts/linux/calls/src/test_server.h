// A media server for tests, in the test's own process: every participant's sound and lowest video layer go to all the
// others, unchanged. Telegram's does the same job with choosing layers, mixing and limits, which this doesn't check.
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct test_server test_server;
test_server *test_server_create(void);
// Takes the engine's join parameters; the answer (malloc'ed JSON) is what the server's join request would return.
char *test_server_join(test_server *server, uint32_t source, const char *payload, const char *endpoint);
int test_server_packets(test_server *server, uint32_t source); // the packets that came from it
// The video sources in the join parameters: 3 layers, then their repair sources.
void test_server_video(const char *payload, uint32_t out[6]);
void test_server_destroy(test_server *server);
#ifdef __cplusplus
}
#endif
