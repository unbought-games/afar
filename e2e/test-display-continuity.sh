#!/bin/sh
# Run against one booted iOS simulator. The peer refuses a replacement socket.
set -eu
cd "$(dirname "$0")/.."
device=${SIMULATOR_UDID:?Select a booted simulator with SIMULATOR_UDID}
port=${AFAR_ADAPTIVE_PORT:-15950}
policy=${AFAR_RESIZE_POLICY:-accept}
log=$(mktemp)
"${PYTHON:-python3}" -u e2e/apple_media_fixture.py --port "$port" --resize "$policy" --strips "${AFAR_MEDIA_FIXTURE_STRIPS:-1}" \
    --openssl "${OPENSSL:-openssl}" --check-edge --single-session >"$log" 2>&1 &
fixture=$!
cleanup() {
    kill "$fixture" 2>/dev/null || true
    wait "$fixture" 2>/dev/null || true
    cat "$log"
    rm -f "$log"
}
trap cleanup EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do
    grep -q '^Fixture public key' "$log" && break
    kill -0 "$fixture" || exit 1
    sleep 1
done
if [ "$policy" = pause ]; then export TEST_RUNNER_AFAR_PAUSED_ENCODER=1; fi
if [ "$policy" = ignore ]; then export TEST_RUNNER_AFAR_IGNORE_RESIZE=1; fi
fingerprint=$(awk '/^Fixture public key / { print $4; exit }' "$log")
test -n "$fingerprint"
TEST_RUNNER_AFAR_ADAPTIVE_PORT="$port" TEST_RUNNER_AFAR_ADAPTIVE_PIN="$fingerprint" xcodebuild test -project VNC.xcodeproj -scheme VNC \
    -destination "id=$device" -parallel-testing-enabled NO \
    -only-testing:VNCUITests/DesktopConnectionTests/testAdaptiveDisplayContinuity "$@"
test "$(grep -c '^Connection ' "$log")" = 1
test "$(grep -c '^Authenticated login ' "$log")" = 1
test "$(grep -c '^Display created ' "$log")" = 1
