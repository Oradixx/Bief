#!/bin/bash
# Tests de l'emballage dans un dossier temporaire, avec des sources factices : aucune installation réelle,
# aucun certificat, aucune requête à Apple. Usage : bash Tests/packaging/test_packaging.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/m5bar test.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
mounted=""
trap '[ -z "$mounted" ] || hdiutil detach -quiet "$mounted" || true; rm -rf "$tmp"' EXIT

ok() { echo "ok - $*"; }
fail() { echo "ÉCHEC - $*" >&2; [ ! -f "$tmp/log" ] || cat "$tmp/log" >&2; exit 1; }
expect_fail() { if "$@" >"$tmp/log" 2>&1 </dev/null; then fail "aurait dû échouer : $*"; fi; }
run() { "$@" >"$tmp/log" 2>&1 </dev/null || fail "$*"; }
digest() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256); }

p="$tmp/projet source"
mkdir -p "$p/scripts" "$p/Sources" "$p/Resources/logos" "$p/Notices"
cp "$ROOT/Install.command" "$p/"
cp "$ROOT/scripts/build.sh" "$ROOT/scripts/package.sh" "$p/scripts/"
cp "$ROOT/Resources/Info.plist" "$p/Resources/"
cat > "$p/Sources/App.swift" <<'SWIFT'
import SwiftUI
@main struct M5BarApp: App { var body: some Scene { MenuBarExtra("test") { Text(origine()) } } }
SWIFT
echo 'func origine() -> String { "un chemin assez long : " + #filePath }' > "$p/Sources/Origine.swift"
echo '<svg xmlns="http://www.w3.org/2000/svg"/>' > "$p/Resources/logos/essai.svg"
echo 'notice' > "$p/Notices/essai.txt"

export HOME="$tmp/maison"
mkdir -p "$HOME"
dest="$HOME/Applications/M5Bar Public.app"
temoin="$HOME/Library/temoin"; mkdir -p "$HOME/Library"; echo données > "$temoin"

expect_fail bash "$p/scripts/build.sh"
expect_fail bash "$p/scripts/build.sh" "$tmp/pas-une-app"
ok "build.sh exige un chemin .app"

run bash "$p/Install.command" --no-open
bin="$dest/Contents/MacOS/M5Bar"
[ -x "$bin" ] || fail "exécutable absent"
[ "$(lipo -archs "$bin" | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')" = "arm64 x86_64 " ] || fail "pas universel"
for arch in arm64 x86_64; do
  vtool -arch $arch -show-build "$bin" | grep -qE 'minos 13\.0|version 13\.0' || fail "cible macOS 13 absente ($arch)"
done
[ "$(plutil -extract CFBundleIdentifier raw -o - "$dest/Contents/Info.plist")" = io.github.oradixx.M5Bar ] || fail "identifiant"
[ -f "$dest/Contents/Resources/logos/essai.svg" ] && [ -f "$dest/Contents/Resources/Notices/essai.txt" ] || fail "ressources"
codesign --verify --deep --strict "$dest" || fail "signature"
if grep -aqF -e "$tmp" -e /Users/ "$bin"; then fail "chemin de la machine dans le binaire"; fi
[ -z "$(find "$HOME/Applications" -name '.m5bar-build.*')" ] || fail "dossier de préparation oublié"
ok "installation neuve : universelle, macOS 13, ressources, signature, aucun chemin local"

cp -R "$p" "$tmp/autre copie du projet"
run bash "$tmp/autre copie du projet/scripts/build.sh" "$tmp/bis/M5Bar.app"
cmp "$bin" "$tmp/bis/M5Bar.app/Contents/MacOS/M5Bar" || fail "binaire non reproductible"
ok "deux copies du projet, à des chemins différents, donnent le même binaire"

echo '<svg xmlns="http://www.w3.org/2000/svg"/>' > "$p/Resources/logos/nouveau.svg"
run bash "$p/Install.command" --no-open
[ -f "$dest/Contents/Resources/logos/nouveau.svg" ] || fail "mise à jour absente"
[ "$(cat "$temoin")" = données ] || fail "~/Library modifié"
ok "mise à jour sur place, données intactes"

avant="$(digest "$dest")"
intact() {
  [ "$(digest "$dest")" = "$avant" ] || fail "$1 : version en place modifiée"
  [ -z "$(find "$HOME/Applications" -name '.m5bar-build.*')" ] || fail "$1 : dossier de préparation oublié"
}
cp "$p/Sources/Origine.swift" "$tmp/origine"
echo 'ceci ne compile pas' >> "$p/Sources/Origine.swift"
expect_fail bash "$p/Install.command" --no-open; intact "erreur de compilation"
cp "$tmp/origine" "$p/Sources/Origine.swift"

mkdir "$tmp/stub-codesign" "$tmp/stub-lipo" "$tmp/stub-mv"
cat > "$tmp/stub-codesign/codesign" <<'SH'
#!/bin/sh
[ "$1" = --verify ] && exit 1
exec /usr/bin/codesign "$@"
SH
cat > "$tmp/stub-lipo/lipo" <<'SH'
#!/bin/sh
[ "$1" = -archs ] && { echo arm64; exit 0; }
exec /usr/bin/lipo "$@"
SH
cat > "$tmp/stub-mv/mv" <<'SH'
#!/bin/sh
case "$1" in */new.app) exit 1 ;; esac
exec /bin/mv "$@"
SH
chmod +x "$tmp"/stub-*/*
for stub in codesign lipo mv; do
  expect_fail env PATH="$tmp/stub-$stub:$PATH" bash "$p/Install.command" --no-open; intact "échec simulé de $stub"
done
ok "compilation, intégrité ou remplacement en échec : l'ancienne version reste"

autre="$HOME/Applications/M5Bar.app"
mkdir -p "$autre/Contents/MacOS"
echo perso > "$autre/Contents/MacOS/M5Bar"
sed 's/io\.github\.oradixx\.M5Bar/local.m5bar/' "$p/Resources/Info.plist" > "$autre/Contents/Info.plist"
perso="$(digest "$autre")"
expect_fail bash "$p/Install.command" --no-open --dest "$autre"
expect_fail bash "$p/scripts/build.sh" "$autre"
mkdir "$tmp/inconnu.app"; expect_fail bash "$p/scripts/build.sh" "$tmp/inconnu.app"
ln -s "$autre" "$tmp/lien.app"; expect_fail bash "$p/scripts/build.sh" "$tmp/lien.app"
[ "$(digest "$autre")" = "$perso" ] || fail "application personnelle modifiée"
ok "une autre M5Bar (local.m5bar), un dossier inconnu ou un lien ne sont jamais remplacés"

mkdir "$tmp/stub-clt"
cat > "$tmp/stub-clt/xcode-select" <<SH
#!/bin/sh
[ "\$1" = --install ] && { echo appel >> "$tmp/clt-appels"; exit 0; }
exit 2
SH
chmod +x "$tmp/stub-clt/xcode-select"
sans_clt() { printf '%s' "$1" | env PATH="$tmp/stub-clt:$PATH" bash "$p/Install.command" --dest "$tmp/sans-clt.app" >"$tmp/log" 2>&1; }
if sans_clt ""; then fail "aurait dû échouer sans outils"; fi
if sans_clt $'n\n'; then fail "aurait dû échouer sans outils"; fi
[ ! -e "$tmp/clt-appels" ] || fail "installateur Apple lancé sans accord"
if sans_clt $'o\n'; then fail "aurait dû échouer sans outils"; fi
[ "$(wc -l < "$tmp/clt-appels")" -eq 1 ] && grep -q 'Command Line Tools' "$tmp/log" || fail "aide Command Line Tools"
[ ! -e "$tmp/sans-clt.app" ] || fail "application créée sans outils"
ok "sans Command Line Tools : explication, installateur Apple seulement après accord"

out="$tmp/dmg"
run bash "$p/scripts/package.sh" "$out"
dmg="$(echo "$out"/*.dmg)"
case "$dmg" in *-local-non-notarise.dmg) ;; *) fail "nom du DMG local : $dmg" ;; esac
(cd "$out" && shasum -a 256 -c ./*.sha256 >/dev/null) || fail "somme de contrôle"
mkdir "$tmp/volume"
run hdiutil attach -nobrowse -readonly -mountpoint "$tmp/volume" "$dmg"
mounted="$tmp/volume"
[ "$(readlink "$tmp/volume/Applications")" = /Applications ] || fail "raccourci Applications"
codesign --verify --deep --strict "$tmp/volume/M5Bar.app" || fail "application du DMG"
[ -z "$(find "$tmp/volume" -name '.m5bar-build.*')" ] || fail "dossier de préparation dans le DMG"
hdiutil detach -quiet "$tmp/volume"; mounted=""
ok "DMG local : nommé non notarisé, application et raccourci Applications"

rel="$tmp/release"
expect_fail env -u M5BAR_SIGN_IDENTITY -u M5BAR_NOTARY_PROFILE bash "$p/scripts/package.sh" --release "$rel"
expect_fail env M5BAR_SIGN_IDENTITY=- M5BAR_NOTARY_PROFILE=x bash "$p/scripts/package.sh" --release "$rel"
expect_fail env -u M5BAR_NOTARY_PROFILE M5BAR_SIGN_IDENTITY="Developer ID Application: Essai (X)" bash "$p/scripts/package.sh" --release "$rel"
[ ! -e "$rel" ] || fail "sortie créée sans identité"
ok "--release refuse sans identité Developer ID ni profil de notarisation"

# Chaîne --release avec Apple entièrement simulé (signature, notarisation, agrafage).
mkdir "$tmp/stub-apple"
cat > "$tmp/stub-apple/codesign" <<'SH'
#!/bin/sh
case "$*" in
  *"Developer ID Application:"*) exit 0 ;;
  -dvv*) echo "Authority=Developer ID Application: Essai (X)" >&2; exit 0 ;;
esac
exec /usr/bin/codesign "$@"
SH
cat > "$tmp/stub-apple/xcrun" <<'SH'
#!/bin/sh
case "$1" in
  notarytool) printf '{"status":"%s"}\n' "$STUB_STATUS"; exit 0 ;;
  stapler) exit 0 ;;
esac
exec /usr/bin/xcrun "$@"
SH
printf '#!/bin/sh\nexit 0\n' > "$tmp/stub-apple/spctl"
chmod +x "$tmp"/stub-apple/*
release() {
  env PATH="$tmp/stub-apple:$PATH" STUB_STATUS="$1" M5BAR_SIGN_IDENTITY="Developer ID Application: Essai (X)" \
    M5BAR_NOTARY_PROFILE=essai bash "$p/scripts/package.sh" --release "$rel"
}
expect_fail release Invalid
[ -z "$(ls -A "$rel")" ] || fail "DMG publié malgré un refus"
run release Accepted
[ "$(ls "$rel"/*.dmg | wc -l)" -eq 1 ] && [ -z "$(ls "$rel" | grep non-notarise)" ] || fail "DMG de release"
ok "--release simulé : rien n'est publié si Apple refuse"

echo "Tous les tests d'emballage sont passés."
