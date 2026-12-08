# Bief

**Vos quotas IA en un coup d’œil.**

Retrouve les quotas de tes assistants IA dans la barre des menus de macOS. Choisis un fournisseur principal : l’icône affiche sa limite la plus consommée. Sept segments indiquent un quota hebdomadaire. Les autres périodes, dont la fenêtre de cinq heures, utilisent un arc continu. Un clic affiche la période exacte, le pourcentage et le prochain renouvellement quand le fournisseur le communique.

**[Télécharger le ZIP pour macOS][archive-macos]** · **[Installer avec Homebrew](#avec-homebrew)**

<img src="docs/apercu-bief.png" alt="Jauge et panneau Bief avec des données de démonstration : Claude à 24 % sur cinq heures et 63 % sur la semaine." width="380">

## Installer Bief

Choisis l’une des deux méthodes ci-dessous. Toutes deux sont gratuites et compilent la même app sur ton Mac. Bief cible macOS 13 ou ultérieur (Apple Silicon et Intel) et demande les outils de développement d’Apple avec Swift 5.9 ou ultérieur. La première compilation peut prendre quelques minutes.

### Depuis le Finder

**[Télécharger Bief 0.2.0 pour macOS (ZIP à compiler)][archive-macos]**

1. Décompresse l’archive et ouvre **Install.command**. Si les outils Apple manquent, accepte leur installation, puis relance **Install.command**. Apple peut demander un compte administrateur.
2. Le script installe **Bief.app** dans ton dossier Applications personnel et l’ouvre. macOS peut bloquer le double-clic sur un script téléchargé. Dans ce cas, tu peux consulter **Install.command** dans un éditeur de texte. Ouvre ensuite Terminal, tape `bash` suivi d’un espace, glisse **Install.command** dans la fenêtre et appuie sur **Entrée**.

Pour mettre Bief à jour, quitte l’app et relance l’installeur de la nouvelle version. Pour la désinstaller, quitte-la puis supprime `~/Applications/Bief.app`.

### Avec Homebrew

Si tu utilises déjà [Homebrew](https://brew.sh/) sur une [version de macOS prise en charge](https://docs.brew.sh/Support-Tiers), ajoute le dépôt de Bief et installe sa formule :

~~~sh
brew tap oradixx/bief https://github.com/Oradixx/Bief.git
brew install oradixx/bief/bief
bief
~~~

La première commande est nécessaire une seule fois. La commande `bief` ouvre l’app depuis le dossier géré par Homebrew. Après un redémarrage, relance-la avec cette même commande. Si les outils Apple manquent, lance `xcode-select --install`, attends la fin de leur installation, puis reprends la commande `brew install`.

Pour mettre à jour, quitte Bief, lance `brew update` puis `brew upgrade oradixx/bief/bief` et rouvre `bief`. Pour désinstaller, quitte Bief et lance `brew uninstall oradixx/bief/bief`. Si Homebrew indique qu’une ancienne version est encore présente, `brew uninstall --force oradixx/bief/bief` retire toutes les versions de Bief installées par Homebrew.

Les deux méthodes partagent les mêmes réglages, paiements et relevés. Utilise une seule copie à la fois pour éviter que deux processus écrivent dans le même historique. Si tu changes de méthode, quitte et désinstalle l’ancienne copie avant de lancer la nouvelle. Cela vaut aussi pour `~/Applications/M5Bar Public.app` si tu passes directement de cette ancienne édition publique à Homebrew.

### À la première ouverture

Dans **Tes fournisseurs**, clique sur **Suivre le quota** à côté d’un client détecté. L’icône apparaît dans la barre des menus. [Voir l’écran de configuration](docs/premier-lancement.png).

## Connecter un fournisseur

| Fournisseur | Client utilisé |
| --- | --- |
| Claude | Claude Code |
| Codex | Codex CLI |
| GitHub Copilot | GitHub CLI |
| Kiro | Kiro CLI 3.4 ou ultérieur |
| Antigravity | Antigravity CLI 1.5.22 ou ultérieur |
| Mistral Vibe | Vibe et son app-server |

La recherche initiale vérifie la présence des clients. **Suivre le quota** autorise ensuite Bief à interroger le client choisi. Si la session doit être ouverte, **Se connecter…** lance le parcours officiel dans Terminal. La connexion existante sert quand elle est déjà valide. Pour un client installé à un emplacement inhabituel, choisis **Choisir l’exécutable…** dans son menu.

Chaque compte doit avoir accès au service concerné. Le type de forfait et les quotas dépendent des données que le client sait fournir. Certains formats de quota, en particulier Claude et Copilot, peuvent changer lors d’une mise à jour. Un échec de lecture est signalé dans le panneau.

## Budget et confidentialité

Déplie le suivi sous un fournisseur pour retrouver son historique et renseigner le montant que tu paies. Les relevés numériques et les montants saisis restent sur le Mac. La recherche et les relevés n’analysent ni les conversations ni les cookies du navigateur. Les clients activés communiquent avec leurs propres services. Bief n’a ni compte à créer ni service de télémétrie.

[Revue du parcours de première utilisation](docs/premier-lancement.md) · [Crédits des pictogrammes](Notices/README.md)

Si tu utilisais **M5Bar Public**, quitte-la avant de lancer l’installeur. Bief reprend les réglages, le budget et l’historique de cette édition. Les fichiers locaux de cette édition se trouvent dans `~/Library/Application Support/io.github.oradixx.M5Bar/`. Les choix de fournisseurs sont enregistrés dans `~/Library/Preferences/io.github.oradixx.M5Bar.plist`. Désinstaller l’app conserve ces données pour une réinstallation.

## Construire et vérifier

Pour compiler uniquement l’application dans un dossier de travail :

~~~sh
bash scripts/build.sh "$PWD/dist/Bief.app"
~~~

Un DMG d’essai local se construit avec `bash scripts/package.sh dist`. La commande de distribution `bash scripts/package.sh --release dist` attend une identité **Developer ID Application** dans `BIEF_SIGN_IDENTITY` et le nom du profil notarytool dans `BIEF_NOTARY_PROFILE`. Elle signe puis soumet le paquet au service de notarisation d’Apple. [Distribution d’apps macOS](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

Les vérifications des fournisseurs, du budget et du premier lancement utilisent des données fictives :

~~~sh
bash Tests/check.sh
~~~

Pour publier une nouvelle version, mets d’abord son ZIP d’installation en ligne. Reporte ensuite son URL et son SHA-256 dans [la formule Homebrew](Formula/bief.rb) et actualise le lien de téléchargement de ce README. Avant de publier la formule, vérifie les versions, les liens et l’empreinte sur le ZIP de la release avec `bash Tests/check-homebrew.sh chemin/vers/Bief-VERSION-installation.zip`. Conserve chaque archive publiée à l’identique.

[archive-macos]: https://github.com/Oradixx/Bief/releases/download/v0.2.0/Bief-0.2.0-installation.zip
