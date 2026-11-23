#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { AFAR_INVALID_ADDRESS = 1, AFAR_EMBEDDED_CREDENTIALS = 2, AFAR_UNSUPPORTED_OPTIONS = 3 };

typedef struct {
    char *host;  // On success, release with afar_free_host after copying.
    uint16_t port;
    uint8_t error;
} AfarEndpointResult;

AfarEndpointResult afar_parse_endpoint(const uint8_t *bytes, size_t length, bool require_scheme);
void afar_free_host(char *host);

// All handle calls are serialized by the caller. Freeing a session cancels it.
// Each returned frame owns its immutable pixel buffer until afar_watch_free_frame.
typedef struct AfarWatch AfarWatch;
enum { AFAR_CONNECTING, AFAR_CONFIRM_PEER, AFAR_AUTHENTICATING, AFAR_WAITING_FRAME, AFAR_LIVE, AFAR_CLOSED };
typedef struct { uint16_t width, height; uint8_t *pixels; size_t length; } AfarFrame;
AfarWatch *afar_watch_start(const char *host, uint16_t port);
int32_t afar_watch_status(const AfarWatch *, char *detail, size_t capacity);
bool afar_watch_confirm(AfarWatch *, const char *username, const char *password);
AfarFrame afar_watch_take_frame(const AfarWatch *);
void afar_watch_free_frame(AfarFrame);
void afar_watch_free(AfarWatch *);
