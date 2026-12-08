#!/bin/bash
# Fabrique un DMG (M5Bar.app et un raccourci vers Applications).
# Usage : scripts/package.sh <dossier-de-sortie>             essai local : ad hoc, NON notarisé (écrit dans le nom)
#         scripts/package.sh --release <dossier-de-sortie>   signature Developer ID et notarisation par Apple
# --release exige deux variables, sans repli :
#   M5BAR_SIGN_IDENTITY   « Developer ID Application: … (TEAMID) »
#   M5BAR_NOTARY_PROFILE  profil créé au préalable par « xcrun notarytool store-credentials »
set -euo pipefail

die() { echo "Erreur : $*" >&2; exit 1; }

release=0
if [ "${1:-}" = "--release" ]; then release=1; shift; fi
[ $# -eq 1 ] && [ -n "$1" ] && [ "${1#--}" = "$1" ] || die "usage : scripts/package.sh [--release] <dossier-de-sortie>"
if [ $release -eq 1 ]; then
  identity="${M5BAR_SIGN_IDENTITY:-}"
  profile="${M5BAR_NOTARY_PROFILE:-}"
  case "$identity" in "Developer ID Application: "*) ;; *) die "M5BAR_SIGN_IDENTITY doit être une identité « Developer ID Application: … »" ;; esac
  [ -n "$profile" ] || die "M5BAR_NOTARY_PROFILE est obligatoire"
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$ROOT/Resources/Info.plist")"
mkdir -p "$1"
out="$(cd "$1" && pwd -P)"
if [ $release -eq 1 ]; then name="M5Bar-$version.dmg"; else name="M5Bar-$version-local-non-notarise.dmg"; fi

work="$(mktemp -d "${TMPDIR:-/tmp}/m5bar-package.XXXXXX")"
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT TERM HUP

mkdir "$work/dmg"
app="$work/dmg/M5Bar.app"
bash "$ROOT/scripts/build.sh" "$app" >/dev/null
rm -rf "$work/dmg"/.m5bar-build.*
ln -s /Applications "$work/dmg/Applications"

if [ $release -eq 1 ]; then
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
  codesign --verify --deep --strict "$app"
  signature="$(codesign -dvv "$app" 2>&1)"
  case "$signature" in *"Authority=Developer ID Application:"*) ;; *) die "l'application n'est pas signée Developer ID" ;; esac
fi

hdiutil create -quiet -volname M5Bar -srcfolder "$work/dmg" -fs HFS+ -format UDZO "$work/$name"
hdiutil verify -quiet "$work/$name"

if [ $release -eq 1 ]; then
  codesign --timestamp --sign "$identity" "$work/$name"
  echo "Envoi à Apple pour notarisation (peut prendre plusieurs minutes)…"
  xcrun notarytool submit "$work/$name" --keychain-profile "$profile" --wait --output-format json > "$work/notary.json" ||
    { cat "$work/notary.json" >&2; die "notarytool a échoué, aucun DMG publié"; }
  # notarytool peut sortir avec 0 sur un refus : seul le statut fait foi.
  status="$(plutil -extract status raw -o - "$work/notary.json" 2>/dev/null)" || status=""
  [ "$status" = "Accepted" ] || { cat "$work/notary.json" >&2; die "notarisation refusée (${status:-statut illisible}), aucun DMG publié"; }
  xcrun stapler staple "$work/$name"
  xcrun stapler validate "$work/$name"
  spctl --assess --type open --context context:primary-signature "$work/$name"
fi

mv -f "$work/$name" "$out/$name"
(cd "$out" && shasum -a 256 "$name" > "$name.sha256")
echo "$out/$name"
[ $release -eq 1 ] || echo "Essai local seulement : signature ad hoc, non notarisé, à ne pas distribuer comme une version officielle."
