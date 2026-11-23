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
