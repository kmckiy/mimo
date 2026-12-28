#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/modules
swiftc -D TESTING -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$PWD/.build/modules" -warnings-as-errors Sources/*.swift Tests/Checks.swift -o .build/Checks
if [[ "${1:-}" = --speech ]]; then
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    say -v Milena -o "$tmp/ru.aiff" 'Привет, как дела? Давай обсудим проект завтра утром.'
    say -v Samantha -o "$tmp/en.aiff" 'Hello, how are you? Let us discuss the project tomorrow morning.'
    .build/Checks "$PWD/.build/mimo.app" "$tmp/ru.aiff" "$tmp/en.aiff"
else
    .build/Checks "$@"
fi
