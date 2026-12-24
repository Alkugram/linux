#ifndef ALKUFETCH_H
#define ALKUFETCH_H

#include <stddef.h>
#include <sys/socket.h>

/// One HTTP(S) request for a plugin or for MarketService, through the system's libcurl (opened at run time). It reaches public addresses only: the
/// address is checked when the connection is made, so neither a redirect nor a name that points home gets around it. No cookies,
/// no proxy but the one given, no saved passwords, no other protocol.
typedef struct {
    const char *url, *method;
    const char *const *headers; // "Name: value", ended by NULL
    const char *body;           // NULL for none
    size_t body_length, limit;  // of the answer's body
    long timeout_ms;
    int allow_local;            // tests, which talk to a server of their own
    const char *proxy;          // "socks5h://…", which also looks the names up; NULL for none
    int no_redirects;           // a redirect is the answer (AlkuGram's own service: its headers go to nobody else)
    const int *cancelled;       // stops the request when it becomes nonzero
} alkufetch_request;

typedef struct {
    char *error; // NULL when there is an answer
    long status;
    char *url, *headers, *body;
    size_t body_length;
} alkufetch_answer;

/// Blocks until the answer or the time is out; free it with alkufetch_free.
void alkufetch_run(const alkufetch_request *request, alkufetch_answer *answer);
void alkufetch_free(alkufetch_answer *answer);
/// Whether an address is one of the internet's: not this computer, its network, or a reserved one.
int alkufetch_is_public(const struct sockaddr *address);

/// pipe2(O_CLOEXEC), which Glibc's module leaves out.
int alkufetch_pipe(int ends[2]);

#endif
