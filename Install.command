#!/bin/bash
# Installe Bief depuis les sources : double clic dans le Finder, ou « bash Install.command » dans le Terminal.
# Sans droits administrateur. Les réglages et les données de l'application ne sont pas touchés.
# Options : --dest <chemin.app> (défaut : ~/Applications/Bief.app), --no-open, --help
# Sans --dest, l'ancienne « ~/Applications/M5Bar Public.app » est retirée, après une installation réussie seulement.
set -euo pipefail

die() { echo "Erreur : $*" >&2; exit 1; }
usage() { echo "usage : bash Install.command [--dest <chemin.app>] [--no-open]"; }

dest=""
open_app=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dest) [ $# -ge 2 ] || die "--dest attend un chemin"; dest="$2"; shift 2 ;;
    --no-open) open_app=0; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[ "$(id -u)" -ne 0 ] || die "n'utilisez pas sudo : l'installation se fait dans votre dossier personnel."
macos="$(sw_vers -productVersion)"
[ "${macos%%.*}" -ge 13 ] || die "macOS 13 ou plus récent est nécessaire (ici : $macos)."
ID="io.github.oradixx.M5Bar"  # identifiant historique, conservé pour garder les réglages
legacy=""
if [ -z "$dest" ]; then
  [ -n "${HOME:-}" ] || die "HOME n'est pas défini"
  dest="$HOME/Applications/Bief.app"
  legacy="$HOME/Applications/M5Bar Public.app"
fi
case "$dest" in /*) ;; *) dest="$PWD/$dest" ;; esac
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# On cherche swiftc dans le dossier développeur : appeler /usr/bin/swiftc sans les outils ouvrirait une fenêtre Apple.
dev="$(xcode-select -p 2>/dev/null)" || dev=""
if [ -z "$dev" ] || { [ ! -x "$dev/usr/bin/swiftc" ] && [ ! -x "$dev/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" ]; }; then
  cat <<'MSG'
Bief est compilé sur votre Mac. Il faut les « Command Line Tools » d'Apple (gratuits, sans Xcode complet).
Apple les télécharge et les installe ; son installateur peut demander un mot de passe administrateur.
Quand il a terminé, relancez Install.command.
MSG
  printf "Ouvrir l'installateur d'Apple maintenant ? [O/n] "
  if read -r answer; then
    case "$answer" in
      ""|o|O|oui|y|Y)
        xcode-select --install ||
          echo "L'installateur ne s'est pas ouvert. Vérifiez Réglages Système > Général > Mise à jour de logiciels." ;;
      *) echo "Pour le faire plus tard : xcode-select --install" ;;
    esac
  else
    echo; echo "Pour les installer : xcode-select --install"
  fi
  exit 1
fi

# Les expressions switch du code nécessitent Swift 5.9.
if ! xcrun swiftc -version 2>/dev/null | awk '/Swift version/ { sub(/^.*Swift version /,""); split($1,v,"."); ok = (v[1]+0 > 5 || (v[1]+0 == 5 && v[2]+0 >= 9)) } END { exit !ok }'; then
  die "Swift 5.9 ou ultérieur est nécessaire. Mets à jour les outils de développement Apple puis relance Install.command."
fi

# Une version ouverte, à la destination ou à l'ancien emplacement : on ne lance pas une seconde copie.
running=0
for app in "$dest" "$legacy"; do
  [ -n "$app" ] || continue
  ps -axo command= 2>/dev/null | grep -F -- "$app/Contents/MacOS/" | grep -qv grep && running=1
done

echo "Installation de Bief dans : $dest"
echo "La première compilation peut prendre quelques minutes."
bash "$ROOT/scripts/build.sh" "$dest" ||
  die "installation interrompue ; une version déjà installée reste en place (détail ci-dessus)."

# Retrait de l'ancienne application publique : la nouvelle est en place et vérifiée par build.sh.
# Un lien, un dossier inconnu ou une autre application à cet emplacement restent tels quels.
if [ -n "$legacy" ] && { [ -e "$legacy" ] || [ -L "$legacy" ]; }; then
  old_id=""
  if [ ! -L "$legacy" ] && [ -d "$legacy" ]; then
    old_id="$(plutil -extract CFBundleIdentifier raw -o - "$legacy/Contents/Info.plist" 2>/dev/null)" || old_id=""
  fi
  if [ "$old_id" != "$ID" ]; then
    echo "« $legacy » n'est pas reconnue comme l'ancienne version : elle est laissée en place."
  elif rm -rf -- "$legacy"; then
    echo "Ancienne application « $legacy » remplacée par Bief ; les réglages sont conservés."
    echo "Si vous l'aviez ajoutée aux éléments ouverts à la connexion, ajoutez Bief à sa place."
  else
    echo "Bief est installé, mais « $legacy » n'a pas pu être retirée : mettez-la à la corbeille."
  fi
fi

echo "Bief est installé. Son icône apparaît dans la barre de menus, pas dans le Dock."
if [ "$running" -eq 1 ]; then
  echo "L'ancienne version est encore ouverte : quittez-la depuis son menu, puis ouvrez « $dest »."
elif [ "$open_app" -eq 1 ]; then
  open "$dest" || echo "Ouvrez-le depuis le Finder : $dest"
fi
