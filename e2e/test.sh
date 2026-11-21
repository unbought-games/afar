#!/bin/sh
# Starts the local VNC servers and runs the whole test suite against them on a booted simulator.
set -eu
cd "$(dirname "$0")"

docker compose up --detach --build --wait
. ./test.env

python3 ard_server.py 5902 "$ARD_USERNAME" "$ARD_PASSWORD" &
trap 'kill $!' EXIT

simulator=${SIMULATOR_UDID:-$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1)}

TEST_RUNNER_VNC_E2E_PORT=5901 TEST_RUNNER_VNC_E2E_PASSWORD="$VNC_PASSWORD" \
  TEST_RUNNER_VNC_E2E_ARD_PORT=5902 \
  TEST_RUNNER_VNC_E2E_ARD_USERNAME="$ARD_USERNAME" TEST_RUNNER_VNC_E2E_ARD_PASSWORD="$ARD_PASSWORD" \
  xcodebuild test -project ../VNC.xcodeproj -scheme VNC \
  -destination "platform=iOS Simulator,id=$simulator" "$@"
