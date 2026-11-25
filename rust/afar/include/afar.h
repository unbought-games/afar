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
// Connect using the system network route and negotiate an interactive desktop.
AfarWatch *afar_desktop_connect(const char *host, uint16_t port);
void afar_desktop_prefer_size(const AfarWatch *, uint16_t width, uint16_t height, uint16_t backing_width, uint16_t backing_height);
bool afar_desktop_uses_video(const AfarWatch *);
AfarWatch *afar_watch_start(const char *host, uint16_t port);
int32_t afar_watch_status(const AfarWatch *, char *detail, size_t capacity);
// AFAR_CONFIRM_PEER detail is the socket peer address. Query the pending
// method before prompting; unknown methods should stop the attempt.
enum { AFAR_LOGIN_UNAVAILABLE = 0, AFAR_LOGIN_VNC_PASSWORD = 2, AFAR_LOGIN_APPLE_ACCOUNT = 30 };
int32_t afar_desktop_login_method(const AfarWatch *);
// Confirmation answers only the indicated challenge. A mismatch leaves it pending.
bool afar_watch_confirm_vnc_password(AfarWatch *, const char *password);
bool afar_watch_confirm(AfarWatch *, const char *username, const char *password);
AfarFrame afar_watch_take_frame(const AfarWatch *);
void afar_watch_free_frame(AfarFrame);
void afar_watch_free(AfarWatch *);

// Control is selected before login. Events require a live control session.
// Coordinates are framebuffer pixels. Buttons 1–3 are left/middle/right.
// Keys use standard X11 keysyms. Release held input on focus loss.
// A false return means the event was not accepted (state, value or queue limit).
AfarWatch *afar_desktop_start(const char *host, uint16_t port, bool control);
// Original start functions accept Apple account login only.
enum { AFAR_AUTH_APPLE_ACCOUNT_ONLY, AFAR_AUTH_PREFER_APPLE_ALLOW_VNC_PASSWORD };
AfarWatch *afar_desktop_start_with_auth(const char *host, uint16_t port, bool control, int32_t policy);
bool afar_desktop_move(const AfarWatch *, uint16_t x, uint16_t y);
bool afar_desktop_button(const AfarWatch *, uint16_t x, uint16_t y, uint8_t button, bool down);
bool afar_desktop_key(const AfarWatch *, uint32_t keysym, bool down);
bool afar_desktop_release(const AfarWatch *);
enum { AFAR_WHEEL_UP, AFAR_WHEEL_DOWN, AFAR_WHEEL_LEFT, AFAR_WHEEL_RIGHT };
bool afar_desktop_scroll(const AfarWatch *, uint16_t x, uint16_t y, uint8_t direction);
// Zero means the scalar has no supported text mapping.
uint32_t afar_text_keysym(uint32_t scalar);

AfarWatch *afar_desktop_start_high_performance(const char *host, uint16_t port, bool control);
typedef struct { uint16_t width, height; uint8_t *bytes; size_t len; uint32_t source, time; uint16_t order; bool end; } AfarNal;
typedef struct { AfarNal nal; uint64_t generation; bool single_image; } AfarVideoUnit;
AfarVideoUnit afar_video_take_unit(AfarWatch *);
AfarNal afar_video_take_nal(AfarWatch *);
void afar_video_free_nal(AfarNal);
void afar_video_refresh(AfarWatch *);
void afar_video_presented(AfarWatch *);
bool afar_video_presented_frame(AfarWatch *, uint64_t round, uint16_t width, uint16_t height, uint16_t decoded_width, uint16_t decoded_height);
