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
# Toutes les sources sauf le point d'entrée de l'application, compilées une seule fois en bibliothèque de test.
library=()
for file in Sources/*.swift; do
    [ "$file" = Sources/Bief.swift ] || library+=("$file")
done
xcrun swiftc -swift-version 5 -parse-as-library -enable-testing -emit-library -emit-module \
    -module-name BiefCore -emit-module-path "$tmp/BiefCore.swiftmodule" \
    "${library[@]}" -o "$tmp/libBiefCore.dylib"

build_core_test() {
    local name="$1"
    local src="$2"
    {
        printf '@testable import BiefCore\n'
        printf '#sourceLocation(file: "%s", line: 1)\n' "$src"
        cat "$src"
    } > "$tmp/$name.swift"
    xcrun swiftc -swift-version 5 -parse-as-library -I "$tmp" -L "$tmp" -lBiefCore \
        -Xlinker -rpath -Xlinker "$tmp" "$tmp/$name.swift" -o "$tmp/$name"
    "$tmp/$name"
}

build_core_test providers Tests/ProvidersTests.swift
build_test panel-height Sources/PanelLayout.swift Tests/PanelHeightTests.swift
build_core_test budget Tests/HistoryBudgetTests.swift
build_core_test forecast Tests/ForecastTests.swift
build_core_test arbitrage Tests/ArbitrageTests.swift
build_core_test shares Tests/ModelSharesTests.swift
build_core_test catalog Tests/CatalogTests.swift
build_core_test panel Tests/PanelTests.swift
build_core_test local-control Tests/LocalControlTests.swift
build_core_test onboarding Tests/Onboarding.swift
build_core_test localization Tests/LocalizationTests.swift
build_core_test status Tests/StatusExportTests.swift
build_core_test resume Tests/ResumeAlertsTests.swift
build_core_test openrouter Tests/OpenRouterTests.swift
build_core_test project-tasks Tests/ProjectTasksTests.swift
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
