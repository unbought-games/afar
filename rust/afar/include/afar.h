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
enum { AFAR_CONNECTING, AFAR_CONFIRM_PEER, AFAR_AUTHENTICATING, AFAR_WAITING_FRAME, AFAR_LIVE, AFAR_CLOSED, AFAR_CHECKING };
typedef struct { uint16_t width, height; uint8_t *pixels; size_t length; } AfarFrame;
AfarWatch *afar_watch_start(const char *host, uint16_t port);
int32_t afar_watch_status(const AfarWatch *, char *detail, size_t capacity);
bool afar_watch_confirm(AfarWatch *, const char *username, const char *password);
AfarFrame afar_watch_take_frame(const AfarWatch *);
void afar_watch_free_frame(AfarFrame);
void afar_watch_free(AfarWatch *);

// Control is selected before login. Events require a live control session.
// Coordinates are framebuffer pixels. Buttons 1–3 are left/middle/right.
// Keys use standard X11 keysyms. Release held input on focus loss.
// A false return means the event was not accepted (state, value or queue limit).
AfarWatch *afar_desktop_start(const char *host, uint16_t port, bool control);
bool afar_desktop_move(const AfarWatch *, uint16_t x, uint16_t y);
bool afar_desktop_button(const AfarWatch *, uint16_t x, uint16_t y, uint8_t button, bool down);
bool afar_desktop_key(const AfarWatch *, uint32_t keysym, bool down);
bool afar_desktop_release(const AfarWatch *);
enum { AFAR_WHEEL_UP, AFAR_WHEEL_DOWN, AFAR_WHEEL_LEFT, AFAR_WHEEL_RIGHT };
bool afar_desktop_scroll(const AfarWatch *, uint16_t x, uint16_t y, uint8_t direction);
// Zero means the scalar has no supported text mapping.
uint32_t afar_text_keysym(uint32_t scalar);
