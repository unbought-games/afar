#!/bin/sh
# Run the Linux consumer against a loopback-only HEVC display and check input.
set -eu
cd "$(dirname "$0")"
port=${AFAR_MEDIA_FIXTURE_PORT:-15940}
info=$(mktemp)
"${PYTHON:-python3}" apple_media_fixture.py --port "$port" --strips "${AFAR_MEDIA_FIXTURE_STRIPS:-4}" --openssl "${OPENSSL:-openssl}" >"$info" 2>&1 &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true; rm -f "$info"' EXIT
attempt=0
while ! grep -q '^Fixture public key ' "$info"; do
    if ! kill -0 "$fixture" 2>/dev/null || [ "$attempt" -ge 60 ]; then
        cat "$info" >&2
        exit 1
    fi
    sleep 1
    attempt=$((attempt + 1))
done
fingerprint=$(awk '/^Fixture public key / { print $4; exit }' "$info")
printf '%s\n' fixture-only | cargo run --manifest-path ../rust/afar/Cargo.toml --locked \
    --release --features linux-ffmpeg --example apple-desktop -- \
    "127.0.0.1:$port" "$fingerprint" afar --check-fixture-input >/dev/null
