#!/bin/bash
# Contrôle de publication, à exécuter avec l'archive réellement distribuée.
set -euo pipefail
[ "$#" -eq 1 ] && [ -f "$1" ] || { echo "Usage : $0 chemin/vers/Bief-VERSION-installation.zip" >&2; exit 2; }
zip="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
name="Bief-$version-installation.zip"
url="https://github.com/Oradixx/Bief/releases/download/v$version/$name"
fail() { echo "Erreur : $*" >&2; exit 1; }
[ "$(basename "$zip")" = "$name" ] || fail "nom de l’archive attendu : $name"
grep -Fxq "  url \"$url\"" Formula/bief.rb || fail "URL de la formule"
grep -Fxq "[archive-macos]: $url" README.md || fail "lien de téléchargement du README"
digest="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
grep -Fxq "  sha256 \"$digest\"" Formula/bief.rb || fail "empreinte SHA-256 de la formule"
inside="$(unzip -p "$zip" "Bief-$version/Resources/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - -)"
[ "$inside" = "$version" ] || fail "version du paquet"
echo "Bief $version : version, archive, SHA-256 et liens concordent."
