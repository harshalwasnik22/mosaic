#!/bin/bash
# Run the Mosaic unit tests.
#
# WHY THIS SCRIPT EXISTS
# Xcode is not installed on this machine, so there is no XCTest.framework —
# XCTest ships with Xcode, not with the Command Line Tools. swift-testing IS
# available in the CLT, but two of its pieces live off the default search path:
#
#   Testing.framework          -> .../Library/Developer/Frameworks
#   lib_TestingInterop.dylib   -> .../Library/Developer/usr/lib   (different dir!)
#
# Without the first, compilation fails with `no such module 'Testing'`.
# Without the second, the built bundle fails to dlopen at run time.
#
# These must be passed on the command line. Putting them in Package.swift as
# `.unsafeFlags` compiles fine but silently prevents SwiftPM from running the
# tests at all (it reports "Build complete" and executes nothing).
#
# Usage: Scripts/test.sh [extra swift-test args...]

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DEVROOT="$(xcode-select -p)"
FRAMEWORKS="$DEVROOT/Library/Developer/Frameworks"
INTEROP="$DEVROOT/Library/Developer/usr/lib"

if [ ! -d "$FRAMEWORKS/Testing.framework" ]; then
    echo "error: Testing.framework not found under $FRAMEWORKS" >&2
    echo "       active developer dir: $DEVROOT" >&2
    exit 1
fi

exec swift test \
    -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
    -Xlinker -F -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$INTEROP" \
    "$@"
