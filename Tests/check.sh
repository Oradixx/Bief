#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
build_test() {
    local name="$1"
    shift
    xcrun swiftc -swift-version 5 -parse-as-library "$@" -o "$tmp/$name"
    "$tmp/$name"
}
build_test providers Sources/Providers.swift Tests/ProvidersTests.swift
build_test budget Sources/Providers.swift Sources/HistoryBudget.swift Tests/HistoryBudgetTests.swift
build_test onboarding Sources/{Providers,HistoryBudget,Accounts}.swift Tests/Onboarding.swift
