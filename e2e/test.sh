#!/bin/sh
# Starts the local VNC server and runs the whole test suite against it on a booted simulator.
set -eu
cd "$(dirname "$0")"

docker compose up --detach --build --wait
. ./test.env

simulator=${SIMULATOR_UDID:-$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1)}

TEST_RUNNER_VNC_E2E_PORT=5901 TEST_RUNNER_VNC_E2E_PASSWORD="$VNC_PASSWORD" \
  xcodebuild test -project ../VNC.xcodeproj -scheme VNC \
  -destination "platform=iOS Simulator,id=$simulator" "$@"
