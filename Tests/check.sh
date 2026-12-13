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
# Toutes les sources sauf le point d'entrée de l'application.
library=()
for file in Sources/*.swift; do
    [ "$file" = Sources/Bief.swift ] || library+=("$file")
done
build_test providers "${library[@]}" Tests/ProvidersTests.swift
build_test panel-height Sources/PanelLayout.swift Tests/PanelHeightTests.swift
build_test budget "${library[@]}" Tests/HistoryBudgetTests.swift
build_test forecast "${library[@]}" Tests/ForecastTests.swift
build_test arbitrage "${library[@]}" Tests/ArbitrageTests.swift
build_test shares "${library[@]}" Tests/ModelSharesTests.swift
build_test catalog "${library[@]}" Tests/CatalogTests.swift
build_test panel "${library[@]}" Tests/PanelTests.swift
build_test local-control "${library[@]}" Tests/LocalControlTests.swift
build_test onboarding "${library[@]}" Tests/Onboarding.swift
build_test localization "${library[@]}" Tests/LocalizationTests.swift
build_test status "${library[@]}" Tests/StatusExportTests.swift
build_test resume "${library[@]}" Tests/ResumeAlertsTests.swift
build_test openrouter "${library[@]}" Tests/OpenRouterTests.swift
# Optimisé : sans cela, les refus du registre arrêtent le programme (assertionFailure) au lieu de rendre `false`.
build_test extensions -O "${library[@]}" Tests/ExtensionsTests.swift

# Toutes les sources avec un fichier ajouté, optimisées comme à la publication : l’application appelle son crochet de
# démarrage. `alarm` arrête l’essai si le crochet est ignoré et que l’application reste ouverte.
xcrun swiftc -swift-version 5 -parse-as-library -O -whole-module-optimization -module-name Bief \
    Sources/*.swift Tests/LaunchHook.swift -o "$tmp/hook"
hook="$(BIEF_CHECK_EXTENSIONS=1 perl -e 'alarm 30; exec @ARGV' "$tmp/hook")" || { echo "ÉCHEC : crochet de démarrage non appelé" >&2; exit 1; }
[ "$hook" = "OK · crochet de démarrage" ] || { echo "ÉCHEC : crochet de démarrage ($hook)" >&2; exit 1; }
echo "$hook"

# Sans extension, le point d'entrée doit quitter sans ouvrir l'application.
xcrun swiftc -swift-version 5 -parse-as-library -O -whole-module-optimization -module-name Bief \
    Sources/*.swift Tests/GuardLaunch.swift -o "$tmp/guard"
status=0
BIEF_CHECK_EXTENSIONS=1 perl -e 'alarm 30; exec @ARGV' "$tmp/guard" || status=$?
[ "$status" -eq 78 ] || { echo "ÉCHEC : l'application a atteint son démarrage ($status)" >&2; exit 1; }
echo "OK · démarrage bloqué sans crochet"
