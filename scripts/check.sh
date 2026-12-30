#!/bin/bash
# Fast checks that never touch the real app or its data.
#   scripts/check.sh types [files]   type-check the app as it ships and with the scripted agents, or only the files given
#   scripts/check.sh test [group]    build and run the tests, or only the groups with that word in their name
#   scripts/check.sh preview <out>   build a debug binary at <out> for snapshots and traces, with the scripted agents
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
source scripts/flags.sh
shopt -s nullglob

CORE=(Sources/Core/*.swift Sources/Core/*/*.swift)
APP=(Sources/App/*.swift Sources/App/*/*.swift Sources/App/Stage/Maths/*.swift)
# Scripted agents and a sample board. The app is built without them.
DEV=(-D DEV Sources/Dev/*.swift)
# Snapshots and the animation trace, which need the app's views.
SCREENS=(Sources/Dev/Screens/*.swift)

case "${1:-types}" in
  types)
    shift || true
    if [ $# -gt 0 ]; then
      swiftc -typecheck "${FLAGS[@]}" "$@"
    else
      swiftc -typecheck "${FLAGS[@]}" "${CORE[@]}" "${APP[@]}"
      swiftc -typecheck "${FLAGS[@]}" "${DEV[@]}" "${SCREENS[@]}" "${CORE[@]}" "${APP[@]}"
    fi
    ;;
  test)
    shift
    out="$(mktemp -d)/jellyworks-tests"
    # Sources/App/Stage/Maths holds the flight maths, which has no UI in it
    swiftc -Onone "${FLAGS[@]}" "${DEV[@]}" "${CORE[@]}" Sources/App/Stage/Maths/*.swift Tests/*.swift -o "$out"
    "$out" "$@"
    ;;
  preview)
    swiftc -Onone "${FLAGS[@]}" "${DEV[@]}" "${SCREENS[@]}" "${CORE[@]}" "${APP[@]}" -o "$2"
    ;;
  *) echo "Unknown check: $1" >&2; exit 2 ;;
esac
