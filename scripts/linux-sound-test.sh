#!/bin/bash
# The tests of the Linux microphone over a sound server of their own, with no device: it plays nothing, opens no microphone of this
# computer and ends with them. One at a time: they share its outputs. Needs a build of the tests, and pipewire, wireplumber, pipewire-pulse, pactl and pw-play.
# usage: linux-sound-test.sh [seconds it may take] [test]
set -euo pipefail
cd "$(dirname "$0")/.."
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
mkdir -m 700 "$folder/run"
export XDG_RUNTIME_DIR=$folder/run PIPEWIRE_RUNTIME_DIR=$folder/run PULSE_SERVER=unix:$folder/run/pulse/native
export XDG_STATE_HOME=$folder/state XDG_CONFIG_HOME=$folder/config VERSAILLES_SOUND_SERVER_TEST=1
unset DISPLAY WAYLAND_DISPLAY
timeout "${1:-120}" dbus-run-session -- bash -c '
    pipewire > "$0/pipewire.log" 2>&1 &
    # The other two give up when it is not there yet, as on a busy computer.
    for _ in $(seq 100); do [ -S "$XDG_RUNTIME_DIR/pipewire-0" ] && break; sleep 0.1; done
    wireplumber > "$0/wireplumber.log" 2>&1 & pipewire-pulse > "$0/pulse.log" 2>&1 &
    export VERSAILLES_SOUND_SERVER_PID=$!
    trap "kill $(jobs -p | tr "\n" " ")" EXIT
    for _ in $(seq 50); do pactl info > /dev/null 2>&1 && break; sleep 0.1; done
    swift test --skip-build --no-parallel --filter "$1"' "$folder" "${2:-OnASoundServerTests}"
