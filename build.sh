#!/bin/sh
# Build ./dji-mic-buttons and run the parser self-test. Needs Xcode command line tools and `brew install liblc3`.
set -e
cd "$(dirname "$0")"
B=$(brew --prefix)
swiftc -O -import-objc-header lc3bridge.h -I"$B/include" -L"$B/lib" -llc3 dji-mic-buttons.swift -o dji-mic-buttons
./dji-mic-buttons --selftest Tests/stream-idle.bin
