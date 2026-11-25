#!/bin/sh
# Run on a disposable simulator with an empty Afar library. Xcode test
# attachments contain the empty, populated, edit and changed-key screenshots.
set -eu
cd "$(dirname "$0")/.."
: "${SIMULATOR_UDID:?Set SIMULATOR_UDID to the disposable iPhone or iPad simulator}"
media_port=${AFAR_SAVED_MEDIA_PORT:-15944}
legacy_port=${AFAR_SAVED_LEGACY_PORT:-15946}
log=$(mktemp)
"${PYTHON:-python3}" e2e/apple_media_fixture.py --saved-computers-test --port "$media_port" \
    --openssl "${OPENSSL:-openssl}" >"$log" 2>&1 &
media_pid=$!
python3 e2e/ard_server.py "$legacy_port" studio studio-test &
legacy_pid=$!
cleanup() {
    if [ "$?" -ne 0 ]; then cat "$log" >&2; fi
    kill "$media_pid" "$legacy_pid" 2>/dev/null || true
    wait "$media_pid" 2>/dev/null || true
    wait "$legacy_pid" 2>/dev/null || true
    rm -f "$log"
}
trap cleanup EXIT
attempt=0
while ! grep -q '^Fixture public key ' "$log"; do
    if ! kill -0 "$media_pid" || [ "$attempt" -ge 30 ]; then cat "$log" >&2; exit 1; fi
    sleep 1
    attempt=$((attempt + 1))
done
kill -0 "$legacy_pid"
TEST_RUNNER_AFAR_SAVED_MEDIA_PORT="$media_port" TEST_RUNNER_AFAR_SAVED_LEGACY_PORT="$legacy_port" \
    xcodebuild test -project VNC.xcodeproj -scheme VNC -destination "id=$SIMULATOR_UDID" \
    -parallel-testing-enabled NO -only-testing:VNCUITests/SavedComputerTests "$@"
grep -F 'Changed key: client canceled before credentials' "$log"
grep -F 'Missing key: client canceled before credentials' "$log"
