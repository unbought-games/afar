#!/bin/sh
# Starts the local VNC servers and runs the whole test suite against them on a booted simulator.
set -eu
cd "$(dirname "$0")"

docker compose up --detach --build --wait
set -a
. ./test.env
set +a

python3 ard_server.py 5902 "$ARD_USERNAME" "$ARD_PASSWORD" &
fixture_pid=$!
python3 ard_server.py 5904 "$ARD_USERNAME" "$ARD_PASSWORD" --stall &
stall_pid=$!
python3 ard_server.py 5906 afar fixture-only --recovery &
recovery_pid=$!
trap 'kill "$fixture_pid" "$stall_pid" "$recovery_pid" 2>/dev/null || true' EXIT

cargo test --locked --manifest-path ../rust/afar/Cargo.toml
cargo test --locked --manifest-path ../rust/afar/Cargo.toml watch::fixture_tests -- --ignored --test-threads=1

simulator=${SIMULATOR_UDID:-$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1)}

TEST_RUNNER_AFAR_RECOVERY_FIXTURE_PORT=5906 TEST_RUNNER_VNC_E2E_STALL_PORT=5904 TEST_RUNNER_VNC_E2E_PORT=5901 TEST_RUNNER_VNC_E2E_PASSWORD="$VNC_PASSWORD" \
  TEST_RUNNER_VNC_E2E_ARD_PORT=5902 \
  TEST_RUNNER_VNC_E2E_ARD_USERNAME="$ARD_USERNAME" TEST_RUNNER_VNC_E2E_ARD_PASSWORD="$ARD_PASSWORD" \
  xcodebuild test -project ../VNC.xcodeproj -scheme VNC \
  -parallel-testing-enabled NO -destination "platform=iOS Simulator,id=$simulator" "$@"
