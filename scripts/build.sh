#!/bin/bash
# Compile Bief (universel arm64 + x86_64, macOS 13) vers le .app donné.
# Usage : scripts/build.sh <destination.app>
# Signature ad hoc (usage local). Une destination existante n'est remplacée que si c'est déjà cette application,
# et seulement après vérification de la nouvelle. Mêmes sources et même toolchain : même binaire.
set -euo pipefail
export LC_ALL=C
umask 022

ID="io.github.oradixx.M5Bar"
die() { echo "Erreur : $*" >&2; exit 1; }

[ $# -eq 1 ] && [ -n "$1" ] || die "usage : scripts/build.sh <destination.app>"
dest="${1%/}"
case "$dest" in *.app) ;; *) die "la destination doit finir par .app : $dest" ;; esac
case "$dest" in /*) ;; *) dest="$PWD/$dest" ;; esac
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

[ ! -L "$dest" ] || die "la destination est un lien symbolique, rien n'est modifié : $dest"
if [ -e "$dest" ]; then
  existing="$(plutil -extract CFBundleIdentifier raw -o - "$dest/Contents/Info.plist" 2>/dev/null)" || existing=""
  [ "$existing" = "$ID" ] ||
    die "« $dest » existe et n'est pas cette application (identifiant : ${existing:-inconnu}). Rien n'est modifié."
fi

cd "$ROOT"
shopt -s nullglob
sources=(Sources/*.swift)
logos=(Resources/logos/*.svg)
data=(Resources/*.json)
notices=(Notices/* LICENSE*)
[ ${#sources[@]} -gt 0 ] || die "aucun fichier Sources/*.swift"
[ ${#logos[@]} -gt 0 ] || die "aucun logo Resources/logos/*.svg"

# Préparation à côté de la destination : les renommages restent sur le même volume.
mkdir -p "$(dirname "$dest")"
stage="$(mktemp -d "$(dirname "$dest")/.bief-build.XXXXXX")"
cleanup() {
  if [ -d "$stage/old.app" ] && [ ! -e "$dest" ]; then
    mv "$stage/old.app" "$dest" || { echo "Ancienne version conservée dans $stage/old.app" >&2; return; }
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

app="$stage/new.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/logos"
for arch in arm64 x86_64; do
  echo "Compilation $arch…"
  mkdir "$stage/$arch"
  ZERO_AR_DATE=1 xcrun --sdk macosx swiftc -O -whole-module-optimization -swift-version 5 -parse-as-library \
    -module-name Bief -file-prefix-map "$ROOT=." \
    -target "$arch-apple-macos13.0" -o "$stage/$arch/Bief" "${sources[@]}"
done
lipo -create "$stage/arm64/Bief" "$stage/x86_64/Bief" -output "$app/Contents/MacOS/Bief"

cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Bief.icns "$app/Contents/Resources/"
cp "${logos[@]}" "$app/Contents/Resources/logos/"
[ ${#data[@]} -eq 0 ] || cp "${data[@]}" "$app/Contents/Resources/"
if [ ${#notices[@]} -gt 0 ]; then
  mkdir "$app/Contents/Resources/Notices"
  cp "${notices[@]}" "$app/Contents/Resources/Notices/"
fi
xattr -cr "$app"  # des sources téléchargées portent la quarantaine, que cp recopie
codesign --force --sign - "$app"

# Vérification avant de toucher à la version en place.
plutil -lint -s "$app/Contents/Info.plist" || die "Info.plist invalide"
[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" = "$ID" ] || die "identifiant inattendu"
[ -x "$app/Contents/MacOS/Bief" ] || die "exécutable absent"
archs=" $(lipo -archs "$app/Contents/MacOS/Bief") "
for arch in arm64 x86_64; do
  case "$archs" in *" $arch "*) ;; *) die "architecture $arch absente" ;; esac
done
codesign --verify --deep --strict "$app" || die "signature invalide, la version en place est conservée"

[ ! -e "$dest" ] || mv "$dest" "$stage/old.app"
mv "$app" "$dest" || die "remplacement impossible, la version en place est restaurée"
echo "$dest"
