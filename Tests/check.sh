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
build_test providers Sources/{Providers,ProviderRegistry}.swift Tests/ProvidersTests.swift
journal=(Sources/{AppIdentity,Providers,ProviderRegistry,HistoryBudget,Forecast,WeekHistory}.swift)
build_test budget "${journal[@]}" Tests/HistoryBudgetTests.swift
build_test forecast Sources/{Providers,ProviderRegistry,Forecast}.swift Tests/ForecastTests.swift
build_test onboarding "${journal[@]}" Sources/Accounts.swift Tests/Onboarding.swift
# Optimisé : sans cela, les refus du registre arrêtent le programme (assertionFailure) au lieu de rendre `false`.
build_test extensions -O "${journal[@]}" Sources/{Accounts,Extensions,Components,ModelShares}.swift Tests/ExtensionsTests.swift
build_test shares Sources/{Providers,ProviderRegistry,AppIdentity,Extensions,Components,ModelShares}.swift Tests/ModelSharesTests.swift

# Toutes les sources avec un fichier ajouté, optimisées comme à la publication : l’application appelle son crochet de
# démarrage. `alarm` arrête l’essai si le crochet est ignoré et que l’application reste ouverte.
xcrun swiftc -swift-version 5 -parse-as-library -O -whole-module-optimization -module-name Bief \
    Sources/*.swift Tests/LaunchHook.swift -o "$tmp/hook"
hook="$(perl -e 'alarm 30; exec @ARGV' "$tmp/hook")" || { echo "ÉCHEC : crochet de démarrage non appelé" >&2; exit 1; }
[ "$hook" = "OK · crochet de démarrage" ] || { echo "ÉCHEC : crochet de démarrage ($hook)" >&2; exit 1; }
echo "$hook"
